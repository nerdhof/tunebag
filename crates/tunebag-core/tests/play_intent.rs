//! Play intent, Playlog row ▶, Pause and Stop as mesh Listening mode (ADR-0017), observed at the
//! Device core API seam: `invoke` verbs, `playerState`, `intentSequence` and the projected
//! Catalog fields (`focused_intent_id` / `current_release_id` / `listening_mode`).
//!
//! Focus is appended as a public Event (ticket 02's `focusIntent` verb is not required here).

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
use tunebag_core::{notice, EventType};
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

fn snapshot(bag: &Bag) -> Value {
    let conn = rusqlite::Connection::open(bag.session.data_dir.join("tunebag.sqlite")).unwrap();
    let blob: Vec<u8> =
        conn.query_row("SELECT blob FROM catalog_snapshot WHERE id = 1", [], |r| r.get(0)).unwrap();
    serde_json::from_slice(&blob).unwrap()
}

/// `(focused_intent_id, current_release_id, listening_mode)` as the Catalog projects them.
fn mesh(bag: &Bag) -> (Value, Value, Value) {
    let s = snapshot(bag);
    (s["focused_intent_id"].clone(), s["current_release_id"].clone(), s["listening_mode"].clone())
}

fn focus(bag: &mut Bag, intent: Uuid) {
    bag.session.advance_clock_seconds(1);
    bag.session
        .append_local(EventType::FocusedIntentSet, json!({ "intent_id": intent.to_string() }))
        .unwrap();
}

fn sequence_ids(bag: &mut Bag, intent: Uuid) -> Vec<String> {
    bag.invoke("intentSequence", json!({ "intentId": intent.to_string() }))["entries"]
        .as_array()
        .unwrap()
        .iter()
        .map(|e| e["mix_id"].as_str().unwrap().to_string())
        .collect()
}

fn focus_own(bag: &mut Bag) {
    let intent = bag.intent;
    focus(bag, intent);
}

fn own_sequence(bag: &mut Bag) -> Vec<String> {
    let intent = bag.intent;
    sequence_ids(bag, intent)
}

fn s(id: Uuid) -> Value {
    json!(id.to_string())
}

// --- Play intent -----------------------------------------------------------------------------

#[test]
fn play_intent_makes_the_focused_head_current_and_audible() {
    let mut bag = bag(3, 3, 3);
    focus_own(&mut bag);

    let played = bag.invoke("playIntent", json!({}));

    assert_eq!(played["mixId"], s(bag.mixes[0]));
    assert_eq!(played["playing"], json!(true));
    assert_eq!(mesh(&bag), (s(bag.intent), s(bag.mixes[0]), json!("playing")));
    let player = bag.player();
    assert_eq!(player["playing"], json!(true));
    assert_eq!(player["current_mix_id"], s(bag.mixes[0]));
    assert_eq!(player["listening_mode"], json!("playing"));
}

#[test]
fn focus_alone_leaves_the_current_release_and_mode_alone() {
    // Two Intents: Warmup (mixes 0..1) is playing; Focus Bravo must not steal the song.
    let mut bag = bag(4, 4, 4);
    let bravo = add_intent(&mut bag, "Bravo", &[2, 3]);
    bag.begin(bag.mixes[1]);
    let before = mesh(&bag);

    focus(&mut bag, bravo);

    let after = mesh(&bag);
    assert_eq!(after.0, s(bravo));
    assert_eq!((&after.1, &after.2), (&before.1, &before.2));
    assert_eq!(after.1, s(bag.mixes[1]));
}

#[test]
fn play_intent_on_another_focus_replaces_current_with_that_sequence_head() {
    let mut bag = bag(4, 4, 4);
    let bravo = add_intent(&mut bag, "Bravo", &[2, 3]);
    bag.begin(bag.mixes[1]);
    focus(&mut bag, bravo);

    bag.invoke("playIntent", json!({}));

    assert_eq!(mesh(&bag), (s(bravo), s(bag.mixes[2]), json!("playing")));
}

