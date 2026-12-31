//! **Soft Skip** target at the Device core API seam: `playerState.soft_skip_target_seconds`
//! (ADR-0020). Expected values are product rules read off CONTEXT, not recomputed.

mod common;

use common::*;
use serde_json::{json, Value};

/// A two-track Album (60 s + 90 s) as the first Release.
fn album_bag() -> Bag {
    bag_with(Spec { total: 1, sequenced: 1, assigned: 1, local: 1, album: true })
}

fn target(bag: &mut Bag) -> Value {
    bag.player()["soft_skip_target_seconds"].clone()
}

#[test]
fn the_target_follows_the_live_playhead_and_runs_out() {
    let mut bag = album_bag();
    bag.begin(bag.mixes[0]);
    assert_eq!(target(&mut bag), json!(60.0));

    // Last track, and +5 min would pass the end: the next Skip is the hard one.
    bag.invoke("tickPlayhead", json!({ "positionSeconds": 70.0 }));
    assert_eq!(target(&mut bag), json!(null));
}

#[test]
fn a_stale_bookmark_is_the_target_early_in_playback() {
    let mut bag = album_bag();
    bag.begin(bag.mixes[0]);
    bag.invoke("pause", json!({ "positionSeconds": 100.0 }));
    bag.session.advance_clock_seconds(601);
    bag.begin(bag.mixes[0]);

    assert_eq!(target(&mut bag), json!(100.0));
    bag.invoke("tickPlayhead", json!({ "positionSeconds": 9.0 }));
    assert_eq!(target(&mut bag), json!(100.0));
    bag.invoke("tickPlayhead", json!({ "positionSeconds": 10.0 }));
    assert_eq!(target(&mut bag), json!(60.0));
}

#[test]
fn a_sub_second_playhead_is_no_bookmark() {
    let mut bag = album_bag();
    bag.begin(bag.mixes[0]);
    bag.invoke("pause", json!({ "positionSeconds": 0.5 }));
    bag.session.advance_clock_seconds(601);
    bag.begin(bag.mixes[0]);

    assert_eq!(target(&mut bag), json!(60.0));
}

#[test]
fn a_paused_release_still_has_its_target() {
    let mut bag = album_bag();
    bag.begin(bag.mixes[0]);
    bag.invoke("pause", json!({ "positionSeconds": 20.0 }));

    assert_eq!(target(&mut bag), json!(60.0));
}

#[test]
fn no_current_release_has_no_target() {
    let dir = tempfile::tempdir().unwrap();
    let mut session = start(dir.path());

    let state = session.invoke("playerState", &json!({})).unwrap();

    assert_eq!(state["soft_skip_target_seconds"], json!(null));
}
