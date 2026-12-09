//! The README invoke matrix is the agent-facing contract: every row is exercised here.

use serde_json::json;
use tunebag_core::{CoreError, CoreSession};

const README: &str = include_str!("../README.md");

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
            "implemented" | "alias" => assert!(
                outcome.is_ok(),
                "{method}: documented {status}, got {outcome:?}"
            ),
            other => panic!("{method}: unknown status {other:?}"),
        }
    }
}
