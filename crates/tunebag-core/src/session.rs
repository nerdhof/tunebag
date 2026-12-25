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
use crate::catalog_maintenance::after_retire_fillup;
use crate::sequence_committer::DeferredFillup;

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
}

impl CoreSession {
    /// Open the bag under `data_dir`, creating Device identity and an empty Event bag on
    /// a fresh directory. `origin_fetch` is the Shell/SKU capability flag (restricted = false).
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
        pairing.cache().set_playback_for_prune(Arc::downgrade(&playback));
        pairing.cache().set_origin_fetch(origin_fetch);
        // Peer HTTPS up for the whole Shell life — Locators must work after restart, not only
        // while an ephemeral pairing session is open.
        pairing.ensure_listener()?;
        // Opaque blobs/ → readable music_dir before presence announce.
        pairing.cache().migrate_legacy_blobs();
        // Bags that held Files before presence Events: announce local completes once.
        pairing.cache().reconcile_cache_presence();
        pairing.cache().maybe_publish_origin_cookies_on_start();
        let deferred_fillup = DeferredFillup::new(
            journal.clone(),
            playback.clone(),
            pairing.cache().clone(),
            after_retire_fillup,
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
        };
        // Lone-bag bootstrap: empty Event log → Explore Intent (Python seed_default_intents_if_empty).
        with_listen(&mut session, |l| l.seed_default_intents_if_empty())?;
        Ok(session)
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
        Ok(self.journal().events_after_cursors(cursors, None)?.0)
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
