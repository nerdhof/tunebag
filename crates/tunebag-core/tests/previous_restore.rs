//! Previous-restore from a Playlog past row (mesh listening 05, ADR-0017), observed at the
//! Device core API seam: the `previousRestore` verb, `playlog` / `playerState` snapshots, the
//! projected Catalog mesh fields and a synced Peer's view.
//!
//! Catalog state is built only from public Events and verbs; expected values are the product
//! rules in CONTEXT.md (Playlog, Played, Skipped) and ADR-0017.

mod common;

use std::ffi::{CStr, CString};
use std::os::raw::{c_char, c_void};
use std::sync::Mutex;

use common::*;
use serde_json::{json, Value};
use tunebag_core::ffi::{
    tunebag_core_bridge_start, tunebag_core_bridge_stop, tunebag_core_bridge_subscribe_notices,
    tunebag_core_bridge_unsubscribe_notices, tunebag_core_free_string,
};
use tunebag_core::{notice, CoreSession, EventType};
use uuid::Uuid;

static GLOBAL: Mutex<()> = Mutex::new(());
static SEEN: Mutex<Vec<String>> = Mutex::new(Vec::new());

extern "C" fn on_notice(json: *const c_char, _ctx: *mut c_void) {
    let s = unsafe { CStr::from_ptr(json) }.to_str().unwrap().to_string();
    SEEN.lock().unwrap().push(s);
}

fn seen() -> Vec<String> {
    notice::flush();
    std::mem::take(&mut *SEEN.lock().unwrap())
        .iter()
        .map(|s| serde_json::from_str::<Value>(s).unwrap()["section"].as_str().unwrap().to_string())
        .collect()
}

fn snapshot_of(session: &CoreSession) -> Value {
    let conn = rusqlite::Connection::open(session.data_dir.join("tunebag.sqlite")).unwrap();
    let blob: Vec<u8> =
        conn.query_row("SELECT blob FROM catalog_snapshot WHERE id = 1", [], |r| r.get(0)).unwrap();
    serde_json::from_slice(&blob).unwrap()
}

/// `(focused_intent_id, current_release_id, listening_mode)` as the Catalog projects them.
fn mesh_of(session: &CoreSession) -> (Value, Value, Value) {
    let s = snapshot_of(session);
    (s["focused_intent_id"].clone(), s["current_release_id"].clone(), s["listening_mode"].clone())
}

fn mesh(bag: &Bag) -> (Value, Value, Value) {
    mesh_of(&bag.session)
}

fn s(id: Uuid) -> Value {
    json!(id.to_string())
}

fn ids_of(bag: &Bag, which: &[usize]) -> Vec<String> {
    which.iter().map(|n| bag.mixes[*n].to_string()).collect()
}

fn sequence_of(bag: &mut Bag, intent: Uuid) -> Vec<String> {
    bag.invoke("intentSequence", json!({ "intentId": intent.to_string() }))["entries"]
        .as_array()
        .unwrap()
        .iter()
        .map(|e| e["mix_id"].as_str().unwrap().to_string())
        .collect()
}

fn own_sequence(bag: &mut Bag) -> Vec<String> {
    let intent = bag.intent;
    sequence_of(bag, intent)
}

fn past_rows(log: &Value) -> Vec<Value> {
    log["items"]
        .as_array()
        .unwrap()
        .iter()
        .filter(|r| r["offset"].as_i64().unwrap() < 0)
        .cloned()
        .collect()
}

fn is_past(bag: &mut Bag, mix_index: usize) -> bool {
    let mix = bag.mixes[mix_index];
    past_rows(&bag.playlog()).iter().any(|r| r["id"] == s(mix))
}

fn focus_own(bag: &mut Bag) {
    let intent = bag.intent;
    bag.invoke("focusIntent", json!({ "intentId": intent.to_string() }));
}

fn restore(bag: &mut Bag, mix_index: usize) -> Value {
    let mix = bag.mixes[mix_index];
    bag.invoke("previousRestore", json!({ "mixId": mix.to_string() }))
}

/// An Intent with no hours of its own whose Sequence is `mixes[picks]` (Techno).
fn add_intent_with_sequence(bag: &mut Bag, picks: &[usize]) -> Uuid {
    add_intent_with_sequence_tags(bag, picks, &[])
}

