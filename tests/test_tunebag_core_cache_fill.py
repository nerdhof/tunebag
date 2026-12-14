"""Rust ``tunebag-core`` Shell Cache fill from a live Python Peer (ticket 06).

Seam: the Device core API the Flutter Shell calls (``requestFill`` / ``cacheSnapshot`` /
``cacheSupplyHeadline`` / ``playablePath`` through ``tunebag_core_bridge_invoke_json``) on a
Rust Shell in its own process, against a live Python ``DeviceAgent`` behind the real Peer HTTPS
listener (File HEAD/GET over mTLS), and the reverse: Python's real ``HttpPeerBytes`` pulling
Files from the Rust Shell's Peer listener. This suite exercises **peer** fill; origin download is
covered by in-crate ``origin_download`` / ``cache_fill::policy_tests`` (rust-origin-fetch).
"""

from __future__ import annotations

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
from tunebag.device_shell_host import _reset_bridge_for_tests
from tunebag.device_tls import write_tls_files
from tunebag.domain import AlbumTrack, Artist, Mix, Platform, ReleaseKind, new_id
from tunebag.events import EventType
from tunebag.http_peer_bytes import HttpPeerBytes
from tunebag.peer_mtls import mtls_httpx_client
from tunebag.release_layout import album_track_filename
from tunebag_core_shell import LivePythonPeer, RustShell, build_shell_driver

pytestmark = pytest.mark.skipif(which("cargo") is None, reason="cargo not on PATH")

LOCAL_LISTENER_ENV = {
    "TUNEBAG_PEER_BIND": "127.0.0.1",
    "TUNEBAG_PEER_HOST": "127.0.0.1",
}

MIX_BYTES = b"peer-mix-bytes" * 1000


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
        origin_fetch=True,  # full SKU; this suite still fills from the Peer
    )
    yield shell
    shell.stop()


@pytest.fixture
def python_host(tmp_path: Path) -> Iterator[LivePythonPeer]:
    peer = LivePythonPeer("py-host", tmp_path / "py-host-bag")
    yield peer
    peer.stop()


def _pair(rust: RustShell, host: LivePythonPeer) -> None:
    offer = host.agent.start_pairing_session()["offer"]
    rust.invoke(
        "pairSessionJoin",
        pin=offer["pin"],
        peerUrl=offer["url"],
        sessionId=offer["session_id"],
    )
    assert host.agent.confirm_pairing_session() is None
    assert rust.invoke("pairSessionConfirm")["complete"] is True


def _wait_for(predicate: Callable[[], Any], what: str, timeout: float = 15.0) -> Any:
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        value = predicate()
        if value:
            return value
        time.sleep(0.1)
    raise AssertionError(f"timed out waiting for {what}")


def _platform() -> Platform:
    return Platform.SOUNDCLOUD


def _host_mix(host: LivePythonPeer, *, title: str = "Set one", n: int = 1) -> Mix:
    return host.agent.add_mix(
        title=title,
        url=f"https://example.com/{n}",
        duration_seconds=1800,
        platform=_platform(),
        platform_id=f"mix-{n}",
        artist_name="DJ One",
    )


def _host_album(host: LivePythonPeer) -> Mix:
    artist_id = new_id()
    album_id = new_id()
    artist = Artist(
        id=artist_id,
        platform=Platform.BANDCAMP,
        platform_id="artist:album-peer",
        name="Album Artist",
        url="https://example.com/artist",
    )
    album = Mix(
        id=album_id,
        artist_id=artist_id,
        platform=Platform.BANDCAMP,
        platform_id="album-peer-1",
        title="Peer Disc",
        url="https://example.com/album",
        duration_seconds=150,
        kind=ReleaseKind.ALBUM,
        tracks=[
            AlbumTrack(
                platform_id="t1",
                title="One",
                url="https://example.com/t1",
                duration_seconds=60,
                size_bytes=10,
            ),
            AlbumTrack(
                platform_id="t2",
                title="Two",
                url="https://example.com/t2",
                duration_seconds=90,
                size_bytes=20,
            ),
        ],
    )
    agent = host.agent
    with agent._artist_ingest_lock:
        from tunebag.event_payloads import encode_mix_added

        agent._append_and_apply(
            EventType.ARTIST_ADDED,
            {
                "id": str(artist.id),
                "platform": artist.platform.value,
                "platform_id": artist.platform_id,
                "name": artist.name,
                "url": artist.url,
            },
        )
        agent._append_and_apply(EventType.MIX_ADDED, encode_mix_added(album))
    return agent.catalog.mixes[album_id]


