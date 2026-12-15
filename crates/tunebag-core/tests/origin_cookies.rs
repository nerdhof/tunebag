//! `origin_cookies_set` projection: pool cap, LWW per hash, Activity redaction.

use std::path::PathBuf;

use serde_json::json;
use tunebag_core::{CoreSession, EventType};

fn start(dir: PathBuf) -> CoreSession {
    CoreSession::start("cookies", dir, true).expect("start")
}

fn cookie_payload(hash: &str, netscape: &str) -> serde_json::Value {
    json!({
        "hash": hash,
        "netscape": netscape,
        "kind": "youtube",
        "browser": "firefox",
        "user_agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10.15; rv:133.0) Gecko/20100101 Firefox/133.0",
    })
}

fn pool_from_snapshot(session: &CoreSession) -> serde_json::Map<String, serde_json::Value> {
    let conn = rusqlite::Connection::open(session.data_dir.join("tunebag.sqlite")).unwrap();
    let blob: Vec<u8> = conn
        .query_row("SELECT blob FROM catalog_snapshot WHERE id = 1", [], |r| r.get(0))
        .unwrap();
    let value: serde_json::Value = serde_json::from_slice(&blob).unwrap();
    value
        .get("origin_cookie_pool")
        .and_then(|v| v.as_object())
        .cloned()
        .unwrap_or_default()
}

#[test]
fn two_distinct_hashes_yield_pool_size_two() {
    let dir = tempfile::tempdir().unwrap();
    let mut session = start(dir.path().to_path_buf());

    session
        .append_local(EventType::OriginCookiesSet, cookie_payload("hash-aaa-111", "cookie-a"))
        .unwrap();
    session
        .append_local(EventType::OriginCookiesSet, cookie_payload("hash-bbb-222", "cookie-b"))
        .unwrap();

    let pool = pool_from_snapshot(&session);
    assert_eq!(pool.len(), 2);
    assert_eq!(pool["hash-aaa-111"]["netscape"], "cookie-a");
    assert_eq!(pool["hash-bbb-222"]["netscape"], "cookie-b");
    assert_eq!(pool["hash-aaa-111"]["browser"], "firefox");
    assert!(pool["hash-aaa-111"]["user_agent"]
        .as_str()
        .unwrap()
        .contains("Firefox/"));
}

#[test]
fn six_hashes_caps_at_five_dropping_oldest_author_time() {
    let dir = tempfile::tempdir().unwrap();
    let mut session = start(dir.path().to_path_buf());

    for i in 0..6 {
        if i > 0 {
            session.advance_clock_seconds(1);
        }
        let hash = format!("hash-{i:02}");
        session
            .append_local(EventType::OriginCookiesSet, cookie_payload(&hash, &format!("body-{i}")))
            .unwrap();
    }

    let pool = pool_from_snapshot(&session);
    assert_eq!(pool.len(), 5);
    assert!(pool.get("hash-00").is_none(), "oldest author should be evicted");
    for i in 1..6 {
        assert!(
            pool.contains_key(&format!("hash-{i:02}")),
            "hash-{i:02} should remain"
        );
    }
}

#[test]
fn same_hash_newer_author_updates_netscape_pool_stays_one() {
    let dir = tempfile::tempdir().unwrap();
    let mut session = start(dir.path().to_path_buf());

    session
        .append_local(EventType::OriginCookiesSet, cookie_payload("same-hash-1", "old-body"))
        .unwrap();
    session.advance_clock_seconds(5);
    session
        .append_local(EventType::OriginCookiesSet, cookie_payload("same-hash-1", "new-body"))
        .unwrap();

    let pool = pool_from_snapshot(&session);
    assert_eq!(pool.len(), 1);
    assert_eq!(pool["same-hash-1"]["netscape"], "new-body");
}

#[test]
fn invalid_kind_rejected_before_persist() {
    let dir = tempfile::tempdir().unwrap();
    let mut session = start(dir.path().to_path_buf());

    let err = session.append_local(
        EventType::OriginCookiesSet,
        json!({ "hash": "h1", "netscape": "x", "kind": "vimeo" }),
    );
    assert!(err.is_err());

    let pool = pool_from_snapshot(&session);
    assert!(pool.is_empty());
}

#[test]
fn events_page_redacts_netscape_and_summary_omits_body() {
    let dir = tempfile::tempdir().unwrap();
    let mut session = start(dir.path().to_path_buf());
    let hash = "abcdef01deadbeefcafe";
    session
        .append_local(
            EventType::OriginCookiesSet,
            cookie_payload(hash, "secret-netscape-line"),
        )
        .unwrap();

    let page = session
        .invoke("eventsPage", &json!({ "limit": 20 }))
        .unwrap();
    let entry = page["entries"]
        .as_array()
        .unwrap()
        .iter()
        .find(|e| e["type"] == "origin_cookies_set")
        .expect("origin_cookies_set on page");
    let payload = entry["payload"].as_object().unwrap();
    assert_eq!(payload.get("netscape"), None);
    assert_eq!(payload["hash"], hash);
    assert_eq!(payload["kind"], "youtube");
    assert_eq!(payload["browser"], "firefox");
    assert!(payload["user_agent"].as_str().unwrap().contains("Firefox/"));
    let summary = entry["summary"].as_str().unwrap();
    assert!(summary.starts_with("Origin cookies — youtube (abcdef01"));
    assert!(!summary.contains("secret"));
}