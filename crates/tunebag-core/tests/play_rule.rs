//! Play rule at the Device core API seam: a Rejected Release (Soft or Hard) is never armed or
//! located, whichever verb asks.
//!
//! Reject arrives here as a bare `mix_rejected` Event (a synced Peer, or the window before the
//! deferred fillup runs), so the Release is still in the Sequence and Assignment.

mod common;

use common::*;
use serde_json::{json, Value};
use tunebag_core::EventType;
use uuid::Uuid;

/// Longer than the five-minute Soft Reject window.
const PAST_SOFT_WINDOW_SECONDS: i64 = 301;

fn reject(bag: &mut Bag, mix: Uuid) {
    bag.session.advance_clock_seconds(1);
    bag.session
        .append_local(EventType::MixRejected, json!({ "mix_id": mix.to_string() }))
        .unwrap();
}

fn args(bag: &Bag, mix: Uuid) -> Value {
    json!({ "intentId": bag.intent.to_string(), "mixId": mix.to_string() })
}

#[test]
fn begin_transport_refuses_a_soft_or_hard_rejected_release_and_appends_nothing() {
    for wait in [0, PAST_SOFT_WINDOW_SECONDS] {
        let mut bag = bag(3, 3, 3);
        let mix = bag.mixes[1];
        reject(&mut bag, mix);
        bag.session.advance_clock_seconds(wait);
        let before = bag.event_types();

        let args = args(&bag, mix);
        let reason = bag.refuses("beginTransport", args);

        assert!(reason.contains("rejected Release cannot be played"), "{reason}");
        assert_eq!(bag.event_types(), before);
        assert_eq!(bag.player()["playing"], json!(false));
    }
}

#[test]
fn begin_transport_refuses_a_rejected_mesh_current() {
    let mut bag = bag(3, 3, 3);
    let mix = bag.mixes[0];
    bag.begin(mix);
    bag.invoke("stop", json!({}));
    reject(&mut bag, mix);

    let args = args(&bag, mix);
    let reason = bag.refuses("beginTransport", args);

    assert!(reason.contains("rejected Release cannot be played"), "{reason}");
}

#[test]
fn playable_path_refuses_a_rejected_release_in_assignment_current_or_just_left() {
    let mut bag = bag(3, 3, 3);
    let (left, current, assigned) = (bag.mixes[0], bag.mixes[1], bag.mixes[2]);
    bag.begin(left);
    bag.begin(current);

    for mix in [left, current, assigned] {
        let args = args(&bag, mix);
        assert_eq!(bag.invoke("playablePath", args.clone())["ready"], json!(true));
        reject(&mut bag, mix);

        let path = bag.invoke("playablePath", args);

        assert_eq!(path, json!({ "ready": false, "reason": "rejected Release cannot be played" }));
    }
}

#[test]
fn resume_listening_refuses_a_rejected_current() {
    let mut bag = bag(3, 3, 3);
    let mix = bag.mixes[0];
    bag.begin(mix);
    bag.invoke("pause", json!({}));
    reject(&mut bag, mix);

    let reason = bag.refuses("resumeListening", json!({}));

    assert!(reason.contains("rejected Release cannot be played"), "{reason}");
}

#[test]
fn row_play_and_queue_refuse_a_rejected_release() {
    let mut bag = bag(3, 3, 3);
    let mix = bag.mixes[1];
    reject(&mut bag, mix);

    let row = args(&bag, mix);
    let reason = bag.refuses("playIntent", row.clone());
    assert!(reason.contains("rejected Release cannot be played"), "{reason}");

    let mut queue = row;
    queue["position"] = json!("front");
    let reason = bag.refuses("intentSequenceQueue", queue);
    assert!(reason.contains("rejected Release cannot be queued"), "{reason}");
}

#[test]
fn play_intent_passes_over_a_rejected_sequence_head() {
    let mut bag = bag(3, 3, 3);
    let head = bag.mixes[0];
    reject(&mut bag, head);

    let played = bag.invoke("playIntent", json!({ "intentId": bag.intent.to_string() }));

    assert_eq!(played["mixId"], json!(bag.mixes[1].to_string()));
    assert_eq!(played["playing"], json!(true));
}

#[test]
fn play_intent_with_nothing_local_stops_on_the_first_release_that_is_not_rejected() {
    let mut bag = bag(3, 3, 0);
    let head = bag.mixes[0];
    reject(&mut bag, head);

    let played = bag.invoke("playIntent", json!({ "intentId": bag.intent.to_string() }));

    assert_eq!(played["mixId"], json!(bag.mixes[1].to_string()));
    assert_eq!(played["playing"], json!(false));
}

#[test]
fn play_intent_refuses_a_sequence_holding_only_rejected_releases() {
    let mut bag = bag(2, 2, 2);
    for mix in bag.mixes.clone() {
        reject(&mut bag, mix);
    }

    let reason = bag.refuses("playIntent", json!({ "intentId": bag.intent.to_string() }));

    assert!(reason.contains("empty sequence"), "{reason}");
    assert_eq!(bag.player()["playing"], json!(false));
}

#[test]
fn skip_settles_past_a_rejected_sequence_head() {
    let mut bag = bag(3, 3, 3);
    let (current, rejected, next) = (bag.mixes[0], bag.mixes[1], bag.mixes[2]);
    bag.begin(current);
    reject(&mut bag, rejected);

    let skipped = bag.invoke("skip", json!({}));

    assert_eq!(skipped["mixId"], json!(next.to_string()));
    assert_eq!(skipped["playing"], json!(true));
}

#[test]
fn skip_with_nothing_local_does_not_stop_on_a_rejected_head() {
    let mut bag = bag(3, 3, 1);
    let (current, rejected, next) = (bag.mixes[0], bag.mixes[1], bag.mixes[2]);
    bag.begin(current);
    reject(&mut bag, rejected);

    let skipped = bag.invoke("skip", json!({}));

    assert_eq!(skipped["mixId"], json!(next.to_string()));
    assert_eq!(skipped["playing"], json!(false));
}

#[test]
fn play_target_skips_rejected_releases_for_chrome_and_unnamed_begin() {
    let mut bag = bag(3, 3, 3);
    let head = bag.mixes[0];
    reject(&mut bag, head);
    let next = json!(bag.mixes[1].to_string());

    assert_eq!(bag.playlog()["anchor_mix_id"], next);
    assert_eq!(bag.player()["current_mix_id"], next);
    let begun = bag.invoke("beginTransport", json!({ "intentId": bag.intent.to_string() }));
    assert_eq!(begun["mixId"], next);
}

#[test]
fn a_named_played_release_off_assignment_is_locatable_as_it_is_beginnable() {
    // ADR-0017: the exemptions are one set for `beginTransport` and `playablePath`, including on
    // a Device with no hours for the Intent.
    let mut bag = bag(2, 1, 2);
    let mix = bag.mixes[1];
    bag.session
        .append_local(
            EventType::AssignmentSet,
            json!({
                "intent_id": bag.intent.to_string(), "device_id": bag.session.device_id,
                "mix_ids": [], "budget_seconds": MIX_SECONDS,
            }),
        )
        .unwrap();
    bag.session
        .append_local(
            EventType::Played,
            json!({ "mix_id": mix.to_string(), "intent_id": bag.intent.to_string() }),
        )
        .unwrap();

    let path_args = args(&bag, mix);
    assert_eq!(bag.invoke("playablePath", path_args)["ready"], json!(true));
    assert_eq!(bag.begin(mix)["playing"], json!(true));
}
