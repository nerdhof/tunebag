use std::ops::Deref;
use std::sync::MutexGuard;

use serde_json::{json, Value};

use crate::error::set_last_error;
use crate::journal::Journal;
use crate::pairing::fingerprint_from_key;
use crate::projection::{CatalogState, Intent};

/// The projected Catalog under the shared Journal lock. The Journal is shared with the Peer
/// listener thread (pairing writes `device_paired` from there), so a view holds the lock for
/// as long as it lives: take it, build the snapshot, drop it.
pub(crate) struct StateGuard<'a>(MutexGuard<'a, Journal>);

impl Deref for StateGuard<'_> {
    type Target = CatalogState;
    fn deref(&self) -> &CatalogState {
        self.0.state()
    }
}

/// Read-only Device core snapshots over the projected Catalog (`Journal::state`).
pub struct CatalogView<'a> {
    state: StateGuard<'a>,
}

impl<'a> CatalogView<'a> {
    pub(crate) fn new(journal: MutexGuard<'a, Journal>) -> Self {
        Self {
            state: StateGuard(journal),
        }
    }

    fn intents_sorted(&self) -> Vec<&Intent> {
        // `BTreeMap` order: same as the sorted-key snapshot Python restarts from.
        self.state.intents.values().collect()
    }

    pub fn intents(&self) -> Value {
        Value::Array(
            self.intents_sorted()
                .into_iter()
                .map(|intent| {
                    json!({
                        "id": intent.id.to_string(),
                        "name": intent.name,
                    })
                })
                .collect(),
        )
    }

    /// Paired Peers from the projection (`device_paired` Events). Discovery candidates are
    /// not ported yet (ticket 04/05), so `candidates` stays empty.
    pub fn peers_snapshot(&self) -> Value {
        let peers: Vec<Value> = self
            .state
            .devices
            .values()
            .filter(|d| Some(d.id) != self.state.local_device_id)
            .map(|peer| {
                json!({
                    "id": peer.id.to_string(),
                    "name": peer.name,
                    "public_key_pem": peer.public_key_pem,
                    "priority": peer.priority,
                    "fingerprint": fingerprint_from_key(&peer.public_key_pem),
                })
            })
            .collect();
        json!({
            "peers": peers,
            "candidates": [],
        })
    }

    /// Default (nothing playing) shape. Playhead-driven state lands with Playlog (ticket 07).
    pub fn player_state(&self, _intent_id: Option<&str>) -> Value {
        json!({
            "album_index": null,
                "artist": null,
            "artist_url": null,
            "current_mix_id": null,
            "duration_seconds": null,
            "has_cover": false,
            "intent_id": null,
            "kind": null,
            "platform": null,
            "played": false,
            "playing": false,
            "position_seconds": 0.0,
            "rejected": false,
            "rejected_at": null,
            "release_year": null,
            "size_bytes": null,
            "stars": null,
            "tags": [],
            "title": null,
            "tracks": [],
            "url": null,
        })
    }

    pub fn cache_snapshot(&self, fill_in_progress: bool) -> Value {
        let zero_bucket = json!({
            "count": 0,
            "duration_seconds": 0,
            "size_bytes": 0,
        });
        let groups: Vec<Value> = self
            .state
            .intents
            .values()
            .map(|intent| {
                json!({
                    "id": intent.id.to_string(),
                    "name": intent.name,
                    "overview": {
                        "cached": zero_bucket,
                        "failed": zero_bucket,
                        "loading": zero_bucket,
                        "pending": zero_bucket,
                    },
                    "mixes": [],
                })
            })
            .collect();
        json!({
            "groups": groups,
            "cache_summary": {
                "count": 0,
                "duration_seconds": 0,
                "size_bytes": 0,
            },
            "downloading_mix_id": null,
            "downloads": [],
            "fill_in_progress": fill_in_progress,
        })
    }

    pub fn cache_supply_headline(&self, fill_in_progress: bool) -> Value {
        if fill_in_progress {
            return json!({
                "kind": "filling",
                "message": "Filling cache for assigned mixes\u{2026}",
            });
        }
        if self.state.intents.is_empty() {
            return json!({
                "kind": "empty",
                "message": "Create an Intent and assign listening hours, or tap Fill.",
            });
        }
        json!({
            "kind": "ready",
            "message": "Assigned mixes are cached on this Device.",
        })
    }
}

#[derive(Debug, thiserror::Error)]
pub enum CoreError {
    #[error("{0}")]
    BagNotReady(String),
    #[error("unknown bridge method: {0}")]
    UnknownMethod(String),
    #[error("arguments must be a JSON object")]
    BadArguments,
    #[error("not implemented: {0}")]
    NotImplemented(String),
    #[error("identity bootstrap failed: {0}")]
    Identity(String),
    /// Ephemeral pairing refused (Python `ValueError` text, so Shell chrome reads the same).
    #[error("{0}")]
    Pairing(String),
    #[error("bad event: {0}")]
    BadEvent(String),
    #[error("event signature mismatch: {0}")]
    InvalidSignature(String),
    #[error(transparent)]
    Sqlite(#[from] rusqlite::Error),
    #[error(transparent)]
    Json(#[from] serde_json::Error),
    #[error(transparent)]
    Io(#[from] std::io::Error),
}

pub type Result<T> = std::result::Result<T, CoreError>;

impl CoreError {
    pub fn log(self) -> Self {
        set_last_error(self.to_string());
        self
    }
}