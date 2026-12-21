//! Artist adhoc Intent: create/replace, Focus/Play cleanup, play vs Focus-only.

mod common;

use common::*;
use serde_json::{json, Value};
use uuid::Uuid;

fn snapshot(bag: &Bag) -> Value {
    let conn = rusqlite::Connection::open(bag.session.data_dir.join("tunebag.sqlite")).unwrap();
    let blob: Vec<u8> =
        conn.query_row("SELECT blob FROM catalog_snapshot WHERE id = 1", [], |r| r.get(0)).unwrap();
    serde_json::from_slice(&blob).unwrap()
}

fn mesh(bag: &Bag) -> (Value, Value, Value) {
    let s = snapshot(bag);
    (s["focused_intent_id"].clone(), s["current_release_id"].clone(), s["listening_mode"].clone())
}

fn s(id: Uuid) -> Value {
    json!(id.to_string())
}

fn adhoc_ids(bag: &mut Bag) -> Vec<String> {
    bag.invoke("intentsSnapshot", json!({}))["intents"]
        .as_array()
        .unwrap()
        .iter()
        .filter(|i| i["adhoc"] == json!(true))
        .map(|i| i["id"].as_str().unwrap().to_string())
        .collect()
}

#[test]
fn artist_adhoc_creates_filtered_intent_with_sequence() {
    let mut bag = bag(3, 3, 1);
    let created = bag.invoke(
        "artistAdhocIntent",
        json!({ "artistId": bag.artist.to_string() }),
    );
    assert_eq!(created["ok"], json!(true));
    assert_eq!(created["hasLocal"], json!(true));
    let intent_id = created["intentId"].as_str().unwrap().to_string();

    let intents = bag.invoke("intentsSnapshot", json!({}))["intents"]
        .as_array()
        .unwrap()
        .clone();
    let row = intents
        .iter()
        .find(|i| i["id"] == json!(intent_id))
        .expect("adhoc in snapshot");
    assert_eq!(row["adhoc"], json!(true));
    assert_eq!(row["name"], json!("DJ One"));
    assert_eq!(row["artist_ids"], json!([bag.artist.to_string()]));

    let sequence = bag.invoke("intentSequence", json!({ "intentId": intent_id }));
    let entries = sequence["entries"].as_array().unwrap();
    assert!(!entries.is_empty());
}

#[test]
fn artist_adhoc_without_local_reports_has_local_false() {
    let mut bag = bag(2, 2, 0);
    let created = bag.invoke(
        "artistAdhocIntent",
        json!({ "artistId": bag.artist.to_string() }),
    );
    assert_eq!(created["hasLocal"], json!(false));
}

#[test]
fn second_artist_adhoc_replaces_the_first() {
    let mut bag = bag(2, 2, 1);
    let first = bag.invoke(
        "artistAdhocIntent",
        json!({ "artistId": bag.artist.to_string() }),
    )["intentId"]
        .as_str()
        .unwrap()
        .to_string();

    // Second artist in Catalog.
    let artist2 = uuid();
    bag.session
        .append_local(
            tunebag_core::EventType::ArtistAdded,
            json!({
                "id": artist2.to_string(),
                "platform": "soundcloud",
                "platform_id": "artist-2",
                "name": "DJ Two",
                "url": "https://example.com/dj-two",
            }),
        )
        .unwrap();
    let mix2 = uuid();
    bag.session
        .append_local(
            tunebag_core::EventType::MixAdded,
            json!({
                "id": mix2.to_string(),
                "artist_id": artist2.to_string(),
                "platform": "soundcloud",
                "platform_id": "mix-other",
                "title": "Other",
                "url": "https://example.com/other",
                "duration_seconds": MIX_SECONDS,
            }),
        )
        .unwrap();

    let second = bag.invoke(
        "artistAdhocIntent",
        json!({ "artistId": artist2.to_string() }),
    )["intentId"]
        .as_str()
        .unwrap()
        .to_string();
    assert_ne!(first, second);
    assert_eq!(adhoc_ids(&mut bag), vec![second]);
}

#[test]
fn focus_another_intent_deletes_adhoc() {
    let mut bag = bag(2, 2, 1);
    let adhoc = bag.invoke(
        "artistAdhocIntent",
        json!({ "artistId": bag.artist.to_string() }),
    )["intentId"]
        .as_str()
        .unwrap()
        .to_string();
    bag.invoke("focusIntent", json!({ "intentId": adhoc }));
    assert_eq!(adhoc_ids(&mut bag), vec![adhoc.clone()]);

    bag.invoke(
        "focusIntent",
        json!({ "intentId": bag.intent.to_string() }),
    );
    assert!(adhoc_ids(&mut bag).is_empty());
}

