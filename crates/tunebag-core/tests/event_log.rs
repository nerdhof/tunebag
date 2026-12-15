//! Event append / foreign ingest / replay at the Device core API seam
//! (`CoreSession::start` + `append_local` / `ingest_events` + `invoke`).
//!
//! Foreign Events come from `tests/fixtures/python_signed_events.json`: signed by the real
//! Python `_event_bytes` signer (non-ASCII text, float positions, zero-microsecond and
//! timezone-aware author times), so signature checks prove byte-exact Peer interop.
//! Expected values are literals read off the fixture design, not recomputed in Rust.

use std::path::Path;

use serde_json::{json, Value};
use tunebag_core::{CoreError, CoreSession, Event, EventType};

const FIXTURE: &str = include_str!("fixtures/python_signed_events.json");

struct Fixture {
    authors: Vec<Value>,
    events: Vec<Event>,
    raw: Value,
}

fn fixture() -> Fixture {
    let raw: Value = serde_json::from_str(FIXTURE).unwrap();
    Fixture {
        authors: raw["authors"].as_array().unwrap().clone(),
        events: raw["events"]
            .as_array()
            .unwrap()
            .iter()
            .map(|e| serde_json::from_value(e.clone()).expect("wire event"))
            .collect(),
        raw,
    }
}

fn pair_authors(session: &mut CoreSession, fx: &Fixture) {
    for author in &fx.authors {
        session
            .append_local(
                EventType::DevicePaired,
                json!({
                    "id": author["id"],
                    "name": author["name"],
                    "public_key_pem": author["public_key_pem"],
                    "priority": 100,
                }),
            )
            .expect("local device_paired");
    }
}

const EXPLORE_INTENT_ID: &str = "00000000-0000-4000-8000-000000000001";

/// Fresh session with first-boot Explore removed so Event-log tests own the Catalog.
fn start(dir: &Path) -> CoreSession {
    let mut session = CoreSession::start("event-log", dir.to_path_buf(), true).expect("start");
    let _ = session.invoke(
        "intentDelete",
        &json!({ "intentId": EXPLORE_INTENT_ID }),
    );
    session
}

fn local_watermark(session: &CoreSession) -> i64 {
    let id = session.start_metadata()["deviceId"].as_str().unwrap().to_string();
    session
        .author_cursors()
        .unwrap()
        .get(&id)
        .copied()
        .unwrap_or(0)
}

fn intent_names(session: &mut CoreSession) -> Vec<String> {
    let mut names: Vec<String> = session
        .invoke("intents", &json!({}))
        .unwrap()
        .as_array()
        .unwrap()
        .iter()
        .map(|i| i["name"].as_str().unwrap().to_string())
        .collect();
    names.sort();
    names
}

#[test]
fn python_signed_events_ingest_and_intents_invoke_reflects_projection() {
    let fx = fixture();
    let dir = tempfile::tempdir().unwrap();
    let mut session = start(dir.path());
    assert_eq!(intent_names(&mut session), Vec::<String>::new());

    pair_authors(&mut session, &fx);
    let report = session.ingest_events(fx.events.clone()).expect("ingest");

    assert_eq!(report.applied, fx.events.len());
    // Intent 1 survives; Intent 2's only Artist was deleted, so it is removed.
    assert_eq!(intent_names(&mut session), vec!["Late ☾ night".to_string()]);
    assert_eq!(
        session.invoke("intents", &json!({})).unwrap()[0]["id"],
        fx.raw["ids"]["intent_1"]
    );
    // A Cache group is an Intent with an Assignment on *this* Device (Python `cache_groups`);
    // the fixture assigns nothing to the local Device, so no group. The headline still
    // leaves the empty-bag state because the Catalog has an Intent.
    let cache = session.invoke("cacheSnapshot", &json!({})).unwrap();
    assert_eq!(cache["groups"].as_array().unwrap().len(), 0);
    assert_ne!(
        session.invoke("cacheSupplyHeadline", &json!({})).unwrap()["kind"],
        json!("empty")
    );
}

