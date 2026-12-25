use std::env;
use std::fs;
use std::io::{BufRead, BufReader};
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::mpsc;
use std::thread;
use std::time::Duration;

use super::hosts::{is_hearthis, is_youtube, permalink_referer, YtdlpCookies};
use super::http_stream::CANCELLED;

pub fn fetch_via_ytdlp(
    source_url: &str,
    cookies: Option<&YtdlpCookies>,
    on_progress: &mut Option<&mut (dyn FnMut(u64, Option<u64>) -> bool + '_)>,
) -> Result<Vec<u8>, String> {
    let binary = resolve_ytdlp_binary()?;
    let formats = ytdlp_format_strings(source_url);
    let youtube = is_youtube(source_url);
    let referer = permalink_referer(source_url);
    let tmp = tempfile::tempdir().map_err(|e| e.to_string())?;
    let outtmpl = tmp.path().join("audio.%(ext)s");

    let mut last_error: Option<String> = None;
    for (index, fmt) in formats.iter().enumerate() {
        clear_dir_files(tmp.path())?;
        match run_ytdlp_download(
            &binary,
            source_url,
            fmt,
            &outtmpl,
            &referer,
            youtube,
            cookies,
            on_progress,
        ) {
            Ok(bytes) => return Ok(bytes),
            Err(err) => {
                let forbidden = is_forbidden(&err);
                // Keep raw auth stderr so callers (pool retry) can detect challenges.
                // Shape into youtube_anonymous_blocked_error only after retries exhaust.
                last_error = Some(err.clone());
                if index + 1 < formats.len() && forbidden {
                    continue;
                }
                return Err(err);
            }
        }
    }
    Err(last_error.unwrap_or_else(|| format!("yt-dlp produced no audio for {source_url}")))
}

fn run_ytdlp_download(
    binary: &Path,
    source_url: &str,
    format: &str,
    outtmpl: &Path,
    referer: &str,
    youtube: bool,
    cookies: Option<&YtdlpCookies>,
    on_progress: &mut Option<&mut (dyn FnMut(u64, Option<u64>) -> bool + '_)>,
) -> Result<Vec<u8>, String> {
    let mut cmd = build_ytdlp_command(binary, source_url, format, outtmpl, referer, youtube, cookies);
    // Progress templates land on stdout; stderr carries errors / warnings.
    cmd.stdout(Stdio::piped()).stderr(Stdio::piped());
    let mut child = cmd.spawn().map_err(|e| format!("spawn yt-dlp: {e}"))?;
    let stdout = child.stdout.take();
    let stderr = child.stderr.take();
    let (tx, rx) = mpsc::channel::<YtdlpLine>();
    let stdout_handle = stdout.map(|stdout| {
        let tx = tx.clone();
        thread::spawn(move || {
            for line in BufReader::new(stdout).lines().filter_map(|l| l.ok()) {
                if tx.send(YtdlpLine::Stdout(line)).is_err() {
                    break;
                }
            }
        })
    });
    let stderr_handle = stderr.map(|stderr| {
        let tx = tx.clone();
        thread::spawn(move || {
            for line in BufReader::new(stderr).lines().filter_map(|l| l.ok()) {
                if tx.send(YtdlpLine::Stderr(line)).is_err() {
                    break;
                }
            }
        })
    });
    drop(tx);
    let mut stderr_lines: Vec<String> = Vec::new();
    let mut last_downloaded: u64 = 0;
    let mut last_total: Option<u64> = None;
    let status = loop {
        while let Ok(line) = rx.try_recv() {
            match line {
                YtdlpLine::Stdout(line) => {
                    if let Some((downloaded, total)) = parse_ytdlp_progress_line(&line) {
                        last_downloaded = downloaded;
                        last_total = total;
                        if let Some(cb) = on_progress.as_deref_mut() {
                            if !cb(downloaded, total) {
                                let _ = child.kill();
                                let _ = child.wait();
                                let _ = stdout_handle.map(|h| h.join());
                                let _ = stderr_handle.map(|h| h.join());
                                return Err(CANCELLED.into());
                            }
                        }
                    }
                }
                YtdlpLine::Stderr(line) => stderr_lines.push(line),
            }
        }
        // Heartbeat: cancel during extract/resolve when no progress lines yet.
        if let Some(cb) = on_progress.as_deref_mut() {
            if !cb(last_downloaded, last_total) {
                let _ = child.kill();
                let _ = child.wait();
                let _ = stdout_handle.map(|h| h.join());
                let _ = stderr_handle.map(|h| h.join());
                return Err(CANCELLED.into());
            }
        }
        match child.try_wait().map_err(|e| e.to_string())? {
            Some(status) => break status,
            None => thread::sleep(Duration::from_millis(50)),
        }
    };
    // Drain trailing lines after exit.
    while let Ok(line) = rx.recv_timeout(Duration::from_millis(20)) {
        match line {
            YtdlpLine::Stdout(_) => {}
            YtdlpLine::Stderr(line) => stderr_lines.push(line),
        }
    }
    let _ = stdout_handle.map(|h| h.join());
    let _ = stderr_handle.map(|h| h.join());
    let stderr_text = stderr_lines.join("\n");
    if !status.success() {
        if stderr_text.is_empty() {
            return Err(format!(
                "yt-dlp exit {} for {source_url}",
                status.code().unwrap_or(-1)
            ));
        }
        return Err(stderr_text);
    }
    let files: Vec<PathBuf> = fs::read_dir(outtmpl.parent().unwrap_or(Path::new(".")))
        .map_err(|e| e.to_string())?
        .filter_map(|e| e.ok())
        .map(|e| e.path())
        .filter(|p| p.is_file())
        .collect();
    if let Some(path) = files.first() {
        return fs::read(path).map_err(|e| e.to_string());
    }
    Err(format!("yt-dlp produced no audio for {source_url}"))
}

enum YtdlpLine {
    Stdout(String),
    Stderr(String),
}

/// `yt-dlp -J --flat-playlist <url>` → parsed JSON (artist/album listing; no audio download).
pub(crate) fn extract_flat_info(
    url: &str,
    cookies: Option<&YtdlpCookies>,
) -> Result<serde_json::Value, String> {
    let binary = resolve_ytdlp_binary()?;
    let mut cmd = ytdlp_process(&binary);
    cmd.arg("--quiet")
        .arg("--no-warnings")
        .arg("--skip-download")
        .arg("--flat-playlist")
        .arg("--dump-single-json")
        .arg("--remote-components")
        .arg("ejs:github")
        // Cookies mark the session authenticated; skip authcheck so public OLAK
        // releases still list when the channel page lacks ytcfg.
        .arg("--extractor-args")
        .arg("youtubetab:skip=authcheck");
    if let Ok(runtime) = env::var("TUNEBAG_YTDLP_JS_RUNTIME") {
        let trimmed = runtime.trim();
        if !trimmed.is_empty() {
            cmd.arg("--js-runtimes").arg(trimmed);
        }
    }
    apply_ytdlp_cookies(&mut cmd, cookies, true);
    apply_ytdlp_youtube_cookie_client(&mut cmd, cookies);
    cmd.arg(url);
    cmd.stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped());
    let output = cmd.output().map_err(|e| format!("spawn yt-dlp: {e}"))?;
    if !output.status.success() {
        let stderr = String::from_utf8_lossy(&output.stderr).trim().to_string();
        if stderr.is_empty() {
            return Err(format!(
                "yt-dlp exit {} for {url}",
                output.status.code().unwrap_or(-1)
            ));
        }
        return Err(stderr);
    }
    let info: serde_json::Value = serde_json::from_slice(&output.stdout)
        .map_err(|e| format!("yt-dlp returned invalid JSON for {url}: {e}"))?;
    if !info.is_object() {
        return Err(format!("yt-dlp returned no info for {url}"));
    }
    Ok(info)
}

pub fn ytdlp_format_strings(source_url: &str) -> Vec<String> {
    if is_youtube(source_url) {
        return vec!["bestaudio[ext=m4a]/bestaudio[acodec^=mp4a]/bestaudio/best".into()];
    }
    if is_hearthis(source_url) {
        return vec![
            "bestaudio[url*=listen]/bestaudio/best".into(),
            "bestaudio/best".into(),
        ];
    }
    vec!["bestaudio/best".into()]
}

pub fn build_ytdlp_command(
    binary: &Path,
    source_url: &str,
    format: &str,
    outtmpl: &Path,
    referer: &str,
    youtube: bool,
    cookies: Option<&YtdlpCookies>,
) -> Command {
    let mut cmd = ytdlp_process(binary);
    // No --quiet / --no-progress: progress templates must reach stdout for cancel.
    cmd.arg("--no-warnings")
        .arg("--newline")
        .arg("--progress-template")
        .arg("download:PROGRESS:%(progress.downloaded_bytes)s:%(progress.total_bytes)s")
        .arg("--format")
        .arg(format)
        .arg("--output")
        .arg(outtmpl)
        .arg("--no-playlist")
        .arg("--add-header")
        .arg(format!("Referer:{referer}"));
    if youtube {
        cmd.arg("--remote-components").arg("ejs:github");
        if let Ok(runtime) = env::var("TUNEBAG_YTDLP_JS_RUNTIME") {
            let trimmed = runtime.trim();
            if !trimmed.is_empty() {
                cmd.arg("--js-runtimes").arg(trimmed);
            }
        }
        apply_ytdlp_cookies(&mut cmd, cookies, true);
        // Cookies (esp. Firefox dump / mesh pool) are UA-bound; mismatch → googlevideo 403.
        apply_ytdlp_youtube_cookie_client(&mut cmd, cookies);
        // Shell decode wants AAC/m4a when possible — prefer_free_formats off for YouTube.
    } else {
        cmd.arg("--prefer-free-formats");
        apply_ytdlp_cookies(&mut cmd, cookies, false);
    }
    cmd.arg(source_url);
    cmd
}

/// Optional cookie↔UA / client overrides. Modern yt-dlp picks authed clients from
/// cookies alone; only force `--user-agent` / extractor-args when explicitly set
/// (`TUNEBAG_YTDLP_USER_AGENT`, mesh `user_agent`, or `TUNEBAG_YTDLP_YOUTUBE_EXTRACTOR_ARGS`).
fn apply_ytdlp_youtube_cookie_client(cmd: &mut Command, cookies: Option<&YtdlpCookies>) {
    if !cookies.is_some_and(|c| c.configured()) {
        return;
    }
    let ua = cookies
        .and_then(|c| c.user_agent.as_ref())
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty())
        .or_else(|| {
            env::var("TUNEBAG_YTDLP_USER_AGENT")
                .ok()
                .map(|s| s.trim().to_string())
                .filter(|s| !s.is_empty())
        });
    if let Some(ua) = ua {
        cmd.arg("--user-agent").arg(ua);
    }
    if let Ok(extractor_args) = env::var("TUNEBAG_YTDLP_YOUTUBE_EXTRACTOR_ARGS") {
        let trimmed = extractor_args.trim();
        if !trimmed.is_empty() {
            cmd.arg("--extractor-args").arg(trimmed);
        }
    }
}

