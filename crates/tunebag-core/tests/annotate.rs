//! Annotate verbs at the Device core API seam (`CoreSession::invoke`, the same call the C ABI
//! forwards): Rate, Tag add / remove, Reject, Un-reject and Drop. Observed through the
//! Events a Peer would pull (type counts) and through the snapshots the Shell reads
//! (`playerState`, `playlog`), never through Rust internals.

mod common;

use common::*;
use serde_json::json;
use tunebag_core::EventType;

#[test]
fn sync_catalog_rebuilds_empty_assignment_when_sequence_has_entries() {
    // Peer Explore seed / LWW can leave SEQUENCE_BUILT with entries and ASSIGNMENT_SET
    // mix_ids=[] for this Device. Python heals on Sync; Rust must too or Playlog/Cache stay empty.
    let mut bag = bag(3, 3, 3);
    bag.session
        .append_local(
            EventType::AssignmentSet,
            json!({
                "intent_id": bag.intent.to_string(),
                "device_id": bag.session.device_id,
                "mix_ids": [],
                "budget_seconds": 300,
            }),
        )
        .unwrap();
    // Playlog upcoming is the Focused Sequence: an empty Assignment never clips it.
    let before: Vec<(i64, String)> = bag
        .rows()
        .into_iter()
        .filter(|(offset, _)| *offset >= 0)
        .collect();
    assert_eq!(before.len(), 3, "upcoming ignores the empty Assignment: {before:?}");

    bag.invoke("syncCatalog", json!({}));

    let upcoming: Vec<(i64, String)> = bag
        .rows()
        .into_iter()
        .filter(|(offset, _)| *offset >= 0)
        .collect();
    assert!(!upcoming.is_empty(), "sync should rebuild a non-empty assignment");
    let cache = bag.invoke("cacheSnapshot", json!({}));
    let groups = cache["groups"].as_array().unwrap();
    assert!(
        groups.iter().any(|g| g["mixes"].as_array().is_some_and(|m| !m.is_empty())),
        "cache should list assigned mixes after heal: {cache}"
    );
}

#[test]
fn rate_appends_a_merge_compatible_event_and_the_player_shows_the_stars() {
    let mut bag = bag(3, 3, 3);

    let reply = bag.invoke(
        "mixRate",
        json!({ "mixId": bag.mixes[0].to_string(), "stars": 4 }),
    );

    assert_eq!(
        reply,
        json!({ "ok": true, "mix": { "id": bag.mixes[0].to_string(), "stars": 4 } })
    );
    assert_eq!(bag.count_events("mix_rated"), 1);
    assert_eq!(bag.player()["stars"], json!(4));
}

#[test]
fn rate_refuses_an_unknown_mix_and_out_of_range_stars_without_an_event() {
    let mut bag = bag(1, 1, 1);

    let unknown = bag.refuses("mixRate", json!({ "mixId": uuid().to_string(), "stars": 3 }));
    let range = bag.refuses("mixRate", json!({ "mixId": bag.mixes[0].to_string(), "stars": 6 }));

    assert!(unknown.contains("unknown mix"), "{unknown}");
    assert!(range.contains("stars"), "{range}");
    assert_eq!(bag.count_events("mix_rated"), 0);
}

#[test]
fn tag_and_untag_append_add_remove_events_and_skip_no_ops() {
    let mut bag = bag(1, 1, 1);
    let mix = bag.mixes[0].to_string();

    let added = bag.invoke("mixTag", json!({ "mixId": mix, "tag": "  Deep House " }));
    let repeat = bag.invoke("mixTag", json!({ "mixId": mix, "tag": "deep house" }));
    let blank = bag.invoke("mixTag", json!({ "mixId": mix, "tag": "   " }));

    assert_eq!(added, json!({ "ok": true, "mix": { "id": mix, "tags": ["deep house"] } }));
    assert_eq!(repeat, added);
    assert_eq!(blank, added);
    assert_eq!(bag.count_events("mix_tag_added"), 1);
    assert_eq!(bag.player()["tags"], json!(["deep house"]));

    let absent = bag.invoke("mixUntag", json!({ "mixId": mix, "tag": "techno" }));
    assert_eq!(absent["mix"]["tags"], json!(["deep house"]));
    assert_eq!(bag.count_events("mix_tag_removed"), 0);

    let removed = bag.invoke("mixUntag", json!({ "mixId": mix, "tag": "DEEP HOUSE" }));
    assert_eq!(removed, json!({ "ok": true, "mix": { "id": mix, "tags": [] } }));
    assert_eq!(bag.count_events("mix_tag_removed"), 1);
    // The full-set event is legacy; Rust never writes it.
    assert_eq!(bag.count_events("mix_tagged"), 0);
}

