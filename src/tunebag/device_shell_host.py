"""In-process Device core bootstrap for the Flutter Shell (no UI listener)."""

from __future__ import annotations

import logging
import os
import threading
from dataclasses import dataclass
from pathlib import Path
from typing import TYPE_CHECKING, Any
from uuid import UUID

from tunebag.agent import DeviceAgent
from tunebag.device_core_api import DeviceCoreApi
from tunebag.discovery import (
    DISCOVERY_REFRESH_SECONDS,
    LanDiscovery,
    MdnsLanDiscovery,
    NullLanDiscovery,
)
from tunebag.player import NullPlayer
from tunebag.source import Source
from tunebag.ytdlp_fetch import YtdlpCookies

if TYPE_CHECKING:
    import uvicorn

logger = logging.getLogger(__name__)

_SKIP_BACKGROUND_ENV = "TUNEBAG_SHELL_SKIP_BACKGROUND"


def _skip_background_services() -> bool:
    return os.environ.get(_SKIP_BACKGROUND_ENV, "").strip() in ("1", "true", "yes")


@dataclass
class ShellHostSession:
    """One running Shell host: core API plus background service handles."""

    api: DeviceCoreApi
    data_dir: Path
    discovery: LanDiscovery
    _stop: threading.Event
    _peer_server: uvicorn.Server | None = None


def _start_discovery_ticker(agent: DeviceAgent, stop: threading.Event) -> None:
    def _loop() -> None:
        while not stop.wait(DISCOVERY_REFRESH_SECONDS):
            try:
                agent.tick_discovery()
            except Exception:
                logger.debug("discovery tick failed", exc_info=True)

    threading.Thread(target=_loop, name="tunebag-discovery", daemon=True).start()


def _run_peer_listener(
    *,
    agent: DeviceAgent,
    host: str,
    peer_port: int,
    stop: threading.Event,
) -> uvicorn.Server | None:
    """Serve Peer HTTPS in a background thread; return server for graceful stop."""
    if peer_port <= 0:
        return None

    import uvicorn

    from tunebag.device_tls import write_tls_files
    from tunebag.peer_mtls import (
        build_peer_server_ssl_context,
        install_uvicorn_client_cert_scope,
    )
    from tunebag.web import create_peer_app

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
        port=peer_port,
        ssl_certfile=str(cert_path),
        ssl_keyfile=str(key_path),
        ssl_context_factory=lambda _cfg, _default: ssl_ctx,
        log_level="info",
    )
    server = uvicorn.Server(config)

    def _serve() -> None:
        try:
            server.run()
        finally:
            stop.set()

    threading.Thread(target=_serve, name="tunebag-peer-listener", daemon=True).start()
    return server


def start_shell_host(
    *,
    name: str,
    data_dir: Path,
    peer_host: str = "127.0.0.1",
    peer_port: int | None = None,
    priority: int = 100,
    source: Source | None = None,
    origin_fetch: bool = True,
    cookies: YtdlpCookies | None = None,
    ui_port: int = 8787,
    discovery: LanDiscovery | None = None,
) -> ShellHostSession:
    """Boot Device core like ``serve`` but without the companion UI listener."""
    data_dir = data_dir.resolve()
    data_dir.mkdir(parents=True, exist_ok=True)
    effective_peer_port = peer_port if peer_port is not None else ui_port + 1
    ui_url = f"http://{peer_host}:{ui_port}"
    peer_url = f"https://{peer_host}:{effective_peer_port}"
    skip_background = _skip_background_services()
    if discovery is None:
        discovery = NullLanDiscovery() if skip_background else MdnsLanDiscovery()
    agent = DeviceAgent(
        name,
        priority=priority,
        base_url=peer_url,
        ui_url=ui_url,
        data_dir=data_dir,
        discovery=discovery,
        source=source,
        player=NullPlayer(),
        cookies=cookies,
        origin_fetch=origin_fetch,
    )
    if agent.seed_default_intents_if_empty():
        logger.info(
            "seeded Explore intent for Shell host %r at %s", name, data_dir
        )
    agent.request_fill()
    stop = threading.Event()
    peer_server: uvicorn.Server | None = None
    if not skip_background:
        _start_discovery_ticker(agent, stop)
        peer_server = _run_peer_listener(
            agent=agent,
            host=peer_host,
            peer_port=effective_peer_port,
            stop=stop,
        )
    api = DeviceCoreApi.from_agent(agent)
    session = ShellHostSession(
        api=api,
        data_dir=data_dir,
        discovery=discovery,
        _stop=stop,
        _peer_server=peer_server,
    )
    logger.info(
        "Shell host started name=%r device_id=%s data_dir=%s peer_url=%s",
        name,
        api.device_id,
        data_dir,
        peer_url,
    )
    return session


