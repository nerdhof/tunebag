//! Artist URL normalize helpers and host routing (port of `source/artist_urls.py`).

use super::models::Platform;
use super::SourceError;

const YOUTUBE_HOSTS: [&str; 4] = ["youtube.com", "m.youtube.com", "music.youtube.com", "youtu.be"];
const YOUTUBE_CHANNEL_TABS: [&str; 8] = [
    "", "releases", "videos", "playlists", "featured", "about", "streams", "shorts",
];

/// Minimal `urllib.parse.urlparse` (scheme, netloc, path, query).
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub(crate) struct UrlParts {
    pub scheme: String,
    pub netloc: String,
    pub path: String,
    pub query: String,
}

pub(crate) fn urlparse(url: &str) -> UrlParts {
    let mut rest = url;
    let mut scheme = String::new();
    if let Some(colon) = rest.find(':') {
        let candidate = &rest[..colon];
        let mut chars = candidate.chars();
        let valid = chars.next().is_some_and(|c| c.is_ascii_alphabetic())
            && chars.all(|c| c.is_ascii_alphanumeric() || matches!(c, '+' | '-' | '.'));
        if valid {
            scheme = candidate.to_ascii_lowercase();
            rest = &rest[colon + 1..];
        }
    }
    let mut netloc = String::new();
    if let Some(after) = rest.strip_prefix("//") {
        let end = after.find(['/', '?', '#']).unwrap_or(after.len());
        netloc = after[..end].to_string();
        rest = &after[end..];
    }
    if let Some(hash) = rest.find('#') {
        rest = &rest[..hash];
    }
    let (path, query) = match rest.find('?') {
        Some(q) => (&rest[..q], &rest[q + 1..]),
        None => (rest, ""),
    };
    UrlParts {
        scheme,
        netloc,
        path: path.to_string(),
        query: query.to_string(),
    }
}

/// Values for `key` in a query string (`parse_qs`, no percent-decoding of keys).
pub(crate) fn query_values<'a>(query: &'a str, key: &str) -> Vec<&'a str> {
    query
        .split('&')
        .filter_map(|pair| {
            let (k, v) = pair.split_once('=')?;
            (k == key && !v.is_empty()).then_some(v)
        })
        .collect()
}

pub(crate) fn host_without_www(netloc: &str) -> String {
    let lower = netloc.to_lowercase();
    lower.strip_prefix("www.").unwrap_or(&lower).to_string()
}

/// Canonical `/music` URL for artist root or `/music`; else `None`.
pub fn bandcamp_normalize_artist_url(url: &str) -> Option<String> {
    let parsed = urlparse(url.trim());
    let host = host_without_www(&parsed.netloc);
    if !host.ends_with(".bandcamp.com") || host == "bandcamp.com" {
        return None;
    }
    let path = parsed.path.trim_end_matches('/').to_lowercase();
    if !path.is_empty() && path != "/music" {
        return None;
    }
    let scheme = if parsed.scheme.is_empty() {
        "https"
    } else {
        parsed.scheme.as_str()
    };
    Some(format!("{scheme}://{host}/music"))
}

/// Canonical www.youtube.com …/releases URL for channel forms; else `None`.
pub fn youtube_normalize_artist_url(url: &str) -> Option<String> {
    youtube_artist_releases_url(url).ok()
}

/// Normalize channel forms to the releases tab; reject deep links.
pub fn youtube_artist_releases_url(artist_url: &str) -> Result<String, SourceError> {
    let parsed = urlparse(artist_url.trim());
    let host = host_without_www(&parsed.netloc);
    if !YOUTUBE_HOSTS.contains(&host.as_str()) && !host.ends_with(".youtube.com") {
        return Err(SourceError(format!("not a YouTube URL: {artist_url}")));
    }

    let path = if parsed.path.is_empty() {
        "/"
    } else {
        parsed.path.as_str()
    };
    let path_lower = path.to_lowercase();
    let has_list = !query_values(&parsed.query, "list").is_empty();

    if host == "youtu.be" || path_lower.starts_with("/watch") {
        return Err(SourceError(format!(
            "YouTube watch URLs are not supported; \
             add the artist channel (e.g. https://www.youtube.com/@HANDLE) \
             instead of {artist_url}"
        )));
    }
    if path_lower.starts_with("/playlist") || (has_list && !youtube_is_channel_path(&path_lower)) {
        return Err(SourceError(format!(
            "YouTube playlist URLs are not supported; \
             add the artist channel (e.g. https://www.youtube.com/@HANDLE) \
             instead of {artist_url}"
        )));
    }
    if path_lower.starts_with("/browse") {
        return Err(SourceError(format!(
            "YouTube Music album/browse URLs are not supported; \
             add the artist channel (e.g. https://www.youtube.com/@HANDLE) \
             instead of {artist_url}"
        )));
    }

    match youtube_channel_path(path) {
        Some(channel_path) => Ok(format!("https://www.youtube.com{channel_path}/releases")),
        None => Err(SourceError(format!(
            "YouTube artist URL must be a channel \
             (@handle, /channel/UC…, /c/…, or /user/…); \
             got {artist_url}"
        ))),
    }
}

pub fn youtube_is_channel_path(path_lower: &str) -> bool {
    ["/@", "/channel/", "/c/", "/user/"]
        .iter()
        .any(|p| path_lower.starts_with(p))
}

