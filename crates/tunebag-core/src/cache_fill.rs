//! Cache fill from live Peers, the Cache snapshots, playable local paths, and the Peer File
//! routes (Python `cache_fill.py` + `release_cache.py` + `device_core_api` cache/playable shapes
//! + `web.create_peer_app` File/cover/fill routes).
//!
//! * **Fill** (`requestFill`; also kicked by `syncCatalog`, peer nudge `POST /api/sync` after
//!   pull, and mDNS `follow_discovered` after meet): single-flight background pass over this
//!   Device's Assignments in soonest-needed order.
//!   A Release is copied from the first live Peer that holds it **completely** (HEAD probe, then
//!   GET into a staging path renamed into `blobs/` only when whole), else **origin** via
//!   `origin_download::fetch_audio_bytes` when policy allows (SKU `origin_fetch`, Metered
//!   allowlist, Fill now / Fill all overrides, preferred-origin peer wait).
//! * **Live Peers** are the paired Peers with a Locator that pass the mTLS meet (the authenticated
//!   Event pull) at the start of a pass; snapshots never touch the network and read the result of
//!   the last pass.
//! * **Serve**: HEAD/GET `/api/files/{id}`, `/api/files/{id}/tracks/{n}`, `/api/covers/{id}` and
//!   `POST /api/fill`, all behind the pinned-client-cert gate.
//!
//! * **Soft -> Hard Reject deletes** and **unassigned File prune** (Cache "Other") run at the end
//!   of every fill pass (`commit_reject_file_deletes`, `prune_unassigned_files`), as Python's
//!   `fill_caches` does (no timer thread). Play verbs also prune when they change Assignments.
//!
//! Metered / preferred-origin gating and origin download match Python `cache_fill.py`.
//! Not ported: intent-folder links, display-title cleanup.
//!
//! Locking: the Journal lock is only held for short reads, never across network or disk copies,
//! and never together with `inner`; notices are flushed with no lock held.

use std::collections::{BTreeMap, BTreeSet};
use std::fs;
use std::io::Read;
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Condvar, Mutex, MutexGuard, OnceLock, Weak};
use std::thread::JoinHandle;
use std::time::{Duration, Instant};

use crate::origin_download;

use serde_json::{json, Value};
use uuid::Uuid;

use crate::catalog::{CoreError, Result};
use crate::catalog_browse;
use crate::cover_fetch::{
    default_cover_fetcher, fetch_with_fallbacks, youtube_vi_extras_for_mix,
};
use crate::event::EventType;
use crate::journal::Journal;
use crate::notice::{self, Section};
use crate::peer_bytes::{Held, PeerBytes};
use crate::peer_http::{PinnedClient, Request, Response};
use crate::peer_sync::PeerSync;
use crate::playback::{hard_rejected_ids, unassigned_local_ids_to_prune, Listen, Playback};
use crate::projection::{CatalogState, Mix};
use crate::release_cache::{album_timeline_location, album_track_filename, cover_media_type, is_album, ReleaseCache};
use crate::sequence;

const FILL_THREAD: &str = "tunebag-fill";
const FILLUP_THREAD: &str = "tunebag-fillup";
const PROGRESS_NOTICE_EVERY: Duration = Duration::from_secs(1);

/// Append Cache presence when Catalog for `local` differs. Returns whether an Event was written.
fn announce_presence_locked(journal: &mut Journal, mix_id: Uuid, held: bool) -> bool {
    let Some(local) = journal.state().local_device_id else {
        return false;
    };
    let already = journal.state().cache_holders.get(&(mix_id, local)).copied().unwrap_or(false);
    if already == held {
        return false;
    }
    let event_type = if held {
        EventType::ReleaseCached
    } else {
        EventType::ReleaseUncached
    };
    journal
        .append_local(event_type, json!({ "mix_id": mix_id.to_string() }))
        .is_ok()
}
/// Sequence-prefix Releases whose covers are hydrated besides the Assignment (Python `_COVER_HYDRATE_SEQUENCE_PREFIX`).
const COVER_SEQUENCE_PREFIX: usize = 3;
const PEER_COPIES: usize = 2;
const ORIGIN_DOWNLOADS_PER_PLATFORM: usize = 2;
const CACHE_ERROR_MAX_LEN: usize = 500;

/// One paired Peer that passed meet for this fill pass.
pub(crate) struct LivePeer {
    pub(crate) device_id: Uuid,
    pub(crate) priority: i64,
    pub(crate) bytes: PeerBytes,
}

fn lock<T>(m: &Mutex<T>) -> MutexGuard<'_, T> {
    m.lock().unwrap_or_else(|poisoned| poisoned.into_inner())
}

fn origin_cookie_pool_for_fetch(journal: &Arc<Mutex<Journal>>) -> Vec<origin_download::PooledCookie> {
    let journal = lock(journal);
    origin_download::pooled_cookies_from_state(journal.state())
}

fn emit_origin_cookies_if_new(journal: &Arc<Mutex<Journal>>, netscape: &str) {
    let normalized = origin_download::normalize_netscape(netscape);
    if normalized.is_empty() {
        return;
    }
    let hash = origin_download::hash_netscape(&normalized);
    let _ = origin_download::maybe_emit_origin_cookies(journal, &normalized, &hash);
}

#[derive(Clone, Copy)]
struct Download {
    downloaded: u64,
    total: Option<u64>,
}

#[derive(Default)]
struct Inner {
    in_progress: bool,
    /// A request arrived mid-pass: run one more pass when this one ends (coalesced).
    pending: bool,
    pending_override_intent_id: Option<Uuid>,
    pending_override_all_intents: bool,
    /// Overrides for the pass currently running (Fill now / Fill all).
    active_override_intent_id: Option<Uuid>,
    active_override_all_intents: bool,
    metered: bool,
    current_mix_id: Option<Uuid>,
    downloads: BTreeMap<Uuid, Download>,
    /// Mixes currently in the origin-fetch phase (not peer copy).
    origin_phase: BTreeSet<Uuid>,
    /// Intent that owns each in-flight download (for metered cancel allowlist).
    download_intent: BTreeMap<Uuid, Uuid>,
    /// Origin downloads cancelled by metered-on (progress returns false).
    cancel_mixes: BTreeSet<Uuid>,
    failures: BTreeMap<Uuid, String>,
    /// Peers that passed the meet in the last probe (`live_peers` / fill).
    /// `peersSnapshot` reads this instead of meeting inline on the host queue.
    live_peer_ids: BTreeSet<Uuid>,
    last_progress_notice: Option<Instant>,
}

/// Coalesced Sequence fillup after Skip / Mark played / Reject-and-continue settle.
#[derive(Default)]
struct FillupQueue {
    pending_exclude: BTreeSet<Uuid>,
    in_progress: bool,
    /// Another schedule arrived mid-pass: run once more when this one ends.
    pending_rerun: bool,
}

#[derive(Clone, Copy)]
struct SlotCounter {
    free: usize,
    capacity: usize,
}

struct FillSlots {
    inner: Mutex<(SlotCounter, BTreeMap<String, SlotCounter>)>,
    cvar: Condvar,
}

impl FillSlots {
    fn new() -> Self {
        Self {
            inner: Mutex::new((
                SlotCounter {
                    free: PEER_COPIES,
                    capacity: PEER_COPIES,
                },
                BTreeMap::new(),
            )),
            cvar: Condvar::new(),
        }
    }

    fn try_acquire_peer(&self) -> bool {
        let mut guard = lock(&self.inner);
        if guard.0.free > 0 {
            guard.0.free -= 1;
            true
        } else {
            false
        }
    }

    fn release_peer(&self) {
        let mut guard = lock(&self.inner);
        guard.0.free = (guard.0.free + 1).min(guard.0.capacity);
        drop(guard);
        self.cvar.notify_all();
    }

    fn try_acquire_origin(&self, platform: &str) -> bool {
        let mut guard = lock(&self.inner);
        let entry = guard.1.entry(platform.to_string()).or_insert(SlotCounter {
            free: ORIGIN_DOWNLOADS_PER_PLATFORM,
            capacity: ORIGIN_DOWNLOADS_PER_PLATFORM,
        });
        if entry.free > 0 {
            entry.free -= 1;
            true
        } else {
            false
        }
    }

    fn release_origin(&self, platform: &str) {
        let mut guard = lock(&self.inner);
        if let Some(entry) = guard.1.get_mut(platform) {
            entry.free = (entry.free + 1).min(entry.capacity);
        }
        drop(guard);
        self.cvar.notify_all();
    }

    fn wait_for_slot(&self) {
        let guard = lock(&self.inner);
        let _ = self.cvar.wait_timeout(guard, Duration::from_millis(50)).ok();
    }
}

fn is_fill_cancelled(message: &str) -> bool {
    message == origin_download::CANCELLED || clean_cache_error(message) == origin_download::CANCELLED
}

fn clean_cache_error(message: &str) -> String {
    let mut out = String::with_capacity(message.len());
    let mut chars = message.chars().peekable();
    while let Some(c) = chars.next() {
        if c == '\x1b' {
            if chars.next() == Some('[') {
                while matches!(chars.peek(), Some(c) if c.is_ascii_digit() || *c == ';') {
                    chars.next();
                }
                if chars.next() == Some('m') {
                    continue;
                }
            }
        }
        out.push(c);
    }
    let text: String = out.split_whitespace().collect::<Vec<_>>().join(" ");
    if text.len() > CACHE_ERROR_MAX_LEN {
        let end = CACHE_ERROR_MAX_LEN.saturating_sub(1);
        format!("{}…", &text[..text.floor_char_boundary(end)])
    } else {
        text
    }
}

fn catalog_assignment_includes(state: &CatalogState, intent_id: Uuid, mix_id: Uuid, device_id: Uuid) -> bool {
    state
        .assignments
        .get(&(intent_id, device_id))
        .is_some_and(|a| a.mix_ids.contains(&mix_id))
}

fn preferred_origin_device_id(
    state: &CatalogState,
    local_device_id: Uuid,
    intent_id: Uuid,
    mix_id: Uuid,
    live: &[LivePeer],
) -> Option<Uuid> {
    let mut candidates: Vec<(i64, Uuid)> = Vec::new();
    if catalog_assignment_includes(state, intent_id, mix_id, local_device_id) {
        let priority = state.devices.get(&local_device_id).map_or(100, |d| d.priority);
        candidates.push((priority, local_device_id));
    }
    for peer in live {
        if catalog_assignment_includes(state, intent_id, mix_id, peer.device_id) {
            candidates.push((peer.priority, peer.device_id));
        }
    }
    if candidates.is_empty() {
        None
    } else {
        candidates.sort_by(|a, b| a.0.cmp(&b.0).then_with(|| a.1.to_string().cmp(&b.1.to_string())));
        Some(candidates[0].1)
    }
}

fn origin_override(intent_id: Uuid, override_intent_id: Option<Uuid>, override_all_intents: bool) -> bool {
    if override_all_intents {
        return true;
    }
    override_intent_id.is_some_and(|id| id == intent_id)
}

fn metered_origin_allowlist(
    intent_id: Uuid,
    current_mix_id: Option<Uuid>,
    state: &CatalogState,
    local_device_id: Uuid,
) -> BTreeSet<Uuid> {
    let Some(assignment) = state.assignments.get(&(intent_id, local_device_id)) else {
        return BTreeSet::new();
    };
    if assignment.mix_ids.is_empty() {
        return BTreeSet::new();
    }
    let index = current_mix_id
        .and_then(|current| assignment.mix_ids.iter().position(|id| *id == current))
        .unwrap_or(0);
    let mut allowed = BTreeSet::new();
    allowed.insert(assignment.mix_ids[index]);
    if index + 1 < assignment.mix_ids.len() {
        allowed.insert(assignment.mix_ids[index + 1]);
    }
    allowed
}

