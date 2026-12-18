//! Paired-Device mesh listening smoke (mesh listening 06, ADR-0017): two Rust bags exchanging
//! Events (the Peer pull, without the network) must show **one** Focus / Current / Listening
//! mode / Playlog story through Focus intent, Play intent, Skip, Mark played and Previous.
//!
//! Observed only at the Device core API seam (`focusIntent`, `playIntent`, `skip`,
//! `markPlayed`, `previousRestore`, `playlog`, `playerState`) plus the projected Catalog mesh
//! fields; expected values are the product rules in CONTEXT.md and ADR-0017.

mod common;

use common::*;
use serde_json::{json, Value};
use tunebag_core::{CoreSession, EventType};
use uuid::Uuid;

fn s(id: Uuid) -> Value {
    json!(id.to_string())
}

fn public_key_pem(session: &CoreSession) -> String {
    rusqlite::Connection::open(session.data_dir.join("tunebag.sqlite"))
        .unwrap()
        .query_row("SELECT value FROM meta WHERE key = 'public_key_pem'", [], |r| r.get(0))
        .unwrap()
}

fn mesh_of(session: &CoreSession) -> (Value, Value, Value) {
    let conn = rusqlite::Connection::open(session.data_dir.join("tunebag.sqlite")).unwrap();
    let blob: Vec<u8> =
        conn.query_row("SELECT blob FROM catalog_snapshot WHERE id = 1", [], |r| r.get(0)).unwrap();
    let snap: Value = serde_json::from_slice(&blob).unwrap();
    (
        snap["focused_intent_id"].clone(),
        snap["current_release_id"].clone(),
        snap["listening_mode"].clone(),
    )
}

/// Peer pull in one direction: every Event `from` holds, ingested by `to` (dedupe makes it idempotent).
fn pull(from: &CoreSession, to: &mut CoreSession) {
    let events = from.events_after_cursors(&Default::default()).unwrap();
    to.ingest_events(events).unwrap();
}

/// A (the fixture bag, all Files local) and B (empty bag, no Files), paired both ways and synced.
fn paired() -> (Bag, CoreSession, tempfile::TempDir) {
    let mut a = bag(4, 4, 4);
    let dir_b = tempfile::tempdir().unwrap();
    let mut b = CoreSession::start("peer", dir_b.path().to_path_buf(), true).unwrap();
    a.session
        .append_local(
            EventType::DevicePaired,
            json!({
                "id": b.device_id, "name": "b",
                "public_key_pem": public_key_pem(&b), "priority": 60,
            }),
        )
        .unwrap();
    b.append_local(
        EventType::DevicePaired,
        json!({
            "id": a.session.device_id, "name": "a",
            "public_key_pem": public_key_pem(&a.session), "priority": 50,
        }),
    )
    .unwrap();
    pull(&a.session, &mut b);
    pull(&b, &mut a.session);
    (a, b, dir_b)
}

fn sequence_of(session: &mut CoreSession, intent: Uuid) -> Vec<String> {
    session.invoke("intentSequence", &json!({ "intentId": intent.to_string() })).unwrap()["entries"]
        .as_array()
        .unwrap()
        .iter()
        .map(|e| e["mix_id"].as_str().unwrap().to_string())
        .collect()
}

fn playlog_of(session: &mut CoreSession, intent: Uuid) -> Value {
    session.invoke("playlog", &json!({ "intentId": intent.to_string() })).unwrap()
}

/// `(offset, id)` of every upcoming (+N) row.
fn upcoming(log: &Value) -> Vec<String> {
    log["items"]
        .as_array()
        .unwrap()
        .iter()
        .filter(|r| r["offset"].as_i64().unwrap() > 0)
        .map(|r| r["id"].as_str().unwrap().to_string())
        .collect()
}

fn past(log: &Value) -> Vec<(String, String)> {
    log["items"]
        .as_array()
        .unwrap()
        .iter()
        .filter(|r| r["offset"].as_i64().unwrap() < 0)
        .map(|r| (r["id"].as_str().unwrap().to_string(), r["past_kind"].as_str().unwrap().to_string()))
        .collect()
}

