//! Two Rust bags over the **real loopback Peer HTTPS wire** (replaces the Python `LivePythonPeer`
//! two-bag pytest proofs): ephemeral pairing session (PIN + SAS confirm), mTLS meet with pinned
//! Device certs, Event Sync pull, peer Cache fill, and the failure modes Sync reports
//! (impostor cert, unreachable Peer).
//!
//! Observed only at the Device core API seam (`CoreSession::invoke`, `events_after_cursors`)
//! plus Files where the Cache keeps them; nothing here shares memory between the two bags, so
//! every Event and File the guest sees crossed a TLS socket.
//!
//! Background nudges / auto-sync run in both bags, so assertions that depend on a pull use a
//! bounded wait rather than assuming an exact ordering.

mod common;

use std::collections::BTreeSet;
use std::sync::{Mutex, MutexGuard};
use std::time::{Duration, Instant};

use common::*;
use serde_json::{json, Value};
use tunebag_core::{CoreSession, EventType};
use uuid::Uuid;

static ENV_LOCK: Mutex<()> = Mutex::new(());

const EXPLORE: &str = "00000000-0000-4000-8000-000000000001";

/// Loopback-only Peer listener config; held for the whole test (env is process-global).
fn loopback() -> MutexGuard<'static, ()> {
    let guard = ENV_LOCK.lock().unwrap_or_else(|p| p.into_inner());
    std::env::set_var("TUNEBAG_PEER_BIND", "127.0.0.1");
    std::env::set_var("TUNEBAG_PEER_HOST", "127.0.0.1");
    std::env::remove_var("TUNEBAG_PEER_PORT");
    std::env::remove_var("TUNEBAG_TEST_PEER_PROBE_DELAY_MS");
    guard
}

fn fresh(name: &str) -> (tempfile::TempDir, CoreSession) {
    let dir = tempfile::tempdir().unwrap();
    let session = CoreSession::start(name, dir.path().to_path_buf(), false).unwrap();
    (dir, session)
}

fn wait_for<T>(what: &str, mut probe: impl FnMut() -> Option<T>) -> T {
    let deadline = Instant::now() + Duration::from_secs(20);
    loop {
        if let Some(v) = probe() {
            return v;
        }
        assert!(Instant::now() < deadline, "timed out waiting for {what}");
        std::thread::sleep(Duration::from_millis(50));
    }
}

fn intent_ids(session: &mut CoreSession) -> BTreeSet<String> {
    session.invoke("intents", &json!({})).unwrap().as_array().unwrap().iter()
        .map(|i| i["id"].as_str().unwrap().to_string())
        .collect()
}

fn intent_names(session: &mut CoreSession) -> BTreeSet<String> {
    session.invoke("intents", &json!({})).unwrap().as_array().unwrap().iter()
        .map(|i| i["name"].as_str().unwrap().to_string())
        .collect()
}

fn cached_mix_ids(session: &mut CoreSession) -> BTreeSet<String> {
    let snap = session.invoke("cacheSnapshot", &json!({})).unwrap();
    snap["groups"]
        .as_array()
        .unwrap()
        .iter()
        .flat_map(|g| g["mixes"].as_array().unwrap().iter())
        .filter(|m| m["status"] == json!("cached"))
        .map(|m| m["id"].as_str().unwrap().to_string())
        .collect()
}

fn peer_names(session: &mut CoreSession) -> Vec<String> {
    session.invoke("peersSnapshot", &json!({})).unwrap()["peers"]
        .as_array()
        .unwrap()
        .iter()
        .map(|p| p["name"].as_str().unwrap().to_string())
        .collect()
}

/// Event counts per authoring Device, as a Peer pulling from empty would see the log.
fn authors(session: &CoreSession) -> std::collections::BTreeMap<String, usize> {
    let mut out = std::collections::BTreeMap::new();
    for e in session.events_after_cursors(&Default::default()).unwrap() {
        *out.entry(e.device_id().to_string()).or_default() += 1;
    }
    out
}

