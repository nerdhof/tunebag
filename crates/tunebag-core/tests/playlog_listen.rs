//! Playlog / Player snapshots and Shell play signals at the Device core API seam
//! (`CoreSession::invoke`: the same names and JSON `tunebag_core_bridge_invoke_json` carries).
//!
//! Catalog state is built only from public Events; expected values are product rules read off
//! the Python Device (Playlog offsets, Player chrome, Skip, fillup after Played), not
//! recomputed with the code under test.

mod common;

use common::*;
use serde_json::json;
use tunebag_core::EventType;

// --- Playlog / Player snapshots ----------------------------------------------------------

#[test]
fn idle_playlog_anchors_on_first_local_assigned_release() {
    let mut bag = bag(5, 3, 3);

    let log = bag.playlog();

    assert_eq!(log["intent_id"], json!(bag.intent.to_string()));
    assert_eq!(log["current_mix_id"], json!(null));
    assert_eq!(log["anchor_mix_id"], json!(bag.mixes[0].to_string()));
    assert_eq!(log["playing"], json!(false));
    assert_eq!(log["past_limit"], json!(20));
    assert_eq!(log["upcoming_limit"], json!(99));
    assert_eq!(log["upcoming_truncated"], json!(false));
    assert_eq!(log["upcoming_remaining"], json!(0));
    // Idle: no offset 0; upcoming (+N from 1) is the full Sequence. Mixes 3 and 4 are not
    // assigned to this Device but still show (hours never clip the plan).
    assert_eq!(
        bag.rows(),
        (0..5).map(|n| (n as i64 + 1, bag.mixes[n].to_string())).collect::<Vec<_>>()
    );
    let row = &log["items"][0];
    assert_eq!(row["artist"], json!("DJ One"));
    assert_eq!(row["artist_url"], json!("https://example.com/dj-one"));
    assert_eq!(row["title"], json!("Set 0"));
    assert_eq!(row["platform"], json!("soundcloud"));
    assert_eq!(row["duration_seconds"], json!(100));
    assert_eq!(row["cache_status"], json!("cached"));
    assert_eq!(row["playable"], json!(true));
    assert_eq!(row["retained_previous"], json!(false));
    assert_eq!(row["wanted_elsewhere"], json!(false));
    assert_eq!(row["rejected"], json!(false));
    assert_eq!(row["soft_rejected"], json!(false));
    assert_eq!(row["size_bytes"], json!(11));
    // Mixes 3 and 4 are in Sequence but outside this Device's Assignment → later, not pending.
    assert_eq!(log["items"][3]["cache_status"], json!("later"));
    assert_eq!(log["items"][4]["cache_status"], json!("later"));
}

#[test]
fn playlog_marks_uncached_rows_pending_and_unplayable() {
    // Only the first Release has its File: the next two are assigned but not packed yet.
    let mut bag = bag(3, 3, 1);

    let log = bag.playlog();
    let items = log["items"].as_array().unwrap();

    assert_eq!(items[0]["cache_status"], json!("cached"));
    assert_eq!(items[1]["cache_status"], json!("pending"));
    assert_eq!(items[1]["playable"], json!(false));
    assert_eq!(items[2]["cache_status"], json!("pending"));
}

#[test]
fn paused_release_stays_at_offset_zero() {
    let mut bag = bag(3, 3, 3);
    bag.begin(bag.mixes[1]);
    bag.invoke("pause", json!({ "positionSeconds": 5.0 }));

    assert_eq!(
        bag.rows().into_iter().filter(|(o, _)| *o >= 0).collect::<Vec<_>>(),
        vec![
            (0, bag.mixes[1].to_string()),
            (1, bag.mixes[0].to_string()),
            (2, bag.mixes[2].to_string()),
        ]
    );
    assert_eq!(bag.playlog()["playing"], json!(false));
}

#[test]
fn other_intent_playlog_keeps_playing_release_at_zero() {
    // Two Intents: Warmup owns mixes 0..1; Bravo owns mixes 2..3.
    let mut bag = bag(4, 2, 4);
    let me = bag.session.device_id.clone();
    let bravo = uuid();
    bag.session
        .append_local(
            EventType::IntentUpserted,
            json!({
                "id": bravo.to_string(),
                "name": "Bravo",
                "seed": 3,
                "device_hours": [{ "device_id": me, "budget_seconds": 200 }],
            }),
        )
        .unwrap();
    bag.session
        .append_local(
            EventType::SequenceBuilt,
            json!({
                "intent_id": bravo.to_string(),
                "entries": [
                    { "mix_id": bag.mixes[2].to_string(), "position": 0, "bucket": "unrated" },
                    { "mix_id": bag.mixes[3].to_string(), "position": 1, "bucket": "unrated" },
                ],
            }),
        )
        .unwrap();
    bag.session
        .append_local(
            EventType::AssignmentSet,
            json!({
                "intent_id": bravo.to_string(),
                "device_id": me,
                "mix_ids": [bag.mixes[2].to_string(), bag.mixes[3].to_string()],
                "budget_seconds": 200,
            }),
        )
        .unwrap();

    bag.begin(bag.mixes[1]);

    let log = bag.invoke("playlog", json!({ "intentId": bravo.to_string() }));
    assert_eq!(log["playing"], json!(false));
    assert_eq!(log["current_mix_id"], json!(bag.mixes[1].to_string()));
    assert_eq!(log["anchor_mix_id"], json!(bag.mixes[2].to_string()));
    let rows: Vec<(i64, String)> = log["items"]
        .as_array()
        .unwrap()
        .iter()
        .map(|r| (r["offset"].as_i64().unwrap(), r["id"].as_str().unwrap().to_string()))
        .filter(|(o, _)| *o >= 0)
        .collect();
    assert_eq!(
        rows,
        vec![
            (0, bag.mixes[1].to_string()),
            (1, bag.mixes[2].to_string()),
            (2, bag.mixes[3].to_string()),
        ]
    );
}

#[test]
fn playlog_for_an_unknown_intent_is_refused() {
    let mut bag = bag(1, 1, 1);

    let reason = bag.refuses("playlog", json!({ "intentId": uuid().to_string() }));

    assert!(reason.contains("unknown intent"), "{reason}");
}

#[test]
fn playlog_upcoming_is_capped_and_flagged_truncated() {
    // Idle: offsets 1..=99 are shown (99 upcoming); the 100th Assignment Release is cut.
    let mut bag = bag(101, 101, 0);

    let log = bag.playlog();

    assert_eq!(log["items"].as_array().unwrap().len(), 99);
    assert_eq!(log["upcoming_truncated"], json!(true));
    assert_eq!(log["upcoming_remaining"], json!(2));
}

#[test]
fn idle_player_state_shows_the_play_target_without_playing() {
    let mut bag = bag(3, 3, 3);

    let state = bag.player();

    assert_eq!(state["playing"], json!(false));
    assert_eq!(state["intent_id"], json!(null));
    assert_eq!(state["current_mix_id"], json!(bag.mixes[0].to_string()));
    assert_eq!(state["title"], json!("Set 0"));
    assert_eq!(state["artist"], json!("DJ One"));
    assert_eq!(state["kind"], json!("mix"));
    assert_eq!(state["duration_seconds"], json!(100));
    assert_eq!(state["position_seconds"], json!(0.0));
    assert_eq!(state["tracks"], json!([]));
    assert_eq!(state["album_index"], json!(null));
    assert_eq!(state["played"], json!(false));
    assert_eq!(state["tags"], json!([]));
}

#[test]
fn player_state_follows_mesh_current_after_local_transport_stops() {
    // After this Device pauses (or yields), a peer-authored Current advance must update
    // Player chrome to the mesh Current — same Release Playlog shows at offset 0. Stale
    // local `pb.current` with a still-local File must not win.
    let mut bag = bag(3, 3, 3);
    bag.begin(bag.mixes[0]);
    bag.invoke("pause", json!({ "positionSeconds": 10.0 }));
    bag.session.advance_clock_seconds(1);
    bag.session
        .append_local(EventType::CurrentReleaseSet, json!({ "mix_id": bag.mixes[1].to_string() }))
        .unwrap();

    let log = bag.playlog();
    let player = bag.player();
    assert_eq!(log["current_mix_id"], json!(bag.mixes[1].to_string()));
    assert_eq!(player["current_mix_id"], json!(bag.mixes[1].to_string()));
    assert_eq!(player["title"], json!("Set 1"));
    assert_eq!(player["playing"], json!(false));
}

#[test]
fn player_state_for_an_intent_without_assignment_is_the_empty_chrome() {
    let dir = tempfile::tempdir().unwrap();
    let mut session = start(dir.path());

    let state = session.invoke("playerState", &json!({})).unwrap();

    assert_eq!(state["current_mix_id"], json!(null));
    assert_eq!(state["playing"], json!(false));
    assert_eq!(state["title"], json!(null));
}

// --- Transport: begin, playhead, seek, pause, stop ---------------------------------------

