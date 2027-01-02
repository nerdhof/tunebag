//! Peer meet (mTLS, ADR-0011) and Event Sync, both directions.
//!
//! * **Client** (`syncCatalog`): for every paired Peer with a Locator hint, POST
//!   `/api/events/pull` with this Device's per-author cursors over mTLS pinned to the Peer's
//!   Device cert, then ingest the NDJSON Events (dedupe, verify, project). Pulls are **batched**
//!   (`limit` + `x-tunebag-truncated`) so a playhead-heavy Peer cannot blow one HTTP body / ingest
//!   pass. **Liveness** (`meet`) is a separate cheap probe: `POST /api/events/pull` with
//!   `limit: 1` and **no ingest** — Python `_ensure_http_peer_meet` parity — so Cache fill does
//!   not block on catching up a playhead-heavy Peer. Sync owns full pull+ingest; a failed
//!   handshake or non-200 means no meet. Pull responses carry `x-tunebag-head-seq` (server
//!   local authored watermark) so the client can cache peer tips for Peers-page sync info.
//!   After each pull batch the client marks (+ flushes) `peers` so Shell `receivedSeq` /
//!   `tipSeq` advance during a long catch-up — catalog ingest alone does not mark Peers.
//!   Pull responses are also capped by a byte budget so fat `origin_cookies_set` windows
//!   cannot exceed the client HTTP body limit. A 404 on Sync pull falls back to
//!   `GET /api/events` like Python `_http_fetch_events`.
//! * **Server** (routes on the Peer listener): `GET /api/events`, `POST /api/events/pull`,
//!   the `POST /api/sync` nudge, `POST /api/player/yield`, and remote player RPCs
//!   (`GET /api/player/playhead`, `POST /api/player/pause`, `POST /api/player/play`,
//!   `POST /api/player/mark_played`, `POST /api/player/skip`), all behind
//!   the pinned-client-cert gate (Python `require_trusted_peer_cert`: 401 unless the presented
//!   cert is a paired Peer's pin). Peer nudge runs our own pull then kicks Cache fill (Python
//!   `peer_sync` parity) so a remote Played / Sequence fillup that updates this Device's
//!   Assignment fetches hours-demanded Files. Yield pauses local playback when playing (idle is
//!   a no-op). Pause/play publish mesh Listening mode; mark-played/skip advance Current on this
//!   Device; playhead is live decode state.
//! * **Outbound nudge**: after a Sync pass (and after local non-playhead mutations via
//!   [`PeerSync::nudge_peers`]), `POST {peer}/api/sync` so the Peer runs its own pull — parity
//!   with Python `_schedule_auto_sync` HTTP nudges. [`PeerSync::defer_nudge`] coalesces nudges
//!   across a multi-Event ceremony (e.g. `PLAYED` + Sequence fillup) so Peers never pull a
//!   Played Release without the matching `SEQUENCE_BUILT` (Python `_defer_auto_sync` parity).
//! * **Outbound yield**: on `beginTransport`, [`PeerSync::request_peers_yield`] fire-and-forget
//!   `POST {peer}/api/player/yield` (Python `_request_peers_yield`); failures never stall Play.
//!   A takeover additionally asks and yields the listening Peer synchronously first
//!   (`crate::takeover`, ADR-0019).
//!
//! Discovery: pairing still records Locators; platform NSD (native) delivers ads to
//! `refreshDiscovery` so trusted keys refresh hints and unknown ads become `candidates`.
//!
//! Locking: `journal` is only held for short reads / the final ingest, never across network
//! I/O. `sync_lock` serializes whole Sync passes.

use std::collections::BTreeMap;
use std::sync::atomic::{AtomicBool, AtomicU32, Ordering};
use std::sync::{Arc, Mutex, OnceLock, Weak};
use std::time::Duration;

use serde_json::{json, Value};
use uuid::Uuid;

use crate::catalog_maintenance;
use crate::cache_fill::CacheFill;
use crate::catalog::{CoreError, Result};
use crate::event::Event;
use crate::journal::{IngestReport, Journal};
use crate::mutex::lock;
use crate::notice;
use crate::peer_http::{self, PinnedClient, Request, Response};
use crate::playback::{mode_wire, with_locked_listen, Listen, Playback};
use crate::takeover;
use crate::verbs::TakeoverVerb;

/// RAII: coalesce outbound peer nudges until drop (Python `_defer_auto_sync`).
pub(crate) struct NudgeDeferGuard {
    sync: Arc<PeerSync>,
}

impl Drop for NudgeDeferGuard {
    fn drop(&mut self) {
        self.sync.end_defer_nudge();
    }
}

/// Default Event-pull batch size (wire `limit`). Keeps one NDJSON body and one ingest pass
/// bounded on real bags (tens of thousands of PLAYHEAD Events).
pub(crate) const EVENT_PULL_BATCH_LIMIT: usize = 2000;

