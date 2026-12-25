//! Fill pass executor: runs Fill plan actions on worker threads. It owns the worker slots,
//! reaping and the one-worker-per-Release rule; planning, File-making
//! (`ReleaseCache::ensure_complete`) and outcomes are the `FillDriver`'s.

use std::collections::BTreeSet;
use std::sync::Arc;
use std::thread::JoinHandle;
use std::time::Duration;

use uuid::Uuid;

use crate::fill_plan::{Candidate, FillAction, Lane};

const PEER_COPIES: usize = 2;
const ORIGIN_DOWNLOADS_PER_PLATFORM: usize = 2;
const WORKER_POLL: Duration = Duration::from_millis(50);
const WORKER_THREAD: &str = "tunebag-dl";

/// What one pass gives the executor.
pub(super) trait FillDriver: Send + Sync + 'static {
    /// The session is ending: plan nothing more.
    fn stopping(&self) -> bool;
    /// Fill plan actions for the missing Releases, leaving out those `skip(intent, mix)` names.
    fn plan(&self, skip: &dyn Fn(Uuid, Uuid) -> bool) -> Vec<FillAction>;
    /// Make the Release's File (`ReleaseCache::ensure_complete`). Runs on a worker thread.
    fn ensure(&self, candidate: &Candidate, origin_allowed: bool) -> Result<(), String>;
    /// A worker ended. Called on the pass thread.
    fn finished(&self, done: Finished);
}

#[derive(Debug, PartialEq, Eq)]
pub(super) struct Finished {
    /// Intents whose planned action this worker covered; the first is the one it ran for.
    pub(super) intent_ids: Vec<Uuid>,
    pub(super) mix_id: Uuid,
    pub(super) result: Result<(), String>,
}

/// Run planned actions until the plan has nothing left to start and every worker has ended.
///
/// A Release gets at most one worker at a time, however many Intents plan it. An Intent whose
/// action that worker covered is planned again if the Release is still missing afterwards.
pub(super) fn run<D: FillDriver>(driver: &Arc<D>) {
    // `(intent, mix)` a worker has run for: not tried again this pass.
    let mut attempted: BTreeSet<(Uuid, Uuid)> = BTreeSet::new();
    let mut in_flight: Vec<Job> = Vec::new();
    loop {
        reap(driver.as_ref(), &mut in_flight);
        let actions = if driver.stopping() {
            Vec::new()
        } else {
            driver.plan(&|intent_id, mix_id| {
                attempted.contains(&(intent_id, mix_id))
                    || in_flight.iter().any(|job| job.mix_id == mix_id)
            })
        };
        let mut started = false;
        for FillAction {
            candidate,
            lane,
            origin_allowed,
        } in actions
        {
            let (intent_id, mix_id) = (candidate.intent_id, candidate.mix.id);
            // In flight here means started just now, for an earlier Intent in this plan.
            if let Some(job) = in_flight.iter_mut().find(|job| job.mix_id == mix_id) {
                job.intent_ids.push(intent_id);
                continue;
            }
            let platform = candidate.mix.platform.clone();
            if !slot_free(&in_flight, lane, &platform) {
                continue;
            }
            attempted.insert((intent_id, mix_id));
            started = true;
            let worker = Arc::clone(driver);
            let spawned = std::thread::Builder::new()
                .name(WORKER_THREAD.into())
                .spawn(move || worker.ensure(&candidate, origin_allowed));
            match spawned {
                Ok(handle) => in_flight.push(Job {
                    intent_ids: vec![intent_id],
                    mix_id,
                    lane,
                    platform,
                    handle,
                }),
                Err(e) => driver.finished(Finished {
                    intent_ids: vec![intent_id],
                    mix_id,
                    result: Err(format!("download worker failed to start: {e}")),
                }),
            }
        }
        if in_flight.is_empty() && !started {
            break;
        }
        if !started {
            std::thread::sleep(WORKER_POLL);
        }
    }
}