/// Build a process that runs yt-dlp: either the standalone binary, or
/// `TUNEBAG_YTDLP_PYTHON` + script (Android bionic Python + yt-dlp zipapp).
pub(crate) fn ytdlp_process(script_or_binary: &Path) -> Command {
    let mut cmd = match env::var("TUNEBAG_YTDLP_PYTHON") {
        Ok(python) => {
            let trimmed = python.trim();
            if !trimmed.is_empty() {
                let mut c = Command::new(trimmed);
                c.arg(script_or_binary);
                c
            } else {
                Command::new(script_or_binary)
            }
        }
        Err(_) => Command::new(script_or_binary),
    };
    apply_ytdlp_runtime_env(&mut cmd);
    cmd
}

fn apply_ytdlp_runtime_env(cmd: &mut Command) {
    // Android (youtubedl-android): scoped env so we do not rewrite process-global HOME.
    if let Ok(v) = env::var("TUNEBAG_YTDLP_LD_LIBRARY_PATH") {
        if !v.trim().is_empty() {
            cmd.env("LD_LIBRARY_PATH", v);
        }
    }
    if let Ok(v) = env::var("TUNEBAG_YTDLP_SSL_CERT_FILE") {
        if !v.trim().is_empty() {
            cmd.env("SSL_CERT_FILE", v);
        }
    }
    if let Ok(v) = env::var("TUNEBAG_YTDLP_PYTHONHOME") {
        let trimmed = v.trim();
        if !trimmed.is_empty() {
            cmd.env("PYTHONHOME", trimmed);
            cmd.env("HOME", trimmed);
        }
    } else {
        // Desktop / Finder: a poisoned parent PYTHONHOME (e.g. `/usr`) breaks Homebrew
        // yt-dlp's venv python ("Failed to import encodings" / stdlib missing).
        cmd.env_remove("PYTHONHOME");
        cmd.env_remove("PYTHONPATH");
    }
    if let Ok(v) = env::var("TUNEBAG_YTDLP_TMPDIR") {
        if !v.trim().is_empty() {
            cmd.env("TMPDIR", v);
        }
    }
    // Finder PATH is thin; prepend Homebrew bins so yt-dlp can find `deno` (EJS) etc.
    let path_add = env::var("TUNEBAG_YTDLP_PATH_ADD").ok();
    cmd.env(
        "PATH",
        crate::host_tools::path_with_host_bins(path_add.as_deref()),
    );
}

