//! Netscape cookie normalize/hash, env extract, YT probe, and `origin_cookies_set` emit.

use std::fs;
use std::io::Write;
use std::path::Path;
use std::process::Stdio;
use std::sync::Mutex;

use serde_json::json;
use sha2::{Digest, Sha256};

use crate::event::EventType;
use crate::journal::Journal;
use crate::projection::CatalogState;

use super::hosts::{
    browser_label_from_env, ytdlp_cookies_from_env, YtdlpCookies,
};
use super::ytdlp;

/// Stable public YouTube probe (Me at the zoo).
pub const YOUTUBE_COOKIE_PROBE_URL: &str = "https://www.youtube.com/watch?v=jNQXAC9IVRw";

pub fn normalize_netscape(raw: &str) -> String {
    let unified = raw.replace("\r\n", "\n").trim().to_string();
    let mut lines: Vec<&str> = unified.split('\n').collect();
    while lines.last().is_some_and(|l| l.trim().is_empty()) {
        lines.pop();
    }
    if lines.is_empty() {
        return String::new();
    }
    // Keep comment/header lines in encounter order; sort cookie rows so dump
    // order alone cannot change the content hash.
    let mut comments: Vec<&str> = Vec::new();
    let mut cookies: Vec<&str> = Vec::new();
    for line in lines {
        let t = line.trim();
        if t.is_empty() {
            continue;
        }
        if t.starts_with('#') {
            comments.push(t);
        } else {
            cookies.push(t);
        }
    }
    cookies.sort_unstable();
    comments
        .into_iter()
        .chain(cookies)
        .collect::<Vec<_>>()
        .join("\n")
}

pub fn hash_netscape(normalized: &str) -> String {
    let mut hasher = Sha256::new();
    hasher.update(normalized.as_bytes());
    format!("{:x}", hasher.finalize())
}

/// True when normalized Netscape text has at least one non-comment `youtube.com` row.
pub fn netscape_has_youtube_host(normalized: &str) -> bool {
    normalized.lines().any(|line| {
        let t = line.trim();
        !t.is_empty()
            && !t.starts_with('#')
            && t.to_ascii_lowercase().contains("youtube.com")
    })
}

const NETSCAPE_HEADER: &str = "# Netscape HTTP Cookie File\n";

/// Extract normalized Netscape body and content hash from env cookie settings.
pub fn extract_netscape_from_env() -> Result<(String, String), String> {
    let cookies = ytdlp_cookies_from_env()?;
    let Some(cookies) = cookies.filter(|c| c.configured()) else {
        return Err("no cookie env".into());
    };
    if let Some(path) = cookies.cookiefile {
        let raw = fs::read_to_string(&path).map_err(|e| e.to_string())?;
        let normalized = normalize_netscape(&raw);
        if normalized.is_empty() {
            return Err("empty cookie file".into());
        }
        return Ok((normalized.clone(), hash_netscape(&normalized)));
    }
    let spec = cookies.cookies_from_browser.ok_or("missing browser spec")?;
    let binary = ytdlp::resolve_ytdlp_binary()?;
    // yt-dlp rejects a zero-byte --cookies path ("does not look like a Netscape file").
    let mut tmp = tempfile::NamedTempFile::new().map_err(|e| e.to_string())?;
    tmp.write_all(NETSCAPE_HEADER.as_bytes())
        .map_err(|e| e.to_string())?;
    tmp.flush().map_err(|e| e.to_string())?;
    let cookie_path = tmp.path().to_path_buf();
    let referer = "https://www.youtube.com/";
    let mut cmd = ytdlp::ytdlp_process(&binary);
    cmd.arg("--quiet")
        .arg("--no-warnings")
        .arg("--skip-download")
        .arg("--cookies-from-browser")
        .arg(&spec)
        .arg("--cookies")
        .arg(&cookie_path)
        .arg("--add-header")
        .arg(format!("Referer:{referer}"))
        .arg("--remote-components")
        .arg("ejs:github");
    if let Ok(runtime) = std::env::var("TUNEBAG_YTDLP_JS_RUNTIME") {
        let trimmed = runtime.trim();
        if !trimmed.is_empty() {
            cmd.arg("--js-runtimes").arg(trimmed);
        }
    }
    cmd.arg(YOUTUBE_COOKIE_PROBE_URL);
    cmd.stdout(Stdio::null()).stderr(Stdio::null());
    let _status = cmd.status().map_err(|e| e.to_string())?;
    // Browser dump often writes cookies even when the probe URL fails (no formats /
    // bot interstitial). Prefer a youtube.com row over exit status.
    let raw = fs::read_to_string(&cookie_path).map_err(|e| e.to_string())?;
    let normalized = normalize_netscape(&raw);
    if !netscape_has_youtube_host(&normalized) {
        return Err("browser cookie extract failed (no youtube.com cookies)".into());
    }
    Ok((normalized.clone(), hash_netscape(&normalized)))
}