/// One running worker. The slots in use are the jobs in flight.
struct Job {
    intent_ids: Vec<Uuid>,
    mix_id: Uuid,
    lane: Lane,
    platform: String,
    handle: JoinHandle<Result<(), String>>,
}

/// Peer copies share one pool; origin downloads are capped per platform.
fn slot_free(in_flight: &[Job], lane: Lane, platform: &str) -> bool {
    let cap = match lane {
        Lane::Peer => PEER_COPIES,
        Lane::Origin => ORIGIN_DOWNLOADS_PER_PLATFORM,
    };
    let busy = in_flight
        .iter()
        .filter(|job| job.lane == lane && (lane == Lane::Peer || job.platform == platform))
        .count();
    busy < cap
}

/// Report and drop the workers that have ended.
fn reap<D: FillDriver>(driver: &D, in_flight: &mut Vec<Job>) {
    let mut i = 0;
    while i < in_flight.len() {
        if !in_flight[i].handle.is_finished() {
            i += 1;
            continue;
        }
        let Job {
            intent_ids,
            mix_id,
            handle,
            ..
        } = in_flight.remove(i);
        // A panicked worker has nothing to report.
        if let Ok(result) = handle.join() {
            driver.finished(Finished {
                intent_ids,
                mix_id,
                result,
            });
        }
    }
}

#[cfg(test)]
mod tests {
    use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
    use std::sync::Mutex;
    use std::time::{Duration, Instant};

    use super::*;
    use crate::event::Stamp;
    use crate::fill_plan::{missing_releases, FillPlan, OriginPolicy};
    use crate::mutex::lock;
    use crate::projection::{Assignment, CatalogState, Intent, Mix, StarDistribution};

    /// Plans with the real Fill plan over a fixture Catalog (no Peers, unmetered); `ensure`
    /// is fake.
    #[derive(Default)]
    struct FakeDriver {
        state: CatalogState,
        local: Uuid,
        /// Releases `ensure` made; the plan leaves them out, as Cache fill does.
        held: Mutex<BTreeSet<Uuid>>,
        /// `(intent, mix)` per `ensure` call, in start order.
        ensured: Mutex<Vec<(Uuid, Uuid)>>,
        finished: Mutex<Vec<Finished>>,
        /// Releases a Peer holds (Peer lane); the rest are origin only.
        probed: BTreeSet<Uuid>,
        /// Workers stay running until their Release is let go.
        hold: bool,
        let_go: Mutex<BTreeSet<Uuid>>,
        plans: AtomicUsize,
        stop: AtomicBool,
        /// Every `ensure` fails.
        fail: bool,
    }

    impl FakeDriver {
        fn new() -> Self {
            let local = Uuid::new_v4();
            Self {
                state: CatalogState {
                    local_device_id: Some(local),
                    ..CatalogState::default()
                },
                local,
                ..Self::default()
            }
        }

        fn mix(&mut self) -> Uuid {
            self.mix_on("soundcloud")
        }

        fn mix_on(&mut self, platform: &str) -> Uuid {
            let id = Uuid::new_v4();
            let mix = Mix {
                id,
                artist_id: Uuid::new_v4(),
                platform: platform.into(),
                platform_id: "p".into(),
                title: "mix".into(),
                url: "https://example.com/mix".into(),
                duration_seconds: 60,
                size_bytes: None,
                cover_url: None,
                release_year: None,
                kind: "mix".into(),
                tracks: Vec::new(),
                tags: Vec::new(),
                stars: None,
                rejected: false,
                rejected_at: None,
                played: false,
                skipped: false,
                last_heard_at: None,
                added_at: Stamp::utcnow(),
            };
            self.state.mixes.insert(id, mix);
            id
        }

