//! Host lane (shell-startup-latency 02): every core invoke shares one host thread, so
//! `refreshDiscovery` / `cacheSupplyHeadline` must return without waiting for Peer HTTP.
//! `&mut CoreSession` models that lane here: one invoke at a time.

use std::fs;
use std::net::{TcpListener, TcpStream};
use std::sync::Mutex;
use std::time::{Duration, Instant};

use serde_json::{json, Value};
use tunebag_core::{CoreSession, EventType};
use uuid::Uuid;

static ENV_LOCK: Mutex<()> = Mutex::new(());

/// Well under one Peer IO timeout (10 s), well over a local invoke.
const PROMPT: Duration = Duration::from_secs(1);

fn loopback() -> std::sync::MutexGuard<'static, ()> {
    let guard = ENV_LOCK.lock().unwrap_or_else(|p| p.into_inner());
    std::env::set_var("TUNEBAG_PEER_BIND", "127.0.0.1");
    std::env::set_var("TUNEBAG_PEER_HOST", "127.0.0.1");
    std::env::remove_var("TUNEBAG_PEER_PORT");
    guard
}

struct Device {
    session: CoreSession,
    dir: tempfile::TempDir,
}

fn start(name: &str) -> Device {
    let dir = tempfile::tempdir().unwrap();
    let session = CoreSession::start(name, dir.path().to_path_buf(), true).unwrap();
    session.set_inline_sequence_fillup(true);
    Device { session, dir }
}

fn invoke(session: &mut CoreSession, method: &str, args: Value) -> Value {
    session
        .invoke(method, &args)
        .unwrap_or_else(|e| panic!("{method}: {e}"))
}

fn prompt_invoke(session: &mut CoreSession, method: &str, args: Value) -> Value {
    let started = Instant::now();
    let out = invoke(session, method, args);
    assert!(
        started.elapsed() < PROMPT,
        "{method} held the host lane for {:?}",
        started.elapsed()
    );
    out
}

fn wait_for<T>(what: &str, mut probe: impl FnMut() -> Option<T>) -> T {
    let deadline = Instant::now() + Duration::from_secs(5);
    loop {
        if let Some(out) = probe() {
            return out;
        }
        assert!(Instant::now() < deadline, "timed out waiting for {what}");
        std::thread::sleep(Duration::from_millis(5));
    }
}

fn wait_for_discovery(session: &mut CoreSession) -> Value {
    wait_for("discovery to finish", || {
        let snap = invoke(session, "peersSnapshot", json!({}));
        (snap["discovering"] == json!(false)).then_some(snap)
    })
}

fn ad_of(session: &mut CoreSession) -> Value {
    invoke(session, "discoveryAdvertisement", json!({}))
}

/// `local` pins `peer`'s identity and remembers `locator` for it.
fn trust(local: &mut CoreSession, peer: &mut CoreSession, locator: &str) {
    let ad = ad_of(peer);
    invoke(local, "refreshDiscovery", json!({ "ads": [ad] }));
    let found = wait_for_discovery(local);
    let cand = found["candidates"][0].clone();
    let device_id = cand["device_id"].as_str().expect("candidate device_id");
    local
        .append_local(
            EventType::DevicePaired,
            json!({
                "id": device_id,
                "name": cand["name"],
                "public_key_pem": cand["public_key_pem"],
                "priority": cand["priority"],
                "tls_cert_pem": cand["tls_cert_pem"],
                "tls_cert_fingerprint": cand["tls_cert_fingerprint"],
            }),
        )
        .unwrap();
    invoke(
        local,
        "rememberPeerLocator",
        json!({ "deviceId": device_id, "url": locator }),
    );
}

/// TCP that connects but never answers TLS: a meet against it hangs until the IO timeout.
struct Stall {
    listener: TcpListener,
}

impl Stall {
    fn new() -> Self {
        Self { listener: TcpListener::bind("127.0.0.1:0").expect("bind stall") }
    }

    fn url(&self) -> String {
        format!("https://127.0.0.1:{}", self.listener.local_addr().unwrap().port())
    }

    /// Block until the core has connected, i.e. the meet is in flight. Keep the stream.
    fn accept(&self) -> TcpStream {
        self.listener.set_nonblocking(true).unwrap();
        wait_for("the meet to connect", || self.listener.accept().ok()).0
    }
}

/// Phone paired with a Peer whose Locator hangs.
fn phone_with_stalled_peer() -> (Device, Device, Stall) {
    let mut phone = start("phone");
    let mut laptop = start("laptop");
    let stall = Stall::new();
    trust(&mut phone.session, &mut laptop.session, &stall.url());
    (phone, laptop, stall)
}

/// Phone and laptop paired both ways, both listening.
fn paired_live() -> (Device, Device) {
    let mut phone = start("phone");
    let mut laptop = start("laptop");
    let laptop_url = ad_of(&mut laptop.session)["locator"].as_str().unwrap().to_string();
    let phone_url = ad_of(&mut phone.session)["locator"].as_str().unwrap().to_string();
    trust(&mut phone.session, &mut laptop.session, &laptop_url);
    trust(&mut laptop.session, &mut phone.session, &phone_url);
    (phone, laptop)
}

