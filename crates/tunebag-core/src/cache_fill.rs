//! Cache fill from live Peers, the Cache snapshots, playable local paths, and the Peer File
//! routes (Python `cache_fill.py` + `release_cache.py` + `device_core_api` cache/playable shapes
//! + `web.create_peer_app` File/cover/fill routes).
//!
//! * **Fill** (`requestFill`; also kicked by `syncCatalog`, peer nudge `POST /api/sync` after
//!   pull, and mDNS `follow_discovered` after meet): single-flight background pass over this
//!   Device's Assignments in soonest-needed order.
//!   A Release is copied from the first live Peer that holds it **completely** (HEAD probe, then
//!   GET into a staging path renamed into `blobs/` only when whole). **Origin download is not
//!   implemented**: a gap no Peer can supply stays `pending` (never `failed`), whatever
//!   `origin_fetch` says; that flag only shapes chrome.
//! * **Live Peers** are the paired Peers with a Locator that pass the mTLS meet (the authenticated
//!   Event pull) at the start of a pass; snapshots never touch the network and read the result of
//!   the last pass.
//! * **Serve**: HEAD/GET `/api/files/{id}`, `/api/files/{id}/tracks/{n}`, `/api/covers/{id}` and
//!   `POST /api/fill`, all behind the pinned-client-cert gate.
//!
//! * **Soft -> Hard Reject deletes** ride on every fill pass (`commit_reject_file_deletes`), as
//!   Python's schedule is polled by Sync / snapshots (no timer thread).
//!
//! Not ported (not needed to pack and play): Metered / preferred-origin gating (no `setMetered`;
//! `isMetered` answers `supported: false`), origin download, intent-folder links, display-title
//! cleanup. Pruning unassigned Files runs from the play signals, not from the fill pass.
//!
//! Locking: the Journal lock is only held for short reads, never across network or disk copies,
//! and never together with `inner`; notices are flushed with no lock held.

use std::collections::{BTreeMap, BTreeSet};
use std::fs;
use std::io::Read;
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, MutexGuard};
use std::time::{Duration, Instant};

use serde_json::{json, Value};
use uuid::Uuid;

use crate::catalog::{CoreError, Result};
use crate::journal::Journal;
use crate::notice::{self, Section};
use crate::peer_bytes::{Held, PeerBytes};
use crate::peer_http::{PinnedClient, Request, Response};
use crate::peer_sync::PeerSync;
use crate::playback::hard_rejected_ids;
use crate::projection::{CatalogState, Mix};
use crate::release_cache::{album_timeline_location, album_track_filename, cover_media_type, is_album, ReleaseCache};
use crate::sequence;

const FILL_THREAD: &str = "tunebag-fill";
const PROGRESS_NOTICE_EVERY: Duration = Duration::from_secs(1);
/// Sequence-prefix Releases whose covers are hydrated besides the Assignment (Python `_COVER_HYDRATE_SEQUENCE_PREFIX`).
const COVER_SEQUENCE_PREFIX: usize = 3;

fn lock<T>(m: &Mutex<T>) -> MutexGuard<'_, T> {
    m.lock().unwrap_or_else(|poisoned| poisoned.into_inner())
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
    downloads: BTreeMap<Uuid, Download>,
    failures: BTreeMap<Uuid, String>,
    /// Peers that passed the meet in the last pass.
    live_peers: usize,
    last_progress_notice: Option<Instant>,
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
struct Candidate {
    urgency: f64,
    intent_key: String,
    index: usize,
    intent_id: Uuid,
    mix: Mix,
}

pub(crate) struct CacheFill {
    journal: Arc<Mutex<Journal>>,
    sync: Arc<PeerSync>,
    cache: ReleaseCache,
    stop: AtomicBool,
    inner: Mutex<Inner>,
}

impl CacheFill {
    pub(crate) fn new(journal: Arc<Mutex<Journal>>, sync: Arc<PeerSync>, data_dir: &Path) -> Arc<Self> {
        let this = Arc::new(Self {
            journal,
            sync: sync.clone(),
            cache: ReleaseCache::new(data_dir),
            stop: AtomicBool::new(false),
            inner: Mutex::new(Inner::default()),
        });
        sync.set_fill_on_nudge(&this);
        this
    }

    pub(crate) fn fill_in_progress(&self) -> bool {
        lock(&self.inner).in_progress
    }

