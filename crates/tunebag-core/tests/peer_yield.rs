//! Peer play yield: on beginTransport, ask trusted Peers to pause; inbound yield pauses
//! when playing and is a no-op when idle. Failures never block local Play.

use std::fs;
use std::net::TcpListener;
use std::sync::Mutex;
use std::time::{Duration, Instant};

use serde_json::json;
use tunebag_core::{CoreSession, EventType};
use uuid::Uuid;

static ENV_LOCK: Mutex<()> = Mutex::new(());

fn loopback() -> (std::sync::MutexGuard<'static, ()>, tempfile::TempDir, CoreSession) {
    let guard = ENV_LOCK.lock().unwrap_or_else(|p| p.into_inner());
    std::env::set_var("TUNEBAG_PEER_BIND", "127.0.0.1");
    std::env::set_var("TUNEBAG_PEER_HOST", "127.0.0.1");
    std::env::remove_var("TUNEBAG_PEER_PORT");
    let dir = tempfile::tempdir().unwrap();
    let session = CoreSession::start("phone", dir.path().to_path_buf(), true).unwrap();
    session.set_inline_sequence_fillup(true);
    (guard, dir, session)
}

fn start_named(name: &str) -> (tempfile::TempDir, CoreSession) {
    let dir = tempfile::tempdir().unwrap();
    let session = CoreSession::start(name, dir.path().to_path_buf(), true).unwrap();
    // Keep Sequence fillup on the verb path so markPlayed → prune → restore stays ordered.
    session.set_inline_sequence_fillup(true);
    (dir, session)
}

fn ad_of(session: &mut CoreSession) -> serde_json::Value {
    session
        .invoke("discoveryAdvertisement", &json!({}))
        .expect("discoveryAdvertisement")
}

/// One browse, waited out: the discovery pass runs off the invoke thread.
fn browse(session: &mut CoreSession, ads: Vec<serde_json::Value>) -> serde_json::Value {
    session
        .invoke("refreshDiscovery", &json!({ "ads": ads }))
        .expect("refreshDiscovery");
    let deadline = std::time::Instant::now() + std::time::Duration::from_secs(30);
    loop {
        let snap = session.invoke("peersSnapshot", &json!({})).expect("peersSnapshot");
        if snap["discovering"] == json!(false) {
            return snap;
        }
        assert!(std::time::Instant::now() < deadline, "discovery did not finish");
        std::thread::sleep(std::time::Duration::from_millis(5));
    }
}

fn trust_and_locate(local: &mut CoreSession, peer_cand: &serde_json::Value, locator: &str) {
    let device_id = peer_cand["device_id"].as_str().expect("candidate device_id");
    local
        .append_local(
            EventType::DevicePaired,
            json!({
                "id": device_id,
                "name": peer_cand["name"],
                "public_key_pem": peer_cand["public_key_pem"],
                "priority": peer_cand["priority"],
                "tls_cert_pem": peer_cand["tls_cert_pem"],
                "tls_cert_fingerprint": peer_cand["tls_cert_fingerprint"],
            }),
        )
        .unwrap();
    local
        .invoke(
            "rememberPeerLocator",
            &json!({ "deviceId": device_id, "url": locator }),
        )
        .unwrap();
}

fn seed_listen(session: &mut CoreSession, data_dir: &std::path::Path, intent: Uuid, mix: Uuid) {
    let me = session.device_id.clone();
    let artist = Uuid::new_v4();
    session
        .append_local(
            EventType::ArtistAdded,
            json!({
                "id": artist.to_string(),
                "platform": "soundcloud",
                "platform_id": "a1",
                "name": "DJ",
                "url": "https://example.com/dj",
            }),
        )
        .unwrap();
    session
        .append_local(
            EventType::MixAdded,
            json!({
                "id": mix.to_string(),
                "artist_id": artist.to_string(),
                "platform": "soundcloud",
                "platform_id": "m1",
                "title": "Shared",
                "url": "https://example.com/m1",
                "duration_seconds": 3600,
            }),
        )
        .unwrap();
    session
        .append_local(
            EventType::IntentUpserted,
            json!({
                "id": intent.to_string(),
                "name": "Play",
                "seed": 1,
                "device_hours": [{ "device_id": me, "budget_seconds": 3600 }],
            }),
        )
        .unwrap();
    session
        .append_local(
            EventType::SequenceBuilt,
            json!({
                "intent_id": intent.to_string(),
                "entries": [{ "mix_id": mix.to_string(), "position": 0, "bucket": "unrated" }],
            }),
        )
        .unwrap();
    session
        .append_local(
            EventType::AssignmentSet,
            json!({
                "intent_id": intent.to_string(),
                "device_id": me,
                "mix_ids": [mix.to_string()],
                "budget_seconds": 3600,
            }),
        )
        .unwrap();
    let blobs = data_dir.join("blobs");
    fs::create_dir_all(&blobs).unwrap();
    fs::write(blobs.join(mix.to_string()), b"audio-bytes").unwrap();
}

