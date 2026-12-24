//! Annotate verbs: Rate, Tag add / remove, Reject, Un-reject, Drop and Queue (port of Python
//! `DeviceAgent.rate_mix` / `add_mix_tag` / `remove_mix_tag` / `reject_mix` / `un_reject_mix` /
//! `drop_from_sequence` / `queue_on_sequence`).
//!
//! Each verb appends the same Events Python does, so a Peer merges them with its own
//! (`MIX_RATED`, `MIX_TAG_ADDED` / `MIX_TAG_REMOVED`, `MIX_REJECTED` / `MIX_UNREJECTED`).
//! `MIX_TAGGED` (full tag set) is never emitted. Repeats that change nothing append nothing.
//! Section notices come from the Event -> section map the Journal applies on append.

use serde_json::{json, Value};
use uuid::Uuid;

use crate::catalog::Result;
use crate::event::EventType;
use crate::notice::{self, Section};
use crate::playback::{hard_rejected_ids, refuse, Listen};
use crate::projection::SequenceEntry;
use crate::sequence;

impl Listen<'_> {
    pub(crate) fn require_mix(&self, mix_id: Uuid) -> Result<()> {
        if self.j.state().mixes.contains_key(&mix_id) {
            Ok(())
        } else {
            Err(refuse(format!("unknown mix {mix_id}")))
        }
    }

    /// `mixRate`: `MIX_RATED {mix_id, stars}` (always appended; the later author time wins).
    pub(crate) fn rate_mix(&mut self, mix_id: Uuid, stars: i64) -> Result<Value> {
        self.require_mix(mix_id)?;
        if !(1..=5).contains(&stars) {
            return Err(refuse(format!("stars must be 1..5, got {stars}")));
        }
        self.append(
            EventType::MixRated,
            json!({ "mix_id": mix_id.to_string(), "stars": stars }),
        )?;
        let mix = &self.j.state().mixes[&mix_id];
        Ok(json!({ "ok": true, "mix": { "id": mix_id.to_string(), "stars": mix.stars } }))
    }

    fn tags_reply(&self, mix_id: Uuid) -> Value {
        json!({ "ok": true, "mix": { "id": mix_id.to_string(), "tags": self.j.state().mixes[&mix_id].tags } })
    }

    /// `mixTag` / `mixUntag`: `MIX_TAG_ADDED` / `MIX_TAG_REMOVED {mix_id, tag}` with the tag
    /// trimmed and lower-cased. A blank tag, an already present tag (add) or an absent one
    /// (remove) appends nothing.
    pub(crate) fn set_mix_tag(&mut self, mix_id: Uuid, tag: &str, present: bool) -> Result<Value> {
        self.require_mix(mix_id)?;
        let cleaned = tag.trim().to_lowercase();
        let has = self.j.state().mixes[&mix_id].tags.contains(&cleaned);
        if cleaned.is_empty() || has == present {
            return Ok(self.tags_reply(mix_id));
        }
        let event_type = if present { EventType::MixTagAdded } else { EventType::MixTagRemoved };
        self.append(event_type, json!({ "mix_id": mix_id.to_string(), "tag": cleaned }))?;
        Ok(self.tags_reply(mix_id))
    }

    // --- Reject / Un-reject -----------------------------------------------------------------

    /// Python `commit_reject_file_deletes`: drop File and cover bytes of Releases whose Soft
    /// window ended (Soft -> Hard). Python polls a schedule armed from Reject author times (no
    /// timer thread); the projection already holds those, so the due ones are derived here.
    /// Un-reject during the Soft window never reaches this (the Release is no longer Rejected).
    /// Callers: annotate / Playlog verbs here; `syncCatalog`, `requestFill` and every fill pass
    /// via `CacheFill::commit_reject_file_deletes` (same rule, journal not already held).
    pub(crate) fn commit_reject_file_deletes(&mut self) {
        let due = hard_rejected_ids(self.j.state(), self.now());
        let mut removed = false;
        if !due.is_empty() {
            let _defer = self.fill.defer_nudge();
            for id in due {
                if self.cache.remove(id) {
                    removed = true;
                    let _ = self.announce_presence(id, false);
                }
            }
        }
        if removed {
            notice::mark(&[Section::Cache]);
        }
    }

    fn reject_reply(&self, mix_id: Uuid) -> Value {
        let mix = &self.j.state().mixes[&mix_id];
        json!({
            "ok": true,
            "mix": {
                "id": mix_id.to_string(),
                "rejected": mix.rejected,
                "rejected_at": mix.rejected_at.map(|at| at.isoformat()),
            },
        })
    }

    /// `mixReject`: `MIX_REJECTED` now (confirm-click, no undo buffer), then fillup so the
    /// Release leaves every queue and the Cache re-kicks. Soft -> Hard File deletes stay on
    /// the Soft window (`commit_reject_file_deletes`), not here.
    pub(crate) fn reject_mix(&mut self, mix_id: Uuid) -> Result<Value> {
        self.commit_reject_file_deletes();
        self.require_mix(mix_id)?;
        if self.j.state().mixes[&mix_id].rejected {
            return Ok(self.reject_reply(mix_id));
        }
        let _defer = self.fill.defer_nudge();
        self.append(EventType::MixRejected, json!({ "mix_id": mix_id.to_string() }))?;
        // Rejected are already draw-ineligible; exclude still matches Drop / Skip shape.
        let exclude = std::collections::BTreeSet::from([mix_id]);
        self.commit_fillup_all_excluding(Some(&exclude))?;
        self.request_fill();
        Ok(self.reject_reply(mix_id))
    }

    /// Python `commit_rebuild_unfilled`: rebuild Intents that need it (empty Assignment with a
    /// non-empty Sequence, missing Assignment, orphans, under-budget). Used after Sync /
    /// peer ingest so a phone that pulled Explore + Sequence but kept an empty local
    /// Assignment still gets a playable queue. Returns whether any Intent was rebuilt.
    pub(crate) fn commit_rebuild_unfilled(&mut self, include_underfilled: bool) -> Result<bool> {
        let intent_ids: Vec<Uuid> = {
            let state = self.j.state();
            state
                .intents
                .iter()
                .filter(|(_, intent)| sequence::needs_rebuild(intent, state, include_underfilled))
                .map(|(id, _)| *id)
                .collect()
        };
        if intent_ids.is_empty() {
            return Ok(false);
        }
        let _defer = self.fill.defer_nudge();
        let mut rebuilt = false;
        for intent_id in intent_ids {
            let drafts = {
                let state = self.j.state();
                match state.intents.get(&intent_id) {
                    Some(intent) if sequence::needs_rebuild(intent, state, include_underfilled) => {
                        sequence::rebuild_drafts(state, intent)
                    }
                    _ => continue,
                }
            };
            for (event_type, payload) in drafts {
                self.append(event_type, payload)?;
            }
            rebuilt = true;
        }
        if rebuilt {
            self.prune_unassigned_files();
        }
        Ok(rebuilt)
    }

    /// `mixUnreject`: `MIX_UNREJECTED` only. Sequence stays untouched (Release may re-enter
    /// on a later under-budget fillup or Regenerate); no Cache re-kick.
    pub(crate) fn un_reject_mix(&mut self, mix_id: Uuid) -> Result<Value> {
        self.commit_reject_file_deletes();
        self.require_mix(mix_id)?;
        if !self.j.state().mixes[&mix_id].rejected {
            return Ok(self.reject_reply(mix_id));
        }
        self.append(EventType::MixUnrejected, json!({ "mix_id": mix_id.to_string() }))?;
        Ok(self.reject_reply(mix_id))
    }

    // --- Drop -----------------------------------------------------------------------------------

    /// `intentSequenceDrop` (ADR-0010): trim one Release from one Intent's Sequence, then
    /// fillup from the trimmed queue. The trimmed Release is excluded from **this** fillup's
    /// draw pool so Drop does not immediately re-append it; it stays Catalog-eligible for a
    /// later fillup or Regenerate (no durable Drop Event). The live current Release (any
    /// Intent) is refused (use Skip).
    pub(crate) fn drop_from_sequence(&mut self, intent_id: Uuid, mix_id: Uuid) -> Result<Value> {
        let drafts = {
            let state = self.j.state();
            let intent = state
                .intents
                .get(&intent_id)
                .ok_or_else(|| refuse(format!("unknown intent {intent_id}")))?;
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
            let trimmed: Vec<SequenceEntry> =
                current.entries.iter().filter(|e| e.mix_id != mix_id).cloned().collect();
            let exclude = std::collections::BTreeSet::from([mix_id]);
            sequence::fillup_drafts(state, intent, Some(&trimmed), Some(&exclude))
        };
        let _defer = self.fill.defer_nudge();
        for (event_type, payload) in drafts {
            self.append(event_type, payload)?;
        }
        self.prune_unassigned_files();
        self.request_fill();
        let state = self.j.state();
        let entries = state.sequences.get(&intent_id).map_or_else(Vec::new, |s| {
            s.entries
                .iter()
                .map(|e| json!({ "mix_id": e.mix_id.to_string(), "position": e.position, "bucket": e.bucket }))
                .collect()
        });
        Ok(json!({
            "ok": true,
            "intent_id": intent_id.to_string(),
            "mix_id": mix_id.to_string(),
            "entries": entries,
            "files": self.cache.local_ids(&state.mixes).len(),
            "fill_in_progress": self.fill.fill_in_progress(),
        }))
    }

    // --- Queue ----------------------------------------------------------------------------------

    /// `intentSequenceQueue` (ADR-0012): place a Release at the front or back of one Intent's
    /// Sequence (move if already present), then fillup. No durable Queue Event. Refuses the
    /// live current Release for that Intent (use Skip). Front while live inserts after current.
    /// Sticky Played / Skipped are cleared first (`past_cleared`) so fillup keeps the place —
    /// otherwise surviving-entry trim drops them and Queue next on Playlog past is a no-op.
    pub(crate) fn queue_on_sequence(
        &mut self,
        intent_id: Uuid,
        mix_id: Uuid,
        position: &str,
    ) -> Result<Value> {
        if position != "front" && position != "back" {
            return Err(refuse("position must be 'front' or 'back'"));
        }
        let sticky = {
            let state = self.j.state();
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
            let live = if self.pb.intent_id == Some(intent_id) {
                self.pb.current
            } else {
                None
            };
            if Some(mix_id) == live {
                return Err(refuse("cannot queue the currently playing Release"));
            }
            mix.played || mix.skipped
        };
        let _defer = self.fill.defer_nudge();
        if sticky {
            self.append(EventType::PastCleared, json!({ "mix_id": mix_id.to_string() }))?;
            // Just-retired cushion would demote this Release to Playlog past −1 even after
            // sticky clear; drop it so Queue next paints as upcoming.
            if self.pb.previous_entry().is_some_and(|(id, _)| id == mix_id) {
                self.pb.clear_previous();
            }
        }
        let drafts = {
            let state = self.j.state();
            let intent = &state.intents[&intent_id];
            let mix = &state.mixes[&mix_id];
            let current = &state.sequences[&intent_id];
            let live = if self.pb.intent_id == Some(intent_id) {
                self.pb.current
            } else {
                None
            };
            let after_mix_id = if position == "front" { live } else { None };
            let placed = sequence::place_in_sequence(&current.entries, mix, position, after_mix_id);
            sequence::fillup_drafts(state, intent, Some(&placed), None)
        };
        for (event_type, payload) in drafts {
            self.append(event_type, payload)?;
        }
        self.prune_unassigned_files();
        self.request_fill();
        let state = self.j.state();
        let entries = state.sequences.get(&intent_id).map_or_else(Vec::new, |s| {
            s.entries
                .iter()
                .map(|e| json!({ "mix_id": e.mix_id.to_string(), "position": e.position, "bucket": e.bucket }))
                .collect()
        });
        Ok(json!({
            "ok": true,
            "intent_id": intent_id.to_string(),
            "mix_id": mix_id.to_string(),
            "position": position,
            "entries": entries,
            "files": self.cache.local_ids(&state.mixes).len(),
            "fill_in_progress": self.fill.fill_in_progress(),
        }))
    }
}