#[test]
fn tags_suggest_lists_catalog_tags_by_popularity_and_prefix() {
    let mut bag = bag(2, 2, 2);
    let a = bag.mixes[0].to_string();
    let b = bag.mixes[1].to_string();
    bag.invoke("mixTag", json!({ "mixId": a, "tag": "house" }));
    bag.invoke("mixTag", json!({ "mixId": b, "tag": "house" }));
    bag.invoke("mixTag", json!({ "mixId": a, "tag": "ambient" }));

    let all = bag.invoke("tagsSuggest", json!({}));
    assert_eq!(all["tags"], json!(["house", "ambient"]));

    let empty_query = bag.invoke("tagsSuggest", json!({ "query": "" }));
    assert_eq!(empty_query["tags"], json!(["house", "ambient"]));

    let prefix = bag.invoke("tagsSuggest", json!({ "query": "ho" }));
    assert_eq!(prefix["tags"], json!(["house"]));

    let miss = bag.invoke("tagsSuggest", json!({ "query": "techno" }));
    assert_eq!(miss["tags"], json!([]));
}

fn blob(bag: &Bag, n: usize) -> std::path::PathBuf {
    bag.dir.path().canonicalize().unwrap().join("blobs").join(bag.mixes[n].to_string())
}

#[test]
fn reject_appends_one_event_refills_the_sequence_and_keeps_the_file_while_soft() {
    // 4 Releases, 3 assigned and local: rejecting one leaves a gap fillup must top up.
    let mut bag = bag(4, 3, 3);
    let rejected = bag.mixes[1].to_string();

    let reply = bag.invoke("mixReject", json!({ "mixId": rejected }));

    assert_eq!(reply["ok"], json!(true));
    assert_eq!(reply["mix"]["id"], json!(rejected));
    assert_eq!(reply["mix"]["rejected"], json!(true));
    assert!(reply["mix"]["rejected_at"].is_string(), "{reply}");
    assert_eq!(bag.count_events("mix_rejected"), 1);
    // Fillup: the Rejected Release left the queue and the fourth Release took its slot.
    let ids: Vec<String> = bag.rows().into_iter().map(|(_, id)| id).collect();
    assert_eq!(
        ids,
        vec![bag.mixes[0].to_string(), bag.mixes[2].to_string(), bag.mixes[3].to_string()]
    );
    // Soft Rejected: the File stays until the Soft window ends (Un-reject keeps the bytes).
    assert!(blob(&bag, 1).exists());
    // Cache mix rows carry rejected so Shell can hide Soft Rejected Files.
    let cache = bag.invoke("cacheSnapshot", json!({}));
    let mut saw_rejected = false;
    for group in cache["groups"].as_array().unwrap() {
        for mix in group["mixes"].as_array().unwrap() {
            assert!(mix.get("rejected").is_some(), "cache mix missing rejected: {mix}");
            if mix["id"] == rejected {
                assert_eq!(mix["rejected"], json!(true), "{mix}");
                saw_rejected = true;
            }
        }
    }
    assert!(
        saw_rejected,
        "Soft Rejected File should still appear in Cache DTO (Shell filters): {cache}"
    );

    // Confirm-click guard: rejecting again appends nothing.
    bag.invoke("mixReject", json!({ "mixId": rejected }));
    assert_eq!(bag.count_events("mix_rejected"), 1);
}

