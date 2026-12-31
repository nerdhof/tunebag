//! Unreachable Peer locators must not stall host invokes (Android cellular / no peer).
//! `peersSnapshot` and `cacheSupplyHeadline` used to call mTLS meet inline (~10s timeout).
//! Live-peer HEAD probes must not hold Journal either (Activity / play host invokes).
//! `refreshDiscovery` / headline meets off the invoke thread: see `discovery_host_lane`.

use std::net::TcpListener;
use std::sync::Mutex;
use std::time::{Duration, Instant};

use serde_json::json;
use tunebag_core::{CoreSession, EventType};

static ENV_LOCK: Mutex<()> = Mutex::new(());

fn loopback() -> (std::sync::MutexGuard<'static, ()>, tempfile::TempDir, CoreSession) {
    let guard = ENV_LOCK.lock().unwrap_or_else(|p| p.into_inner());
    std::env::set_var("TUNEBAG_PEER_BIND", "127.0.0.1");
    std::env::set_var("TUNEBAG_PEER_HOST", "127.0.0.1");
    std::env::remove_var("TUNEBAG_PEER_PORT");
    std::env::remove_var("TUNEBAG_TEST_PEER_PROBE_DELAY_MS");
    let dir = tempfile::tempdir().unwrap();
    let session = CoreSession::start("phone", dir.path().to_path_buf(), true).unwrap();
    (guard, dir, session)
}

fn start_named(name: &str) -> (tempfile::TempDir, CoreSession) {
    let dir = tempfile::tempdir().unwrap();
    let session = CoreSession::start(name, dir.path().to_path_buf(), true).unwrap();
    (dir, session)
}

fn ad_of(session: &mut CoreSession) -> serde_json::Value {
    session
        .invoke("discoveryAdvertisement", &json!({}))
        .expect("discoveryAdvertisement")
}

/// One browse, waited out: the discovery pass runs off the invoke thread.
fn browse(session: &mut CoreSession, ads: Vec<serde_json::Value>) -> serde_json::Value {
    session
        .invoke("refreshDiscovery", &json!({ "ads": ads }))
        .expect("refreshDiscovery");
    let deadline = std::time::Instant::now() + std::time::Duration::from_secs(30);
    loop {
        let snap = session.invoke("peersSnapshot", &json!({})).expect("peersSnapshot");
        if snap["discovering"] == json!(false) {
            return snap;
        }
        assert!(std::time::Instant::now() < deadline, "discovery did not finish");
        std::thread::sleep(std::time::Duration::from_millis(5));
    }
}

/// Listening TCP that never accepts → connect succeeds, TLS read hangs until IO_TIMEOUT.
fn stall_listener() -> (TcpListener, u16) {
    let listener = TcpListener::bind("127.0.0.1:0").expect("bind stall");
    let port = listener.local_addr().unwrap().port();
    (listener, port)
}

fn pair_with_stalled_locator(phone: &mut CoreSession, cand: &serde_json::Value, port: u16) {
    let device_id = cand["device_id"].as_str().expect("candidate device_id");
    phone
        .append_local(
            EventType::DevicePaired,
            json!({
                "id": device_id,
                "name": cand["name"],
                "public_key_pem": cand["public_key_pem"],
                "priority": cand["priority"],
                "tls_cert_pem": cand["tls_cert_pem"],
                "tls_cert_fingerprint": cand["tls_cert_fingerprint"],
            }),
        )
        .unwrap();
    phone
        .invoke(
            "rememberPeerLocator",
            &json!({
                "deviceId": device_id,
                "url": format!("https://127.0.0.1:{port}"),
            }),
        )
        .unwrap();
}

fn phone_with_stalled_peer() -> (
    std::sync::MutexGuard<'static, ()>,
    tempfile::TempDir,
    tempfile::TempDir,
    CoreSession,
    TcpListener,
) {
    let (guard, phone_dir, mut phone) = loopback();
    let (laptop_dir, mut laptop) = start_named("laptop");
    let laptop_ad = ad_of(&mut laptop);
    let found = browse(&mut phone, vec![laptop_ad]);
    let cand = found["candidates"][0].clone();
    let (stall, port) = stall_listener();
    pair_with_stalled_locator(&mut phone, &cand, port);
    (guard, phone_dir, laptop_dir, phone, stall)
}

/// Paired with a real live Peer (meet + HEAD succeed). Keeps `laptop` alive for the listener.
fn phone_with_live_peer() -> (
    std::sync::MutexGuard<'static, ()>,
    tempfile::TempDir,
    tempfile::TempDir,
    CoreSession,
    CoreSession,
) {
    let (guard, phone_dir, mut phone) = loopback();
    let (laptop_dir, mut laptop) = start_named("laptop");
    let laptop_ad = ad_of(&mut laptop);
    let locator = laptop_ad["locator"]
        .as_str()
        .expect("laptop locator")
        .to_string();
    let found = browse(&mut phone, vec![laptop_ad]);
    let cand = found["candidates"][0].clone();
    let device_id = cand["device_id"].as_str().expect("candidate device_id");
    phone
        .append_local(
            EventType::DevicePaired,
            json!({
                "id": device_id,
                "name": cand["name"],
                "public_key_pem": cand["public_key_pem"],
                "priority": cand["priority"],
                "tls_cert_pem": cand["tls_cert_pem"],
                "tls_cert_fingerprint": cand["tls_cert_fingerprint"],
            }),
        )
        .unwrap();
    phone
        .invoke(
            "rememberPeerLocator",
            &json!({
                "deviceId": device_id,
                "url": locator,
            }),
        )
        .unwrap();
    (guard, phone_dir, laptop_dir, phone, laptop)
}