fn offer_of(host: &mut CoreSession) -> Value {
    host.invoke("pairSessionStart", &json!({})).unwrap()["offer"].clone()
}

fn join(guest: &mut CoreSession, offer: &Value) -> Result<Value, String> {
    guest
        .invoke(
            "pairSessionJoin",
            &json!({
                "pin": offer["pin"],
                "peerUrl": offer["url"],
                "sessionId": offer["session_id"],
            }),
        )
        .map_err(|e| e.to_string())
}

/// Guest joins the host's ephemeral session; host human confirms first (waits), then guest.
fn pair(host: &mut CoreSession, guest: &mut CoreSession) {
    let offer = offer_of(host);
    let status = join(guest, &offer).expect("join");
    assert_eq!(status["state"], json!("pending_confirm"));
    let host_confirm = host.invoke("pairSessionConfirm", &json!({})).unwrap();
    assert_eq!(host_confirm["complete"], json!(false), "host waits for the guest human");
    let guest_confirm = guest.invoke("pairSessionConfirm", &json!({})).unwrap();
    assert_eq!(guest_confirm["complete"], json!(true), "{guest_confirm}");
}

fn locator_of(session: &mut CoreSession) -> String {
    session.invoke("discoveryAdvertisement", &json!({})).unwrap()["locator"]
        .as_str()
        .unwrap()
        .to_string()
}

fn sync(session: &mut CoreSession) -> Value {
    session.invoke("syncCatalog", &json!({})).unwrap()
}

/// Host: the fixture bag (Warmup + 4 Mixes, all Files local). Guest: fresh bag, paired.
fn paired_host_and_guest() -> (Bag, CoreSession, tempfile::TempDir) {
    let mut host = bag(4, 4, 4);
    let (guest_dir, mut guest) = fresh("guest");
    pair(&mut host.session, &mut guest);
    (host, guest, guest_dir)
}

/// Give the guest hours + an Assignment of every Mix on the host's Warmup Intent.
fn assign_all_to(host: &mut Bag, guest_id: &str) {
    let host_id = host.session.device_id.clone();
    let intent = host.intent;
    host.session
        .append_local(
            EventType::IntentUpserted,
            json!({
                "id": intent.to_string(),
                "name": "Warmup",
                "seed": 7,
                "device_hours": [
                    { "device_id": host_id, "budget_seconds": 400 },
                    { "device_id": guest_id, "budget_seconds": 400 },
                ],
            }),
        )
        .unwrap();
    host.session
        .append_local(
            EventType::AssignmentSet,
            json!({
                "intent_id": intent.to_string(),
                "device_id": guest_id,
                "mix_ids": host.mixes.iter().map(Uuid::to_string).collect::<Vec<_>>(),
                "budget_seconds": 400,
            }),
        )
        .unwrap();
}

