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
fn closing_the_session_right_after_skip_keeps_the_fillup() {
    let mut bag = playing_deferred();
    bag.invoke("skip", json!({}));
    let mut bag = bag.reopen();
    let rest = ids(&bag.mixes[1..]);
    assert_eq!(sequence(&mut bag), rest);
}