#[test]
fn paired_authors_appear_in_peers_snapshot() {
    let fx = fixture();
    let dir = tempfile::tempdir().unwrap();
    let mut session = start(dir.path());
    pair_authors(&mut session, &fx);

    let peers = session.invoke("peersSnapshot", &json!({})).unwrap();
    let mut names: Vec<&str> = peers["peers"]
        .as_array()
        .unwrap()
        .iter()
        .map(|p| p["name"].as_str().unwrap())
        .collect();
    names.sort();
    assert_eq!(names, vec!["Author A (python)", "Author B (python)"]);
    let peer = &peers["peers"][0];
    assert_eq!(peer["priority"], json!(100));
    assert_eq!(peer["fingerprint"].as_str().unwrap().len(), 8);
    assert_eq!(peer["status"], json!("no_locator"));
    assert_eq!(peers["candidates"], json!([]));
    for row in peers["peers"].as_array().unwrap() {
        assert_eq!(row["status"], json!("no_locator"));
    }
}

#[test]
fn restart_keeps_projection_from_snapshot_plus_tail() {
    let fx = fixture();
    let dir = tempfile::tempdir().unwrap();
    {
        let mut session = start(dir.path());
        pair_authors(&mut session, &fx);
        session.ingest_events(fx.events.clone()).unwrap();
    }
    let mut again = start(dir.path());
    assert_eq!(intent_names(&mut again), vec!["Late ☾ night".to_string()]);
    assert_eq!(
        again.invoke("peersSnapshot", &json!({})).unwrap()["peers"]
            .as_array()
            .unwrap()
            .len(),
        2
    );
}

#[test]
fn bag_with_events_but_no_snapshot_replays_and_verifies_on_start() {
    let fx = fixture();
    let dir = tempfile::tempdir().unwrap();
    {
        let mut session = start(dir.path());
        pair_authors(&mut session, &fx);
        session.ingest_events(fx.events.clone()).unwrap();
    }
    let conn = rusqlite::Connection::open(dir.path().join("tunebag.sqlite")).unwrap();
    conn.execute("DELETE FROM catalog_snapshot", []).unwrap();
    conn.execute("DELETE FROM meta WHERE key IN ('projection_version', 'snapshot_tip_rowid')", [])
        .unwrap();
    drop(conn);

    let mut replayed = start(dir.path());
    assert_eq!(intent_names(&mut replayed), vec!["Late ☾ night".to_string()]);
    assert_eq!(
        replayed.invoke("peersSnapshot", &json!({})).unwrap()["peers"]
            .as_array()
            .unwrap()
            .len(),
        2
    );
}

#[test]
fn tampered_foreign_event_is_rejected_and_not_applied() {
    let fx = fixture();
    let dir = tempfile::tempdir().unwrap();
    let mut session = start(dir.path());
    pair_authors(&mut session, &fx);

    // Must be the author's next seq (1) so ingest reaches verify; higher seq is ignored.
    let mut tampered = fx
        .events
        .iter()
        .find(|e| e.seq() == 1 && e.event_type() == EventType::ArtistAdded)
        .unwrap()
        .clone();
    tampered.payload_mut()["name"] = json!("Hijacked");
    match session.ingest_events(vec![tampered]) {
        Err(CoreError::InvalidSignature(_)) => {}
        other => panic!("expected InvalidSignature, got {other:?}"),
    }
    assert_eq!(intent_names(&mut session), Vec::<String>::new());
}

#[test]
fn foreign_events_from_unpaired_author_buffer_until_device_paired() {
    let fx = fixture();
    let dir = tempfile::tempdir().unwrap();
    let mut session = start(dir.path());

    let report = session.ingest_events(fx.events.clone()).unwrap();
    assert_eq!(report.applied, 0);
    assert_eq!(report.buffered, fx.events.len());
    assert_eq!(intent_names(&mut session), Vec::<String>::new());

    // Pairing the authors flushes their buffered Events in signed author-time order.
    pair_authors(&mut session, &fx);
    assert_eq!(intent_names(&mut session), vec!["Late ☾ night".to_string()]);
}

#[test]
fn duplicate_and_self_authored_events_are_ignored() {
    let fx = fixture();
    let dir = tempfile::tempdir().unwrap();
    let mut session = start(dir.path());
    pair_authors(&mut session, &fx);
    session.ingest_events(fx.events.clone()).unwrap();

    let again = session.ingest_events(fx.events.clone()).unwrap();
    assert_eq!(again.applied, 0);
    assert_eq!(again.duplicates, fx.events.len());

    // Our own Events echoed back by a Peer are not re-applied.
    let own = session.events_after_cursors(&Default::default()).unwrap();
    let own_only: Vec<Event> = own
        .into_iter()
        .filter(|e| e.event_type() == EventType::DevicePaired)
        .collect();
    assert_eq!(own_only.len(), 2);
    let echoed = session.ingest_events(own_only).unwrap();
    assert_eq!(echoed.applied, 0);
}

