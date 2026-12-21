//! One-shot Event-log repair: restore per-author contiguous `seq` after playhead-row deletes.
//!
//! Compacted playheads punch holes in per-author seq. Ingest only accepts `wm + 1`, so those
//! holes stall Peer sync. This rewrite:
//! - keeps the newest playhead per `(original device_id, mix_id)` (one-time shrink);
//! - renumbers + re-signs **local** rows to `1..n`;
//! - leaves **contiguous foreign** authors byte-identical;
//! - **re-homes gapped foreign** rows onto the local device (only we hold a signing key) so a
//!   wiped Peer can pull a complete suffix after re-pair.
//!
//! Quit any Shell holding the bag before running. Always writes a `.bak-seq-rewrite-*` copy first.

use std::collections::{BTreeMap, BTreeSet, HashMap};
use std::fs;
use std::path::{Path, PathBuf};

use ed25519_dalek::pkcs8::DecodePrivateKey;
use ed25519_dalek::SigningKey;
use rusqlite::Connection;
use uuid::Uuid;

use crate::bag::DB_FILENAME;
use crate::catalog::{CoreError, Result};
use crate::event::{Event, EventType};

const META_DEVICE_ID: &str = "device_id";
const META_PRIVATE_KEY_PEM: &str = "private_key_pem";
const META_PUBLIC_KEY_PEM: &str = "public_key_pem";

/// Summary of a successful [`rewrite_event_log_seqs`] pass.
#[derive(Debug, Clone)]
pub struct SeqRewriteReport {
    pub backup_path: PathBuf,
    pub before_rows: usize,
    pub after_rows: usize,
    pub playheads_dropped: usize,
    pub local_rewritten: usize,
    pub foreign_kept: usize,
    pub foreign_rehomed: usize,
    pub gapped_foreign_authors: Vec<Uuid>,
}

