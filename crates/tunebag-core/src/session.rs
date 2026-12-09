use std::path::{Path, PathBuf};

use serde_json::{json, Value};

use crate::bag;
use crate::catalog::{CatalogView, Result};
use crate::invoke;

pub struct CoreSession {
    pub data_dir: PathBuf,
    pub device_id: String,
    /// Explicit start argument from the Shell / SKU (never read from the environment).
    pub origin_fetch: bool,
    /// True only while Cache fill runs. Rust has no fill loop yet, so this is always
    /// false (Python's `bridge_start` also defers fill: `kick_fill=False`).
    pub fill_in_progress: bool,
    pub(crate) catalog: CatalogView,
}

impl CoreSession {
    /// Open the bag under `data_dir`, creating Device identity and an empty Event bag on
    /// a fresh directory. `origin_fetch` is the Shell/SKU capability flag (restricted = false).
    pub fn start(name: &str, data_dir: PathBuf, origin_fetch: bool) -> Result<Self> {
        std::fs::create_dir_all(&data_dir)?;
        let data_dir = data_dir.canonicalize().unwrap_or(data_dir);

        let device_id = bag::open_or_bootstrap(name, &data_dir)?;
        let catalog = CatalogView::open(&data_dir)?;

        Ok(Self {
            data_dir,
            device_id,
            origin_fetch,
            fill_in_progress: false,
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

pub fn default_data_dir(name: &str) -> PathBuf {
    if let Ok(home) = std::env::var("HOME") {
        return Path::new(&home).join(".tunebag").join(name);
    }
    PathBuf::from(format!(".tunebag/{name}"))
}
