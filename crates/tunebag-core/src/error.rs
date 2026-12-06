use std::sync::Mutex;

static LAST_ERROR: Mutex<String> = Mutex::new(String::new());

pub fn set_last_error(message: impl Into<String>) {
    if let Ok(mut slot) = LAST_ERROR.lock() {
        *slot = message.into();
    }
}

pub fn last_error() -> String {
    LAST_ERROR
        .lock()
        .map(|s| s.clone())
        .unwrap_or_else(|_| "lock poisoned".to_string())
}

pub fn clear_last_error() {
    if let Ok(mut slot) = LAST_ERROR.lock() {
        slot.clear();
    }
}