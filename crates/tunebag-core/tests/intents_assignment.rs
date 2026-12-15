//! Intent assignment verbs: snapshot coverage, create, setHours, remove hours, refresh.

use serde_json::json;
use tunebag_core::CoreSession;

fn start() -> (tempfile::TempDir, CoreSession) {
    let dir = tempfile::tempdir().unwrap();
    let session = CoreSession::start("intents", dir.path().to_path_buf(), true).unwrap();
    (dir, session)
}

fn device_id(session: &mut CoreSession) -> String {
    let snap = session.invoke("intentsSnapshot", &json!({})).unwrap();
    snap["devices"][0]["id"].as_str().unwrap().to_string()
}

const EXPLORE_INTENT_ID: &str = "00000000-0000-4000-8000-000000000001";

fn intent_by_id<'a>(snap: &'a serde_json::Value, intent_id: &str) -> &'a serde_json::Value {
    snap["intents"]
        .as_array()
        .unwrap()
        .iter()
        .find(|i| i["id"] == intent_id)
        .unwrap_or_else(|| panic!("intent {intent_id} missing from {snap}"))
}

#[test]
fn intents_snapshot_seeds_explore_and_has_devices() {
    let (_dir, mut session) = start();
    let snap = session.invoke("intentsSnapshot", &json!({})).unwrap();
    assert_eq!(snap["intents"].as_array().unwrap().len(), 1);
    assert_eq!(snap["intents"][0]["id"], EXPLORE_INTENT_ID);
    assert_eq!(snap["intents"][0]["name"], "Explore");
    assert!(snap["devices"].as_array().unwrap().len() >= 1);
}

#[test]
fn create_set_hours_coverage_and_remove() {
    let (_dir, mut session) = start();
    let device = device_id(&mut session);
    let created = session
        .invoke(
            "intentCreate",
            &json!({
                "name": "Morning",
                "deviceHours": [{ "deviceId": device, "budgetSeconds": 3600 }],
            }),
        )
        .unwrap();
    assert_eq!(created["ok"], true);
    let intent_id = created["intent"]["id"].as_str().unwrap().to_string();

    let snap = session.invoke("intentsSnapshot", &json!({})).unwrap();
    let intents = snap["intents"].as_array().unwrap();
    assert_eq!(intents.len(), 2);
    let morning = intent_by_id(&snap, &intent_id);
    assert_eq!(morning["name"], "Morning");
    assert_eq!(morning["device_hours"][0]["budget_seconds"], 3600);
    assert!(morning.get("coverage").is_some());

    let set = session
        .invoke(
            "intentSetHours",
            &json!({
                "intentId": intent_id,
                "deviceId": device,
                "budgetSeconds": 7200,
            }),
        )
        .unwrap();
    assert_eq!(set["intent"]["device_hours"][0]["budget_seconds"], 7200);

    // Remove hours via full deviceHours replace.
    let updated = session
        .invoke(
            "intentUpdate",
            &json!({
                "intentId": intent_id,
                "deviceHours": [],
            }),
        )
        .unwrap();
    assert_eq!(updated["ok"], true);
    let snap = session.invoke("intentsSnapshot", &json!({})).unwrap();
    assert_eq!(intent_by_id(&snap, &intent_id)["device_hours"], json!([]));

    let refreshed = session
        .invoke("intentRefreshSequence", &json!({ "intentId": intent_id }))
        .unwrap();
    assert_eq!(refreshed["ok"], true);
    assert!(refreshed["intent"]["seed"].as_i64().is_some());

    // With no eligible mixes, rebuild may omit SEQUENCE_BUILT — Flutter treats miss as empty.
    let _ = session.invoke("intentSequence", &json!({ "intentId": intent_id }));

    let deleted = session
        .invoke("intentDelete", &json!({ "intentId": intent_id }))
        .unwrap();
    assert_eq!(deleted["ok"], true);
    let snap = session.invoke("intentsSnapshot", &json!({})).unwrap();
    assert_eq!(snap["intents"].as_array().unwrap().len(), 1);
    assert_eq!(snap["intents"][0]["id"], EXPLORE_INTENT_ID);
}

#[test]
fn set_hours_expiry_round_trip_and_sweep() {
    let (_dir, mut session) = start();
    let device = device_id(&mut session);
    let created = session
        .invoke(
            "intentCreate",
            &json!({
                "name": "Temp",
                "deviceHours": [{ "deviceId": device, "budgetSeconds": 3600 }],
            }),
        )
        .unwrap();
    let intent_id = created["intent"]["id"].as_str().unwrap().to_string();

    // Already expired.
    session
        .invoke(
            "intentSetHours",
            &json!({
                "intentId": intent_id,
                "deviceId": device,
                "budgetSeconds": 1800,
                "expiresAt": "2000-01-01T00:00:00",
            }),
        )
        .unwrap();
    let snap = session.invoke("intentsSnapshot", &json!({})).unwrap();
    assert_eq!(
        intent_by_id(&snap, &intent_id)["device_hours"][0]["expires_at"],
        "2000-01-01T00:00:00"
    );

    // Sync path runs apply_expired_hours (no peers → still sweeps).
    let _ = session.invoke("syncCatalog", &json!({})).unwrap();
    let snap = session.invoke("intentsSnapshot", &json!({})).unwrap();
    let hours = &intent_by_id(&snap, &intent_id)["device_hours"];
    assert_eq!(hours, &json!([]), "expired hours should be swept: {hours}");
}

#[test]
fn intent_sequence_unknown_refuses() {
    let (_dir, mut session) = start();
    let id = uuid::Uuid::new_v4().to_string();
    let err = session
        .invoke("intentSequence", &json!({ "intentId": id }))
        .unwrap_err();
    let msg = format!("{err}");
    assert!(msg.contains("sequence not found") || msg.contains("unknown"), "{msg}");
}