/// Soft NDJSON body budget for one pull response (under `peer_http::MAX_PULL_BODY_BYTES`).
/// Count limit alone is not enough when the log is dense with fat `origin_cookies_set` Events.
pub(crate) const EVENT_PULL_MAX_BYTES: usize = 32 * 1024 * 1024;

const TRUNCATED_HEADER: &str = "x-tunebag-truncated";
/// Server's local authored watermark (`Journal::local_wm`) on Event pull responses.
const HEAD_SEQ_HEADER: &str = "x-tunebag-head-seq";

/// One Peer to meet: paired, pinned, with a Locator.
pub(crate) struct Target {
    pub(crate) url: String,
    pub(crate) pinned_cert_pem: String,
}

/// Per-RPC takeover budget inside an inbound `peerPlay`.
const SERVE_PLAY_TAKEOVER_TIMEOUT: Duration = Duration::from_millis(600);

pub(crate) struct PeerSync {
    journal: Arc<Mutex<Journal>>,
    tls_cert_pem: String,
    tls_key_pem: String,
    activity: Arc<crate::activity::ActivityLog>,
    sync_lock: Mutex<()>,
    /// A nudge-triggered pass is waiting for `sync_lock` (further nudges coalesce into it).
    nudge_queued: AtomicBool,
    /// Outbound peer nudges coalesce while a nudge fan-out is running.
    outbound_nudge_queued: AtomicBool,
    /// Nested [`Self::defer_nudge`] depth; outbound nudges wait until it returns to 0.
    nudge_defer_depth: AtomicU32,
    /// A nudge was requested while deferred; flushed on outermost defer drop.
    nudge_deferred: AtomicBool,
    /// Weak back-ref so peer nudge can `request_fill` without an `Arc` cycle (`CacheFill` owns us).
    fill_on_nudge: OnceLock<Weak<CacheFill>>,
    /// Weak back-ref so inbound `/api/player/yield` can pause without owning `CoreSession`.
    playback_for_yield: OnceLock<Weak<Mutex<Playback>>>,
    /// Outbound peer yield fan-out is running; further requests coalesce via `yield_pending`.
    outbound_yield_in_progress: AtomicBool,
    /// Another yield was requested while a fan-out was running.
    yield_pending: AtomicBool,
    /// Session end: a pass still waiting on a Peer must not write the bag when it wakes.
    closed: AtomicBool,
    /// Last observed peer head seq from `x-tunebag-head-seq` (meet / pull). In-memory only.
    peer_head_seqs: Mutex<BTreeMap<Uuid, i64>>,
}

impl PeerSync {
    pub(crate) fn new(
        journal: Arc<Mutex<Journal>>,
        tls_cert_pem: String,
        tls_key_pem: String,
        activity: Arc<crate::activity::ActivityLog>,
    ) -> Arc<Self> {
        Arc::new(Self {
            journal,
            tls_cert_pem,
            tls_key_pem,
            activity,
            sync_lock: Mutex::new(()),
            nudge_queued: AtomicBool::new(false),
            outbound_nudge_queued: AtomicBool::new(false),
            nudge_defer_depth: AtomicU32::new(0),
            nudge_deferred: AtomicBool::new(false),
            fill_on_nudge: OnceLock::new(),
            playback_for_yield: OnceLock::new(),
            outbound_yield_in_progress: AtomicBool::new(false),
            yield_pending: AtomicBool::new(false),
            closed: AtomicBool::new(false),
            peer_head_seqs: Mutex::new(BTreeMap::new()),
        })
    }

    /// Cached peer tips from the last successful meet/pull (`x-tunebag-head-seq`).
    pub(crate) fn peer_head_seqs(&self) -> BTreeMap<Uuid, i64> {
        lock(&self.peer_head_seqs).clone()
    }

    fn remember_head_seq(&self, peer_id: Uuid, response: &peer_http::HttpResponse) {
        let Some(raw) = response.header(HEAD_SEQ_HEADER) else {
            return;
        };
        let Ok(seq) = raw.trim().parse::<i64>() else {
            return;
        };
        lock(&self.peer_head_seqs).insert(peer_id, seq);
    }

    pub(crate) fn close(&self) {
        self.closed.store(true, Ordering::SeqCst);
    }

    pub(crate) fn is_closed(&self) -> bool {
        self.closed.load(Ordering::SeqCst)
    }

    /// Register Cache fill for peer-nudge kickoffs (`CacheFill::new`).
    pub(crate) fn set_fill_on_nudge(&self, cache: &Arc<CacheFill>) {
        let _ = self.fill_on_nudge.set(Arc::downgrade(cache));
    }

    /// Register local Playback for inbound Peer yield (`CoreSession::start`).
    pub(crate) fn set_playback_for_yield(&self, playback: Weak<Mutex<Playback>>) {
        let _ = self.playback_for_yield.set(playback);
    }