#[test]
fn pairing_over_https_trusts_both_bags_and_rejects_a_wrong_pin() {
    let _env = loopback();
    let mut host = bag(1, 1, 1);
    let (_guest_dir, mut guest) = fresh("guest");

    // Wrong PIN: the host refuses on the wire and the guest sees the host's reason.
    let offer = offer_of(&mut host.session);
    let mut wrong = offer.clone();
    wrong["pin"] = json!(if offer["pin"] == json!("000000") { "000001" } else { "000000" });
    let refused = join(&mut guest, &wrong).expect_err("wrong PIN must be refused");
    assert!(refused.contains("invalid PIN"), "{refused}");
    assert!(peer_names(&mut guest).is_empty());

    // Right PIN: SAS agrees on both sides; neither bag trusts the other until both confirm.
    let joined = join(&mut guest, &offer).expect("join");
    assert_eq!(joined["role"], json!("guest"));
    let host_status = host.session.invoke("pairSessionStatus", &json!({})).unwrap();
    assert_eq!(host_status["state"], json!("pending_confirm"));
    assert!(joined["sas"].is_string());
    assert_eq!(joined["sas"], host_status["sas"], "both humans compare the same SAS");
    assert!(peer_names(&mut host.session).is_empty(), "no trust before confirm");

    let host_confirm = host.session.invoke("pairSessionConfirm", &json!({})).unwrap();
    assert_eq!(host_confirm["complete"], json!(false));
    assert_eq!(host_confirm["waiting"], json!(true));
    let guest_confirm = guest.invoke("pairSessionConfirm", &json!({})).unwrap();
    assert_eq!(guest_confirm["complete"], json!(true));

    // Trust Events on both sides, each naming the other Device.
    assert_eq!(peer_names(&mut guest), vec!["listener".to_string()]);
    wait_for("host to hold the guest's device_paired", || {
        (peer_names(&mut host.session) == vec!["guest".to_string()]).then_some(())
    });
    let host_snap = host.session.invoke("peersSnapshot", &json!({})).unwrap();
    assert_eq!(host_snap["peers"][0]["id"], json!(guest.device_id));
    let guest_snap = guest.invoke("peersSnapshot", &json!({})).unwrap();
    assert_eq!(guest_snap["peers"][0]["id"], json!(host.session.device_id));
    // The guest advertised its Locator in the join payload, so the host can meet it back.
    assert!(
        host_snap["peers"][0]["locator"].as_str().unwrap().starts_with("https://127.0.0.1:"),
        "{host_snap}"
    );
}

#[test]
fn sync_pulls_the_hosts_catalog_incrementally_and_idempotently() {
    let _env = loopback();
    let (mut host, mut guest, _guest_dir) = paired_host_and_guest();

    let synced = sync(&mut guest);
    assert_eq!(synced["ok"], json!(true));
    assert_eq!(synced["peers"].as_array().unwrap().len(), 1);
    assert_eq!(synced["peers"][0]["ok"], json!(true), "{synced}");
    assert_eq!(synced["peers"][0]["name"], json!("listener"));

    // Local Explore plus the host-authored Warmup Intent.
    let ids = intent_ids(&mut guest);
    assert_eq!(ids, BTreeSet::from([EXPLORE.to_string(), host.intent.to_string()]));
    let host_id = host.session.device_id.clone();
    // The host may still author background Events (Assignment healing after it meets the guest),
    // so converge on the host's *current* log rather than a snapshot taken earlier.
    let converge = |host: &Bag, guest: &mut CoreSession| {
        wait_for("guest to hold every host-authored Event", || {
            let r = sync(guest);
            assert_eq!(r["peers"][0]["ok"], json!(true), "{r}");
            let (theirs, ours) = (authors(&host.session)[&host_id], authors(guest)[&host_id]);
            assert!(ours <= theirs, "guest cannot hold more host Events than exist");
            (ours == theirs).then_some(theirs)
        })
    };
    let host_events = converge(&host, &mut guest);

    // Idempotent: once converged, further passes apply nothing and duplicate nothing.
    let host_events = converge(&host, &mut guest).max(host_events);
    let before = authors(&guest);
    let again = sync(&mut guest);
    assert_eq!(again["peers"][0]["ok"], json!(true));
    if authors(&host.session)[&host_id] == host_events {
        assert_eq!(again["peers"][0]["applied"], json!(0), "{again}");
        assert_eq!(authors(&guest), before);
    }

    // Incremental: a newly authored Intent arrives on the next pass.
    let peak = uuid();
    host.session
        .append_local(
            EventType::IntentUpserted,
            json!({ "id": peak.to_string(), "name": "Peak", "seed": 3, "device_hours": [] }),
        )
        .unwrap();
    converge(&host, &mut guest);
    assert!(intent_ids(&mut guest).contains(&peak.to_string()));
    assert!(authors(&guest)[&host_id] > host_events);
}