fn player(session: &mut CoreSession) -> serde_json::Value {
    session.invoke("playerState", &json!({})).expect("playerState")
}

fn wait_until(deadline: Instant, mut pred: impl FnMut() -> bool) {
    while Instant::now() < deadline {
        if pred() {
            return;
        }
        std::thread::sleep(Duration::from_millis(20));
    }
    panic!("condition not met before deadline");
}

/// Mutual mTLS trust; locator only phone→laptop so phone can yield laptop.
/// (Laptop must not hold phone's locator: an in-flight yield from laptop's earlier
/// beginTransport would pause phone after phone starts — product race the test must avoid.)
fn paired_devices() -> (
    std::sync::MutexGuard<'static, ()>,
    tempfile::TempDir,
    tempfile::TempDir,
    CoreSession,
    CoreSession,
    Uuid,
    Uuid,
) {
    let (guard, phone_dir, mut phone) = loopback();
    let (laptop_dir, mut laptop) = start_named("laptop");

    let laptop_ad = ad_of(&mut laptop);
    let phone_ad = ad_of(&mut phone);
    let laptop_locator = laptop_ad["locator"].as_str().unwrap().to_string();

    let phone_found = browse(&mut phone, vec![laptop_ad]);
    let laptop_found = browse(&mut laptop, vec![phone_ad]);
    trust_and_locate(&mut phone, &phone_found["candidates"][0], &laptop_locator);
    // Trust phone on laptop (inbound mTLS) without a Locator — no outbound yield from laptop.
    let phone_cand = &laptop_found["candidates"][0];
    laptop
        .append_local(
            EventType::DevicePaired,
            json!({
                "id": phone_cand["device_id"],
                "name": phone_cand["name"],
                "public_key_pem": phone_cand["public_key_pem"],
                "priority": phone_cand["priority"],
                "tls_cert_pem": phone_cand["tls_cert_pem"],
                "tls_cert_fingerprint": phone_cand["tls_cert_fingerprint"],
            }),
        )
        .unwrap();

    let intent = Uuid::new_v4();
    let mix = Uuid::new_v4();
    seed_listen(&mut phone, phone_dir.path(), intent, mix);
    seed_listen(&mut laptop, laptop_dir.path(), intent, mix);

    (guard, phone_dir, laptop_dir, phone, laptop, intent, mix)
}

#[test]
fn begin_transport_on_peer_yields_playing_device() {
    let (_g, _pd, _ld, mut phone, mut laptop, intent, mix) = paired_devices();

    laptop
        .invoke(
            "beginTransport",
            &json!({ "intentId": intent.to_string(), "mixId": mix.to_string() }),
        )
        .unwrap();
    laptop
        .invoke("reportPlayhead", &json!({ "positionSeconds": 120.0 }))
        .unwrap();
    assert_eq!(player(&mut laptop)["playing"], json!(true));

    phone
        .invoke(
            "beginTransport",
            &json!({ "intentId": intent.to_string(), "mixId": mix.to_string() }),
        )
        .unwrap();
    assert_eq!(player(&mut phone)["playing"], json!(true));

    wait_until(Instant::now() + Duration::from_secs(3), || {
        player(&mut laptop)["playing"] == json!(false)
    });
    let state = player(&mut laptop);
    assert_eq!(state["playing"], json!(false));
    assert_eq!(state["position_seconds"], json!(120.0));
    assert_eq!(player(&mut phone)["playing"], json!(true));
}

