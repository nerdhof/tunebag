"""Rust ``tunebag-core`` Shell <-> Python Device Peer meet (mTLS) + Event Sync (ticket 05).

Seam: the Device core API the Flutter Shell calls (``syncCatalog`` / ``intents`` /
``cacheSnapshot`` through ``tunebag_core_bridge_invoke_json``) on a Rust Shell in its own
process, against a live Python ``DeviceAgent`` behind the real Peer HTTPS listener, and the
reverse: a Python agent (real ``DeviceAgent.sync`` + real mTLS httpx client) pulling from the
Rust Shell's Peer listener. Both sides pin each other's Device TLS cert from pairing.

The Locator path is the pairing URL (``locator_hints``); mDNS is not part of this slice.
"""

from __future__ import annotations

import shutil
import sqlite3
import ssl
import time
from pathlib import Path
from shutil import which
from typing import Any, Callable, Iterator
from uuid import UUID

import httpx
import pytest

from tunebag.agent import DeviceAgent
from tunebag.device_shell_host import (
    _reset_bridge_for_tests,
    bridge_invoke,
    bridge_start,
    bridge_stop,
)
from tunebag.device_tls import write_tls_files
from tunebag.peer_mtls import mtls_httpx_client
from tunebag_core_shell import LivePythonPeer, RustShell, build_shell_driver

pytestmark = pytest.mark.skipif(which("cargo") is None, reason="cargo not on PATH")

LOCAL_LISTENER_ENV = {
    "TUNEBAG_PEER_BIND": "127.0.0.1",
    "TUNEBAG_PEER_HOST": "127.0.0.1",
}


@pytest.fixture(autouse=True)
def _isolate_python_bridge(monkeypatch: pytest.MonkeyPatch) -> Iterator[None]:
    monkeypatch.setenv("TUNEBAG_SHELL_SKIP_BACKGROUND", "1")
    _reset_bridge_for_tests()
    yield
    _reset_bridge_for_tests()


@pytest.fixture(scope="module")
def driver() -> Path:
    return build_shell_driver()


@pytest.fixture
def rust_shell(driver: Path, tmp_path: Path) -> Iterator[RustShell]:
    shell = RustShell(
        driver,
        name="rust-shell",
        data_dir=tmp_path / "rust-bag",
        env=LOCAL_LISTENER_ENV,
    )
    yield shell
    shell.stop()


@pytest.fixture
def python_host(tmp_path: Path) -> Iterator[LivePythonPeer]:
    peer = LivePythonPeer("py-host", tmp_path / "py-host-bag")
    yield peer
    peer.stop()


def _pair(rust: RustShell, host: LivePythonPeer) -> None:
    """Rust Shell joins a Python host's ephemeral session; both humans confirm."""
    offer = host.agent.start_pairing_session()["offer"]
    rust.invoke(
        "pairSessionJoin",
        pin=offer["pin"],
        peerUrl=offer["url"],
        sessionId=offer["session_id"],
    )
    assert host.agent.confirm_pairing_session() is None  # waits for the guest
    assert rust.invoke("pairSessionConfirm")["complete"] is True


def _wait_for(predicate: Callable[[], Any], what: str, timeout: float = 10.0) -> Any:
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        value = predicate()
        if value:
            return value
        time.sleep(0.1)
    raise AssertionError(f"timed out waiting for {what}")


def _rust_event_authors(shell: RustShell) -> dict[str, int]:
    conn = sqlite3.connect(str(shell.data_dir / "tunebag.sqlite"))
    try:
        return dict(conn.execute("SELECT device_id, COUNT(*) FROM events GROUP BY device_id"))
    finally:
        conn.close()


def _python_replay_intents(bag: Path, dest: Path) -> list[dict[str, Any]]:
    """Python full replay (verifying every signature) of a copy of the stopped Rust bag."""
    shutil.copytree(bag, dest)
    conn = sqlite3.connect(str(dest / "tunebag.sqlite"))
    conn.execute("DELETE FROM catalog_snapshot")
    conn.execute("DELETE FROM meta WHERE key IN ('projection_version', 'snapshot_tip_rowid')")
    conn.commit()
    conn.close()
    bridge_start("rust-shell", data_dir=str(dest))  # raises InvalidSignature on any drift
    try:
        return bridge_invoke("intents", {})
    finally:
        bridge_stop()


# --- Rust client: mTLS meet + pull from a live Python Peer ------------------------------