#[test]
fn begin_transport_arms_the_release_and_playable_path_hands_off_the_file() {
    let mut bag = bag(3, 3, 3);

    let begun = bag.begin(bag.mixes[1]);

    assert_eq!(
        begun,
        json!({
            "mixId": bag.mixes[1].to_string(),
            "intentId": bag.intent.to_string(),
            "playing": true,
            "positionSeconds": 0.0,
        })
    );
    let state = bag.player();
    assert_eq!(state["playing"], json!(true));
    assert_eq!(state["intent_id"], json!(bag.intent.to_string()));
    assert_eq!(state["current_mix_id"], json!(bag.mixes[1].to_string()));
    let log = bag.playlog();
    assert_eq!(log["playing"], json!(true));
    assert_eq!(log["current_mix_id"], json!(bag.mixes[1].to_string()));
    // Offset 0 is the current Release; upcoming is the full Focused Sequence minus Current.
    assert_eq!(
        bag.rows().into_iter().filter(|(o, _)| *o >= 0).collect::<Vec<_>>(),
        vec![
            (0, bag.mixes[1].to_string()),
            (1, bag.mixes[0].to_string()),
            (2, bag.mixes[2].to_string()),
        ]
    );

    let path = bag.invoke(
        "playablePath",
        json!({ "intentId": bag.intent.to_string(), "mixId": bag.mixes[1].to_string() }),
    );
    assert_eq!(path["ready"], json!(true));
    assert!(path["path"].as_str().unwrap().ends_with(&bag.mixes[1].to_string()));
    assert_eq!(path["startSeconds"], json!(0.0));
    assert_eq!(path["timelineBaseSeconds"], json!(0.0));
}

#[test]
fn begin_transport_without_a_mix_picks_the_play_target() {
    let mut bag = bag(3, 3, 3);

    let begun = bag.invoke("beginTransport", json!({ "intentId": bag.intent.to_string() }));

    assert_eq!(begun["mixId"], json!(bag.mixes[0].to_string()));
}

/// A Release left `playing` on this Device (app killed mid-play) with an hour-old Playhead.
fn left_playing_at_an_old_playhead() -> Bag {
    let mut bag = bag(2, 2, 2);
    bag.begin(bag.mixes[0]);
    bag.invoke("reportPlayhead", json!({ "positionSeconds": 42.0 }));
    // A fresh process: mode is still `playing`, nothing is decoding.
    let mut bag = bag.reopen();
    bag.session.advance_clock_seconds(3600);
    bag
}

#[test]
fn begin_transport_explicit_position_wins_and_is_committed() {
    let mut bag = bag(2, 2, 2);
    bag.begin(bag.mixes[0]);
    bag.invoke("reportPlayhead", json!({ "positionSeconds": 42.0 }));

    // Previous with no cushion: restart at 0:00.
    let begun = bag.invoke(
        "beginTransport",
        json!({ "intentId": bag.intent.to_string(), "positionSeconds": 0.0 }),
    );

    assert_eq!(begun["positionSeconds"], json!(0.0));
    bag.invoke("pause", json!({}));
    assert_eq!(bag.player()["position_seconds"], json!(0.0));
}

#[test]
fn begin_transport_near_zero_start_keeps_a_stale_bookmark() {
    let mut bag = left_playing_at_an_old_playhead();

    bag.invoke(
        "beginTransport",
        json!({ "intentId": bag.intent.to_string(), "positionSeconds": 0.0 }),
    );

    assert_eq!(bag.player()["bookmark_seconds"], json!(42.0));
}

#[test]
fn begin_transport_can_hold_the_playhead_of_a_release_left_playing() {
    let mut bag = left_playing_at_an_old_playhead();
    let intent = bag.intent.to_string();

    let held = bag.invoke("beginTransport", json!({ "intentId": intent, "holdPlayhead": true }));

    assert_eq!(held["positionSeconds"], json!(42.0));
}

#[test]
fn begin_transport_age_gates_the_playhead_without_hold() {
    let mut bag = left_playing_at_an_old_playhead();

    let begun = bag.invoke("beginTransport", json!({ "intentId": bag.intent.to_string() }));

    assert_eq!(begun["positionSeconds"], json!(0.0));
}

#[test]
fn begin_transport_hold_does_not_revive_a_stopped_release() {
    let mut bag = bag(2, 2, 2);
    bag.begin(bag.mixes[0]);
    bag.invoke("stop", json!({}));
    let intent = bag.intent.to_string();

    let begun = bag.invoke("beginTransport", json!({ "intentId": intent, "holdPlayhead": true }));

    assert_eq!(begun["positionSeconds"], json!(0.0));
}

#[test]
fn begin_transport_refuses_a_release_without_a_local_file() {
    let mut bag = bag(3, 3, 1);

    let reason = bag.refuses(
        "beginTransport",
        json!({ "intentId": bag.intent.to_string(), "mixId": bag.mixes[2].to_string() }),
    );

    assert!(reason.contains("no local file"), "{reason}");
    assert_eq!(bag.player()["playing"], json!(false));
}

#[test]
fn begin_transport_refuses_a_release_outside_the_assignment() {
    let mut bag = bag(5, 3, 5);

    let reason = bag.refuses(
        "beginTransport",
        json!({ "intentId": bag.intent.to_string(), "mixId": bag.mixes[4].to_string() }),
    );

    assert!(reason.contains("not in this device's assignment"), "{reason}");
}

/// Cold Player ▶: mesh Current can sit outside this Device's hours (Assignment is Cache/budget
/// only) while the File is still local. `Playback` starts empty, so playablePath / beginTransport
/// must widen on Catalog Current — not only on the armed local transport.
#[test]
fn mesh_current_outside_assignment_is_playable_and_beginable_when_local() {
    let mut bag = bag(5, 3, 5);
    let outside = bag.mixes[4];
    bag.session.advance_clock_seconds(1);
    bag.session
        .append_local(
            EventType::CurrentReleaseSet,
            json!({ "mix_id": outside.to_string() }),
        )
        .unwrap();
    bag.session
        .append_local(EventType::ListeningModeSet, json!({ "mode": "stopped" }))
        .unwrap();

    assert_eq!(bag.player()["current_mix_id"], json!(outside.to_string()));
    assert_eq!(bag.player()["playing"], json!(false));
    assert_eq!(bag.player()["intent_id"], json!(null));

    let path = bag.invoke(
        "playablePath",
        json!({
            "intentId": bag.intent.to_string(),
            "mixId": outside.to_string(),
        }),
    );
    assert_eq!(path["ready"], json!(true), "{path}");

    let begun = bag.begin(outside);
    assert_eq!(begun["mixId"], json!(outside.to_string()));
    assert_eq!(bag.player()["playing"], json!(true));
    assert_eq!(bag.player()["current_mix_id"], json!(outside.to_string()));
}

#[test]
fn playhead_round_trips_through_the_event_log_and_a_restart() {
    let mut bag = bag(2, 2, 2);
    bag.begin(bag.mixes[0]);

    let reported = bag.invoke("reportPlayhead", json!({ "positionSeconds": 42.5 }));

    assert_eq!(reported, json!({ "positionSeconds": 42.5 }));
    assert_eq!(bag.player()["position_seconds"], json!(42.5));

    // A new session replays the Event log: the listener resumes where they left off.
    let mut bag = bag.reopen();
    assert_eq!(bag.player()["position_seconds"], json!(42.5));
    bag.begin(bag.mixes[0]);
    let path = bag.invoke(
        "playablePath",
        json!({ "intentId": bag.intent.to_string(), "mixId": bag.mixes[0].to_string() }),
    );
    assert_eq!(path["startSeconds"], json!(42.5));
}

#[test]
fn a_playhead_at_the_release_end_restarts_from_zero() {
    let mut bag = bag(2, 2, 2);
    bag.begin(bag.mixes[0]);
    bag.invoke("reportPlayhead", json!({ "positionSeconds": 100.0 }));

    bag.begin(bag.mixes[0]);

    assert_eq!(bag.player()["position_seconds"], json!(0.0));
}

#[test]
fn stale_playhead_does_not_auto_resume_and_exposes_bookmark() {
    let mut bag = bag(2, 2, 2);
    bag.begin(bag.mixes[0]);
    bag.invoke("reportPlayhead", json!({ "positionSeconds": 42.5 }));

    let mut bag = bag.reopen();
    bag.session.advance_clock_seconds(601);

    let state = bag.player();
    assert_eq!(state["position_seconds"], json!(0.0));
    assert_eq!(state["bookmark_seconds"], json!(42.5));

    let path = bag.invoke(
        "playablePath",
        json!({ "intentId": bag.intent.to_string(), "mixId": bag.mixes[0].to_string() }),
    );
    assert_eq!(path["startSeconds"], json!(0.0));

    bag.begin(bag.mixes[0]);
    assert_eq!(bag.player()["position_seconds"], json!(0.0));
    assert_eq!(bag.player()["bookmark_seconds"], json!(42.5));
}

#[test]
fn playhead_younger_than_ten_minutes_still_resumes_without_bookmark() {
    let mut bag = bag(2, 2, 2);
    bag.begin(bag.mixes[0]);
    bag.invoke("reportPlayhead", json!({ "positionSeconds": 42.5 }));

    let mut bag = bag.reopen();
    bag.session.advance_clock_seconds(60);

    assert_eq!(bag.player()["position_seconds"], json!(42.5));
    assert_eq!(bag.player()["bookmark_seconds"], json!(null));
    let path = bag.invoke(
        "playablePath",
        json!({ "intentId": bag.intent.to_string(), "mixId": bag.mixes[0].to_string() }),
    );
    assert_eq!(path["startSeconds"], json!(42.5));
}

