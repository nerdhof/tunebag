use std::path::{Path, PathBuf};

use rusqlite::Connection;
use serde_json::{json, Value};
use uuid::Uuid;

use crate::catalog::{CatalogView, CoreError, Result};
use crate::invoke;

pub struct CoreSession {
    pub data_dir: PathBuf,
    pub device_id: String,
    pub origin_fetch: bool,
    /// Mirrors Python `request_fill()` on host start.
    pub fill_in_progress: bool,
    pub(crate) catalog: CatalogView,
}

impl CoreSession {
    pub fn start(name: &str, data_dir: PathBuf) -> Result<Self> {
        let data_dir = data_dir
            .canonicalize()
            .unwrap_or_else(|_| data_dir.clone());
        std::fs::create_dir_all(&data_dir)?;

        let db_path = data_dir.join("tunebag.sqlite");
        if !db_path.is_file() {
            return Err(CoreError::BagNotReady(format!(
                "no tunebag.sqlite under {}; bootstrap still requires Python DeviceAgent",
                data_dir.display()
            )));
        }

        let conn = Connection::open(&db_path)?;
        let device_id: String = conn
            .query_row(
                "SELECT value FROM meta WHERE key = 'device_id'",
                [],
                |row| row.get(0),
            )
            .map_err(|_| CoreError::BagNotReady("device_id missing in meta".into()))?;

        let origin_fetch = env_origin_fetch();
        let catalog = CatalogView::open(&data_dir)?;
        let fill_in_progress = !catalog.intents().as_array().unwrap_or(&vec![]).is_empty();

        let _ = name; // reserved for default_data_dir parity when Rust owns bootstrap

        Ok(Self {
            data_dir,
            device_id,
            origin_fetch,
            fill_in_progress,
            catalog,
        })
    }

    pub fn reload_catalog(&mut self) -> Result<()> {
        self.catalog = CatalogView::open(&self.data_dir)?;
        Ok(())
    }

    pub fn invoke(&mut self, method: &str, args: &Value) -> Result<Value> {
        invoke::dispatch(self, method, args)
    }

    pub fn start_metadata(&self) -> Value {
        json!({
            "deviceId": self.device_id,
            "dataDir": self.data_dir.to_string_lossy(),
        })
    }
}

fn env_origin_fetch() -> bool {
    match std::env::var("TUNEBAG_ORIGIN_FETCH") {
        Ok(value) => {
            let v = value.trim().to_ascii_lowercase();
            !(v == "0" || v == "false" || v == "no")
        }
        Err(_) => true,
    }
}

pub fn default_data_dir(name: &str) -> PathBuf {
    if let Ok(home) = std::env::var("HOME") {
        return Path::new(&home)
            .join(".tunebag")
            .join(name);
    }
    PathBuf::from(format!(".tunebag/{name}"))
}

#[allow(dead_code)]
fn new_device_id() -> String {
    Uuid::new_v4().to_string()
}