fn origin_fetch_allowed(
    origin_fetch: bool,
    metered: bool,
    intent_id: Uuid,
    mix_id: Uuid,
    override_intent_id: Option<Uuid>,
    override_all_intents: bool,
    current_mix_id: Option<Uuid>,
    state: &CatalogState,
    local_device_id: Uuid,
) -> bool {
    if !origin_fetch {
        return false;
    }
    if !metered {
        return true;
    }
    if origin_override(intent_id, override_intent_id, override_all_intents) {
        return true;
    }
    metered_origin_allowlist(intent_id, current_mix_id, state, local_device_id).contains(&mix_id)
}

fn peer_holds_complete(peer: &PeerBytes, mix: &Mix) -> bool {
    match peer.probe(mix.id) {
        Ok(Some(held)) => match held {
            Held::Mix => !is_album(mix),
            Held::Album(n) => is_album(mix) && n == mix.tracks.len(),
        },
        _ => false,
    }
}

fn announced_holder(state: &CatalogState, mix_id: Uuid, device_id: Uuid) -> bool {
    state.cache_holders.get(&(mix_id, device_id)) == Some(&true)
}

/// Live Catalog-announced holders count as supply without HEAD; else fall back to probing all.
fn peer_can_supply(state: &CatalogState, live: &[LivePeer], mix: &Mix) -> bool {
    if live.iter().any(|p| announced_holder(state, mix.id, p.device_id)) {
        return true;
    }
    live.iter().any(|p| peer_holds_complete(&p.bytes, mix))
}

/// Announced live holders first (by device priority), then remaining live Peers (stable order).
fn order_peers_for_copy(state: &CatalogState, mix_id: Uuid, live: &[LivePeer]) -> Vec<usize> {
    let mut holders: Vec<usize> = live
        .iter()
        .enumerate()
        .filter(|(_, p)| announced_holder(state, mix_id, p.device_id))
        .map(|(i, _)| i)
        .collect();
    holders.sort_by_key(|&i| (live[i].priority, live[i].device_id.to_string()));
    let holder_set: BTreeSet<usize> = holders.iter().copied().collect();
    holders.extend((0..live.len()).filter(|i| !holder_set.contains(i)));
    holders
}

fn origin_pass_policy(
    state: &CatalogState,
    local_device_id: Uuid,
    intent_id: Uuid,
    mix_id: Uuid,
    live: &[LivePeer],
    origin_fetch: bool,
    metered: bool,
    current_mix_id: Option<Uuid>,
    override_intent_id: Option<Uuid>,
    override_all_intents: bool,
) -> bool {
    let preferred_id = preferred_origin_device_id(state, local_device_id, intent_id, mix_id, live);
    if preferred_id.is_some_and(|id| id != local_device_id)
        && !origin_override(intent_id, override_intent_id, override_all_intents)
    {
        return false;
    }
    origin_fetch_allowed(
        origin_fetch,
        metered,
        intent_id,
        mix_id,
        override_intent_id,
        override_all_intents,
        current_mix_id,
        state,
        local_device_id,
    )
}

fn fetch_actionable(
    state: &CatalogState,
    local_device_id: Uuid,
    intent_id: Uuid,
    mix: &Mix,
    live: &[LivePeer],
    origin_fetch: bool,
    metered: bool,
    current_mix_id: Option<Uuid>,
    override_intent_id: Option<Uuid>,
    override_all_intents: bool,
) -> bool {
    if mix.rejected {
        return false;
    }
    if peer_can_supply(state, live, mix) {
        return true;
    }
    origin_pass_policy(
        state,
        local_device_id,
        intent_id,
        mix.id,
        live,
        origin_fetch,
        metered,
        current_mix_id,
        override_intent_id,
        override_all_intents,
    )
}

/// Listen state `playablePath` needs beyond the Catalog (owned by the Player, not the Cache).
#[derive(Clone, Copy, Default)]
pub(crate) struct PlayView {
    /// The live current Release.
    pub current: Option<Uuid>,
    /// The Playlog previous Release while its cushion still holds.
    pub retained_previous: Option<Uuid>,
}

/// One missing Release of this Device's Assignment.
#[derive(Clone)]
struct Candidate {
    urgency: f64,
    intent_key: String,
    index: usize,
    intent_id: Uuid,
    mix: Mix,
}

struct DownloadJob {
    handle: JoinHandle<(Uuid, Uuid, std::result::Result<(), String>)>,
    mix_id: Uuid,
    held_peer: bool,
    held_platform: Option<String>,
}

pub(crate) struct CacheFill {
    journal: Arc<Mutex<Journal>>,
    sync: Arc<PeerSync>,
    activity: Arc<crate::activity::ActivityLog>,
    cache: ReleaseCache,
    stop: AtomicBool,
    origin_fetch: AtomicBool,
    /// Test bags: run deferred Sequence fillup inline so invoke stays synchronous.
    inline_fillup: AtomicBool,
    /// Peer nudge defer held across background fillup until the pass finishes.
    fillup_nudge_held: AtomicBool,
    inner: Mutex<Inner>,
    fillup: Mutex<FillupQueue>,
    playback_for_prune: OnceLock<Weak<Mutex<Playback>>>,
}

impl CacheFill {
    pub(crate) fn new(
        journal: Arc<Mutex<Journal>>,
        sync: Arc<PeerSync>,
        data_dir: &Path,
        activity: Arc<crate::activity::ActivityLog>,
    ) -> Arc<Self> {
        let this = Arc::new(Self {
            journal,
            sync: sync.clone(),
            activity,
            cache: ReleaseCache::new(data_dir),
            stop: AtomicBool::new(false),
            origin_fetch: AtomicBool::new(true),
            inline_fillup: AtomicBool::new(false),
            fillup_nudge_held: AtomicBool::new(false),
            inner: Mutex::new(Inner::default()),
            fillup: Mutex::new(FillupQueue::default()),
            playback_for_prune: OnceLock::new(),
        });
        sync.set_fill_on_nudge(&this);
        this
    }

    pub(crate) fn set_playback_for_prune(&self, playback: Weak<Mutex<Playback>>) {
        let _ = self.playback_for_prune.set(playback);
    }

    /// When true, [`Self::schedule_fillup_excluding`] is a no-op signal and Listen runs fillup
    /// on the advance hot path (integration tests). Production stays false (background).
    pub(crate) fn set_inline_fillup(&self, inline: bool) {
        self.inline_fillup.store(inline, Ordering::SeqCst);
    }

    pub(crate) fn inline_fillup(&self) -> bool {
        self.inline_fillup.load(Ordering::SeqCst)
    }

    /// Hold outbound peer nudges until background Sequence fillup finishes (or inline path
    /// drops its own [`Self::defer_nudge`] guard).
    pub(crate) fn hold_nudge_for_fillup(self: &Arc<Self>) {
        if !self.fillup_nudge_held.swap(true, Ordering::SeqCst) {
            self.sync.begin_defer_nudge();
        }
    }

    fn release_nudge_for_fillup(self: &Arc<Self>) {
        if self.fillup_nudge_held.swap(false, Ordering::SeqCst) {
            self.sync.end_defer_nudge();
        }
    }

    /// After settle: queue Sequence fillup that excludes `exclude` from draws (Drop parity).
    /// Coalesces rapid Skips into one background pass. No-op when [`Self::inline_fillup`].
    pub(crate) fn schedule_fillup_excluding(self: &Arc<Self>, exclude: BTreeSet<Uuid>) {
        if self.inline_fillup() {
            return;
        }
        self.hold_nudge_for_fillup();
        let mut q = lock(&self.fillup);
        q.pending_exclude.extend(exclude);
        if q.in_progress {
            q.pending_rerun = true;
            return;
        }
        q.in_progress = true;
        drop(q);
        let this = self.clone();
        let spawned = std::thread::Builder::new()
            .name(FILLUP_THREAD.into())
            .spawn(move || this.run_deferred_fillup());
        if spawned.is_err() {
            // Spawn failed: run inline so Skipped/Played are not left without SEQUENCE_BUILT.
            self.clone().run_deferred_fillup();
        }
    }

    fn fillup_in_progress(&self) -> bool {
        lock(&self.fillup).in_progress
    }

    fn run_deferred_fillup(self: Arc<Self>) {
        loop {
            let exclude = {
                let mut q = lock(&self.fillup);
                q.pending_rerun = false;
                std::mem::take(&mut q.pending_exclude)
            };
            let Some(playback) = self
                .playback_for_prune
                .get()
                .and_then(|weak| weak.upgrade())
            else {
                let mut q = lock(&self.fillup);
                q.in_progress = false;
                q.pending_rerun = false;
                q.pending_exclude.clear();
                drop(q);
                self.release_nudge_for_fillup();
                return;
            };
            let ran = catch_unwind(AssertUnwindSafe(|| {
                let mut journal = lock(&self.journal);
                let mut pb = lock(&playback);
                journal.hold(|j| {
                    let mut listen = Listen {
                        j,
                        pb: &mut pb,
                        cache: &self.cache,
                        fill: &self,
                    };
                    let exclude_ref = (!exclude.is_empty()).then_some(&exclude);
                    listen.commit_fillup_all_excluding(exclude_ref)?;
                    for id in &exclude {
                        listen.delete_retired_file_if_replaced(*id);
                    }
                    listen.request_fill();
                    Ok(())
                })
            }));
            match ran {
                Ok(Ok(())) => {}
                Ok(Err(err)) => {
                    self.activity.note(
                        format!("sequence fillup failed: {err}"),
                        crate::activity::Level::Warning,
                    );
                }
                Err(_) => {
                    self.activity.note(
                        "sequence fillup failed: panic",
                        crate::activity::Level::Warning,
                    );
                }
            }
            notice::flush();
            let mut q = lock(&self.fillup);
            if !q.pending_rerun || self.stop.load(Ordering::SeqCst) {
                q.in_progress = false;
                q.pending_rerun = false;
                drop(q);
                self.release_nudge_for_fillup();
                return;
            }
        }
    }

    pub(crate) fn activity(&self) -> &Arc<crate::activity::ActivityLog> {
        &self.activity
    }

    fn artist_label_for(&self, mix: &Mix) -> String {
        let journal = lock(&self.journal);
        journal
            .state()
            .artists
            .get(&mix.artist_id)
            .map(|a| a.name.clone())
            .unwrap_or_else(|| "Unknown".into())
    }

    /// Move legacy `blobs/` into the readable music tree (startup / after Catalog ready).
    pub(crate) fn migrate_legacy_blobs(&self) {
        let journal = lock(&self.journal);
        let state = journal.state();
        let _ = self.cache.migrate_legacy_blobs(&state.mixes, &state.artists);
    }

    /// Relocate indexed audio to a new music root.
    pub(crate) fn set_music_dir(&self, path: &Path) -> std::result::Result<(), String> {
        self.cache
            .set_music_dir(path)
            .map_err(|e| e.to_string())
    }

    pub(crate) fn music_dir(&self) -> PathBuf {
        self.cache.music_dir_path()
    }

    /// Rebuild readable paths after Catalog artist/year/title changes.
    pub(crate) fn refresh_music_paths(&self) {
        let journal = lock(&self.journal);
        let state = journal.state();
        let _ = self.cache.refresh_paths(&state.mixes, &state.artists);
    }

    pub(crate) fn fill_in_progress(&self) -> bool {
        lock(&self.inner).in_progress
    }

    /// SKU / session flag: when false, never fetch from origin (Peers only).
    #[allow(dead_code)] // wired from `session` / `invoke` (parent agent).
    pub(crate) fn set_origin_fetch(&self, enabled: bool) {
        self.origin_fetch.store(enabled, Ordering::SeqCst);
    }

    /// Session Metered flag. Unmetered kicks fill; metered aborts non-essential origin downloads.
    pub(crate) fn set_metered(self: &Arc<Self>, metered: bool) {
        let (became_metered, became_unmetered) = {
            let mut inner = lock(&self.inner);
            let was = inner.metered;
            inner.metered = metered;
            (metered && !was, !metered && was)
        };
        notice::mark(&[Section::Cache]);
        notice::flush();
        if became_unmetered {
            let _ = self.request_fill();
        }
        if became_metered {
            self.cancel_nonessential_origin();
        }
    }

