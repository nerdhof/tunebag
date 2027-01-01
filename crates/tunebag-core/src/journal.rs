//! Event log spine on the shared bag (port of Python `CatalogJournal` + `durable_store`
//! event/snapshot rows): local append (seq + sign), foreign ingest (per-author contiguous
//! seq, verify, unknown-author buffer), cold-start snapshot + tail replay, disposable
//! snapshot writes (Catalog projection + `author_seq` watermarks).

use std::collections::{BTreeMap, HashSet};
use std::fmt;
use std::path::Path;

use ed25519_dalek::pkcs8::DecodePrivateKey;
use ed25519_dalek::SigningKey;
use rusqlite::{Connection, OptionalExtension};
use serde_json::Value;
use uuid::Uuid;

use crate::bag::{DB_FILENAME, PROJECTION_VERSION};
use crate::catalog::{CoreError, Result};
use crate::event::{Event, EventType, Stamp};
use crate::notice::{self, Section};
use crate::projection::{self, CatalogState, Device};

const META_DEVICE_ID: &str = "device_id";
const META_PRIVATE_KEY_PEM: &str = "private_key_pem";
const META_PUBLIC_KEY_PEM: &str = "public_key_pem";
const META_PROJECTION_VERSION: &str = "projection_version";
const META_SNAPSHOT_TIP_ROWID: &str = "snapshot_tip_rowid";
const DEFAULT_PRIORITY: i64 = 100;

/// Outcome of one `ingest_events` batch.
#[derive(Debug, Default, Clone, PartialEq, Eq)]
pub struct IngestReport {
    /// Verified, appended and projected.
    pub applied: usize,
    /// Newly held in memory because the author is not paired yet (flushed on `device_paired`).
    pub buffered: usize,
    /// Author seq already covered by the local watermark (`seq <= wm`).
    pub duplicates: usize,
    /// Self-authored echoes, unpaired authors, or `seq > wm + 1` (no lookahead; next pull).
    pub ignored: usize,
    /// Buffered Events dropped at flush time because the signature did not verify.
    pub rejected: usize,
    /// At least one foreign `release_cached` applied — callers should kick Cache fill.
    pub kick_fill: bool,
}

/// How [`Journal::open`] rebuilt the Catalog (diagnostic only; the snapshot stays disposable).
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) enum BootReport {
    /// Disposable snapshot loaded; `tail_events` log rows replayed on top of it.
    Snapshot { tail_events: usize },
    /// Snapshot miss: all `events` log rows replayed.
    FullReplay { events: usize, miss: SnapshotMiss },
}

/// Why boot could not use the snapshot.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum SnapshotMiss {
    /// No snapshot written yet.
    Absent,
    /// Written under another [`PROJECTION_VERSION`] (the stored one).
    ProjectionVersion(i64),
    /// Reading, decoding or tail-replaying it failed; it was cleared. The error text is not
    /// kept: it can quote snapshot values, which must stay out of device logs.
    Failed,
}

impl fmt::Display for BootReport {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Snapshot { tail_events } => write!(f, "snapshot tail_events={tail_events}"),
            Self::FullReplay { events, miss } => {
                write!(f, "full_replay events={events} miss=")?;
                match miss {
                    SnapshotMiss::Absent => f.write_str("no_snapshot"),
                    SnapshotMiss::ProjectionVersion(stored) => write!(
                        f,
                        "projection_version stored={stored} current={PROJECTION_VERSION}"
                    ),
                    SnapshotMiss::Failed => f.write_str("snapshot_failed"),
                }
            }
        }
    }
}

/// One line per boot. Android discards stderr, so it goes to logcat there.
fn log_boot(report: &BootReport) {
    let line = format!("tunebag-core journal boot: {report}");
    #[cfg(target_os = "android")]
    crate::android_jni::logcat_info(c"TunebagStartup", &line);
    #[cfg(not(target_os = "android"))]
    eprintln!("{line}");
}

type Clock = Box<dyn Fn() -> Stamp + Send>;

pub struct Journal {
    conn: Connection,
    state: CatalogState,
    local_id: Uuid,
    local_name: String,
    signing: SigningKey,
    local_public_pem: String,
    /// Per-author max durable / applied seq (ingest accepts only `wm + 1`).
    author_seq: BTreeMap<Uuid, i64>,
    unknown_buffer: BTreeMap<Uuid, Event>,
    /// In-memory pull watermarks for Events we will not commit (unknown-author buffer,
    /// sticky-unpaired ignores). Merged into [`Self::author_cursors`] so a truncated Peer
    /// pull cannot re-offer the same flood forever and starve trusted authors.
    pull_skip: BTreeMap<Uuid, i64>,
    dirty: bool,
    /// Nest depth for deferred snapshot writes (Python `CatalogJournal._hold_depth`).
    /// Non-zero: `flush_snapshot` is a no-op; outermost exit writes once if dirty.
    hold_depth: u32,
    /// Test seam: how many times the disposable Catalog blob was rewritten.
    #[cfg(test)]
    pub(crate) snapshot_writes: u64,
    /// Test seam: what `open` reported.
    #[cfg(test)]
    boot_report: Option<BootReport>,
    clock: Clock,
}