def _assign_to_rust(host: LivePythonPeer, rust: RustShell, name: str = "Warmup") -> UUID:
    """Host Intent with hours for the Rust Shell (its Assignment lands via Sync) and for the host
    itself, so the host's own Cache pass keeps the Files it serves instead of pruning them."""
    intent = host.agent.create_intent(
        name,
        device_hours=[(UUID(rust.device_id), 36000), (host.agent.device_id, 36000)],
    )
    return intent.id


def _mixes(snapshot: dict[str, Any]) -> dict[str, dict[str, Any]]:
    return {m["id"]: m for g in snapshot["groups"] for m in g["mixes"]}


def _cached(rust: RustShell, mix_id: UUID) -> bool:
    entry = _mixes(rust.invoke("cacheSnapshot")).get(str(mix_id))
    return bool(entry and entry["status"] == "cached")


def _paired_with_assigned_mix(
    rust: RustShell, host: LivePythonPeer, data: bytes | None = MIX_BYTES
) -> tuple[UUID, Mix]:
    mix = _host_mix(host)
    _pair(rust, host)
    intent_id = _assign_to_rust(host, rust)
    # Pairing / Intent changes make the host prune unwanted Files: store after it settles.
    host.agent.wait_for_fill()
    if data is not None:
        host.agent._store_local_file(mix.id, data)
    return intent_id, mix


# --- Rust client: Cache fill from a live Python Peer -----------------------------------


def test_request_fill_copies_a_peer_mix_into_the_rust_cache_and_it_is_playable(
    rust_shell: RustShell, python_host: LivePythonPeer
) -> None:
    intent_id, mix = _paired_with_assigned_mix(rust_shell, python_host)
    rust_shell.invoke("syncCatalog")

    # Before fill: assigned but absent.
    before = _mixes(rust_shell.invoke("cacheSnapshot"))[str(mix.id)]
    assert before["status"] == "pending"

    reply = rust_shell.invoke("requestFill")
    assert reply["ok"] is True
    _wait_for(lambda: _cached(rust_shell, mix.id), "peer fill")
    _wait_for(
        lambda: not rust_shell.invoke("cacheSnapshot")["fill_in_progress"], "fill done"
    )

    # The File landed in the Rust bag's Cache (same layout Python uses).
    blob = rust_shell.data_dir / "blobs" / str(mix.id)
    assert blob.read_bytes() == MIX_BYTES

    snapshot = rust_shell.invoke("cacheSnapshot")
    entry = _mixes(snapshot)[str(mix.id)]
    assert entry["status"] == "cached"
    assert entry["size_bytes"] == len(MIX_BYTES)
    assert snapshot["cache_summary"] == {
        "count": 1,
        "duration_seconds": 1800,
        "size_bytes": len(MIX_BYTES),
    }
    group = next(g for g in snapshot["groups"] if g["id"] == str(intent_id))
    assert group["overview"]["cached"]["count"] == 1
    assert group["overview"]["pending"]["count"] == 0
    assert rust_shell.invoke("cacheSupplyHeadline")["kind"] == "ready"
    assert "cache" in rust_shell.notices()

    # The Shell can decode it: playablePath hands back the local path.
    playable = rust_shell.invoke("playablePath", intentId=str(intent_id), mixId=str(mix.id))
    assert playable["ready"] is True
    assert Path(playable["path"]).read_bytes() == MIX_BYTES
    assert playable["startSeconds"] == 0.0
    assert playable["timelineBaseSeconds"] == 0.0