#[test]
fn play_intent_pulls_the_first_local_file_to_the_sequence_front() {
    // Only the middle Release has its File.
    let mut bag = bag(3, 3, 0);
    write_blob(bag.dir.path(), bag.mixes[1]);
    focus_own(&mut bag);

    let played = bag.invoke("playIntent", json!({}));

    assert_eq!(played["mixId"], s(bag.mixes[1]));
    assert_eq!(played["playing"], json!(true));
    assert_eq!(
        own_sequence(&mut bag),
        vec![bag.mixes[1], bag.mixes[0], bag.mixes[2]].iter().map(Uuid::to_string).collect::<Vec<_>>()
    );
    assert_eq!(mesh(&bag), (s(bag.intent), s(bag.mixes[1]), json!("playing")));
}

#[test]
fn play_intent_with_nothing_local_keeps_the_head_current_stopped_with_a_message() {
    let mut bag = bag(3, 3, 0);
    focus_own(&mut bag);

    let played = bag.invoke("playIntent", json!({}));

    assert_eq!(played["mixId"], s(bag.mixes[0]));
    assert_eq!(played["playing"], json!(false));
    assert!(played["message"].as_str().unwrap().contains("not local"), "{played}");
    assert_eq!(mesh(&bag), (s(bag.intent), s(bag.mixes[0]), json!("stopped")));
    assert_eq!(bag.player()["playing"], json!(false));
    // The Sequence is untouched.
    assert_eq!(
        own_sequence(&mut bag),
        bag.mixes.iter().map(Uuid::to_string).collect::<Vec<_>>()
    );
}

#[test]
fn nothing_local_play_intent_stops_a_release_that_was_playing_here() {
    let mut bag = bag(3, 3, 1);
    let bravo = add_intent(&mut bag, "Bravo", &[1, 2]);
    bag.begin(bag.mixes[0]);
    focus(&mut bag, bravo);

    let played = bag.invoke("playIntent", json!({}));

    assert_eq!(played["playing"], json!(false));
    assert_eq!(mesh(&bag), (s(bravo), s(bag.mixes[1]), json!("stopped")));
    assert_eq!(bag.player()["playing"], json!(false));
}

#[test]
fn play_intent_works_on_a_device_with_zero_hours_for_the_intent() {
    // Techno's Sequence head is local here, but its hours belong to another Device only.
    let mut bag = bag(3, 3, 3);
    let techno = add_remote_intent(&mut bag, "Techno", &[1, 2]);
    focus(&mut bag, techno);

    let played = bag.invoke("playIntent", json!({}));

    assert_eq!(played["mixId"], s(bag.mixes[1]));
    assert_eq!(mesh(&bag), (s(techno), s(bag.mixes[1]), json!("playing")));
    assert_eq!(bag.player()["playing"], json!(true));
}

#[test]
fn play_intent_on_a_zero_hour_intent_leaves_the_head_playable_for_decode() {
    // No Assignment here, yet the Shell must be able to decode what Play intent chose.
    let mut bag = bag(3, 3, 3);
    let techno = add_remote_intent(&mut bag, "Techno", &[1, 2]);
    focus(&mut bag, techno);
    let args = |mix: Uuid| json!({ "intentId": techno.to_string(), "mixId": mix.to_string() });

    let before = bag.invoke("playablePath", args(bag.mixes[1]));
    assert_eq!(before["ready"], json!(false));

    bag.invoke("playIntent", json!({}));

    let path = bag.invoke("playablePath", args(bag.mixes[1]));
    assert_eq!(path["ready"], json!(true), "{path}");
    // Only the live Current is widened, not the rest of the zero-hour Sequence.
    let other = bag.invoke("playablePath", args(bag.mixes[2]));
    assert_eq!(other["ready"], json!(false));
}

#[test]
fn play_intent_with_an_explicit_intent_focuses_it_first() {
    let mut bag = bag(4, 4, 4);
    let bravo = add_intent(&mut bag, "Bravo", &[2, 3]);

    bag.invoke("playIntent", json!({ "intentId": bravo.to_string() }));

    assert_eq!(mesh(&bag), (s(bravo), s(bag.mixes[2]), json!("playing")));
}