#[test]
fn previous_restore_on_peer_yields_playing_device() {
    let (_g, _phone_dir, _ld, mut phone, mut laptop, intent, mix) = paired_devices();
    laptop
        .invoke(
            "beginTransport",
            &json!({ "intentId": intent.to_string(), "mixId": mix.to_string() }),
        )
        .unwrap();
    laptop
        .invoke("reportPlayhead", &json!({ "positionSeconds": 120.0 }))
        .unwrap();
    assert_eq!(player(&mut laptop)["playing"], json!(true));
    // The phone's Playlog has the Release in its past (Played + Last heard). Sticky past keeps
    // the local File through fill prune so previousRestore does not race Cache fill.
    phone.invoke("markPlayed", &json!({ "mixId": mix.to_string() })).unwrap();
    phone
        .append_local(EventType::LastHeard, json!({ "mix_id": mix.to_string() }))
        .unwrap();

    let restored = phone.invoke("previousRestore", &json!({ "mixId": mix.to_string() })).unwrap();

    assert_eq!(restored["playing"], json!(true));
    assert_eq!(player(&mut phone)["playing"], json!(true));
    wait_until(Instant::now() + Duration::from_secs(3), || {
        player(&mut laptop)["playing"] == json!(false)
    });
    assert_eq!(player(&mut laptop)["playing"], json!(false));
    assert_eq!(player(&mut phone)["playing"], json!(true));
}

#[test]
fn begin_transport_leaves_idle_peer_unchanged() {
    let (_g, _pd, _ld, mut phone, mut laptop, intent, mix) = paired_devices();

    let before = laptop
        .events_after_cursors(&Default::default())
        .unwrap()
        .into_iter()
        .filter(|e| e.event_type() == EventType::Playhead)
        .count();
    assert_eq!(player(&mut laptop)["playing"], json!(false));

    phone
        .invoke(
            "beginTransport",
            &json!({ "intentId": intent.to_string(), "mixId": mix.to_string() }),
        )
        .unwrap();

    // Yield is async; give it a moment to land, then assert idle noop.
    std::thread::sleep(Duration::from_millis(400));
    let after = laptop
        .events_after_cursors(&Default::default())
        .unwrap()
        .into_iter()
        .filter(|e| e.event_type() == EventType::Playhead)
        .count();
    assert_eq!(after, before);
    assert_eq!(player(&mut laptop)["playing"], json!(false));
    assert_eq!(player(&mut phone)["playing"], json!(true));
}

#[test]
fn begin_transport_succeeds_while_peer_yield_is_unreachable() {
    let (_g, phone_dir, mut phone) = loopback();
    let (_laptop_dir, mut laptop) = start_named("laptop");
    let laptop_ad = ad_of(&mut laptop);
    let found = browse(&mut phone, vec![laptop_ad]);
    let cand = &found["candidates"][0];

    let stall = TcpListener::bind("127.0.0.1:0").expect("bind stall");
    let port = stall.local_addr().unwrap().port();
    trust_and_locate(
        &mut phone,
        cand,
        &format!("https://127.0.0.1:{port}"),
    );

    let intent = Uuid::new_v4();
    let mix = Uuid::new_v4();
    seed_listen(&mut phone, phone_dir.path(), intent, mix);

    let started = Instant::now();
    let begun = phone
        .invoke(
            "beginTransport",
            &json!({ "intentId": intent.to_string(), "mixId": mix.to_string() }),
        )
        .unwrap();
    assert!(
        started.elapsed() < Duration::from_millis(500),
        "beginTransport must not block on peer yield ({:?})",
        started.elapsed()
    );
    assert_eq!(begun["mixId"], json!(mix.to_string()));
    assert_eq!(player(&mut phone)["playing"], json!(true));
    drop(stall);
}