#[test]
fn local_append_is_signed_sequenced_and_survives_restart() {
    let fx = fixture();
    let dir = tempfile::tempdir().unwrap();
    let device_id;
    let after_seed_delete;
    {
        let mut session = start(dir.path());
        device_id = session.start_metadata()["deviceId"].as_str().unwrap().to_string();
        after_seed_delete = local_watermark(&session);
        pair_authors(&mut session, &fx);
        let intent = session
            .append_local(
                EventType::IntentUpserted,
                json!({
                    "id": "11111111-1111-4111-8111-111111111111",
                    "name": "Local ✓ intent",
                    "tags": [],
                    "artist_ids": [],
                    "distribution": {"five": 0.3, "four": 0.2, "three": 0.1,
                                     "two": 0.05, "one": 0.05, "unrated": 0.3},
                    "device_hours": [],
                    "seed": 1,
                }),
            )
            .unwrap();
        assert_eq!(intent.device_id().to_string(), device_id);
        assert_eq!(
            intent.seq(),
            after_seed_delete + 3,
            "seed/delete watermark + two device_paired then this Intent"
        );
        assert!(intent.signature().is_some());
        assert_eq!(intent_names(&mut session), vec!["Local ✓ intent".to_string()]);

        // Per-author cursors are what Peers pull against.
        let cursors = session.author_cursors().unwrap();
        assert_eq!(cursors.get(&device_id), Some(&(after_seed_delete + 3)));
    }
    let mut again = start(dir.path());
    assert_eq!(intent_names(&mut again), vec!["Local ✓ intent".to_string()]);
    let next = again
        .append_local(EventType::Played, json!({"mix_id": "22222222-2222-4222-8222-222222222222"}))
        .unwrap();
    assert_eq!(
        next.seq(),
        after_seed_delete + 4,
        "local seq resumes after restart"
    );
}

#[test]
fn invalid_local_payload_is_rejected_and_not_persisted() {
    let dir = tempfile::tempdir().unwrap();
    let mut session = start(dir.path());
    let before = local_watermark(&session);
    let err = session.append_local(EventType::MixRated, json!({"mix_id": "nope", "stars": 9}));
    assert!(matches!(err, Err(CoreError::BadEvent(_))), "{err:?}");
    assert_eq!(
        local_watermark(&session),
        before,
        "failed append must not burn a seq"
    );
    let ok = session
        .append_local(EventType::Played, json!({"mix_id": "22222222-2222-4222-8222-222222222222"}))
        .unwrap();
    assert_eq!(ok.seq(), before + 1);
}

fn snapshot_state(dir: &Path) -> (Value, i64, i64) {
    let conn = rusqlite::Connection::open(dir.join("tunebag.sqlite")).unwrap();
    let blob: Vec<u8> = conn
        .query_row("SELECT blob FROM catalog_snapshot WHERE id = 1", [], |r| r.get(0))
        .unwrap();
    let tip: String = conn
        .query_row("SELECT value FROM meta WHERE key = 'snapshot_tip_rowid'", [], |r| r.get(0))
        .unwrap();
    let max: i64 = conn.query_row("SELECT MAX(rowid) FROM events", [], |r| r.get(0)).unwrap();
    (serde_json::from_slice(&blob).unwrap(), tip.parse().unwrap(), max)
}

#[test]
fn serde_json_parse_shifts_python_playhead_float_ulp() {
    // Dogfood: Python signed `position_seconds: 2975.1059999999998`. serde_json parses that
    // literal as the adjacent f64 (`2975.106`). Peer pull must emit durable payload_json as
    // stored (see `event_wires_after_cursors`) — parse→`to_wire_json` cannot recover the digits.
    let raw = concat!(
        r#"{"id":"4f7dae7f-c083-431b-be5d-55d787f7de88","type":"playhead","device_id":"0d8a5a87-cacb-4e94-9d01-b265269f4ae2","created_at":"2026-01-01T00:00:00","seq":15273,"payload":{"mix_id":"aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa","position_seconds":2975.1059999999998},"signature":"AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=="}"#,
    );
    let event = Event::from_wire_json(raw).expect("parse");
    let out = event.to_wire_json().expect("wire");
    assert!(
        out.contains("2975.106"),
        "documents serde_json ULP shift; got {out}"
    );
    assert!(!out.contains("2975.1059999999998"));
}