        /// An Intent with a fixed id (plan order on equal urgency) assigned `mix_ids` here.
        fn intent(&mut self, id: u128, mix_ids: &[Uuid]) -> Uuid {
            let id = Uuid::from_u128(id);
            let intent = Intent {
                id,
                name: "listen".into(),
                tags: Vec::new(),
                artist_ids: Vec::new(),
                platforms: vec!["soundcloud".into()],
                distribution: StarDistribution {
                    five: 0.0,
                    four: 0.0,
                    three: 0.0,
                    two: 0.0,
                    one: 0.0,
                    unrated: 1.0,
                },
                device_hours: Vec::new(),
                seed: 1,
                created_at: Stamp::utcnow(),
                adhoc: false,
            };
            self.state.intents.insert(id, intent);
            let assignment = Assignment {
                intent_id: id,
                device_id: self.local,
                mix_ids: mix_ids.to_vec(),
                budget_seconds: 3600,
            };
            self.state.assignments.insert((id, self.local), assignment);
            id
        }
    }

    impl FillDriver for FakeDriver {
        fn stopping(&self) -> bool {
            self.stop.load(Ordering::SeqCst)
        }

        fn plan(&self, skip: &dyn Fn(Uuid, Uuid) -> bool) -> Vec<FillAction> {
            let held = lock(&self.held).clone();
            let missing = missing_releases(&self.state, self.local, |intent_id, mix| {
                held.contains(&mix.id) || skip(intent_id, mix.id)
            });
            let plan = FillPlan {
                state: &self.state,
                local_device_id: self.local,
                peers: &[],
                policy: OriginPolicy {
                    origin_fetch: true,
                    metered: false,
                    current_mix_id: None,
                    override_intent_id: None,
                    override_all_intents: false,
                },
            };
            let actions = plan.actions(missing, &self.probed);
            self.plans.fetch_add(1, Ordering::SeqCst);
            actions
        }

        fn ensure(&self, candidate: &Candidate, _origin_allowed: bool) -> Result<(), String> {
            let mix_id = candidate.mix.id;
            lock(&self.ensured).push((candidate.intent_id, mix_id));
            while self.hold && !lock(&self.let_go).contains(&mix_id) {
                std::thread::sleep(Duration::from_millis(2));
            }
            if self.fail {
                return Err("HTTP 403".into());
            }
            lock(&self.held).insert(mix_id);
            Ok(())
        }

        fn finished(&self, done: Finished) {
            lock(&self.finished).push(done);
        }
    }

    fn run_pass(driver: FakeDriver) -> Arc<FakeDriver> {
        let driver = Arc::new(driver);
        run(&driver);
        driver
    }

    /// Run the pass beside the test, for tests that hold workers open.
    fn start_pass(driver: FakeDriver) -> (Arc<FakeDriver>, JoinHandle<()>) {
        let driver = Arc::new(driver);
        let pass = Arc::clone(&driver);
        (driver, std::thread::spawn(move || run(&pass)))
    }

    #[track_caller]
    fn wait_until(mut done: impl FnMut() -> bool) {
        let deadline = Instant::now() + Duration::from_secs(5);
        while !done() {
            assert!(Instant::now() < deadline, "timed out");
            std::thread::sleep(Duration::from_millis(2));
        }
    }

    /// Wait until the executor has planned twice more: anything it would start, it has.
    #[track_caller]
    fn settle(driver: &FakeDriver) {
        let seen = driver.plans.load(Ordering::SeqCst);
        wait_until(|| driver.plans.load(Ordering::SeqCst) >= seen + 2);
    }

    fn started(driver: &FakeDriver) -> BTreeSet<Uuid> {
        lock(&driver.ensured).iter().map(|(_, mix)| *mix).collect()
    }

    fn let_go(driver: &FakeDriver, mixes: &[Uuid]) {
        lock(&driver.let_go).extend(mixes);
    }

