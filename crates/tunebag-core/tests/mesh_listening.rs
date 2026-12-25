//! Mesh listening Events: Focused Intent, Current Release, Listening mode (ADR-0017).
//! Catalog projection LWW, Event-pull convergence across bags, notices, Activity summary.

use std::collections::BTreeMap;
use std::ffi::{CStr, CString};
use std::os::raw::{c_char, c_void};
use std::path::Path;
use std::sync::Mutex;

use serde_json::{json, Value};
use tunebag_core::ffi::{
    tunebag_core_bridge_start, tunebag_core_bridge_stop, tunebag_core_bridge_subscribe_notices,
    tunebag_core_bridge_unsubscribe_notices, tunebag_core_free_string,
};
use tunebag_core::notice;
use tunebag_core::{CoreSession, EventType};
use uuid::Uuid;

static GLOBAL: Mutex<()> = Mutex::new(());
static SEEN: Mutex<Vec<String>> = Mutex::new(Vec::new());

extern "C" fn on_notice(json: *const c_char, _ctx: *mut c_void) {
    let s = unsafe { CStr::from_ptr(json) }.to_str().unwrap().to_string();
    SEEN.lock().unwrap().push(s);
}

fn take_sections() -> Vec<String> {
    std::mem::take(&mut *SEEN.lock().unwrap())
        .iter()
        .map(|s| serde_json::from_str::<Value>(s).unwrap()["section"].as_str().unwrap().to_string())
        .collect()
}

fn start(dir: &Path) -> CoreSession {
    let session = CoreSession::start("mesh", dir.to_path_buf(), true).expect("start");
    session.set_inline_sequence_fillup(true);
    session
}

fn public_key_pem(bag: &Path) -> String {
    let conn = rusqlite::Connection::open(bag.join("tunebag.sqlite")).unwrap();
    conn.query_row("SELECT value FROM meta WHERE key = 'public_key_pem'", [], |r| r.get(0)).unwrap()
}

fn snapshot(session: &CoreSession) -> Value {
    let conn = rusqlite::Connection::open(session.data_dir.join("tunebag.sqlite")).unwrap();
    let blob: Vec<u8> =
        conn.query_row("SELECT blob FROM catalog_snapshot WHERE id = 1", [], |r| r.get(0)).unwrap();
    serde_json::from_slice(&blob).unwrap()
}

/// (focused_intent_id, current_release_id, listening_mode) as the Catalog projects them.
fn listening(session: &CoreSession) -> (Value, Value, Value) {
    let s = snapshot(session);
    (
        s["focused_intent_id"].clone(),
        s["current_release_id"].clone(),
        s["listening_mode"].clone(),
    )
}

fn focus(s: &mut CoreSession, intent: Uuid) {
    s.append_local(EventType::FocusedIntentSet, json!({ "intent_id": intent.to_string() })).unwrap();
}

fn current(s: &mut CoreSession, mix: Option<Uuid>) {
    s.append_local(EventType::CurrentReleaseSet, json!({ "mix_id": mix.map(|m| m.to_string()) }))
        .unwrap();
}

fn mode(s: &mut CoreSession, mode: &str) {
    s.append_local(EventType::ListeningModeSet, json!({ "mode": mode })).unwrap();
}

#[test]
fn fresh_catalog_defaults_to_stopped_with_no_focus_or_current() {
    let dir = tempfile::tempdir().unwrap();
    let session = start(dir.path());
    assert_eq!(listening(&session), (Value::Null, Value::Null, json!("stopped")));
}

#[test]
fn listening_mode_author_is_projected_and_exposed_on_player_state() {
    let dir = tempfile::tempdir().unwrap();
    let mut session = start(dir.path());
    let device_id = session.device_id.clone();
    mode(&mut session, "playing");
    let snap = snapshot(&session);
    assert_eq!(snap["listening_device_id"], json!(device_id));
    let player = session.invoke("playerState", &json!({})).unwrap();
    assert_eq!(player["listening_device_id"], json!(device_id));
    assert_eq!(player["listening_device_name"], json!("mesh"));
    session.advance_clock_seconds(1);
    mode(&mut session, "paused");
    let player = session.invoke("playerState", &json!({})).unwrap();
    assert_eq!(player["listening_mode"], json!("paused"));
    assert_eq!(player["listening_device_id"], json!(device_id));
    assert_eq!(player["listening_device_name"], json!("mesh"));
}

