use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex, MutexGuard};

use serde_json::{json, Value};

use std::collections::BTreeMap;

use crate::bag;
use crate::catalog::{CatalogView, Result};
use crate::event::{Event, EventType};
use crate::invoke;
use crate::journal::{IngestReport, Journal};
use crate::event::Stamp;
use crate::pair_session::{PairingHub, PeerListenConfig};
use crate::playback::{with_listen, Playback};
use crate::catalog_maintenance::apply_retention_unlocked;
use crate::deferred_fillup::DeferredFillup;

pub struct CoreSession {
    pub data_dir: PathBuf,
    pub device_id: String,
    /// Explicit start argument from the Shell / SKU (never read from the environment).
    pub origin_fetch: bool,
    /// Shared with the Peer listener thread (pairing appends `device_paired` from there).
    pub(crate) journal: Arc<Mutex<Journal>>,
    pub(crate) pairing: Arc<PairingHub>,
    /// Local listen state (live current Release, Intent in play, Skip buffer): not an Event.
    /// `Arc` so the Peer listener can yield (pause) without owning `CoreSession`.
    pub(crate) playback: Arc<Mutex<Playback>>,
    /// Background Sequence fillup after Skip / Mark played / Reject.
    pub(crate) deferred_fillup: Arc<DeferredFillup>,
    clock_skew_seconds: i64,
    /// The `tunebag-warm` thread, once warm boot has started one.
    warm: Option<std::thread::JoinHandle<()>>,
}

impl CoreSession {
    /// Open the bag under `data_dir`, creating Device identity and an empty Event bag on
    /// a fresh directory. `origin_fetch` is the Shell/SKU capability flag (restricted = false).
    ///
    /// Returns at **cold-ready**: Bag, CatalogJournal, Peer listener, legacy `blobs/` migrated.
    /// The host then kicks **warm** boot (invoke `warmBoot`).
    pub fn start(name: &str, data_dir: PathBuf, origin_fetch: bool) -> Result<Self> {
        std::fs::create_dir_all(&data_dir)?;
        let data_dir = data_dir.canonicalize().unwrap_or(data_dir);

        let device_id = bag::open_or_bootstrap(name, &data_dir)?;
        let journal = Arc::new(Mutex::new(Journal::open(&data_dir, name)?));
        let playback = Arc::new(Mutex::new(Playback::new()));
        let pairing = PairingHub::new(
            journal.clone(),
            &data_dir,
            PeerListenConfig::from_env_and_bag(&data_dir)?,
        )?;
        pairing.sync().set_playback_for_yield(Arc::downgrade(&playback));
        let (retention_journal, retention_playback) = (journal.clone(), playback.clone());
        pairing.cache().set_retention_hook(Box::new(move |fill, rule| {
            apply_retention_unlocked(&retention_journal, &retention_playback, fill, rule)
        }));
        pairing.cache().set_origin_fetch(origin_fetch);
        // Peer HTTPS up for the whole Shell life — Locators must work after restart, not only
        // while an ephemeral pairing session is open.
        pairing.ensure_listener()?;
        // Opaque blobs/ → readable music_dir. Cold path: the Shell may `setMusicDir` as soon
        // as start returns, and presence reads the migrated layout.
        pairing.cache().migrate_legacy_blobs();
        let deferred_fillup = DeferredFillup::new(
            journal.clone(),
            playback.clone(),
            pairing.cache().clone(),
        );

        let mut session = Self {
            data_dir,
            device_id,
            origin_fetch,
            journal,
            pairing,
            playback,
            deferred_fillup,
            clock_skew_seconds: 0,
            warm: None,
        };
        // Lone-bag bootstrap: empty Event log → Explore Intent (Python seed_default_intents_if_empty).
        with_listen(&mut session, |l| l.seed_default_intents_if_empty())?;
        Ok(session)
    }

    /// Kick **warm** boot and return: presence reconcile and origin cookies publish run on
    /// core threads, so the host lane stays free. Safe to repeat. The cookies publish reads
    /// the yt-dlp environment, so a host that prepares yt-dlp does that first.
    pub(crate) fn warm_boot(&mut self) -> Result<()> {
        let cache = self.pairing.cache();
        cache.maybe_publish_origin_cookies_on_start();
        // Live-Peer truth from boot on, whether or not anything needs filling.
        self.pairing.peer_online().refresh_in_background();
        if self.warm.as_ref().is_some_and(|running| !running.is_finished()) {
            return Ok(());
        }
        let cache = cache.clone();
        self.warm = Some(
            std::thread::Builder::new()
                .name("tunebag-warm".into())
                .spawn(move || cache.warm_presence())?,
        );
        Ok(())
    }