    /// Hold outbound nudges until the guard drops (multi-Event Played / fillup ceremonies).
    pub(crate) fn defer_nudge(self: &Arc<Self>) -> NudgeDeferGuard {
        self.begin_defer_nudge();
        NudgeDeferGuard { sync: self.clone() }
    }

    /// Paired with [`Self::end_defer_nudge`] by [`NudgeDeferGuard`].
    fn begin_defer_nudge(self: &Arc<Self>) {
        self.nudge_defer_depth.fetch_add(1, Ordering::SeqCst);
    }

    /// Paired with [`Self::begin_defer_nudge`].
    fn end_defer_nudge(self: &Arc<Self>) {
        let depth = self.nudge_defer_depth.fetch_sub(1, Ordering::SeqCst);
        // fetch_sub returns the previous value; flush only when we leave depth 1 → 0.
        if depth == 1 && self.nudge_deferred.swap(false, Ordering::SeqCst) {
            self.nudge_peers();
        }
    }

    // --- client ------------------------------------------------------------------------------

    pub(crate) fn targets(&self) -> Result<Vec<(Uuid, String, std::result::Result<Target, String>)>> {
        let journal = lock(&self.journal);
        let state = journal.state();
        let mut out = Vec::new();
        for (id, url) in journal.locator_hints()? {
            let Some(peer) = state.devices.get(&id).filter(|d| Some(d.id) != state.local_device_id) else {
                continue; // stale hint for an unpaired Device: never contacted
            };
            let target = match (&peer.tls_cert_pem, &peer.tls_cert_fingerprint) {
                (Some(pem), Some(_)) if !pem.is_empty() => Ok(Target {
                    url: url.trim_end_matches('/').to_string(),
                    pinned_cert_pem: pem.clone(),
                }),
                _ => Err("missing peer TLS pin".to_string()),
            };
            out.push((id, peer.name.clone(), target));
        }
        Ok(out)
    }

    /// This Device's cert + key (Cache fill presents the same identity on File GETs).
    pub(crate) fn own_tls(&self) -> (&str, &str) {
        (&self.tls_cert_pem, &self.tls_key_pem)
    }

    /// One authenticated Event-pull HTTP round (meet gate). `cursors` are the caller's
    /// watermarks; `limit` is always sent so modern Peers batch.
    fn pull_batch(
        &self,
        peer_id: Uuid,
        client: &PinnedClient,
        target: &Target,
        cursors: &Value,
    ) -> Result<(Vec<Event>, bool)> {
        let call = |method: &str, path: &str, body: Option<&Value>| {
            peer_http::request_pinned(client, method, &format!("{}{path}", target.url), body)
                .map_err(|e| CoreError::Pairing(format!("Event pull failed ({}): {e}", target.url)))
        };
        let body = json!({
            "cursors": cursors,
            "limit": EVENT_PULL_BATCH_LIMIT,
        });
        let mut response = call("POST", "/api/events/pull", Some(&body))?;
        if response.status == 404 {
            response = call("GET", "/api/events", None)?;
            if response.status != 200 {
                let detail = response
                    .json()
                    .and_then(|v| v.get("detail").and_then(Value::as_str).map(str::to_string))
                    .unwrap_or_default();
                return Err(CoreError::Pairing(format!(
                    "Peer refused Event pull ({}): HTTP {} {detail}",
                    target.url, response.status
                )));
            }
            return Ok((parse_ndjson(&response.body)?, false));
        }
        if response.status != 200 {
            let detail = response
                .json()
                .and_then(|v| v.get("detail").and_then(Value::as_str).map(str::to_string))
                .unwrap_or_default();
            return Err(CoreError::Pairing(format!(
                "Peer refused Event pull ({}): HTTP {} {detail}",
                target.url, response.status
            )));
        }
        self.remember_head_seq(peer_id, &response);
        let truncated = response
            .header(TRUNCATED_HEADER)
            .is_some_and(|v| v == "1" || v.eq_ignore_ascii_case("true"));
        Ok((parse_ndjson(&response.body)?, truncated))
    }

    /// Pull + ingest in batches (cursors advance after each ingest so RAM stays bounded).
    fn pull_from(&self, peer_id: Uuid, target: &Target) -> Result<IngestReport> {
        let client = PinnedClient::new(&self.tls_cert_pem, &self.tls_key_pem, &target.pinned_cert_pem)
            .map_err(|e| CoreError::Pairing(format!("meet setup failed: {e}")))?;
        let mut total = IngestReport::default();
        for _ in 0..10_000 {
            let cursors = lock(&self.journal).author_cursors()?;
            let (batch, truncated) = self.pull_batch(peer_id, &client, target, &json!(cursors))?;
            if self.is_closed() {
                return Ok(total);
            }
            let batch_len = batch.len();
            if !batch.is_empty() {
                let report = lock(&self.journal).ingest_events(batch)?;
                total.applied += report.applied;
                total.buffered += report.buffered;
                total.duplicates += report.duplicates;
                total.kick_fill |= report.kick_fill;
            }
            // `receivedSeq` / `tipSeq` live only on `peersSnapshot`. Catalog ingest marks
            // Mixes/Intents/… but not Peers, so without this the Peers tab freezes for the
            // whole catch-up (or until reopen). Flush here so background nudge / discovery
            // threads deliver mid-pass; host-lane Sync still posts async and paints when free.
            notice::mark(&[notice::Section::Peers]);
            notice::flush();
            if !truncated || batch_len == 0 {
                break;
            }
        }
        lock(&self.journal).remember_locator(peer_id, &target.url)?;
        Ok(total)
    }