    pub(crate) fn is_metered(&self) -> bool {
        lock(&self.inner).metered
    }

    /// Abort in-flight origin downloads outside the current+next allowlist (back to pending).
    fn cancel_nonessential_origin(self: &Arc<Self>) {
        let (current_mix_id, active_override_intent, active_override_all, origin_jobs) = {
            let inner = lock(&self.inner);
            let jobs: Vec<(Uuid, Uuid)> = inner
                .origin_phase
                .iter()
                .filter_map(|mix_id| {
                    inner
                        .download_intent
                        .get(mix_id)
                        .map(|intent| (*intent, *mix_id))
                })
                .collect();
            (
                inner.current_mix_id,
                inner.active_override_intent_id,
                inner.active_override_all_intents,
                jobs,
            )
        };
        if origin_jobs.is_empty() {
            return;
        }
        let local_device_id = lock(&self.journal).state().local_device_id;
        let Some(local_device_id) = local_device_id else {
            return;
        };
        let mut to_cancel = BTreeSet::new();
        {
            let journal = lock(&self.journal);
            let state = journal.state();
            for (intent_id, mix_id) in origin_jobs {
                if origin_override(intent_id, active_override_intent, active_override_all) {
                    continue;
                }
                if origin_fetch_allowed(
                    true,
                    true,
                    intent_id,
                    mix_id,
                    active_override_intent,
                    active_override_all,
                    current_mix_id,
                    state,
                    local_device_id,
                ) {
                    continue;
                }
                to_cancel.insert(mix_id);
            }
        }
        if to_cancel.is_empty() {
            return;
        }
        lock(&self.inner).cancel_mixes.extend(to_cancel);
    }

    #[allow(dead_code)]
    pub(crate) fn set_current_mix(&self, mix_id: Option<Uuid>) {
        lock(&self.inner).current_mix_id = mix_id;
    }

    /// Ask reachable Peers to pull our Events (Python `_schedule_auto_sync` HTTP nudge).
    pub(crate) fn nudge_peers(self: &Arc<Self>) {
        self.sync.nudge_peers();
    }

    /// Ask reachable Peers to pause local playback (Python `_request_peers_yield`).
    pub(crate) fn request_peers_yield(self: &Arc<Self>) {
        self.sync.request_peers_yield();
    }

    /// Coalesce outbound nudges until drop (Python `_defer_auto_sync`; Played + fillup).
    pub(crate) fn defer_nudge(self: &Arc<Self>) -> crate::peer_sync::NudgeDeferGuard {
        self.sync.defer_nudge()
    }

    /// Session end: stop between Releases and give an in-flight pass a moment to land.
    pub(crate) fn shutdown(&self) {
        self.stop.store(true, Ordering::SeqCst);
        let deadline = Instant::now() + Duration::from_secs(2);
        while (self.fill_in_progress() || self.fillup_in_progress()) && Instant::now() < deadline {
            std::thread::sleep(Duration::from_millis(10));
        }
    }

    // --- request / single flight ---------------------------------------------------------------

    /// Start a fill pass on a background thread (single-flight). `true` if a new pass started,
    /// `false` if it coalesced onto the running one (which then runs once more when it ends).
    pub(crate) fn request_fill(self: &Arc<Self>) -> Result<bool> {
        self.request_fill_with(None, false)
    }

    /// Start a fill pass; coalesces overrides when a pass is already running.
    pub(crate) fn request_fill_with(
        self: &Arc<Self>,
        override_intent_id: Option<Uuid>,
        override_all_intents: bool,
    ) -> Result<bool> {
        let (started_override, started_all) = {
            let mut inner = lock(&self.inner);
            if inner.in_progress {
                Self::coalesce_fill_override(&mut inner, override_intent_id, override_all_intents);
                return Ok(false);
            }
            inner.in_progress = true;
            inner.pending = false;
            inner.pending_override_intent_id = None;
            inner.pending_override_all_intents = false;
            (override_intent_id, override_all_intents)
        };
        let this = self.clone();
        let spawned = std::thread::Builder::new()
            .name(FILL_THREAD.into())
            .spawn(move || this.run_background(started_override, started_all));
        if let Err(e) = spawned {
            lock(&self.inner).in_progress = false;
            return Err(CoreError::Io(e));
        }
        Ok(true)
    }

    fn coalesce_fill_override(inner: &mut Inner, override_intent_id: Option<Uuid>, override_all_intents: bool) {
        inner.pending = true;
        if override_all_intents {
            inner.pending_override_all_intents = true;
            inner.pending_override_intent_id = None;
        } else if override_intent_id.is_some() && !inner.pending_override_all_intents {
            inner.pending_override_intent_id = override_intent_id;
        }
    }

    fn run_background(self: Arc<Self>, mut override_intent_id: Option<Uuid>, mut override_all_intents: bool) {
        loop {
            // A panic must not leave `in_progress` stuck: nothing would ever fill again.
            if catch_unwind(AssertUnwindSafe(|| {
                self.pass(override_intent_id, override_all_intents);
            }))
            .is_err()
            {
                self.activity.note(
                    "fill caches failed: panic",
                    crate::activity::Level::Warning,
                );
            }
            {
                let mut inner = lock(&self.inner);
                inner.active_override_intent_id = None;
                inner.active_override_all_intents = false;
            }
            notice::flush();
            let mut inner = lock(&self.inner);
            if !inner.pending || self.stop.load(Ordering::SeqCst) {
                inner.in_progress = false;
                inner.pending = false;
                inner.pending_override_intent_id = None;
                inner.pending_override_all_intents = false;
                return;
            }
            override_intent_id = inner.pending_override_intent_id.take();
            override_all_intents = inner.pending_override_all_intents;
            inner.pending = false;
            inner.pending_override_intent_id = None;
            inner.pending_override_all_intents = false;
        }
    }

    // --- Soft -> Hard Reject ----------------------------------------------------------------------

    /// Python `commit_reject_file_deletes` for callers that do not hold the Journal (Sync, fill
    /// kick, fill pass): delete File + cover bytes of Releases whose Soft Reject window ended.
    /// The Journal lock is only held to read the due ids, never across the disk deletes.
    /// Marks the Cache section when bytes went; the caller's flush delivers it.
    pub(crate) fn commit_reject_file_deletes(&self) {
        let due = {
            let journal = lock(&self.journal);
            hard_rejected_ids(journal.state(), journal.now())
        };
        let mut removed = false;
        for id in due {
            if self.cache.remove(id) {
                removed = true;
                self.announce_presence(id, false);
            }
        }
        if removed {
            notice::mark(&[Section::Cache]);
        }
    }

    fn playback_prune_keep(&self, now: crate::event::Stamp) -> BTreeSet<Uuid> {
        let Some(weak_pb) = self.playback_for_prune.get() else {
            return BTreeSet::new();
        };
        let Some(playback) = weak_pb.upgrade() else {
            return BTreeSet::new();
        };
        let pb = lock(&playback);
        let mut keep = BTreeSet::new();
        if pb.playing {
            if let Some(id) = pb.current {
                keep.insert(id);
            }
        }
        if let Some((id, until)) = pb.previous_entry() {
            if now < until {
                keep.insert(id);
            }
        }
        keep
    }

    /// Python `_prune_unassigned_files` at fill pass end: drop local Files no Assignment wants.
    /// Journal is only held for the id list; Playback is locked separately (never both).
    fn prune_unassigned_files(&self) {
        let now = {
            let journal = lock(&self.journal);
            journal.now()
        };
        let keep = self.playback_prune_keep(now);
        let to_remove = {
            let journal = lock(&self.journal);
            let state = journal.state();
            let Some(local_device_id) = state.local_device_id else {
                return;
            };
            unassigned_local_ids_to_prune(state, &self.cache, local_device_id, now, &keep)
        };
        let mut removed = false;
        if !to_remove.is_empty() {
            let _defer = self.sync.defer_nudge();
            for id in to_remove {
                if self.cache.remove(id) {
                    removed = true;
                    self.announce_presence(id, false);
                }
            }
        }
        if removed {
            notice::mark(&[Section::Cache]);
        }
    }

    /// Append `release_cached` / `release_uncached` when Catalog presence for this Device differs.
    /// Nudges Peers after a change so waiters pull the announce. Safe only when the Journal
    /// lock is **not** already held by this thread (fill worker / Sync paths).
    pub(crate) fn announce_presence(&self, mix_id: Uuid, held: bool) {
        let changed = {
            let mut journal = lock(&self.journal);
            announce_presence_locked(&mut journal, mix_id, held)
        };
        if changed {
            self.sync.nudge_peers();
        }
    }

    /// After boot: announce every locally complete Release not yet marked held by us.
    /// Background thread: extract local env cookies and emit `origin_cookies_set` when new.
    pub(crate) fn maybe_publish_origin_cookies_on_start(self: &Arc<Self>) {
        let journal = self.journal.clone();
        let _ = std::thread::Builder::new()
            .name("tunebag-origin-cookies".into())
            .spawn(move || {
                let Ok((normalized, hash)) = origin_download::extract_netscape_from_env() else {
                    return;
                };
                // Prefer a green YT probe. If the extractor flakes (no formats) but the
                // dump still has youtube.com rows, emit anyway — Android needs the pool.
                match origin_download::probe_netscape_normalized(&normalized) {
                    Ok(()) => {}
                    Err(err) => {
                        if origin_download::youtube_auth_challenge(&err)
                            || !origin_download::netscape_has_youtube_host(&normalized)
                        {
                            return;
                        }
                    }
                }
                let _ = origin_download::maybe_emit_origin_cookies(&journal, &normalized, &hash);
            });
    }

    pub(crate) fn reconcile_cache_presence(self: &Arc<Self>) {
        let ids = {
            let journal = lock(&self.journal);
            let state = journal.state();
            let Some(local) = state.local_device_id else {
                return;
            };
            self.cache
                .local_ids(&state.mixes)
                .into_iter()
                .filter(|id| !announced_holder(state, *id, local))
                .collect::<Vec<_>>()
        };
        if ids.is_empty() {
            return;
        }
        let _defer = self.defer_nudge();
        for id in ids {
            self.announce_presence(id, true);
        }
    }

    /// Python peer-ingest / Sync maintenance: rebuild Intents that still lack a usable
    /// Assignment after a pull (empty Explore seed LWW, missing hours row). Used from the
    /// peer-nudge path where `Listen` is not held. Coalesces outbound nudges for the redraw.
    pub(crate) fn heal_assignments_after_ingest(self: &Arc<Self>) {
        let _defer = self.defer_nudge();
        let mut journal = lock(&self.journal);
        let intent_ids: Vec<Uuid> = {
            let state = journal.state();
            state
                .intents
                .iter()
                .filter(|(_, intent)| sequence::needs_rebuild(intent, state, true))
                .map(|(id, _)| *id)
                .collect()
        };
        for intent_id in intent_ids {
            let drafts = {
                let state = journal.state();
                match state.intents.get(&intent_id) {
                    Some(intent) if sequence::needs_rebuild(intent, state, true) => {
                        sequence::rebuild_drafts(state, intent)
                    }
                    _ => continue,
                }
            };
            for (event_type, payload) in drafts {
                if journal.append_local(event_type, payload).is_err() {
                    return;
                }
            }
        }
    }

    // --- the pass --------------------------------------------------------------------------------

    /// `(origin_fetch, current_mix_id, local_device_id)` for one pass.
    /// The Journal is read and released before the fill lock: verbs hold the Journal while
    /// calling `request_fill`, so fill lock -> Journal deadlocks.
    fn pass_inputs(&self) -> (bool, Option<Uuid>, Option<Uuid>) {
        let local_device_id = lock(&self.journal).state().local_device_id;
        let current_mix_id = lock(&self.inner).current_mix_id;
        (self.origin_fetch.load(Ordering::SeqCst), current_mix_id, local_device_id)
    }