def test_rust_sync_pulls_python_catalog_into_empty_bag(
    rust_shell: RustShell, python_host: LivePythonPeer, tmp_path: Path
) -> None:
    explore_id = "00000000-0000-4000-8000-000000000001"
    _pair(rust_shell, python_host)
    assert rust_shell.invoke("intents") == [{"id": explore_id, "name": "Explore"}]
    groups_before = rust_shell.invoke("cacheSnapshot")["groups"]
    assert [g["id"] for g in groups_before] == [explore_id]
    assert groups_before[0]["mixes"] == []

    python_host.agent.add_mix(
        title="Set one",
        url="https://example.com/one",
        duration_seconds=1800,
        platform=_platform(),
        platform_id="one",
        artist_name="DJ One",
    )
    # Hours for the Rust Shell: its Assignment arrives with the Intent (a Cache group is an
    # Intent with an Assignment on *this* Device, as in Python `cache_groups`).
    warmup = python_host.agent.create_intent(
        "Warmup", device_hours=[(UUID(rust_shell.device_id), 3600)]
    )
    rust_shell.notices()  # drain pairing notices

    assert rust_shell.invoke("syncCatalog")["ok"] is True

    # Snapshots include local Explore plus peer-authored Catalog data.
    intents = rust_shell.invoke("intents")
    assert [(i["id"], i["name"]) for i in intents] == [
        (explore_id, "Explore"),
        (str(warmup.id), "Warmup"),
    ]
    groups = rust_shell.invoke("cacheSnapshot")["groups"]
    assert [g["id"] for g in groups] == [explore_id, str(warmup.id)]
    warmup_group = next(g for g in groups if g["id"] == str(warmup.id))
    assert [m["title"] for m in warmup_group["mixes"]] == ["Set one"]
    assert {"intents", "cache"} <= set(rust_shell.notices())

    # The Event log holds the Peer's Events, tagged with the Peer as author.
    authors = _rust_event_authors(rust_shell)
    assert authors.get(str(python_host.agent.device_id), 0) >= 2

    # Sync is incremental and idempotent: a second Intent arrives, nothing duplicates.
    before = _rust_event_authors(rust_shell)
    rust_shell.invoke("syncCatalog")
    assert _rust_event_authors(rust_shell) == before
    second = python_host.agent.create_intent("Peak")
    rust_shell.invoke("syncCatalog")
    names = {i["id"]: i["name"] for i in rust_shell.invoke("intents")}
    assert names == {
        explore_id: "Explore",
        str(warmup.id): "Warmup",
        str(second.id): "Peak",
    }

    # A Python full replay (verifying signatures) of the stopped Rust bag agrees.
    rust_shell.stop()
    replayed = _python_replay_intents(rust_shell.data_dir, tmp_path / "rust-bag-replay")
    assert {i["id"] for i in replayed} == set(names)


def test_rust_sync_refuses_a_peer_that_is_not_the_pinned_cert(
    rust_shell: RustShell, python_host: LivePythonPeer, tmp_path: Path
) -> None:
    _pair(rust_shell, python_host)

    # A stranger Device answers on the paired Peer's Locator: wrong TLS cert, same URL.
    # (Swapped before the Peer authors anything: its auto-sync nudges make Rust pull in the
    # background, and those pulls must hit the impostor too.)
    impostor = LivePythonPeer("impostor", tmp_path / "impostor-bag")
    try:
        # The impostor trusts the Rust Shell (so only the Shell's pin check can refuse it).
        rust_payload = httpx.get(f"{_rust_url(python_host)}/api/pairing", verify=False).json()
        impostor.agent.pair(rust_payload)
        conn = sqlite3.connect(str(rust_shell.data_dir / "tunebag.sqlite"))
        conn.execute("UPDATE locator_hints SET url = ?", (impostor.url,))
        conn.commit()
        conn.close()
        python_host.agent.create_intent("Warmup")
        impostor.agent.create_intent("Planted")

        result = rust_shell.invoke("syncCatalog")
        assert result["peers"][0]["ok"] is False
        assert "mTLS meet failed" in result["peers"][0]["error"]
        assert rust_shell.invoke("intents") == [
            {"id": "00000000-0000-4000-8000-000000000001", "name": "Explore"}
        ]
    finally:
        impostor.stop()


def test_sync_with_no_reachable_peer_reports_it_and_keeps_the_bag(
    rust_shell: RustShell, python_host: LivePythonPeer
) -> None:
    _pair(rust_shell, python_host)
    python_host.stop()
    result = rust_shell.invoke("syncCatalog")
    assert result["ok"] is True
    assert [p["ok"] for p in result["peers"]] == [False]
    assert rust_shell.invoke("intents") == [
        {"id": "00000000-0000-4000-8000-000000000001", "name": "Explore"}
    ]


# --- Rust listener: mTLS gate + Event pull for a Python Peer ---------------------------


def _rust_url(host: LivePythonPeer) -> str:
    rust_id = next(iter(host.agent.peer_urls()))
    return host.agent.peer_urls()[rust_id]