    /// Best-effort meet + Catalog pull after a trusted LAN ad (locator already persisted).
    /// After a successful meet, run the Sync finish (and its Cache-fill kick) even when the
    /// pull applied 0 Events — pending Assignments may already exist and Peer supply just
    /// became live. Blocks on Peer HTTP: discovery thread only.
    pub(crate) fn follow_discovered(self: &Arc<Self>, peer_id: Uuid, url: &str, pinned_cert_pem: &str) {
        let target = Target {
            url: url.trim_end_matches('/').to_string(),
            pinned_cert_pem: pinned_cert_pem.to_string(),
        };
        if self.meet(peer_id, &target).is_err() || self.is_closed() {
            return;
        }
        let _ = self.pull_from(peer_id, &target);
        if self.is_closed() {
            return;
        }
        self.finish_discovery_sync();
        self.nudge_peers();
    }

    /// The same post-ingest spine as `syncCatalog`.
    fn finish_discovery_sync(&self) {
        let Some((playback, fill)) = self.listen_wiring() else {
            return;
        };
        if let Err(e) = catalog_maintenance::finish_sync(&self.journal, &playback, &fill) {
            self.activity.note(
                format!("LAN discovery sync failed: {e}"),
                crate::activity::Level::Warning,
            );
        }
    }

    /// After a nudged pull: hand off to Catalog maintenance.
    fn heal_and_request_fill(&self) {
        if let Some(weak) = self.fill_on_nudge.get() {
            if let Some(cache) = weak.upgrade() {
                let _defer = cache.defer_nudge();
                catalog_maintenance::after_peer_pull(&self.journal, &cache);
            }
        }
    }

    /// Is this Peer live right now? Python `_ensure_http_peer_meet`: mTLS pin + one
    /// authenticated Event pull with `limit: 1`. Does **not** ingest — Catalog catch-up is
    /// `syncCatalog` / `pull_from`. Cache fill calls this per Locator; a full Sync here would
    /// stall fill on real bags and surface as `waiting_for_peer` while the Peer is up.
    pub(crate) fn meet(&self, peer_id: Uuid, target: &Target) -> Result<()> {
        let client = PinnedClient::new(
            &self.tls_cert_pem,
            &self.tls_key_pem,
            &target.pinned_cert_pem,
        )
        .map_err(|e| CoreError::Pairing(format!("meet setup failed: {e}")))?;
        let body = json!({
            "cursors": {},
            "limit": 1,
        });
        let response = peer_http::request_pinned(
            &client,
            "POST",
            &format!("{}/api/events/pull", target.url),
            Some(&body),
        )
        .map_err(|e| CoreError::Pairing(format!("mTLS meet failed ({}): {e}", target.url)))?;
        if response.status != 200 {
            let detail = response
                .json()
                .and_then(|v| v.get("detail").and_then(Value::as_str).map(str::to_string))
                .unwrap_or_default();
            return Err(CoreError::Pairing(format!(
                "mTLS meet failed ({}): HTTP {} {detail}",
                target.url, response.status
            )));
        }
        self.remember_head_seq(peer_id, &response);
        Ok(())
    }

    /// `syncCatalog`: one pull per reachable paired Peer. A Peer that cannot be met is
    /// reported (never silently dropped) and does not stop the others. After the pass,
    /// nudge Peers to pull our Events (Python auto-sync parity).
    pub(crate) fn sync_catalog(self: &Arc<Self>) -> Result<Value> {
        let result = {
            let _pass = lock(&self.sync_lock);
            self.pass()?
        };
        self.nudge_peers();
        Ok(result)
    }

    /// One Sync pass; the caller holds `sync_lock`.
    fn pass(&self) -> Result<Value> {
        let mut peers = Vec::new();
        for (id, name, target) in self.targets()? {
            let outcome = target.and_then(|t| self.pull_from(id, &t).map_err(|e| e.to_string()));
            peers.push(match outcome {
                Ok(report) => json!({
                    "id": id.to_string(),
                    "name": name,
                    "ok": true,
                    "applied": report.applied,
                    "buffered": report.buffered,
                    "duplicates": report.duplicates,
                    "ignored": report.ignored,
                }),
                Err(error) => {
                    self.activity.note(
                        format!("auto-sync failed ({name}): {error}"),
                        crate::activity::Level::Warning,
                    );
                    json!({
                        "id": id.to_string(),
                        "name": name,
                        "ok": false,
                        "error": error,
                    })
                }
            });
        }
        Ok(json!({ "ok": true, "peers": peers }))
    }

