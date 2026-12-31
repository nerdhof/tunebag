//! Catalog query view: read-only lookups over `CatalogState`. Verbs share its refusal wording
//! for unknown entities instead of indexing the projection maps themselves. The fold that
//! builds the state stays in `projection`.

use uuid::Uuid;

use crate::catalog::{CoreError, Result};
use crate::event::Stamp;
use crate::playback::Listen;
use crate::projection::{Artist, CatalogState, Intent, Mix, Sequence};

/// Auto-resume only when the stored Playhead is this young; older positions become a bookmark.
const PLAYHEAD_RESUME_MAX_AGE_SECONDS: i64 = 600;

/// Below this, a Playhead is noise (Stop / decode start), not a resume or bookmark target.
pub(crate) const PLAYHEAD_RESUMABLE_MIN_SECONDS: f64 = 1.0;

#[derive(Clone, Copy)]
pub(crate) struct CatalogQuery<'a> {
    state: &'a CatalogState,
}

impl<'a> CatalogQuery<'a> {
    pub(crate) fn new(state: &'a CatalogState) -> Self {
        Self { state }
    }

    pub(crate) fn intent(self, id: Uuid) -> Result<&'a Intent> {
        found(self.state.intents.get(&id), "unknown intent", id)
    }

    /// A Release. The wording stays `unknown mix` on the wire.
    pub(crate) fn mix(self, id: Uuid) -> Result<&'a Mix> {
        found(self.state.mixes.get(&id), "unknown mix", id)
    }

    pub(crate) fn artist(self, id: Uuid) -> Result<&'a Artist> {
        found(self.state.artists.get(&id), "unknown artist", id)
    }

    /// The Intent's Sequence. Does not check that the Intent exists.
    pub(crate) fn sequence(self, intent_id: Uuid) -> Result<&'a Sequence> {
        found(self.state.sequences.get(&intent_id), "sequence not found for intent", intent_id)
    }

    /// Intent that lists `mix_id` in its Sequence: prefer a head match (Focused first), else
    /// the Focused Intent if it lists it, else any Intent that lists it.
    pub(crate) fn intent_listing_mix(self, mix_id: Uuid) -> Option<Uuid> {
        let sequences = &self.state.sequences;
        let lists = |id: Uuid| {
            sequences.get(&id).is_some_and(|s| s.entries.iter().any(|e| e.mix_id == mix_id))
        };
        let head_is = |id: Uuid| {
            sequences.get(&id).and_then(|s| s.entries.first()).is_some_and(|e| e.mix_id == mix_id)
        };
        let focused = self.state.focused_intent_id;
        focused
            .filter(|&id| head_is(id))
            .or_else(|| sequences.keys().copied().find(|&id| head_is(id)))
            .or_else(|| focused.filter(|&id| lists(id)))
            .or_else(|| sequences.keys().copied().find(|&id| lists(id)))
    }

    /// Stored Playhead at any age (a paused Release holds it), else `0`. Positions at or past
    /// the Release duration restart at `0`.
    pub(crate) fn held_position_seconds(self, mix_id: Uuid) -> f64 {
        let Some(head) = self.state.playheads.get(&mix_id) else {
            return 0.0;
        };
        let pos = head.position_seconds;
        if self.is_past_end(mix_id, pos) {
            return 0.0;
        }
        pos
    }

    /// Transport start for a Release: [`Self::held_position_seconds`] when the Playhead is
    /// younger than [`PLAYHEAD_RESUME_MAX_AGE_SECONDS`], else `0` (caller may still expose the
    /// raw head as a bookmark).
    pub(crate) fn resume_position_seconds(self, mix_id: Uuid, now: Stamp) -> f64 {
        let Some(head) = self.state.playheads.get(&mix_id) else {
            return 0.0;
        };
        let pos = self.held_position_seconds(mix_id);
        // Near-zero is not a resume target (decode noise / Stop).
        if pos < PLAYHEAD_RESUMABLE_MIN_SECONDS {
            return 0.0;
        }
        if now.seconds_since(&head.updated_at) > PLAYHEAD_RESUME_MAX_AGE_SECONDS as f64 {
            return 0.0;
        }
        pos
    }

    /// Stale Playhead kept for soft-Skip / seekbar bookmark when auto-resume did not apply.
    pub(crate) fn bookmark_seconds(self, mix_id: Uuid, now: Stamp) -> Option<f64> {
        let head = self.state.playheads.get(&mix_id)?;
        let pos = head.position_seconds;
        // Near-zero is not shown as a bookmark on the seekbar.
        if pos < PLAYHEAD_RESUMABLE_MIN_SECONDS || self.is_past_end(mix_id, pos) {
            return None;
        }
        if now.seconds_since(&head.updated_at) <= PLAYHEAD_RESUME_MAX_AGE_SECONDS as f64 {
            return None;
        }
        Some(pos)
    }

    /// `false` for an unknown Release or one without a duration.
    fn is_past_end(self, mix_id: Uuid, position: f64) -> bool {
        let duration = self
            .state
            .mixes
            .get(&mix_id)
            .map_or(0.0, |m| m.duration_seconds as f64);
        duration > 0.0 && position >= duration
    }
}

impl Listen<'_> {
    /// The view over the Catalog this verb holds the Journal for.
    pub(crate) fn query(&self) -> CatalogQuery<'_> {
        CatalogQuery::new(self.j.state())
    }
}

