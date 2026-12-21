"""Device agent: the only seam for demo behavior and tests.

HTTP and the CLI are transports that call this same object. Pairing, catalog
writes, and sync happen here; the private key never leaves the process.
"""

from __future__ import annotations

import base64
import json
import logging
import random
import secrets
import ssl
import threading
import time
from collections.abc import Callable, Iterator, Sequence
from contextlib import contextmanager
from datetime import UTC, datetime, timedelta
from pathlib import Path
from typing import Any
from uuid import UUID

import httpx
from cryptography.exceptions import InvalidSignature
from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric.ed25519 import (
    Ed25519PrivateKey,
    Ed25519PublicKey,
)

from tunebag.activity import ActivityEntry, ActivityLog
from tunebag.cache_fill import (
    ORIGIN_DOWNLOADS_PER_PLATFORM,
    BoundCacheFillPorts,
    CacheFill,
)

# Re-export for tests that import the private name from DeviceAgent.
_ORIGIN_DOWNLOADS_PER_PLATFORM = ORIGIN_DOWNLOADS_PER_PLATFORM
from tunebag.catalog_journal import CatalogJournal
from tunebag.cover_cache import (
    CoverCache,
    CoverFetcher,
    cover_media_type,
    youtube_vi_cover_urls,
)
from tunebag.device_tls import tls_cert_fingerprint as fingerprint_from_tls_cert
from tunebag.device_tls import write_tls_files
from tunebag.discovery import (
    DISCOVERY_REFRESH_SECONDS,
    LanAdvertisement,
    LanDiscovery,
    NullLanDiscovery,
)
from tunebag.domain import (
    UNTAGGED_TAG,
    Artist,
    Assignment,
    Device,
    DeviceHours,
    Intent,
    Mix,
    Platform,
    Playhead,
    ReleaseKind,
    Sequence,
    SkipPending,
    StarDistribution,
    Stars,
    default_intent_platforms,
    new_id,
)
from tunebag.durable_store import open_durable_store
from tunebag.event_payloads import encode_intent, encode_mix_added
from tunebag.events import Event, EventLog, EventType
from tunebag.maintenance import BoundMaintenance, CatalogChange, CatalogChangeReason
from tunebag.pairing import (
    PIN_MAX_ATTEMPTS,
    PIN_TTL_SECONDS,
    DeviceIdentity,
    confirm_transcript,
    ephemeral_pair_offer,
    fingerprint_from_key,
    generate_identity,
    generate_pairing_pin,
    join_transcript,
    normalize_pin,
    pins_equal,
    resolve_store_identity,
    sas_for_session,
)
from tunebag.pairing import (
    pairing_payload as build_pairing_payload,
)
from tunebag.peer_handle import HttpPeerHandle, InProcPeerHandle, PeerHandle
from tunebag.peer_mtls import (
    add_trusted_client_ca,
    mtls_httpx_client,
    tofu_httpx_client,
)
from tunebag.playback import (
    ContinueTo,
    EmitLastHeard,
    MarkPlayed,
    PlaybackIntent,
    PlaybackSupervisor,
    ReportPlayhead,
    clamp_seek_position,
)
from tunebag.player import AudioPlayer, default_player
from tunebag.projection import CatalogState, LocalEffects
from tunebag.reject import (
    SOFT_REJECT_SECONDS,
    RejectFileDeleteBuffer,
    is_soft_rejected,
)
from tunebag.release_cache import OriginFetch, ReleaseCache
from tunebag.release_layout import album_timeline_location
from tunebag.sequence import QueuePosition, matches_filter
from tunebag.sequence_committer import (
    BoundSequenceCommitterPorts,
    SequenceCommitter,
)
from tunebag.sequence_provision import SequenceProvisioner
from tunebag.skip import SkipBuffer
from tunebag.source import (
    DEFAULT_MIN_DURATION_SECONDS,
    Source,
    bandcamp_normalize_artist_url,
    default_source,
    release_from_upload,
    youtube_normalize_artist_url,
)
from tunebag.source.models import ArtistListing
from tunebag.title_display import display_title
from tunebag.ui_notices import UIViewNotice, UIViewSection, ViewNoticeBus
from tunebag.ytdlp_fetch import YtdlpCookies

_HTTP_TIMEOUT = 5.0
# Peer Event pull batch (wire ``limit`` + ``x-tunebag-truncated``). Matches Rust
# ``EVENT_PULL_BATCH_LIMIT`` so real bags cannot blow one HTTP body / ingest pass.
_EVENT_PULL_BATCH_LIMIT = 2000
_PLAYBACK_THRESHOLD_WATCH_SECONDS = 1.0
PLAYLOG_PAST_LIMIT = 20
# Cap before +100 — three digits overflow the Shell/companion offset column.
PLAYLOG_UPCOMING_LIMIT = 99
_UNSET = object()
# Default first-boot Explore intent: even 1★–5★ shares, half unrated (10|10|10|10|10|50).
# Well-known id + seed so independently seeded devices merge to one Explore on pair.
# Current device gets an 8h standing budget so Explore is immediately assignable.
EXPLORE_INTENT_ID = UUID("00000000-0000-4000-8000-000000000001")
EXPLORE_SEED = 1
EXPLORE_DEFAULT_BUDGET_SECONDS = 8 * 3600
EXPLORE_DISTRIBUTION = StarDistribution(
    five=0.1,
    four=0.1,
    three=0.1,
    two=0.1,
    one=0.1,
    unrated=0.5,
)
# (device_id, budget) or (device_id, budget, expires_at)
DeviceHoursSpec = tuple[UUID, int] | tuple[UUID, int, datetime | None]

# Catalog Event → UI section notices (Device-local; see ui-view-notices spec).
def _with_activity(
    *sections: UIViewSection,
) -> tuple[UIViewSection, ...]:
    """Catalog Event notices also wake the Activity Event feed (not playhead)."""
    return (*sections, UIViewSection.ACTIVITY)


_MIXES = _with_activity(UIViewSection.MIXES)
_MIXES_AND_PLAYLOG = _with_activity(UIViewSection.MIXES, UIViewSection.PLAYLOG)
_INTENTS = (UIViewSection.INTENTS,)
_INTENTS_AND_CACHE = (UIViewSection.INTENTS, UIViewSection.CACHE)
_INTENTS_CACHE_PLAYLOG = _with_activity(
    UIViewSection.INTENTS,
    UIViewSection.CACHE,
    UIViewSection.PLAYLOG,
)
_PEERS = _with_activity(UIViewSection.PEERS)
# Mesh Focus / Current / Listening mode (ADR-0017): playlog + player + Activity.
_LISTENING = _with_activity(UIViewSection.PLAYLOG, UIViewSection.PLAYER)
_VIEW_SECTIONS_FOR_EVENT: dict[EventType, tuple[UIViewSection, ...]] = {
    EventType.ARTIST_ADDED: _MIXES,
    EventType.ARTIST_UPDATED: _MIXES,
    EventType.ARTIST_DELETED: _MIXES,
    EventType.MIX_ADDED: _MIXES,
    EventType.MIX_TAGGED: _MIXES_AND_PLAYLOG,
    EventType.MIX_TAG_ADDED: _MIXES_AND_PLAYLOG,
    EventType.MIX_TAG_REMOVED: _MIXES_AND_PLAYLOG,
    EventType.MIX_RATED: _MIXES_AND_PLAYLOG,
    EventType.MIX_REJECTED: _MIXES_AND_PLAYLOG,
    EventType.MIX_UNREJECTED: _MIXES_AND_PLAYLOG,
    # PLAYHEAD: no Catalog UI notice — live position is Player; remounting
    # mixes/playlog every tick freezes the companion. Activity is also omitted.
    EventType.PLAYED: _MIXES_AND_PLAYLOG,
    EventType.SKIPPED: _MIXES_AND_PLAYLOG,
    EventType.PAST_CLEARED: _MIXES_AND_PLAYLOG,
    EventType.LAST_HEARD: _MIXES_AND_PLAYLOG,
    # Intent / assignment / sequence reshape cache + playlog queue.
    EventType.INTENT_UPSERTED: _INTENTS_CACHE_PLAYLOG,
    EventType.INTENT_DELETED: _INTENTS_CACHE_PLAYLOG,
    EventType.SEQUENCE_BUILT: _INTENTS_CACHE_PLAYLOG,
    EventType.ASSIGNMENT_SET: _INTENTS_CACHE_PLAYLOG,
    EventType.ASSIGNMENT_CLEARED: _INTENTS_CACHE_PLAYLOG,
    EventType.DEVICE_PAIRED: _PEERS,
    EventType.DEVICE_RENAMED: _PEERS,
    EventType.RELEASE_CACHED: _with_activity(UIViewSection.CACHE),
    EventType.RELEASE_UNCACHED: _with_activity(UIViewSection.CACHE),
    EventType.DEVICE_UNPAIRED: _with_activity(
        UIViewSection.PEERS, UIViewSection.INTENTS
    ),
    EventType.FOCUSED_INTENT_SET: _LISTENING,
    EventType.CURRENT_RELEASE_SET: _LISTENING,
    EventType.LISTENING_MODE_SET: _LISTENING,
}