impl Journal {
    /// Open the bag's Event log (identity must already exist) and rebuild the Catalog:
    /// snapshot + tail replay, else full replay with signature verification.
    pub fn open(data_dir: &Path, name: &str) -> Result<Self> {
        let conn = Connection::open(data_dir.join(DB_FILENAME))?;
        conn.busy_timeout(std::time::Duration::from_secs(5))?;
        conn.execute_batch("PRAGMA synchronous=NORMAL;")?;

        let meta = |key: &str| -> Result<String> {
            get_meta(&conn, key)?
                .ok_or_else(|| CoreError::BagNotReady(format!("bag identity missing meta {key:?}")))
        };
        let local_id = Uuid::parse_str(&meta(META_DEVICE_ID)?)
            .map_err(|e| CoreError::Identity(format!("bad device_id: {e}")))?;
        let signing = SigningKey::from_pkcs8_pem(&meta(META_PRIVATE_KEY_PEM)?)
            .map_err(|e| CoreError::Identity(format!("bad private_key_pem: {e}")))?;
        let local_public_pem = meta(META_PUBLIC_KEY_PEM)?;

        let mut journal = Self {
            conn,
            state: CatalogState::default(),
            local_id,
            local_name: name.to_string(),
            signing,
            local_public_pem,
            author_seq: BTreeMap::new(),
            unknown_buffer: BTreeMap::new(),
            pull_skip: BTreeMap::new(),
            dirty: false,
            hold_depth: 0,
            #[cfg(test)]
            snapshot_writes: 0,
            #[cfg(test)]
            boot_report: None,
            clock: Box::new(Stamp::utcnow),
        };
        let report = journal.boot()?;
        log_boot(&report);
        #[cfg(test)]
        {
            journal.boot_report = Some(report);
        }
        Ok(journal)
    }

    pub fn state(&self) -> &CatalogState {
        &self.state
    }

    /// True when the durable Event log has zero rows (Python `EventLog.is_empty`).
    /// Used for first-boot Explore seed — not “no Intents in the projection.”
    pub fn is_event_log_empty(&self) -> Result<bool> {
        let count: i64 = self
            .conn
            .query_row("SELECT COUNT(*) FROM events", [], |r| r.get(0))?;
        Ok(count == 0)
    }

    /// Replace the Device clock (test seam: see `CoreSession::advance_clock_seconds`).
    pub(crate) fn set_clock(&mut self, clock: Clock) {
        self.clock = clock;
    }

    /// The Device clock (author time of the next local Event).
    pub fn now(&self) -> Stamp {
        (self.clock)()
    }

    // --- local identity (pairing) -----------------------------------------------------------

    pub fn local_id(&self) -> Uuid {
        self.local_id
    }

    pub fn local_name(&self) -> &str {
        &self.local_name
    }

    /// Update the live local display name (bag folder / Shell start arg stay separate).
    pub fn set_local_name(&mut self, name: String) {
        self.local_name = name;
    }

    pub fn local_public_pem(&self) -> &str {
        &self.local_public_pem
    }

    pub fn local_priority(&self) -> i64 {
        self.state.devices.get(&self.local_id).map_or(DEFAULT_PRIORITY, |d| d.priority)
    }

    /// Detached Ed25519 signature by this Device's Event-signing key (pairing transcripts).
    pub fn sign_detached(&self, message: &[u8]) -> [u8; 64] {
        use ed25519_dalek::Signer;
        self.signing.sign(message).to_bytes()
    }

    /// Persist a Peer's last-known Locator (non-authoritative; never grants trust). Same
    /// `locator_hints` row Python `save_locator_hints` writes.
    pub fn remember_locator(&mut self, device_id: Uuid, url: &str) -> Result<()> {
        self.conn.execute(
            "INSERT INTO locator_hints(device_id, url) VALUES(?1, ?2) \
             ON CONFLICT(device_id) DO UPDATE SET url = excluded.url",
            rusqlite::params![device_id.to_string(), url],
        )?;
        Ok(())
    }