fn found<'a, T>(value: Option<&'a T>, refusal: &str, id: Uuid) -> Result<&'a T> {
    value.ok_or_else(|| CoreError::Refused(format!("{refusal} {id}")))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::projection::{Playhead, SequenceEntry};

    const ID: &str = "00000000-0000-0000-0000-00000000002a";

    fn id() -> Uuid {
        Uuid::from_u128(0x2a)
    }

    fn at(time: &str) -> Stamp {
        Stamp::parse(&format!("2026-01-01T{time}")).unwrap()
    }

    /// One hour-long Release whose Playhead was written at 12:00:00.
    fn with_playhead(position_seconds: f64) -> CatalogState {
        let mix: Mix = serde_json::from_value(serde_json::json!({
            "id": ID,
            "artist_id": ID,
            "platform": "soundcloud",
            "platform_id": "p",
            "title": "mix",
            "url": "https://example.com/mix",
            "duration_seconds": 3600,
            "kind": "mix",
            "added_at": "2026-01-01T00:00:00",
        }))
        .unwrap();
        let mut state = CatalogState::default();
        state.mixes.insert(id(), mix);
        state.playheads.insert(
            id(),
            Playhead { mix_id: id(), device_id: id(), position_seconds, updated_at: at("12:00:00") },
        );
        state
    }

    #[test]
    fn a_young_playhead_is_resumed_and_an_old_one_becomes_a_bookmark() {
        let state = with_playhead(90.0);
        let query = CatalogQuery::new(&state);

        assert_eq!(query.resume_position_seconds(id(), at("12:10:00")), 90.0);
        assert_eq!(query.bookmark_seconds(id(), at("12:10:00")), None);

        assert_eq!(query.resume_position_seconds(id(), at("12:10:01")), 0.0);
        assert_eq!(query.bookmark_seconds(id(), at("12:10:01")), Some(90.0));
        assert_eq!(query.held_position_seconds(id()), 90.0);
    }

    #[test]
    fn a_playhead_at_the_release_end_restarts_at_zero() {
        let state = with_playhead(3600.0);
        let query = CatalogQuery::new(&state);

        assert_eq!(query.held_position_seconds(id()), 0.0);
        assert_eq!(query.resume_position_seconds(id(), at("12:00:00")), 0.0);
        assert_eq!(query.bookmark_seconds(id(), at("13:00:00")), None);
    }

    #[test]
    fn a_near_zero_playhead_is_held_but_neither_resumed_nor_bookmarked() {
        let state = with_playhead(0.5);
        let query = CatalogQuery::new(&state);

        assert_eq!(query.held_position_seconds(id()), 0.5);
        assert_eq!(query.resume_position_seconds(id(), at("12:00:00")), 0.0);
        assert_eq!(query.bookmark_seconds(id(), at("13:00:00")), None);
    }

    #[test]
    fn a_release_without_playhead_starts_at_zero() {
        let state = CatalogState::default();
        let query = CatalogQuery::new(&state);

        assert_eq!(query.held_position_seconds(id()), 0.0);
        assert_eq!(query.resume_position_seconds(id(), at("12:00:00")), 0.0);
        assert_eq!(query.bookmark_seconds(id(), at("12:00:00")), None);
    }

    #[test]
    fn the_intent_listing_a_release_prefers_a_head_then_the_focused_intent() {
        let [first, focused, release, other] = [1, 2, 3, 4].map(Uuid::from_u128);
        let sequence = |intent_id: Uuid, mix_ids: &[Uuid]| Sequence {
            intent_id,
            entries: mix_ids
                .iter()
                .enumerate()
                .map(|(position, &mix_id)| SequenceEntry {
                    mix_id,
                    position: position as i64,
                    bucket: "unrated".into(),
                })
                .collect(),
            built_at: at("12:00:00"),
        };
        let listing = |first_queue: &[Uuid], focused_queue: &[Uuid]| {
            let mut state = CatalogState { focused_intent_id: Some(focused), ..CatalogState::default() };
            state.sequences.insert(first, sequence(first, first_queue));
            state.sequences.insert(focused, sequence(focused, focused_queue));
            CatalogQuery::new(&state).intent_listing_mix(release)
        };

        assert_eq!(listing(&[release], &[release]), Some(focused));
        assert_eq!(listing(&[release], &[other, release]), Some(first));
        assert_eq!(listing(&[other, release], &[other, release]), Some(focused));
        assert_eq!(listing(&[other, release], &[other]), Some(first));
        assert_eq!(listing(&[other], &[other]), None);
    }

    #[test]
    fn unknown_entities_are_refused_with_the_wire_wording() {
        let state = CatalogState::default();
        let query = CatalogQuery::new(&state);

        let refusals = [
            (query.intent(id()).map(drop), format!("unknown intent {ID}")),
            (query.mix(id()).map(drop), format!("unknown mix {ID}")),
            (query.artist(id()).map(drop), format!("unknown artist {ID}")),
            (query.sequence(id()).map(drop), format!("sequence not found for intent {ID}")),
        ];

        for (result, wording) in refusals {
            match result {
                Err(CoreError::Refused(message)) => assert_eq!(message, wording),
                other => panic!("expected refusal {wording:?}, got {other:?}"),
            }
        }
    }
}
