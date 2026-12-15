//! Shell play signals: transport, playhead, Mark played, Skip, Stop, pause, seek, natural
//! Release end (port of Python `DeviceAgent` transport + `PlaybackSupervisor` for the
//! Shell-hosted decode case; `NullPlayer` means Rust never plays audio itself).
//!
//! * **Player state is not an Event.** `Playback` is local to this Device: the live current
//!   Release, whether Shell is decoding, the Intent in play, the Release position the Shell last
//!   reported, the Album track index, the Playlog previous-File cushion and the Skip buffer.
//! * **Events are the shared record.** `PLAYHEAD` on every position report, `LAST_HEARD` +
//!   `PLAYED` at natural end / Mark played, `SKIPPED` only when a Skip's 5-minute delay ends.
//! * **Maintenance.** Played and a committed Skip run Sequence fillup (the Release leaves the
//!   Sequences, the queue is topped up to the Device hours), retire the Release's File once a
//!   replacement is local, and kick Cache fill, as Python `maintenance.after_catalog_change` does.
//!
//! The Journal lock is taken once per invoke (`with_listen`) and passed down as `&mut Journal`,
//! so nested verbs (natural end -> continue -> begin transport) never re-lock.

use std::collections::BTreeMap;
use std::sync::{Arc, MutexGuard};

use serde_json::{json, Value};
use uuid::Uuid;

use crate::cache_fill::{CacheFill, PlayView};
use crate::catalog::{CoreError, Result};
use crate::event::{EventType, Stamp};
use crate::journal::Journal;
use crate::notice::{self, Section};
use crate::projection::{Assignment, CatalogState, Mix};
use crate::release_cache::{album_timeline_location, is_album, ReleaseCache};
use crate::sequence;
use crate::session::CoreSession;

/// Soft Reject window and the Playlog previous-File cushion share one duration.
pub(crate) const SOFT_REJECT_SECONDS: i64 = 300;
/// A Skip only becomes a `SKIPPED` Event after this delay (Python `SKIP_EFFECTIVE_SECONDS`).
pub(crate) const SKIP_EFFECTIVE_SECONDS: i64 = 300;

pub(crate) fn refuse(message: impl Into<String>) -> CoreError {
    CoreError::Refused(message.into())
}

/// Python `is_soft_rejected`: Rejected and Reject author time still inside the Soft window.
pub(crate) fn is_soft_rejected(mix: &Mix, now: Stamp) -> bool {
    mix.rejected && mix.rejected_at.is_some_and(|at| at.plus_seconds(SOFT_REJECT_SECONDS) > now)
}

/// Releases whose Soft Reject window ended (Soft -> Hard): their File and cover bytes are due
/// for deletion. Derived from the projected Reject author times (no separate timer state).
pub(crate) fn hard_rejected_ids(state: &CatalogState, now: Stamp) -> Vec<Uuid> {
    state
        .mixes
        .values()
        .filter(|m| m.rejected && m.rejected_at.is_some_and(|at| at.plus_seconds(SOFT_REJECT_SECONDS) <= now))
        .map(|m| m.id)
        .collect()
}

/// This Device's local listen state. Not an Event, never synced.
pub(crate) struct Playback {
    pub(crate) current: Option<Uuid>,
    pub(crate) playing: bool,
    pub(crate) intent_id: Option<Uuid>,
    /// Release-timeline position the Shell last reported (no local clock: the Shell decodes).
    pub(crate) position: f64,
    pub(crate) album_index: Option<usize>,
    /// Next local Release after the one begun, stashed at begin so a mid-Release rebuild
    /// cannot lose it.
    continue_next: Option<Uuid>,
    /// Playlog ◀ cushion: the Release just left and until when its File is kept.
    previous: Option<(Uuid, Stamp)>,
    /// Pending Skips `{mix_id: effective_at}`.
    skips: BTreeMap<Uuid, Stamp>,
    skip_delay_seconds: i64,
}

impl Playback {
    pub(crate) fn new() -> Self {
        Self {
            current: None,
            playing: false,
            intent_id: None,
            position: 0.0,
            album_index: None,
            continue_next: None,
            previous: None,
            skips: BTreeMap::new(),
            skip_delay_seconds: SKIP_EFFECTIVE_SECONDS,
        }
    }