class DeviceAgent:
    def __init__(
        self,
        name: str,
        *,
        priority: int = 100,
        base_url: str | None = None,
        ui_url: str | None = None,
        identity: DeviceIdentity | None = None,
        source: Source | None = None,
        cookies: YtdlpCookies | None = None,
        data_dir: Path | None = None,
        player: AudioPlayer | None = None,
        clock: Callable[[], datetime] | None = None,
        discovery: LanDiscovery | None = None,
        cover_fetch: CoverFetcher | None = None,
        origin_fetch: bool = True,
    ) -> None:
        # Persist identity/log/hints only for an explicit data_dir so in-process
        # multi-agent tests (default ~/.tunebag) do not collide on one SQLite bag.
        persist = data_dir is not None
        self._persist = persist
        self.catalog = CatalogState(data_dir=data_dir)
        self.data_dir = self.catalog.data_dir
        self.data_dir.mkdir(parents=True, exist_ok=True)
        self._store = open_durable_store(self.data_dir) if persist else None
        if persist:
            assert self._store is not None
            self._identity, device_id = resolve_store_identity(
                self._store,
                name=name,
                identity=identity,
            )
        else:
            self._identity = identity or generate_identity(name)
            device_id = new_id()
        self._private_key = _load_private_key(self._identity.private_key_pem)
        self.device = Device(
            id=device_id,
            name=name,
            public_key_pem=self._identity.public_key_pem,
            priority=priority,
        )
        # base_url is the Peer Locator (HTTPS Peer listener). ui_url is the
        # cleartext companion UI listener (not advertised to Peers).
        self.base_url = base_url
        self.ui_url = ui_url
        self.source = (
            source if source is not None else default_source(cookies=cookies)
        )
        self._discovery: LanDiscovery = (
            discovery if discovery is not None else NullLanDiscovery()
        )
        self.catalog.local_device_id = self.device.id
        self.catalog.add_device(self.device)
        self._log = EventLog(store=self._store)
        self._activity = ActivityLog()
        self._view_notices = ViewNoticeBus()
        # When set, peer Event applies accumulate sections here and flush once at
        # the end of sync/ingest_events (avoids holding a bus batch across threads).
        self._ingest_notice_sink: set[UIViewSection] | None = None
        # INFO+ note() defers ACTIVITY while depth > 0 (sync/nudge passes).
        # Depth — not a boolean — so concurrent sync+nudge nest safely.
        self._activity_notice_depth = 0
        self._activity_notice_pending = False
        self._activity_notice_lock = threading.Lock()
        self._reachable: list[DeviceAgent] = []
        # In-process meet sessions: proved until disconnect.
        self._proved_agents: set[int] = set()
        self._peer_urls: dict[UUID, str] = (
            self._store.load_locator_hints() if self._store is not None else {}
        )
        # Live Peer listener SSLContext (CERT_OPTIONAL + CA of pins); set by serve.
        self._peer_ssl_context: ssl.SSLContext | None = None
        self._pair_candidates: dict[str, dict[str, Any]] = {}
        # Ephemeral pairing session (host and/or guest view); never persisted.
        self._pairing_session: dict[str, Any] | None = None
        self._pairing_expiry_timer: threading.Timer | None = None
        self._playback_threshold_timer: threading.Timer | None = None
        self._cache = ReleaseCache(
            self.data_dir,
            self.catalog,
            on_changed=lambda: self._mark_view_sections(UIViewSection.CACHE),
        )
        self._covers = CoverCache(self.data_dir, fetch=cover_fetch)
        # Local-only (not events): simulated link mode, Soft→Hard File delete,
        # skip delay, now-playing.
        self._metered = False
        self._origin_fetch_enabled = origin_fetch
        self._current_mix_id: UUID | None = None
        # Local-only Playlog cushion: keep the immediate previous File briefly
        # so ◀ still works (same duration as Soft Reject; not Soft Reject).
        self._playlog_previous_mix_id: UUID | None = None
        self._playlog_previous_until: datetime | None = None
        self._clock: Callable[[], datetime] = clock or datetime.utcnow
        self._reject_file_deletes = RejectFileDeleteBuffer()
        self._skips = SkipBuffer()
        # Event log spine: lock, seq, dedupe, sign/verify, live apply / boot replay.
        self._journal = CatalogJournal(
            catalog=self.catalog,
            log=self._log,
            local_device_id=self.device.id,
            local_public_key_pem=self.public_key_pem,
            clock=self._clock,
            sign=self._sign,
            verify=self._verify,
            on_applied=self._on_journal_applied,
            store=self._store,
        )
        # Local player supervision (browser is remote control; closing it does not stop).
        self._player: AudioPlayer = player if player is not None else default_player()
        self._playback = PlaybackSupervisor(
            self._player,
            self._clock,
            locate_audio=self._locate_audio,
        )
        # Shell decode reports release end explicitly (no subprocess liveness).
        self._shell_playback = False
        # Serialize Pause/Stop vs natural-end supervise (threshold tick / polls).
        self._playback_lock = threading.RLock()
        # Serialize artist ingest so overlapping Add/Refresh cannot create
        # duplicate Releases for the same (platform, platform_id).
        self._artist_ingest_lock = threading.Lock()
        # Background catalog sync: same single-flight/coalesce shape as fill.
        self._sync_lock = threading.Lock()
        self._sync_in_progress = False
        self._sync_pending = False
        self._sync_pending_fill = False
        # Serializes the Sync body so UI Sync + background auto-sync cannot interleave.
        self._sync_exec_lock = threading.RLock()
        # Peer yield / HTTP nudge: never block play/skip on blackholed peers.
        self._yield_lock = threading.Lock()
        self._yield_in_progress = False
        self._yield_pending = False
        self._yield_pending_targets: list[tuple[str, str]] = []
        self._nudge_lock = threading.Lock()
        self._nudge_in_progress = False
        self._nudge_pending_urls: list[str] = []
        self._last_discovery_at: datetime | None = None
        # Nestable: defer auto-sync until a multi-event local write finishes
        # (e.g. INTENT_UPSERTED + SEQUENCE + ASSIGNMENTs) so peers do not pull a
        # half-written intent and rebuild missing assignments.
        self._auto_sync_defer_depth = 0
        self._auto_sync_deferred = False
        # Cache fill owns sync pass, background single-flight, and session chrome.
        self._cache_fill = CacheFill(
            BoundCacheFillPorts(
                intents=self.intents,
                assignment=self.assignment,
                mix=lambda mix_id: self.catalog.mixes.get(mix_id),
                has_local_file=self._has_local_file,
                files_count=lambda: len(self.files()),
                _device_id=lambda: self.device_id,
                _device_priority=lambda: self.device.priority,
                _metered=lambda: self._metered,
                _current_mix_id=lambda: self._current_mix_id,
                current_mix_position_seconds=self._current_mix_position_seconds,
                live_peer_handles=self._live_peer_handles,
                origin_fetch_for=self._origin_fetch_for,
                ensure_complete=self._cache.ensure_complete,
                prune_unassigned_files=self._prune_unassigned_files,
                refresh_intent_folders=self._refresh_intent_folders,
                view_notice_batch=self._view_notice_batch,
                mark_view_sections=self._mark_view_sections,
                note=self.note,
                _origin_fetch_enabled=lambda: self._origin_fetch_enabled,
            )
        )
        if persist:
            self._journal.boot()
            restored = self.catalog.devices.get(self.device.id)
            if restored is not None:
                self.device = restored
            # Drop hints for Peers no longer trusted after replay (e.g. unpaired).
            self._prune_stale_locator_hints()
            # Boot replay skips on_applied — arm Soft→Hard File deletes from Catalog.
            self._arm_reject_file_deletes_from_catalog()
        self._start_discovery()
        self._sequence_provisioner = SequenceProvisioner()
        self._sequence_committer = SequenceCommitter(
            BoundSequenceCommitterPorts(
                hold=self._journal.hold,
                append=lambda event_type, payload: self._append_and_apply(
                    event_type, payload
                ),
                intents=self.intents,
                _catalog=lambda: self.catalog,
                _provisioner=lambda: self._sequence_provisioner,
                prune_unassigned_files=self._prune_unassigned_files,
                request_fill=self.request_fill,
                live_current_mix_id=lambda intent_id: (
                    self._current_mix_id
                    if self._playback.intent_id == intent_id
                    else None
                ),
            )
        )
        # Catalog maintenance ports — SequenceCommitter-shaped rebuild/fillup;
        # fill / prune / retire stay on DeviceAgent. Envelope (defer + view batch)
        # wraps commit_* at the bind site (no agent-private ceremony pass-throughs).
        committer = self._sequence_committer

        def commit_rebuild_all() -> None:
            with self._defer_auto_sync():
                with self._view_notice_batch():
                    committer.commit_rebuild_all()

        def commit_fillup_all() -> None:
            t0 = time.monotonic()
            with self._defer_auto_sync():
                with self._view_notice_batch():
                    committer.commit_fillup_all()
            self.note(
                f"commit_fillup_all took {(time.monotonic() - t0) * 1000:.0f}ms",
                level=logging.DEBUG,
            )

        def commit_rebuild_unfilled(*, include_underfilled: bool = True) -> bool:
            """Envelope around SequenceCommitter.commit_rebuild_unfilled.

            ``include_underfilled`` should be True after local mix adds/refreshes
            (and after peer ingest that added mixes). On a routine sync with no
            new mixes, only missing assignments are rebuilt — otherwise an
            under-budget Explore with too few Catalog mixes would rebuild forever.

            Skip the view-notice batch when nothing needs rebuild so a concurrent
            auto-sync cannot nest an empty batch under a local write and delay
            its flush (notices would stay pending until sync ended). Empty peek
            stays here (envelope); under-lock re-check lives on SequenceCommitter.
            """
            needs = self._sequence_provisioner.needs_rebuild
            if not any(
                needs(intent, self.catalog, include_underfilled=include_underfilled)
                for intent in self.intents()
            ):
                return False
            with self._defer_auto_sync():
                with self._view_notice_batch():
                    return committer.commit_rebuild_unfilled(
                        include_underfilled=include_underfilled
                    )

        self._maintenance = BoundMaintenance(
            commit_rebuild_all=commit_rebuild_all,
            commit_fillup_all=commit_fillup_all,
            commit_rebuild_unfilled=commit_rebuild_unfilled,
            apply_rebuild=committer.apply_rebuild,
            fill_caches=self.fill_caches,
            request_fill=self.request_fill,
            prune_unassigned_files=self._prune_unassigned_files,
            delete_retired_file_if_replaced=self._delete_retired_file_if_replaced,
        )

    def seed_default_intents_if_empty(self) -> bool:
        """On first durable boot (empty Event log), create the Explore intent.

        Returns True if Explore was created. Idempotent for non-empty logs.
        """
        if not self._log.is_empty():
            return False
        self.create_intent(
            "Explore",
            tags=[UNTAGGED_TAG],
            distribution=EXPLORE_DISTRIBUTION,
            seed=EXPLORE_SEED,
            intent_id=EXPLORE_INTENT_ID,
            device_hours=[(self.device_id, EXPLORE_DEFAULT_BUDGET_SECONDS)],
        )
        return True

    def note(self, message: str, *, level: int = logging.INFO) -> None:
        """Record an operational progress line (terminal + UI activity feed).

        DEBUG lines stay in the ring/log but do not mark ``ACTIVITY`` — otherwise
        auto-sync timings and similar chatter storm the companion after every
        Catalog write (rate/tag submit hang). INFO+ marks coalesce under
        ``_coalesce_activity_notices`` so one sync/nudge pass is one SSE event.
        """
        self._activity.note(message, level=level)
        if level < logging.INFO:
            return
        with self._activity_notice_lock:
            if self._activity_notice_depth > 0:
                self._activity_notice_pending = True
                return
        self._mark_view_sections(UIViewSection.ACTIVITY)

    @contextmanager
    def _coalesce_activity_notices(self) -> Iterator[None]:
        """Collapse INFO+ ``note`` ACTIVITY marks for one sync/nudge pass.

        Does not nest ``ViewNoticeBus`` batches (background sync must not hold
        the bus batch while a caller like ``rate_mix`` still has one open).
        """
        with self._activity_notice_lock:
            self._activity_notice_depth += 1
        try:
            yield
        finally:
            pending = False
            with self._activity_notice_lock:
                self._activity_notice_depth -= 1
                if self._activity_notice_depth == 0:
                    pending = self._activity_notice_pending
                    self._activity_notice_pending = False
            if pending:
                self._mark_view_sections(UIViewSection.ACTIVITY)

    def activity(self) -> list[ActivityEntry]:
        return self._activity.entries()

    def drain_view_notices(self) -> list[UIViewNotice]:
        """Return coalesced UI section notices since the last drain (tests + SSE)."""
        return self._view_notices.drain()

    def subscribe_view_notices(
        self, callback: Callable[[UIViewNotice], None]
    ) -> Callable[[], None]:
        """Register for live notice delivery; return an unsubscribe callable."""
        return self._view_notices.subscribe(callback)

    @contextmanager
    def _view_notice_batch(self) -> Iterator[None]:
        self._view_notices.begin_batch()
        try:
            yield
        finally:
            self._view_notices.end_batch()

    @contextmanager
    def _defer_auto_sync(self) -> Iterator[None]:
        """Coalesce ``_schedule_auto_sync`` calls until the with-block exits."""
        self._auto_sync_defer_depth += 1
        try:
            yield
        finally:
            self._auto_sync_defer_depth -= 1
            if self._auto_sync_defer_depth == 0 and self._auto_sync_deferred:
                self._auto_sync_deferred = False
                self._schedule_auto_sync()

    @contextmanager
    def _ingest_notice_pass(self) -> Iterator[None]:
        """Coalesce UI notices for one sync/ingest pass without a shared bus batch."""
        owns_sink = self._ingest_notice_sink is None
        if owns_sink:
            self._ingest_notice_sink = set()
        try:
            yield
            if owns_sink and self._ingest_notice_sink:
                self._mark_view_sections(*self._ingest_notice_sink)
        finally:
            if owns_sink:
                self._ingest_notice_sink = None

    def _mark_view_sections(self, *sections: UIViewSection) -> None:
        self._view_notices.mark(*sections)

    def _mark_pairing_session(self) -> None:
        self._mark_view_sections(UIViewSection.PAIRING_SESSION)

    def _cancel_pairing_expiry_notice(self) -> None:
        timer = self._pairing_expiry_timer
        if timer is not None:
            timer.cancel()
            self._pairing_expiry_timer = None

    def _arm_pairing_expiry_notice(self) -> None:
        """Push a pairing_session notice when the ephemeral session TTL elapses."""
        self._cancel_pairing_expiry_notice()
        session = self._pairing_session
        if session is None:
            return
        session_id = session["session_id"]
        delay = max(0.0, float(session["expires_at"]) - time.monotonic()) + 0.05

        def _fire() -> None:
            sess = self._pairing_session
            if sess is None or sess.get("session_id") != session_id:
                return
            if sess["state"] in {"complete", "cancelled"}:
                return
            if not self._pairing_session_expired(sess):
                return
            sess["state"] = "cancelled"
            self._refresh_advertisement()
            self._mark_pairing_session()

        timer = threading.Timer(delay, _fire)
        timer.daemon = True
        self._pairing_expiry_timer = timer
        timer.start()

    def _mark_view_sections_for_event(self, event_type: EventType) -> None:
        sections = _VIEW_SECTIONS_FOR_EVENT.get(event_type)
        if sections:
            self._mark_view_sections(*sections)

    def _record_view_sections_for_event(self, event_type: EventType) -> None:
        sections = _VIEW_SECTIONS_FOR_EVENT.get(event_type)
        if not sections:
            return
        if self._ingest_notice_sink is not None:
            self._ingest_notice_sink.update(sections)
        else:
            self._mark_view_sections(*sections)

    @property
    def device_id(self) -> UUID:
        return self.device.id

    @property
    def name(self) -> str:
        return self.device.name

    @property
    def public_key_pem(self) -> str:
        return self.device.public_key_pem

    @property
    def private_key_pem(self) -> str:
        return self._identity.private_key_pem

    @property
    def tls_cert_pem(self) -> str:
        return self._identity.tls_cert_pem

    @property
    def tls_key_pem(self) -> str:
        return self._identity.tls_key_pem

    def tls_cert_fingerprint(self) -> str:
        return fingerprint_from_tls_cert(self.tls_cert_pem)

    def fingerprint(self) -> str:
        return fingerprint_from_key(self.public_key_pem)

    def short_code(self) -> str:
        """Discovery label alias for fingerprint (not a pairing secret)."""
        return self.fingerprint()

    def pairing_payload(self) -> dict[str, Any]:
        return build_pairing_payload(
            self.name,
            self.public_key_pem,
            device_id=str(self.device.id),
            priority=self.device.priority,
            url=self.base_url,
            tls_cert_pem=self.tls_cert_pem,
            tls_cert_fingerprint=self.tls_cert_fingerprint(),
        )

    def pairing_session_open(self) -> bool:
        session = self._pairing_session
        if session is None:
            return False
        if session.get("state") in {"complete", "cancelled"}:
            return False
        return not self._pairing_session_expired(session)

    def connect(self, other: DeviceAgent) -> None:
        """Mark another in-process agent reachable (test / same-host peer)."""
        if other is self:
            return
        if other not in self._reachable:
            self._reachable.append(other)
        if self not in other._reachable:
            other._reachable.append(self)
        # Becoming reachable triggers a catalog sync attempt on both sides.
        self.request_sync(fill=False)
        other.request_sync(fill=False)
        # Peer bytes / preferred-origin graph may have become actionable.
        self.request_fill()
        other.request_fill()

    def disconnect(self, other: DeviceAgent) -> None:
        """Mark another in-process agent unreachable."""
        if other in self._reachable:
            self._reachable.remove(other)
        if self in other._reachable:
            other._reachable.remove(self)
        # Proof lasts only for the live meet; reconnect must challenge again.
        self._proved_agents.discard(id(other))
        other._proved_agents.discard(id(self))

    def prove_possession(self, nonce: str) -> str:
        """Sign a meet challenge nonce with this Device's private key."""
        signature = self._private_key.sign(nonce.encode("utf-8"))
        return base64.b64encode(signature).decode("ascii")

    def peers(self) -> list[Device]:
        return [d for d in self.catalog.devices.values() if d.id != self.device.id]

    def mixes(self) -> list[Mix]:
        return self.catalog.mixes_list()

    def _assignment_ordered_ids(self, intent_id: UUID) -> list[UUID]:
        """Assigned mix ids in sequence listening order for this device."""
        assignment = self.assignment(intent_id)
        if assignment is None or not assignment.mix_ids:
            return []
        assignment_set = set(assignment.mix_ids)
        sequence = self.sequence(intent_id)
        if sequence is not None:
            ordered_ids = [
                entry.mix_id
                for entry in sequence.entries
                if entry.mix_id in assignment_set
            ]
            seen = set(ordered_ids)
            ordered_ids.extend(mid for mid in assignment.mix_ids if mid not in seen)
            return ordered_ids
        return list(assignment.mix_ids)

    def _is_playlog_previous_retained(self, mix_id: UUID) -> bool:
        """True while the Playlog previous-File cushion still holds."""
        if self._playlog_previous_mix_id != mix_id:
            return False
        until = self._playlog_previous_until
        if until is None:
            return False
        if self._clock() >= until:
            return False
        return True

    def _record_playlog_advance(self, *, previous: UUID) -> None:
        """Arm the previous-File cushion after leaving ``previous``."""
        self._playlog_previous_mix_id = previous
        self._playlog_previous_until = self._clock() + timedelta(
            seconds=SOFT_REJECT_SECONDS
        )

    def _playlog_global_past_ids(
        self,
        *,
        exclude: set[UUID],
        limit: int,
        now: datetime,
    ) -> list[UUID]:
        """Newest completed (Played) Releases for Playlog past (Catalog-global).

        Independent of Intent and of whether Files are local. Ordered by Last
        heard (set at natural end with Played). Hard Rejected are omitted; Soft
        Rejected stay. ``exclude`` drops rows already shown as current/upcoming.
        """
        heard: list[Mix] = []
        for mix in self.catalog.mixes_list():
            if not mix.played:
                continue
            if mix.last_heard_at is None:
                continue
            if mix.id in exclude:
                continue
            if mix.rejected and not is_soft_rejected(
                rejected=mix.rejected,
                rejected_at=mix.rejected_at,
                now=now,
            ):
                continue
            heard.append(mix)
        heard.sort(
            key=lambda m: m.last_heard_at or datetime.min,
            reverse=True,
        )
        return [mix.id for mix in heard[:limit]]

    def _play_target_for_intent(self, intent_id: UUID) -> UUID | None:
        """Mix ``play(intent)`` would pick without an explicit mix_id.

        Reuses the live/paused current only when playback is already for this
        Intent and the File is local. Otherwise prefer the first **local**
        assignment entry so Play/Skip are not pinned to a cache-miss head
        (Shell hostQueue stays usable while fill downloads the miss).
        Falls back to assignment head for chrome when nothing is cached yet.
        """
        assignment = self.assignment(intent_id)
        if assignment is None or not assignment.mix_ids:
            return None
        if (
            self._playback.intent_id == intent_id
            and self._current_mix_id is not None
            and self._current_mix_id in assignment.mix_ids
            and self._has_local_file(self._current_mix_id)
        ):
            return self._current_mix_id
        for mix_id in assignment.mix_ids:
            if self._has_local_file(mix_id):
                return mix_id
        return assignment.mix_ids[0]

    def _mix_wanted_elsewhere(self, mix_id: UUID, *, except_intent: UUID) -> bool:
        for intent in self.intents():
            if intent.id == except_intent:
                continue
            assignment = self.assignment(intent.id)
            if assignment is not None and mix_id in assignment.mix_ids:
                return True
        return False

    def cache_ui_snapshot(
        self,
    ) -> tuple[set[UUID], dict[UUID, dict[str, Any]], datetime]:
        """Local File ids, download progress, and clock for companion cache cells."""
        return (
            self._local_file_ids(),
            self._cache_fill.downloads_snapshot(),
            self._clock(),
        )

    def release_cache_ui_fields(
        self,
        mix: Mix,
        *,
        local_ids: set[UUID],
        downloads: dict[UUID, dict[str, Any]],
        now: datetime,
        offset: int = 1,
        in_local_assignment: bool = True,
    ) -> dict[str, Any]:
        """Cache / Reject fields shared by Playlog and Intent sequence rows.

        Beyond this device's assignment prefix (outside hours), uncached rows
        are ``later`` — not actionable ``pending`` fill backlog. A prior fill
        error on an assigned gap is ``failed`` (with ``cache_error``).
        """
        mix_id = mix.id
        failure = self._cache_fill.cache_failure(mix_id)
        if mix_id in local_ids:
            status = "cached"
        elif mix_id in downloads:
            status = "loading"
        elif offset < 0:
            status = "absent"
        elif not in_local_assignment:
            status = "later"
        elif failure:
            status = "failed"
        else:
            status = "pending"
        soft = is_soft_rejected(
            rejected=mix.rejected,
            rejected_at=mix.rejected_at,
            now=now,
        )
        fields: dict[str, Any] = {
            "cache_status": status,
            "rejected": mix.rejected,
            "soft_rejected": soft,
        }
        if status == "cached":
            size = self._local_file_size(mix_id)
            if size is not None:
                fields["size_bytes"] = size
        elif status == "loading":
            progress = downloads[mix_id]
            fields["downloaded_bytes"] = int(progress["downloaded_bytes"])
            fields["total_bytes"] = progress["total_bytes"]
        elif status == "failed" and failure:
            fields["cache_error"] = failure
        return fields

    def _playlog_row(
        self,
        mix: Mix,
        *,
        offset: int,
        intent_id: UUID,
        local_ids: set[UUID],
        downloads: dict[UUID, dict[str, Any]],
        now: datetime,
    ) -> dict[str, Any]:
        mix_id = mix.id
        assignment = self.assignment(intent_id)
        in_assignment = assignment is not None and mix_id in assignment.mix_ids
        cache_fields = self.release_cache_ui_fields(
            mix,
            local_ids=local_ids,
            downloads=downloads,
            now=now,
            offset=offset,
            in_local_assignment=in_assignment,
        )
        status = cache_fields["cache_status"]
        artist = self.catalog.artists.get(mix.artist_id)
        artist_name = artist.name if artist is not None else "Unknown"
        soft = cache_fields["soft_rejected"]
        retained = self._is_playlog_previous_retained(mix_id)
        is_live_current = mix_id == self._current_mix_id
        entry: dict[str, Any] = {
            "offset": offset,
            "id": mix_id,
            "artist": artist_name,
            "artist_url": artist.url if artist is not None else None,
            "title": display_title(mix.title, artist=artist_name),
            "url": mix.url,
            "platform": mix.platform.value,
            "duration_seconds": int(mix.duration_seconds),
            "release_year": mix.release_year,
            "stars": int(mix.stars) if mix.stars is not None else None,
            "tags": list(mix.tags),
            "rejected": mix.rejected,
            "rejected_at": (
                mix.rejected_at.isoformat() if mix.rejected_at is not None else None
            ),
            "soft_rejected": soft,
            "cache_status": status,
            "has_cover": self.has_cover(mix_id),
            # Local + not Rejected: assignment/cushion, still-current after a
            # rebuild, or any past row (revise from Last heard while File stays).
            "playable": (
                mix_id in local_ids
                and not mix.rejected
                and (
                    in_assignment
                    or retained
                    or is_live_current
                    or offset < 0
                )
            ),
            "wanted_elsewhere": self._mix_wanted_elsewhere(
                mix_id, except_intent=intent_id
            ),
            "retained_previous": retained,
            "last_heard_at": (
                mix.last_heard_at.isoformat()
                if mix.last_heard_at is not None
                else None
            ),
        }
        for key in (
            "size_bytes",
            "downloaded_bytes",
            "total_bytes",
            "cache_error",
        ):
            if key in cache_fields:
                entry[key] = cache_fields[key]
        return entry

    def playlog(
        self,
        intent_id: UUID,
        *,
        past_limit: int = PLAYLOG_PAST_LIMIT,
        upcoming_limit: int = PLAYLOG_UPCOMING_LIMIT,
    ) -> dict[str, Any]:
        """Playlog: Catalog-global Last-heard past + Intent assignment upcoming.

        Past (−N) is newest completed (Played) Releases across the Catalog.
        Offset 0 is only the live playing/paused Release when transport is armed
        (any Intent). Upcoming (+N from 1) is this Intent's assignment order,
        capped at ``upcoming_limit`` (+N); ``upcoming_truncated`` /
        ``upcoming_remaining`` when more remain.
        """
        if intent_id not in self.catalog.intents:
            raise KeyError(f"unknown intent {intent_id}")
        now = self._clock()
        ordered_ids = self._assignment_ordered_ids(intent_id)
        local_ids = self._local_file_ids()
        downloads = self._cache_fill.downloads_snapshot()

        playing = self.is_playing() and self._playback.intent_id == intent_id
        current = self._current_mix_id
        # Playing or paused (intent still set). Stop clears intent_id and drops offset 0.
        transport_current = (
            current
            if (
                current is not None
                and self._playback.intent_id is not None
                and current in self.catalog.mixes
            )
            else None
        )
        # Play target for this Intent (Play now / idle chrome) — not a foreign current.
        anchor = self._play_target_for_intent(intent_id)

        items: list[dict[str, Any]] = []
        included: set[UUID] = set()
        upcoming_truncated = False
        upcoming_remaining = 0

        # Transport current + upcoming first so global past does not duplicate queue rows.
        if transport_current is not None:
            items.append(
                self._playlog_row(
                    self.catalog.mixes[transport_current],
                    offset=0,
                    intent_id=intent_id,
                    local_ids=local_ids,
                    downloads=downloads,
                    now=now,
                )
            )
            included.add(transport_current)

        # Same-intent transport: upcoming after current when still assigned; else
        # (orphaned / other Intent / idle) from this Intent's play target / head.
        if (
            transport_current is not None
            and self._playback.intent_id == intent_id
            and transport_current in ordered_ids
        ):
            upcoming_start = ordered_ids.index(transport_current) + 1
        elif anchor is not None and anchor in ordered_ids:
            upcoming_start = ordered_ids.index(anchor)
        else:
            upcoming_start = 0

        upcoming_offset = 1
        for mid in ordered_ids[upcoming_start:]:
            if mid in included:
                continue
            mix = self.catalog.mixes.get(mid)
            if mix is None:
                continue
            if upcoming_offset > upcoming_limit:
                upcoming_truncated = True
                upcoming_remaining += 1
                # Keep truncated queue ids out of global past.
                included.add(mid)
                continue
            items.append(
                self._playlog_row(
                    mix,
                    offset=upcoming_offset,
                    intent_id=intent_id,
                    local_ids=local_ids,
                    downloads=downloads,
                    now=now,
                )
            )
            included.add(mid)
            upcoming_offset += 1

        past_ids = self._playlog_global_past_ids(
            exclude=included,
            limit=past_limit,
            now=now,
        )
        # Cushion / soft-reject previous may lack Last heard yet — keep at −1.
        prev_id = self._playlog_previous_mix_id
        if (
            prev_id is not None
            and prev_id not in included
            and prev_id not in past_ids
            and prev_id in self.catalog.mixes
            and (
                self._is_playlog_previous_retained(prev_id)
                or is_soft_rejected(
                    rejected=self.catalog.mixes[prev_id].rejected,
                    rejected_at=self.catalog.mixes[prev_id].rejected_at,
                    now=now,
                )
            )
        ):
            past_ids = [prev_id, *[mid for mid in past_ids if mid != prev_id]][
                :past_limit
            ]

        for i, mid in enumerate(past_ids):
            mix = self.catalog.mixes.get(mid)
            if mix is None:
                continue
            items.append(
                self._playlog_row(
                    mix,
                    offset=-(i + 1),
                    intent_id=intent_id,
                    local_ids=local_ids,
                    downloads=downloads,
                    now=now,
                )
            )

        items.sort(key=lambda row: int(row["offset"]))
        return {
            "intent_id": intent_id,
            "current_mix_id": current,
            "anchor_mix_id": anchor,
            "playing": playing,
            "past_limit": past_limit,
            "upcoming_limit": upcoming_limit,
            "upcoming_truncated": upcoming_truncated,
            "upcoming_remaining": upcoming_remaining,
            "items": items,
        }

    def artists(self) -> list[Artist]:
        return list(self.catalog.artists.values())

    def intents(self) -> list[Intent]:
        return list(self.catalog.intents.values())

    def sequence(self, intent_id: UUID) -> Sequence | None:
        return self.catalog.sequences.get(intent_id)

    def assignment(
        self, intent_id: UUID, device_id: UUID | None = None
    ) -> Assignment | None:
        target = device_id if device_id is not None else self.device.id
        return self.catalog.assignments.get((intent_id, target))

    def files(self) -> list[Mix]:
        """Mixes that have local audio bytes on this device."""
        return [
            self.catalog.mixes[mix_id]
            for mix_id in self._cache.local_ids()
            if mix_id in self.catalog.mixes
        ]

    @property
    def downloading_mix_id(self) -> UUID | None:
        """Compat: first active download, if any."""
        return self._cache_fill.downloading_mix_id()

    @property
    def download_progress(self) -> dict[str, Any] | None:
        """Compat: progress for the first active download, if any."""
        return self._cache_fill.download_progress()

    @property
    def downloads_in_progress(self) -> list[dict[str, Any]]:
        return self._cache_fill.downloads_in_progress()

    @property
    def _download_lock(self) -> threading.Lock:
        """Compat for tests that poke session download state."""
        return self._cache_fill.download_lock

    @property
    def _downloads(self) -> dict[UUID, dict[str, Any]]:
        return self._cache_fill.downloads

    @property
    def _cache_failures(self) -> dict[UUID, str]:
        return self._cache_fill.cache_failures

    @property
    def _playback_position(self) -> float:
        """Compat for tests / urgency: local frozen or idle position."""
        return self._playback.position

    @_playback_position.setter
    def _playback_position(self, value: float) -> None:
        self._playback.position = float(value)

    def _current_mix_position_seconds(self) -> float:
        """Live position when playing the current mix; else catalog playhead."""
        current = self._current_mix_id
        if current is None:
            return 0.0
        if self._playback.playing:
            return float(self.playback_position())
        head = self.catalog.playheads.get(current)
        if head is not None:
            return float(head.position_seconds)
        return float(self._playback.position)

    def cache_groups(self) -> list[dict[str, Any]]:
        """Assignments for this device, grouped for the Cache UI.

        Each group has mixes in that intent's sequence listening order (assigned
        ids only; falls back to assignment order if the sequence is missing)
        with status cached / loading / pending, plus overview count, duration,
        and on-disk size totals. Intent groups are ordered by soonest listen
        need (min mix urgency). Local files with no remaining assignment appear
        under a synthetic Other group last.
        """
        local_ids = self._local_file_ids()
        downloads = self._cache_fill.downloads_snapshot()
        assigned_ids: set[UUID] = set()
        intent_groups: list[tuple[float, str, dict[str, Any]]] = []

        for intent in self.intents():
            assignment = self.assignment(intent.id)
            if assignment is None:
                continue
            assignment_set = set(assignment.mix_ids)
            sequence = self.sequence(intent.id)
            if sequence is not None:
                ordered_ids = [
                    entry.mix_id
                    for entry in sequence.entries
                    if entry.mix_id in assignment_set
                ]
                # Assigned ids missing from the sequence stay in assignment order.
                seen = set(ordered_ids)
                ordered_ids.extend(
                    mid for mid in assignment.mix_ids if mid not in seen
                )
            else:
                ordered_ids = list(assignment.mix_ids)
            mixes: list[dict[str, Any]] = []
            overview = {
                "cached": {"count": 0, "duration_seconds": 0, "size_bytes": 0},
                "loading": {"count": 0, "duration_seconds": 0, "size_bytes": 0},
                "pending": {"count": 0, "duration_seconds": 0, "size_bytes": 0},
                "failed": {"count": 0, "duration_seconds": 0, "size_bytes": 0},
            }
            for mix_id in ordered_ids:
                assigned_ids.add(mix_id)
                mix = self.catalog.mixes.get(mix_id)
                if mix is None:
                    continue
                failure = self._cache_fill.cache_failure(mix_id)
                if mix_id in local_ids:
                    status = "cached"
                elif mix_id in downloads:
                    status = "loading"
                elif failure:
                    status = "failed"
                else:
                    status = "pending"
                duration = int(mix.duration_seconds)
                artist = self.catalog.artists.get(mix.artist_id)
                artist_name = artist.name if artist is not None else "Unknown"
                entry: dict[str, Any] = {
                    "id": mix_id,
                    "artist": artist_name,
                    "artist_url": artist.url if artist is not None else None,
                    "title": display_title(mix.title, artist=artist_name),
                    "url": mix.url,
                    "duration_seconds": duration,
                    "release_year": mix.release_year,
                    "status": status,
                    "platform": mix.platform.value,
                    "has_cover": self.has_cover(mix_id),
                }
                if status == "cached":
                    size = self._local_file_size(mix_id)
                    if size is not None:
                        entry["size_bytes"] = size
                        overview[status]["size_bytes"] += size
                if status == "loading":
                    progress = downloads[mix_id]
                    entry["downloaded_bytes"] = int(progress["downloaded_bytes"])
                    entry["total_bytes"] = progress["total_bytes"]
                if status == "failed" and failure:
                    entry["cache_error"] = failure
                mixes.append(entry)
                overview[status]["count"] += 1
                overview[status]["duration_seconds"] += duration
            intent_groups.append(
                (
                    self._cache_fill.assignment_min_urgency(assignment),
                    str(intent.id),
                    {
                        "id": intent.id,
                        "name": intent.name,
                        "budget_seconds": int(assignment.budget_seconds),
                        "mixes": mixes,
                        "overview": overview,
                    },
                )
            )

        intent_groups.sort(key=lambda item: (item[0], item[1]))
        groups: list[dict[str, Any]] = [item[2] for item in intent_groups]

        other_mixes: list[dict[str, Any]] = []
        other_overview = {
            "cached": {"count": 0, "duration_seconds": 0, "size_bytes": 0},
            "loading": {"count": 0, "duration_seconds": 0, "size_bytes": 0},
            "pending": {"count": 0, "duration_seconds": 0, "size_bytes": 0},
            "failed": {"count": 0, "duration_seconds": 0, "size_bytes": 0},
        }
        for mix_id in sorted(local_ids - assigned_ids, key=str):
            mix = self.catalog.mixes.get(mix_id)
            if mix is None:
                continue
            duration = int(mix.duration_seconds)
            artist = self.catalog.artists.get(mix.artist_id)
            artist_name = artist.name if artist is not None else "Unknown"
            entry: dict[str, Any] = {
                "id": mix_id,
                "artist": artist_name,
                "artist_url": artist.url if artist is not None else None,
                "title": display_title(mix.title, artist=artist_name),
                "url": mix.url,
                "duration_seconds": duration,
                "release_year": mix.release_year,
                "status": "cached",
                "platform": mix.platform.value,
                "has_cover": self.has_cover(mix_id),
            }
            size = self._local_file_size(mix_id)
            if size is not None:
                entry["size_bytes"] = size
                other_overview["cached"]["size_bytes"] += size
            other_mixes.append(entry)
            other_overview["cached"]["count"] += 1
            other_overview["cached"]["duration_seconds"] += duration
        if other_mixes:
            groups.append(
                {
                    "id": None,
                    "name": "Other",
                    "mixes": other_mixes,
                    "overview": other_overview,
                }
            )
        return groups

    def cache_summary(self) -> dict[str, int]:
        """Count, duration, and on-disk size for all local audio files."""
        count = 0
        duration_seconds = 0
        size_bytes = 0
        for mix in self.files():
            count += 1
            duration_seconds += int(mix.duration_seconds)
            size = self._local_file_size(mix.id)
            if size is not None:
                size_bytes += size
        return {
            "count": count,
            "duration_seconds": duration_seconds,
            "size_bytes": size_bytes,
        }

    def file_bytes(self, mix_id: UUID) -> bytes | None:
        """Local audio bytes for a Mix, if present (peer handoff).

        Albums use ``album_track_bytes`` — a single blob is not meaningful.
        """
        return self._cache.mix_bytes(mix_id)

    def album_track_bytes(self, mix_id: UUID) -> list[bytes] | None:
        """Ordered track bytes for a complete Album, else None (peer handoff)."""
        return self._cache.album_bytes(mix_id)

    def remove_local_file(self, mix_id: UUID) -> None:
        """Drop local audio (and cover) for a Release so it can be fetched again."""
        had = self._cache.remove(mix_id)
        self._covers.remove(mix_id)
        self._refresh_intent_folders()
        if had:
            self._mark_view_sections(UIViewSection.CACHE)

    def has_local_cover(self, mix_id: UUID) -> bool:
        return self._covers.has(mix_id)

    def local_cover_bytes(self, mix_id: UUID) -> bytes | None:
        """Raw local cover file bytes, or None (no origin / peer fetch)."""
        if not self._covers.has(mix_id):
            return None
        data = self._covers.path(mix_id).read_bytes()
        return data or None

    def has_cover(self, mix_id: UUID) -> bool:
        """True when a local cover exists or Catalog has a fetchable cover_url."""
        if self._covers.has(mix_id):
            return True
        mix = self.catalog.mixes.get(mix_id)
        return mix is not None and bool(mix.cover_url)

    def ensure_cover(
        self,
        mix_id: UUID,
        url: str | None = None,
        *,
        page_url: str | None = None,
    ) -> bool:
        """Ensure local cover bytes exist. Soft-fails on network errors.

        Order: local → live Peer cover pull → origin URL (+ hearthis/YouTube
        size fallbacks) → YouTube ``vi/{id}`` thumbs from Catalog tracks.
        Peer pull works even when Catalog has no ``cover_url``.

        ``page_url`` (typically the Release permalink) is a last-resort scrape
        source for hearthis covers when CDN size/slug fallbacks all 403.
        """
        if self._covers.has(mix_id):
            return True
        if self._pull_cover_from_peers(mix_id):
            return True
        mix = self.catalog.mixes.get(mix_id)
        cover_url = url
        if not cover_url:
            cover_url = mix.cover_url if mix is not None else None
        scrape_page = page_url
        if not scrape_page and mix is not None:
            scrape_page = mix.url
        extra = self._youtube_vi_cover_urls(mix)
        if not cover_url and not extra:
            return False
        ok = self._covers.ensure(
            mix_id, cover_url, page_url=scrape_page, extra_urls=extra or None
        )
        if ok:
            self.note(f"cover cached: {mix_id}")
            self._mark_view_sections(UIViewSection.INTENTS, UIViewSection.PLAYER)
        return ok

    def cover_bytes(self, mix_id: UUID) -> tuple[bytes, str] | None:
        """Return (bytes, media_type) for a local or freshly ensured cover."""
        if mix_id not in self.catalog.mixes:
            return None
        if not self.ensure_cover(mix_id):
            return None
        path = self._covers.path(mix_id)
        data = path.read_bytes()
        return data, cover_media_type(data)

    def _pull_cover_from_peers(self, mix_id: UUID) -> bool:
        """Copy cover bytes from a live Peer when present. Soft-fails."""
        try:
            peers = self._live_peer_handles()
        except Exception as exc:
            if isinstance(exc, (KeyboardInterrupt, SystemExit)):
                raise
            self.note(f"cover peer list failed: {exc}", level=logging.WARNING)
            return False
        for peer in peers:
            try:
                data = peer.cover_bytes(mix_id)
            except Exception as exc:
                if isinstance(exc, (KeyboardInterrupt, SystemExit)):
                    raise
                self.note(
                    f"cover peer pull failed ({peer.name}): {exc}",
                    level=logging.WARNING,
                )
                continue
            if not data:
                continue
            if self._covers.put(mix_id, data):
                self.note(f"cover from peer {peer.name}: {mix_id}")
                self._mark_view_sections(UIViewSection.INTENTS, UIViewSection.PLAYER)
                return True
        return False

    @staticmethod
    def _youtube_vi_cover_urls(mix: Mix | None) -> list[str]:
        """OLAK ``s_p`` fallbacks: first album track (or mix) YouTube video id."""
        if mix is None or mix.platform is not Platform.YOUTUBE:
            return []
        video_ids: list[str] = []
        for track in mix.tracks:
            if track.platform_id and track.platform_id not in video_ids:
                video_ids.append(track.platform_id)
        if mix.platform_id and mix.platform_id not in video_ids:
            video_ids.append(mix.platform_id)
        out: list[str] = []
        for video_id in video_ids:
            for candidate in youtube_vi_cover_urls(video_id):
                if candidate not in out:
                    out.append(candidate)
            if out:
                break
        return out

    # Intent cover stack shows up to 3 thumbs; hydrate that prefix per sequence.
    _COVER_HYDRATE_SEQUENCE_PREFIX = 3

    def hydrate_covers_from_peers(self) -> int:
        """Ensure covers for assignment + sequence-prefix Releases (peer-first).

        Soft-fails per mix. Returns how many covers were newly cached.
        """
        targets = self._cover_hydrate_mix_ids()
        if not targets:
            return 0
        cached = 0
        for mix_id in targets:
            if self.has_local_cover(mix_id):
                continue
            if self.ensure_cover(mix_id):
                cached += 1
        if cached:
            self._mark_view_sections(
                UIViewSection.INTENTS, UIViewSection.PLAYER, UIViewSection.PLAYLOG
            )
            self.note(f"cover hydrate: {cached} new")
        return cached

    def _cover_hydrate_mix_ids(self) -> list[UUID]:
        """Assignment mixes + first N sequence entries per intent (deduped)."""
        seen: set[UUID] = set()
        ordered: list[UUID] = []

        def _add(mix_id: UUID) -> None:
            if mix_id in seen or mix_id not in self.catalog.mixes:
                return
            seen.add(mix_id)
            ordered.append(mix_id)

        for (intent_id, device_id), assignment in self.catalog.assignments.items():
            if device_id != self.device_id or assignment is None:
                continue
            for mix_id in assignment.mix_ids:
                _add(mix_id)
        for sequence in self.catalog.sequences.values():
            for entry in sequence.entries[: self._COVER_HYDRATE_SEQUENCE_PREFIX]:
                _add(entry.mix_id)
        return ordered

    def request_cover_hydrate(self) -> bool:
        """Start ``hydrate_covers_from_peers`` on a daemon thread."""
        thread = threading.Thread(
            target=self._run_cover_hydrate_background,
            daemon=True,
            name="tunebag-cover-hydrate",
        )
        thread.start()
        return True

    def _run_cover_hydrate_background(self) -> None:
        try:
            self.hydrate_covers_from_peers()
        except Exception as exc:
            if isinstance(exc, (KeyboardInterrupt, SystemExit)):
                raise
            self.note(f"cover hydrate failed: {exc}", level=logging.WARNING)

    def intent_folder(self, intent_id: UUID) -> Path:
        """Directory of this device's assigned files for an intent."""
        return self._cache.intent_folder(intent_id)

    def is_metered(self) -> bool:
        return self._metered

    def set_metered(self, metered: bool) -> None:
        """Simulate a metered link (demo switch; no SIM required)."""
        self._metered = bool(metered)
        # Unmetered makes the full assignment actionable; enabling metered only
        # shrinks the window (next fill pass already skips deferred).
        if not self._metered:
            self.request_fill()

    def current_mix(self) -> UUID | None:
        return self._current_mix_id

    def player_display_mix_id(self, intent_id: UUID) -> UUID | None:
        """Mix id for Player chrome: live current, else this Intent's play target.

        Display-only — does not mutate ``_current_mix_id``. Matches Playlog
        ``anchor_mix_id`` (idle upcoming starts at +1). A cache-miss
        ``_current_mix_id`` falls through to the first local play target so Play
        is not stuck on a hole.
        """
        if self._current_mix_id is not None and self._has_local_file(
            self._current_mix_id
        ):
            return self._current_mix_id
        return self._play_target_for_intent(intent_id)

    def set_current_mix(self, mix_id: UUID | None) -> None:
        """Mark the mix in progress (including a resumed one) for the metered cap."""
        if mix_id is not None and mix_id not in self.catalog.mixes:
            raise KeyError(f"unknown mix {mix_id}")
        previous = self._current_mix_id
        if previous is not None and mix_id is not None and previous != mix_id:
            self._record_playlog_advance(previous=previous)
        self._current_mix_id = mix_id
        # Metered window moves with play / skip / continue.
        self.request_fill()

    def is_playing(self) -> bool:
        self._supervise_playback()
        return self._playback.playing

    def play(self, intent_id: UUID, mix_id: UUID | None = None) -> Mix:
        """Supervise local playback of an assigned Release that has Files on this device.

        Resumes from the latest synced playhead when one exists, except when that
        playhead is already at the Release end (then starts at 0). Mixes start the
        cached blob; Albums start the Catalog-ordered track file for the timeline
        position (browser is remote only).
        """
        self._shell_playback = False
        mix, start, continue_next = self._prepare_play_transport(
            intent_id, mix_id=mix_id
        )
        target = mix.id
        self._playback.start(
            mix,
            start,
            intent_id=intent_id,
            continue_next_id=continue_next,
        )
        self._after_transport_begin(intent_id, target)
        return mix

    def begin_shell_transport(
        self, intent_id: UUID, mix_id: UUID | None = None
    ) -> Mix:
        """Arm transport for Shell-hosted decode (no local audio child)."""
        mix, start, continue_next = self._prepare_play_transport(
            intent_id, mix_id=mix_id
        )
        self._shell_playback = True
        target = mix.id
        self._playback.arm_shell_transport(
            mix,
            start,
            intent_id=intent_id,
            continue_next_id=continue_next,
        )
        self._after_transport_begin(intent_id, target)
        return mix

    def playable_local_path(
        self,
        intent_id: UUID,
        mix_id: UUID,
        *,
        timeline_seconds: float | None = None,
    ) -> tuple[Path, float, float]:
        """Resolved Cache path for Shell decode at a Release timeline position.

        Returns ``(path, start_seconds_within_file, timeline_base_seconds)`` where
        ``timeline_base_seconds`` is the Album-timeline offset of file start (0 for Mix).
        """
        if intent_id not in self.catalog.intents:
            raise KeyError(f"unknown intent {intent_id}")
        assignment = self.assignment(intent_id)
        if assignment is None or not assignment.mix_ids:
            raise ValueError("intent has no assignment on this device")
        target = mix_id
        retained_ok = self._is_playlog_previous_retained(target) and self._has_local_file(
            target
        )
        target_mix = self.catalog.mixes.get(target)
        explicit_local_ok = (
            target_mix is not None
            and self._has_local_file(target)
            and (
                retained_ok
                or target == self._current_mix_id
                or target_mix.played
            )
        )
        if (
            target not in assignment.mix_ids
            and not retained_ok
            and not explicit_local_ok
        ):
            raise ValueError("mix is not in this device's assignment")
        if not self._has_local_file(target):
            # Soft miss for Shell — do not kick fill here. Startup / Cache UI
            # already request_fill; stacking origin fetch from playablePath
            # contends the embed GIL and freezes MethodChannel play/skip.
            raise ValueError("mix has no local file")
        mix = self.catalog.mixes[target]
        self._ensure_blob_on_disk(target)
        existing = self.catalog.playheads.get(target)
        timeline = (
            float(timeline_seconds)
            if timeline_seconds is not None
            else float(existing.position_seconds)
            if existing is not None
            else 0.0
        )
        path, start_seconds = self._locate_audio(mix, timeline)
        if mix.kind is ReleaseKind.ALBUM:
            timeline_base = float(timeline) - float(start_seconds)
        else:
            timeline_base = 0.0
        return path, start_seconds, timeline_base

    def report_shell_release_end(self) -> dict[str, object]:
        """Shell-reported natural end: same Events as subprocess supervise.

        Returns an outcome Shell uses to reload decode without trusting the
        ``playing`` flag (pause/OS races can clear it before this call):

        - ``track_advance`` — mid-Album next track (same mix_id, new position)
        - ``release_continue`` — ContinueTo next local Release
        - ``idle`` — release finished with nothing to play, or no-op
        """
        idle: dict[str, object] = {
            "outcome": "idle",
            "mix_id": None,
            "position_seconds": 0.0,
        }
        with self._playback_lock:
            mix_id = self._current_mix_id
            mix = self.catalog.mixes.get(mix_id) if mix_id is not None else None
            if mix is None:
                return idle
            # Shell owns the natural-end signal; do not require playing (pause
            # race). Non-shell callers should not hit this path.
            if not self._shell_playback and not self._playback.playing:
                return idle
            if self._shell_playback and not self._playback.playing:
                # Re-arm so finish_shell_release / ContinueTo see live transport.
                self._playback.playing = True
            previous = 0.0
            if mix_id is not None:
                existing_head = self.catalog.playheads.get(mix_id)
                if existing_head is not None:
                    previous = float(existing_head.position_seconds)
            fallback_next: UUID | None = None
            if self._playback.intent_id is not None:
                fallback_next = self._next_local_assigned(
                    self._playback.intent_id, mix.id, wrap=False
                )
            with self._view_notice_batch():
                intents = self._playback.finish_shell_release(
                    mix,
                    previous_position=previous,
                    fallback_next_id=fallback_next,
                )
                self._apply_playback_intents(intents)
            if intents:
                self._schedule_auto_sync()
                self._mark_view_sections(UIViewSection.PLAYER, UIViewSection.PLAYLOG)
                # Shell owns decode end; never arm subprocess threshold watch.
                if self._playback.playing and not self._shell_playback:
                    self._arm_playback_threshold_watch()
                elif not self._playback.playing:
                    self._cancel_playback_threshold_watch()
            continued = any(isinstance(i, ContinueTo) for i in intents)
            mid_album = (
                mix.kind is ReleaseKind.ALBUM
                and self._playback.playing
                and self._playback.album_index is not None
                and not continued
                and not any(isinstance(i, MarkPlayed) for i in intents)
            )
            current = self._current_mix_id
            position = float(self._playback.position)
            if mid_album and current is not None:
                return {
                    "outcome": "track_advance",
                    "mix_id": str(current),
                    "position_seconds": position,
                }
            if continued and current is not None and self._playback.playing:
                return {
                    "outcome": "release_continue",
                    "mix_id": str(current),
                    "position_seconds": position,
                }
            return {
                "outcome": "idle",
                "mix_id": str(current) if current is not None else None,
                "position_seconds": position,
            }

    def origin_fetch_enabled(self) -> bool:
        return self._origin_fetch_enabled

    def _prepare_play_transport(
        self, intent_id: UUID, *, mix_id: UUID | None
    ) -> tuple[Mix, float, UUID | None]:
        if intent_id not in self.catalog.intents:
            raise KeyError(f"unknown intent {intent_id}")
        assignment = self.assignment(intent_id)
        if assignment is None or not assignment.mix_ids:
            raise ValueError("intent has no assignment on this device")
        if mix_id is not None:
            target = mix_id
        else:
            picked = self._play_target_for_intent(intent_id)
            if picked is None:
                raise ValueError("intent has no assignment on this device")
            target = picked
        retained_ok = self._is_playlog_previous_retained(target) and self._has_local_file(
            target
        )
        target_mix = self.catalog.mixes.get(target)
        explicit_local_ok = (
            mix_id is not None
            and target_mix is not None
            and self._has_local_file(target)
            and (
                retained_ok
                or target == self._current_mix_id
                or target_mix.played
            )
        )
        if (
            target not in assignment.mix_ids
            and not retained_ok
            and not explicit_local_ok
        ):
            raise ValueError("mix is not in this device's assignment")
        if not self._has_local_file(target):
            # Soft miss for Shell — do not kick fill on the transport path
            # (GIL / hostQueue starvation). Caller surfaces not-ready.
            raise ValueError("mix has no local file")
        mix = self.catalog.mixes[target]
        self._skips.cancel(target)
        existing = self.catalog.playheads.get(target)
        start = float(existing.position_seconds) if existing is not None else 0.0
        duration = float(mix.duration_seconds)
        if duration > 0 and start >= duration:
            start = 0.0
        self._ensure_blob_on_disk(target)
        continue_next = self._next_local_assigned(intent_id, target, wrap=False)
        return mix, start, continue_next

    def _after_transport_begin(self, intent_id: UUID, target: UUID) -> None:
        previous = self._current_mix_id
        if previous is not None and previous != target:
            self._record_playlog_advance(previous=previous)
        self._current_mix_id = target
        self._schedule_auto_sync()
        if not self._shell_playback:
            self._arm_playback_threshold_watch()
        self._mark_view_sections(UIViewSection.PLAYER, UIViewSection.PLAYLOG)
        self.request_fill()
        self._request_peers_yield()

    def stop(self, position_seconds: float | None = None) -> None:
        """Stop local playback without marking the mix played; reset playhead to 0.

        ``position_seconds`` is accepted for API compatibility but ignored —
        Stop always commits playhead 0:00 on the current Release. Same-Device
        Playhead updates are causal LWW, so the rewind is accepted without a
        special payload flag.
        """
        del position_seconds  # API compat; Stop always resets to 0.
        # Avoid is_playing()/supervise — Stop must not ContinueTo.
        with self._playback_lock:
            if self._current_mix_id is not None:
                if self._playback.playing:
                    self._playback.freeze()
                self.report_playhead(0.0)
            self._playback.stop()
            self._cancel_playback_threshold_watch()
        # Expiry may have deferred deletion of the mix that was playing.
        self._prune_unassigned_files()
        self._schedule_auto_sync()
        self._mark_view_sections(UIViewSection.PLAYER, UIViewSection.PLAYLOG)

    def yield_playback(self) -> bool:
        """Pause if locally playing so a Peer can take over audio.

        No-op when idle so idle Peers do not rewrite playheads. Returns whether
        this Device yielded.
        """
        # Avoid is_playing()/supervise — yield is Pause, not natural end.
        if not self._playback.playing:
            return False
        self.pause()
        return True

    def pause(self, position_seconds: float | None = None) -> None:
        """Pause local playback; keep current mix and intent for resume.

        Always commits the playhead (optional explicit position, else frozen clock).
        Does not call ``is_playing()``: that supervises and would ContinueTo when
        the audio child has already exited (stop/restart race or early exit).
        """
        # Avoid is_playing()/supervise — Pause must not ContinueTo / MarkPlayed.
        with self._playback_lock:
            if self._playback.playing:
                self._playback.freeze()
            pos = (
                float(position_seconds)
                if position_seconds is not None
                else self._playback.position
            )
            if self._current_mix_id is not None:
                self.report_playhead(pos)
            if self._playback.playing:
                self._playback.pause_audio()
            else:
                # Ensure a stuck child cannot keep making sound after Pause.
                self._player.stop()
            self._cancel_playback_threshold_watch()
        # Playhead ticks skip auto-sync; flush to peers on transport boundaries.
        self._schedule_auto_sync()
        self._mark_view_sections(UIViewSection.PLAYER, UIViewSection.PLAYLOG)

    def skip(self, intent_id: UUID | None = None) -> Mix:
        """Advance to the next local assigned mix without marking the current played.

        Schedules a local 5‑minute skip delay for the abandoned mix. After the
        delay, a sticky SKIPPED event runs Sequence fillup (drop from Sequences;
        keep remaining queued order; append if hours need it) without setting
        played.
        """
        t0 = time.monotonic()
        # Coalesce Event + play sync so Skip returns after local transport work.
        with self._defer_auto_sync():
            self.commit_pending_skips()
            resolved = intent_id if intent_id is not None else self._playback.intent_id
            if resolved is None:
                raise ValueError("no intent to skip within")
            if resolved not in self.catalog.intents:
                raise KeyError(f"unknown intent {resolved}")
            assignment = self.assignment(resolved)
            if assignment is None or not assignment.mix_ids:
                raise ValueError("intent has no assignment on this device")
            current = self._current_mix_id
            next_id = self._next_local_assigned(resolved, current, wrap=True)
            if next_id is None:
                raise ValueError("no other local mix to skip to")
            if current is not None and current in self.catalog.mixes:
                mix = self.catalog.mixes[current]
                if not mix.played and not mix.skipped:
                    self._skips.start(current, self.device.id, now=self._clock())
            self._playback.freeze()
            if current is not None:
                self.report_playhead(self._playback.position)
            if self._shell_playback:
                result = self.begin_shell_transport(resolved, next_id)
            else:
                result = self.play(resolved, next_id)
        self.note(
            f"skip took {(time.monotonic() - t0) * 1000:.0f}ms",
            level=logging.DEBUG,
        )
        return result

    def _next_local_assigned(
        self, intent_id: UUID, current: UUID | None, *, wrap: bool
    ) -> UUID | None:
        """Next local File in assignment order after ``current``.

        When ``wrap`` is True (Skip), wraps to the first local id and returns
        None only when there is no other local release. When ``wrap`` is False
        (natural end), returns the next later local id or None at the end.
        """
        assignment = self.assignment(intent_id)
        if assignment is None or not assignment.mix_ids:
            return None
        local_ids = [mid for mid in assignment.mix_ids if self._has_local_file(mid)]
        if not local_ids:
            return None
        if current in local_ids:
            idx = local_ids.index(current)
            if wrap:
                next_id = local_ids[(idx + 1) % len(local_ids)]
                return None if next_id == current else next_id
            if idx + 1 >= len(local_ids):
                return None
            return local_ids[idx + 1]
        return local_ids[0] if wrap else None

    def playback_position(self) -> float:
        """Current local playback position (including a mid-mix resume point)."""
        self._supervise_playback()
        mix = (
            self.catalog.mixes.get(self._current_mix_id)
            if self._current_mix_id is not None
            else None
        )
        return self._playback.live_position(mix)

    def _maybe_commit_threshold_playhead(
        self, mix: Mix | None, position_seconds: float
    ) -> None:
        """No mid-song Last heard / Played; natural end emits those."""
        return

    def _arm_playback_threshold_watch(self) -> None:
        """While playing, supervise natural end every second without UI polls."""
        self._cancel_playback_threshold_watch()

        def _fire() -> None:
            self._playback_threshold_timer = None
            self._playback_threshold_tick()

        timer = threading.Timer(_PLAYBACK_THRESHOLD_WATCH_SECONDS, _fire)
        timer.daemon = True
        self._playback_threshold_timer = timer
        timer.start()

    def _cancel_playback_threshold_watch(self) -> None:
        if self._playback_threshold_timer is not None:
            self._playback_threshold_timer.cancel()
            self._playback_threshold_timer = None

    def _playback_threshold_tick(self) -> None:
        if not self._playback.playing:
            return
        try:
            was_playing = True
            self._supervise_playback()
            if not self._playback.playing:
                if was_playing:
                    self._mark_view_sections(UIViewSection.PLAYER)
                return
            mix = (
                self.catalog.mixes.get(self._current_mix_id)
                if self._current_mix_id is not None
                else None
            )
            pos = self._playback.live_position(mix)
            self._maybe_commit_threshold_playhead(mix, pos)
        except Exception as exc:
            self.note(
                f"playback threshold watch failed: {exc}",
                level=logging.WARNING,
            )
        if self._playback.playing:
            self._arm_playback_threshold_watch()

    def playing_intent_id(self) -> UUID | None:
        return self._playback.intent_id

    def report_playhead(self, position_seconds: float) -> Playhead:
        """Update the playhead for the current mix (mid-play; no completion)."""
        mix_id = self._current_mix_id
        if mix_id is None:
            raise ValueError("no current mix")
        mix = self.catalog.mixes.get(mix_id)
        if mix is None:
            raise KeyError(f"unknown mix {mix_id}")
        previous = 0.0
        existing_head = self.catalog.playheads.get(mix_id)
        if existing_head is not None:
            previous = float(existing_head.position_seconds)
        pos = float(position_seconds)
        with self._view_notice_batch():
            intents = self._playback.note_position(
                mix,
                pos,
                previous_position=previous,
            )
            self._apply_playback_intents(intents)
        # Keep album_index aligned with playhead, but never jump *forward* from
        # a tick alone: album_timeline_location treats an exact track boundary
        # as the next track, which would make finish_shell_release skip a track
        # after natural-end's final playhead. seek() still sets the index
        # explicitly when the listener jumps ahead.
        if self._shell_playback:
            if mix.kind is ReleaseKind.ALBUM and mix.tracks:
                index, _ = album_timeline_location(mix, pos)
                current = self._playback.album_index
                if current is None or index <= current:
                    self._playback.album_index = index
            else:
                self._playback.album_index = None
        return self.catalog.playheads[mix_id]

    def seek(self, position_seconds: float) -> Playhead:
        """Seek the current mix: sync playhead and restart local audio if playing."""
        mix_id = self._current_mix_id
        if mix_id is None:
            raise ValueError("no current mix")
        mix = self.catalog.mixes.get(mix_id)
        if mix is None:
            raise KeyError(f"unknown mix {mix_id}")
        pos = clamp_seek_position(position_seconds, float(mix.duration_seconds))
        if self._shell_playback:
            head = self.report_playhead(pos)
            if mix.kind is ReleaseKind.ALBUM and mix.tracks:
                index, _ = album_timeline_location(mix, pos)
                self._playback.album_index = index
            else:
                self._playback.album_index = None
            self._schedule_auto_sync()
            self._mark_view_sections(UIViewSection.PLAYER)
            return head
        was_playing = self.is_playing()
        head = self.report_playhead(pos)
        self._playback.seek(
            mix,
            pos,
            was_playing=was_playing,
            keep_playing=self.is_playing(),
        )
        # Playhead ticks skip auto-sync; flush to peers on transport boundaries.
        self._schedule_auto_sync()
        self._mark_view_sections(UIViewSection.PLAYER)
        return head

    def _locate_audio(self, mix: Mix, timeline_seconds: float) -> tuple[Path, float]:
        """Resolve Cache path + within-file offset for a Release timeline position."""
        if mix.kind is ReleaseKind.ALBUM:
            if not mix.tracks:
                raise ValueError("album has no tracks")
            index, offset = album_timeline_location(mix, timeline_seconds)
            track_path = self._cache.album_track_path(mix, index)
            if not track_path.is_file():
                raise FileNotFoundError(f"album track missing: {track_path}")
            return track_path, offset
        blob = self._ensure_blob_on_disk(mix.id)
        return blob, float(timeline_seconds)

    def _apply_playback_intents(self, intents: list[PlaybackIntent]) -> None:
        """Translate supervisor intents into Events / auto-continue play()."""
        for intent in intents:
            if isinstance(intent, ReportPlayhead):
                self._append_and_apply(
                    EventType.PLAYHEAD,
                    {
                        "mix_id": str(intent.mix_id),
                        "position_seconds": intent.position_seconds,
                    },
                )
            elif isinstance(intent, EmitLastHeard):
                self._append_and_apply(
                    EventType.LAST_HEARD,
                    {"mix_id": str(intent.mix_id)},
                )
            elif isinstance(intent, MarkPlayed):
                self.mark_played(intent.mix_id)
            elif isinstance(intent, ContinueTo):
                self._continue_to_mix(intent.intent_id, intent.mix_id)

    def _continue_to_mix(self, intent_id: UUID, mix_id: UUID) -> None:
        """Play the next assignment Release; on miss, retry once with a fresh next."""
        finished_id = self._current_mix_id
        transport = (
            self.begin_shell_transport
            if self._shell_playback
            else self.play
        )
        try:
            transport(intent_id, mix_id)
            return
        except (ValueError, KeyError, FileNotFoundError) as exc:
            self.note(
                f"auto-continue failed for {mix_id}: {exc}",
                level=logging.WARNING,
            )
        fallback = self._next_local_assigned(
            intent_id, finished_id, wrap=False
        )
        if fallback is None or fallback == mix_id:
            return
        try:
            transport(intent_id, fallback)
        except (ValueError, KeyError, FileNotFoundError) as exc:
            self.note(
                f"auto-continue fallback failed for {fallback}: {exc}",
                level=logging.WARNING,
            )

    def _supervise_playback(self) -> None:
        """Advance Album tracks; on release end, continue to the next local assignment."""
        if self._shell_playback:
            return
        with self._playback_lock:
            if not self._playback.playing or self._player.is_alive():
                return
            mix_id = self._current_mix_id
            mix = self.catalog.mixes.get(mix_id) if mix_id is not None else None
            previous = 0.0
            if mix_id is not None:
                existing_head = self.catalog.playheads.get(mix_id)
                if existing_head is not None:
                    previous = float(existing_head.position_seconds)
            fallback_next: UUID | None = None
            if mix is not None and self._playback.intent_id is not None:
                fallback_next = self._next_local_assigned(
                    self._playback.intent_id, mix.id, wrap=False
                )
            with self._view_notice_batch():
                intents = self._playback.supervise(
                    mix,
                    previous_position=previous,
                    fallback_next_id=fallback_next,
                )
                self._apply_playback_intents(intents)
            if intents:
                # Track advance / release end: flush playhead (and ContinueTo) to peers.
                self._schedule_auto_sync()
                self._mark_view_sections(UIViewSection.PLAYER, UIViewSection.PLAYLOG)
                if self._playback.playing:
                    self._arm_playback_threshold_watch()
                else:
                    self._cancel_playback_threshold_watch()

    def mark_played(self, mix_id: UUID | None = None) -> Mix:
        """Mark a mix played (natural end-of-Release, or internal helper).

        Sequence fillup drops the mix from Sequences, keeps remaining queued
        order, and appends only if device hours need it. Does not stop playback
        or advance. The played file is deleted once a replacement is local and
        the mix is no longer current.
        """
        target = mix_id if mix_id is not None else self._current_mix_id
        if target is None:
            raise ValueError("no mix to mark played")
        if target not in self.catalog.mixes:
            raise KeyError(f"unknown mix {target}")
        self._skips.cancel(target)
        if not self.catalog.mixes[target].played:
            # Defer auto-sync across PLAYED + fillup so Peers never pull Played without
            # the matching SEQUENCE_BUILT (Rust PeerSync.defer_nudge parity).
            with self._defer_auto_sync():
                with self._view_notice_batch():
                    self._append_and_apply(EventType.PLAYED, {"mix_id": str(target)})
                    self._maintenance.after_catalog_change(
                        CatalogChange(
                            CatalogChangeReason.MARK_PLAYED,
                            mix_id=target,
                        )
                    )
        return self.catalog.mixes[target]

    def mark_played_and_continue(
        self, intent_id: UUID | None = None
    ) -> Mix:
        """Companion Mark played: Last heard + Played, then next local (wrap).

        Unlike Skip, does not schedule Skipped. Unlike natural end, wraps like
        Skip when choosing the next local File. If there is no other local
        Release, stays on the current one after marking.
        """
        t0 = time.monotonic()
        current = self._current_mix_id
        if current is None:
            raise ValueError("no mix to mark played")
        if current not in self.catalog.mixes:
            raise KeyError(f"unknown mix {current}")
        mix = self.catalog.mixes[current]
        resolved = (
            intent_id if intent_id is not None else self._playback.intent_id
        )
        with self._view_notice_batch():
            with self._defer_auto_sync():
                if self.is_playing():
                    self._playback.freeze()
                # Reset like Stop so re-listen / stay-on-current starts at 0:00
                # (natural end still leaves playhead at duration).
                self.report_playhead(0.0)
                self._append_and_apply(
                    EventType.LAST_HEARD, {"mix_id": str(current)}
                )
                marked = self.mark_played(current)
                if resolved is None or resolved not in self.catalog.intents:
                    self.note(
                        f"mark_played_and_continue took "
                        f"{(time.monotonic() - t0) * 1000:.0f}ms",
                        level=logging.DEBUG,
                    )
                    return marked
                next_id = self._next_local_assigned(
                    resolved, current, wrap=True
                )
                if next_id is None:
                    # Stay on current at 0:00; stop audio so position matches.
                    if self._playback.playing:
                        self._playback.pause_audio()
                    self._cancel_playback_threshold_watch()
                    self._mark_view_sections(
                        UIViewSection.PLAYER, UIViewSection.PLAYLOG
                    )
                    self.note(
                        f"mark_played_and_continue took "
                        f"{(time.monotonic() - t0) * 1000:.0f}ms",
                        level=logging.DEBUG,
                    )
                    return marked
                # Shell-hosted decode keeps transport armed without a local child.
                if self._shell_playback:
                    result = self.begin_shell_transport(resolved, next_id)
                else:
                    result = self.play(resolved, next_id)
        self.note(
            f"mark_played_and_continue took {(time.monotonic() - t0) * 1000:.0f}ms",
            level=logging.DEBUG,
        )
        return result

    def shutdown(self) -> None:
        """Stop local audio and cancel playback watches (process exit / app lifespan)."""
        self._cancel_playback_threshold_watch()
        self._playback.stop()

    def mix(self, mix_id: UUID) -> Mix | None:
        return self.catalog.mixes.get(mix_id)

    def playhead(self, mix_id: UUID) -> Playhead | None:
        return self.catalog.playheads.get(mix_id)

    def suggest_tags(self, prefix: str = "", limit: int = 6) -> list[str]:
        """Tags already in the catalog that match the prefix (popularity order)."""
        return self.catalog.suggest_tags(prefix, limit=limit)

    def later_features(self) -> list[str]:
        """Planned later features shown when the demo player closes (not implemented)."""
        return _load_later_features()

    @property
    def fill_in_progress(self) -> bool:
        return self._cache_fill.fill_in_progress

    @property
    def sync_in_progress(self) -> bool:
        with self._sync_lock:
            return self._sync_in_progress

    def request_sync(self, *, fill: bool = False) -> bool:
        """Start catalog ``sync`` on a daemon thread (single-flight).

        Auto-sync is catalog-only by default (``fill=False``). Pass ``fill=True``
        to also ``request_fill`` after the pull (manual Sync still does that
        itself). If a sync is already running, coalesce another pass when it
        finishes (OR-ing the fill flag). Returns True if a new thread started.
        """
        with self._sync_lock:
            if self._sync_in_progress:
                self._sync_pending = True
                self._sync_pending_fill = self._sync_pending_fill or fill
                return False
            self._sync_in_progress = True
            self._sync_pending = False
            self._sync_pending_fill = fill
            started_fill = fill
        thread = threading.Thread(
            target=self._run_sync_background,
            kwargs={"fill": started_fill},
            daemon=True,
            name="tunebag-sync",
        )
        thread.start()
        return True

    def wait_for_sync(self, timeout: float = 30.0) -> None:
        """Block until no background sync is running (for tests)."""
        deadline = time.monotonic() + timeout
        while self.sync_in_progress:
            if time.monotonic() >= deadline:
                raise TimeoutError("sync still in progress")
            time.sleep(0.05)

    def _run_sync_background(self, *, fill: bool = False) -> None:
        try:
            while True:
                try:
                    # Use the unlocked body: this thread already owns single-flight
                    # via ``_sync_in_progress``; ``sync()`` would still serialize vs UI.
                    with self._sync_exec_lock:
                        self._sync_body(fill=False)
                    if fill:
                        self.request_fill()
                except Exception as exc:
                    if isinstance(exc, (KeyboardInterrupt, SystemExit)):
                        raise
                    self.note(f"auto-sync failed: {exc}", level=logging.WARNING)
                with self._sync_lock:
                    if not self._sync_pending:
                        self._sync_in_progress = False
                        return
                    fill = self._sync_pending_fill
                    self._sync_pending = False
                    self._sync_pending_fill = False
        except BaseException:
            with self._sync_lock:
                self._sync_in_progress = False
                self._sync_pending = False
                self._sync_pending_fill = False
            raise

    def request_fill(
        self,
        *,
        override_intent_id: UUID | None = None,
        override_all_intents: bool = False,
    ) -> bool:
        """Start ``fill_caches`` on a daemon thread (single-flight).

        Delegates to Cache fill. Returns True if a new thread was started,
        False if coalesced onto the in-progress fill.
        """
        return self._cache_fill.request_fill(
            override_intent_id=override_intent_id,
            override_all_intents=override_all_intents,
        )

    def wait_for_fill(self, timeout: float = 30.0) -> None:
        """Block until no background fill is running (for tests)."""
        self._cache_fill.wait_for_fill(timeout=timeout)

    def fill_caches(
        self,
        *,
        override_intent_id: UUID | None = None,
        override_all_intents: bool = False,
    ) -> int:
        """Fill this device's assignments from peers or origin.

        Delegates the sync pass (and in-progress coalesce) to Cache fill.
        """
        return self._cache_fill.fill_caches(
            override_intent_id=override_intent_id,
            override_all_intents=override_all_intents,
        )

    def fill_now(self, intent_id: UUID) -> int:
        """One-shot origin fill of one intent to full device hours, then the cap returns."""
        if intent_id not in self.catalog.intents:
            raise KeyError(f"unknown intent {intent_id}")
        return self.fill_caches(override_intent_id=intent_id)

    def fill_all(self) -> int:
        """One-shot origin fill of every intent to full device hours, then the cap returns."""
        return self.fill_caches(override_all_intents=True)

    def add_artists(
        self,
        urls: list[str],
        *,
        min_duration_seconds: int = DEFAULT_MIN_DURATION_SECONDS,
    ) -> list[Mix]:
        """List own uploads for each artist URL and write catalog rows only.

        Re-adding a URL already in the catalog reuses that Artist and only
        appends uploads not already present (by platform + platform id).
        Source listing may run concurrently; Catalog writes are serialized under
        ``_artist_ingest_lock`` with a live platform-key recheck before append.
        """
        self.note(f"add artists start · {len(urls)} URL(s)")
        added: list[Mix] = []
        for url in urls:
            self.note(f"fetch artist list start: {url}")
            try:
                listing = self.source.list_uploads(url)
            except Exception as exc:
                if isinstance(exc, (KeyboardInterrupt, SystemExit)):
                    raise
                self.note(
                    f"fetch artist list failed: {url}: {exc}",
                    level=logging.WARNING,
                )
                raise
            # Catalog apply stays in the batch; cover HTTP stays outside so SSE
            # is not held across image downloads.
            cover_jobs: list[tuple[UUID, str, str]] = []
            artist_cover_jobs: list[tuple[UUID, str, bool] | None] = []
            with self._artist_ingest_lock:
                with self._view_notice_batch():
                    artist = self._artist_by_url(listing.url) or self._artist_by_url(
                        url
                    )
                    if artist is None:
                        image_url = (
                            listing.image_url.strip()
                            if isinstance(listing.image_url, str)
                            and listing.image_url.strip()
                            else None
                        )
                        artist = Artist(
                            platform=listing.platform,
                            platform_id=listing.platform_id,
                            name=listing.name,
                            url=listing.url,
                            image_url=image_url,
                        )
                        payload: dict[str, Any] = {
                            "id": str(artist.id),
                            "platform": artist.platform.value,
                            "platform_id": artist.platform_id,
                            "name": artist.name,
                            "url": artist.url,
                        }
                        if image_url:
                            payload["image_url"] = image_url
                        self._append_and_apply(EventType.ARTIST_ADDED, payload)
                    kept = 0
                    by_platform = self._mixes_by_platform_key()
                    for upload in listing.uploads:
                        mix = release_from_upload(
                            artist.id, upload, min_duration_seconds
                        )
                        if mix is None:
                            continue
                        key = (mix.platform, mix.platform_id)
                        if key in by_platform:
                            existing = by_platform[key]
                            if (
                                upload.cover_url
                                and not self.has_local_cover(existing.id)
                            ):
                                cover_jobs.append(
                                    (existing.id, upload.cover_url, upload.url)
                                )
                            by_platform[key] = self._backfill_release_year(
                                existing, upload.release_year
                            )
                            continue
                        self._append_and_apply(
                            EventType.MIX_ADDED, encode_mix_added(mix)
                        )
                        stored = self.catalog.mixes[mix.id]
                        added.append(stored)
                        by_platform[key] = stored
                        if upload.cover_url:
                            cover_jobs.append(
                                (stored.id, upload.cover_url, upload.url)
                            )
                        kept += 1
                    artist_cover_jobs.append(
                        self._sync_artist_image(artist.id, listing)
                    )
            for mix_id, cover_url, page_url in cover_jobs:
                self.ensure_cover(mix_id, cover_url, page_url=page_url)
            for job in artist_cover_jobs:
                if job is not None:
                    artist_id, image_url, force = job
                    self.ensure_artist_cover(artist_id, image_url, force=force)
            self.note(
                f"fetch artist list end: {listing.name} · "
                f"{len(listing.uploads)} upload(s), {kept} mix(es) added"
            )
        self.note(f"add artists end · {len(added)} mix(es)")
        self._maintenance.after_catalog_change(
            CatalogChange(
                CatalogChangeReason.ARTIST_INGEST,
                mixes_added=bool(added),
            )
        )
        return added

    def refresh_artists(
        self,
        artist_ids: list[UUID] | None = None,
        *,
        min_duration_seconds: int = DEFAULT_MIN_DURATION_SECONDS,
    ) -> list[Mix]:
        """Re-list known artists' own uploads; add new catalog rows only.

        Also backfills local cover art for known Releases that still lack a
        cached image when the listing exposes a cover URL, and backfills
        missing ``release_year`` onto Catalog when the listing provides one.
        Source listing may run concurrently; Catalog writes are serialized under
        ``_artist_ingest_lock`` with a live platform-key recheck before append.
        """
        if artist_ids:
            artists: list[Artist] = []
            for artist_id in artist_ids:
                artist = self.catalog.artists.get(artist_id)
                if artist is None:
                    raise KeyError(f"unknown artist {artist_id}")
                artists.append(artist)
        else:
            artists = list(self.catalog.artists.values())

        self.note(f"refresh artists start · {len(artists)} artist(s)")
        added: list[Mix] = []
        # Pre-pass: latest mix cover_url → artist image before slow re-lists.
        pre_jobs: list[tuple[UUID, str, bool]] = []
        with self._artist_ingest_lock:
            with self._view_notice_batch():
                for artist in artists:
                    job = self._sync_artist_image_from_catalog(artist.id)
                    if job is not None:
                        pre_jobs.append(job)
        for artist_id, image_url, force in pre_jobs:
            self.ensure_artist_cover(artist_id, image_url, force=force)

        for artist in artists:
            self.note(f"fetch artist list start: {artist.url}")
            try:
                listing = self.source.list_uploads(artist.url)
            except Exception as exc:
                if isinstance(exc, (KeyboardInterrupt, SystemExit)):
                    raise
                self.note(
                    f"fetch artist list failed: {artist.url}: {exc}",
                    level=logging.WARNING,
                )
                continue
            cover_jobs: list[tuple[UUID, str, str]] = []
            artist_cover_job: tuple[UUID, str, bool] | None = None
            with self._artist_ingest_lock:
                with self._view_notice_batch():
                    kept = 0
                    by_platform = self._mixes_by_platform_key()
                    for upload in listing.uploads:
                        mix = release_from_upload(
                            artist.id, upload, min_duration_seconds
                        )
                        if mix is None:
                            continue
                        key = (mix.platform, mix.platform_id)
                        if key in by_platform:
                            existing = by_platform[key]
                            if (
                                upload.cover_url
                                and not self.has_local_cover(existing.id)
                            ):
                                cover_jobs.append(
                                    (existing.id, upload.cover_url, upload.url)
                                )
                            by_platform[key] = self._backfill_release_year(
                                existing, upload.release_year
                            )
                            continue
                        self._append_and_apply(
                            EventType.MIX_ADDED, encode_mix_added(mix)
                        )
                        stored = self.catalog.mixes[mix.id]
                        added.append(stored)
                        by_platform[key] = stored
                        if upload.cover_url:
                            cover_jobs.append(
                                (stored.id, upload.cover_url, upload.url)
                            )
                        kept += 1
                    artist_cover_job = self._sync_artist_image(artist.id, listing)
            for mix_id, cover_url, page_url in cover_jobs:
                self.ensure_cover(mix_id, cover_url, page_url=page_url)
            if artist_cover_job is not None:
                artist_id, image_url, force = artist_cover_job
                self.ensure_artist_cover(artist_id, image_url, force=force)
            self.note(
                f"fetch artist list end: {artist.name} · "
                f"{len(listing.uploads)} upload(s), {kept} mix(es) added"
            )
        self.note(f"refresh artists end · {len(added)} mix(es)")
        self._maintenance.after_catalog_change(
            CatalogChange(
                CatalogChangeReason.ARTIST_INGEST,
                mixes_added=bool(added),
            )
        )
        return added

    def _backfill_release_year(
        self, existing: Mix, release_year: int | None
    ) -> Mix:
        """Append MIX_ADDED when Catalog lacks a year and the listing has one."""
        if release_year is None or existing.release_year is not None:
            return existing
        updated = existing.model_copy(update={"release_year": int(release_year)})
        self._append_and_apply(EventType.MIX_ADDED, encode_mix_added(updated))
        return self.catalog.mixes[existing.id]

    def _resolve_artist_image_url(
        self, artist_id: UUID, listing: ArtistListing
    ) -> str | None:
        if isinstance(listing.image_url, str) and listing.image_url.strip():
            return listing.image_url.strip()
        best: Mix | None = None
        for mix in self.catalog.mixes.values():
            if mix.artist_id != artist_id:
                continue
            if not mix.cover_url:
                continue
            if best is None or _mix_cover_beats(mix, best):
                best = mix
        return best.cover_url if best is not None else None

    def _sync_artist_image(
        self, artist_id: UUID, listing: ArtistListing
    ) -> tuple[UUID, str, bool] | None:
        """Persist resolved image_url; return ensure job (force when URL changed)."""
        return self._apply_resolved_artist_image(
            artist_id, self._resolve_artist_image_url(artist_id, listing)
        )

    def _sync_artist_image_from_catalog(
        self, artist_id: UUID
    ) -> tuple[UUID, str, bool] | None:
        """Refresh pre-pass: keep existing image_url or set latest mix cover_url."""
        artist = self.catalog.artists.get(artist_id)
        current = (
            artist.image_url.strip()
            if artist is not None
            and isinstance(artist.image_url, str)
            and artist.image_url.strip()
            else None
        )
        if current:
            return (artist_id, current, False)
        best: Mix | None = None
        for mix in self.catalog.mixes.values():
            if mix.artist_id != artist_id or not mix.cover_url:
                continue
            if best is None or _mix_cover_beats(mix, best):
                best = mix
        resolved = best.cover_url if best is not None else None
        return self._apply_resolved_artist_image(artist_id, resolved)

    def _apply_resolved_artist_image(
        self, artist_id: UUID, resolved: str | None
    ) -> tuple[UUID, str, bool] | None:
        if not resolved:
            return None
        artist = self.catalog.artists.get(artist_id)
        current = artist.image_url if artist is not None else None
        if current == resolved:
            return (artist_id, resolved, False)
        self._append_and_apply(
            EventType.ARTIST_UPDATED,
            {"id": str(artist_id), "image_url": resolved},
        )
        return (artist_id, resolved, True)

    def ensure_artist_cover(
        self, artist_id: UUID, url: str | None = None, *, force: bool = False
    ) -> bool:
        """Ensure local bytes for an artist image under covers/<artist_id>."""
        if force:
            self._covers.remove(artist_id)
        if self._covers.has(artist_id):
            return True
        if self._pull_cover_from_peers(artist_id):
            self._mark_view_sections(
                UIViewSection.MIXES, UIViewSection.INTENTS, UIViewSection.PLAYER
            )
            return True
        # Dead YouTube OLAK s_p URLs: reuse a Release cover already on disk.
        if self._copy_local_mix_cover_to_artist(artist_id):
            return True
        cover_url = url
        if not cover_url:
            artist = self.catalog.artists.get(artist_id)
            cover_url = artist.image_url if artist is not None else None
        if not cover_url:
            return False
        ok = self._covers.ensure(artist_id, cover_url)
        if ok:
            self.note(f"artist cover cached: {artist_id}")
            self._mark_view_sections(
                UIViewSection.MIXES, UIViewSection.INTENTS, UIViewSection.PLAYER
            )
        return ok

    def _copy_local_mix_cover_to_artist(self, artist_id: UUID) -> bool:
        best: Mix | None = None
        for mix in self.catalog.mixes.values():
            if mix.artist_id != artist_id or not self.has_local_cover(mix.id):
                continue
            if best is None or _mix_cover_beats(mix, best):
                best = mix
        if best is None:
            return False
        path = self._covers.path(best.id)
        try:
            data = path.read_bytes()
        except OSError:
            return False
        if not data:
            return False
        try:
            self._covers.path(artist_id).parent.mkdir(parents=True, exist_ok=True)
            self._covers.path(artist_id).write_bytes(data)
        except OSError:
            return False
        self.note(f"artist cover copied from mix: {artist_id}")
        self._mark_view_sections(
            UIViewSection.MIXES, UIViewSection.INTENTS, UIViewSection.PLAYER
        )
        return True

    def _known_platform_keys(self) -> set[tuple[Platform, str]]:
        return {(m.platform, m.platform_id) for m in self.catalog.mixes.values()}

    def _mixes_by_platform_key(self) -> dict[tuple[Platform, str], Mix]:
        return {(m.platform, m.platform_id): m for m in self.catalog.mixes.values()}

    def _artist_by_url(self, url: str) -> Artist | None:
        key = _normalize_artist_url(url)
        for artist in self.catalog.artists.values():
            if _normalize_artist_url(artist.url) == key:
                return artist
        return None

    def pair(self, payload: dict[str, Any]) -> Device:
        """In-process helper for tests.

        When the peer agent is reachable, runs a full dual-confirmed session.
        Otherwise applies local trust only (HTTP no longer exposes this path).
        """
        peer_agent = self._find_agent_for_payload(payload)
        if peer_agent is not None:
            return self.pair_with(peer_agent)
        return self._trust_payload(payload)

    def pair_with(self, host: DeviceAgent) -> Device:
        """Guest completes mutual pairing with an in-process host (both auto-confirm)."""
        if host is self:
            raise ValueError("cannot pair with self")
        host.start_pairing_session()
        status = host.pairing_session_status(include_pin=True)
        pin = status["pin"]
        assert isinstance(pin, str)
        self.join_pairing_session(pin=pin, host_agent=host)
        host.confirm_pairing_session()  # host first; may still wait for guest
        peer = self.confirm_pairing_session()
        if peer is None:
            peer = self.refresh_pairing_session_trust()
        if peer is None:
            raise ValueError("pairing did not complete")
        return peer

    def unpair(self, device_id: UUID) -> None:
        """Revoke trust in a Peer via a replicated DEVICE_UNPAIRED event."""
        if device_id == self.device.id:
            raise ValueError("cannot unpair this Device")
        self._append_and_apply(EventType.DEVICE_UNPAIRED, {"id": str(device_id)})
        # Hours/assignments cleared in apply; drop Cache blobs only that peer needed.
        self._prune_unassigned_files()

    def rename_device(self, name: str) -> dict[str, Any]:
        """Change this Device's display name; appends replicated DEVICE_RENAMED."""
        safe = (
            name.strip()
            .replace("/", "_")
            .replace("\\", "_")
            .replace("\0", "_")
        )
        if not safe:
            raise ValueError("name required")
        if safe == self.device.name:
            return {
                "ok": True,
                "unchanged": True,
                "name": safe,
                "localDevice": {"id": str(self.device.id), "name": safe},
            }
        self.device = self.device.model_copy(update={"name": safe})
        self._append_and_apply(
            EventType.DEVICE_RENAMED,
            {"id": str(self.device.id), "name": safe},
        )
        self._schedule_auto_sync()
        return {
            "ok": True,
            "unchanged": False,
            "name": safe,
            "localDevice": {"id": str(self.device.id), "name": safe},
        }

    def start_pairing_session(self) -> dict[str, Any]:
        """Host: open an ephemeral pairing session and show its PIN locally."""
        now = time.monotonic()
        session_id = secrets.token_urlsafe(16)
        pin = generate_pairing_pin()
        self._pairing_session = {
            "role": "host",
            "session_id": session_id,
            "pin": pin,
            "expires_at": now + PIN_TTL_SECONDS,
            "state": "waiting",
            "attempts": 0,
            "host_confirmed": False,
            "guest_confirmed": False,
            "guest_payload": None,
            "guest_nonce": None,
            "sas": None,
            "peer_name": None,
            "peer_url": None,
        }
        self._refresh_advertisement()
        self._arm_pairing_expiry_notice()
        self._mark_pairing_session()
        return self.pairing_session_status(include_pin=True)

    def pairing_session_status(self, *, include_pin: bool = False) -> dict[str, Any]:
        """Current pairing session view (PIN only when include_pin for local host UI)."""
        session = self._pairing_session
        if session is None:
            return {"active": False}
        if self._pairing_session_expired(session) and session["state"] not in {
            "complete",
            "cancelled",
        }:
            session["state"] = "cancelled"
            self._cancel_pairing_expiry_notice()
            self._mark_pairing_session()
        out: dict[str, Any] = {
            "active": session["state"] not in {"complete", "cancelled"},
            "role": session["role"],
            "session_id": session["session_id"],
            "state": session["state"],
            "expires_at_monotonic": session["expires_at"],
            "host_confirmed": session["host_confirmed"],
            "guest_confirmed": session["guest_confirmed"],
            "sas": session.get("sas"),
            "peer_name": session.get("peer_name"),
            "peer_device_id": (session.get("guest_payload") or {}).get("device_id")
            if session["role"] == "host"
            else session.get("host_device_id"),
        }
        if include_pin and session["role"] == "host" and session["state"] in {
            "waiting",
            "pending_confirm",
        }:
            out["pin"] = session["pin"]
            if self.base_url:
                out["offer"] = ephemeral_pair_offer(
                    url=self.base_url,
                    session_id=session["session_id"],
                    pin=session["pin"],
                )
        return out

    def cancel_pairing_session(self) -> dict[str, Any]:
        session = self._pairing_session
        if session is None:
            return {"active": False, "state": "cancelled"}
        if session["role"] == "guest" and session.get("host_url"):
            try:
                self._http_pair_cancel(session["host_url"], session["session_id"])
            except Exception as exc:
                if isinstance(exc, (KeyboardInterrupt, SystemExit)):
                    raise
                self.note(f"pair cancel notify failed: {exc}", level=logging.WARNING)
        elif session["role"] == "host":
            pass
        session["state"] = "cancelled"
        self._cancel_pairing_expiry_notice()
        self._refresh_advertisement()
        self._mark_pairing_session()
        return self.pairing_session_status()

    def receive_pair_cancel(self, session_id: str) -> dict[str, Any]:
        """Host: guest cancelled; burn the session."""
        session = self._require_host_session(session_id)
        session["state"] = "cancelled"
        self._cancel_pairing_expiry_notice()
        self._refresh_advertisement()
        self._mark_pairing_session()
        return self.pairing_session_status()

    def join_pairing_session(
        self,
        *,
        pin: str,
        host_agent: DeviceAgent | None = None,
        peer_url: str | None = None,
        session_id: str | None = None,
    ) -> dict[str, Any]:
        """Guest: join a host pairing session with the one-time PIN."""
        pin_norm = normalize_pin(pin)
        if not pin_norm:
            raise ValueError("pin required")
        if host_agent is not None:
            host_session = host_agent._pairing_session
            if host_session is None:
                raise ValueError("host has no active pairing session")
            sid = session_id or host_session["session_id"]
            host_payload = host_agent.pairing_payload()
            guest_nonce = secrets.token_urlsafe(16)
            transcript = join_transcript(
                session_id=sid,
                pin=pin_norm,
                host_public_key_pem=host_payload["public_key_pem"],
                guest_public_key_pem=self.public_key_pem,
                guest_nonce=guest_nonce,
                host_tls_cert_fingerprint=host_payload.get("tls_cert_fingerprint"),
                guest_tls_cert_fingerprint=self.tls_cert_fingerprint(),
            )
            signature = base64.b64encode(self._private_key.sign(transcript)).decode(
                "ascii"
            )
            result = host_agent.receive_pair_join(
                {
                    "session_id": sid,
                    "pin": pin_norm,
                    "nonce": guest_nonce,
                    "signature": signature,
                    "payload": self.pairing_payload(),
                }
            )
            self._pairing_session = {
                "role": "guest",
                "session_id": sid,
                "pin": pin_norm,
                "expires_at": host_session["expires_at"],
                "state": "pending_confirm",
                "attempts": 0,
                "host_confirmed": False,
                "guest_confirmed": False,
                "sas": result["sas"],
                "peer_name": host_payload["name"],
                "host_payload": host_payload,
                "host_device_id": host_payload["device_id"],
                "host_agent": host_agent,
                "host_url": None,
                "guest_nonce": guest_nonce,
            }
            if host_agent not in self._reachable:
                self.connect(host_agent)
            self._arm_pairing_expiry_notice()
            self._mark_pairing_session()
            return self.pairing_session_status()

        if not peer_url:
            raise ValueError("peer_url or host_agent required")
        host_payload = self._http_fetch_pairing(peer_url)
        # Discover session_id from status if not in offer.
        if session_id is None:
            remote_status = self._http_pair_status(peer_url)
            session_id = remote_status.get("session_id")
            if not session_id:
                raise ValueError("host has no active pairing session")
        guest_nonce = secrets.token_urlsafe(16)
        transcript = join_transcript(
            session_id=session_id,
            pin=pin_norm,
            host_public_key_pem=host_payload["public_key_pem"],
            guest_public_key_pem=self.public_key_pem,
            guest_nonce=guest_nonce,
            host_tls_cert_fingerprint=host_payload.get("tls_cert_fingerprint"),
            guest_tls_cert_fingerprint=self.tls_cert_fingerprint(),
        )
        signature = base64.b64encode(self._private_key.sign(transcript)).decode("ascii")
        result = self._http_pair_join(
            peer_url,
            {
                "session_id": session_id,
                "pin": pin_norm,
                "nonce": guest_nonce,
                "signature": signature,
                "payload": self.pairing_payload(),
            },
        )
        self._pairing_session = {
            "role": "guest",
            "session_id": session_id,
            "pin": pin_norm,
            "expires_at": time.monotonic() + PIN_TTL_SECONDS,
            "state": "pending_confirm",
            "attempts": 0,
            "host_confirmed": False,
            "guest_confirmed": False,
            "sas": result["sas"],
            "peer_name": host_payload.get("name"),
            "host_payload": {**host_payload, "url": peer_url.rstrip("/")},
            "host_device_id": host_payload.get("device_id"),
            "host_agent": None,
            "host_url": peer_url.rstrip("/"),
            "guest_nonce": guest_nonce,
        }
        self._arm_pairing_expiry_notice()
        self._mark_pairing_session()
        return self.pairing_session_status()

    def receive_pair_join(self, body: dict[str, Any]) -> dict[str, Any]:
        """Host: validate PIN + guest signature and move to pending_confirm."""
        session = self._require_host_session(body.get("session_id"))
        if session["state"] != "waiting":
            raise ValueError("pairing session is not accepting joins")
        if self._pairing_session_expired(session):
            session["state"] = "cancelled"
            self._cancel_pairing_expiry_notice()
            self._refresh_advertisement()
            self._mark_pairing_session()
            raise ValueError("pairing session expired")
        pin = body.get("pin") or ""
        if not pins_equal(pin, session["pin"]):
            session["attempts"] = int(session["attempts"]) + 1
            if session["attempts"] >= PIN_MAX_ATTEMPTS:
                session["state"] = "cancelled"
                self._cancel_pairing_expiry_notice()
                self._refresh_advertisement()
                self._mark_pairing_session()
                raise ValueError("too many PIN attempts")
            raise ValueError("invalid PIN")
        guest_payload = body.get("payload")
        if not isinstance(guest_payload, dict):
            raise ValueError("join missing guest payload")
        nonce = body.get("nonce")
        signature = body.get("signature")
        if not isinstance(nonce, str) or not isinstance(signature, str):
            raise ValueError("join missing nonce or signature")
        transcript = join_transcript(
            session_id=session["session_id"],
            pin=session["pin"],
            host_public_key_pem=self.public_key_pem,
            guest_public_key_pem=guest_payload["public_key_pem"],
            guest_nonce=nonce,
            host_tls_cert_fingerprint=self.tls_cert_fingerprint(),
            guest_tls_cert_fingerprint=guest_payload.get("tls_cert_fingerprint"),
        )
        try:
            _load_public_key(guest_payload["public_key_pem"]).verify(
                base64.b64decode(signature),
                transcript,
            )
        except (InvalidSignature, ValueError, TypeError) as exc:
            session["attempts"] = int(session["attempts"]) + 1
            if session["attempts"] >= PIN_MAX_ATTEMPTS:
                session["state"] = "cancelled"
                self._cancel_pairing_expiry_notice()
                self._refresh_advertisement()
                self._mark_pairing_session()
            raise ValueError("invalid join signature") from exc
        sas = sas_for_session(
            session_id=session["session_id"],
            host_public_key_pem=self.public_key_pem,
            guest_public_key_pem=guest_payload["public_key_pem"],
        )
        session["guest_payload"] = guest_payload
        session["guest_nonce"] = nonce
        session["peer_name"] = guest_payload.get("name")
        session["sas"] = sas
        session["state"] = "pending_confirm"
        self._refresh_advertisement()
        self._mark_pairing_session()
        return {"ok": True, "sas": sas, "peer_name": self.name}

    def confirm_pairing_session(self) -> Device | None:
        """Confirm the pending pairing session (host or guest).

        Returns the trusted Peer when both sides have confirmed; otherwise None
        while waiting for the other device.
        """
        session = self._pairing_session
        if session is None:
            raise ValueError("no active pairing session")
        if self._pairing_session_expired(session) and session["state"] != "complete":
            session["state"] = "cancelled"
            self._cancel_pairing_expiry_notice()
            self._mark_pairing_session()
            raise ValueError("pairing session expired")
        if session["state"] == "complete":
            return self.refresh_pairing_session_trust()
        if session["state"] != "pending_confirm":
            raise ValueError("pairing session is not ready to confirm")
        if session["role"] == "host":
            return self._confirm_as_host()
        return self._confirm_as_guest()

    def refresh_pairing_session_trust(self) -> Device | None:
        """Guest: if the host session completed, write local DEVICE_PAIRED."""
        session = self._pairing_session
        if session is None:
            return None
        if session["state"] == "complete" and session["role"] == "guest":
            host_payload = session.get("host_payload")
            if isinstance(host_payload, dict):
                return self._trust_payload(host_payload)
            return None
        if session["role"] != "guest" or session["state"] != "pending_confirm":
            return None
        host_agent = session.get("host_agent")
        if isinstance(host_agent, DeviceAgent):
            remote = host_agent._pairing_session
            if remote and remote.get("state") == "complete":
                session["state"] = "complete"
                session["host_confirmed"] = True
                session["guest_confirmed"] = True
                self._cancel_pairing_expiry_notice()
                self._mark_pairing_session()
                host_payload = session.get("host_payload")
                assert isinstance(host_payload, dict)
                return self._trust_payload(host_payload)
            return None
        host_url = session.get("host_url")
        if not isinstance(host_url, str):
            return None
        remote = self._http_pair_status(host_url)
        if remote.get("state") != "complete":
            return None
        session["state"] = "complete"
        session["host_confirmed"] = True
        session["guest_confirmed"] = True
        self._cancel_pairing_expiry_notice()
        self._mark_pairing_session()
        host_payload = session.get("host_payload")
        assert isinstance(host_payload, dict)
        return self._trust_payload(host_payload)

    def receive_pair_confirm(self, body: dict[str, Any]) -> dict[str, Any]:
        """Host: guest Confirm with signature over the confirm transcript."""
        session = self._require_host_session(body.get("session_id"))
        if session["state"] not in {"pending_confirm", "complete"}:
            raise ValueError("pairing session is not pending confirm")
        guest_payload = session.get("guest_payload")
        if not isinstance(guest_payload, dict):
            raise ValueError("no guest bound to session")
        signature = body.get("signature")
        if not isinstance(signature, str):
            raise ValueError("confirm missing signature")
        transcript = confirm_transcript(
            session_id=session["session_id"],
            host_public_key_pem=self.public_key_pem,
            guest_public_key_pem=guest_payload["public_key_pem"],
            role="guest",
            host_tls_cert_fingerprint=self.tls_cert_fingerprint(),
            guest_tls_cert_fingerprint=guest_payload.get("tls_cert_fingerprint"),
        )
        try:
            _load_public_key(guest_payload["public_key_pem"]).verify(
                base64.b64decode(signature),
                transcript,
            )
        except (InvalidSignature, ValueError, TypeError) as exc:
            raise ValueError("invalid confirm signature") from exc
        session["guest_confirmed"] = True
        peer: Device | None = None
        if session["host_confirmed"]:
            peer = self._finalize_host_pairing()
        else:
            self._mark_pairing_session()
        return {
            "ok": True,
            "complete": session["state"] == "complete",
            "host_payload": self.pairing_payload() if session["state"] == "complete" else None,
            "peer": {"id": str(peer.id), "name": peer.name} if peer else None,
        }

    def _confirm_as_host(self) -> Device | None:
        session = self._pairing_session
        assert session is not None and session["role"] == "host"
        guest_payload = session.get("guest_payload")
        if not isinstance(guest_payload, dict):
            raise ValueError("no guest bound to session")
        session["host_confirmed"] = True
        self._mark_pairing_session()
        if not session["guest_confirmed"]:
            return None
        return self._finalize_host_pairing()

    def _confirm_as_guest(self) -> Device | None:
        session = self._pairing_session
        assert session is not None and session["role"] == "guest"
        host_payload = session.get("host_payload")
        if not isinstance(host_payload, dict):
            raise ValueError("missing host payload")
        transcript = confirm_transcript(
            session_id=session["session_id"],
            host_public_key_pem=host_payload["public_key_pem"],
            guest_public_key_pem=self.public_key_pem,
            role="guest",
            host_tls_cert_fingerprint=host_payload.get("tls_cert_fingerprint"),
            guest_tls_cert_fingerprint=self.tls_cert_fingerprint(),
        )
        signature = base64.b64encode(self._private_key.sign(transcript)).decode("ascii")
        host_agent = session.get("host_agent")
        if isinstance(host_agent, DeviceAgent):
            result = host_agent.receive_pair_confirm(
                {"session_id": session["session_id"], "signature": signature}
            )
            session["guest_confirmed"] = True
            if not result.get("complete"):
                self._mark_pairing_session()
                return None
            session["host_confirmed"] = True
            session["state"] = "complete"
            self._cancel_pairing_expiry_notice()
            self._mark_pairing_session()
            return self._trust_payload(host_payload)
        host_url = session.get("host_url")
        if not isinstance(host_url, str):
            raise ValueError("missing host url")
        result = self._http_pair_confirm(
            host_url,
            {"session_id": session["session_id"], "signature": signature},
        )
        session["guest_confirmed"] = True
        if not result.get("complete"):
            self._mark_pairing_session()
            return None
        remote_host = result.get("host_payload") or host_payload
        if isinstance(remote_host, dict) and "url" not in remote_host:
            remote_host = {**remote_host, "url": host_url}
        peer = self._trust_payload(remote_host)
        session["state"] = "complete"
        session["host_confirmed"] = True
        self._cancel_pairing_expiry_notice()
        self._mark_pairing_session()
        return peer

    def _finalize_host_pairing(self) -> Device:
        session = self._pairing_session
        assert session is not None and session["role"] == "host"
        guest_payload = session.get("guest_payload")
        assert isinstance(guest_payload, dict)
        peer = self._trust_payload(guest_payload)
        session["state"] = "complete"
        self._cancel_pairing_expiry_notice()
        self._refresh_advertisement()
        self._mark_pairing_session()
        # Connect in-process guest if present on discovery.
        if url := guest_payload.get("url"):
            peer_agent = self._discovery_agent_at(str(url))
            if peer_agent is not None and peer_agent is not self:
                self.connect(peer_agent)
        return peer

    def _require_host_session(self, session_id: Any) -> dict[str, Any]:
        session = self._pairing_session
        if session is None or session.get("role") != "host":
            raise ValueError("no host pairing session")
        if not isinstance(session_id, str) or session_id != session["session_id"]:
            raise ValueError("session_id mismatch")
        if session["state"] in {"cancelled"}:
            raise ValueError("pairing session cancelled")
        if self._pairing_session_expired(session) and session["state"] != "complete":
            session["state"] = "cancelled"
            raise ValueError("pairing session expired")
        return session

    def _pairing_session_expired(self, session: dict[str, Any]) -> bool:
        return time.monotonic() > float(session["expires_at"])

    def _find_agent_for_payload(self, payload: dict[str, Any]) -> DeviceAgent | None:
        pem = payload.get("public_key_pem")
        if not isinstance(pem, str):
            return None
        for agent in self._reachable:
            if agent.public_key_pem == pem:
                return agent
        if url := payload.get("url"):
            agent = self._discovery_agent_at(str(url))
            if agent is not None and agent is not self:
                return agent
        return None

    def _refresh_advertisement(self) -> None:
        if not self.base_url:
            return
        try:
            self._discovery.advertise(
                LanAdvertisement(
                    name=self.name,
                    fingerprint=self.fingerprint(),
                    locator=self.base_url,
                    pairing=self.pairing_session_open(),
                )
            )
        except Exception as exc:
            if isinstance(exc, (KeyboardInterrupt, SystemExit)):
                raise
            # Pairing must not fail because LAN discovery refresh failed.
            self.note(f"discovery advertise refresh failed: {exc}", level=logging.WARNING)
        publish = getattr(self._discovery, "publish", None)
        if callable(publish):
            try:
                publish(self, locator=self.base_url)
            except Exception as exc:
                if isinstance(exc, (KeyboardInterrupt, SystemExit)):
                    raise
                self.note(f"discovery publish refresh failed: {exc}", level=logging.WARNING)

    def remember_peer_url(self, peer_id: UUID, url: str) -> None:
        self._peer_urls[peer_id] = url
        self._persist_locator_hints()

    def peer_urls(self) -> dict[UUID, str]:
        return dict(self._peer_urls)

    def _persist_locator_hints(self) -> None:
        if self._store is None:
            return
        self._store.save_locator_hints(self._peer_urls)

    def _prune_stale_locator_hints(self) -> None:
        """Keep only hints for currently trusted Peers; rewrite sidecar if pruned."""
        trusted = {peer.id for peer in self.peers()}
        stale = [peer_id for peer_id in self._peer_urls if peer_id not in trusted]
        if not stale:
            return
        for peer_id in stale:
            self._peer_urls.pop(peer_id, None)
        self._persist_locator_hints()

    def pair_candidates(self) -> list[dict[str, Any]]:
        """Discovered advertisements whose public keys are not yet trusted."""
        return [dict(c) for c in self._pair_candidates.values()]

    def refresh_discovery(self) -> None:
        """Browse the LAN and process advertisements (start / network / forced)."""
        self._process_browse()
        self._last_discovery_at = self._clock()

    def on_network_change(self) -> None:
        """Browse immediately when interfaces change."""
        self.refresh_discovery()

    def tick_discovery(self, now: datetime | None = None) -> None:
        """Slow periodic browse while no trusted Peer has a live proved session."""
        if self._has_live_trusted_session():
            return
        current = now if now is not None else self._clock()
        if self._last_discovery_at is not None:
            elapsed = (current - self._last_discovery_at).total_seconds()
            if elapsed < DISCOVERY_REFRESH_SECONDS:
                return
        self.refresh_discovery()

    def _start_discovery(self) -> None:
        self._refresh_advertisement()
        self.refresh_discovery()

    def _has_live_trusted_session(self) -> bool:
        for agent in self._reachable:
            if id(agent) in self._proved_agents and self._trusts_public_key(
                agent.public_key_pem
            ):
                return True
        return False

    def _process_browse(self) -> None:
        before = set(self._pair_candidates)
        for ad in self._discovery.browse():
            if self.base_url and ad.locator.rstrip("/") == self.base_url.rstrip("/"):
                continue
            try:
                payload = self._fetch_discovery_pairing(ad.locator)
            except Exception as exc:
                if isinstance(exc, (KeyboardInterrupt, SystemExit)):
                    raise
                self.note(
                    f"discovery pairing fetch failed ({ad.locator}): {exc}",
                    level=logging.WARNING,
                )
                continue
            public_key_pem = payload.get("public_key_pem")
            if not isinstance(public_key_pem, str) or not public_key_pem:
                continue
            if self._trusts_public_key(public_key_pem):
                peer_id = UUID(payload["device_id"]) if "device_id" in payload else None
                if peer_id is None:
                    peer = next(
                        (
                            d
                            for d in self.peers()
                            if d.public_key_pem == public_key_pem
                        ),
                        None,
                    )
                    if peer is None:
                        continue
                    peer_id = peer.id
                if not self._meet_discovered_peer(
                    peer_id, ad.locator, public_key_pem
                ):
                    continue
                self._pair_candidates.pop(ad.locator, None)
                continue
            fingerprint = (
                payload.get("fingerprint")
                or payload.get("short_code")
                or ad.fingerprint
            )
            self._pair_candidates[ad.locator] = {
                "name": payload.get("name") or ad.name,
                "fingerprint": fingerprint,
                "short_code": fingerprint,
                "locator": ad.locator,
                "pairing": ad.pairing,
                "public_key_pem": public_key_pem,
                "device_id": payload.get("device_id"),
                "priority": payload.get("priority"),
            }
        after = set(self._pair_candidates)
        if before != after:
            self._mark_view_sections(UIViewSection.PEERS)

    def _meet_discovered_peer(
        self, peer_id: UUID, locator: str, public_key_pem: str
    ) -> bool:
        """Prove possession, then refresh Locator hint and sync."""
        peer_agent = self._discovery_agent_at(locator)
        if peer_agent is not None and peer_agent is not self:
            added_here = peer_agent not in self._reachable
            if added_here:
                self._reachable.append(peer_agent)
            added_there = self not in peer_agent._reachable
            if added_there:
                peer_agent._reachable.append(self)
            if not self._ensure_agent_proved(peer_agent):
                if added_here and peer_agent in self._reachable:
                    self._reachable.remove(peer_agent)
                if added_there and self in peer_agent._reachable:
                    peer_agent._reachable.remove(self)
                return False
            self.remember_peer_url(peer_id, locator)
            self.request_sync(fill=False)
            peer_agent.request_sync(fill=False)
            # Peer supply may be live without a Sequence rebuild — kick fill.
            self.request_fill()
            return True
        if locator.startswith("inproc://"):
            return False
        if not self._ensure_http_peer_meet(locator, peer_id):
            return False
        self.remember_peer_url(peer_id, locator)
        self.request_sync(fill=False)
        # Peer supply may be live without a Sequence rebuild — kick fill.
        self.request_fill()
        return True

    def _fetch_discovery_pairing(self, locator: str) -> dict[str, Any]:
        fetch = getattr(self._discovery, "pairing_payload", None)
        if callable(fetch):
            try:
                return fetch(locator)
            except ValueError:
                pass
        if locator.startswith("inproc://"):
            raise ValueError(f"no in-process pairing for {locator}")
        return self._http_fetch_pairing(locator)

    def _discovery_agent_at(self, locator: str) -> DeviceAgent | None:
        getter = getattr(self._discovery, "agent_at", None)
        if not callable(getter):
            return None
        agent = getter(locator)
        return agent if isinstance(agent, DeviceAgent) else None

    def ingest_events(self, events: list[Event], *, rebuild: bool = True) -> None:
        mixes_before = len(self.catalog.mixes)
        with self._ingest_notice_pass():
            for event in events:
                self._ingest(event)
        if not rebuild:
            return
        mixes_added = len(self.catalog.mixes) > mixes_before
        self._maintenance.after_catalog_change(
            CatalogChange(
                CatalogChangeReason.PEER_INGEST,
                mixes_added=mixes_added,
            )
        )

    def add_mix_tag(self, mix_id: UUID, tag: str) -> Mix:
        if mix_id not in self.catalog.mixes:
            raise KeyError(f"unknown mix {mix_id}")
        cleaned = tag.strip().lower()
        if not cleaned:
            return self.catalog.mixes[mix_id]
        if cleaned in self.catalog.mixes[mix_id].tags:
            return self.catalog.mixes[mix_id]
        with self._view_notice_batch():
            self._append_and_apply(
                EventType.MIX_TAG_ADDED,
                {"mix_id": str(mix_id), "tag": cleaned},
            )
        return self.catalog.mixes[mix_id]

    def remove_mix_tag(self, mix_id: UUID, tag: str) -> Mix:
        if mix_id not in self.catalog.mixes:
            raise KeyError(f"unknown mix {mix_id}")
        cleaned = tag.strip().lower()
        if not cleaned:
            return self.catalog.mixes[mix_id]
        if cleaned not in self.catalog.mixes[mix_id].tags:
            return self.catalog.mixes[mix_id]
        with self._view_notice_batch():
            self._append_and_apply(
                EventType.MIX_TAG_REMOVED,
                {"mix_id": str(mix_id), "tag": cleaned},
            )
        return self.catalog.mixes[mix_id]

    def tag_mix(self, mix_id: UUID, tags: list[str]) -> Mix:
        """Diff helper: emit ADD/REMOVE so the mix ends with exactly ``tags``."""
        if mix_id not in self.catalog.mixes:
            raise KeyError(f"unknown mix {mix_id}")
        desired = Mix.normalize_tags(list(tags))
        current = set(self.catalog.mixes[mix_id].tags)
        desired_set = set(desired)
        with self._view_notice_batch():
            for tag in sorted(desired_set - current):
                self._append_and_apply(
                    EventType.MIX_TAG_ADDED,
                    {"mix_id": str(mix_id), "tag": tag},
                )
            for tag in sorted(current - desired_set):
                self._append_and_apply(
                    EventType.MIX_TAG_REMOVED,
                    {"mix_id": str(mix_id), "tag": tag},
                )
        return self.catalog.mixes[mix_id]

    def rate_mix(self, mix_id: UUID, stars: Stars) -> Mix:
        if mix_id not in self.catalog.mixes:
            raise KeyError(f"unknown mix {mix_id}")
        with self._view_notice_batch():
            self._append_and_apply(
                EventType.MIX_RATED,
                {"mix_id": str(mix_id), "stars": int(stars)},
            )
        return self.catalog.mixes[mix_id]

    def reject_mix(self, mix_id: UUID) -> Mix:
        """Append a Reject Event immediately (confirm-click; no undo buffer)."""
        self.commit_reject_file_deletes()
        if mix_id not in self.catalog.mixes:
            raise KeyError(f"unknown mix {mix_id}")
        if self.catalog.mixes[mix_id].rejected:
            return self.catalog.mixes[mix_id]
        self._skips.cancel(mix_id)
        with self._view_notice_batch():
            self._append_and_apply(
                EventType.MIX_REJECTED,
                {"mix_id": str(mix_id)},
            )
            self._maintenance.after_catalog_change(
                CatalogChange(CatalogChangeReason.REJECT_COMMIT)
            )
        return self.catalog.mixes[mix_id]

    def pending_skips(self) -> list[SkipPending]:
        self.commit_pending_skips()
        return self._skips.pending()

    def commit_pending_skips(self) -> list[UUID]:
        """Commit skips whose 5‑minute delay has ended; rebuild + retire file."""
        committed: list[UUID] = []
        with self._view_notice_batch():
            for pending in self._skips.ready_to_commit(now=self._clock()):
                if pending.mix_id not in self.catalog.mixes:
                    continue
                mix = self.catalog.mixes[pending.mix_id]
                if mix.skipped or mix.played:
                    committed.append(pending.mix_id)
                    continue
                with self._defer_auto_sync():
                    self._append_and_apply(
                        EventType.SKIPPED,
                        {"mix_id": str(pending.mix_id)},
                    )
                    self._maintenance.after_catalog_change(
                        CatalogChange(
                            CatalogChangeReason.SKIP_COMMIT,
                            mix_id=pending.mix_id,
                        )
                    )
                committed.append(pending.mix_id)
        return committed

    def un_reject_mix(self, mix_id: UUID) -> Mix:
        """Clear a Reject so the Mix may re-enter sequences again."""
        self.commit_reject_file_deletes()
        if mix_id not in self.catalog.mixes:
            raise KeyError(f"unknown mix {mix_id}")
        if not self.catalog.mixes[mix_id].rejected:
            return self.catalog.mixes[mix_id]
        with self._view_notice_batch():
            self._append_and_apply(
                EventType.MIX_UNREJECTED,
                {"mix_id": str(mix_id)},
            )
            self._maintenance.after_catalog_change(
                CatalogChange(CatalogChangeReason.UN_REJECT)
            )
        return self.catalog.mixes[mix_id]

    def commit_reject_file_deletes(self) -> list[UUID]:
        """Delete File (and cover) bytes for Rejects whose Soft window has ended."""
        deleted: list[UUID] = []
        for mix_id in self._reject_file_deletes.ready_to_delete(now=self._clock()):
            mix = self.catalog.mixes.get(mix_id)
            if mix is None or not mix.rejected:
                continue
            # Always clear local audio/cover — cover may exist without a blob.
            self.remove_local_file(mix_id)
            deleted.append(mix_id)
        return deleted

    def _arm_reject_file_deletes_from_catalog(self) -> None:
        """Schedule Soft→Hard File deletes from projected Reject author times."""
        for mix in self.catalog.mixes.values():
            if mix.rejected and mix.rejected_at is not None:
                self._reject_file_deletes.schedule(mix.id, mix.rejected_at)
            else:
                self._reject_file_deletes.cancel(mix.id)

    def _sync_reject_file_delete_schedule(self, mix_id: UUID) -> None:
        """Keep local File-delete schedule aligned with Catalog Reject state."""
        mix = self.catalog.mixes.get(mix_id)
        if mix is not None and mix.rejected and mix.rejected_at is not None:
            self._reject_file_deletes.schedule(mix_id, mix.rejected_at)
        else:
            self._reject_file_deletes.cancel(mix_id)

    def create_intent(
        self,
        name: str,
        *,
        tags: list[str] | None = None,
        artist_ids: list[UUID] | None = None,
        platforms: list[Platform] | None = None,
        distribution: StarDistribution | None = None,
        seed: int | None = None,
        device_hours: list[DeviceHoursSpec] | None = None,
        intent_id: UUID | None = None,
    ) -> Intent:
        hours = _device_hours_from_spec(list(device_hours or []))
        self._require_known_devices([dh.device_id for dh in hours])
        resolved_artists = list(artist_ids or [])
        self._require_known_artists(resolved_artists)
        intent = Intent(
            id=intent_id if intent_id is not None else new_id(),
            name=name,
            tags=list(tags or []),
            artist_ids=resolved_artists,
            platforms=(
                list(platforms) if platforms is not None else default_intent_platforms()
            ),
            distribution=distribution or StarDistribution(),
            device_hours=hours,
            seed=seed if seed is not None else random.randrange(1 << 31),
        )
        self._upsert_intent_and_rebuild(intent, fill=True)
        return self.catalog.intents[intent.id]

    def set_device_hours(
        self,
        intent_id: UUID,
        device_id: UUID,
        budget_seconds: int,
        *,
        expires_at: datetime | None | object = _UNSET,
    ) -> Intent:
        intent = self.catalog.intents.get(intent_id)
        if intent is None:
            raise KeyError(f"unknown intent {intent_id}")
        self._require_known_devices([device_id])
        existing = next(
            (dh for dh in intent.device_hours if dh.device_id == device_id),
            None,
        )
        if expires_at is _UNSET:
            resolved_expiry = existing.expires_at if existing is not None else None
        else:
            resolved_expiry = _as_naive_utc(expires_at)  # type: ignore[arg-type]
        hours = [dh for dh in intent.device_hours if dh.device_id != device_id]
        hours.append(
            DeviceHours(
                device_id=device_id,
                budget_seconds=budget_seconds,
                expires_at=resolved_expiry,
            )
        )
        updated = intent.model_copy(update={"device_hours": hours})
        self._upsert_intent_and_rebuild(updated, fill=True)
        return self.catalog.intents[intent_id]

    def delete_artist(self, artist_id: UUID) -> None:
        if artist_id not in self.catalog.artists:
            raise KeyError(f"unknown artist {artist_id}")
        # Defer auto-sync so ARTIST_DELETED + healing SEQUENCE_BUILT leave together;
        # otherwise peers can ingest delete alone and keep orphan sequence entries.
        with self._defer_auto_sync():
            self._append_and_apply(
                EventType.ARTIST_DELETED,
                {"id": str(artist_id)},
            )
            self._maintenance.after_catalog_change(
                CatalogChange(CatalogChangeReason.ARTIST_DELETE)
            )

    def delete_intent(self, intent_id: UUID) -> None:
        if intent_id not in self.catalog.intents:
            raise KeyError(f"unknown intent {intent_id}")
        self._append_and_apply(
            EventType.INTENT_DELETED,
            {"id": str(intent_id)},
        )
        self._maintenance.after_catalog_change(
            CatalogChange(CatalogChangeReason.INTENT_DELETE)
        )

    def update_intent(
        self,
        intent_id: UUID,
        *,
        name: str | None = None,
        tags: list[str] | None = None,
        artist_ids: list[UUID] | None = None,
        platforms: list[Platform] | None = None,
        distribution: StarDistribution | None = None,
        device_hours: list[DeviceHoursSpec] | None = None,
    ) -> Intent:
        intent = self.catalog.intents.get(intent_id)
        if intent is None:
            raise KeyError(f"unknown intent {intent_id}")
        updates: dict[str, Any] = {}
        cleared_device_ids: list[UUID] | None = None
        if name is not None:
            updates["name"] = name
        if tags is not None:
            updates["tags"] = list(tags)
        if artist_ids is not None:
            resolved_artists = list(artist_ids)
            self._require_known_artists(resolved_artists)
            updates["artist_ids"] = resolved_artists
        if platforms is not None:
            updates["platforms"] = list(platforms)
        if distribution is not None:
            updates["distribution"] = distribution
        if device_hours is not None:
            hours = _device_hours_from_spec(device_hours)
            self._require_known_devices([dh.device_id for dh in hours])
            updates["device_hours"] = hours
            kept = {dh.device_id for dh in hours}
            cleared = [dh.device_id for dh in intent.device_hours if dh.device_id not in kept]
            if cleared:
                cleared_device_ids = cleared
        if not updates:
            return intent
        updated = intent.model_copy(update=updates)
        self._upsert_intent_and_rebuild(
            updated,
            cleared_device_ids=cleared_device_ids,
            fill=True,
        )
        return self.catalog.intents[intent_id]

    def refresh_intent_sequence(self, intent_id: UUID) -> Intent:
        """Re-roll the intent seed and rebuild shared sequence + assignments."""
        intent = self.catalog.intents.get(intent_id)
        if intent is None:
            raise KeyError(f"unknown intent {intent_id}")
        updated = intent.model_copy(update={"seed": random.randrange(1 << 31)})
        self._upsert_intent_and_rebuild(updated, fill=True)
        return self.catalog.intents[intent_id]

    def drop_from_sequence(self, intent_id: UUID, mix_id: UUID) -> Sequence:
        """Trim a Release from one Intent's Sequence, then fillup (may re-append).

        Does not mark Played / Skipped / Reject. Refuses the live current Release
        for this Intent (use Skip). See ADR-0010.
        """
        with self._defer_auto_sync():
            with self._view_notice_batch():
                self._sequence_committer.drop_from_sequence(intent_id, mix_id)
        sequence = self.catalog.sequences.get(intent_id)
        if sequence is None:
            raise KeyError(f"sequence not found for intent {intent_id}")
        return sequence

    def matching_intents(self, mix_id: UUID) -> list[Intent]:
        """Intents whose filter accepts this Release (rejected → empty)."""
        mix = self.catalog.mixes.get(mix_id)
        if mix is None:
            raise KeyError(f"unknown mix {mix_id}")
        if mix.rejected:
            return []
        return [
            intent
            for intent in self.catalog.intents.values()
            if matches_filter(
                mix, intent.tags, intent.artist_ids, intent.platforms
            )
        ]

    def queue_on_sequence(
        self,
        intent_id: UUID,
        mix_id: UUID,
        position: QueuePosition,
    ) -> Sequence:
        """Place a Release at the front or back of one Intent's Sequence, then fillup.

        Moves the Release if it is already in the Sequence. Does not Switch to
        intent or start playback. Refuses the live current Release for this
        Intent (use Skip). See ADR-0012.
        """
        with self._defer_auto_sync():
            with self._view_notice_batch():
                self._sequence_committer.queue_on_sequence(
                    intent_id, mix_id, position
                )
        sequence = self.catalog.sequences.get(intent_id)
        if sequence is None:
            raise KeyError(f"sequence not found for intent {intent_id}")
        return sequence

    def apply_expired_hours(self) -> list[tuple[UUID, UUID]]:
        """Remove device hours whose expires_at has passed; prune exclusive files."""
        now = _as_naive_utc(self._clock())
        assert now is not None
        applied: list[tuple[UUID, UUID]] = []
        for intent in list(self.intents()):
            expired_ids = [
                dh.device_id
                for dh in intent.device_hours
                if (exp := _as_naive_utc(dh.expires_at)) is not None and exp <= now
            ]
            if not expired_ids:
                continue
            expired_set = set(expired_ids)
            remaining = [
                dh for dh in intent.device_hours if dh.device_id not in expired_set
            ]
            updated = intent.model_copy(update={"device_hours": remaining})
            self._upsert_intent_and_rebuild(updated, cleared_device_ids=expired_ids)
            for device_id in expired_ids:
                applied.append((intent.id, device_id))
        if applied:
            self._prune_unassigned_files()
        return applied

    def _require_known_devices(self, device_ids: list[UUID]) -> None:
        """Reject hours for device ids that are not local or a known peer."""
        unknown = [device_id for device_id in device_ids if device_id not in self.catalog.devices]
        if not unknown:
            return
        bad = ", ".join(str(device_id) for device_id in unknown)
        raise ValueError(f"unknown device_id(s) for hours: {bad}")

    def _require_known_artists(self, artist_ids: list[UUID]) -> None:
        """Reject intent artist filters that are not in the Catalog."""
        for artist_id in artist_ids:
            if artist_id not in self.catalog.artists:
                raise KeyError(f"unknown artist {artist_id}")

    def _prune_unassigned_files(self) -> None:
        """Drop local blobs no remaining assignment wants (except currently playing).

        Soft Rejected Releases keep bytes until Soft → Hard (ADR-0007), even when
        rebuild drops them from assignments. Playlog previous-File cushion also
        keeps the immediate previous Release briefly for ◀.
        """
        wanted: set[UUID] = set()
        for intent in self.intents():
            assignment = self.assignment(intent.id)
            if assignment is None:
                continue
            wanted.update(assignment.mix_ids)
        playing = self.current_mix() if self.is_playing() else None
        now = self._clock()
        for mix_id in list(self._cache.local_ids()):
            if mix_id in wanted:
                continue
            if playing is not None and mix_id == playing:
                continue
            if self._is_playlog_previous_retained(mix_id):
                continue
            mix = self.catalog.mixes.get(mix_id)
            if mix is not None and is_soft_rejected(
                rejected=mix.rejected,
                rejected_at=mix.rejected_at,
                now=now,
            ):
                continue
            self.remove_local_file(mix_id)

    def add_mix(
        self,
        *,
        title: str,
        url: str,
        duration_seconds: int,
        platform: Platform,
        platform_id: str,
        artist_name: str,
        size_bytes: int | None = None,
        cover_url: str | None = None,
    ) -> Mix:
        with self._artist_ingest_lock:
            existing = self._mixes_by_platform_key().get((platform, platform_id))
            if existing is not None:
                return existing
            artist = Artist(
                platform=platform,
                platform_id=f"artist:{platform_id}",
                name=artist_name,
                url=url,
            )
            mix = Mix(
                artist_id=artist.id,
                platform=platform,
                platform_id=platform_id,
                title=title,
                url=url,
                duration_seconds=duration_seconds,
                size_bytes=size_bytes,
                cover_url=cover_url,
            )
            with self._view_notice_batch():
                self._append_and_apply(
                    EventType.ARTIST_ADDED,
                    {
                        "id": str(artist.id),
                        "platform": platform.value,
                        "platform_id": artist.platform_id,
                        "name": artist.name,
                        "url": artist.url,
                    },
                )
                self._append_and_apply(EventType.MIX_ADDED, encode_mix_added(mix))
            return self.catalog.mixes[mix.id]

    def export_events(self) -> list[Event]:
        return self._journal.export()

    def iter_events(self):
        """Stream the durable Event log (HTTP NDJSON export)."""
        return self._journal.iter_all()

    def iter_events_after_cursors(
        self,
        cursors: dict[str, int],
        *,
        limit: int | None = None,
    ):
        """Stream events after per-author seq watermarks."""
        return self._journal.iter_after_cursors(cursors, limit=limit)

    def iter_event_wires_after_cursors(
        self,
        cursors: dict[str, int],
        *,
        limit: int | None = None,
    ):
        """Durable Event JSON for Peer pull (preserves signed payload digits)."""
        return self._journal.iter_wires_after_cursors(cursors, limit=limit)

    def event_cursors(self) -> dict[str, int]:
        """Local per-author max seq for incremental peer pull."""
        return self._journal.author_cursors()

    def sync(self, *, fill: bool = True) -> None:
        """Pull Catalog Events from Peers (single-flight vs overlapping Sync callers)."""
        with self._sync_exec_lock:
            self._sync_body(fill=fill)

    def _sync_body(self, *, fill: bool = True) -> None:
        self.commit_reject_file_deletes()
        self.commit_pending_skips()
        self.apply_expired_hours()
        mixes_before = len(self.catalog.mixes)
        # One ACTIVITY notice for the whole pass — per-note marks after rate/tag
        # used to storm the companion SSE refetch path. Catalog sections still
        # use ``_ingest_notice_pass`` (no shared bus batch across threads).
        with self._coalesce_activity_notices():
            self.note("sync start")
            with self._ingest_notice_pass():
                for agent in list(self._reachable):
                    if not self._trusts_public_key(agent.public_key_pem):
                        continue
                    if not self._ensure_agent_proved(agent):
                        continue
                    before = len(self._journal._seen_event_ids)
                    for event in agent.export_events():
                        self._ingest(event)
                    ingested = len(self._journal._seen_event_ids) - before
                    self.note(f"sync peer {agent.name}: {ingested} new event(s)")
                trusted_ids = {peer.id for peer in self.peers()}
                for peer_id, url in list(self._peer_urls.items()):
                    if peer_id not in trusted_ids:
                        continue
                    if str(url).startswith("inproc://"):
                        # In-process Locators sync via _reachable, not HTTP.
                        continue
                    peer = self.catalog.devices.get(peer_id)
                    if peer is None:
                        continue
                    # HTTP Locators: mTLS pin meet is the gate (replaces /api/prove).
                    if not self._ensure_http_peer_meet(url, peer_id):
                        continue
                    label = peer.name
                    before = len(self._journal._seen_event_ids)
                    # rebuild=False: sync finishes one rebuild/fill pass after all peers.
                    # Batched pull+ingest so a large Peer delta stays memory-bounded.
                    self._http_pull_ingest(url)
                    ingested = len(self._journal._seen_event_ids) - before
                    self.note(f"sync peer {label} ({url}): {ingested} new event(s)")
            # Peer may have applied our expiry; drop exclusive locals after ingest.
            self.apply_expired_hours()
            # Mixes / merged Explore hours from peers need local sequence+assignment refresh.
            mixes_added = len(self.catalog.mixes) > mixes_before
            if fill:
                self.note("sync catalog end · filling caches")
            else:
                self.note("sync catalog end")
            self._maintenance.after_catalog_change(
                CatalogChange(
                    CatalogChangeReason.SYNC,
                    mixes_added=mixes_added,
                    fill=fill,
                )
            )
        # Cover bytes are not Event-log; pull from peers (then origin) for UI.
        self.request_cover_hydrate()

    def _trusted_reachable_peers(self) -> list[DeviceAgent]:
        return [
            peer
            for peer in self._reachable
            if self._trusts_public_key(peer.public_key_pem)
        ]

    def live_peers_reachable(self) -> bool:
        """True when at least one trusted Peer has an active meet handle."""
        return bool(self._live_peer_handles())

    def _live_peer_handles(self) -> list[PeerHandle]:
        """Trusted live Peers (in-proc + HTTPS) for Cache fill / cover hydrate ports."""
        return self._discover_live_peer_handles()

    def _discover_live_peer_handles(self) -> list[PeerHandle]:
        """Build peer-handles for in-proc connect() Peers and live HTTPS Locators."""
        handles: list[PeerHandle] = [
            InProcPeerHandle(peer) for peer in self._trusted_reachable_peers()
        ]
        inproc_ids = {handle.device_id for handle in handles}
        trusted_ids = {peer.id for peer in self.peers()}
        for peer_id, url in list(self._peer_urls.items()):
            if peer_id in inproc_ids or peer_id not in trusted_ids:
                continue
            if str(url).startswith("inproc://"):
                continue
            if not self._ensure_http_peer_meet(url, peer_id):
                continue
            peer = self.catalog.devices.get(peer_id)
            if peer is None:
                continue
            handles.append(
                HttpPeerHandle(
                    device_id=peer_id,
                    priority=peer.priority,
                    name=peer.name,
                    client_factory=self._http_peer_bytes_client_factory(
                        url, peer_id=peer_id
                    ),
                    request_fill=self._http_fill_nudge_callable(url, peer_id=peer_id),
                )
            )
        return handles

    def _http_peer_bytes_client_factory(
        self, peer_url: str, *, peer_id: UUID
    ) -> Callable[[], httpx.Client]:
        root = peer_url.rstrip("/")

        def factory() -> httpx.Client:
            return self._http_mtls_client(root, peer_id=peer_id, base_url=root)

        return factory

    def _http_fill_nudge_callable(
        self, peer_url: str, *, peer_id: UUID
    ) -> Callable[[], None]:
        def nudge() -> None:
            self._http_nudge_fill(peer_url, peer_id=peer_id)

        return nudge

    def _http_nudge_fill(self, peer_url: str, *, peer_id: UUID | None = None) -> None:
        """Best-effort: ask the HTTPS Peer to resume Cache fill (mTLS)."""
        root = peer_url.rstrip("/")
        try:
            with self._http_mtls_client(
                root, peer_id=peer_id, base_url=root
            ) as client:
                response = client.post("/api/fill")
                response.raise_for_status()
        except Exception as exc:
            if isinstance(exc, (KeyboardInterrupt, SystemExit)):
                raise
            self.note(f"fill nudge failed ({peer_url}): {exc}", level=logging.WARNING)

    def _origin_fetch_for(
        self,
        mix_id: UUID,
        on_progress: Callable[[int, int | None], None],
    ) -> OriginFetch:
        """Construct an OriginFetch for Cache fill (Source stays on the agent)."""
        del mix_id  # Caller decides which Release; Source is shared.
        return _SourceOriginFetch(self.source, on_progress)

    def _on_download_progress(
        self, mix_id: UUID, downloaded: int, total: int | None
    ) -> None:
        """Compat for tests; session progress lives on Cache fill."""
        self._cache_fill.on_download_progress(mix_id, downloaded, total)

    def _with_download(self, mix_id: UUID, action: Callable[[], None]) -> None:
        """Compat for tests; session loading chrome lives on Cache fill."""
        self._cache_fill.with_download(mix_id, action)

    def _store_local_file(self, mix_id: UUID, data: bytes) -> None:
        self._cache.store_mix(mix_id, data)

    def _local_file_size(self, mix_id: UUID) -> int | None:
        return self._cache.size(mix_id)

    def _has_local_file(self, mix_id: UUID) -> bool:
        return self._cache.has(mix_id)

    def _local_file_ids(self) -> set[UUID]:
        return self._cache.local_ids()

    def _ensure_blob_on_disk(self, mix_id: UUID) -> Path:
        return self._cache.ensure_on_disk(mix_id)

    def _blob_path(self, mix_id: UUID) -> Path:
        return self._cache.blob_path(mix_id)

    def _refresh_intent_folders(self) -> None:
        intent_ids = [intent.id for intent in self.intents()]

        def _assigned(intent_id: UUID) -> Sequence[UUID]:
            assignment = self.assignment(intent_id)
            if assignment is None:
                return ()
            return assignment.mix_ids

        self._cache.refresh_intent_folders(intent_ids, _assigned)

    def _remove_intent_folder(self, intent_id: UUID) -> None:
        self._cache.remove_intent_folder(intent_id)

    def _cleanup_revoked_peer_session(self, device_id: UUID) -> None:
        """Drop Locator hints and in-process meet state after Catalog unpair."""
        if device_id in self._peer_urls:
            self._peer_urls.pop(device_id, None)
            self._persist_locator_hints()
        for agent in list(self._reachable):
            if agent.device_id == device_id:
                self._proved_agents.discard(id(agent))

    def _trust_payload(self, payload: dict[str, Any]) -> Device:
        if payload.get("v") != 1:
            raise ValueError("unsupported pairing payload version")
        name = payload["name"]
        public_key_pem = payload["public_key_pem"]
        if "device_id" not in payload:
            raise ValueError("pairing payload missing device_id")
        peer_id = UUID(payload["device_id"])
        priority = int(payload.get("priority", 100))
        expected = fingerprint_from_key(public_key_pem)
        claimed = payload.get("fingerprint") or payload.get("short_code")
        if claimed and str(claimed).upper() != expected:
            raise ValueError("fingerprint does not match public key")
        tls_cert_pem = payload.get("tls_cert_pem")
        claimed_tls_fp = payload.get("tls_cert_fingerprint")
        if not isinstance(tls_cert_pem, str) or not tls_cert_pem:
            raise ValueError("pairing payload missing Device TLS cert")
        computed_tls_fp = fingerprint_from_tls_cert(tls_cert_pem)
        if (
            isinstance(claimed_tls_fp, str)
            and claimed_tls_fp
            and claimed_tls_fp != computed_tls_fp
        ):
            raise ValueError("tls_cert_fingerprint does not match tls_cert_pem")
        claimed_tls_fp = computed_tls_fp
        existing = self.catalog.devices.get(peer_id)
        if existing is None:
            existing = next(
                (d for d in self.catalog.devices.values() if d.public_key_pem == public_key_pem),
                None,
            )
        # Re-meet after trust: presented TLS cert must match the pinned fingerprint.
        if (
            existing is not None
            and existing.tls_cert_fingerprint
            and existing.tls_cert_fingerprint != claimed_tls_fp
        ):
            raise ValueError(
                "peer Device TLS cert does not match pinned fingerprint; re-pair required"
            )
        self.catalog.unpaired_device_ids.discard(peer_id)
        if existing is not None and existing.tls_cert_fingerprint:
            peer = existing
        else:
            # New trust, or upgrade a pre-TLS peer with a TOFU pin.
            peer = Device(
                id=peer_id,
                name=name,
                public_key_pem=public_key_pem,
                priority=priority,
                tls_cert_fingerprint=claimed_tls_fp,
                tls_cert_pem=tls_cert_pem,
            )
            self._append_and_apply(
                EventType.DEVICE_PAIRED,
                {
                    "id": str(peer.id),
                    "name": peer.name,
                    "public_key_pem": peer.public_key_pem,
                    "priority": peer.priority,
                    "tls_cert_fingerprint": peer.tls_cert_fingerprint,
                    "tls_cert_pem": peer.tls_cert_pem,
                },
            )
            peer = self.catalog.devices[peer.id]
            self._extend_peer_client_ca(tls_cert_pem)
        if url := payload.get("url"):
            self.remember_peer_url(peer.id, url)
        return peer

    def bind_peer_ssl_context(self, ctx: ssl.SSLContext) -> None:
        """Attach the live Peer listener SSLContext for post-pair CA updates."""
        self._peer_ssl_context = ctx

    def _extend_peer_client_ca(self, cert_pem: str) -> None:
        """Add a newly trusted Peer cert to the live mTLS CA (if listening)."""
        if self._peer_ssl_context is None:
            return
        add_trusted_client_ca(self._peer_ssl_context, cert_pem)

    def accepts_peer_tls_cert(self, peer_id: UUID, cert_pem: str) -> bool:
        """True when cert matches the pinned Device TLS fingerprint for peer_id."""
        peer = self.catalog.devices.get(peer_id)
        if peer is None or not peer.tls_cert_fingerprint:
            return False
        try:
            return fingerprint_from_tls_cert(cert_pem) == peer.tls_cert_fingerprint
        except ValueError:
            return False

    def _trusts_public_key(self, public_key_pem: str) -> bool:
        return any(d.public_key_pem == public_key_pem for d in self.peers())

    def _verify_possession(self, nonce: str, signature: str, public_key_pem: str) -> bool:
        try:
            _load_public_key(public_key_pem).verify(
                base64.b64decode(signature),
                nonce.encode("utf-8"),
            )
        except (InvalidSignature, ValueError, TypeError):
            return False
        return True

    def _ensure_agent_proved(self, peer: DeviceAgent) -> bool:
        """Challenge an in-process Peer; proof lasts until disconnect."""
        key = id(peer)
        if key in self._proved_agents:
            return True
        if not self._trusts_public_key(peer.public_key_pem):
            return False
        nonce = secrets.token_urlsafe(32)
        try:
            signature = peer.prove_possession(nonce)
        except Exception as exc:
            if isinstance(exc, (KeyboardInterrupt, SystemExit)):
                raise
            self.note(f"meet proof failed for {peer.name}: {exc}", level=logging.WARNING)
            return False
        if not self._verify_possession(nonce, signature, peer.public_key_pem):
            self.note(f"meet proof failed for {peer.name}", level=logging.WARNING)
            return False
        self._proved_agents.add(key)
        return True

    def _ensure_http_peer_meet(self, url: str, peer_id: UUID) -> bool:
        """mTLS pin meet for an HTTP Locator (replaces /api/prove as the gate).

        Proves mutual auth by POSTing an authenticated Event pull (empty cursors).
        """
        peer = self.catalog.devices.get(peer_id)
        if peer is None or not peer.tls_cert_pem or not peer.tls_cert_fingerprint:
            self.note(
                f"meet failed ({url}): missing peer TLS pin",
                level=logging.WARNING,
            )
            return False
        try:
            with self._http_mtls_client(url, peer_id=peer_id) as client:
                # limit=1: prove mTLS without downloading the Peer's whole Event log.
                response = client.post(
                    f"{url.rstrip('/')}/api/events/pull",
                    json={"cursors": {}, "limit": 1},
                )
                response.raise_for_status()
        except Exception as exc:
            if isinstance(exc, (KeyboardInterrupt, SystemExit)):
                raise
            self.note(f"mTLS meet failed ({url}): {exc}", level=logging.WARNING)
            return False
        return True

    def _peer_id_for_url(self, peer_url: str) -> UUID | None:
        normalized = peer_url.rstrip("/")
        for peer_id, url in list(self._peer_urls.items()):
            if str(url).rstrip("/") == normalized:
                return peer_id
        return None

    def _http_mtls_client(
        self,
        peer_url: str,
        *,
        peer_id: UUID | None = None,
        base_url: str | None = None,
    ) -> httpx.Client:
        """Client that presents Device TLS cert and verifies the peer pin."""
        resolved = peer_id if peer_id is not None else self._peer_id_for_url(peer_url)
        peer = self.catalog.devices.get(resolved) if resolved is not None else None
        trust_pem = peer.tls_cert_pem if peer is not None else None
        if not trust_pem:
            raise ValueError(f"no pinned TLS cert for peer at {peer_url}")
        cert_path, key_path = write_tls_files(
            self.data_dir / "tls",
            cert_pem=self.tls_cert_pem,
            key_pem=self.tls_key_pem,
        )
        return mtls_httpx_client(
            trust_pem=trust_pem,
            client_cert=cert_path,
            client_key=key_path,
            timeout=_HTTP_TIMEOUT,
            base_url=base_url,
        )

    def _http_plain_or_tofu_client(self, peer_url: str) -> httpx.Client:
        """Pairing / prove: pin when known, else TOFU (verify=False)."""
        peer_id = self._peer_id_for_url(peer_url)
        peer = self.catalog.devices.get(peer_id) if peer_id is not None else None
        if peer is not None and peer.tls_cert_pem:
            return self._http_mtls_client(peer_url, peer_id=peer_id)
        if peer_url.lower().startswith("https://"):
            return tofu_httpx_client(timeout=_HTTP_TIMEOUT)
        return httpx.Client(timeout=_HTTP_TIMEOUT)

    def _append_and_apply(self, event_type: EventType, payload: dict[str, Any]) -> Event:
        event = self._journal.append_local(event_type, payload)
        self._mark_view_sections_for_event(event_type)
        # Mid-play PLAYHEAD ticks stay local for crash/resume; peers get them on
        # pause/stop/seek/skip/supervise boundaries (and other Event types).
        if event_type is not EventType.PLAYHEAD:
            self._schedule_auto_sync()
        return event

    def _schedule_auto_sync(self) -> None:
        """Pull on this device and nudge trusted reachable peers to pull too.

        Each side's ``sync`` still runs the mTLS (or in-proc prove) meet gate.
        Nested under ``_defer_auto_sync``, only the outermost exit schedules once.
        Local ``request_sync`` stays catalog-only (author already ``request_fill``s on
        Played / fillup). In-proc peers use ``fill=True`` so remote Played / Sequence
        Assignment updates fetch hours-demanded Files (HTTP peers get the same via
        ``POST /api/sync``). HTTP nudges run in the background so blackholed Locators
        cannot stall play/skip.
        """
        if self._auto_sync_defer_depth > 0:
            self._auto_sync_deferred = True
            return
        t0 = time.monotonic()
        self.request_sync()
        for peer in list(self._reachable):
            if not self._trusts_public_key(peer.public_key_pem):
                continue
            if not peer._trusts_public_key(self.public_key_pem):
                continue
            peer.request_sync(fill=True)
        trusted_ids = {p.id for p in self.peers()}
        nudge_urls = [
            url
            for peer_id, url in list(self._peer_urls.items())
            if peer_id in trusted_ids and not str(url).startswith("inproc://")
        ]
        if nudge_urls:
            self._request_http_nudge_sync(nudge_urls)
        self.note(
            f"auto-sync schedule took {(time.monotonic() - t0) * 1000:.0f}ms "
            f"(http_nudges={len(nudge_urls)})",
            level=logging.DEBUG,
        )

    def _request_http_nudge_sync(self, urls: list[str]) -> None:
        """Fire-and-forget HTTP sync nudges (single-flight with coalesce)."""
        with self._nudge_lock:
            self._nudge_pending_urls.extend(urls)
            if self._nudge_in_progress:
                return
            self._nudge_in_progress = True
        threading.Thread(
            target=self._run_http_nudge_background,
            daemon=True,
            name="tunebag-peer-nudge",
        ).start()

    def _run_http_nudge_background(self) -> None:
        try:
            while True:
                with self._nudge_lock:
                    urls = list(dict.fromkeys(self._nudge_pending_urls))
                    self._nudge_pending_urls.clear()
                    if not urls:
                        self._nudge_in_progress = False
                        return
                t0 = time.monotonic()
                with self._coalesce_activity_notices():
                    for url in urls:
                        self._http_nudge_sync(url)
                    self.note(
                        f"peer sync nudges took {(time.monotonic() - t0) * 1000:.0f}ms "
                        f"(n={len(urls)})",
                        level=logging.DEBUG,
                    )
        except BaseException:
            with self._nudge_lock:
                self._nudge_in_progress = False
                self._nudge_pending_urls.clear()
            raise

    def _http_nudge_sync(self, peer_url: str) -> None:
        """Best-effort: ask the HTTP peer to run its own pull sync (mTLS)."""
        try:
            with self._http_mtls_client(peer_url) as client:
                response = client.post(f"{peer_url.rstrip('/')}/api/sync")
                response.raise_for_status()
        except Exception as exc:
            if isinstance(exc, (KeyboardInterrupt, SystemExit)):
                raise
            self.note(f"auto-sync nudge failed ({peer_url}): {exc}", level=logging.WARNING)

    def _request_peers_yield(self) -> None:
        """Best-effort: ask reachable trusted Peers to pause local playback.

        Playing stays local (not Event log). Unreachable Peers are left alone.
        Failures never fail local play. In-process peers yield on this thread
        (immediate mute); HTTP Locators run in the background so a 5s timeout
        cannot stall play/skip/mark-played.
        """
        t0 = time.monotonic()
        for peer in list(self._reachable):
            if not self._trusts_public_key(peer.public_key_pem):
                continue
            if not self._ensure_agent_proved(peer):
                continue
            try:
                if peer.yield_playback():
                    self.note(f"peer {peer.name} yielded playback")
            except Exception as exc:
                if isinstance(exc, (KeyboardInterrupt, SystemExit)):
                    raise
                self.note(
                    f"peer yield failed for {peer.name}: {exc}",
                    level=logging.WARNING,
                )
        trusted_ids = {p.id for p in self.peers()}
        http_targets: list[tuple[str, str]] = []
        for peer_id, url in list(self._peer_urls.items()):
            if peer_id not in trusted_ids:
                continue
            if str(url).startswith("inproc://"):
                continue
            peer = self.catalog.devices.get(peer_id)
            label = peer.name if peer is not None else str(peer_id)
            http_targets.append((url, label))
        if http_targets:
            self._request_http_peers_yield(http_targets)
        self.note(
            f"peer yield schedule took {(time.monotonic() - t0) * 1000:.0f}ms "
            f"(http={len(http_targets)})",
            level=logging.DEBUG,
        )

    def _request_http_peers_yield(
        self, targets: list[tuple[str, str]]
    ) -> None:
        """Fire-and-forget HTTP yield posts (single-flight with coalesce)."""
        with self._yield_lock:
            self._yield_pending_targets.extend(targets)
            if self._yield_in_progress:
                self._yield_pending = True
                return
            self._yield_in_progress = True
            self._yield_pending = False
        threading.Thread(
            target=self._run_http_peers_yield_background,
            daemon=True,
            name="tunebag-peer-yield",
        ).start()

    def _run_http_peers_yield_background(self) -> None:
        try:
            while True:
                with self._yield_lock:
                    targets = list(dict.fromkeys(self._yield_pending_targets))
                    self._yield_pending_targets.clear()
                    if not targets:
                        self._yield_in_progress = False
                        self._yield_pending = False
                        return
                t0 = time.monotonic()
                for url, label in targets:
                    self._http_request_yield(url, label=label)
                self.note(
                    f"peer http yield took {(time.monotonic() - t0) * 1000:.0f}ms "
                    f"(n={len(targets)})",
                    level=logging.DEBUG,
                )
                with self._yield_lock:
                    if not self._yield_pending and not self._yield_pending_targets:
                        self._yield_in_progress = False
                        return
                    self._yield_pending = False
        except BaseException:
            with self._yield_lock:
                self._yield_in_progress = False
                self._yield_pending = False
                self._yield_pending_targets.clear()
            raise

    def _http_request_yield(self, peer_url: str, *, label: str) -> None:
        """Best-effort: POST /api/player/yield on an HTTP Peer Locator (mTLS)."""
        try:
            with self._http_mtls_client(peer_url) as client:
                response = client.post(f"{peer_url.rstrip('/')}/api/player/yield")
                response.raise_for_status()
                yielded = bool(response.json().get("yielded"))
            if yielded:
                self.note(f"peer {label} yielded playback")
        except Exception as exc:
            if isinstance(exc, (KeyboardInterrupt, SystemExit)):
                raise
            self.note(
                f"peer yield failed ({peer_url}): {exc}",
                level=logging.WARNING,
            )

    def _ingest(self, event: Event) -> None:
        """Peer Event ingest via CatalogJournal (dedupe / buffer / verify / apply)."""
        self._journal.ingest_foreign(event)

    def _upsert_intent_and_rebuild(
        self,
        intent: Intent,
        *,
        cleared_device_ids: list[UUID] | None = None,
        fill: bool = False,
    ) -> None:
        with self._defer_auto_sync():
            with self._view_notice_batch():
                with self._journal.hold():
                    self._append_and_apply(
                        EventType.INTENT_UPSERTED,
                        encode_intent(intent, cleared_device_ids=cleared_device_ids),
                    )
                    # Catalog may have merged peer device_hours; rebuild from that.
                    # INTENT_UPSERT rebuild+prune must stay under journal.hold() so
                    # export never sees a half-written intent; request_fill
                    # only starts a thread (safe under the lock).
                    merged = self.catalog.intents[intent.id]
                    self._maintenance.after_catalog_change(
                        CatalogChange(
                            CatalogChangeReason.INTENT_UPSERT,
                            intent=merged,
                            fill_async=fill,
                        )
                    )

    def _delete_retired_file_if_replaced(self, retired_mix_id: UUID) -> None:
        """Drop a played/skipped mix's bytes once another assigned mix is local.

        Keeps the blob while it is still the current mix so playback can continue,
        while the Playlog previous-File cushion still holds, and while the mix
        remains on any local assignment (long-budget tails keep played/skipped
        Files; prune removes them after they leave every assignment).
        """
        if not self._has_local_file(retired_mix_id):
            return
        if retired_mix_id == self._current_mix_id:
            return
        if self._is_playlog_previous_retained(retired_mix_id):
            return
        for intent in self.intents():
            assignment = self.assignment(intent.id)
            if assignment is not None and retired_mix_id in assignment.mix_ids:
                return
        replacement_local = False
        for intent in self.intents():
            assignment = self.assignment(intent.id)
            if assignment is None:
                continue
            for mix_id in assignment.mix_ids:
                if mix_id != retired_mix_id and self._has_local_file(mix_id):
                    replacement_local = True
                    break
            if replacement_local:
                break
        if replacement_local:
            self.remove_local_file(retired_mix_id)

    def _on_journal_applied(self, event: Event, effects: LocalEffects) -> None:
        """Live apply side effects: LocalEffects, UI notices, and unpair cleanup.

        Unknown-author buffer flush is CatalogJournal policy (before this callback).
        """
        self._run_local_effects(effects)
        if event.type in (EventType.MIX_REJECTED, EventType.MIX_UNREJECTED):
            self._sync_reject_file_delete_schedule(UUID(event.payload["mix_id"]))
        if event.device_id != self.device.id:
            self._record_view_sections_for_event(event.type)
        if event.type is EventType.DEVICE_UNPAIRED:
            device_id = UUID(event.payload["id"])
            if device_id != self.device.id:
                self._cleanup_revoked_peer_session(device_id)

    def _run_local_effects(self, effects: LocalEffects) -> None:
        for mix_id in effects.delete_files:
            self.remove_local_file(mix_id)
        for intent_id in effects.remove_intent_folders:
            self._remove_intent_folder(intent_id)

    def _sign(self, event: Event) -> str:
        signature = self._private_key.sign(_event_bytes(event))
        return base64.b64encode(signature).decode("ascii")

    def _verify(self, event: Event, public_key_pem: str) -> bool:
        if not event.signature:
            return False
        public_key = _load_public_key(public_key_pem)
        try:
            public_key.verify(base64.b64decode(event.signature), _event_bytes(event))
        except InvalidSignature:
            return False
        return True

    def _http_fetch_pairing(self, peer_url: str) -> dict[str, Any]:
        with self._http_plain_or_tofu_client(peer_url) as client:
            response = client.get(f"{peer_url.rstrip('/')}/api/pairing")
            response.raise_for_status()
            return response.json()

    def _http_pair_status(self, peer_url: str) -> dict[str, Any]:
        with self._http_plain_or_tofu_client(peer_url) as client:
            response = client.get(f"{peer_url.rstrip('/')}/api/pair/session")
            response.raise_for_status()
            return response.json()

    def _http_pair_join(self, peer_url: str, body: dict[str, Any]) -> dict[str, Any]:
        with self._http_plain_or_tofu_client(peer_url) as client:
            response = client.post(
                f"{peer_url.rstrip('/')}/api/pair/session/join",
                json=body,
            )
            if response.status_code >= 400:
                detail = _http_error_detail(response)
                raise ValueError(detail)
            return response.json()

    def _http_pair_confirm(self, peer_url: str, body: dict[str, Any]) -> dict[str, Any]:
        with self._http_plain_or_tofu_client(peer_url) as client:
            response = client.post(
                f"{peer_url.rstrip('/')}/api/pair/session/confirm",
                json=body,
            )
            if response.status_code >= 400:
                detail = _http_error_detail(response)
                raise ValueError(detail)
            return response.json()

    def _http_pair_cancel(self, peer_url: str, session_id: str) -> None:
        with self._http_plain_or_tofu_client(peer_url) as client:
            response = client.post(
                f"{peer_url.rstrip('/')}/api/pair/session/cancel",
                json={"session_id": session_id},
            )
            response.raise_for_status()

    def _http_prove(self, peer_url: str, nonce: str) -> str:
        with self._http_plain_or_tofu_client(peer_url) as client:
            response = client.post(
                f"{peer_url.rstrip('/')}/api/prove",
                json={"nonce": nonce},
            )
            response.raise_for_status()
            signature = response.json().get("signature")
        if not isinstance(signature, str) or not signature:
            raise ValueError("peer prove response missing signature")
        return signature

    def _http_pull_ingest(self, peer_url: str) -> int:
        """Pull + ingest Peer Events in batches (mTLS meet).

        Uses ``limit`` / ``x-tunebag-truncated`` so a playhead-heavy Peer cannot
        blow one HTTP body or one ingest pass. Each batch is ingested before the
        next pull so cursors advance and RAM stays bounded. Legacy Peers that
        ignore ``limit`` and omit the header still work (one shot).
        """
        applied = 0
        for _ in range(10_000):
            cursors = self.event_cursors()
            with self._http_mtls_client(peer_url) as client:
                response = client.post(
                    f"{peer_url.rstrip('/')}/api/events/pull",
                    json={
                        "cursors": cursors,
                        "limit": _EVENT_PULL_BATCH_LIMIT,
                    },
                )
                if response.status_code == 404:
                    response = client.get(f"{peer_url.rstrip('/')}/api/events")
                    response.raise_for_status()
                    batch = _parse_events_ndjson(response.text)
                    if batch:
                        self.ingest_events(batch, rebuild=False)
                        applied += len(batch)
                    return applied
                response.raise_for_status()
                truncated = response.headers.get("x-tunebag-truncated", "").lower() in (
                    "1",
                    "true",
                )
                batch = _parse_events_ndjson(response.text)
            if batch:
                self.ingest_events(batch, rebuild=False)
                applied += len(batch)
            if not truncated or not batch:
                break
        return applied

    def _http_fetch_events(self, peer_url: str) -> list[Event]:
        """Pull peer events via POST cursors + NDJSON over mTLS Peer meet (one batch).

        Prefer ``_http_pull_ingest`` for Sync. Kept for meet probes / callers that
        only need a snapshot of the next batch.
        """
        cursors = self.event_cursors()
        with self._http_mtls_client(peer_url) as client:
            response = client.post(
                f"{peer_url.rstrip('/')}/api/events/pull",
                json={
                    "cursors": cursors,
                    "limit": _EVENT_PULL_BATCH_LIMIT,
                },
            )
            if response.status_code == 404:
                response = client.get(f"{peer_url.rstrip('/')}/api/events")
            response.raise_for_status()
        return _parse_events_ndjson(response.text)