#[test]
fn play_intent_refuses_without_focus_or_an_intent() {
    let mut bag = bag(3, 3, 3);
    let reason = bag.refuses("playIntent", json!({}));
    assert!(reason.contains("focus"), "{reason}");
    assert_eq!(mesh(&bag), (Value::Null, Value::Null, json!("stopped")));
}

#[test]
fn play_intent_refuses_an_empty_sequence_and_leaves_current_alone() {
    let mut bag = bag(3, 3, 3);
    bag.session
        .append_local(EventType::CurrentReleaseSet, json!({ "mix_id": bag.mixes[0].to_string() }))
        .unwrap();
    bag.session.append_local(EventType::ListeningModeSet, json!({ "mode": "paused" })).unwrap();
    let before = mesh(&bag);
    let hollow = add_remote_intent(&mut bag, "Hollow", &[]);
    focus(&mut bag, hollow);

    let reason = bag.refuses("playIntent", json!({}));

    assert!(reason.contains("empty"), "{reason}");
    let after = mesh(&bag);
    assert_eq!((&after.1, &after.2), (&before.1, &before.2));
}

// --- Row ▶ -------------------------------------------------------------------------------------

#[test]
fn row_play_moves_the_release_to_sequence_front_sets_current_and_plays() {
    let mut bag = bag(4, 4, 4);
    focus_own(&mut bag);

    let played = bag.invoke(
        "playIntent",
        json!({ "intentId": bag.intent.to_string(), "mixId": bag.mixes[2].to_string() }),
    );

    assert_eq!(played["mixId"], s(bag.mixes[2]));
    assert_eq!(
        own_sequence(&mut bag),
        vec![bag.mixes[2], bag.mixes[0], bag.mixes[1], bag.mixes[3]]
            .iter()
            .map(Uuid::to_string)
            .collect::<Vec<_>>()
    );
    assert_eq!(mesh(&bag), (s(bag.intent), s(bag.mixes[2]), json!("playing")));
    assert_eq!(bag.player()["playing"], json!(true));
}

#[test]
fn row_play_of_a_release_without_a_local_file_refuses_and_changes_nothing() {
    let mut bag = bag(3, 3, 1);
    focus_own(&mut bag);
    let before = mesh(&bag);

    let reason = bag.refuses(
        "playIntent",
        json!({ "intentId": bag.intent.to_string(), "mixId": bag.mixes[2].to_string() }),
    );

    assert!(reason.contains("no local file"), "{reason}");
    assert_eq!(mesh(&bag), before);
    assert_eq!(
        own_sequence(&mut bag),
        bag.mixes.iter().map(Uuid::to_string).collect::<Vec<_>>()
    );
}

#[test]
fn row_play_does_not_touch_the_playlog_of_another_intents_current() {
    // Row ▶ on the Focused Intent while another Intent's Release is Current: Current moves.
    let mut bag = bag(4, 4, 4);
    let bravo = add_intent(&mut bag, "Bravo", &[2, 3]);
    bag.begin(bag.mixes[0]);
    focus(&mut bag, bravo);

    bag.invoke("playIntent", json!({ "mixId": bag.mixes[3].to_string() }));

    assert_eq!(mesh(&bag), (s(bravo), s(bag.mixes[3]), json!("playing")));
}

/// Playlog Skip to on offset +1 after Focus intent (dropdown), while another Intent's Current
/// is still at 0. Toolbar Play intent (no mixId) is the control that already works in the UI.
#[test]
fn skip_to_offset_one_after_focus_plays_that_release() {
    let mut bag = bag(4, 4, 4);
    let bravo = add_intent(&mut bag, "Bravo", &[2, 3]);
    bag.begin(bag.mixes[0]);
    bag.invoke("focusIntent", json!({ "intentId": bravo.to_string() }));

    let log = bag.invoke("playlog", json!({ "intentId": bravo.to_string() }));
    let items = log["items"].as_array().unwrap();
    let offset_one = items
        .iter()
        .find(|r| r["offset"] == json!(1))
        .unwrap_or_else(|| panic!("expected offset +1 in {items:?}"));
    assert_eq!(offset_one["id"], s(bag.mixes[2]));
    assert_eq!(offset_one["playable"], json!(true), "{offset_one}");

    let played = bag.invoke(
        "playIntent",
        json!({ "intentId": bravo.to_string(), "mixId": offset_one["id"].clone() }),
    );

    assert_eq!(played["mixId"], s(bag.mixes[2]));
    assert_eq!(played["playing"], json!(true));
    assert_eq!(mesh(&bag), (s(bravo), s(bag.mixes[2]), json!("playing")));
}

