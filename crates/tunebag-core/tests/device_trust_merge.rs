//! Peer trust merge: `device_paired` / `device_unpaired` must LWW by signed author time
//! so a stale unpair cannot revoke a newer pair; sticky unpaired still needs local QR re-pair.

use serde_json::{json, Value};
use tunebag_core::{CoreSession, Event, EventType};

fn start(name: &str, dir: &std::path::Path) -> CoreSession {
    let mut session = CoreSession::start(name, dir.to_path_buf(), true).expect("start");
    let _ = session.invoke(
        "intentDelete",
        &json!({ "intentId": "00000000-0000-4000-8000-000000000001" }),
    );
    session
}

fn public_key_pem(session: &CoreSession) -> String {
    rusqlite::Connection::open(session.data_dir.join("tunebag.sqlite"))
        .unwrap()
        .query_row("SELECT value FROM meta WHERE key = 'public_key_pem'", [], |r| r.get(0))
        .unwrap()
}

fn has_peer(session: &mut CoreSession, id: &str) -> bool {
    session.invoke("peersSnapshot", &json!({})).unwrap()["peers"]
        .as_array()
        .unwrap()
        .iter()
        .any(|p| p["id"].as_str() == Some(id))
}

fn pair_payload(session: &CoreSession, name: &str) -> Value {
    json!({
        "id": session.device_id,
        "name": name,
        "public_key_pem": public_key_pem(session),
        "priority": 100,
    })
}

/// Catch A's per-author watermark up so the next Event from `peer` is contiguous.
fn catch_up(from: &CoreSession, to: &mut CoreSession) {
    let events = from.events_after_cursors(&Default::default()).unwrap();
    to.ingest_events(events).unwrap();
}

#[test]
fn stale_unpair_does_not_revoke_newer_pair() {
    let dir_a = tempfile::tempdir().unwrap();
    let dir_b = tempfile::tempdir().unwrap();
    let mut a = start("a", dir_a.path());
    let b = start("b", dir_b.path());

    // Newer trust first (T2), then an older-timestamped unpair applied later (T1).
    a.advance_clock_seconds(60);
    a.append_local(EventType::DevicePaired, pair_payload(&b, "b"))
        .unwrap();
    assert!(has_peer(&mut a, &b.device_id));

    a.advance_clock_seconds(-30);
    a.invoke("unpair", &json!({ "deviceId": b.device_id })).unwrap();
    assert!(
        has_peer(&mut a, &b.device_id),
        "stale device_unpaired must not revoke a newer device_paired"
    );
}

#[test]
fn foreign_pair_cannot_clear_sticky_unpair() {
    let dir_a = tempfile::tempdir().unwrap();
    let dir_b = tempfile::tempdir().unwrap();
    let dir_c = tempfile::tempdir().unwrap();
    let mut a = start("a", dir_a.path());
    let b = start("b", dir_b.path());
    let mut c = start("c", dir_c.path());

    a.append_local(EventType::DevicePaired, pair_payload(&b, "b"))
        .unwrap();
    a.append_local(EventType::DevicePaired, pair_payload(&c, "c"))
        .unwrap();
    catch_up(&c, &mut a);

    a.advance_clock_seconds(30);
    a.invoke("unpair", &json!({ "deviceId": b.device_id })).unwrap();
    assert!(!has_peer(&mut a, &b.device_id));

    c.advance_clock_seconds(60);
    let foreign_pair_b = c
        .append_local(EventType::DevicePaired, pair_payload(&b, "b"))
        .unwrap();
    let report = a.ingest_events(vec![foreign_pair_b]).unwrap();
    assert_eq!(report.applied, 1, "foreign pair must apply (and still not restore)");
    assert!(
        !has_peer(&mut a, &b.device_id),
        "remote device_paired must not restore trust after sticky unpair"
    );
}

#[test]
fn local_repair_beats_later_stale_unpair() {
    let dir_a = tempfile::tempdir().unwrap();
    let dir_b = tempfile::tempdir().unwrap();
    let dir_c = tempfile::tempdir().unwrap();
    let mut a = start("a", dir_a.path());
    let b = start("b", dir_b.path());
    let mut c = start("c", dir_c.path());

    a.append_local(EventType::DevicePaired, pair_payload(&c, "c"))
        .unwrap();
    catch_up(&c, &mut a);

    let stale_unpair: Event = c
        .append_local(EventType::DeviceUnpaired, json!({ "id": b.device_id }))
        .unwrap();

    a.append_local(EventType::DevicePaired, pair_payload(&b, "b"))
        .unwrap();
    a.advance_clock_seconds(30);
    a.invoke("unpair", &json!({ "deviceId": b.device_id })).unwrap();
    assert!(!has_peer(&mut a, &b.device_id));

    a.advance_clock_seconds(60);
    a.append_local(EventType::DevicePaired, pair_payload(&b, "b"))
        .unwrap();
    assert!(has_peer(&mut a, &b.device_id), "local QR re-pair restores trust");

    let report = a.ingest_events(vec![stale_unpair]).unwrap();
    assert_eq!(report.applied, 1, "stale unpair must apply as a no-op win loss");
    assert!(
        has_peer(&mut a, &b.device_id),
        "stale unpair after local re-pair must no-op"
    );
}
