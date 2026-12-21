"""In-process Device core bootstrap for the Flutter Shell (no UI listener)."""

from __future__ import annotations

import json
import logging
import os
import threading
from collections.abc import Callable
from dataclasses import dataclass, field
from pathlib import Path
from typing import TYPE_CHECKING, Any
from uuid import UUID

from tunebag.agent import DeviceAgent
from tunebag.device_core_api import DeviceCoreApi, PlayableNotReady, PlayablePath
from tunebag.discovery import (
    DISCOVERY_REFRESH_SECONDS,
    LanDiscovery,
    MdnsLanDiscovery,
    NullLanDiscovery,
)
from tunebag.player import NullPlayer
from tunebag.source import Source
from tunebag.ytdlp_fetch import YtdlpCookies, ytdlp_cookies_from_specs

if TYPE_CHECKING:
    import uvicorn

logger = logging.getLogger(__name__)

_SKIP_BACKGROUND_ENV = "TUNEBAG_SHELL_SKIP_BACKGROUND"
# Opt back into mDNS + peer HTTPS (can wedge the embed GIL with zeroconf/uvloop).
_ENABLE_BACKGROUND_ENV = "TUNEBAG_SHELL_ENABLE_BACKGROUND"
_COOKIES_ENV = "TUNEBAG_COOKIES"
_COOKIES_FROM_BROWSER_ENV = "TUNEBAG_COOKIES_FROM_BROWSER"


def _skip_background_services() -> bool:
    """Flutter embed defaults to skipping mDNS + peer listener.

    Those background threads contend for the CPython GIL with MethodChannel
    invokes and have wedged first-frame hub seeding (empty UI) and play/skip.
    Set ``TUNEBAG_SHELL_ENABLE_BACKGROUND=1`` to turn them back on, or
    ``TUNEBAG_SHELL_SKIP_BACKGROUND=0`` explicitly.
    """
    enable = os.environ.get(_ENABLE_BACKGROUND_ENV, "").strip().lower()
    if enable in ("1", "true", "yes"):
        return False
    skip = os.environ.get(_SKIP_BACKGROUND_ENV, "").strip().lower()
    if skip in ("0", "false", "no"):
        return False
    if skip in ("1", "true", "yes"):
        return True
    # Default for in-process Shell: no background services.
    return True

def ytdlp_cookies_for_shell(
    *,
    cookies: str | None = None,
    cookies_from_browser: str | None = None,
) -> YtdlpCookies | None:
    """Resolve YouTube cookies for Shell host start (kwargs, else env)."""
    cookiefile = cookies
    browser = cookies_from_browser
    if cookiefile is None and browser is None:
        cookiefile = os.environ.get(_COOKIES_ENV)
        browser = os.environ.get(_COOKIES_FROM_BROWSER_ENV)
    return ytdlp_cookies_from_specs(
        cookiefile=cookiefile,
        cookies_from_browser=browser,
    )


