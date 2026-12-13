//! The README invoke matrix is the agent-facing contract: every row is exercised here.

use serde_json::json;
use tunebag_core::{CoreError, CoreSession};

const README: &str = include_str!("../README.md");

/// Implemented verbs that cannot succeed on `{}` (they need an argument or a live session):
/// they must refuse (a pairing refusal or a refused argument), never `NotImplemented` / unknown.
const NEEDS_ARGS_OR_SESSION: &[&str] = &[
    "unpair",
    "rememberPeerLocator",
    "pairSessionJoin",
    "pairSessionConfirm",
    "playablePath",
    "coverPath",
    // Play signals that need a Playlog / current Release / Intent in play.
    "playlog",
    "beginTransport",
    "reportPlayhead",
    "seek",
    "skip",
    "markPlayed",
    // Annotate verbs need a mix / intent id.
    "mixRate",
    "mixReject",
    "mixUnreject",
    "mixTag",
    "mixUntag",
    "intentSequenceDrop",
];

fn matrix_rows() -> Vec<(String, String)> {
    let section = README
        .split("## Invoke matrix")
        .nth(1)
        .expect("README has an Invoke matrix section");
    section
        .lines()
        .filter(|l| l.starts_with("| `"))
        .map(|l| {
            let cells: Vec<&str> = l.split('|').map(str::trim).collect();
            (cells[1].trim_matches('`').to_string(), cells[2].to_string())
        })
        .collect()
}

#[test]
fn every_readme_row_behaves_as_documented() {
    // `pairSessionStart` opens the Peer listener; keep it on loopback for the test.
    std::env::set_var("TUNEBAG_PEER_BIND", "127.0.0.1");
    let dir = tempfile::tempdir().unwrap();
    let mut session = CoreSession::start("matrix", dir.path().to_path_buf(), true).unwrap();
    let rows = matrix_rows();
    assert!(rows.len() >= 50, "matrix looks truncated: {} rows", rows.len());
    for (method, status) in rows {
        let outcome = session.invoke(&method, &json!({}));
        match status.as_str() {
            "NotImplemented" => assert!(
                matches!(outcome, Err(CoreError::NotImplemented(_))),
                "{method}: documented NotImplemented, got {outcome:?}"
            ),
            "implemented" if NEEDS_ARGS_OR_SESSION.contains(&method.as_str()) => assert!(
                matches!(outcome, Err(CoreError::Pairing(_) | CoreError::Refused(_))),
                "{method}: expected a refusal on empty args, got {outcome:?}"
            ),
            "implemented" | "alias" => assert!(
                outcome.is_ok(),
                "{method}: documented {status}, got {outcome:?}"
            ),
            other => panic!("{method}: unknown status {other:?}"),
        }
    }
}

/// Metered gating is not ported: the core never limits Cache fill. `isMetered` must say so
/// (`supported: false`, `metered: false` is "not limiting", never a user's saved choice) and
/// `setMetered` must fail loudly instead of pretending to switch it on.
#[test]
fn metered_reports_unsupported_and_set_metered_fails_loudly() {
    let dir = tempfile::tempdir().unwrap();
    let mut session = CoreSession::start("metered", dir.path().to_path_buf(), true).unwrap();

    let read = session.invoke("isMetered", &json!({})).unwrap();
    assert_eq!(read, json!({ "metered": false, "supported": false }));

    let set = session.invoke("setMetered", &json!({ "metered": true }));
    assert!(matches!(set, Err(CoreError::NotImplemented(_))), "{set:?}");
    // Still not limiting after the refused toggle.
    assert_eq!(session.invoke("isMetered", &json!({})).unwrap()["metered"], json!(false));
}
