//! THROWAWAY (deepen-listen 08): delete with `seekable_migrate.rs` after dogfood Caches are
//! converted.
//!
//! `ffmpeg` is replaced by a shell script through `TUNEBAG_FFMPEG`.

#![cfg(unix)]

use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::sync::{Mutex, MutexGuard};

use tunebag_core::migrate_seekable_cache;

static ENV_LOCK: Mutex<()> = Mutex::new(());

struct Env {
    _lock: MutexGuard<'static, ()>,
    root: tempfile::TempDir,
}

impl Env {
    /// An `ffmpeg` whose output is always `progressive()`; it fails on input containing `broken`.
    fn new() -> Self {
        let lock = ENV_LOCK.lock().unwrap_or_else(|p| p.into_inner());
        let root = tempfile::tempdir().unwrap();
        let remuxed = root.path().join("remuxed.bin");
        fs::write(&remuxed, progressive()).unwrap();
        let ffmpeg = root.path().join("ffmpeg");
        script(
            &ffmpeg,
            &format!(
                "/usr/bin/grep -q broken \"$3\" && exit 1\nfor last; do :; done\n/bin/cp '{}' \"$last\"",
                remuxed.display()
            ),
        );
        std::env::set_var("TUNEBAG_FFMPEG", &ffmpeg);
        Env { _lock: lock, root }
    }

    fn file(&self, rel: &str, bytes: &[u8]) -> PathBuf {
        let path = self.root.path().join("music").join(rel);
        fs::create_dir_all(path.parent().unwrap()).unwrap();
        fs::write(&path, bytes).unwrap();
        path
    }

    fn music(&self) -> PathBuf {
        self.root.path().join("music")
    }
}