    fn pass(self: &Arc<Self>, override_intent_id: Option<Uuid>, override_all_intents: bool) {
        // Every fill kick is a session tick: Hard Rejects lose their bytes even when nothing
        // else needs filling (the early return below).
        self.commit_reject_file_deletes();
        if self.cache.ensure_blobs_dir().is_err() {
            return;
        }
        self.cache.sweep_partials();
        let cover_targets = self.cover_targets();
        {
            let mut inner = lock(&self.inner);
            inner.active_override_intent_id = override_intent_id;
            inner.active_override_all_intents = override_all_intents;
        }
        let (origin_fetch, current_mix_id, local_device_id) = self.pass_inputs();
        let Some(local_device_id) = local_device_id else {
            lock(&self.inner).active_override_intent_id = None;
            lock(&self.inner).active_override_all_intents = false;
            return;
        };
        // Skip mTLS meet when nothing needs Peer I/O (packed bag + covers present).
        let needs_peer_probe =
            self.missing_assigned_releases(local_device_id) || !cover_targets.is_empty();
        let peers = if needs_peer_probe {
            Arc::new(self.live_peers())
        } else {
            Arc::new(Vec::new())
        };
        notice::mark(&[Section::Cache]);
        notice::flush();

        let slots = FillSlots::new();
        let mut attempted: BTreeSet<(Uuid, Uuid)> = BTreeSet::new();
        let mut in_flight: Vec<DownloadJob> = Vec::new();

        let reap = |jobs: &mut Vec<DownloadJob>, slots: &FillSlots, fill: &Arc<CacheFill>| {
            let mut i = 0;
            while i < jobs.len() {
                if !jobs[i].handle.is_finished() {
                    i += 1;
                    continue;
                }
                let job = jobs.remove(i);
                if job.held_peer {
                    slots.release_peer();
                }
                if let Some(platform) = job.held_platform {
                    slots.release_origin(&platform);
                }
                match job.handle.join() {
                    Ok((intent_id, mix_id, Ok(()))) => {
                        let has_file = lock(&fill.journal)
                            .state()
                            .mixes
                            .get(&mix_id)
                            .is_some_and(|mix| fill.cache.has(mix));
                        if has_file {
                            fill.clear_failure(mix_id);
                            fill.nudge_peers_waiting_on_us(intent_id, mix_id, peers.as_ref());
                        }
                    }
                    Ok((_, mix_id, Err(message)))
                        if !fill.stop.load(Ordering::SeqCst) && !is_fill_cancelled(&message) =>
                    {
                        fill.record_failure(mix_id, message);
                    }
                    _ => {}
                }
            }
        };

        loop {
            if self.stop.load(Ordering::SeqCst) {
                break;
            }
            reap(&mut in_flight, &slots, self);

            let in_flight_mixes: BTreeSet<Uuid> = in_flight.iter().map(|j| j.mix_id).collect();
            let metered = self.is_metered();
            // Journal only for Catalog snapshot + missing-Assignment gather — never across
            // peer HEAD (`fetch_actionable` / `peer_can_supply`). Same rule as `live_peers` / meet.
            let (raw_candidates, state_snap) = {
                let journal = lock(&self.journal);
                let state = journal.state();
                let mut raw: Vec<Candidate> = Vec::new();
                for intent in state.intents.values() {
                    let Some(assignment) = state.assignments.get(&(intent.id, local_device_id)) else {
                        continue;
                    };
                    let mut offset = 0.0;
                    for (index, mix_id) in assignment.mix_ids.iter().enumerate() {
                        let Some(mix) = state.mixes.get(mix_id) else {
                            continue;
                        };
                        let urgency = offset;
                        offset += mix.duration_seconds as f64;
                        if attempted.contains(&(intent.id, *mix_id))
                            || in_flight_mixes.contains(mix_id)
                            || self.cache.has(mix)
                        {
                            continue;
                        }
                        raw.push(Candidate {
                            urgency,
                            intent_key: intent.id.to_string(),
                            index,
                            intent_id: intent.id,
                            mix: mix.clone(),
                        });
                    }
                }
                (raw, state.clone())
            };
            let mut candidates: Vec<Candidate> = raw_candidates
                .into_iter()
                .filter(|c| {
                    fetch_actionable(
                        &state_snap,
                        local_device_id,
                        c.intent_id,
                        &c.mix,
                        peers.as_ref(),
                        origin_fetch,
                        metered,
                        current_mix_id,
                        override_intent_id,
                        override_all_intents,
                    )
                })
                .collect();
            candidates.sort_by(|a, b| {
                a.urgency
                    .total_cmp(&b.urgency)
                    .then_with(|| a.intent_key.cmp(&b.intent_key))
                    .then_with(|| a.index.cmp(&b.index))
            });

            let mut started = false;
            for candidate in candidates {
                if in_flight_mixes.contains(&candidate.mix.id) {
                    continue;
                }
                let mut held_peer = false;
                let mut held_platform = None;
                // Announcements need Journal; HEAD probes must not.
                let announced = {
                    let journal = lock(&self.journal);
                    let state = journal.state();
                    peers
                        .iter()
                        .any(|p| announced_holder(state, candidate.mix.id, p.device_id))
                };
                let can_peer = announced
                    || peers
                        .iter()
                        .any(|p| peer_holds_complete(&p.bytes, &candidate.mix));
                if can_peer {
                    if !slots.try_acquire_peer() {
                        continue;
                    }
                    held_peer = true;
                } else {
                    if !slots.try_acquire_origin(&candidate.mix.platform) {
                        continue;
                    }
                    held_platform = Some(candidate.mix.platform.clone());
                }

                let use_origin = {
                    let journal = lock(&self.journal);
                    origin_fetch_allowed(
                        origin_fetch,
                        self.is_metered(),
                        candidate.intent_id,
                        candidate.mix.id,
                        override_intent_id,
                        override_all_intents,
                        current_mix_id,
                        journal.state(),
                        local_device_id,
                    )
                };

                attempted.insert((candidate.intent_id, candidate.mix.id));
                let fill = Arc::clone(self);
                let peers_worker = peers.clone();
                let worker_candidate = candidate.clone();
                let intent_id = candidate.intent_id;
                let mix_id = candidate.mix.id;
                {
                    let mut inner = lock(&self.inner);
                    inner.download_intent.insert(mix_id, intent_id);
                }
                let handle = std::thread::Builder::new()
                    .name("tunebag-dl".into())
                    .spawn(move || {
                        let result = fill.ensure_complete_worker(&worker_candidate, &peers_worker, use_origin);
                        (intent_id, mix_id, result)
                    })
                    .unwrap_or_else(|e| {
                        if held_peer {
                            slots.release_peer();
                        }
                        if let Some(ref platform) = held_platform {
                            slots.release_origin(platform);
                        }
                        std::thread::spawn(move || {
                            (
                                intent_id,
                                mix_id,
                                Err(format!("download worker failed to start: {e}")),
                            )
                        })
                    });

                in_flight.push(DownloadJob {
                    handle,
                    mix_id: candidate.mix.id,
                    held_peer,
                    held_platform,
                });
                started = true;
            }

            if in_flight.is_empty() {
                break;
            }
            if !started {
                slots.wait_for_slot();
            }
        }

        while !in_flight.is_empty() {
            reap(&mut in_flight, &slots, self);
            if in_flight.iter().any(|j| !j.handle.is_finished()) {
                std::thread::sleep(Duration::from_millis(10));
            }
        }

        {
            let mut inner = lock(&self.inner);
            inner.active_override_intent_id = None;
            inner.active_override_all_intents = false;
        }

        if !self.stop.load(Ordering::SeqCst) {
            self.prune_unassigned_files();
        }

        if !cover_targets.is_empty() && !self.stop.load(Ordering::SeqCst) {
            self.hydrate_covers(&cover_targets, peers.as_ref());
        }
        notice::mark(&[Section::Cache, Section::Playlog]);
    }

    /// Assignment Releases that still lack a local File (needs peer or origin fill).
    fn missing_assigned_releases(&self, local_device_id: Uuid) -> bool {
        let journal = lock(&self.journal);
        let state = journal.state();
        for intent in state.intents.values() {
            let Some(assignment) = state.assignments.get(&(intent.id, local_device_id)) else {
                continue;
            };
            for mix_id in &assignment.mix_ids {
                let Some(mix) = state.mixes.get(mix_id) else {
                    continue;
                };
                if !self.cache.has(mix) {
                    return true;
                }
            }
        }
        false
    }

    /// Peers that passed meet on the last probe (for fast `peersSnapshot` chrome).
    pub(crate) fn cached_live_peer_ids(&self) -> BTreeSet<Uuid> {
        lock(&self.inner).live_peer_ids.clone()
    }

    /// Re-run mTLS meet against current locator hints (LAN rediscovery / Refresh LAN).
    pub(crate) fn refresh_live_peers(&self) {
        let _ = self.live_peers();
    }

    /// Paired Peers with a Locator that pass the mTLS meet right now.
    /// Journal is only held to snapshot targets/priorities — never across `meet`.
    fn live_peers(&self) -> Vec<LivePeer> {
        let mut candidates = Vec::new();
        if let Ok(targets) = self.sync.targets() {
            let journal = lock(&self.journal);
            let state = journal.state();
            for (id, name, target) in targets {
                let Ok(target) = target else { continue };
                let priority = state.devices.get(&id).map(|d| d.priority).unwrap_or(100);
                candidates.push((id, name, target, priority));
            }
        }
        let (cert, key) = self.sync.own_tls();
        let mut live = Vec::new();
        for (id, name, target, priority) in candidates {
            if self.sync.meet(&target).is_err() {
                continue;
            }
            let Ok(client) = PinnedClient::new(cert, key, &target.pinned_cert_pem) else {
                continue;
            };
            live.push(LivePeer {
                device_id: id,
                priority,
                bytes: PeerBytes::new(name, &target.url, client),
            });
        }
        lock(&self.inner).live_peer_ids = live.iter().map(|p| p.device_id).collect();
        live
    }

    fn still_assigned(&self, intent_id: Uuid, mix_id: Uuid) -> bool {
        let journal = lock(&self.journal);
        let state = journal.state();
        state
            .local_device_id
            .and_then(|local| state.assignments.get(&(intent_id, local)))
            .is_some_and(|a| a.mix_ids.contains(&mix_id))
    }

    /// Python `ReleaseCache.ensure_complete`: peer copy first, then optional origin.
    fn ensure_complete_worker(
        self: &Arc<Self>,
        candidate: &Candidate,
        peers: &[LivePeer],
        use_origin: bool,
    ) -> std::result::Result<(), String> {
        let mix = &candidate.mix;
        if self.cache.has(mix) {
            self.announce_presence(mix.id, true);
            return Ok(());
        }
        let peer_order = {
            let journal = lock(&self.journal);
            order_peers_for_copy(journal.state(), mix.id, peers)
        };
        let mut last_error: Option<String> = None;
        for idx in peer_order {
            let peer = &peers[idx];
            let p = &peer.bytes;
            let held = match p.probe(mix.id) {
                Ok(Some(held)) => held,
                Ok(None) => continue,
                Err(e) => {
                    last_error = Some(format!("Peer {}: {e}", p.name));
                    continue;
                }
            };
            let fits = match held {
                Held::Mix => !is_album(mix),
                Held::Album(n) => is_album(mix) && n == mix.tracks.len(),
            };
            if !fits {
                continue;
            }
            self.begin_download(mix);
            let copied = if is_album(mix) {
                self.copy_album(candidate, p)
            } else {
                self.copy_mix(candidate, p)
            };
            self.end_download(mix.id);
            match copied {
                Ok(true) => {
                    self.announce_presence(mix.id, true);
                    return Ok(());
                }
                Ok(false) => return Ok(()),
                Err(e) => last_error = Some(format!("Peer {}: {e}", p.name)),
            }
        }
        if use_origin && !self.stop.load(Ordering::SeqCst) {
            self.begin_download(mix);
            // Peer attempts clear download_intent via end_download; re-bind for metered cancel.
            {
                let mut inner = lock(&self.inner);
                inner.download_intent.insert(mix.id, candidate.intent_id);
                inner.origin_phase.insert(mix.id);
            }
            let origin_result = if is_album(mix) {
                self.fetch_origin_album(candidate)
            } else {
                self.fetch_origin_mix(candidate)
            };
            self.end_download(mix.id);
            return match origin_result {
                Ok(()) => {
                    if self.cache.has(mix) {
                        self.announce_presence(mix.id, true);
                    }
                    Ok(())
                }
                Err(e) => {
                    let msg = e.to_string();
                    if is_fill_cancelled(&msg) {
                        Err(origin_download::CANCELLED.into())
                    } else {
                        Err(clean_cache_error(&msg))
                    }
                }
            };
        }
        if let Some(error) = last_error.filter(|_| !self.stop.load(Ordering::SeqCst)) {
            return Err(error);
        }
        Ok(())
    }

