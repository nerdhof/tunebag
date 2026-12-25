//! A File in the Cache is progressive/seekable: Cache fill remuxes fragmented (multi-`sidx`)
//! audio before commit and refuses the commit when it cannot.
//!
//! Observed only at `CoreSession::invoke` plus the File `playablePath` hands to the Shell.
//! `ffmpeg` and `yt-dlp` are replaced by shell scripts through the environment
//! (`TUNEBAG_FFMPEG` / `PATH` / `TUNEBAG_YTDLP`).

#![cfg(unix)]

mod common;

use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::sync::{Mutex, MutexGuard};
use std::time::{Duration, Instant};

use common::*;
use serde_json::{json, Value};
use tunebag_core::{CoreSession, EventType};
use uuid::Uuid;

static ENV_LOCK: Mutex<()> = Mutex::new(());

/// Process-global env for one test: loopback Peer wire and no `ffmpeg` anywhere.
struct Env {
    _lock: MutexGuard<'static, ()>,
    bin: tempfile::TempDir,
}

fn env_without_ffmpeg() -> Env {
    let lock = ENV_LOCK.lock().unwrap_or_else(|p| p.into_inner());
    let bin = tempfile::tempdir().unwrap();
    std::env::set_var("TUNEBAG_PEER_BIND", "127.0.0.1");
    std::env::set_var("TUNEBAG_PEER_HOST", "127.0.0.1");
    std::env::remove_var("TUNEBAG_PEER_PORT");
    std::env::remove_var("TUNEBAG_FFMPEG");
    std::env::remove_var("TUNEBAG_YTDLP");
    std::env::set_var("PATH", bin.path());
    Env { _lock: lock, bin }
}

impl Env {
    fn script(&self, name: &str, body: &str) -> PathBuf {
        let path = self.bin.path().join(name);
        std::fs::write(&path, format!("#!/bin/sh\n{body}\n")).unwrap();
        std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o755)).unwrap();
        path
    }

    fn fixture(&self, name: &str, bytes: &[u8]) -> PathBuf {
        let path = self.bin.path().join(name);
        std::fs::write(&path, bytes).unwrap();
        path
    }

    /// An `ffmpeg` whose output file is `bytes`.
    fn ffmpeg_writing(&self, bytes: &[u8]) {
        let out = self.fixture("remuxed.bin", bytes);
        let script = self.script("ffmpeg", &format!("for last; do :; done\n/bin/cp '{}' \"$last\"", out.display()));
        std::env::set_var("TUNEBAG_FFMPEG", script);
    }

    /// An `ffmpeg` that leaves a partial output behind and fails.
    fn ffmpeg_failing(&self) {
        let script = self.script("ffmpeg", "for last; do :; done\necho partial > \"$last\"\nexit 1");
        std::env::set_var("TUNEBAG_FFMPEG", script);
    }

    /// An origin that serves `bytes` for every URL.
    fn ytdlp_serving(&self, bytes: &[u8]) {
        let served = self.fixture("origin.bin", bytes);
        let script = self.script(
            "yt-dlp",
            &format!(
                "while [ $# -gt 0 ]; do [ \"$1\" = --output ] && out=\"$2\"; shift; done\n/bin/cp '{}' \"${{out%.*}}.m4a\"",
                served.display()
            ),
        );
        std::env::set_var("TUNEBAG_YTDLP", script);
    }
}

fn mp4(boxes: &[(&str, &[u8])]) -> Vec<u8> {
    let mut out = Vec::new();
    for (fourcc, payload) in boxes {
        out.extend_from_slice(&((8 + payload.len()) as u32).to_be_bytes());
        out.extend_from_slice(fourcc.as_bytes());
        out.extend_from_slice(payload);
    }
    out
}

/// The SoundCloud HLS AAC shape: one `sidx` per fragment.
fn fragmented() -> Vec<u8> {
    mp4(&[
        ("ftyp", b"iso5"),
        ("moov", &[0; 8]),
        ("sidx", &[0; 12]),
        ("moof", &[0; 4]),
        ("mdat", b"one"),
        ("sidx", &[0; 12]),
        ("moof", &[0; 4]),
        ("mdat", b"two"),
    ])
}