#[test]
fn reject_and_continue_rejects_current_and_settles_next_without_skipped() {
    let mut bag = bag(5, 3, 5);
    bag.begin(bag.mixes[0]);

    let reply = bag.invoke(
        "rejectAndContinue",
        json!({ "intentId": bag.intent.to_string() }),
    );

    assert_eq!(reply["mixId"], json!(bag.mixes[1].to_string()));
    assert_eq!(reply["retiredMixId"], json!(bag.mixes[0].to_string()));
    assert_eq!(reply["playing"], json!(true));
    assert_eq!(bag.count_events("mix_rejected"), 1);
    assert_eq!(bag.count_events("skipped"), 0);
    assert_eq!(bag.count_events("played"), 0);
    assert_eq!(bag.count_events("last_heard"), 0);
    let state = bag.player();
    assert_eq!(state["current_mix_id"], json!(bag.mixes[1].to_string()));
    assert_eq!(state["playing"], json!(true));
    assert_eq!(state["rejected"], json!(false));
    // Soft Reject keeps File bytes.
    assert!(blob(&bag, 0).exists());
    // Plain mixReject of a non-Current Release still does not advance.
    let before = bag.player()["current_mix_id"].clone();
    bag.invoke("mixReject", json!({ "mixId": bag.mixes[2].to_string() }));
    assert_eq!(bag.player()["current_mix_id"], before);
}

#[test]
fn reject_and_continue_without_current_is_refused() {
    let mut bag = bag(2, 2, 2);
    let reason = bag.refuses("rejectAndContinue", json!({}));
    assert!(reason.contains("no current release"), "{reason}");
    assert_eq!(bag.count_events("mix_rejected"), 0);
}

#[test]
fn reject_deletes_a_file_once_its_soft_window_ended() {
    let mut bag = bag(4, 3, 3);
    bag.invoke("mixReject", json!({ "mixId": bag.mixes[1].to_string() }));
    assert!(blob(&bag, 1).exists());

    // Soft (5 min) turns Hard: the next annotate that commits deletes sweeps the bytes.
    bag.session.advance_clock_seconds(301);
    bag.invoke("mixReject", json!({ "mixId": bag.mixes[0].to_string() }));

    assert!(!blob(&bag, 1).exists(), "Hard Rejected File should be gone");
    assert!(blob(&bag, 0).exists(), "freshly (Soft) Rejected File stays");
}

/// A 4-Release bag whose second Release was Rejected 301 s ago (Soft turned Hard), with no
/// annotate verb since: only a Sync / fill / snapshot path can notice.
fn aged_reject() -> Bag {
    let mut bag = bag(4, 3, 3);
    bag.invoke("mixReject", json!({ "mixId": bag.mixes[1].to_string() }));
    // Let the fill the Reject kicked end, so it cannot race the aged sweep under test.
    wait_for_fill_idle(&mut bag);
    assert!(blob(&bag, 1).exists(), "Soft Rejected File stays");
    bag.session.advance_clock_seconds(301);
    bag
}

fn wait_for_fill_idle(bag: &mut Bag) {
    let deadline = std::time::Instant::now() + std::time::Duration::from_secs(5);
    while bag.invoke("cacheSnapshot", json!({}))["fill_in_progress"] == json!(true) {
        assert!(std::time::Instant::now() < deadline, "fill never settled");
        std::thread::sleep(std::time::Duration::from_millis(10));
    }
}

#[test]
fn sync_catalog_deletes_a_file_once_its_soft_window_ended() {
    let mut bag = aged_reject();

    bag.invoke("syncCatalog", json!({}));

    assert!(!blob(&bag, 1).exists(), "Hard Rejected File should be gone after Sync");
    assert!(blob(&bag, 0).exists(), "an assigned File is untouched");
}

#[test]
fn request_fill_deletes_a_file_once_its_soft_window_ended() {
    let mut bag = aged_reject();

    bag.invoke("requestFill", json!({}));

    assert!(!blob(&bag, 1).exists(), "Hard Rejected File should be gone after a fill kick");
}