    /// Best-effort: ask each reachable Peer to run its own pull (`POST /api/sync`). Coalesced
    /// background fan-out so annotate / Sync never block on a blackholed Locator. While
    /// [`Self::defer_nudge`] is active, records a pending nudge instead of fanning out.
    pub(crate) fn nudge_peers(self: &Arc<Self>) {
        if self.nudge_defer_depth.load(Ordering::SeqCst) > 0 {
            self.nudge_deferred.store(true, Ordering::SeqCst);
            return;
        }
        if !self.outbound_nudge_queued.swap(true, Ordering::SeqCst) {
            let this = self.clone();
            let spawned = std::thread::Builder::new()
                .name("tunebag-peer-outbound-nudge".into())
                .spawn(move || {
                    this.outbound_nudge_queued.store(false, Ordering::SeqCst);
                    let _ = this.fanout_nudges();
                });
            if spawned.is_err() {
                self.outbound_nudge_queued.store(false, Ordering::SeqCst);
            }
        }
    }

    fn fanout_nudges(&self) -> Result<()> {
        for (_id, _name, target) in self.targets()? {
            let Ok(target) = target else { continue };
            let client = match PinnedClient::new(&self.tls_cert_pem, &self.tls_key_pem, &target.pinned_cert_pem)
            {
                Ok(c) => c,
                Err(_) => continue,
            };
            let _ = peer_http::request_pinned(
                &client,
                "POST",
                &format!("{}/api/sync", target.url),
                None,
            );
        }
        Ok(())
    }

    /// Best-effort: ask trusted Peers to pause local playback (`POST /api/player/yield`).
    /// Fire-and-forget with single-flight + coalesce so blackholed Peers never stall Play.
    pub(crate) fn request_peers_yield(self: &Arc<Self>) {
        self.yield_pending.store(true, Ordering::SeqCst);
        if self.outbound_yield_in_progress.swap(true, Ordering::SeqCst) {
            return;
        }
        let this = self.clone();
        let spawned = std::thread::Builder::new()
            .name("tunebag-peer-yield".into())
            .spawn(move || {
                loop {
                    while this.yield_pending.swap(false, Ordering::SeqCst) {
                        let _ = this.fanout_yields();
                    }
                    this.outbound_yield_in_progress.store(false, Ordering::SeqCst);
                    // Race: a caller may have set pending after our last drain but while
                    // still observing in_progress — reclaim and run again if so.
                    if this.yield_pending.load(Ordering::SeqCst)
                        && !this.outbound_yield_in_progress.swap(true, Ordering::SeqCst)
                    {
                        continue;
                    }
                    break;
                }
            });
        if spawned.is_err() {
            self.outbound_yield_in_progress.store(false, Ordering::SeqCst);
        }
    }

    fn fanout_yields(&self) -> Result<()> {
        for (_id, name, target) in self.targets()? {
            let Ok(target) = target else { continue };
            let client = match PinnedClient::new(&self.tls_cert_pem, &self.tls_key_pem, &target.pinned_cert_pem)
            {
                Ok(c) => c,
                Err(e) => {
                    self.activity.note(
                        format!("peer yield failed ({name}): {e}"),
                        crate::activity::Level::Warning,
                    );
                    continue;
                }
            };
            let url = format!("{}/api/player/yield", target.url.trim_end_matches('/'));
            match peer_http::request_pinned(&client, "POST", &url, None) {
                Ok(resp) if resp.status == 200 => {}
                Ok(resp) => {
                    self.activity.note(
                        format!("peer yield failed ({url}): HTTP {}", resp.status),
                        crate::activity::Level::Warning,
                    );
                }
                Err(e) => {
                    self.activity.note(
                        format!("peer yield failed ({url}): {e}"),
                        crate::activity::Level::Warning,
                    );
                }
            }
        }
        notice::flush();
        Ok(())
    }

    // --- server ------------------------------------------------------------------------------

    /// Paired Peer whose Device TLS pin is the presented cert (Python `require_trusted_peer_cert`).
    pub(crate) fn trusted_peer(&self, req: &Request) -> std::result::Result<Uuid, Response> {
        let Some(fingerprint) = req.peer_fingerprint.as_deref() else {
            return Err(Response::detail(401, "client certificate required"));
        };
        let journal = lock(&self.journal);
        let state = journal.state();
        state
            .devices
            .values()
            .filter(|d| Some(d.id) != state.local_device_id)
            .find(|d| d.tls_cert_fingerprint.as_deref() == Some(fingerprint))
            .map(|d| d.id)
            .ok_or_else(|| Response::detail(401, "untrusted client certificate"))
    }