#[test]
fn ingest_skips_ahead_of_watermark_until_gap_fills() {
    let fx = fixture();
    let dir = tempfile::tempdir().unwrap();
    let mut session = start(dir.path());
    pair_authors(&mut session, &fx);

    let author = fx.authors[1]["id"].as_str().unwrap();
    let mut by_seq: Vec<Event> = fx
        .events
        .iter()
        .filter(|e| e.device_id().to_string() == author)
        .cloned()
        .collect();
    by_seq.sort_by_key(|e| e.seq());
    assert!(by_seq.len() >= 3);
    let n = by_seq.len();

    // Offer seq 2+3 while wm=0 → ignored (no lookahead).
    let ahead = session
        .ingest_events(vec![by_seq[1].clone(), by_seq[2].clone()])
        .unwrap();
    assert_eq!(ahead.applied, 0);
    assert_eq!(ahead.ignored, 2);

    // Fill from seq 1 — contiguous apply of this author's log.
    let filled = session.ingest_events(by_seq).unwrap();
    assert_eq!(filled.applied, n, "expected contiguous apply, got {filled:?}");
    assert_eq!(filled.duplicates, 0);
}

#[test]
fn snapshot_missing_author_seq_hydrates_from_sql_and_rewrites() {
    let fx = fixture();
    let dir = tempfile::tempdir().unwrap();
    {
        let mut session = start(dir.path());
        pair_authors(&mut session, &fx);
        session.ingest_events(fx.events.clone()).unwrap();
    }
    let conn = rusqlite::Connection::open(dir.path().join("tunebag.sqlite")).unwrap();
    let blob: Vec<u8> = conn
        .query_row("SELECT blob FROM catalog_snapshot WHERE id = 1", [], |r| r.get(0))
        .unwrap();
    let mut snap: Value = serde_json::from_slice(&blob).unwrap();
    assert!(snap.get("author_seq").is_some(), "fresh Rust snapshot embeds author_seq");
    snap.as_object_mut().unwrap().remove("author_seq");
    conn.execute(
        "UPDATE catalog_snapshot SET blob = ?1 WHERE id = 1",
        [serde_json::to_vec(&snap).unwrap()],
    )
    .unwrap();
    drop(conn);

    let mut again = start(dir.path());
    assert_eq!(intent_names(&mut again), vec!["Late ☾ night".to_string()]);
    let next = again
        .append_local(EventType::Played, json!({"mix_id": "22222222-2222-4222-8222-222222222222"}))
        .unwrap();
    assert!(next.seq() > 1, "local seq survived SQL hydrate");

    let (rewritten, _, _) = snapshot_state(dir.path());
    assert!(
        rewritten.get("author_seq").is_some_and(|v| v.as_object().is_some_and(|m| !m.is_empty())),
        "boot rewrites author_seq into the snapshot"
    );
}

#[test]
fn events_after_the_snapshot_tip_are_replayed_on_start() {
    let dir = tempfile::tempdir().unwrap();
    let mix = "22222222-2222-4222-8222-222222222222";
    let session = {
        let mut session = start(dir.path());
        // Playhead appends do not rewrite the snapshot (they are frequent).
        session
            .append_local(EventType::Playhead, json!({"mix_id": mix, "position_seconds": 41.5}))
            .unwrap();
        session
    };
    // Simulate a crash before the deferred flush: no Drop, snapshot stays behind the log.
    std::mem::forget(session);
    let (stale, tip, max) = snapshot_state(dir.path());
    assert!(tip < max, "snapshot tip {tip} should lag the log at {max}");
    assert_eq!(stale["playheads"], json!({}));

    drop(start(dir.path()));
    let (fresh, tip, max) = snapshot_state(dir.path());
    assert_eq!(tip, max);
    assert_eq!(fresh["playheads"][mix]["position_seconds"], json!(41.5));
}

