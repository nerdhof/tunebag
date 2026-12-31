//! Cache fill from live Peers, the Cache snapshots, playable local paths, and the Peer fill
//! nudge route (Python `cache_fill.py` + `release_cache.py` + `device_core_api` cache/playable
//! shapes + `web.create_peer_app` fill route).
//!
//! * **Fill** (`requestFill`; also kicked by `syncCatalog`, peer nudge `POST /api/sync` after
//!   pull, and mDNS `follow_discovered` after meet): single-flight background pass over this
//!   Device's Assignments in soonest-needed order.
//!   What to fetch, in what order and whether origin is allowed is decided by `fill_plan`; the
//!   `fill_pass` executor runs those actions (worker slots, one worker per Release). Making each
//!   File (first live Peer holding it **completely**, else origin; stage, remux, commit) is
//!   `ReleaseCache::ensure_complete`; this module hands it the Peers in copy order, its
//!   assignment / Metered gates and announces Cache presence.
//! * **Live Peers** are the paired Peers with a Locator that pass the mTLS meet (the authenticated
//!   Event pull). Meets run on background threads (fill pass, discovery, the headline's probe);
//!   snapshots and `cacheSupplyHeadline` never touch the network and read the last probe.
//! * **Serve**: `POST /api/fill` behind the pinned-client-cert gate. Serving Files and covers to
//!   Peers is `peer_file_serve`.
//!
//! * **Soft -> Hard Reject deletes** and **unassigned File prune** (Cache "Other") run at the end
//!   of every fill pass (`commit_reject_file_deletes`, `prune_unassigned_files`), as Python's
//!   `fill_caches` does (no timer thread). Play verbs also prune when they change Assignments.
//!
//! Origin download matches Python `cache_fill.py`.
//! Not ported: intent-folder links, display-title cleanup.
//!
//! Cover bytes are not Cache fill: a pass only kicks `cover_hydrate` when it ends.
//!
//! Locking: the Journal lock is only held for short reads, never across network or disk copies,
//! and never together with `inner`; notices are flushed with no lock held.

mod fill_pass;

use std::collections::{BTreeMap, BTreeSet};
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, OnceLock, Weak};
use std::time::{Duration, Instant};

use crate::origin_download;

use fill_pass::{FillDriver, Finished};
use serde_json::{json, Value};
use uuid::Uuid;

use crate::catalog::{CoreError, Result};
use crate::catalog_browse;
use crate::catalog_query::CatalogQuery;
use crate::cover_fetch::default_cover_fetcher;
use crate::cover_hydrate::CoverHydrate;
use crate::event::EventType;
use crate::fill_plan::{
    announced_holder, copy_order, missing_releases, needs_probe, peers_waiting_on_us, Candidate,
    FillAction, FillPlan, OriginPolicy, PeerView,
};
use crate::journal::Journal;
use crate::mutex::lock;
use crate::notice::{self, Section};
use crate::peer_bytes::PeerBytes;
use crate::peer_http::{PinnedClient, Request, Response};
use crate::peer_sync::PeerSync;
use crate::playback::{hard_rejected_ids, unassigned_local_ids_to_prune, Playback};
use crate::projection::{CatalogState, Mix};
use crate::release_cache::{
    album_timeline_location, is_album, is_complete_copy, FillGate, OriginSource, PeerSource,
    ReleaseCache,
};

const FILL_THREAD: &str = "tunebag-fill";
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
const CACHE_ERROR_MAX_LEN: usize = 500;