    /// Test seam: block until the warm boot presence reconcile has finished.
    #[doc(hidden)]
    pub fn wait_for_warm_boot(&mut self) {
        if let Some(running) = self.warm.take() {
            let _ = running.join();
        }
    }

    /// Device clock (author time of the next local Event).
    pub(crate) fn now(&self) -> Stamp {
        self.journal().now()
    }

    /// Move the Device clock forward (cumulative). Test seam for the Soft -> Hard Reject
    /// window and other 5-minute timers; the product clock is the wall clock.
    #[doc(hidden)]
    pub fn advance_clock_seconds(&mut self, seconds: i64) {
        self.clock_skew_seconds += seconds;
        let skew = self.clock_skew_seconds;
        self.journal().set_clock(Box::new(move || Stamp::utcnow().plus_seconds(skew)));
    }

    /// Run Sequence fillup on the advance hot path (integration tests). Production leaves this
    /// false so Skip / Mark played settle before background fillup.
    #[doc(hidden)]
    pub fn set_inline_sequence_fillup(&self, inline: bool) {
        self.deferred_fillup.set_inline(inline);
    }

    fn journal(&self) -> MutexGuard<'_, Journal> {
        self.journal.lock().unwrap_or_else(|poisoned| poisoned.into_inner())
    }

    /// Read-only Catalog snapshots over the live projection.
    pub(crate) fn catalog(&self) -> CatalogView<'_> {
        CatalogView::new(self.journal())
    }

    /// Append a locally authored Event: next per-author seq, Ed25519-signed, persisted on
    /// the bag, projected. Invalid payloads are rejected before anything is written.
    pub fn append_local(&mut self, event_type: EventType, payload: Value) -> Result<Event> {
        self.journal().append_local(event_type, payload)
    }

    /// Ingest Events pulled from a Peer: dedupe, verify against the author's pinned key,
    /// append, project. Events from not-yet-paired authors wait for their `device_paired`.
    /// A foreign `release_cached` kicks Cache fill so waiters can copy without probing all Peers.
    pub fn ingest_events(&mut self, events: Vec<Event>) -> Result<IngestReport> {
        let report = self.journal().ingest_events(events)?;
        if report.kick_fill {
            let _ = self.pairing.cache().request_fill();
        }
        Ok(report)
    }

    /// Per-author max seq (`{device_id: seq}`): the cursor body of a Peer pull.
    pub fn author_cursors(&self) -> Result<BTreeMap<String, i64>> {
        self.journal().author_cursors()
    }

    /// Events a Peer with these cursors has not seen (export for Event pull).
    pub fn events_after_cursors(&self, cursors: &BTreeMap<String, i64>) -> Result<Vec<Event>> {
        Ok(self.events_after_cursors_batch(cursors, None)?.0)
    }

    /// Batched Event pull export (`limit` + truncated), matching the Peer wire.
    pub fn events_after_cursors_batch(
        &self,
        cursors: &BTreeMap<String, i64>,
        limit: Option<usize>,
    ) -> Result<(Vec<Event>, bool)> {
        self.journal()
            .events_after_cursors(cursors, limit, None)
    }

    pub fn invoke(&mut self, method: &str, args: &Value) -> Result<Value> {
        invoke::dispatch(self, method, args)
    }

    pub fn start_metadata(&self) -> Value {
        json!({
            "deviceId": self.device_id,
            "dataDir": self.data_dir.to_string_lossy(),
            "musicDir": self.pairing.cache().music_dir().to_string_lossy(),
        })
    }
}

impl Drop for CoreSession {
    fn drop(&mut self) {
        // Fillup first: its pass kicks Cache fill, which `pairing.shutdown` then waits out.
        self.deferred_fillup.shutdown();
        // Close the Peer listener before the bag so a reopened session never races it.
        self.pairing.shutdown();
    }
}

