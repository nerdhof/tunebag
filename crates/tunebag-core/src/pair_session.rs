//! Ephemeral pairing session (PIN / QR offer, join, SAS confirm) and the Peer listener that
//! serves the host side. Port of Python `DeviceAgent`'s `*_pairing_session` / `receive_pair_*`
//! / `_trust_payload`, wire-compatible with `web.create_peer_app`'s pairing routes so a Rust
//! Shell and a Python Device pair in either direction.
//!
//! The session is **ephemeral** (never persisted). Trust is the replicated `device_paired`
//! Event appended through the shared [`Journal`] once both humans confirmed.
//!
//! Locking: `session` is taken before `journal` (trust append), never the other way around,
//! and no network I/O happens under `session`.
//!
//! Discovery (`refreshDiscovery` with ads) runs on its own `tunebag-discovery` thread: every
//! core invoke shares one host thread, so Peer HTTP there would queue Play behind it.

use std::collections::BTreeMap;
use std::net::{IpAddr, Ipv4Addr, SocketAddr, UdpSocket};
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::path::Path;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use serde_json::{json, Value};
use uuid::Uuid;

use crate::activity::ActivityLog;
use crate::bag;
use crate::cache_fill::CacheFill;
use crate::catalog::{CoreError, Result};
use crate::event::EventType;
use crate::journal::Journal;
use crate::mutex::lock;
use crate::notice::{self, Section};
use crate::peer_online::PeerOnline;
use crate::pairing::{
    b64_signature, confirm_transcript, ephemeral_pair_offer, fingerprint_from_key, generate_pin,
    join_transcript, normalize_pin, pins_equal, sas_for_session, tls_cert_fingerprint,
    token_urlsafe, verify_signature, TlsPins, PIN_MAX_ATTEMPTS, PIN_TTL_SECONDS,
};
use crate::peer_file_serve::PeerFileServe;
use crate::peer_http::{self, PeerServer, Request, Response};
use crate::peer_sync::PeerSync;

/// Python `discovery.SERVICE_TYPE` — TXT/props live on platform NSD, this string is the wire type.
pub(crate) const DISCOVERY_SERVICE_TYPE: &str = "_tunebag._tcp.local.";

fn err<T>(msg: impl Into<String>) -> Result<T> {
    Err(CoreError::Pairing(msg.into()))
}

/// Path-safe display name (Shell `sanitizeDeviceName` parity).
fn sanitize_device_name(raw: &str) -> Option<String> {
    let safe = raw
        .trim()
        .replace('/', "_")
        .replace('\\', "_")
        .replace('\0', "_");
    if safe.is_empty() {
        None
    } else {
        Some(safe)
    }
}

fn mark_session() {
    notice::mark(&[Section::PairingSession]);
}

// --- listener configuration ---------------------------------------------------------------

/// Where the Peer listener binds and which host the offer advertises. Host-level config
/// (network, not Catalog), with an optional bag-persisted port so Locators survive restart.
///
/// * `TUNEBAG_PEER_BIND`: bind address (default `0.0.0.0`)
/// * `TUNEBAG_PEER_PORT`: port override when set (including `0` = OS-assigned each start).
///   When unset, reuse `meta.peer_listen_port` from the bag if present, else `0`.
/// * `TUNEBAG_PEER_HOST`: host put in the offer URL (default: the LAN address of the route
///   to the internet, else the bind address, else `127.0.0.1`)
#[derive(Clone, Debug)]
pub struct PeerListenConfig {
    pub bind: IpAddr,
    pub port: u16,
    pub advertise_host: Option<String>,
}

impl PeerListenConfig {
    /// Env bind/host plus port from env (if set) or the bag's last Peer-listener port.
    pub fn from_env_and_bag(data_dir: &Path) -> Result<Self> {
        let bind = std::env::var("TUNEBAG_PEER_BIND")
            .ok()
            .and_then(|v| v.parse().ok())
            .unwrap_or(IpAddr::V4(Ipv4Addr::UNSPECIFIED));
        let port = match std::env::var("TUNEBAG_PEER_PORT") {
            Ok(v) => v.parse().unwrap_or(0),
            Err(_) => bag::load_peer_listen_port(data_dir)?.unwrap_or(0),
        };
        let advertise_host = std::env::var("TUNEBAG_PEER_HOST").ok().filter(|v| !v.is_empty());
        Ok(Self {
            bind,
            port,
            advertise_host,
        })
    }

    fn advertised_host(&self) -> String {
        // Re-read env each call so WLAN / operator overrides refresh without rebinding.
        if let Ok(host) = std::env::var("TUNEBAG_PEER_HOST") {
            let host = host.trim();
            if !host.is_empty() {
                return host.to_string();
            }
        }
        if let Some(host) = &self.advertise_host {
            return host.clone();
        }
        if !self.bind.is_unspecified() {
            return self.bind.to_string();
        }
        // Connecting a UDP socket sends nothing; it only picks the outbound interface.
        UdpSocket::bind("0.0.0.0:0")
            .and_then(|s| s.connect("192.0.2.1:9").map(|_| s))
            .and_then(|s| s.local_addr())
            .map(|a| a.ip().to_string())
            .unwrap_or_else(|_| "127.0.0.1".to_string())
    }
}

fn format_advertised_host(host: String) -> String {
    if host.contains(':') && !host.starts_with('[') {
        format!("[{host}]")
    } else {
        host
    }
}

// --- session state ------------------------------------------------------------------------

#[derive(Clone, Copy, PartialEq, Eq)]
enum Role {
    Host,
    Guest,
}

impl Role {
    fn as_str(self) -> &'static str {
        match self {
            Role::Host => "host",
            Role::Guest => "guest",
        }
    }
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum State {
    Waiting,
    PendingConfirm,
    Complete,
    Cancelled,
}

impl State {
    fn as_str(self) -> &'static str {
        match self {
            State::Waiting => "waiting",
            State::PendingConfirm => "pending_confirm",
            State::Complete => "complete",
            State::Cancelled => "cancelled",
        }
    }

    fn is_open(self) -> bool {
        !matches!(self, State::Complete | State::Cancelled)
    }
}