fn script(path: &Path, body: &str) {
    fs::write(path, format!("#!/bin/sh\n{body}\n")).unwrap();
    fs::set_permissions(path, fs::Permissions::from_mode(0o755)).unwrap();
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

fn fragmented() -> Vec<u8> {
    fragmented_holding(b"one")
}

fn fragmented_holding(audio: &[u8]) -> Vec<u8> {
    mp4(&[
        ("ftyp", b"iso5"),
        ("sidx", &[0; 12]),
        ("mdat", audio),
        ("sidx", &[0; 12]),
        ("mdat", b"two"),
    ])
}

fn progressive() -> Vec<u8> {
    mp4(&[("ftyp", b"M4A "), ("moov", &[0; 8]), ("mdat", b"onetwo")])
}

#[test]
fn remuxes_fragmented_files_anywhere_under_music_dir_and_leaves_the_rest() {
    let env = Env::new();
    let mix = env.file("Artist/2020 - Mix/Mix.m4a", &fragmented());
    let track = env.file("Artist/Album/01 - Intro.m4a", &fragmented());
    let mp3 = env.file("Artist/Song/Song.mp3", b"ID3 sidx sidx");

    let report = migrate_seekable_cache(&env.music()).unwrap();

    assert_eq!(fs::read(&mix).unwrap(), progressive());
    assert_eq!(fs::read(&track).unwrap(), progressive());
    assert_eq!(fs::read(&mp3).unwrap(), b"ID3 sidx sidx");
    assert_eq!(report.remuxed, vec![mix, track]);
    assert_eq!(report.scanned, 3);
}

#[test]
fn deletes_seekable_sidecars() {
    let env = Env::new();
    let song = env.file("Artist/Song/Song.m4a", &progressive());
    let sidecar = env.file("Artist/Song/.Song.m4a.tunebag-seekable", b"1\n2\n");
    let orphan = env.file("Artist/.Gone.m4a.tunebag-seekable", b"1\n2\n");

    let report = migrate_seekable_cache(&env.music()).unwrap();

    assert!(song.is_file());
    assert!(!sidecar.exists() && !orphan.exists());
    assert_eq!(report.sidecars_deleted, 2);
    assert_eq!(report.scanned, 1);
}

#[test]
fn skips_fill_staging_and_remux_leftovers_but_not_dot_named_releases() {
    let env = Env::new();
    let dotted = env.file("...Trail of Dead/...Worlds/...Worlds.m4a", &fragmented());
    let staged = env.file(".partial/1234.5678", &fragmented());
    let leftover = env.file("Artist/Song/.Song.m4a.tunebag-remux.tmp.m4a", &fragmented());

    let report = migrate_seekable_cache(&env.music()).unwrap();

    assert_eq!(report.remuxed, vec![dotted]);
    assert_eq!(report.scanned, 1);
    assert_eq!(fs::read(&staged).unwrap(), fragmented());
    assert_eq!(fs::read(&leftover).unwrap(), fragmented());
}

#[test]
fn a_file_it_cannot_remux_is_reported_and_kept_and_the_walk_goes_on() {
    let env = Env::new();
    let bad = env.file("A/bad/bad.m4a", &fragmented_holding(b"broken"));
    let good = env.file("B/good/good.m4a", &fragmented());

    let report = migrate_seekable_cache(&env.music()).unwrap();

    assert_eq!(report.remuxed, vec![good]);
    assert_eq!(report.failed.len(), 1);
    assert_eq!(report.failed[0].0, bad);
    assert!(
        report.failed[0].1.contains("ffmpeg remux failed"),
        "{}",
        report.failed[0].1
    );
    assert_eq!(fs::read(&bad).unwrap(), fragmented_holding(b"broken"));
}

/// The Android wrapper, with a fake `adb` whose device is this filesystem. `adb shell` joins its
/// arguments and hands them to the device shell, so `sh -c "$*"` keeps the same quoting rules.
#[test]
fn android_script_converts_the_device_cache_over_adb() {
    let env = Env::new();
    let odd = env.file("Phil Weé/...It's (live)/Mix one.m4a", &fragmented());
    let kept = env.file("Artist/Song/Song.m4a", &progressive());
    let bad = env.file("Artist/bad/bad.m4a", &fragmented_holding(b"broken"));
    let staged = env.file(".partial/1234.5678", &fragmented());
    let sidecar = env.file("Artist/Song/.Song.m4a.tunebag-seekable", b"1\n2\n");

    let bin = env.root.path().join("bin");
    fs::create_dir_all(&bin).unwrap();
    let log = env.root.path().join("am.log");
    script(
        &bin.join("am"),
        &format!("echo \"$*\" >> '{}'", log.display()),
    );
    script(
        &bin.join("adb"),
        "case \"$1\" in\n  shell) shift; exec sh -c \"$*\" ;;\n  pull|push) exec /bin/cp \"$3\" \"$4\" ;;\n  *) exit 64 ;;\nesac",
    );
    let path = format!("{}:{}", bin.display(), std::env::var("PATH").unwrap());

    let out = std::process::Command::new("bash")
        .arg(
            Path::new(env!("CARGO_MANIFEST_DIR")).join("../../scripts/migrate_seekable_android.sh"),
        )
        .arg(env.music())
        .env("ADB", bin.join("adb"))
        .env("PATH", path)
        .output()
        .unwrap();
    let text = format!(
        "{}{}",
        String::from_utf8_lossy(&out.stdout),
        String::from_utf8_lossy(&out.stderr)
    );

    assert_eq!(out.status.code(), Some(1), "one file fails: {text}");
    assert_eq!(fs::read(&odd).unwrap(), progressive(), "{text}");
    assert_eq!(fs::read(&kept).unwrap(), progressive());
    assert_eq!(fs::read(&bad).unwrap(), fragmented_holding(b"broken"));
    assert_eq!(fs::read(&staged).unwrap(), fragmented());
    assert!(!sidecar.exists(), "{text}");
    assert_eq!(
        fs::read_dir(odd.parent().unwrap()).unwrap().count(),
        1,
        "no push leftovers"
    );
    assert!(
        text.contains("scanned 3, remuxed 1, sidecars deleted 1, failed 1"),
        "{text}"
    );
    assert!(
        text.contains(&format!("failed {}", bad.display())),
        "{text}"
    );
    assert_eq!(
        fs::read_to_string(&log).unwrap(),
        "force-stop dev.tunebag.shell\n"
    );
}
