"""Shared peer-handle for in-proc and HTTPS Peers (fill policy).

Fill preferred-origin / supply / nudge talk to this seam instead of DeviceAgent
vs HTTP Locators separately. ``PeerBytes`` for ``ensure_complete`` comes from
``peer_bytes()``.
"""

from __future__ import annotations

from collections.abc import Callable
from typing import Any, Protocol
from uuid import UUID

from tunebag.http_peer_bytes import HttpPeerBytes
from tunebag.release_cache import PeerBytes


class PeerHandle(Protocol):
    """Live trusted Peer usable for Cache fill policy."""

    @property
    def device_id(self) -> UUID: ...

    @property
    def priority(self) -> int: ...

    @property
    def name(self) -> str: ...

    @property
    def live(self) -> bool: ...

    def has_release(self, mix_id: UUID) -> bool: ...

    def peer_bytes(self) -> PeerBytes: ...

    def has_cover(self, mix_id: UUID) -> bool: ...

    def cover_bytes(self, mix_id: UUID) -> bytes | None: ...

    def request_fill(self) -> None: ...


class InProcPeerHandle:
    """In-process ``connect()`` Peer (tests / same-host demos)."""

    def __init__(self, agent: _InProcPeerAgent) -> None:
        self._agent = agent

    @property
    def device_id(self) -> UUID:
        return self._agent.device_id

    @property
    def priority(self) -> int:
        return self._agent.device.priority

    @property
    def name(self) -> str:
        return self._agent.name

    @property
    def live(self) -> bool:
        return True

    def has_release(self, mix_id: UUID) -> bool:
        return self._agent._has_local_file(mix_id)

    def peer_bytes(self) -> PeerBytes:
        return self._agent

    def has_cover(self, mix_id: UUID) -> bool:
        return self._agent.has_local_cover(mix_id)

    def cover_bytes(self, mix_id: UUID) -> bytes | None:
        return self._agent.local_cover_bytes(mix_id)

    def request_fill(self) -> None:
        self._agent.request_fill()


class HttpPeerHandle:
    """HTTPS Peer meet: HEAD probe, ``HttpPeerBytes``, authenticated fill nudge.

    ``client_factory`` must return an mTLS client whose ``base_url`` is the Peer
    listener root (so ``HttpPeerBytes`` can use relative ``/api/files/...`` paths).
    Only constructed after a successful Peer meet, so ``live`` is True.
    """

    def __init__(
        self,
        *,
        device_id: UUID,
        priority: int,
        name: str,
        client_factory: Callable[[], Any],
        request_fill: Callable[[], None],
    ) -> None:
        self._device_id = device_id
        self._priority = priority
        self._name = name
        self._request_fill = request_fill
        self._bytes = HttpPeerBytes(name=name, client_factory=client_factory)

    @property
    def device_id(self) -> UUID:
        return self._device_id

    @property
    def priority(self) -> int:
        return self._priority

    @property
    def name(self) -> str:
        return self._name

    @property
    def live(self) -> bool:
        return True

    def has_release(self, mix_id: UUID) -> bool:
        return self._bytes.has_release(mix_id)

    def peer_bytes(self) -> PeerBytes:
        return self._bytes

    def has_cover(self, mix_id: UUID) -> bool:
        return self._bytes.has_cover(mix_id)

    def cover_bytes(self, mix_id: UUID) -> bytes | None:
        return self._bytes.cover_bytes(mix_id)

    def request_fill(self) -> None:
        self._request_fill()


class _InProcPeerAgent(Protocol):
    device_id: UUID
    name: str
    device: _HasPriority

    def _has_local_file(self, mix_id: UUID) -> bool: ...

    def request_fill(self) -> None: ...

    def file_bytes(self, mix_id: UUID) -> bytes | None: ...

    def album_track_bytes(self, mix_id: UUID) -> list[bytes] | None: ...

    def has_local_cover(self, mix_id: UUID) -> bool: ...

    def local_cover_bytes(self, mix_id: UUID) -> bytes | None: ...


class _HasPriority(Protocol):
    priority: int