    fn fetch_origin_mix(self: &Arc<Self>, candidate: &Candidate) -> std::io::Result<()> {
        let mix = &candidate.mix;
        let mix_id = mix.id;
        let mut progress_cb = |received: u64, total: Option<u64>| -> bool {
            self.progress(mix_id, received, total)
        };
        let mut progress: Option<&mut dyn FnMut(u64, Option<u64>) -> bool> = Some(&mut progress_cb);
        let pool = origin_cookie_pool_for_fetch(&self.journal);
        let outcome = origin_download::fetch_audio_bytes(&mix.url, &mut progress, &pool)
            .map_err(|e| std::io::Error::other(e))?;
        if !self.still_assigned(candidate.intent_id, mix_id) {
            return Ok(());
        }
        if let Some(netscape) = outcome.cookies_netscape.as_deref() {
            emit_origin_cookies_if_new(&self.journal, netscape);
        }
        let staged = self.cache.staging_path(mix_id);
        fs::write(&staged, &outcome.bytes)?;
        // SoundCloud HLS AAC lands as multi-sidx fMP4; remux when ffmpeg is
        // available so ExoPlayer / peers get a seekable progressive file.
        if let Err(exc) = crate::media_remux::remux_progressive_if_needed(&staged) {
            eprintln!("origin remux skipped for {mix_id}: {exc}");
        }
        let artist = self.artist_label_for(mix);
        self.cache.commit_mix(mix, &artist, &staged).inspect_err(|_| {
            let _ = fs::remove_file(&staged);
        })
    }

    fn fetch_origin_album(self: &Arc<Self>, candidate: &Candidate) -> std::io::Result<()> {
        let mix = &candidate.mix;
        self.cache.clear_incomplete_album(mix);
        let staged = self.cache.staging_path(mix.id);
        fs::create_dir_all(&staged)?;
        let artist = self.artist_label_for(mix);
        let result = (|| {
            let mut base = 0u64;
            for (index, track) in mix.tracks.iter().enumerate() {
                let dest = staged.join(album_track_filename(index, track));
                let mix_id = mix.id;
                let mut progress_cb = |received: u64, total: Option<u64>| -> bool {
                    self.progress(mix_id, base + received, total)
                };
                let mut progress: Option<&mut dyn FnMut(u64, Option<u64>) -> bool> =
                    Some(&mut progress_cb);
                let pool = origin_cookie_pool_for_fetch(&self.journal);
                let outcome =
                    origin_download::fetch_audio_bytes(&track.url, &mut progress, &pool)
                        .map_err(|e| std::io::Error::other(e))?;
                if let Some(netscape) = outcome.cookies_netscape.as_deref() {
                    emit_origin_cookies_if_new(&self.journal, netscape);
                }
                fs::write(&dest, &outcome.bytes)?;
                if let Err(exc) = crate::media_remux::remux_progressive_if_needed(&dest) {
                    eprintln!("origin remux skipped for album track {}: {exc}", dest.display());
                }
                base += fs::metadata(&dest)?.len();
            }
            if !self.still_assigned(candidate.intent_id, mix.id) {
                return Ok(());
            }
            self.cache.commit_album(mix, &artist, &staged)?;
            Ok(())
        })();
        if !matches!(result, Ok(())) {
            let _ = fs::remove_dir_all(&staged);
            self.cache.clear_incomplete_album(mix);
        }
        result
    }

    fn nudge_peers_waiting_on_us(&self, intent_id: Uuid, mix_id: Uuid, live: &[LivePeer]) {
        let journal = lock(&self.journal);
        let state = journal.state();
        let Some(local) = state.local_device_id else {
            return;
        };
        let preferred_id = preferred_origin_device_id(state, local, intent_id, mix_id, live);
        if preferred_id != Some(local) {
            return;
        }
        for peer in live {
            if catalog_assignment_includes(state, intent_id, mix_id, peer.device_id) {
                peer.bytes.request_fill();
            }
        }
    }

    /// `Ok(false)`: copied but dropped because the Release is no longer assigned.
    fn copy_mix(&self, candidate: &Candidate, peer: &PeerBytes) -> std::io::Result<bool> {
        let mix = &candidate.mix;
        let staged = self.cache.staging_path(mix.id);
        let mut progress = |received: u64, total: Option<u64>| self.progress(mix.id, received, total);
        if let Err(e) = peer.fetch_mix(mix.id, &staged, &mut progress) {
            let _ = fs::remove_file(&staged);
            return Err(e);
        }
        if !self.still_assigned(candidate.intent_id, mix.id) {
            let _ = fs::remove_file(&staged);
            return Ok(false);
        }
        if let Err(exc) = crate::media_remux::remux_progressive_if_needed(&staged) {
            eprintln!("peer remux skipped for {}: {exc}", mix.id);
        }
        let artist = self.artist_label_for(mix);
        self.cache.commit_mix(mix, &artist, &staged).inspect_err(|_| {
            let _ = fs::remove_file(&staged);
        })?;
        Ok(true)
    }

    /// All-or-nothing: tracks land in a staging directory renamed in once every track is whole.
    fn copy_album(&self, candidate: &Candidate, peer: &PeerBytes) -> std::io::Result<bool> {
        let mix = &candidate.mix;
        self.cache.clear_incomplete_album(mix);
        let staged = self.cache.staging_path(mix.id);
        fs::create_dir_all(&staged)?;
        let artist = self.artist_label_for(mix);
        let result = (|| {
            let mut base = 0u64;
            for (index, track) in mix.tracks.iter().enumerate() {
                let dest = staged.join(album_track_filename(index, track));
                let mut progress =
                    |received: u64, _total: Option<u64>| self.progress(mix.id, base + received, mix.size_bytes.map(|b| b as u64));
                peer.fetch_album_track(mix.id, index, &dest, &mut progress)?;
                if let Err(exc) = crate::media_remux::remux_progressive_if_needed(&dest) {
                    eprintln!("peer remux skipped for album track {}: {exc}", dest.display());
                }
                base += fs::metadata(&dest)?.len();
            }
            if !self.still_assigned(candidate.intent_id, mix.id) {
                return Ok(false);
            }
            self.cache.commit_album(mix, &artist, &staged)?;
            Ok(true)
        })();
        if !matches!(result, Ok(true)) {
            let _ = fs::remove_dir_all(&staged);
        }
        result
    }

    fn hydrate_covers(&self, targets: &[Uuid], peers: &[LivePeer]) {
        let mut cached = 0;
        for mix_id in targets {
            if self.stop.load(Ordering::SeqCst) {
                break;
            }
            if self.ensure_cover_with_peers(*mix_id, None, peers) {
                cached += 1;
            }
        }
        if cached > 0 {
            notice::mark(&[Section::Intents, Section::Player, Section::Playlog]);
        }
    }

    /// Python `DeviceAgent.ensure_cover`: local → peer pull → origin URL fallbacks.
    /// Soft-fails on network errors. `url_override` is the listing URL from artist ingest.
    pub(crate) fn ensure_cover(&self, mix_id: Uuid, url_override: Option<&str>) -> bool {
        if self.cache.has_cover(mix_id) {
            return true;
        }
        let peers = self.live_peers();
        self.ensure_cover_with_peers(mix_id, url_override, &peers)
    }

    /// Artist add/refresh: one peer meet, then ensure each cover job.
    pub(crate) fn ensure_covers(&self, jobs: &[(Uuid, String)]) {
        if jobs.is_empty() {
            return;
        }
        let peers = self.live_peers();
        for (mix_id, cover_url) in jobs {
            let _ = self.ensure_cover_with_peers(*mix_id, Some(cover_url.as_str()), &peers);
        }
    }

    /// Fetch/store artist images under `covers/<artist_id>`. `force` replaces bytes when the URL changed.
    pub(crate) fn ensure_artist_covers(&self, jobs: &[(Uuid, String, bool)]) {
        if jobs.is_empty() {
            return;
        }
        let peers = self.live_peers();
        for (artist_id, image_url, force) in jobs {
            if *force {
                self.cache.remove_cover(*artist_id);
            }
            let _ = self.ensure_artist_cover_with_peers(
                *artist_id,
                Some(image_url.as_str()),
                &peers,
            );
        }
    }

    fn ensure_artist_cover_with_peers(
        &self,
        artist_id: Uuid,
        image_url: Option<&str>,
        peers: &[LivePeer],
    ) -> bool {
        if self.cache.has_cover(artist_id) {
            return true;
        }
        for peer in peers {
            let Ok(Some(data)) = peer.bytes.cover_bytes(artist_id) else {
                continue;
            };
            if self.cache.put_cover(artist_id, &data).is_ok() {
                notice::mark(&[Section::Mixes, Section::Intents, Section::Player]);
                return true;
            }
        }
        // YouTube OLAK `s_p` playlist thumbs often 404; reuse an already-cached
        // Release cover for this artist when present (no network).
        if self.copy_local_mix_cover_to_artist(artist_id) {
            return true;
        }
        let (page_url, extras) = self.artist_cover_fetch_hints(artist_id);
        let Some(data) = fetch_with_fallbacks(
            image_url.filter(|u| !u.is_empty()),
            page_url.as_deref(),
            &extras,
            &default_cover_fetcher,
        ) else {
            return false;
        };
        if self.cache.put_cover(artist_id, &data).is_ok() {
            notice::mark(&[Section::Mixes, Section::Intents, Section::Player]);
            true
        } else {
            false
        }
    }

    /// Newest dated Release that already has local cover bytes.
    fn best_local_mix_cover_id(&self, artist_id: Uuid) -> Option<Uuid> {
        let journal = lock(&self.journal);
        let mut best: Option<&Mix> = None;
        for mix in journal
            .state()
            .mixes
            .values()
            .filter(|m| m.artist_id == artist_id)
        {
            if !self.cache.has_cover(mix.id) {
                continue;
            }
            let beats = match best {
                None => true,
                Some(b) => match (mix.release_year, b.release_year) {
                    (Some(ya), Some(yb)) if ya != yb => ya > yb,
                    (Some(_), None) => true,
                    (None, Some(_)) => false,
                    _ => mix.id < b.id,
                },
            };
            if beats {
                best = Some(mix);
            }
        }
        best.map(|m| m.id)
    }

    fn copy_local_mix_cover_to_artist(&self, artist_id: Uuid) -> bool {
        let Some(mix_id) = self.best_local_mix_cover_id(artist_id) else {
            return false;
        };
        let path = self.cache.cover_path(mix_id);
        let Ok(data) = std::fs::read(&path) else {
            return false;
        };
        if data.is_empty() {
            return false;
        }
        if self.cache.put_cover(artist_id, &data).is_ok() {
            notice::mark(&[Section::Mixes, Section::Intents, Section::Player]);
            true
        } else {
            false
        }
    }

    /// Hearthis page scrape + YouTube `vi/{id}` extras from the artist's Releases.
    fn artist_cover_fetch_hints(&self, artist_id: Uuid) -> (Option<String>, Vec<String>) {
        let journal = lock(&self.journal);
        let mut page_url = None;
        let mut extras = Vec::new();
        for mix in journal
            .state()
            .mixes
            .values()
            .filter(|m| m.artist_id == artist_id)
        {
            if page_url.is_none() && !mix.url.is_empty() {
                page_url = Some(mix.url.clone());
            }
            if extras.is_empty() {
                let track_ids: Vec<String> =
                    mix.tracks.iter().map(|t| t.platform_id.clone()).collect();
                extras = youtube_vi_extras_for_mix(&mix.platform, &mix.platform_id, &track_ids);
            }
            if page_url.is_some() && !extras.is_empty() {
                break;
            }
        }
        (page_url, extras)
    }