struct Session {
    generation: u64,
    role: Role,
    session_id: String,
    pin: String,
    expires_at: Instant,
    state: State,
    attempts: u32,
    host_confirmed: bool,
    guest_confirmed: bool,
    /// Host view: the joined guest's pairing payload.
    guest_payload: Option<Value>,
    /// Guest view: the host's pairing payload (with `url` = where we reached it).
    host_payload: Option<Value>,
    host_device_id: Option<String>,
    host_url: Option<String>,
    sas: Option<String>,
    peer_name: Option<String>,
}

impl Session {
    fn expired(&self) -> bool {
        Instant::now() > self.expires_at
    }
}

/// A pairing payload that passed Python `_trust_payload`'s checks.
struct ValidPeer {
    id: Uuid,
    name: String,
    public_key_pem: String,
    priority: i64,
    tls_cert_pem: String,
    tls_fingerprint: String,
    claimed_tls_fingerprint: Option<String>,
    url: Option<String>,
}

impl ValidPeer {
    fn parse(payload: &Value) -> Result<Self> {
        if payload.get("v").and_then(Value::as_i64) != Some(1) {
            return err("unsupported pairing payload version");
        }
        let text = |key: &str| payload.get(key).and_then(Value::as_str);
        let Some(name) = text("name") else {
            return err("pairing payload missing name");
        };
        let Some(public_key_pem) = text("public_key_pem") else {
            return err("pairing payload missing public_key_pem");
        };
        let Some(raw_id) = text("device_id") else {
            return err("pairing payload missing device_id");
        };
        let id = Uuid::parse_str(raw_id)
            .map_err(|_| CoreError::Pairing("pairing payload has an invalid device_id".into()))?;
        let Some(expected) = fingerprint_from_key(public_key_pem) else {
            return err("pairing payload public key is not an Ed25519 key");
        };
        let claimed = text("fingerprint").or_else(|| text("short_code"));
        if claimed.is_some_and(|c| !c.is_empty() && c.to_uppercase() != expected) {
            return err("fingerprint does not match public key");
        }
        let Some(tls_cert_pem) = text("tls_cert_pem").filter(|s| !s.is_empty()) else {
            return err("pairing payload missing Device TLS cert");
        };
        let tls_fingerprint = tls_cert_fingerprint(tls_cert_pem)?;
        let claimed_tls = text("tls_cert_fingerprint").filter(|s| !s.is_empty());
        if claimed_tls.is_some_and(|c| c != tls_fingerprint) {
            return err("tls_cert_fingerprint does not match tls_cert_pem");
        }
        Ok(Self {
            id,
            name: name.to_string(),
            public_key_pem: public_key_pem.to_string(),
            priority: payload.get("priority").and_then(Value::as_i64).unwrap_or(100),
            tls_cert_pem: tls_cert_pem.to_string(),
            tls_fingerprint,
            claimed_tls_fingerprint: claimed_tls.map(str::to_string),
            url: text("url").filter(|s| !s.is_empty()).map(str::to_string),
        })
    }
}

struct Identity {
    device_id: Uuid,
    /// Display name; Mutex so `renameDevice` can update ads without restarting the hub.
    name: Mutex<String>,
    public_key_pem: String,
    tls_cert_pem: String,
    tls_key_pem: String,
    tls_fingerprint: String,
}

pub(crate) struct Peer {
    pub id: Uuid,
    pub name: String,
}

impl Peer {
    fn json(&self) -> Value {
        json!({ "id": self.id.to_string(), "name": self.name })
    }
}

// --- the hub ------------------------------------------------------------------------------

/// Single-flight state of the background discovery pass.
#[derive(Default)]
struct Discovery {
    running: bool,
    /// Ads waiting for a pass; a browse that lands mid-pass replaces them (latest wins).
    queued: Option<Vec<Value>>,
}

pub(crate) struct PairingHub {
    journal: Arc<Mutex<Journal>>,
    data_dir: std::path::PathBuf,
    identity: Identity,
    config: PeerListenConfig,
    session: Mutex<Option<Session>>,
    listener: Mutex<Option<PeerServer>>,
    sync: Arc<PeerSync>,
    cache: Arc<CacheFill>,
    peer_online: Arc<PeerOnline>,
    files: PeerFileServe,
    activity: Arc<ActivityLog>,
    base_url: Mutex<Option<String>>,
    /// Unknown LAN ads (Python `_pair_candidates`), keyed by Locator. Not Event-log.
    pair_candidates: Mutex<BTreeMap<String, Value>>,
    discovery: Mutex<Discovery>,
    generation: AtomicU64,
    epoch: Instant,
}

impl PairingHub {
    pub(crate) fn new(
        journal: Arc<Mutex<Journal>>,
        data_dir: &Path,
        config: PeerListenConfig,
    ) -> Result<Arc<Self>> {
        let (tls_cert_pem, tls_key_pem) = bag::load_device_tls(data_dir)?;
        let identity = {
            let j = lock(&journal);
            Identity {
                device_id: j.local_id(),
                name: Mutex::new(j.local_name().to_string()),
                public_key_pem: j.local_public_pem().to_string(),
                tls_fingerprint: tls_cert_fingerprint(&tls_cert_pem)?,
                tls_cert_pem,
                tls_key_pem,
            }
        };
        let activity = Arc::new(ActivityLog::new());
        let sync = PeerSync::new(
            journal.clone(),
            identity.tls_cert_pem.clone(),
            identity.tls_key_pem.clone(),
            activity.clone(),
        );
        let peer_online = PeerOnline::new(journal.clone(), sync.clone());
        let cache = CacheFill::new(
            journal.clone(),
            sync.clone(),
            peer_online.clone(),
            data_dir,
            activity.clone(),
        );
        let files = PeerFileServe::new(journal.clone(), sync.clone(), cache.release_cache().clone());
        Ok(Arc::new(Self {
            journal,
            data_dir: data_dir.to_path_buf(),
            sync,
            cache,
            peer_online,
            files,
            activity,
            identity,
            config,
            session: Mutex::new(None),
            listener: Mutex::new(None),
            base_url: Mutex::new(None),
            pair_candidates: Mutex::new(BTreeMap::new()),
            discovery: Mutex::new(Discovery::default()),
            generation: AtomicU64::new(0),
            epoch: Instant::now(),
        }))
    }

    /// Peer meet + Event Sync (client side and the listener's Event routes).
    pub(crate) fn sync(&self) -> &Arc<PeerSync> {
        &self.sync
    }

