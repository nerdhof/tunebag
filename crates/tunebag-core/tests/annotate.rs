//! Annotate verbs at the Device core API seam (`CoreSession::invoke`, the same call the C ABI
//! forwards): Rate, Tag add / remove, Reject, Un-reject and Drop. Observed through the
//! Events a Peer would pull (type counts) and through the snapshots the Shell reads
//! (`playerState`, `playlog`), never through Rust internals.

mod common;

use common::*;
use serde_json::json;
use tunebag_core::EventType;
use uuid::Uuid;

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
    // Soft Reject keeps File bytes (Rejected maintenance, not Played/Skipped retire-delete).
    assert!(blob(&bag, 0).exists());
    // Past the ◀ cushion: still Soft — bytes must remain (Hard sweep is Soft-window only).
    bag.session.advance_clock_seconds(60);
    assert!(
        blob(&bag, 0).exists(),
        "Soft-Rejected File must survive after the Playlog cushion without a Soft→Hard sweep"
    );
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
fn playlog_and_mixes_snapshot_do_not_sweep_hard_reject_on_read() {
    // Soft→Hard deletes ride fill pass / Sync / annotate — not section snapshot reads.
    let mut bag = aged_reject();
    assert!(blob(&bag, 1).exists(), "precondition: Hard-due File still on disk");

    bag.playlog();
    bag.invoke("mixesSnapshot", json!({}));

    assert!(
        blob(&bag, 1).exists(),
        "Playlog / mixesSnapshot must not Soft→Hard sweep on the read path"
    );
}