#[test]
fn play_intent_on_peer_yields_playing_device_and_focus_never_does() {
    let (_g, _pd, _ld, mut phone, mut laptop, intent, mix) = paired_devices();

    laptop
        .invoke("playIntent", &json!({ "intentId": intent.to_string() }))
        .unwrap();
    laptop.invoke("reportPlayhead", &json!({ "positionSeconds": 120.0 })).unwrap();
    assert_eq!(player(&mut laptop)["playing"], json!(true));

    // Focus intent alone never asks the laptop to yield.
    phone
        .append_local(EventType::FocusedIntentSet, json!({ "intent_id": intent.to_string() }))
        .unwrap();
    std::thread::sleep(Duration::from_millis(400));
    assert_eq!(player(&mut laptop)["playing"], json!(true), "Focus must not yield peers");

    let played = phone.invoke("playIntent", &json!({})).unwrap();
    assert_eq!(played["mixId"], json!(mix.to_string()));
    assert_eq!(player(&mut phone)["playing"], json!(true));

    wait_until(Instant::now() + Duration::from_secs(3), || {
        player(&mut laptop)["playing"] == json!(false)
    });
    assert_eq!(player(&mut laptop)["position_seconds"], json!(120.0));
}

#[test]
fn play_intent_succeeds_while_peer_yield_is_unreachable() {
    let (_g, phone_dir, mut phone) = loopback();
    let (_laptop_dir, mut laptop) = start_named("laptop");
    let laptop_ad = ad_of(&mut laptop);
    let found = browse(&mut phone, vec![laptop_ad]);
    let cand = &found["candidates"][0];

    let stall = TcpListener::bind("127.0.0.1:0").expect("bind stall");
    let port = stall.local_addr().unwrap().port();
    trust_and_locate(&mut phone, cand, &format!("https://127.0.0.1:{port}"));

    let intent = Uuid::new_v4();
    let mix = Uuid::new_v4();
    seed_listen(&mut phone, phone_dir.path(), intent, mix);

    let started = Instant::now();
    let played = phone
        .invoke("playIntent", &json!({ "intentId": intent.to_string() }))
        .unwrap();
    assert!(
        started.elapsed() < Duration::from_millis(500),
        "playIntent must not block on peer yield ({:?})",
        started.elapsed()
    );
    assert_eq!(played["mixId"], json!(mix.to_string()));
    assert_eq!(played["playing"], json!(true));
    assert_eq!(player(&mut phone)["playing"], json!(true));
    drop(stall);
}

#[test]
fn peer_playhead_pause_and_play_control_the_speaker() {
    let (_g, _pd, _ld, mut phone, mut laptop, intent, mix) = paired_devices();
    let laptop_id = laptop.device_id.clone();

    laptop
        .invoke(
            "beginTransport",
            &json!({ "intentId": intent.to_string(), "mixId": mix.to_string() }),
        )
        .unwrap();
    laptop
        .invoke("reportPlayhead", &json!({ "positionSeconds": 42.0 }))
        .unwrap();
    assert_eq!(player(&mut laptop)["playing"], json!(true));

    let head = phone
        .invoke("peerPlayhead", &json!({ "deviceId": laptop_id }))
        .unwrap();
    assert_eq!(head["playing"], json!(true));
    assert_eq!(head["mix_id"], json!(mix.to_string()));
    assert_eq!(head["position_seconds"], json!(42.0));
    assert_eq!(head["listening_mode"], json!("playing"));

    let paused = phone
        .invoke("peerPause", &json!({ "deviceId": laptop_id }))
        .unwrap();
    assert_eq!(paused["ok"], json!(true));
    assert_eq!(player(&mut laptop)["playing"], json!(false));
    assert_eq!(player(&mut laptop)["listening_mode"], json!("paused"));
    assert_eq!(player(&mut laptop)["listening_device_id"], json!(laptop_id));

    let resumed = phone
        .invoke("peerPlay", &json!({ "deviceId": laptop_id }))
        .unwrap();
    assert_eq!(resumed["ok"], json!(true));
    assert_eq!(resumed["playing"], json!(true));
    assert_eq!(player(&mut laptop)["playing"], json!(true));
    assert_eq!(player(&mut laptop)["listening_mode"], json!("playing"));
    assert_eq!(player(&mut laptop)["position_seconds"], json!(42.0));
}