    /// Persisted Peer Locators (`locator_hints`), the Sync / meet targets.
    pub fn locator_hints(&self) -> Result<Vec<(Uuid, String)>> {
        let mut stmt = self.conn.prepare("SELECT device_id, url FROM locator_hints ORDER BY device_id")?;
        let rows = stmt.query_map([], |r| Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?)))?;
        let mut out = Vec::new();
        for row in rows {
            let (id, url) = row?;
            if let Ok(id) = Uuid::parse_str(&id) {
                out.push((id, url));
            }
        }
        Ok(out)
    }

    /// Drop a Peer's Locator hint (after a local unpair).
    pub fn forget_locator(&mut self, device_id: Uuid) -> Result<()> {
        self.conn
            .execute("DELETE FROM locator_hints WHERE device_id = ?1", [device_id.to_string()])?;
        Ok(())
    }

    // --- boot / replay ---------------------------------------------------------------------

    fn local_device(&self) -> Device {
        Device {
            id: self.local_id,
            name: self.local_name.clone(),
            public_key_pem: self.local_public_pem.clone(),
            priority: DEFAULT_PRIORITY,
            paired_at: (self.clock)(),
            tls_cert_fingerprint: None,
            tls_cert_pem: None,
        }
    }

    fn reset_projection(&mut self) {
        self.state = CatalogState::default();
        self.state.local_device_id = Some(self.local_id);
        let local = self.local_device();
        self.state.devices.insert(self.local_id, local);
        self.author_seq.clear();
    }

    /// This Device's authored watermark (max local `seq`). Advertised on Event pull as
    /// `x-tunebag-head-seq` so Peers can show sync lag.
    pub(crate) fn local_wm(&self) -> i64 {
        self.author_wm(self.local_id)
    }

    fn author_wm(&self, device_id: Uuid) -> i64 {
        self.author_seq.get(&device_id).copied().unwrap_or(0)
    }

    /// Advance watermark from a durable log row (full / tail replay). Uses max so a sparse
    /// historical row (e.g. dogfood playhead at a high seq) still sets the cursor.
    fn note_author_seq(&mut self, device_id: Uuid, seq: i64) {
        let entry = self.author_seq.entry(device_id).or_insert(0);
        *entry = (*entry).max(seq);
    }

    fn load_author_seq_from_sql(&self) -> Result<BTreeMap<Uuid, i64>> {
        let mut stmt = self
            .conn
            .prepare("SELECT device_id, MAX(seq) FROM events GROUP BY device_id")?;
        let rows = stmt.query_map([], |r| Ok((r.get::<_, String>(0)?, r.get::<_, i64>(1)?)))?;
        let mut out = BTreeMap::new();
        for row in rows {
            let (id, seq) = row?;
            if let Ok(id) = Uuid::parse_str(&id) {
                out.insert(id, seq);
            }
        }
        Ok(out)
    }

    fn boot(&mut self) -> Result<BootReport> {
        let miss = match self.try_boot_from_snapshot() {
            Ok(tail_events) => return Ok(BootReport::Snapshot { tail_events }),
            Err(miss) => miss,
        };
        self.reset_projection();
        let log = self.read_events_since(0)?;
        let events = log.len();
        for (_, event) in log {
            self.replay_one(&event)?;
        }
        self.write_snapshot()?;
        Ok(BootReport::FullReplay { events, miss })
    }

    /// Snapshot + tail, returning the tail length. `Err` => caller full-replays (snapshot is
    /// disposable).
    fn try_boot_from_snapshot(&mut self) -> std::result::Result<usize, SnapshotMiss> {
        let attempt = (|| -> Result<std::result::Result<usize, SnapshotMiss>> {
            let tip = get_meta(&self.conn, META_SNAPSHOT_TIP_ROWID)?.and_then(|v| v.parse::<i64>().ok());
            let version = get_meta(&self.conn, META_PROJECTION_VERSION)?.and_then(|v| v.parse::<i64>().ok());
            let blob: Option<Vec<u8>> = self
                .conn
                .query_row("SELECT blob FROM catalog_snapshot WHERE id = 1", [], |r| r.get(0))
                .optional()?;
            let (Some(tip), Some(version), Some(blob)) = (tip, version, blob) else {
                return Ok(Err(SnapshotMiss::Absent));
            };
            if version != PROJECTION_VERSION {
                return Ok(Err(SnapshotMiss::ProjectionVersion(version)));
            }
            self.reset_projection();
            let (mut loaded, author_seq_opt) = projection::load_snapshot(&blob)?;
            loaded.local_device_id = Some(self.local_id);
            let local = self.state.devices[&self.local_id].clone();
            loaded.devices.insert(self.local_id, local);
            self.state = loaded;

            let mut need_rewrite = false;
            match author_seq_opt {
                Some(map) => self.author_seq = map,
                None => {
                    // Older / Python blobs: one SQL hydrate, then rewrite so next start is fast.
                    self.author_seq = self.load_author_seq_from_sql()?;
                    need_rewrite = true;
                }
            }

            let tail = self.read_events_since(tip)?;
            let tail_events = tail.len();
            if tail_events > 0 {
                need_rewrite = true;
            }
            for (_, event) in tail {
                self.replay_one(&event)?;
            }
            if need_rewrite {
                self.write_snapshot()?;
            }
            Ok(Ok(tail_events))
        })();
        attempt.unwrap_or_else(|_| {
            let _ = self.clear_snapshot();
            Err(SnapshotMiss::Failed)
        })
    }

    fn replay_one(&mut self, event: &Event) -> Result<()> {
        if event.device_id() == self.local_id {
            if !event.verify(&self.local_public_pem) {
                // Parity with `ingest_one`: Python float spellings often fail Rust verify after
                // `serde_json` ULP-shifts durable JSON. Playheads are not Catalog-authoritative;
                // dropping them must not abort bag start (Flutter `START_FAILED` on macOS).
                if event.event_type() == EventType::Playhead {
                    self.note_author_seq(event.device_id(), event.seq());
                    return Ok(());
                }
                return Err(CoreError::InvalidSignature(event.to_string()));
            }
        } else {
            if self.state.unpaired_device_ids.contains(&event.device_id()) {
                self.note_author_seq(event.device_id(), event.seq());
                return Ok(());
            }
            // Unknown author: still apply; the Event was verified when it was ingested.
            if let Some(author) = self.state.devices.get(&event.device_id()) {
                if !event.verify(&author.public_key_pem) {
                    if event.event_type() == EventType::Playhead {
                        self.note_author_seq(event.device_id(), event.seq());
                        return Ok(());
                    }
                    return Err(CoreError::InvalidSignature(event.to_string()));
                }
            }
        }
        self.note_author_seq(event.device_id(), event.seq());
        let now = (self.clock)();
        projection::apply(&mut self.state, event, self.local_id, now)?;
        Ok(())
    }

    // --- durable rows ----------------------------------------------------------------------

    fn read_events_since(&self, after_rowid: i64) -> Result<Vec<(i64, Event)>> {
        let mut stmt = self
            .conn
            .prepare("SELECT rowid, payload_json FROM events WHERE rowid > ?1 ORDER BY rowid")?;
        let rows = stmt.query_map([after_rowid], |r| Ok((r.get::<_, i64>(0)?, r.get::<_, String>(1)?)))?;
        let mut out = Vec::new();
        for row in rows {
            let (rowid, raw) = row?;
            out.push((rowid, Event::from_wire_json(&raw)?));
        }
        Ok(out)
    }

    /// Newest-first Event page by SQLite ``rowid`` (bag append order).
    ///
    /// ``before_rowid`` is an exclusive upper bound for older pages. ``exclude_types``
    /// filters wire type strings in SQL (e.g. ``playhead``) so playhead-dense tips do not
    /// force multi-batch parse loops. Returns at most ``limit`` rows and ``has_more`` when
    /// older matching rows remain.
    pub fn events_newest(
        &self,
        limit: usize,
        before_rowid: Option<i64>,
        exclude_types: &HashSet<&str>,
    ) -> Result<(Vec<(i64, Event)>, bool)> {
        if limit == 0 {
            return Err(CoreError::Refused("limit must be > 0".into()));
        }
        let fetch = (limit + 1) as i64;
        let mut excluded: Vec<&str> = exclude_types.iter().copied().collect();
        excluded.sort_unstable();

        let mut out = Vec::with_capacity(limit + 1);
        if excluded.is_empty() {
            match before_rowid {
                Some(before) => {
                    let mut stmt = self.conn.prepare(
                        "SELECT rowid, payload_json FROM events WHERE rowid < ?1 \
                         ORDER BY rowid DESC LIMIT ?2",
                    )?;
                    let rows = stmt.query_map(rusqlite::params![before, fetch], |r| {
                        Ok((r.get::<_, i64>(0)?, r.get::<_, String>(1)?))
                    })?;
                    for row in rows {
                        let (rowid, raw) = row?;
                        out.push((rowid, Event::from_wire_json(&raw)?));
                    }
                }
                None => {
                    let mut stmt = self.conn.prepare(
                        "SELECT rowid, payload_json FROM events ORDER BY rowid DESC LIMIT ?1",
                    )?;
                    let rows = stmt.query_map([fetch], |r| {
                        Ok((r.get::<_, i64>(0)?, r.get::<_, String>(1)?))
                    })?;
                    for row in rows {
                        let (rowid, raw) = row?;
                        out.push((rowid, Event::from_wire_json(&raw)?));
                    }
                }
            }
        } else {
            let placeholders = excluded
                .iter()
                .map(|_| "?")
                .collect::<Vec<_>>()
                .join(", ");
            let (sql, params): (String, Vec<rusqlite::types::Value>) = match before_rowid {
                Some(before) => {
                    let mut params = vec![rusqlite::types::Value::Integer(before)];
                    for t in &excluded {
                        params.push(rusqlite::types::Value::Text((*t).to_string()));
                    }
                    params.push(rusqlite::types::Value::Integer(fetch));
                    (
                        format!(
                            "SELECT rowid, payload_json FROM events \
                             WHERE rowid < ? \
                               AND json_extract(payload_json, '$.type') NOT IN ({placeholders}) \
                             ORDER BY rowid DESC LIMIT ?"
                        ),
                        params,
                    )
                }
                None => {
                    let mut params = Vec::new();
                    for t in &excluded {
                        params.push(rusqlite::types::Value::Text((*t).to_string()));
                    }
                    params.push(rusqlite::types::Value::Integer(fetch));
                    (
                        format!(
                            "SELECT rowid, payload_json FROM events \
                             WHERE json_extract(payload_json, '$.type') NOT IN ({placeholders}) \
                             ORDER BY rowid DESC LIMIT ?"
                        ),
                        params,
                    )
                }
            };
            let mut stmt = self.conn.prepare(&sql)?;
            let rows = stmt.query_map(rusqlite::params_from_iter(params), |r| {
                Ok((r.get::<_, i64>(0)?, r.get::<_, String>(1)?))
            })?;
            for row in rows {
                let (rowid, raw) = row?;
                out.push((rowid, Event::from_wire_json(&raw)?));
            }
        }

        let has_more = out.len() > limit;
        if has_more {
            out.truncate(limit);
        }
        Ok((out, has_more))
    }

    fn max_rowid(&self) -> Result<i64> {
        let max: Option<i64> = self.conn.query_row("SELECT MAX(rowid) FROM events", [], |r| r.get(0))?;
        Ok(max.unwrap_or(0))
    }

    fn write_snapshot(&mut self) -> Result<()> {
        let blob = projection::dump_snapshot(&self.state, &self.author_seq)?;
        let tip = self.max_rowid()?;
        let tx = self.conn.unchecked_transaction()?;
        tx.execute(
            "INSERT INTO catalog_snapshot(id, blob) VALUES(1, ?1) \
             ON CONFLICT(id) DO UPDATE SET blob = excluded.blob",
            [blob],
        )?;
        for (key, value) in [
            (META_PROJECTION_VERSION, PROJECTION_VERSION.to_string()),
            (META_SNAPSHOT_TIP_ROWID, tip.to_string()),
        ] {
            tx.execute(
                "INSERT INTO meta(key, value) VALUES(?1, ?2) \
                 ON CONFLICT(key) DO UPDATE SET value = excluded.value",
                [key, value.as_str()],
            )?;
        }
        tx.commit()?;
        self.dirty = false;
        #[cfg(test)]
        {
            self.snapshot_writes += 1;
        }
        Ok(())
    }

    fn clear_snapshot(&self) -> Result<()> {
        self.conn.execute("DELETE FROM catalog_snapshot", [])?;
        self.conn.execute(
            "DELETE FROM meta WHERE key IN (?1, ?2)",
            [META_PROJECTION_VERSION, META_SNAPSHOT_TIP_ROWID],
        )?;
        Ok(())
    }

    /// Write the disposable Catalog snapshot if projection changed since the last write.
    /// No-op while nested inside [`Self::hold`] (Python `hold` defers `_write_snapshot`).
    pub fn flush_snapshot(&mut self) -> Result<()> {
        if self.hold_depth > 0 {
            return Ok(());
        }
        if self.dirty {
            self.write_snapshot()?;
        }
        Ok(())
    }

    /// Run `f` with snapshot flushes deferred until the outermost hold exits (Python
    /// `CatalogJournal.hold`). Events still commit one-by-one; only the disposable
    /// Catalog blob is batched. Nested holds are supported.
    pub fn hold<R>(&mut self, f: impl FnOnce(&mut Self) -> Result<R>) -> Result<R> {
        self.hold_depth += 1;
        let result = f(self);
        self.hold_depth = self.hold_depth.saturating_sub(1);
        match result {
            Ok(value) => {
                self.flush_snapshot()?;
                Ok(value)
            }
            Err(err) => {
                // Per-event commits already landed; keep the disposable snapshot honest.
                let _ = self.flush_snapshot();
                Err(err)
            }
        }
    }

    /// Per-author max seq watermarks for incremental pull.
    ///
    /// Combines durable SQL maxima, in-memory applied watermarks, and [`Self::pull_skip`]
    /// so Peer pull progresses past authors we buffer or sticky-ignore.
    pub fn author_cursors(&self) -> Result<BTreeMap<String, i64>> {
        let mut stmt = self
            .conn
            .prepare("SELECT device_id, MAX(seq) FROM events GROUP BY device_id")?;
        let rows = stmt.query_map([], |r| Ok((r.get::<_, String>(0)?, r.get::<_, i64>(1)?)))?;
        let mut out: BTreeMap<String, i64> = rows.collect::<std::result::Result<_, _>>()?;
        for (id, seq) in &self.author_seq {
            let entry = out.entry(id.to_string()).or_insert(0);
            *entry = (*entry).max(*seq);
        }
        for (id, seq) in &self.pull_skip {
            let entry = out.entry(id.to_string()).or_insert(0);
            *entry = (*entry).max(*seq);
        }
        Ok(out)
    }

    fn note_pull_skip(&mut self, device_id: Uuid, seq: i64) {
        let entry = self.pull_skip.entry(device_id).or_insert(0);
        *entry = (*entry).max(seq);
    }

    /// Events whose author is missing from `cursors` or whose `seq` is above the cursor.
    /// When `limit` is `Some(n)`, return at most `n` Events and `truncated=true` if more remain
    /// (Peer pull batches so a playhead-heavy bag cannot blow one HTTP body / ingest pass).
    /// `max_bytes` bounds the NDJSON body the same way (see [`Self::event_wires_after_cursors`]).
    pub fn events_after_cursors(
        &self,
        cursors: &BTreeMap<String, i64>,
        limit: Option<usize>,
        max_bytes: Option<usize>,
    ) -> Result<(Vec<Event>, bool)> {
        let (wires, truncated) = self.event_wires_after_cursors(cursors, limit, max_bytes)?;
        let mut out = Vec::with_capacity(wires.len());
        for raw in wires {
            out.push(Event::from_wire_json(&raw)?);
        }
        Ok((out, truncated))
    }

    /// Raw durable `payload_json` lines for Peer pull. Prefer this over parse→`to_wire_json`
    /// so historical Python float spellings stay byte-identical to what was signed.
    ///
    /// `max_bytes` caps the NDJSON body (`line + '\n'` per Event). Always returns at least one
    /// Event when any remain so a single oversized line still progresses the cursor; further
    /// Events that would exceed the budget set `truncated=true`.
    pub fn event_wires_after_cursors(
        &self,
        cursors: &BTreeMap<String, i64>,
        limit: Option<usize>,
        max_bytes: Option<usize>,
    ) -> Result<(Vec<String>, bool)> {
        let mut stmt = self
            .conn
            .prepare("SELECT device_id, seq, payload_json FROM events ORDER BY rowid")?;
        let rows = stmt.query_map([], |r| {
            Ok((r.get::<_, String>(0)?, r.get::<_, i64>(1)?, r.get::<_, String>(2)?))
        })?;
        let mut out = Vec::new();
        let mut bytes_used = 0usize;
        let mut truncated = false;
        for row in rows {
            let (device_id, seq, raw) = row?;
            if cursors.get(&device_id).is_some_and(|cursor| seq <= *cursor) {
                continue;
            }
            if limit.is_some_and(|n| out.len() >= n) {
                truncated = true;
                break;
            }
            // NDJSON framing in `ndjson_raw` adds one newline per wire.
            let line_bytes = raw.len().saturating_add(1);
            if max_bytes.is_some_and(|budget| !out.is_empty() && bytes_used + line_bytes > budget) {
                truncated = true;
                break;
            }
            bytes_used = bytes_used.saturating_add(line_bytes);
            out.push(raw);
        }
        Ok((out, truncated))
    }

    // --- writes ----------------------------------------------------------------------------

    /// Bump local seq, sign, append, project. Nothing is persisted if the payload is invalid.
    pub fn append_local(&mut self, event_type: EventType, payload: Value) -> Result<Event> {
        let seq = self.local_wm() + 1;
        let mut event = Event::new(Uuid::new_v4(), event_type, self.local_id, (self.clock)(), seq, payload);
        if !event.payload().is_object() {
            return Err(CoreError::BadEvent("payload must be an object".into()));
        }
        event.sign(&self.signing);
        self.commit(&event)?;
        self.author_seq.insert(self.local_id, seq);
        self.dirty = true;
        let mut report = IngestReport::default();
        self.after_apply(&event, &mut report)?;
        // Playheads are frequent; tail replay covers them until the next flush.
        if event_type != EventType::Playhead {
            self.flush_snapshot()?;
        }
        Ok(event)
    }

    /// Verify and apply peer Events (Python `ingest_events`). A bad signature from a known
    /// author fails the batch; earlier Events in it stay applied. Batch is sorted by
    /// `(device_id, seq)` so shuffled in-memory callers still apply contiguously.
    pub fn ingest_events(&mut self, mut events: Vec<Event>) -> Result<IngestReport> {
        events.sort_by_key(|e| (e.device_id(), e.seq(), e.id()));
        let mut report = IngestReport::default();
        let result = events
            .into_iter()
            .try_for_each(|event| self.ingest_one(event, &mut report, true));
        self.flush_snapshot()?;
        result.map(|_| report)
    }

    fn ingest_one(&mut self, event: Event, report: &mut IngestReport, strict: bool) -> Result<()> {
        if event.device_id() == self.local_id
            || self.state.unpaired_device_ids.contains(&event.device_id())
        {
            // Advance pull cursors so sticky-unpaired / echo floods cannot wedge Sync.
            self.note_pull_skip(event.device_id(), event.seq());
            report.ignored += 1;
            return Ok(());
        }
        let Some(author) = self.state.devices.get(&event.device_id()) else {
            let author_id = event.device_id();
            let seq = event.seq();
            self.unknown_buffer.insert(event.id(), event);
            // Skip re-pull while buffered in RAM; flush on device_paired still applies these.
            self.note_pull_skip(author_id, seq);
            report.buffered += 1;
            return Ok(());
        };
        let wm = self.author_wm(event.device_id());
        if event.seq() <= wm {
            report.duplicates += 1;
            return Ok(());
        }
        if event.seq() > wm + 1 {
            // No lookahead cache: leave wm unchanged so the next pull still offers the gap.
            report.ignored += 1;
            return Ok(());
        }
        let author_pem = author.public_key_pem.clone();
        self.unknown_buffer.remove(&event.id());
        if !event.verify(&author_pem) {
            // Python laptop bags: playhead floats in durable JSON often differ from what
            // `signed_bytes()` rebuilds after `serde_json` parse (see `event_log` ULP test).
            // Playheads are not Catalog-authoritative; drop them but advance wm so later
            // Events from this author are not stalled behind a permanent seq hole.
            if event.event_type() == EventType::Playhead {
                self.author_seq.insert(event.device_id(), event.seq());
                self.dirty = true;
                report.rejected += 1;
                return Ok(());
            }
            if strict {
                return Err(CoreError::InvalidSignature(event.to_string()));
            }
            report.rejected += 1;
            return Ok(());
        }
        self.commit(&event)?;
        self.author_seq.insert(event.device_id(), event.seq());
        self.dirty = true;
        report.applied += 1;
        if event.event_type() == EventType::ReleaseCached {
            report.kick_fill = true;
        }
        self.after_apply(&event, report)
    }

    /// Append the row and project in one SQLite transaction; roll back (state untouched,
    /// because `apply` validates before mutating) on any failure.
    fn commit(&mut self, event: &Event) -> Result<()> {
        let raw = event.to_wire_json()?;
        let tx = self.conn.unchecked_transaction()?;
        tx.execute(
            "INSERT INTO events(id, device_id, seq, payload_json) VALUES(?1, ?2, ?3, ?4)",
            rusqlite::params![event.id().to_string(), event.device_id().to_string(), event.seq(), raw],
        )?;
        let now = (self.clock)();
        // Python's LocalEffects (File / folder side effects) are not applied here: Cache fill,
        // prune and Soft -> Hard deletes are driven by the fill pass and the verbs themselves.
        let _effects = projection::apply(&mut self.state, event, self.local_id, now)?;
        tx.commit()?;
        notice::mark(sections_for_event(event.event_type()));
        Ok(())
    }

    /// After a live apply: pairing flushes the author's buffered Events, unpairing drops them.
    fn after_apply(&mut self, event: &Event, report: &mut IngestReport) -> Result<()> {
        let id = event
            .payload()
            .get("id")
            .and_then(Value::as_str)
            .and_then(|s| Uuid::parse_str(s).ok());
        let Some(device_id) = id.filter(|d| *d != self.local_id) else {
            return Ok(());
        };
        match event.event_type() {
            EventType::DevicePaired if self.state.devices.contains_key(&device_id) => {
                // Buffer holds the skipped Events; SQL/author_seq take over after flush.
                self.pull_skip.remove(&device_id);
                self.flush_buffered_events_for(device_id, report)
            }
            EventType::DeviceUnpaired => {
                self.unknown_buffer.retain(|_, buffered| buffered.device_id() != device_id);
                Ok(())
            }
            _ => Ok(()),
        }
    }

    /// Buffered Events apply in per-author seq order. A buffered Event that fails
    /// verification is dropped (reported) so it cannot undo the pairing.
    fn flush_buffered_events_for(&mut self, author_id: Uuid, report: &mut IngestReport) -> Result<()> {
        let mut pending: Vec<Event> = self
            .unknown_buffer
            .values()
            .filter(|e| e.device_id() == author_id)
            .cloned()
            .collect();
        pending.sort_by_key(|e| (e.seq(), e.id()));
        for event in pending {
            self.ingest_one(event, report, false)?;
        }
        Ok(())
    }
}