    /// Live-Peer truth.
    pub(crate) fn peer_online(&self) -> &Arc<PeerOnline> {
        &self.peer_online
    }

    /// Peer Cache fill (and the listener's `POST /api/fill` route).
    pub(crate) fn cache(&self) -> &Arc<CacheFill> {
        &self.cache
    }

    /// Operational Activity notes (Shell Activity merge + `activitySnapshot`).
    pub(crate) fn activity(&self) -> &Arc<ActivityLog> {
        &self.activity
    }

    /// Stop the Peer listener (session end). In-flight requests finish on their own threads.
    pub(crate) fn shutdown(&self) {
        self.sync.close();
        let server = lock(&self.listener).take();
        *lock(&self.base_url) = None;
        lock(&self.pair_candidates).clear();
        drop(server);
        // Give a discovery pass that is writing a moment to land; one still waiting on a
        // Peer sees the closed sync and writes nothing when it wakes.
        let deadline = Instant::now() + Duration::from_secs(2);
        while lock(&self.discovery).running && Instant::now() < deadline {
            std::thread::sleep(Duration::from_millis(10));
        }
        self.cache.shutdown();
    }

    fn own_locator(&self) -> Option<String> {
        lock(&self.base_url)
            .as_ref()
            .map(|u| u.trim_end_matches('/').to_string())
    }

    /// Refresh the advertised host in `base_url` from the current outbound interface
    /// (or `TUNEBAG_PEER_HOST`) while keeping the already-bound Peer listener port.
    fn refresh_own_locator_host(&self) {
        let port = {
            let listener = lock(&self.listener);
            match listener.as_ref() {
                Some(server) => server.local_addr().port(),
                None => return,
            }
        };
        let host = format_advertised_host(self.config.advertised_host());
        *lock(&self.base_url) = Some(format!("https://{host}:{port}"));
    }

    fn pairing_open(&self) -> bool {
        lock(&self.session)
            .as_ref()
            .is_some_and(|s| s.state.is_open() && !s.expired())
    }

    fn display_name(&self) -> String {
        lock(&self.identity.name).clone()
    }

    /// TXT/props native NSD should advertise (Python `LanAdvertisement` + service type).
    pub(crate) fn discovery_advertisement(&self) -> Value {
        self.refresh_own_locator_host();
        let fingerprint = fingerprint_from_key(&self.identity.public_key_pem).unwrap_or_default();
        json!({
            "serviceType": DISCOVERY_SERVICE_TYPE,
            "name": self.display_name(),
            "fingerprint": fingerprint,
            "short_code": fingerprint,
            "locator": self.own_locator().unwrap_or_default(),
            "pairing": self.pairing_open(),
        })
    }

    pub(crate) fn peers_snapshot(&self) -> Value {
        // Read first: `false` then guarantees the finished pass's writes are all visible below.
        let discovering = lock(&self.discovery).running;
        let cursors = lock(&self.journal).author_cursors().unwrap_or_default();
        let mut snap = crate::catalog::CatalogView::new(lock(&self.journal)).peers_snapshot();
        let candidates: Vec<Value> = lock(&self.pair_candidates).values().cloned().collect();
        snap["candidates"] = Value::Array(candidates);
        snap["discovering"] = json!(discovering);
        let local_id = self.identity.device_id.to_string();
        let local_seq = cursors.get(&local_id).copied().unwrap_or(0);
        snap["localDevice"] = json!({
            "id": local_id,
            "name": self.display_name(),
            "seq": local_seq,
        });
        // Reachability from the last meet (Peer-online) — never meet inline on the host queue
        // (unreachable LAN Locators on cellular used to stall playablePath / Activity).
        let live_ids = self.peer_online.live_ids();
        let tips = self.sync.peer_head_seqs();
        if let Some(peers) = snap.get_mut("peers").and_then(Value::as_array_mut) {
            for peer in peers {
                let locator = peer
                    .get("locator")
                    .and_then(Value::as_str)
                    .unwrap_or("")
                    .trim();
                let id = peer
                    .get("id")
                    .and_then(Value::as_str)
                    .and_then(|s| Uuid::parse_str(s).ok());
                let status = if locator.is_empty() {
                    "no_locator"
                } else if id.is_some_and(|u| live_ids.contains(&u)) {
                    "online"
                } else {
                    "offline"
                };
                peer["status"] = json!(status);
                let received = id
                    .map(|u| cursors.get(&u.to_string()).copied().unwrap_or(0))
                    .unwrap_or(0);
                peer["receivedSeq"] = json!(received);
                if let Some(tip) = id.and_then(|u| tips.get(&u).copied()) {
                    peer["tipSeq"] = json!(tip);
                }
            }
        }
        snap
    }

    /// Queue a native browse pass (`ads`) for the background discovery pass and return
    /// `peersSnapshot` at once: no Peer HTTP on the host invoke thread. `discovering` stays
    /// true until the pass lands, which the `peers` section notice reports.
    /// Missing `ads` is a snapshot-only read (invoke-matrix / hub paint).
    pub(crate) fn refresh_discovery(self: &Arc<Self>, args: &Value) -> Result<Value> {
        if let Some(ads) = args.get("ads").and_then(Value::as_array) {
            self.queue_discovery(ads.clone())?;
        }
        Ok(self.peers_snapshot())
    }

    fn queue_discovery(self: &Arc<Self>, ads: Vec<Value>) -> Result<()> {
        let mut discovery = lock(&self.discovery);
        discovery.queued = Some(ads);
        if !discovery.running {
            let this = self.clone();
            // The runner blocks on `discovery` until this call returns.
            std::thread::Builder::new()
                .name("tunebag-discovery".into())
                .spawn(move || this.run_discovery())?;
            discovery.running = true;
        }
        Ok(())
    }

    fn run_discovery(&self) {
        loop {
            let ads = {
                let mut discovery = lock(&self.discovery);
                match discovery.queued.take() {
                    Some(ads) if !self.sync.is_closed() => ads,
                    _ => {
                        discovery.running = false;
                        break;
                    }
                }
            };
            // A panic must not leave `running` stuck: nothing would ever discover again.
            let failure = match catch_unwind(AssertUnwindSafe(|| self.discovery_pass(&ads))) {
                Ok(Ok(())) => None,
                Ok(Err(e)) => Some(format!("LAN discovery failed: {e}")),
                Err(_) => Some("LAN discovery failed: panic".to_string()),
            };
            if let Some(failure) = failure {
                self.activity.note(failure, crate::activity::Level::Warning);
            }
        }
        notice::mark(&[Section::Peers]);
        notice::flush();
    }