fn apply_ytdlp_cookies(cmd: &mut Command, cookies: Option<&YtdlpCookies>, for_youtube: bool) {
    if !for_youtube {
        return;
    }
    let Some(cookies) = cookies else {
        return;
    };
    if let Some(ref path) = cookies.cookiefile {
        cmd.arg("--cookies").arg(path);
    }
    if let Some(ref spec) = cookies.cookies_from_browser {
        cmd.arg("--cookies-from-browser").arg(spec);
    }
}

pub(crate) fn resolve_ytdlp_binary() -> Result<PathBuf, String> {
    if let Ok(path) = env::var("TUNEBAG_YTDLP") {
        let trimmed = path.trim();
        if !trimmed.is_empty() {
            let p = PathBuf::from(trimmed);
            if p.is_file() {
                return Ok(p);
            }
            return Err(format!("TUNEBAG_YTDLP is not a file: {trimmed}"));
        }
    }
    if let Ok(exe) = env::current_exe() {
        if let Some(dir) = exe.parent() {
            let sibling = dir.join(if cfg!(windows) { "yt-dlp.exe" } else { "yt-dlp" });
            if sibling.is_file() {
                return Ok(sibling);
            }
        }
    }
    let name = if cfg!(windows) { "yt-dlp.exe" } else { "yt-dlp" };
    crate::host_tools::find_host_binary(name).ok_or_else(|| {
        "yt-dlp not found (set TUNEBAG_YTDLP, install yt-dlp, or place it in Homebrew / ~/.local/bin)"
            .into()
    })
}