#[test]
fn peer_mark_played_and_skip_advance_on_the_speaker() {
    let (_g, _pd, _ld, mut phone, mut laptop, intent, mix) = paired_devices();
    let laptop_id = laptop.device_id.clone();

    laptop
        .invoke(
            "beginTransport",
            &json!({ "intentId": intent.to_string(), "mixId": mix.to_string() }),
        )
        .unwrap();
    assert_eq!(player(&mut laptop)["playing"], json!(true));

    let marked = phone
        .invoke("peerMarkPlayed", &json!({ "deviceId": laptop_id }))
        .unwrap();
    assert_eq!(marked["ok"], json!(true));
    assert_eq!(marked["retiredMixId"], json!(mix.to_string()));
    assert_eq!(player(&mut laptop)["playing"], json!(false));
    // Single-entry Sequence: settle leaves no Current after retiring the only mix.
    assert_eq!(player(&mut laptop)["mix_id"], json!(null));

    // Re-arm a Current so Skip has something to retire (markPlayed already retired `mix`).
    let next = Uuid::new_v4();
    seed_listen(&mut laptop, _ld.path(), intent, next);
    laptop
        .invoke(
            "beginTransport",
            &json!({ "intentId": intent.to_string(), "mixId": next.to_string() }),
        )
        .unwrap();
    assert_eq!(player(&mut laptop)["playing"], json!(true));

    let skipped = phone
        .invoke("peerSkip", &json!({ "deviceId": laptop_id }))
        .unwrap();
    assert_eq!(skipped["ok"], json!(true));
    assert_eq!(skipped["retiredMixId"], json!(next.to_string()));
    assert_eq!(player(&mut laptop)["playing"], json!(false));
}

#[test]
fn peer_play_is_resume_only_and_refuses_a_stopped_speaker() {
    let (_g, _pd, _ld, mut phone, mut laptop, intent, mix) = paired_devices();
    let laptop_id = laptop.device_id.clone();
    laptop
        .invoke(
            "beginTransport",
            &json!({ "intentId": intent.to_string(), "mixId": mix.to_string() }),
        )
        .unwrap();
    laptop.invoke("stop", &json!({})).unwrap();

    let err = phone
        .invoke("peerPlay", &json!({ "deviceId": laptop_id }))
        .expect_err("stopped peer has nothing to resume");

    assert!(err.to_string().contains("not paused"), "unexpected error: {err}");
    assert_eq!(player(&mut laptop)["playing"], json!(false));
    assert_eq!(player(&mut laptop)["listening_mode"], json!("stopped"));
}

#[test]
fn resume_listening_on_peer_yields_playing_device() {
    let (_g, _pd, _ld, mut phone, mut laptop, intent, mix) = paired_devices();
    let begin = json!({ "intentId": intent.to_string(), "mixId": mix.to_string() });
    // The phone paused earlier; the laptop (which cannot reach the phone) plays since.
    phone.invoke("beginTransport", &begin).unwrap();
    phone.invoke("pause", &json!({ "positionSeconds": 30.0 })).unwrap();
    laptop.invoke("beginTransport", &begin).unwrap();
    assert_eq!(player(&mut laptop)["playing"], json!(true));

    phone.invoke("resumeListening", &json!({})).unwrap();

    wait_until(Instant::now() + Duration::from_secs(3), || {
        player(&mut laptop)["playing"] == json!(false)
    });
    assert_eq!(player(&mut phone)["playing"], json!(true));
    // Yield is a local pause: the yielded Device never publishes mesh `paused`.
    assert_eq!(player(&mut laptop)["listening_mode"], json!("playing"));
}

