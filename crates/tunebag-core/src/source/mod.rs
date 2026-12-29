//! Platform sources: list own uploads (artist ingest). Port of `tunebag.source`.
//!
//! Listing only — audio bytes stay in `origin_download`. Tests inject [`FakeSource`];
//! production uses [`CompositeSource`] (SoundCloud + hearthis + Bandcamp + YouTube).

use std::fmt;

use serde_json::Value;

use crate::origin_download::http_client::{search_agent, shared_agent};
use crate::origin_download::YtdlpCookies;

mod artist_urls;
mod bandcamp;
mod fake;
mod hearthis;
mod models;
mod soundcloud;
mod youtube;

pub use artist_urls::{
    bandcamp_normalize_artist_url, platform_for_url, youtube_artist_releases_url,
    youtube_channel_id_from_url, youtube_channel_path, youtube_is_channel_path,
    youtube_normalize_artist_url,
};
pub use bandcamp::BandcampSource;
pub use fake::FakeSource;
pub use hearthis::HearthisSource;
pub use models::{
    optional_release_year, optional_size_bytes, rank_artist_search_hits, release_from_upload,
    ArtistListing, ArtistSearchHit, NewRelease, NewReleaseTrack, Platform, Track, Upload,
    DEFAULT_MIN_DURATION_SECONDS,
};
pub use soundcloud::SoundCloudSource;
pub use youtube::YouTubeSource;

/// Listing / HTTP failure. Callers map to `CoreError::Refused`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SourceError(pub String);

impl fmt::Display for SourceError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(&self.0)
    }
}

impl std::error::Error for SourceError {}

impl From<String> for SourceError {
    fn from(s: String) -> Self {
        SourceError(s)
    }
}

impl From<&str> for SourceError {
    fn from(s: &str) -> Self {
        SourceError(s.to_string())
    }
}

pub trait Source: Send + Sync {
    fn list_uploads(&self, artist_url: &str) -> Result<ArtistListing, SourceError>;

    /// Platform artist name search. Default: no hits (listing-only fakes / stubs).
    fn search_artists(
        &self,
        _query: &str,
        _limit: usize,
    ) -> Result<Vec<ArtistSearchHit>, SourceError> {
        Ok(vec![])
    }

    /// Search selected platforms (empty = all). Default filters [`search_artists`] hits.
    fn search_artists_on(
        &self,
        platforms: &[Platform],
        query: &str,
        limit: usize,
    ) -> Result<Vec<ArtistSearchHit>, SourceError> {
        let hits = self.search_artists(query, limit)?;
        if platforms.is_empty() {
            return Ok(hits);
        }
        Ok(hits
            .into_iter()
            .filter(|h| platforms.contains(&h.platform))
            .take(limit)
            .collect())
    }
}

/// Dispatch `list_uploads` by artist URL host.
pub struct CompositeSource {
    soundcloud: Box<dyn Source>,
    hearthis: Box<dyn Source>,
    bandcamp: Box<dyn Source>,
    youtube: Box<dyn Source>,
}

impl CompositeSource {
    pub fn new(cookies: Option<YtdlpCookies>) -> Self {
        CompositeSource {
            soundcloud: Box::new(SoundCloudSource::new(None)),
            hearthis: Box::new(HearthisSource::new()),
            bandcamp: Box::new(BandcampSource::new()),
            youtube: Box::new(YouTubeSource::new(cookies)),
        }
    }

    pub fn with_soundcloud(mut self, source: Box<dyn Source>) -> Self {
        self.soundcloud = source;
        self
    }

    pub fn with_hearthis(mut self, source: Box<dyn Source>) -> Self {
        self.hearthis = source;
        self
    }

    pub fn with_bandcamp(mut self, source: Box<dyn Source>) -> Self {
        self.bandcamp = source;
        self
    }

    pub fn with_youtube(mut self, source: Box<dyn Source>) -> Self {
        self.youtube = source;
        self
    }