/// One paired Peer that passed meet for this fill pass.
pub(crate) struct LivePeer {
    pub(crate) device_id: Uuid,
    pub(crate) priority: i64,
    pub(crate) bytes: PeerBytes,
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
    /// Mixes in the origin-fetch phase (not peer copy): what Metered-on may cancel.
    origin_phase: BTreeSet<Uuid>,
    /// Origin downloads cancelled by metered-on (progress returns false).
    cancel_mixes: BTreeSet<Uuid>,
    failures: BTreeMap<Uuid, String>,
    /// Peers that passed the meet in the last probe (`live_peers` / fill).
    /// `peersSnapshot` reads this instead of meeting inline on the host queue.
    live_peer_ids: BTreeSet<Uuid>,
    last_progress_notice: Option<Instant>,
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

fn peer_views(live: &[LivePeer]) -> Vec<PeerView> {
    live.iter()
        .map(|p| PeerView { device_id: p.device_id, priority: p.priority })
        .collect()
}

/// Origin decision inputs from the running pass; the caller picks SKU and Metered.
fn origin_policy(inner: &Inner, origin_fetch: bool, metered: bool) -> OriginPolicy {
    OriginPolicy {
        origin_fetch,
        metered,
        current_mix_id: inner.current_mix_id,
        override_intent_id: inner.active_override_intent_id,
        override_all_intents: inner.active_override_all_intents,
    }
}

fn peer_holds_complete(peer: &PeerBytes, mix: &Mix) -> bool {
    matches!(peer.probe(mix.id), Ok(Some(held)) if is_complete_copy(mix, held))
}

/// Origin port for Release Cache: fetches with the pooled cookies and shares refreshed ones.
struct CookiedOrigin<'a> {
    journal: &'a Arc<Mutex<Journal>>,
}

impl OriginSource for CookiedOrigin<'_> {
    fn fetch(
        &self,
        url: &str,
        on_progress: &mut dyn FnMut(u64, Option<u64>) -> bool,
    ) -> std::result::Result<Vec<u8>, String> {
        let pool = origin_cookie_pool_for_fetch(self.journal);
        let mut progress: Option<&mut dyn FnMut(u64, Option<u64>) -> bool> = Some(on_progress);
        let outcome = origin_download::fetch_audio_bytes(url, &mut progress, &pool)?;
        if let Some(netscape) = outcome.cookies_netscape.as_deref() {
            emit_origin_cookies_if_new(self.journal, netscape);
        }
        Ok(outcome.bytes)
    }
}

/// Cache fill's assignment / Metered gates and loading chrome for one `ensure_complete`.
struct ReleaseGate<'a> {
    fill: &'a CacheFill,
    candidate: &'a Candidate,
    views: &'a [PeerView],
}

impl FillGate for ReleaseGate<'_> {
    fn should_continue(&self) -> bool {
        self.fill.assigned_here(self.candidate.mix.id)
    }

    fn stopping(&self) -> bool {
        self.fill.stop.load(Ordering::SeqCst)
    }

    fn enter_origin(&self) -> bool {
        self.fill.enter_origin(self.candidate.mix.id, self.views)
    }

    fn attempt_started(&self) {
        self.fill.begin_download(&self.candidate.mix);
    }

    fn attempt_finished(&self) {
        self.fill.end_download(self.candidate.mix.id);
    }

    fn progress(&self, downloaded: u64, total: Option<u64>) -> bool {
        self.fill.progress(self.candidate.mix.id, downloaded, total)
    }
}

/// One pass's side of the Fill pass executor: plan against this pass's Peers and overrides,
/// make Files, and apply each worker's outcome.
struct PassDriver {
    fill: Arc<CacheFill>,
    peers: Arc<Vec<LivePeer>>,
    local_device_id: Uuid,
    origin_fetch: bool,
    current_mix_id: Option<Uuid>,
    override_intent_id: Option<Uuid>,
    override_all_intents: bool,
}

impl FillDriver for PassDriver {
    fn stopping(&self) -> bool {
        self.fill.stop.load(Ordering::SeqCst)
    }