#[test]
fn events_project_focus_current_and_mode() {
    let dir = tempfile::tempdir().unwrap();
    let mut session = start(dir.path());
    let (intent, mix) = (Uuid::new_v4(), Uuid::new_v4());
    focus(&mut session, intent);
    current(&mut session, Some(mix));
    mode(&mut session, "playing");
    assert_eq!(
        listening(&session),
        (json!(intent.to_string()), json!(mix.to_string()), json!("playing"))
    );

    // Null mix_id clears Current without touching Focus or mode.
    session.advance_clock_seconds(1);
    current(&mut session, None);
    assert_eq!(
        listening(&session),
        (json!(intent.to_string()), Value::Null, json!("playing"))
    );
}

#[test]
fn later_local_focus_replaces_earlier() {
    let dir = tempfile::tempdir().unwrap();
    let mut session = start(dir.path());
    let (a, b) = (Uuid::new_v4(), Uuid::new_v4());
    session.advance_clock_seconds(10);
    focus(&mut session, a);
    session.advance_clock_seconds(1);
    focus(&mut session, b);
    assert_eq!(listening(&session).0, json!(b.to_string()));
}

#[test]
fn invalid_payloads_are_rejected_before_persist() {
    let dir = tempfile::tempdir().unwrap();
    let mut session = start(dir.path());
    assert!(session.append_local(EventType::ListeningModeSet, json!({ "mode": "dancing" })).is_err());
    assert!(session.append_local(EventType::ListeningModeSet, json!({})).is_err());
    assert!(session.append_local(EventType::FocusedIntentSet, json!({ "intent_id": null })).is_err());
    assert!(session.append_local(EventType::FocusedIntentSet, json!({ "intent_id": "nope" })).is_err());
    assert!(session.append_local(EventType::CurrentReleaseSet, json!({ "mix_id": "nope" })).is_err());
    assert!(session.append_local(EventType::CurrentReleaseSet, json!({})).is_err());
    assert_eq!(listening(&session), (Value::Null, Value::Null, json!("stopped")));
}

#[test]
fn peer_pull_converges_focus_current_and_mode() {
    let a_dir = tempfile::tempdir().unwrap();
    let b_dir = tempfile::tempdir().unwrap();
    let mut a = start(a_dir.path());
    let (intent, mix) = (Uuid::new_v4(), Uuid::new_v4());
    focus(&mut a, intent);
    current(&mut a, Some(mix));
    mode(&mut a, "paused");
    let a_id = a.device_id.clone();
    let events = a.events_after_cursors(&BTreeMap::new()).unwrap();
    let a_pem = public_key_pem(a_dir.path());

    let mut b = start(b_dir.path());
    b.append_local(
        EventType::DevicePaired,
        json!({ "id": a_id, "name": "a", "public_key_pem": a_pem, "priority": 50 }),
    )
    .unwrap();
    b.ingest_events(events).unwrap();

    let expected = (json!(intent.to_string()), json!(mix.to_string()), json!("paused"));
    assert_eq!(listening(&a), expected);
    assert_eq!(listening(&b), expected);
    assert_eq!(snapshot(&b)["listening_device_id"], json!(a_id));
    let player_b = b.invoke("playerState", &json!({})).unwrap();
    assert_eq!(player_b["listening_device_id"], json!(a_id));
    assert_eq!(player_b["listening_device_name"], json!("a"));
}