    /// Re-probe meet after the browse so Online/Offline is not sticky after a WLAN change
    /// (plain `peersSnapshot` only reads the last probe).
    fn discovery_pass(&self, ads: &[Value]) -> Result<()> {
        self.process_browse(ads)?;
        if !self.sync.is_closed() {
            self.peer_online.refresh();
        }
        Ok(())
    }

    fn process_browse(&self, ads: &[Value]) -> Result<()> {
        let self_loc = self.own_locator();
        for ad in ads {
            // Deliver what the previous ad changed before the next one's Peer HTTP.
            notice::flush();
            let locator = ad
                .get("locator")
                .and_then(Value::as_str)
                .unwrap_or("")
                .trim()
                .trim_end_matches('/')
                .to_string();
            if locator.is_empty() {
                continue;
            }
            if self_loc.as_deref() == Some(locator.as_str()) {
                continue;
            }
            let payload = match http_json("GET", &format!("{locator}/api/pairing"), None) {
                Ok(v) => v,
                Err(_) => continue,
            };
            if self.sync.is_closed() {
                break;
            }
            let Some(public_key_pem) = payload
                .get("public_key_pem")
                .and_then(Value::as_str)
                .filter(|s| !s.is_empty())
            else {
                continue;
            };
            let trusted = {
                let journal = lock(&self.journal);
                journal
                    .state()
                    .devices
                    .values()
                    .find(|d| {
                        Some(d.id) != journal.state().local_device_id
                            && d.public_key_pem == public_key_pem
                    })
                    .map(|d| (d.id, d.tls_cert_pem.clone()))
            };
            if let Some((peer_id, tls_pem)) = trusted {
                lock(&self.journal).remember_locator(peer_id, &locator)?;
                lock(&self.pair_candidates).retain(|_, v| {
                    v.get("public_key_pem").and_then(Value::as_str) != Some(public_key_pem)
                });
                notice::mark(&[Section::Peers]);
                // Meet is mTLS with the pinned Device cert (ADR-0011). A trusted key
                // with no stored cert still keeps the Locator; it cannot be met until re-pair.
                if let Some(pem) = tls_pem.filter(|s| !s.is_empty()) {
                    self.sync.follow_discovered(peer_id, &locator, &pem);
                }
                continue;
            }
            let fingerprint = payload
                .get("fingerprint")
                .and_then(Value::as_str)
                .filter(|s| !s.is_empty())
                .or_else(|| payload.get("short_code").and_then(Value::as_str).filter(|s| !s.is_empty()))
                .or_else(|| ad.get("fingerprint").and_then(Value::as_str).filter(|s| !s.is_empty()))
                .or_else(|| ad.get("short_code").and_then(Value::as_str))
                .unwrap_or("")
                .to_string();
            let pairing = ad.get("pairing").and_then(Value::as_bool).unwrap_or(false);
            let candidate = json!({
                "name": payload.get("name").and_then(Value::as_str).filter(|s| !s.is_empty()).unwrap_or_else(|| {
                    ad.get("name").and_then(Value::as_str).unwrap_or("Device")
                }),
                "fingerprint": fingerprint,
                "short_code": fingerprint,
                "locator": locator,
                "pairing": pairing,
                "public_key_pem": public_key_pem,
                "device_id": payload.get("device_id"),
                "priority": payload.get("priority"),
                "tls_cert_pem": payload.get("tls_cert_pem"),
                "tls_cert_fingerprint": payload.get("tls_cert_fingerprint"),
            });
            let mut cands = lock(&self.pair_candidates);
            if cands.get(&locator) != Some(&candidate) {
                cands.insert(locator, candidate);
                notice::mark(&[Section::Peers]);
            }
        }
        Ok(())
    }

    // --- identity / payloads -------------------------------------------------------------

    /// Python `DeviceAgent.pairing_payload` (also `GET /api/pairing`).
    fn pairing_payload(&self) -> Value {
        let fingerprint = fingerprint_from_key(&self.identity.public_key_pem).unwrap_or_default();
        let mut payload = json!({
            "v": 1,
            "name": self.display_name(),
            "public_key_pem": self.identity.public_key_pem,
            "fingerprint": fingerprint,
            "short_code": fingerprint,
            "device_id": self.identity.device_id.to_string(),
            "priority": lock(&self.journal).local_priority(),
            "tls_cert_pem": self.identity.tls_cert_pem,
            "tls_cert_fingerprint": self.identity.tls_fingerprint,
        });
        if let Some(url) = lock(&self.base_url).clone() {
            payload["url"] = json!(url);
        }
        payload
    }

    fn sign(&self, message: &[u8]) -> String {
        b64_signature(&lock(&self.journal).sign_detached(message))
    }

    fn new_session(&self, role: Role, session_id: String, pin: String, expires_at: Instant) -> Session {
        Session {
            generation: self.generation.fetch_add(1, Ordering::SeqCst) + 1,
            role,
            session_id,
            pin,
            expires_at,
            state: State::Waiting,
            attempts: 0,
            host_confirmed: false,
            guest_confirmed: false,
            guest_payload: None,
            host_payload: None,
            host_device_id: None,
            host_url: None,
            sas: None,
            peer_name: None,
        }
    }

    /// Push a `pairing_session` notice when the ephemeral TTL elapses (Python's expiry timer).
    fn arm_expiry(self: &Arc<Self>, generation: u64, expires_at: Instant) {
        let weak = Arc::downgrade(self);
        let _ = std::thread::Builder::new()
            .name("tunebag-pair-expiry".into())
            .spawn(move || {
                let wake = expires_at + Duration::from_millis(50);
                while let Some(left) = wake.checked_duration_since(Instant::now()) {
                    std::thread::sleep(left.min(Duration::from_secs(5)));
                    if weak.strong_count() == 0 {
                        return;
                    }
                }
                let Some(hub) = weak.upgrade() else { return };
                {
                    let mut slot = lock(&hub.session);
                    if let Some(s) = slot.as_mut() {
                        if s.generation == generation && s.state.is_open() && s.expired() {
                            s.state = State::Cancelled;
                            mark_session();
                        }
                    }
                }
                drop(hub);
                notice::flush();
            });
    }