def _parse_events_ndjson(body: str) -> list[Event]:
    """Parse NDJSON Event lines; also accept legacy ``{\"events\": [...]}`` JSON."""
    text = body.strip()
    if not text:
        return []
    if text.startswith("{"):
        try:
            raw = json.loads(text)
        except json.JSONDecodeError:
            raw = None
        if isinstance(raw, dict) and "events" in raw:
            return [Event.model_validate(item) for item in raw["events"]]
    events: list[Event] = []
    for line in text.splitlines():
        line = line.strip()
        if not line:
            continue
        events.append(Event.model_validate_json(line))
    return events


def _mix_cover_beats(a: Mix, b: Mix) -> bool:
    """Newer release_year wins; dated beats undated; smaller id ties."""
    ya, yb = a.release_year, b.release_year
    if ya is not None and yb is not None and ya != yb:
        return ya > yb
    if ya is not None and yb is None:
        return True
    if ya is None and yb is not None:
        return False
    return a.id < b.id


def _normalize_artist_url(url: str) -> str:
    cleaned = url.strip().rstrip("/")
    return (
        bandcamp_normalize_artist_url(cleaned)
        or youtube_normalize_artist_url(cleaned)
        or cleaned
    )


def _as_naive_utc(dt: datetime | None) -> datetime | None:
    """Normalize to naive UTC so compares match ``datetime.utcnow`` clocks."""
    if dt is None:
        return None
    if dt.tzinfo is None:
        return dt
    return dt.astimezone(UTC).replace(tzinfo=None)


