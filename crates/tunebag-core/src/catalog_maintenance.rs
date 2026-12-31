//! Catalog maintenance: the device-local follow-up after a Catalog change. It alone maps the
//! reason to Sequence rebuild or Sequence fillup, decides retire and Cache-fill kicks, and calls
//! SequenceCommitter for the drafts / append / prune. Verbs append their own Events, settle what
//! must not wait, then report a [`CatalogChange`]. Drop and Queue are not reasons: SequenceCommitter
//! owns them end to end. Sync defer and view-notice batching stay with the callers.

use std::collections::BTreeSet;
use std::sync::{Arc, Mutex, MutexGuard};

use uuid::Uuid;

use crate::cache_fill::{CacheFill, Retention};
use crate::catalog::Result;
use crate::journal::Journal;
use crate::playback::{with_locked_listen, Listen, Playback};
use crate::sequence_committer;

pub(crate) enum CatalogChange {
    /// An advance verb or Mark played took this Release out of the queues: fillup off the verb.
    Retired(Uuid),
    /// Reject (`mixReject` or Player `rejectAndContinue`): fillup deferred off the verb
    /// (same runner as Retired). Soft Reject keeps File bytes until the Soft→Hard sweep.
    Rejected(Uuid),
    /// First-boot Explore: full redraw; the empty Catalog has nothing to pack yet.
    IntentSeeded(Uuid),
    /// New Intent (adhoc artist listen included): full redraw.
    IntentCreated(Uuid),
    /// Explicit Regenerate sequence: full redraw.
    IntentRegenerated(Uuid),
    /// Intent fields or device hours changed: fillup, queued order kept.
    IntentEdited(Uuid),
    /// Device hours lapsed: fillup; the Sync that noticed kicks Cache fill itself.
    HoursExpired(Uuid),
    /// Artist delete removed Releases: fillup, not a redraw.
    ArtistDeleted,
    /// Artist add / refresh brought Releases in: redraw Intents without a usable Assignment.
    ArtistIngested,
    /// Sync pass ended: also redraw under-budget Intents, and always kick Cache fill.
    Synced,
}

impl Listen<'_> {
    /// Call once the verb has appended its Events and settled what must not wait.
    pub(crate) fn after_catalog_change(&mut self, change: CatalogChange) -> Result<()> {
        match change {
            // No File delete for either: Played / Skipped keep bytes until `past_cleared`, Soft
            // Rejected until the Soft window ends. Both are already draw-ineligible or past; the
            // exclude matches Drop / Skip shape.
            CatalogChange::Retired(mix_id) | CatalogChange::Rejected(mix_id) => {
                let gone = BTreeSet::from([mix_id]);
                // On the verb when fillup is inline (tests), there is no runner, or no thread
                // could start.
                if !self.sequence_committer().defer_fillup_all(&gone) {
                    self.sequence_committer().commit_fillup_all(Some(&gone))?;
                    self.request_fill();
                }
            }
            CatalogChange::IntentSeeded(intent_id) => {
                self.sequence_committer().commit_rebuild(intent_id)?;
            }
            CatalogChange::IntentCreated(intent_id) | CatalogChange::IntentRegenerated(intent_id) => {
                self.sequence_committer().commit_rebuild(intent_id)?;
                self.request_fill();
            }
            CatalogChange::IntentEdited(intent_id) => {
                self.sequence_committer().commit_fillup(intent_id, None, None)?;
                self.request_fill();
            }
            CatalogChange::HoursExpired(intent_id) => {
                self.sequence_committer().commit_fillup(intent_id, None, None)?;
            }
            CatalogChange::ArtistDeleted => {
                self.sequence_committer().commit_fillup_all(None)?;
                self.request_fill();
            }
            CatalogChange::ArtistIngested => {
                if self.sequence_committer().commit_rebuild_unfilled(false)? {
                    self.request_fill();
                }
            }
            CatalogChange::Synced => {
                self.sequence_committer().commit_rebuild_unfilled(true)?;
                self.request_fill();
            }
        }
        Ok(())
    }
}

