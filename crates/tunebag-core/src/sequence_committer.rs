//! SequenceCommitter: the owner of the Sequence commit spine (SequenceProvisioner drafts,
//! append, prune). `apply_*` appends without prune; `commit_*` also prunes, once. Drop
//! (ADR-0010) and Queue (ADR-0012) live here end to end. `catalog_maintenance` picks rebuild or
//! fillup after other Catalog changes, Playback's own placements (row ▶, Previous-restore) call
//! [`SequenceCommitter::apply_fillup`], and `deferred_fillup` runs fillup-all off the verb.
//!
//! Drop and Queue run every check before any Event, and there is no durable Drop or Queue Event:
//! Peers see only the resulting `SEQUENCE_BUILT` / Assignment Events. Draft math stays in
//! `sequence`. Callers hold the Journal for the whole verb (a [`Listen`]) and own Peer-nudge
//! defer and view notices.

use std::collections::BTreeSet;

use serde_json::{json, Value};
use uuid::Uuid;

use crate::catalog::Result;
use crate::catalog_query::CatalogQuery;
use crate::event::EventType;
use crate::journal::Journal;
use crate::playback::{refuse, Listen};
use crate::projection::{CatalogState, SequenceEntry};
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
    /// `intentSequenceDrop`: trim one Release from one Intent's Sequence, append that place
    /// durably, then Sequence fillup (deferred off the verb when the runner is live). The
    /// trimmed Release is excluded from **this** fillup's draw pool so Drop does not
    /// immediately re-append it; it stays Catalog-eligible for a later fillup or Regenerate.
    /// The mesh Current Release is refused (use Skip).
    pub(crate) fn drop_release(&mut self, intent_id: Uuid, mix_id: Uuid) -> Result<Value> {
        let trimmed: Vec<SequenceEntry> = {
            let state = self.listen.j.state();
            let query = CatalogQuery::new(state);
            query.intent(intent_id)?;
            let current = query.sequence(intent_id)?;
            if !current.entries.iter().any(|e| e.mix_id == mix_id) {
                return Err(refuse(format!("mix {mix_id} is not in sequence for intent {intent_id}")));
            }
            if state.current_release_id == Some(mix_id) {
                return Err(refuse("cannot drop the currently playing Release"));
            }
            current.entries.iter().filter(|e| e.mix_id != mix_id).cloned().collect()
        };
        let exclude = BTreeSet::from([mix_id]);
        self.place_then_topup(intent_id, &trimmed, Some(&exclude))?;
        Ok(self.reply(intent_id, mix_id))
    }

    /// `intentSequenceQueue`: place a Release at the front or back of one Intent's Sequence
    /// (move if already present), append that place durably, then fillup (deferred when live).
    /// Refuses the mesh Current Release on any Intent, and the Release this Device's transport
    /// holds for this Intent (use Skip). Sticky Played / Skipped are cleared first
    /// (`past_cleared`) so fillup keeps the place — otherwise surviving-entry trim drops them
    /// and Queue next on Playlog past is a no-op.
    pub(crate) fn queue_release(&mut self, intent_id: Uuid, mix_id: Uuid, position: &str) -> Result<Value> {
        if position != "front" && position != "back" {
            return Err(refuse("position must be 'front' or 'back'"));
        }
        let sticky = {
            let state = self.listen.j.state();
            let query = CatalogQuery::new(state);
            let intent = query.intent(intent_id)?;
            let mix = query.mix(mix_id)?;
            if mix.rejected {
                return Err(refuse("rejected Release cannot be queued"));
            }
            if !sequence::matches_filter(mix, intent) {
                return Err(refuse("Release does not match Intent filter"));
            }
            query.sequence(intent_id)?;
            let local = self.listen.pb.current.filter(|_| self.listen.pb.intent_id == Some(intent_id));
            if state.current_release_id == Some(mix_id) || local == Some(mix_id) {
                return Err(refuse("cannot queue the currently playing Release"));
            }
            mix.played || mix.skipped
        };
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
        self.place_then_topup(intent_id, &placed, None)?;
        let mut reply = self.reply(intent_id, mix_id);
        reply["position"] = json!(position);
        Ok(reply)
    }

    /// Durable place (no draws) then budget top-up fillup. When the deferred runner is live,
    /// only the place lands on the verb; top-up + prune run in the background.
    fn place_then_topup(
        &mut self,
        intent_id: Uuid,
        placed: &[SequenceEntry],
        exclude: Option<&BTreeSet<Uuid>>,
    ) -> Result<()> {
        let exclude_owned = exclude.cloned().unwrap_or_default();
        if self
            .listen
            .deferred
            .is_some_and(|d| d.schedule_fill_only(&exclude_owned))
        {
            self.apply_place(intent_id, placed)?;
            return Ok(());
        }
        self.commit_fillup(intent_id, Some(placed), exclude)?;
        self.listen.request_fill();
        Ok(())
    }

    /// Append SEQUENCE_BUILT / assignment drafts for an exact placed queue (no budget draws).
    fn apply_place(&mut self, intent_id: Uuid, entries: &[SequenceEntry]) -> Result<()> {
        let drafts = {
            let state = self.listen.j.state();
            let Some(intent) = state.intents.get(&intent_id) else {
                return Ok(());
            };
            sequence::place_drafts(state, intent, entries)
        };
        for (event_type, payload) in drafts {
            self.listen.append(event_type, payload)?;
        }
        Ok(())
    }

    /// The mesh Current Release if `intent_id` holds it. Current names no Intent, so the holder
    /// is the Intent this Device plays it from, else the Focused Intent.
    fn current_held_by(&self, intent_id: Uuid) -> Option<Uuid> {
        let state = self.listen.j.state();
        let current = state.current_release_id?;
        (self.listen.playing_from(current).or(state.focused_intent_id) == Some(intent_id)).then_some(current)
    }

    // --- commit spine ---------------------------------------------------------------------------

    /// Append one Intent's fillup drafts, without prune. `queue` stands in for its current
    /// Sequence (trimmed or placed; `None` keeps it). `exclude` is left out of these draws only.
    /// An unknown Intent appends nothing.
    pub(crate) fn apply_fillup(
        &mut self,
        intent_id: Uuid,
        queue: Option<&[SequenceEntry]>,
        exclude: Option<&BTreeSet<Uuid>>,
    ) -> Result<()> {
        let drafts = {
            let state = self.listen.j.state();
            let Some(intent) = state.intents.get(&intent_id) else {
                return Ok(());
            };
            sequence::fillup_drafts(state, intent, queue, exclude)
        };
        for (event_type, payload) in drafts {
            self.listen.append(event_type, payload)?;
        }
        Ok(())
    }

    /// Full redraw of one Intent (create / Regenerate / seed / rebuild), without prune.
    pub(crate) fn apply_rebuild(&mut self, intent_id: Uuid) -> Result<()> {
        self.apply_fillup(intent_id, Some(&[]), None)
    }

    /// Redraw one Intent, then prune unassigned Files.
    pub(crate) fn commit_rebuild(&mut self, intent_id: Uuid) -> Result<()> {
        self.apply_rebuild(intent_id)?;
        self.listen.prune_unassigned_files();
        Ok(())
    }

    /// Redraw every Intent that needs it (`include_underfilled`: under-budget ones too), then
    /// prune once if any was rebuilt. Returns whether any was.
    pub(crate) fn commit_rebuild_unfilled(&mut self, include_underfilled: bool) -> Result<bool> {
        let rebuilt = rebuild_unfilled(self, include_underfilled)?;
        if rebuilt {
            self.listen.prune_unassigned_files();
        }
        Ok(rebuilt)
    }

    /// Fillup one Intent, then prune unassigned Files.
    pub(crate) fn commit_fillup(
        &mut self,
        intent_id: Uuid,
        queue: Option<&[SequenceEntry]>,
        exclude: Option<&BTreeSet<Uuid>>,
    ) -> Result<()> {
        self.apply_fillup(intent_id, queue, exclude)?;
        self.listen.prune_unassigned_files();
        Ok(())
    }

    /// Fillup every Intent, then prune unassigned Files.
    pub(crate) fn commit_fillup_all(&mut self, exclude: Option<&BTreeSet<Uuid>>) -> Result<()> {
        let intent_ids: Vec<Uuid> = self.listen.j.state().intents.keys().copied().collect();
        for intent_id in intent_ids {
            self.apply_fillup(intent_id, None, exclude)?;
        }
        self.listen.prune_unassigned_files();
        Ok(())
    }

    /// Run [`Self::commit_fillup_all`] with `exclude` on the background runner, then its
    /// follow-up, so the verb replies first. `false`: nothing was queued, the caller runs it.
    pub(crate) fn defer_fillup_all(&mut self, exclude: &BTreeSet<Uuid>) -> bool {
        self.listen.deferred.is_some_and(|deferred| deferred.schedule(exclude))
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

// --- unfilled rebuild ---------------------------------------------------------------------------

/// Where an unfilled rebuild lands: a verb's committer, or the bare Journal.
trait RebuildTarget {
    fn catalog(&self) -> &CatalogState;
    fn rebuild(&mut self, intent_id: Uuid) -> Result<()>;
}

impl RebuildTarget for SequenceCommitter<'_, '_> {
    fn catalog(&self) -> &CatalogState {
        self.listen.j.state()
    }

    fn rebuild(&mut self, intent_id: Uuid) -> Result<()> {
        self.apply_rebuild(intent_id)
    }
}

impl RebuildTarget for Journal {
    fn catalog(&self) -> &CatalogState {
        self.state()
    }

    fn rebuild(&mut self, intent_id: Uuid) -> Result<()> {
        let state = self.state();
        let Some(intent) = state.intents.get(&intent_id) else {
            return Ok(());
        };
        for (event_type, payload) in sequence::rebuild_drafts(state, intent) {
            self.append_local(event_type, payload)?;
        }
        Ok(())
    }
}

fn rebuild_unfilled(target: &mut impl RebuildTarget, include_underfilled: bool) -> Result<bool> {
    let needs = |state: &CatalogState, intent_id: Uuid| {
        state
            .intents
            .get(&intent_id)
            .is_some_and(|intent| sequence::needs_rebuild(intent, state, include_underfilled))
    };
    let intent_ids: Vec<Uuid> = {
        let state = target.catalog();
        state.intents.keys().copied().filter(|&id| needs(state, id)).collect()
    };
    let mut rebuilt = false;
    for intent_id in intent_ids {
        // Re-check: an earlier rebuild in this loop may have changed the answer.
        if needs(target.catalog(), intent_id) {
            target.rebuild(intent_id)?;
            rebuilt = true;
        }
    }
    Ok(rebuilt)
}

/// [`SequenceCommitter::commit_rebuild_unfilled`] for a caller with no verb in flight (no
/// Playback): Journal only, so no prune and no per-Event Peer nudge (two Peers would ping-pong
/// redraws).
pub(crate) fn apply_rebuild_unfilled_unattended(journal: &mut Journal, include_underfilled: bool) -> Result<bool> {
    rebuild_unfilled(journal, include_underfilled)
}