/// Same Focus → Skip to path on a zero-hour Intent: core must allow row ▶ (via_sequence),
/// matching toolbar Play intent which already works without mixId.
#[test]
fn skip_to_offset_one_after_focus_on_zero_hour_intent() {
    let mut bag = bag(4, 4, 4);
    let techno = add_remote_intent(&mut bag, "Techno", &[2, 3]);
    bag.begin(bag.mixes[0]);
    bag.invoke("focusIntent", json!({ "intentId": techno.to_string() }));

    let log = bag.invoke("playlog", json!({ "intentId": techno.to_string() }));
    let items = log["items"].as_array().unwrap();
    let offset_one = items
        .iter()
        .find(|r| r["offset"] == json!(1))
        .unwrap_or_else(|| panic!("expected offset +1 in {items:?}"));
    let mix_id = offset_one["id"].as_str().unwrap().to_string();
    assert_eq!(
        offset_one["playable"],
        json!(true),
        "zero-hour Sequence locals must be Skip-to playable: {offset_one}"
    );

    let played = bag.invoke(
        "playIntent",
        json!({ "intentId": techno.to_string(), "mixId": mix_id }),
    );

    assert_eq!(played["playing"], json!(true), "{played}");
    assert_eq!(played["mixId"], json!(mix_id));
}

/// Shell race after Focus: Skip to can send the new Intent with a mix from the
/// previous Intent's Sequence. Core refuses — that is the INVOKE_FAILED snackbar.
#[test]
fn row_play_of_a_mix_that_does_not_match_the_intent_filter_is_refused() {
    let mut bag = bag(3, 3, 3);
    let other_artist = uuid();
    bag.session
        .append_local(
            EventType::ArtistAdded,
            json!({
                "id": other_artist.to_string(),
                "platform": "soundcloud",
                "platform_id": "artist-2",
                "name": "DJ Two",
                "url": "https://example.com/dj-two",
            }),
        )
        .unwrap();
    let jazz_mix = uuid();
    bag.session
        .append_local(
            EventType::MixAdded,
            json!({
                "id": jazz_mix.to_string(),
                "artist_id": other_artist.to_string(),
                "platform": "soundcloud",
                "platform_id": "jazz-1",
                "title": "Jazz Set",
                "url": "https://example.com/jazz",
                "duration_seconds": MIX_SECONDS,
            }),
        )
        .unwrap();
    write_blob(bag.dir.path(), jazz_mix);
    let jazz = add_intent_for_artist(&mut bag, "Jazz", other_artist, &[jazz_mix]);
    bag.invoke("focusIntent", json!({ "intentId": jazz.to_string() }));

    let reason = bag.refuses(
        "playIntent",
        json!({
            "intentId": jazz.to_string(),
            "mixId": bag.mixes[0].to_string(),
        }),
    );
    assert!(reason.contains("does not match"), "{reason}");
}

/// Idle Focus (no Current): sequence starts at +1. Skip to that head must play.
#[test]
fn skip_to_offset_one_when_idle_after_focus() {
    let mut bag = bag(3, 3, 3);
    let bravo = add_intent(&mut bag, "Bravo", &[1, 2]);
    bag.invoke("focusIntent", json!({ "intentId": bravo.to_string() }));

    let log = bag.invoke("playlog", json!({ "intentId": bravo.to_string() }));
    let items = log["items"].as_array().unwrap();
    assert!(
        items.iter().all(|r| r["offset"] != json!(0)),
        "idle should have no offset 0: {items:?}"
    );
    let offset_one = items
        .iter()
        .find(|r| r["offset"] == json!(1))
        .unwrap_or_else(|| panic!("expected offset +1 in {items:?}"));

    let played = bag.invoke(
        "playIntent",
        json!({
            "intentId": bravo.to_string(),
            "mixId": offset_one["id"].clone(),
        }),
    );
    assert_eq!(played["playing"], json!(true), "{played}");
    assert_eq!(played["mixId"], offset_one["id"]);
}

