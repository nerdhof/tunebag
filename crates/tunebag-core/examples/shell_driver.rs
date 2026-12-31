//! Line-oriented Rust "Shell" for interop tests (`tests/tunebag_core_shell.py`).
//!
//! It drives the same C ABI a Flutter host calls (`tunebag_core_bridge_*`), but over
//! stdin/stdout so a Python test can play the Peer in the same sitting. One JSON object per
//! line in, one JSON reply per line out:
//!
//! * `{"cmd":"start","name":..,"data_dir":..,"origin_fetch":bool}` -> `{"ok": <start json>}`
//! * `{"cmd":"invoke","method":..,"args":{..}}` -> `{"ok": <value>}` | `{"error": "<last error>"}`
//! * `{"cmd":"notices"}` -> `{"ok": ["peers", ..]}` (section ids since the last drain)
//! * `{"cmd":"stop"}` -> `{"ok": true}`; EOF stops too.
//!
//! The process owns the Rust SQLite connection, so a Python test never loads two SQLite
//! runtimes into one interpreter.

use std::ffi::{CStr, CString};
use std::io::{BufRead, Write};
use std::os::raw::{c_char, c_void};
use std::sync::Mutex;

use serde_json::{json, Value};
use tunebag_core::ffi::{
    tunebag_core_bridge_invoke_json, tunebag_core_bridge_start, tunebag_core_bridge_stop,
    tunebag_core_bridge_subscribe_notices, tunebag_core_free_string, tunebag_core_last_error,
};

static NOTICES: Mutex<Vec<String>> = Mutex::new(Vec::new());

extern "C" fn on_notice(json: *const c_char, _ctx: *mut c_void) {
    let raw = unsafe { CStr::from_ptr(json) }.to_string_lossy().into_owned();
    if let Ok(v) = serde_json::from_str::<Value>(&raw) {
        if let Some(section) = v["section"].as_str() {
            NOTICES.lock().unwrap().push(section.to_string());
        }
    }
}

fn take(ptr: *mut c_char) -> Result<String, String> {
    if ptr.is_null() {
        let err = unsafe { CStr::from_ptr(tunebag_core_last_error()) };
        return Err(err.to_string_lossy().into_owned());
    }
    let s = unsafe { CStr::from_ptr(ptr) }.to_string_lossy().into_owned();
    tunebag_core_free_string(ptr);
    Ok(s)
}

fn handle(cmd: &Value) -> Value {
    match cmd["cmd"].as_str().unwrap_or("") {
        "start" => {
            let name = CString::new(cmd["name"].as_str().unwrap_or("shell")).unwrap();
            let dir = CString::new(cmd["data_dir"].as_str().unwrap_or("")).unwrap();
            let origin = cmd["origin_fetch"].as_bool().unwrap_or(true);
            match take(tunebag_core_bridge_start(name.as_ptr(), dir.as_ptr(), origin)) {
                Ok(raw) => {
                    tunebag_core_bridge_subscribe_notices(on_notice, std::ptr::null_mut());
                    // As the native hosts do: warm boot before any other call.
                    if let Err(e) = take(tunebag_core_bridge_invoke_json(
                        c"warmBoot".as_ptr(),
                        std::ptr::null(),
                    )) {
                        return json!({ "error": e });
                    }
                    json!({ "ok": serde_json::from_str::<Value>(&raw).unwrap() })
                }
                Err(e) => json!({ "error": e }),
            }
        }
        "invoke" => {
            let method = CString::new(cmd["method"].as_str().unwrap_or("")).unwrap();
            let args = CString::new(cmd["args"].to_string()).unwrap();
            match take(tunebag_core_bridge_invoke_json(method.as_ptr(), args.as_ptr())) {
                Ok(raw) => json!({ "ok": serde_json::from_str::<Value>(&raw).unwrap() }),
                Err(e) => json!({ "error": e }),
            }
        }
        "notices" => {
            let drained: Vec<String> = std::mem::take(&mut *NOTICES.lock().unwrap());
            json!({ "ok": drained })
        }
        "stop" => {
            tunebag_core_bridge_stop();
            json!({ "ok": true })
        }
        other => json!({ "error": format!("unknown cmd {other:?}") }),
    }
}

fn main() {
    let stdin = std::io::stdin();
    let mut stdout = std::io::stdout();
    for line in stdin.lock().lines() {
        let Ok(line) = line else { break };
        if line.trim().is_empty() {
            continue;
        }
        let reply = match serde_json::from_str::<Value>(&line) {
            Ok(cmd) => handle(&cmd),
            Err(e) => json!({ "error": format!("bad json: {e}") }),
        };
        writeln!(stdout, "{reply}").unwrap();
        stdout.flush().unwrap();
    }
    tunebag_core_bridge_stop();
}