    /// Ask reachable Peers to pull our Events (Python `_schedule_auto_sync` HTTP nudge).
    pub(crate) fn nudge_peers(self: &Arc<Self>) {
        self.sync.nudge_peers();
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
    }

    // --- request / single flight ---------------------------------------------------------------

    /// Start a fill pass on a background thread (single-flight). `true` if a new pass started,
    /// `false` if it coalesced onto the running one (which then runs once more when it ends).
    /// Fill now / Fill all only widen Metered *origin* gating, which Rust does not have, so
    /// they need no state here.
    pub(crate) fn request_fill(self: &Arc<Self>) -> Result<bool> {
        {
            let mut inner = lock(&self.inner);
            if inner.in_progress {
                inner.pending = true;
                return Ok(false);
            }
            inner.in_progress = true;
            inner.pending = false;
        }
        let this = self.clone();
        let spawned = std::thread::Builder::new()
            .name(FILL_THREAD.into())
            .spawn(move || this.run_background());
        if let Err(e) = spawned {
            lock(&self.inner).in_progress = false;
            return Err(CoreError::Io(e));
        }
        Ok(true)
    }

    fn run_background(self: Arc<Self>) {
        loop {
            // A panic must not leave `in_progress` stuck: nothing would ever fill again.
            let _ = catch_unwind(AssertUnwindSafe(|| self.pass()));
            notice::flush();
            let mut inner = lock(&self.inner);
            if !inner.pending || self.stop.load(Ordering::SeqCst) {
                inner.in_progress = false;
                inner.pending = false;
                return;
            }
            inner.pending = false;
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
            removed |= self.cache.remove(id);
        }
        if removed {
            notice::mark(&[Section::Cache]);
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

    fn pass(&self) {
        // Every fill kick is a session tick: Hard Rejects lose their bytes even when nothing
        // else needs filling (the early return below).
        self.commit_reject_file_deletes();
        if self.cache.ensure_blobs_dir().is_err() {
            return;
        }
        self.cache.sweep_partials();
        let plan = self.plan();
        let cover_targets = self.cover_targets();
        if plan.is_empty() && cover_targets.is_empty() {
            return;
        }
        let peers = self.live_peers();
        notice::mark(&[Section::Cache]);
        notice::flush();

        let mut done = BTreeSet::new();
        for candidate in plan {
            if self.stop.load(Ordering::SeqCst) {
                return;
            }
            if !done.insert(candidate.mix.id) || self.cache.has(&candidate.mix) {
                continue;
            }
            self.ensure_complete(&candidate, &peers);
        }
        self.hydrate_covers(&cover_targets, &peers);
        notice::mark(&[Section::Cache, Section::Playlog]);
    }

    /// Missing, non-rejected Releases of this Device's Assignments, soonest needed first
    /// (Python `mix_urgency`: duration of the mixes before it in the Assignment; no listen
    /// progress is known to the core until play signals land).
    fn plan(&self) -> Vec<Candidate> {
        let journal = lock(&self.journal);
        let state = journal.state();
        let Some(local) = state.local_device_id else {
            return Vec::new();
        };
        let mut out = Vec::new();
        for intent in state.intents.values() {
            let Some(assignment) = state.assignments.get(&(intent.id, local)) else {
                continue;
            };
            let mut offset = 0.0;
            for (index, mix_id) in assignment.mix_ids.iter().enumerate() {
                let Some(mix) = state.mixes.get(mix_id) else {
                    continue;
                };
                let urgency = offset;
                offset += mix.duration_seconds as f64;
                if mix.rejected || self.cache.has(mix) {
                    continue;
                }
                out.push(Candidate {
                    urgency,
                    intent_key: intent.id.to_string(),
                    index,
                    intent_id: intent.id,
                    mix: mix.clone(),
                });
            }
        }
        out.sort_by(|a, b| {
            a.urgency
                .total_cmp(&b.urgency)
                .then_with(|| a.intent_key.cmp(&b.intent_key))
                .then_with(|| a.index.cmp(&b.index))
        });
        out
    }

    /// Paired Peers with a Locator that pass the mTLS meet right now.
    fn live_peers(&self) -> Vec<PeerBytes> {
        let mut live = Vec::new();
        if let Ok(targets) = self.sync.targets() {
            let (cert, key) = self.sync.own_tls();
            for (_id, name, target) in targets {
                let Ok(target) = target else { continue };
                if self.sync.meet(&target).is_err() {
                    continue;
                }
                let Ok(client) = PinnedClient::new(cert, key, &target.pinned_cert_pem) else {
                    continue;
                };
                live.push(PeerBytes::new(name, &target.url, client));
            }
        }
        lock(&self.inner).live_peers = live.len();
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

    /// Python `ReleaseCache.ensure_complete`, Peer branch only: the first live Peer that holds
    /// the Release completely supplies it. No Peer holds it: it stays `pending`.
    fn ensure_complete(&self, candidate: &Candidate, peers: &[PeerBytes]) {
        let mix = &candidate.mix;
        let mut last_error: Option<String> = None;
        for peer in peers {
            let held = match peer.probe(mix.id) {
                Ok(Some(held)) => held,
                Ok(None) => continue,
                Err(e) => {
                    last_error = Some(format!("Peer {}: {e}", peer.name));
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
                self.copy_album(candidate, peer)
            } else {
                self.copy_mix(candidate, peer)
            };
            self.end_download(mix.id);
            match copied {
                Ok(_kept) => {
                    self.clear_failure(mix.id);
                    return;
                }
                Err(e) => last_error = Some(format!("Peer {}: {e}", peer.name)),
            }
        }
        if let Some(error) = last_error.filter(|_| !self.stop.load(Ordering::SeqCst)) {
            self.record_failure(mix.id, error);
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
        self.cache.commit_mix(mix.id, &staged).inspect_err(|_| {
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
        let result = (|| {
            let mut base = 0u64;
            for (index, track) in mix.tracks.iter().enumerate() {
                let dest = staged.join(album_track_filename(index, track));
                let mut progress =
                    |received: u64, _total: Option<u64>| self.progress(mix.id, base + received, mix.size_bytes.map(|b| b as u64));
                peer.fetch_album_track(mix.id, index, &dest, &mut progress)?;
                base += fs::metadata(&dest)?.len();
            }
            if !self.still_assigned(candidate.intent_id, mix.id) {
                return Ok(false);
            }
            self.cache.commit_album(mix.id, &staged)?;
            Ok(true)
        })();
        if !matches!(result, Ok(true)) {
            let _ = fs::remove_dir_all(&staged);
        }
        result
    }

    fn hydrate_covers(&self, targets: &[Uuid], peers: &[PeerBytes]) {
        let mut cached = 0;
        for mix_id in targets {
            if self.stop.load(Ordering::SeqCst) {
                break;
            }
            for peer in peers {
                let Ok(Some(data)) = peer.cover_bytes(*mix_id) else {
                    continue;
                };
                if self.cache.put_cover(*mix_id, &data).is_ok() {
                    cached += 1;
                    break;
                }
            }
        }
        if cached > 0 {
            notice::mark(&[Section::Intents, Section::Player, Section::Playlog]);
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
        }
        notice::mark(&[Section::Cache, Section::Playlog]);
        notice::flush();
    }

    fn end_download(&self, mix_id: Uuid) {
        lock(&self.inner).downloads.remove(&mix_id);
        notice::mark(&[Section::Cache, Section::Playlog]);
        notice::flush();
    }

    /// Per-chunk progress; `false` stops the transfer (session ending).
    fn progress(&self, mix_id: Uuid, downloaded: u64, total: Option<u64>) -> bool {
        let due = {
            let mut inner = lock(&self.inner);
            if let Some(d) = inner.downloads.get_mut(&mix_id) {
                d.downloaded = downloaded;
                d.total = total;
            }
            let due = inner
                .last_progress_notice
                .is_none_or(|at| at.elapsed() >= PROGRESS_NOTICE_EVERY);
            if due {
                inner.last_progress_notice = Some(Instant::now());
            }
            due
        };
        if due {
            notice::mark(&[Section::Cache]);
            notice::flush();
        }
        !self.stop.load(Ordering::SeqCst)
    }

    fn record_failure(&self, mix_id: Uuid, message: String) {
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
        entry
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
                json!({ "id": intent.id.to_string(), "name": intent.name, "mixes": mixes, "overview": overview }),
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
        (inner.in_progress, inner.downloads.clone(), inner.failures.clone(), inner.live_peers)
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
        json!({
            "groups": groups,
            "cache_summary": { "count": count, "duration_seconds": duration, "size_bytes": size },
            "downloading_mix_id": downloads.keys().next().map(Uuid::to_string),
            "downloads": downloads.iter().map(|(id, d)| json!({
                "mix_id": id.to_string(),
                "downloaded_bytes": d.downloaded,
                "total_bytes": d.total,
            })).collect::<Vec<_>>(),
            "fill_in_progress": in_progress,
        })
    }

    /// `cacheSupplyHeadline` (Python `DeviceCoreApi.cache_supply_headline`). `origin_fetch` is the
    /// start flag: it shapes the copy only; origin download is not implemented.
    pub(crate) fn headline(&self, origin_fetch: bool) -> Value {
        let (in_progress, downloads, failures, _) = self.session_chrome();
        if in_progress {
            return json!({ "kind": "filling", "message": "Filling cache for assigned mixes\u{2026}" });
        }
        // Probe now (cheap `meet`); do not reuse a stale fill-pass count — otherwise chrome
        // stays `waiting_for_peer` until the next fill even when the Peer is already live.
        let live_peers = self.live_peers().len();
        let journal = lock(&self.journal);
        let state = journal.state();
        let pending = self
            .groups(state, &downloads, &failures)
            .iter()
            .flat_map(|g| g["mixes"].as_array().cloned().unwrap_or_default())
            .filter(|m| m["status"] == "pending")
            .count();
        if state.intents.is_empty() {
            return json!({
                "kind": "empty",
                "message": "Create an Intent and assign listening hours, or tap Fill.",
            });
        }
        if pending == 0 {
            return json!({ "kind": "ready", "message": "Assigned mixes are cached on this Device." });
        }
        let peers: Vec<_> = state
            .devices
            .values()
            .filter(|d| Some(d.id) != state.local_device_id)
            .collect();
        if live_peers > 0 {
            return json!({
                "kind": if origin_fetch { "origin" } else { "peer_fill" },
                "message": if origin_fetch { "Packing from Peers or origin\u{2026}" } else { "Packing from Peers\u{2026}" },
            });
        }
        if let Some(first) = peers.first() {
            return json!({
                "kind": "waiting_for_peer",
                "message": format!("Waiting for Peer ({}) \u{2014} connect to fill shared mixes.", first.name),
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
            .filter(|a| !a.mix_ids.is_empty())
            .ok_or("intent has no assignment on this device")?;
        let mix = state.mixes.get(&mix_id);
        let local_file = mix.is_some_and(|m| self.cache.has(m));
        let retained_ok = local_file && play.retained_previous == Some(mix_id);
        // Releases with local Files stay playable outside the Assignment when they are the
        // retained previous, the live current, or already Played (Playlog past).
        let explicit_local_ok =
            local_file && mix.is_some_and(|m| retained_ok || play.current == Some(mix_id) || m.played);
        if !assignment.mix_ids.contains(&mix_id) && !retained_ok && !explicit_local_ok {
            return Err("mix is not in this device's assignment".into());
        }
        let Some(mix) = mix.filter(|_| local_file) else {
            return Err("mix has no local file".into());
        };
        let timeline = timeline_seconds
            .or_else(|| state.playheads.get(&mix_id).map(|p| p.position_seconds))
            .unwrap_or(0.0);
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

    /// Live download progress `{mix_id: (downloaded, total)}` and the last fill error per
    /// Release, for Playlog rows (Python `downloads_snapshot` / `cache_failure`).
    pub(crate) fn row_chrome(&self) -> (BTreeMap<Uuid, (u64, Option<u64>)>, BTreeMap<Uuid, String>) {
        let inner = lock(&self.inner);
        (
            inner.downloads.iter().map(|(id, d)| (*id, (d.downloaded, d.total))).collect(),
            inner.failures.clone(),
        )
    }

    /// `coverPath`: the local cover file, or `null` (Python `DeviceCoreApi.cover_path`).
    pub(crate) fn cover_path(&self, mix_id: Uuid) -> Value {
        let path = self.cache.cover_path(mix_id);
        json!({ "path": path.is_file().then(|| path.to_string_lossy().into_owned()) })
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
                "metered": false,
                "fill_in_progress": self.fill_in_progress(),
            }),
        )
    }
}
