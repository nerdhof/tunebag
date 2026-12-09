//! Driver for `tests/test_tunebag_core_fresh_bag.py`: bootstrap a fresh bag with Rust,
//! dump the read-only invoke results, and leave the bag for Python to open.
//! No-op unless `TUNEBAG_FRESH_BAG_DIR` and `TUNEBAG_FRESH_BAG_OUT` are set.

use std::path::PathBuf;

use serde_json::{json, Map, Value};
use tunebag_core::CoreSession;

const METHODS: [&str; 7] = [
    "capabilities",
    "isMetered",
    "intents",
    "peersSnapshot",
    "cacheSnapshot",
    "cacheSupplyHeadline",
    "playerState",
];

#[test]
fn export_fresh_bag_and_snapshots() {
    let (Ok(dir), Ok(out)) = (
        std::env::var("TUNEBAG_FRESH_BAG_DIR"),
        std::env::var("TUNEBAG_FRESH_BAG_OUT"),
    ) else {
        return;
    };
    let mut session =
        CoreSession::start("fresh-export", PathBuf::from(dir), true).expect("fresh start");
    let mut results = Map::new();
    for method in METHODS {
        let value = session
            .invoke(method, &json!({}))
            .unwrap_or_else(|e| panic!("rust invoke {method}: {e}"));
        results.insert(method.to_string(), value);
    }
    results.insert("_start".into(), session.start_metadata());
    std::fs::write(out, Value::Object(results).to_string()).unwrap();
}
