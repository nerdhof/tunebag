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