@dataclass
class ShellHostSession:
    """One running Shell host: core API plus background service handles."""

    api: DeviceCoreApi
    data_dir: Path
    discovery: LanDiscovery
    _stop: threading.Event
    _peer_server: uvicorn.Server | None = None
    _notice_unsubscribers: list[Callable[[], None]] = field(default_factory=list)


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
    # Force stdlib asyncio — uvloop's timer callbacks take the GIL from a
    # native thread and deadlock the embed MethodChannel host queue (play/skip
    # freeze) when fill/zeroconf also contend for the GIL.
    config = uvicorn.Config(
        create_peer_app(agent),
        host=host,
        port=peer_port,
        ssl_certfile=str(cert_path),
        ssl_keyfile=str(key_path),
        ssl_context_factory=lambda _cfg, _default: ssl_ctx,
        log_level="info",
        loop="asyncio",
        http="h11",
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
    peer_host: str | None = None,
    peer_port: int | None = None,
    priority: int = 100,
    source: Source | None = None,
    origin_fetch: bool = True,
    cookies: YtdlpCookies | None = None,
    ui_port: int = 8787,
    discovery: LanDiscovery | None = None,
    kick_fill: bool = True,
) -> ShellHostSession:
    """Boot Device core like ``serve`` but without the companion UI listener.

    ``kick_fill``: when True (default), start Cache fill immediately. The Flutter
    Shell passes False from ``bridge_start`` and kicks fill after the first frame
    so intent-folder / fill work cannot block first paint.

    Peer bind defaults to ``0.0.0.0`` (``TUNEBAG_PEER_BIND``); Locator URLs use
    ``TUNEBAG_PEER_HOST`` or the LAN address — same split as Rust ``PeerListenConfig``.
    Pass ``peer_host`` to force a single bind+advertise host (tests / loopback).
    """
    from tunebag.peer_listen import resolve_peer_listen

    data_dir = data_dir.resolve()
    data_dir.mkdir(parents=True, exist_ok=True)
    effective_peer_port = peer_port if peer_port is not None else ui_port + 1
    bind_host, advertise_host = resolve_peer_listen(host=peer_host)
    ui_url = f"http://{advertise_host}:{ui_port}"
    peer_url = f"https://{advertise_host}:{effective_peer_port}"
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
    if kick_fill:
        agent.request_fill()
    stop = threading.Event()
    peer_server: uvicorn.Server | None = None
    if not skip_background:
        _start_discovery_ticker(agent, stop)
        peer_server = _run_peer_listener(
            agent=agent,
            host=bind_host,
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
    _unsubscribe_notices(session)
    try:
        session.discovery.withdraw()
    except Exception:
        logger.debug("discovery withdraw failed", exc_info=True)
    server = session._peer_server
    if server is not None:
        server.should_exit = True
    session.api._agent.shutdown()
    logger.info("Shell host stopped for %s", session.data_dir)


def _unsubscribe_notices(session: ShellHostSession) -> None:
    unsubscribers, session._notice_unsubscribers = session._notice_unsubscribers, []
    for unsubscribe in unsubscribers:
        unsubscribe()


_active_bridge_session: ShellHostSession | None = None


def bridge_start(
    name: str,
    data_dir: str | None = None,
    *,
    peer_host: str | None = None,
    peer_port: int | None = None,
    origin_fetch: bool = True,
    cookies: str | None = None,
    cookies_from_browser: str | None = None,
) -> dict[str, str]:
    """MethodChannel / embed entry: idempotent start, returns device metadata.

    YouTube cookies: pass ``cookies`` / ``cookies_from_browser``, or set
    ``TUNEBAG_COOKIES`` / ``TUNEBAG_COOKIES_FROM_BROWSER`` in the process env
    before launch (Flutter Shell has no CLI flags of its own).
    """
    global _active_bridge_session
    from tunebag.cli import default_data_dir

    path = Path(data_dir).expanduser() if data_dir else default_data_dir(name)
    if _active_bridge_session is not None:
        return {
            "deviceId": str(_active_bridge_session.api.device_id),
            "dataDir": str(_active_bridge_session.data_dir),
        }
    cookie_cfg = ytdlp_cookies_for_shell(
        cookies=cookies,
        cookies_from_browser=cookies_from_browser,
    )
    _active_bridge_session = start_shell_host(
        name=name,
        data_dir=path,
        peer_host=peer_host,
        peer_port=peer_port,
        origin_fetch=origin_fetch,
        cookies=cookie_cfg,
        # Shell paints first; Dart kicks fill after the first frame.
        kick_fill=False,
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


def bridge_subscribe_notices(
    callback: Callable[[str], None],
) -> Callable[[], None]:
    """Host→Dart push seam: coalesced section ids from ``ViewNoticeBus``.

    ``callback`` gets a JSON string ``{"section": "<id>"}`` per notice (ids
    only; never Catalog or Event payloads). It runs on the thread that mutated
    state, so a native EventChannel must hop to the platform thread. Pull
    ``bridge_invoke`` snapshots after a push. Subscriptions end on
    ``bridge_stop``; the returned callable unsubscribes earlier.
    """
    session = _active_bridge_session
    if session is None:
        raise RuntimeError("device core bridge not started")

    def on_section(section: str) -> None:
        callback(json.dumps({"section": section}))

    unsubscribe = session.api.subscribe_section_ids(on_section)
    session._notice_unsubscribers.append(unsubscribe)
    return unsubscribe


def bridge_ping() -> bool:
    return _active_bridge_session is not None


def _reset_bridge_for_tests() -> None:
    """Test-only: clear singleton without full teardown."""
    global _active_bridge_session
    _active_bridge_session = None


def _require_bridge_api() -> DeviceCoreApi:
    if _active_bridge_session is None:
        raise RuntimeError("device core bridge not started")
    return _active_bridge_session.api


def _json_ready(value: Any) -> Any:
    if isinstance(value, UUID):
        return str(value)
    if isinstance(value, Path):
        return str(value)
    if isinstance(value, dict):
        return {str(k): _json_ready(v) for k, v in value.items()}
    if isinstance(value, (list, tuple)):
        return [_json_ready(v) for v in value]
    return value


def bridge_invoke(method: str, args: dict[str, Any] | None = None) -> Any:
    """MethodChannel dispatch: JSON-serializable args in/out, no HTTP product path."""
    payload = args or {}
    api = _require_bridge_api()
    name = method.strip()
    match name:
        case "intents":
            return [
                {"id": str(i.id), "name": i.name} for i in api.intents()
            ]
        case "playlog":
            intent_id = UUID(str(payload["intentId"]))
            return _json_ready(api.playlog(intent_id))
        case "playerState":
            intent_id = payload.get("intentId")
            return _json_ready(
                api.player_state(UUID(str(intent_id)) if intent_id else None)
            )
        case "beginTransport":
            intent_id = UUID(str(payload["intentId"]))
            mix_id = payload.get("mixId")
            mix = api.begin_transport(
                intent_id,
                mix_id=UUID(str(mix_id)) if mix_id else None,
            )
            return {"mixId": str(mix.id)}
        case "playablePath":
            intent_id = UUID(str(payload["intentId"]))
            mix_id = UUID(str(payload["mixId"]))
            timeline = payload.get("timelineSeconds")
            result = api.playable_path(
                intent_id,
                mix_id,
                timeline_seconds=float(timeline) if timeline is not None else None,
            )
            if isinstance(result, PlayableNotReady):
                return {"ready": False, "reason": result.reason}
            return {
                "ready": True,
                "path": str(result.path),
                "startSeconds": result.start_seconds,
                "timelineBaseSeconds": result.timeline_base_seconds,
            }
        case "reportPlayhead":
            head = api.report_playhead(float(payload["positionSeconds"]))
            return {"positionSeconds": float(head.position_seconds)}
        case "reportReleaseEnd":
            result = api.report_release_end()
            return {
                "outcome": result["outcome"],
                "mixId": result["mix_id"],
                "positionSeconds": float(result["position_seconds"]),
            }
        case "skip":
            intent_id = payload.get("intentId")
            mix = api.skip(
                UUID(str(intent_id)) if intent_id is not None else None
            )
            return {"mixId": str(mix.id)}
        case "pause":
            pos = payload.get("positionSeconds")
            api.pause(
                position_seconds=float(pos) if pos is not None else None
            )
            return {"ok": True}
        case "seek":
            head = api.seek(float(payload["positionSeconds"]))
            return {"positionSeconds": float(head.position_seconds)}
        case "stop":
            api.stop()
            return {"ok": True}
        case "commitPendingSkips":
            ids = api.commit_pending_skips()
            return {"mixIds": [str(mid) for mid in ids]}
        case "markPlayed":
            # Player Mark played (companion parity): no mixId, or the live
            # current, = Last heard + Played + next. Another mixId only marks.
            mix_id = UUID(str(payload["mixId"])) if payload.get("mixId") else None
            if mix_id is None or mix_id == api.current_mix_id():
                intent = payload.get("intentId")
                mix = api.mark_played_and_continue(
                    UUID(str(intent)) if intent else None
                )
            else:
                mix = api.mark_played(mix_id)
            return {"mixId": str(mix.id)}
        case "coverPath":
            mix_id = UUID(str(payload["mixId"]))
            path = api.cover_path(mix_id)
            return {"path": str(path) if path is not None else None}
        case "artistCoverPath":
            artist_id = UUID(str(payload["artistId"]))
            path = api.artist_cover_path(artist_id)
            return {"path": str(path) if path is not None else None}
        case "peersSnapshot":
            return api.peers_snapshot()
        case "refreshDiscovery":
            return api.refresh_discovery()
        case "unpair":
            device_id = UUID(str(payload["deviceId"]))
            return api.unpair(device_id)
        case "renameDevice":
            return api.rename_device(str(payload["name"]))
        case "pairSessionStart":
            return api.start_pairing_session()
        case "pairSessionStatus":
            return api.pairing_session_status(
                include_pin=bool(payload.get("includePin", False))
            )
        case "pairSessionJoin":
            return api.join_pairing_session(
                pin=str(payload["pin"]),
                peer_url=payload.get("peerUrl"),
                session_id=payload.get("sessionId"),
            )
        case "pairSessionConfirm":
            return api.confirm_pairing_session()
        case "pairSessionRefresh":
            return api.refresh_pairing_session_trust()
        case "pairSessionCancel":
            return api.cancel_pairing_session()
        case "syncCatalog":
            api.sync_catalog()
            return {"ok": True}
        case "requestFill":
            kwargs: dict[str, Any] = {}
            if payload.get("overrideAllIntents"):
                kwargs["override_all_intents"] = True
            if payload.get("overrideIntentId") is not None:
                kwargs["override_intent_id"] = UUID(str(payload["overrideIntentId"]))
            scheduled = api.request_fill(**kwargs)
            return {"ok": True, "scheduled": scheduled}
        case "cacheSnapshot":
            return api.cache_snapshot()
        case "cacheSupplyHeadline":
            return api.cache_supply_headline()
        case "capabilities":
            caps = api.capabilities()
            return {"origin_fetch": caps.origin_fetch}
        case "isMetered":
            return {"metered": api.is_metered()}
        case "setMetered":
            api.set_metered(bool(payload["metered"]))
            return {"ok": True, "metered": api.is_metered()}
        case "mixesSnapshot":
            return api.mixes_snapshot()
        case "artistsSnapshot":
            return api.artists_snapshot()
        case "artistsAdd":
            return api.add_artists(
                [str(u) for u in payload.get("urls", [])],
                min_duration_seconds=int(
                    payload.get("minDurationSeconds", 600)
                ),
            )
        case "artistsRefresh":
            raw_ids = payload.get("artistIds")
            artist_ids = (
                [UUID(str(i)) for i in raw_ids] if raw_ids is not None else None
            )
            return api.refresh_artists(
                artist_ids,
                min_duration_seconds=int(
                    payload.get("minDurationSeconds", 600)
                ),
            )
        case "artistDelete":
            return api.delete_artist(UUID(str(payload["artistId"])))
        case "mixMatchingIntents":
            return api.mix_matching_intents(UUID(str(payload["mixId"])))
        case "mixRate":
            return api.mix_rate(
                UUID(str(payload["mixId"])), int(payload["stars"])
            )
        case "mixReject":
            return api.mix_reject(UUID(str(payload["mixId"])))
        case "mixUnreject":
            return api.mix_unreject(UUID(str(payload["mixId"])))
        case "mixTag":
            return api.mix_add_tag(
                UUID(str(payload["mixId"])), str(payload["tag"])
            )
        case "mixUntag":
            return api.mix_remove_tag(
                UUID(str(payload["mixId"])), str(payload["tag"])
            )
        case "tagsSuggest":
            return api.tags_suggest(str(payload.get("query", "")))
        case "intentsSnapshot":
            return api.intents_snapshot()
        case "intentCreate":
            from tunebag.domain import Platform, StarDistribution

            dh_raw = payload.get("deviceHours") or []
            device_hours: list[Any] = []
            for entry in dh_raw:
                device_id = UUID(str(entry["deviceId"]))
                budget = int(entry["budgetSeconds"])
                exp = entry.get("expiresAt")
                if exp:
                    from datetime import datetime

                    device_hours.append(
                        (device_id, budget, datetime.fromisoformat(str(exp)))
                    )
                else:
                    device_hours.append((device_id, budget))
            platforms = payload.get("platforms")
            intent = api.intent_create(
                str(payload["name"]),
                tags=payload.get("tags"),
                artist_ids=(
                    [UUID(str(i)) for i in payload["artistIds"]]
                    if payload.get("artistIds")
                    else None
                ),
                platforms=(
                    [Platform(p) for p in platforms] if platforms else None
                ),
                distribution=(
                    StarDistribution.model_validate(payload["distribution"])
                    if payload.get("distribution")
                    else None
                ),
                seed=payload.get("seed"),
                device_hours=device_hours or None,
            )
            return intent
        case "intentUpdate":
            from tunebag.domain import Platform, StarDistribution

            intent_id = UUID(str(payload["intentId"]))
            fields: dict[str, Any] = {}
            if "name" in payload:
                fields["name"] = str(payload["name"])
            if "tags" in payload:
                fields["tags"] = payload["tags"]
            if "artistIds" in payload:
                fields["artist_ids"] = [
                    UUID(str(i)) for i in payload["artistIds"]
                ]
            if "platforms" in payload:
                fields["platforms"] = [
                    Platform(p) for p in payload["platforms"]
                ]
            if "distribution" in payload:
                fields["distribution"] = StarDistribution.model_validate(
                    payload["distribution"]
                )
            if "deviceHours" in payload:
                dh_raw = payload["deviceHours"] or []
                device_hours = []
                for entry in dh_raw:
                    device_id = UUID(str(entry["deviceId"]))
                    budget = int(entry["budgetSeconds"])
                    exp = entry.get("expiresAt")
                    if exp:
                        from datetime import datetime

                        device_hours.append(
                            (
                                device_id,
                                budget,
                                datetime.fromisoformat(str(exp)),
                            )
                        )
                    else:
                        device_hours.append((device_id, budget))
                fields["device_hours"] = device_hours
            return api.intent_update(intent_id, **fields)
        case "intentDelete":
            return api.intent_delete(UUID(str(payload["intentId"])))
        case "intentSetHours":
            from datetime import datetime

            exp = payload.get("expiresAt")
            return api.intent_set_device_hours(
                UUID(str(payload["intentId"])),
                UUID(str(payload["deviceId"])),
                int(payload["budgetSeconds"]),
                expires_at=(
                    datetime.fromisoformat(str(exp)) if exp is not None else None
                ),
            )
        case "intentRefreshSequence":
            return api.intent_refresh_sequence(
                UUID(str(payload["intentId"]))
            )
        case "intentSequence":
            return api.intent_sequence(UUID(str(payload["intentId"])))
        case "intentSequenceDrop":
            return api.intent_sequence_drop(
                UUID(str(payload["intentId"])),
                UUID(str(payload["mixId"])),
            )
        case "intentSequenceQueue":
            return api.intent_sequence_queue(
                UUID(str(payload["intentId"])),
                UUID(str(payload["mixId"])),
                str(payload["position"]),
            )
        case "activitySnapshot":
            return api.activity_snapshot()
        case "eventsPage":
            before = payload.get("beforeRowid")
            exclude = payload.get("excludeTypes")
            return api.events_page(
                limit=payload.get("limit"),
                before_rowid=None if before is None else int(before),
                exclude_types=(
                    None
                    if exclude is None
                    else [str(t) for t in exclude]
                ),
            )
        case _:
            raise ValueError(f"unknown bridge method: {method!r}")


def bridge_invoke_json(method: str, arguments_json: str | None = None) -> str:
    """Embed/Swift entry: JSON string in and out."""
    parsed = json.loads(arguments_json) if arguments_json else {}
    if not isinstance(parsed, dict):
        raise TypeError("arguments must be a JSON object")
    return json.dumps(_json_ready(bridge_invoke(method, parsed)))