def stop_shell_host(session: ShellHostSession) -> None:
    """Tear down discovery, peer listener, and agent (app quit path)."""
    session._stop.set()
    try:
        session.discovery.withdraw()
    except Exception:
        logger.debug("discovery withdraw failed", exc_info=True)
    server = session._peer_server
    if server is not None:
        server.should_exit = True
    session.api._agent.shutdown()
    logger.info("Shell host stopped for %s", session.data_dir)


_active_bridge_session: ShellHostSession | None = None


def bridge_start(
    name: str,
    data_dir: str | None = None,
    *,
    peer_host: str = "127.0.0.1",
    peer_port: int | None = None,
) -> dict[str, str]:
    """MethodChannel / embed entry: idempotent start, returns device metadata."""
    global _active_bridge_session
    from tunebag.cli import default_data_dir

    path = Path(data_dir).expanduser() if data_dir else default_data_dir(name)
    if _active_bridge_session is not None:
        return {
            "deviceId": str(_active_bridge_session.api.device_id),
            "dataDir": str(_active_bridge_session.data_dir),
        }
    _active_bridge_session = start_shell_host(
        name=name,
        data_dir=path,
        peer_host=peer_host,
        peer_port=peer_port,
    )
    return {
        "deviceId": str(_active_bridge_session.api.device_id),
        "dataDir": str(_active_bridge_session.data_dir),
    }


def bridge_stop() -> None:
    """MethodChannel / embed entry: tear down the singleton host session."""
    global _active_bridge_session
    if _active_bridge_session is None:
        return
    stop_shell_host(_active_bridge_session)
    _active_bridge_session = None


def bridge_ping() -> bool:
    return _active_bridge_session is not None


def _reset_bridge_for_tests() -> None:
    """Test-only: clear singleton without full teardown."""
    global _active_bridge_session
    _active_bridge_session = None


def _bridge_api() -> DeviceCoreApi:
    if _active_bridge_session is None:
        raise RuntimeError("shell host not started")
    return _active_bridge_session.api


def bridge_invoke(method: str, args: dict[str, Any] | None = None) -> Any:
    """MethodChannel dispatch: JSON-serializable args in/out, no HTTP product path."""
    payload = args or {}
    api = _bridge_api()
    name = method.strip()
    if name == "peersSnapshot":
        return api.peers_snapshot()
    if name == "refreshDiscovery":
        return api.refresh_discovery()
    if name == "unpair":
        device_id = UUID(str(payload["deviceId"]))
        return api.unpair(device_id)
    if name == "pairSessionStart":
        return api.start_pairing_session()
    if name == "pairSessionStatus":
        return api.pairing_session_status(
            include_pin=bool(payload.get("includePin", False))
        )
    if name == "pairSessionJoin":
        return api.join_pairing_session(
            pin=str(payload["pin"]),
            peer_url=payload.get("peerUrl"),
            session_id=payload.get("sessionId"),
        )
    if name == "pairSessionConfirm":
        return api.confirm_pairing_session()
    if name == "pairSessionRefresh":
        return api.refresh_pairing_session_trust()
    if name == "pairSessionCancel":
        return api.cancel_pairing_session()
    if name == "syncCatalog":
        api.sync_catalog()
        return {"ok": True}
    if name == "requestFill":
        kwargs: dict[str, Any] = {}
        if payload.get("overrideAllIntents"):
            kwargs["override_all_intents"] = True
        if payload.get("overrideIntentId") is not None:
            kwargs["override_intent_id"] = UUID(str(payload["overrideIntentId"]))
        scheduled = api.request_fill(**kwargs)
        return {"ok": True, "scheduled": scheduled}
    if name == "cacheSnapshot":
        return api.cache_snapshot()
    if name == "cacheSupplyHeadline":
        return api.cache_supply_headline()
    if name == "capabilities":
        caps = api.capabilities()
        return {"origin_fetch": caps.origin_fetch}
    if name == "isMetered":
        return {"metered": api.is_metered()}
    raise ValueError(f"unknown bridge method: {method!r}")