#[test]
fn unreject_appends_one_event_without_touching_sequence() {
    // Reject fillup drops the Release; Un-reject only clears Reject — Sequence stays as-is.
    let mut bag = bag(3, 3, 3);
    let mix = bag.mixes[1].to_string();
    bag.invoke("mixReject", json!({ "mixId": mix }));
    let after_reject = ids(bag.rows());
    assert!(!after_reject.contains(&mix), "Reject fillup should drop the Release: {after_reject:?}");
    // Let the Reject's fill pass land: one still running after Un-reject would prune the File as
    // unassigned.
    wait_for_fill_idle(&mut bag);
    let seq_built = bag.count_events("sequence_built");
    let assignments = bag.count_events("assignment_set");

    let reply = bag.invoke("mixUnreject", json!({ "mixId": mix }));

    assert_eq!(reply, json!({ "ok": true, "mix": { "id": mix, "rejected": false, "rejected_at": null } }));
    assert_eq!(bag.count_events("mix_unrejected"), 1);
    assert!(blob(&bag, 1).exists(), "Soft Rejected File was never deleted");
    assert_eq!(bag.player()["rejected"], json!(false));
    assert_eq!(bag.count_events("sequence_built"), seq_built, "Un-reject must not rebuild");
    assert_eq!(bag.count_events("assignment_set"), assignments, "Un-reject must not reassign");
    assert_eq!(ids(bag.rows()), after_reject, "queue order unchanged after Un-reject");
    assert!(!ids(bag.rows()).contains(&mix), "eligible again but not re-queued until fillup/Regenerate");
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
fn intent_update_keeps_matching_order_and_drops_non_matching() {
    // Interleave a second artist's Release into the Shared sequence, then narrow the
    // Intent's artist filter: survivors keep relative order; fillup tops up the budget.
    let mut bag = bag(4, 4, 4);
    let artist_b = uuid();
    let mix_b = uuid();
    bag.session
        .append_local(
            EventType::ArtistAdded,
            json!({
                "id": artist_b.to_string(),
                "platform": "soundcloud",
                "platform_id": "artist-b",
                "name": "DJ Two",
                "url": "https://example.com/dj-two",
            }),
        )
        .unwrap();
    bag.session
        .append_local(
            EventType::MixAdded,
            json!({
                "id": mix_b.to_string(),
                "artist_id": artist_b.to_string(),
                "platform": "soundcloud",
                "platform_id": "mix-b",
                "title": "Other Set",
                "url": "https://example.com/b",
                "duration_seconds": MIX_SECONDS,
            }),
        )
        .unwrap();
    let interleaved = [
        bag.mixes[0],
        mix_b,
        bag.mixes[1],
        bag.mixes[2],
        bag.mixes[3],
    ];
    bag.session
        .append_local(
            EventType::SequenceBuilt,
            json!({
                "intent_id": bag.intent.to_string(),
                "entries": interleaved.iter().enumerate().map(|(i, m)| json!({
                    "mix_id": m.to_string(), "position": i, "bucket": "unrated",
                })).collect::<Vec<_>>(),
            }),
        )
        .unwrap();
    bag.session
        .append_local(
            EventType::AssignmentSet,
            json!({
                "intent_id": bag.intent.to_string(),
                "device_id": bag.session.device_id,
                "mix_ids": interleaved.iter().map(|m| m.to_string()).collect::<Vec<_>>(),
                "budget_seconds": 4 * MIX_SECONDS,
            }),
        )
        .unwrap();

    bag.invoke(
        "intentUpdate",
        json!({
            "intentId": bag.intent.to_string(),
            "artistIds": [bag.artist.to_string()],
        }),
    );

    let seq = bag.invoke(
        "intentSequence",
        json!({ "intentId": bag.intent.to_string() }),
    );
    let entry_ids: Vec<String> = seq["entries"]
        .as_array()
        .unwrap()
        .iter()
        .map(|e| e["mix_id"].as_str().unwrap().to_string())
        .collect();
    assert!(
        !entry_ids.contains(&mix_b.to_string()),
        "narrowed filter should drop the other artist: {entry_ids:?}"
    );
    let expected: Vec<String> = bag.mixes.iter().map(|m| m.to_string()).collect();
    assert_eq!(
        entry_ids, expected,
        "survivors keep relative order; fillup restores budget with remaining matches"
    );
}

#[test]
fn artist_delete_fillups_without_reshuffling_survivors() {
    // Sequence mixes from A then B then A: deleting artist A keeps B in place and tops up.
    let mut bag = bag(3, 3, 3);
    let artist_b = uuid();
    let mix_b = uuid();
    bag.session
        .append_local(
            EventType::ArtistAdded,
            json!({
                "id": artist_b.to_string(),
                "platform": "soundcloud",
                "platform_id": "artist-b",
                "name": "DJ Two",
                "url": "https://example.com/dj-two",
            }),
        )
        .unwrap();
    bag.session
        .append_local(
            EventType::MixAdded,
            json!({
                "id": mix_b.to_string(),
                "artist_id": artist_b.to_string(),
                "platform": "soundcloud",
                "platform_id": "mix-b",
                "title": "Other Set",
                "url": "https://example.com/b",
                "duration_seconds": MIX_SECONDS,
            }),
        )
        .unwrap();
    // Extra A mixes so fillup can top up after delete without reshuffling B.
    let mix_a3 = uuid();
    let mix_a4 = uuid();
    for (n, id) in [(3, mix_a3), (4, mix_a4)] {
        bag.session
            .append_local(
                EventType::MixAdded,
                json!({
                    "id": id.to_string(),
                    "artist_id": bag.artist.to_string(),
                    "platform": "soundcloud",
                    "platform_id": format!("mix-a{n}"),
                    "title": format!("Set {n}"),
                    "url": format!("https://example.com/{n}"),
                    "duration_seconds": MIX_SECONDS,
                }),
            )
            .unwrap();
    }
    let order = [bag.mixes[0], mix_b, bag.mixes[1]];
    bag.session
        .append_local(
            EventType::SequenceBuilt,
            json!({
                "intent_id": bag.intent.to_string(),
                "entries": order.iter().enumerate().map(|(i, m)| json!({
                    "mix_id": m.to_string(), "position": i, "bucket": "unrated",
                })).collect::<Vec<_>>(),
            }),
        )
        .unwrap();
    bag.session
        .append_local(
            EventType::AssignmentSet,
            json!({
                "intent_id": bag.intent.to_string(),
                "device_id": bag.session.device_id,
                "mix_ids": order.iter().map(|m| m.to_string()).collect::<Vec<_>>(),
                "budget_seconds": 3 * MIX_SECONDS,
            }),
        )
        .unwrap();

    bag.invoke("artistDelete", json!({ "artistId": bag.artist.to_string() }));

    let seq = bag.invoke(
        "intentSequence",
        json!({ "intentId": bag.intent.to_string() }),
    );
    let entry_ids: Vec<String> = seq["entries"]
        .as_array()
        .unwrap()
        .iter()
        .map(|e| e["mix_id"].as_str().unwrap().to_string())
        .collect();
    assert_eq!(
        entry_ids.first().map(String::as_str),
        Some(mix_b.to_string().as_str()),
        "surviving B Release stays at the front (not reshuffled): {entry_ids:?}"
    );
    assert!(
        entry_ids.iter().all(|id| id == &mix_b.to_string()),
        "only B remains after A delete (Catalog stripped A's mixes): {entry_ids:?}"
    );
    // Budget was 300s; only mix_b (100s) survives — fillup cannot invent more B mixes.
    assert_eq!(entry_ids.len(), 1);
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
fn drop_readmits_the_release_when_catalog_cannot_meet_budget() {
    // Same-fillup exclude first; with only three Releases and a three-slot budget, Drop
    // re-admits the trimmed Release at the end so the Intent stays under budget covered.
    let mut bag = bag(3, 3, 3);

    bag.invoke("intentSequenceDrop", drop_args(&bag, 1));

    assert_eq!(
        ids(bag.rows()),
        vec![
            bag.mixes[0].to_string(),
            bag.mixes[2].to_string(),
            bag.mixes[1].to_string(),
        ]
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
fn queue_of_a_played_or_skipped_release_clears_sticky_and_keeps_the_place() {
    // Playlog Queue next / Catalog Queue on past: fillup drops sticky survivors unless
    // past_cleared runs first. Front while live still inserts after Current.
    let mut bag = bag(5, 4, 4);
    bag.invoke(
        "focusIntent",
        json!({ "intentId": bag.intent.to_string() }),
    );
    bag.begin(bag.mixes[0]);
    bag.invoke("markPlayed", json!({}));
    assert_eq!(bag.player()["current_mix_id"], json!(bag.mixes[1].to_string()));
    let seq_after_play = bag.invoke(
        "intentSequence",
        json!({ "intentId": bag.intent.to_string() }),
    );
    assert!(
        seq_after_play["entries"]
            .as_array()
            .unwrap()
            .iter()
            .all(|e| e["mix_id"] != json!(bag.mixes[0].to_string())),
        "Played must leave the Sequence before Queue: {seq_after_play}"
    );
    let before_play = bag.event_types();

    let reply = bag.invoke("intentSequenceQueue", queue_args(&bag, 0, "front"));

    assert_eq!(reply["ok"], json!(true));
    assert_eq!(reply["entries"][0]["mix_id"], json!(bag.mixes[1].to_string()));
    assert_eq!(reply["entries"][1]["mix_id"], json!(bag.mixes[0].to_string()));
    let new_play: Vec<String> = bag.event_types()[before_play.len()..].to_vec();
    assert_eq!(
        new_play.first().map(String::as_str),
        Some("past_cleared"),
        "{new_play:?}"
    );
    assert!(new_play.iter().any(|t| t == "sequence_built"), "{new_play:?}");
    assert!(!bag.rows().iter().any(|(o, id)| *o < 0 && id == &bag.mixes[0].to_string()));

    // Skipped past → Queue back: sticky clear + place at end.
    bag.invoke("skip", json!({}));
    let skipped = bag.mixes[1];
    let before_skip = bag.event_types();
    bag.invoke(
        "intentSequenceQueue",
        json!({
            "intentId": bag.intent.to_string(),
            "mixId": skipped.to_string(),
            "position": "back",
        }),
    );
    let new_skip: Vec<String> = bag.event_types()[before_skip.len()..].to_vec();
    assert_eq!(
        new_skip.first().map(String::as_str),
        Some("past_cleared"),
        "{new_skip:?}"
    );
    let seq = bag.invoke(
        "intentSequence",
        json!({ "intentId": bag.intent.to_string() }),
    );
    let last = seq["entries"].as_array().unwrap().last().unwrap();
    assert_eq!(last["mix_id"], json!(skipped.to_string()));
    assert!(!bag.rows().iter().any(|(o, id)| *o < 0 && id == &skipped.to_string()));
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

/// A second Intent (no device hours, so fillup draws nothing) queuing `bag.mixes[order]`.
fn second_intent(bag: &mut Bag, order: &[usize]) -> Uuid {
    let intent = uuid();
    bag.session
        .append_local(
            EventType::IntentUpserted,
            json!({ "id": intent.to_string(), "name": "Peak", "seed": 11, "device_hours": [] }),
        )
        .unwrap();
    bag.session
        .append_local(
            EventType::SequenceBuilt,
            json!({
                "intent_id": intent.to_string(),
                "entries": order.iter().enumerate().map(|(i, n)| json!({
                    "mix_id": bag.mixes[*n].to_string(), "position": i, "bucket": "unrated",
                })).collect::<Vec<_>>(),
            }),
        )
        .unwrap();
    intent
}

fn queue_onto(bag: &Bag, intent: Uuid, n: usize, position: &str) -> serde_json::Value {
    json!({
        "intentId": intent.to_string(),
        "mixId": bag.mixes[n].to_string(),
        "position": position,
    })
}

#[test]
fn queue_refuses_the_mesh_current_release_on_an_intent_not_playing_it() {
    // ADR-0012 / ADR-0017: the Current Release is mesh-wide, whichever Intent is queued onto.
    let mut bag = bag(5, 3, 3);
    let other = second_intent(&mut bag, &[1]);
    bag.begin(bag.mixes[0]);
    let before = bag.event_types().len();

    let reason = bag.refuses("intentSequenceQueue", queue_onto(&bag, other, 0, "back"));

    assert!(reason.contains("currently playing"), "{reason}");
    assert_eq!(bag.event_types().len(), before);
}

/// The mesh Current as a synced Peer publishes it: this Device never armed transport.
fn peer_current(bag: &mut Bag, n: usize) {
    bag.session
        .append_local(EventType::CurrentReleaseSet, json!({ "mix_id": bag.mixes[n].to_string() }))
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

#[test]
fn queue_front_inserts_after_a_peer_published_current_on_the_focused_intent() {
    let mut bag = bag(5, 3, 3);
    let intent = bag.intent;
    bag.invoke("focusIntent", json!({ "intentId": intent.to_string() }));
    peer_current(&mut bag, 0);

    bag.invoke("intentSequenceQueue", queue_args(&bag, 4, "front"));

    let order = sequence_ids(&mut bag, intent);
    assert_eq!(order[..2], [bag.mixes[0].to_string(), bag.mixes[4].to_string()]);
}

#[test]
fn queue_front_stays_absolute_front_on_an_intent_that_only_lists_the_current() {
    // Another Intent is playing the Current: inserting after it here would bury the Release.
    let mut bag = bag(5, 3, 3);
    let other = second_intent(&mut bag, &[1, 0]);
    bag.begin(bag.mixes[0]);
    bag.invoke("focusIntent", json!({ "intentId": other.to_string() }));

    bag.invoke("intentSequenceQueue", queue_onto(&bag, other, 4, "front"));

    let order = sequence_ids(&mut bag, other);
    assert_eq!(order, [4, 1, 0].map(|n| bag.mixes[n].to_string()));
}

#[test]
fn queue_refuses_a_peer_published_current_without_local_transport() {
    let mut bag = bag(5, 3, 3);
    peer_current(&mut bag, 0);
    let before = bag.event_types().len();

    let reason = bag.refuses("intentSequenceQueue", queue_args(&bag, 0, "back"));

    assert!(reason.contains("currently playing"), "{reason}");
    assert_eq!(bag.event_types().len(), before);
}
