//! `mixesSnapshot` / `artistsSnapshot` on an Event-seeded bag (Catalog tab reads).

mod common;

use serde_json::json;

#[test]
fn mixes_snapshot_lists_seeded_releases() {
    let mut bag = common::bag(3, 2, 1);
    let snap = bag.invoke("mixesSnapshot", json!({}));
    let mixes = snap["mixes"].as_array().expect("mixes array");
    assert_eq!(mixes.len(), 3);

    let by_id: std::collections::HashMap<_, _> = mixes
        .iter()
        .map(|m| (m["id"].as_str().unwrap().to_string(), m))
        .collect();
    for (n, id) in bag.mixes.iter().enumerate() {
        let row = &by_id[&id.to_string()];
        assert_eq!(row["artist"], "DJ One");
        assert_eq!(row["artist_id"], bag.artist.to_string());
        assert_eq!(row["title"], format!("Set {n}"));
        assert_eq!(row["duration_seconds"], 100);
        assert_eq!(row["rejected"], false);
        assert!(row["tags"].is_array());
        assert!(row.get("has_cover").is_some());
        assert!(row.get("stars").is_some());
        assert!(row.get("platform").is_some());
    }
}

#[test]
fn artists_snapshot_lists_seeded_artist_with_counts() {
    let mut bag = common::bag(3, 2, 1);
    let snap = bag.invoke("artistsSnapshot", json!({}));
    let artists = snap["artists"].as_array().expect("artists array");
    assert_eq!(artists.len(), 1);
    let row = &artists[0];
    assert_eq!(row["id"], bag.artist.to_string());
    assert_eq!(row["name"], "DJ One");
    assert_eq!(row["url"], "https://example.com/dj-one");
    assert_eq!(row["platform"], "soundcloud");
    assert_eq!(row["mixes"], 3);
    assert_eq!(row["rejected_mixes"], 0);
}

#[test]
fn mixes_snapshot_reflects_reject_annotate() {
    let mut bag = common::bag(2, 1, 0);
    let mix = bag.mixes[0];
    bag.invoke(
        "mixReject",
        json!({ "mixId": mix.to_string() }),
    );
    let snap = bag.invoke("mixesSnapshot", json!({}));
    let row = snap["mixes"]
        .as_array()
        .unwrap()
        .iter()
        .find(|m| m["id"] == mix.to_string())
        .unwrap();
    assert_eq!(row["rejected"], true);
    assert!(row["rejected_at"].as_str().is_some());

    let artists = bag.invoke("artistsSnapshot", json!({}));
    assert_eq!(artists["artists"][0]["rejected_mixes"], 1);
}
