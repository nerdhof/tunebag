//! Driver for `tests/test_tunebag_core_events.py`: on a fresh Rust bag, pair the given
//! Python authors, ingest their Events, append a scripted set of local Events, then drop
//! the session (flushing the snapshot) and leave the bag for Python to replay.
//!
//! No-op unless `TUNEBAG_EVENT_LOG_IN`, `TUNEBAG_EVENT_LOG_BAG` and `TUNEBAG_EVENT_LOG_OUT` are set.
//! Input JSON: `{name, authors[], events[], local_script[{type, payload}]}`; the string
//! `"$LOCAL"` anywhere in a script payload is replaced by the local Device id.

use std::path::PathBuf;

use serde_json::{json, Value};
use tunebag_core::{CoreSession, Event, EventType};

fn substitute(value: &mut Value, local: &str) {
    match value {
        Value::String(s) if s == "$LOCAL" => *s = local.to_string(),
        Value::Array(items) => items.iter_mut().for_each(|v| substitute(v, local)),
        Value::Object(map) => map.values_mut().for_each(|v| substitute(v, local)),
        _ => {}
    }
}

#[test]
fn export_bag_with_python_events_and_local_script() {
    let (Ok(input), Ok(bag), Ok(out)) = (
        std::env::var("TUNEBAG_EVENT_LOG_IN"),
        std::env::var("TUNEBAG_EVENT_LOG_BAG"),
        std::env::var("TUNEBAG_EVENT_LOG_OUT"),
    ) else {
        return;
    };
    let input: Value = serde_json::from_slice(&std::fs::read(input).unwrap()).unwrap();
    let name = input["name"].as_str().unwrap();
    let mut session = CoreSession::start(name, PathBuf::from(bag), true).expect("start");
    let local = session.start_metadata()["deviceId"].as_str().unwrap().to_string();

    for author in input["authors"].as_array().unwrap() {
        session
            .append_local(
                EventType::DevicePaired,
                json!({
                    "id": author["id"],
                    "name": author["name"],
                    "public_key_pem": author["public_key_pem"],
                    "priority": 100,
                }),
            )
            .expect("pair author");
    }
    let events: Vec<Event> = input["events"]
        .as_array()
        .unwrap()
        .iter()
        .map(|e| serde_json::from_value(e.clone()).expect("wire event"))
        .collect();
    let report = session.ingest_events(events).expect("ingest python events");

    for step in input["local_script"].as_array().unwrap() {
        let kind = EventType::parse(step["type"].as_str().unwrap()).expect("event type");
        let mut payload = step["payload"].clone();
        substitute(&mut payload, &local);
        session
            .append_local(kind, payload)
            .unwrap_or_else(|e| panic!("append {kind:?}: {e}"));
    }

    let results = json!({
        "_start": session.start_metadata(),
        "_applied": report.applied,
        "intents": session.invoke("intents", &json!({})).unwrap(),
        "peersSnapshot": session.invoke("peersSnapshot", &json!({})).unwrap(),
    });
    drop(session);
    std::fs::write(out, results.to_string()).unwrap();
}
