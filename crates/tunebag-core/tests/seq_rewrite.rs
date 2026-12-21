//! One-shot seq rewrite closes local Event-log holes after playhead-row deletes.

mod common;

use common::*;
use serde_json::json;
use tunebag_core::{rewrite_event_log_seqs, EventType};

#[test]
fn rewrite_closes_gaps_after_playhead_row_deletes() {
    let Bag {
        dir,
        mut session,
        mixes,
        ..
    } = bag(1, 1, 0);
    let mix = mixes[0];
    for pos in [1.0, 2.0, 3.0, 4.0] {
        session
            .append_local(
                EventType::Playhead,
                json!({"mix_id": mix.to_string(), "position_seconds": pos}),
            )
            .unwrap();
    }
    let me = session.device_id.clone();
    let before_local_count = session.author_cursors().unwrap()[&me];
    drop(session); // release sqlite lock; keep TempDir alive

    // Punch holes the way the old compact path did (delete older playheads, keep seq numbers).
    {
        let conn = rusqlite::Connection::open(dir.path().join("tunebag.sqlite")).unwrap();
        let deleted = conn
            .execute(
                "DELETE FROM events \
                 WHERE json_extract(payload_json, '$.type') = 'playhead' \
                   AND rowid NOT IN ( \
                     SELECT MAX(rowid) FROM events \
                     WHERE json_extract(payload_json, '$.type') = 'playhead' \
                   )",
                [],
            )
            .unwrap();
        assert!(deleted >= 3, "expected superseded playheads removed, got {deleted}");
        let seqs: Vec<i64> = {
            let mut stmt = conn
                .prepare("SELECT seq FROM events WHERE device_id = ?1 ORDER BY seq")
                .unwrap();
            stmt.query_map([&me], |r| r.get(0))
                .unwrap()
                .collect::<Result<Vec<_>, _>>()
                .unwrap()
        };
        assert!(
            seqs.windows(2).any(|w| w[1] != w[0] + 1),
            "precondition: log must have gaps before rewrite: {seqs:?}"
        );
    }

    let report = rewrite_event_log_seqs(dir.path()).expect("rewrite");
    assert!(report.backup_path.is_file());
    // Superseded playheads were already deleted in SQL; rewrite still renumbers the hole.
    assert_eq!(report.foreign_rehomed, 0);
    assert!(report.local_rewritten > 0);

    {
        let conn = rusqlite::Connection::open(dir.path().join("tunebag.sqlite")).unwrap();
        let seqs: Vec<i64> = {
            let mut stmt = conn
                .prepare("SELECT seq FROM events WHERE device_id = ?1 ORDER BY seq")
                .unwrap();
            stmt.query_map([&me], |r| r.get(0))
                .unwrap()
                .collect::<Result<Vec<_>, _>>()
                .unwrap()
        };
        assert!(!seqs.is_empty());
        assert_eq!(seqs[0], 1);
        assert!(
            seqs.windows(2).all(|w| w[1] == w[0] + 1),
            "expected contiguous seqs after rewrite: {seqs:?}"
        );
        let playheads: i64 = conn
            .query_row(
                "SELECT COUNT(*) FROM events WHERE json_extract(payload_json, '$.type') = 'playhead'",
                [],
                |r| r.get(0),
            )
            .unwrap();
        assert_eq!(playheads, 1, "rewrite keeps newest playhead only");
    }

    let session = start(dir.path());
    let wm = session.author_cursors().unwrap()[&me];
    let n: i64 = {
        let conn = rusqlite::Connection::open(dir.path().join("tunebag.sqlite")).unwrap();
        conn.query_row(
            "SELECT COUNT(*) FROM events WHERE device_id = ?1",
            [&me],
            |r| r.get(0),
        )
        .unwrap()
    };
    assert_eq!(wm, n);
    assert!(wm < before_local_count, "trimmed playheads shrink the watermark");
}
