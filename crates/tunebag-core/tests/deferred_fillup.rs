//! Production path for Sequence fillup: Skip / Mark played / Reject reply first, fillup lands
//! afterwards on a background pass. Every other listen test runs fillup inline.

mod common;

use std::time::{Duration, Instant};

use common::{bag, Bag};
use serde_json::json;
use uuid::Uuid;

/// Five local Releases, three hours-slots, transport on the first; fillup deferred as shipped.
fn playing_deferred() -> Bag {
    let mut bag = bag(5, 3, 5);
    bag.session.set_inline_sequence_fillup(false);
    bag.begin(bag.mixes[0]);
    bag
}

fn sequence(bag: &mut Bag) -> Vec<String> {
    let intent = bag.intent.to_string();
    bag.invoke("intentSequence", json!({ "intentId": intent }))["entries"]
        .as_array()
        .unwrap()
        .iter()
        .map(|e| e["mix_id"].as_str().unwrap().to_string())
        .collect()
}

fn ids(mixes: &[Uuid]) -> Vec<String> {
    mixes.iter().map(Uuid::to_string).collect()
}

/// Poll the Sequence until the background pass has produced `expected`.
fn eventually_sequence(bag: &mut Bag, expected: &[Uuid]) {
    let deadline = Instant::now() + Duration::from_secs(5);
    loop {
        let actual = sequence(bag);
        if actual == ids(expected) {
            return;
        }
        assert!(Instant::now() < deadline, "fillup never landed: {actual:?}");
        std::thread::sleep(Duration::from_millis(5));
    }
}

#[test]
fn skip_replies_with_the_next_current_and_fillup_lands_afterwards() {
    let mut bag = playing_deferred();
    let reply = bag.invoke("skip", json!({}));
    assert_eq!(reply["mixId"], bag.mixes[1].to_string());
    let rest = bag.mixes[1..].to_vec();
    eventually_sequence(&mut bag, &rest);
}

#[test]
fn back_to_back_skips_drop_both_releases_from_the_sequence() {
    let mut bag = playing_deferred();
    bag.invoke("skip", json!({}));
    bag.invoke("skip", json!({}));
    let rest = bag.mixes[2..].to_vec();
    eventually_sequence(&mut bag, &rest);
}

#[test]
fn mark_played_without_advancing_fills_up_in_the_background() {
    let mut bag = playing_deferred();
    let other = bag.mixes[2];
    bag.invoke("markPlayed", json!({ "mixId": other.to_string() }));
    let rest = [bag.mixes[0], bag.mixes[1], bag.mixes[3], bag.mixes[4]];
    eventually_sequence(&mut bag, &rest);
}

#[test]
fn reject_and_continue_fills_up_in_the_background() {
    let mut bag = playing_deferred();
    let reply = bag.invoke("rejectAndContinue", json!({}));
    assert_eq!(reply["mixId"], bag.mixes[1].to_string());
    let rest = bag.mixes[1..].to_vec();
    eventually_sequence(&mut bag, &rest);
}

#[test]
fn mix_reject_fills_up_in_the_background() {
    let mut bag = playing_deferred();
    let target = bag.mixes[2];
    bag.invoke("mixReject", json!({ "mixId": target.to_string() }));
    let rest: Vec<Uuid> = bag.mixes.iter().copied().filter(|id| *id != target).collect();
    eventually_sequence(&mut bag, &rest);
}

#[test]
fn closing_the_session_right_after_mix_reject_keeps_the_fillup() {
    let mut bag = playing_deferred();
    let target = bag.mixes[2];
    bag.invoke("mixReject", json!({ "mixId": target.to_string() }));
    let mut bag = bag.reopen();
    let rest: Vec<String> = bag
        .mixes
        .iter()
        .filter(|id| **id != target)
        .map(Uuid::to_string)
        .collect();
    assert_eq!(sequence(&mut bag), rest);
}

#[test]
fn drop_places_then_tops_up_in_the_background() {
    let mut bag = playing_deferred();
    let drop_id = bag.mixes[2];
    let reply = bag.invoke(
        "intentSequenceDrop",
        json!({
            "intentId": bag.intent.to_string(),
            "mixId": drop_id.to_string(),
        }),
    );
    assert_eq!(reply["ok"], true);
    // Place is durable on the verb: dropped id is already gone from Sequence.
    assert!(!sequence(&mut bag).iter().any(|id| id == &drop_id.to_string()));
    let rest: Vec<Uuid> = bag.mixes.iter().copied().filter(|id| *id != drop_id).collect();
    eventually_sequence(&mut bag, &rest);
}

#[test]
fn queue_places_then_tops_up_in_the_background() {
    // Transport holds mixes[0]; Queue front while live inserts immediately after Current.
    let mut bag = playing_deferred();
    let queued = bag.mixes[4];
    let reply = bag.invoke(
        "intentSequenceQueue",
        json!({
            "intentId": bag.intent.to_string(),
            "mixId": queued.to_string(),
            "position": "front",
        }),
    );
    assert_eq!(reply["ok"], true);
    assert_eq!(reply["position"], "front");
    let after_place = sequence(&mut bag);
    assert_eq!(after_place[0], bag.mixes[0].to_string());
    assert_eq!(after_place[1], queued.to_string());
    // Top-up lands without undoing the place (index 1 stays the queued Release).
    let deadline = Instant::now() + Duration::from_secs(5);
    loop {
        let actual = sequence(&mut bag);
        if actual.len() >= 2 && actual[1] == queued.to_string() {
            return;
        }
        assert!(Instant::now() < deadline, "queue top-up never landed: {actual:?}");
        std::thread::sleep(Duration::from_millis(5));
    }
}

#[test]
fn closing_the_session_right_after_skip_keeps_the_fillup() {
    let mut bag = playing_deferred();
    bag.invoke("skip", json!({}));
    let mut bag = bag.reopen();
    let rest = ids(&bag.mixes[1..]);
    assert_eq!(sequence(&mut bag), rest);
}