#[test]
fn near_zero_playhead_is_not_a_bookmark_or_resume() {
    let mut bag = bag(2, 2, 2);
    bag.begin(bag.mixes[0]);
    bag.invoke("reportPlayhead", json!({ "positionSeconds": 0.4 }));

    let mut bag = bag.reopen();
    bag.session.advance_clock_seconds(601);

    let state = bag.player();
    assert_eq!(state["position_seconds"], json!(0.0));
    assert_eq!(state["bookmark_seconds"], json!(null));
    let path = bag.invoke(
        "playablePath",
        json!({ "intentId": bag.intent.to_string(), "mixId": bag.mixes[0].to_string() }),
    );
    assert_eq!(path["startSeconds"], json!(0.0));
}

#[test]
fn near_zero_report_does_not_wipe_a_resumable_playhead() {
    let mut bag = bag(1, 1, 1);
    bag.begin(bag.mixes[0]);
    bag.invoke("reportPlayhead", json!({ "positionSeconds": 42.0 }));
    // Decode start / early ticks must not clear the Catalog resume point.
    bag.invoke("reportPlayhead", json!({ "positionSeconds": 0.3 }));
    bag.invoke("pause", json!({}));

    assert_eq!(bag.player()["position_seconds"], json!(42.0));
    assert_eq!(bag.player()["bookmark_seconds"], json!(null));
}

#[test]
fn switching_mix_commits_the_leaving_playhead() {
    let mut bag = bag(2, 2, 2);
    bag.begin(bag.mixes[0]);
    // Live ticks only: no durable mid-play report yet.
    bag.invoke("tickPlayhead", json!({ "positionSeconds": 33.0 }));
    bag.begin(bag.mixes[1]);

    // Leaving mix was flushed on switch; a young resume picks it up.
    let resumed = bag.begin(bag.mixes[0]);
    assert_eq!(resumed["positionSeconds"], json!(33.0));
}

#[test]
fn age_gated_start_at_zero_keeps_the_stale_bookmark() {
    let mut bag = left_playing_at_an_old_playhead();
    let before = bag.count_events("playhead");

    let begun = bag.begin(bag.mixes[0]);

    assert_eq!(begun["positionSeconds"], json!(0.0));
    assert_eq!(bag.player()["bookmark_seconds"], json!(42.0));
    assert_eq!(
        bag.count_events("playhead"),
        before,
        "0:00 age-gated arm must not append PLAYHEAD"
    );
}

#[test]
fn report_playhead_without_a_current_release_is_refused() {
    let mut bag = bag(1, 1, 1);

    let reason = bag.refuses("reportPlayhead", json!({ "positionSeconds": 5.0 }));

    assert!(reason.contains("no current mix"), "{reason}");
}

#[test]
fn seek_clamps_to_the_release_and_reports_the_projected_playhead() {
    let mut bag = bag(1, 1, 1);
    bag.begin(bag.mixes[0]);

    assert_eq!(bag.invoke("seek", json!({ "positionSeconds": 30.0 })), json!({ "positionSeconds": 30.0 }));
    assert_eq!(bag.invoke("seek", json!({ "positionSeconds": 9999.0 })), json!({ "positionSeconds": 100.0 }));
    assert_eq!(bag.invoke("seek", json!({ "positionSeconds": -4.0 })), json!({ "positionSeconds": 0.0 }));
    // Seek is not a stop: the Shell keeps playing.
    assert_eq!(bag.player()["playing"], json!(true));
}

#[test]
fn pause_commits_the_playhead_and_keeps_the_release_for_resume() {
    let mut bag = bag(2, 2, 2);
    bag.begin(bag.mixes[0]);
    bag.invoke("reportPlayhead", json!({ "positionSeconds": 10.0 }));

    assert_eq!(bag.invoke("pause", json!({ "positionSeconds": 12.5 })), json!({ "ok": true }));

    let state = bag.player();
    assert_eq!(state["playing"], json!(false));
    assert_eq!(state["current_mix_id"], json!(bag.mixes[0].to_string()));
    assert_eq!(state["intent_id"], json!(bag.intent.to_string()));
    assert_eq!(state["position_seconds"], json!(12.5));
}

#[test]
fn pause_without_a_position_commits_the_last_reported_one() {
    let mut bag = bag(1, 1, 1);
    bag.begin(bag.mixes[0]);
    bag.invoke("reportPlayhead", json!({ "positionSeconds": 20.0 }));

    bag.invoke("pause", json!({}));

    assert_eq!(bag.player()["position_seconds"], json!(20.0));
}

#[test]
fn stop_rewinds_to_zero_and_keeps_current_without_marking_played() {
    let mut bag = bag(2, 2, 2);
    bag.begin(bag.mixes[0]);
    bag.invoke("reportPlayhead", json!({ "positionSeconds": 60.0 }));

    assert_eq!(bag.invoke("stop", json!({})), json!({ "ok": true }));

    let state = bag.player();
    assert_eq!(state["playing"], json!(false));
    assert_eq!(state["intent_id"], json!(null));
    assert_eq!(state["position_seconds"], json!(0.0));
    assert_eq!(state["played"], json!(false));
    // Stop keeps the mesh Current Release (ADR-0017), so it stays at offset 0.
    assert_eq!(bag.rows()[0], (0, bag.mixes[0].to_string()));
}

#[test]
fn pause_and_stop_with_nothing_playing_are_quiet_noops() {
    let mut bag = bag(1, 1, 1);

    assert_eq!(bag.invoke("pause", json!({})), json!({ "ok": true }));
    assert_eq!(bag.invoke("stop", json!({})), json!({ "ok": true }));
}

#[test]
fn yield_playback_pauses_when_playing_and_keeps_the_playhead() {
    let mut bag = bag(1, 1, 1);
    bag.begin(bag.mixes[0]);
    bag.invoke("reportPlayhead", json!({ "positionSeconds": 42.0 }));

    assert_eq!(
        bag.invoke("yieldPlayback", json!({})),
        json!({ "ok": true, "yielded": true, "playing": false })
    );

    let state = bag.player();
    assert_eq!(state["playing"], json!(false));
    assert_eq!(state["current_mix_id"], json!(bag.mixes[0].to_string()));
    assert_eq!(state["position_seconds"], json!(42.0));
}

#[test]
fn yield_playback_idle_is_a_noop_without_playhead_rewrite() {
    let mut bag = bag(1, 1, 1);
    let before = bag.count_events("playhead");

    assert_eq!(
        bag.invoke("yieldPlayback", json!({})),
        json!({ "ok": true, "yielded": false, "playing": false })
    );

    assert_eq!(bag.count_events("playhead"), before);
    assert_eq!(bag.player()["playing"], json!(false));
}

// --- Mark played, fillup and the Playlog past ------------------------------------------------

fn assigned_ids(bag: &mut Bag) -> Vec<String> {
    bag.rows().into_iter().filter(|(o, _)| *o >= 0).map(|(_, id)| id).collect()
}

#[test]
fn mark_played_on_the_current_release_marks_it_heard_and_continues_to_the_next() {
    let mut bag = bag(5, 3, 5);
    bag.begin(bag.mixes[0]);
    bag.invoke("reportPlayhead", json!({ "positionSeconds": 40.0 }));

    let marked = bag.invoke("markPlayed", json!({ "intentId": bag.intent.to_string() }));

    // The next local Release is playing, from the top.
    assert_eq!(marked["mixId"], json!(bag.mixes[1].to_string()));
    assert_eq!(marked["playing"], json!(true));
    let state = bag.player();
    assert_eq!(state["playing"], json!(true));
    assert_eq!(state["current_mix_id"], json!(bag.mixes[1].to_string()));
    assert_eq!(state["position_seconds"], json!(0.0));
    // Last heard + Played on the Release left behind, in the shared Event log.
    assert_eq!(bag.count_events("played"), 1);
    assert_eq!(bag.count_events("last_heard"), 1);
    assert_eq!(bag.count_events("skipped"), 0);
    // Fillup: the played Release left the Sequence; Playlog shows what remains (Current + rest).
    assert_eq!(assigned_ids(&mut bag), ids_of(&bag, &[1, 2, 3, 4]));
    // Playlog past is the Catalog-global Last heard list: the played Release at -1.
    let rows = bag.rows();
    assert_eq!(rows[0], (-1, bag.mixes[0].to_string()));
    let past = &bag.playlog()["items"][0];
    assert_eq!(past["playable"], json!(true));
    assert!(past["last_heard_at"].is_string());
    assert_eq!(past["cache_status"], json!("cached"));
}

fn ids_of(bag: &Bag, which: &[usize]) -> Vec<String> {
    which.iter().map(|i| bag.mixes[*i].to_string()).collect()
}

#[test]
fn mark_played_tops_the_queue_up_from_fresh_catalog_releases() {
    // Sequence holds m0..m2 only; m3 and m4 are fresh Catalog Releases that match the Intent.
    let mut bag = bag_with(Spec { total: 5, sequenced: 3, assigned: 3, local: 5, album: false });
    bag.begin(bag.mixes[0]);

    bag.invoke("markPlayed", json!({}));

    // m1, m2 kept in order; the 100 s gap is filled by one fresh Release, never the played one.
    let queue = assigned_ids(&mut bag);
    assert_eq!(queue.len(), 3);
    assert_eq!(queue[..2].to_vec(), ids_of(&bag, &[1, 2]));
    assert!(
        queue[2] == bag.mixes[3].to_string() || queue[2] == bag.mixes[4].to_string(),
        "drew {}, expected a fresh Release",
        queue[2]
    );
}

