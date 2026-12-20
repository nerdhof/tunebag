use std::env;
use std::sync::Mutex;

#[derive(Clone, Debug, Default)]
pub struct YtdlpCookies {
    pub cookiefile: Option<String>,
    pub cookies_from_browser: Option<String>,
    /// Prefer this UA when set (mesh pool / explicit). Else env / browser guess.
    pub user_agent: Option<String>,
}

impl YtdlpCookies {
    pub fn configured(&self) -> bool {
        self.cookiefile.is_some() || self.cookies_from_browser.is_some()
    }
}

/// Session override from Shell `setOriginCookies` (beats process env while set).
static COOKIE_OVERRIDE: Mutex<Option<YtdlpCookies>> = Mutex::new(None);

/// Replace or clear the session cookie override (`None` = fall back to env).
pub fn set_ytdlp_cookies_override(cookies: Option<YtdlpCookies>) {
    if let Ok(mut slot) = COOKIE_OVERRIDE.lock() {
        *slot = cookies;
    }
}

/// Current session override (clone), if any.
pub fn ytdlp_cookies_override() -> Option<YtdlpCookies> {
    COOKIE_OVERRIDE
        .lock()
        .ok()
        .and_then(|g| g.clone())
        .filter(|c| c.configured())
}

/// Process-env cookies only (ignores session override).
pub fn ytdlp_cookies_from_process_env() -> Result<Option<YtdlpCookies>, String> {
    let file = env::var("TUNEBAG_COOKIES")
        .ok()
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty());
    let browser = env::var("TUNEBAG_COOKIES_FROM_BROWSER")
        .ok()
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty());
    // Only stamp an explicit UA (env). Family guesses stay available for emit/helpers
    // but are not forced onto every local yt-dlp invoke.
    let user_agent = env::var("TUNEBAG_YTDLP_USER_AGENT")
        .ok()
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty());
    match (file, browser) {
        (Some(_), Some(_)) => Err(
            "set TUNEBAG_COOKIES or TUNEBAG_COOKIES_FROM_BROWSER, not both".into(),
        ),
        (Some(path), None) => Ok(Some(YtdlpCookies {
            cookiefile: Some(path),
            cookies_from_browser: None,
            user_agent,
        })),
        (None, Some(spec)) => Ok(Some(YtdlpCookies {
            cookiefile: None,
            cookies_from_browser: Some(spec),
            user_agent,
        })),
        (None, None) => Ok(None),
    }
}

/// Load yt-dlp cookie options: session override first, else `TUNEBAG_COOKIES*`.
pub fn ytdlp_cookies_from_env() -> Result<Option<YtdlpCookies>, String> {
    if let Some(over) = ytdlp_cookies_override() {
        return Ok(Some(over));
    }
    ytdlp_cookies_from_process_env()
}

/// Desktop Firefox UA — optional align helper when `TUNEBAG_YTDLP_USER_AGENT` is unset.
#[allow(dead_code)] // kept for opt-in cookie↔UA experiments / tests
pub const FIREFOX_DESKTOP_UA: &str = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10.15; rv:133.0) \
Gecko/20100101 Firefox/133.0";
#[allow(dead_code)]
pub const CHROME_DESKTOP_UA: &str = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) \
AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36";

/// Prefer `TUNEBAG_YTDLP_USER_AGENT`, else a browser-family guess (not applied by default).
#[allow(dead_code)]
pub fn cookie_user_agent_for_emit(browser_spec: Option<&str>) -> String {
    if let Ok(ua) = env::var("TUNEBAG_YTDLP_USER_AGENT") {
        let trimmed = ua.trim();
        if !trimmed.is_empty() {
            return trimmed.to_string();
        }
    }
    user_agent_for_browser_spec(browser_spec.unwrap_or(""))
}

#[allow(dead_code)]
pub fn user_agent_for_browser_spec(browser_spec: &str) -> String {
    let browser = browser_spec.to_ascii_lowercase();
    if browser.contains("chrome")
        || browser.contains("chromium")
        || browser.contains("brave")
        || browser.contains("edge")
    {
        return CHROME_DESKTOP_UA.to_string();
    }
    FIREFOX_DESKTOP_UA.to_string()
}

/// Browser family label for the Event (`firefox`, `chrome`, …).
pub fn browser_label_from_env() -> Option<String> {
    let spec = env::var("TUNEBAG_COOKIES_FROM_BROWSER")
        .ok()
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty())?;
    let lower = spec.to_ascii_lowercase();
    let label = if lower.starts_with("chrome") || lower.contains("chromium") {
        "chrome"
    } else if lower.starts_with("brave") {
        "brave"
    } else if lower.starts_with("edge") {
        "edge"
    } else if lower.starts_with("firefox") || lower.starts_with("ff") {
        "firefox"
    } else {
        // Keep raw browser token (before optional profile path).
        spec.split(':').next().unwrap_or("firefox")
    };
    Some(label.to_string())
}