    // --- status ----------------------------------------------------------------------------

    fn status_of(&self, slot: &mut Option<Session>, include_pin: bool) -> Value {
        let Some(s) = slot.as_mut() else {
            return json!({ "active": false });
        };
        if s.expired() && s.state.is_open() {
            s.state = State::Cancelled;
            mark_session();
        }
        let peer_device_id = match s.role {
            Role::Host => s
                .guest_payload
                .as_ref()
                .and_then(|p| p.get("device_id"))
                .cloned()
                .unwrap_or(Value::Null),
            Role::Guest => s.host_device_id.clone().map_or(Value::Null, Value::from),
        };
        let mut out = json!({
            "active": s.state.is_open(),
            "role": s.role.as_str(),
            "session_id": s.session_id,
            "state": s.state.as_str(),
            "expires_at_monotonic": s.expires_at.duration_since(self.epoch).as_secs_f64(),
            "host_confirmed": s.host_confirmed,
            "guest_confirmed": s.guest_confirmed,
            "sas": s.sas,
            "peer_name": s.peer_name,
            "peer_device_id": peer_device_id,
        });
        if include_pin
            && s.role == Role::Host
            && matches!(s.state, State::Waiting | State::PendingConfirm)
        {
            out["pin"] = json!(s.pin);
            if let Some(url) = lock(&self.base_url).as_deref() {
                out["offer"] = ephemeral_pair_offer(url, &s.session_id, &s.pin);
            }
        }
        out
    }

    pub(crate) fn status(&self, include_pin: bool) -> Value {
        let mut slot = lock(&self.session);
        self.status_of(&mut slot, include_pin)
    }

    // --- host: open a session --------------------------------------------------------------

    /// Bind the Peer listener (idempotent). Called on Device start and again before pairing
    /// so Locators stay reachable without waiting for `pairSessionStart`.
    pub(crate) fn ensure_listener(self: &Arc<Self>) -> Result<()> {
        let mut listener = lock(&self.listener);
        if listener.is_some() {
            return Ok(());
        }
        let tls = peer_http::server_config(&self.identity.tls_cert_pem, &self.identity.tls_key_pem)
            .map_err(|e| CoreError::Pairing(format!("peer listener TLS: {e}")))?;
        let weak = Arc::downgrade(self);
        let handler = Arc::new(move |req: &Request| match weak.upgrade() {
            Some(hub) => hub.handle_request(req),
            None => Response::detail(503, "Device core stopped"),
        });
        let preferred = SocketAddr::new(self.config.bind, self.config.port);
        let server = match PeerServer::start(preferred, tls.clone(), handler.clone()) {
            Ok(s) => s,
            Err(first) if self.config.port != 0 => {
                // Stale preferred port (crash leftover / other process) — take OS port and persist it.
                let fallback = SocketAddr::new(self.config.bind, 0);
                PeerServer::start(fallback, tls, handler).map_err(|second| {
                    CoreError::Pairing(format!(
                        "peer listener failed to bind {preferred} ({first}); fallback {fallback}: {second}"
                    ))
                })?
            }
            Err(e) => {
                return Err(CoreError::Pairing(format!(
                    "peer listener failed to bind {preferred}: {e}"
                )));
            }
        };
        let port = server.local_addr().port();
        bag::save_peer_listen_port(&self.data_dir, port)?;
        let host = format_advertised_host(self.config.advertised_host());
        *lock(&self.base_url) = Some(format!("https://{host}:{port}"));
        *listener = Some(server);
        Ok(())
    }

    pub(crate) fn start(self: &Arc<Self>) -> Result<Value> {
        self.ensure_listener()?;
        let expires_at = Instant::now() + Duration::from_secs_f64(PIN_TTL_SECONDS);
        let mut slot = lock(&self.session);
        let session = self.new_session(Role::Host, token_urlsafe(), generate_pin(), expires_at);
        let generation = session.generation;
        *slot = Some(session);
        self.arm_expiry(generation, expires_at);
        mark_session();
        Ok(self.status_of(&mut slot, true))
    }

    pub(crate) fn cancel(&self) -> Value {
        let (host_url, session_id) = {
            let slot = lock(&self.session);
            match slot.as_ref() {
                None => return json!({ "active": false, "state": "cancelled" }),
                Some(s) if s.role == Role::Guest => (s.host_url.clone(), s.session_id.clone()),
                Some(_) => (None, String::new()),
            }
        };
        if let Some(url) = host_url {
            // Best effort: the host's own TTL burns the session if this fails.
            let _ = http_json(
                "POST",
                &format!("{url}/api/pair/session/cancel"),
                Some(&json!({ "session_id": session_id })),
            );
        }
        let mut slot = lock(&self.session);
        if let Some(s) = slot.as_mut() {
            s.state = State::Cancelled;
        }
        mark_session();
        self.status_of(&mut slot, false)
    }

    // --- guest: join -----------------------------------------------------------------------