#[test]
fn newer_peer_event_wins_and_older_peer_event_loses() {
    let a_dir = tempfile::tempdir().unwrap();
    let b_dir = tempfile::tempdir().unwrap();
    let mut a = start(a_dir.path());
    let mut b = start(b_dir.path());
    let (older, newer) = (Uuid::new_v4(), Uuid::new_v4());

    // B authors the newer Focus; A authors an older one and pulls B.
    focus(&mut a, older);
    mode(&mut a, "playing");
    b.advance_clock_seconds(60);
    focus(&mut b, newer);
    mode(&mut b, "stopped");

    let (a_id, b_id) = (a.device_id.clone(), b.device_id.clone());
    let (a_pem, b_pem) = (public_key_pem(a_dir.path()), public_key_pem(b_dir.path()));
    let a_events = a.events_after_cursors(&BTreeMap::new()).unwrap();
    let b_events = b.events_after_cursors(&BTreeMap::new()).unwrap();
    a.append_local(
        EventType::DevicePaired,
        json!({ "id": b_id, "name": "b", "public_key_pem": b_pem, "priority": 50 }),
    )
    .unwrap();
    b.append_local(
        EventType::DevicePaired,
        json!({ "id": a_id, "name": "a", "public_key_pem": a_pem, "priority": 50 }),
    )
    .unwrap();
    a.ingest_events(b_events).unwrap();
    b.ingest_events(a_events).unwrap();

    let expected = (json!(newer.to_string()), Value::Null, json!("stopped"));
    assert_eq!(listening(&a), expected, "A took B's newer Focus + mode");
    assert_eq!(listening(&b), expected, "B kept its newer Focus + mode");
}

#[test]
fn events_page_summarises_the_three_events() {
    let dir = tempfile::tempdir().unwrap();
    let mut session = start(dir.path());
    focus(&mut session, Uuid::new_v4());
    current(&mut session, None);
    mode(&mut session, "paused");
    let page = session.invoke("eventsPage", &json!({ "limit": 50 })).unwrap();
    let summary = |t: &str| {
        page["entries"]
            .as_array()
            .unwrap()
            .iter()
            .find(|e| e["type"] == t)
            .unwrap_or_else(|| panic!("{t} on page"))["summary"]
            .as_str()
            .unwrap()
            .to_string()
    };
    assert!(summary("focused_intent_set").starts_with("Focus"));
    assert!(summary("current_release_set").starts_with("Current"));
    assert!(summary("listening_mode_set").contains("paused"));
}

#[test]
fn reboot_replays_the_same_listening_state() {
    let dir = tempfile::tempdir().unwrap();
    let (intent, mix) = (Uuid::new_v4(), Uuid::new_v4());
    let device_id;
    {
        let mut session = start(dir.path());
        device_id = session.device_id.clone();
        focus(&mut session, intent);
        current(&mut session, Some(mix));
        mode(&mut session, "playing");
    }
    let session = start(dir.path());
    assert_eq!(
        listening(&session),
        (json!(intent.to_string()), json!(mix.to_string()), json!("playing"))
    );
    assert_eq!(snapshot(&session)["listening_device_id"], json!(device_id));
}

#[test]
fn each_event_notifies_playlog_player_and_activity() {
    let _g = GLOBAL.lock().unwrap_or_else(|e| e.into_inner());
    let abi_dir = tempfile::tempdir().unwrap();
    let name = CString::new("notices").unwrap();
    let data_dir = CString::new(abi_dir.path().to_str().unwrap()).unwrap();
    tunebag_core_free_string(tunebag_core_bridge_start(name.as_ptr(), data_dir.as_ptr(), false));
    assert!(tunebag_core_bridge_subscribe_notices(on_notice, std::ptr::null_mut()));

    let dir = tempfile::tempdir().unwrap();
    let mut session = start(dir.path());
    notice::flush();
    take_sections();

    focus(&mut session, Uuid::new_v4());
    notice::flush();
    assert_eq!(take_sections(), vec!["playlog", "activity", "player"]);

    current(&mut session, Some(Uuid::new_v4()));
    notice::flush();
    assert_eq!(take_sections(), vec!["playlog", "activity", "player"]);

    mode(&mut session, "playing");
    notice::flush();
    assert_eq!(take_sections(), vec!["playlog", "activity", "player"]);

    tunebag_core_bridge_unsubscribe_notices();
    tunebag_core_bridge_stop();
}