    /// Drop a pending Skip (Python `SkipBuffer.cancel`): a Rejected Release must never also
    /// become a `SKIPPED` Event later.
    pub(crate) fn cancel_skip(&mut self, mix_id: Uuid) {
        self.skips.remove(&mix_id);
    }

    pub(crate) fn set_skip_delay_seconds(&mut self, seconds: i64) {
        self.skip_delay_seconds = seconds;
    }

    /// True while the Playlog previous-File cushion still holds for `mix_id`.
    pub(crate) fn previous_retained(&self, mix_id: Uuid, now: Stamp) -> bool {
        self.previous.is_some_and(|(id, until)| id == mix_id && now < until)
    }

    /// The previous Release and cushion expiry, even once the cushion has lapsed.
    pub(crate) fn previous_entry(&self) -> Option<(Uuid, Stamp)> {
        self.previous
    }

    /// The retained previous Release, if its cushion is still up.
    pub(crate) fn retained_previous(&self, now: Stamp) -> Option<Uuid> {
        self.previous.filter(|(_, until)| now < *until).map(|(id, _)| id)
    }

    fn record_advance(&mut self, previous: Uuid, now: Stamp) {
        self.previous = Some((previous, now.plus_seconds(SOFT_REJECT_SECONDS)));
    }

    /// What `playablePath` needs from listen state.
    pub(crate) fn view(&self, now: Stamp) -> PlayView {
        PlayView {
            current: self.current,
            retained_previous: self.retained_previous(now),
        }
    }
}

/// One invoke's view of the Device: the locked Journal, the listen state, and the Cache.
pub(crate) struct Listen<'a> {
    pub(crate) j: &'a mut Journal,
    pub(crate) pb: &'a mut Playback,
    pub(crate) cache: &'a ReleaseCache,
    pub(crate) fill: &'a Arc<CacheFill>,
}

/// Run `f` with the Journal locked for the whole verb.
///
/// Lock order: Journal, then Playback (same as Peer yield on the listener thread).
pub(crate) fn with_listen<R>(session: &mut CoreSession, f: impl FnOnce(&mut Listen) -> Result<R>) -> Result<R> {
    let fill = session.pairing.cache().clone();
    let cache = fill.release_cache().clone();
    let mut journal: MutexGuard<'_, Journal> =
        session.journal.lock().unwrap_or_else(|poisoned| poisoned.into_inner());
    let mut playback: MutexGuard<'_, Playback> =
        session.playback.lock().unwrap_or_else(|poisoned| poisoned.into_inner());
    let mut listen = Listen {
        j: &mut journal,
        pb: &mut playback,
        cache: &cache,
        fill: &fill,
    };
    f(&mut listen)
}

/// Seconds into an Album timeline where track `index` starts.
fn track_start(mix: &Mix, index: usize) -> f64 {
    mix.tracks.iter().take(index).map(|t| t.duration_seconds as f64).sum()
}

fn clamp_seek_position(position: f64, duration: f64) -> f64 {
    let pos = position.max(0.0);
    if duration > 0.0 {
        pos.min(duration)
    } else {
        pos
    }
}