/// Write `normalized` to a temp file and run [`probe_youtube_cookies`].
pub fn probe_netscape_normalized(normalized: &str) -> Result<(), String> {
    if normalized.is_empty() {
        return Err("empty cookies".into());
    }
    let tmp = write_temp_cookiefile(normalized)?;
    probe_youtube_cookies(tmp.path())
}

/// Cheap YouTube access check via yt-dlp `--skip-download` and a cookie file.
pub fn probe_youtube_cookies(cookiefile: &Path) -> Result<(), String> {
    let binary = ytdlp::resolve_ytdlp_binary()?;
    let referer = "https://www.youtube.com/";
    let mut cmd = ytdlp::ytdlp_process(&binary);
    cmd.arg("--quiet")
        .arg("--no-warnings")
        .arg("--skip-download")
        .arg("--cookies")
        .arg(cookiefile)
        .arg("--add-header")
        .arg(format!("Referer:{referer}"))
        .arg("--remote-components")
        .arg("ejs:github");
    if let Ok(runtime) = std::env::var("TUNEBAG_YTDLP_JS_RUNTIME") {
        let trimmed = runtime.trim();
        if !trimmed.is_empty() {
            cmd.arg("--js-runtimes").arg(trimmed);
        }
    }
    cmd.arg(YOUTUBE_COOKIE_PROBE_URL);
    cmd.stdout(Stdio::null()).stderr(Stdio::piped());
    let output = cmd.output().map_err(|e| e.to_string())?;
    if output.status.success() {
        return Ok(());
    }
    let stderr = String::from_utf8_lossy(&output.stderr).into_owned();
    Err(if stderr.is_empty() {
        "youtube cookie probe failed".into()
    } else {
        stderr
    })
}

/// Append `origin_cookies_set` when this hash is not already in the projected pool
/// (or upgrading an entry that lacked an *explicit* `user_agent` from
/// `TUNEBAG_YTDLP_USER_AGENT`).
pub fn maybe_emit_origin_cookies(
    journal: &Mutex<Journal>,
    netscape_normalized: &str,
    hash: &str,
) -> Result<bool, String> {
    if netscape_normalized.is_empty() || hash.is_empty() {
        return Err("empty netscape or hash".into());
    }
    let browser = browser_label_from_env();
    // Opt-in UA for mesh peers — do not guess Firefox/Chrome strings onto the Event.
    let user_agent = std::env::var("TUNEBAG_YTDLP_USER_AGENT")
        .ok()
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty());
    let mut journal = journal.lock().map_err(|_| "journal lock poisoned".to_string())?;
    if let Some(existing) = journal.state().origin_cookie_pool.get(hash) {
        let has_ua = existing
            .user_agent
            .as_ref()
            .is_some_and(|s| !s.trim().is_empty());
        if has_ua {
            return Ok(false);
        }
        // Same hash without UA: only re-emit when we now have an explicit UA to attach.
        if user_agent.is_none() {
            return Ok(false);
        }
    }
    let mut payload = json!({
        "hash": hash,
        "netscape": netscape_normalized,
        "kind": "youtube",
    });
    let obj = payload.as_object_mut().expect("object");
    if let Some(browser) = browser {
        obj.insert("browser".into(), json!(browser));
    }
    if let Some(user_agent) = user_agent {
        obj.insert("user_agent".into(), json!(user_agent));
    }
    journal
        .append_local(EventType::OriginCookiesSet, payload)
        .map_err(|e| e.to_string())?;
    Ok(true)
}

