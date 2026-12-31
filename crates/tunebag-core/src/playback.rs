//! Shell play signals: transport, playhead, Mark played, Skip, Stop, pause, seek, natural
//! Release end (port of Python `DeviceAgent` transport + `PlaybackSupervisor` for the
//! Shell-hosted decode case; `NullPlayer` means Rust never plays audio itself).
//!
//! * **Decode state is not an Event.** `Playback` is local to this Device: whether Shell is
//!   decoding, the Intent in play, the Release position (`tickPlayhead` live / durable
//!   `reportPlayhead`), the Album track index and the Playlog previous-File cushion. The mesh
//!   **Current Release** and **Listening mode** are Catalog Events (ADR-0017) that every
//!   audible-Play, Pause and Stop verb here publishes; a Peer yield only pauses locally and
//!   never writes them.
//! * **Events are the shared record.** `PLAYHEAD` on durable position reports, `LAST_HEARD` +
//!   `PLAYED` at natural end / Mark played, `SKIPPED` immediately on Skip (no delay). Both carry
//!   the source Intent id (`intent_id`) so Playlog past rows remember where Previous returns.
//!   Catalog keeps one resumable Playhead per Release: near-zero reports do not overwrite a
//!   ≥1s head (Stop / seek / explicit restart force-clear); switching Current flushes the
//!   leaving position when it is resumable.
//! * **Advance** (Skip / Mark played / natural end, ADR-0017): retire the mesh Current into past,
//!   settle the next Current from the **Focused Intent** (local File pulled to front, else
//!   Sequence[0] stopped, else no Current), then Sequence-fillup (background in production so
//!   the Shell reply is not blocked). Never wraps.
//! * **Maintenance.** Played and Skipped run Sequence fillup (the Release leaves the
//!   Sequences, the queue is topped up to the Device hours; the just-retired id is excluded
//!   from that fillup's draws like Drop, so it does not immediately re-enter and starve fresh
//!   Releases), retire the Release's File once a replacement is local, and kick Cache fill.
//!
//! The Journal lock is taken once per invoke (`with_listen`) and passed down as `&mut Journal`,
//! so nested verbs (natural end -> continue -> begin transport) never re-lock.

use std::collections::BTreeSet;
use std::sync::{Arc, Mutex, MutexGuard};

use serde_json::{json, Value};
use uuid::Uuid;

use crate::cache_fill::{CacheFill, PlayView};
use crate::catalog::{CoreError, Result};
use crate::catalog_query::{CatalogQuery, PLAYHEAD_RESUMABLE_MIN_SECONDS};
use crate::deferred_fillup::DeferredFillup;
use crate::event::{EventType, Stamp};
use crate::journal::Journal;
use crate::peer_http::FAST_PLAYER_TIMEOUT;
use crate::notice::{self, Section};
use crate::projection::{Assignment, CatalogState, ListeningMode, Mix, SequenceEntry};
use crate::release_cache::{album_timeline_location, is_album, ReleaseCache};
use crate::sequence;
use crate::catalog_maintenance::CatalogChange;
use crate::session::CoreSession;
use crate::settle_plan::{self, SettlePlan};
use crate::takeover::{self, Takeover, TakeoverSource};

/// Soft Reject window and the Playlog previous-File cushion share one duration.
pub(crate) const SOFT_REJECT_SECONDS: i64 = 300;

/// Shown when the Sequence head is not a complete local File on this Device.
const NOT_LOCAL: &str = "Release not local on this Device yet; Current is the Sequence head, stopped";

/// How an advance retires the Current Release.
#[derive(Clone, Copy)]
enum Retire {
    /// Last heard + Played (`rewind`: reset the playhead to 0:00 first, like Stop).
    Played { rewind: bool },
    /// Sticky Skipped only (no Last heard).
    Skipped,
}

/// What an advance left behind.
pub(crate) struct Advanced {
    pub(crate) retired: Uuid,
    /// New mesh Current; `None` when the Focused Sequence had nothing left.
    pub(crate) current: Option<Uuid>,
    /// True when this Device now decodes `current` (a local File).
    pub(crate) playing: bool,
    pub(crate) message: Option<&'static str>,
}

impl Advanced {
    /// Verb reply. `mixId` is the new Current (`null` when nothing is left).
    pub(crate) fn reply(&self) -> Value {
        let mut out = json!({
            "mixId": self.current.map(|id| id.to_string()),
            "retiredMixId": self.retired.to_string(),
            "playing": self.playing,
        });
        if let Some(message) = self.message {
            out["message"] = json!(message);
        }
        out
    }
}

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

pub(crate) fn unassigned_local_ids_to_prune(
    state: &CatalogState,
    cache: &ReleaseCache,
    local_device_id: Uuid,
    now: Stamp,
    keep: &BTreeSet<Uuid>,
) -> Vec<Uuid> {
    let wanted: BTreeSet<Uuid> = state
        .intents
        .keys()
        .filter_map(|id| state.assignments.get(&(*id, local_device_id)))
        .flat_map(|a| a.mix_ids.iter().copied())
        .collect();
    cache
        .local_ids(&state.mixes)
        .into_iter()
        .filter(|id| {
            if wanted.contains(id) || keep.contains(id) {
                return false;
            }
            // Soft Reject and sticky Playlog past (Played / Skipped) keep File bytes: Previous-
            // restore needs `has_local` until `past_cleared`. Orphans and Hard-Rejected are fair.
            !state.mixes.get(id).is_some_and(|m| {
                is_soft_rejected(m, now) || m.played || m.skipped
            })
        })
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
    /// Playlog ◀ cushion: the Release just left and until when its File is kept.
    previous: Option<(Uuid, Stamp)>,
}

