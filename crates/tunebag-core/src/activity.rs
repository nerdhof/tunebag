//! Operational activity ring (Python `tunebag.activity`) — not the signed Event log.

use std::collections::VecDeque;
use std::sync::Mutex;

use serde_json::{json, Value};
use time::{OffsetDateTime, UtcOffset};

use crate::notice::{self, Section};

const DEFAULT_CAPACITY: usize = 200;

/// Logging levels matching Python `logging` names on the wire.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[allow(dead_code)] // Debug/Error reserved for later INFO chatter / hard fails.
pub(crate) enum Level {
    Debug,
    Info,
    Warning,
    Error,
}

impl Level {
    fn as_str(self) -> &'static str {
        match self {
            Level::Debug => "DEBUG",
            Level::Info => "INFO",
            Level::Warning => "WARNING",
            Level::Error => "ERROR",
        }
    }

    fn marks_activity(self) -> bool {
        !matches!(self, Level::Debug)
    }
}

#[derive(Debug, Clone)]
pub(crate) struct ActivityEntry {
    pub ts: String,
    pub level: String,
    pub message: String,
}

impl ActivityEntry {
    fn as_json(&self) -> Value {
        json!({
            "ts": self.ts,
            "level": self.level,
            "message": self.message,
        })
    }
}

/// Thread-safe ring of recent operational notes for terminal + Activity UI.
pub(crate) struct ActivityLog {
    entries: Mutex<VecDeque<ActivityEntry>>,
    capacity: usize,
}

impl ActivityLog {
    pub(crate) fn new() -> Self {
        Self {
            entries: Mutex::new(VecDeque::with_capacity(DEFAULT_CAPACITY)),
            capacity: DEFAULT_CAPACITY,
        }
    }

    pub(crate) fn note(&self, message: impl Into<String>, level: Level) {
        let message = message.into();
        let entry = ActivityEntry {
            ts: now_iso_seconds(),
            level: level.as_str().to_string(),
            message: message.clone(),
        };
        {
            let mut entries = self
                .entries
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner());
            if entries.len() >= self.capacity {
                entries.pop_front();
            }
            entries.push_back(entry);
        }
        if level.marks_activity() {
            eprintln!("tunebag-core [{}] {message}", level.as_str());
            notice::mark(&[Section::Activity]);
        }
    }

    pub(crate) fn snapshot(&self) -> Value {
        let entries = self
            .entries
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        json!({
            "entries": entries.iter().map(ActivityEntry::as_json).collect::<Vec<_>>(),
        })
    }
}

fn now_iso_seconds() -> String {
    let now = OffsetDateTime::now_utc().to_offset(UtcOffset::UTC);
    format!(
        "{:04}-{:02}-{:02}T{:02}:{:02}:{:02}+00:00",
        now.year(),
        u8::from(now.month()),
        now.day(),
        now.hour(),
        now.minute(),
        now.second(),
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn note_rings_and_snapshot_shape() {
        let log = ActivityLog::new();
        log.note("hello", Level::Info);
        log.note("bad", Level::Warning);
        let snap = log.snapshot();
        let entries = snap["entries"].as_array().unwrap();
        assert_eq!(entries.len(), 2);
        assert_eq!(entries[0]["level"], "INFO");
        assert_eq!(entries[0]["message"], "hello");
        assert_eq!(entries[1]["level"], "WARNING");
        assert!(entries[0]["ts"].as_str().unwrap().contains('T'));
    }
}