    fn for_url(&self, url: &str) -> Result<&dyn Source, SourceError> {
        match platform_for_url(url) {
            Some(Platform::SoundCloud) => Ok(self.soundcloud.as_ref()),
            Some(Platform::HearthisAt) => Ok(self.hearthis.as_ref()),
            Some(Platform::Bandcamp) => Ok(self.bandcamp.as_ref()),
            Some(Platform::YouTube) => Ok(self.youtube.as_ref()),
            None => {
                let host = artist_urls::host_without_www(&artist_urls::urlparse(url).netloc);
                Err(SourceError(format!(
                    "unsupported artist URL host {host:?}; \
                     use soundcloud.com, hearthis.at, *.bandcamp.com, \
                     youtube.com, or music.youtube.com"
                )))
            }
        }
    }
}

impl Source for CompositeSource {
    fn list_uploads(&self, artist_url: &str) -> Result<ArtistListing, SourceError> {
        self.for_url(artist_url)?.list_uploads(artist_url)
    }

    fn search_artists(
        &self,
        query: &str,
        limit: usize,
    ) -> Result<Vec<ArtistSearchHit>, SourceError> {
        self.search_artists_on(Platform::ALL.as_slice(), query, limit)
    }

    fn search_artists_on(
        &self,
        platforms: &[Platform],
        query: &str,
        limit: usize,
    ) -> Result<Vec<ArtistSearchHit>, SourceError> {
        // Fan-out: empty platforms → all four. One failure does not abort others.
        let selected: Vec<Platform> = if platforms.is_empty() {
            Platform::ALL.to_vec()
        } else {
            platforms.to_vec()
        };
        let mut hits = Vec::new();
        for platform in selected {
            let src: &dyn Source = match platform {
                Platform::SoundCloud => self.soundcloud.as_ref(),
                Platform::HearthisAt => self.hearthis.as_ref(),
                Platform::Bandcamp => self.bandcamp.as_ref(),
                Platform::YouTube => self.youtube.as_ref(),
            };
            match src.search_artists(query, limit) {
                Ok(chunk) => hits.extend(chunk.into_iter().take(limit)),
                Err(e) => warn(&format!(
                    "artist search failed on {}: {}",
                    platform.as_str(),
                    e.0
                )),
            }
        }
        // Merge is platform-order; re-rank so best name matches surface first.
        rank_artist_search_hits(query, &mut hits, limit);
        Ok(hits)
    }
}

pub fn default_source(cookies: Option<YtdlpCookies>) -> CompositeSource {
    CompositeSource::new(cookies)
}

// ---------------------------------------------------------------------------
// Shared HTTP / logging helpers for platform adapters
// ---------------------------------------------------------------------------

fn http_error(url: &str, err: ureq::Error) -> SourceError {
    match err {
        ureq::Error::Status(code, _) => SourceError(format!("HTTP {code} for {url}")),
        ureq::Error::Transport(t) => SourceError(format!("request failed for {url}: {t}")),
    }
}

pub(crate) fn http_get(url: &str, query: &[(&str, &str)]) -> Result<ureq::Response, SourceError> {
    let mut req = shared_agent().get(url);
    for (k, v) in query {
        req = req.query(k, v);
    }
    req.call().map_err(|e| http_error(url, e))
}

pub(crate) fn http_get_json(url: &str, query: &[(&str, &str)]) -> Result<Value, SourceError> {
    http_get(url, query)?
        .into_json::<Value>()
        .map_err(|e| SourceError(format!("invalid JSON from {url}: {e}")))
}

pub(crate) fn http_get_text(url: &str, query: &[(&str, &str)]) -> Result<String, SourceError> {
    http_get(url, query)?
        .into_string()
        .map_err(|e| SourceError(format!("failed reading {url}: {e}")))
}