#[test]
fn mark_played_with_another_mix_id_only_marks_it_without_moving_playback() {
    let mut bag = bag(3, 3, 3);
    bag.begin(bag.mixes[0]);

    let marked = bag.invoke(
        "markPlayed",
        json!({ "mixId": bag.mixes[2].to_string(), "intentId": bag.intent.to_string() }),
    );

    assert_eq!(marked, json!({ "mixId": bag.mixes[2].to_string() }));
    assert_eq!(bag.player()["current_mix_id"], json!(bag.mixes[0].to_string()));
    assert_eq!(bag.player()["playing"], json!(true));
    assert_eq!(bag.count_events("played"), 1);
    assert_eq!(bag.count_events("last_heard"), 0, "only the Player verb writes Last heard");
    // Marking twice is idempotent: Python never repeats a Played Event.
    bag.invoke("markPlayed", json!({ "mixId": bag.mixes[2].to_string() }));
    assert_eq!(bag.count_events("played"), 1);
}

#[test]
fn mark_played_with_nothing_left_in_the_focus_clears_current_and_stops() {
    let mut bag = bag(1, 1, 1);
    bag.begin(bag.mixes[0]);
    bag.invoke("reportPlayhead", json!({ "positionSeconds": 55.0 }));

    let marked = bag.invoke("markPlayed", json!({}));

    // No new Current and no wrap back to the Release that was marked.
    assert_eq!(marked["mixId"], json!(null));
    assert_eq!(marked["retiredMixId"], json!(bag.mixes[0].to_string()));
    assert_eq!(marked["playing"], json!(false));
    assert_eq!(mesh(&bag).1, json!(null));
    assert_eq!(mesh(&bag).2, json!("stopped"));
    assert_eq!(bag.player()["playing"], json!(false));
    assert_eq!(bag.count_events("played"), 1);
    assert_eq!(bag.count_events("last_heard"), 1);
    assert_eq!(past_row(&mut bag, 0)["past_kind"], json!("played"));
}

#[test]
fn mark_played_retires_into_past_and_takes_the_next_current_from_the_focused_intent() {
    // Playing Warmup (m0) while Focused on Techno [m3, m2]. Budget is three slots so
    // survivors [1,2,3] cover it and same-fillup exclude keeps m0 out.
    let mut bag = bag(4, 3, 4);
    let techno = add_intent_with_sequence(&mut bag, &[3, 2]);
    assign_here(&mut bag, techno, &[3, 2]);
    bag.begin(bag.mixes[0]);
    bag.invoke("focusIntent", json!({ "intentId": techno.to_string() }));

    let marked = bag.invoke("markPlayed", json!({}));

    assert_eq!(marked["mixId"], json!(bag.mixes[3].to_string()));
    assert_eq!(marked["playing"], json!(true));
    assert_eq!(mesh(&bag), (json!(techno.to_string()), json!(bag.mixes[3].to_string()), json!("playing")));
    assert_eq!(bag.count_events("played"), 1);
    assert_eq!(bag.count_events("last_heard"), 1);
    assert_eq!(bag.count_events("skipped"), 0);
    let row = past_row(&mut bag, 0);
    assert_eq!(row["past_kind"], json!("played"));
    assert_eq!(row["source_intent_id"], json!(bag.intent.to_string()));
    assert!(row["last_heard_at"].is_string());
    // Open-filter Techno: past row matches the browsed Intent (no ⇄).
    assert_eq!(row["matches_intent_filter"], json!(true));
    assert_eq!(row["switch_intent_id"], json!(null));
    assert_eq!(own_sequence(&mut bag), ids_of(&bag, &[1, 2, 3]));
}

#[test]
fn past_row_offers_switch_intent_when_browsed_filter_does_not_match() {
    // Tag-filtered Techno does not take untagged m0; Playlog past points ⇄ at Warmup.
    let mut bag = bag(4, 4, 4);
    let techno = {
        let intent = uuid();
        bag.session
            .append_local(
                EventType::IntentUpserted,
                json!({
                    "id": intent.to_string(),
                    "name": "Techno",
                    "seed": 9,
                    "tags": ["techno"],
                    "device_hours": [],
                }),
            )
            .unwrap();
        bag.session
            .append_local(
                EventType::SequenceBuilt,
                json!({
                    "intent_id": intent.to_string(),
                    "entries": [
                        { "mix_id": bag.mixes[3].to_string(), "position": 0, "bucket": "unrated" },
                        { "mix_id": bag.mixes[2].to_string(), "position": 1, "bucket": "unrated" },
                    ],
                }),
            )
            .unwrap();
        intent
    };
    bag.begin(bag.mixes[0]);
    bag.invoke("skip", json!({}));
    bag.invoke("focusIntent", json!({ "intentId": techno.to_string() }));

    let row = past_row(&mut bag, 0);
    assert_eq!(row["source_intent_id"], json!(bag.intent.to_string()));
    assert_eq!(row["matches_intent_filter"], json!(false));
    assert_eq!(row["switch_intent_id"], json!(bag.intent.to_string()));

    // Browsing Warmup again: filter matches, no switch target.
    bag.invoke("focusIntent", json!({ "intentId": bag.intent.to_string() }));
    let matched = past_row(&mut bag, 0);
    assert_eq!(matched["matches_intent_filter"], json!(true));
    assert_eq!(matched["switch_intent_id"], json!(null));
}

#[test]
fn mark_played_with_nothing_local_in_the_focus_leaves_its_head_current_and_stopped() {
    let mut bag = bag(3, 3, 1);

    bag.begin(bag.mixes[0]);
    let marked = bag.invoke("markPlayed", json!({}));

    assert_eq!(marked["mixId"], json!(bag.mixes[1].to_string()));
    assert_eq!(marked["playing"], json!(false));
    assert_eq!(mesh(&bag), (json!(null), json!(bag.mixes[1].to_string()), json!("stopped")));
}

#[test]
fn mark_played_with_nothing_current_is_refused() {
    let mut bag = bag(1, 1, 1);

    let reason = bag.refuses("markPlayed", json!({}));

    assert!(reason.contains("no mix to mark played"), "{reason}");
}

#[test]
fn sticky_played_keeps_its_file_until_past_cleared() {
    // Mark played on a non-Current Release: sticky past keeps the File so Previous-restore can
    // arm (retire-delete no longer drops Played/Skipped while sticky).
    let mut bag = bag(4, 3, 4);
    bag.begin(bag.mixes[1]);
    let blob = |bag: &Bag, i: usize| bag.dir.path().join("blobs").join(bag.mixes[i].to_string());
    assert!(blob(&bag, 0).exists());

    bag.invoke("markPlayed", json!({ "mixId": bag.mixes[0].to_string() }));

    assert!(
        blob(&bag, 0).exists(),
        "sticky Played keeps File bytes until past_cleared"
    );
    assert!(blob(&bag, 1).exists(), "the current Release keeps its File");
}

// --- Skip / advance (mesh listening 04) -----------------------------------------------------------

/// `(focused_intent_id, current_release_id, listening_mode)` as the Catalog projects them.
fn mesh(bag: &Bag) -> (serde_json::Value, serde_json::Value, serde_json::Value) {
    let conn = rusqlite::Connection::open(bag.session.data_dir.join("tunebag.sqlite")).unwrap();
    let blob: Vec<u8> =
        conn.query_row("SELECT blob FROM catalog_snapshot WHERE id = 1", [], |r| r.get(0)).unwrap();
    let s: serde_json::Value = serde_json::from_slice(&blob).unwrap();
    (s["focused_intent_id"].clone(), s["current_release_id"].clone(), s["listening_mode"].clone())
}