    pub(crate) fn join(
        self: &Arc<Self>,
        pin: &str,
        peer_url: Option<&str>,
        session_id: Option<&str>,
    ) -> Result<Value> {
        let pin = normalize_pin(pin);
        if pin.is_empty() {
            return err("pin required");
        }
        let Some(peer_url) = peer_url.map(|u| u.trim_end_matches('/')).filter(|u| !u.is_empty())
        else {
            return err("peer_url required");
        };
        // Listen before advertising our payload so the host can store our Locator and meet us
        // back for Sync. Best effort: a Shell with no usable listener still joins.
        let _ = self.ensure_listener();
        let host_payload = http_json("GET", &format!("{peer_url}/api/pairing"), None)?;
        let host = ValidPeer::parse(&host_payload)?;
        let session_id = match session_id.filter(|s| !s.is_empty()) {
            Some(sid) => sid.to_string(),
            None => http_json("GET", &format!("{peer_url}/api/pair/session"), None)?
                .get("session_id")
                .and_then(Value::as_str)
                .map(str::to_string)
                .ok_or_else(|| CoreError::Pairing("host has no active pairing session".into()))?,
        };

        let nonce = token_urlsafe();
        let transcript = join_transcript(
            &session_id,
            &pin,
            &host.public_key_pem,
            &self.identity.public_key_pem,
            &nonce,
            TlsPins {
                host: host.claimed_tls_fingerprint.as_deref(),
                guest: Some(&self.identity.tls_fingerprint),
            },
        )?;
        let sas = sas_for_session(&session_id, &host.public_key_pem, &self.identity.public_key_pem)?;
        let result = http_json(
            "POST",
            &format!("{peer_url}/api/pair/session/join"),
            Some(&json!({
                "session_id": session_id,
                "pin": pin,
                "nonce": nonce,
                "signature": self.sign(&transcript),
                "payload": self.pairing_payload(),
            })),
        )?;
        if result.get("sas").and_then(Value::as_str).is_some_and(|remote| remote != sas) {
            return err("host SAS does not match: do not confirm");
        }

        let expires_at = Instant::now() + Duration::from_secs_f64(PIN_TTL_SECONDS);
        let mut session = self.new_session(Role::Guest, session_id, pin, expires_at);
        session.state = State::PendingConfirm;
        session.sas = Some(sas);
        session.peer_name = Some(host.name.clone());
        let mut stored = host_payload;
        stored["url"] = json!(peer_url);
        session.host_payload = Some(stored);
        session.host_device_id = Some(host.id.to_string());
        session.host_url = Some(peer_url.to_string());
        let generation = session.generation;

        let mut slot = lock(&self.session);
        *slot = Some(session);
        self.arm_expiry(generation, expires_at);
        mark_session();
        Ok(self.status_of(&mut slot, false))
    }

    // --- confirm / refresh (local verbs) ---------------------------------------------------

    /// `DeviceCoreApi.confirm_pairing_session`.
    pub(crate) fn confirm(&self) -> Result<Value> {
        let mut peer = self.confirm_inner()?;
        if peer.is_none() {
            peer = self.refresh_inner()?;
        }
        if peer.is_some() {
            // New trust: ask the Peer to pull our DEVICE_PAIRED (+ any prior Catalog).
            self.sync.nudge_peers();
        }
        let session = self.status(false);
        let state = session["state"].as_str().unwrap_or("").to_string();
        Ok(json!({
            "ok": true,
            "complete": state == "complete",
            "waiting": peer.is_none() && state == "pending_confirm",
            "peer": peer.map(|p| p.json()),
            "session": session,
        }))
    }

    /// `DeviceCoreApi.refresh_pairing_session_trust`.
    pub(crate) fn refresh(&self) -> Result<Value> {
        let peer = self.refresh_inner()?;
        if peer.is_some() {
            self.sync.nudge_peers();
        }
        let session = self.status(false);
        Ok(json!({
            "ok": true,
            "complete": session["state"] == "complete",
            "peer": peer.map(|p| p.json()),
            "session": session,
        }))
    }

    fn confirm_inner(&self) -> Result<Option<Peer>> {
        enum Next {
            Refresh,
            Host,
            Guest {
                generation: u64,
                session_id: String,
                host_payload: Value,
                host_url: String,
            },
        }
        let next = {
            let mut slot = lock(&self.session);
            let Some(s) = slot.as_mut() else {
                return err("no active pairing session");
            };
            if s.expired() && s.state != State::Complete {
                s.state = State::Cancelled;
                mark_session();
                return err("pairing session expired");
            }
            match (s.state, s.role) {
                (State::Complete, _) => Next::Refresh,
                (State::PendingConfirm, Role::Host) => Next::Host,
                (State::PendingConfirm, Role::Guest) => Next::Guest {
                    generation: s.generation,
                    session_id: s.session_id.clone(),
                    host_payload: s.host_payload.clone().ok_or_else(|| {
                        CoreError::Pairing("missing host payload".into())
                    })?,
                    host_url: s
                        .host_url
                        .clone()
                        .ok_or_else(|| CoreError::Pairing("missing host url".into()))?,
                },
                _ => return err("pairing session is not ready to confirm"),
            }
        };
        match next {
            Next::Refresh => self.refresh_inner(),
            Next::Host => self.confirm_as_host(),
            Next::Guest {
                generation,
                session_id,
                host_payload,
                host_url,
            } => self.confirm_as_guest(generation, &session_id, &host_payload, &host_url),
        }
    }

    fn confirm_as_host(&self) -> Result<Option<Peer>> {
        let mut slot = lock(&self.session);
        let Some(s) = slot.as_mut() else {
            return err("no active pairing session");
        };
        if s.guest_payload.is_none() {
            return err("no guest bound to session");
        }
        s.host_confirmed = true;
        mark_session();
        if !s.guest_confirmed {
            return Ok(None);
        }
        self.finalize_host(s).map(Some)
    }

    fn confirm_as_guest(
        &self,
        generation: u64,
        session_id: &str,
        host_payload: &Value,
        host_url: &str,
    ) -> Result<Option<Peer>> {
        let host = ValidPeer::parse(host_payload)?;
        let transcript = confirm_transcript(
            session_id,
            &host.public_key_pem,
            &self.identity.public_key_pem,
            "guest",
            TlsPins {
                host: host.claimed_tls_fingerprint.as_deref(),
                guest: Some(&self.identity.tls_fingerprint),
            },
        )?;
        let result = http_json(
            "POST",
            &format!("{host_url}/api/pair/session/confirm"),
            Some(&json!({ "session_id": session_id, "signature": self.sign(&transcript) })),
        )?;

        let mut slot = lock(&self.session);
        let Some(s) = slot.as_mut().filter(|s| s.generation == generation) else {
            return err("pairing session changed during confirm");
        };
        s.guest_confirmed = true;
        if result.get("complete").and_then(Value::as_bool) != Some(true) {
            mark_session();
            return Ok(None);
        }
        // The host's identity must be the one we joined (and compared SAS for).
        let mut remote_host = result
            .get("host_payload")
            .filter(|p| p.is_object())
            .cloned()
            .unwrap_or_else(|| host_payload.clone());
        let remote = ValidPeer::parse(&remote_host)?;
        if remote.id != host.id
            || remote.public_key_pem != host.public_key_pem
            || remote.tls_cert_pem != host.tls_cert_pem
        {
            return err("host identity changed during pairing");
        }
        if remote_host.get("url").is_none() {
            remote_host["url"] = json!(host_url);
        }
        let peer = self.trust_payload(&remote_host)?;
        s.state = State::Complete;
        s.host_confirmed = true;
        mark_session();
        Ok(Some(peer))
    }