/// GET JSON with the short search timeout (Discover).
pub(crate) fn http_search_get_json(
    url: &str,
    query: &[(&str, &str)],
) -> Result<Value, SourceError> {
    let mut req = search_agent().get(url);
    for (k, v) in query {
        req = req.query(k, v);
    }
    req.call()
        .map_err(|e| http_error(url, e))?
        .into_json::<Value>()
        .map_err(|e| SourceError(format!("invalid JSON from {url}: {e}")))
}

/// POST JSON with the short search timeout (Bandcamp autocomplete / YTM search).
pub(crate) fn http_search_post_json(url: &str, body: Value) -> Result<Value, SourceError> {
    search_agent()
        .post(url)
        .set("User-Agent", "Mozilla/5.0")
        .set("Content-Type", "application/json")
        .send_json(body)
        .map_err(|e| http_error(url, e))?
        .into_json::<Value>()
        .map_err(|e| SourceError(format!("invalid JSON from {url}: {e}")))
}

/// Non-fatal skip notice (Python `logger.warning`).
pub(crate) fn warn(message: &str) {
    eprintln!("tunebag-core source: {message}");
}

#[cfg(test)]
mod tests {
    use super::*;

    struct Tagged(&'static str);
    impl Source for Tagged {
        fn list_uploads(&self, _artist_url: &str) -> Result<ArtistListing, SourceError> {
            Ok(ArtistListing {
                platform: Platform::SoundCloud,
                platform_id: self.0.into(),
                name: self.0.into(),
                url: String::new(),
                image_url: None,
                uploads: vec![],
            })
        }
    }

    #[test]
    fn composite_routes_by_host() {
        let c = CompositeSource::new(None)
            .with_soundcloud(Box::new(Tagged("sc")))
            .with_hearthis(Box::new(Tagged("ht")))
            .with_bandcamp(Box::new(Tagged("bc")))
            .with_youtube(Box::new(Tagged("yt")));
        let id = |u: &str| c.list_uploads(u).unwrap().platform_id;
        assert_eq!(id("https://soundcloud.com/a"), "sc");
        assert_eq!(id("https://hearthis.at/a/"), "ht");
        assert_eq!(id("https://a.bandcamp.com/music"), "bc");
        assert_eq!(id("https://www.youtube.com/@a"), "yt");
        let err = c.list_uploads("https://example.com/a").unwrap_err();
        assert!(err.0.contains("unsupported artist URL host"));
    }

    fn search_hit(platform: Platform, id: &str, name: &str) -> ArtistSearchHit {
        ArtistSearchHit {
            platform,
            platform_id: id.into(),
            name: name.into(),
            url: format!("https://example.com/{id}"),
            image_url: None,
            description: None,
            followers: None,
            track_count: None,
        }
    }

    #[test]
    fn composite_search_ranks_by_name_not_platform_order() {
        let mut sc = FakeSource::new();
        sc.add_search_hit(
            "ping",
            search_hit(Platform::SoundCloud, "sc-weak", "Ambient Ping Night"),
        );
        sc.add_search_hit(
            "ping",
            search_hit(Platform::SoundCloud, "sc-exact", "Pingipung"),
        );
        let mut ht = FakeSource::new();
        ht.add_search_hit(
            "ping",
            search_hit(Platform::HearthisAt, "ht-exact", "Pingipung"),
        );
        let c = CompositeSource::new(None)
            .with_soundcloud(Box::new(sc))
            .with_hearthis(Box::new(ht))
            .with_bandcamp(Box::new(FakeSource::new()))
            .with_youtube(Box::new(FakeSource::new()));
        let hits = c
            .search_artists_on(
                &[Platform::SoundCloud, Platform::HearthisAt],
                "Pingipung",
                10,
            )
            .unwrap();
        assert_eq!(
            hits
                .iter()
                .map(|h| h.platform_id.as_str())
                .collect::<Vec<_>>(),
            ["sc-exact", "ht-exact", "sc-weak"]
        );
    }
}