    pub(crate) fn ensure_artist_cover(&self, artist_id: Uuid, url_override: Option<&str>) -> bool {
        if self.cache.has_cover(artist_id) {
            return true;
        }
        let url = {
            let journal = lock(&self.journal);
            url_override
                .map(str::to_string)
                .or_else(|| {
                    journal
                        .state()
                        .artists
                        .get(&artist_id)
                        .and_then(|a| a.image_url.clone())
                })
                .filter(|u| !u.is_empty())
        };
        // Local mix copy works even when Catalog has no image_url.
        if url.is_none() && self.copy_local_mix_cover_to_artist(artist_id) {
            return true;
        }
        let peers = self.live_peers();
        self.ensure_artist_cover_with_peers(artist_id, url.as_deref(), &peers)
    }

    fn ensure_cover_with_peers(
        &self,
        mix_id: Uuid,
        url_override: Option<&str>,
        peers: &[LivePeer],
    ) -> bool {
        if self.cache.has_cover(mix_id) {
            return true;
        }
        for peer in peers {
            let Ok(Some(data)) = peer.bytes.cover_bytes(mix_id) else {
                continue;
            };
            if self.cache.put_cover(mix_id, &data).is_ok() {
                notice::mark(&[Section::Intents, Section::Player]);
                return true;
            }
        }

        let (cover_url, page_url, extras) = {
            let journal = lock(&self.journal);
            let Some(mix) = journal.state().mixes.get(&mix_id) else {
                return false;
            };
            let cover_url = url_override
                .map(str::to_string)
                .or_else(|| mix.cover_url.clone())
                .filter(|u| !u.is_empty());
            let page_url = mix.url.clone();
            let track_ids: Vec<String> = mix.tracks.iter().map(|t| t.platform_id.clone()).collect();
            let extras = youtube_vi_extras_for_mix(&mix.platform, &mix.platform_id, &track_ids);
            (cover_url, page_url, extras)
        };

        if cover_url.is_none() && extras.is_empty() {
            return false;
        }
        let Some(data) = fetch_with_fallbacks(
            cover_url.as_deref(),
            Some(page_url.as_str()),
            &extras,
            &default_cover_fetcher,
        ) else {
            return false;
        };
        if self.cache.put_cover(mix_id, &data).is_ok() {
            notice::mark(&[Section::Intents, Section::Player]);
            true
        } else {
            false
        }
    }

    /// Assignment Releases plus the first few Sequence entries per Intent that lack a local cover.
    fn cover_targets(&self) -> Vec<Uuid> {
        let journal = lock(&self.journal);
        let state = journal.state();
        let Some(local) = state.local_device_id else {
            return Vec::new();
        };
        let mut seen = BTreeSet::new();
        let mut out = Vec::new();
        let mut add = |id: Uuid| {
            if state.mixes.contains_key(&id) && !self.cache.has_cover(id) && seen.insert(id) {
                out.push(id);
            }
        };
        for intent in state.intents.values() {
            if let Some(assignment) = state.assignments.get(&(intent.id, local)) {
                assignment.mix_ids.iter().for_each(|id| add(*id));
            }
            if let Some(sequence) = state.sequences.get(&intent.id) {
                sequence.entries.iter().take(COVER_SEQUENCE_PREFIX).for_each(|e| add(e.mix_id));
            }
        }
        out
    }

    // --- session-local loading / failed chrome ---------------------------------------------------

    fn begin_download(&self, mix: &Mix) {
        {
            let mut inner = lock(&self.inner);
            inner.downloads.insert(mix.id, Download { downloaded: 0, total: None });
            inner.failures.remove(&mix.id);
            inner.cancel_mixes.remove(&mix.id);
        }
        notice::mark(&[Section::Cache, Section::Playlog]);
        notice::flush();
    }

    fn end_download(&self, mix_id: Uuid) {
        {
            let mut inner = lock(&self.inner);
            inner.downloads.remove(&mix_id);
            inner.origin_phase.remove(&mix_id);
            inner.download_intent.remove(&mix_id);
            inner.cancel_mixes.remove(&mix_id);
        }
        notice::mark(&[Section::Cache, Section::Playlog]);
        notice::flush();
    }

    /// Per-chunk progress; `false` stops the transfer (session ending or metered cancel).
    fn progress(&self, mix_id: Uuid, downloaded: u64, total: Option<u64>) -> bool {
        let (due, cancelled) = {
            let mut inner = lock(&self.inner);
            if let Some(d) = inner.downloads.get_mut(&mix_id) {
                d.downloaded = downloaded;
                d.total = total;
            }
            let cancelled = inner.cancel_mixes.contains(&mix_id);
            let due = inner
                .last_progress_notice
                .is_none_or(|at| at.elapsed() >= PROGRESS_NOTICE_EVERY);
            if due {
                inner.last_progress_notice = Some(Instant::now());
            }
            (due, cancelled)
        };
        if due {
            notice::mark(&[Section::Cache]);
            notice::flush();
        }
        !self.stop.load(Ordering::SeqCst) && !cancelled
    }

    fn record_failure(&self, mix_id: Uuid, message: String) {
        self.activity.note(
            format!("fill caches failed: {message}"),
            crate::activity::Level::Warning,
        );
        lock(&self.inner).failures.insert(mix_id, message);
        notice::mark(&[Section::Cache, Section::Playlog]);
    }

    fn clear_failure(&self, mix_id: Uuid) {
        if lock(&self.inner).failures.remove(&mix_id).is_some() {
            notice::mark(&[Section::Cache, Section::Playlog]);
        }
    }

    // --- snapshots --------------------------------------------------------------------------------

    fn local_ids(&self, state: &CatalogState) -> Vec<Uuid> {
        self.cache.local_ids(&state.mixes)
    }

    fn mix_entry(&self, state: &CatalogState, mix: &Mix, status: &str) -> serde_json::Map<String, Value> {
        let artist = state.artists.get(&mix.artist_id);
        let mut entry = serde_json::Map::new();
        entry.insert("id".into(), json!(mix.id.to_string()));
        entry.insert("artist".into(), json!(artist.map_or("Unknown", |a| a.name.as_str())));
        entry.insert("artist_url".into(), json!(artist.map(|a| a.url.clone())));
        entry.insert("title".into(), json!(mix.title));
        entry.insert("url".into(), json!(mix.url));
        entry.insert("duration_seconds".into(), json!(mix.duration_seconds));
        entry.insert("release_year".into(), json!(mix.release_year));
        entry.insert("status".into(), json!(status));
        entry.insert("platform".into(), json!(mix.platform));
        entry.insert("has_cover".into(), json!(self.cache.has_cover(mix.id)));
        entry.insert("rejected".into(), json!(mix.rejected));
        entry.insert(
            "rejected_at".into(),
            json!(mix.rejected_at.map(|at| at.isoformat())),
        );
        entry
    }

    /// `mixesSnapshot`: Soft→Hard deletes then full Catalog mix rows (Python `mixes_snapshot`).
    pub(crate) fn mixes_snapshot(&self) -> Value {
        self.commit_reject_file_deletes();
        let journal = lock(&self.journal);
        catalog_browse::mixes_snapshot(journal.state(), &self.cache)
    }

    /// `artistsSnapshot`: artist chrome for Catalog (Python `artists_snapshot`).
    pub(crate) fn artists_snapshot(&self) -> Value {
        let journal = lock(&self.journal);
        catalog_browse::artists_snapshot(journal.state(), &self.cache)
    }

    /// Python `DeviceAgent.cache_groups` shaped as `DeviceCoreApi.cache_snapshot` groups.
    fn groups(&self, state: &CatalogState, downloads: &BTreeMap<Uuid, Download>, failures: &BTreeMap<Uuid, String>) -> Vec<Value> {
        let local_ids: BTreeSet<Uuid> = self.local_ids(state).into_iter().collect();
        let mut assigned: BTreeSet<Uuid> = BTreeSet::new();
        let mut groups: Vec<(f64, String, Value)> = Vec::new();

        let bucket = || json!({ "count": 0, "duration_seconds": 0, "size_bytes": 0 });
        let new_overview = || {
            json!({ "cached": bucket(), "loading": bucket(), "pending": bucket(), "failed": bucket() })
        };

        let Some(local) = state.local_device_id else {
            return Vec::new();
        };
        for intent in state.intents.values() {
            let Some(assignment) = state.assignments.get(&(intent.id, local)) else {
                continue;
            };
            let in_assignment: BTreeSet<Uuid> = assignment.mix_ids.iter().copied().collect();
            let mut ordered: Vec<Uuid> = state
                .sequences
                .get(&intent.id)
                .map(|s| s.entries.iter().map(|e| e.mix_id).filter(|id| in_assignment.contains(id)).collect())
                .unwrap_or_default();
            let seen: BTreeSet<Uuid> = ordered.iter().copied().collect();
            ordered.extend(assignment.mix_ids.iter().copied().filter(|id| !seen.contains(id)));

            let mut mixes = Vec::new();
            let mut overview = new_overview();
            for mix_id in ordered {
                assigned.insert(mix_id);
                let Some(mix) = state.mixes.get(&mix_id) else {
                    continue;
                };
                let status = if local_ids.contains(&mix_id) {
                    "cached"
                } else if downloads.contains_key(&mix_id) {
                    "loading"
                } else if failures.contains_key(&mix_id) {
                    "failed"
                } else {
                    "pending"
                };
                let mut entry = self.mix_entry(state, mix, status);
                let mut size = 0u64;
                match status {
                    "cached" => {
                        if let Some(bytes) = self.cache.size(mix) {
                            size = bytes;
                            entry.insert("size_bytes".into(), json!(bytes));
                        }
                    }
                    "loading" => {
                        let d = downloads[&mix_id];
                        entry.insert("downloaded_bytes".into(), json!(d.downloaded));
                        entry.insert("total_bytes".into(), json!(d.total));
                    }
                    _ => {
                        if let Some(error) = failures.get(&mix_id) {
                            entry.insert("cache_error".into(), json!(error));
                        }
                    }
                }
                let b = &mut overview[status];
                b["count"] = json!(b["count"].as_u64().unwrap_or(0) + 1);
                b["duration_seconds"] = json!(b["duration_seconds"].as_i64().unwrap_or(0) + mix.duration_seconds);
                b["size_bytes"] = json!(b["size_bytes"].as_u64().unwrap_or(0) + size);
                mixes.push(Value::Object(entry));
            }
            let urgency = if assignment.mix_ids.is_empty() {
                f64::INFINITY
            } else {
                0.0 // min over the Assignment is its first known mix: no listen progress yet
            };
            groups.push((
                urgency,
                intent.id.to_string(),
                json!({
                    "id": intent.id.to_string(),
                    "name": intent.name,
                    "budget_seconds": assignment.budget_seconds,
                    "mixes": mixes,
                    "overview": overview,
                }),
            ));
        }
        groups.sort_by(|a, b| a.0.total_cmp(&b.0).then_with(|| a.1.cmp(&b.1)));
        let mut out: Vec<Value> = groups.into_iter().map(|g| g.2).collect();

        // Local Files with no remaining Assignment: a synthetic "Other" group, last.
        let mut other = Vec::new();
        let mut overview = new_overview();
        for mix_id in local_ids.difference(&assigned) {
            let Some(mix) = state.mixes.get(mix_id) else {
                continue;
            };
            let mut entry = self.mix_entry(state, mix, "cached");
            let size = self.cache.size(mix);
            if let Some(bytes) = size {
                entry.insert("size_bytes".into(), json!(bytes));
            }
            let b = &mut overview["cached"];
            b["count"] = json!(b["count"].as_u64().unwrap_or(0) + 1);
            b["duration_seconds"] = json!(b["duration_seconds"].as_i64().unwrap_or(0) + mix.duration_seconds);
            b["size_bytes"] = json!(b["size_bytes"].as_u64().unwrap_or(0) + size.unwrap_or(0));
            other.push(Value::Object(entry));
        }
        if !other.is_empty() {
            out.push(json!({ "id": null, "name": "Other", "mixes": other, "overview": overview }));
        }
        out
    }

