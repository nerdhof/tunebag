//! JNI façade for the Android Shell — same C ABI as macOS, reached via
//! `System.loadLibrary("tunebag_core")` from Kotlin `RustHostBridge`.

use std::ffi::{CStr, CString};
use std::io;
use std::os::raw::{c_char, c_void};
use std::path::Path;
use std::sync::{Arc, Mutex};

use jni::objects::{GlobalRef, JClass, JObject, JString, JValue};
use jni::sys::{jboolean, jstring, JNI_FALSE, JNI_TRUE};
use jni::JNIEnv;

use crate::error::set_last_error;
use crate::ffi;

#[link(name = "log")]
extern "C" {
    fn __android_log_write(priority: i32, tag: *const c_char, text: *const c_char) -> i32;
}

/// Write one INFO line to logcat (an app's stderr never reaches it).
pub(crate) fn logcat_info(tag: &CStr, message: &str) {
    const ANDROID_LOG_INFO: i32 = 4;
    let Ok(text) = CString::new(message) else {
        return;
    };
    // Safety: both pointers are NUL-terminated and outlive the call, which copies them.
    unsafe { __android_log_write(ANDROID_LOG_INFO, tag.as_ptr(), text.as_ptr()) };
}

/// Holds the Kotlin notice listener across the C callback boundary.
struct NoticeListener {
    jvm: jni::JavaVM,
    callback: GlobalRef,
}

static NOTICE_LISTENER: Mutex<Option<NoticeListener>> = Mutex::new(None);

/// Kotlin MediaMuxer adapter for Cache fill. Holds no Context, so it outlives bridge stop.
struct FillRemuxer {
    jvm: jni::JavaVM,
    callback: GlobalRef,
}

static FILL_REMUXER: Mutex<Option<Arc<FillRemuxer>>> = Mutex::new(None);

/// Write a progressive copy of `src` to `dst` through the registered adapter.
pub(crate) fn remux_with_fill_adapter(src: &Path, dst: &Path) -> io::Result<()> {
    // Clone out so concurrent downloads do not serialize on the slot.
    let remuxer = FILL_REMUXER
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
        .clone()
        .ok_or_else(|| {
            io::Error::new(
                io::ErrorKind::NotFound,
                "audio is not seekable and no remuxer is available (MediaMuxer adapter not registered)",
            )
        })?;
    remuxer.remux(src, dst).map_err(|e| {
        io::Error::other(format!("audio is not seekable and the MediaMuxer remux failed: {e}"))
    })
}

impl FillRemuxer {
    fn remux(&self, src: &Path, dst: &Path) -> Result<(), String> {
        let (Some(src), Some(dst)) = (src.to_str(), dst.to_str()) else {
            return Err("non-utf8 audio path".into());
        };
        let mut env = self.jvm.attach_current_thread().map_err(|e| e.to_string())?;
        let outcome = self.call_remux(&mut env, src, dst);
        if outcome.is_err() {
            let _ = env.exception_clear();
        }
        match outcome {
            Ok(None) => Ok(()),
            Ok(Some(failure)) => Err(failure),
            Err(e) => Err(e.to_string()),
        }
    }

    fn call_remux(&self, env: &mut JNIEnv, src: &str, dst: &str) -> jni::errors::Result<Option<String>> {
        let j_src = env.new_string(src)?;
        let j_dst = env.new_string(dst)?;
        // Method name must stay stable under R8 (Kotlin FillRemuxCallback.remux).
        let failure = env
            .call_method(
                self.callback.as_obj(),
                "remux",
                "(Ljava/lang/String;Ljava/lang/String;)Ljava/lang/String;",
                &[JValue::Object(&j_src), JValue::Object(&j_dst)],
            )?
            .l()?;
        if failure.is_null() {
            return Ok(None);
        }
        let failure = JString::from(failure);
        let message: String = env.get_string(&failure)?.into();
        Ok(Some(message))
    }
}

#[no_mangle]
pub extern "system" fn Java_dev_tunebag_tunebag_1device_1core_RustHostBridge_nativeSetFillRemuxer<
    'local,
>(
    env: JNIEnv<'local>,
    _class: JClass<'local>,
    callback: JObject<'local>,
) -> jboolean {
    if callback.is_null() {
        fail("fill remux callback is null");
        return JNI_FALSE;
    }
    let (Ok(jvm), Ok(callback)) = (env.get_java_vm(), env.new_global_ref(&callback)) else {
        fail("failed to retain fill remux callback");
        return JNI_FALSE;
    };
    *FILL_REMUXER
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner()) =
        Some(Arc::new(FillRemuxer { jvm, callback }));
    JNI_TRUE
}