// --- Pause / Stop --------------------------------------------------------------------------------

#[test]
fn pause_sets_mesh_mode_paused_and_keeps_current_and_playhead() {
    let mut bag = bag(3, 3, 3);
    focus_own(&mut bag);
    bag.invoke("playIntent", json!({}));

    bag.invoke("pause", json!({ "positionSeconds": 42.0 }));

    assert_eq!(mesh(&bag), (s(bag.intent), s(bag.mixes[0]), json!("paused")));
    let player = bag.player();
    assert_eq!(player["listening_mode"], json!("paused"));
    assert_eq!(player["playing"], json!(false));
    assert_eq!(player["position_seconds"], json!(42.0));
}

#[test]
fn stop_sets_mesh_mode_stopped_rewinds_keeps_current_and_focus() {
    let mut bag = bag(3, 3, 3);
    focus_own(&mut bag);
    bag.invoke("playIntent", json!({}));
    bag.invoke("reportPlayhead", json!({ "positionSeconds": 30.0 }));

    bag.invoke("stop", json!({}));

    assert_eq!(mesh(&bag), (s(bag.intent), s(bag.mixes[0]), json!("stopped")));
    let player = bag.player();
    assert_eq!(player["listening_mode"], json!("stopped"));
    assert_eq!(player["playing"], json!(false));
    assert_eq!(player["current_mix_id"], s(bag.mixes[0]));
    assert_eq!(player["position_seconds"], json!(0.0));
}

#[test]
fn play_intent_after_stop_starts_the_same_release_from_zero() {
    let mut bag = bag(3, 3, 3);
    focus_own(&mut bag);
    bag.invoke("playIntent", json!({}));
    bag.invoke("reportPlayhead", json!({ "positionSeconds": 30.0 }));
    bag.invoke("stop", json!({}));

    let played = bag.invoke("playIntent", json!({}));

    assert_eq!(played["mixId"], s(bag.mixes[0]));
    assert_eq!(played["positionSeconds"], json!(0.0));
    assert_eq!(mesh(&bag).2, json!("playing"));
}

#[test]
fn play_intent_after_pause_resumes_the_playhead() {
    let mut bag = bag(3, 3, 3);
    focus_own(&mut bag);
    bag.invoke("playIntent", json!({}));
    bag.invoke("pause", json!({ "positionSeconds": 42.0 }));

    let played = bag.invoke("playIntent", json!({}));

    assert_eq!(played["positionSeconds"], json!(42.0));
    assert_eq!(mesh(&bag).2, json!("playing"));
}

#[test]
fn pause_and_stop_without_a_current_release_write_no_mode_event() {
    let mut bag = bag(3, 3, 3);
    bag.invoke("pause", json!({}));
    bag.invoke("stop", json!({}));
    assert_eq!(bag.count_events("listening_mode_set"), 0);
}

// --- Shell paths that still use beginTransport ---------------------------------------------------

#[test]
fn begin_transport_mirrors_current_and_playing_mode_to_the_mesh() {
    let mut bag = bag(3, 3, 3);
    bag.begin(bag.mixes[1]);
    assert_eq!(mesh(&bag), (Value::Null, s(bag.mixes[1]), json!("playing")));
}

#[test]
fn peer_yield_pauses_this_device_without_writing_the_mesh_mode() {
    // A yield means another Device became the speaker; its Events own the mesh mode.
    let mut bag = bag(3, 3, 3);
    bag.begin(bag.mixes[0]);
    let mode_events = bag.count_events("listening_mode_set");

    let yielded = bag.invoke("yieldPlayback", json!({}));

    assert_eq!(yielded["yielded"], json!(true));
    assert_eq!(bag.player()["playing"], json!(false));
    assert_eq!(bag.count_events("listening_mode_set"), mode_events);
    assert_eq!(mesh(&bag).2, json!("playing"));
}

