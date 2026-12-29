use std::ffi::{CStr, CString};
use std::os::raw::{c_char, c_void};
use std::path::PathBuf;
use std::sync::Mutex;

use serde_json::Value;

use crate::error::{clear_last_error, last_error, set_last_error};
use crate::session::{default_data_dir, CoreSession};
use crate::catalog::CoreError;
use crate::notice::{self, NoticeCb};

static INIT: Mutex<bool> = Mutex::new(false);
static SESSION: Mutex<Option<CoreSession>> = Mutex::new(None);

fn cstr_or_null(s: String) -> *mut c_char {
    match CString::new(s) {
        Ok(c) => c.into_raw(),
        Err(_) => std::ptr::null_mut(),
    }
}

fn parse_args(arguments_json: *const c_char) -> Result<Value, String> {
    if arguments_json.is_null() {
        return Ok(Value::Object(Default::default()));
    }
    let raw = unsafe { CStr::from_ptr(arguments_json) }
        .to_str()
        .map_err(|e| e.to_string())?;
    if raw.trim().is_empty() {
        return Ok(Value::Object(Default::default()));
    }
    let value: Value = serde_json::from_str(raw).map_err(|e| e.to_string())?;
    if !value.is_object() {
        return Err("arguments must be a JSON object".into());
    }
    Ok(value)
}

#[no_mangle]
pub extern "C" fn tunebag_core_ensure_initialized() -> bool {
    let Ok(mut slot) = INIT.lock() else {
        return false;
    };
    *slot = true;
    clear_last_error();
    true
}

#[no_mangle]
pub extern "C" fn tunebag_core_bridge_start(
    name: *const c_char,
    data_dir: *const c_char,
    origin_fetch: bool,
) -> *mut c_char {
    clear_last_error();
    let result = (|| {
        if name.is_null() {
            return Err(CoreError::BagNotReady("name is null".into()));
        }
        let name = unsafe { CStr::from_ptr(name) }
            .to_str()
            .map_err(|e| CoreError::BagNotReady(e.to_string()))?;
        let path = if data_dir.is_null() {
            default_data_dir(name)
        } else {
            let raw = unsafe { CStr::from_ptr(data_dir) }
                .to_str()
                .map_err(|e| CoreError::BagNotReady(e.to_string()))?;
            PathBuf::from(raw)
        };
        let session = CoreSession::start(name, path, origin_fetch)?;
        let payload = session.start_metadata();
        let Ok(mut slot) = SESSION.lock() else {
            return Err(CoreError::BagNotReady("session lock poisoned".into()));
        };
        *slot = Some(session);
        Ok(payload.to_string())
    })();
    // SESSION is released: deliver anything the open / replay marked (same rule as `invoke`).
    notice::flush();

    match result {
        Ok(json) => cstr_or_null(json),
        Err(err) => {
            set_last_error(err.to_string());
            std::ptr::null_mut()
        }
    }
}

#[no_mangle]
pub extern "C" fn tunebag_core_bridge_stop() {
    // Notices end with the session (Python's `stop_shell_host` unsubscribes too). Detach under
    // the SESSION lock so a racing subscribe cannot outlive the stop; then wait for a running
    // callback outside it (that callback may itself be inside `invoke`).
    if let Ok(mut slot) = SESSION.lock() {
        *slot = None;
        notice::detach();
    }
    notice::unsubscribe();
    crate::origin_download::set_ytdlp_cookies_override(None);
    clear_last_error();
}

#[no_mangle]
pub extern "C" fn tunebag_core_bridge_ping() -> bool {
    SESSION
        .lock()
        .map(|slot| slot.is_some())
        .unwrap_or(false)
}

#[no_mangle]
pub extern "C" fn tunebag_core_bridge_invoke_json(
    method: *const c_char,
    arguments_json: *const c_char,
) -> *mut c_char {
    clear_last_error();
    let result = (|| {
        if method.is_null() {
            return Err(CoreError::BagNotReady("method is null".into()));
        }
        let method = unsafe { CStr::from_ptr(method) }
            .to_str()
            .map_err(|e| CoreError::BagNotReady(e.to_string()))?;
        let args = parse_args(arguments_json).map_err(CoreError::BagNotReady)?;
        // Release SESSION across peer HTTP so Rate/Skip/etc. are not blocked behind
        // meet / playhead / yield timeouts.
        if method == "syncCatalog" {
            return invoke_sync_catalog_releasing_session();
        }
        if crate::invoke::is_peer_rpc_method(method) {
            return invoke_peer_rpc_releasing_session(method, &args);
        }
        if crate::invoke::is_takeover_method(method) {
            return invoke_takeover_releasing_session(method, &args);
        }
        let Ok(mut slot) = SESSION.lock() else {
            return Err(CoreError::BagNotReady("session lock poisoned".into()));
        };
        let session = slot
            .as_mut()
            .ok_or_else(|| CoreError::BagNotReady("device core bridge not started".into()))?;
        let out = session.invoke(method, &args)?;
        Ok(out.to_string())
    })();
    // SESSION is released: deliver sections marked by this invoke. The host callback may
    // re-enter `invoke`.
    notice::flush();

    match result {
        Ok(json) => cstr_or_null(json),
        Err(err) => {
            set_last_error(err.to_string());
            std::ptr::null_mut()
        }
    }
}