    fn session_chrome(&self) -> (bool, BTreeMap<Uuid, Download>, BTreeMap<Uuid, String>, usize) {
        let inner = lock(&self.inner);
        (
            inner.in_progress,
            inner.downloads.clone(),
            inner.failures.clone(),
            inner.live_peer_ids.len(),
        )
    }

    /// `cacheSnapshot` (Python `DeviceCoreApi.cache_snapshot`).
    pub(crate) fn snapshot(&self) -> Value {
        let (in_progress, downloads, failures, _) = self.session_chrome();
        let journal = lock(&self.journal);
        let state = journal.state();
        let groups = self.groups(state, &downloads, &failures);
        let (mut count, mut duration, mut size) = (0u64, 0i64, 0u64);
        for id in self.local_ids(state) {
            if let Some(mix) = state.mixes.get(&id) {
                count += 1;
                duration += mix.duration_seconds;
                size += self.cache.size(mix).unwrap_or(0);
            }
        }
        let mut snap = json!({
            "groups": groups,
            "cache_summary": { "count": count, "duration_seconds": duration, "size_bytes": size },
            "downloading_mix_id": downloads.keys().next().map(Uuid::to_string),
            "downloads": downloads.iter().map(|(id, d)| json!({
                "mix_id": id.to_string(),
                "downloaded_bytes": d.downloaded,
                "total_bytes": d.total,
            })).collect::<Vec<_>>(),
            "fill_in_progress": in_progress,
        });
        if let Some(free) = self.cache.data_free_bytes() {
            snap["data_free_bytes"] = json!(free);
        }
        snap
    }

    /// `cacheSupplyHeadline` (Python `DeviceCoreApi.cache_supply_headline`).
    /// Empty / ready return before any meet (Python order) so a stalled Peer cannot block chrome.
    pub(crate) fn headline(&self, origin_fetch: bool) -> Value {
        let (in_progress, downloads, failures, _) = self.session_chrome();
        if in_progress {
            return json!({ "kind": "filling", "message": "Filling cache for assigned mixes\u{2026}" });
        }
        let (pending, intents_empty, first_peer_name) = {
            let journal = lock(&self.journal);
            let state = journal.state();
            let pending = self
                .groups(state, &downloads, &failures)
                .iter()
                .flat_map(|g| g["mixes"].as_array().cloned().unwrap_or_default())
                .filter(|m| m["status"] == "pending")
                .count();
            let first_peer_name = state
                .devices
                .values()
                .filter(|d| Some(d.id) != state.local_device_id)
                .map(|d| d.name.clone())
                .next();
            (pending, state.intents.is_empty(), first_peer_name)
        };
        if intents_empty {
            return json!({
                "kind": "empty",
                "message": "Create an Intent and assign listening hours, or tap Fill.",
            });
        }
        if pending == 0 {
            return json!({ "kind": "ready", "message": "Assigned mixes are cached on this Device." });
        }
        // Only probe when chrome needs live vs waiting-for-peer vs origin messaging.
        let live_peers = self.live_peers().len();
        if live_peers > 0 {
            return json!({
                "kind": if origin_fetch { "origin" } else { "peer_fill" },
                "message": if origin_fetch { "Packing from Peers or origin\u{2026}" } else { "Packing from Peers\u{2026}" },
            });
        }
        if let Some(name) = first_peer_name {
            return json!({
                "kind": "waiting_for_peer",
                "message": format!("Waiting for Peer ({name}) \u{2014} connect to fill shared mixes."),
            });
        }
        if origin_fetch {
            return json!({
                "kind": "origin",
                "message": "Can pack from origin when assigned \u{2014} or pair to share a bag.",
            });
        }
        json!({
            "kind": "origin_unavailable",
            "message": "Origin unavailable \u{2014} pair with a full Peer to fill.",
        })
    }

    // --- playable local path -----------------------------------------------------------------------

    /// `playablePath` (Python `DeviceAgent.playable_local_path` + `DeviceCoreApi.playable_path`):
    /// the Cache path the Shell decodes, plus the offset inside that file and the Album-timeline
    /// base of the file. Not ready is a soft miss with the Python reason; it never kicks a fill.
    /// `play` carries the listen state that widens "playable": the live current Release and the
    /// retained Playlog previous (both stay playable after they leave the Assignment).
    pub(crate) fn playable_path(&self, intent_id: Uuid, mix_id: Uuid, timeline_seconds: Option<f64>, play: PlayView) -> Value {
        match self.locate(intent_id, mix_id, timeline_seconds, play) {
            Ok((path, start, base)) => json!({
                "ready": true,
                "path": path.to_string_lossy(),
                "startSeconds": start,
                "timelineBaseSeconds": base,
            }),
            Err(reason) => json!({ "ready": false, "reason": reason }),
        }
    }

    fn locate(
        &self,
        intent_id: Uuid,
        mix_id: Uuid,
        timeline_seconds: Option<f64>,
        play: PlayView,
    ) -> std::result::Result<(PathBuf, f64, f64), String> {
        let journal = lock(&self.journal);
        let state = journal.state();
        if !state.intents.contains_key(&intent_id) {
            // Python raises `KeyError`, whose `str` is the repr (quoted).
            return Err(format!("'unknown intent {intent_id}'"));
        }
        let assignment = state
            .local_device_id
            .and_then(|local| state.assignments.get(&(intent_id, local)))
            .filter(|a| !a.mix_ids.is_empty());
        let mix = state.mixes.get(&mix_id);
        let local_file = mix.is_some_and(|m| self.cache.has(m));
        let retained_ok = local_file && play.retained_previous == Some(mix_id);
        let live_current = local_file && play.current == Some(mix_id);
        // Mesh Current (Catalog) can sit outside this Device's hours; Assignment is Cache/budget
        // only (ADR-0017). Cold Player ▶ sees Current before local transport is armed.
        let mesh_current = local_file && state.current_release_id == Some(mix_id);
        // Play intent on a zero-hour Intent (ADR-0017): the Release it chose is the live current,
        // so the Shell can decode it without an Assignment on this Device.
        if assignment.is_none() && !live_current && !mesh_current {
            return Err("intent has no assignment on this device".into());
        }
        // Releases with local Files stay playable outside the Assignment when they are the
        // retained previous, the live / mesh Current, or already Played (Playlog past).
        let explicit_local_ok =
            local_file && mix.is_some_and(|m| retained_ok || live_current || mesh_current || m.played);
        let in_assignment = assignment.is_some_and(|a| a.mix_ids.contains(&mix_id));
        if !in_assignment && !retained_ok && !explicit_local_ok {
            return Err("mix is not in this device's assignment".into());
        }
        let Some(mix) = mix.filter(|_| local_file) else {
            return Err("mix has no local file".into());
        };
        let timeline = timeline_seconds.unwrap_or_else(|| {
            crate::projection::resume_position_seconds(state, mix_id, journal.now())
        });
        if is_album(mix) {
            let (index, offset) = album_timeline_location(mix, timeline);
            let path = self.cache.album_track_path(mix, index);
            if !path.is_file() {
                return Err(format!("album track missing: {}", path.display()));
            }
            Ok((path, offset, timeline - offset))
        } else {
            Ok((self.cache.blob_path(mix.id), timeline, 0.0))
        }
    }

    /// The Release Cache (File presence / sizes / removal) for listen-side reads.
    pub(crate) fn release_cache(&self) -> &ReleaseCache {
        &self.cache
    }

    /// Shared bag Journal (artist ingest worker locks briefly for Catalog writes).
    pub(crate) fn journal(&self) -> &Arc<Mutex<Journal>> {
        &self.journal
    }

    /// Live download progress `{mix_id: (downloaded, total)}` and the last fill error per
    /// Release, for Playlog rows (Python `downloads_snapshot` / `cache_failure`).
    pub(crate) fn row_chrome(&self) -> (BTreeMap<Uuid, (u64, Option<u64>)>, BTreeMap<Uuid, String>) {
        let inner = lock(&self.inner);
        (
            inner.downloads.iter().map(|(id, d)| (*id, (d.downloaded, d.total))).collect(),
            inner.failures.clone(),
        )
    }

    /// `coverPath`: return a local cover path immediately, or `null` while a
    /// background ensure (peer / origin) runs. Never blocks the host invoke lane
    /// on `live_peers` / meet / HTTP — Player / Now Playing refresh when the
    /// ensure marks Player (soft notice).
    pub(crate) fn cover_path(self: &Arc<Self>, mix_id: Uuid) -> Value {
        let path = self.cache.cover_path(mix_id);
        if path.is_file() {
            return json!({ "path": path.to_string_lossy().into_owned() });
        }
        if !self.cache.has_cover(mix_id) {
            let this = Arc::clone(self);
            let _ = std::thread::Builder::new()
                .name("tunebag-cover".into())
                .spawn(move || {
                    let _ = this.ensure_cover(mix_id, None);
                    notice::flush();
                });
        }
        json!({ "path": Value::Null })
    }

    /// `artistCoverPath`: local artist image path, or `null` while a background ensure runs.
    pub(crate) fn artist_cover_path(self: &Arc<Self>, artist_id: Uuid) -> Value {
        let path = self.cache.cover_path(artist_id);
        if path.is_file() {
            return json!({ "path": path.to_string_lossy().into_owned() });
        }
        let has_url = {
            let journal = lock(&self.journal);
            journal
                .state()
                .artists
                .get(&artist_id)
                .and_then(|a| a.image_url.as_deref())
                .is_some_and(|u| !u.is_empty())
        };
        if has_url {
            let this = Arc::clone(self);
            let _ = std::thread::Builder::new()
                .name("tunebag-artist-cover".into())
                .spawn(move || {
                    let _ = this.ensure_artist_cover(artist_id, None);
                    notice::flush();
                });
        }
        json!({ "path": Value::Null })
    }

    // --- Peer listener routes ----------------------------------------------------------------------

    /// File / cover / fill routes; `None` for anything else. All need a pinned Peer client cert.
    pub(crate) fn route(self: &Arc<Self>, req: &Request) -> Option<Response> {
        let path = req.path.trim_end_matches('/');
        let is_ours = path == "/api/fill" || path.starts_with("/api/files/") || path.starts_with("/api/covers/");
        if !is_ours {
            return None;
        }
        if let Err(denied) = self.sync.trusted_peer(req) {
            return Some(denied);
        }
        Some(self.serve(req.method.as_str(), path))
    }

    fn serve(self: &Arc<Self>, method: &str, path: &str) -> Response {
        let head_or_get = matches!(method, "HEAD" | "GET");
        if path == "/api/fill" {
            return if method == "POST" { self.serve_fill() } else { Response::detail(405, "Method Not Allowed") };
        }
        if let Some(id) = path.strip_prefix("/api/covers/") {
            return match (head_or_get, Uuid::parse_str(id)) {
                (false, _) => Response::detail(405, "Method Not Allowed"),
                (true, Err(_)) => Response::detail(422, "mix_id is not a UUID"),
                (true, Ok(id)) => self.serve_cover(method == "HEAD", id),
            };
        }
        let rest = path.trim_start_matches("/api/files/");
        let (id, track) = match rest.split_once("/tracks/") {
            Some((id, index)) => (id, Some(index)),
            None => (rest, None),
        };
        let Ok(id) = Uuid::parse_str(id) else {
            return Response::detail(422, "mix_id is not a UUID");
        };
        if !head_or_get || (track.is_some() && method != "GET") {
            return Response::detail(405, "Method Not Allowed");
        }
        match track {
            None => self.serve_file(method == "HEAD", id),
            Some(index) => match index.parse::<i64>() {
                Ok(index) => self.serve_track(id, index),
                Err(_) => Response::detail(422, "track index is not an integer"),
            },
        }
    }

