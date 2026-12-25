//! SequenceCommitter: the single owner of the Sequence commit spine (fillup drafts, append,
//! prune) for one Intent or all of them: Drop (ADR-0010), Queue (ADR-0012), and the fillup after
//! Skip / Mark played / Reject (ADR-0009), on the verb or on a [`DeferredFillup`] pass.
//!
//! Drop and Queue run every check before any Event, and there is no durable Drop or Queue Event:
//! Peers see only the resulting `SEQUENCE_BUILT` / Assignment Events. Draft math stays in
//! `sequence`. Callers hold the Journal for the whole verb (a [`Listen`]).

use std::collections::BTreeSet;
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, MutexGuard};
use std::time::{Duration, Instant};

use serde_json::{json, Value};
use uuid::Uuid;

use crate::activity::Level;
use crate::cache_fill::CacheFill;
use crate::catalog::Result;
use crate::event::EventType;
use crate::journal::Journal;
use crate::notice;
use crate::peer_sync::NudgeDeferGuard;
use crate::playback::{refuse, with_locked_listen, Listen, Playback};
use crate::projection::SequenceEntry;
use crate::sequence;

const FILLUP_THREAD: &str = "tunebag-fillup";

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
        self.commit_fillup(intent_id, Some(&trimmed), Some(&BTreeSet::from([mix_id])))?;
        self.listen.request_fill();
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
        self.commit_fillup(intent_id, Some(&placed), None)?;
        self.listen.request_fill();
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

    // --- commit spine ---------------------------------------------------------------------------

    /// Append one Intent's fillup drafts, without prune. `queue` stands in for its current
    /// Sequence (trimmed or placed; `None` keeps it). `exclude` is left out of these draws only.
    /// An unknown Intent appends nothing.
    pub(crate) fn append_fillup(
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
    pub(crate) fn append_rebuild(&mut self, intent_id: Uuid) -> Result<()> {
        self.append_fillup(intent_id, Some(&[]), None)
    }

    /// Fillup one Intent, then prune unassigned Files.
    pub(crate) fn commit_fillup(
        &mut self,
        intent_id: Uuid,
        queue: Option<&[SequenceEntry]>,
        exclude: Option<&BTreeSet<Uuid>>,
    ) -> Result<()> {
        self.append_fillup(intent_id, queue, exclude)?;
        self.listen.prune_unassigned_files();
        Ok(())
    }

    /// Fillup every Intent, then prune unassigned Files.
    pub(crate) fn commit_fillup_all(&mut self, exclude: Option<&BTreeSet<Uuid>>) -> Result<()> {
        let intent_ids: Vec<Uuid> = self.listen.j.state().intents.keys().copied().collect();
        for intent_id in intent_ids {
            self.append_fillup(intent_id, None, exclude)?;
        }
        self.listen.prune_unassigned_files();
        Ok(())
    }

    // --- after Skip / Mark played / Reject ------------------------------------------------------

    /// Fillup once `retired` left the queue, excluded from these draws (Drop parity). Deferred so
    /// the verb replies first; runs on the verb itself when fillup is inline (tests), the Listen
    /// has no runner, or no thread could start.
    pub(crate) fn fillup_after_retire(&mut self, retired: Uuid) -> Result<()> {
        let retired = BTreeSet::from([retired]);
        if self.listen.deferred.is_some_and(|deferred| deferred.schedule(&retired)) {
            return Ok(());
        }
        self.fillup_retired(&retired)
    }

    /// The whole post-retire ceremony: fillup all, retire replaced Files, kick Cache fill.
    fn fillup_retired(&mut self, retired: &BTreeSet<Uuid>) -> Result<()> {
        self.commit_fillup_all(Some(retired))?;
        for &id in retired {
            self.listen.delete_retired_file_if_replaced(id);
        }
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

/// Peer ingest heal (no verb in flight): redraw Intents that still lack a usable Assignment after
/// a pull (empty Explore seed LWW, missing hours row). Journal only: no prune, and no per-Event
/// Peer nudge, so two Peers cannot ping-pong redraws.
pub(crate) fn heal_assignments_after_ingest(journal: &mut Journal) {
    let intent_ids: Vec<Uuid> = {
        let state = journal.state();
        state
            .intents
            .iter()
            .filter(|(_, intent)| sequence::needs_rebuild(intent, state, true))
            .map(|(id, _)| *id)
            .collect()
    };
    for intent_id in intent_ids {
        let drafts = {
            let state = journal.state();
            match state.intents.get(&intent_id) {
                Some(intent) if sequence::needs_rebuild(intent, state, true) => {
                    sequence::rebuild_drafts(state, intent)
                }
                _ => continue,
            }
        };
        for (event_type, payload) in drafts {
            if journal.append_local(event_type, payload).is_err() {
                return;
            }
        }
    }
}

// --- deferred fillup ---------------------------------------------------------------------------

#[derive(Default)]
struct Pending {
    retired: BTreeSet<Uuid>,
    running: bool,
    /// Scheduled again mid-pass: run once more when this one ends.
    rerun: bool,
    /// Held from the first schedule until the runner goes idle, so Peers never pull `PLAYED` /
    /// `SKIPPED` without its `SEQUENCE_BUILT`.
    nudge: Option<NudgeDeferGuard>,
}

/// Background runner for the fillup after Skip / Mark played / Reject. One per session; rapid
/// Skips coalesce, their retired ids unioned. A pass holds Journal then Playback throughout.
pub(crate) struct DeferredFillup {
    journal: Arc<Mutex<Journal>>,
    playback: Arc<Mutex<Playback>>,
    fill: Arc<CacheFill>,
    /// Test bags: fillup runs on the verb so invoke stays synchronous.
    inline: AtomicBool,
    stop: AtomicBool,
    pending: Mutex<Pending>,
}

fn lock<T>(m: &Mutex<T>) -> MutexGuard<'_, T> {
    m.lock().unwrap_or_else(|poisoned| poisoned.into_inner())
}

impl DeferredFillup {
    pub(crate) fn new(
        journal: Arc<Mutex<Journal>>,
        playback: Arc<Mutex<Playback>>,
        fill: Arc<CacheFill>,
    ) -> Arc<Self> {
        Arc::new(Self {
            journal,
            playback,
            fill,
            inline: AtomicBool::new(false),
            stop: AtomicBool::new(false),
            pending: Mutex::new(Pending::default()),
        })
    }

    pub(crate) fn set_inline(&self, inline: bool) {
        self.inline.store(inline, Ordering::SeqCst);
    }

    /// Queue a background pass. `false`: the caller must run fillup itself.
    fn schedule(self: &Arc<Self>, retired: &BTreeSet<Uuid>) -> bool {
        if self.inline.load(Ordering::SeqCst) {
            return false;
        }
        let mut pending = lock(&self.pending);
        if pending.running {
            pending.rerun = true;
        } else {
            let this = self.clone();
            // The runner blocks on `pending` until this call returns.
            let spawned = std::thread::Builder::new()
                .name(FILLUP_THREAD.into())
                .spawn(move || this.run());
            if spawned.is_err() {
                return false;
            }
            pending.running = true;
        }
        pending.retired.extend(retired);
        pending.nudge.get_or_insert_with(|| self.fill.defer_nudge());
        true
    }

    fn run(self: Arc<Self>) {
        loop {
            let retired = {
                let mut pending = lock(&self.pending);
                pending.rerun = false;
                std::mem::take(&mut pending.retired)
            };
            let ran = catch_unwind(AssertUnwindSafe(|| {
                with_locked_listen(&self.journal, &self.playback, &self.fill, None, |listen| {
                    listen.sequence_committer().fillup_retired(&retired)
                })
            }));
            let failure = match ran {
                Ok(Ok(())) => None,
                Ok(Err(err)) => Some(format!("sequence fillup failed: {err}")),
                Err(_) => Some("sequence fillup failed: panic".to_string()),
            };
            if let Some(failure) = failure {
                self.fill.activity().note(failure, Level::Warning);
            }
            notice::flush();
            let mut pending = lock(&self.pending);
            if !pending.rerun || self.stop.load(Ordering::SeqCst) {
                let nudge = pending.nudge.take();
                *pending = Pending::default();
                drop(pending);
                drop(nudge);
                return;
            }
        }
    }

    /// Session end: no more reruns, and give an in-flight pass a moment to land.
    pub(crate) fn shutdown(&self) {
        self.stop.store(true, Ordering::SeqCst);
        let deadline = Instant::now() + Duration::from_secs(2);
        while lock(&self.pending).running && Instant::now() < deadline {
            std::thread::sleep(Duration::from_millis(10));
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::session::CoreSession;

    #[test]
    fn peer_heal_assigns_an_intent_that_pulled_releases_but_has_no_assignment() {
        let dir = tempfile::tempdir().unwrap();
        // First boot seeds Explore before any Release exists, so it starts unassigned.
        let mut session = CoreSession::start("t", dir.path().to_path_buf(), false).unwrap();
        let (artist, mix) = (Uuid::new_v4().to_string(), Uuid::new_v4());
        session
            .append_local(
                EventType::ArtistAdded,
                json!({ "id": artist, "platform": "soundcloud", "platform_id": "a", "name": "A", "url": "u" }),
            )
            .unwrap();
        session
            .append_local(
                EventType::MixAdded,
                json!({
                    "id": mix.to_string(), "artist_id": artist, "platform": "soundcloud",
                    "platform_id": "m", "title": "T", "url": "m", "duration_seconds": 100,
                }),
            )
            .unwrap();

        heal_assignments_after_ingest(&mut lock(&session.journal));

        let journal = lock(&session.journal);
        let assigned: Vec<&Vec<Uuid>> = journal.state().assignments.values().map(|a| &a.mix_ids).collect();
        assert_eq!(assigned, vec![&vec![mix]]);
    }
}
