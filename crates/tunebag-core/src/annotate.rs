//! Annotate verbs: Rate, Tag add / remove, Reject, Un-reject and Drop (port of Python
//! `DeviceAgent.rate_mix` / `add_mix_tag` / `remove_mix_tag` / `reject_mix` / `un_reject_mix` /
//! `drop_from_sequence`).
//!
//! Each verb appends the same Events Python does, so a Peer merges them with its own
//! (`MIX_RATED`, `MIX_TAG_ADDED` / `MIX_TAG_REMOVED`, `MIX_REJECTED` / `MIX_UNREJECTED`).
//! `MIX_TAGGED` (full tag set) is never emitted. Repeats that change nothing append nothing.
//! Section notices come from the Event -> section map the Journal applies on append.

use serde_json::{json, Value};
use uuid::Uuid;

use crate::catalog::{CoreError, Result};
use crate::event::EventType;
use crate::notice::{self, Section};
use crate::playback::{Listen, SOFT_REJECT_SECONDS};
use crate::projection::SequenceEntry;
use crate::sequence;

fn refuse(message: impl Into<String>) -> CoreError {
    CoreError::Pairing(message.into())
}

impl Listen<'_> {
    fn require_mix(&self, mix_id: Uuid) -> Result<()> {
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
        self.j.append_local(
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
        self.j.append_local(event_type, json!({ "mix_id": mix_id.to_string(), "tag": cleaned }))?;
        Ok(self.tags_reply(mix_id))
    }

    // --- Reject / Un-reject -----------------------------------------------------------------

    /// Python `commit_reject_file_deletes`: drop File and cover bytes of Releases whose Soft
    /// window ended (Soft -> Hard). Python keeps a local timer armed from Reject author times;
    /// the projection already holds those, so the due ones are derived here. Un-reject during
    /// the Soft window never reaches this (the Release is no longer Rejected).
    pub(crate) fn commit_reject_file_deletes(&mut self) {
        let now = self.now();
        let due: Vec<Uuid> = self
            .j
            .state()
            .mixes
            .values()
            .filter(|m| m.rejected && m.rejected_at.is_some_and(|at| at.plus_seconds(SOFT_REJECT_SECONDS) <= now))
            .map(|m| m.id)
            .collect();
        let mut removed = false;
        for id in due {
            removed |= self.cache.remove(id);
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
        self.pb.cancel_skip(mix_id);
        self.j.append_local(EventType::MixRejected, json!({ "mix_id": mix_id.to_string() }))?;
        self.commit_fillup_all()?;
        self.request_fill();
        Ok(self.reject_reply(mix_id))
    }

    /// Python `commit_rebuild_all`: a full redraw of every Intent's Sequence + Assignments
    /// (not a fillup), then prune.
    pub(crate) fn commit_rebuild_all(&mut self) -> Result<()> {
        let intent_ids: Vec<Uuid> = self.j.state().intents.keys().copied().collect();
        for intent_id in intent_ids {
            let drafts = {
                let state = self.j.state();
                match state.intents.get(&intent_id) {
                    Some(intent) => sequence::fillup_drafts(state, intent, Some(&[])),
                    None => continue,
                }
            };
            for (event_type, payload) in drafts {
                self.j.append_local(event_type, payload)?;
            }
        }
        self.prune_unassigned_files();
        Ok(())
    }

    /// `mixUnreject`: `MIX_UNREJECTED`, then the maintenance `UN_REJECT` runs: a full rebuild
    /// (the Release may re-enter any matching Intent) and a Cache re-kick.
    pub(crate) fn un_reject_mix(&mut self, mix_id: Uuid) -> Result<Value> {
        self.commit_reject_file_deletes();
        self.require_mix(mix_id)?;
        if !self.j.state().mixes[&mix_id].rejected {
            return Ok(self.reject_reply(mix_id));
        }
        self.j.append_local(EventType::MixUnrejected, json!({ "mix_id": mix_id.to_string() }))?;
        self.commit_rebuild_all()?;
        self.request_fill();
        Ok(self.reject_reply(mix_id))
    }

    // --- Drop -----------------------------------------------------------------------------------

    /// `intentSequenceDrop` (ADR-0010): trim one Release from one Intent's Sequence, then
    /// fillup from the trimmed queue. Only the resulting `SEQUENCE_BUILT` / `ASSIGNMENT_*`
    /// Events record it (LWW on Peers): no Drop Event, no Played / Skipped / Reject, and no
    /// exclusion, so fillup may draw the Release again at another position. The live current
    /// Release of that Intent is refused (use Skip).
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
            if self.pb.intent_id == Some(intent_id) && self.pb.current == Some(mix_id) {
                return Err(refuse("cannot drop the currently playing Release"));
            }
            let trimmed: Vec<SequenceEntry> =
                current.entries.iter().filter(|e| e.mix_id != mix_id).cloned().collect();
            sequence::fillup_drafts(state, intent, Some(&trimmed))
        };
        for (event_type, payload) in drafts {
            self.j.append_local(event_type, payload)?;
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
}