/// Return `/@handle` or `/channel/UC…` (no tab); `None` if not a channel form.
pub fn youtube_channel_path(path: &str) -> Option<String> {
    let parts: Vec<&str> = path.split('/').filter(|p| !p.is_empty()).collect();
    let head = *parts.first()?;
    let tab_ok = |idx: usize| {
        let tab = parts.get(idx).map(|t| t.to_lowercase()).unwrap_or_default();
        YOUTUBE_CHANNEL_TABS.contains(&tab.as_str())
    };
    if head.starts_with('@') {
        return tab_ok(1).then(|| format!("/{head}"));
    }
    if head == "channel" && parts.len() >= 2 {
        return tab_ok(2).then(|| format!("/channel/{}", parts[1]));
    }
    if (head == "c" || head == "user") && parts.len() >= 2 {
        return tab_ok(2).then(|| format!("/{head}/{}", parts[1]));
    }
    None
}

pub fn youtube_channel_id_from_url(url: &str) -> Option<String> {
    let parsed = urlparse(url.trim());
    let parts: Vec<&str> = parsed.path.split('/').filter(|p| !p.is_empty()).collect();
    if parts.len() >= 2 && parts[0].eq_ignore_ascii_case("channel") && parts[1].starts_with("UC") {
        return Some(parts[1].to_string());
    }
    None
}

/// Map a media/artist URL host to an ingest [`Platform`], or `None` if unsupported.
pub fn platform_for_url(url: &str) -> Option<Platform> {
    let host = host_without_www(&urlparse(url).netloc);
    if host.contains("soundcloud.com") {
        return Some(Platform::SoundCloud);
    }
    if host.contains("hearthis.at") {
        return Some(Platform::HearthisAt);
    }
    if host.contains("bandcamp.com") {
        return Some(Platform::Bandcamp);
    }
    if host.contains("youtube.com") || host == "youtu.be" {
        return Some(Platform::YouTube);
    }
    None
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn bandcamp_normalize() {
        let n = bandcamp_normalize_artist_url;
        assert_eq!(n("https://foo.bandcamp.com"), Some("https://foo.bandcamp.com/music".into()));
        assert_eq!(n("https://foo.bandcamp.com/"), Some("https://foo.bandcamp.com/music".into()));
        assert_eq!(n("https://www.Foo.bandcamp.com/Music/"), Some("https://foo.bandcamp.com/music".into()));
        assert_eq!(n("  http://foo.bandcamp.com/music "), Some("http://foo.bandcamp.com/music".into()));
        assert_eq!(n("https://foo.bandcamp.com/album/x"), None);
        assert_eq!(n("https://bandcamp.com/"), None);
        assert_eq!(n("https://example.com/music"), None);
        assert_eq!(n("foo.bandcamp.com"), None);
    }

    #[test]
    fn youtube_releases_url_channel_forms() {
        let n = |u: &str| youtube_normalize_artist_url(u);
        let want = |p: &str| Some(format!("https://www.youtube.com{p}/releases"));
        assert_eq!(n("https://www.youtube.com/@Handle"), want("/@Handle"));
        assert_eq!(n("https://youtube.com/@Handle/videos"), want("/@Handle"));
        assert_eq!(n("https://music.youtube.com/channel/UCabc"), want("/channel/UCabc"));
        assert_eq!(n("https://www.youtube.com/channel/UCabc/releases"), want("/channel/UCabc"));
        assert_eq!(n("https://www.youtube.com/c/Name/"), want("/c/Name"));
        assert_eq!(n("https://www.youtube.com/user/Name/about"), want("/user/Name"));
        // channel path wins over a stray list param
        assert_eq!(n("https://www.youtube.com/@Handle?list=OLAKx"), want("/@Handle"));
    }

    #[test]
    fn youtube_rejects_deep_links() {
        for url in [
            "https://youtu.be/abc",
            "https://www.youtube.com/watch?v=abc",
            "https://www.youtube.com/playlist?list=OLAK5uy",
            "https://www.youtube.com/foo?list=OLAK5uy",
            "https://music.youtube.com/browse/MPREb_x",
            "https://www.youtube.com/@Handle/unknowntab",
            "https://www.youtube.com/",
            "https://example.com/@Handle",
        ] {
            assert!(youtube_artist_releases_url(url).is_err(), "{url}");
            assert_eq!(youtube_normalize_artist_url(url), None);
        }
    }

    #[test]
    fn youtube_channel_helpers() {
        assert_eq!(youtube_channel_path("/@a/releases"), Some("/@a".into()));
        assert_eq!(youtube_channel_path("/channel/UC1/foo"), None);
        assert_eq!(youtube_channel_path("/"), None);
        assert_eq!(
            youtube_channel_id_from_url("https://www.youtube.com/channel/UC123/releases"),
            Some("UC123".into())
        );
        assert_eq!(youtube_channel_id_from_url("https://www.youtube.com/@a"), None);
        assert_eq!(youtube_channel_id_from_url("https://www.youtube.com/channel/XX1"), None);
    }

    #[test]
    fn platform_routing() {
        assert_eq!(platform_for_url("https://soundcloud.com/a"), Some(Platform::SoundCloud));
        assert_eq!(platform_for_url("https://www.hearthis.at/a/"), Some(Platform::HearthisAt));
        assert_eq!(platform_for_url("https://a.bandcamp.com/music"), Some(Platform::Bandcamp));
        assert_eq!(platform_for_url("https://music.youtube.com/channel/UC1"), Some(Platform::YouTube));
        assert_eq!(platform_for_url("https://youtu.be/x"), Some(Platform::YouTube));
        assert_eq!(platform_for_url("https://example.com/"), None);
    }

    #[test]
    fn urlparse_basics() {
        let p = urlparse("HTTPS://Foo.com:8080/a/b?x=1#frag");
        assert_eq!(p.scheme, "https");
        assert_eq!(p.netloc, "Foo.com:8080");
        assert_eq!(p.path, "/a/b");
        assert_eq!(p.query, "x=1");
        let p = urlparse("foo.com/x");
        assert_eq!(p.netloc, "");
        assert_eq!(p.path, "foo.com/x");
    }
}
