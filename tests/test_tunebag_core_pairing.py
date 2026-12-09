"""Rust ``tunebag-core`` Shell <-> Python Device ephemeral pairing (green-slice ticket 04).

Seam: the Device core API the Flutter Shell calls (``pairSession*`` / ``peersSnapshot`` /
``unpair`` through ``tunebag_core_bridge_invoke_json``) on a Rust Shell in its own process,
against a live Python ``DeviceAgent`` (real Peer HTTPS listener for the Python host; a real
agent doing real HTTPS for the Python guest). Both directions, both Confirm orders.

Agreement is asserted from each side's own surface: Python ``agent.peers()`` / the pinned
Device TLS cert, Rust ``peersSnapshot``, and a Python full replay (signature-verifying) of
the Rust bag after the Shell stops.
"""

from __future__ import annotations

import shutil
import sqlite3
from pathlib import Path
from shutil import which
from typing import Any, Iterator

import pytest

from tunebag.agent import DeviceAgent
from tunebag.device_shell_host import (
    _reset_bridge_for_tests,
    bridge_invoke,
    bridge_start,
    bridge_stop,
)
from tunebag.device_tls import tls_cert_fingerprint
from tunebag.pairing import fingerprint_from_key
from tunebag_core_shell import (
    LivePythonPeer,
    RustShell,
    RustShellError,
    build_shell_driver,
)

pytestmark = pytest.mark.skipif(which("cargo") is None, reason="cargo not on PATH")

LOCAL_LISTENER_ENV = {
    "TUNEBAG_PEER_BIND": "127.0.0.1",
    "TUNEBAG_PEER_HOST": "127.0.0.1",
}


@pytest.fixture(autouse=True)
def _isolate_python_bridge(monkeypatch: pytest.MonkeyPatch) -> None:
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


def _rust_bag_meta(shell: RustShell) -> dict[str, str]:
    conn = sqlite3.connect(str(shell.data_dir / "tunebag.sqlite"))
    try:
        return dict(conn.execute("SELECT key, value FROM meta"))
    finally:
        conn.close()


def _python_replay_peers(bag: Path, dest: Path) -> list[dict[str, Any]]:
    """Python full replay (verifying every signature) of a copy of the stopped Rust bag."""
    shutil.copytree(bag, dest)
    conn = sqlite3.connect(str(dest / "tunebag.sqlite"))
    conn.execute("DELETE FROM catalog_snapshot")
    conn.execute("DELETE FROM meta WHERE key IN ('projection_version', 'snapshot_tip_rowid')")
    conn.commit()
    conn.close()
    bridge_start("rust-shell", data_dir=str(dest))  # raises InvalidSignature on any drift
    try:
        return bridge_invoke("peersSnapshot", {})["peers"]
    finally:
        bridge_stop()


def _assert_paired(
    *,
    rust: RustShell,
    python: DeviceAgent,
    tmp_path: Path,
) -> None:
    """Both sides list each other, pinned to the other's TLS cert; Rust bag replays in Python."""
    rust_meta = _rust_bag_meta(rust)

    # Rust Shell surface (what Peers shows).
    peers = rust.invoke("peersSnapshot")["peers"]
    assert [p["id"] for p in peers] == [str(python.device_id)]
    assert peers[0]["name"] == python.name
    assert peers[0]["fingerprint"] == fingerprint_from_key(python.public_key_pem)

    # Python surface: the Rust Device is trusted with its Device TLS pin.
    py_peers = {str(d.id): d for d in python.peers()}
    assert set(py_peers) == {rust.device_id}
    rust_peer = py_peers[rust.device_id]
    assert rust_peer.name == "rust-shell"
    assert rust_peer.public_key_pem == rust_meta["public_key_pem"]
    assert rust_peer.tls_cert_fingerprint == tls_cert_fingerprint(rust_meta["tls_cert_pem"])

    # Rust pinned the Python Device's TLS cert too (visible in the replayed Catalog).
    rust.stop()
    replayed = _python_replay_peers(rust.data_dir, tmp_path / "rust-bag-replay")
    assert [p["id"] for p in replayed] == [str(python.device_id)]
    conn = sqlite3.connect(str(rust.data_dir / "tunebag.sqlite"))
    try:
        payloads = [r[0] for r in conn.execute("SELECT payload_json FROM events")]
    finally:
        conn.close()
    paired = [p for p in payloads if '"device_paired"' in p]
    assert len(paired) == 1
    assert python.tls_cert_fingerprint() in paired[0]


# --- Rust guest <-> Python host ---------------------------------------------------------


def _python_host_offer(host: LivePythonPeer) -> dict[str, Any]:
    status = host.agent.start_pairing_session()
    assert status["offer"]["url"] == host.url
    return status