fn sequence_of(bag: &mut Bag, intent: uuid::Uuid) -> Vec<String> {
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

fn past_row(bag: &mut Bag, mix_index: usize) -> serde_json::Value {
    let mix = bag.mixes[mix_index];
    let log = bag.playlog();
    log["items"]
        .as_array()
        .unwrap()
        .iter()
        .find(|r| r["id"] == json!(mix.to_string()) && r["offset"].as_i64().unwrap() < 0)
        .cloned()
        .unwrap_or_else(|| panic!("no past row for {mix}: {log}"))
}

#[test]
fn skip_is_an_immediate_sticky_skipped_and_advances_from_the_focused_intent() {
    // Playing Warmup (m0) while Focused on Techno [m3, m2]: Skip retires m0, plays Techno's head.
    // Three-slot budget: survivors cover it so exclude keeps m0 out.
    let mut bag = bag(4, 3, 4);
    let techno = add_intent_with_sequence(&mut bag, &[3, 2]);
    assign_here(&mut bag, techno, &[3, 2]);
    bag.begin(bag.mixes[0]);
    bag.invoke("focusIntent", json!({ "intentId": techno.to_string() }));
    bag.invoke("reportPlayhead", json!({ "positionSeconds": 20.0 }));

    let skipped = bag.invoke("skip", json!({}));

    assert_eq!(skipped["mixId"], json!(bag.mixes[3].to_string()));
    assert_eq!(skipped["playing"], json!(true));
    // Sticky Skipped right now: no pending delay, no Played, no Last heard.
    assert_eq!(bag.count_events("skipped"), 1);
    assert_eq!(bag.count_events("played"), 0);
    assert_eq!(bag.count_events("last_heard"), 0);
    assert_eq!(mesh(&bag), (json!(techno.to_string()), json!(bag.mixes[3].to_string()), json!("playing")));
    assert_eq!(bag.player()["current_mix_id"], json!(bag.mixes[3].to_string()));
    assert_eq!(bag.player()["playing"], json!(true));
    // Fillup drops m0 and same-fillup-excludes it; survivors already cover the budget.
    assert_eq!(own_sequence(&mut bag), ids_of(&bag, &[1, 2, 3]));
    assert_eq!(sequence_of(&mut bag, techno), ids_of(&bag, &[3, 2]));
    // Past row: Skipped, remembers the Intent it was playing from (Warmup), not the Focus.
    let row = past_row(&mut bag, 0);
    assert_eq!(row["past_kind"], json!("skipped"));
    assert_eq!(row["source_intent_id"], json!(bag.intent.to_string()));
    assert_eq!(row["offset"], json!(-1));
}

#[test]
fn skip_runs_fillup_on_every_intent_that_listed_the_release() {
    let mut bag = bag(4, 3, 4);
    let techno = add_intent_with_sequence(&mut bag, &[0, 3]);
    bag.begin(bag.mixes[0]);
    bag.invoke("focusIntent", json!({ "intentId": techno.to_string() }));

    bag.invoke("skip", json!({}));

    assert_eq!(sequence_of(&mut bag, techno), ids_of(&bag, &[3]));
    assert_eq!(own_sequence(&mut bag), ids_of(&bag, &[1, 2, 3]));
    assert_eq!(bag.player()["current_mix_id"], json!(bag.mixes[3].to_string()));
}

#[test]
fn skip_advances_sequence_head_without_reappending_the_retired_release() {
    // Dogfood: Skip must retire Current into past and promote Sequence[1], not put the
    // Skipped Release straight back when survivors already cover the budget.
    let mut bag = bag(4, 3, 4);
    bag.begin(bag.mixes[0]);
    assert_eq!(own_sequence(&mut bag), ids_of(&bag, &[0, 1, 2, 3]));

    let skipped = bag.invoke("skip", json!({}));

    assert_eq!(skipped["mixId"], json!(bag.mixes[1].to_string()));
    assert_eq!(bag.player()["current_mix_id"], json!(bag.mixes[1].to_string()));
    assert_eq!(own_sequence(&mut bag), ids_of(&bag, &[1, 2, 3]));
    assert!(!own_sequence(&mut bag).contains(&bag.mixes[0].to_string()));
    let row = past_row(&mut bag, 0);
    assert_eq!(row["id"], json!(bag.mixes[0].to_string()));
    assert_eq!(row["past_kind"], json!("skipped"));
    assert_eq!(row["offset"], json!(-1));
}

#[test]
fn skip_keeps_a_second_intents_assignment_when_only_the_retired_release_fills_its_budget() {
    // Warmup survivors cover its three-slot budget; Local Albums is tag-filtered to m0 only
    // so under-budget fillup re-admits m0 and the File is not pruned.
    let mut bag = bag(4, 3, 4);
    bag.invoke("mixTag", json!({ "mixId": bag.mixes[0].to_string(), "tag": "local-album" }));
    let local_albums = {
        let intent = uuid();
        let me = bag.session.device_id.clone();
        bag.session
            .append_local(
                EventType::IntentUpserted,
                json!({
                    "id": intent.to_string(),
                    "name": "Local Albums",
                    "seed": 11,
                    "tags": ["local-album"],
                    "device_hours": [{ "device_id": me, "budget_seconds": 100 }],
                }),
            )
            .unwrap();
        bag.session
            .append_local(
                EventType::SequenceBuilt,
                json!({
                    "intent_id": intent.to_string(),
                    "entries": [
                        { "mix_id": bag.mixes[0].to_string(), "position": 0, "bucket": "unrated" },
                    ],
                }),
            )
            .unwrap();
        bag.session
            .append_local(
                EventType::AssignmentSet,
                json!({
                    "intent_id": intent.to_string(),
                    "device_id": me,
                    "mix_ids": [bag.mixes[0].to_string()],
                    "budget_seconds": 100,
                }),
            )
            .unwrap();
        intent
    };
    let blob = bag.dir.path().join("blobs").join(bag.mixes[0].to_string());
    bag.begin(bag.mixes[0]);

    bag.invoke("skip", json!({}));

    assert_eq!(own_sequence(&mut bag), ids_of(&bag, &[1, 2, 3]));
    assert!(!own_sequence(&mut bag).contains(&bag.mixes[0].to_string()));
    assert_eq!(sequence_of(&mut bag, local_albums), ids_of(&bag, &[0]));
    assert!(blob.exists(), "second Intent Assignment keeps the File");
}

#[test]
fn skip_without_a_focus_event_continues_in_the_intent_it_was_playing() {
    let mut bag = bag(3, 3, 3);
    bag.begin(bag.mixes[0]);

    let skipped = bag.invoke("skip", json!({}));

    assert_eq!(skipped["mixId"], json!(bag.mixes[1].to_string()));
    assert_eq!(bag.count_events("focused_intent_set"), 0);
    assert_eq!(bag.player()["playing"], json!(true));
}

#[test]
fn skip_pulls_the_first_local_file_of_the_focused_sequence_to_the_front() {
    // Techno [m1, m3, m2]: only m3 is local besides the playing m0.
    let mut bag = bag(4, 4, 0);
    write_blob(bag.dir.path(), bag.mixes[0]);
    write_blob(bag.dir.path(), bag.mixes[3]);
    let techno = add_intent_with_sequence(&mut bag, &[1, 3, 2]);
    bag.begin(bag.mixes[0]);
    bag.invoke("focusIntent", json!({ "intentId": techno.to_string() }));

    let skipped = bag.invoke("skip", json!({}));

    assert_eq!(skipped["mixId"], json!(bag.mixes[3].to_string()));
    assert_eq!(skipped["playing"], json!(true));
    assert_eq!(sequence_of(&mut bag, techno), ids_of(&bag, &[3, 1, 2]));
    assert_eq!(mesh(&bag).2, json!("playing"));
}

#[test]
fn skip_with_nothing_local_in_the_focus_leaves_its_head_current_and_stopped() {
    let mut bag = bag(4, 4, 0);
    write_blob(bag.dir.path(), bag.mixes[0]);
    let techno = add_intent_with_sequence(&mut bag, &[2, 3]);
    bag.begin(bag.mixes[0]);
    bag.invoke("focusIntent", json!({ "intentId": techno.to_string() }));

    let skipped = bag.invoke("skip", json!({}));

    assert_eq!(skipped["mixId"], json!(bag.mixes[2].to_string()));
    assert_eq!(skipped["playing"], json!(false));
    assert!(skipped["message"].as_str().unwrap().contains("not local"), "{skipped}");
    assert_eq!(mesh(&bag), (json!(techno.to_string()), json!(bag.mixes[2].to_string()), json!("stopped")));
    assert_eq!(bag.player()["playing"], json!(false));
    assert_eq!(sequence_of(&mut bag, techno), ids_of(&bag, &[2, 3]), "no pull without a local File");
}

#[test]
fn skip_at_the_end_of_the_focused_sequence_clears_current_and_never_wraps() {
    // Techno has no device hours, so fillup never tops it up: [m1, m2] is the whole plan.
    let mut bag = bag(3, 3, 3);
    let techno = add_intent_with_sequence(&mut bag, &[1, 2]);
    bag.begin(bag.mixes[0]);
    bag.invoke("focusIntent", json!({ "intentId": techno.to_string() }));

    assert_eq!(bag.invoke("skip", json!({}))["mixId"], json!(bag.mixes[1].to_string()));
    assert_eq!(bag.invoke("skip", json!({}))["mixId"], json!(bag.mixes[2].to_string()));
    let last = bag.invoke("skip", json!({}));

    // The end of the plan is a real stop: no wrap back to m1 / m0.
    assert_eq!(last["mixId"], json!(null));
    assert_eq!(last["playing"], json!(false));
    assert!(last["message"].as_str().unwrap().contains("Nothing left"), "{last}");
    assert_eq!(mesh(&bag).1, json!(null));
    assert_eq!(mesh(&bag).2, json!("stopped"));
    assert_eq!(bag.player()["playing"], json!(false));
    assert!(bag.rows().iter().all(|(o, _)| *o != 0), "no offset 0 without a Current");
    assert_eq!(bag.count_events("skipped"), 3);
    // A further Skip has nothing to retire.
    assert!(bag.refuses("skip", json!({})).contains("no current release"));
}

#[test]
fn skip_readmits_the_retired_release_when_catalog_cannot_meet_budget() {
    // One Release: settle clears Current (nothing else to play), but under-budget fillup
    // re-admits the Skipped Release so Assignment / Cache stay covered.
    let mut bag = bag(1, 1, 1);
    let blob = bag.dir.path().join("blobs").join(bag.mixes[0].to_string());
    bag.begin(bag.mixes[0]);

    let skipped = bag.invoke("skip", json!({}));

    assert_eq!(skipped["mixId"], json!(null));
    assert_eq!(mesh(&bag).1, json!(null));
    assert_eq!(own_sequence(&mut bag), ids_of(&bag, &[0]));
    assert!(blob.exists(), "under-budget re-admit keeps the File assigned");
}

#[test]
fn skip_with_an_empty_focused_sequence_stops_with_no_current() {
    let mut bag = bag(2, 2, 2);
    let empty = add_intent_with_sequence(&mut bag, &[]);
    bag.begin(bag.mixes[0]);
    bag.invoke("focusIntent", json!({ "intentId": empty.to_string() }));

    let skipped = bag.invoke("skip", json!({}));

    assert_eq!(skipped["mixId"], json!(null));
    assert_eq!(mesh(&bag), (json!(empty.to_string()), json!(null), json!("stopped")));
    assert_eq!(past_row(&mut bag, 0)["past_kind"], json!("skipped"));
}

#[test]
fn skip_with_no_current_release_is_refused_and_writes_nothing() {
    let mut bag = bag(2, 2, 2);
    let before = bag.event_types().len();

    let reason = bag.refuses("skip", json!({ "intentId": bag.intent.to_string() }));

    assert!(reason.contains("no current release"), "{reason}");
    assert_eq!(bag.event_types().len(), before);
}

#[test]
fn commit_pending_skips_is_no_longer_a_verb() {
    let mut bag = bag(1, 1, 1);

    let reason = bag.refuses("commitPendingSkips", json!({}));

    assert!(reason.to_lowercase().contains("unknown"), "{reason}");
}

#[test]
fn a_skipped_release_stays_playable_from_its_past_row_while_the_cushion_holds() {
    let mut bag = bag(3, 3, 3);
    bag.begin(bag.mixes[0]);
    bag.invoke("reportPlayhead", json!({ "positionSeconds": 20.0 }));
    bag.invoke("skip", json!({}));

    let row = past_row(&mut bag, 0);

    assert_eq!(row["playable"], json!(true));
    assert_eq!(row["last_heard_at"], json!(null), "skipping is not hearing it");
    assert_eq!(row["cache_status"], json!("cached"));
}

#[test]
fn player_state_exposes_the_retained_previous_while_the_cushion_holds() {
    let mut bag = bag(3, 3, 3);
    bag.begin(bag.mixes[0]);
    bag.invoke("skip", json!({}));

    assert_eq!(
        bag.player()["retained_previous"],
        json!({ "mix_id": bag.mixes[0].to_string(), "playable": true })
    );
}

#[test]
fn player_state_marks_a_rejected_retained_previous_unplayable() {
    let mut bag = bag(3, 3, 3);
    bag.begin(bag.mixes[0]);
    bag.invoke("rejectAndContinue", json!({ "intentId": bag.intent.to_string() }));

    // Soft Reject keeps the bytes, but a Rejected Release is never a Previous target.
    assert_eq!(
        bag.player()["retained_previous"],
        json!({ "mix_id": bag.mixes[0].to_string(), "playable": false })
    );
}

#[test]
fn player_state_has_no_retained_previous_once_it_is_the_mesh_current_again() {
    let mut bag = bag(3, 3, 3);
    bag.begin(bag.mixes[0]);
    bag.invoke("skip", json!({}));
    // A synced Peer made the Release this Device just left Current again: it is offset 0,
    // not a Previous target.
    bag.session.advance_clock_seconds(1);
    bag.session
        .append_local(EventType::CurrentReleaseSet, json!({ "mix_id": bag.mixes[0].to_string() }))
        .unwrap();

    assert_eq!(bag.player()["retained_previous"], json!(null));
}

#[test]
fn player_state_has_no_retained_previous_before_any_advance_or_after_it_lapses() {
    let mut bag = bag(3, 3, 3);
    bag.begin(bag.mixes[0]);
    assert_eq!(bag.player()["retained_previous"], json!(null));
    bag.invoke("skip", json!({}));

    bag.session.advance_clock_seconds(290);
    assert_eq!(bag.player()["retained_previous"]["mix_id"], json!(bag.mixes[0].to_string()));
    bag.session.advance_clock_seconds(10);

    assert_eq!(bag.player()["retained_previous"], json!(null), "the cushion holds 5 minutes");
}

#[test]
fn player_state_has_no_retained_previous_after_previous_restore() {
    let mut bag = bag(3, 3, 3);
    bag.begin(bag.mixes[0]);
    bag.invoke("skip", json!({}));

    bag.invoke("previousRestore", json!({ "mixId": bag.mixes[0].to_string() }));

    assert_eq!(bag.player()["retained_previous"], json!(null));
}

#[test]
fn player_state_retained_previous_does_not_depend_on_the_browsed_intent() {
    let mut bag = bag(3, 3, 3);
    let techno = add_intent_with_sequence(&mut bag, &[2, 1]);
    bag.begin(bag.mixes[0]);
    bag.invoke("skip", json!({}));
    bag.invoke("focusIntent", json!({ "intentId": techno.to_string() }));

    let state = bag.invoke("playerState", json!({ "intentId": techno.to_string() }));

    assert_eq!(
        state["retained_previous"],
        json!({ "mix_id": bag.mixes[0].to_string(), "playable": true })
    );
}

#[test]
fn skip_peers_agree_after_sync() {
    let mut a = bag(4, 4, 4);
    let techno = add_intent_with_sequence(&mut a, &[3, 2]);
    a.begin(a.mixes[0]);
    a.invoke("focusIntent", json!({ "intentId": techno.to_string() }));
    a.invoke("skip", json!({}));
    let events = a.session.events_after_cursors(&Default::default()).unwrap();
    let a_pem: String = rusqlite::Connection::open(a.dir.path().join("tunebag.sqlite"))
        .unwrap()
        .query_row("SELECT value FROM meta WHERE key = 'public_key_pem'", [], |r| r.get(0))
        .unwrap();
    let dir_b = tempfile::tempdir().unwrap();
    let mut b = start(dir_b.path());
    b.append_local(
        EventType::DevicePaired,
        json!({ "id": a.session.device_id, "name": "a", "public_key_pem": a_pem, "priority": 50 }),
    )
    .unwrap();
    b.ingest_events(events).unwrap();

    let log = b.invoke("playlog", &json!({ "intentId": a.intent.to_string() })).unwrap();

    let conn = rusqlite::Connection::open(dir_b.path().join("tunebag.sqlite")).unwrap();
    let blob: Vec<u8> =
        conn.query_row("SELECT blob FROM catalog_snapshot WHERE id = 1", [], |r| r.get(0)).unwrap();
    let s: serde_json::Value = serde_json::from_slice(&blob).unwrap();
    assert_eq!(s["focused_intent_id"], json!(techno.to_string()));
    assert_eq!(s["current_release_id"], json!(a.mixes[3].to_string()));
    assert_eq!(s["listening_mode"], json!("playing"));
    let past: Vec<&serde_json::Value> =
        log["items"].as_array().unwrap().iter().filter(|r| r["offset"].as_i64().unwrap() < 0).collect();
    assert_eq!(past.len(), 1);
    assert_eq!(past[0]["id"], json!(a.mixes[0].to_string()));
    assert_eq!(past[0]["past_kind"], json!("skipped"));
    assert_eq!(past[0]["source_intent_id"], json!(a.intent.to_string()));
}

// --- Playlog previous cushion ------------------------------------------------------------------

#[test]
fn the_release_just_left_stays_at_minus_one_and_playable_while_the_cushion_holds() {
    let mut bag = bag(3, 3, 3);
    bag.begin(bag.mixes[0]);
    bag.begin(bag.mixes[1]);

    let rows = bag.rows();
    assert_eq!(
        rows,
        vec![
            (-1, bag.mixes[0].to_string()),
            (0, bag.mixes[1].to_string()),
            (1, bag.mixes[2].to_string()),
        ]
    );
    let previous = &bag.playlog()["items"][0];
    assert_eq!(previous["retained_previous"], json!(true));
    assert_eq!(previous["playable"], json!(true));
    assert_eq!(previous["last_heard_at"], json!(null), "left, not heard to the end");
}

#[test]
fn a_released_left_after_mark_played_is_still_playable_from_the_playlog() {
    let mut bag = bag(3, 3, 3);
    bag.begin(bag.mixes[0]);
    bag.invoke("markPlayed", json!({}));

    // m0 left the Assignment (Played) but its File is local and it is Last heard: revise it.
    let path = bag.invoke(
        "playablePath",
        json!({ "intentId": bag.intent.to_string(), "mixId": bag.mixes[0].to_string() }),
    );
    assert_eq!(path["ready"], json!(true));
    let begun = bag.begin(bag.mixes[0]);
    assert_eq!(begun["mixId"], json!(bag.mixes[0].to_string()));
}

// --- Natural end ----------------------------------------------------------------------------------

#[test]
fn natural_release_end_continues_to_the_next_local_release_and_marks_the_finished_played() {
    // A 4th Release keeps the queue full after m0 leaves it.
    let mut bag = bag(4, 3, 4);
    bag.begin(bag.mixes[0]);

    let end = bag.invoke("reportReleaseEnd", json!({}));

    assert_eq!(
        end,
        json!({
            "outcome": "release_continue",
            "mixId": bag.mixes[1].to_string(),
            "positionSeconds": 0.0,
        })
    );
    assert_eq!(bag.player()["playing"], json!(true));
    assert_eq!(bag.player()["current_mix_id"], json!(bag.mixes[1].to_string()));
    assert_eq!(bag.count_events("last_heard"), 1);
    assert_eq!(bag.count_events("played"), 1);
    let log = bag.playlog();
    assert_eq!(log["items"][0]["id"], json!(bag.mixes[0].to_string()));
    assert_eq!(log["items"][0]["offset"], json!(-1));
}

#[test]
fn natural_end_with_no_local_file_next_leaves_the_focus_head_current_and_stopped() {
    let mut bag = bag(2, 2, 1);
    bag.begin(bag.mixes[0]);

    let end = bag.invoke("reportReleaseEnd", json!({}));

    assert_eq!(
        end,
        json!({
            "outcome": "idle",
            "mixId": bag.mixes[1].to_string(),
            "positionSeconds": 0.0,
        })
    );
    assert_eq!(bag.player()["playing"], json!(false));
    assert_eq!(bag.count_events("played"), 1);
    assert_eq!(bag.count_events("last_heard"), 1);
    assert_eq!(mesh(&bag).2, json!("stopped"));
}

#[test]
fn natural_end_of_the_last_release_clears_current_and_never_wraps() {
    let mut bag = bag(1, 1, 1);
    bag.begin(bag.mixes[0]);

    let end = bag.invoke("reportReleaseEnd", json!({}));

    assert_eq!(end, json!({ "outcome": "idle", "mixId": null, "positionSeconds": 0.0 }));
    assert_eq!(mesh(&bag).1, json!(null));
    assert_eq!(mesh(&bag).2, json!("stopped"));
    assert_eq!(past_row(&mut bag, 0)["past_kind"], json!("played"));
}

#[test]
fn natural_end_continues_in_the_focused_intent_even_when_the_current_was_from_another() {
    let mut bag = bag(4, 4, 4);
    let techno = add_intent_with_sequence(&mut bag, &[3, 2]);
    bag.begin(bag.mixes[0]);
    bag.invoke("focusIntent", json!({ "intentId": techno.to_string() }));

    let end = bag.invoke("reportReleaseEnd", json!({}));

    assert_eq!(end["outcome"], json!("release_continue"));
    assert_eq!(end["mixId"], json!(bag.mixes[3].to_string()));
    assert_eq!(mesh(&bag), (json!(techno.to_string()), json!(bag.mixes[3].to_string()), json!("playing")));
    let row = past_row(&mut bag, 0);
    assert_eq!(row["past_kind"], json!("played"));
    assert_eq!(row["source_intent_id"], json!(bag.intent.to_string()));
}

#[test]
fn release_end_with_nothing_current_is_idle() {
    let mut bag = bag(1, 1, 1);

    let end = bag.invoke("reportReleaseEnd", json!({}));

    assert_eq!(end, json!({ "outcome": "idle", "mixId": null, "positionSeconds": 0.0 }));
}

#[test]
fn release_end_of_a_decode_that_is_no_longer_the_mesh_current_retires_nothing() {
    // This Device decodes m0, but another Device since made m1 the mesh Current (yield race):
    // the natural end of m0 must not Play / advance m1 or m0.
    let mut bag = bag(3, 3, 3);
    bag.begin(bag.mixes[0]);
    bag.session.advance_clock_seconds(1);
    bag.session
        .append_local(EventType::CurrentReleaseSet, json!({ "mix_id": bag.mixes[1].to_string() }))
        .unwrap();

    let end = bag.invoke("reportReleaseEnd", json!({}));

    assert_eq!(end["outcome"], json!("idle"));
    assert_eq!(bag.count_events("played"), 0);
    assert_eq!(bag.count_events("last_heard"), 0);
    assert_eq!(mesh(&bag).1, json!(bag.mixes[1].to_string()));
}

#[test]
fn playlog_reports_listening_mode_and_whether_current_is_the_focused_head() {
    let mut bag = bag(3, 3, 3);
    bag.invoke("playIntent", json!({ "intentId": bag.intent.to_string() }));
    bag.invoke("pause", json!({ "positionSeconds": 5.0 }));

    let log = bag.playlog();
    assert_eq!(log["listening_mode"], json!("paused"));
    assert_eq!(log["current_is_focused_head"], json!(true));

    // A Current that is not the Focused Sequence head.
    bag.begin(bag.mixes[2]);
    assert_eq!(bag.playlog()["current_is_focused_head"], json!(false));
}

#[test]
fn natural_end_still_counts_after_a_pause_race() {
    // The Shell pauses, then its decode end fires: natural end must still be honored.
    let mut bag = bag(2, 2, 2);
    bag.begin(bag.mixes[0]);
    bag.invoke("pause", json!({ "positionSeconds": 99.0 }));

    let end = bag.invoke("reportReleaseEnd", json!({}));

    assert_eq!(end["outcome"], json!("release_continue"));
}

#[test]
fn album_natural_end_advances_track_by_track_before_the_release_finishes() {
    let mut bag = bag_with(Spec { total: 2, sequenced: 2, assigned: 2, local: 2, album: true });
    let album = bag.mixes[0];
    bag.begin(album);
    assert_eq!(bag.player()["kind"], json!("album"));
    assert_eq!(bag.player()["album_index"], json!(0));
    assert_eq!(bag.player()["tracks"].as_array().unwrap().len(), 2);

    let first = bag.invoke("reportReleaseEnd", json!({}));

    assert_eq!(
        first,
        json!({ "outcome": "track_advance", "mixId": album.to_string(), "positionSeconds": 60.0 })
    );
    assert_eq!(bag.player()["album_index"], json!(1));
    assert_eq!(bag.player()["position_seconds"], json!(60.0));
    // Shell decodes the second track file from its own start.
    let path = bag.invoke(
        "playablePath",
        json!({ "intentId": bag.intent.to_string(), "mixId": album.to_string(), "timelineSeconds": 60.0 }),
    );
    assert!(path["path"].as_str().unwrap().ends_with("02-Two-t2.bin"), "{path}");
    assert_eq!(path["startSeconds"], json!(0.0));
    assert_eq!(path["timelineBaseSeconds"], json!(60.0));
    assert_eq!(bag.count_events("played"), 0, "mid-album is not completion");

    let second = bag.invoke("reportReleaseEnd", json!({}));

    assert_eq!(second["outcome"], json!("release_continue"));
    assert_eq!(second["mixId"], json!(bag.mixes[1].to_string()));
    assert_eq!(bag.count_events("played"), 1);
}

#[test]
fn seeking_an_album_selects_its_track() {
    let mut bag = bag_with(Spec { total: 1, sequenced: 1, assigned: 1, local: 1, album: true });
    bag.begin(bag.mixes[0]);

    bag.invoke("seek", json!({ "positionSeconds": 100.0 }));

    assert_eq!(bag.player()["album_index"], json!(1));
}

// --- Rejection of bad arguments ------------------------------------------------------------------

#[test]
fn verbs_that_need_arguments_refuse_without_them() {
    let mut bag = bag(1, 1, 1);

    assert!(bag.refuses("beginTransport", json!({})).contains("intentId"));
    assert!(bag.refuses("reportPlayhead", json!({})).contains("positionSeconds"));
    assert!(bag.refuses("seek", json!({})).contains("positionSeconds"));
    assert!(bag.refuses("playlog", json!({})).contains("intentId"));
}

// --- Focus intent (mesh listening 02) ------------------------------------------------------------

/// A second Intent with its own Sequence (mixes `picks`) and no device hours anywhere.
fn add_intent_with_sequence(bag: &mut Bag, picks: &[usize]) -> uuid::Uuid {
    let intent = uuid();
    bag.session
        .append_local(
            EventType::IntentUpserted,
            json!({ "id": intent.to_string(), "name": "Techno", "seed": 9, "device_hours": [] }),
        )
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

/// Assign `picks` to this Device under `intent`, so a background fill pass cannot prune their
/// Files before the test plays them.
fn assign_here(bag: &mut Bag, intent: uuid::Uuid, picks: &[usize]) {
    let assignment = json!({
        "intent_id": intent.to_string(),
        "device_id": bag.session.device_id,
        "mix_ids": ids_of(bag, picks),
        "budget_seconds": 0,
    });
    bag.session.append_local(EventType::AssignmentSet, assignment).unwrap();
}

fn upcoming(bag: &mut Bag) -> Vec<String> {
    bag.rows().into_iter().filter(|(o, _)| *o > 0).map(|(_, id)| id).collect()
}

#[test]
fn focus_intent_appends_only_the_focus_event_and_leaves_current_and_transport_alone() {
    let mut bag = bag(4, 4, 4);
    let techno = add_intent_with_sequence(&mut bag, &[3, 2]);
    bag.begin(bag.mixes[1]);
    let before = bag.event_types();

    let reply = bag.invoke("focusIntent", json!({ "intentId": techno.to_string() }));

    assert_eq!(reply, json!({ "intentId": techno.to_string() }));
    assert_eq!(bag.event_types()[before.len()..].to_vec(), vec!["focused_intent_set"]);
    let log = bag.playlog();
    assert_eq!(log["intent_id"], json!(techno.to_string()));
    assert_eq!(log["current_mix_id"], json!(bag.mixes[1].to_string()));
    let player = bag.player();
    assert_eq!(player["playing"], json!(true));
    assert_eq!(player["current_mix_id"], json!(bag.mixes[1].to_string()));
    assert_eq!(player["intent_id"], json!(bag.intent.to_string()), "transport Intent is untouched");
    // Offset 0 stays the other Intent's Current; upcoming is Techno's whole Sequence.
    assert_eq!(bag.rows()[0], (0, bag.mixes[1].to_string()));
    assert_eq!(upcoming(&mut bag), vec![bag.mixes[3].to_string(), bag.mixes[2].to_string()]);
}

#[test]
fn focused_upcoming_is_the_full_sequence_even_with_zero_hours_and_omits_current() {
    let mut bag = bag(4, 4, 4);
    let techno = add_intent_with_sequence(&mut bag, &[0, 1, 2, 3]);
    bag.invoke("focusIntent", json!({ "intentId": techno.to_string() }));
    bag.begin(bag.mixes[2]);

    // The playlog argument is ignored once an Intent is Focused.
    let rows = bag.rows();

    assert_eq!(rows[0], (0, bag.mixes[2].to_string()));
    assert_eq!(
        upcoming(&mut bag),
        vec![bag.mixes[0].to_string(), bag.mixes[1].to_string(), bag.mixes[3].to_string()]
    );
    assert_eq!(rows.len(), 4, "Current appears once");
}

#[test]
fn re_focusing_the_same_intent_adds_no_event_and_unknown_intents_refuse() {
    let mut bag = bag(2, 2, 2);
    let args = json!({ "intentId": bag.intent.to_string() });
    bag.invoke("focusIntent", args.clone());
    let n = bag.count_events("focused_intent_set");

    bag.invoke("focusIntent", args);

    assert_eq!(bag.count_events("focused_intent_set"), n);
    let msg = bag.refuses("focusIntent", json!({ "intentId": uuid().to_string() }));
    assert!(msg.contains("unknown intent"), "{msg}");
    assert!(bag.refuses("focusIntent", json!({})).contains("intentId"));
    assert_eq!(bag.count_events("focused_intent_set"), n);
}

#[test]
fn a_synced_device_with_no_hours_shows_the_focused_sequence() {
    let mut a = bag(4, 4, 4);
    let techno = add_intent_with_sequence(&mut a, &[2, 0, 3]);
    a.invoke("focusIntent", json!({ "intentId": techno.to_string() }));
    let events = a.session.events_after_cursors(&Default::default()).unwrap();
    let a_pem: String = rusqlite::Connection::open(a.dir.path().join("tunebag.sqlite"))
        .unwrap()
        .query_row("SELECT value FROM meta WHERE key = 'public_key_pem'", [], |r| r.get(0))
        .unwrap();

    let dir_b = tempfile::tempdir().unwrap();
    let mut b = start(dir_b.path());
    b.append_local(
        EventType::DevicePaired,
        json!({ "id": a.session.device_id, "name": "a", "public_key_pem": a_pem, "priority": 50 }),
    )
    .unwrap();
    let report = b.ingest_events(events).unwrap();
    assert!(report.applied > 0, "{report:?}");
    let log = b.invoke("playlog", &json!({ "intentId": a.intent.to_string() })).unwrap();

    let ids: Vec<&str> = log["items"].as_array().unwrap().iter().map(|r| r["id"].as_str().unwrap()).collect();
    assert_eq!(log["intent_id"], json!(techno.to_string()));
    assert_eq!(
        ids,
        vec![a.mixes[2].to_string(), a.mixes[0].to_string(), a.mixes[3].to_string()]
    );
    assert_eq!(log["current_mix_id"], json!(null), "Focus did not set a Current");
}

#[test]
fn sticky_played_reentered_in_sequence_shows_in_upcoming_and_past() {
    // Two Releases, 200 s budget: Mark played drops m0, settle to m1, under-budget fillup
    // re-admits sticky Played m0 at the tail. After the ◀ cushion lapses, upcoming shows
    // Sequence membership even though Catalog-global past still lists m0.
    let mut bag = bag(2, 2, 2);
    bag.begin(bag.mixes[0]);
    bag.invoke("markPlayed", json!({}));

    assert_eq!(bag.count_events("played"), 1);
    assert_eq!(own_sequence(&mut bag), ids_of(&bag, &[1, 0]));
    assert_eq!(mesh(&bag).1, json!(bag.mixes[1].to_string()));
    // While the cushion holds m0 at −1, upcoming omits it (layout ownership of −1, not sticky).
    assert!(
        !upcoming(&mut bag).contains(&bag.mixes[0].to_string()),
        "cushion still owns −1: {:?}",
        bag.rows()
    );

    bag.session.advance_clock_seconds(301);

    let row = past_row(&mut bag, 0);
    assert_eq!(row["past_kind"], json!("played"), "{row}");
    assert_eq!(row["id"], json!(bag.mixes[0].to_string()));
    assert_eq!(
        bag.rows(),
        vec![
            (-1, bag.mixes[0].to_string()),
            (0, bag.mixes[1].to_string()),
            (1, bag.mixes[0].to_string()),
        ]
    );
}

#[test]
fn played_release_stays_in_past_even_when_still_listed_beyond_upcoming_window() {
    // Many Releases so the Sequence is longer than upcoming_limit (99). After Mark played,
    // fillup can put the Played Release back near the tail beyond the upcoming window.
    // Truncated upcoming must not hide that id from Catalog-global past.
    let mut bag = bag_with(Spec {
        total: 105,
        sequenced: 105,
        assigned: 3,
        local: 105,
        album: false,
    });
    bag.begin(bag.mixes[0]);
    bag.invoke("markPlayed", json!({}));

    assert_eq!(bag.count_events("played"), 1);
    assert_eq!(bag.count_events("last_heard"), 1);
    let log = bag.playlog();
    assert_eq!(log["upcoming_truncated"], json!(true), "{log}");
    assert!(log["upcoming_remaining"].as_u64().unwrap() > 0, "{log}");
    let row = past_row(&mut bag, 0);
    assert_eq!(row["past_kind"], json!("played"), "{log}");
    assert_eq!(row["id"], json!(bag.mixes[0].to_string()));
}

#[test]
fn natural_end_still_marks_played_when_local_current_matches_mesh_current() {
    let mut bag = bag(3, 3, 3);
    bag.begin(bag.mixes[0]);
    assert_eq!(mesh(&bag).1, json!(bag.mixes[0].to_string()));
    bag.invoke("reportReleaseEnd", json!({}));
    assert_eq!(bag.count_events("played"), 1);
    assert_eq!(bag.count_events("last_heard"), 1);
    assert_eq!(past_row(&mut bag, 0)["past_kind"], json!("played"));
}

#[test]
fn natural_end_is_idle_without_played_when_mesh_current_differs_from_local() {
    // Review-fix guard: a yielded Device finishing decode must not retire the wrong Release.
    let mut bag = bag(3, 3, 3);
    bag.begin(bag.mixes[0]);
    // Peer (or this Device) moves mesh Current to m1 while local decode is still on m0.
    bag.session
        .append_local(
            EventType::CurrentReleaseSet,
            json!({ "mix_id": bag.mixes[1].to_string() }),
        )
        .unwrap();
    // Keep local transport on m0 (do not beginTransport again).
    let end = bag.invoke("reportReleaseEnd", json!({}));
    assert_eq!(end["outcome"], json!("idle"));
    assert_eq!(bag.count_events("played"), 0, "must not Mark the wrong Release");
}

#[test]
fn successive_skips_accumulate_in_playlog_past_not_replace() {
    let mut bag = bag(5, 5, 5);
    bag.begin(bag.mixes[0]);
    bag.invoke("skip", json!({}));
    bag.invoke("skip", json!({}));
    bag.invoke("skip", json!({}));

    let past: Vec<(i64, String, String)> = bag
        .playlog()["items"]
        .as_array()
        .unwrap()
        .iter()
        .filter(|r| r["offset"].as_i64().unwrap() < 0)
        .map(|r| {
            (
                r["offset"].as_i64().unwrap(),
                r["id"].as_str().unwrap().to_string(),
                r["past_kind"].as_str().unwrap_or("").to_string(),
            )
        })
        .collect();
    assert_eq!(
        past.len(),
        3,
        "expected three past rows, got {past:?} full={}",
        bag.playlog()
    );
    // Items are sorted by offset ascending, so -3..-1; -1 is the newest Skip.
    assert_eq!(
        past.iter().map(|(o, _, _)| *o).collect::<Vec<_>>(),
        vec![-3, -2, -1]
    );
    assert!(past.iter().all(|(_, _, k)| k == "skipped"), "{past:?}");
    let newest = past.iter().find(|(o, _, _)| *o == -1).unwrap();
    assert_eq!(newest.1, bag.mixes[2].to_string());
    let ids: Vec<&str> = past.iter().map(|(_, id, _)| id.as_str()).collect();
    assert!(ids.contains(&bag.mixes[0].to_string().as_str()));
    assert!(ids.contains(&bag.mixes[1].to_string().as_str()));
    assert!(ids.contains(&bag.mixes[2].to_string().as_str()));
}

#[test]
fn successive_natural_ends_accumulate_in_playlog_past_not_replace() {
    let mut bag = bag(5, 5, 5);
    bag.begin(bag.mixes[0]);
    bag.invoke("reportReleaseEnd", json!({}));
    bag.invoke("reportReleaseEnd", json!({}));
    bag.invoke("reportReleaseEnd", json!({}));

    let past: Vec<(i64, String)> = bag
        .playlog()["items"]
        .as_array()
        .unwrap()
        .iter()
        .filter(|r| r["offset"].as_i64().unwrap() < 0)
        .map(|r| (r["offset"].as_i64().unwrap(), r["id"].as_str().unwrap().to_string()))
        .collect();
    assert_eq!(past.len(), 3, "expected three past rows, got {past:?} full={}", bag.playlog());
    assert!(past.iter().all(|(o, _)| *o < 0));
}