    fn refresh_inner(&self) -> Result<Option<Peer>> {
        enum Next {
            Nothing,
            TrustNow(Value),
            Poll {
                generation: u64,
                host_payload: Value,
                host_url: String,
            },
        }
        let next = {
            let slot = lock(&self.session);
            match slot.as_ref() {
                Some(s) if s.role == Role::Guest => match (&s.host_payload, &s.host_url, s.state) {
                    (Some(host_payload), _, State::Complete) => Next::TrustNow(host_payload.clone()),
                    (Some(host_payload), Some(host_url), State::PendingConfirm) => Next::Poll {
                        generation: s.generation,
                        host_payload: host_payload.clone(),
                        host_url: host_url.clone(),
                    },
                    _ => Next::Nothing,
                },
                _ => Next::Nothing,
            }
        };
        let (generation, host_payload, host_url) = match next {
            Next::Nothing => return Ok(None),
            Next::TrustNow(host_payload) => return self.trust_payload(&host_payload).map(Some),
            Next::Poll {
                generation,
                host_payload,
                host_url,
            } => (generation, host_payload, host_url),
        };
        let remote = http_json("GET", &format!("{host_url}/api/pair/session"), None)?;
        if remote.get("state").and_then(Value::as_str) != Some("complete") {
            return Ok(None);
        }
        {
            let mut slot = lock(&self.session);
            let Some(s) = slot.as_mut().filter(|s| s.generation == generation) else {
                return Ok(None);
            };
            s.state = State::Complete;
            s.host_confirmed = true;
            s.guest_confirmed = true;
            mark_session();
        }
        self.trust_payload(&host_payload).map(Some)
    }

    // --- trust (`device_paired` Event) -----------------------------------------------------

    /// Python `_trust_payload`: append `device_paired` (once) and remember the Locator.
    fn trust_payload(&self, payload: &Value) -> Result<Peer> {
        let peer = ValidPeer::parse(payload)?;
        let mut journal = lock(&self.journal);
        let existing = journal
            .state()
            .devices
            .get(&peer.id)
            .or_else(|| {
                journal
                    .state()
                    .devices
                    .values()
                    .find(|d| d.public_key_pem == peer.public_key_pem)
            })
            .cloned();
        if let Some(pinned) = existing.as_ref().and_then(|d| d.tls_cert_fingerprint.as_deref()) {
            if pinned != peer.tls_fingerprint {
                return err("peer Device TLS cert does not match pinned fingerprint; re-pair required");
            }
        }
        let trusted = match existing.filter(|d| d.tls_cert_fingerprint.is_some()) {
            Some(device) => Peer {
                id: device.id,
                name: device.name,
            },
            None => {
                // New trust, or upgrading a pre-TLS Peer with a TOFU pin.
                journal.append_local(
                    EventType::DevicePaired,
                    json!({
                        "id": peer.id.to_string(),
                        "name": peer.name,
                        "public_key_pem": peer.public_key_pem,
                        "priority": peer.priority,
                        "tls_cert_fingerprint": peer.tls_fingerprint,
                        "tls_cert_pem": peer.tls_cert_pem,
                    }),
                )?;
                Peer {
                    id: peer.id,
                    name: peer.name.clone(),
                }
            }
        };
        if let Some(url) = &peer.url {
            journal.remember_locator(trusted.id, url)?;
        }
        Ok(trusted)
    }

    // --- host: requests from the guest -----------------------------------------------------

