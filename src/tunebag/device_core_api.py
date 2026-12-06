"""In-process Device core API for the Flutter Shell (ADR-0013).

Stable surface for playable paths, capability flags, and playback signal reports
without the companion UI listener. ``tunebag serve`` keeps using ``DeviceAgent``
directly with subprocess playback.
"""

from __future__ import annotations

from collections.abc import Callable, Sequence
from dataclasses import dataclass
from datetime import datetime
from pathlib import Path
from typing import Any
from uuid import UUID

from tunebag.agent import DeviceAgent
from tunebag.domain import Intent, Mix, Playhead
from tunebag.events import Event
from tunebag.pairing import fingerprint_from_key
from tunebag.player import NullPlayer
from tunebag.source import Source


@dataclass(frozen=True)
class DeviceCapabilities:
    origin_fetch: bool


@dataclass(frozen=True)
class PlayablePath:
    path: Path
    start_seconds: float


@dataclass(frozen=True)
class PlayableNotReady:
    reason: str


PlayableResult = PlayablePath | PlayableNotReady


@dataclass
class DeviceCoreApi:
    """Shell ↔ domain seam; owns one ``DeviceAgent`` with ``NullPlayer``."""

    _agent: DeviceAgent

    @classmethod
    def from_data_dir(
        cls,
        name: str,
        data_dir: Path,
        *,
        priority: int = 100,
        source: Source | None = None,
        clock: Callable[[], datetime] | None = None,
        origin_fetch: bool = True,
    ) -> DeviceCoreApi:
        agent = DeviceAgent(
            name,
            priority=priority,
            source=source,
            data_dir=data_dir,
            player=NullPlayer(),
            clock=clock,
            origin_fetch=origin_fetch,
        )
        return cls(_agent=agent)

    @classmethod
    def from_agent(cls, agent: DeviceAgent) -> DeviceCoreApi:
        """Wrap a fully configured agent (Shell host bootstrap)."""
        player = getattr(agent, "_player", None)
        if not isinstance(player, NullPlayer):
            raise TypeError("DeviceCoreApi requires NullPlayer on the agent")
        return cls(_agent=agent)

    @property
    def catalog(self):
        return self._agent.catalog

    @property
    def device_id(self) -> UUID:
        return self._agent.device_id

    def capabilities(self) -> DeviceCapabilities:
        return DeviceCapabilities(origin_fetch=self._agent.origin_fetch_enabled())

    def intents(self) -> Sequence[Intent]:
        return self._agent.intents()

    def add_mix(self, *args: Any, **kwargs: Any) -> Mix:
        return self._agent.add_mix(*args, **kwargs)

    def rate_mix(self, *args: Any, **kwargs: Any) -> None:
        return self._agent.rate_mix(*args, **kwargs)

    def create_intent(self, *args: Any, **kwargs: Any) -> Intent:
        return self._agent.create_intent(*args, **kwargs)

    def fill_caches(self, *args: Any, **kwargs: Any) -> int:
        return self._agent.fill_caches(*args, **kwargs)

    def connect(self, other: DeviceCoreApi | DeviceAgent) -> None:
        peer = other._agent if isinstance(other, DeviceCoreApi) else other
        self._agent.connect(peer)

    def pair(self, payload: dict[str, Any]) -> None:
        self._agent.pair(payload)

    def pairing_payload(self) -> dict[str, Any]:
        return self._agent.pairing_payload()

    def wait_for_sync(self, *args: Any, **kwargs: Any) -> None:
        self._agent.wait_for_sync(*args, **kwargs)

    def sync(self, *args: Any, **kwargs: Any) -> None:
        self._agent.sync(*args, **kwargs)

    def wait_for_fill(self, *args: Any, **kwargs: Any) -> None:
        self._agent.wait_for_fill(*args, **kwargs)

    def export_events(self) -> list[Event]:
        return self._agent.export_events()

    def playable_path(
        self,
        intent_id: UUID,
        mix_id: UUID,
        *,
        timeline_seconds: float | None = None,
    ) -> PlayableResult:
        try:
            path, start = self._agent.playable_local_path(
                intent_id,
                mix_id,
                timeline_seconds=timeline_seconds,
            )
        except (KeyError, ValueError, FileNotFoundError) as exc:
            return PlayableNotReady(reason=str(exc))
        return PlayablePath(path=path, start_seconds=start)

    def begin_transport(self, intent_id: UUID, mix_id: UUID | None = None) -> Mix:
        return self._agent.begin_shell_transport(intent_id, mix_id=mix_id)

    def report_playhead(self, position_seconds: float) -> Playhead:
        return self._agent.report_playhead(position_seconds)

    def report_release_end(self) -> None:
        self._agent.report_shell_release_end()

    def skip(self, intent_id: UUID | None = None) -> Mix:
        return self._agent.skip(intent_id)

    def mark_played(self, mix_id: UUID | None = None) -> Mix:
        return self._agent.mark_played(mix_id)

    def commit_pending_skips(self) -> list[UUID]:
        return self._agent.commit_pending_skips()

    def peers_snapshot(self) -> dict[str, Any]:
        return {
            "peers": [
                {
                    "id": str(peer.id),
                    "name": peer.name,
                    "public_key_pem": peer.public_key_pem,
                    "priority": peer.priority,
                    "fingerprint": fingerprint_from_key(peer.public_key_pem)
                    if peer.public_key_pem
                    else None,
                }
                for peer in self._agent.peers()
            ],
            "candidates": self._agent.pair_candidates(),
        }

    def refresh_discovery(self) -> dict[str, Any]:
        self._agent.refresh_discovery()
        return self.peers_snapshot()

    def unpair(self, device_id: UUID) -> dict[str, Any]:
        self._agent.unpair(device_id)
        return self.peers_snapshot()

    def start_pairing_session(self) -> dict[str, Any]:
        return self._agent.start_pairing_session()

    def pairing_session_status(self, *, include_pin: bool = False) -> dict[str, Any]:
        return self._agent.pairing_session_status(include_pin=include_pin)

    def join_pairing_session(
        self,
        *,
        pin: str,
        peer_url: str | None = None,
        session_id: str | None = None,
        host: DeviceCoreApi | None = None,
    ) -> dict[str, Any]:
        return self._agent.join_pairing_session(
            pin=pin,
            host_agent=host._agent if host is not None else None,
            peer_url=peer_url,
            session_id=session_id,
        )

    def confirm_pairing_session(self) -> dict[str, Any]:
        peer = self._agent.confirm_pairing_session()
        if peer is None:
            peer = self._agent.refresh_pairing_session_trust()
        status = self._agent.pairing_session_status()
        return {
            "ok": True,
            "complete": status.get("state") == "complete",
            "waiting": peer is None and status.get("state") == "pending_confirm",
            "peer": {"id": str(peer.id), "name": peer.name} if peer else None,
            "session": status,
        }

    def refresh_pairing_session_trust(self) -> dict[str, Any]:
        peer = self._agent.refresh_pairing_session_trust()
        status = self._agent.pairing_session_status()
        return {
            "ok": True,
            "complete": status.get("state") == "complete",
            "peer": {"id": str(peer.id), "name": peer.name} if peer else None,
            "session": status,
        }

    def cancel_pairing_session(self) -> dict[str, Any]:
        return self._agent.cancel_pairing_session()

    def sync_catalog(self, *, fill: bool = False) -> None:
        """Companion Sync: pull catalog then kick cache fill."""
        self._agent.sync(fill=fill)
        if not fill:
            self._agent.request_fill()

    def request_fill(self, *args: Any, **kwargs: Any) -> bool:
        return self._agent.request_fill(*args, **kwargs)

    @property
    def fill_in_progress(self) -> bool:
        return self._agent.fill_in_progress

    @property
    def sync_in_progress(self) -> bool:
        return self._agent.sync_in_progress

    def is_metered(self) -> bool:
        return self._agent.is_metered()

    def cache_snapshot(self) -> dict[str, Any]:
        agent = self._agent
        downloading = agent.downloading_mix_id
        downloads = [
            {
                "mix_id": str(entry["mix_id"]),
                "downloaded_bytes": int(entry["downloaded_bytes"]),
                "total_bytes": entry["total_bytes"],
            }
            for entry in agent.downloads_in_progress
        ]
        groups: list[dict[str, Any]] = []
        for group in agent.cache_groups():
            group_id = group["id"]
            groups.append(
                {
                    "id": None if group_id is None else str(group_id),
                    "name": group["name"],
                    "overview": group["overview"],
                    "mixes": [
                        {
                            "id": str(mix["id"]),
                            "artist": mix["artist"],
                            "artist_url": mix.get("artist_url"),
                            "title": mix["title"],
                            "url": mix.get("url"),
                            "duration_seconds": mix["duration_seconds"],
                            "release_year": mix.get("release_year"),
                            "status": mix["status"],
                            "platform": mix["platform"],
                            "has_cover": bool(mix.get("has_cover")),
                            **(
                                {"size_bytes": mix["size_bytes"]}
                                if "size_bytes" in mix
                                else {}
                            ),
                            **(
                                {
                                    "downloaded_bytes": mix["downloaded_bytes"],
                                    "total_bytes": mix["total_bytes"],
                                }
                                if mix["status"] == "loading"
                                and "downloaded_bytes" in mix
                                else {}
                            ),
                            **(
                                {"cache_error": mix["cache_error"]}
                                if mix.get("cache_error")
                                else {}
                            ),
                        }
                        for mix in group["mixes"]
                    ],
                }
            )
        return {
            "groups": groups,
            "cache_summary": agent.cache_summary(),
            "downloading_mix_id": None
            if downloading is None
            else str(downloading),
            "downloads": downloads,
            "fill_in_progress": agent.fill_in_progress,
        }

    def cache_supply_headline(self) -> dict[str, Any]:
        agent = self._agent
        if agent.fill_in_progress:
            return {
                "kind": "filling",
                "message": "Filling cache for assigned mixes…",
            }

        groups = agent.cache_groups()
        pending_count = sum(
            1
            for group in groups
            for mix in group["mixes"]
            if mix["status"] == "pending"
        )
        if not agent.intents():
            return {
                "kind": "empty",
                "message": "Create an Intent and assign listening hours, or tap Fill.",
            }
        if pending_count == 0:
            return {
                "kind": "ready",
                "message": "Assigned mixes are cached on this Device.",
            }

        trusted = len(agent.peers())
        origin_on = agent.origin_fetch_enabled()
        if agent.live_peers_reachable():
            return {
                "kind": "origin" if origin_on else "peer_fill",
                "message": "Packing from Peers"
                + (" or origin…" if origin_on else "…"),
            }
        if trusted > 0:
            peer_name = next((p.name for p in agent.peers()), None)
            detail = f" ({peer_name})" if peer_name else ""
            return {
                "kind": "waiting_for_peer",
                "message": f"Waiting for Peer{detail} — connect to fill shared mixes.",
            }
        if origin_on:
            return {
                "kind": "origin",
                "message": "Can pack from origin when assigned — or pair to share a bag.",
            }
        return {
            "kind": "origin_unavailable",
            "message": "Origin unavailable — pair with a full Peer to fill.",
        }