#[test]
fn a_fill_pass_deletes_a_file_once_its_soft_window_ended() {
    // A transport verb kicks the background fill; that pass is the session tick.
    let mut bag = aged_reject();

    bag.begin(bag.mixes[0]);

    let deadline = std::time::Instant::now() + std::time::Duration::from_secs(5);
    while blob(&bag, 1).exists() {
        assert!(std::time::Instant::now() < deadline, "fill pass never swept the Hard Reject");
        std::thread::sleep(std::time::Duration::from_millis(10));
    }
}

#[test]
fn playlog_deletes_a_file_once_its_soft_window_ended() {
    let mut bag = aged_reject();

    bag.playlog();

    assert!(!blob(&bag, 1).exists(), "Hard Rejected File should be gone after a Playlog read");
}

#[test]
fn unreject_appends_one_event_rebuilds_and_ignores_a_repeat() {
    // The Catalog is exactly the budget, so the rebuild assigns every Release again.
    let mut bag = bag(3, 3, 3);
    let mix = bag.mixes[1].to_string();
    bag.invoke("mixReject", json!({ "mixId": mix }));

    let reply = bag.invoke("mixUnreject", json!({ "mixId": mix }));

    assert_eq!(reply, json!({ "ok": true, "mix": { "id": mix, "rejected": false, "rejected_at": null } }));
    assert_eq!(bag.count_events("mix_unrejected"), 1);
    // The Soft Rejected File was never deleted, and the Release is eligible again.
    assert!(blob(&bag, 1).exists());
    assert_eq!(bag.player()["rejected"], json!(false));
    // Rebuild kept the queue full and duplicate-free.
    let ids: Vec<String> = bag.rows().into_iter().map(|(_, id)| id).collect();
    let mut unique = ids.clone();
    unique.sort();
    unique.dedup();
    assert_eq!((ids.len(), unique.len()), (3, 3));
    // Releases that never were Rejected are a no-op.
    bag.invoke("mixUnreject", json!({ "mixId": mix }));
    assert_eq!(bag.count_events("mix_unrejected"), 1);
}

#[test]
fn unreject_after_the_soft_window_finds_the_file_gone() {
    let mut bag = bag(3, 3, 3);
    let mix = bag.mixes[1].to_string();
    bag.invoke("mixReject", json!({ "mixId": mix }));
    assert!(blob(&bag, 1).exists(), "Soft Rejected File stays");
    bag.session.advance_clock_seconds(301);

    bag.invoke("mixUnreject", json!({ "mixId": mix }));

    assert!(!blob(&bag, 1).exists());
    assert_eq!(bag.count_events("mix_unrejected"), 1);
}

fn ids(rows: Vec<(i64, String)>) -> Vec<String> {
    rows.into_iter().map(|(_, id)| id).collect()
}

fn drop_args(bag: &Bag, n: usize) -> serde_json::Value {
    json!({ "intentId": bag.intent.to_string(), "mixId": bag.mixes[n].to_string() })
}

#[test]
fn drop_trims_the_sequence_and_fills_up_without_a_durable_drop_event() {
    // 5 Releases in the Sequence, 3 assigned: dropping the second leaves the budget covered.
    let mut bag = bag(5, 3, 3);
    let before = bag.event_types();

    let reply = bag.invoke("intentSequenceDrop", drop_args(&bag, 1));

    assert_eq!(reply["ok"], json!(true));
    assert_eq!(reply["intent_id"], json!(bag.intent.to_string()));
    assert_eq!(reply["mix_id"], json!(bag.mixes[1].to_string()));
    let entries: Vec<(String, i64)> = reply["entries"]
        .as_array()
        .unwrap()
        .iter()
        .map(|e| (e["mix_id"].as_str().unwrap().to_string(), e["position"].as_i64().unwrap()))
        .collect();
    let expected: Vec<(String, i64)> = [0, 2, 3, 4]
        .iter()
        .enumerate()
        .map(|(position, n)| (bag.mixes[*n].to_string(), position as i64))
        .collect();
    assert_eq!(entries, expected);
    assert_eq!(reply["entries"][0]["bucket"], json!("unrated"));
    // The dropped Release left every Assignment, so its File is pruned; the new fourth head
    // is not local yet (Cache fill fetches it).
    assert_eq!(reply["files"], json!(2));
    assert!(!blob(&bag, 1).exists());
    assert!(reply["fill_in_progress"].is_boolean());
    // The queue the Shell sees: the trimmed Sequence in full (Assignment does not clip it).
    assert_eq!(
        ids(bag.rows()),
        vec![
            bag.mixes[0].to_string(),
            bag.mixes[2].to_string(),
            bag.mixes[3].to_string(),
            bag.mixes[4].to_string()
        ]
    );
    // Only Sequence / Assignment Events record it: no Played / Skipped / Reject, no Drop.
    let new: Vec<String> = bag.event_types()[before.len()..].to_vec();
    assert_eq!(new, vec!["sequence_built", "assignment_set"]);
}

