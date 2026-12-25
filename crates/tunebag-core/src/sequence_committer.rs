//! SequenceCommitter: the single owner of Drop (ADR-0010) and Queue (ADR-0012), end to end:
//! validate -> trim / place -> commit spine (fillup drafts, append, prune, `request_fill`).
//!
//! Every check runs before any Event, and there is no durable Drop or Queue Event: Peers see
//! only the resulting `SEQUENCE_BUILT` / Assignment Events. Draft math stays in `sequence`.
//! Callers hold the Journal for the whole verb (a [`Listen`]).

use std::collections::BTreeSet;

use serde_json::{json, Value};
use uuid::Uuid;

use crate::catalog::Result;
use crate::event::EventType;
use crate::playback::{refuse, Listen};
use crate::projection::SequenceEntry;
use crate::sequence;

pub(crate) struct SequenceCommitter<'a, 'l> {
    listen: &'a mut Listen<'l>,
}

impl<'l> Listen<'l> {
    pub(crate) fn sequence_committer(&mut self) -> SequenceCommitter<'_, 'l> {
        SequenceCommitter { listen: self }
    }
}

impl SequenceCommitter<'_, '_> {
    /// `intentSequenceDrop`: trim one Release from one Intent's Sequence, then fillup from the
    /// trimmed queue. The trimmed Release is excluded from **this** fillup's draw pool so Drop
    /// does not immediately re-append it; it stays Catalog-eligible for a later fillup or
    /// Regenerate. The mesh Current Release is refused (use Skip).
    pub(crate) fn drop_release(&mut self, intent_id: Uuid, mix_id: Uuid) -> Result<Value> {
        let trimmed: Vec<SequenceEntry> = {
            let state = self.listen.j.state();
            if !state.intents.contains_key(&intent_id) {
                return Err(refuse(format!("unknown intent {intent_id}")));
            }
            let current = state
                .sequences
                .get(&intent_id)
                .ok_or_else(|| refuse(format!("sequence not found for intent {intent_id}")))?;
            if !current.entries.iter().any(|e| e.mix_id == mix_id) {
                return Err(refuse(format!("mix {mix_id} is not in sequence for intent {intent_id}")));
            }
            if state.current_release_id == Some(mix_id) {
                return Err(refuse("cannot drop the currently playing Release"));
            }
            current.entries.iter().filter(|e| e.mix_id != mix_id).cloned().collect()
        };
        let _defer = self.listen.fill.defer_nudge();
        self.commit_fillup(intent_id, &trimmed, Some(&BTreeSet::from([mix_id])))?;
        Ok(self.reply(intent_id, mix_id))
    }

    /// `intentSequenceQueue`: place a Release at the front or back of one Intent's Sequence
    /// (move if already present), then fillup. Refuses the mesh Current Release on any Intent,
    /// and the Release this Device's transport holds for this Intent (use Skip).
    /// Sticky Played / Skipped are cleared first (`past_cleared`) so fillup keeps the place —
    /// otherwise surviving-entry trim drops them and Queue next on Playlog past is a no-op.
    pub(crate) fn queue_release(&mut self, intent_id: Uuid, mix_id: Uuid, position: &str) -> Result<Value> {
        if position != "front" && position != "back" {
            return Err(refuse("position must be 'front' or 'back'"));
        }
        let sticky = {
            let state = self.listen.j.state();
            let intent = state
                .intents
                .get(&intent_id)
                .ok_or_else(|| refuse(format!("unknown intent {intent_id}")))?;
            let mix = state
                .mixes
                .get(&mix_id)
                .ok_or_else(|| refuse(format!("unknown mix {mix_id}")))?;
            if mix.rejected {
                return Err(refuse("rejected Release cannot be queued"));
            }
            if !sequence::matches_filter(mix, intent) {
                return Err(refuse("Release does not match Intent filter"));
            }
            if !state.sequences.contains_key(&intent_id) {
                return Err(refuse(format!("sequence not found for intent {intent_id}")));
            }
            let local = self.listen.pb.current.filter(|_| self.listen.pb.intent_id == Some(intent_id));
            if state.current_release_id == Some(mix_id) || local == Some(mix_id) {
                return Err(refuse("cannot queue the currently playing Release"));
            }
            mix.played || mix.skipped
        };
        let _defer = self.listen.fill.defer_nudge();
        if sticky {
            self.listen.append(EventType::PastCleared, json!({ "mix_id": mix_id.to_string() }))?;
            // Just-retired cushion would demote this Release to Playlog past −1 even after
            // sticky clear; drop it so Queue next paints as upcoming.
            if self.listen.pb.previous_entry().is_some_and(|(id, _)| id == mix_id) {
                self.listen.pb.clear_previous();
            }
        }
        let placed = {
            let anchor = if position == "front" { self.current_held_by(intent_id) } else { None };
            let state = self.listen.j.state();
            let entries = &state.sequences[&intent_id].entries;
            sequence::place_in_sequence(entries, &state.mixes[&mix_id], position, anchor)
        };
        self.commit_fillup(intent_id, &placed, None)?;
        let mut reply = self.reply(intent_id, mix_id);
        reply["position"] = json!(position);
        Ok(reply)
    }

    /// The mesh Current Release if `intent_id` holds it. Current names no Intent, so the holder
    /// is the Intent this Device plays it from, else the Focused Intent.
    fn current_held_by(&self, intent_id: Uuid) -> Option<Uuid> {
        let state = self.listen.j.state();
        let current = state.current_release_id?;
        let playing_from = self.listen.pb.intent_id.filter(|_| self.listen.pb.current == Some(current));
        (playing_from.or(state.focused_intent_id) == Some(intent_id)).then_some(current)
    }

    /// The Drop / Queue commit spine: append fillup drafts for the trimmed or placed `queue`,
    /// prune unassigned Files, kick Cache fill.
    fn commit_fillup(
        &mut self,
        intent_id: Uuid,
        queue: &[SequenceEntry],
        exclude: Option<&BTreeSet<Uuid>>,
    ) -> Result<()> {
        let drafts = {
            let state = self.listen.j.state();
            sequence::fillup_drafts(state, &state.intents[&intent_id], Some(queue), exclude)
        };
        for (event_type, payload) in drafts {
            self.listen.append(event_type, payload)?;
        }
        self.listen.prune_unassigned_files();
        self.listen.request_fill();
        Ok(())
    }

    fn reply(&self, intent_id: Uuid, mix_id: Uuid) -> Value {
        let state = self.listen.j.state();
        let entries = state.sequences.get(&intent_id).map_or_else(Vec::new, |s| {
            s.entries
                .iter()
                .map(|e| json!({ "mix_id": e.mix_id.to_string(), "position": e.position, "bucket": e.bucket }))
                .collect()
        });
        json!({
            "ok": true,
            "intent_id": intent_id.to_string(),
            "mix_id": mix_id.to_string(),
            "entries": entries,
            "files": self.listen.cache.local_ids(&state.mixes).len(),
            "fill_in_progress": self.listen.fill.fill_in_progress(),
        })
    }
}
