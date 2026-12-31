//! The README invoke matrix is the agent-facing contract: every row is exercised here.

use serde_json::json;
use tunebag_core::{verb_table, CoreError, CoreSession};

const README: &str = include_str!("../README.md");

/// Implemented verbs that cannot succeed on `{}` (they need an argument or a live session):
/// they must refuse (a pairing refusal or a refused argument), never `NotImplemented` / unknown.
const NEEDS_ARGS_OR_SESSION: &[&str] = &[
    "unpair",
    "renameDevice",
    "rememberPeerLocator",
    "pairSessionJoin",
    "pairSessionConfirm",
    "playablePath",
    "coverPath",
    "artistCoverPath",
    // Play signals that need a Playlog / current Release / Intent in play.
    "playlog",
    "focusIntent",
    "beginTransport",
    "playIntent",
    "previousRestore",
    "reportPlayhead",
    "tickPlayhead",
    "seek",
    "skip",
    "markPlayed",
    "rejectAndContinue",
    // Annotate verbs need a mix / intent id.
    "mixRate",
    "mixReject",
    "mixUnreject",
    "mixTag",
    "mixUntag",
    "intentSequenceDrop",
    "intentSequenceQueue",
    "intentSequence",
    "intentCreate",
    "artistAdhocIntent",
    "intentUpdate",
    "intentDelete",
    "intentSetHours",
    "intentRefreshSequence",
    "mixMatchingIntents",
    "setMetered",
    "setMusicDir",
    "artistsAdd",
    "artistsSearch",
    "artistsListUploads",
    "artistDelete",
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

/// Verb table rows are part of the same contract: each is a matrix row or named in the
/// Rust-only paragraph, and answers in either mode.
#[test]
fn every_verb_table_row_is_documented_and_answers() {
    let dir = tempfile::tempdir().unwrap();
    let mut session = CoreSession::start("verb-table", dir.path().to_path_buf(), true).unwrap();
    let matrix = README.split("## Invoke matrix").nth(1).expect("README has an Invoke matrix section");
    for (method, mode) in verb_table() {
        assert!(matrix.contains(&format!("`{method}`")), "{method} ({mode:?}): not in the invoke matrix");
        let outcome = session.invoke(method, &json!({}));
        assert!(
            !matches!(outcome, Err(CoreError::UnknownMethod(_) | CoreError::NotImplemented(_))),
            "{method} ({mode:?}): {outcome:?}"
        );
    }
}

/// Metered gating is live: `setMetered` toggles origin limits; `isMetered` reports `supported: true`.
#[test]
fn metered_toggle_is_supported() {
    let dir = tempfile::tempdir().unwrap();
    let mut session = CoreSession::start("metered", dir.path().to_path_buf(), true).unwrap();

    let read = session.invoke("isMetered", &json!({})).unwrap();
    assert_eq!(read, json!({ "metered": false, "supported": true }));

    let set = session.invoke("setMetered", &json!({ "metered": true })).unwrap();
    assert_eq!(set, json!({ "ok": true, "metered": true }));
    assert_eq!(
        session.invoke("isMetered", &json!({})).unwrap(),
        json!({ "metered": true, "supported": true })
    );
}

/// `setMetered(false)` re-kicks fill (Python `set_metered` parity) so deferred gaps resume.
#[test]
fn unmetered_toggle_rekicks_fill() {
    let dir = tempfile::tempdir().unwrap();
    let mut session = CoreSession::start("metered-kick", dir.path().to_path_buf(), true).unwrap();
    session
        .invoke("setMetered", &json!({ "metered": true }))
        .unwrap();
    // Drain any boot/metered fill pass.
    let deadline = std::time::Instant::now() + std::time::Duration::from_secs(2);
    while session.invoke("cacheSnapshot", &json!({})).unwrap()["fill_in_progress"] == json!(true)
        && std::time::Instant::now() < deadline
    {
        std::thread::sleep(std::time::Duration::from_millis(10));
    }
    session
        .invoke("setMetered", &json!({ "metered": false }))
        .unwrap();
    let mut saw_fill = false;
    let kick_deadline = std::time::Instant::now() + std::time::Duration::from_secs(2);
    while std::time::Instant::now() < kick_deadline {
        let snap = session.invoke("cacheSnapshot", &json!({})).unwrap();
        if snap["fill_in_progress"] == json!(true) {
            saw_fill = true;
            break;
        }
        std::thread::sleep(std::time::Duration::from_millis(5));
    }
    assert!(
        saw_fill,
        "setMetered(false) should start or coalesce a fill pass"
    );
}