    /// Routes owned here; `None` for anything else (pairing, health).
    pub(crate) fn route(self: &Arc<Self>, req: &Request) -> Option<Response> {
        let (method, run): (&str, fn(&Arc<Self>, &Request) -> Response) =
            match req.path.trim_end_matches('/') {
                "/api/events" => ("GET", Self::serve_events),
                "/api/events/pull" => ("POST", Self::serve_events_pull),
                "/api/sync" => ("POST", Self::serve_nudge),
                "/api/player/yield" => ("POST", Self::serve_yield),
                "/api/player/playhead" => ("GET", Self::serve_playhead),
                "/api/player/pause" => ("POST", Self::serve_pause),
                "/api/player/play" => ("POST", Self::serve_play),
                "/api/player/mark_played" => ("POST", Self::serve_mark_played),
                "/api/player/skip" => ("POST", Self::serve_skip),
                _ => return None,
            };
        if req.method != method {
            return Some(Response::detail(405, "Method Not Allowed"));
        }
        if let Err(denied) = self.trusted_peer(req) {
            return Some(denied);
        }
        Some(run(self, req))
    }

    /// Short-timeout player RPC to one trusted Peer (`peerPlayhead` / `peerPause` / `peerPlay` /
    /// `peerMarkPlayed` / `peerSkip`).
    pub(crate) fn peer_player_rpc(
        &self,
        device_id: Uuid,
        method: &str,
        path: &str,
        body: Option<&Value>,
    ) -> Result<Value> {
        self.peer_player_rpc_within(peer_http::FAST_PLAYER_TIMEOUT, device_id, method, path, body)
    }

    /// [`PeerSync::peer_player_rpc`] with a caller-chosen timeout.
    pub(crate) fn peer_player_rpc_within(
        &self,
        timeout: Duration,
        device_id: Uuid,
        method: &str,
        path: &str,
        body: Option<&Value>,
    ) -> Result<Value> {
        let (name, target) = self
            .targets()?
            .into_iter()
            .find(|(id, _, _)| *id == device_id)
            .map(|(_, name, target)| (name, target))
            .ok_or_else(|| CoreError::Refused(format!("no locator for peer {device_id}")))?;
        let target = target.map_err(CoreError::Refused)?;
        let client = PinnedClient::new(&self.tls_cert_pem, &self.tls_key_pem, &target.pinned_cert_pem)
            .map_err(|e| CoreError::Pairing(format!("peer player ({name}): {e}")))?;
        let url = format!("{}{}", target.url.trim_end_matches('/'), path);
        let response = peer_http::request_pinned_fast(&client, method, &url, body, timeout).map_err(|e| {
            CoreError::Pairing(format!("peer player ({url}): {e}"))
        })?;
        if response.status != 200 {
            let detail = response
                .json()
                .and_then(|v| v.get("detail").and_then(Value::as_str).map(str::to_string))
                .unwrap_or_default();
            return Err(CoreError::Pairing(format!(
                "peer player ({url}): HTTP {} {detail}",
                response.status
            )));
        }
        response
            .json()
            .ok_or_else(|| CoreError::Pairing(format!("peer player ({url}): response was not JSON")))
    }

    fn serve_events(self: &Arc<Self>, _req: &Request) -> Response {
        let journal = lock(&self.journal);
        let head_seq = journal.local_wm();
        match journal.event_wires_after_cursors(&Default::default(), None, None) {
            Ok((wires, _)) => ndjson_raw(&wires, false, head_seq),
            Err(e) => Response::detail(500, &e.to_string()),
        }
    }

    fn serve_events_pull(self: &Arc<Self>, req: &Request) -> Response {
        let (cursors, limit) = match parse_pull_body(&req.body) {
            Ok(parsed) => parsed,
            Err(e) => return Response::detail(422, &e.to_string()),
        };
        let journal = lock(&self.journal);
        let head_seq = journal.local_wm();
        match journal.event_wires_after_cursors(
            &cursors,
            limit,
            Some(EVENT_PULL_MAX_BYTES),
        ) {
            Ok((wires, truncated)) => ndjson_raw(&wires, truncated, head_seq),
            Err(e) => Response::detail(500, &e.to_string()),
        }
    }

