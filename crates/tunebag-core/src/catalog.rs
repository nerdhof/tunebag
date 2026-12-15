use std::collections::HashMap;
use std::ops::Deref;
use std::sync::MutexGuard;

use serde_json::{json, Value};
use uuid::Uuid;

use crate::error::set_last_error;
use crate::journal::Journal;
use crate::pairing::fingerprint_from_key;
use crate::projection::{CatalogState, Intent};
use crate::sequence;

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

impl StateGuard<'_> {
    fn locator_hints(&self) -> Result<Vec<(uuid::Uuid, String)>> {
        self.0.locator_hints()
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

    /// `mixMatchingIntents`: Intents whose filter accepts this Release (rejected → empty).
    pub fn matching_intents(&self, mix_id: Uuid) -> Result<Value> {
        let mix = self
            .state
            .mixes
            .get(&mix_id)
            .ok_or_else(|| CoreError::Refused(format!("unknown mix {mix_id}")))?;
        if mix.rejected {
            return Ok(json!({ "intents": [] }));
        }
        let intents: Vec<Value> = self
            .state
            .intents
            .values()
            .filter(|intent| sequence::matches_filter(mix, intent))
            .map(|intent| json!({ "id": intent.id.to_string(), "name": intent.name }))
            .collect();
        Ok(json!({ "intents": intents }))
    }

    /// Catalog tag suggestions (Python `DeviceCoreApi.tags_suggest` / `CatalogState.suggest_tags`).
    /// Empty query → all tags by popularity then name; non-empty → prefix match, limit 6.
    pub fn tags_suggest(&self, query: &str) -> Value {
        let mut counts: HashMap<&str, usize> = HashMap::new();
        for mix in self.state.mixes.values() {
            for tag in &mix.tags {
                *counts.entry(tag.as_str()).or_insert(0) += 1;
            }
        }
        let needle = query.trim().to_lowercase();
        let mut matches: Vec<&str> = counts
            .keys()
            .copied()
            .filter(|name| needle.is_empty() || name.starts_with(&needle))
            .collect();
        matches.sort_by(|a, b| {
            counts
                .get(b)
                .cmp(&counts.get(a))
                .then_with(|| a.cmp(b))
        });
        let limit = if needle.is_empty() {
            counts.len().max(1)
        } else {
            6
        };
        matches.truncate(limit);
        json!({ "tags": matches })
    }

    /// Paired Peers from the projection (`device_paired` Events). `candidates` are empty
    /// here; [`PairingHub::peers_snapshot`] fills LAN ads after a browse pass.
    pub fn peers_snapshot(&self) -> Value {
        let locators: std::collections::BTreeMap<uuid::Uuid, String> = self
            .state
            .locator_hints()
            .unwrap_or_default()
            .into_iter()
            .collect();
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
                    "locator": locators.get(&peer.id).cloned().unwrap_or_default(),
                })
            })
            .collect();
        json!({
            "peers": peers,
            "candidates": [],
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
    /// A Device verb refused its arguments or state (unknown id, missing argument, nothing to
    /// act on). Text reads like Python's `KeyError` / `ValueError` so Shell chrome stays the same.
    #[error("{0}")]
    Refused(String),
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