//! `eventsPage` invoke: newest-first catalog Event feed for Activity.

mod common;

use common::*;
use serde_json::{json, Value};
use tunebag_core::EventType;

#[test]
fn events_page_newest_first_excludes_playhead_and_paginates() {
    let mut bag = bag(5, 2, 0);
    let mix = bag.mixes[0];
    bag.session
        .append_local(
            EventType::Playhead,
            json!({"mix_id": mix.to_string(), "position_seconds": 3.0}),
        )
        .unwrap();

    let first = bag.invoke("eventsPage", json!({"limit": 2}));
    let entries = first["entries"].as_array().unwrap();
    assert_eq!(entries.len(), 2);
    assert_eq!(first["has_more"], true);
    assert!(entries.iter().all(|e| e["type"] != "playhead"));
    assert!(!entries[0]["summary"].as_str().unwrap().is_empty());
    assert!(entries[0]["device_name"].as_str().unwrap().len() > 0);
    assert!(entries[0]["payload"].is_object());
    let next = first["next_before_rowid"].as_i64().unwrap();
    assert_eq!(next, entries[1]["rowid"].as_i64().unwrap());

    let second = bag.invoke("eventsPage", json!({"limit": 2, "beforeRowid": next}));
    let older = second["entries"].as_array().unwrap();
    assert_eq!(older.len(), 2);
    assert!(older[0]["rowid"].as_i64().unwrap() < next);

    let empty_exclude = bag.invoke(
        "eventsPage",
        json!({"limit": 50, "excludeTypes": Value::Array(vec![])}),
    );
    let with_playhead = empty_exclude["entries"].as_array().unwrap();
    assert!(with_playhead.iter().any(|e| e["type"] == "playhead"));
}