impl Drop for Journal {
    fn drop(&mut self) {
        // Force a flush even if a hold was left open (e.g. panic unwinding).
        self.hold_depth = 0;
        let _ = self.flush_snapshot();
    }
}

/// Catalog Event -> section notices (Python `agent._VIEW_SECTIONS_FOR_EVENT`). `playhead`
/// has none: live position is Player state, and remounting lists every tick freezes the UI.
/// Non-playhead Events also mark Activity so the Shell Event feed can merge a newest page.
fn sections_for_event(event_type: EventType) -> &'static [Section] {
    use EventType::*;
    const MIXES: &[Section] = &[Section::Mixes, Section::Activity];
    const MIXES_PLAYLOG: &[Section] = &[Section::Mixes, Section::Playlog, Section::Activity];
    /// Annotate also marks Player so peer Rate/Reject/Tag on the mesh Current
    /// refreshes Player chrome (stars / rejected) without waiting on another notice.
    const ANNOTATE: &[Section] = &[
        Section::Mixes,
        Section::Playlog,
        Section::Player,
        Section::Activity,
    ];
    const INTENTS_CACHE_PLAYLOG: &[Section] = &[
        Section::Intents,
        Section::Cache,
        Section::Playlog,
        Section::Activity,
    ];
    const PEERS: &[Section] = &[Section::Peers, Section::Activity];
    const PEERS_INTENTS: &[Section] = &[Section::Peers, Section::Intents, Section::Activity];
    const CACHE_ACTIVITY: &[Section] = &[Section::Cache, Section::Activity];
    const LISTENING: &[Section] = &[Section::Playlog, Section::Player, Section::Activity];
    match event_type {
        ArtistAdded | ArtistUpdated | ArtistDeleted | MixAdded => MIXES,
        MixTagged | MixTagAdded | MixTagRemoved | MixRated | MixRejected | MixUnrejected => ANNOTATE,
        Played | Skipped | PastCleared | LastHeard => MIXES_PLAYLOG,
        IntentUpserted | IntentDeleted | SequenceBuilt | AssignmentSet | AssignmentCleared => {
            INTENTS_CACHE_PLAYLOG
        }
        DevicePaired | DeviceRenamed => PEERS,
        DeviceUnpaired => PEERS_INTENTS,
        ReleaseCached | ReleaseUncached => CACHE_ACTIVITY,
        OriginCookiesSet => &[Section::Activity],
        FocusedIntentSet | CurrentReleaseSet | ListeningModeSet => LISTENING,
        Playhead => &[],
    }
}

