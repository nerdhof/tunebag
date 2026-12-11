//! Peer listener binds at Device start and reuses the bag-persisted port across restarts.

use std::net::TcpStream;
use std::sync::Mutex;
use std::time::Duration;

use serde_json::json;
use tunebag_core::CoreSession;

static ENV_LOCK: Mutex<()> = Mutex::new(());

fn meta_peer_port(data_dir: &std::path::Path) -> Option<u16> {
    let conn = rusqlite::Connection::open(data_dir.join("tunebag.sqlite")).unwrap();
    conn.query_row(
        "SELECT value FROM meta WHERE key = 'peer_listen_port'",
        [],
        |r| r.get::<_, String>(0),
    )
    .ok()
    .and_then(|v| v.parse().ok())
}

fn offer_port(session: &mut CoreSession) -> u16 {
    let status = session
        .invoke("pairSessionStart", &json!({}))
        .expect("pairSessionStart");
    let url = status["offer"]["url"]
        .as_str()
        .unwrap_or_else(|| panic!("missing offer.url in {status}"));
    let after_scheme = url.split("://").nth(1).expect("scheme");
    let hostport = after_scheme.split('/').next().expect("hostport");
    hostport
        .rsplit(':')
        .next()
        .expect("port")
        .parse()
        .unwrap_or_else(|_| panic!("bad port in {url}"))
}

#[test]
fn start_binds_peer_listener_and_persists_port_across_restart() {
    let _guard = ENV_LOCK.lock().unwrap();
    std::env::set_var("TUNEBAG_PEER_BIND", "127.0.0.1");
    std::env::set_var("TUNEBAG_PEER_HOST", "127.0.0.1");
    std::env::remove_var("TUNEBAG_PEER_PORT");

    let dir = tempfile::tempdir().unwrap();
    let first = CoreSession::start("boot-listen", dir.path().to_path_buf(), false).unwrap();
    let port = meta_peer_port(dir.path()).expect("peer_listen_port meta after start");
    assert!(port > 0);
    TcpStream::connect_timeout(
        &format!("127.0.0.1:{port}").parse().unwrap(),
        Duration::from_secs(1),
    )
    .expect("listener accepting after start (no pairing session)");
    drop(first);

    let mut second = CoreSession::start("boot-listen", dir.path().to_path_buf(), false).unwrap();
    assert_eq!(meta_peer_port(dir.path()), Some(port));
    let again = offer_port(&mut second);
    assert_eq!(again, port, "restart must re-bind the persisted Peer port");
    let _ = second.invoke("pairSessionCancel", &json!({}));
}

#[test]
fn env_peer_port_overrides_bag() {
    let _guard = ENV_LOCK.lock().unwrap();
    std::env::set_var("TUNEBAG_PEER_BIND", "127.0.0.1");
    std::env::set_var("TUNEBAG_PEER_HOST", "127.0.0.1");

    let dir = tempfile::tempdir().unwrap();
    std::env::remove_var("TUNEBAG_PEER_PORT");
    let mut first = CoreSession::start("env-port", dir.path().to_path_buf(), false).unwrap();
    let bag_port = offer_port(&mut first);
    let _ = first.invoke("pairSessionCancel", &json!({}));
    drop(first);

    let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
    let forced = listener.local_addr().unwrap().port();
    drop(listener);

    std::env::set_var("TUNEBAG_PEER_PORT", forced.to_string());
    let mut second = CoreSession::start("env-port", dir.path().to_path_buf(), false).unwrap();
    let got = offer_port(&mut second);
    std::env::remove_var("TUNEBAG_PEER_PORT");
    assert_eq!(got, forced);
    assert_ne!(got, bag_port);
    assert_eq!(meta_peer_port(dir.path()), Some(forced));
}