/// Newest `author_time` first, then hash ascending (deterministic tie-break).
pub fn pooled_cookies_from_state(state: &CatalogState) -> Vec<super::PooledCookie> {
    let mut entries: Vec<(String, &crate::projection::OriginCookieEntry)> =
        state.origin_cookie_pool.iter().map(|(h, e)| (h.clone(), e)).collect();
    entries.sort_by(|(h1, e1), (h2, e2)| {
        e2.author_time
            .cmp(&e1.author_time)
            .then_with(|| h1.cmp(h2))
    });
    entries
        .into_iter()
        .map(|(hash, e)| super::PooledCookie {
            hash,
            netscape: e.netscape.clone(),
            browser: e.browser.clone(),
            user_agent: e.user_agent.clone(),
        })
        .collect()
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum CookieAttemptKind {
    Env,
    Pool(usize),
}

/// Order of cookie sources for a YouTube yt-dlp attempt (unit-test seam).
pub fn youtube_cookie_attempt_order(
    env: Option<&YtdlpCookies>,
    pool_len: usize,
) -> Vec<CookieAttemptKind> {
    let mut order = Vec::new();
    if env.is_some_and(|c| c.configured()) {
        order.push(CookieAttemptKind::Env);
    }
    for i in 0..pool_len {
        order.push(CookieAttemptKind::Pool(i));
    }
    order
}

/// Write normalized Netscape cookies to a temp file for yt-dlp `--cookies`.
pub(crate) fn write_temp_cookiefile(netscape_normalized: &str) -> Result<tempfile::NamedTempFile, String> {
    let mut tmp = tempfile::NamedTempFile::new().map_err(|e| e.to_string())?;
    tmp.write_all(netscape_normalized.as_bytes())
        .map_err(|e| e.to_string())?;
    tmp.flush().map_err(|e| e.to_string())?;
    Ok(tmp)
}

pub(crate) fn ytdlp_cookies_from_netscape_file(path: &Path) -> YtdlpCookies {
    YtdlpCookies {
        cookiefile: Some(path.to_string_lossy().into_owned()),
        cookies_from_browser: None,
        user_agent: None,
    }
}

/// Netscape body after a successful env-backed download (best effort).
///
/// Cookiefile: always reread (yt-dlp may have rewritten it). Browser: skip the
/// re-dump when `pool_seeded` — dumps are nondeterministic and would append a
/// new `origin_cookies_set` after every download; startup probe already emits
/// when local cookies work. When the pool is empty, extract once as fallback.
pub(crate) fn netscape_after_env_success(
    env: &YtdlpCookies,
    pool_seeded: bool,
) -> Option<String> {
    if let Some(ref path) = env.cookiefile {
        let raw = fs::read_to_string(path).ok()?;
        let n = normalize_netscape(&raw);
        return (!n.is_empty()).then_some(n);
    }
    if pool_seeded {
        return None;
    }
    extract_netscape_from_env().ok().map(|(n, _)| n)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::{Arc, Mutex};

    use crate::journal::Journal;

    #[test]
    fn normalize_netscape_trims_and_unifies_newlines() {
        let raw = "  # netscape\r\n.youtube.com\tTRUE\t/\tFALSE\t0\tSID\tx\r\n\r\n";
        let n = normalize_netscape(raw);
        assert!(!n.starts_with(' '));
        assert!(!n.contains("\r\n"));
        assert!(!n.ends_with('\n'));
        assert!(n.contains("SID"));
    }

    #[test]
    fn normalize_netscape_sorts_cookie_rows() {
        let a = normalize_netscape(
            "# Netscape HTTP Cookie File\n.youtube.com\tTRUE\t/\tFALSE\t0\tb\t2\n.youtube.com\tTRUE\t/\tFALSE\t0\ta\t1\n",
        );
        let b = normalize_netscape(
            "# Netscape HTTP Cookie File\n.youtube.com\tTRUE\t/\tFALSE\t0\ta\t1\n.youtube.com\tTRUE\t/\tFALSE\t0\tb\t2\n",
        );
        assert_eq!(a, b);
        assert_eq!(hash_netscape(&a), hash_netscape(&b));
        assert!(a.find("\ta\t1").unwrap() < a.find("\tb\t2").unwrap());
    }

    #[test]
    fn hash_netscape_stable() {
        let a = normalize_netscape("# comment\n.youtube.com\tTRUE\t/\tFALSE\t0\ta\tb\n");
        let b = normalize_netscape("# comment\n.youtube.com\tTRUE\t/\tFALSE\t0\ta\tb\n\n\n");
        assert_eq!(a, b);
        assert_eq!(hash_netscape(&a), hash_netscape(&b));
        assert_eq!(hash_netscape(&a).len(), 64);
    }

    #[test]
    fn netscape_after_env_success_skips_browser_redump_when_pool_seeded() {
        let env = YtdlpCookies {
            cookiefile: None,
            cookies_from_browser: Some("firefox".into()),
            user_agent: None,
        };
        assert_eq!(netscape_after_env_success(&env, true), None);
    }

    #[test]
    fn netscape_after_env_success_reads_cookiefile_even_when_pool_seeded() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("cookies.txt");
        fs::write(
            &path,
            "# Netscape HTTP Cookie File\n.youtube.com\tTRUE\t/\tFALSE\t0\tSID\tx\n",
        )
        .unwrap();
        let env = YtdlpCookies {
            cookiefile: Some(path.to_string_lossy().into_owned()),
            cookies_from_browser: None,
            user_agent: None,
        };
        let body = netscape_after_env_success(&env, true).expect("cookiefile body");
        assert!(body.contains("SID"));
        assert_eq!(body, normalize_netscape(&body));
    }

    #[test]
    fn youtube_cookie_attempt_order_env_then_pool() {
        let env = YtdlpCookies {
            cookiefile: Some("/tmp/c".into()),
            cookies_from_browser: None,
            user_agent: None,
        };
        assert_eq!(
            youtube_cookie_attempt_order(Some(&env), 2),
            vec![
                CookieAttemptKind::Env,
                CookieAttemptKind::Pool(0),
                CookieAttemptKind::Pool(1),
            ]
        );
        assert_eq!(
            youtube_cookie_attempt_order(None, 1),
            vec![CookieAttemptKind::Pool(0)]
        );
    }

    #[test]
    fn netscape_has_youtube_host_detects_rows() {
        assert!(!netscape_has_youtube_host("# Netscape HTTP Cookie File\n"));
        assert!(!netscape_has_youtube_host(
            "gitlab.example\tFALSE\t/\tFALSE\t0\ta\tb\n",
        ));
        assert!(netscape_has_youtube_host(
            "# Netscape HTTP Cookie File\n.youtube.com\tTRUE\t/\tTRUE\t0\tSID\tx\n",
        ));
    }

    #[test]
    fn maybe_emit_skips_when_hash_in_pool_with_user_agent() {
        let dir = tempfile::tempdir().unwrap();
        crate::bag::open_or_bootstrap("emit", dir.path()).unwrap();
        let journal = Arc::new(Mutex::new(
            Journal::open(dir.path(), "emit").expect("journal"),
        ));
        let hash = "deadbeef".repeat(8);
        let body = "#\n.youtube.com\tTRUE\t/\tFALSE\t0\tx\ty\n";
        let normalized = normalize_netscape(body);
        {
            let mut j = journal.lock().unwrap();
            j.append_local(
                EventType::OriginCookiesSet,
                json!({
                    "hash": hash,
                    "netscape": body,
                    "kind": "youtube",
                    "browser": "firefox",
                    "user_agent": "Mozilla/5.0 Firefox/133.0",
                }),
            )
            .unwrap();
        }
        assert!(!maybe_emit_origin_cookies(&journal, &normalized, &hash).unwrap());
    }

    #[test]
    fn maybe_emit_skips_same_hash_without_explicit_ua_env() {
        let dir = tempfile::tempdir().unwrap();
        crate::bag::open_or_bootstrap("emit-ua", dir.path()).unwrap();
        let journal = Arc::new(Mutex::new(
            Journal::open(dir.path(), "emit-ua").expect("journal"),
        ));
        let hash = "cafebabe".repeat(8);
        let body = "#\n.youtube.com\tTRUE\t/\tFALSE\t0\tx\ty\n";
        let normalized = normalize_netscape(body);
        {
            let mut j = journal.lock().unwrap();
            j.append_local(
                EventType::OriginCookiesSet,
                json!({ "hash": hash, "netscape": body, "kind": "youtube" }),
            )
            .unwrap();
        }
        std::env::remove_var("TUNEBAG_YTDLP_USER_AGENT");
        assert!(!maybe_emit_origin_cookies(&journal, &normalized, &hash).unwrap());
    }

    #[test]
    fn maybe_emit_upgrades_when_explicit_ua_env_set() {
        let dir = tempfile::tempdir().unwrap();
        crate::bag::open_or_bootstrap("emit-ua2", dir.path()).unwrap();
        let journal = Arc::new(Mutex::new(
            Journal::open(dir.path(), "emit-ua2").expect("journal"),
        ));
        let hash = "beefcafe".repeat(8);
        let body = "#\n.youtube.com\tTRUE\t/\tFALSE\t0\tx\ty\n";
        let normalized = normalize_netscape(body);
        {
            let mut j = journal.lock().unwrap();
            j.append_local(
                EventType::OriginCookiesSet,
                json!({ "hash": hash, "netscape": body, "kind": "youtube" }),
            )
            .unwrap();
        }
        std::env::set_var(
            "TUNEBAG_YTDLP_USER_AGENT",
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10.15; rv:133.0) Gecko/20100101 Firefox/133.0",
        );
        assert!(maybe_emit_origin_cookies(&journal, &normalized, &hash).unwrap());
        std::env::remove_var("TUNEBAG_YTDLP_USER_AGENT");
    }
}