//! Cache presence Events: local announce, boot reconcile, foreign ingest kick_fill.

use std::collections::BTreeMap;
use std::fs;
use std::path::PathBuf;

use serde_json::json;
use tunebag_core::{CoreSession, EventType};
use uuid::Uuid;

fn public_key_pem(bag: &PathBuf) -> String {
    let conn = rusqlite::Connection::open(bag.join("tunebag.sqlite")).unwrap();
    conn.query_row(
        "SELECT value FROM meta WHERE key = 'public_key_pem'",
        [],
        |r| r.get(0),
    )
    .unwrap()
}

fn start(dir: PathBuf) -> CoreSession {
    CoreSession::start("presence", dir, true).expect("start")
}

/// `start` plus finished warm boot.
fn boot(dir: PathBuf) -> CoreSession {
    let mut session = start(dir);
    session.invoke("warmBoot", &json!({})).expect("warmBoot");
    session.wait_for_warm_boot();
    session
}

fn seed_mix(session: &mut CoreSession) -> Uuid {
    let artist = Uuid::new_v4();
    let mix = Uuid::new_v4();
    session
        .append_local(
            EventType::ArtistAdded,
            json!({
                "id": artist.to_string(),
                "platform": "soundcloud",
                "platform_id": "a1",
                "name": "DJ",
                "url": "https://example.com/a",
            }),
        )
        .unwrap();
    session
        .append_local(
            EventType::MixAdded,
            json!({
                "id": mix.to_string(),
                "artist_id": artist.to_string(),
                "platform": "soundcloud",
                "platform_id": "m1",
                "title": "Track",
                "url": "https://example.com/m",
                "duration_seconds": 120,
                "kind": "mix",
            }),
        )
        .unwrap();
    mix
}

fn release_cached_entries(session: &mut CoreSession) -> Vec<serde_json::Value> {
    let page = session.invoke("eventsPage", &json!({ "limit": 50 })).unwrap();
    page["entries"]
        .as_array()
        .unwrap()
        .iter()
        .filter(|e| e["type"] == "release_cached")
        .cloned()
        .collect()
}

#[test]
fn append_release_cached_and_uncached_round_trip_on_events_page() {
    let dir = tempfile::tempdir().unwrap();
    let mut session = start(dir.path().to_path_buf());
    let mix = seed_mix(&mut session);

    session
        .append_local(EventType::ReleaseCached, json!({ "mix_id": mix.to_string() }))
        .unwrap();
    let cached = release_cached_entries(&mut session);
    assert_eq!(cached.len(), 1);
    assert_eq!(cached[0]["payload"]["mix_id"], mix.to_string());
    assert!(cached[0]["summary"].as_str().unwrap().starts_with("Cached"));

    session
        .append_local(EventType::ReleaseUncached, json!({ "mix_id": mix.to_string() }))
        .unwrap();
    let page = session.invoke("eventsPage", &json!({ "limit": 50 })).unwrap();
    assert!(page["entries"]
        .as_array()
        .unwrap()
        .iter()
        .any(|e| e["type"] == "release_uncached" && e["payload"]["mix_id"] == mix.to_string()));
}

#[test]
fn boot_reconcile_announces_preexisting_blob() {
    let dir = tempfile::tempdir().unwrap();
    let bag = dir.path().to_path_buf();
    let mix = {
        let mut session = start(bag.clone());
        let mix = seed_mix(&mut session);
        let blob = bag.join("blobs").join(mix.to_string());
        fs::create_dir_all(blob.parent().unwrap()).unwrap();
        fs::write(&blob, b"pre-feature-bytes").unwrap();
        drop(session);
        mix
    };

    let mut session = boot(bag);
    let cached = release_cached_entries(&mut session);
    assert!(
        cached.iter().any(|e| e["payload"]["mix_id"] == mix.to_string()),
        "expected release_cached for {mix}, got {cached:?}"
    );
}

#[test]
fn second_boot_does_not_duplicate_reconcile_announce() {
    let dir = tempfile::tempdir().unwrap();
    let bag = dir.path().to_path_buf();
    let mix = {
        let mut session = start(bag.clone());
        let mix = seed_mix(&mut session);
        fs::create_dir_all(bag.join("blobs")).unwrap();
        fs::write(bag.join("blobs").join(mix.to_string()), b"bytes").unwrap();
        drop(session);
        mix
    };

    {
        let mut session = boot(bag.clone());
        assert_eq!(
            release_cached_entries(&mut session)
                .iter()
                .filter(|e| e["payload"]["mix_id"] == mix.to_string())
                .count(),
            1
        );
        drop(session);
    }

    let mut session = boot(bag);
    assert_eq!(
        release_cached_entries(&mut session)
            .iter()
            .filter(|e| e["payload"]["mix_id"] == mix.to_string())
            .count(),
        1,
        "reconcile must dedup against Catalog holders"
    );
}

#[test]
fn foreign_release_cached_sets_kick_fill_on_ingest() {
    let holder_dir = tempfile::tempdir().unwrap();
    let waiter_dir = tempfile::tempdir().unwrap();
    let mut holder = start(holder_dir.path().to_path_buf());
    let mix = seed_mix(&mut holder);
    holder
        .append_local(EventType::ReleaseCached, json!({ "mix_id": mix.to_string() }))
        .unwrap();

    let holder_id = holder.device_id.clone();
    let holder_pem = public_key_pem(&holder_dir.path().to_path_buf());
    // Full author log — ingest admits contiguous per-author seq only.
    let events = holder.events_after_cursors(&BTreeMap::new()).unwrap();
    assert!(
        events.iter().any(|e| e.event_type() == EventType::ReleaseCached),
        "holder must export release_cached"
    );
    drop(holder);

    let mut waiter = start(waiter_dir.path().to_path_buf());
    waiter
        .append_local(
            EventType::DevicePaired,
            json!({
                "id": holder_id,
                "name": "holder",
                "public_key_pem": holder_pem,
                "priority": 50,
            }),
        )
        .unwrap();
    let report = waiter.ingest_events(events).unwrap();
    assert!(report.kick_fill);
    assert!(report.applied >= 1);
}
