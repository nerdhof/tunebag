//! Play signals notify the Shell by section id (Python `_mark_view_sections`): the Shell
//! refreshes Player / Playlog from notices, not from invoke responses, so a transport verb
//! without them looks stuck. Playhead ticks stay silent (they once froze the companion).

mod common;

use std::ffi::{CStr, CString};
use std::os::raw::{c_char, c_void};
use std::sync::Mutex;
use std::time::{Duration, Instant};

use common::*;
use serde_json::{json, Value};
use tunebag_core::ffi::{
    tunebag_core_bridge_start, tunebag_core_bridge_stop, tunebag_core_bridge_subscribe_notices,
    tunebag_core_bridge_unsubscribe_notices, tunebag_core_free_string,
};
use tunebag_core::notice;

static GLOBAL: Mutex<()> = Mutex::new(());
static SEEN: Mutex<Vec<String>> = Mutex::new(Vec::new());

extern "C" fn on_notice(json: *const c_char, _ctx: *mut c_void) {
    let s = unsafe { CStr::from_ptr(json) }.to_str().unwrap().to_string();
    SEEN.lock().unwrap().push(s);
}

fn seen() -> Vec<String> {
    notice::flush();
    std::mem::take(&mut *SEEN.lock().unwrap())
        .iter()
        .map(|s| serde_json::from_str::<Value>(s).unwrap()["section"].as_str().unwrap().to_string())
        .collect()
}

/// Wait for the background Cache fill a transport verb kicks to finish, so its own notices
/// cannot leak into the next assertion.
fn settle(bag: &mut Bag) {
    let deadline = Instant::now() + Duration::from_secs(5);
    while bag.invoke("cacheSnapshot", json!({}))["fill_in_progress"] == json!(true) {
        assert!(Instant::now() < deadline, "fill never settled");
        std::thread::sleep(Duration::from_millis(10));
    }
    std::thread::sleep(Duration::from_millis(50));
    seen();
}

#[test]
fn transport_verbs_notify_player_and_playlog_and_playhead_ticks_stay_silent() {
    let _g = GLOBAL.lock().unwrap_or_else(|e| e.into_inner());
    // The ABI session only anchors the subscription; the bag under test is a CoreSession.
    let abi_dir = tempfile::tempdir().unwrap();
    let name = CString::new("notices").unwrap();
    let data_dir = CString::new(abi_dir.path().to_str().unwrap()).unwrap();
    tunebag_core_free_string(tunebag_core_bridge_start(name.as_ptr(), data_dir.as_ptr(), false));
    assert!(tunebag_core_bridge_subscribe_notices(on_notice, std::ptr::null_mut()));

    let mut bag = bag(4, 3, 4);
    seen();

    bag.begin(bag.mixes[0]);
    let after_begin = seen();
    assert!(after_begin.contains(&"player".to_string()), "{after_begin:?}");
    assert!(after_begin.contains(&"playlog".to_string()), "{after_begin:?}");
    settle(&mut bag);

    bag.invoke("reportPlayhead", json!({ "positionSeconds": 12.0 }));
    assert_eq!(seen(), Vec::<String>::new(), "playhead ticks never notify");

    bag.invoke("seek", json!({ "positionSeconds": 30.0 }));
    assert_eq!(seen(), vec!["player"], "seek moves the Player only");

    bag.invoke("pause", json!({}));
    let paused = seen();
    assert!(paused.contains(&"player".to_string()) && paused.contains(&"playlog".to_string()), "{paused:?}");

    // Mark played also changes Catalog rows, the Sequences and Assignments, and the Cache.
    bag.invoke("markPlayed", json!({}));
    let marked = seen();
    for section in ["mixes", "playlog", "intents", "cache", "player"] {
        assert!(marked.contains(&section.to_string()), "markPlayed missing {section}: {marked:?}");
    }
    settle(&mut bag);

    bag.invoke("stop", json!({}));
    let stopped = seen();
    assert!(stopped.contains(&"player".to_string()) && stopped.contains(&"playlog".to_string()), "{stopped:?}");

    tunebag_core_bridge_unsubscribe_notices();
    tunebag_core_bridge_stop();
}