#[test]
fn host_pulls_guest_authored_events_through_the_guests_listener() {
    let _env = loopback();
    let (mut host, mut guest, _guest_dir) = paired_host_and_guest();
    sync(&mut guest);

    // Guest curation (Rate + Tag) is authored on the guest and must reach the host's Catalog.
    let mix = host.mixes[1].to_string();
    guest.invoke("mixRate", &json!({ "mixId": mix, "stars": 5 })).unwrap();
    guest.invoke("mixTag", &json!({ "mixId": mix, "tag": "  Deep House " })).unwrap();

    let synced = sync(&mut host.session);
    assert_eq!(synced["peers"][0]["ok"], json!(true), "{synced}");
    assert_eq!(synced["peers"][0]["name"], json!("guest"));
    let guest_id = guest.device_id.clone();
    assert!(authors(&host.session).get(&guest_id).copied().unwrap_or(0) >= 3);

    let log = host.session.invoke("playlog", &json!({ "intentId": host.intent.to_string() })).unwrap();
    let row = log["items"].as_array().unwrap().iter().find(|r| r["id"] == json!(mix)).unwrap();
    assert_eq!(row["stars"], json!(5), "{row}");
    assert_eq!(row["tags"], json!(["deep house"]), "{row}");
}

#[test]
fn peer_fill_copies_every_assigned_file_from_the_host_over_mtls() {
    let _env = loopback();
    let (mut host, mut guest, guest_dir) = paired_host_and_guest();
    assign_all_to(&mut host, &guest.device_id.clone());

    let synced = sync(&mut guest);
    assert_eq!(synced["peers"][0]["ok"], json!(true), "{synced}");
    assert!(intent_names(&mut guest).contains("Warmup"));
    assert!(cached_mix_ids(&mut guest).len() <= host.mixes.len());

    guest.invoke("requestFill", &json!({})).unwrap();
    let expected: BTreeSet<String> = host.mixes.iter().map(Uuid::to_string).collect();
    wait_for("peer fill of every Mix", || {
        (cached_mix_ids(&mut guest) == expected).then_some(())
    });
    wait_for("fill to finish", || {
        let snap = guest.invoke("cacheSnapshot", &json!({})).unwrap();
        (snap["fill_in_progress"] == json!(false)).then_some(())
    });

    // The File on the guest is playable and byte-identical to the host's (its own Cache layout).
    for mix in &host.mixes {
        let playable = guest
            .invoke(
                "playablePath",
                &json!({ "intentId": host.intent.to_string(), "mixId": mix.to_string() }),
            )
            .unwrap();
        assert_eq!(playable["ready"], json!(true), "{playable}");
        let theirs = std::fs::read(host.dir.path().join("blobs").join(mix.to_string())).unwrap();
        let ours = std::fs::read(playable["path"].as_str().unwrap()).unwrap();
        assert_eq!(ours, theirs);
        assert!(
            std::fs::canonicalize(playable["path"].as_str().unwrap())
                .unwrap()
                .starts_with(std::fs::canonicalize(guest_dir.path()).unwrap()),
            "guest File lives in the guest bag: {playable}"
        );
    }
    assert_eq!(
        guest.invoke("cacheSupplyHeadline", &json!({})).unwrap()["kind"],
        json!("ready")
    );
}

#[test]
fn peer_fill_pass_ends_by_pulling_cover_bytes_from_the_host() {
    let _env = loopback();
    let (mut host, mut guest, guest_dir) = paired_host_and_guest();
    assign_all_to(&mut host, &guest.device_id.clone());
    let host_covers = host.dir.path().join("covers");
    std::fs::create_dir_all(&host_covers).unwrap();
    for mix in &host.mixes {
        std::fs::write(host_covers.join(mix.to_string()), format!("cover-{mix}")).unwrap();
    }

    sync(&mut guest);
    guest.invoke("requestFill", &json!({})).unwrap();

    // Read the guest's cover files directly: `coverPath` would kick its own ensure.
    for mix in &host.mixes {
        let ours = guest_dir.path().join("covers").join(mix.to_string());
        let bytes = wait_for("pass-end cover hydrate", || std::fs::read(&ours).ok());
        assert_eq!(bytes, format!("cover-{mix}").into_bytes());
    }
}