/// Like [`add_intent_with_sequence`], optional tag filter (empty = all eligible platforms).
fn add_intent_with_sequence_tags(bag: &mut Bag, picks: &[usize], tags: &[&str]) -> Uuid {
    let intent = uuid();
    let mut payload = json!({
        "id": intent.to_string(),
        "name": "Techno",
        "seed": 9,
        "device_hours": [],
    });
    if !tags.is_empty() {
        payload["tags"] = json!(tags);
    }
    bag.session
        .append_local(EventType::IntentUpserted, payload)
        .unwrap();
    bag.session
        .append_local(
            EventType::SequenceBuilt,
            json!({
                "intent_id": intent.to_string(),
                "entries": picks.iter().enumerate().map(|(i, n)| json!({
                    "mix_id": bag.mixes[*n].to_string(), "position": i, "bucket": "unrated",
                })).collect::<Vec<_>>(),
            }),
        )
        .unwrap();
    intent
}

// --- Played ------------------------------------------------------------------------------------

#[test]
fn restoring_a_played_release_clears_played_and_plays_it_from_sequence_front() {
    let mut bag = bag(4, 4, 4);
    focus_own(&mut bag);
    bag.begin(bag.mixes[0]);
    bag.invoke("markPlayed", json!({}));
    assert!(is_past(&mut bag, 0));
    assert_eq!(mesh(&bag).1, s(bag.mixes[1]));

    let restored = restore(&mut bag, 0);

    assert_eq!(restored["mixId"], s(bag.mixes[0]));
    assert_eq!(restored["intentId"], s(bag.intent));
    assert_eq!(restored["playing"], json!(true));
    assert_eq!(restored["positionSeconds"], json!(0.0));
    assert_eq!(mesh(&bag), (s(bag.intent), s(bag.mixes[0]), json!("playing")));
    // Sticky Played is gone: the Release is Sequence[0] again and no longer a past row.
    assert_eq!(bag.count_events("past_cleared"), 1);
    assert_eq!(own_sequence(&mut bag), ids_of(&bag, &[0, 1, 2, 3]));
    assert!(!is_past(&mut bag, 0));
    let player = bag.player();
    assert_eq!(player["current_mix_id"], s(bag.mixes[0]));
    assert_eq!(player["playing"], json!(true));
    assert_eq!(player["listening_mode"], json!("playing"));
    // The Shell can load it: the restored Release is the live Current with a local File.
    let playable = bag.invoke(
        "playablePath",
        json!({ "intentId": bag.intent.to_string(), "mixId": bag.mixes[0].to_string() }),
    );
    assert_eq!(playable["ready"], json!(true), "{playable}");
    // Playlog: the restored Release is offset 0.
    let rows = bag.rows();
    assert!(rows.contains(&(0, bag.mixes[0].to_string())), "{rows:?}");
}

#[test]
fn sticky_past_survives_fill_prune_after_later_advance() {
    // Skip retires mixes[0] (cushion), Mark played retires mixes[1] (overwrites cushion). Fill
    // prune must not drop mixes[0]'s File while sticky Skipped — Previous-restore needs it.
    let mut bag = bag(4, 4, 4);
    focus_own(&mut bag);
    bag.begin(bag.mixes[0]);
    bag.invoke("skip", json!({}));
    bag.invoke("markPlayed", json!({}));
    wait_fill_idle(&mut bag.session);
    assert!(
        bag.dir.path().join("blobs").join(bag.mixes[0].to_string()).exists(),
        "sticky Skipped File must survive fill prune"
    );

    let restored = restore(&mut bag, 0);

    assert_eq!(restored["mixId"], s(bag.mixes[0]));
    assert_eq!(restored["playing"], json!(true));
}

#[test]
fn mark_played_mix_id_keeps_file_for_previous_restore_after_fill() {
    let mut bag = bag(4, 4, 4);
    focus_own(&mut bag);
    bag.invoke("markPlayed", json!({ "mixId": bag.mixes[2].to_string() }));
    wait_fill_idle(&mut bag.session);
    assert!(
        bag.dir.path().join("blobs").join(bag.mixes[2].to_string()).exists(),
        "sticky Played File must survive retire-delete and fill prune"
    );

    let restored = restore(&mut bag, 2);

    assert_eq!(restored["mixId"], s(bag.mixes[2]));
    assert_eq!(restored["playing"], json!(true));
}