pub fn permalink_referer(source_url: &str) -> String {
    if let Ok(parsed) = url::parse(source_url) {
        if let Some(host) = parsed.host_str() {
            let scheme = parsed.scheme();
            if !scheme.is_empty() {
                return format!("{scheme}://{host}/");
            }
        }
    }
    "https://hearthis.at/".to_string()
}

pub fn is_hearthis(source_url: &str) -> bool {
    host_lower(source_url)
        .map(|h| h == "hearthis.at" || h.ends_with(".hearthis.at"))
        .unwrap_or(false)
}

pub fn is_bandcamp_track(source_url: &str) -> bool {
    let Ok(parsed) = url::parse(source_url) else {
        return false;
    };
    let host = parsed.host_str().unwrap_or("").to_lowercase();
    if !host.contains("bandcamp.com") {
        return false;
    }
    parsed.path().to_lowercase().contains("/track/")
}

pub fn is_youtube(source_url: &str) -> bool {
    match host_lower(source_url) {
        Some(h) => h.contains("youtube.com") || h == "youtu.be",
        None => false,
    }
}

pub fn youtube_auth_challenge(message: &str) -> bool {
    let text = message.to_lowercase();
    const MARKERS: &[&str] = &[
        "sign in",
        "login required",
        "confirm you're not a bot",
        "confirm you’re not a bot",
        "cookies are needed",
        "use --cookies",
        "cookie file",
        "blocked anonymous",
        "anonymous access",
    ];
    MARKERS.iter().any(|m| text.contains(m))
}

pub fn youtube_anonymous_blocked_error(
    source_url: &str,
    original: &str,
    cookies: Option<&YtdlpCookies>,
) -> String {
    let hint = match cookies.filter(|c| c.configured()) {
        Some(_) => "cookies were configured but YouTube still blocked access",
        None => {
            "pass tunebag serve --cookies FILE or \
             --cookies-from-browser BROWSER \
             (Shell: TUNEBAG_COOKIES / TUNEBAG_COOKIES_FROM_BROWSER) \
             when anonymous access is blocked"
        }
    };
    format!(
        "YouTube blocked anonymous access for {source_url}; {hint}. Original error: {original}"
    )
}

fn host_lower(source_url: &str) -> Option<String> {
    url::parse(source_url)
        .ok()
        .and_then(|u| u.host_str().map(|h| h.to_lowercase()))
}

pub(crate) mod url {
    pub fn parse(s: &str) -> Result<Parsed, ()> {
        // Minimal parser: scheme://host/path — enough for permalink hosts.
        let (scheme, rest) = s.split_once("://").ok_or(())?;
        let path_start = rest.find('/').unwrap_or(rest.len());
        let authority = &rest[..path_start];
        let path = &rest[path_start..];
        let host = authority
            .split('@')
            .next_back()
            .unwrap_or(authority)
            .split(':')
            .next()
            .unwrap_or(authority);
        if host.is_empty() {
            return Err(());
        }
        Ok(Parsed {
            scheme: scheme.to_string(),
            host: host.to_string(),
            path: path.to_string(),
        })
    }

    pub struct Parsed {
        scheme: String,
        host: String,
        path: String,
    }

    impl Parsed {
        pub fn host_str(&self) -> Option<&str> {
            Some(&self.host)
        }
        pub fn scheme(&self) -> &str {
            &self.scheme
        }
        pub fn path(&self) -> &str {
            &self.path
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn hearthis_host() {
        assert!(is_hearthis("https://user.hearthis.at/foo/bar/"));
        assert!(is_hearthis("https://hearthis.at/u/s"));
        assert!(!is_hearthis("https://bandcamp.com/track/x"));
    }

    #[test]
    fn bandcamp_track_path() {
        assert!(is_bandcamp_track(
            "https://artist.bandcamp.com/track/some-track"
        ));
        assert!(!is_bandcamp_track("https://artist.bandcamp.com/album/x"));
    }

    #[test]
    fn youtube_hosts() {
        assert!(is_youtube("https://www.youtube.com/watch?v=x"));
        assert!(is_youtube("https://youtu.be/x"));
        assert!(!is_youtube("https://vimeo.com/1"));
    }

    #[test]
    fn youtube_auth_markers() {
        assert!(youtube_auth_challenge("Please sign in to confirm"));
        assert!(!youtube_auth_challenge("HTTP 404"));
    }

    #[test]
    fn permalink_referer_builds_origin() {
        assert_eq!(
            permalink_referer("https://foo.bandcamp.com/track/x"),
            "https://foo.bandcamp.com/"
        );
    }

    #[test]
    fn browser_family_ua_helpers_for_optional_align() {
        assert!(user_agent_for_browser_spec("firefox").contains("Firefox/"));
        assert!(user_agent_for_browser_spec("chrome").contains("Chrome/"));
        assert_eq!(
            cookie_user_agent_for_emit(Some("brave")),
            CHROME_DESKTOP_UA
        );
    }
}