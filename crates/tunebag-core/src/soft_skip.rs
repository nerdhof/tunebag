//! **Soft Skip** target (ADR-0020): where the first Skip seeks within the Release. A pure
//! choice over the Release, the live playhead and the stale bookmark; the Shell owns the arm
//! window and the decode seek.

use crate::projection::Mix;
use crate::release_cache::{is_album, track_start};

/// "Early in playback": before this a stale bookmark is the target.
const EARLY_SECONDS: f64 = 10.0;
/// Forward step on a Mix / last Album track while it stays before the Release end.
const FORWARD_SECONDS: f64 = 300.0;
/// A position this close ahead of the playhead counts as already reached.
const REACHED_SECONDS: f64 = 0.05;

/// Release-timeline seconds to seek to, or `None` when no soft seek remains (hard Skip).
///
/// `bookmark` is [`crate::catalog_query::CatalogQuery::bookmark_seconds`], which already
/// drops positions under the 1 s floor. Order: that bookmark while early and still ahead,
/// else the next Album track, else +5 minutes.
pub(crate) fn soft_skip_target(mix: &Mix, playhead: f64, bookmark: Option<f64>) -> Option<f64> {
    let ahead = |seconds: &f64| *seconds > playhead + REACHED_SECONDS;
    if playhead < EARLY_SECONDS {
        if let Some(bookmark) = bookmark.filter(ahead) {
            return Some(bookmark);
        }
    }
    if is_album(mix) {
        if let Some(start) = (1..mix.tracks.len()).map(|i| track_start(mix, i)).find(ahead) {
            return Some(start);
        }
    }
    let forward = playhead + FORWARD_SECONDS;
    (forward < mix.duration_seconds as f64).then_some(forward)
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn release(duration_seconds: i64, track_seconds: &[i64]) -> Mix {
        let tracks: Vec<_> = track_seconds
            .iter()
            .enumerate()
            .map(|(i, seconds)| {
                json!({
                    "platform_id": format!("t{i}"),
                    "title": format!("Track {i}"),
                    "url": "https://example.com/t",
                    "duration_seconds": seconds,
                })
            })
            .collect();
        serde_json::from_value(json!({
            "id": "00000000-0000-0000-0000-00000000002a",
            "artist_id": "00000000-0000-0000-0000-00000000002a",
            "platform": "soundcloud",
            "platform_id": "p",
            "title": "release",
            "url": "https://example.com/release",
            "duration_seconds": duration_seconds,
            "kind": if tracks.is_empty() { "mix" } else { "album" },
            "tracks": tracks,
            "added_at": "2026-01-01T00:00:00",
        }))
        .unwrap()
    }

    #[test]
    fn an_early_playhead_goes_to_a_bookmark_that_is_still_ahead() {
        let mix = release(3600, &[]);

        assert_eq!(soft_skip_target(&mix, 0.0, Some(1.0)), Some(1.0));
        assert_eq!(soft_skip_target(&mix, 9.9, Some(42.0)), Some(42.0));
        assert_eq!(soft_skip_target(&mix, 10.0, Some(42.0)), Some(310.0));
        assert_eq!(soft_skip_target(&mix, 5.0, Some(5.0)), Some(305.0));
        assert_eq!(soft_skip_target(&mix, 5.0, Some(4.9)), Some(305.0));
    }

    #[test]
    fn an_album_goes_to_the_next_track_start() {
        let album = release(1200, &[60, 90, 1050]);

        assert_eq!(soft_skip_target(&album, 0.0, None), Some(60.0));
        assert_eq!(soft_skip_target(&album, 59.0, None), Some(60.0));
        // Already on the boundary: the track after it.
        assert_eq!(soft_skip_target(&album, 60.0, None), Some(150.0));
        // Last track: +5 min while there is room.
        assert_eq!(soft_skip_target(&album, 150.0, None), Some(450.0));
        assert_eq!(soft_skip_target(&album, 900.0, None), None);
    }

    #[test]
    fn a_mix_goes_five_minutes_on_only_while_that_stays_before_the_end() {
        let mix = release(600, &[]);

        assert_eq!(soft_skip_target(&mix, 299.0, None), Some(599.0));
        assert_eq!(soft_skip_target(&mix, 300.0, None), None);
        assert_eq!(soft_skip_target(&release(0, &[]), 0.0, None), None);
    }
}