pub fn default_data_dir(name: &str) -> PathBuf {
    if let Ok(home) = std::env::var("HOME") {
        return Path::new(&home).join(".tunebag").join(name);
    }
    PathBuf::from(format!(".tunebag/{name}"))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::mutex::lock;
    use std::sync::mpsc;
    use std::time::{Duration, Instant};
    use uuid::Uuid;

    /// A booted Device with `files` local Releases that were never announced.
    fn session_with_unannounced_files(dir: &Path, files: usize) -> (CoreSession, Vec<String>) {
        let mut session = CoreSession::start("t", dir.to_path_buf(), false).unwrap();
        let artist = Uuid::new_v4().to_string();
        session
            .append_local(
                EventType::ArtistAdded,
                json!({ "id": artist, "platform": "soundcloud", "platform_id": "a1",
                        "name": "DJ", "url": "https://example.com/a" }),
            )
            .unwrap();
        std::fs::create_dir_all(dir.join("blobs")).unwrap();
        let mixes: Vec<String> = (0..files)
            .map(|n| {
                let mix = Uuid::new_v4().to_string();
                session
                    .append_local(
                        EventType::MixAdded,
                        json!({ "id": mix, "artist_id": artist, "platform": "soundcloud",
                                "platform_id": format!("m{n}"), "title": "T",
                                "url": "https://example.com/m", "duration_seconds": 120,
                                "kind": "mix" }),
                    )
                    .unwrap();
                std::fs::write(dir.join("blobs").join(&mix), b"bytes").unwrap();
                mix
            })
            .collect();
        (session, mixes)
    }

    fn own_events(session: &CoreSession) -> i64 {
        session.journal().author_cursors().unwrap()[&session.device_id]
    }

    /// The next presence walk hangs until the returned sender fires.
    fn hold_presence_walk(session: &CoreSession) -> mpsc::Sender<()> {
        let (release, gate) = mpsc::channel();
        *lock(&session.pairing.cache().presence_gate) = Some(gate);
        release
    }

    /// Host lane: one invoke at a time, so none may wait for the walk.
    fn prompt_invoke(session: &mut CoreSession, method: &str, args: Value) -> Value {
        let started = Instant::now();
        let out = session
            .invoke(method, &args)
            .unwrap_or_else(|e| panic!("{method}: {e}"));
        assert!(
            started.elapsed() < Duration::from_secs(1),
            "{method} held the host lane for {:?}",
            started.elapsed()
        );
        out
    }

    #[test]
    fn invokes_complete_while_presence_reconcile_is_in_flight() {
        let dir = tempfile::tempdir().unwrap();
        let (mut session, mixes) = session_with_unannounced_files(dir.path(), 1);
        let events = own_events(&session);
        let release = hold_presence_walk(&session);

        prompt_invoke(&mut session, "warmBoot", json!({}));
        prompt_invoke(&mut session, "intents", json!({}));
        prompt_invoke(&mut session, "playerState", json!({}));
        prompt_invoke(&mut session, "setMusicDir", json!({ "path": dir.path().join("music") }));
        // A journal write: the walk must not hold the Journal either.
        prompt_invoke(&mut session, "mixRate", json!({ "mixId": mixes[0], "stars": 3 }));
        assert_eq!(own_events(&session), events + 1, "only the rating so far");

        release.send(()).unwrap();
        session.wait_for_warm_boot();
        assert_eq!(own_events(&session), events + 2);
    }

    /// A late append would race the next session on the same bag for this Device's `seq`.
    #[test]
    fn a_stopped_session_appends_no_presence_when_its_walk_wakes() {
        let dir = tempfile::tempdir().unwrap();
        let (mut session, _) = session_with_unannounced_files(dir.path(), 1);
        let events = own_events(&session);
        let release = hold_presence_walk(&session);
        session.warm_boot().unwrap();
        let running = session.warm.take().unwrap();
        let journal = session.journal.clone();

        drop(session);
        release.send(()).unwrap();
        running.join().unwrap();

        let cursors = lock(&journal).author_cursors().unwrap();
        assert_eq!(cursors.values().sum::<i64>(), events);
    }

    #[test]
    fn warm_boot_announces_presence_under_one_journal_hold() {
        let dir = tempfile::tempdir().unwrap();
        let (mut session, _) = session_with_unannounced_files(dir.path(), 3);
        let writes = session.journal().snapshot_writes;
        let events = own_events(&session);

        session.warm_boot().unwrap();
        session.wait_for_warm_boot();

        assert_eq!(own_events(&session), events + 3);
        assert_eq!(session.journal().snapshot_writes, writes + 1);
    }
}
