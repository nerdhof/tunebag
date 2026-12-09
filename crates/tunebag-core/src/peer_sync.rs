//! Peer meet (mTLS, ADR-0011) and Event Sync, both directions.
//!
//! * **Client** (`syncCatalog`): for every paired Peer with a Locator hint, POST
//!   `/api/events/pull` with this Device's per-author cursors over mTLS pinned to the Peer's
//!   Device cert, then ingest the NDJSON Events (dedupe, verify, project). The authenticated
//!   pull *is* the meet gate (Python `_ensure_http_peer_meet` posts the same route); a failed
//!   handshake or a non-200 means no meet and nothing is ingested. A 404 falls back to
//!   `GET /api/events` like Python `_http_fetch_events`.
//! * **Server** (routes on the Peer listener): `GET /api/events`, `POST /api/events/pull`
//!   and the `POST /api/sync` nudge, all behind the pinned-client-cert gate
//!   (Python `require_trusted_peer_cert`: 401 unless the presented cert is a paired Peer's pin).
//!
//! Discovery in this slice is the **Locator** path: pairing records where the Peer was
//! reached (`locator_hints`), and a Rust guest advertises its own listener URL so the Peer
//! can reach back. mDNS browse / advertise is not ported.
//!
//! Locking: `journal` is only held for short reads / the final ingest, never across network
//! I/O. `sync_lock` serializes whole Sync passes.

use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, MutexGuard};

use serde_json::{json, Value};
use uuid::Uuid;

use crate::catalog::{CoreError, Result};
use crate::event::Event;
use crate::journal::{IngestReport, Journal};
use crate::notice;
use crate::peer_http::{self, PinnedClient, Request, Response};

fn lock<T>(m: &Mutex<T>) -> MutexGuard<'_, T> {
    m.lock().unwrap_or_else(|poisoned| poisoned.into_inner())
}

/// One Peer to meet: paired, pinned, with a Locator.
pub(crate) struct Target {
    pub(crate) url: String,
    pub(crate) pinned_cert_pem: String,
}

pub(crate) struct PeerSync {
    journal: Arc<Mutex<Journal>>,
    tls_cert_pem: String,
    tls_key_pem: String,
    sync_lock: Mutex<()>,
    /// A nudge-triggered pass is waiting for `sync_lock` (further nudges coalesce into it).
    nudge_queued: AtomicBool,
}

impl PeerSync {
    pub(crate) fn new(journal: Arc<Mutex<Journal>>, tls_cert_pem: String, tls_key_pem: String) -> Arc<Self> {
        Arc::new(Self {
            journal,
            tls_cert_pem,
            tls_key_pem,
            sync_lock: Mutex::new(()),
            nudge_queued: AtomicBool::new(false),
        })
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

    /// Peer meet: the authenticated Event pull (the gate), returning the Peer's new Events.
    fn fetch_events(&self, target: &Target) -> Result<Vec<Event>> {
        let cursors = lock(&self.journal).author_cursors()?;
        let client = PinnedClient::new(&self.tls_cert_pem, &self.tls_key_pem, &target.pinned_cert_pem)
            .map_err(|e| CoreError::Pairing(format!("meet setup failed: {e}")))?;
        let call = |method: &str, path: &str, body: Option<&Value>| {
            peer_http::request_pinned(&client, method, &format!("{}{path}", target.url), body)
                .map_err(|e| CoreError::Pairing(format!("mTLS meet failed ({}): {e}", target.url)))
        };
        let mut response = call("POST", "/api/events/pull", Some(&json!({ "cursors": cursors })))?;
        if response.status == 404 {
            response = call("GET", "/api/events", None)?;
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
        parse_ndjson(&response.body)
    }

    fn pull_from(&self, target: &Target) -> Result<IngestReport> {
        let events = self.fetch_events(target)?;
        lock(&self.journal).ingest_events(events)
    }

    /// Is this Peer live? Same gate as Sync (mTLS pinned pull). What it returns is ingested,
    /// so meeting a Peer never throws its Events away; an ingest problem is not a meet failure.
    pub(crate) fn meet(&self, target: &Target) -> Result<()> {
        let events = self.fetch_events(target)?;
        let _ = lock(&self.journal).ingest_events(events);
        Ok(())
    }

    /// `syncCatalog`: one pull per reachable paired Peer. A Peer that cannot be met is
    /// reported (never silently dropped) and does not stop the others.
    pub(crate) fn sync_catalog(&self) -> Result<Value> {
        let _pass = lock(&self.sync_lock);
        self.pass()
    }

    /// One Sync pass; the caller holds `sync_lock`.
    fn pass(&self) -> Result<Value> {
        let mut peers = Vec::new();
        for (id, name, target) in self.targets()? {
            let outcome = target.and_then(|t| self.pull_from(&t).map_err(|e| e.to_string()));
            peers.push(match outcome {
                Ok(report) => json!({
                    "id": id.to_string(),
                    "name": name,
                    "ok": true,
                    "applied": report.applied,
                    "buffered": report.buffered,
                    "duplicates": report.duplicates,
                }),
                Err(error) => json!({
                    "id": id.to_string(),
                    "name": name,
                    "ok": false,
                    "error": error,
                }),
            });
        }
        Ok(json!({ "ok": true, "peers": peers }))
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

    fn serve_events(self: &Arc<Self>, _req: &Request) -> Response {
        match lock(&self.journal).events_after_cursors(&Default::default()) {
            Ok(events) => ndjson(&events),
            Err(e) => Response::detail(500, &e.to_string()),
        }
    }

    fn serve_events_pull(self: &Arc<Self>, req: &Request) -> Response {
        let cursors = match parse_cursors(&req.body) {
            Ok(c) => c,
            Err(e) => return Response::detail(422, &e.to_string()),
        };
        match lock(&self.journal).events_after_cursors(&cursors) {
            Ok(events) => ndjson(&events),
            Err(e) => Response::detail(500, &e.to_string()),
        }
    }

    /// Peer nudge ("I have new Events, pull"): run our own pull in the background so the
    /// Peer's short HTTP timeout never hangs on our fan-out. Nudges coalesce.
    fn serve_nudge(self: &Arc<Self>, _req: &Request) -> Response {
        if !self.nudge_queued.swap(true, Ordering::SeqCst) {
            let this = self.clone();
            let spawned = std::thread::Builder::new().name("tunebag-peer-nudge".into()).spawn(move || {
                let _pass = lock(&this.sync_lock);
                this.nudge_queued.store(false, Ordering::SeqCst);
                let _ = this.pass();
                notice::flush();
            });
            if spawned.is_err() {
                self.nudge_queued.store(false, Ordering::SeqCst);
                return Response::detail(503, "could not start sync");
            }
        }
        Response::json(200, &json!({ "ok": true }))
    }
}

fn ndjson(events: &[Event]) -> Response {
    let mut body = String::new();
    for event in events {
        match event.to_wire_json() {
            Ok(line) => {
                body.push_str(&line);
                body.push('\n');
            }
            Err(e) => return Response::detail(500, &e.to_string()),
        }
    }
    Response::ndjson(body)
}

fn parse_cursors(body: &[u8]) -> Result<std::collections::BTreeMap<String, i64>> {
    let value: Value = serde_json::from_slice(body)
        .map_err(|_| CoreError::Pairing("request body must be a JSON object".into()))?;
    match value.get("cursors") {
        None => Ok(Default::default()),
        Some(cursors) => serde_json::from_value(cursors.clone())
            .map_err(|_| CoreError::Pairing("cursors must map device id to seq".into())),
    }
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
