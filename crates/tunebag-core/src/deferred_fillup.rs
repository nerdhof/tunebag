//! Background runner for [`SequenceCommitter`](crate::sequence_committer)'s fillup-all, so an
//! advance verb replies first. A caller of the committer, so the envelope a verb would own lives
//! here: Peer-nudge defer from schedule to idle, and the view-notice flush per pass. Scheduled
//! only through `SequenceCommitter::defer_fillup_all`.

use std::collections::BTreeSet;
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use uuid::Uuid;

use crate::activity::Level;
use crate::cache_fill::CacheFill;
use crate::journal::Journal;
use crate::mutex::lock;
use crate::notice;
use crate::peer_sync::NudgeDeferGuard;
use crate::playback::{with_locked_listen, Listen, Playback};

const FILLUP_THREAD: &str = "tunebag-fillup";

#[derive(Default)]
struct Pending {
    retired: BTreeSet<Uuid>,
    running: bool,
    /// Scheduled again mid-pass: run once more when this one ends.
    rerun: bool,
    /// Held from the first schedule until the runner goes idle, so Peers never pull `PLAYED` /
    /// `SKIPPED` without its `SEQUENCE_BUILT`.
    nudge: Option<NudgeDeferGuard>,
    /// When true (Skip / Mark played / Reject), run [`FollowUp`] after fillup (retire-delete +
    /// fill kick). When false (Drop / Queue top-up only), just `request_fill` — Drop excludes
    /// must not go through retire-delete.
    retire_files: bool,
}

/// Caller's step after a deferred fillup landed, under the same locks, given the excluded ids.
pub(crate) type FollowUp = fn(&mut Listen, &BTreeSet<Uuid>);

/// Background runner for fillup-all. One per session; rapid schedules coalesce, their excluded
/// (retired) ids unioned. A pass holds Journal then Playback throughout.
pub(crate) struct DeferredFillup {
    journal: Arc<Mutex<Journal>>,
    playback: Arc<Mutex<Playback>>,
    fill: Arc<CacheFill>,
    follow_up: FollowUp,
    /// Test bags: fillup runs on the verb so invoke stays synchronous.
    inline: AtomicBool,
    stop: AtomicBool,
    pending: Mutex<Pending>,
}

impl DeferredFillup {
    pub(crate) fn new(
        journal: Arc<Mutex<Journal>>,
        playback: Arc<Mutex<Playback>>,
        fill: Arc<CacheFill>,
        follow_up: FollowUp,
    ) -> Arc<Self> {
        Arc::new(Self {
            journal,
            playback,
            fill,
            follow_up,
            inline: AtomicBool::new(false),
            stop: AtomicBool::new(false),
            pending: Mutex::new(Pending::default()),
        })
    }

    pub(crate) fn set_inline(&self, inline: bool) {
        self.inline.store(inline, Ordering::SeqCst);
    }

    /// Queue a background fillup-all after Skip / Mark played / Reject. `false`: the caller
    /// must run fillup itself.
    pub(crate) fn schedule(self: &Arc<Self>, retired: &BTreeSet<Uuid>) -> bool {
        self.schedule_inner(retired, true)
    }

    /// Queue a background fillup-all after Drop / Queue already appended the place
    /// `SEQUENCE_BUILT`. Excludes are same-fillup draw skips only — no retire-delete.
    pub(crate) fn schedule_fill_only(self: &Arc<Self>, exclude: &BTreeSet<Uuid>) -> bool {
        self.schedule_inner(exclude, false)
    }

    fn schedule_inner(self: &Arc<Self>, ids: &BTreeSet<Uuid>, retire_files: bool) -> bool {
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
        pending.retired.extend(ids);
        pending.retire_files |= retire_files;
        pending.nudge.get_or_insert_with(|| self.fill.defer_nudge());
        true
    }

    fn run(self: Arc<Self>) {
        loop {
            let (retired, retire_files) = {
                let mut pending = lock(&self.pending);
                pending.rerun = false;
                (std::mem::take(&mut pending.retired), pending.retire_files)
            };
            let ran = catch_unwind(AssertUnwindSafe(|| {
                with_locked_listen(&self.journal, &self.playback, &self.fill, None, |listen| {
                    listen.sequence_committer().commit_fillup_all(Some(&retired))?;
                    if retire_files {
                        (self.follow_up)(listen, &retired);
                    } else {
                        listen.request_fill();
                    }
                    Ok(())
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
