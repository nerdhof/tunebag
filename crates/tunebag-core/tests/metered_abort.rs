//! Unmetered→metered aborts non-allowlisted origin downloads back to pending;
//! metered→unmetered re-kicks fill. Fake yt-dlp via `TUNEBAG_YTDLP`.

#![cfg(unix)]

mod common;

use std::os::unix::fs::PermissionsExt;
use std::path::PathBuf;
use std::sync::{Mutex, MutexGuard};
use std::time::{Duration, Instant};

use common::*;
use serde_json::json;
use uuid::Uuid;

static ENV_LOCK: Mutex<()> = Mutex::new(());

struct Env {
    _lock: MutexGuard<'static, ()>,
    bin: tempfile::TempDir,
    marker_dir: tempfile::TempDir,
}

fn env_lock() -> Env {
    let lock = ENV_LOCK.lock().unwrap_or_else(|p| p.into_inner());
    let bin = tempfile::tempdir().unwrap();
    let marker_dir = tempfile::tempdir().unwrap();
    std::env::remove_var("TUNEBAG_YTDLP_PYTHON");
    std::env::set_var("PATH", bin.path());
    Env {
        _lock: lock,
        bin,
        marker_dir,
    }
}

impl Env {
    fn script(&self, name: &str, body: &str) -> PathBuf {
        let path = self.bin.path().join(name);
        std::fs::write(&path, format!("#!/bin/sh\n{body}\n")).unwrap();
        std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o755)).unwrap();
        path
    }

    /// yt-dlp that records each spawn then sleeps until killed (cancel path).
    fn ytdlp_slow(&self) -> PathBuf {
        let started = self.marker_dir.path().join("started");
        let script = self.script(
            "yt-dlp",
            &format!(
                "echo $$ >> '{}'\nsleep 60\n",
                started.display()
            ),
        );
        std::env::set_var("TUNEBAG_YTDLP", &script);
        started
    }

    /// yt-dlp that records each spawn then writes a tiny progressive-ish blob.
    fn ytdlp_serving_after_mark(&self) -> PathBuf {
        let started = self.marker_dir.path().join("started");
        let out_blob = self.marker_dir.path().join("audio.bin");
        // Minimal ISO BMFF-ish payload (same shape fill_seekable progressive uses for seekable skip).
        std::fs::write(&out_blob, b"audio-from-origin").unwrap();
        let script = self.script(
            "yt-dlp",
            &format!(
                "echo $$ >> '{}'\n\
                 while [ $# -gt 0 ]; do [ \"$1\" = --output ] && out=\"$2\"; shift; done\n\
                 /bin/cp '{}' \"${{out%.*}}.m4a\"\n",
                started.display(),
                out_blob.display()
            ),
        );
        std::env::set_var("TUNEBAG_YTDLP", &script);
        started
    }

    fn spawn_count(started: &std::path::Path) -> usize {
        std::fs::read_to_string(started)
            .map(|s| s.lines().filter(|l| !l.is_empty()).count())
            .unwrap_or(0)
    }
}

fn wait_for<T>(what: &str, mut probe: impl FnMut() -> Option<T>) -> T {
    let deadline = Instant::now() + Duration::from_secs(15);
    loop {
        if let Some(v) = probe() {
            return v;
        }
        assert!(Instant::now() < deadline, "timed out waiting for {what}");
        std::thread::sleep(Duration::from_millis(30));
    }
}

fn mix_status(session: &mut tunebag_core::CoreSession, mix: Uuid) -> Option<String> {
    let snap = session.invoke("cacheSnapshot", &json!({})).unwrap();
    snap["groups"]
        .as_array()?
        .iter()
        .flat_map(|g| g["mixes"].as_array().unwrap().iter())
        .find(|m| m["id"] == json!(mix.to_string()))
        .and_then(|m| m["status"].as_str().map(str::to_string))
}

/// Three assigned Releases: first two local (sets Current via beginTransport), third origin-only.
/// Metered aborts the third back to pending; unmetered restarts yt-dlp for it.
#[test]
fn metered_aborts_non_allowlisted_origin_to_pending_then_unmetered_rekicks() {
    let env = env_lock();
    let started = env.ytdlp_slow();

    let bag = bag(3, 3, 2);
    // Origin fetch on: restart session with peer listener / origin path like fill_seekable.
    let dir = bag.dir.path().to_path_buf();
    let intent = bag.intent;
    let mixes = bag.mixes.clone();
    drop(bag.session);
    let mut session = tunebag_core::CoreSession::start("listener", dir, true).unwrap();

    session
        .invoke("focusIntent", &json!({ "intentId": intent.to_string() }))
        .unwrap();
    session
        .invoke("beginTransport", &json!({ "intentId": intent.to_string() }))
        .unwrap();
    // Current is mixes[0] → allowlist mixes[0]+[1]; mixes[2] is non-essential origin.

    session.invoke("requestFill", &json!({})).unwrap();
    wait_for("origin spawn for mixes[2]", || {
        (Env::spawn_count(&started) >= 1).then_some(())
    });
    wait_for("mixes[2] loading", || {
        mix_status(&mut session, mixes[2]).filter(|s| s == "loading")
    });

    session
        .invoke("setMetered", &json!({ "metered": true }))
        .unwrap();

    wait_for("fill idle after metered cancel", || {
        let snap = session.invoke("cacheSnapshot", &json!({})).unwrap();
        (snap["fill_in_progress"] == json!(false)).then_some(())
    });

    let status = mix_status(&mut session, mixes[2]).expect("mixes[2] in snapshot");
    assert_eq!(
        status, "pending",
        "cancelled origin must return to pending, not failed; got {status}"
    );
    assert!(
        mix_status(&mut session, mixes[2]).as_deref() != Some("failed"),
        "must not record a failure"
    );

    let spawns_before = Env::spawn_count(&started);
    session
        .invoke("setMetered", &json!({ "metered": false }))
        .unwrap();

    wait_for("unmetered rekick spawns yt-dlp again", || {
        (Env::spawn_count(&started) > spawns_before).then_some(())
    });
}

/// While Metered, a Release outside the allowlist must not start origin (spawn gating + recheck).
#[test]
fn metered_skips_origin_outside_allowlist() {
    let env = env_lock();
    let started = env.ytdlp_serving_after_mark();

    let bag = bag(3, 3, 2);
    let dir = bag.dir.path().to_path_buf();
    let intent = bag.intent;
    let mixes = bag.mixes.clone();
    drop(bag.session);
    let mut session = tunebag_core::CoreSession::start("listener", dir, true).unwrap();

    session
        .invoke("focusIntent", &json!({ "intentId": intent.to_string() }))
        .unwrap();
    session
        .invoke("beginTransport", &json!({ "intentId": intent.to_string() }))
        .unwrap();
    session
        .invoke("setMetered", &json!({ "metered": true }))
        .unwrap();
    session.invoke("requestFill", &json!({})).unwrap();

    wait_fill_idle(&mut session);
    assert_eq!(
        Env::spawn_count(&started),
        0,
        "metered must not origin-fetch mixes[2] outside allowlist"
    );
    assert_eq!(
        mix_status(&mut session, mixes[2]).as_deref(),
        Some("pending")
    );
}
