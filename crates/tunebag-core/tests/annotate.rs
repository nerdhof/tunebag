//! Annotate verbs at the Device core API seam (`CoreSession::invoke`, the same call the C ABI
//! forwards): Rate, Tag add / remove, Reject, Un-reject and Drop. Observed through the
//! Events a Peer would pull (type counts) and through the snapshots the Shell reads
//! (`playerState`, `playlog`), never through Rust internals.

mod common;

use common::*;
use serde_json::json;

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

    // Confirm-click guard: rejecting again appends nothing.
    bag.invoke("mixReject", json!({ "mixId": rejected }));
    assert_eq!(bag.count_events("mix_rejected"), 1);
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

#[test]
fn reject_cancels_a_pending_skip_so_no_skipped_event_follows() {
    let mut bag = bag(4, 4, 4);
    bag.session.set_skip_delay_seconds(0);
    bag.begin(bag.mixes[0]);
    bag.invoke("skip", json!({ "intentId": bag.intent.to_string() }));

    bag.invoke("mixReject", json!({ "mixId": bag.mixes[0].to_string() }));
    let committed = bag.invoke("commitPendingSkips", json!({}));

    assert_eq!(committed, json!({ "mixIds": [] }));
    assert_eq!(bag.count_events("skipped"), 0);
}

#[test]
fn unreject_appends_one_event_rebuilds_and_ignores_a_repeat() {
    let mut bag = bag(4, 3, 3);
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
    let mut bag = bag(4, 3, 3);
    let mix = bag.mixes[1].to_string();
    bag.invoke("mixReject", json!({ "mixId": mix }));
    bag.session.advance_clock_seconds(301);

    bag.invoke("mixUnreject", json!({ "mixId": mix }));

    assert!(!blob(&bag, 1).exists());
    assert_eq!(bag.count_events("mix_unrejected"), 1);
}
