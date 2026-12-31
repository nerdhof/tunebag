//! Fill pass end prunes the Cache "Other" group (Python `test_fill_caches_prunes_other`).

mod common;

use serde_json::json;
use uuid::Uuid;

use common::{bag, wait_fill_idle, write_blob};

fn group_names(snap: &serde_json::Value) -> Vec<String> {
    snap["groups"]
        .as_array()
        .unwrap()
        .iter()
        .map(|g| g["name"].as_str().unwrap().to_string())
        .collect()
}

fn group_mix_ids(snap: &serde_json::Value, name: &str) -> Vec<Uuid> {
    snap["groups"]
        .as_array()
        .unwrap()
        .iter()
        .find(|g| g["name"] == name)
        .map(|g| {
            g["mixes"]
                .as_array()
                .unwrap()
                .iter()
                .map(|m| Uuid::parse_str(m["id"].as_str().unwrap()).unwrap())
                .collect()
        })
        .unwrap_or_default()
}

/// The pass-end prune runs on the fill thread and still sees this Device's keep set.
#[test]
fn fill_pass_keeps_the_playing_release_and_the_previous_file_cushion() {
    let mut bag = bag(3, 3, 3);
    let [left, playing, idle] = [bag.mixes[0], bag.mixes[1], bag.mixes[2]];
    let file = |bag: &common::Bag, mix: Uuid| bag.dir.path().join("blobs").join(mix.to_string()).exists();
    bag.begin(left);
    bag.begin(playing);
    // Nothing is assigned here any more, and no verb prunes for it: only the pass does.
    let assignment = json!({
        "intent_id": bag.intent.to_string(),
        "device_id": bag.session.device_id,
        "mix_ids": [],
        "budget_seconds": 0,
    });
    bag.session.append_local(tunebag_core::EventType::AssignmentSet, assignment).unwrap();

    bag.invoke("requestFill", json!({}));
    wait_fill_idle(&mut bag.session);
    assert!(file(&bag, playing), "the playing File stays");
    assert!(file(&bag, left), "the previous-File cushion stays");
    assert!(!file(&bag, idle), "an unassigned File goes");

    bag.session.advance_clock_seconds(301);
    bag.invoke("requestFill", json!({}));
    wait_fill_idle(&mut bag.session);
    assert!(file(&bag, playing), "the playing File stays");
    assert!(!file(&bag, left), "the cushion lapsed");
}

#[test]
fn fill_pass_prunes_unassigned_other_files() {
    // One assigned local File + one orphan local File → Other group, then fill clears Other.
    let mut bag = bag(1, 1, 1);
    let assigned = bag.mixes[0];
    let orphan = common::uuid();
    bag.session
        .append_local(
            tunebag_core::EventType::MixAdded,
            json!({
                "id": orphan.to_string(),
                "artist_id": bag.artist.to_string(),
                "platform": "soundcloud",
                "platform_id": "orphan",
                "title": "Orphan",
                "url": "https://example.com/orphan",
                "duration_seconds": 60,
            }),
        )
        .unwrap();
    write_blob(bag.dir.path(), orphan);

    let before = bag.invoke("cacheSnapshot", json!({}));
    assert!(
        group_names(&before).iter().any(|n| n == "Other"),
        "expected Other before fill: {before}"
    );
    assert_eq!(group_mix_ids(&before, "Other"), vec![orphan]);

    bag.invoke("requestFill", json!({}));
    wait_fill_idle(&mut bag.session);

    let after = bag.invoke("cacheSnapshot", json!({}));
    assert!(
        !group_names(&after).iter().any(|n| n == "Other"),
        "Other should be pruned after fill: {after}"
    );
    let kept: Vec<Uuid> = after["groups"]
        .as_array()
        .unwrap()
        .iter()
        .flat_map(|g| g["mixes"].as_array().unwrap())
        .map(|m| Uuid::parse_str(m["id"].as_str().unwrap()).unwrap())
        .collect();
    assert!(kept.contains(&assigned), "assigned File must stay: {after}");
    assert!(!kept.contains(&orphan), "orphan File must go: {after}");
    assert!(!bag.dir.path().join("blobs").join(orphan.to_string()).exists());
}
