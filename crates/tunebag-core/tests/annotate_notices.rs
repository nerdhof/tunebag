//! Annotate verbs notify the Shell by section id, so `ShellViewHub` soft-applies the sections
//! the Catalog change touched (Python `_VIEW_SECTIONS_FOR_EVENT`) and no others. A repeat that
//! appends no Event stays silent.

mod common;

use std::collections::BTreeSet;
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

fn seen() -> BTreeSet<String> {
    notice::flush();
    std::mem::take(&mut *SEEN.lock().unwrap())
        .iter()
        .map(|s| serde_json::from_str::<Value>(s).unwrap()["section"].as_str().unwrap().to_string())
        .collect()
}

fn sections(ids: &[&str]) -> BTreeSet<String> {
    ids.iter().map(|s| s.to_string()).collect()
}

/// Wait out the background Cache fill a Reject / Drop kicks so its notices cannot leak into
/// the next assertion.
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
fn annotate_verbs_notify_exactly_the_sections_their_events_touch() {
    let _g = GLOBAL.lock().unwrap_or_else(|e| e.into_inner());
    let abi_dir = tempfile::tempdir().unwrap();
    let name = CString::new("notices").unwrap();
    let data_dir = CString::new(abi_dir.path().to_str().unwrap()).unwrap();
    tunebag_core_free_string(tunebag_core_bridge_start(name.as_ptr(), data_dir.as_ptr(), false));
    assert!(tunebag_core_bridge_subscribe_notices(on_notice, std::ptr::null_mut()));

    let mut bag = bag(6, 3, 3);
    let mix = |bag: &Bag, n: usize| bag.mixes[n].to_string();
    settle(&mut bag);

    // Rate / Tag change Mix rows, Playlog stars, and Activity Event feed.
    bag.invoke("mixRate", json!({ "mixId": mix(&bag, 0), "stars": 5 }));
    assert_eq!(seen(), sections(&["mixes", "playlog", "activity"]), "mixRate");
    bag.invoke("mixTag", json!({ "mixId": mix(&bag, 0), "tag": "house" }));
    assert_eq!(seen(), sections(&["mixes", "playlog", "activity"]), "mixTag");
    bag.invoke("mixTag", json!({ "mixId": mix(&bag, 0), "tag": "house" }));
    assert_eq!(seen(), sections(&[]), "a repeated Tag appends nothing and says nothing");
    bag.invoke("mixUntag", json!({ "mixId": mix(&bag, 0), "tag": "house" }));
    assert_eq!(seen(), sections(&["mixes", "playlog", "activity"]), "mixUntag");

    // Reject also re-queues (Sequence / Assignment Events) and re-kicks the Cache.
    bag.invoke("mixReject", json!({ "mixId": mix(&bag, 1) }));
    let rejected = seen();
    for section in ["mixes", "playlog", "intents", "cache", "activity"] {
        assert!(rejected.contains(section), "mixReject missing {section}: {rejected:?}");
    }
    settle(&mut bag);

    bag.invoke("mixUnreject", json!({ "mixId": mix(&bag, 1) }));
    let unrejected = seen();
    // Sequence-neutral: MixUnrejected marks mixes/playlog/activity only (no Sequence Events).
    assert_eq!(
        unrejected,
        sections(&["mixes", "playlog", "activity"]),
        "mixUnreject"
    );
    settle(&mut bag);

    // Drop only changes the queue: no Mix row changed.
    let queued = bag.rows().last().unwrap().1.clone();
    bag.invoke(
        "intentSequenceDrop",
        json!({ "intentId": bag.intent.to_string(), "mixId": queued }),
    );
    let dropped = seen();
    for section in ["intents", "cache", "playlog", "activity"] {
        assert!(dropped.contains(section), "intentSequenceDrop missing {section}: {dropped:?}");
    }
    assert!(!dropped.contains("mixes"), "Drop writes no Mix Event: {dropped:?}");

    // Queue uses the same Sequence / Assignment Events as Drop (ADR-0012).
    // Move an earlier upcoming row to the back so fillup emits Sequence/Assignment Events
    // (queueing the last row is a no-op when Un-reject no longer rebuilds the queue).
    let to_queue = bag
        .rows()
        .into_iter()
        .find(|(offset, _)| *offset >= 0)
        .expect("upcoming row")
        .1;
    bag.invoke(
        "intentSequenceQueue",
        json!({
            "intentId": bag.intent.to_string(),
            "mixId": to_queue,
            "position": "back",
        }),
    );
    let queued = seen();
    for section in ["intents", "cache", "playlog", "activity"] {
        assert!(queued.contains(section), "intentSequenceQueue missing {section}: {queued:?}");
    }
    assert!(!queued.contains("mixes"), "Queue writes no Mix Event: {queued:?}");

    tunebag_core_bridge_unsubscribe_notices();
    tunebag_core_bridge_stop();
}

/// Soft -> Hard deletes File bytes outside any annotate verb (Sync / fill kick), so those
/// paths must tell the Shell the Cache changed; it only learns from notices.
#[test]
fn a_hard_reject_sweep_on_sync_notifies_the_cache_section() {
    let _g = GLOBAL.lock().unwrap_or_else(|e| e.into_inner());
    let abi_dir = tempfile::tempdir().unwrap();
    let name = CString::new("notices").unwrap();
    let data_dir = CString::new(abi_dir.path().to_str().unwrap()).unwrap();
    tunebag_core_free_string(tunebag_core_bridge_start(name.as_ptr(), data_dir.as_ptr(), false));
    assert!(tunebag_core_bridge_subscribe_notices(on_notice, std::ptr::null_mut()));

    let mut bag = bag(4, 3, 3);
    bag.invoke("mixReject", json!({ "mixId": bag.mixes[1].to_string() }));
    settle(&mut bag);
    bag.session.advance_clock_seconds(301);
    seen();

    bag.invoke("syncCatalog", json!({}));
    let swept = seen();
    assert!(swept.contains("cache"), "Hard Reject sweep on Sync must notify cache: {swept:?}");

    tunebag_core_bridge_unsubscribe_notices();
    tunebag_core_bridge_stop();
}
