//! Section-notice seam: `tunebag_core_bridge_{subscribe,unsubscribe}_notices` as the Swift
//! host calls them. The ABI owns a process-global session and notice slot, so the tests in
//! this binary serialize on `GLOBAL`.
//!
//! `notice::emit` stands in for an emitter here (the real ones are the mutating verbs, covered
//! in `annotate_notices` / `listen_notices` / `event_notices`). Payload is ids only:
//! `{"section":"<id>"}` (same as Python's embed).

use std::ffi::{CStr, CString};
use std::os::raw::{c_char, c_void};
use std::sync::Mutex;

use tunebag_core::ffi::{
    tunebag_core_bridge_start, tunebag_core_bridge_stop, tunebag_core_bridge_subscribe_notices,
    tunebag_core_bridge_unsubscribe_notices, tunebag_core_free_string, tunebag_core_last_error,
};
use tunebag_core::notice::{emit, Section};

static GLOBAL: Mutex<()> = Mutex::new(());

/// Collects every JSON payload the host callback receives. Leaked-box ctx, like Swift's
/// retained `NoticeBox`.
struct Sink(Mutex<Vec<String>>);

extern "C" fn on_notice(json: *const c_char, ctx: *mut c_void) {
    let sink = unsafe { &*(ctx as *const Sink) };
    let s = unsafe { CStr::from_ptr(json) }.to_str().unwrap().to_string();
    sink.0.lock().unwrap().push(s);
}

fn sink() -> Box<Sink> {
    Box::new(Sink(Mutex::new(Vec::new())))
}

fn subscribe(sink: &Sink) -> bool {
    tunebag_core_bridge_subscribe_notices(on_notice, sink as *const Sink as *mut c_void)
}

fn seen(sink: &Sink) -> Vec<String> {
    sink.0.lock().unwrap().clone()
}

fn last_error() -> String {
    unsafe { CStr::from_ptr(tunebag_core_last_error()) }
        .to_str()
        .unwrap()
        .to_string()
}

fn start(dir: &std::path::Path) {
    let name = CString::new("notices").unwrap();
    let data_dir = CString::new(dir.to_str().unwrap()).unwrap();
    let out = tunebag_core_bridge_start(name.as_ptr(), data_dir.as_ptr(), false);
    assert!(!out.is_null(), "start failed: {}", last_error());
    tunebag_core_free_string(out);
}

