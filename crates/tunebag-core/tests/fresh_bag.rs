//! Fresh-bag start at the Device core API seam (`CoreSession::start` / `invoke`).
//!
//! Expected values are literals from the product spec (empty Catalog, explicit
//! `origin_fetch`), not recomputed from the implementation.

use serde_json::json;
use tunebag_core::{CoreError, CoreSession};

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
fn fresh_bag_catalog_starts_empty_with_no_seed() {
    let dir = tempfile::tempdir().unwrap();
    let mut session =
        CoreSession::start("fresh", dir.path().to_path_buf(), true).expect("fresh start");

    assert_eq!(session.invoke("intents", &json!({})).unwrap(), json!([]));
    let cache = session.invoke("cacheSnapshot", &json!({})).unwrap();
    assert_eq!(cache["groups"], json!([]));
    assert_eq!(cache["fill_in_progress"], json!(false));
    assert_eq!(
        session.invoke("cacheSupplyHeadline", &json!({})).unwrap()["kind"],
        json!("empty")
    );
    let peers = session.invoke("peersSnapshot", &json!({})).unwrap();
    assert_eq!(peers["peers"], json!([]));
    assert_eq!(peers["candidates"], json!([]));
    assert_eq!(peers["localDevice"]["name"], json!("fresh"));
    assert!(peers["localDevice"]["id"].as_str().is_some_and(|s| s.len() == 36));
}

#[test]
fn restart_on_same_dir_keeps_device_id() {
    let dir = tempfile::tempdir().unwrap();
    let first = CoreSession::start("fresh", dir.path().to_path_buf(), true).unwrap();
    let first_id = first.start_metadata()["deviceId"].clone();
    drop(first);
    let second = CoreSession::start("other-name", dir.path().to_path_buf(), true).unwrap();
    assert_eq!(second.start_metadata()["deviceId"], first_id);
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