def test_peer_album_fills_all_tracks_and_playable_path_maps_the_timeline(
    rust_shell: RustShell, python_host: LivePythonPeer
) -> None:
    album = _host_album(python_host)
    _pair(rust_shell, python_host)
    intent_id = _assign_to_rust(python_host, rust_shell)
    python_host.agent.wait_for_fill()
    payloads = [b"track-a" * 100, b"track-b" * 100]
    python_host.agent._cache.store_album(album, payloads)
    rust_shell.invoke("syncCatalog")
    rust_shell.invoke("requestFill")
    _wait_for(lambda: _cached(rust_shell, album.id), "album fill")

    cache_dir = rust_shell.data_dir / "blobs" / str(album.id)
    names = sorted(p.name for p in cache_dir.iterdir())
    assert names == [album_track_filename(i, t) for i, t in enumerate(album.tracks)]
    assert [(cache_dir / n).read_bytes() for n in names] == payloads
    assert _mixes(rust_shell.invoke("cacheSnapshot"))[str(album.id)]["size_bytes"] == sum(
        map(len, payloads)
    )

    # Timeline 70s: 10s into track two, whose file starts at timeline 60s.
    second = rust_shell.invoke(
        "playablePath", intentId=str(intent_id), mixId=str(album.id), timelineSeconds=70.0
    )
    assert second["ready"] is True
    assert Path(second["path"]).read_bytes() == payloads[1]
    assert second["startSeconds"] == 10.0
    assert second["timelineBaseSeconds"] == 60.0
    first = rust_shell.invoke("playablePath", intentId=str(intent_id), mixId=str(album.id))
    assert Path(first["path"]).read_bytes() == payloads[0]
    assert (first["startSeconds"], first["timelineBaseSeconds"]) == (0.0, 0.0)


def test_release_no_peer_holds_completely_stays_pending_even_on_a_full_sku(
    rust_shell: RustShell, python_host: LivePythonPeer
) -> None:
    album = _host_album(python_host)
    _pair(rust_shell, python_host)
    _assign_to_rust(python_host, rust_shell)
    python_host.agent.wait_for_fill()
    # The Peer strands one track only: an incomplete Album must not advertise or copy.
    cache_dir = python_host.agent._cache.blob_path(album.id)
    cache_dir.mkdir(parents=True)
    (cache_dir / album_track_filename(0, album.tracks[0])).write_bytes(b"only-one")
    rust_shell.invoke("syncCatalog")
    assert rust_shell.invoke("capabilities") == {"origin_fetch": True}

    rust_shell.invoke("requestFill")
    _wait_for(
        lambda: not rust_shell.invoke("cacheSnapshot")["fill_in_progress"], "fill pass end"
    )

    snapshot = rust_shell.invoke("cacheSnapshot")
    entry = _mixes(snapshot)[str(album.id)]
    # Origin is on for this SKU but unimplemented: no attempt, so no failure either.
    assert entry["status"] == "pending"
    assert "cache_error" not in entry
    assert snapshot["cache_summary"]["count"] == 0
    assert not (rust_shell.data_dir / "blobs" / str(album.id)).exists()
    assert not list((rust_shell.data_dir / "blobs").glob(".*"))  # no staging litter
    headline = rust_shell.invoke("cacheSupplyHeadline")
    assert headline["kind"] == "origin"  # chrome follows the flag, not origin availability


def test_restricted_sku_headline_names_peer_supply_only(
    driver: Path, tmp_path: Path, python_host: LivePythonPeer
) -> None:
    shell = RustShell(
        driver,
        name="rust-restricted",
        data_dir=tmp_path / "restricted-bag",
        env=LOCAL_LISTENER_ENV,
        origin_fetch=False,
    )
    try:
        mix = _host_mix(python_host)
        _pair(shell, python_host)
        _assign_to_rust(python_host, shell)
        python_host.agent.wait_for_fill()
        shell.invoke("syncCatalog")
        shell.invoke("requestFill")
        _wait_for(lambda: not shell.invoke("cacheSnapshot")["fill_in_progress"], "fill end")
        assert _mixes(shell.invoke("cacheSnapshot"))[str(mix.id)]["status"] == "pending"
        assert shell.invoke("cacheSupplyHeadline")["kind"] == "peer_fill"
    finally:
        shell.stop()