def _device_hours_from_spec(entries: list[DeviceHoursSpec]) -> list[DeviceHours]:
    hours: list[DeviceHours] = []
    for entry in entries:
        if len(entry) == 2:
            device_id, budget = entry
            hours.append(DeviceHours(device_id=device_id, budget_seconds=budget))
        elif len(entry) == 3:
            device_id, budget, expires_at = entry
            hours.append(
                DeviceHours(
                    device_id=device_id,
                    budget_seconds=budget,
                    expires_at=_as_naive_utc(expires_at),
                )
            )
        else:
            raise ValueError(
                "device_hours entries must be (device_id, budget) "
                "or (device_id, budget, expires_at)"
            )
    return hours


def _event_bytes(event: Event) -> bytes:
    body = {
        "id": str(event.id),
        "type": event.type.value,
        "device_id": str(event.device_id),
        "created_at": event.created_at.isoformat(),
        "seq": int(event.seq),
        "payload": event.payload,
    }
    return json.dumps(body, sort_keys=True, separators=(",", ":")).encode()


def _http_error_detail(response: httpx.Response) -> str:
    try:
        data = response.json()
    except Exception:
        return response.text or f"HTTP {response.status_code}"
    detail = data.get("detail") if isinstance(data, dict) else None
    if isinstance(detail, str):
        return detail
    return response.text or f"HTTP {response.status_code}"