    #[test]
    fn workers_are_capped_at_two_for_peers_and_two_per_origin_platform() {
        let mut driver = FakeDriver::new();
        driver.hold = true;
        let peer = [(); 3].map(|_| driver.mix());
        let soundcloud = [(); 3].map(|_| driver.mix());
        let youtube = [(); 3].map(|_| driver.mix_on("youtube"));
        driver.probed = peer.into();
        driver.intent(1, &[peer, soundcloud, youtube].concat());

        let (driver, pass) = start_pass(driver);

        settle(&driver);
        let first_two = |lane: &[Uuid; 3]| [lane[0], lane[1]];
        let expected: BTreeSet<Uuid> = [&peer, &soundcloud, &youtube]
            .into_iter()
            .flat_map(first_two)
            .collect();
        assert_eq!(started(&driver), expected);

        // A freed slot is refilled while the other workers are still running.
        let_go(&driver, &[peer[0]]);
        wait_until(|| started(&driver).contains(&peer[2]));
        settle(&driver);
        assert_eq!(started(&driver).len(), 7);

        let_go(&driver, &[peer, soundcloud, youtube].concat());
        pass.join().unwrap();
        assert_eq!(lock(&driver.ensured).len(), 9);
        assert_eq!(lock(&driver.finished).len(), 9);
    }

    #[test]
    fn a_stopping_session_starts_nothing_more_and_waits_for_its_workers() {
        let mut driver = FakeDriver::new();
        driver.hold = true;
        let mixes = [(); 3].map(|_| driver.mix());
        driver.intent(1, &mixes);

        let (driver, pass) = start_pass(driver);
        settle(&driver);
        driver.stop.store(true, Ordering::SeqCst);
        std::thread::sleep(Duration::from_millis(150));
        assert!(!pass.is_finished(), "workers are still running");
        let_go(&driver, &mixes);
        pass.join().unwrap();

        assert_eq!(started(&driver), BTreeSet::from([mixes[0], mixes[1]]));
        assert_eq!(lock(&driver.finished).len(), 2);
    }

    /// Dedupe is per iteration, not per pass: the second Intent may allow what the first did
    /// not (Fill now, Metered allowlist), so it still gets its turn, after the first worker.
    #[test]
    fn a_still_missing_release_is_tried_for_the_second_intent_after_the_first_worker_ends() {
        let mut driver = FakeDriver::new();
        driver.hold = true;
        driver.fail = true;
        let mix = driver.mix();
        let first = driver.intent(1, &[mix]);
        let second = driver.intent(2, &[mix]);

        let (driver, pass) = start_pass(driver);
        settle(&driver);
        assert_eq!(*lock(&driver.ensured), vec![(first, mix)]);
        let_go(&driver, &[mix]);
        pass.join().unwrap();

        assert_eq!(*lock(&driver.ensured), vec![(first, mix), (second, mix)]);
        let failed = |intent_ids| Finished {
            intent_ids,
            mix_id: mix,
            result: Err("HTTP 403".into()),
        };
        assert_eq!(
            *lock(&driver.finished),
            vec![failed(vec![first, second]), failed(vec![second])]
        );
    }

    #[test]
    fn a_release_on_two_intents_gets_one_worker() {
        let mut driver = FakeDriver::new();
        let mix = driver.mix();
        let first = driver.intent(1, &[mix]);
        let second = driver.intent(2, &[mix]);

        let driver = run_pass(driver);

        assert_eq!(*lock(&driver.ensured), vec![(first, mix)]);
        // Both Intents were served, so Peers waiting under either can be nudged.
        assert_eq!(
            *lock(&driver.finished),
            vec![Finished {
                intent_ids: vec![first, second],
                mix_id: mix,
                result: Ok(())
            }]
        );
    }

    #[test]
    fn a_planned_release_is_ensured_and_reported() {
        let mut driver = FakeDriver::new();
        let mix = driver.mix();
        let intent = driver.intent(1, &[mix]);

        let driver = run_pass(driver);

        assert_eq!(*lock(&driver.ensured), vec![(intent, mix)]);
        assert_eq!(
            *lock(&driver.finished),
            vec![Finished {
                intent_ids: vec![intent],
                mix_id: mix,
                result: Ok(())
            }]
        );
    }
}