impl Listen<'_> {
    // --- shared reads -----------------------------------------------------------------------

    pub(crate) fn me(&self) -> Uuid {
        self.j.local_id()
    }

    pub(crate) fn now(&self) -> Stamp {
        self.j.now()
    }

    pub(crate) fn assignment(&self, intent_id: Uuid) -> Option<&Assignment> {
        self.j.state().assignments.get(&(intent_id, self.me()))
    }

    pub(crate) fn has_local(&self, mix_id: Uuid) -> bool {
        self.j.state().mixes.get(&mix_id).is_some_and(|m| self.cache.has(m))
    }

    /// Mix `play(intent)` would pick without an explicit Release: the live current when playing
    /// for this Intent and its File is local, else the first **local** assigned Release, else
    /// the assignment head (so chrome has something while fill downloads the miss).
    pub(crate) fn play_target_for_intent(&self, intent_id: Uuid) -> Option<Uuid> {
        let assignment = self.assignment(intent_id).filter(|a| !a.mix_ids.is_empty())?;
        if let Some(current) = self.pb.current {
            if self.pb.intent_id == Some(intent_id) && assignment.mix_ids.contains(&current) && self.has_local(current) {
                return Some(current);
            }
        }
        assignment
            .mix_ids
            .iter()
            .copied()
            .find(|id| self.has_local(*id))
            .or_else(|| assignment.mix_ids.first().copied())
    }

    /// Next local File in assignment order after `current`. `wrap` (Skip) wraps to the first
    /// local Release and gives `None` only when there is no other one; without it (natural end)
    /// `None` means the end of the local run.
    pub(crate) fn next_local_assigned(&self, intent_id: Uuid, current: Option<Uuid>, wrap: bool) -> Option<Uuid> {
        let assignment = self.assignment(intent_id)?;
        let local: Vec<Uuid> = assignment.mix_ids.iter().copied().filter(|id| self.has_local(*id)).collect();
        if local.is_empty() {
            return None;
        }
        match current.and_then(|c| local.iter().position(|id| *id == c)) {
            Some(idx) if wrap => {
                let next = local[(idx + 1) % local.len()];
                (Some(next) != current).then_some(next)
            }
            Some(idx) => local.get(idx + 1).copied(),
            None => wrap.then(|| local[0]),
        }
    }

    fn playhead_seconds(&self, mix_id: Uuid) -> Option<f64> {
        self.j.state().playheads.get(&mix_id).map(|p| p.position_seconds)
    }

    pub(crate) fn append(&mut self, event_type: EventType, payload: Value) -> Result<()> {
        self.j.append_local(event_type, payload)?;
        // PLAYHEAD ticks stay local until pause/boundary; other Events nudge Peers to pull.
        if event_type != EventType::Playhead {
            self.fill.nudge_peers();
        }
        Ok(())
    }

    /// Append `release_cached` / `release_uncached` when Catalog presence for this Device differs.
    /// Uses the already-held Journal (do not call `CacheFill::announce_presence` under Listen).
    pub(crate) fn announce_presence(&mut self, mix_id: Uuid, held: bool) -> Result<()> {
        let me = self.me();
        let already = self
            .j
            .state()
            .cache_holders
            .get(&(mix_id, me))
            .copied()
            .unwrap_or(false);
        if already == held {
            return Ok(());
        }
        let event_type = if held {
            EventType::ReleaseCached
        } else {
            EventType::ReleaseUncached
        };
        self.append(event_type, json!({ "mix_id": mix_id.to_string() }))
    }

    fn mark_listen_sections(&self) {
        notice::mark(&[Section::Player, Section::Playlog]);
    }

    pub(crate) fn request_fill(&self) {
        // Best effort: the verb stands even when no fill thread could start.
        let _ = self.fill.request_fill();
    }

    // --- begin transport ---------------------------------------------------------------------

    /// Python `_prepare_play_transport`: validate and pick the Release, its start position and
    /// the Release to continue to at natural end.
    fn prepare_transport(&mut self, intent_id: Uuid, mix_id: Option<Uuid>) -> Result<(Uuid, f64, Option<Uuid>)> {
        if !self.j.state().intents.contains_key(&intent_id) {
            return Err(refuse(format!("unknown intent {intent_id}")));
        }
        let assigned: Vec<Uuid> = match self.assignment(intent_id) {
            Some(a) if !a.mix_ids.is_empty() => a.mix_ids.clone(),
            _ => return Err(refuse("intent has no assignment on this device")),
        };
        let target = match mix_id {
            Some(id) => id,
            None => self
                .play_target_for_intent(intent_id)
                .ok_or_else(|| refuse("intent has no assignment on this device"))?,
        };
        let now = self.now();
        let local = self.has_local(target);
        let retained_ok = self.pb.previous_retained(target, now) && local;
        let target_mix = self.j.state().mixes.get(&target);
        let explicit_local_ok = mix_id.is_some()
            && local
            && target_mix.is_some_and(|m| retained_ok || self.pb.current == Some(target) || m.played);
        if !assigned.contains(&target) && !retained_ok && !explicit_local_ok {
            return Err(refuse("mix is not in this device's assignment"));
        }
        if !local {
            // Soft miss: never kick a fill from the transport path.
            return Err(refuse("mix has no local file"));
        }
        let duration = target_mix.map_or(0.0, |m| m.duration_seconds as f64);
        self.pb.skips.remove(&target);
        let mut start = self.playhead_seconds(target).unwrap_or(0.0);
        if duration > 0.0 && start >= duration {
            start = 0.0;
        }
        let continue_next = self.next_local_assigned(intent_id, Some(target), false);
        Ok((target, start, continue_next))
    }

    /// `beginTransport`: arm Shell-hosted decode of a Release (no audio child on this side).
    pub(crate) fn begin_transport(&mut self, intent_id: Uuid, mix_id: Option<Uuid>) -> Result<Uuid> {
        let (target, start, continue_next) = self.prepare_transport(intent_id, mix_id)?;
        let album_index = self
            .j
            .state()
            .mixes
            .get(&target)
            .filter(|m| is_album(m) && !m.tracks.is_empty())
            .map(|m| album_timeline_location(m, start).0);
        self.pb.playing = true;
        self.pb.intent_id = Some(intent_id);
        self.pb.continue_next = continue_next;
        self.pb.position = start;
        self.pb.album_index = album_index;

        let now = self.now();
        if let Some(previous) = self.pb.current.filter(|p| *p != target) {
            self.pb.record_advance(previous, now);
        }
        self.pb.current = Some(target);
        self.fill.set_current_mix(Some(target));
        self.mark_listen_sections();
        self.request_fill();
        // Best-effort: ask Peers to yield audio (never blocks / fails local Play).
        self.fill.request_peers_yield();
        Ok(target)
    }

    // --- playhead / seek / pause / stop ------------------------------------------------------

    /// `reportPlayhead`: write `PLAYHEAD` for the current Release (mid-play; never completion)
    /// and return the **projected** position (a Peer's later Playhead may win the merge).
    pub(crate) fn report_playhead(&mut self, position: f64) -> Result<f64> {
        let mix_id = self.pb.current.ok_or_else(|| refuse("no current mix"))?;
        let mix = self
            .j
            .state()
            .mixes
            .get(&mix_id)
            .ok_or_else(|| refuse(format!("unknown mix {mix_id}")))?;
        let album = is_album(mix) && !mix.tracks.is_empty();
        let located = album.then(|| album_timeline_location(mix, position).0);
        self.pb.position = position;
        self.append(
            EventType::Playhead,
            json!({ "mix_id": mix_id.to_string(), "position_seconds": position }),
        )?;
        // Keep the track index aligned with the playhead, but never jump *forward* from a
        // tick alone: an exact track boundary maps to the next track, which would make natural
        // end skip a track. `seek` sets the index explicitly.
        match located {
            Some(index) if self.pb.album_index.is_none_or(|current| index <= current) => {
                self.pb.album_index = Some(index);
            }
            Some(_) => {}
            None => self.pb.album_index = None,
        }
        Ok(self.playhead_seconds(mix_id).unwrap_or(position))
    }

    /// `seek`: clamp, write the Playhead, align the Album track. Shell restarts decode itself.
    pub(crate) fn seek(&mut self, position: f64) -> Result<f64> {
        let mix_id = self.pb.current.ok_or_else(|| refuse("no current mix"))?;
        let mix = self
            .j
            .state()
            .mixes
            .get(&mix_id)
            .ok_or_else(|| refuse(format!("unknown mix {mix_id}")))?;
        let pos = clamp_seek_position(position, mix.duration_seconds as f64);
        let index = (is_album(mix) && !mix.tracks.is_empty()).then(|| album_timeline_location(mix, pos).0);
        let head = self.report_playhead(pos)?;
        self.pb.album_index = index;
        notice::mark(&[Section::Player]);
        Ok(head)
    }

    /// `pause`: commit the playhead (explicit position, else the last reported one), keep the
    /// current Release and Intent for resume.
    pub(crate) fn pause(&mut self, position: Option<f64>) -> Result<()> {
        let pos = position.unwrap_or(self.pb.position);
        if self.pb.current.is_some() {
            self.report_playhead(pos)?;
        }
        // `pause_audio`: keep intent / position / album index for resume or a racing natural end.
        self.pb.playing = false;
        self.mark_listen_sections();
        Ok(())
    }

    /// Peer takeover: pause if locally playing so another Device can take over audio.
    ///
    /// No-op when idle so idle Peers do not rewrite playheads. Returns whether this Device
    /// yielded. Avoid natural-end / continue supervision — yield is Pause, not Release end.
    pub(crate) fn yield_playback(&mut self) -> Result<bool> {
        if !self.pb.playing {
            return Ok(false);
        }
        self.pause(None)?;
        Ok(true)
    }

    /// `stop`: rewind the current Release to 0:00 and leave the Intent; never marks Played.
    pub(crate) fn stop(&mut self) -> Result<()> {
        if self.pb.current.is_some() {
            self.report_playhead(0.0)?;
        }
        self.pb.playing = false;
        self.pb.intent_id = None;
        self.pb.album_index = None;
        self.pb.continue_next = None;
        // Keep `current` for cushion semantics, but Metered allowlist follows live transport.
        self.fill.set_current_mix(self.pb.current);
        // Expiry may have deferred deletion of the Release that was playing.
        self.prune_unassigned_files();
        self.mark_listen_sections();
        Ok(())
    }

    // --- Mark played / Skip ---------------------------------------------------------------------

    /// `mark_played(mix_id)`: append `PLAYED` once, then Played maintenance. Does not stop or advance.
    /// Nudges Peers only after fillup `SEQUENCE_BUILT` is durable so they never pull Played alone.
    pub(crate) fn mark_played(&mut self, mix_id: Option<Uuid>) -> Result<Uuid> {
        let target = mix_id.or(self.pb.current).ok_or_else(|| refuse("no mix to mark played"))?;
        let Some(mix) = self.j.state().mixes.get(&target) else {
            return Err(refuse(format!("unknown mix {target}")));
        };
        let already = mix.played;
        self.pb.skips.remove(&target);
        if !already {
            let _defer = self.fill.defer_nudge();
            self.append(EventType::Played, json!({ "mix_id": target.to_string() }))?;
            // MARK_PLAYED: fillup, async fill (never blocks natural-end continue), retire File.
            self.commit_fillup_all()?;
            self.request_fill();
            self.delete_retired_file_if_replaced(target);
        }
        Ok(target)
    }

    /// Player "Mark played": Last heard + Played, then the next local Release (wrapping, like
    /// Skip). With no other local Release it stays on the current one at 0:00.
    pub(crate) fn mark_played_and_continue(&mut self, intent_id: Option<Uuid>) -> Result<Uuid> {
        let current = self.pb.current.ok_or_else(|| refuse("no mix to mark played"))?;
        if !self.j.state().mixes.contains_key(&current) {
            return Err(refuse(format!("unknown mix {current}")));
        }
        let resolved = intent_id.or(self.pb.intent_id);
        // One nudge after Last heard + Played + fillup (not after Last heard alone).
        let _defer = self.fill.defer_nudge();
        // Reset like Stop so a stay-on-current / re-listen starts at 0:00.
        self.report_playhead(0.0)?;
        self.append(EventType::LastHeard, json!({ "mix_id": current.to_string() }))?;
        let marked = self.mark_played(Some(current))?;
        let Some(resolved) = resolved.filter(|i| self.j.state().intents.contains_key(i)) else {
            return Ok(marked);
        };
        match self.next_local_assigned(resolved, Some(current), true) {
            None => {
                self.pb.playing = false;
                self.mark_listen_sections();
                Ok(marked)
            }
            Some(next) => self.begin_transport(resolved, Some(next)),
        }
    }

    /// `skip`: advance to the next local assigned Release without marking the current Played.
    /// Starts the 5-minute delay after which `commitPendingSkips` writes `SKIPPED`.
    pub(crate) fn skip(&mut self, intent_id: Option<Uuid>) -> Result<Uuid> {
        self.commit_pending_skips()?;
        let resolved = intent_id.or(self.pb.intent_id).ok_or_else(|| refuse("no intent to skip within"))?;
        if !self.j.state().intents.contains_key(&resolved) {
            return Err(refuse(format!("unknown intent {resolved}")));
        }
        if !self.assignment(resolved).is_some_and(|a| !a.mix_ids.is_empty()) {
            return Err(refuse("intent has no assignment on this device"));
        }
        let current = self.pb.current;
        let next = self
            .next_local_assigned(resolved, current, true)
            .ok_or_else(|| refuse("no other local mix to skip to"))?;
        if let Some(current) = current {
            if self.j.state().mixes.get(&current).is_some_and(|m| !m.played && !m.skipped) {
                let effective = self.now().plus_seconds(self.pb.skip_delay_seconds);
                self.pb.skips.insert(current, effective);
            }
            self.report_playhead(self.pb.position)?;
        }
        self.begin_transport(resolved, Some(next))
    }

    /// `commitPendingSkips`: Skips whose delay has ended become `SKIPPED` (sticky) + maintenance.
    pub(crate) fn commit_pending_skips(&mut self) -> Result<Vec<Uuid>> {
        let now = self.now();
        let ready: Vec<Uuid> = self.pb.skips.iter().filter(|(_, at)| **at <= now).map(|(id, _)| *id).collect();
        let mut committed = Vec::new();
        for mix_id in ready {
            self.pb.skips.remove(&mix_id);
            let Some(mix) = self.j.state().mixes.get(&mix_id) else {
                continue;
            };
            if mix.skipped || mix.played {
                committed.push(mix_id);
                continue;
            }
            let _defer = self.fill.defer_nudge();
            self.append(EventType::Skipped, json!({ "mix_id": mix_id.to_string() }))?;
            // SKIP_COMMIT: fillup, retire the skipped File before kicking fill (no delete race).
            self.commit_fillup_all()?;
            self.delete_retired_file_if_replaced(mix_id);
            self.request_fill();
            committed.push(mix_id);
        }
        Ok(committed)
    }

    // --- natural end ----------------------------------------------------------------------------------

    /// `reportReleaseEnd`: the Shell's decode reached the end of the file. Advances to the next
    /// Album track, or finishes the Release (playhead at the end + Last heard, continue to the
    /// next local Release, Played). The Shell reloads decode from the outcome.
    pub(crate) fn release_end(&mut self) -> Result<Value> {
        let idle = json!({ "outcome": "idle", "mix_id": null, "position_seconds": 0.0 });
        let Some(mix_id) = self.pb.current else {
            return Ok(idle);
        };
        let Some(mix) = self.j.state().mixes.get(&mix_id).cloned() else {
            return Ok(idle);
        };
        // Shell owns the natural-end signal; a pause / OS race can clear `playing` first.
        self.pb.playing = true;
        let previous = self.playhead_seconds(mix_id).unwrap_or(0.0);
        let fallback_next = self.pb.intent_id.and_then(|i| self.next_local_assigned(i, Some(mix.id), false));

        let mut continued = false;
        let mut marked_played = false;
        let mut advanced = false;
        if is_album(&mix) && !mix.tracks.is_empty() {
            let index = match self.pb.album_index {
                Some(i) => i,
                None => {
                    // Epsilon so an exact track-boundary playhead maps to the track that just
                    // finished (the boundary itself belongs to the next track).
                    let i = album_timeline_location(&mix, (previous - 1e-3).max(0.0)).0;
                    self.pb.album_index = Some(i);
                    i
                }
            };
            if index + 1 < mix.tracks.len() {
                let timeline = track_start(&mix, index + 1);
                self.pb.album_index = Some(index + 1);
                self.pb.position = timeline;
                self.append(
                    EventType::Playhead,
                    json!({ "mix_id": mix.id.to_string(), "position_seconds": timeline }),
                )?;
                advanced = true;
            }
        }
        if !advanced {
            let intent_id = self.pb.intent_id;
            let next = self.pb.continue_next.or(fallback_next);
            self.pb.continue_next = None;
            let end = mix.duration_seconds as f64;
            self.pb.position = end;
            self.pb.playing = false;
            self.pb.album_index = None;
            // Playhead + Last heard, then ContinueTo before Played so fillup / fill can never
            // block or abort the auto-continue. Defer peer nudge across Last heard + Played +
            // fillup so Peers never pull a finished Release without the new Sequence head.
            self.append(EventType::Playhead, json!({ "mix_id": mix.id.to_string(), "position_seconds": end }))?;
            let _defer = self.fill.defer_nudge();
            self.append(EventType::LastHeard, json!({ "mix_id": mix.id.to_string() }))?;
            if let (Some(next), Some(intent_id)) = (next, intent_id) {
                self.continue_to_mix(intent_id, next);
                continued = true;
            }
            if !mix.played {
                self.mark_played(Some(mix.id))?;
                marked_played = true;
            }
        }
        self.mark_listen_sections();

        let mid_album = is_album(&mix)
            && self.pb.playing
            && self.pb.album_index.is_some()
            && !continued
            && !marked_played;
        let current = self.pb.current;
        let position = self.pb.position;
        let outcome = if mid_album && current.is_some() {
            "track_advance"
        } else if continued && current.is_some() && self.pb.playing {
            "release_continue"
        } else {
            "idle"
        };
        Ok(json!({
            "outcome": outcome,
            "mix_id": current.map(|id| id.to_string()),
            "position_seconds": position,
        }))
    }

    /// Play the next assignment Release; on a miss retry once with a fresh next. Errors are
    /// swallowed (the finished Release stays finished; the Shell sees `idle`).
    fn continue_to_mix(&mut self, intent_id: Uuid, mix_id: Uuid) {
        let finished = self.pb.current;
        if self.begin_transport(intent_id, Some(mix_id)).is_ok() {
            return;
        }
        let Some(fallback) = self.next_local_assigned(intent_id, finished, false) else {
            return;
        };
        if fallback != mix_id {
            let _ = self.begin_transport(intent_id, Some(fallback));
        }
    }

    // --- maintenance --------------------------------------------------------------------------------------

    /// Python `commit_fillup_all`: fillup every Intent's Sequence + Assignments, then prune.
    pub(crate) fn commit_fillup_all(&mut self) -> Result<()> {
        let intent_ids: Vec<Uuid> = self.j.state().intents.keys().copied().collect();
        for intent_id in intent_ids {
            let drafts = {
                let state = self.j.state();
                match state.intents.get(&intent_id) {
                    Some(intent) => sequence::fillup_drafts(state, intent, None),
                    None => continue,
                }
            };
            for (event_type, payload) in drafts {
                self.append(event_type, payload)?;
            }
        }
        self.prune_unassigned_files();
        Ok(())
    }

    /// Python `_prune_unassigned_files`: drop local Files no Assignment wants, except the one
    /// playing, the retained previous, and Soft Rejected Releases (kept until Soft turns Hard).
    pub(crate) fn prune_unassigned_files(&mut self) {
        let me = self.me();
        let now = self.now();
        let playing = self.pb.playing.then_some(self.pb.current).flatten();
        let to_remove: Vec<Uuid> = {
            let state = self.j.state();
            let wanted: std::collections::BTreeSet<Uuid> = state
                .intents
                .keys()
                .filter_map(|id| state.assignments.get(&(*id, me)))
                .flat_map(|a| a.mix_ids.iter().copied())
                .collect();
            self.cache
                .local_ids(&state.mixes)
                .into_iter()
                .filter(|id| {
                    if wanted.contains(id) || playing == Some(*id) || self.pb.previous_retained(*id, now)
                    {
                        return false;
                    }
                    !state.mixes.get(id).is_some_and(|m| is_soft_rejected(m, now))
                })
                .collect()
        };
        let mut removed = false;
        if !to_remove.is_empty() {
            let _defer = self.fill.defer_nudge();
            for id in to_remove {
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

    /// Python `_delete_retired_file_if_replaced`: drop a Played / Skipped Release's File once
    /// another assigned Release is local, unless it is still current, still the retained
    /// previous, or still on a local Assignment.
    pub(crate) fn delete_retired_file_if_replaced(&mut self, retired: Uuid) {
        if !self.has_local(retired) || self.pb.current == Some(retired) {
            return;
        }
        if self.pb.previous_retained(retired, self.now()) {
            return;
        }
        let me = self.me();
        let should_remove = {
            let state = self.j.state();
            let assignments: Vec<&Assignment> = state
                .intents
                .keys()
                .filter_map(|id| state.assignments.get(&(*id, me)))
                .collect();
            if assignments.iter().any(|a| a.mix_ids.contains(&retired)) {
                false
            } else {
                assignments
                    .iter()
                    .flat_map(|a| a.mix_ids.iter())
                    .any(|id| *id != retired && state.mixes.get(id).is_some_and(|m| self.cache.has(m)))
            }
        };
        if should_remove && self.cache.remove(retired) {
            let _ = self.announce_presence(retired, false);
            notice::mark(&[Section::Cache]);
        }
    }
}