    fn require_host_session<'a>(slot: &'a mut Option<Session>, session_id: Option<&str>) -> Result<&'a mut Session> {
        let Some(s) = slot.as_mut().filter(|s| s.role == Role::Host) else {
            return err("no host pairing session");
        };
        if session_id != Some(s.session_id.as_str()) {
            return err("session_id mismatch");
        }
        if s.state == State::Cancelled {
            return err("pairing session cancelled");
        }
        if s.expired() && s.state != State::Complete {
            s.state = State::Cancelled;
            mark_session();
            return err("pairing session expired");
        }
        Ok(s)
    }

    pub(crate) fn receive_join(&self, body: &Value) -> Result<Value> {
        let mut slot = lock(&self.session);
        let s = Self::require_host_session(&mut slot, body.get("session_id").and_then(Value::as_str))?;
        if s.state != State::Waiting {
            return err("pairing session is not accepting joins");
        }
        let pin = body.get("pin").and_then(Value::as_str).unwrap_or("");
        if !pins_equal(pin, &s.pin) {
            s.attempts += 1;
            if s.attempts >= PIN_MAX_ATTEMPTS {
                s.state = State::Cancelled;
                mark_session();
                return err("too many PIN attempts");
            }
            return err("invalid PIN");
        }
        let Some(guest_payload) = body.get("payload").filter(|p| p.is_object()) else {
            return err("join missing guest payload");
        };
        let (Some(nonce), Some(signature)) = (
            body.get("nonce").and_then(Value::as_str),
            body.get("signature").and_then(Value::as_str),
        ) else {
            return err("join missing nonce or signature");
        };
        let guest = ValidPeer::parse(guest_payload)?;
        let transcript = join_transcript(
            &s.session_id,
            &s.pin,
            &self.identity.public_key_pem,
            &guest.public_key_pem,
            nonce,
            TlsPins {
                host: Some(&self.identity.tls_fingerprint),
                guest: guest.claimed_tls_fingerprint.as_deref(),
            },
        )?;
        if !verify_signature(&guest.public_key_pem, signature, &transcript) {
            s.attempts += 1;
            if s.attempts >= PIN_MAX_ATTEMPTS {
                s.state = State::Cancelled;
                mark_session();
            }
            return err("invalid join signature");
        }
        let sas = sas_for_session(&s.session_id, &self.identity.public_key_pem, &guest.public_key_pem)?;
        s.guest_payload = Some(guest_payload.clone());
        s.peer_name = Some(guest.name);
        s.sas = Some(sas.clone());
        s.state = State::PendingConfirm;
        mark_session();
        Ok(json!({ "ok": true, "sas": sas, "peer_name": self.display_name() }))
    }

    pub(crate) fn receive_confirm(&self, body: &Value) -> Result<Value> {
        let mut slot = lock(&self.session);
        let s = Self::require_host_session(&mut slot, body.get("session_id").and_then(Value::as_str))?;
        if !matches!(s.state, State::PendingConfirm | State::Complete) {
            return err("pairing session is not pending confirm");
        }
        let Some(guest_payload) = s.guest_payload.clone() else {
            return err("no guest bound to session");
        };
        let Some(signature) = body.get("signature").and_then(Value::as_str) else {
            return err("confirm missing signature");
        };
        let guest = ValidPeer::parse(&guest_payload)?;
        let transcript = confirm_transcript(
            &s.session_id,
            &self.identity.public_key_pem,
            &guest.public_key_pem,
            "guest",
            TlsPins {
                host: Some(&self.identity.tls_fingerprint),
                guest: guest.claimed_tls_fingerprint.as_deref(),
            },
        )?;
        if !verify_signature(&guest.public_key_pem, signature, &transcript) {
            return err("invalid confirm signature");
        }
        s.guest_confirmed = true;
        let peer = if s.host_confirmed {
            Some(self.finalize_host(s)?)
        } else {
            mark_session();
            None
        };
        let complete = s.state == State::Complete;
        Ok(json!({
            "ok": true,
            "complete": complete,
            "host_payload": if complete { self.pairing_payload() } else { Value::Null },
            "peer": peer.map(|p| p.json()),
        }))
    }

    pub(crate) fn receive_cancel(&self, session_id: Option<&str>) -> Result<Value> {
        let Some(session_id) = session_id.filter(|s| !s.is_empty()) else {
            return err("session_id required");
        };
        let mut slot = lock(&self.session);
        Self::require_host_session(&mut slot, Some(session_id))?.state = State::Cancelled;
        mark_session();
        Ok(self.status_of(&mut slot, false))
    }

    fn finalize_host(&self, s: &mut Session) -> Result<Peer> {
        let guest_payload = s
            .guest_payload
            .clone()
            .ok_or_else(|| CoreError::Pairing("no guest bound to session".into()))?;
        let peer = self.trust_payload(&guest_payload)?;
        s.state = State::Complete;
        mark_session();
        Ok(peer)
    }

    // --- unpair ----------------------------------------------------------------------------

    pub(crate) fn unpair(&self, device_id: Uuid) -> Result<()> {
        if device_id == self.identity.device_id {
            return err("cannot unpair this Device");
        }
        let mut journal = lock(&self.journal);
        journal.append_local(EventType::DeviceUnpaired, json!({ "id": device_id.to_string() }))?;
        journal.forget_locator(device_id)?;
        drop(journal);
        let id = device_id.to_string();
        lock(&self.pair_candidates).retain(|_, v| {
            v.get("device_id").and_then(Value::as_str) != Some(id.as_str())
        });
        Ok(())
    }

    /// Change this Device's display name; appends replicated `device_renamed` (ids/keys untouched).
    pub(crate) fn rename_device(&self, raw_name: &str) -> Result<Value> {
        let name = sanitize_device_name(raw_name)
            .ok_or_else(|| CoreError::Refused("name required".into()))?;
        if name == self.display_name() {
            return Ok(json!({
                "ok": true,
                "unchanged": true,
                "name": name,
                "localDevice": {
                    "id": self.identity.device_id.to_string(),
                    "name": name,
                },
            }));
        }
        {
            let mut journal = lock(&self.journal);
            journal.set_local_name(name.clone());
            journal.append_local(
                EventType::DeviceRenamed,
                json!({
                    "id": self.identity.device_id.to_string(),
                    "name": name,
                }),
            )?;
        }
        *lock(&self.identity.name) = name.clone();
        self.sync.nudge_peers();
        Ok(json!({
            "ok": true,
            "unchanged": false,
            "name": name,
            "localDevice": {
                "id": self.identity.device_id.to_string(),
                "name": name,
            },
        }))
    }

    // --- Peer listener routes --------------------------------------------------------------

    fn handle_request(&self, req: &Request) -> Response {
        if let Some(response) = self.sync.route(req) {
            return response;
        }
        if let Some(response) = self.files.route(req) {
            return response;
        }
        if let Some(response) = self.cache.route(req) {
            return response;
        }
        let route = |method: &str, body: &dyn Fn() -> Result<Value>| -> Response {
            if req.method != method {
                return Response::detail(405, "Method Not Allowed");
            }
            match body() {
                Ok(v) => Response::json(200, &v),
                Err(e) => Response::detail(400, &e.to_string()),
            }
        };
        let json_body = || -> Result<Value> {
            serde_json::from_slice(&req.body)
                .map_err(|_| CoreError::Pairing("request body must be a JSON object".into()))
        };
        match req.path.trim_end_matches('/') {
            "/api/health" => route("GET", &|| {
                Ok(json!({
                    "ok": true,
                    "device": self.display_name(),
                    "device_id": self.identity.device_id.to_string(),
                    "listener": "peer",
                }))
            }),
            "/api/pairing" => route("GET", &|| Ok(self.pairing_payload())),
            // Never `include_pin`: the PIN is shown on the host's own screen, not over the wire.
            "/api/pair/session" => route("GET", &|| Ok(self.status(false))),
            "/api/pair/session/join" => route("POST", &|| self.receive_join(&json_body()?)),
            "/api/pair/session/confirm" => route("POST", &|| self.receive_confirm(&json_body()?)),
            "/api/pair/session/cancel" => route("POST", &|| {
                let body = json_body()?;
                self.receive_cancel(body.get("session_id").and_then(Value::as_str))
            }),
            _ => Response::detail(404, "Not Found"),
        }
    }
}

/// JSON request to a Peer; a 4xx/5xx becomes the host's `detail` text (Python `ValueError`).
fn http_json(method: &str, url: &str, body: Option<&Value>) -> Result<Value> {
    let response = peer_http::request(method, url, body)
        .map_err(|e| CoreError::Pairing(format!("peer request failed ({url}): {e}")))?;
    if response.status >= 400 {
        let detail = response
            .json()
            .and_then(|v| v.get("detail").and_then(Value::as_str).map(str::to_string))
            .unwrap_or_else(|| String::from_utf8_lossy(&response.body).trim().to_string());
        return err(if detail.is_empty() {
            format!("HTTP {}", response.status)
        } else {
            detail
        });
    }
    response
        .json()
        .ok_or_else(|| CoreError::Pairing(format!("peer sent a non-JSON reply ({url})")))
}