#[test]
fn takeover_while_playing_rewrites_listening_device_author() {
    let (_g, _pd, _ld, mut phone, mut laptop, intent, mix) = paired_devices();
    let phone_id = phone.device_id.clone();
    let laptop_id = laptop.device_id.clone();

    laptop
        .invoke(
            "beginTransport",
            &json!({ "intentId": intent.to_string(), "mixId": mix.to_string() }),
        )
        .unwrap();
    assert_eq!(player(&mut laptop)["listening_device_id"], json!(laptop_id));

    // Phone learns the mesh is already playing on the laptop.
    let laptop_events = laptop.events_after_cursors(&Default::default()).unwrap();
    phone.ingest_events(laptop_events).unwrap();
    assert_eq!(player(&mut phone)["listening_mode"], json!("playing"));
    assert_eq!(player(&mut phone)["listening_device_id"], json!(laptop_id));

    // Takeover while mode is still `playing` must rewrite the mode Event so
    // peers see phone as the Listening Device (not only after a later pause).
    phone
        .invoke(
            "beginTransport",
            &json!({ "intentId": intent.to_string(), "mixId": mix.to_string() }),
        )
        .unwrap();
    assert_eq!(player(&mut phone)["listening_device_id"], json!(phone_id));

    let phone_events = phone.events_after_cursors(&Default::default()).unwrap();
    laptop.ingest_events(phone_events).unwrap();
    assert_eq!(player(&mut laptop)["listening_mode"], json!("playing"));
    assert_eq!(player(&mut laptop)["listening_device_id"], json!(phone_id));
}

#[test]
fn peer_playhead_fails_fast_when_peer_is_unreachable() {
    let (_g, phone_dir, mut phone) = loopback();
    let (_laptop_dir, mut laptop) = start_named("laptop");
    let laptop_ad = ad_of(&mut laptop);
    let found = browse(&mut phone, vec![laptop_ad]);
    let cand = &found["candidates"][0];
    let laptop_id = cand["device_id"].as_str().unwrap().to_string();

    let stall = TcpListener::bind("127.0.0.1:0").expect("bind stall");
    let port = stall.local_addr().unwrap().port();
    trust_and_locate(&mut phone, cand, &format!("https://127.0.0.1:{port}"));

    let intent = Uuid::new_v4();
    let mix = Uuid::new_v4();
    seed_listen(&mut phone, phone_dir.path(), intent, mix);

    let started = Instant::now();
    let err = phone
        .invoke("peerPlayhead", &json!({ "deviceId": laptop_id }))
        .expect_err("unreachable peer must fail");
    assert!(
        started.elapsed() < Duration::from_secs(3),
        "peerPlayhead must fail fast ({:?})",
        started.elapsed()
    );
    let msg = err.to_string();
    assert!(
        msg.contains("peer player") || msg.contains("timed out") || msg.contains("Connection"),
        "unexpected error: {msg}"
    );
    drop(stall);
}

// --- Takeover Playhead (ADR-0019) ----------------------------------------------------------------

/// The laptop plays `mix` and the phone has synced that much. The laptop then moves on to
/// `live` seconds via a non-durable tick (ADR-0019 follow-up) so the phone's Event log stays
/// behind.
fn laptop_audible_at(laptop: &mut CoreSession, phone: &mut CoreSession, intent: Uuid, mix: Uuid, live: f64) {
    laptop
        .invoke(
            "beginTransport",
            &json!({ "intentId": intent.to_string(), "mixId": mix.to_string() }),
        )
        .unwrap();
    laptop.invoke("reportPlayhead", &json!({ "positionSeconds": 12.0 })).unwrap();
    let events = laptop.events_after_cursors(&Default::default()).unwrap();
    phone.ingest_events(events).unwrap();
    laptop.invoke("tickPlayhead", &json!({ "positionSeconds": live })).unwrap();
}

#[test]
fn tick_playhead_answers_peer_playhead_without_an_event() {
    let (_g, _pd, _ld, mut phone, mut laptop, intent, mix) = paired_devices();
    laptop
        .invoke(
            "beginTransport",
            &json!({ "intentId": intent.to_string(), "mixId": mix.to_string() }),
        )
        .unwrap();
    laptop.invoke("reportPlayhead", &json!({ "positionSeconds": 12.0 })).unwrap();
    let durable_before = last_authored_playhead(&laptop);
    assert_eq!(durable_before, Some(12.0));

    laptop.invoke("tickPlayhead", &json!({ "positionSeconds": 97.5 })).unwrap();

    assert_eq!(last_authored_playhead(&laptop), durable_before);
    assert_eq!(player(&mut laptop)["position_seconds"], json!(97.5));
    let head = phone
        .invoke("peerPlayhead", &json!({ "deviceId": laptop.device_id }))
        .unwrap();
    assert_eq!(head["position_seconds"], json!(97.5));
    assert_eq!(head["playing"], json!(true));
    let _ = (intent, mix);
}