fn last_error_string() -> String {
    let ptr = ffi::tunebag_core_last_error();
    if ptr.is_null() {
        return "unknown tunebag-core error".into();
    }
    unsafe { CStr::from_ptr(ptr) }
        .to_string_lossy()
        .into_owned()
}

/// Fail closed without pending JNI exceptions (R8 renames Kotlin types; Kotlin
/// maps null / false + ``nativeLastError`` to ``BridgeException``).
fn fail(message: impl Into<String>) {
    set_last_error(message);
}

extern "C" fn notice_trampoline(json: *const c_char, _ctx: *mut c_void) {
    if json.is_null() {
        return;
    }
    let Ok(guard) = NOTICE_LISTENER.lock() else {
        return;
    };
    let Some(listener) = guard.as_ref() else {
        return;
    };
    let Ok(payload) = (unsafe { CStr::from_ptr(json) }).to_str() else {
        return;
    };
    let Ok(mut env) = listener.jvm.attach_current_thread() else {
        return;
    };
    let Ok(j_payload) = env.new_string(payload) else {
        return;
    };
    // Method name must stay stable under R8 (Kotlin NoticeCallback.onNotice).
    let _ = env.call_method(
        listener.callback.as_obj(),
        "onNotice",
        "(Ljava/lang/String;)V",
        &[JValue::Object(&j_payload)],
    );
}

#[no_mangle]
pub extern "system" fn Java_dev_tunebag_tunebag_1device_1core_RustHostBridge_nativeEnsureInitialized(
    _env: JNIEnv,
    _class: JClass,
) -> jboolean {
    if ffi::tunebag_core_ensure_initialized() {
        JNI_TRUE
    } else {
        JNI_FALSE
    }
}

#[no_mangle]
pub extern "system" fn Java_dev_tunebag_tunebag_1device_1core_RustHostBridge_nativeLastError<'local>(
    env: JNIEnv<'local>,
    _class: JClass<'local>,
) -> jstring {
    let message = last_error_string();
    env.new_string(message)
        .map(|s| s.into_raw())
        .unwrap_or(std::ptr::null_mut())
}

#[no_mangle]
pub extern "system" fn Java_dev_tunebag_tunebag_1device_1core_RustHostBridge_nativeBridgeStart<
    'local,
>(
    mut env: JNIEnv<'local>,
    _class: JClass<'local>,
    name: JString<'local>,
    data_dir: JObject<'local>,
    origin_fetch: jboolean,
) -> jstring {
    let name_owned: String = match env.get_string(&name) {
        Ok(s) => s.into(),
        Err(_) => {
            fail("device name is not valid UTF-8");
            return std::ptr::null_mut();
        }
    };
    let name_c = match CString::new(name_owned) {
        Ok(c) => c,
        Err(_) => {
            fail("device name contains interior NUL");
            return std::ptr::null_mut();
        }
    };

    let data_dir_c = if data_dir.is_null() {
        None
    } else {
        let data_dir_j = JString::from(data_dir);
        let owned: String = match env.get_string(&data_dir_j) {
            Ok(s) => s.into(),
            Err(_) => {
                fail("dataDir is not valid UTF-8");
                return std::ptr::null_mut();
            }
        };
        if owned.is_empty() {
            None
        } else {
            match CString::new(owned) {
                Ok(c) => Some(c),
                Err(_) => {
                    fail("dataDir contains interior NUL");
                    return std::ptr::null_mut();
                }
            }
        }
    };

    let data_dir_ptr = data_dir_c
        .as_ref()
        .map(|c| c.as_ptr())
        .unwrap_or(std::ptr::null());
    let json_ptr = ffi::tunebag_core_bridge_start(
        name_c.as_ptr(),
        data_dir_ptr,
        origin_fetch == JNI_TRUE,
    );
    if json_ptr.is_null() {
        fail(last_error_string());
        return std::ptr::null_mut();
    }
    let json = unsafe { CStr::from_ptr(json_ptr) }.to_string_lossy().into_owned();
    ffi::tunebag_core_free_string(json_ptr);
    env.new_string(json)
        .map(|s| s.into_raw())
        .unwrap_or_else(|_| {
            fail("failed to allocate start JSON");
            std::ptr::null_mut()
        })
}