#[test]
fn drop_excludes_the_release_from_the_same_fillup() {
    // Same-fillup skip: with only three Releases and no other eligible draw, Drop leaves a
    // shorter Sequence rather than re-appending the trimmed Release. Later fillup/Regenerate
    // may still draw it (no durable exclusion).
    let mut bag = bag(3, 3, 3);

    bag.invoke("intentSequenceDrop", drop_args(&bag, 1));

    assert_eq!(
        ids(bag.rows()),
        vec![bag.mixes[0].to_string(), bag.mixes[2].to_string()]
    );
}

#[test]
fn drop_fillup_draws_a_different_eligible_release() {
    // Budget still wants one more slot; other Catalog Releases exist → draw one of those,
    // not the Dropped mix.
    let mut bag = bag_with(Spec {
        total: 5,
        sequenced: 3,
        assigned: 3,
        local: 3,
        album: false,
    });
    let dropped = bag.mixes[1].to_string();

    bag.invoke("intentSequenceDrop", drop_args(&bag, 1));

    let after = ids(bag.rows());
    assert_eq!(after.len(), 3, "budget still wants three: {after:?}");
    assert_eq!(after[0], bag.mixes[0].to_string());
    assert_eq!(after[1], bag.mixes[2].to_string());
    assert_ne!(after[2], dropped, "same-fillup must not re-append the Dropped Release");
    assert!(
        after[2] == bag.mixes[3].to_string() || after[2] == bag.mixes[4].to_string(),
        "fillup should draw from the unused eligible pool: {after:?}"
    );
}

#[test]
fn drop_refuses_the_live_current_release_an_unqueued_one_and_unknown_ids() {
    let mut bag = bag(5, 3, 3);
    bag.begin(bag.mixes[0]);
    let before = bag.event_types().len();

    let current = bag.refuses("intentSequenceDrop", drop_args(&bag, 0));
    let unqueued = bag.refuses(
        "intentSequenceDrop",
        json!({ "intentId": bag.intent.to_string(), "mixId": uuid().to_string() }),
    );
    let unknown_intent = bag.refuses(
        "intentSequenceDrop",
        json!({ "intentId": uuid().to_string(), "mixId": bag.mixes[1].to_string() }),
    );

    assert!(current.contains("currently playing"), "{current}");
    assert!(unqueued.contains("not in sequence"), "{unqueued}");
    assert!(unknown_intent.contains("unknown intent"), "{unknown_intent}");
    assert_eq!(bag.event_types().len(), before);
    // Stop keeps the mesh Current, so Drop still refuses it; Skip retires it, then Drop works.
    bag.invoke("stop", json!({}));
    assert!(bag.refuses("intentSequenceDrop", drop_args(&bag, 0)).contains("currently playing"));
    bag.invoke("skip", json!({}));
    let reason = bag.refuses("intentSequenceDrop", drop_args(&bag, 0));
    assert!(reason.contains("not in sequence"), "{reason}");
}

fn queue_args(bag: &Bag, n: usize, position: &str) -> serde_json::Value {
    json!({
        "intentId": bag.intent.to_string(),
        "mixId": bag.mixes[n].to_string(),
        "position": position,
    })
}