fn seed_missing_assignment(phone: &mut CoreSession) {
    let me = phone.device_id.clone();
    let artist = uuid::Uuid::new_v4();
    let mix = uuid::Uuid::new_v4();
    let intent = uuid::Uuid::new_v4();
    phone
        .append_local(
            EventType::ArtistAdded,
            json!({
                "id": artist.to_string(),
                "platform": "soundcloud",
                "platform_id": "a1",
                "name": "DJ",
                "url": "https://example.com/dj",
            }),
        )
        .unwrap();
    phone
        .append_local(
            EventType::MixAdded,
            json!({
                "id": mix.to_string(),
                "artist_id": artist.to_string(),
                "platform": "soundcloud",
                "platform_id": "m1",
                "title": "Set",
                "url": "https://example.com/m1",
                "duration_seconds": 100,
            }),
        )
        .unwrap();
    phone
        .append_local(
            EventType::IntentUpserted,
            json!({
                "id": intent.to_string(),
                "name": "Listen",
                "seed": 1,
                "device_hours": [{ "device_id": me, "budget_seconds": 100 }],
            }),
        )
        .unwrap();
    phone
        .append_local(
            EventType::SequenceBuilt,
            json!({
                "intent_id": intent.to_string(),
                "entries": [{ "mix_id": mix.to_string(), "position": 0, "bucket": "unrated" }],
            }),
        )
        .unwrap();
    phone
        .append_local(
            EventType::AssignmentSet,
            json!({
                "intent_id": intent.to_string(),
                "device_id": me,
                "mix_ids": [mix.to_string()],
                "budget_seconds": 100,
            }),
        )
        .unwrap();
}

#[test]
fn peers_snapshot_returns_fast_with_unreachable_peer() {
    let (_g, _phone_dir, _laptop_dir, mut phone, _stall) = phone_with_stalled_peer();

    let started = Instant::now();
    let snap = phone.invoke("peersSnapshot", &json!({})).unwrap();
    assert!(
        started.elapsed() < Duration::from_secs(1),
        "peersSnapshot must not meet unreachable peers inline (took {:?})",
        started.elapsed()
    );
    let peers = snap["peers"].as_array().unwrap();
    assert_eq!(peers.len(), 1);
    assert_eq!(peers[0]["status"], json!("offline"));
}

#[test]
fn cache_supply_headline_returns_fast_when_ready_with_unreachable_peer() {
    let (_g, _phone_dir, _laptop_dir, mut phone, _stall) = phone_with_stalled_peer();

    // Explore seeded, nothing pending → ready; must not probe peers first (Python order).
    let started = Instant::now();
    let headline = phone.invoke("cacheSupplyHeadline", &json!({})).unwrap();
    assert!(
        started.elapsed() < Duration::from_secs(1),
        "cacheSupplyHeadline must not meet before empty/ready (took {:?})",
        started.elapsed()
    );
    assert_eq!(headline["kind"], json!("ready"));
}

#[test]
fn events_page_stays_fast_while_fill_meets_unreachable_peer() {
    let (_g, _phone_dir, _laptop_dir, mut phone, _stall) = phone_with_stalled_peer();
    seed_missing_assignment(&mut phone);

    phone.invoke("requestFill", &json!({})).unwrap();
    let fill_deadline = Instant::now() + Duration::from_secs(2);
    loop {
        let snap = phone.invoke("cacheSnapshot", &json!({})).unwrap();
        if snap["fill_in_progress"] == json!(true) {
            break;
        }
        assert!(
            Instant::now() < fill_deadline,
            "fill pass should start (missing assigned mix)"
        );
        std::thread::sleep(Duration::from_millis(5));
    }

    let started = Instant::now();
    let page = phone.invoke("eventsPage", &json!({ "limit": 1 })).unwrap();
    assert!(
        started.elapsed() < Duration::from_secs(1),
        "eventsPage must not wait on Journal held across meet (took {:?})",
        started.elapsed()
    );
    assert!(page.get("entries").is_some());
}

#[test]
fn events_page_stays_fast_while_fill_probes_live_peer() {
    let (_g, _phone_dir, _laptop_dir, mut phone, _laptop) = phone_with_live_peer();
    seed_missing_assignment(&mut phone);
    // Slow HEAD: if Journal were held across probe, eventsPage would stall ~3s+.
    std::env::set_var("TUNEBAG_TEST_PEER_PROBE_DELAY_MS", "3000");

    phone.invoke("requestFill", &json!({})).unwrap();
    let fill_deadline = Instant::now() + Duration::from_secs(5);
    loop {
        let snap = phone.invoke("cacheSnapshot", &json!({})).unwrap();
        if snap["fill_in_progress"] == json!(true) {
            break;
        }
        assert!(
            Instant::now() < fill_deadline,
            "fill pass should start (missing assigned mix, live peer)"
        );
        std::thread::sleep(Duration::from_millis(5));
    }

    let started = Instant::now();
    let page = phone.invoke("eventsPage", &json!({ "limit": 1 })).unwrap();
    assert!(
        started.elapsed() < Duration::from_secs(1),
        "eventsPage must not wait on Journal held across peer HEAD (took {:?})",
        started.elapsed()
    );
    assert!(page.get("entries").is_some());
}
