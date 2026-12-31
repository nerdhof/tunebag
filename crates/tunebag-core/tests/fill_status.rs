//! `fillStatus` is what the Shell's Peer-online notification reads on every `cache` notice, so
//! the last notice of a fill pass must already observe the pass as over.
//!
//! One test per binary: the notice subscriber is process-global.

use std::ffi::{CStr, CString};
use std::os::raw::{c_char, c_void};
use std::sync::Mutex;
use std::time::{Duration, Instant};

use serde_json::{json, Value};
use tunebag_core::ffi::{
    tunebag_core_bridge_start, tunebag_core_bridge_stop, tunebag_core_bridge_subscribe_notices,
    tunebag_core_bridge_unsubscribe_notices, tunebag_core_free_string,
};
use tunebag_core::CoreSession;

static SESSION: Mutex<Option<CoreSession>> = Mutex::new(None);
/// `fill_in_progress` as each `cache` notice's subscriber saw it.
static SEEN: Mutex<Vec<bool>> = Mutex::new(Vec::new());

fn fill_status() -> Value {
    let mut session = SESSION.lock().unwrap();
    session.as_mut().unwrap().invoke("fillStatus", &json!({})).expect("fillStatus")
}

extern "C" fn on_notice(json: *const c_char, _ctx: *mut c_void) {
    let s = unsafe { CStr::from_ptr(json) }.to_str().unwrap();
    let section = serde_json::from_str::<Value>(s).unwrap()["section"].clone();
    if section == "cache" {
        let busy = fill_status()["fill_in_progress"] == json!(true);
        SEEN.lock().unwrap().push(busy);
    }
}

#[test]
fn the_last_cache_notice_of_a_fill_pass_reports_it_over() {
    // The ABI session only anchors the subscription; the Device under test is a CoreSession.
    let abi_dir = tempfile::tempdir().unwrap();
    let name = CString::new("notices").unwrap();
    let data_dir = CString::new(abi_dir.path().to_str().unwrap()).unwrap();
    tunebag_core_free_string(tunebag_core_bridge_start(name.as_ptr(), data_dir.as_ptr(), false));

    let dir = tempfile::tempdir().unwrap();
    let session = CoreSession::start("listener", dir.path().to_path_buf(), false).unwrap();
    *SESSION.lock().unwrap() = Some(session);
    assert_eq!(fill_status(), json!({ "fill_in_progress": false, "downloads": [] }));
    assert!(tunebag_core_bridge_subscribe_notices(on_notice, std::ptr::null_mut()));

    SESSION.lock().unwrap().as_mut().unwrap().invoke("requestFill", &json!({})).unwrap();
    let deadline = Instant::now() + Duration::from_secs(5);
    while fill_status()["fill_in_progress"] == json!(true) {
        assert!(Instant::now() < deadline, "fill did not finish");
        std::thread::sleep(Duration::from_millis(5));
    }
    // Let the fill thread deliver what it marked; unsubscribe waits for a running callback.
    std::thread::sleep(Duration::from_millis(200));
    tunebag_core_bridge_unsubscribe_notices();

    let seen = SEEN.lock().unwrap().clone();
    assert_eq!(seen.last(), Some(&false), "cache notices saw {seen:?}");

    SESSION.lock().unwrap().take();
    tunebag_core_bridge_stop();
}
