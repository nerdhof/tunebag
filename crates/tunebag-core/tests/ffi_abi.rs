//! C ABI seam (`tunebag_core_bridge_*`): what the Swift/Kotlin hosts actually call.
//! One test only: the ABI owns a process-global session.

use std::ffi::{CStr, CString};
use std::os::raw::c_char;


use tunebag_core::ffi::{
    tunebag_core_bridge_invoke_json, tunebag_core_bridge_ping, tunebag_core_bridge_start,
    tunebag_core_bridge_stop, tunebag_core_free_string, tunebag_core_last_error,
};

fn take(ptr: *mut c_char) -> Option<String> {
    if ptr.is_null() {
        return None;
    }
    let s = unsafe { CStr::from_ptr(ptr) }.to_str().unwrap().to_string();
    tunebag_core_free_string(ptr);
    Some(s)
}

fn last_error() -> String {
    unsafe { CStr::from_ptr(tunebag_core_last_error()) }
        .to_str()
        .unwrap()
        .to_string()
}

/// The checked-in C header is the Swift/Kotlin contract: it must name the invoke entry point and
/// the explicit `origin_fetch` start argument (never an env switch).
#[test]
fn c_header_documents_invoke_and_explicit_origin_fetch() {
    let header = include_str!("../include/tunebag_core.h");
    assert!(header.contains("tunebag_core_bridge_invoke_json"));
    assert!(header.contains("bool origin_fetch"));
}

fn invoke(method: &str) -> Option<String> {
    let m = CString::new(method).unwrap();
    take(tunebag_core_bridge_invoke_json(m.as_ptr(), std::ptr::null()))
}

#[test]
fn fresh_start_through_c_abi_restricted_then_full() {
    let dir = tempfile::tempdir().unwrap();
    let name = CString::new("abi").unwrap();
    let data_dir = CString::new(dir.path().to_str().unwrap()).unwrap();

    // Restricted-style start: origin_fetch=false on a brand-new directory.
    let started = take(tunebag_core_bridge_start(
        name.as_ptr(),
        data_dir.as_ptr(),
        false,
    ))
    .unwrap_or_else(|| panic!("start failed: {}", last_error()));
    let meta: serde_json::Value = serde_json::from_str(&started).unwrap();
    let device_id = meta["deviceId"].as_str().unwrap().to_string();
    assert_eq!(device_id.len(), 36);
    assert!(tunebag_core_bridge_ping());
    assert_eq!(invoke("capabilities").unwrap(), r#"{"origin_fetch":false}"#);
    let intents: serde_json::Value = serde_json::from_str(&invoke("intents").unwrap()).unwrap();
    assert_eq!(intents.as_array().unwrap().len(), 1);
    assert_eq!(intents[0]["name"], "Explore");
    assert_eq!(
        intents[0]["id"],
        "00000000-0000-4000-8000-000000000001"
    );

    // Intent create is implemented: empty args refuse (name required).
    assert!(invoke("intentCreate").is_none());
    let err = last_error();
    assert!(err.contains("name"), "intentCreate empty args: {err}");
    let snap = invoke("intentsSnapshot").unwrap();
    assert!(snap.contains("\"intents\""), "{snap}");
    // Unknown: distinct message.
    assert!(invoke("nope").is_none());
    assert!(last_error().contains("unknown bridge method: nope"));

    tunebag_core_bridge_stop();
    assert!(!tunebag_core_bridge_ping());

    // Same bag, now Full: same device id, capability follows the new argument.
    let again = take(tunebag_core_bridge_start(
        name.as_ptr(),
        data_dir.as_ptr(),
        true,
    ))
    .unwrap();
    let meta: serde_json::Value = serde_json::from_str(&again).unwrap();
    assert_eq!(meta["deviceId"].as_str().unwrap(), device_id);
    assert_eq!(invoke("capabilities").unwrap(), r#"{"origin_fetch":true}"#);
    tunebag_core_bridge_stop();
}