#[test]
fn a_restored_played_release_can_be_played_and_skipped_again() {
    let mut bag = bag(4, 4, 4);
    focus_own(&mut bag);
    bag.begin(bag.mixes[0]);
    bag.invoke("markPlayed", json!({}));
    restore(&mut bag, 0);

    // The un-Played Release is eligible: marking it Played again sticks (newer than the clear).
    bag.invoke("markPlayed", json!({}));

    assert!(is_past(&mut bag, 0));
    assert_eq!(bag.count_events("played"), 2);
    assert_eq!(mesh(&bag).1, s(bag.mixes[1]));
}

// --- Skipped -----------------------------------------------------------------------------------

#[test]
fn restoring_a_skipped_release_clears_skipped_and_plays_it_from_zero() {
    // Three-slot budget so Skip survivors cover it and same-fillup exclude keeps m0 out
    // until Previous restores it to the front.
    let mut bag = bag(4, 3, 4);
    focus_own(&mut bag);
    bag.begin(bag.mixes[0]);
    bag.invoke("reportPlayhead", json!({ "positionSeconds": 20.0 }));
    bag.invoke("skip", json!({}));
    let row = past_rows(&bag.playlog()).into_iter().find(|r| r["id"] == s(bag.mixes[0])).unwrap();
    assert_eq!(row["past_kind"], json!("skipped"));
    assert_eq!(own_sequence(&mut bag), ids_of(&bag, &[1, 2, 3]));

    let restored = restore(&mut bag, 0);

    assert_eq!(restored["mixId"], s(bag.mixes[0]));
    assert_eq!(restored["playing"], json!(true));
    // Previous restarts the Release even though the Skip left the playhead at 0:20.
    assert_eq!(restored["positionSeconds"], json!(0.0));
    assert_eq!(bag.player()["position_seconds"], json!(0.0));
    assert_eq!(mesh(&bag), (s(bag.intent), s(bag.mixes[0]), json!("playing")));
    assert_eq!(own_sequence(&mut bag), ids_of(&bag, &[0, 1, 2, 3]));
    assert!(!is_past(&mut bag, 0));
    assert_eq!(bag.count_events("past_cleared"), 1);
}

#[test]
fn a_restored_skipped_release_can_be_skipped_again() {
    let mut bag = bag(4, 4, 4);
    focus_own(&mut bag);
    bag.begin(bag.mixes[0]);
    bag.invoke("skip", json!({}));
    restore(&mut bag, 0);

    bag.invoke("skip", json!({}));

    let row = past_rows(&bag.playlog()).into_iter().find(|r| r["id"] == s(bag.mixes[0])).unwrap();
    assert_eq!(row["past_kind"], json!("skipped"));
    assert_eq!(bag.count_events("skipped"), 2);
}

// --- Source Intent / Focus -------------------------------------------------------------------------

#[test]
fn restore_prefers_focused_intent_when_its_filter_matches() {
    // Playing Warmup (m0) while Focused on open-filter Techno [m3, m2]: Skip retires m0
    // with Warmup as source, but Previous lands on Focused Techno (filter matches).
    let mut bag = bag(4, 4, 4);
    let techno = add_intent_with_sequence(&mut bag, &[3, 2]);
    bag.begin(bag.mixes[0]);
    bag.invoke("focusIntent", json!({ "intentId": techno.to_string() }));
    bag.invoke("skip", json!({}));
    assert_eq!(mesh(&bag), (s(techno), s(bag.mixes[3]), json!("playing")));

    let restored = restore(&mut bag, 0);

    assert_eq!(restored["intentId"], s(techno));
    assert_eq!(mesh(&bag), (s(techno), s(bag.mixes[0]), json!("playing")));
    assert_eq!(sequence_of(&mut bag, techno)[0], bag.mixes[0].to_string());
    // Displaced Current (m3) parked at Techno [1].
    assert_eq!(sequence_of(&mut bag, techno)[1], bag.mixes[3].to_string());
    let log = bag.playlog();
    assert_eq!(log["focused_intent_id"], s(techno));
    assert_eq!(log["current_mix_id"], s(bag.mixes[0]));
}