impl Playback {
    pub(crate) fn new() -> Self {
        Self {
            current: None,
            playing: false,
            intent_id: None,
            position: 0.0,
            album_index: None,
            previous: None,
        }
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

    /// Drop the ◀ cushion. Used after Previous-restore parks the displaced Current at
    /// Sequence[1], and when Queue re-places that cushion Release — either way it must
    /// stay upcoming, not demote into Playlog past.
    pub(crate) fn clear_previous(&mut self) {
        self.previous = None;
    }

    /// What `playablePath` needs from listen state.
    pub(crate) fn view(&self, now: Stamp) -> PlayView {
        PlayView {
            current: self.current,
            retained_previous: self.retained_previous(now),
        }
    }
}

/// `beginTransport`'s say on where decode starts.
#[derive(Clone, Copy)]
pub(crate) struct StartFrom {
    /// Seek / restart: start exactly here (never a takeover).
    pub(crate) explicit: Option<f64>,
    /// Resume what the rail shows: the held Playhead at any age unless mode is `stopped`.
    pub(crate) hold_playhead: bool,
}

/// What a validated `playIntent` will play.
struct PlayIntentPlan {
    intent_id: Uuid,
    entries: Vec<SequenceEntry>,
    /// `None` when nothing in the Sequence is local (Current = head, `stopped`).
    target: Option<Uuid>,
}

/// One invoke's view of the Device: the locked Journal, the listen state, and the Cache.
pub(crate) struct Listen<'a> {
    pub(crate) j: &'a mut Journal,
    pub(crate) pb: &'a mut Playback,
    pub(crate) cache: &'a ReleaseCache,
    pub(crate) fill: &'a Arc<CacheFill>,
    /// Runner for deferred fillup-all; `None` runs it on the verb.
    pub(crate) deferred: Option<&'a Arc<DeferredFillup>>,
}

/// Run `f` with the Journal locked for the whole verb.
pub(crate) fn with_listen<R>(session: &mut CoreSession, f: impl FnOnce(&mut Listen) -> Result<R>) -> Result<R> {
    let fill = session.pairing.cache().clone();
    with_locked_listen(&session.journal, &session.playback, &fill, Some(&session.deferred_fillup), f)
}

/// Lock order: Journal, then Playback (same as Peer yield on the listener thread).
/// Snapshot writes are deferred for the whole of `f` (`Journal::hold`) so fillup /
/// advance do not rewrite the disposable Catalog blob per Event.
pub(crate) fn with_locked_listen<R>(
    journal: &Mutex<Journal>,
    playback: &Mutex<Playback>,
    fill: &Arc<CacheFill>,
    deferred: Option<&Arc<DeferredFillup>>,
    f: impl FnOnce(&mut Listen) -> Result<R>,
) -> Result<R> {
    let cache = fill.release_cache().clone();
    let mut journal: MutexGuard<'_, Journal> =
        journal.lock().unwrap_or_else(|poisoned| poisoned.into_inner());
    let mut playback: MutexGuard<'_, Playback> =
        playback.lock().unwrap_or_else(|poisoned| poisoned.into_inner());
    journal.hold(|j| {
        let mut listen = Listen {
            j,
            pb: &mut playback,
            cache: &cache,
            fill,
            deferred,
        };
        f(&mut listen)
    })
}

/// A verb that may take the speaker from a Peer (ADR-0019): `plan` (locked; the verb's own
/// refusals, so a refused verb never silences anyone) names the Peer, its Playhead is fetched
/// with no lock held, then `verb` runs under a fresh lock.
pub(crate) fn with_takeover<R>(
    session: &mut CoreSession,
    plan: impl FnOnce(&mut Listen) -> Result<Option<TakeoverSource>>,
    verb: impl FnOnce(&mut Listen, Option<&Takeover>) -> Result<R>,
) -> Result<R> {
    let source = with_listen(session, plan)?;
    let takeover = takeover::fetch(&session.pairing.sync(), source, FAST_PLAYER_TIMEOUT);
    with_listen(session, |l| verb(l, takeover.as_ref()))
}

/// Seconds into an Album timeline where track `index` starts.
fn track_start(mix: &Mix, index: usize) -> f64 {
    mix.tracks.iter().take(index).map(|t| t.duration_seconds as f64).sum()
}

pub(crate) fn mode_wire(mode: ListeningMode) -> &'static str {
    match mode {
        ListeningMode::Playing => "playing",
        ListeningMode::Paused => "paused",
        ListeningMode::Stopped => "stopped",
    }
}