fn is_forbidden(err: &str) -> bool {
    let text = err.to_lowercase();
    text.contains("403") || text.contains("forbidden")
}

pub(crate) fn parse_ytdlp_progress_line(line: &str) -> Option<(u64, Option<u64>)> {
    if line.starts_with("PROGRESS:") {
        let parts: Vec<&str> = line.trim_start_matches("PROGRESS:").split(':').collect();
        if parts.len() >= 2 {
            let downloaded = parts[0].parse().ok()?;
            let total = parts[1].parse().ok();
            return Some((downloaded, total));
        }
    }
    // yt-dlp with --newline emits coarse [download] status lines; byte totals not parsed yet.
    if line.contains("[download]") {
        return Some((0, None));
    }
    None
}

fn clear_dir_files(dir: &Path) -> Result<(), String> {
    for entry in fs::read_dir(dir).map_err(|e| e.to_string())? {
        let entry = entry.map_err(|e| e.to_string())?;
        let path = entry.path();
        if path.is_file() {
            fs::remove_file(&path).map_err(|e| e.to_string())?;
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Write;
    use std::sync::{Mutex, MutexGuard};
    use std::time::Instant;

    static ENV_LOCK: Mutex<()> = Mutex::new(());

    fn lock_env() -> MutexGuard<'static, ()> {
        ENV_LOCK.lock().unwrap_or_else(|p| p.into_inner())
    }

    #[test]
    fn format_strings_youtube_vs_default() {
        assert_eq!(ytdlp_format_strings("https://youtu.be/x").len(), 1);
        assert!(ytdlp_format_strings("https://hearthis.at/u/s").len() >= 2);
    }

    #[test]
    fn build_command_includes_referer_and_format() {
        let bin = PathBuf::from("/usr/bin/yt-dlp");
        let out = PathBuf::from("/tmp/audio.%(ext)s");
        let cmd = build_ytdlp_command(
            &bin,
            "https://www.youtube.com/watch?v=abc",
            "bestaudio/best",
            &out,
            "https://www.youtube.com/",
            true,
            Some(&YtdlpCookies {
                cookiefile: Some("/cookies.txt".into()),
                cookies_from_browser: None,
                user_agent: None,
            }),
        );
        let args: Vec<String> = cmd
            .get_args()
            .map(|a| a.to_string_lossy().into_owned())
            .collect();
        assert!(args.contains(&"--format".into()));
        assert!(args.contains(&"bestaudio/best".into()));
        assert!(args.iter().any(|a| a.starts_with("Referer:")));
        assert!(args.contains(&"--cookies".into()));
        assert!(args.contains(&"/cookies.txt".into()));
        assert!(args.contains(&"--remote-components".into()));
        assert!(!args.contains(&"--quiet".into()));
        assert!(!args.contains(&"--no-progress".into()));
        assert!(args.contains(&"--progress-template".into()));
    }

    #[test]
    fn build_command_adds_js_runtime_when_env_set() {
        env::set_var("TUNEBAG_YTDLP_JS_RUNTIME", "quickjs:/data/libqjs.so");
        let bin = PathBuf::from("/usr/bin/yt-dlp");
        let out = PathBuf::from("/tmp/audio.%(ext)s");
        let cmd = build_ytdlp_command(
            &bin,
            "https://www.youtube.com/watch?v=abc",
            "bestaudio/best",
            &out,
            "https://www.youtube.com/",
            true,
            None,
        );
        let args: Vec<String> = cmd
            .get_args()
            .map(|a| a.to_string_lossy().into_owned())
            .collect();
        assert!(args.contains(&"--js-runtimes".into()));
        assert!(args.contains(&"quickjs:/data/libqjs.so".into()));
        env::remove_var("TUNEBAG_YTDLP_JS_RUNTIME");
    }

    #[test]
    fn build_command_applies_explicit_ua_when_present() {
        env::remove_var("TUNEBAG_YTDLP_USER_AGENT");
        env::remove_var("TUNEBAG_YTDLP_YOUTUBE_EXTRACTOR_ARGS");
        env::remove_var("TUNEBAG_COOKIES_FROM_BROWSER");
        let bin = PathBuf::from("/usr/bin/yt-dlp");
        let out = PathBuf::from("/tmp/audio.%(ext)s");
        let cmd = build_ytdlp_command(
            &bin,
            "https://www.youtube.com/watch?v=abc",
            "bestaudio/best",
            &out,
            "https://www.youtube.com/",
            true,
            Some(&YtdlpCookies {
                cookiefile: Some("/cookies.txt".into()),
                cookies_from_browser: None,
                user_agent: Some(
                    "Mozilla/5.0 (Macintosh; Intel Mac OS X 10.15; rv:133.0) Gecko/20100101 Firefox/133.0"
                        .into(),
                ),
            }),
        );
        let args: Vec<String> = cmd
            .get_args()
            .map(|a| a.to_string_lossy().into_owned())
            .collect();
        assert!(args.contains(&"--user-agent".into()));
        assert!(args.iter().any(|a| a.contains("Firefox/133.0")));
        assert!(!args.contains(&"--extractor-args".into()));
    }

    #[test]
    fn build_command_skips_ua_when_cookies_lack_user_agent() {
        env::remove_var("TUNEBAG_YTDLP_USER_AGENT");
        env::remove_var("TUNEBAG_YTDLP_YOUTUBE_EXTRACTOR_ARGS");
        let bin = PathBuf::from("/usr/bin/yt-dlp");
        let out = PathBuf::from("/tmp/audio.%(ext)s");
        let cmd = build_ytdlp_command(
            &bin,
            "https://www.youtube.com/watch?v=abc",
            "bestaudio/best",
            &out,
            "https://www.youtube.com/",
            true,
            Some(&YtdlpCookies {
                cookiefile: Some("/cookies.txt".into()),
                cookies_from_browser: None,
                user_agent: None,
            }),
        );
        let args: Vec<String> = cmd
            .get_args()
            .map(|a| a.to_string_lossy().into_owned())
            .collect();
        assert!(!args.contains(&"--user-agent".into()));
        assert!(!args.contains(&"--extractor-args".into()));
    }

    #[test]
    fn ytdlp_process_prefixes_python_when_env_set() {
        env::set_var("TUNEBAG_YTDLP_PYTHON", "/data/app/libpython.so");
        env::set_var("TUNEBAG_YTDLP_PYTHONHOME", "/data/app/python/usr");
        let script = PathBuf::from("/data/app/yt-dlp");
        let cmd = ytdlp_process(&script);
        assert_eq!(
            cmd.get_program().to_string_lossy(),
            "/data/app/libpython.so"
        );
        let args: Vec<String> = cmd
            .get_args()
            .map(|a| a.to_string_lossy().into_owned())
            .collect();
        assert_eq!(args.first().map(String::as_str), Some("/data/app/yt-dlp"));
        env::remove_var("TUNEBAG_YTDLP_PYTHON");
        env::remove_var("TUNEBAG_YTDLP_PYTHONHOME");
    }

    #[test]
    fn resolve_binary_from_env() {
        let dir = tempfile::tempdir().unwrap();
        let fake = dir.path().join("yt-dlp");
        let mut f = fs::File::create(&fake).unwrap();
        f.write_all(b"#!/bin/sh\n").unwrap();
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let mut perms = fs::metadata(&fake).unwrap().permissions();
            perms.set_mode(0o755);
            fs::set_permissions(&fake, perms).unwrap();
        }
        env::set_var("TUNEBAG_YTDLP", fake.to_str().unwrap());
        let resolved = resolve_ytdlp_binary().unwrap();
        assert_eq!(resolved, fake);
        env::remove_var("TUNEBAG_YTDLP");
    }

    /// Finder / IDE launches sometimes set `PYTHONHOME=/usr`, which breaks Homebrew yt-dlp.
    #[cfg(unix)]
    #[test]
    fn brew_ytdlp_survives_poisoned_pythonhome() {
        let Some(bin) = crate::host_tools::find_host_binary("yt-dlp") else {
            return;
        };
        let shebang = fs::read_to_string(&bin).unwrap_or_default();
        if !shebang.contains("Cellar/yt-dlp") && !shebang.contains("homebrew") {
            return;
        }
        env::set_var("PYTHONHOME", "/usr");
        let mut cmd = ytdlp_process(&bin);
        cmd.arg("--version");
        let out = cmd.output().expect("spawn yt-dlp");
        env::remove_var("PYTHONHOME");
        assert!(
            out.status.success(),
            "yt-dlp --version failed under PYTHONHOME=/usr\nstdout={}\nstderr={}",
            String::from_utf8_lossy(&out.stdout),
            String::from_utf8_lossy(&out.stderr)
        );
    }

    #[test]
    fn progress_template_parse() {
        assert_eq!(
            parse_ytdlp_progress_line("PROGRESS:1024:4096"),
            Some((1024, Some(4096)))
        );
    }

    /// Fake yt-dlp that sleeps with no progress must die on cancel heartbeat.
    #[cfg(unix)]
    #[test]
    fn cancel_kills_silent_ytdlp_within_one_second() {
        let _env = lock_env();
        let dir = tempfile::tempdir().unwrap();
        let fake = dir.path().join("yt-dlp");
        {
            let mut f = fs::File::create(&fake).unwrap();
            f.write_all(b"#!/bin/sh\nsleep 30\n").unwrap();
            use std::os::unix::fs::PermissionsExt;
            let mut perms = fs::metadata(&fake).unwrap().permissions();
            perms.set_mode(0o755);
            fs::set_permissions(&fake, perms).unwrap();
        }
        env::set_var("TUNEBAG_YTDLP", fake.to_str().unwrap());
        env::remove_var("TUNEBAG_YTDLP_PYTHON");

        let cancel_after = Instant::now() + Duration::from_millis(100);
        let started = Instant::now();
        let mut progress = |_: u64, _: Option<u64>| Instant::now() < cancel_after;
        let mut cb: Option<&mut dyn FnMut(u64, Option<u64>) -> bool> = Some(&mut progress);
        let err = fetch_via_ytdlp("https://example.com/track", None, &mut cb).unwrap_err();
        env::remove_var("TUNEBAG_YTDLP");
        assert_eq!(err, CANCELLED);
        assert!(
            started.elapsed() < Duration::from_secs(1),
            "silent yt-dlp must cancel via heartbeat, took {:?}",
            started.elapsed()
        );
    }

    /// Fake yt-dlp that emits PROGRESS on stdout must still honor cancel.
    #[cfg(unix)]
    #[test]
    fn cancel_honors_stdout_progress_lines() {
        let _env = lock_env();
        let dir = tempfile::tempdir().unwrap();
        let fake = dir.path().join("yt-dlp");
        {
            let mut f = fs::File::create(&fake).unwrap();
            f.write_all(
                b"#!/bin/sh\n\
                  echo 'PROGRESS:10:100'\n\
                  sleep 0.2\n\
                  echo 'PROGRESS:50:100'\n\
                  sleep 30\n",
            )
            .unwrap();
            use std::os::unix::fs::PermissionsExt;
            let mut perms = fs::metadata(&fake).unwrap().permissions();
            perms.set_mode(0o755);
            fs::set_permissions(&fake, perms).unwrap();
        }
        env::set_var("TUNEBAG_YTDLP", fake.to_str().unwrap());
        env::remove_var("TUNEBAG_YTDLP_PYTHON");

        let mut saw_progress = false;
        let mut progress = |downloaded: u64, _: Option<u64>| {
            if downloaded > 0 {
                saw_progress = true;
                return false; // cancel once we see bytes
            }
            true
        };
        let mut cb: Option<&mut dyn FnMut(u64, Option<u64>) -> bool> = Some(&mut progress);
        let started = Instant::now();
        let err = fetch_via_ytdlp("https://example.com/track", None, &mut cb).unwrap_err();
        env::remove_var("TUNEBAG_YTDLP");
        assert_eq!(err, CANCELLED);
        assert!(saw_progress, "expected PROGRESS lines on stdout");
        assert!(
            started.elapsed() < Duration::from_secs(1),
            "progress cancel took {:?}",
            started.elapsed()
        );
    }
}