    /// Peer nudge ("I have new Events, pull"): run our own pull in the background so the
    /// Peer's short HTTP timeout never hangs on our fan-out, then kick Cache fill (Python
    /// `peer_sync` parity). Nudges coalesce.
    fn serve_nudge(self: &Arc<Self>, _req: &Request) -> Response {
        if !self.nudge_queued.swap(true, Ordering::SeqCst) {
            let this = self.clone();
            let spawned = std::thread::Builder::new().name("tunebag-peer-nudge".into()).spawn(move || {
                let _pass = lock(&this.sync_lock);
                this.nudge_queued.store(false, Ordering::SeqCst);
                let _ = this.pass();
                // Remote Played / Sequence fillup / Explore hours may have left us with a
                // Sequence but an empty Assignment: heal like Python PEER_INGEST, then fill.
                this.heal_and_request_fill();
                notice::flush();
            });
            if spawned.is_err() {
                self.nudge_queued.store(false, Ordering::SeqCst);
                return Response::detail(503, "could not start sync");
            }
        }
        Response::json(200, &json!({ "ok": true }))
    }

    /// Peer takeover: pause only if this Device is currently playing (Python `/api/player/yield`).
    fn serve_yield(self: &Arc<Self>, _req: &Request) -> Response {
        match self.with_peer_listen(|listen| {
            let yielded = listen.yield_playback()?;
            Ok(json!({ "ok": true, "yielded": yielded, "playing": listen.pb.playing }))
        }) {
            Ok(Some(body)) => {
                notice::flush();
                Response::json(200, &body)
            }
            Ok(None) => Response::json(200, &json!({ "ok": true, "yielded": false, "playing": false })),
            Err(e) => Response::detail(500, &e.to_string()),
        }
    }

    /// Live playhead for a remote seekbar (decode clock; not an Event).
    fn serve_playhead(self: &Arc<Self>, _req: &Request) -> Response {
        match self.with_peer_listen(|listen| {
            let state = listen.j.state();
            let mix_id = listen.pb.current.or(state.current_release_id);
            let position = if listen.pb.playing {
                listen.pb.position
            } else {
                mix_id
                    .and_then(|id| state.playheads.get(&id))
                    .map(|h| h.position_seconds)
                    .unwrap_or(listen.pb.position)
            };
            Ok(json!({
                "mix_id": mix_id.map(|id| id.to_string()),
                "position_seconds": position,
                "playing": listen.pb.playing,
                "listening_mode": mode_wire(state.listening_mode),
            }))
        }) {
            Ok(Some(body)) => Response::json(200, &body),
            Ok(None) => {
                let journal = lock(&self.journal);
                let state = journal.state();
                Response::json(
                    200,
                    &json!({
                        "mix_id": state.current_release_id.map(|id| id.to_string()),
                        "position_seconds": 0.0,
                        "playing": false,
                        "listening_mode": mode_wire(state.listening_mode),
                    }),
                )
            }
            Err(e) => Response::detail(500, &e.to_string()),
        }
    }

    /// Remote Pause: same as local `pause` (publishes mesh `paused`).
    fn serve_pause(self: &Arc<Self>, _req: &Request) -> Response {
        match self.with_held_peer_listen(|listen| {
            listen.pause(None)?;
            Ok(json!({
                "ok": true,
                "playing": listen.pb.playing,
                "listening_mode": mode_wire(listen.j.state().listening_mode),
            }))
        }) {
            Ok(Some(body)) => {
                notice::flush();
                Response::json(200, &body)
            }
            Ok(None) => Response::detail(503, "playback not ready"),
            Err(e) => Response::detail(500, &e.to_string()),
        }
    }

    /// Remote Play: same as local `resumeListening` (paused mesh Current only; yields Peers).
    fn serve_play(self: &Arc<Self>, _req: &Request) -> Response {
        let resume = TakeoverVerb::ResumeListening;
        let source = match self.with_held_peer_listen(|listen| resume.plan(listen)) {
            Ok(source) => source.flatten(),
            Err(e) => return Response::detail(500, &e.to_string()),
        };
        // Our caller waits at most one player timeout, so the nested ask gets less.
        let takeover = takeover::fetch(self, source, SERVE_PLAY_TAKEOVER_TIMEOUT);
        match self.with_held_peer_listen(|listen| {
            let resumed = resume.commit(listen, takeover.as_ref())?;
            Ok(json!({
                "ok": true,
                "mixId": resumed["mixId"],
                "playing": true,
                "listening_mode": mode_wire(listen.j.state().listening_mode),
            }))
        }) {
            Ok(Some(body)) => {
                notice::flush();
                Response::json(200, &body)
            }
            Ok(None) => Response::detail(503, "playback not ready"),
            Err(e) => Response::detail(500, &e.to_string()),
        }
    }

    /// Remote Mark played: retire Current as Played + settle next on this Device.
    fn serve_mark_played(self: &Arc<Self>, _req: &Request) -> Response {
        match self.with_held_peer_listen(|listen| {
            let advanced = listen.mark_played_and_continue(None)?;
            Ok(json!({
                "ok": true,
                "mixId": advanced.current.map(|id| id.to_string()),
                "retiredMixId": advanced.retired.to_string(),
                "playing": advanced.playing,
                "listening_mode": mode_wire(listen.j.state().listening_mode),
            }))
        }) {
            Ok(Some(body)) => {
                notice::flush();
                Response::json(200, &body)
            }
            Ok(None) => Response::detail(503, "playback not ready"),
            Err(e) => Response::detail(500, &e.to_string()),
        }
    }