#[test]
fn restore_uses_source_intent_when_focused_filter_does_not_match() {
    // Skip on Warmup, then Focus a YouTube-only Intent: Focused filter rejects soundcloud m0,
    // so Previous restores into source Warmup (and Focuses it).
    let mut bag = bag(4, 4, 4);
    focus_own(&mut bag);
    bag.begin(bag.mixes[0]);
    bag.invoke("skip", json!({}));
    assert!(is_past(&mut bag, 0));
    let youtube_only = uuid();
    bag.session
        .append_local(
            EventType::IntentUpserted,
            json!({
                "id": youtube_only.to_string(),
                "name": "YT",
                "seed": 9,
                "platforms": ["youtube"],
                "device_hours": [],
            }),
        )
        .unwrap();
    bag.invoke("focusIntent", json!({ "intentId": youtube_only.to_string() }));

    let restored = restore(&mut bag, 0);

    assert_eq!(restored["intentId"], s(bag.intent));
    assert_eq!(mesh(&bag), (s(bag.intent), s(bag.mixes[0]), json!("playing")));
    assert_eq!(own_sequence(&mut bag)[0], bag.mixes[0].to_string());
    assert!(!is_past(&mut bag, 0));
}

#[test]
fn restore_parks_displaced_current_at_sequence_one_on_its_intent() {
    // Same-Intent: Skip m0 → Current m1 at head; Previous m0 → [m0, m1, …] (already [1]).
    // Playlog must show displaced m1 as upcoming +1, not cushion past −1.
    let mut bag = bag(4, 4, 4);
    focus_own(&mut bag);
    bag.begin(bag.mixes[0]);
    bag.invoke("skip", json!({}));
    assert_eq!(mesh(&bag).1, s(bag.mixes[1]));

    restore(&mut bag, 0);

    assert_eq!(own_sequence(&mut bag), ids_of(&bag, &[0, 1, 2, 3]));
    assert_eq!(mesh(&bag), (s(bag.intent), s(bag.mixes[0]), json!("playing")));
    let rows = bag.rows();
    assert!(
        rows.contains(&(1, bag.mixes[1].to_string())),
        "parked Current must be Playlog +1, got {rows:?}"
    );
    assert!(
        !rows.iter().any(|(o, id)| *o < 0 && id == &bag.mixes[1].to_string()),
        "parked Current must not be Playlog past: {rows:?}"
    );
}

#[test]
fn restore_of_a_legacy_past_row_without_a_source_intent_uses_the_focused_intent() {
    // A Played Event from an older writer carries no `intent_id`. Fresh Releases top the
    // Sequence up, so the Played one is not redrawn into upcoming.
    let mut bag = bag_with(Spec { total: 6, sequenced: 4, assigned: 4, local: 6, album: false });
    focus_own(&mut bag);
    bag.invoke("markPlayed", json!({ "mixId": bag.mixes[2].to_string() }));
    // Sticky Played keeps the File through fill prune; wait only so Last heard lands after
    // maintenance Events, then restore without rewriting bytes.
    wait_fill_idle(&mut bag.session);
    bag.session
        .append_local(EventType::LastHeard, json!({ "mix_id": bag.mixes[2].to_string() }))
        .unwrap();
    let row = past_rows(&bag.playlog()).into_iter().next().unwrap();
    assert_eq!(row["source_intent_id"], Value::Null);

    let restored = restore(&mut bag, 2);

    assert_eq!(restored["intentId"], s(bag.intent));
    assert_eq!(mesh(&bag), (s(bag.intent), s(bag.mixes[2]), json!("playing")));
    assert_eq!(own_sequence(&mut bag)[0], bag.mixes[2].to_string());
}

// --- Refusals (nothing changes) ------------------------------------------------------------------

#[test]
fn restore_without_a_local_file_refuses_and_writes_nothing() {
    let mut bag = bag(3, 3, 1);
    focus_own(&mut bag);
    bag.begin(bag.mixes[0]);
    bag.invoke("markPlayed", json!({}));
    // The Played Release's File is gone from this Device.
    std::fs::remove_dir_all(bag.dir.path().join("blobs")).ok();
    let before = bag.event_types().len();
    let mesh_before = mesh(&bag);

    let reason = bag.refuses("previousRestore", json!({ "mixId": bag.mixes[0].to_string() }));

    assert!(reason.contains("no local file"), "{reason}");
    assert_eq!(bag.event_types().len(), before);
    assert_eq!(mesh(&bag), mesh_before);
}