@pytest.mark.parametrize("rust_confirms_first", [True, False])
def test_rust_guest_pairs_with_python_host(
    rust_shell: RustShell,
    python_host: LivePythonPeer,
    tmp_path: Path,
    rust_confirms_first: bool,
) -> None:
    host_status = _python_host_offer(python_host)
    offer = host_status["offer"]

    joined = rust_shell.invoke(
        "pairSessionJoin",
        pin=offer["pin"],
        peerUrl=offer["url"],
        sessionId=offer["session_id"],
    )
    assert joined["role"] == "guest"
    assert joined["state"] == "pending_confirm"
    assert joined["peer_name"] == "py-host"
    assert joined["peer_device_id"] == str(python_host.agent.device_id)
    # Both humans compare the same SAS.
    host_view = python_host.agent.pairing_session_status()
    assert host_view["state"] == "pending_confirm"
    assert joined["sas"] == host_view["sas"] and len(joined["sas"]) == 6
    assert host_view["peer_name"] == "rust-shell"

    if rust_confirms_first:
        # Host has not confirmed yet: Rust waits, nothing is trusted anywhere.
        waiting = rust_shell.invoke("pairSessionConfirm")
        assert waiting["complete"] is False and waiting["waiting"] is True
        assert waiting["peer"] is None
        assert python_host.agent.peers() == []
        assert rust_shell.invoke("peersSnapshot")["peers"] == []
        python_host.agent.confirm_pairing_session()
        done = rust_shell.invoke("pairSessionRefresh")
    else:
        assert python_host.agent.confirm_pairing_session() is None  # waits for the guest
        done = rust_shell.invoke("pairSessionConfirm")
    assert done["complete"] is True
    assert done["peer"] == {"id": str(python_host.agent.device_id), "name": "py-host"}
    assert done["session"]["active"] is False and done["session"]["state"] == "complete"

    notices = rust_shell.notices()
    assert "peers" in notices and "pairing_session" in notices
    # The host's Locator (where we reached it) is remembered like Python's `remember_peer_url`.
    conn = sqlite3.connect(str(rust_shell.data_dir / "tunebag.sqlite"))
    try:
        hints = conn.execute("SELECT device_id, url FROM locator_hints").fetchall()
    finally:
        conn.close()
    assert hints == [(str(python_host.agent.device_id), python_host.url)]
    _assert_paired(rust=rust_shell, python=python_host.agent, tmp_path=tmp_path)


def test_rust_guest_wrong_pin_is_rejected_and_nothing_is_trusted(
    rust_shell: RustShell, python_host: LivePythonPeer
) -> None:
    offer = _python_host_offer(python_host)["offer"]
    with pytest.raises(RustShellError, match="invalid PIN"):
        rust_shell.invoke(
            "pairSessionJoin",
            pin="ZZZZZZZZ",
            peerUrl=offer["url"],
            sessionId=offer["session_id"],
        )
    assert rust_shell.invoke("pairSessionStatus") == {"active": False}
    assert rust_shell.invoke("peersSnapshot")["peers"] == []
    assert python_host.agent.pairing_session_status()["state"] == "waiting"


def test_rust_guest_cancel_burns_the_host_session(
    rust_shell: RustShell, python_host: LivePythonPeer
) -> None:
    offer = _python_host_offer(python_host)["offer"]
    rust_shell.invoke(
        "pairSessionJoin",
        pin=offer["pin"],
        peerUrl=offer["url"],
        sessionId=offer["session_id"],
    )
    cancelled = rust_shell.invoke("pairSessionCancel")
    assert cancelled["state"] == "cancelled" and cancelled["active"] is False
    assert python_host.agent.pairing_session_status()["state"] == "cancelled"
    with pytest.raises(RustShellError, match="not ready to confirm"):
        rust_shell.invoke("pairSessionConfirm")
    assert rust_shell.invoke("peersSnapshot")["peers"] == []


# --- Python guest <-> Rust host ---------------------------------------------------------