def test_headline_waits_for_the_peer_when_it_is_gone(
    rust_shell: RustShell, python_host: LivePythonPeer
) -> None:
    _, mix = _paired_with_assigned_mix(rust_shell, python_host, data=None)
    rust_shell.invoke("syncCatalog")
    _wait_for(
        lambda: not rust_shell.invoke("cacheSnapshot")["fill_in_progress"], "first pass"
    )
    python_host.stop()
    rust_shell.invoke("requestFill")
    _wait_for(lambda: not rust_shell.invoke("cacheSnapshot")["fill_in_progress"], "fill end")
    assert _mixes(rust_shell.invoke("cacheSnapshot"))[str(mix.id)]["status"] == "pending"
    headline = rust_shell.invoke("cacheSupplyHeadline")
    assert headline["kind"] == "waiting_for_peer"
    assert "py-host" in headline["message"]


def test_fill_liveness_stays_live_with_a_large_peer_event_backlog(
    rust_shell: RustShell, python_host: LivePythonPeer
) -> None:
    """Cache meet is limit=1 (Python parity): a host Event backlog must not flip chrome to
    waiting_for_peer or stall peer File fill. (Host auto-sync may still nudge Rust Sync
    separately — this only asserts fill liveness, not that Sync is suppressed.)"""
    _, mix = _paired_with_assigned_mix(rust_shell, python_host)
    rust_shell.invoke("syncCatalog")
    _wait_for(
        lambda: not rust_shell.invoke("cacheSnapshot")["fill_in_progress"], "sync fill"
    )
    for i in range(80):
        _host_mix(python_host, title=f"flood-{i}", n=10_000 + i)

    headline = rust_shell.invoke("cacheSupplyHeadline")
    assert headline["kind"] != "waiting_for_peer", headline
    assert headline["kind"] in ("origin", "peer_fill", "filling", "ready")

    started = time.monotonic()
    rust_shell.invoke("requestFill")
    _wait_for(lambda: _cached(rust_shell, mix.id), "peer fill despite backlog")
    _wait_for(
        lambda: not rust_shell.invoke("cacheSnapshot")["fill_in_progress"], "fill done"
    )
    # Full Sync of the flood would dominate; cheap meet keeps this near File-copy cost.
    assert time.monotonic() - started < 10.0


def test_playable_path_is_a_soft_miss_with_the_python_reasons(
    rust_shell: RustShell, python_host: LivePythonPeer
) -> None:
    intent_id, mix = _paired_with_assigned_mix(rust_shell, python_host, data=None)
    rust_shell.invoke("syncCatalog")
    _wait_for(
        lambda: not rust_shell.invoke("cacheSnapshot")["fill_in_progress"], "first pass"
    )

    def reason(intent: UUID, mix_id: UUID) -> str:
        result = rust_shell.invoke("playablePath", intentId=str(intent), mixId=str(mix_id))
        assert result["ready"] is False
        return result["reason"]

    stranger = new_id()
    assert reason(stranger, mix.id) == f"'unknown intent {stranger}'"  # Python KeyError repr
    assert reason(intent_id, stranger) == "mix is not in this device's assignment"
    assert reason(intent_id, mix.id) == "mix has no local file"
    # Soft miss: asking never kicks a fill.
    assert rust_shell.invoke("cacheSnapshot")["fill_in_progress"] is False


# --- Rust listener: File HEAD/GET + fill nudge for a Python Peer -------------------------------


def _rust_url(host: LivePythonPeer) -> str:
    return next(iter(host.agent.peer_urls().values()))


def _python_client(host: LivePythonPeer, tmp_path: Path, base_url: str) -> httpx.Client:
    """The Python Device's real mTLS client (presents its Device cert, pins the Rust cert)."""
    agent = host.agent
    cert, key = write_tls_files(
        tmp_path / "py-client-tls", cert_pem=agent.tls_cert_pem, key_pem=agent.tls_key_pem
    )
    peer = next(iter(agent.peers()))
    return mtls_httpx_client(
        trust_pem=peer.tls_cert_pem or "",
        client_cert=cert,
        client_key=key,
        timeout=10.0,
        base_url=base_url,
    )