    /// Three steps: the Journal is never held across a HEAD probe.
    fn plan(&self, skip: &dyn Fn(Uuid, Uuid) -> bool) -> Vec<FillAction> {
        let Self { fill, peers, local_device_id, .. } = self;
        let views = peer_views(peers);
        let missing = {
            let journal = lock(&fill.journal);
            missing_releases(journal.state(), *local_device_id, |intent_id, mix| {
                skip(intent_id, mix.id) || fill.cache.has(mix)
            })
        };
        let unannounced = needs_probe(lock(&fill.journal).state(), &views, &missing);
        let probed: BTreeSet<Uuid> = unannounced
            .into_iter()
            .filter(|mix| peers.iter().any(|p| peer_holds_complete(&p.bytes, mix)))
            .map(|mix| mix.id)
            .collect();
        let policy = OriginPolicy {
            origin_fetch: self.origin_fetch,
            metered: fill.is_metered(),
            current_mix_id: self.current_mix_id,
            override_intent_id: self.override_intent_id,
            override_all_intents: self.override_all_intents,
        };
        let journal = lock(&fill.journal);
        FillPlan { state: journal.state(), local_device_id: *local_device_id, peers: &views, policy }
            .actions(missing, &probed)
    }

    fn ensure(&self, candidate: &Candidate, origin_allowed: bool) -> std::result::Result<(), String> {
        self.fill.fill_release(candidate, &self.peers, origin_allowed)
    }

    fn finished(&self, Finished { intent_ids, mix_id, result }: Finished) {
        let fill = &self.fill;
        match result {
            Ok(()) => {
                let has_file = lock(&fill.journal)
                    .state()
                    .mixes
                    .get(&mix_id)
                    .is_some_and(|mix| fill.cache.has(mix));
                if has_file {
                    fill.clear_failure(mix_id);
                    fill.nudge_peers_waiting_on_us(&intent_ids, mix_id, &self.peers);
                }
            }
            Err(message) if !self.stopping() && !is_fill_cancelled(&message) => {
                fill.record_failure(mix_id, message);
            }
            Err(_) => {}
        }
    }
}

/// Listen state `playablePath` needs beyond the Catalog (owned by the Player, not the Cache).
#[derive(Clone, Copy, Default)]
pub(crate) struct PlayView {
    /// The live current Release.
    pub current: Option<Uuid>,
    /// The Playlog previous Release while its cushion still holds.
    pub retained_previous: Option<Uuid>,
}

pub(crate) struct CacheFill {
    journal: Arc<Mutex<Journal>>,
    sync: Arc<PeerSync>,
    activity: Arc<crate::activity::ActivityLog>,
    cache: ReleaseCache,
    covers: Arc<CoverHydrate>,
    stop: AtomicBool,
    /// A background live-Peer probe is running (single flight).
    probing: AtomicBool,
    origin_fetch: AtomicBool,
    inner: Mutex<Inner>,
    playback_for_prune: OnceLock<Weak<Mutex<Playback>>>,
    /// Test stand-in for a slow presence walk: the next reconcile waits here.
    #[cfg(test)]
    pub(crate) presence_gate: Mutex<Option<std::sync::mpsc::Receiver<()>>>,
}

impl CacheFill {
    pub(crate) fn new(
        journal: Arc<Mutex<Journal>>,
        sync: Arc<PeerSync>,
        data_dir: &Path,
        activity: Arc<crate::activity::ActivityLog>,
    ) -> Arc<Self> {
        let this = Arc::new_cyclic(|fill: &Weak<Self>| {
            let cache = ReleaseCache::new(data_dir);
            let fill = fill.clone();
            let covers = CoverHydrate::new(
                journal.clone(),
                cache.clone(),
                Box::new(move || fill.upgrade().map(|f| f.live_peers()).unwrap_or_default()),
                Box::new(default_cover_fetcher),
            );
            Self {
                journal,
                sync: sync.clone(),
                activity,
                cache,
                covers,
                stop: AtomicBool::new(false),
                probing: AtomicBool::new(false),
                origin_fetch: AtomicBool::new(true),
                inner: Mutex::new(Inner::default()),
                playback_for_prune: OnceLock::new(),
                #[cfg(test)]
                presence_gate: Mutex::new(None),
            }
        });
        sync.set_fill_on_nudge(&this);
        this
    }