#[no_mangle]
pub extern "system" fn Java_dev_tunebag_tunebag_1device_1core_RustHostBridge_nativeBridgeStop(
    _env: JNIEnv,
    _class: JClass,
) {
    // Drop the GlobalRef after the C ABI has quiesced callbacks.
    ffi::tunebag_core_bridge_stop();
    if let Ok(mut slot) = NOTICE_LISTENER.lock() {
        *slot = None;
    }
}

#[no_mangle]
pub extern "system" fn Java_dev_tunebag_tunebag_1device_1core_RustHostBridge_nativeBridgePing(
    _env: JNIEnv,
    _class: JClass,
) -> jboolean {
    if ffi::tunebag_core_bridge_ping() {
        JNI_TRUE
    } else {
        JNI_FALSE
    }
}

#[no_mangle]
pub extern "system" fn Java_dev_tunebag_tunebag_1device_1core_RustHostBridge_nativeBridgeInvokeJson<
    'local,
>(
    mut env: JNIEnv<'local>,
    _class: JClass<'local>,
    method: JString<'local>,
    args_json: JObject<'local>,
) -> jstring {
    let method_owned: String = match env.get_string(&method) {
        Ok(s) => s.into(),
        Err(_) => {
            fail("invoke method is not valid UTF-8");
            return std::ptr::null_mut();
        }
    };
    let method_c = match CString::new(method_owned) {
        Ok(c) => c,
        Err(_) => {
            fail("invoke method contains interior NUL");
            return std::ptr::null_mut();
        }
    };

    let args_owned: String = if args_json.is_null() {
        "{}".into()
    } else {
        let args_j = JString::from(args_json);
        let owned: String = match env.get_string(&args_j) {
            Ok(s) => s.into(),
            Err(_) => {
                fail("invoke args are not valid UTF-8");
                return std::ptr::null_mut();
            }
        };
        if owned.is_empty() {
            "{}".into()
        } else {
            owned
        }
    };
    let args_c = match CString::new(args_owned) {
        Ok(c) => c,
        Err(_) => {
            fail("invoke args contain interior NUL");
            return std::ptr::null_mut();
        }
    };

    let json_ptr = ffi::tunebag_core_bridge_invoke_json(method_c.as_ptr(), args_c.as_ptr());
    if json_ptr.is_null() {
        fail(last_error_string());
        return std::ptr::null_mut();
    }
    let json = unsafe { CStr::from_ptr(json_ptr) }.to_string_lossy().into_owned();
    ffi::tunebag_core_free_string(json_ptr);
    env.new_string(json)
        .map(|s| s.into_raw())
        .unwrap_or_else(|_| {
            fail("failed to allocate invoke JSON");
            std::ptr::null_mut()
        })
}

#[no_mangle]
pub extern "system" fn Java_dev_tunebag_tunebag_1device_1core_RustHostBridge_nativeSubscribeNotices<
    'local,
>(
    env: JNIEnv<'local>,
    _class: JClass<'local>,
    callback: JObject<'local>,
) -> jboolean {
    if callback.is_null() {
        fail("notice callback is null");
        return JNI_FALSE;
    }
    // Quiesce any previous subscriber before replacing the GlobalRef.
    ffi::tunebag_core_bridge_unsubscribe_notices();
    if let Ok(mut slot) = NOTICE_LISTENER.lock() {
        *slot = None;
    }

    let jvm = match env.get_java_vm() {
        Ok(vm) => vm,
        Err(_) => {
            fail("failed to obtain JavaVM");
            return JNI_FALSE;
        }
    };
    let global = match env.new_global_ref(&callback) {
        Ok(g) => g,
        Err(_) => {
            fail("failed to retain notice callback");
            return JNI_FALSE;
        }
    };

    // Install the listener before attach so a synchronous notice cannot race an empty slot.
    if let Ok(mut slot) = NOTICE_LISTENER.lock() {
        *slot = Some(NoticeListener {
            jvm,
            callback: global,
        });
    }

    let ok = ffi::tunebag_core_bridge_subscribe_notices(notice_trampoline, std::ptr::null_mut());
    if !ok {
        if let Ok(mut slot) = NOTICE_LISTENER.lock() {
            *slot = None;
        }
        fail(last_error_string());
        return JNI_FALSE;
    }
    JNI_TRUE
}

#[no_mangle]
pub extern "system" fn Java_dev_tunebag_tunebag_1device_1core_RustHostBridge_nativeUnsubscribeNotices(
    _env: JNIEnv,
    _class: JClass,
) {
    ffi::tunebag_core_bridge_unsubscribe_notices();
    if let Ok(mut slot) = NOTICE_LISTENER.lock() {
        *slot = None;
    }
}