#[test]
fn resume_listening_takes_over_from_the_listening_peers_live_playhead() {
    let (_g, _pd, _ld, mut phone, mut laptop, intent, mix) = paired_devices();
    laptop_audible_at(&mut laptop, &mut phone, intent, mix, 20.0);
    laptop.invoke("pause", &json!({ "positionSeconds": 20.0 })).unwrap();
    let events = laptop.events_after_cursors(&Default::default()).unwrap();
    phone.ingest_events(events).unwrap();
    // The paused laptop scrubs on; the phone's log still says 20.
    laptop.invoke("seek", &json!({ "positionSeconds": 97.5 })).unwrap();

    let resumed = phone.invoke("resumeListening", &json!({})).unwrap();

    assert_eq!(resumed["positionSeconds"], json!(97.5));
    assert_eq!(player(&mut phone)["position_seconds"], json!(97.5));
}

/// `position_seconds` of the last `PLAYHEAD` this Device authored.
fn last_authored_playhead(session: &CoreSession) -> Option<f64> {
    session
        .events_after_cursors(&Default::default())
        .unwrap()
        .iter()
        .filter(|e| e.event_type() == EventType::Playhead && e.device_id().to_string() == session.device_id)
        .max_by_key(|e| e.seq())
        .and_then(|e| e.payload()["position_seconds"].as_f64())
}

#[test]
fn begin_transport_takes_over_at_the_playing_peers_playhead_after_yielding_it() {
    let (_g, _pd, _ld, mut phone, mut laptop, intent, mix) = paired_devices();
    laptop_audible_at(&mut laptop, &mut phone, intent, mix, 97.5);

    let begun = phone
        .invoke(
            "beginTransport",
            &json!({ "intentId": intent.to_string(), "mixId": mix.to_string() }),
        )
        .unwrap();

    // The yield is part of the takeover, not the later fan-out: no waiting here.
    assert_eq!(player(&mut laptop)["playing"], json!(false));
    assert_eq!(
        begun,
        json!({
            "mixId": mix.to_string(),
            "intentId": intent.to_string(),
            "playing": true,
            "positionSeconds": 97.5,
        })
    );
    // Durable without any Shell patch.
    assert_eq!(last_authored_playhead(&phone), Some(97.5));
}

#[test]
fn play_intent_on_the_audible_current_takes_over_at_the_peers_playhead() {
    let (_g, _pd, _ld, mut phone, mut laptop, intent, mix) = paired_devices();
    laptop_audible_at(&mut laptop, &mut phone, intent, mix, 97.5);

    let played = phone
        .invoke("playIntent", &json!({ "intentId": intent.to_string() }))
        .unwrap();

    assert_eq!(played["positionSeconds"], json!(97.5));
    assert_eq!(player(&mut laptop)["playing"], json!(false));
    assert_eq!(last_authored_playhead(&phone), Some(97.5));
}

#[test]
fn inbound_peer_play_takes_over_from_the_listening_peers_playhead() {
    let (_g, _pd, _ld, mut phone, mut laptop, intent, mix) = paired_devices();
    // Laptop must be able to ask the phone back.
    let phone_locator = ad_of(&mut phone)["locator"].as_str().unwrap().to_string();
    laptop
        .invoke(
            "rememberPeerLocator",
            &json!({ "deviceId": phone.device_id, "url": phone_locator }),
        )
        .unwrap();
    phone
        .invoke(
            "beginTransport",
            &json!({ "intentId": intent.to_string(), "mixId": mix.to_string() }),
        )
        .unwrap();
    phone.invoke("pause", &json!({ "positionSeconds": 30.0 })).unwrap();
    let events = phone.events_after_cursors(&Default::default()).unwrap();
    laptop.ingest_events(events).unwrap();
    phone.invoke("seek", &json!({ "positionSeconds": 75.0 })).unwrap();

    phone
        .invoke("peerPlay", &json!({ "deviceId": laptop.device_id }))
        .unwrap();

    assert_eq!(player(&mut laptop)["position_seconds"], json!(75.0));
}