    pub(crate) fn set_playback_for_prune(&self, playback: Weak<Mutex<Playback>>) {
        let _ = self.playback_for_prune.set(playback);
    }

    pub(crate) fn activity(&self) -> &Arc<crate::activity::ActivityLog> {
        &self.activity
    }

    /// Cover hydrate for this bag (cover verbs and artist ingest).
    pub(crate) fn covers(&self) -> &Arc<CoverHydrate> {
        &self.covers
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
        let (policy, origin_jobs) = {
            let inner = lock(&self.inner);
            (origin_policy(&inner, true, true), inner.origin_phase.clone())
        };
        if origin_jobs.is_empty() {
            return;
        }
        let to_cancel: BTreeSet<Uuid> = {
            let journal = lock(&self.journal);
            let state = journal.state();
            let Some(local_device_id) = state.local_device_id else {
                return;
            };
            let plan = FillPlan { state, local_device_id, peers: &[], policy };
            origin_jobs
                .into_iter()
                .filter(|&mix_id| !plan.any_intent_allows_origin_in_flight(mix_id))
                .collect()
        };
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
        while self.fill_in_progress() && Instant::now() < deadline {
            std::thread::sleep(Duration::from_millis(10));
        }
        // A warm boot append that read `stop` before we set it has finished once we get this.
        drop(lock(&self.journal));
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

    /// Body of the `tunebag-warm` thread.
    pub(crate) fn warm_presence(self: &Arc<Self>) {
        if let Err(e) = self.reconcile_cache_presence() {
            self.activity.note(
                format!("cache presence reconcile failed: {e}"),
                crate::activity::Level::Warning,
            );
        }
        notice::flush();
    }

    /// Announce local complete Releases not yet marked held by us. The disk walk can be slow,
    /// so it runs without the Journal (host invokes need it); the appends then batch under
    /// one [`Journal::hold`]: one snapshot write, one Peer nudge. `tunebag-warm` thread only.
    fn reconcile_cache_presence(self: &Arc<Self>) -> Result<()> {
        let unannounced: Vec<Mix> = {
            let journal = lock(&self.journal);
            let state = journal.state();
            let Some(local) = state.local_device_id else {
                return Ok(());
            };
            state
                .mixes
                .values()
                .filter(|m| !announced_holder(state, m.id, local))
                .cloned()
                .collect()
        };
        #[cfg(test)]
        self.wait_at_presence_gate();
        // `has` per Mix, not `local_ids`: that holds the music index across the whole walk.
        let held: Vec<Mix> = unannounced.into_iter().filter(|m| self.cache.has(m)).collect();
        if held.is_empty() {
            return Ok(());
        }
        let changed = lock(&self.journal).hold(|journal| {
            // Session over: the bag may already belong to a new one (see `shutdown`).
            if self.stop.load(Ordering::SeqCst) {
                return Ok(false);
            }
            let mut changed = false;
            for mix in &held {
                // The File may have been pruned since the walk.
                if self.cache.has(mix) {
                    changed |= announce_presence_locked(journal, mix.id, true);
                }
            }
            Ok(changed)
        })?;
        if changed {
            self.sync.nudge_peers();
        }
        Ok(())
    }

    #[cfg(test)]
    fn wait_at_presence_gate(&self) {
        if let Some(gate) = lock(&self.presence_gate).take() {
            let _ = gate.recv_timeout(Duration::from_secs(5));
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
        let cover_targets = self.covers.targets();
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

        fill_pass::run(&Arc::new(PassDriver {
            fill: Arc::clone(self),
            peers: Arc::clone(&peers),
            local_device_id,
            origin_fetch,
            current_mix_id,
            override_intent_id,
            override_all_intents,
        }));

        {
            let mut inner = lock(&self.inner);
            inner.active_override_intent_id = None;
            inner.active_override_all_intents = false;
        }

        if !self.stop.load(Ordering::SeqCst) {
            self.prune_unassigned_files();
        }

        if !cover_targets.is_empty() && !self.stop.load(Ordering::SeqCst) {
            self.covers.hydrate(&cover_targets, peers.as_ref(), &self.stop);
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
    /// Blocks on Peer HTTP: never call it on the host invoke thread. Marks the sections that
    /// show liveness when the live set changed.
    pub(crate) fn refresh_live_peers(&self) {
        let before = self.cached_live_peer_ids();
        let _ = self.live_peers();
        if self.cached_live_peer_ids() != before {
            notice::mark(&[Section::Peers, Section::Cache]);
        }
    }

    /// [`Self::refresh_live_peers`] off the calling thread, single flight.
    fn probe_live_peers_in_background(self: &Arc<Self>) {
        if self.probing.swap(true, Ordering::SeqCst) {
            return;
        }
        let this = self.clone();
        let spawned = std::thread::Builder::new()
            .name("tunebag-live-probe".into())
            .spawn(move || {
                // A panic must not leave `probing` stuck.
                let _ = catch_unwind(AssertUnwindSafe(|| this.refresh_live_peers()));
                this.probing.store(false, Ordering::SeqCst);
                notice::flush();
            });
        if spawned.is_err() {
            self.probing.store(false, Ordering::SeqCst);
        }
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

    /// Some Intent still assigns the Release to this Device.
    fn assigned_here(&self, mix_id: Uuid) -> bool {
        let journal = lock(&self.journal);
        let state = journal.state();
        state.local_device_id.is_some_and(|local| {
            state.intents.keys().any(|&intent_id| {
                state
                    .assignments
                    .get(&(intent_id, local))
                    .is_some_and(|a| a.mix_ids.contains(&mix_id))
            })
        })
    }

    /// One pass worker: ask Release Cache for the File (Peers in copy order, then origin when
    /// `use_origin`), then announce Cache presence.
    fn fill_release(
        &self,
        candidate: &Candidate,
        peers: &[LivePeer],
        use_origin: bool,
    ) -> std::result::Result<(), String> {
        let mix = &candidate.mix;
        let views = peer_views(peers);
        let peer_order = {
            let journal = lock(&self.journal);
            copy_order(journal.state(), mix.id, &views)
        };
        let sources: Vec<&dyn PeerSource> =
            peer_order.into_iter().map(|i| &peers[i].bytes as &dyn PeerSource).collect();
        let origin = CookiedOrigin { journal: &self.journal };
        let gate = ReleaseGate { fill: self, candidate, views: &views };
        let held = self
            .cache
            .ensure_complete(
                mix,
                &self.artist_label_for(mix),
                &sources,
                use_origin.then_some(&origin as &dyn OriginSource),
                &gate,
            )
            .map_err(|e| {
                if is_fill_cancelled(&e) {
                    origin_download::CANCELLED.into()
                } else {
                    clean_cache_error(&e)
                }
            })?;
        if held {
            self.announce_presence(mix.id, true);
        }
        Ok(())
    }

    /// Mark the Release as fetching from origin, then re-check live Metered / allowlist
    /// (`origin_allowed` was frozen at spawn, before the Peers had their turn).
    fn enter_origin(&self, mix_id: Uuid, views: &[PeerView]) -> bool {
        // Enter origin_phase before the live policy recheck so a concurrent metered edge can
        // cancel this mix even if the transfer has not started.
        lock(&self.inner).origin_phase.insert(mix_id);
        let policy = {
            let inner = lock(&self.inner);
            origin_policy(&inner, self.origin_fetch.load(Ordering::SeqCst), inner.metered)
        };
        let journal = lock(&self.journal);
        let state = journal.state();
        state.local_device_id.is_some_and(|local_device_id| {
            FillPlan { state, local_device_id, peers: views, policy }
                .any_intent_allows_origin_in_flight(mix_id)
        })
    }

    fn nudge_peers_waiting_on_us(&self, intent_ids: &[Uuid], mix_id: Uuid, live: &[LivePeer]) {
        let waiting = {
            let journal = lock(&self.journal);
            let state = journal.state();
            let Some(local) = state.local_device_id else {
                return;
            };
            let views = peer_views(live);
            intent_ids
                .iter()
                .flat_map(|&intent_id| {
                    peers_waiting_on_us(state, local, &views, intent_id, mix_id)
                })
                .collect::<BTreeSet<usize>>()
        };
        for index in waiting {
            live[index].bytes.request_fill();
        }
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

    /// `mixesSnapshot`: full Catalog mix rows. Soft→Hard File deletes stay on fill pass /
    /// Sync / annotate verbs — not on this read path.
    pub(crate) fn mixes_snapshot(&self) -> Value {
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
    /// Never meets inline: live-vs-waiting comes from the last probe, and a fresh one is
    /// started in the background (its `cache` notice brings the Shell back if it differs).
    /// Empty / ready return before asking for a probe.
    pub(crate) fn headline(self: &Arc<Self>, origin_fetch: bool) -> Value {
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
        let live_peers = self.cached_live_peer_ids().len();
        self.probe_live_peers_in_background();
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
            CatalogQuery::new(state).resume_position_seconds(mix_id, journal.now())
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

    // --- Peer listener routes ----------------------------------------------------------------------

    /// `POST /api/fill`; `None` for anything else. Needs a pinned Peer client cert.
    /// File / cover share is `peer_file_serve`.
    pub(crate) fn route(self: &Arc<Self>, req: &Request) -> Option<Response> {
        if req.path.trim_end_matches('/') != "/api/fill" {
            return None;
        }
        if let Err(denied) = self.sync.trusted_peer(req) {
            return Some(denied);
        }
        if req.method != "POST" {
            return Some(Response::detail(405, "Method Not Allowed"));
        }
        Some(self.serve_fill())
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

    /// One Release on two Intents of a fresh bag, plus the Cache fill that works it.
    struct SharedRelease {
        _dir: tempfile::TempDir,
        journal: Arc<Mutex<Journal>>,
        fill: Arc<CacheFill>,
        local: Uuid,
        mix: Uuid,
        intents: [Uuid; 2],
    }

    impl SharedRelease {
        /// `ahead[i]` other Releases are assigned before the shared one in Intent `i`.
        fn new(ahead: [usize; 2]) -> Self {
            let dir = tempfile::tempdir().expect("tempdir");
            bag::open_or_bootstrap("shared-release", dir.path()).expect("bootstrap");
            let journal = Arc::new(Mutex::new(
                Journal::open(dir.path(), "shared-release").expect("journal"),
            ));
            let (cert, key) = test_tls();
            let activity = Arc::new(crate::activity::ActivityLog::new());
            let sync = PeerSync::new(journal.clone(), cert.into(), key.into(), activity.clone());
            let fill = CacheFill::new(journal.clone(), sync, dir.path(), activity);

            let local = lock(&journal).state().local_device_id.expect("local device");
            let (artist, mix) = (Uuid::new_v4(), Uuid::new_v4());
            let intents = [Uuid::from_u128(1), Uuid::from_u128(2)];
            let this = Self { _dir: dir, journal, fill, local, mix, intents };
            this.append(
                EventType::ArtistAdded,
                json!({ "id": artist.to_string(), "platform": "soundcloud", "platform_id": "a",
                        "name": "DJ", "url": "https://example.com/dj" }),
            );
            let add_mix = |id: Uuid| {
                this.append(
                    EventType::MixAdded,
                    json!({ "id": id.to_string(), "artist_id": artist.to_string(),
                            "platform": "soundcloud", "platform_id": id.to_string(),
                            "title": "Set", "url": "https://example.com/set",
                            "duration_seconds": 60 }),
                );
            };
            add_mix(mix);
            for (intent, ahead) in intents.into_iter().zip(ahead) {
                this.append(
                    EventType::IntentUpserted,
                    json!({ "id": intent.to_string(), "name": "listen", "seed": 1,
                            "device_hours": [] }),
                );
                let mut mix_ids: Vec<Uuid> = (0..ahead).map(|_| Uuid::new_v4()).collect();
                mix_ids.iter().for_each(|&id| add_mix(id));
                mix_ids.push(mix);
                let mix_ids: Vec<String> = mix_ids.iter().map(Uuid::to_string).collect();
                this.append(
                    EventType::AssignmentSet,
                    json!({ "intent_id": intent.to_string(), "device_id": local.to_string(),
                            "mix_ids": mix_ids, "budget_seconds": 60 }),
                );
            }
            this
        }

        fn append(&self, event_type: EventType, payload: Value) {
            lock(&self.journal).append_local(event_type, payload).expect("append");
        }

        fn clear(&self, intent: Uuid) {
            self.append(
                EventType::AssignmentCleared,
                json!({ "intent_id": intent.to_string(), "device_id": self.local.to_string() }),
            );
        }

        /// The shared Release as planned for `intent`.
        fn candidate(&self, intent: Uuid) -> Candidate {
            missing_releases(lock(&self.journal).state(), self.local, |id, mix| {
                id != intent || mix.id != self.mix
            })
            .into_iter()
            .next()
            .expect("candidate")
        }
    }

    /// One worker serves a Release for every Intent, so dropping it from one must not
    /// throw away bytes another still wants.
    #[test]
    fn a_fill_stays_wanted_while_any_intent_assigns_the_release() {
        let shared = SharedRelease::new([0, 0]);
        let candidate = shared.candidate(shared.intents[0]);
        let gate = ReleaseGate { fill: &shared.fill, candidate: &candidate, views: &[] };

        shared.clear(shared.intents[0]);
        assert!(gate.should_continue(), "the second Intent still assigns it");
        shared.clear(shared.intents[1]);
        assert!(!gate.should_continue());
    }

    /// Metered allows the current and next Release of each Intent. The worker runs for an
    /// Intent that has the shared Release third; the other Intent has it first.
    #[test]
    fn metered_on_keeps_an_origin_download_any_assigning_intent_allows() {
        let shared = SharedRelease::new([2, 0]);
        let candidate = shared.candidate(shared.intents[0]);
        let gate = ReleaseGate { fill: &shared.fill, candidate: &candidate, views: &[] };
        assert!(gate.enter_origin());

        shared.fill.set_metered(true);
        assert!(gate.progress(1, None), "the second Intent allows it on Metered");

        shared.clear(shared.intents[1]);
        shared.fill.cancel_nonessential_origin();
        assert!(!gate.progress(2, None), "no remaining Intent allows it");
    }

    #[test]
    fn a_metered_worker_enters_origin_if_any_assigning_intent_allows_it() {
        let shared = SharedRelease::new([2, 0]);
        let candidate = shared.candidate(shared.intents[0]);
        let gate = ReleaseGate { fill: &shared.fill, candidate: &candidate, views: &[] };
        shared.fill.set_metered(true);

        assert!(gate.enter_origin(), "the second Intent allows it on Metered");
        shared.clear(shared.intents[1]);
        assert!(!gate.enter_origin());
    }

    #[test]
    fn cancelled_origin_errors_are_not_failures() {
        assert!(is_fill_cancelled(origin_download::CANCELLED));
        assert!(is_fill_cancelled(&format!("  {}  ", origin_download::CANCELLED)));
        assert!(!is_fill_cancelled("HTTP 403"));
    }
}