/// The one Sync finish (`syncCatalog` and LAN rediscovery), once the pull has ingested:
/// Soft -> Hard File deletes, expired device hours, then [`CatalogChange::Synced`].
pub(crate) fn finish_sync(journal: &Mutex<Journal>, playback: &Mutex<Playback>, fill: &Arc<CacheFill>) -> Result<()> {
    // Python `sync`: Soft -> Hard File deletes ride on Sync (after ingest, so a Reject
    // that arrived already aged loses its bytes in the same pass).
    apply_retention_unlocked(journal, playback, fill, Retention::HardDue);
    // Peer may have applied our expiry; drop exclusive locals after ingest.
    // Python SYNC maintenance: empty Assignment + non-empty Sequence (Explore seed
    // LWW) must redraw before Cache fill, or Playlog stays empty.
    with_locked_listen(journal, playback, fill, None, |l| {
        let _ = l.apply_expired_hours()?;
        let _defer = l.fill.defer_nudge();
        l.after_catalog_change(CatalogChange::Synced)
    })
}

/// **File retention** with no verb in flight (fill pass, Sync finish, `requestFill`): choose
/// under Journal + Playback (the keep set is this Device's listen state), then delete with both
/// released, so Rate / Skip never wait on file I/O.
pub(crate) fn apply_retention_unlocked(
    journal: &Mutex<Journal>,
    playback: &Mutex<Playback>,
    fill: &Arc<CacheFill>,
    rule: Retention,
) {
    let due = with_locked_listen(journal, playback, fill, None, |l| {
        Ok(match rule {
            Retention::HardDue => l.hard_due(),
            Retention::Unassigned => l.unassigned_due(None),
        })
    });
    // Best effort: a failed snapshot flush must not stop the pass; the next one chooses again.
    if let Ok(due) = due {
        fill.drop_files(due);
    }
}

/// Events pulled from a Peer, with no verb in flight: redraw Intents that still lack a usable
/// Assignment (empty Explore seed LWW, missing hours row), then kick Cache fill. No prune.
pub(crate) fn after_peer_pull(journal: &Mutex<Journal>, fill: &Arc<CacheFill>) {
    // Best effort: a failed redraw ends the pass, fill is still kicked. The Journal guard drops
    // with this statement, before the fill lock (Journal -> fill order).
    let _ = sequence_committer::apply_rebuild_unfilled_unattended(&mut lock(journal), true);
    let _ = fill.request_fill();
}