#[test]
fn a_refused_takeover_leaves_the_peer_audible() {
    let (_g, phone_dir, _ld, mut phone, mut laptop, intent, mix) = paired_devices();
    laptop_audible_at(&mut laptop, &mut phone, intent, mix, 97.5);
    fs::remove_file(phone_dir.path().join("blobs").join(mix.to_string())).unwrap();

    let err = phone
        .invoke(
            "beginTransport",
            &json!({ "intentId": intent.to_string(), "mixId": mix.to_string() }),
        )
        .expect_err("no local File");

    assert!(err.to_string().contains("no local file"), "unexpected error: {err}");
    assert_eq!(player(&mut laptop)["playing"], json!(true));
}

#[test]
fn takeover_keeps_the_event_log_playhead_when_the_listening_peer_is_unreachable() {
    let (_g, _pd, _ld, mut phone, mut laptop, intent, mix) = paired_devices();
    laptop_audible_at(&mut laptop, &mut phone, intent, mix, 97.5);
    laptop.invoke("pause", &json!({ "positionSeconds": 40.0 })).unwrap();
    let events = laptop.events_after_cursors(&Default::default()).unwrap();
    phone.ingest_events(events).unwrap();
    // Nobody answers at this Locator.
    let dead = TcpListener::bind("127.0.0.1:0").unwrap().local_addr().unwrap().port();
    phone
        .invoke(
            "rememberPeerLocator",
            &json!({ "deviceId": laptop.device_id, "url": format!("https://127.0.0.1:{dead}") }),
        )
        .unwrap();

    let resumed = phone.invoke("resumeListening", &json!({})).unwrap();

    assert_eq!(resumed["positionSeconds"], json!(40.0));
}

#[test]
fn the_journal_is_unlocked_while_takeover_waits_for_the_peer() {
    let (_g, _pd, _ld, mut phone, mut laptop, intent, mix) = paired_devices();
    laptop_audible_at(&mut laptop, &mut phone, intent, mix, 97.5);
    let phone_locator = ad_of(&mut phone)["locator"].as_str().unwrap().to_string();
    laptop
        .invoke(
            "rememberPeerLocator",
            &json!({ "deviceId": phone.device_id, "url": phone_locator }),
        )
        .unwrap();
    // The phone's ask to the laptop hangs: the socket accepts and never speaks.
    let stall = TcpListener::bind("127.0.0.1:0").unwrap();
    let port = stall.local_addr().unwrap().port();
    phone
        .invoke(
            "rememberPeerLocator",
            &json!({ "deviceId": laptop.device_id, "url": format!("https://127.0.0.1:{port}") }),
        )
        .unwrap();
    let phone_id = phone.device_id.clone();
    let begin = json!({ "intentId": intent.to_string(), "mixId": mix.to_string() });

    std::thread::scope(|scope| {
        let taking_over = scope.spawn(|| phone.invoke("beginTransport", &begin).unwrap());
        let _asking = stall.accept().unwrap();

        // Served by the phone's listener under its Journal lock.
        let started = Instant::now();
        laptop
            .invoke("peerPlayhead", &json!({ "deviceId": phone_id }))
            .unwrap();
        assert!(
            started.elapsed() < Duration::from_millis(700),
            "Journal held across the Peer call ({:?})",
            started.elapsed()
        );
        assert!(!taking_over.is_finished(), "takeover should still be waiting on the Peer");
    });
}

#[test]
fn an_explicit_start_wins_over_the_peers_playhead() {
    let (_g, _pd, _ld, mut phone, mut laptop, intent, mix) = paired_devices();
    laptop_audible_at(&mut laptop, &mut phone, intent, mix, 97.5);

    let begun = phone
        .invoke(
            "beginTransport",
            &json!({ "intentId": intent.to_string(), "mixId": mix.to_string(), "positionSeconds": 3.0 }),
        )
        .unwrap();

    assert_eq!(begun["positionSeconds"], json!(3.0));
}