/// `(offset, id, past_kind)` of every row: the Playlog story, free of per-Device Cache chrome.
fn story(log: &Value) -> Vec<(i64, String, Option<String>)> {
    log["items"]
        .as_array()
        .unwrap()
        .iter()
        .map(|r| {
            (
                r["offset"].as_i64().unwrap(),
                r["id"].as_str().unwrap().to_string(),
                r["past_kind"].as_str().map(str::to_string),
            )
        })
        .collect()
}

/// A second Intent whose Sequence is `mixes[picks]` and which holds no device hours.
fn add_intent_with_sequence(a: &mut Bag, picks: &[usize]) -> Uuid {
    let intent = uuid();
    a.session
        .append_local(
            EventType::IntentUpserted,
            json!({ "id": intent.to_string(), "name": "Techno", "seed": 9, "device_hours": [] }),
        )
        .unwrap();
    a.session
        .append_local(
            EventType::SequenceBuilt,
            json!({
                "intent_id": intent.to_string(),
                "entries": picks.iter().enumerate().map(|(i, n)| json!({
                    "mix_id": a.mixes[*n].to_string(), "position": i, "bucket": "unrated",
                })).collect::<Vec<_>>(),
            }),
        )
        .unwrap();
    intent
}

#[test]
fn focus_then_play_intent_then_advances_and_previous_converge_across_two_bags() {
    let (mut a, mut b, _dir_b) = paired();
    let warm = a.intent;
    let techno = add_intent_with_sequence(&mut a, &[3, 2]);
    let m = a.mixes.clone();

    // --- Focus intent on A: B shows that Intent's full Sequence as upcoming; nothing plays. --------
    a.invoke("focusIntent", json!({ "intentId": techno.to_string() }));
    pull(&a.session, &mut b);

    // B holds no Files and no hours on Techno, yet its Playlog upcoming is A's Focused Sequence.
    let log_b = playlog_of(&mut b, techno);
    assert_eq!(log_b["focused_intent_id"], s(techno));
    assert_eq!(upcoming(&log_b), vec![m[3].to_string(), m[2].to_string()]);
    assert_eq!(log_b["current_mix_id"], Value::Null);
    assert_eq!(mesh_of(&a.session), (s(techno), Value::Null, json!("stopped")));
    assert_eq!(mesh_of(&b), mesh_of(&a.session), "Focus alone moves neither Current nor mode");

    // --- Play intent on A: Current + mode agree on B; Focus is unchanged. ------------------------
    let played = a.invoke("playIntent", json!({}));
    assert_eq!(played["mixId"], s(m[3]));
    assert_eq!(played["playing"], json!(true));
    pull(&a.session, &mut b);

    assert_eq!(mesh_of(&a.session), (s(techno), s(m[3]), json!("playing")));
    assert_eq!(mesh_of(&b), mesh_of(&a.session));
    let log_b = playlog_of(&mut b, techno);
    assert_eq!(log_b["current_mix_id"], s(m[3]));
    // Current is offset 0, not listed twice in upcoming.
    assert_eq!(upcoming(&log_b), vec![m[2].to_string()]);
    assert_eq!(b.invoke("playerState", &json!({})).unwrap()["listening_mode"], json!("playing"));

    // --- Skip on A: sticky Skipped past row with its source Intent; next Current from Focus. ---
    let skipped = a.invoke("skip", json!({}));
    assert_eq!(skipped["retiredMixId"], s(m[3]));
    assert_eq!(skipped["mixId"], s(m[2]));
    pull(&a.session, &mut b);

    assert_eq!(mesh_of(&b), (s(techno), s(m[2]), json!("playing")));
    assert_eq!(mesh_of(&b), mesh_of(&a.session));
    let log_b = playlog_of(&mut b, techno);
    assert_eq!(past(&log_b), vec![(m[3].to_string(), "skipped".to_string())]);
    let skipped_row = log_b["items"]
        .as_array()
        .unwrap()
        .iter()
        .find(|r| r["id"] == s(m[3]))
        .unwrap();
    assert_eq!(skipped_row["source_intent_id"], s(techno));
    // Sequence fillup ran mesh-wide: B's Techno Sequence no longer lists the retired Release
    // in front of Current.
    assert_eq!(sequence_of(&mut b, techno), sequence_of(&mut a.session, techno));
    // Same story on both Devices (Cache chrome differs per Device; offsets, ids and kinds do not).
    assert_eq!(story(&playlog_of(&mut a.session, warm)), story(&playlog_of(&mut b, warm)));
    assert_eq!(story(&playlog_of(&mut a.session, techno)), story(&playlog_of(&mut b, techno)));

    // --- Mark played on A: Played past row (Last heard) on B; Focused Sequence exhausted. -------
    let marked = a.invoke("markPlayed", json!({}));
    assert_eq!(marked["mixId"], Value::Null, "no wrap: the Focused Sequence is exhausted");
    pull(&a.session, &mut b);

    assert_eq!(mesh_of(&a.session), (s(techno), Value::Null, json!("stopped")));
    assert_eq!(mesh_of(&b), mesh_of(&a.session));
    let log_b = playlog_of(&mut b, techno);
    let kinds: std::collections::BTreeMap<String, String> = past(&log_b).into_iter().collect();
    assert_eq!(kinds.get(&m[3].to_string()).map(String::as_str), Some("skipped"));
    assert_eq!(kinds.get(&m[2].to_string()).map(String::as_str), Some("played"));
    let played_row = log_b["items"].as_array().unwrap().iter().find(|r| r["id"] == s(m[2])).unwrap();
    assert!(!played_row["last_heard_at"].is_null(), "Played carries Last heard: {played_row}");
    let skipped_row = log_b["items"].as_array().unwrap().iter().find(|r| r["id"] == s(m[3])).unwrap();
    assert!(skipped_row["last_heard_at"].is_null(), "Skip never emits Last heard: {skipped_row}");

    // --- Previous on A's past Skipped row: B sees Current, mode, Sequence head, no past row. -----
    let restored = a.invoke("previousRestore", json!({ "mixId": m[3].to_string() }));
    assert_eq!(restored["intentId"], s(techno));
    pull(&a.session, &mut b);

    assert_eq!(mesh_of(&a.session), (s(techno), s(m[3]), json!("playing")));
    assert_eq!(mesh_of(&b), mesh_of(&a.session));
    let log_b = playlog_of(&mut b, techno);
    assert_eq!(log_b["current_mix_id"], s(m[3]));
    assert!(past(&log_b).iter().all(|(id, _)| *id != m[3].to_string()));
    assert_eq!(sequence_of(&mut b, techno)[0], m[3].to_string());
}