def _load_private_key(pem: str) -> Ed25519PrivateKey:
    key = serialization.load_pem_private_key(pem.encode(), password=None)
    if not isinstance(key, Ed25519PrivateKey):
        raise TypeError("expected Ed25519 private key")
    return key


def _load_public_key(pem: str) -> Ed25519PublicKey:
    key = serialization.load_pem_public_key(pem.encode())
    if not isinstance(key, Ed25519PublicKey):
        raise TypeError("expected Ed25519 public key")
    return key


def _load_later_features() -> list[str]:
    path = Path(__file__).resolve().parents[2] / "docs" / "LATER.md"
    if not path.is_file():
        return []
    lines = path.read_text(encoding="utf-8").splitlines()
    features: list[str] = []
    in_planned = False
    for line in lines:
        if line.startswith("## Planned features"):
            in_planned = True
            continue
        if in_planned and line.startswith("## "):
            break
        if in_planned and line.startswith("- "):
            features.append(line[2:].strip())
    return features


class _SourceOriginFetch:
    """OriginFetch adapter over the agent's Source + download progress hook."""

    def __init__(
        self,
        source: Source,
        on_progress: Callable[[int, int | None], None],
    ) -> None:
        self._source = source
        self._on_progress = on_progress

    def fetch_mix(self, mix: Mix) -> bytes:
        return self._source.fetch_bytes(mix.url, on_progress=self._on_progress)

    def fetch_album(self, mix: Mix) -> list[bytes]:
        return [
            self._source.fetch_bytes(track.url, on_progress=self._on_progress)
            for track in mix.tracks
        ]