#[test]
fn matching_intents_lists_filter_matches_and_skips_rejected() {
    let mut bag = bag(3, 3, 3);
    let match_ok = bag.invoke(
        "mixMatchingIntents",
        json!({ "mixId": bag.mixes[0].to_string() }),
    );
    let intents = match_ok["intents"].as_array().unwrap();
    assert!(
        intents.iter().any(|i| i["id"] == json!(bag.intent.to_string())),
        "{match_ok}"
    );
    assert_eq!(intents[0]["name"], json!("Warmup"));

    let unknown = bag.refuses(
        "mixMatchingIntents",
        json!({ "mixId": uuid().to_string() }),
    );
    assert!(unknown.contains("unknown mix"), "{unknown}");

    bag.invoke("mixReject", json!({ "mixId": bag.mixes[0].to_string() }));
    let rejected = bag.invoke(
        "mixMatchingIntents",
        json!({ "mixId": bag.mixes[0].to_string() }),
    );
    assert_eq!(rejected["intents"], json!([]));
}

#[test]
fn matching_intents_respects_tag_artist_and_platform_filters() {
    let mut bag = bag(2, 2, 2);
    let tagged = uuid();
    let other_artist = uuid();
    bag.session
        .append_local(
            EventType::IntentUpserted,
            json!({
                "id": tagged.to_string(),
                "name": "Techno",
                "seed": 3,
                "tags": ["techno"],
                "device_hours": [{
                    "device_id": bag.session.device_id,
                    "budget_seconds": 200,
                }],
            }),
        )
        .unwrap();
    let artist_only = uuid();
    bag.session
        .append_local(
            EventType::IntentUpserted,
            json!({
                "id": artist_only.to_string(),
                "name": "Other artist",
                "seed": 4,
                "artist_ids": [other_artist.to_string()],
                "device_hours": [{
                    "device_id": bag.session.device_id,
                    "budget_seconds": 200,
                }],
            }),
        )
        .unwrap();
    let yt_only = uuid();
    bag.session
        .append_local(
            EventType::IntentUpserted,
            json!({
                "id": yt_only.to_string(),
                "name": "YouTube",
                "seed": 5,
                "platforms": ["youtube"],
                "device_hours": [{
                    "device_id": bag.session.device_id,
                    "budget_seconds": 200,
                }],
            }),
        )
        .unwrap();

    let matches = bag.invoke(
        "mixMatchingIntents",
        json!({ "mixId": bag.mixes[0].to_string() }),
    );
    let ids: Vec<&str> = matches["intents"]
        .as_array()
        .unwrap()
        .iter()
        .map(|i| i["id"].as_str().unwrap())
        .collect();
    assert!(ids.contains(&bag.intent.to_string().as_str()), "{matches}");
    assert!(!ids.contains(&tagged.to_string().as_str()), "{matches}");
    assert!(!ids.contains(&artist_only.to_string().as_str()), "{matches}");
    assert!(!ids.contains(&yt_only.to_string().as_str()), "{matches}");
}

