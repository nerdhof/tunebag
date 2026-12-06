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

    def pause(self, position_seconds: float | None = None) -> None:
        self._agent.pause(position_seconds=position_seconds)

    def seek(self, position_seconds: float) -> Playhead:
        return self._agent.seek(position_seconds)

    def stop(self, position_seconds: float | None = None) -> None:
        self._agent.stop(position_seconds=position_seconds)

    def playlog(
        self,
        intent_id: UUID,
        *,
        past_limit: int | None = None,
        upcoming_limit: int | None = None,
    ) -> dict[str, Any]:
        kwargs: dict[str, Any] = {}
        if past_limit is not None:
            kwargs["past_limit"] = past_limit
        if upcoming_limit is not None:
            kwargs["upcoming_limit"] = upcoming_limit
        return self._agent.playlog(intent_id, **kwargs)

    def playing_intent_id(self) -> UUID | None:
        return self._agent.playing_intent_id()

    def player_state(self, intent_id: UUID | None = None) -> dict[str, Any]:
        """Chrome snapshot aligned with companion ``/api/player`` (no HTTP)."""
        from tunebag.domain import ReleaseKind
        from tunebag.title_display import display_title

        agent = self._agent
        resolved = intent_id
        if resolved is None:
            resolved = agent.playing_intent_id()
        if resolved is None:
            intents = agent.intents()
            resolved = intents[0].id if intents else None
        live_current = agent.current_mix()
        if resolved is not None:
            current = agent.player_display_mix_id(resolved)
        else:
            current = live_current
        mix = agent.mix(current) if current is not None else None
        artist_name = None
        artist_url = None
        if mix is not None:
            artist = agent.catalog.artists.get(mix.artist_id)
            artist_name = artist.name if artist is not None else "Unknown"
            artist_url = artist.url if artist is not None else None
        tracks: list[dict[str, Any]] = []
        if mix is not None and mix.kind is ReleaseKind.ALBUM and mix.tracks:
            tracks = [
                {
                    "title": display_title(track.title, artist=artist_name),
                    "duration_seconds": int(track.duration_seconds),
                }
                for track in mix.tracks
            ]
        if live_current is not None and agent._playback.playing:
            position_seconds = float(agent._playback.live_position(mix))
        elif current is not None:
            head = agent.catalog.playheads.get(current)
            position_seconds = (
                float(head.position_seconds) if head is not None else 0.0
            )
        else:
            position_seconds = 0.0
        return {
            "playing": agent._playback.playing,
            "intent_id": (
                str(agent.playing_intent_id())
                if agent.playing_intent_id() is not None
                else None
            ),
            "current_mix_id": str(current) if current is not None else None,
            "artist": artist_name,
            "artist_url": artist_url,
            "platform": mix.platform.value if mix is not None else None,
            "url": mix.url if mix is not None else None,
            "title": (
                display_title(mix.title, artist=artist_name)
                if mix is not None
                else None
            ),
            "release_year": mix.release_year if mix is not None else None,
            "kind": mix.kind.value if mix is not None else None,
            "tracks": tracks,
            "duration_seconds": mix.duration_seconds if mix is not None else None,
            "size_bytes": (
                int(mix.size_bytes)
                if mix is not None and mix.size_bytes is not None
                else None
            ),
            "position_seconds": position_seconds,
            "stars": int(mix.stars) if mix is not None and mix.stars is not None else None,
            "tags": mix.tags if mix is not None else [],
            "played": mix.played if mix is not None else False,
            "rejected": mix.rejected if mix is not None else False,
            "rejected_at": (
                mix.rejected_at.isoformat()
                if mix is not None and mix.rejected_at is not None
                else None
            ),
            "has_cover": agent.has_cover(current) if current is not None else False,
        }

    def cover_path(self, mix_id: UUID) -> Path | None:
        from tunebag.cover_cache import cover_path

        path = cover_path(self._agent.data_dir, mix_id)
        return path if path.is_file() else None