#[test]
fn a_peers_newer_focus_wins_on_the_other_bag_without_touching_current() {
    let (mut a, mut b, _dir_b) = paired();
    let warm = a.intent;
    let techno = add_intent_with_sequence(&mut a, &[3, 2]);
    pull(&a.session, &mut b);

    a.invoke("focusIntent", json!({ "intentId": warm.to_string() }));
    a.begin(a.mixes[0]);
    pull(&a.session, &mut b);
    assert_eq!(mesh_of(&b), (s(warm), s(a.mixes[0]), json!("playing")));

    // B browses another Intent: LWW Focus replaces A's on both bags; Current / mode stay.
    std::thread::sleep(std::time::Duration::from_millis(5));
    b.invoke("focusIntent", &json!({ "intentId": techno.to_string() })).unwrap();
    pull(&b, &mut a.session);

    let expected = (s(techno), s(a.mixes[0]), json!("playing"));
    assert_eq!(mesh_of(&b), expected);
    assert_eq!(mesh_of(&a.session), expected);
    let log_a = a.invoke("playlog", json!({ "intentId": warm.to_string() }));
    assert_eq!(log_a["focused_intent_id"], s(techno));
    assert_eq!(log_a["current_mix_id"], s(a.mixes[0]), "offset 0 stays across Intents");
}