def _fill_rust(
    rust: RustShell, host: LivePythonPeer, mix: Mix, album_payloads: list[bytes] | None = None
) -> None:
    if album_payloads is None:
        host.agent._store_local_file(mix.id, MIX_BYTES)
    else:
        host.agent._cache.store_album(mix, album_payloads)
    rust.invoke("syncCatalog")
    rust.invoke("requestFill")
    _wait_for(lambda: _cached(rust, mix.id), "peer fill")


def test_python_http_peer_bytes_copies_a_mix_and_an_album_from_the_rust_listener(
    rust_shell: RustShell, python_host: LivePythonPeer, tmp_path: Path
) -> None:
    mix = _host_mix(python_host)
    album = _host_album(python_host)
    _pair(rust_shell, python_host)
    _assign_to_rust(python_host, rust_shell)
    python_host.agent.wait_for_fill()
    payloads = [b"track-a" * 50, b"track-b" * 50]
    python_host.agent._store_local_file(mix.id, MIX_BYTES)
    python_host.agent._cache.store_album(album, payloads)
    rust_shell.invoke("syncCatalog")
    rust_shell.invoke("requestFill")
    _wait_for(lambda: _cached(rust_shell, mix.id) and _cached(rust_shell, album.id), "fills")
    _wait_for(lambda: not rust_shell.invoke("cacheSnapshot")["fill_in_progress"], "pass end")

    url = _rust_url(python_host)
    # Python's own PeerBytes client (HEAD probe, then GET) against the Rust Shell.
    peer = HttpPeerBytes(
        name="rust-shell", client_factory=lambda: _python_client(python_host, tmp_path, url)
    )
    assert peer.has_release(mix.id) is True
    assert peer.file_bytes(mix.id) == MIX_BYTES
    assert peer.has_release(album.id) is True
    assert peer.album_track_bytes(album.id) == payloads
    assert peer.file_bytes(album.id) is None  # Albums are served per track
    assert peer.has_release(new_id()) is False

    with _python_client(python_host, tmp_path, url) as client:
        head = client.head(f"/api/files/{album.id}")
        assert (head.status_code, head.headers.get("x-tunebag-tracks")) == (200, "2")
        assert client.head(f"/api/files/{mix.id}").headers.get("x-tunebag-tracks") is None
        assert client.get(f"/api/files/{album.id}").status_code == 404
        assert client.get(f"/api/files/{album.id}/tracks/2").status_code == 404
        assert client.get(f"/api/files/{album.id}/tracks/-1").status_code == 404
        assert client.get(f"/api/files/{mix.id}/tracks/0").status_code == 404
        assert client.get("/api/files/not-a-uuid").status_code == 422
        assert client.post(f"/api/files/{mix.id}").status_code == 405


def test_rust_listener_withholds_incomplete_albums_and_gates_files_on_the_pinned_cert(
    rust_shell: RustShell, python_host: LivePythonPeer, tmp_path: Path
) -> None:
    mix = _host_mix(python_host)
    album = _host_album(python_host)
    _pair(rust_shell, python_host)
    _assign_to_rust(python_host, rust_shell)
    python_host.agent.wait_for_fill()
    _fill_rust(rust_shell, python_host, mix)
    # Strand one track of an Album in the Rust bag: incomplete must not advertise or serve.
    stranded = rust_shell.data_dir / "blobs" / str(album.id)
    stranded.mkdir(parents=True)
    (stranded / album_track_filename(0, album.tracks[0])).write_bytes(b"only-one")

    url = _rust_url(python_host)
    with _python_client(python_host, tmp_path, url) as client:
        assert client.head(f"/api/files/{album.id}").status_code == 404
        assert client.get(f"/api/files/{album.id}/tracks/0").status_code == 404
        assert client.head(f"/api/files/{mix.id}").status_code == 200

    # No client cert: the handshake completes (pairing is open) but Files are 401.
    trust = _rust_cert_pem(rust_shell)
    ctx = ssl.create_default_context(cadata=trust)
    ctx.check_hostname = False
    with httpx.Client(verify=ctx, timeout=5.0) as anonymous:
        assert anonymous.head(f"{url}/api/files/{mix.id}").status_code == 401
        assert anonymous.get(f"{url}/api/files/{mix.id}").status_code == 401
        assert anonymous.head(f"{url}/api/covers/{mix.id}").status_code == 401
        assert anonymous.post(f"{url}/api/fill").status_code == 401

    # A Device whose cert is not pinned is refused, never served.
    stranger = DeviceAgent("stranger", data_dir=tmp_path / "stranger-bag")
    cert, key = write_tls_files(
        tmp_path / "stranger-tls", cert_pem=stranger.tls_cert_pem, key_pem=stranger.tls_key_pem
    )
    with mtls_httpx_client(
        trust_pem=trust, client_cert=cert, client_key=key, timeout=5.0, base_url=url
    ) as client:
        try:
            assert client.get(f"/api/files/{mix.id}").status_code == 401
        except (httpx.TransportError, ssl.SSLError):
            pass