@pytest.mark.parametrize("rust_confirms_first", [True, False])
def test_python_guest_pairs_with_rust_host(
    rust_shell: RustShell,
    tmp_path: Path,
    rust_confirms_first: bool,
) -> None:
    guest = DeviceAgent("py-guest", data_dir=tmp_path / "py-guest-bag")

    started = rust_shell.invoke("pairSessionStart")
    assert started["role"] == "host" and started["state"] == "waiting"
    pin = started["pin"]
    assert len(pin) == 8
    offer = started["offer"]
    assert offer["v"] == 2 and offer["pin"] == pin
    assert offer["session_id"] == started["session_id"]
    assert offer["url"].startswith("https://127.0.0.1:")
    # The PIN is only shown to the local Shell that asks for it.
    assert "pin" not in rust_shell.invoke("pairSessionStatus")
    assert rust_shell.invoke("pairSessionStatus", includePin=True)["pin"] == pin

    guest.join_pairing_session(
        pin=pin, peer_url=offer["url"], session_id=offer["session_id"]
    )
    host_view = rust_shell.invoke("pairSessionStatus", includePin=True)
    assert host_view["state"] == "pending_confirm"
    guest_view = guest.pairing_session_status()
    assert guest_view["state"] == "pending_confirm"
    assert host_view["sas"] == guest_view["sas"] and len(host_view["sas"]) == 6
    assert host_view["peer_name"] == "py-guest"
    assert host_view["peer_device_id"] == str(guest.device_id)

    if rust_confirms_first:
        waiting = rust_shell.invoke("pairSessionConfirm")
        assert waiting["complete"] is False and waiting["waiting"] is True
        assert waiting["peer"] is None
        assert guest.confirm_pairing_session() is not None  # host confirmed: completes
    else:
        assert guest.confirm_pairing_session() is None  # waits for the host
        done = rust_shell.invoke("pairSessionConfirm")
        assert done["complete"] is True
        assert done["peer"] == {"id": str(guest.device_id), "name": "py-guest"}
        assert guest.refresh_pairing_session_trust() is not None

    final = rust_shell.invoke("pairSessionStatus")
    assert final["state"] == "complete" and final["active"] is False
    notices = rust_shell.notices()
    assert "peers" in notices and "pairing_session" in notices
    _assert_paired(rust=rust_shell, python=guest, tmp_path=tmp_path)


def test_python_guest_wrong_pin_locks_the_rust_host_session(
    rust_shell: RustShell, tmp_path: Path
) -> None:
    guest = DeviceAgent("py-guest", data_dir=tmp_path / "py-guest-bag")
    started = rust_shell.invoke("pairSessionStart")
    offer = started["offer"]
    for _ in range(4):
        with pytest.raises(ValueError, match="invalid PIN"):
            guest.join_pairing_session(
                pin="ZZZZZZZZ", peer_url=offer["url"], session_id=offer["session_id"]
            )
    with pytest.raises(ValueError, match="too many PIN attempts"):
        guest.join_pairing_session(
            pin="ZZZZZZZZ", peer_url=offer["url"], session_id=offer["session_id"]
        )
    # Even the right PIN no longer works: the session is burned.
    with pytest.raises(ValueError, match="cancel"):
        guest.join_pairing_session(
            pin=started["pin"], peer_url=offer["url"], session_id=offer["session_id"]
        )
    status = rust_shell.invoke("pairSessionStatus")
    assert status["state"] == "cancelled" and status["active"] is False
    assert rust_shell.invoke("peersSnapshot")["peers"] == []


def test_rust_host_cancel_is_seen_by_python_guest(
    rust_shell: RustShell, tmp_path: Path
) -> None:
    guest = DeviceAgent("py-guest", data_dir=tmp_path / "py-guest-bag")
    started = rust_shell.invoke("pairSessionStart")
    offer = started["offer"]
    guest.join_pairing_session(
        pin=started["pin"], peer_url=offer["url"], session_id=offer["session_id"]
    )
    cancelled = rust_shell.invoke("pairSessionCancel")
    assert cancelled["state"] == "cancelled"
    with pytest.raises(ValueError, match="cancel"):
        guest.confirm_pairing_session()
    assert guest.peers() == []


# --- Unpair -----------------------------------------------------------------------------


def test_rust_unpair_replicates_as_device_unpaired(
    rust_shell: RustShell, python_host: LivePythonPeer, tmp_path: Path
) -> None:
    offer = _python_host_offer(python_host)["offer"]
    rust_shell.invoke(
        "pairSessionJoin",
        pin=offer["pin"],
        peerUrl=offer["url"],
        sessionId=offer["session_id"],
    )
    python_host.agent.confirm_pairing_session()
    rust_shell.invoke("pairSessionConfirm")
    assert len(rust_shell.invoke("peersSnapshot")["peers"]) == 1

    after = rust_shell.invoke("unpair", deviceId=str(python_host.agent.device_id))
    assert after["peers"] == []
    with pytest.raises(RustShellError, match="cannot unpair this Device"):
        rust_shell.invoke("unpair", deviceId=rust_shell.device_id)

    # The `device_unpaired` Event is signed so Python's replay accepts it and agrees.
    rust_shell.stop()
    assert _python_replay_peers(rust_shell.data_dir, tmp_path / "rust-bag-replay") == []
    conn = sqlite3.connect(str(rust_shell.data_dir / "tunebag.sqlite"))
    try:
        assert conn.execute("SELECT COUNT(*) FROM locator_hints").fetchone()[0] == 0
    finally:
        conn.close()