#[test]
fn restore_of_a_rejected_unknown_or_unplayed_release_is_refused() {
    let mut bag = bag(3, 3, 3);
    focus_own(&mut bag);
    bag.begin(bag.mixes[0]);
    bag.invoke("skip", json!({}));
    bag.invoke("mixReject", json!({ "mixId": bag.mixes[0].to_string() }));
    let before = bag.event_types().len();

    let rejected = bag.refuses("previousRestore", json!({ "mixId": bag.mixes[0].to_string() }));
    let unknown = bag.refuses("previousRestore", json!({ "mixId": uuid().to_string() }));
    let upcoming = bag.refuses("previousRestore", json!({ "mixId": bag.mixes[2].to_string() }));
    let missing = bag.refuses("previousRestore", json!({}));

    assert!(rejected.contains("rejected"), "{rejected}");
    assert!(unknown.contains("unknown"), "{unknown}");
    assert!(upcoming.contains("past"), "{upcoming}");
    assert!(missing.contains("mixId"), "{missing}");
    assert_eq!(bag.event_types().len(), before);
}

// --- Peer yield + Peer sync -----------------------------------------------------------------------

#[test]
fn restore_asks_peers_to_yield_and_stays_defined_with_none() {
    // No reachable Peer here: the verb still succeeds (yield is best-effort, never blocks Play).
    let mut bag = bag(3, 3, 3);
    focus_own(&mut bag);
    bag.begin(bag.mixes[0]);
    bag.invoke("markPlayed", json!({}));

    let restored = restore(&mut bag, 0);

    assert_eq!(restored["playing"], json!(true));
}

#[test]
fn a_synced_peer_sees_focus_current_and_the_restored_sequence_head() {
    // Focused Techno matches m0, so Previous restores into Techno (not Warmup source).
    let mut a = bag(4, 4, 4);
    let techno = add_intent_with_sequence(&mut a, &[3, 2]);
    a.begin(a.mixes[0]);
    a.invoke("focusIntent", json!({ "intentId": techno.to_string() }));
    a.invoke("skip", json!({}));
    restore(&mut a, 0);
    let events = a.session.events_after_cursors(&Default::default()).unwrap();
    let a_pem: String = rusqlite::Connection::open(a.dir.path().join("tunebag.sqlite"))
        .unwrap()
        .query_row("SELECT value FROM meta WHERE key = 'public_key_pem'", [], |r| r.get(0))
        .unwrap();
    let dir_b = tempfile::tempdir().unwrap();
    let mut b = CoreSession::start("peer", dir_b.path().to_path_buf(), true).unwrap();
    b.append_local(
        EventType::DevicePaired,
        json!({ "id": a.session.device_id, "name": "a", "public_key_pem": a_pem, "priority": 50 }),
    )
    .unwrap();
    b.ingest_events(events).unwrap();

    let log = b.invoke("playlog", &json!({ "intentId": techno.to_string() })).unwrap();

    assert_eq!(mesh_of(&b), (s(techno), s(a.mixes[0]), json!("playing")));
    assert_eq!(log["focused_intent_id"], s(techno));
    assert_eq!(log["current_mix_id"], s(a.mixes[0]));
    let sequence = b
        .invoke("intentSequence", &json!({ "intentId": techno.to_string() }))
        .unwrap();
    assert_eq!(sequence["entries"][0]["mix_id"], s(a.mixes[0]));
    // The clear won on the Peer too: the Release is not in its past any more.
    assert!(past_rows(&log).iter().all(|r| r["id"] != s(a.mixes[0])));
}

// --- Notices ------------------------------------------------------------------------------------------

#[test]
fn restore_notifies_playlog_and_player() {
    let _g = GLOBAL.lock().unwrap_or_else(|e| e.into_inner());
    let abi_dir = tempfile::tempdir().unwrap();
    let name = CString::new("notices").unwrap();
    let data_dir = CString::new(abi_dir.path().to_str().unwrap()).unwrap();
    tunebag_core_free_string(tunebag_core_bridge_start(name.as_ptr(), data_dir.as_ptr(), false));
    assert!(tunebag_core_bridge_subscribe_notices(on_notice, std::ptr::null_mut()));

    let mut bag = bag(3, 3, 3);
    focus_own(&mut bag);
    bag.begin(bag.mixes[0]);
    bag.invoke("markPlayed", json!({}));
    seen();

    restore(&mut bag, 0);
    let sections = seen();
    assert!(sections.contains(&"player".to_string()), "{sections:?}");
    assert!(sections.contains(&"playlog".to_string()), "{sections:?}");

    tunebag_core_bridge_unsubscribe_notices();
    tunebag_core_bridge_stop();
}
