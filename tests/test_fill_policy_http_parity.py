"""Issue 04 (peer-cache-file-share): fill policy parity for HTTPS Peers."""

from __future__ import annotations

import socket
import threading
import time
from pathlib import Path
from uuid import UUID

import uvicorn

from tunebag.agent import DeviceAgent
from tunebag.device_tls import write_tls_files
from tunebag.domain import Platform, Stars
from tunebag.peer_mtls import (
    build_peer_server_ssl_context,
    install_uvicorn_client_cert_scope,
)
from tunebag.source import FakeSource
from tunebag.web import create_peer_app


def _free_port() -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as sock:
        sock.bind(("127.0.0.1", 0))
        return int(sock.getsockname()[1])


def _wait_listening(host: str, port: int, *, timeout: float = 5.0) -> None:
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        try:
            with socket.create_connection((host, port), timeout=0.2):
                return
        except OSError:
            time.sleep(0.05)
    raise TimeoutError(f"{host}:{port} did not accept connections")


def _start_peer_listener(
    agent: DeviceAgent, host: str, port: int
) -> tuple[uvicorn.Server, threading.Thread]:
    install_uvicorn_client_cert_scope()
    cert_path, key_path = write_tls_files(
        agent.data_dir / "tls",
        cert_pem=agent.tls_cert_pem,
        key_pem=agent.tls_key_pem,
    )
    trusted = [peer.tls_cert_pem for peer in agent.peers() if peer.tls_cert_pem]
    ssl_ctx = build_peer_server_ssl_context(
        cert_file=cert_path,
        key_file=key_path,
        trusted_client_pems=trusted,
    )
    agent.bind_peer_ssl_context(ssl_ctx)
    config = uvicorn.Config(
        create_peer_app(agent),
        host=host,
        port=port,
        ssl_certfile=str(cert_path),
        ssl_keyfile=str(key_path),
        ssl_context_factory=lambda _cfg, _default: ssl_ctx,
        log_level="warning",
    )
    server = uvicorn.Server(config)
    thread = threading.Thread(target=server.run, daemon=True)
    thread.start()
    _wait_listening(host, port)
    return server, thread


def _stop_server(server: uvicorn.Server, thread: threading.Thread) -> None:
    server.should_exit = True
    thread.join(timeout=5)


def _add_mix(
    agent: DeviceAgent,
    source: FakeSource,
    *,
    title: str,
    platform_id: str,
) -> UUID:
    url = f"https://example.com/{platform_id}"
    source.bytes_by_url[url] = f"audio:{platform_id}".encode()
    mix = agent.add_mix(
        title=title,
        url=url,
        duration_seconds=3600,
        platform=Platform.SOUNDCLOUD,
        platform_id=platform_id,
        artist_name="DJ Example",
    )
    agent.rate_mix(mix.id, Stars.FIVE)
    return mix.id


def test_https_peers_shared_origin_once_then_peer_copy_and_nudge(
    tmp_path: Path,
) -> None:
    """Two serve processes: preferred origin once; waiting Peer copies + fill nudge."""
    host = "127.0.0.1"
    laptop_port = _free_port()
    phone_port = _free_port()
    laptop_url = f"https://{host}:{laptop_port}"
    phone_url = f"https://{host}:{phone_port}"
    source = FakeSource()
    laptop = DeviceAgent(
        "laptop",
        priority=1,
        source=source,
        data_dir=tmp_path / "laptop",
        base_url=laptop_url,
    )
    phone = DeviceAgent(
        "phone",
        priority=10,
        source=source,
        data_dir=tmp_path / "phone",
        base_url=phone_url,
    )
    # Pair in-proc, then meet only over HTTPS Locators (no connect()).
    laptop.connect(phone)
    phone.pair(laptop.pairing_payload())
    laptop.disconnect(phone)
    laptop.remember_peer_url(phone.device_id, phone_url)
    phone.remember_peer_url(laptop.device_id, laptop_url)

    laptop_server, laptop_thread = _start_peer_listener(laptop, host, laptop_port)
    phone_server, phone_thread = _start_peer_listener(phone, host, phone_port)
    try:
        first = _add_mix(laptop, source, title="First", platform_id="http-first")
        second = _add_mix(laptop, source, title="Second", platform_id="http-second")
        intent = laptop.create_intent(
            "HTTPS fill",
            seed=1,
            device_hours=[
                (phone.device_id, 7200),
                (laptop.device_id, 7200),
            ],
        )
        # Catalog + auto-sync over mTLS; drain auto-fill then clear for a controlled pass.
        deadline = time.monotonic() + 8.0
        while time.monotonic() < deadline:
            if intent.id in {i.id for i in phone.intents()}:
                break
            time.sleep(0.1)
        assert intent.id in {i.id for i in phone.intents()}
        laptop.wait_for_fill()
        phone.wait_for_fill()
        for agent in (laptop, phone):
            for mix in list(agent.files()):
                agent.remove_local_file(mix.id)
        phone.sync(fill=False)
        phone.wait_for_fill()
        assert {m.id for m in phone.files()} == set()
        assert {m.id for m in laptop.files()} == set()

        first_url = laptop.catalog.mixes[first].url
        second_url = laptop.catalog.mixes[second].url
        calls_before = list(source.fetch_calls)

        # Preferred Peer is live over mTLS but still missing bytes → phone waits.
        phone.fill_caches()
        assert {m.id for m in phone.files()} == set()
        assert source.fetch_calls == calls_before

        # Laptop origin-fetches once and nudges phone; phone peer-copies.
        laptop.fill_caches()
        phone.wait_for_fill(timeout=10.0)

        assert {m.id for m in laptop.files()} == {first, second}
        assert {m.id for m in phone.files()} == {first, second}
        assert source.fetch_calls.count(first_url) == calls_before.count(first_url) + 1
        assert source.fetch_calls.count(second_url) == calls_before.count(second_url) + 1
        assignment = phone.assignment(intent.id)
        assert assignment is not None
        assert set(assignment.mix_ids) == {first, second}
    finally:
        _stop_server(laptop_server, laptop_thread)
        _stop_server(phone_server, phone_thread)
