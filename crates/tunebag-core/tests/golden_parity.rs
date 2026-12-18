//! Parity vs Python ``bridge_invoke`` on a Python-bootstrapped bag (see pytest orchestration).

use std::path::PathBuf;
use std::process::Command;

use serde_json::{json, Value};
use tunebag_core::CoreSession;

fn golden_methods() -> Vec<(&'static str, Value)> {
    vec![
        ("capabilities", json!({})),
        ("isMetered", json!({})),
        ("intents", json!({})),
        ("peersSnapshot", json!({})),
        ("cacheSnapshot", json!({})),
        ("cacheSupplyHeadline", json!({})),
        ("playerState", json!({})),
    ]
}

/// Keys Rust adds on purpose (honesty about what the core does not port); Python never sends them.
fn without_rust_only(method: &str, mut value: Value) -> Value {
    if method == "isMetered" {
        if let Some(object) = value.as_object_mut() {
            object.remove("supported");
        }
    }
    // Mesh listening (ADR-0017): Focus / Listening mode are Event-log state the Python companion
    // (dev-only, local transport) projects but does not author or read for its Player / Playlog.
    let mesh_keys: &[&str] = match method {
        "playerState" => &["focused_intent_id", "listening_mode"],
        "playlog" => &["focused_intent_id", "listening_mode", "current_is_focused_head"],
        _ => &[],
    };
    if let Some(object) = value.as_object_mut() {
        for key in mesh_keys {
            object.remove(*key);
        }
    }
    value
}

fn python_oracle(bag: &str, method: &str, args: &Value) -> Value {
    let script = r#"
import json, sys
from tunebag.device_shell_host import bridge_start, bridge_invoke, bridge_stop, _reset_bridge_for_tests
bag, method, args_json = sys.argv[1], sys.argv[2], sys.argv[3]
args = json.loads(args_json)
_reset_bridge_for_tests()
bridge_start("golden", data_dir=bag)
try:
    print(json.dumps(bridge_invoke(method, args)))
finally:
    bridge_stop()
"#;
    let pythonpath = std::env::var("PYTHONPATH").unwrap_or_else(|_| "src".into());
    let out = Command::new("python3")
        .env("PYTHONPATH", pythonpath)
        .env("TUNEBAG_SHELL_SKIP_BACKGROUND", "1")
        .arg("-c")
        .arg(script)
        .arg(bag)
        .arg(method)
        .arg(args.to_string())
        .output()
        .unwrap_or_else(|e| panic!("spawn python oracle: {e}"));
    assert!(
        out.status.success(),
        "python oracle for {method}: {}",
        String::from_utf8_lossy(&out.stderr)
    );
    serde_json::from_slice(&out.stdout).unwrap_or_else(|e| {
        panic!(
            "oracle json for {method}: {e}; stdout={}",
            String::from_utf8_lossy(&out.stdout)
        )
    })
}

#[test]
fn rust_invoke_matches_python_oracle_on_seeded_bag() {
    let bag = std::env::var("TUNEBAG_TEST_BAG").unwrap_or_default();
    if bag.is_empty() {
        return;
    }
    let py_meta = python_oracle(&bag, "capabilities", &json!({}));
    let _ = py_meta;

    let mut session = CoreSession::start("golden", PathBuf::from(&bag), true).expect("rust start");
    for (method, args) in golden_methods().iter() {
        let expected = python_oracle(&bag, method, args);
        let actual = session.invoke(method, args).unwrap_or_else(|e| {
            panic!("rust invoke {method}: {e}")
        });
        assert_eq!(without_rust_only(method, actual), expected, "method {method}");
    }
}