def _pinned_client(agent: DeviceAgent, rust_url: str, tmp_path: Path) -> httpx.Client:
    cert, key = write_tls_files(
        tmp_path / f"{agent.name}-client-tls",
        cert_pem=agent.tls_cert_pem,
        key_pem=agent.tls_key_pem,
    )
    peer = next(iter(agent.peers()))
    return mtls_httpx_client(
        trust_pem=peer.tls_cert_pem or "",
        client_cert=cert,
        client_key=key,
        timeout=5.0,
    )


def test_rust_guest_advertises_its_locator_so_python_can_meet_it(
    rust_shell: RustShell, python_host: LivePythonPeer
) -> None:
    _pair(rust_shell, python_host)
    urls = python_host.agent.peer_urls()
    assert list(map(str, urls)) == [rust_shell.device_id]
    assert next(iter(urls.values())).startswith("https://127.0.0.1:")


def test_python_agent_syncs_rust_events_over_mtls(
    rust_shell: RustShell, python_host: LivePythonPeer
) -> None:
    _pair(rust_shell, python_host)
    python_host.agent.sync(fill=False)
    # Rust's own `device_paired` Event reached the Python log through the Rust listener.
    cursors = python_host.agent.event_cursors()
    assert cursors.get(rust_shell.device_id, 0) >= 1


def test_rust_listener_event_pull_is_gated_by_the_pinned_client_cert(
    rust_shell: RustShell, python_host: LivePythonPeer, tmp_path: Path
) -> None:
    _pair(rust_shell, python_host)
    url = _rust_url(python_host)
    trust = rust_shell_cert_pem(rust_shell)

    # No client cert: the handshake completes (pairing is open) but Event pull is 401.
    ctx = ssl.create_default_context(cadata=trust)
    ctx.check_hostname = False
    with httpx.Client(verify=ctx, timeout=5.0) as client:
        assert client.post(f"{url}/api/events/pull", json={"cursors": {}}).status_code == 401
        assert client.get(f"{url}/api/events").status_code == 401
        assert client.get(f"{url}/api/pairing").status_code == 200

    # Trusted Peer cert: NDJSON of the Rust log, honoring cursors.
    with _pinned_client(python_host.agent, url, tmp_path) as client:
        full = client.post(f"{url}/api/events/pull", json={"cursors": {}})
        assert full.status_code == 200
        assert "application/x-ndjson" in full.headers["content-type"]
        lines = [line for line in full.text.splitlines() if line.strip()]
        assert len(lines) >= 1
        assert client.get(f"{url}/api/events").text.splitlines() == lines
        cursors = {rust_shell.device_id: 10_000}
        assert client.post(f"{url}/api/events/pull", json={"cursors": cursors}).text.strip() == ""

    # A Device whose cert is not pinned is refused (handshake or 401), never served.
    stranger = DeviceAgent("stranger", data_dir=tmp_path / "stranger-bag")
    cert, key = write_tls_files(
        tmp_path / "stranger-tls", cert_pem=stranger.tls_cert_pem, key_pem=stranger.tls_key_pem
    )
    with mtls_httpx_client(
        trust_pem=trust, client_cert=cert, client_key=key, timeout=5.0
    ) as client:
        try:
            response = client.post(f"{url}/api/events/pull", json={"cursors": {}})
            assert response.status_code == 401
        except (httpx.TransportError, ssl.SSLError):
            pass


def test_python_nudge_makes_the_rust_shell_pull(
    rust_shell: RustShell, python_host: LivePythonPeer, tmp_path: Path
) -> None:
    explore_id = "00000000-0000-4000-8000-000000000001"
    _pair(rust_shell, python_host)
    intent = python_host.agent.create_intent("Warmup")
    url = _rust_url(python_host)
    with _pinned_client(python_host.agent, url, tmp_path) as client:
        assert client.post(f"{url}/api/sync").status_code == 200
    def _intent_ids_when_warmup_present() -> set[str] | None:
        ids = {i["id"] for i in rust_shell.invoke("intents")}
        return ids if str(intent.id) in ids else None

    names = _wait_for(_intent_ids_when_warmup_present, "nudged Rust pull")
    assert names == {explore_id, str(intent.id)}


def rust_shell_cert_pem(shell: RustShell) -> str:
    conn = sqlite3.connect(str(shell.data_dir / "tunebag.sqlite"))
    try:
        (pem,) = conn.execute("SELECT value FROM meta WHERE key = 'tls_cert_pem'").fetchone()
        return pem
    finally:
        conn.close()


def _platform() -> Any:
    from tunebag.domain import Platform

    return Platform.SOUNDCLOUD
