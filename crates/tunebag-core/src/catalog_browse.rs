//! Catalog browse snapshots for the Flutter Catalog tab (`mixesSnapshot` /
//! `artistsSnapshot`). Mirrors Python `device_core_dto.mix_row` /
//! `artists_snapshot` with raw titles (no `display_title`).

use std::collections::HashMap;

use serde_json::{json, Value};
use uuid::Uuid;

use crate::projection::{Artist, CatalogState, Mix};
use crate::release_cache::ReleaseCache;

fn has_cover(cache: &ReleaseCache, mix: &Mix) -> bool {
    cache.has_cover(mix.id)
        || mix
            .cover_url
            .as_deref()
            .is_some_and(|u| !u.is_empty())
}

/// One Release row for `mixesSnapshot` (Python `mix_row`).
pub(crate) fn mix_row(mix: &Mix, artist: Option<&Artist>, has_cover: bool) -> Value {
    let artist_name = artist.map_or("Unknown", |a| a.name.as_str());
    json!({
        "id": mix.id.to_string(),
        "artist_id": mix.artist_id.to_string(),
        "artist": artist_name,
        "artist_url": artist.map(|a| a.url.clone()),
        "platform": mix.platform,
        "title": mix.title,
        "url": mix.url,
        "duration_seconds": mix.duration_seconds,
        "size_bytes": mix.size_bytes,
        "release_year": mix.release_year,
        "tags": mix.tags,
        "stars": mix.stars,
        "played": mix.played,
        "skipped": mix.skipped,
        "rejected": mix.rejected,
        "rejected_at": mix.rejected_at.map(|at| at.isoformat()),
        "last_heard_at": mix.last_heard_at.map(|at| at.isoformat()),
        "has_cover": has_cover,
    })
}

/// Popularity-sorted tag names from the projected `available_tags` map.
pub(crate) fn available_tag_names(state: &CatalogState) -> Vec<&str> {
    let mut names: Vec<&str> = state.available_tags.keys().map(String::as_str).collect();
    names.sort_by(|a, b| {
        state
            .available_tags
            .get(*b)
            .cmp(&state.available_tags.get(*a))
            .then_with(|| a.cmp(b))
    });
    names
}

/// Python `DeviceCoreApi.mixes_snapshot` body (read-only; Soft→Hard deletes are not on this path).
pub(crate) fn mixes_snapshot(state: &CatalogState, cache: &ReleaseCache) -> Value {
    let mixes: Vec<Value> = state
        .mixes
        .values()
        .map(|mix| {
            let artist = state.artists.get(&mix.artist_id);
            mix_row(mix, artist, has_cover(cache, mix))
        })
        .collect();
    json!({
        "mixes": mixes,
        "available_tags": available_tag_names(state),
    })
}

/// Python `device_core_dto.artists_snapshot`. One pass over mixes for per-artist counts.
pub(crate) fn artists_snapshot(state: &CatalogState, cache: &ReleaseCache) -> Value {
    let mut mix_counts: HashMap<Uuid, (usize, usize)> = HashMap::new();
    for mix in state.mixes.values() {
        let entry = mix_counts.entry(mix.artist_id).or_insert((0, 0));
        entry.0 += 1;
        if mix.rejected {
            entry.1 += 1;
        }
    }
    let artists: Vec<Value> = state
        .artists
        .values()
        .map(|artist| {
            let (mixes, rejected_mixes) = mix_counts.get(&artist.id).copied().unwrap_or((0, 0));
            let has_image = cache.has_cover(artist.id)
                || artist
                    .image_url
                    .as_deref()
                    .is_some_and(|u| !u.is_empty());
            json!({
                "id": artist.id.to_string(),
                "name": artist.name,
                "url": artist.url,
                "platform": artist.platform,
                "mixes": mixes,
                "rejected_mixes": rejected_mixes,
                "has_image": has_image,
            })
        })
        .collect();
    json!({ "artists": artists })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::event::Stamp;
    use crate::projection::CatalogState;
    use tempfile::tempdir;
    use uuid::Uuid;

    fn stamp() -> Stamp {
        Stamp::parse("2026-01-01T00:00:00Z").unwrap()
    }

    fn sample_state() -> (CatalogState, Uuid, Uuid) {
        let artist_id = Uuid::new_v4();
        let mix_id = Uuid::new_v4();
        let mut state = CatalogState::default();
        state.artists.insert(
            artist_id,
            Artist {
                id: artist_id,
                platform: "soundcloud".into(),
                platform_id: "a1".into(),
                name: "DJ One".into(),
                url: "https://example.com/dj-one".into(),
                image_url: None,
                added_at: stamp(),
            },
        );
        state.mixes.insert(
            mix_id,
            Mix {
                id: mix_id,
                artist_id,
                platform: "soundcloud".into(),
                platform_id: "m1".into(),
                title: "Set 0".into(),
                url: "https://example.com/0".into(),
                duration_seconds: 100,
                size_bytes: Some(42),
                cover_url: Some("https://example.com/cover.jpg".into()),
                release_year: Some(2024),
                kind: "mix".into(),
                tracks: vec![],
                tags: vec!["deep".into()],
                stars: Some(4),
                rejected: false,
                rejected_at: None,
                played: true,
                skipped: false,
                last_heard_at: Some(stamp()),
                added_at: stamp(),
            },
        );
        (state, artist_id, mix_id)
    }

    #[test]
    fn mixes_snapshot_emits_mix_row_fields() {
        let dir = tempdir().unwrap();
        let cache = ReleaseCache::new(dir.path());
        let (state, artist_id, mix_id) = sample_state();
        let snap = mixes_snapshot(&state, &cache);
        let mixes = snap["mixes"].as_array().unwrap();
        assert_eq!(mixes.len(), 1);
        let row = &mixes[0];
        assert_eq!(row["id"], mix_id.to_string());
        assert_eq!(row["artist_id"], artist_id.to_string());
        assert_eq!(row["artist"], "DJ One");
        assert_eq!(row["title"], "Set 0");
        assert_eq!(row["stars"], 4);
        assert_eq!(row["tags"], json!(["deep"]));
        assert_eq!(row["has_cover"], true); // Catalog cover_url
        assert_eq!(row["played"], true);
        assert_eq!(row["duration_seconds"], 100);
    }

    #[test]
    fn artists_snapshot_counts_mixes_and_rejects() {
        let (mut state, artist_id, _) = sample_state();
        let rejected_id = Uuid::new_v4();
        state.mixes.insert(
            rejected_id,
            Mix {
                id: rejected_id,
                artist_id,
                platform: "soundcloud".into(),
                platform_id: "m2".into(),
                title: "Rejected".into(),
                url: "https://example.com/1".into(),
                duration_seconds: 50,
                size_bytes: None,
                cover_url: None,
                release_year: None,
                kind: "mix".into(),
                tracks: vec![],
                tags: vec![],
                stars: None,
                rejected: true,
                rejected_at: Some(stamp()),
                played: false,
                skipped: false,
                last_heard_at: None,
                added_at: stamp(),
            },
        );
        let dir = tempdir().unwrap();
        let cache = ReleaseCache::new(dir.path());
        let snap = artists_snapshot(&state, &cache);
        let artists = snap["artists"].as_array().unwrap();
        assert_eq!(artists.len(), 1);
        assert_eq!(artists[0]["id"], artist_id.to_string());
        assert_eq!(artists[0]["mixes"], 2);
        assert_eq!(artists[0]["rejected_mixes"], 1);
        assert_eq!(artists[0]["name"], "DJ One");
        assert_eq!(artists[0]["has_image"], false);
    }
}