#[test]
fn play_intent_to_another_intent_deletes_adhoc() {
    let mut bag = bag(3, 3, 3);
    let adhoc = bag.invoke(
        "artistAdhocIntent",
        json!({ "artistId": bag.artist.to_string() }),
    )["intentId"]
        .as_str()
        .unwrap()
        .to_string();
    bag.invoke("focusIntent", json!({ "intentId": adhoc }));

    bag.invoke(
        "playIntent",
        json!({ "intentId": bag.intent.to_string() }),
    );
    assert!(adhoc_ids(&mut bag).is_empty());
    assert_eq!(mesh(&bag).0, s(bag.intent));
}

#[test]
fn focus_adhoc_alone_leaves_current_and_mode() {
    let mut bag = bag(3, 3, 3);
    bag.begin(bag.mixes[0]);
    let before = mesh(&bag);

    let adhoc = bag.invoke(
        "artistAdhocIntent",
        json!({ "artistId": bag.artist.to_string() }),
    )["intentId"]
        .as_str()
        .unwrap()
        .to_string();
    bag.invoke("focusIntent", json!({ "intentId": adhoc }));

    let after = mesh(&bag);
    assert_eq!(after.0, json!(adhoc));
    assert_eq!((&after.1, &after.2), (&before.1, &before.2));
}

#[test]
fn intent_update_clears_adhoc_so_focus_keeps_it() {
    let mut bag = bag(2, 2, 1);
    let adhoc = bag.invoke(
        "artistAdhocIntent",
        json!({ "artistId": bag.artist.to_string() }),
    )["intentId"]
        .as_str()
        .unwrap()
        .to_string();
    bag.invoke("focusIntent", json!({ "intentId": adhoc }));
    bag.invoke(
        "intentUpdate",
        json!({ "intentId": adhoc, "adhoc": false }),
    );
    let snap = bag.invoke("intentsSnapshot", json!({}));
    let row = snap["intents"]
        .as_array()
        .unwrap()
        .iter()
        .find(|i| i["id"] == json!(adhoc))
        .unwrap();
    assert_eq!(row["adhoc"], json!(false));

    bag.invoke(
        "focusIntent",
        json!({ "intentId": bag.intent.to_string() }),
    );
    assert!(
        bag.invoke("intentsSnapshot", json!({}))["intents"]
            .as_array()
            .unwrap()
            .iter()
            .any(|i| i["id"] == json!(adhoc)),
        "kept Intent must survive Focus leave",
    );
}

#[test]
fn play_intent_on_adhoc_with_local_file_plays() {
    let mut bag = bag(3, 3, 1);
    let adhoc = bag.invoke(
        "artistAdhocIntent",
        json!({ "artistId": bag.artist.to_string() }),
    )["intentId"]
        .as_str()
        .unwrap()
        .to_string();

    let played = bag.invoke("playIntent", json!({ "intentId": adhoc }));
    assert_eq!(played["playing"], json!(true));
    assert_eq!(played["intentId"], json!(adhoc));
    assert_eq!(mesh(&bag).2, json!("playing"));
    assert_eq!(adhoc_ids(&mut bag), vec![adhoc]);
}

#[test]
fn mix_matching_intents_includes_artist_adhoc_for_same_artist_only() {
    let mut bag = bag(2, 2, 1);
    let adhoc = bag.invoke(
        "artistAdhocIntent",
        json!({ "artistId": bag.artist.to_string() }),
    )["intentId"]
        .as_str()
        .unwrap()
        .to_string();

    let same = bag.invoke(
        "mixMatchingIntents",
        json!({ "mixId": bag.mixes[0].to_string() }),
    );
    let same_ids: Vec<&str> = same["intents"]
        .as_array()
        .unwrap()
        .iter()
        .map(|i| i["id"].as_str().unwrap())
        .collect();
    assert!(
        same_ids.contains(&adhoc.as_str()),
        "adhoc must match same-artist Release: {same}"
    );

    let artist2 = uuid();
    bag.session
        .append_local(
            tunebag_core::EventType::ArtistAdded,
            json!({
                "id": artist2.to_string(),
                "platform": "soundcloud",
                "platform_id": "artist-2",
                "name": "DJ Two",
                "url": "https://example.com/dj-two",
            }),
        )
        .unwrap();
    let mix2 = uuid();
    bag.session
        .append_local(
            tunebag_core::EventType::MixAdded,
            json!({
                "id": mix2.to_string(),
                "artist_id": artist2.to_string(),
                "platform": "soundcloud",
                "platform_id": "mix-other",
                "title": "Other",
                "url": "https://example.com/other",
                "duration_seconds": MIX_SECONDS,
            }),
        )
        .unwrap();

    let other = bag.invoke(
        "mixMatchingIntents",
        json!({ "mixId": mix2.to_string() }),
    );
    let other_ids: Vec<&str> = other["intents"]
        .as_array()
        .unwrap()
        .iter()
        .map(|i| i["id"].as_str().unwrap())
        .collect();
    assert!(
        !other_ids.contains(&adhoc.as_str()),
        "adhoc must not match other-artist Release: {other}"
    );
}