#[test]
fn python_playhead_float_ulp_breaks_rust_verify() {
    let raw = concat!(
        r#"{"id":"4f7dae7f-c083-431b-be5d-55d787f7de88","type":"playhead","device_id":"0d8a5a87-cacb-4e94-9d01-b265269f4ae2","created_at":"2026-01-01T00:00:00","seq":15273,"payload":{"mix_id":"aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa","position_seconds":2975.1059999999998},"signature":"AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=="}"#,
    );
    let event = Event::from_wire_json(raw).expect("parse");
    let bytes = event.signed_bytes();
    let signed = String::from_utf8_lossy(&bytes);
    assert!(signed.contains("2975.106"), "documents ULP shift in signed_bytes: {signed}");
}

/// Dogfood: Python laptop bags at an older `projection_version` force full replay. A local
/// playhead whose durable JSON still has Python's long float spelling must not abort start
/// after `serde_json` ULP-shifts the digits (Flutter `START_FAILED` on macOS).
#[test]
fn stale_projection_version_full_replay_skips_unverifiable_python_ulp_playhead() {
    use base64::Engine;
    use ed25519_dalek::pkcs8::DecodePrivateKey;
    use ed25519_dalek::{Signer, SigningKey};

    let dir = tempfile::tempdir().unwrap();
    let device_id = {
        drop(start(dir.path()));
        let conn = rusqlite::Connection::open(dir.path().join("tunebag.sqlite")).unwrap();
        conn.query_row("SELECT value FROM meta WHERE key = 'device_id'", [], |r| {
            r.get::<_, String>(0)
        })
        .unwrap()
    };

    let conn = rusqlite::Connection::open(dir.path().join("tunebag.sqlite")).unwrap();
    let pem: String = conn
        .query_row("SELECT value FROM meta WHERE key = 'private_key_pem'", [], |r| r.get(0))
        .unwrap();
    let key = SigningKey::from_pkcs8_pem(&pem).unwrap();
    let event_id = "4f7dae7f-c083-431b-be5d-55d787f7de88";
    let mix = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa";
    let created = "2026-01-01T00:00:00";
    let seq = 15273i64;
    // Byte-identical to Python `json.dumps(..., sort_keys=True, separators=(",",":"))`
    // with `position_seconds=2975.1059999999998`.
    let signed = format!(
        concat!(
            r#"{{"created_at":"{created}","device_id":"{device_id}","id":"{event_id}","#,
            r#""payload":{{"mix_id":"{mix}","position_seconds":2975.1059999999998}},"#,
            r#""seq":{seq},"type":"playhead"}}"#
        ),
        created = created,
        device_id = device_id,
        event_id = event_id,
        mix = mix,
        seq = seq,
    );
    let sig = base64::engine::general_purpose::STANDARD.encode(key.sign(signed.as_bytes()).to_bytes());
    let wire = format!(
        concat!(
            r#"{{"id":"{event_id}","type":"playhead","device_id":"{device_id}","#,
            r#""created_at":"{created}","seq":{seq},"#,
            r#""payload":{{"mix_id":"{mix}","position_seconds":2975.1059999999998}},"#,
            r#""signature":"{sig}"}}"#
        ),
        event_id = event_id,
        device_id = device_id,
        created = created,
        seq = seq,
        mix = mix,
        sig = sig,
    );
    conn.execute(
        "INSERT INTO events(id, device_id, seq, payload_json) VALUES(?1, ?2, ?3, ?4)",
        rusqlite::params![event_id, device_id, seq, wire],
    )
    .unwrap();
    // Force full replay the way a Python bag at v1 does under Rust PROJECTION_VERSION>=2.
    conn.execute(
        "UPDATE meta SET value = '1' WHERE key = 'projection_version'",
        [],
    )
    .unwrap();
    drop(conn);

    match CoreSession::start("event-log", dir.path().to_path_buf(), true) {
        Ok(mut session) => {
            // Unverifiable playhead skipped; bag still boots (ingest parity).
            let _ = session.invoke("playlog", &json!({})).unwrap_or(json!(null));
        }
        Err(CoreError::InvalidSignature(msg)) => panic!(
            "start must skip unverifiable playheads on full replay; got InvalidSignature: {msg}"
        ),
        Err(other) => panic!("unexpected start error: {other:?}"),
    }
}
