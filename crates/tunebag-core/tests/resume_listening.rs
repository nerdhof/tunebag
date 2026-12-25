//! `resumeListening` at the Device core API seam (`CoreSession::invoke`): resume the paused
//! mesh Current on this Device.

mod common;

use common::*;
use serde_json::json;

#[test]
fn resume_listening_resumes_the_paused_current_at_its_playhead() {
    let mut bag = bag(3, 3, 3);
    bag.begin(bag.mixes[1]);
    bag.invoke("pause", json!({ "positionSeconds": 42.0 }));

    let resumed = bag.invoke("resumeListening", json!({}));

    assert_eq!(
        resumed,
        json!({
            "mixId": bag.mixes[1].to_string(),
            "intentId": bag.intent.to_string(),
            "playing": true,
            "positionSeconds": 42.0,
        })
    );
    let player = bag.player();
    assert_eq!(player["playing"], json!(true));
    assert_eq!(player["listening_mode"], json!("playing"));
    assert_eq!(player["current_mix_id"], json!(bag.mixes[1].to_string()));
}

#[test]
fn resume_listening_refuses_unless_the_mode_is_paused() {
    let mut bag = bag(3, 3, 3);
    assert!(bag.refuses("resumeListening", json!({})).contains("no current release"));

    bag.begin(bag.mixes[0]);
    let events = bag.event_types();
    assert!(bag.refuses("resumeListening", json!({})).contains("not paused"));
    assert_eq!(bag.event_types(), events);

    bag.invoke("stop", json!({}));
    let events = bag.event_types();
    assert!(bag.refuses("resumeListening", json!({})).contains("not paused"));
    assert_eq!(bag.event_types(), events);
    assert_eq!(bag.player()["listening_mode"], json!("stopped"));
}

#[test]
fn resume_listening_refuses_a_current_without_a_local_file() {
    let mut bag = bag(3, 3, 3);
    bag.begin(bag.mixes[0]);
    bag.invoke("pause", json!({ "positionSeconds": 42.0 }));
    std::fs::remove_file(bag.dir.path().join("blobs").join(bag.mixes[0].to_string())).unwrap();

    assert!(bag.refuses("resumeListening", json!({})).contains("no local file"));
    assert_eq!(bag.player()["listening_mode"], json!("paused"));
}

#[test]
fn resume_listening_keeps_a_long_paused_playhead() {
    let mut bag = bag(2, 2, 2);
    bag.begin(bag.mixes[0]);
    bag.invoke("pause", json!({ "positionSeconds": 42.0 }));
    // Past the ten-minute auto-resume window that applies to stopped / idle Releases.
    bag.session.advance_clock_seconds(3600);

    let resumed = bag.invoke("resumeListening", json!({}));

    assert_eq!(resumed["positionSeconds"], json!(42.0));
    assert_eq!(bag.player()["position_seconds"], json!(42.0));
}