#[test]
fn focus_authored_on_the_guest_reaches_the_host_without_moving_current() {
    let _env = loopback();
    let (mut host, mut guest, _guest_dir) = paired_host_and_guest();
    sync(&mut guest);

    guest
        .invoke("focusIntent", &json!({ "intentId": host.intent.to_string() }))
        .unwrap();
    let synced = sync(&mut host.session);
    assert_eq!(synced["peers"][0]["ok"], json!(true), "{synced}");

    let log = host.session.invoke("playlog", &json!({ "intentId": host.intent.to_string() })).unwrap();
    assert_eq!(log["focused_intent_id"], json!(host.intent.to_string()));
    assert_eq!(log["current_mix_id"], Value::Null);
    let state = host.session.invoke("playerState", &json!({})).unwrap();
    assert_eq!(state["listening_mode"], json!("stopped"));
}

#[test]
fn sync_refuses_a_peer_that_is_not_the_pinned_cert() {
    let _env = loopback();
    let (host, mut guest, _guest_dir) = paired_host_and_guest();
    let host_id = host.session.device_id.clone();

    // A stranger Device answers on the paired Peer's id: wrong TLS cert at the same Locator slot.
    let (_impostor_dir, mut impostor) = fresh("impostor");
    let locator = locator_of(&mut impostor);
    guest
        .invoke("rememberPeerLocator", &json!({ "deviceId": host_id, "url": locator }))
        .unwrap();

    let result = sync(&mut guest);
    assert_eq!(result["peers"][0]["ok"], json!(false), "{result}");
    let error = result["peers"][0]["error"].as_str().unwrap();
    assert!(error.contains("Event pull failed"), "{error}");
    assert_eq!(intent_ids(&mut guest), BTreeSet::from([EXPLORE.to_string()]));
}

#[test]
fn sync_with_no_reachable_peer_reports_it_and_keeps_the_bag() {
    let _env = loopback();
    let (host, mut guest, _guest_dir) = paired_host_and_guest();
    // Host goes away: its listener stops with its session, its Locator stays on the guest.
    let Bag { dir: _host_dir, session, .. } = host;
    drop(session);

    let result = sync(&mut guest);
    assert_eq!(result["ok"], json!(true));
    assert_eq!(result["peers"][0]["ok"], json!(false), "{result}");
    assert_eq!(peer_names(&mut guest), vec!["listener".to_string()]);
    let ids = intent_ids(&mut guest);
    assert!(ids.contains(EXPLORE));
}

#[test]
fn peers_snapshot_exposes_received_and_tip_seq_after_sync() {
    let _env = loopback();
    let (mut host, mut guest, _guest_dir) = paired_host_and_guest();
    let host_id = host.session.device_id.clone();
    let guest_id = guest.device_id.clone();

    let host_before = host.session.invoke("peersSnapshot", &json!({})).unwrap();
    assert_eq!(
        host_before["localDevice"]["seq"],
        json!(host.session.author_cursors().unwrap()[&host_id]),
        "{host_before}"
    );

    let synced = sync(&mut guest);
    assert_eq!(synced["peers"][0]["ok"], json!(true), "{synced}");

    let guest_snap = guest.invoke("peersSnapshot", &json!({})).unwrap();
    assert_eq!(
        guest_snap["localDevice"]["seq"],
        json!(guest.author_cursors().unwrap()[&guest_id]),
        "{guest_snap}"
    );
    let peer = &guest_snap["peers"][0];
    assert_eq!(peer["id"], json!(host_id));
    let received = peer["receivedSeq"].as_i64().expect("receivedSeq");
    let tip = peer["tipSeq"].as_i64().expect("tipSeq from pull header");
    assert!(received > 0, "{peer}");
    assert!(tip >= received, "tip lags behind received: {peer}");
    assert_eq!(
        received,
        guest.author_cursors().unwrap()[&host_id],
        "receivedSeq is our watermark for the host"
    );
}