#[test]
fn queue_places_front_or_back_and_fills_without_a_durable_queue_event() {
    let mut bag = bag(5, 3, 3);
    bag.begin(bag.mixes[0]);
    let player_before = bag.player();
    let before = bag.event_types();

    let reply = bag.invoke("intentSequenceQueue", queue_args(&bag, 4, "front"));

    assert_eq!(reply["ok"], json!(true));
    assert_eq!(reply["position"], json!("front"));
    // Front while live inserts after the current Release (ADR-0012).
    assert_eq!(reply["entries"][0]["mix_id"], json!(bag.mixes[0].to_string()));
    assert_eq!(reply["entries"][1]["mix_id"], json!(bag.mixes[4].to_string()));
    let new: Vec<String> = bag.event_types()[before.len()..].to_vec();
    assert_eq!(new, vec!["sequence_built", "assignment_set"]);
    // ADR-0012: does not Switch Intent or start/stop transport.
    let player_after = bag.player();
    assert_eq!(player_after["intent_id"], player_before["intent_id"]);
    assert_eq!(player_after["current_mix_id"], player_before["current_mix_id"]);
    assert_eq!(player_after["playing"], player_before["playing"]);
    let seq = bag.invoke(
        "intentSequence",
        json!({ "intentId": bag.intent.to_string() }),
    );
    assert_eq!(seq["entries"][0]["mix_id"], json!(bag.mixes[0].to_string()));
    assert_eq!(seq["entries"][1]["mix_id"], json!(bag.mixes[4].to_string()));

    bag.invoke("intentSequenceQueue", queue_args(&bag, 3, "back"));
    let seq = bag.invoke(
        "intentSequence",
        json!({ "intentId": bag.intent.to_string() }),
    );
    let last = seq["entries"].as_array().unwrap().last().unwrap();
    assert_eq!(last["mix_id"], json!(bag.mixes[3].to_string()));
}

#[test]
fn queue_moves_when_already_present_and_front_while_live_inserts_after_current() {
    let mut bag = bag(5, 3, 3);

    // Queue a local head so beginTransport can arm on it.
    bag.invoke("intentSequenceQueue", queue_args(&bag, 1, "front"));
    let seq = bag.invoke(
        "intentSequence",
        json!({ "intentId": bag.intent.to_string() }),
    );
    assert_eq!(seq["entries"][0]["mix_id"], json!(bag.mixes[1].to_string()));

    bag.begin(bag.mixes[1]);
    bag.invoke("intentSequenceQueue", queue_args(&bag, 2, "front"));
    let seq = bag.invoke(
        "intentSequence",
        json!({ "intentId": bag.intent.to_string() }),
    );
    assert_eq!(seq["entries"][0]["mix_id"], json!(bag.mixes[1].to_string()));
    assert_eq!(seq["entries"][1]["mix_id"], json!(bag.mixes[2].to_string()));
}

#[test]
fn queue_refuses_rejected_live_current_bad_position_and_filter_mismatch() {
    let mut bag = bag(5, 3, 3);
    bag.begin(bag.mixes[0]);
    let before_live = bag.event_types().len();

    let live = bag.refuses("intentSequenceQueue", queue_args(&bag, 0, "front"));
    assert!(live.contains("currently playing"), "{live}");
    assert_eq!(bag.event_types().len(), before_live);

    bag.invoke("stop", json!({}));
    bag.invoke("mixReject", json!({ "mixId": bag.mixes[1].to_string() }));
    let before_rejected = bag.event_types().len();
    let rejected = bag.refuses("intentSequenceQueue", queue_args(&bag, 1, "back"));
    assert!(rejected.contains("rejected"), "{rejected}");
    assert_eq!(bag.event_types().len(), before_rejected);

    let bad_pos = bag.refuses("intentSequenceQueue", queue_args(&bag, 2, "middle"));
    assert!(bad_pos.contains("position"), "{bad_pos}");

    let tagged = uuid();
    bag.session
        .append_local(
            EventType::IntentUpserted,
            json!({
                "id": tagged.to_string(),
                "name": "Techno",
                "seed": 9,
                "tags": ["techno"],
                "device_hours": [{
                    "device_id": bag.session.device_id,
                    "budget_seconds": 300,
                }],
            }),
        )
        .unwrap();
    bag.session
        .append_local(
            EventType::SequenceBuilt,
            json!({
                "intent_id": tagged.to_string(),
                "entries": [{
                    "mix_id": bag.mixes[0].to_string(),
                    "position": 0,
                    "bucket": "unrated",
                }],
            }),
        )
        .unwrap();
    let before_mismatch = bag.event_types().len();
    let mismatch = bag.refuses(
        "intentSequenceQueue",
        json!({
            "intentId": tagged.to_string(),
            "mixId": bag.mixes[2].to_string(),
            "position": "front",
        }),
    );
    assert!(mismatch.contains("does not match"), "{mismatch}");
    assert_eq!(bag.event_types().len(), before_mismatch);
}
