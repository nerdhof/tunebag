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

#[test]
fn append_playhead_keeps_all_rows_for_same_mix() {
    // Durable playheads stay in the Event log (Peer seq continuity). Activity excludes them
    // in SQL; Shell throttle limits how often new ones are written.
    let mut bag = bag(1, 1, 0);
    let mix = bag.mixes[0];
    for pos in [1.0, 2.0, 3.0, 4.0] {
        bag.session
            .append_local(
                EventType::Playhead,
                json!({"mix_id": mix.to_string(), "position_seconds": pos}),
            )
            .unwrap();
    }
    assert_eq!(bag.count_events("playhead"), 4);

    let page = bag.invoke(
        "eventsPage",
        json!({"limit": 20, "excludeTypes": Value::Array(vec![])}),
    );
    let playheads: Vec<_> = page["entries"]
        .as_array()
        .unwrap()
        .iter()
        .filter(|e| e["type"] == "playhead")
        .collect();
    assert_eq!(playheads.len(), 4);
}

#[test]
fn events_page_stays_fast_with_dense_playhead_tip() {
    let mut bag = bag(3, 2, 0);
    // Tip is playhead soup; excludeTypes filter must not scan/parse the whole tip in Rust.
    for i in 0..2_000 {
        bag.session
            .append_local(
                EventType::Playhead,
                json!({
                    "mix_id": uuid::Uuid::new_v4().to_string(),
                    "position_seconds": i as f64,
                }),
            )
            .unwrap();
    }
    let started = std::time::Instant::now();
    let page = bag.invoke("eventsPage", json!({"limit": 3}));
    assert!(
        started.elapsed() < std::time::Duration::from_secs(2),
        "eventsPage took {:?}",
        started.elapsed()
    );
    let entries = page["entries"].as_array().unwrap();
    assert_eq!(entries.len(), 3);
    assert!(entries.iter().all(|e| e["type"] != "playhead"));
}
