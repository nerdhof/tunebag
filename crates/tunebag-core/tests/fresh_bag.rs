//! Fresh-bag start at the Device core API seam (`CoreSession::start` / `invoke`).
//!
//! Expected values are literals from the product spec (Explore seed on empty Event
//! log, explicit `origin_fetch`), not recomputed from the implementation.

use serde_json::json;
use tunebag_core::{CoreError, CoreSession};

/// Python `EXPLORE_INTENT_ID` / `EXPLORE_SEED` / 8h budget.
const EXPLORE_INTENT_ID: &str = "00000000-0000-4000-8000-000000000001";
const EXPLORE_SEED: i64 = 1;
const EXPLORE_BUDGET_SECONDS: i64 = 8 * 3600;
const UNTAGGED_TAG: &str = "—";

#[test]
fn fresh_start_on_empty_dir_creates_bag_with_device_id() {
    let dir = tempfile::tempdir().unwrap();
    let session = CoreSession::start("fresh", dir.path().to_path_buf(), true).expect("fresh start");

    assert!(dir.path().join("tunebag.sqlite").is_file());
    let meta = session.start_metadata();
    let device_id = meta["deviceId"].as_str().expect("deviceId");
    assert_eq!(device_id.len(), 36, "uuid string: {device_id}");
    assert_eq!(device_id.matches('-').count(), 4);
}

#[test]
fn fresh_bag_seeds_explore_on_empty_event_log() {
    let dir = tempfile::tempdir().unwrap();
    let mut session =
        CoreSession::start("fresh", dir.path().to_path_buf(), true).expect("fresh start");
    let device_id = session.start_metadata()["deviceId"]
        .as_str()
        .unwrap()
        .to_string();

    assert_eq!(
        session.invoke("intents", &json!({})).unwrap(),
        json!([{ "id": EXPLORE_INTENT_ID, "name": "Explore" }])
    );

    let snap = session.invoke("intentsSnapshot", &json!({})).unwrap();
    let explore = &snap["intents"][0];
    assert_eq!(explore["id"], EXPLORE_INTENT_ID);
    assert_eq!(explore["name"], "Explore");
    assert_eq!(explore["tags"], json!([UNTAGGED_TAG]));
    assert_eq!(explore["seed"], EXPLORE_SEED);
    assert_eq!(
        explore["distribution"],
        json!({
            "five": 0.1,
            "four": 0.1,
            "three": 0.1,
            "two": 0.1,
            "one": 0.1,
            "unrated": 0.5,
        })
    );
    assert_eq!(explore["device_hours"].as_array().unwrap().len(), 1);
    assert_eq!(explore["device_hours"][0]["device_id"], device_id);
    assert_eq!(
        explore["device_hours"][0]["budget_seconds"],
        EXPLORE_BUDGET_SECONDS
    );
    // Empty Catalog omits SEQUENCE_BUILT; Assignment still carries the 8h budget.
    let coverage = explore["coverage"].as_array().unwrap();
    assert_eq!(coverage.len(), 1);
    assert_eq!(coverage[0]["device_id"], device_id);
    assert_eq!(coverage[0]["assigned_seconds"], 0);
    assert_eq!(coverage[0]["mix_count"], 0);

    let cache = session.invoke("cacheSnapshot", &json!({})).unwrap();
    assert_eq!(cache["groups"].as_array().unwrap().len(), 1);
    assert_eq!(cache["groups"][0]["id"], EXPLORE_INTENT_ID);
    assert_eq!(cache["groups"][0]["mixes"], json!([]));
    // Explore present, nothing pending → ready (not the empty-intent chrome).
    assert_eq!(
        session.invoke("cacheSupplyHeadline", &json!({})).unwrap()["kind"],
        json!("ready")
    );
    // Fresh Player: Explore is present but nothing is armed (empty chrome, Stopped mode).
    let player = session.invoke("playerState", &json!({})).unwrap();
    assert_eq!(player["playing"], json!(false));
    assert_eq!(player["current_mix_id"], json!(null));
    assert_eq!(player["title"], json!(null));
    assert_eq!(player["listening_mode"], json!("stopped"));
    assert_eq!(
        session.invoke("isMetered", &json!({})).unwrap(),
        json!({ "metered": false, "supported": true })
    );
    let peers = session.invoke("peersSnapshot", &json!({})).unwrap();
    assert_eq!(peers["peers"], json!([]));
    assert_eq!(peers["candidates"], json!([]));
    assert_eq!(peers["localDevice"]["name"], json!("fresh"));
    assert!(peers["localDevice"]["id"].as_str().is_some_and(|s| s.len() == 36));
}

