//! Applied Events mark the section notices Python's `_VIEW_SECTIONS_FOR_EVENT` marks
//! (ids only; delivered by the host's `notice::flush`, which `invoke_json` calls).
//!
//! This file drives the Journal directly: Events go in through `CoreSession::append_local` /
//! `ingest_events` and the flush is done by hand (the ABI flushes after every invoke; the verbs
//! are covered in `annotate_notices` / `listen_notices`).

use std::ffi::{CStr, CString};
use std::os::raw::{c_char, c_void};
use std::sync::Mutex;

use serde_json::{json, Value};
use tunebag_core::ffi::{
    tunebag_core_bridge_start, tunebag_core_bridge_stop, tunebag_core_bridge_subscribe_notices,
    tunebag_core_bridge_unsubscribe_notices, tunebag_core_free_string,
};
use tunebag_core::notice;
use tunebag_core::{CoreSession, Event, EventType};

const FIXTURE: &str = include_str!("fixtures/python_signed_events.json");
static GLOBAL: Mutex<()> = Mutex::new(());
static SEEN: Mutex<Vec<String>> = Mutex::new(Vec::new());

extern "C" fn on_notice(json: *const c_char, _ctx: *mut c_void) {
    let s = unsafe { CStr::from_ptr(json) }.to_str().unwrap().to_string();
    SEEN.lock().unwrap().push(s);
}

fn take_seen() -> Vec<String> {
    std::mem::take(&mut *SEEN.lock().unwrap())
}

fn sections(raw: Vec<String>) -> Vec<String> {
    raw.iter()
        .map(|s| serde_json::from_str::<Value>(s).unwrap()["section"].as_str().unwrap().to_string())
        .collect()
}

#[test]
fn applied_events_notify_their_sections_and_playhead_stays_silent() {
    let _g = GLOBAL.lock().unwrap_or_else(|e| e.into_inner());
    // The ABI session is only the subscription anchor; Events go through a CoreSession.
    let abi_dir = tempfile::tempdir().unwrap();
    let name = CString::new("notices").unwrap();
    let data_dir = CString::new(abi_dir.path().to_str().unwrap()).unwrap();
    tunebag_core_free_string(tunebag_core_bridge_start(name.as_ptr(), data_dir.as_ptr(), false));
    assert!(tunebag_core_bridge_subscribe_notices(on_notice, std::ptr::null_mut()));

    let dir = tempfile::tempdir().unwrap();
    let mut session = CoreSession::start("events", dir.path().to_path_buf(), true).unwrap();
    let fixture: Value = serde_json::from_str(FIXTURE).unwrap();
    let mix = "22222222-2222-4222-8222-222222222222";
    // Drain first-boot Explore seed notices from ABI + CoreSession starts.
    notice::flush();
    take_seen();

    let author = &fixture["authors"][0];
    session
        .append_local(
            EventType::DevicePaired,
            json!({"id": author["id"], "name": author["name"], "public_key_pem": author["public_key_pem"]}),
        )
        .unwrap();
    notice::flush();
    assert_eq!(sections(take_seen()), vec!["peers", "activity"]);

    session.append_local(EventType::MixRated, json!({"mix_id": mix, "stars": 4})).unwrap();
    notice::flush();
    assert_eq!(
        sections(take_seen()),
        vec!["mixes", "playlog", "activity", "player"]
    );

    // Foreign Events notify too: the Python author's Catalog adds and intent upsert.
    let events: Vec<Event> = fixture["events"]
        .as_array()
        .unwrap()
        .iter()
        .filter(|e| e["device_id"] == author["id"])
        .map(|e| serde_json::from_value(e.clone()).unwrap())
        .collect();
    session.ingest_events(events).unwrap();
    notice::flush();
    assert_eq!(
        sections(take_seen()),
        vec!["mixes", "playlog", "intents", "cache", "activity", "player"]
    );

    session
        .append_local(EventType::Playhead, json!({"mix_id": mix, "position_seconds": 9.5}))
        .unwrap();
    notice::flush();
    assert_eq!(
        sections(take_seen()),
        Vec::<String>::new(),
        "playhead has no Catalog or Activity notice"
    );

    tunebag_core_bridge_unsubscribe_notices();
    tunebag_core_bridge_stop();
}