def _rust_cert_pem(shell: RustShell) -> str:
    conn = sqlite3.connect(str(shell.data_dir / "tunebag.sqlite"))
    try:
        (pem,) = conn.execute("SELECT value FROM meta WHERE key = 'tls_cert_pem'").fetchone()
        return pem
    finally:
        conn.close()


def test_python_fill_nudge_makes_the_rust_shell_fill(
    rust_shell: RustShell, python_host: LivePythonPeer, tmp_path: Path
) -> None:
    intent_id, mix = _paired_with_assigned_mix(rust_shell, python_host)
    # Rust has the Assignment but never asked for a fill.
    python_host.agent.sync(fill=False)
    url = _rust_url(python_host)
    rust_shell.invoke("syncCatalog")
    _wait_for(lambda: _cached(rust_shell, mix.id), "sync-triggered fill")
    (rust_shell.data_dir / "blobs" / str(mix.id)).unlink()
    assert not _cached(rust_shell, mix.id)

    with _python_client(python_host, tmp_path, url) as client:
        reply = client.post("/api/fill")
    assert reply.status_code == 200
    assert reply.json()["ok"] is True
    _wait_for(lambda: _cached(rust_shell, mix.id), "nudged fill")


def test_python_sync_nudge_kicks_rust_cache_fill(
    rust_shell: RustShell, python_host: LivePythonPeer, tmp_path: Path
) -> None:
    """POST /api/sync pulls then request_fill (Python peer_sync parity for remote Played)."""
    _intent_id, mix = _paired_with_assigned_mix(rust_shell, python_host)
    rust_shell.invoke("syncCatalog")
    _wait_for(lambda: _cached(rust_shell, mix.id), "initial fill")
    (rust_shell.data_dir / "blobs" / str(mix.id)).unlink()
    assert not _cached(rust_shell, mix.id)

    url = _rust_url(python_host)
    with _python_client(python_host, tmp_path, url) as client:
        reply = client.post("/api/sync")
    assert reply.status_code == 200
    assert reply.json()["ok"] is True
    _wait_for(lambda: _cached(rust_shell, mix.id), "sync-nudge fill")
    _wait_for(
        lambda: not rust_shell.invoke("cacheSnapshot")["fill_in_progress"], "fill end"
    )


def test_covers_are_pulled_from_the_peer_and_served_to_it(
    rust_shell: RustShell, python_host: LivePythonPeer, tmp_path: Path
) -> None:
    intent_id, mix = _paired_with_assigned_mix(rust_shell, python_host)
    png = b"\x89PNG\r\n\x1a\n" + b"cover" * 20
    python_host.agent._covers.put(mix.id, png)
    assert rust_shell.invoke("coverPath", mixId=str(mix.id)) == {"path": None}

    rust_shell.invoke("syncCatalog")
    path = _wait_for(lambda: rust_shell.invoke("coverPath", mixId=str(mix.id))["path"], "cover")
    assert Path(path).read_bytes() == png
    assert _mixes(rust_shell.invoke("cacheSnapshot"))[str(mix.id)]["has_cover"] is True

    with _python_client(python_host, tmp_path, _rust_url(python_host)) as client:
        assert client.head(f"/api/covers/{mix.id}").status_code == 200
        got = client.get(f"/api/covers/{mix.id}")
        assert (got.status_code, got.content) == (200, png)
        assert got.headers["content-type"] == "image/png"
        assert client.head(f"/api/covers/{new_id()}").status_code == 404