/// Rewrite `data_dir/tunebag.sqlite` Event seqs for Peer-sync safety. See module docs.
pub fn rewrite_event_log_seqs(data_dir: &Path) -> Result<SeqRewriteReport> {
    let db_path = data_dir.join(DB_FILENAME);
    if !db_path.is_file() {
        return Err(CoreError::BagNotReady(format!(
            "no bag at {}",
            db_path.display()
        )));
    }

    let stamp = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or(0);
    let backup_path = data_dir.join(format!("tunebag.sqlite.bak-seq-rewrite-{stamp}"));
    fs::copy(&db_path, &backup_path).map_err(|e| {
        CoreError::BagNotReady(format!("backup {} → {}: {e}", db_path.display(), backup_path.display()))
    })?;

    let conn = Connection::open(&db_path)?;
    let local_id = Uuid::parse_str(&meta(&conn, META_DEVICE_ID)?)
        .map_err(|e| CoreError::Identity(format!("bad device_id: {e}")))?;
    let signing = SigningKey::from_pkcs8_pem(&meta(&conn, META_PRIVATE_KEY_PEM)?)
        .map_err(|e| CoreError::Identity(format!("bad private_key_pem: {e}")))?;
    let local_pub = meta(&conn, META_PUBLIC_KEY_PEM)?;

    let mut rows: Vec<(i64, String, i64, String)> = Vec::new();
    {
        let mut stmt = conn.prepare(
            "SELECT rowid, device_id, seq, payload_json FROM events ORDER BY rowid",
        )?;
        let mapped = stmt.query_map([], |r| {
            Ok((
                r.get::<_, i64>(0)?,
                r.get::<_, String>(1)?,
                r.get::<_, i64>(2)?,
                r.get::<_, String>(3)?,
            ))
        })?;
        for row in mapped {
            rows.push(row?);
        }
    }
    let before_rows = rows.len();

    let mut by_author: BTreeMap<Uuid, Vec<i64>> = BTreeMap::new();
    for (_, device_raw, seq, _) in &rows {
        let Ok(id) = Uuid::parse_str(device_raw) else {
            continue;
        };
        by_author.entry(id).or_default().push(*seq);
    }
    let mut gapped_foreign: BTreeSet<Uuid> = BTreeSet::new();
    for (id, seqs) in &mut by_author {
        seqs.sort_unstable();
        if *id == local_id {
            continue;
        }
        if !seqs_contiguous(seqs) {
            gapped_foreign.insert(*id);
        }
    }
    // Authors whose rows we renumber (and may trim playheads for). Contiguous foreign stay intact.
    let rewrite_authors: BTreeSet<Uuid> = std::iter::once(local_id)
        .chain(gapped_foreign.iter().copied())
        .collect();

    // Newest playhead per (author, mix) by rowid — only for authors we renumber.
    let mut latest_playhead: HashMap<(Uuid, String), i64> = HashMap::new();
    for (rowid, device_raw, _, raw) in &rows {
        let Ok(author) = Uuid::parse_str(device_raw) else {
            continue;
        };
        if !rewrite_authors.contains(&author) {
            continue;
        }
        let Ok(event) = Event::from_wire_json(raw) else {
            continue;
        };
        if event.event_type() != EventType::Playhead {
            continue;
        }
        let Some(mix) = event.payload().get("mix_id").and_then(|v| v.as_str()) else {
            continue;
        };
        latest_playhead
            .entry((author, mix.to_string()))
            .and_modify(|r| *r = (*r).max(*rowid))
            .or_insert(*rowid);
    }
    let keep_playhead_rowids: BTreeSet<i64> = latest_playhead.values().copied().collect();

    enum OutRow {
        Raw { device_id: String, seq: i64, payload_json: String },
        Event(Event),
    }

    let mut out: Vec<OutRow> = Vec::with_capacity(rows.len());
    let mut local_seq: i64 = 0;
    let mut playheads_dropped = 0;
    let mut local_rewritten = 0;
    let mut foreign_kept = 0;
    let mut foreign_rehomed = 0;

    for (rowid, device_raw, seq, raw) in &rows {
        let Ok(author) = Uuid::parse_str(device_raw) else {
            return Err(CoreError::BadEvent(format!("bad device_id in events: {device_raw}")));
        };
        if rewrite_authors.contains(&author) {
            let event = Event::from_wire_json(raw)?;
            if event.event_type() == EventType::Playhead && !keep_playhead_rowids.contains(rowid) {
                playheads_dropped += 1;
                continue;
            }
            local_seq += 1;
            let mut rewritten = Event::new(
                event.id(),
                event.event_type(),
                local_id,
                event.created_at(),
                local_seq,
                event.payload().clone(),
            );
            rewritten.sign(&signing);
            if !rewritten.verify(&local_pub) {
                return Err(CoreError::InvalidSignature(rewritten.to_string()));
            }
            if author == local_id {
                local_rewritten += 1;
            } else {
                foreign_rehomed += 1;
            }
            out.push(OutRow::Event(rewritten));
        } else {
            // Contiguous foreign: keep durable bytes (signatures / float spellings).
            foreign_kept += 1;
            out.push(OutRow::Raw {
                device_id: device_raw.clone(),
                seq: *seq,
                payload_json: raw.clone(),
            });
        }
    }

    let after_rows = out.len();
    let tx = conn.unchecked_transaction()?;
    tx.execute_batch(
        "DELETE FROM events;
         DELETE FROM catalog_snapshot;
         DELETE FROM meta WHERE key = 'snapshot_tip_rowid';",
    )?;
    {
        let mut insert = tx.prepare(
            "INSERT INTO events(id, device_id, seq, payload_json) VALUES(?1, ?2, ?3, ?4)",
        )?;
        for row in &out {
            match row {
                OutRow::Raw {
                    device_id,
                    seq,
                    payload_json,
                } => {
                    let event = Event::from_wire_json(payload_json)?;
                    insert.execute(rusqlite::params![
                        event.id().to_string(),
                        device_id,
                        seq,
                        payload_json
                    ])?;
                }
                OutRow::Event(event) => {
                    let wire = event.to_wire_json()?;
                    insert.execute(rusqlite::params![
                        event.id().to_string(),
                        event.device_id().to_string(),
                        event.seq(),
                        wire
                    ])?;
                }
            }
        }
    }
    tx.commit()?;
    // Reclaim pages from the deleted playhead soup.
    let _ = conn.execute_batch("VACUUM;");

    Ok(SeqRewriteReport {
        backup_path,
        before_rows,
        after_rows,
        playheads_dropped,
        local_rewritten,
        foreign_kept,
        foreign_rehomed,
        gapped_foreign_authors: gapped_foreign.into_iter().collect(),
    })
}

fn seqs_contiguous(seqs: &[i64]) -> bool {
    if seqs.is_empty() {
        return true;
    }
    let mut expected = seqs[0];
    for seq in seqs {
        if *seq != expected {
            return false;
        }
        expected += 1;
    }
    true
}

fn meta(conn: &Connection, key: &str) -> Result<String> {
    conn.query_row("SELECT value FROM meta WHERE key = ?1", [key], |r| r.get(0))
        .map_err(|_| CoreError::BagNotReady(format!("bag identity missing meta {key:?}")))
}