fn lock(journal: &Mutex<Journal>) -> MutexGuard<'_, Journal> {
    journal.lock().unwrap_or_else(|poisoned| poisoned.into_inner())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::event::EventType;
    use crate::playback::with_listen;
    use crate::session::CoreSession;
    use serde_json::json;
    use std::sync::mpsc::channel;
    use std::time::{Duration, Instant};
    use uuid::Uuid;

    const SECONDS: i64 = 100;
    const INTENT: Uuid = Uuid::from_u128(0x1000);

    fn mix(n: u128) -> Uuid {
        Uuid::from_u128(0x2000 + n)
    }

    /// Ten local 100 s Mixes and one Intent with `hours` slots on this Device whose Sequence
    /// holds `queued` in that order. Fixed ids keep draws reproducible.
    fn bag(hours: i64, queued: &[u128]) -> (tempfile::TempDir, CoreSession) {
        let dir = tempfile::tempdir().unwrap();
        let mut s = CoreSession::start("t", dir.path().to_path_buf(), false).unwrap();
        s.set_inline_sequence_fillup(true);
        s.invoke("intentDelete", &json!({ "intentId": "00000000-0000-4000-8000-000000000001" })).unwrap();
        let artist = Uuid::from_u128(0x3000).to_string();
        s.append_local(
            EventType::ArtistAdded,
            json!({ "id": artist, "platform": "soundcloud", "platform_id": "a", "name": "A", "url": "u" }),
        )
        .unwrap();
        let blobs = dir.path().join("blobs");
        std::fs::create_dir_all(&blobs).unwrap();
        for n in 0..10 {
            s.append_local(
                EventType::MixAdded,
                json!({
                    "id": mix(n).to_string(), "artist_id": artist, "platform": "soundcloud",
                    "platform_id": format!("m{n}"), "title": format!("T{n}"), "url": format!("u{n}"),
                    "duration_seconds": SECONDS,
                }),
            )
            .unwrap();
            std::fs::write(blobs.join(mix(n).to_string()), b"audio").unwrap();
        }
        let me = s.device_id.clone();
        s.append_local(
            EventType::IntentUpserted,
            json!({
                "id": INTENT.to_string(), "name": "Warmup", "seed": 7,
                "device_hours": [{ "device_id": me, "budget_seconds": hours * SECONDS }],
            }),
        )
        .unwrap();
        s.append_local(
            EventType::SequenceBuilt,
            json!({
                "intent_id": INTENT.to_string(),
                "entries": queued.iter().enumerate().map(|(i, n)| json!({
                    "mix_id": mix(*n).to_string(), "position": i, "bucket": "unrated",
                })).collect::<Vec<_>>(),
            }),
        )
        .unwrap();
        (dir, s)
    }

    fn queued(s: &mut CoreSession) -> Vec<Uuid> {
        let reply = s.invoke("intentSequence", &json!({ "intentId": INTENT.to_string() })).unwrap();
        reply["entries"]
            .as_array()
            .unwrap()
            .iter()
            .map(|e| e["mix_id"].as_str().unwrap().parse().unwrap())
            .collect()
    }

    fn after(s: &mut CoreSession, change: CatalogChange) {
        with_listen(s, |l| l.after_catalog_change(change)).unwrap();
    }

    /// Run `pass`, hold it inside its first File delete (a slow disk) and check a verb could
    /// still take the Journal and Playback; `gone` then has lost its File and Cache presence.
    fn assert_deletes_unlocked(
        s: &CoreSession,
        gone: Uuid,
        pass: impl FnOnce(&Mutex<Journal>, &Mutex<Playback>, &Arc<CacheFill>) + Send + 'static,
    ) {
        let fill = s.pairing.cache().clone();
        let idle_by = Instant::now() + Duration::from_secs(5);
        while fill.fill_in_progress() && Instant::now() < idle_by {
            std::thread::sleep(Duration::from_millis(10));
        }
        fill.announce_presence(gone, true);
        let (at_delete, reached) = channel();
        let (release, gate) = channel();
        *fill.release_cache().remove_gate.lock().unwrap() = Some((at_delete, gate));

        let (journal, playback, worker_fill) = (s.journal.clone(), s.playback.clone(), fill.clone());
        let worker = std::thread::spawn(move || pass(&journal, &playback, &worker_fill));
        reached.recv_timeout(Duration::from_secs(5)).expect("the pass deletes a File");
        // Retried: another thread may hold either for a moment, the paused pass would for good.
        let tried_by = Instant::now() + Duration::from_secs(1);
        let mut free = (false, false);
        while free != (true, true) && Instant::now() < tried_by {
            free.0 |= s.journal.try_lock().is_ok();
            free.1 |= s.playback.try_lock().is_ok();
            std::thread::sleep(Duration::from_millis(5));
        }
        release.send(()).unwrap();
        worker.join().unwrap();

        assert_eq!(free, (true, true), "(Journal, Playback) free during the delete");
        let journal = lock(&s.journal);
        let state = journal.state();
        assert!(!fill.release_cache().has(&state.mixes[&gone]));
        let me = state.local_device_id.unwrap();
        assert_eq!(state.cache_holders.get(&(gone, me)).copied().unwrap_or(false), false);
    }

    /// A bag whose mix(1) Reject has aged past the Soft window.
    fn bag_with_hard_reject() -> (tempfile::TempDir, CoreSession) {
        let (dir, mut s) = bag(3, &[2, 1, 0]);
        s.append_local(EventType::MixRejected, json!({ "mix_id": mix(1).to_string() })).unwrap();
        s.advance_clock_seconds(301);
        (dir, s)
    }

    #[test]
    fn fill_pass_hard_deletes_without_the_journal_or_playback() {
        let (_dir, s) = bag_with_hard_reject();

        assert_deletes_unlocked(&s, mix(1), |j, p, f| apply_retention_unlocked(j, p, f, Retention::HardDue));
    }

    #[test]
    fn fill_pass_prunes_without_the_journal_or_playback() {
        // Nothing is assigned, so every local File goes.
        let (_dir, s) = bag(3, &[2, 1, 0]);

        assert_deletes_unlocked(&s, mix(3), |j, p, f| apply_retention_unlocked(j, p, f, Retention::Unassigned));
    }

    #[test]
    fn sync_finish_hard_deletes_without_the_journal_or_playback() {
        let (_dir, s) = bag_with_hard_reject();

        assert_deletes_unlocked(&s, mix(1), |j, p, f| finish_sync(j, p, f).unwrap());
    }

    #[test]
    fn retired_release_fills_up_behind_the_remaining_queue() {
        let (_dir, mut s) = bag(3, &[2, 1, 0]);
        s.append_local(EventType::Skipped, json!({ "mix_id": mix(2).to_string() })).unwrap();

        after(&mut s, CatalogChange::Retired(mix(2)));

        let now = queued(&mut s);
        assert_eq!(now[..2], [mix(1), mix(0)]);
        assert_eq!(now.len(), 3);
        assert!(!now.contains(&mix(2)));
    }

    #[test]
    fn rejected_release_fills_up_before_the_verb_returns() {
        let (_dir, mut s) = bag(3, &[2, 1, 0]);
        s.set_inline_sequence_fillup(false);
        s.append_local(EventType::MixRejected, json!({ "mix_id": mix(1).to_string() })).unwrap();

        after(&mut s, CatalogChange::Rejected(mix(1)));

        let now = queued(&mut s);
        assert_eq!(now[..2], [mix(2), mix(0)]);
        assert_eq!(now.len(), 3);
        assert!(!now.contains(&mix(1)));
    }

    #[test]
    fn intent_edit_keeps_the_queued_order_while_create_and_regenerate_redraw() {
        let reversed: Vec<u128> = (0..10).rev().collect();
        let kept: Vec<Uuid> = reversed.iter().map(|n| mix(*n)).collect();

        let (_dir, mut s) = bag(10, &reversed);
        after(&mut s, CatalogChange::IntentEdited(INTENT));
        assert_eq!(queued(&mut s), kept);
        after(&mut s, CatalogChange::HoursExpired(INTENT));
        assert_eq!(queued(&mut s), kept);

        for redraw in [
            CatalogChange::IntentSeeded(INTENT),
            CatalogChange::IntentCreated(INTENT),
            CatalogChange::IntentRegenerated(INTENT),
        ] {
            let (_dir, mut s) = bag(10, &reversed);
            after(&mut s, redraw);
            let now = queued(&mut s);
            assert_eq!(now.len(), 10);
            assert_ne!(now, kept);
        }
    }

    #[test]
    fn deleted_artist_releases_leave_the_queue_by_fillup() {
        let (_dir, mut s) = bag(3, &[2, 1, 0]);
        let artist = Uuid::from_u128(0x3000).to_string();
        s.append_local(EventType::ArtistDeleted, json!({ "id": artist })).unwrap();

        after(&mut s, CatalogChange::ArtistDeleted);

        assert_eq!(queued(&mut s), Vec::<Uuid>::new());
    }

    #[test]
    fn sync_redraws_an_underfilled_intent_but_artist_ingest_does_not() {
        // Five slots but two queued and assigned: usable, yet under budget.
        let (_dir, mut s) = bag(5, &[1, 0]);
        let me = s.device_id.clone();
        s.append_local(
            EventType::AssignmentSet,
            json!({
                "intent_id": INTENT.to_string(), "device_id": me,
                "mix_ids": [mix(1).to_string(), mix(0).to_string()], "budget_seconds": 5 * SECONDS,
            }),
        )
        .unwrap();

        after(&mut s, CatalogChange::ArtistIngested);
        assert_eq!(queued(&mut s), [mix(1), mix(0)]);

        after(&mut s, CatalogChange::Synced);
        assert_eq!(queued(&mut s).len(), 5);
    }

    #[test]
    fn peer_pull_assigns_an_intent_that_pulled_releases_but_has_no_assignment() {
        let dir = tempfile::tempdir().unwrap();
        // First boot seeds Explore before any Release exists, so it starts unassigned.
        let mut s = CoreSession::start("t", dir.path().to_path_buf(), false).unwrap();
        let artist = Uuid::from_u128(0x3000).to_string();
        s.append_local(
            EventType::ArtistAdded,
            json!({ "id": artist, "platform": "soundcloud", "platform_id": "a", "name": "A", "url": "u" }),
        )
        .unwrap();
        s.append_local(
            EventType::MixAdded,
            json!({
                "id": mix(0).to_string(), "artist_id": artist, "platform": "soundcloud",
                "platform_id": "m", "title": "T", "url": "m", "duration_seconds": SECONDS,
            }),
        )
        .unwrap();

        after_peer_pull(&s.journal, s.pairing.cache());

        let journal = lock(&s.journal);
        let assigned: Vec<&Vec<Uuid>> = journal.state().assignments.values().map(|a| &a.mix_ids).collect();
        assert_eq!(assigned, vec![&vec![mix(0)]]);
    }
}
