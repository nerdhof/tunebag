use std::collections::HashMap;
use std::path::Path;

use rusqlite::Connection;
use serde::Deserialize;
use serde_json::{json, Value};

use crate::error::set_last_error;

use crate::bag::PROJECTION_VERSION;

#[derive(Debug, Deserialize)]
struct CatalogSnapshot {
    projection_version: i64,
    intents: HashMap<String, IntentRow>,
    #[serde(default)]
    mixes: HashMap<String, MixRow>,
    #[serde(default)]
    playheads: HashMap<String, PlayheadRow>,
}

#[derive(Debug, Deserialize)]
struct IntentRow {
    id: String,
    name: String,
}

#[derive(Debug, Deserialize)]
struct MixRow {
    id: String,
    #[serde(default)]
    artist_name: Option<String>,
    #[serde(default)]
    title: Option<String>,
}

#[derive(Debug, Deserialize)]
struct PlayheadRow {
    #[serde(default)]
    intent_id: Option<String>,
    #[serde(default)]
    mix_id: Option<String>,
    #[serde(default)]
    position_seconds: Option<f64>,
    #[serde(default)]
    playing: Option<bool>,
}

pub struct CatalogView {
    snapshot: CatalogSnapshot,
}

impl CatalogView {
    pub fn open(data_dir: &Path) -> Result<Self> {
        let db_path = data_dir.join("tunebag.sqlite");
        if !db_path.is_file() {
            return Err(CoreError::BagNotReady(format!(
                "missing {}",
                db_path.display()
            )));
        }
        let conn = Connection::open(&db_path)?;
        let blob: Vec<u8> = conn
            .query_row(
                "SELECT blob FROM catalog_snapshot WHERE id = 1",
                [],
                |row| row.get(0),
            )
            .map_err(|_| CoreError::BagNotReady("catalog_snapshot row missing".into()))?;
        let snapshot: CatalogSnapshot = serde_json::from_slice(&blob)?;
        if snapshot.projection_version != PROJECTION_VERSION {
            return Err(CoreError::BagNotReady(format!(
                "projection_version {} unsupported",
                snapshot.projection_version
            )));
        }
        Ok(Self { snapshot })
    }

    pub fn intents(&self) -> Value {
        let mut rows: Vec<_> = self.snapshot.intents.values().collect();
        rows.sort_by(|a, b| a.id.cmp(&b.id));
        Value::Array(
            rows.into_iter()
                .map(|intent| {
                    json!({
                        "id": intent.id,
                        "name": intent.name,
                    })
                })
                .collect(),
        )
    }

    pub fn peers_snapshot(&self) -> Value {
        json!({
            "peers": [],
            "candidates": [],
        })
    }

    pub fn player_state(&self, intent_id: Option<&str>) -> Value {
        let resolved = intent_id.and_then(|id| self.snapshot.playheads.get(id));
        if let Some(head) = resolved {
            return json!({
                "intent_id": head.intent_id,
                "current_mix_id": head.mix_id,
                "position_seconds": head.position_seconds.unwrap_or(0.0),
                "playing": head.playing.unwrap_or(false),
                "album_index": null,
                "artist": null,
                "artist_url": null,
                "duration_seconds": null,
                "has_cover": false,
                "kind": null,
                "platform": null,
                "played": false,
                "rejected": false,
                "rejected_at": null,
                "release_year": null,
                "size_bytes": null,
                "stars": null,
                "tags": [],
                "title": null,
                "tracks": [],
                "url": null,
            });
        }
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
            .snapshot
            .intents
            .values()
            .map(|intent| {
                json!({
                    "id": intent.id,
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
        if self.snapshot.intents.is_empty() {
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