/// Two assigned Releases; `local_files` puts their bytes in the bag.
fn seed_listen(device: &mut Device, local_files: bool) -> (Uuid, [Uuid; 2]) {
    let me = device.session.device_id.clone();
    let session = &mut device.session;
    let artist = Uuid::new_v4();
    let mixes = [Uuid::new_v4(), Uuid::new_v4()];
    let intent = Uuid::new_v4();
    session
        .append_local(
            EventType::ArtistAdded,
            json!({
                "id": artist.to_string(), "platform": "soundcloud", "platform_id": "a1",
                "name": "DJ", "url": "https://example.com/dj",
            }),
        )
        .unwrap();
    let blobs = device.dir.path().join("blobs");
    fs::create_dir_all(&blobs).unwrap();
    for (n, mix) in mixes.iter().enumerate() {
        session
            .append_local(
                EventType::MixAdded,
                json!({
                    "id": mix.to_string(), "artist_id": artist.to_string(),
                    "platform": "soundcloud", "platform_id": format!("m{n}"),
                    "title": format!("Set {n}"), "url": format!("https://example.com/m{n}"),
                    "duration_seconds": 3600,
                }),
            )
            .unwrap();
        if local_files {
            fs::write(blobs.join(mix.to_string()), b"audio").unwrap();
        }
    }
    session
        .append_local(
            EventType::IntentUpserted,
            json!({
                "id": intent.to_string(), "name": "Play", "seed": 1,
                "device_hours": [{ "device_id": me, "budget_seconds": 7200 }],
            }),
        )
        .unwrap();
    session
        .append_local(
            EventType::SequenceBuilt,
            json!({
                "intent_id": intent.to_string(),
                "entries": mixes.iter().enumerate().map(|(i, mix)| json!({
                    "mix_id": mix.to_string(), "position": i, "bucket": "unrated",
                })).collect::<Vec<_>>(),
            }),
        )
        .unwrap();
    session
        .append_local(
            EventType::AssignmentSet,
            json!({
                "intent_id": intent.to_string(), "device_id": me,
                "mix_ids": mixes.iter().map(Uuid::to_string).collect::<Vec<_>>(),
                "budget_seconds": 7200,
            }),
        )
        .unwrap();
    (intent, mixes)
}

#[test]
fn play_rate_and_skip_complete_while_a_discovery_meet_is_in_flight() {
    let _env = loopback();
    let (mut phone, _laptop, stall) = phone_with_stalled_peer();
    let (intent, mixes) = seed_listen(&mut phone, true);

    // A browse that found nothing still re-meets the trusted Peer at its stored Locator.
    let accepted = prompt_invoke(&mut phone.session, "refreshDiscovery", json!({ "ads": [] }));
    assert_eq!(accepted["discovering"], json!(true));
    let _meet = stall.accept();

    let intent = intent.to_string();
    prompt_invoke(&mut phone.session, "playIntent", json!({ "intentId": intent }));
    prompt_invoke(
        &mut phone.session,
        "mixRate",
        json!({ "mixId": mixes[0].to_string(), "stars": 4 }),
    );
    prompt_invoke(&mut phone.session, "skip", json!({ "intentId": intent }));

    let snap = prompt_invoke(&mut phone.session, "peersSnapshot", json!({}));
    assert_eq!(snap["discovering"], json!(true), "the meet was still in flight: {snap}");
}

#[test]
fn headline_returns_while_the_peer_meet_hangs() {
    let _env = loopback();
    let (mut phone, _laptop, stall) = phone_with_stalled_peer();
    seed_listen(&mut phone, false);

    let headline = prompt_invoke(&mut phone.session, "cacheSupplyHeadline", json!({}));
    assert_eq!(headline["kind"], json!("waiting_for_peer"), "{headline}");
    // The probe it asked for is in flight off the host lane.
    let _meet = stall.accept();
    prompt_invoke(&mut phone.session, "cacheSupplyHeadline", json!({}));
}

#[test]
fn headline_picks_up_a_live_peer_once_the_probe_lands() {
    let _env = loopback();
    let (mut phone, _laptop) = paired_live();
    seed_listen(&mut phone, false);

    wait_for("the headline to see the live Peer", || {
        let headline = invoke(&mut phone.session, "cacheSupplyHeadline", json!({}));
        (headline["kind"] == json!("origin")).then_some(())
    });
}

#[test]
fn rediscovery_finishes_like_sync_and_drops_expired_device_hours() {
    let _env = loopback();
    let (mut phone, mut laptop) = paired_live();
    let me = phone.session.device_id.clone();
    let intent = Uuid::new_v4().to_string();
    phone
        .session
        .append_local(
            EventType::IntentUpserted,
            json!({
                "id": intent, "name": "Lapsed", "seed": 1,
                "device_hours": [{
                    "device_id": me, "budget_seconds": 3600, "expires_at": "2000-01-01T00:00:00",
                }],
            }),
        )
        .unwrap();

    let ad = ad_of(&mut laptop.session);
    invoke(&mut phone.session, "refreshDiscovery", json!({ "ads": [ad] }));
    wait_for_discovery(&mut phone.session);

    let snap = invoke(&mut phone.session, "intentsSnapshot", json!({}));
    let lapsed = snap["intents"]
        .as_array()
        .unwrap()
        .iter()
        .find(|i| i["id"] == json!(intent))
        .expect("intent");
    assert_eq!(lapsed["device_hours"], json!([]), "expired hours should be swept: {snap}");
}

fn peer_status(session: &mut CoreSession) -> Value {
    invoke(session, "peersSnapshot", json!({}))["peers"][0]["status"].clone()
}

/// Live-Peer truth is not a Cache fill side effect: a restarted Device learns it from warm
/// boot even with nothing to fill and no LAN browse.
#[test]
fn warm_boot_learns_live_peers_with_nothing_to_fill() {
    let _env = loopback();
    let (Device { session, dir }, _laptop) = paired_live();
    drop(session);
    let mut phone = CoreSession::start("phone", dir.path().to_path_buf(), true).unwrap();
    assert_eq!(peer_status(&mut phone), json!("offline"), "nothing has met yet");

    prompt_invoke(&mut phone, "warmBoot", json!({}));

    wait_for("warm boot to meet the Peer", || {
        (peer_status(&mut phone) == json!("online")).then_some(())
    });
}
