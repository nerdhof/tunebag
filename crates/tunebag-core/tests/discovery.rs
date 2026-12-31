//! LAN discovery at the Device core API seam: native NSD delivers ads;
//! core fetches pairing, splits trusted vs candidates. No multicast here.

use std::sync::Mutex;

use serde_json::{json, Value};
use tunebag_core::CoreSession;

static ENV_LOCK: Mutex<()> = Mutex::new(());

fn loopback() -> (std::sync::MutexGuard<'static, ()>, tempfile::TempDir, CoreSession) {
    let guard = ENV_LOCK.lock().unwrap_or_else(|p| p.into_inner());
    std::env::set_var("TUNEBAG_PEER_BIND", "127.0.0.1");
    std::env::set_var("TUNEBAG_PEER_HOST", "127.0.0.1");
    std::env::remove_var("TUNEBAG_PEER_PORT");
    let dir = tempfile::tempdir().unwrap();
    let session = CoreSession::start("phone", dir.path().to_path_buf(), false).unwrap();
    (guard, dir, session)
}

fn start_named(name: &str) -> (tempfile::TempDir, CoreSession) {
    let dir = tempfile::tempdir().unwrap();
    let session = CoreSession::start(name, dir.path().to_path_buf(), false).unwrap();
    (dir, session)
}

fn ad_of(session: &mut CoreSession) -> Value {
    session
        .invoke("discoveryAdvertisement", &json!({}))
        .expect("discoveryAdvertisement")
}

/// One browse, waited out: the discovery pass runs off the invoke thread.
fn browse(session: &mut CoreSession, ads: Vec<Value>) -> Value {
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

#[test]
fn advertisement_txt_matches_python_mdns_props() {
    let (_g, _dir, mut session) = loopback();
    let ad = ad_of(&mut session);
    assert_eq!(ad["serviceType"], json!("_tunebag._tcp.local."));
    assert_eq!(ad["name"], json!("phone"));
    assert!(ad["fingerprint"].as_str().unwrap().len() >= 8);
    assert_eq!(ad["short_code"], ad["fingerprint"]);
    let locator = ad["locator"].as_str().unwrap();
    assert!(locator.starts_with("https://"), "{locator}");
    assert_eq!(ad["pairing"], json!(false));
}

#[test]
fn pairing_session_flips_advertisement_pairing_flag() {
    let (_g, _dir, mut session) = loopback();
    session.invoke("pairSessionStart", &json!({})).unwrap();
    assert_eq!(ad_of(&mut session)["pairing"], json!(true));
    session.invoke("pairSessionCancel", &json!({})).unwrap();
    assert_eq!(ad_of(&mut session)["pairing"], json!(false));
}

#[test]
fn unknown_advertisement_is_candidate_only() {
    let (_g, _phone_dir, mut phone) = loopback();
    let (_laptop_dir, mut laptop) = start_named("laptop");
    let laptop_ad = ad_of(&mut laptop);

    let snap = browse(&mut phone, vec![laptop_ad.clone()]);
    let candidates = snap["candidates"].as_array().unwrap();
    assert_eq!(candidates.len(), 1);
    assert_eq!(candidates[0]["name"], json!("laptop"));
    assert_eq!(candidates[0]["locator"], laptop_ad["locator"]);
    assert_eq!(candidates[0]["public_key_pem"].as_str().unwrap().is_empty(), false);
    assert_eq!(snap["peers"], json!([]));
}

#[test]
fn self_locator_is_filtered() {
    let (_g, _dir, mut session) = loopback();
    let own = ad_of(&mut session);
    let snap = browse(&mut session, vec![own]);
    assert_eq!(snap["candidates"], json!([]));
}

#[test]
fn failed_pairing_fetch_is_skipped() {
    let (_g, _dir, mut session) = loopback();
    let snap = browse(
        &mut session,
        vec![json!({
            "name": "ghost",
            "fingerprint": "DEADBEEF",
            "locator": "https://127.0.0.1:1",
            "pairing": false,
        })],
    );
    assert_eq!(snap["candidates"], json!([]));
}

#[test]
fn trusted_advertisement_refreshes_locator_hint() {
    let (_g, _phone_dir, mut phone) = loopback();
    let (_laptop_dir, mut laptop) = start_named("laptop");
    let laptop_ad = ad_of(&mut laptop);
    let found = browse(&mut phone, vec![laptop_ad.clone()]);
    let cand = &found["candidates"][0];

    phone
        .append_local(
            tunebag_core::EventType::DevicePaired,
            json!({
                "id": cand["device_id"],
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
                "deviceId": cand["device_id"],
                "url": "https://127.0.0.1:9",
            }),
        )
        .unwrap();

    let after = browse(&mut phone, vec![laptop_ad.clone()]);
    assert!(after["candidates"].as_array().unwrap().is_empty());
    let peers = after["peers"].as_array().unwrap();
    assert_eq!(peers.len(), 1);
    assert_eq!(peers[0]["locator"], laptop_ad["locator"]);

    // follow_discovered heals + request_fill (same path as peer nudge). Empty bag
    // passes finish quickly; wait until idle so a stuck fill would fail the test.
    let deadline = std::time::Instant::now() + std::time::Duration::from_secs(2);
    loop {
        let snap = phone.invoke("cacheSnapshot", &json!({})).unwrap();
        if snap["fill_in_progress"] == json!(false) {
            break;
        }
        assert!(
            std::time::Instant::now() < deadline,
            "fill kicked by follow_discovered should finish"
        );
        std::thread::sleep(std::time::Duration::from_millis(5));
    }
}

#[test]
fn refresh_without_ads_returns_current_snapshot() {
    let (_g, _dir, mut session) = loopback();
    let snap = session.invoke("refreshDiscovery", &json!({})).unwrap();
    assert_eq!(snap["peers"], json!([]));
    assert_eq!(snap["candidates"], json!([]));
    assert_eq!(snap["localDevice"]["name"], json!("phone"));
    assert!(snap["localDevice"]["id"].as_str().is_some_and(|s| s.len() == 36));
}

#[test]
fn discovery_advertisement_refreshes_host_without_rebind() {
    let (_g, _dir, mut session) = loopback();
    let first = ad_of(&mut session);
    let first_loc = first["locator"].as_str().unwrap().to_string();
    assert!(
        first_loc.starts_with("https://127.0.0.1:"),
        "{first_loc}"
    );
    let port = first_loc.rsplit_once(':').unwrap().1;

    std::env::set_var("TUNEBAG_PEER_HOST", "10.9.8.7");
    let second = ad_of(&mut session);
    let second_loc = second["locator"].as_str().unwrap();
    assert_eq!(second_loc, format!("https://10.9.8.7:{port}"));

    // Restore for other tests sharing the process (ENV_LOCK held).
    std::env::set_var("TUNEBAG_PEER_HOST", "127.0.0.1");
}
