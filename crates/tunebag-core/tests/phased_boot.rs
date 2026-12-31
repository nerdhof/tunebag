//! Phased Device boot (shell-startup-latency 04): `start` returns **cold-ready** (legacy
//! `blobs/` already migrated); the host then kicks **warm** boot (`warmBoot`).

use std::fs;
use std::path::Path;

use serde_json::{json, Value};
use tunebag_core::{CoreSession, EventType};
use uuid::Uuid;

fn start(dir: &Path) -> CoreSession {
    CoreSession::start("phased", dir.to_path_buf(), false).expect("start")
}

fn invoke(session: &mut CoreSession, method: &str) -> Value {
    session
        .invoke(method, &json!({ "limit": 50 }))
        .unwrap_or_else(|e| panic!("{method}: {e}"))
}

fn announced(session: &mut CoreSession) -> Vec<String> {
    invoke(session, "eventsPage")["entries"]
        .as_array()
        .unwrap()
        .iter()
        .filter(|e| e["type"] == "release_cached")
        .map(|e| e["payload"]["mix_id"].as_str().unwrap().to_string())
        .collect()
}

/// A bag as it lies on disk before boot: one Catalog Mix whose File still sits in legacy
/// `blobs/`, never announced.
fn bag_with_unannounced_legacy_blob(dir: &Path) -> Uuid {
    let (artist, mix) = (Uuid::new_v4(), Uuid::new_v4());
    let mut session = start(dir);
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
    fs::create_dir_all(dir.join("blobs")).unwrap();
    fs::write(dir.join("blobs").join(mix.to_string()), b"bytes").unwrap();
    mix
}

#[test]
fn start_returns_cold_ready_with_legacy_blobs_migrated_and_nothing_announced() {
    let dir = tempfile::tempdir().unwrap();
    let mix = bag_with_unannounced_legacy_blob(dir.path());

    let mut session = start(dir.path());

    assert!(
        !dir.path().join("blobs").join(mix.to_string()).exists(),
        "start migrates legacy blobs, so a later setMusicDir cannot race it"
    );
    assert_eq!(announced(&mut session), Vec::<String>::new());
    // Cold-ready serves the Catalog already.
    assert!(!invoke(&mut session, "intents").as_array().unwrap().is_empty());
}

#[test]
fn warm_boot_announces_presence_once() {
    let dir = tempfile::tempdir().unwrap();
    let mix = bag_with_unannounced_legacy_blob(dir.path());
    let mut session = start(dir.path());

    invoke(&mut session, "warmBoot");
    session.wait_for_warm_boot();

    assert_eq!(announced(&mut session), vec![mix.to_string()]);

    invoke(&mut session, "warmBoot");
    session.wait_for_warm_boot();
    assert_eq!(announced(&mut session), vec![mix.to_string()]);
}