#[test]
fn subscribe_emit_delivers_section_id_only() {
    let _g = GLOBAL.lock().unwrap_or_else(|e| e.into_inner());
    let dir = tempfile::tempdir().unwrap();
    start(dir.path());

    let sink = sink();
    assert!(subscribe(&sink), "subscribe failed: {}", last_error());
    emit(&[Section::Mixes]);

    assert_eq!(seen(&sink), vec![r#"{"section":"mixes"}"#.to_string()]);

    tunebag_core_bridge_unsubscribe_notices();
    tunebag_core_bridge_stop();
}

#[test]
fn subscribe_before_start_fails_loudly() {
    let _g = GLOBAL.lock().unwrap_or_else(|e| e.into_inner());
    tunebag_core_bridge_stop();

    let sink = sink();
    assert!(!subscribe(&sink));
    assert!(last_error().contains("device core bridge not started"), "{}", last_error());
    emit(&[Section::Mixes]);
    assert!(seen(&sink).is_empty());
}

#[test]
fn unsubscribe_stops_push_and_is_idempotent() {
    let _g = GLOBAL.lock().unwrap_or_else(|e| e.into_inner());
    let dir = tempfile::tempdir().unwrap();
    start(dir.path());

    let sink = sink();
    assert!(subscribe(&sink));
    tunebag_core_bridge_unsubscribe_notices();
    tunebag_core_bridge_unsubscribe_notices();
    emit(&[Section::Mixes]);
    assert!(seen(&sink).is_empty());

    tunebag_core_bridge_stop();
    tunebag_core_bridge_unsubscribe_notices(); // after stop: still safe
}

#[test]
fn stop_ends_push_and_restart_resubscribes_cleanly() {
    let _g = GLOBAL.lock().unwrap_or_else(|e| e.into_inner());
    let dir = tempfile::tempdir().unwrap();
    start(dir.path());

    let first = sink();
    assert!(subscribe(&first));
    tunebag_core_bridge_stop();
    emit(&[Section::Mixes]);
    assert!(seen(&first).is_empty(), "stop must end the push");

    start(dir.path());
    emit(&[Section::Mixes]);
    assert!(seen(&first).is_empty(), "restart must not revive the old subscription");

    let second = sink();
    assert!(subscribe(&second));
    emit(&[Section::Peers]);
    assert_eq!(seen(&second), vec![r#"{"section":"peers"}"#.to_string()]);
    assert!(seen(&first).is_empty());

    tunebag_core_bridge_unsubscribe_notices();
    tunebag_core_bridge_stop();
}

#[test]
fn second_subscribe_replaces_first() {
    let _g = GLOBAL.lock().unwrap_or_else(|e| e.into_inner());
    let dir = tempfile::tempdir().unwrap();
    start(dir.path());

    let first = sink();
    let second = sink();
    assert!(subscribe(&first));
    assert!(subscribe(&second));
    emit(&[Section::Cache]);
    assert!(seen(&first).is_empty());
    assert_eq!(seen(&second), vec![r#"{"section":"cache"}"#.to_string()]);

    tunebag_core_bridge_unsubscribe_notices();
    tunebag_core_bridge_stop();
}

#[test]
fn marks_coalesce_and_flush_in_fixed_section_order() {
    let _g = GLOBAL.lock().unwrap_or_else(|e| e.into_inner());
    let dir = tempfile::tempdir().unwrap();
    start(dir.path());

    let sink = sink();
    assert!(subscribe(&sink));
    // Python `_SECTION_ORDER`: mixes, playlog, intents, peers, cache, activity,
    // pairing_session, player. Marked out of order and with a duplicate.
    emit(&[Section::Player, Section::Mixes, Section::PairingSession, Section::Mixes, Section::Playlog]);
    let ids: Vec<String> = seen(&sink)
        .iter()
        .map(|j| serde_json::from_str::<serde_json::Value>(j).unwrap()["section"].as_str().unwrap().to_string())
        .collect();
    assert_eq!(ids, ["mixes", "playlog", "pairing_session", "player"]);
    for j in seen(&sink) {
        let v: serde_json::Value = serde_json::from_str(&j).unwrap();
        assert_eq!(v.as_object().unwrap().len(), 1, "ids only: {j}");
    }

    tunebag_core_bridge_unsubscribe_notices();
    tunebag_core_bridge_stop();
}

#[test]
fn invoke_flushes_marked_sections_after_releasing_the_session_lock() {
    use tunebag_core::ffi::tunebag_core_bridge_invoke_json;
    use tunebag_core::notice::mark;

    let _g = GLOBAL.lock().unwrap_or_else(|e| e.into_inner());
    let dir = tempfile::tempdir().unwrap();
    start(dir.path());

    // The callback re-enters `invoke`: it deadlocks if flush ran under the SESSION lock.
    extern "C" fn reentrant(json: *const c_char, ctx: *mut c_void) {
        let m = CString::new("capabilities").unwrap();
        let out = tunebag_core_bridge_invoke_json(m.as_ptr(), std::ptr::null());
        assert!(!out.is_null());
        tunebag_core_free_string(out);
        on_notice(json, ctx);
    }
    let sink = sink();
    assert!(tunebag_core_bridge_subscribe_notices(
        reentrant,
        &*sink as *const Sink as *mut c_void
    ));

    mark(&[Section::Intents]); // what a mutating invoke path will do
    let m = CString::new("capabilities").unwrap();
    let out = tunebag_core_bridge_invoke_json(m.as_ptr(), std::ptr::null());
    assert!(!out.is_null());
    tunebag_core_free_string(out);

    assert_eq!(seen(&sink), vec![r#"{"section":"intents"}"#.to_string()]);

    tunebag_core_bridge_unsubscribe_notices();
    tunebag_core_bridge_stop();
}

#[test]
fn unsubscribe_waits_for_a_running_callback() {
    use std::sync::atomic::{AtomicBool, Ordering};
    use std::time::Duration;

    static ENTERED: AtomicBool = AtomicBool::new(false);
    static DONE: AtomicBool = AtomicBool::new(false);
    extern "C" fn slow(_json: *const c_char, _ctx: *mut c_void) {
        ENTERED.store(true, Ordering::SeqCst);
        std::thread::sleep(Duration::from_millis(300));
        DONE.store(true, Ordering::SeqCst);
    }

    let _g = GLOBAL.lock().unwrap_or_else(|e| e.into_inner());
    let dir = tempfile::tempdir().unwrap();
    start(dir.path());
    assert!(tunebag_core_bridge_subscribe_notices(slow, std::ptr::null_mut()));

    let emitter = std::thread::spawn(|| emit(&[Section::Mixes]));
    while !ENTERED.load(Ordering::SeqCst) {
        std::thread::yield_now();
    }
    tunebag_core_bridge_unsubscribe_notices();
    assert!(
        DONE.load(Ordering::SeqCst),
        "unsubscribe returned while the callback was still running"
    );
    emitter.join().unwrap();
    tunebag_core_bridge_stop();
}

#[test]
fn background_discovery_reports_completion_as_a_peers_notice() {
    use tunebag_core::ffi::tunebag_core_bridge_invoke_json;

    let _g = GLOBAL.lock().unwrap_or_else(|e| e.into_inner());
    let dir = tempfile::tempdir().unwrap();
    start(dir.path());

    let sink = sink();
    assert!(subscribe(&sink));
    // An ad nobody answers: the pass changes nothing and still says it ended.
    let method = CString::new("refreshDiscovery").unwrap();
    let args = CString::new(r#"{"ads":[{"locator":"https://127.0.0.1:1"}]}"#).unwrap();
    let out = tunebag_core_bridge_invoke_json(method.as_ptr(), args.as_ptr());
    assert!(!out.is_null(), "{}", last_error());
    tunebag_core_free_string(out);

    let deadline = std::time::Instant::now() + std::time::Duration::from_secs(5);
    while !seen(&sink).contains(&r#"{"section":"peers"}"#.to_string()) {
        assert!(std::time::Instant::now() < deadline, "no peers notice: {:?}", seen(&sink));
        std::thread::sleep(std::time::Duration::from_millis(5));
    }

    tunebag_core_bridge_unsubscribe_notices();
    tunebag_core_bridge_stop();
}