#[test]
fn play_intent_notifies_player_and_playlog() {
    let _g = GLOBAL.lock().unwrap_or_else(|e| e.into_inner());
    let abi_dir = tempfile::tempdir().unwrap();
    let name = CString::new("notices").unwrap();
    let data_dir = CString::new(abi_dir.path().to_str().unwrap()).unwrap();
    tunebag_core_free_string(tunebag_core_bridge_start(name.as_ptr(), data_dir.as_ptr(), false));
    assert!(tunebag_core_bridge_subscribe_notices(on_notice, std::ptr::null_mut()));

    let mut bag = bag(3, 3, 3);
    focus_own(&mut bag);
    seen();

    bag.invoke("playIntent", json!({}));
    let sections = seen();
    assert!(sections.contains(&"player".to_string()), "{sections:?}");
    assert!(sections.contains(&"playlog".to_string()), "{sections:?}");

    tunebag_core_bridge_unsubscribe_notices();
    tunebag_core_bridge_stop();
}

// --- helpers ---------------------------------------------------------------------------------------

/// A second Intent whose Sequence and local Assignment are `mixes[indices]`.
fn add_intent(bag: &mut Bag, name: &str, indices: &[usize]) -> Uuid {
    let ids: Vec<Uuid> = indices.iter().map(|i| bag.mixes[*i]).collect();
    add_intent_for_artist(bag, name, bag.artist, &ids)
}

/// Intent filtered to `artist` whose Sequence/Assignment are the given mix ids.
fn add_intent_for_artist(bag: &mut Bag, name: &str, artist: Uuid, mix_ids: &[Uuid]) -> Uuid {
    let me = bag.session.device_id.clone();
    let intent = uuid();
    let ids: Vec<String> = mix_ids.iter().map(Uuid::to_string).collect();
    let budget = mix_ids.len() as i64 * MIX_SECONDS;
    bag.session
        .append_local(
            EventType::IntentUpserted,
            json!({
                "id": intent.to_string(),
                "name": name,
                "seed": 3,
                "artist_ids": [artist.to_string()],
                "device_hours": [{ "device_id": me, "budget_seconds": budget }],
            }),
        )
        .unwrap();
    bag.session
        .append_local(
            EventType::SequenceBuilt,
            json!({
                "intent_id": intent.to_string(),
                "entries": ids.iter().enumerate().map(|(i, m)| json!({
                    "mix_id": m, "position": i, "bucket": "unrated",
                })).collect::<Vec<_>>(),
            }),
        )
        .unwrap();
    bag.session
        .append_local(
            EventType::AssignmentSet,
            json!({
                "intent_id": intent.to_string(),
                "device_id": me,
                "mix_ids": ids,
                "budget_seconds": budget,
            }),
        )
        .unwrap();
    intent
}

/// An Intent whose only Device hours belong to a Peer: no Assignment here. Its Sequence (if
/// any) is `mixes[indices]`.
fn add_remote_intent(bag: &mut Bag, name: &str, indices: &[usize]) -> Uuid {
    let intent = uuid();
    bag.session
        .append_local(
            EventType::IntentUpserted,
            json!({
                "id": intent.to_string(),
                "name": name,
                "seed": 5,
                "device_hours": [{ "device_id": uuid().to_string(), "budget_seconds": 600 }],
            }),
        )
        .unwrap();
    if !indices.is_empty() {
        bag.session
            .append_local(
                EventType::SequenceBuilt,
                json!({
                    "intent_id": intent.to_string(),
                    "entries": indices.iter().enumerate().map(|(i, m)| json!({
                        "mix_id": bag.mixes[*m].to_string(), "position": i, "bucket": "unrated",
                    })).collect::<Vec<_>>(),
                }),
            )
            .unwrap();
    }
    intent
}