    /// Remote Skip: sticky Skipped + settle next on this Device (hard skip only).
    fn serve_skip(self: &Arc<Self>, _req: &Request) -> Response {
        match self.with_held_peer_listen(|listen| {
            let advanced = listen.skip(None)?;
            Ok(json!({
                "ok": true,
                "mixId": advanced.current.map(|id| id.to_string()),
                "retiredMixId": advanced.retired.to_string(),
                "playing": advanced.playing,
                "listening_mode": mode_wire(listen.j.state().listening_mode),
            }))
        }) {
            Ok(Some(body)) => {
                notice::flush();
                Response::json(200, &body)
            }
            Ok(None) => Response::detail(503, "playback not ready"),
            Err(e) => Response::detail(500, &e.to_string()),
        }
    }

    /// Playback + CacheFill for the listener thread, or `None` when wiring is not ready.
    fn listen_wiring(&self) -> Option<(Arc<Mutex<Playback>>, Arc<CacheFill>)> {
        let playback = self.playback_for_yield.get()?.upgrade()?;
        let fill = self.fill_on_nudge.get()?.upgrade()?;
        Some((playback, fill))
    }

    /// [`with_locked_listen`] (same lock order and Journal hold as `invoke`) for Peer verbs.
    fn with_held_peer_listen<R>(
        self: &Arc<Self>,
        f: impl FnOnce(&mut Listen<'_>) -> Result<R>,
    ) -> Result<Option<R>> {
        let Some((playback, fill)) = self.listen_wiring() else {
            return Ok(None);
        };
        with_locked_listen(&self.journal, &playback, &fill, None, f).map(Some)
    }

    /// Journal + Playback + CacheFill as [`Listen`] without a Journal hold (playhead, yield).
    fn with_peer_listen<R>(
        self: &Arc<Self>,
        f: impl FnOnce(&mut Listen<'_>) -> Result<R>,
    ) -> Result<Option<R>> {
        let Some((playback, fill)) = self.listen_wiring() else {
            return Ok(None);
        };
        let cache = fill.release_cache().clone();
        // Lock order: Journal, then Playback (same as `with_listen`).
        let mut journal = lock(&self.journal);
        let mut pb = lock(&playback);
        let mut listen = Listen {
            j: &mut journal,
            pb: &mut pb,
            cache: &cache,
            fill: &fill,
            deferred: None,
        };
        f(&mut listen).map(Some)
    }
}

fn ndjson_raw(wires: &[String], truncated: bool, head_seq: i64) -> Response {
    let mut body = String::new();
    for line in wires {
        body.push_str(line);
        body.push('\n');
    }
    let mut response = Response::ndjson(body);
    if truncated {
        response.headers.push((TRUNCATED_HEADER, "true".into()));
    }
    response
        .headers
        .push((HEAD_SEQ_HEADER, head_seq.to_string()));
    response
}

fn parse_pull_body(body: &[u8]) -> Result<(std::collections::BTreeMap<String, i64>, Option<usize>)> {
    if body.is_empty() {
        return Ok((Default::default(), None));
    }
    let value: Value = serde_json::from_slice(body)
        .map_err(|_| CoreError::Pairing("request body must be a JSON object".into()))?;
    let cursors = match value.get("cursors") {
        None => Default::default(),
        Some(cursors) => serde_json::from_value(cursors.clone())
            .map_err(|_| CoreError::Pairing("cursors must map device id to seq".into()))?,
    };
    let limit = match value.get("limit") {
        None | Some(Value::Null) => None,
        Some(v) => {
            let n = v
                .as_u64()
                .ok_or_else(|| CoreError::Pairing("limit must be a positive integer".into()))?;
            if n == 0 {
                return Err(CoreError::Pairing("limit must be a positive integer".into()));
            }
            Some(n as usize)
        }
    };
    Ok((cursors, limit))
}

/// Python `_parse_events_ndjson` (also the legacy `{"events": [...]}` shape).
fn parse_ndjson(body: &[u8]) -> Result<Vec<Event>> {
    let text = String::from_utf8_lossy(body);
    let text = text.trim();
    if text.is_empty() {
        return Ok(Vec::new());
    }
    if text.starts_with('{') {
        if let Ok(Value::Object(map)) = serde_json::from_str::<Value>(text) {
            if let Some(Value::Array(items)) = map.get("events") {
                return items.iter().map(|item| Event::from_wire_json(&item.to_string())).collect();
            }
        }
    }
    text.lines()
        .map(str::trim)
        .filter(|line| !line.is_empty())
        .map(Event::from_wire_json)
        .collect()
}