    /// `HEAD`: 200 only for a complete Mix / Album (Albums add `x-tunebag-tracks`).
    /// `GET`: Mix blob bytes (Albums are served per track).
    fn serve_file(&self, head: bool, mix_id: Uuid) -> Response {
        let journal = lock(&self.journal);
        let mix = journal.state().mixes.get(&mix_id);
        if head {
            return match mix.filter(|m| self.cache.has(m)) {
                None => Response::detail(404, "file not present"),
                Some(m) if is_album(m) => Response::probe(vec![("x-tunebag-tracks", m.tracks.len().to_string())]),
                Some(_) => Response::probe(Vec::new()),
            };
        }
        match mix.filter(|m| !is_album(m)) {
            Some(m) if self.cache.blob_path(m.id).is_file() => {
                Response::file(self.cache.blob_path(m.id), "application/octet-stream")
            }
            _ => Response::detail(404, "mix file not present"),
        }
    }

    fn serve_track(&self, mix_id: Uuid, index: i64) -> Response {
        let journal = lock(&self.journal);
        let found = journal
            .state()
            .mixes
            .get(&mix_id)
            .filter(|m| is_album(m) && self.cache.has(m))
            .filter(|m| index >= 0 && (index as usize) < m.tracks.len());
        match found {
            Some(m) => {
                let path = self.cache.album_track_path(m, index as usize);
                if path.is_file() {
                    return Response::file(path, "application/octet-stream");
                }
                Response::detail(404, "album track not present")
            }
            None => Response::detail(404, "album track not present"),
        }
    }

    fn serve_cover(&self, head: bool, mix_id: Uuid) -> Response {
        if !self.cache.has_cover(mix_id) {
            return Response::detail(404, "cover not present");
        }
        let path = self.cache.cover_path(mix_id);
        let mut magic = [0u8; 12];
        let read = fs::File::open(&path).and_then(|mut f| f.read(&mut magic)).unwrap_or(0);
        let content_type = cover_media_type(&magic[..read]);
        if head {
            let mut response = Response::probe(Vec::new());
            response.content_type = content_type;
            return response;
        }
        Response::file(path, content_type)
    }

    /// Peer fill nudge ("resume your Cache fill"): start a pass; never blocks the Peer.
    fn serve_fill(self: &Arc<Self>) -> Response {
        if let Err(e) = self.request_fill() {
            return Response::detail(503, &e.to_string());
        }
        let journal = lock(&self.journal);
        let state = journal.state();
        Response::json(
            200,
            &json!({
                "ok": true,
                "files": self.local_ids(state).len(),
                "mixes": state.mixes.len(),
                "metered": self.is_metered(),
                "fill_in_progress": self.fill_in_progress(),
            }),
        )
    }
}

#[cfg(test)]
mod policy_tests {
    use std::sync::OnceLock;

    use super::*;
    use crate::bag;
    use crate::event::Stamp;
    use crate::projection::{Assignment, Device, Intent, StarDistribution};

    struct TestTls {
        _dir: tempfile::TempDir,
        cert: String,
        key: String,
    }

    static TEST_TLS: OnceLock<TestTls> = OnceLock::new();

    fn test_tls() -> (&'static str, &'static str) {
        let slot = TEST_TLS.get_or_init(|| {
            let dir = tempfile::tempdir().expect("tempdir");
            bag::open_or_bootstrap("policy-peer", dir.path()).expect("bootstrap");
            let (cert, key) = bag::load_device_tls(dir.path()).expect("tls");
            TestTls { _dir: dir, cert, key }
        });
        (&slot.cert, &slot.key)
    }

    /// Lock order is Journal -> Cache fill: verbs hold the Journal while calling
    /// `request_fill`, so the pass must never wait for the Journal while holding the fill lock.
    #[test]
    fn pass_inputs_leaves_fill_lock_free_while_waiting_for_journal() {
        let dir = tempfile::tempdir().expect("tempdir");
        bag::open_or_bootstrap("lock-order", dir.path()).expect("bootstrap");
        let journal = Arc::new(Mutex::new(Journal::open(dir.path(), "lock-order").expect("journal")));
        let (cert, key) = test_tls();
        let activity = Arc::new(crate::activity::ActivityLog::new());
        let sync = PeerSync::new(journal.clone(), cert.into(), key.into(), activity.clone());
        let fill = CacheFill::new(journal.clone(), sync, dir.path(), activity);

        let verb_holds_journal = lock(&journal);
        let worker = Arc::clone(&fill);
        let pass = std::thread::spawn(move || worker.pass_inputs());
        // Let the pass thread reach the Journal and block there.
        std::thread::sleep(Duration::from_millis(200));
        let fill_lock_free = fill.inner.try_lock().is_ok();
        drop(verb_holds_journal);
        pass.join().expect("pass thread");

        assert!(fill_lock_free, "pass holds the fill lock while waiting for the Journal");
    }

    fn stub_mix(id: Uuid) -> Mix {
        Mix {
            id,
            artist_id: Uuid::new_v4(),
            platform: "soundcloud".into(),
            platform_id: "p".into(),
            title: "mix".into(),
            url: "https://example.com/mix".into(),
            duration_seconds: 60,
            size_bytes: None,
            cover_url: None,
            release_year: None,
            kind: "mix".into(),
            tracks: Vec::new(),
            tags: Vec::new(),
            stars: None,
            rejected: false,
            rejected_at: None,
            played: false,
            skipped: false,
            last_heard_at: None,
            added_at: Stamp::utcnow(),
        }
    }

    fn state_with_assignment(
        local: Uuid,
        peer: Uuid,
        intent_id: Uuid,
        mix_ids: Vec<Uuid>,
        local_priority: i64,
        peer_priority: i64,
    ) -> CatalogState {
        let mut state = CatalogState::default();
        state.local_device_id = Some(local);
        for (id, priority) in [(local, local_priority), (peer, peer_priority)] {
            state.devices.insert(
                id,
                Device {
                    id,
                    name: format!("dev-{id}"),
                    public_key_pem: String::new(),
                    priority,
                    paired_at: Stamp::utcnow(),
                    tls_cert_fingerprint: None,
                    tls_cert_pem: None,
                },
            );
        }
        state.intents.insert(
            intent_id,
            Intent {
                id: intent_id,
                name: "listen".into(),
                tags: Vec::new(),
                artist_ids: Vec::new(),
                platforms: vec!["soundcloud".into()],
                distribution: StarDistribution {
                    five: 0.0,
                    four: 0.0,
                    three: 0.0,
                    two: 0.0,
                    one: 0.0,
                    unrated: 1.0,
                },
                device_hours: Vec::new(),
                seed: 1,
                created_at: Stamp::utcnow(),
                adhoc: false,
            },
        );
        for mix_id in &mix_ids {
            state.mixes.insert(*mix_id, stub_mix(*mix_id));
            for device in [local, peer] {
                state
                    .assignments
                    .entry((intent_id, device))
                    .or_insert_with(|| Assignment {
                        intent_id,
                        device_id: device,
                        mix_ids: mix_ids.clone(),
                        budget_seconds: 3600,
                    });
            }
        }
        state
    }

    fn live_peer_meta(device_id: Uuid, priority: i64) -> LivePeer {
        let (cert, key) = test_tls();
        LivePeer {
            device_id,
            priority,
            bytes: PeerBytes::new(
                "peer".into(),
                "https://127.0.0.1:9",
                PinnedClient::new(cert, key, cert).expect("pinned client"),
            ),
        }
    }

    #[test]
    fn origin_fetch_off_skips_origin() {
        let local = Uuid::new_v4();
        let intent = Uuid::new_v4();
        let mix_id = Uuid::new_v4();
        let state = state_with_assignment(local, Uuid::new_v4(), intent, vec![mix_id], 100, 50);
        assert!(!origin_fetch_allowed(
            false,
            false,
            intent,
            mix_id,
            None,
            false,
            None,
            &state,
            local,
        ));
    }

    #[test]
    fn preferred_live_peer_blocks_origin_without_override() {
        let local = Uuid::new_v4();
        let peer_id = Uuid::new_v4();
        let intent = Uuid::new_v4();
        let mix_id = Uuid::new_v4();
        let state = state_with_assignment(local, peer_id, intent, vec![mix_id], 100, 50);
        let live = [live_peer_meta(peer_id, 50)];
        assert_eq!(
            preferred_origin_device_id(&state, local, intent, mix_id, &live),
            Some(peer_id)
        );
        assert!(!origin_pass_policy(
            &state,
            local,
            intent,
            mix_id,
            &live,
            true,
            false,
            None,
            None,
            false,
        ));
    }

    #[test]
    fn fill_override_beats_preferred_peer_wait() {
        let local = Uuid::new_v4();
        let peer_id = Uuid::new_v4();
        let intent = Uuid::new_v4();
        let mix_id = Uuid::new_v4();
        let state = state_with_assignment(local, peer_id, intent, vec![mix_id], 100, 50);
        let live = [live_peer_meta(peer_id, 50)];
        assert!(origin_pass_policy(
            &state,
            local,
            intent,
            mix_id,
            &live,
            true,
            false,
            None,
            Some(intent),
            false,
        ));
        assert!(origin_pass_policy(
            &state,
            local,
            intent,
            mix_id,
            &live,
            true,
            false,
            None,
            None,
            true,
        ));
    }

    #[test]
    fn cancelled_origin_errors_are_not_failures() {
        assert!(is_fill_cancelled(origin_download::CANCELLED));
        assert!(is_fill_cancelled(&format!("  {}  ", origin_download::CANCELLED)));
        assert!(!is_fill_cancelled("HTTP 403"));
    }

    #[test]
    fn metered_allowlist_is_current_and_next_only() {
        let local = Uuid::new_v4();
        let intent = Uuid::new_v4();
        let m0 = Uuid::new_v4();
        let m1 = Uuid::new_v4();
        let m2 = Uuid::new_v4();
        let state = state_with_assignment(local, Uuid::new_v4(), intent, vec![m0, m1, m2], 100, 100);
        let allowed = metered_origin_allowlist(intent, Some(m1), &state, local);
        assert_eq!(allowed, BTreeSet::from([m1, m2]));
        assert!(!origin_fetch_allowed(true, true, intent, m0, None, false, Some(m1), &state, local));
        assert!(origin_fetch_allowed(true, true, intent, m1, None, false, Some(m1), &state, local));
    }

    #[test]
    fn announced_live_holder_counts_as_supply_without_probe() {
        let local = Uuid::new_v4();
        let peer_id = Uuid::new_v4();
        let intent = Uuid::new_v4();
        let mix_id = Uuid::new_v4();
        let mut state = state_with_assignment(local, peer_id, intent, vec![mix_id], 100, 50);
        state.cache_holders.insert((mix_id, peer_id), true);
        let live = [live_peer_meta(peer_id, 50)];
        // PeerBytes points at a closed port — HEAD would fail; announce alone is enough.
        assert!(peer_can_supply(&state, &live, &stub_mix(mix_id)));
        assert!(fetch_actionable(
            &state, local, intent, &stub_mix(mix_id), &live, false, false, None, None, false,
        ));
    }

    #[test]
    fn peer_order_puts_announced_holders_first_by_priority() {
        let local = Uuid::new_v4();
        let low = Uuid::new_v4();
        let high = Uuid::new_v4();
        let other = Uuid::new_v4();
        let mix_id = Uuid::new_v4();
        let mut state = CatalogState {
            local_device_id: Some(local),
            ..CatalogState::default()
        };
        state.cache_holders.insert((mix_id, high), true);
        state.cache_holders.insert((mix_id, low), true);
        let live = [
            live_peer_meta(other, 10),
            live_peer_meta(high, 80),
            live_peer_meta(low, 20),
        ];
        let order = order_peers_for_copy(&state, mix_id, &live);
        assert_eq!(order, vec![2, 1, 0]); // low prio 20, high prio 80, then non-holder
    }
}
