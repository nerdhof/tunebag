//! `activitySnapshot` invoke: operational notes ring for Activity merge.

mod common;

use common::*;
use serde_json::json;

#[test]
fn activity_snapshot_starts_empty_and_is_array() {
    let mut bag = bag(1, 1, 0);
    let snap = bag.invoke("activitySnapshot", json!({}));
    assert!(snap["entries"].is_array());
    assert_eq!(snap["entries"], json!([]));
}