fn invoke_sync_catalog_releasing_session() -> Result<String, CoreError> {
    let sync = {
        let Ok(mut slot) = SESSION.lock() else {
            return Err(CoreError::BagNotReady("session lock poisoned".into()));
        };
        let session = slot
            .as_mut()
            .ok_or_else(|| CoreError::BagNotReady("device core bridge not started".into()))?;
        crate::invoke::sync_catalog_prepare(session)?;
        session.pairing.sync().clone()
    };
    let synced = sync.sync_catalog()?;
    {
        let Ok(mut slot) = SESSION.lock() else {
            return Err(CoreError::BagNotReady("session lock poisoned".into()));
        };
        let session = slot
            .as_mut()
            .ok_or_else(|| CoreError::BagNotReady("device core bridge not started".into()))?;
        crate::invoke::sync_catalog_finish(session)?;
    }
    Ok(synced.to_string())
}

fn invoke_peer_rpc_releasing_session(method: &str, args: &serde_json::Value) -> Result<String, CoreError> {
    let (sync, device_id, http_method, path) = {
        let Ok(slot) = SESSION.lock() else {
            return Err(CoreError::BagNotReady("session lock poisoned".into()));
        };
        let session = slot
            .as_ref()
            .ok_or_else(|| CoreError::BagNotReady("device core bridge not started".into()))?;
        crate::invoke::peer_rpc_prepare(session, method, args)?
    };
    let out = crate::invoke::peer_rpc_run(&sync, device_id, http_method, path)?;
    Ok(out.to_string())
}

fn invoke_takeover_releasing_session(method: &str, args: &serde_json::Value) -> Result<String, CoreError> {
    let (source, sync) = {
        let Ok(mut slot) = SESSION.lock() else {
            return Err(CoreError::BagNotReady("session lock poisoned".into()));
        };
        let session = slot
            .as_mut()
            .ok_or_else(|| CoreError::BagNotReady("device core bridge not started".into()))?;
        crate::invoke::takeover_plan(session, method, args)?
    };
    let takeover = crate::invoke::takeover_fetch(&sync, source);
    {
        let Ok(mut slot) = SESSION.lock() else {
            return Err(CoreError::BagNotReady("session lock poisoned".into()));
        };
        let session = slot
            .as_mut()
            .ok_or_else(|| CoreError::BagNotReady("device core bridge not started".into()))?;
        let out = crate::invoke::takeover_commit(session, method, args, takeover.as_ref())?;
        Ok(out.to_string())
    }
}

#[no_mangle]
pub extern "C" fn tunebag_core_last_error() -> *const c_char {
    static ERR_BUF: Mutex<Vec<u8>> = Mutex::new(Vec::new());
    let message = last_error();
    let Ok(mut buf) = ERR_BUF.lock() else {
        return std::ptr::null();
    };
    buf.clear();
    buf.extend_from_slice(message.as_bytes());
    buf.push(0);
    buf.as_ptr() as *const c_char
}

#[no_mangle]
pub extern "C" fn tunebag_core_free_string(value: *mut c_char) {
    if value.is_null() {
        return;
    }
    unsafe {
        let _ = CString::from_raw(value);
    }
}

/// Subscribe to section-id notices (`{"section":"<id>"}`). Single subscriber: a second call
/// replaces the first. Fails (false + last error) when no session is started.
#[no_mangle]
pub extern "C" fn tunebag_core_bridge_subscribe_notices(cb: NoticeCb, ctx: *mut c_void) -> bool {
    clear_last_error();
    // Quiesce a previous subscriber first (waits), outside the SESSION lock.
    notice::unsubscribe();
    let Ok(slot) = SESSION.lock() else {
        set_last_error("session lock poisoned");
        return false;
    };
    if slot.is_none() {
        set_last_error("device core bridge not started");
        return false;
    }
    notice::attach(cb, ctx);
    true
}

/// Idempotent.
#[no_mangle]
pub extern "C" fn tunebag_core_bridge_unsubscribe_notices() {
    notice::unsubscribe();
}