fn get_meta(conn: &Connection, key: &str) -> Result<Option<String>> {
    Ok(conn
        .query_row("SELECT value FROM meta WHERE key = ?1", [key], |r| r.get(0))
        .optional()?)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::bag;
    use serde_json::json;
    use tempfile::tempdir;

    fn rate(journal: &mut Journal, n: usize) {
        journal
            .append_local(
                EventType::MixRated,
                json!({
                    "mix_id": format!("aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa{n}"),
                    "stars": 3,
                }),
            )
            .unwrap();
    }

    #[test]
    fn boot_from_current_snapshot_reports_snapshot_hit_with_tail_count() {
        let dir = tempdir().unwrap();
        bag::open_or_bootstrap("boot-hit", dir.path()).unwrap();
        let mut journal = Journal::open(dir.path(), "boot-hit").unwrap();
        rate(&mut journal, 0);
        // Playheads do not flush; forgetting skips the Drop flush, like a killed process.
        for position in [1, 2] {
            journal
                .append_local(
                    EventType::Playhead,
                    json!({
                        "mix_id": "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa0",
                        "position_seconds": position,
                    }),
                )
                .unwrap();
        }
        std::mem::forget(journal);

        let journal = Journal::open(dir.path(), "boot-hit").unwrap();

        assert_eq!(journal.boot_report, Some(BootReport::Snapshot { tail_events: 2 }));
    }

    fn sql(data_dir: &Path, statement: &str) {
        Connection::open(data_dir.join(DB_FILENAME))
            .unwrap()
            .execute(statement, [])
            .unwrap();
    }

    fn reopen_report(data_dir: &Path, name: &str) -> BootReport {
        let journal = Journal::open(data_dir, name).unwrap();
        journal.boot_report.clone().unwrap()
    }

    #[test]
    fn boot_after_snapshot_miss_reports_full_replay_with_count_and_reason() {
        let dir = tempdir().unwrap();
        bag::open_or_bootstrap("boot-miss", dir.path()).unwrap();
        let mut journal = Journal::open(dir.path(), "boot-miss").unwrap();
        for n in 0..3 {
            rate(&mut journal, n);
        }
        drop(journal);

        sql(dir.path(), "DELETE FROM catalog_snapshot");
        let report = reopen_report(dir.path(), "boot-miss");
        assert_eq!(report, BootReport::FullReplay { events: 3, miss: SnapshotMiss::Absent });
        assert_eq!(report.to_string(), "full_replay events=3 miss=no_snapshot");

        sql(dir.path(), "UPDATE meta SET value = '1' WHERE key = 'projection_version'");
        let report = reopen_report(dir.path(), "boot-miss");
        assert_eq!(
            report,
            BootReport::FullReplay { events: 3, miss: SnapshotMiss::ProjectionVersion(1) }
        );
        assert_eq!(
            report.to_string(),
            format!("full_replay events=3 miss=projection_version stored=1 current={PROJECTION_VERSION}")
        );

        sql(dir.path(), "UPDATE catalog_snapshot SET blob = x'00' WHERE id = 1");
        let report = reopen_report(dir.path(), "boot-miss");
        assert_eq!(report, BootReport::FullReplay { events: 3, miss: SnapshotMiss::Failed });
        assert_eq!(report.to_string(), "full_replay events=3 miss=snapshot_failed");

        let report = reopen_report(dir.path(), "boot-miss");
        assert_eq!(report.to_string(), "snapshot tail_events=0", "full replay rewrote it");
    }

    #[test]
    fn hold_batches_snapshot_writes_across_appends() {
        let dir = tempdir().unwrap();
        bag::open_or_bootstrap("hold-batch", dir.path()).unwrap();
        let mut journal = Journal::open(dir.path(), "hold-batch").unwrap();
        let before = journal.snapshot_writes;

        journal
            .hold(|j| {
                for i in 0..5 {
                    j.append_local(
                        EventType::MixRated,
                        json!({
                            "mix_id": format!("aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa{i}"),
                            "stars": 3,
                        }),
                    )?;
                    // Mid-hold: deferred — still the boot count.
                    assert_eq!(j.snapshot_writes, before);
                }
                Ok(())
            })
            .expect("hold");

        assert_eq!(
            journal.snapshot_writes,
            before + 1,
            "outermost hold exit flushes once"
        );
    }

    #[test]
    fn event_wires_byte_budget_truncates_and_resumes() {
        let dir = tempdir().unwrap();
        bag::open_or_bootstrap("byte-budget", dir.path()).unwrap();
        let mut journal = Journal::open(dir.path(), "byte-budget").unwrap();
        let fat = "x".repeat(4_000);
        for i in 0..4 {
            journal
                .append_local(
                    EventType::OriginCookiesSet,
                    json!({
                        "hash": format!("hash-{i:02}"),
                        "netscape": format!("{fat}-{i}"),
                        "kind": "youtube",
                    }),
                )
                .unwrap();
        }
        let author = journal.local_id().to_string();
        let wire_len = journal
            .event_wires_after_cursors(&BTreeMap::new(), Some(1), None)
            .unwrap()
            .0[0]
            .len();
        // Budget fits one NDJSON line (+ newline) but not two.
        let budget = wire_len + 1 + 10;

        let (first, truncated) = journal
            .event_wires_after_cursors(&BTreeMap::new(), Some(2000), Some(budget))
            .unwrap();
        assert!(truncated, "second fat Event must trip the byte budget");
        assert_eq!(first.len(), 1, "budget admits exactly one fat line");

        let cursors = BTreeMap::from([(author.clone(), 1i64)]);
        let (second, truncated2) = journal
            .event_wires_after_cursors(&cursors, Some(2000), Some(budget))
            .unwrap();
        assert!(truncated2);
        assert_eq!(second.len(), 1);

        let cursors = BTreeMap::from([(author.clone(), 2i64)]);
        let (third, truncated3) = journal
            .event_wires_after_cursors(&cursors, Some(2000), Some(budget))
            .unwrap();
        assert!(truncated3);
        assert_eq!(third.len(), 1);

        let cursors = BTreeMap::from([(author, 3i64)]);
        let (last, truncated4) = journal
            .event_wires_after_cursors(&cursors, Some(2000), Some(budget))
            .unwrap();
        assert!(!truncated4, "final Event empties the delta");
        assert_eq!(last.len(), 1);
    }

    #[test]
    fn event_wires_byte_budget_always_emits_at_least_one() {
        let dir = tempdir().unwrap();
        bag::open_or_bootstrap("byte-budget-one", dir.path()).unwrap();
        let mut journal = Journal::open(dir.path(), "byte-budget-one").unwrap();
        journal
            .append_local(
                EventType::OriginCookiesSet,
                json!({
                    "hash": "solo-hash",
                    "netscape": "x".repeat(8_000),
                    "kind": "youtube",
                }),
            )
            .unwrap();
        let (wires, truncated) = journal
            .event_wires_after_cursors(&BTreeMap::new(), Some(2000), Some(64))
            .unwrap();
        assert_eq!(wires.len(), 1, "single Event must still ship under a tiny budget");
        assert!(!truncated);
    }
}