#[test]
fn restart_does_not_duplicate_explore() {
    let dir = tempfile::tempdir().unwrap();
    let first = CoreSession::start("fresh", dir.path().to_path_buf(), true).unwrap();
    let first_id = first.start_metadata()["deviceId"].clone();
    drop(first);

    let mut second = CoreSession::start("other-name", dir.path().to_path_buf(), true).unwrap();
    assert_eq!(second.start_metadata()["deviceId"], first_id);
    assert_eq!(
        second.invoke("intents", &json!({})).unwrap(),
        json!([{ "id": EXPLORE_INTENT_ID, "name": "Explore" }])
    );
}

#[test]
fn delete_explore_then_restart_does_not_reseed() {
    let dir = tempfile::tempdir().unwrap();
    let mut session = CoreSession::start("fresh", dir.path().to_path_buf(), true).unwrap();
    let deleted = session
        .invoke("intentDelete", &json!({ "intentId": EXPLORE_INTENT_ID }))
        .unwrap();
    assert_eq!(deleted["ok"], true);
    assert_eq!(session.invoke("intents", &json!({})).unwrap(), json!([]));
    drop(session);

    let mut again = CoreSession::start("fresh", dir.path().to_path_buf(), true).unwrap();
    assert_eq!(again.invoke("intents", &json!({})).unwrap(), json!([]));
}

#[test]
fn origin_fetch_follows_start_argument_not_env() {
    // Env says off; the explicit argument must win.
    std::env::set_var("TUNEBAG_ORIGIN_FETCH", "0");
    let on_dir = tempfile::tempdir().unwrap();
    let mut on = CoreSession::start("on", on_dir.path().to_path_buf(), true).unwrap();
    assert_eq!(
        on.invoke("capabilities", &json!({})).unwrap(),
        json!({"origin_fetch": true})
    );

    std::env::set_var("TUNEBAG_ORIGIN_FETCH", "1");
    let off_dir = tempfile::tempdir().unwrap();
    let mut off = CoreSession::start("off", off_dir.path().to_path_buf(), false).unwrap();
    assert_eq!(
        off.invoke("capabilities", &json!({})).unwrap(),
        json!({"origin_fetch": false})
    );
    std::env::remove_var("TUNEBAG_ORIGIN_FETCH");
}

#[test]
fn origin_fetch_is_per_start_not_persisted_in_bag() {
    let dir = tempfile::tempdir().unwrap();
    drop(CoreSession::start("x", dir.path().to_path_buf(), false).unwrap());
    let mut again = CoreSession::start("x", dir.path().to_path_buf(), true).unwrap();
    assert_eq!(
        again.invoke("capabilities", &json!({})).unwrap(),
        json!({"origin_fetch": true})
    );
}

#[test]
fn unimplemented_known_methods_fail_loudly_not_silently() {
    let dir = tempfile::tempdir().unwrap();
    let mut session = CoreSession::start("fresh", dir.path().to_path_buf(), true).unwrap();
    // Intent create / artistsAdd refuse missing required args (not NotImplemented).
    match session.invoke("intentCreate", &json!({})) {
        Err(CoreError::Refused(msg)) => {
            assert!(msg.contains("name"), "intentCreate empty args: {msg}");
        }
        other => panic!("intentCreate: expected Refused, got {other:?}"),
    }
    match session.invoke("artistsAdd", &json!({})) {
        Err(CoreError::Refused(msg)) => {
            assert!(msg.contains("urls"), "artistsAdd empty args: {msg}");
        }
        other => panic!("artistsAdd: expected Refused, got {other:?}"),
    }
    // Empty refresh schedules a background worker and returns immediately (hostQueue must
    // not block on listing/cover HTTP).
    let refreshed = session.invoke("artistsRefresh", &json!({})).unwrap();
    assert_eq!(refreshed["ok"], true);
    assert_eq!(refreshed["started"], true);
    match session.invoke("definitelyNotAMethod", &json!({})) {
        Err(CoreError::UnknownMethod(m)) => assert_eq!(m, "definitelyNotAMethod"),
        other => panic!("expected UnknownMethod, got {other:?}"),
    }
}