fn progressive() -> Vec<u8> {
    mp4(&[("ftyp", b"M4A "), ("moov", &[0; 8]), ("mdat", b"onetwo")])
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

fn pair(host: &mut CoreSession, guest: &mut CoreSession) {
    let offer = host.invoke("pairSessionStart", &json!({})).unwrap()["offer"].clone();
    guest
        .invoke(
            "pairSessionJoin",
            &json!({ "pin": offer["pin"], "peerUrl": offer["url"], "sessionId": offer["session_id"] }),
        )
        .expect("join");
    host.invoke("pairSessionConfirm", &json!({})).unwrap();
    guest.invoke("pairSessionConfirm", &json!({})).unwrap();
}

/// A host holding `files[n]` as the File of Mix `n`.
fn host_with_mixes(files: &[Vec<u8>]) -> Bag {
    let count = files.len();
    let host = bag(count, count, count);
    for (mix, bytes) in host.mixes.iter().zip(files) {
        std::fs::write(host.dir.path().join("blobs").join(mix.to_string()), bytes).unwrap();
    }
    host
}

/// A host holding one two-track Album whose tracks are both `track`.
fn host_with_album(track: &[u8]) -> Bag {
    let host = bag_with(Spec { total: 1, sequenced: 1, assigned: 1, local: 1, album: true });
    let dir = host.dir.path().join("blobs").join(host.mixes[0].to_string());
    for entry in std::fs::read_dir(dir).unwrap() {
        std::fs::write(entry.unwrap().path(), track).unwrap();
    }
    host
}

/// `host` plus a paired guest assigned every Release of it.
fn with_assigned_guest(mut host: Bag) -> (Bag, CoreSession, tempfile::TempDir) {
    let count = host.mixes.len();
    let guest_dir = tempfile::tempdir().unwrap();
    let mut guest = CoreSession::start("guest", guest_dir.path().to_path_buf(), false).unwrap();
    pair(&mut host.session, &mut guest);

    let host_id = host.session.device_id.clone();
    let guest_id = guest.device_id.clone();
    let intent = host.intent.to_string();
    let budget = count as i64 * 150;
    host.session
        .append_local(
            EventType::IntentUpserted,
            json!({
                "id": intent,
                "name": "Warmup",
                "seed": 7,
                "device_hours": [
                    { "device_id": host_id, "budget_seconds": budget },
                    { "device_id": guest_id, "budget_seconds": budget },
                ],
            }),
        )
        .unwrap();
    host.session
        .append_local(
            EventType::AssignmentSet,
            json!({
                "intent_id": intent,
                "device_id": guest_id,
                "mix_ids": host.mixes.iter().map(Uuid::to_string).collect::<Vec<_>>(),
                "budget_seconds": budget,
            }),
        )
        .unwrap();
    let synced = guest.invoke("syncCatalog", &json!({})).unwrap();
    assert_eq!(synced["peers"][0]["ok"], json!(true), "{synced}");
    (host, guest, guest_dir)
}

/// A lone Device whose one assigned Release has no File yet, only an origin.
struct OriginOnly {
    _dir: tempfile::TempDir,
    session: CoreSession,
    intent: Uuid,
    mix: Uuid,
}

fn origin_only(album: bool) -> OriginOnly {
    let Bag { dir, session, intent, mixes, .. } =
        bag_with(Spec { total: 1, sequenced: 1, assigned: 1, local: 0, album });
    drop(session);
    let session = CoreSession::start("listener", dir.path().to_path_buf(), true).unwrap();
    OriginOnly { _dir: dir, session, intent, mix: mixes[0] }
}

/// The `cacheSnapshot` row of one Release once the fill pass settled it.
fn settled_row(session: &mut CoreSession, mix: Uuid) -> Value {
    wait_for("fill to settle the Release", || {
        let snap = session.invoke("cacheSnapshot", &json!({})).unwrap();
        if snap["fill_in_progress"] != json!(false) {
            return None;
        }
        snap["groups"]
            .as_array()
            .unwrap()
            .iter()
            .flat_map(|g| g["mixes"].as_array().unwrap().iter())
            .find(|m| m["id"] == json!(mix.to_string()))
            .filter(|m| m["status"] == json!("cached") || m["status"] == json!("failed"))
            .cloned()
    })
}

fn file_of(session: &mut CoreSession, intent: Uuid, mix: Uuid) -> Vec<u8> {
    let playable = session
        .invoke(
            "playablePath",
            &json!({ "intentId": intent.to_string(), "mixId": mix.to_string() }),
        )
        .unwrap();
    std::fs::read(Path::new(playable["path"].as_str().unwrap())).unwrap()
}

#[test]
fn peer_fill_without_a_remuxer_refuses_fragmented_audio_and_keeps_progressive() {
    let _env = env_without_ffmpeg();
    let (host, mut guest, _guest_dir) =
        with_assigned_guest(host_with_mixes(&[fragmented(), progressive()]));
    guest.invoke("requestFill", &json!({})).unwrap();

    let refused = settled_row(&mut guest, host.mixes[0]);
    assert_eq!(refused["status"], json!("failed"), "{refused}");
    let error = refused["cache_error"].as_str().unwrap();
    assert!(error.contains("seekable"), "{error}");

    let kept = settled_row(&mut guest, host.mixes[1]);
    assert_eq!(kept["status"], json!("cached"), "{kept}");
    assert_eq!(file_of(&mut guest, host.intent, host.mixes[1]), progressive());
}

#[test]
fn peer_fill_commits_the_remuxed_file() {
    let env = env_without_ffmpeg();
    env.ffmpeg_writing(&progressive());
    let (host, mut guest, _guest_dir) = with_assigned_guest(host_with_mixes(&[fragmented()]));
    guest.invoke("requestFill", &json!({})).unwrap();

    let row = settled_row(&mut guest, host.mixes[0]);
    assert_eq!(row["status"], json!("cached"), "{row}");
    assert_eq!(file_of(&mut guest, host.intent, host.mixes[0]), progressive());
}

#[test]
fn peer_fill_refuses_the_commit_when_the_remux_fails() {
    let env = env_without_ffmpeg();
    env.ffmpeg_failing();
    let (host, mut guest, _guest_dir) = with_assigned_guest(host_with_mixes(&[fragmented()]));
    guest.invoke("requestFill", &json!({})).unwrap();

    let row = settled_row(&mut guest, host.mixes[0]);
    assert_eq!(row["status"], json!("failed"), "{row}");
}

#[test]
fn peer_fill_refuses_an_album_with_a_track_it_cannot_remux() {
    let _env = env_without_ffmpeg();
    let (host, mut guest, _guest_dir) = with_assigned_guest(host_with_album(&fragmented()));
    guest.invoke("requestFill", &json!({})).unwrap();

    let row = settled_row(&mut guest, host.mixes[0]);
    assert_eq!(row["status"], json!("failed"), "{row}");
}

#[test]
fn origin_fill_refuses_fragmented_audio_without_a_remuxer() {
    let env = env_without_ffmpeg();
    env.ytdlp_serving(&fragmented());
    let mut bag = origin_only(false);
    bag.session.invoke("requestFill", &json!({})).unwrap();

    let row = settled_row(&mut bag.session, bag.mix);
    assert_eq!(row["status"], json!("failed"), "{row}");
    assert!(row["cache_error"].as_str().unwrap().contains("seekable"), "{row}");
}

#[test]
fn origin_fill_commits_progressive_audio_without_a_remuxer() {
    let env = env_without_ffmpeg();
    env.ytdlp_serving(&progressive());
    let mut bag = origin_only(false);
    bag.session.invoke("requestFill", &json!({})).unwrap();

    let row = settled_row(&mut bag.session, bag.mix);
    assert_eq!(row["status"], json!("cached"), "{row}");
    assert_eq!(file_of(&mut bag.session, bag.intent, bag.mix), progressive());
}

#[test]
fn origin_fill_refuses_an_album_with_a_track_it_cannot_remux() {
    let env = env_without_ffmpeg();
    env.ytdlp_serving(&fragmented());
    let mut bag = origin_only(true);
    bag.session.invoke("requestFill", &json!({})).unwrap();

    let row = settled_row(&mut bag.session, bag.mix);
    assert_eq!(row["status"], json!("failed"), "{row}");
}

#[test]
fn peer_fill_refuses_a_remux_that_did_not_produce_a_seekable_file() {
    let env = env_without_ffmpeg();
    for useless in [fragmented(), b"not audio".to_vec()] {
        env.ffmpeg_writing(&useless);
        let (host, mut guest, _guest_dir) = with_assigned_guest(host_with_mixes(&[fragmented()]));
        guest.invoke("requestFill", &json!({})).unwrap();

        let row = settled_row(&mut guest, host.mixes[0]);
        assert_eq!(row["status"], json!("failed"), "{row}");
    }
}

#[test]
fn progressive_audio_that_merely_contains_the_bytes_sidx_needs_no_remuxer() {
    let _env = env_without_ffmpeg();
    let lookalike = mp4(&[("ftyp", b"M4A "), ("moov", &[0; 8]), ("mdat", b"..sidx....sidx..")]);
    let (host, mut guest, _guest_dir) =
        with_assigned_guest(host_with_mixes(std::slice::from_ref(&lookalike)));
    guest.invoke("requestFill", &json!({})).unwrap();

    let row = settled_row(&mut guest, host.mixes[0]);
    assert_eq!(row["status"], json!("cached"), "{row}");
    assert_eq!(file_of(&mut guest, host.intent, host.mixes[0]), lookalike);
}