/// Wire fields for the Device that last set mesh Listening mode (`listening_mode_set` author).
pub(crate) fn listening_device_wire(state: &CatalogState) -> (Value, Value) {
    let id = state.listening_device_id;
    let name = id.and_then(|device_id| state.devices.get(&device_id).map(|d| d.name.clone()));
    (
        id.map(|id| Value::String(id.to_string())).unwrap_or(Value::Null),
        name.map(Value::String).unwrap_or(Value::Null),
    )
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

    /// The Intent this Device plays `mix_id` from, while that Release is its live current.
    pub(crate) fn playing_from(&self, mix_id: Uuid) -> Option<Uuid> {
        self.pb.intent_id.filter(|_| self.pb.current == Some(mix_id))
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

    // --- mesh Current / Listening mode (ADR-0017) ------------------------------------------------

    /// Append `current_release_set` when the Catalog's Current differs (no redundant Events).
    fn publish_current(&mut self, mix: Option<Uuid>) -> Result<()> {
        if self.j.state().current_release_id == mix {
            return Ok(());
        }
        self.append(
            EventType::CurrentReleaseSet,
            json!({ "mix_id": mix.map(|id| id.to_string()) }),
        )
    }

    /// Append `listening_mode_set` when the Catalog's mode differs, or when this
    /// Device is taking over while mode is already the same (so peers learn the
    /// new Listening Device author — without this, takeover while `playing`
    /// leaves `listening_device_id` on the previous speaker).
    fn publish_mode(&mut self, mode: ListeningMode) -> Result<()> {
        let state = self.j.state();
        if state.listening_mode == mode && state.listening_device_id == state.local_device_id {
            return Ok(());
        }
        self.append(EventType::ListeningModeSet, json!({ "mode": mode_wire(mode) }))
    }

    /// Current then mode, one Peer nudge: a Peer must not pull a new Current with the old mode.
    fn publish_listening(&mut self, current: Option<Uuid>, mode: ListeningMode) -> Result<()> {
        let _defer = self.fill.defer_nudge();
        self.publish_current(current)?;
        self.publish_mode(mode)
    }

    /// Reply of every verb that just armed transport on `mix_id`.
    fn armed_reply(&self, intent_id: Uuid, mix_id: Uuid) -> Value {
        json!({
            "mixId": mix_id.to_string(),
            "intentId": intent_id.to_string(),
            "playing": true,
            "positionSeconds": self.pb.position,
        })
    }

    // --- Play intent ----------------------------------------------------------------------------

    /// `playIntent`: make the Focused Intent's Sequence head the mesh Current Release and play it
    /// here (peers yield). `intent_id` defaults to the Catalog's Focused Intent and, when given,
    /// becomes it. `mix_id` is Playlog row ▶: that Release moves to Sequence[0] first (it needs a
    /// local File). Without `mix_id` the first complete local File in the Sequence is pulled to
    /// the front; with none local, Current is Sequence[0] in mode `stopped` plus a message.
    pub(crate) fn play_intent(
        &mut self,
        intent_id: Option<Uuid>,
        mix_id: Option<Uuid>,
        takeover: Option<&Takeover>,
    ) -> Result<Value> {
        let PlayIntentPlan { intent_id, entries, target } = self.check_play_intent(intent_id, mix_id)?;
        let head = entries[0].mix_id;

        let _defer = self.fill.defer_nudge();
        if self.j.state().focused_intent_id != Some(intent_id) {
            self.append(EventType::FocusedIntentSet, json!({ "intent_id": intent_id.to_string() }))?;
            self.delete_adhoc_intents(Some(intent_id))?;
        }
        let Some(target) = target else {
            return self.stop_on_head(intent_id, head);
        };
        if target != head {
            self.pull_to_front(intent_id, &entries, target)?;
        }
        self.flush_leaving_playhead(Some(target))?;
        let begun = self.begin_transport_via(intent_id, Some(target), true, takeover)?;
        Ok(self.armed_reply(intent_id, begun))
    }

    /// Whom `playIntent` would take over from (refuses like the verb).
    pub(crate) fn play_intent_takeover_source(
        &mut self,
        intent_id: Option<Uuid>,
        mix_id: Option<Uuid>,
    ) -> Result<Option<TakeoverSource>> {
        let plan = self.check_play_intent(intent_id, mix_id)?;
        Ok(plan.target.and_then(|target| self.takeover_source(target)))
    }

    /// `playIntent` refusals and Release choice; appends nothing, so a refusal changes nothing.
    fn check_play_intent(&self, intent_id: Option<Uuid>, mix_id: Option<Uuid>) -> Result<PlayIntentPlan> {
        let state = self.j.state();
        let intent_id = intent_id
            .or(state.focused_intent_id)
            .ok_or_else(|| refuse("no focused intent to play"))?;
        CatalogQuery::new(state).intent(intent_id)?;
        let entries: Vec<SequenceEntry> =
            state.sequences.get(&intent_id).map(|s| s.entries.clone()).unwrap_or_default();
        if entries.is_empty() {
            return Err(refuse("intent has an empty sequence"));
        }
        let target = match mix_id {
            Some(id) => {
                self.check_row_play(intent_id, id)?;
                Some(id)
            }
            None => entries.iter().map(|e| e.mix_id).find(|id| self.has_local(*id)),
        };
        Ok(PlayIntentPlan { intent_id, entries, target })
    }

    // --- resume listening -----------------------------------------------------------------------

    /// `resumeListening`: resume the paused mesh Current on this Device (peers yield). Never
    /// picks another Release, unlike Play intent.
    pub(crate) fn resume_listening(&mut self, takeover: Option<&Takeover>) -> Result<Value> {
        let (intent_id, current) = self.check_resume()?;
        // The paused Playhead holds however long the pause lasted: no auto-resume age gate.
        let start = self.query().held_position_seconds(current);
        let live = takeover.and_then(|t| t.position_for(current));
        self.arm_transport_at(intent_id, current, start, live, false)?;
        Ok(self.armed_reply(intent_id, current))
    }

    /// Whom `resumeListening` would take over from (refuses like the verb).
    pub(crate) fn resume_takeover_source(&mut self) -> Result<Option<TakeoverSource>> {
        let (_, current) = self.check_resume()?;
        Ok(self.takeover_source(current))
    }

    /// `resumeListening` refusals: yields the Intent and the paused mesh Current to resume.
    fn check_resume(&self) -> Result<(Uuid, Uuid)> {
        let current = self.current_release().ok_or_else(|| refuse("no current release to resume"))?;
        if self.j.state().listening_mode != ListeningMode::Paused {
            return Err(refuse("listening mode is not paused"));
        }
        // The Intent this Device plays it from, else the Focused one, else one that lists it.
        let intent_id = {
            let state = self.j.state();
            [self.playing_from(current), state.focused_intent_id]
                .into_iter()
                .flatten()
                .find(|id| state.intents.contains_key(id))
                .or_else(|| self.query().intent_listing_mix(current))
                .ok_or_else(|| refuse("no intent to resume the Current Release in"))?
        };
        if !self.has_local(current) {
            return Err(refuse("mix has no local file"));
        }
        Ok((intent_id, current))
    }

    // --- Previous-restore ---------------------------------------------------------------------

    /// `previousRestore` (ADR-0017): Previous on a Playlog past row. Clears sticky Played / Skipped
    /// (`past_cleared`), places the Release at Sequence[0] of the **Focused Intent** when its
    /// filter matches (else source Intent, else any matching), parks the displaced mesh Current
    /// at Sequence[1] of the Intent that lists it, Focuses that Intent when needed, makes the
    /// restored Release Current in mode `playing` and asks Peers to yield. Restarts from 0:00.
    /// The parked Current is not kept as the ◀ cushion (Playlog would demote it to past −1).
    /// All checks run before any Event.
    pub(crate) fn previous_restore(&mut self, mix_id: Uuid) -> Result<Value> {
        let (intent_id, entries, retire) = self.check_restore(mix_id)?;
        // Capture before Sequence / Current mutate: the live Current (if any other Release) and
        // the Intent that owns it in Sequence, so we can park it at that Intent's [1].
        let displaced = self.j.state().current_release_id.filter(|&c| c != mix_id).and_then(|c| {
            self.query().intent_listing_mix(c).map(|owner| (owner, c))
        });

        let _defer = self.fill.defer_nudge();
        // Leaving a Release this Device is decoding: keep where it was.
        self.flush_leaving_playhead(Some(mix_id))?;
        if retire {
            self.append(EventType::PastCleared, json!({ "mix_id": mix_id.to_string() }))?;
        }
        if self.playhead_seconds(mix_id).is_some_and(|p| p >= PLAYHEAD_RESUMABLE_MIN_SECONDS) {
            self.append(EventType::Playhead, json!({ "mix_id": mix_id.to_string(), "position_seconds": 0.0 }))?;
        }
        // Rebuild from the Catalog now that Played / Skipped are gone (fillup dropped the Release).
        let entries = if retire {
            self.j.state().sequences.get(&intent_id).map(|s| s.entries.clone()).unwrap_or(entries)
        } else {
            entries
        };
        self.pull_to_front(intent_id, &entries, mix_id)?;
        // Same-Intent restore already leaves the displaced Current at [1] via pull_to_front; this
        // covers the cross-Intent case (and is a no-op when already at [1] or alone).
        if let Some((owner, current)) = displaced {
            self.park_at_sequence_one(owner, current)?;
        }
        if self.j.state().focused_intent_id != Some(intent_id) {
            self.append(EventType::FocusedIntentSet, json!({ "intent_id": intent_id.to_string() }))?;
            self.delete_adhoc_intents(Some(intent_id))?;
        }
        let begun = self.begin_transport_via(intent_id, Some(mix_id), true, None)?;
        // begin_transport records the displaced Current as the ◀ cushion; clear it so Playlog
        // keeps that Release at Sequence +1 instead of past −1.
        self.pb.clear_previous();
        Ok(self.armed_reply(intent_id, begun))
    }

    /// Previous-restore rules: a past (or just-left) Release that is not Rejected, has a local
    /// File and has an Intent to return to. Yields `(Intent, its Sequence entries, sticky?)`.
    fn check_restore(&self, mix_id: Uuid) -> Result<(Uuid, Vec<SequenceEntry>, bool)> {
        let state = self.j.state();
        let mix = self.query().mix(mix_id)?;
        if mix.rejected {
            return Err(refuse("rejected Release cannot be restored"));
        }
        let sticky = mix.played || mix.skipped;
        if !sticky && !self.pb.previous_retained(mix_id, self.now()) {
            return Err(refuse("Release is not in the Playlog past"));
        }
        if !self.has_local(mix_id) {
            return Err(refuse("mix has no local file"));
        }
        // Browsed/Focused Intent first when its filter takes the mix (Playlog Queue/Previous
        // stay on the Intent the listener is looking at); else source; else any matching.
        let intent_id = [state.focused_intent_id, state.past_source_intents.get(&mix_id).copied()]
            .into_iter()
            .flatten()
            .chain(state.intents.keys().copied())
            .find(|id| state.intents.get(id).is_some_and(|i| sequence::matches_filter(mix, i)))
            .ok_or_else(|| refuse("no intent to restore the Release into"))?;
        let entries = state.sequences.get(&intent_id).map(|s| s.entries.clone()).unwrap_or_default();
        Ok((intent_id, entries, sticky))
    }

    /// Move `target` to the front of the Intent's Sequence (fillup Events, then prune).
    fn pull_to_front(&mut self, intent_id: Uuid, entries: &[SequenceEntry], target: Uuid) -> Result<()> {
        let placed = sequence::place_in_sequence(entries, &self.j.state().mixes[&target], "front", None);
        self.sequence_committer().apply_fillup(intent_id, Some(&placed), None)?;
        self.prune_unassigned_files_keeping(Some(target));
        Ok(())
    }

    /// Move `mix_id` to Sequence[1] of `intent_id` (insert after the new head). No-op when it is
    /// already at [1], missing from the Sequence, or the only entry (cannot sit at [1] alone).
    fn park_at_sequence_one(&mut self, intent_id: Uuid, mix_id: Uuid) -> Result<()> {
        let placed = {
            let state = self.j.state();
            let Some(entries) = state.sequences.get(&intent_id).map(|s| s.entries.clone()) else {
                return Ok(());
            };
            let Some(pos) = entries.iter().position(|e| e.mix_id == mix_id) else {
                return Ok(());
            };
            if pos == 1 {
                return Ok(());
            }
            let Some(anchor) = entries.iter().map(|e| e.mix_id).find(|&id| id != mix_id) else {
                return Ok(());
            };
            sequence::place_in_sequence(&entries, &state.mixes[&mix_id], "front", Some(anchor))
        };
        self.sequence_committer().apply_fillup(intent_id, Some(&placed), None)
    }

    /// Row ▶ rules: the Release must be playable here and eligible for this Intent's Sequence.
    fn check_row_play(&self, intent_id: Uuid, mix_id: Uuid) -> Result<()> {
        let state = self.j.state();
        let mix = self.query().mix(mix_id)?;
        if mix.rejected {
            return Err(refuse("rejected Release cannot be played"));
        }
        if mix.played || mix.skipped {
            return Err(refuse("Played or Skipped Release: use Previous on its past row"));
        }
        if !sequence::matches_filter(mix, &state.intents[&intent_id]) {
            return Err(refuse("Release does not match Intent filter"));
        }
        if !self.has_local(mix_id) {
            return Err(refuse("mix has no local file"));
        }
        Ok(())
    }

    /// Nothing local in the Focused Sequence: Current = Sequence[0], mode `stopped`, and this
    /// Device stops decoding whatever it had. Cache fill is kicked for the head.
    fn stop_on_head(&mut self, intent_id: Uuid, head: Uuid) -> Result<Value> {
        self.publish_listening(Some(head), ListeningMode::Stopped)?;
        let position = self.query().resume_position_seconds(head, self.now());
        self.set_playback_current(Some(intent_id), Some(head), false, position, None);
        self.mark_listen_sections();
        self.request_fill();
        Ok(json!({
            "mixId": head.to_string(),
            "intentId": intent_id.to_string(),
            "playing": false,
            "positionSeconds": self.pb.position,
            "message": NOT_LOCAL,
        }))
    }

    /// Local decode + Metered current after mesh publish. Records the ◀ cushion when leaving
    /// another Release. Callers still own `publish_listening`, fill kick, and peer yield.
    fn set_playback_current(
        &mut self,
        intent_id: Option<Uuid>,
        current: Option<Uuid>,
        playing: bool,
        position: f64,
        album_index: Option<usize>,
    ) {
        let now = self.now();
        if let Some(previous) = self.pb.current.filter(|&p| Some(p) != current) {
            self.pb.record_advance(previous, now);
        }
        self.pb.playing = playing;
        self.pb.intent_id = intent_id;
        self.pb.current = current;
        self.pb.position = position;
        self.pb.album_index = album_index;
        self.fill.set_current_mix(current);
    }

    // --- begin transport ---------------------------------------------------------------------

    /// Python `_prepare_play_transport`: validate and pick the Release and its start position.
    ///
    /// `via_sequence` (Play intent / row ▶): any Release in the Intent's Sequence may play, so a
    /// Device with no hours for the Intent can still play a local File from it.
    fn prepare_transport(
        &mut self,
        intent_id: Uuid,
        mix_id: Option<Uuid>,
        via_sequence: bool,
    ) -> Result<(Uuid, f64)> {
        self.query().intent(intent_id)?;
        let assigned: Vec<Uuid> = match self.assignment(intent_id) {
            Some(a) if !a.mix_ids.is_empty() => a.mix_ids.clone(),
            _ if via_sequence => Vec::new(),
            // Defer empty-assignment refuse until target is known: mesh Current with a local
            // File is beginable even with zero hours on this Device (cold Player ▶).
            _ => Vec::new(),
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
        let mesh_current_ok = local && self.j.state().current_release_id == Some(target);
        let explicit_local_ok = mix_id.is_some()
            && local
            && target_mix.is_some_and(|m| {
                retained_ok || self.pb.current == Some(target) || mesh_current_ok || m.played
            });
        let in_sequence = via_sequence
            && self
                .j
                .state()
                .sequences
                .get(&intent_id)
                .is_some_and(|s| s.entries.iter().any(|e| e.mix_id == target));
        if assigned.is_empty()
            && !via_sequence
            && !retained_ok
            && !explicit_local_ok
            && !mesh_current_ok
        {
            return Err(refuse("intent has no assignment on this device"));
        }
        if !assigned.contains(&target)
            && !retained_ok
            && !explicit_local_ok
            && !in_sequence
            && !mesh_current_ok
        {
            return Err(refuse("mix is not in this device's assignment"));
        }
        if !local {
            // Soft miss: never kick a fill from the transport path.
            return Err(refuse("mix has no local file"));
        }
        let start = self.query().resume_position_seconds(target, self.now());
        Ok((target, start))
    }

    /// `beginTransport`: arm Shell-hosted decode of a Release (no audio child on this side).
    ///
    /// Start position: `from` (an explicit one wins over everything), else a takeover Peer's
    /// Playhead, else the Event-log Playhead.
    pub(crate) fn begin_transport(
        &mut self,
        intent_id: Uuid,
        mix_id: Option<Uuid>,
        from: StartFrom,
        takeover: Option<&Takeover>,
    ) -> Result<Value> {
        let (target, mut start) = self.prepare_transport(intent_id, mix_id, false)?;
        if from.hold_playhead && self.j.state().listening_mode != ListeningMode::Stopped {
            start = self.query().held_position_seconds(target);
        }
        self.flush_leaving_playhead(Some(target))?;
        let live = from.explicit.or_else(|| takeover.and_then(|t| t.position_for(target)));
        // Explicit seek/restart may force-clear a young Playhead; stale bookmarks stay.
        self.arm_transport_at(intent_id, target, start, live, from.explicit.is_some())?;
        Ok(self.armed_reply(intent_id, target))
    }

    /// Whom `beginTransport` would take over from (refuses like the verb).
    pub(crate) fn begin_takeover_source(
        &mut self,
        intent_id: Uuid,
        mix_id: Option<Uuid>,
        from: StartFrom,
    ) -> Result<Option<TakeoverSource>> {
        let (target, _) = self.prepare_transport(intent_id, mix_id, false)?;
        Ok(from.explicit.is_none().then(|| self.takeover_source(target)).flatten())
    }

    fn begin_transport_via(
        &mut self,
        intent_id: Uuid,
        mix_id: Option<Uuid>,
        via_sequence: bool,
        takeover: Option<&Takeover>,
    ) -> Result<Uuid> {
        let (target, start) = self.prepare_transport(intent_id, mix_id, via_sequence)?;
        let live = takeover.and_then(|t| t.position_for(target));
        self.arm_transport_at(intent_id, target, start, live, false)?;
        Ok(target)
    }

    /// Arm at `live` (a Peer's Playhead or the caller's explicit start), else at `fallback`.
    /// A `live` start is committed as `PLAYHEAD`, unless it is near-zero and would wipe a
    /// resumable Catalog Playhead (stale bookmark, or any ≥1s head on a non-forced arm).
    fn arm_transport_at(
        &mut self,
        intent_id: Uuid,
        target: Uuid,
        fallback: f64,
        live: Option<f64>,
        force_near_zero: bool,
    ) -> Result<()> {
        let Some(live) = live else {
            return self.arm_transport(intent_id, target, fallback);
        };
        let duration = self.j.state().mixes.get(&target).map_or(0.0, |m| m.duration_seconds as f64);
        let start = clamp_seek_position(live, duration);
        let existing = self.playhead_seconds(target).unwrap_or(0.0);
        let keep_resumable = start < PLAYHEAD_RESUMABLE_MIN_SECONDS
            && existing >= PLAYHEAD_RESUMABLE_MIN_SECONDS
            && (!force_near_zero || self.query().bookmark_seconds(target, self.now()).is_some());
        // One Peer nudge, after the PLAYHEAD is in the log.
        let _defer = self.fill.defer_nudge();
        self.arm_transport(intent_id, target, start)?;
        if !keep_resumable {
            if force_near_zero && start < PLAYHEAD_RESUMABLE_MIN_SECONDS {
                self.force_playhead(start)?;
            } else {
                self.report_playhead(start)?;
            }
        }
        Ok(())
    }

    /// Durable-commit the Release we are leaving when switching Current (Skip / Play intent /
    /// begin on another mix). Near-zero is ignored so a 0:00 arm does not wipe a resumable head.
    fn flush_leaving_playhead(&mut self, next: Option<Uuid>) -> Result<()> {
        let Some(leaving) = self.pb.current.filter(|&c| Some(c) != next) else {
            return Ok(());
        };
        if self.pb.position < PLAYHEAD_RESUMABLE_MIN_SECONDS {
            return Ok(());
        }
        // report_playhead uses pb.current; it is still `leaving` here.
        debug_assert_eq!(self.pb.current, Some(leaving));
        self.report_playhead(self.pb.position)?;
        Ok(())
    }

    /// Publish mesh Current + `playing`, arm local decode state and ask Peers to yield.
    fn arm_transport(&mut self, intent_id: Uuid, target: Uuid, start: f64) -> Result<()> {
        // Mesh Current + mode first, so a failed append leaves local transport untouched.
        self.publish_listening(Some(target), ListeningMode::Playing)?;
        let album_index = self
            .j
            .state()
            .mixes
            .get(&target)
            .filter(|m| is_album(m) && !m.tracks.is_empty())
            .map(|m| album_timeline_location(m, start).0);
        self.set_playback_current(Some(intent_id), Some(target), true, start, album_index);
        self.mark_listen_sections();
        self.request_fill();
        // Best-effort: ask Peers to yield audio (never blocks / fails local Play).
        self.fill.request_peers_yield();
        Ok(())
    }

    // --- playhead / seek / pause / stop ------------------------------------------------------

    /// `tickPlayhead`: update the in-memory Playhead for Peer playhead / yield (ADR-0019
    /// follow-up). No Event, no notice — Shell still durable-`reportPlayhead`s on the throttle.
    pub(crate) fn tick_playhead(&mut self, position: f64) -> Result<f64> {
        let mix_id = self.pb.current.ok_or_else(|| refuse("no current mix"))?;
        let located = self.album_index_at(mix_id, position)?;
        self.pb.position = position;
        self.apply_album_index_from_playhead(located);
        Ok(position)
    }

    /// `reportPlayhead`: write `PLAYHEAD` for the current Release (mid-play; never completion)
    /// and return the **projected** position (a Peer's later Playhead may win the merge).
    /// Near-zero reports do not overwrite a resumable Catalog Playhead (Stop / seek / explicit
    /// restart use [`Self::force_playhead`] instead).
    pub(crate) fn report_playhead(&mut self, position: f64) -> Result<f64> {
        self.write_playhead(position, false)
    }

    /// Always write `PLAYHEAD` (Stop rewind, seek, explicit restart at 0:00).
    fn force_playhead(&mut self, position: f64) -> Result<f64> {
        self.write_playhead(position, true)
    }

    fn write_playhead(&mut self, position: f64, force: bool) -> Result<f64> {
        let mix_id = self.pb.current.ok_or_else(|| refuse("no current mix"))?;
        let located = self.album_index_at(mix_id, position)?;
        self.pb.position = position;
        if !force
            && position < PLAYHEAD_RESUMABLE_MIN_SECONDS
            && self
                .playhead_seconds(mix_id)
                .is_some_and(|p| p >= PLAYHEAD_RESUMABLE_MIN_SECONDS)
        {
            self.apply_album_index_from_playhead(located);
            return Ok(self.playhead_seconds(mix_id).unwrap_or(position));
        }
        self.append(
            EventType::Playhead,
            json!({ "mix_id": mix_id.to_string(), "position_seconds": position }),
        )?;
        self.apply_album_index_from_playhead(located);
        Ok(self.playhead_seconds(mix_id).unwrap_or(position))
    }

    fn album_index_at(&self, mix_id: Uuid, position: f64) -> Result<Option<usize>> {
        let mix = self.query().mix(mix_id)?;
        Ok((is_album(mix) && !mix.tracks.is_empty())
            .then(|| album_timeline_location(mix, position).0))
    }

    /// Keep the track index aligned with the playhead, but never jump *forward* from a
    /// tick alone: an exact track boundary maps to the next track, which would make natural
    /// end skip a track. `seek` sets the index explicitly.
    fn apply_album_index_from_playhead(&mut self, located: Option<usize>) {
        match located {
            Some(index) if self.pb.album_index.is_none_or(|current| index <= current) => {
                self.pb.album_index = Some(index);
            }
            Some(_) => {}
            None => self.pb.album_index = None,
        }
    }

    /// `seek`: clamp, write the Playhead, align the Album track. Shell restarts decode itself.
    pub(crate) fn seek(&mut self, position: f64) -> Result<f64> {
        let mix_id = self.pb.current.ok_or_else(|| refuse("no current mix"))?;
        let mix = self.query().mix(mix_id)?;
        let pos = clamp_seek_position(position, mix.duration_seconds as f64);
        let index = (is_album(mix) && !mix.tracks.is_empty()).then(|| album_timeline_location(mix, pos).0);
        let head = self.force_playhead(pos)?;
        self.pb.album_index = index;
        notice::mark(&[Section::Player]);
        Ok(head)
    }

    /// `pause`: commit the playhead (explicit position, else the last reported one), keep the
    /// current Release and Intent for resume.
    /// Writes mesh Listening mode `paused` (this Device's own Pause, not a Peer yield).
    pub(crate) fn pause(&mut self, position: Option<f64>) -> Result<()> {
        self.pause_local(position)?;
        if self.pb.current.is_some() {
            self.publish_mode(ListeningMode::Paused)?;
        }
        Ok(())
    }

    /// Local half of Pause: commit the playhead and stop decoding. A Peer yield uses only this:
    /// the Device that took the speaker owns the mesh mode.
    fn pause_local(&mut self, position: Option<f64>) -> Result<()> {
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
        self.pause_local(None)?;
        Ok(true)
    }

    /// `stop`: rewind the current Release to 0:00, mesh mode `stopped`; never marks Played.
    /// Current and the mesh Focused Intent are kept (only this Device's Intent-in-play clears).
    pub(crate) fn stop(&mut self) -> Result<()> {
        if self.pb.current.is_some() {
            self.force_playhead(0.0)?;
            self.publish_mode(ListeningMode::Stopped)?;
        }
        self.pb.playing = false;
        self.pb.intent_id = None;
        self.pb.album_index = None;
        // Keep `current` for cushion semantics, but Metered allowlist follows live transport.
        self.fill.set_current_mix(self.pb.current);
        // Expiry may have deferred deletion of the Release that was playing.
        self.prune_unassigned_files();
        self.mark_listen_sections();
        Ok(())
    }

    // --- Mark played / Skip / natural end (advance, ADR-0017) --------------------------------

    /// The mesh Current Release (Catalog): what Skip / Mark played retire, on any Device.
    pub(crate) fn current_release(&self) -> Option<Uuid> {
        self.j.state().current_release_id
    }

    /// `mark_played(mix_id)`: append `PLAYED` once, then Played maintenance. Does not stop or advance.
    /// Nudges Peers only after fillup `SEQUENCE_BUILT` is durable so they never pull Played alone.
    pub(crate) fn mark_played(&mut self, mix_id: Option<Uuid>) -> Result<Uuid> {
        let target = mix_id.or(self.pb.current).ok_or_else(|| refuse("no mix to mark played"))?;
        let already = self.query().mix(target)?.played;
        if !already {
            let _defer = self.fill.defer_nudge();
            self.append(EventType::Played, json!({ "mix_id": target.to_string() }))?;
            self.after_catalog_change(CatalogChange::Retired(target))?;
        }
        Ok(target)
    }

    /// Player "Mark played": retire the mesh Current as Last heard + Played, then advance.
    pub(crate) fn mark_played_and_continue(&mut self, intent_hint: Option<Uuid>) -> Result<Advanced> {
        let retired = self.current_release().ok_or_else(|| refuse("no mix to mark played"))?;
        self.advance(retired, Retire::Played { rewind: true }, intent_hint)
    }

    /// `skip`: retire the mesh Current as an immediate sticky `SKIPPED` (no Last heard, no
    /// delay), then advance.
    pub(crate) fn skip(&mut self, intent_hint: Option<Uuid>) -> Result<Advanced> {
        let retired = self.current_release().ok_or_else(|| refuse("no current release to skip"))?;
        self.advance(retired, Retire::Skipped, intent_hint)
    }

    /// Player Reject: `MIX_REJECTED` + fillup + settle next Current. No sticky Skipped / Played /
    /// Last heard. Soft Reject keeps File bytes (no retire-delete); Soft → Hard stays on the
    /// Soft window. Idempotent Reject Event when already Rejected; still advances.
    pub(crate) fn reject_and_continue(&mut self, intent_hint: Option<Uuid>) -> Result<Advanced> {
        let retired = self
            .current_release()
            .ok_or_else(|| refuse("no current release to reject"))?;
        self.query().mix(retired)?;
        let source = self.source_intent(retired, intent_hint);
        let focus = {
            let state = self.j.state();
            [state.focused_intent_id, intent_hint, source]
                .into_iter()
                .flatten()
                .find(|id| state.intents.contains_key(id))
        };
        let _defer = self.fill.defer_nudge();
        self.commit_reject_file_deletes();
        if self.pb.current == Some(retired) {
            self.report_playhead(self.pb.position)?;
        }
        if !self.j.state().mixes[&retired].rejected {
            self.append(
                EventType::MixRejected,
                json!({ "mix_id": retired.to_string() }),
            )?;
        }
        // Settle before fillup so Shell can arm decode without waiting on SEQUENCE_BUILT.
        // Rejected (not Retired): Soft Reject keeps File bytes; Hard delete is the Soft window
        // sweep — never Played/Skipped `delete_retired_file_if_replaced`.
        let (current, playing, message) = self.settle_on_focus(retired, focus)?;
        self.mark_listen_sections();
        self.after_catalog_change(CatalogChange::Rejected(retired))?;
        Ok(Advanced {
            retired,
            current,
            playing,
            message,
        })
    }

    /// The Intent a retiring Release is remembered under in Playlog past: the one this Device
    /// played it from, else the caller's, else the Focused one, else any Intent that lists it.
    fn source_intent(&self, mix_id: Uuid, hint: Option<Uuid>) -> Option<Uuid> {
        let state = self.j.state();
        let lists = |intent: &Uuid| {
            state.sequences.get(intent).is_some_and(|s| s.entries.iter().any(|e| e.mix_id == mix_id))
        };
        let candidates: Vec<Uuid> = [self.playing_from(mix_id), hint, state.focused_intent_id]
            .into_iter()
            .flatten()
            .filter(|id| state.intents.contains_key(id))
            .collect();
        candidates
            .iter()
            .copied()
            .find(lists)
            .or_else(|| state.intents.keys().copied().find(lists))
            .or_else(|| candidates.first().copied())
    }

    /// Retire `retired` into Playlog past, settle the next Current on the **Focused Intent**,
    /// then Sequence-fillup (inline in tests; background in production). A Focus Event is never
    /// written here. Without a Focus the Intent the Release was in decides. Never wraps.
    fn advance(&mut self, retired: Uuid, how: Retire, intent_hint: Option<Uuid>) -> Result<Advanced> {
        let mix = self.query().mix(retired)?.clone();
        let source = self.source_intent(retired, intent_hint);
        let focus = {
            let state = self.j.state();
            [state.focused_intent_id, intent_hint, source]
                .into_iter()
                .flatten()
                .find(|id| state.intents.contains_key(id))
        };
        // Peer nudge waits until fillup SEQUENCE_BUILT (a deferred pass holds its own guard).
        let _defer = self.fill.defer_nudge();
        if self.pb.current == Some(retired) {
            match how {
                // Reset like Stop so a re-listen from the past row starts at 0:00.
                Retire::Played { rewind: true } => {
                    self.force_playhead(0.0)?;
                }
                Retire::Skipped => {
                    self.report_playhead(self.pb.position)?;
                }
                Retire::Played { rewind: false } => {}
            }
        }
        let payload = json!({ "mix_id": retired.to_string(), "intent_id": source.map(|id| id.to_string()) });
        let recorded = self.j.state().past_source_intents.get(&retired).copied();
        match how {
            Retire::Played { .. } => {
                self.append(EventType::LastHeard, json!({ "mix_id": retired.to_string() }))?;
                if !mix.played || recorded != source {
                    self.append(EventType::Played, payload)?;
                }
            }
            Retire::Skipped => {
                if !mix.skipped || recorded != source {
                    self.append(EventType::Skipped, payload)?;
                }
            }
        }
        // Settle first: Shell arms decode from the reply without waiting on every Intent fillup.
        let (current, playing, message) = self.settle_on_focus(retired, focus)?;
        self.mark_listen_sections();
        self.after_catalog_change(CatalogChange::Retired(retired))?;
        Ok(Advanced { retired, current, playing, message })
    }

    /// Next Current from the Focused Intent's Sequence (retired Release excluded): the first
    /// complete local File, pulled to the front; with none local the head stays Current but
    /// `stopped`; an empty Sequence leaves no Current.
    fn settle_on_focus(
        &mut self,
        retired: Uuid,
        focus: Option<Uuid>,
    ) -> Result<(Option<Uuid>, bool, Option<&'static str>)> {
        let entries: Vec<SequenceEntry> = focus
            .and_then(|id| self.j.state().sequences.get(&id))
            .map(|s| s.entries.iter().filter(|e| e.mix_id != retired).cloned().collect())
            .unwrap_or_default();
        let plan = settle_plan::settle_plan(focus, &entries, |id| self.has_local(id));
        self.apply_settle(plan, &entries)
    }

    /// Apply a [`SettlePlan`]: mesh + local decode only (callers own retire Events and fillup).
    fn apply_settle(
        &mut self,
        plan: SettlePlan,
        entries: &[SequenceEntry],
    ) -> Result<(Option<Uuid>, bool, Option<&'static str>)> {
        match plan {
            SettlePlan::Clear => {
                self.clear_current()?;
                Ok((
                    None,
                    false,
                    Some("Nothing left in the focused Sequence; stopped"),
                ))
            }
            SettlePlan::StopOnHead { focus, head } => {
                self.stop_on_head(focus, head)?;
                Ok((Some(head), false, Some(NOT_LOCAL)))
            }
            SettlePlan::Play {
                focus,
                target,
                pull_needed,
            } => {
                if pull_needed {
                    self.pull_to_front(focus, entries, target)?;
                }
                match self.begin_transport_via(focus, Some(target), true, None) {
                    Ok(begun) => Ok((Some(begun), true, None)),
                    Err(_) => {
                        // The File vanished or was refused between the check and the arm.
                        let head = entries[0].mix_id;
                        self.stop_on_head(focus, head)?;
                        Ok((Some(head), false, Some(NOT_LOCAL)))
                    }
                }
            }
        }
    }

    /// No Current Release left: mesh Current cleared and mode `stopped`; the decode on this
    /// Device is gone too.
    fn clear_current(&mut self) -> Result<()> {
        self.publish_listening(None, ListeningMode::Stopped)?;
        self.set_playback_current(None, None, false, 0.0, None);
        Ok(())
    }

    // --- natural end ----------------------------------------------------------------------------------

    /// `reportReleaseEnd`: the Shell's decode reached the end of the file. Advances to the next
    /// Album track, or finishes the Release (playhead at the end + Last heard + Played, then the
    /// same advance as Mark played). The Shell reloads decode from the outcome.
    pub(crate) fn release_end(&mut self) -> Result<Value> {
        let idle = json!({ "outcome": "idle", "mix_id": null, "position_seconds": 0.0 });
        let Some(mix_id) = self.pb.current else {
            return Ok(idle);
        };
        let Some(mix) = self.j.state().mixes.get(&mix_id).cloned() else {
            return Ok(idle);
        };
        // A yielded Device's decode can end after another Device made a different Release the mesh
        // Current: retiring either would Mark / advance the wrong Release (ADR-0017).
        if self.current_release().is_some_and(|mesh| mesh != mix_id) {
            return Ok(idle);
        }
        // Shell owns the natural-end signal; a pause / OS race can clear `playing` first.
        self.pb.playing = true;
        let previous = self.playhead_seconds(mix_id).unwrap_or(0.0);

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
                self.mark_listen_sections();
                return Ok(json!({
                    "outcome": "track_advance",
                    "mix_id": mix_id.to_string(),
                    "position_seconds": timeline,
                }));
            }
        }

        let end = mix.duration_seconds as f64;
        self.pb.position = end;
        self.pb.album_index = None;
        self.append(EventType::Playhead, json!({ "mix_id": mix.id.to_string(), "position_seconds": end }))?;
        let hint = self.pb.intent_id;
        let advanced = self.advance(mix_id, Retire::Played { rewind: false }, hint)?;
        Ok(json!({
            "outcome": if advanced.playing { "release_continue" } else { "idle" },
            "mix_id": advanced.current.map(|id| id.to_string()),
            "position_seconds": self.pb.position,
        }))
    }

    // --- maintenance --------------------------------------------------------------------------------------

    /// Python `_prune_unassigned_files`: drop local Files no Assignment wants, except the one
    /// playing, the retained previous, and Soft Rejected Releases (kept until Soft turns Hard).
    pub(crate) fn prune_unassigned_files(&mut self) {
        self.prune_unassigned_files_keeping(None);
    }

    /// Prune, but never the Release a verb is about to make Current (`keep`): it may sit in a
    /// Sequence no local Assignment covers (zero hours for that Intent on this Device).
    fn prune_unassigned_files_keeping(&mut self, keep: Option<Uuid>) {
        let me = self.me();
        let now = self.now();
        let mut keep_set = BTreeSet::new();
        if let Some(id) = self.pb.playing.then_some(self.pb.current).flatten() {
            keep_set.insert(id);
        }
        if let Some(id) = keep {
            keep_set.insert(id);
        }
        if let Some((id, until)) = self.pb.previous_entry() {
            if now < until {
                keep_set.insert(id);
            }
        }
        let to_remove = {
            let state = self.j.state();
            unassigned_local_ids_to_prune(state, self.cache, me, now, &keep_set)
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

    /// Drop a retired Release's File once another assigned Release is local, unless it is still
    /// Current, the ◀ cushion, sticky Playlog past (Played / Skipped — Previous-restore needs
    /// the File until `past_cleared`), on a local Assignment, or Rejected (Soft bytes stay until
    /// the Soft window sweep; Player Reject uses `CatalogChange::Rejected` and never reaches here).
    pub(crate) fn delete_retired_file_if_replaced(&mut self, retired: Uuid) {
        if !self.has_local(retired) || self.pb.current == Some(retired) {
            return;
        }
        if self.pb.previous_retained(retired, self.now()) {
            return;
        }
        if self.j.state().mixes.get(&retired).is_some_and(|m| m.played || m.skipped || m.rejected) {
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
