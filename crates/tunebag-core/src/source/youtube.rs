//! YouTube / YouTube Music album listing (port of `source/youtube.py::list_uploads`).
//!
//! Releases tab (OLAK playlists) via `yt-dlp -J --flat-playlist`; Topic / Music-only
//! channels without a releases tab fall back to YouTube Music InnerTube browse.
//! Release years prefer Music album-card subtitle text when yt-dlp listing dates are
//! absent (flat OLAK extracts rarely carry `upload_date` / `release_year`).

use std::collections::{HashMap, HashSet};

use serde_json::{json, Value};

use super::artist_urls::{
    query_values, urlparse, youtube_artist_releases_url, youtube_channel_id_from_url,
    youtube_channel_path,
};
use super::models::{
    field, optional_release_year, py_int, py_int_via_float, py_str, truthy, ArtistListing,
    ArtistSearchHit, Platform, Track, Upload,
};
use super::{warn, Source, SourceError};
use crate::origin_download::http_client::shared_agent;
use crate::origin_download::{
    extract_flat_info, youtube_anonymous_blocked_error, youtube_auth_challenge, YtdlpCookies,
};

/// Public WEB_REMIX key used by YouTube Music web (same as ytmusicapi).
const YTM_API_KEY: &str = "AIzaSyC9XL3ZjWTdXmuXJs7zMwGVxWQ70Q5v-mM";

/// InnerTube `params` for Artists-only search (same encoding as ytmusicapi).
///
/// Unfiltered search often puts the best artist match only in a Top Result
/// `musicCardShelfRenderer`, not a list-item row — so Discover would miss it.
const YTM_SEARCH_FILTER_ARTISTS: &str = "EgWKAQIgAWoKEAMQBBAJEAoQBQ==";

type Extractor = Box<dyn Fn(&str) -> Result<Value, String> + Send + Sync>;
type MusicBrowse = Box<dyn Fn(&str) -> Result<Value, SourceError> + Send + Sync>;
type MusicSearch = Box<dyn Fn(&str) -> Result<Value, SourceError> + Send + Sync>;

pub struct YouTubeSource {
    cookies: Option<YtdlpCookies>,
    extract_info: Option<Extractor>,
    browse_music_artist: Option<MusicBrowse>,
    search_music: Option<MusicSearch>,
}

impl YouTubeSource {
    pub fn new(cookies: Option<YtdlpCookies>) -> Self {
        YouTubeSource {
            cookies,
            extract_info: None,
            browse_music_artist: None,
            search_music: None,
        }
    }

    /// Replace the yt-dlp extractor (tests).
    pub fn with_extractor(
        mut self,
        f: impl Fn(&str) -> Result<Value, String> + Send + Sync + 'static,
    ) -> Self {
        self.extract_info = Some(Box::new(f));
        self
    }

    /// Replace the Music InnerTube browse call (tests).
    pub fn with_music_browse(
        mut self,
        f: impl Fn(&str) -> Result<Value, SourceError> + Send + Sync + 'static,
    ) -> Self {
        self.browse_music_artist = Some(Box::new(f));
        self
    }

    /// Replace the Music InnerTube search call (tests).
    pub fn with_music_search(
        mut self,
        f: impl Fn(&str) -> Result<Value, SourceError> + Send + Sync + 'static,
    ) -> Self {
        self.search_music = Some(Box::new(f));
        self
    }

    fn search_music(&self, query: &str) -> Result<Value, SourceError> {
        if let Some(f) = &self.search_music {
            return f(query);
        }
        music_search_artists(query)
    }

    fn extract(&self, url: &str) -> Result<Value, String> {
        if let Some(f) = &self.extract_info {
            return f(url);
        }
        extract_info(url, self.cookies.as_ref())
    }

    fn browse_music(&self, channel_id: &str) -> Result<Value, SourceError> {
        if let Some(f) = &self.browse_music_artist {
            return f(channel_id);
        }
        music_browse_artist(channel_id)
    }

    fn list_uploads_from_music_browse(
        &self,
        artist_url: &str,
        releases_url: &str,
    ) -> Result<ArtistListing, SourceError> {
        let channel_id = youtube_channel_id_from_url(artist_url)
            .or_else(|| self.resolve_channel_id(artist_url))
            .ok_or_else(|| {
                SourceError(format!(
                    "YouTube channel has no releases tab and channel id could not be \
                     resolved for Music browse fallback: {artist_url}"
                ))
            })?;
        let browse = self.browse_music(&channel_id)?;
        let name = music_artist_name(&browse).unwrap_or_else(|| channel_id.clone());
        let image_url = music_artist_image(&browse);
        let cards = music_album_cards(&browse);
        let olak_ids: Vec<String> = cards.iter().map(|c| c.olak_id.clone()).collect();
        let years = music_year_index(&cards);
        Ok(self.listing_from_olak_ids(
            &olak_ids,
            &channel_id,
            name,
            releases_url,
            &years,
            image_url,
        ))
    }

    fn music_years_best_effort(&self, channel_id: &str) -> MusicYearIndex {
        match self.browse_music(channel_id) {
            Ok(browse) => music_year_index(&music_album_cards(&browse)),
            Err(err) => {
                warn(&format!(
                    "youtube Music browse year enrich failed for {channel_id}: {err}"
                ));
                MusicYearIndex::default()
            }
        }
    }

    fn listing_from_olak_ids(
        &self,
        olak_ids: &[String],
        channel_id: &str,
        name: String,
        releases_url: &str,
        years: &MusicYearIndex,
        image_url: Option<String>,
    ) -> ArtistListing {
        let mut uploads = Vec::new();
        let mut seen = HashSet::new();
        for olak_id in olak_ids {
            if !seen.insert(olak_id.as_str()) {
                continue;
            }
            let album_url = format!("https://www.youtube.com/playlist?list={olak_id}");
            match self.list_album(olak_id, &album_url) {
                Ok(Some(mut upload)) => {
                    apply_music_release_year(&mut upload, olak_id, years);
                    uploads.push(upload);
                }
                Ok(None) => {}
                Err(err) => warn(&format!("youtube album skipped {album_url}: {err}")),
            }
        }
        ArtistListing {
            platform: Platform::YouTube,
            platform_id: channel_id.to_string(),
            name,
            url: releases_url.to_string(),
            image_url,
            uploads,
        }
    }

    fn list_album(&self, olak_id: &str, album_url: &str) -> Result<Option<Upload>, SourceError> {
        let info = self.extract(album_url).map_err(SourceError)?;
        Ok(upload_from_playlist_info(&info, olak_id, album_url))
    }

    /// Resolve UC… via channel-root extract when the paste URL has no /channel/ id.
    fn resolve_channel_id(&self, artist_url: &str) -> Option<String> {
        let parsed = urlparse(artist_url.trim());
        let path = if parsed.path.is_empty() { "/" } else { &parsed.path };
        let channel_path = youtube_channel_path(path)?;
        let root_url = format!("https://www.youtube.com{channel_path}");
        match self.extract(&root_url) {
            Ok(info) => channel_id_from_info(&info),
            Err(err) => {
                warn(&format!("youtube channel id resolve failed for {root_url}: {err}"));
                None
            }
        }
    }

    /// Best-effort Music browse per hit: bio, subscribers, album-card count, vanity URL.
    fn enrich_search_bios(&self, hits: &mut [ArtistSearchHit]) {
        if hits.is_empty() {
            return;
        }
        let enrichments: Vec<Option<SearchBrowseEnrichment>> = std::thread::scope(|scope| {
            let mut handles = Vec::with_capacity(hits.len());
            for hit in hits.iter() {
                let channel_id = hit.platform_id.as_str();
                handles.push(scope.spawn(move || match self.browse_music(channel_id) {
                    Ok(browse) => Some(SearchBrowseEnrichment {
                        description: music_artist_description(&browse),
                        followers: music_artist_subscribers(&browse),
                        track_count: {
                            let n = music_album_cards(&browse).len() as i64;
                            (n > 0).then_some(n)
                        },
                        url: music_artist_vanity_url(&browse),
                    }),
                    Err(err) => {
                        warn(&format!(
                            "youtube Music browse bio enrich failed for {channel_id}: {err}"
                        ));
                        None
                    }
                }));
            }
            handles
                .into_iter()
                .map(|h| h.join().unwrap_or(None))
                .collect()
        });
        for (hit, enrich) in hits.iter_mut().zip(enrichments) {
            if let Some(e) = enrich {
                if hit.description.is_none() {
                    hit.description = e.description;
                }
                if hit.followers.is_none() {
                    hit.followers = e.followers;
                }
                if hit.track_count.is_none() {
                    hit.track_count = e.track_count;
                }
                // Prefer Music vanity (@handle) over /channel/UC… Topic ids.
                if let Some(url) = e.url {
                    hit.url = url;
                }
            }
        }
    }
}

struct SearchBrowseEnrichment {
    description: Option<String>,
    followers: Option<i64>,
    track_count: Option<i64>,
    url: Option<String>,
}

impl Source for YouTubeSource {
    fn search_artists(
        &self,
        query: &str,
        limit: usize,
    ) -> Result<Vec<ArtistSearchHit>, SourceError> {
        let q = query.trim();
        if q.is_empty() || limit == 0 {
            return Ok(vec![]);
        }
        let payload = self.search_music(q)?;
        let mut hits = parse_music_search_artist_hits(&payload, limit);
        // Search rows only carry listener blurbs — pull real About/bio via browse.
        self.enrich_search_bios(&mut hits);
        Ok(hits)
    }

    fn list_uploads(&self, artist_url: &str) -> Result<ArtistListing, SourceError> {
        let releases_url = youtube_artist_releases_url(artist_url)?;
        let info = match self.extract(&releases_url) {
            Ok(info) => info,
            Err(err) => {
                if !missing_releases_tab(&err) {
                    return Err(SourceError(err));
                }
                return self.list_uploads_from_music_browse(artist_url, &releases_url);
            }
        };
        let channel_id = channel_id_from_info(&info).ok_or_else(|| {
            SourceError(format!("YouTube releases page missing channel id: {releases_url}"))
        })?;
        let name = ["channel", "uploader", "title"]
            .iter()
            .map(|k| field(&info, k))
            .find(|v| truthy(v))
            .map(py_str)
            .unwrap_or_else(|| channel_id.clone());
        let olak_ids: Vec<String> = field(&info, "entries")
            .as_array()
            .map(|entries| entries.iter().filter_map(olak_id_from_entry).collect())
            .unwrap_or_default();
        let years = self.music_years_best_effort(&channel_id);
        let image_url = youtube_info_thumbnails(&info);
        Ok(self.listing_from_olak_ids(
            &olak_ids,
            &channel_id,
            name,
            &releases_url,
            &years,
            image_url,
        ))
    }
}

fn channel_id_from_info(info: &Value) -> Option<String> {
    ["channel_id", "uploader_id", "id"]
        .iter()
        .filter_map(|k| field(info, k).as_str())
        .find(|v| v.starts_with("UC"))
        .map(str::to_string)
}

fn missing_releases_tab(err: &str) -> bool {
    err.to_lowercase().contains("does not have a releases tab")
}

fn strip_topic_suffix(name: &str) -> String {
    match name.strip_suffix(" - Topic") {
        Some(stripped) => {
            let stripped = stripped.trim_end();
            if stripped.is_empty() {
                name.to_string()
            } else {
                stripped.to_string()
            }
        }
        None => name.to_string(),
    }
}

/// yt-dlp extract with YouTube auth-challenge shaping.
fn extract_info(url: &str, cookies: Option<&YtdlpCookies>) -> Result<Value, String> {
    extract_flat_info(url, cookies).map_err(|err| {
        if youtube_auth_challenge(&err) {
            youtube_anonymous_blocked_error(url, &err, cookies)
        } else {
            err
        }
    })
}

fn ytm_client_context() -> Value {
    json!({
        "client": {
            "clientName": "WEB_REMIX",
            "clientVersion": "1.20241118.01.00",
            "hl": "en",
            "gl": "US",
        }
    })
}

/// Browse a YouTube Music artist / Topic channel for album shelves.
fn music_browse_artist(channel_id: &str) -> Result<Value, SourceError> {
    let endpoint = format!(
        "https://music.youtube.com/youtubei/v1/browse?key={YTM_API_KEY}&prettyPrint=false"
    );
    let body = json!({
        "context": ytm_client_context(),
        "browseId": channel_id,
    });
    let fail = |e: &dyn std::fmt::Display| {
        SourceError(format!("YouTube Music browse failed for channel {channel_id}: {e}"))
    };
    let response = shared_agent()
        .post(&endpoint)
        .set("User-Agent", "Mozilla/5.0")
        .set("Origin", "https://music.youtube.com")
        .set("Referer", "https://music.youtube.com/")
        .send_json(body)
        .map_err(|e| fail(&e))?;
    let data: Value = response.into_json().map_err(|e| fail(&e))?;
    if !data.is_object() {
        return Err(SourceError(format!(
            "YouTube Music browse returned no object for {channel_id}"
        )));
    }
    Ok(data)
}

/// Search YouTube Music for artist-shaped rows (`MUSIC_PAGE_TYPE_ARTIST`).
fn music_search_artists(query: &str) -> Result<Value, SourceError> {
    let endpoint = format!(
        "https://music.youtube.com/youtubei/v1/search?key={YTM_API_KEY}&prettyPrint=false"
    );
    let body = json!({
        "context": ytm_client_context(),
        "query": query,
        "params": YTM_SEARCH_FILTER_ARTISTS,
    });
    // Origin/Referer help YTM accept the public WEB_REMIX key.
    let response = {
        use crate::origin_download::http_client::search_agent;
        search_agent()
            .post(&endpoint)
            .set("User-Agent", "Mozilla/5.0")
            .set("Origin", "https://music.youtube.com")
            .set("Referer", "https://music.youtube.com/")
            .set("Content-Type", "application/json")
            .send_json(body)
            .map_err(|e| SourceError(format!("YouTube Music search failed: {e}")))?
    };
    let data: Value = response
        .into_json()
        .map_err(|e| SourceError(format!("YouTube Music search returned invalid JSON: {e}")))?;
    if !data.is_object() {
        return Err(SourceError(
            "YouTube Music search returned no object".into(),
        ));
    }
    Ok(data)
}

fn parse_music_search_artist_hits(payload: &Value, limit: usize) -> Vec<ArtistSearchHit> {
    let mut hits = Vec::new();
    let mut seen = HashSet::new();
    walk_music_search_items(payload, limit, &mut hits, &mut seen);
    hits
}

fn walk_music_search_items(
    node: &Value,
    limit: usize,
    hits: &mut Vec<ArtistSearchHit>,
    seen: &mut HashSet<String>,
) {
    if hits.len() >= limit {
        return;
    }
    match node {
        Value::Object(map) => {
            // Top Result cards carry the primary artist when unfiltered search is used.
            if let Some(renderer) = map.get("musicCardShelfRenderer") {
                if let Some(hit) = music_search_artist_card_hit(renderer) {
                    if seen.insert(hit.platform_id.clone()) {
                        hits.push(hit);
                    }
                }
            }
            if let Some(renderer) = map.get("musicResponsiveListItemRenderer") {
                if let Some(hit) = music_search_artist_hit(renderer) {
                    if seen.insert(hit.platform_id.clone()) {
                        hits.push(hit);
                    }
                }
            }
            for value in map.values() {
                walk_music_search_items(value, limit, hits, seen);
                if hits.len() >= limit {
                    return;
                }
            }
        }
        Value::Array(arr) => {
            for value in arr {
                walk_music_search_items(value, limit, hits, seen);
                if hits.len() >= limit {
                    return;
                }
            }
        }
        _ => {}
    }
}

fn artist_browse_endpoint(browse: &Value) -> Option<&Value> {
    let browse_id = browse.get("browseId")?.as_str()?;
    if !browse_id.starts_with("UC") {
        return None;
    }
    let page_type = browse
        .get("browseEndpointContextSupportedConfigs")
        .and_then(|c| c.get("browseEndpointContextMusicConfig"))
        .and_then(|c| c.get("pageType"))
        .and_then(Value::as_str);
    if page_type != Some("MUSIC_PAGE_TYPE_ARTIST") {
        return None;
    }
    Some(browse)
}

fn music_thumbnail_url(renderer: &Value) -> Option<String> {
    renderer
        .get("thumbnail")
        .and_then(|t| t.get("musicThumbnailRenderer"))
        .and_then(|t| t.get("thumbnail"))
        .and_then(|t| t.get("thumbnails"))
        .and_then(Value::as_array)
        .and_then(|thumbs| thumbs.last())
        .and_then(|t| t.get("url"))
        .and_then(Value::as_str)
        .filter(|s| s.starts_with("http"))
        .map(str::to_string)
}

fn runs_joined_text(runs: &Value) -> Option<String> {
    let arr = runs.as_array()?;
    let text = arr
        .iter()
        .filter_map(|r| r.get("text").and_then(Value::as_str))
        .collect::<Vec<_>>()
        .join("");
    let trimmed = text.trim();
    if trimmed.is_empty() {
        None
    } else {
        Some(trimmed.to_string())
    }
}

/// Top Result card (`musicCardShelfRenderer`) when it targets an artist page.
fn music_search_artist_card_hit(renderer: &Value) -> Option<ArtistSearchHit> {
    let browse = renderer
        .get("onTap")
        .and_then(|t| t.get("browseEndpoint"))
        .or_else(|| {
            renderer
                .get("title")
                .and_then(|t| t.get("runs"))
                .and_then(Value::as_array)
                .and_then(|runs| runs.first())
                .and_then(|r| r.get("navigationEndpoint"))
                .and_then(|n| n.get("browseEndpoint"))
        })?;
    let browse = artist_browse_endpoint(browse)?;
    let browse_id = browse.get("browseId")?.as_str()?.to_string();
    let name = renderer
        .get("title")
        .and_then(|t| t.get("runs"))
        .and_then(Value::as_array)
        .and_then(|runs| runs.first())
        .and_then(|r| r.get("text"))
        .and_then(Value::as_str)
        .map(str::trim)
        .filter(|s| !s.is_empty())?
        .to_string();
    // Subtitle is "Artist • N monthly audience", not About text — bio comes from browse enrich.
    Some(ArtistSearchHit {
        platform: Platform::YouTube,
        platform_id: browse_id.clone(),
        name,
        url: format!("https://www.youtube.com/channel/{browse_id}"),
        image_url: music_thumbnail_url(renderer),
        description: None,
        followers: None,
        track_count: None,
    })
}

/// Only top-level navigationEndpoint with `MUSIC_PAGE_TYPE_ARTIST` (not album menus).
fn music_search_artist_hit(renderer: &Value) -> Option<ArtistSearchHit> {
    let browse = renderer
        .get("navigationEndpoint")
        .and_then(|nav| nav.get("browseEndpoint"))
        .and_then(artist_browse_endpoint)?;
    let browse_id = browse.get("browseId")?.as_str()?.to_string();
    let name = renderer
        .get("flexColumns")
        .and_then(Value::as_array)
        .and_then(|cols| cols.first())
        .and_then(|col| col.get("musicResponsiveListItemFlexColumnRenderer"))
        .and_then(|col| col.get("text"))
        .and_then(|t| t.get("runs"))
        .and_then(Value::as_array)
        .and_then(|runs| runs.first())
        .and_then(|r| r.get("text"))
        .and_then(Value::as_str)
        .map(str::trim)
        .filter(|s| !s.is_empty())?
        .to_string();
    // Flex column 2 is "Artist" / listener blurb, not About — bio comes from browse enrich.
    Some(ArtistSearchHit {
        platform: Platform::YouTube,
        platform_id: browse_id.clone(),
        name,
        url: format!("https://www.youtube.com/channel/{browse_id}"),
        image_url: music_thumbnail_url(renderer),
        description: None,
        followers: None,
        track_count: None,
    })
}

fn music_artist_name(browse: &Value) -> Option<String> {
    let header = field(browse, "header");
    if !header.is_object() {
        return None;
    }
    for key in ["musicImmersiveHeaderRenderer", "musicVisualHeaderRenderer"] {
        let name = field(header, key)
            .get("title")
            .and_then(|t| t.get("runs"))
            .and_then(|r| r.as_array())
            .and_then(|r| r.first())
            .and_then(|first| first.get("text"))
            .and_then(|t| t.as_str())
            .map(str::trim)
            .filter(|t| !t.is_empty());
        if let Some(name) = name {
            return Some(strip_topic_suffix(name));
        }
    }
    None
}

/// Vanity channel URL from Music browse microformat (`music.youtube.com/@Handle`).
///
/// YTM search returns Topic `/channel/UC…` browse ids; Discover should surface the
/// familiar `@handle` when Music exposes it (e.g. Nine Inch Nails → `@NIN`).
fn music_artist_vanity_url(browse: &Value) -> Option<String> {
    let canonical = browse
        .get("microformat")
        .and_then(|m| m.get("microformatDataRenderer"))
        .and_then(|m| m.get("urlCanonical"))
        .and_then(Value::as_str)?;
    let path = urlparse(canonical).path;
    let channel = youtube_channel_path(&path)?;
    if !channel.starts_with("/@") {
        return None;
    }
    Some(format!("https://www.youtube.com{channel}"))
}

/// Channel About / artist bio from Music browse (header or description shelf).
fn music_artist_description(browse: &Value) -> Option<String> {
    let header = field(browse, "header");
    if header.is_object() {
        for key in [
            "musicImmersiveHeaderRenderer",
            "musicVisualHeaderRenderer",
            "musicDetailHeaderRenderer",
        ] {
            if let Some(desc) = field(header, key)
                .get("description")
                .and_then(|t| t.get("runs"))
                .and_then(runs_joined_text)
            {
                return Some(desc);
            }
        }
    }
    find_description_shelf(browse)
}

/// Subscriber count from Music browse header (`subscriberCountText` / long form).
fn music_artist_subscribers(browse: &Value) -> Option<i64> {
    let header = field(browse, "header");
    if !header.is_object() {
        return None;
    }
    for key in [
        "musicImmersiveHeaderRenderer",
        "musicVisualHeaderRenderer",
        "musicDetailHeaderRenderer",
    ] {
        let renderer = field(header, key);
        if !renderer.is_object() {
            continue;
        }
        for button_key in ["subscriptionButton", "subscriptionButton2"] {
            let button = field(renderer, button_key);
            let sbr = field(button, "subscribeButtonRenderer");
            if !sbr.is_object() {
                continue;
            }
            for text_key in [
                "subscriberCountText",
                "longSubscriberCountText",
                "shortSubscriberCountText",
                "subscriberCountWithSubscribeText",
            ] {
                if let Some(text) = field(sbr, text_key)
                    .get("runs")
                    .and_then(runs_joined_text)
                {
                    if let Some(n) = parse_compact_count(&text) {
                        return Some(n);
                    }
                }
            }
        }
    }
    None
}

/// Parse InnerTube / UI compact counts (`1.14M`, `12.4K`, `785`, `1,234`).
fn parse_compact_count(raw: &str) -> Option<i64> {
    let s = raw.trim();
    if s.is_empty() {
        return None;
    }
    // Take the leading number token (strip "subscribers", etc.).
    let token = s
        .split(|c: char| c.is_whitespace() || c == '·' || c == '•')
        .find(|t| t.chars().any(|c| c.is_ascii_digit()))?;
    let cleaned: String = token.chars().filter(|c| *c != ',').collect();
    let (num_part, mult) = match cleaned.chars().last() {
        Some('M' | 'm') => (&cleaned[..cleaned.len() - 1], 1_000_000.0),
        Some('K' | 'k') => (&cleaned[..cleaned.len() - 1], 1_000.0),
        Some('B' | 'b') => (&cleaned[..cleaned.len() - 1], 1_000_000_000.0),
        _ => (cleaned.as_str(), 1.0),
    };
    if num_part.is_empty() {
        return None;
    }
    let n: f64 = num_part.parse().ok()?;
    if !n.is_finite() || n < 0.0 {
        return None;
    }
    Some((n * mult).round() as i64)
}

fn find_description_shelf(node: &Value) -> Option<String> {
    match node {
        Value::Object(map) => {
            if let Some(shelf) = map.get("musicDescriptionShelfRenderer") {
                if let Some(desc) = shelf
                    .get("description")
                    .and_then(|t| t.get("runs"))
                    .and_then(runs_joined_text)
                {
                    return Some(desc);
                }
            }
            for v in map.values() {
                if let Some(desc) = find_description_shelf(v) {
                    return Some(desc);
                }
            }
            None
        }
        Value::Array(arr) => {
            for v in arr {
                if let Some(desc) = find_description_shelf(v) {
                    return Some(desc);
                }
            }
            None
        }
        _ => None,
    }
}

/// Largest http(s) thumb on the Music browse header (best-effort).
fn music_artist_image(browse: &Value) -> Option<String> {
    let header = field(browse, "header");
    if !header.is_object() {
        return None;
    }
    let mut best: Option<(i64, String)> = None;
    for key in ["musicImmersiveHeaderRenderer", "musicVisualHeaderRenderer"] {
        collect_thumb_urls(field(header, key), &mut best);
    }
    best.map(|(_, url)| url)
}

fn youtube_info_thumbnails(info: &Value) -> Option<String> {
    let mut best: Option<(i64, String)> = None;
    collect_thumb_urls(info, &mut best);
    best.map(|(_, url)| url)
}

fn collect_thumb_urls(node: &Value, best: &mut Option<(i64, String)>) {
    match node {
        Value::Object(map) => {
            if let (Some(url), width) = (
                map.get("url").and_then(Value::as_str),
                map.get("width")
                    .and_then(Value::as_i64)
                    .or_else(|| map.get("height").and_then(Value::as_i64))
                    .unwrap_or(0),
            ) {
                if url.starts_with("http") {
                    let better = match best {
                        None => true,
                        Some((w, _)) => width >= *w,
                    };
                    if better {
                        *best = Some((width, url.to_string()));
                    }
                }
            }
            for v in map.values() {
                collect_thumb_urls(v, best);
            }
        }
        Value::Array(arr) => {
            for v in arr {
                collect_thumb_urls(v, best);
            }
        }
        _ => {}
    }
}

/// First `OLAK[0-9A-Za-z_-]+` run in `text`.
fn find_olak(text: &str) -> Option<&str> {
    let start = text.find("OLAK")?;
    let tail = &text[start..];
    let end = tail
        .find(|c: char| !(c.is_ascii_alphanumeric() || c == '_' || c == '-'))
        .unwrap_or(tail.len());
    (end > "OLAK".len()).then(|| &tail[..end])
}

#[derive(Debug, Clone)]
struct MusicAlbumCard {
    olak_id: String,
    title: String,
    year: Option<i64>,
}

#[derive(Debug, Default, Clone)]
struct MusicYearIndex {
    by_olak: HashMap<String, i64>,
    by_title: HashMap<String, i64>,
}

fn runs_first_text(node: &Value, key: &str) -> Option<String> {
    node.get(key)?
        .get("runs")?
        .as_array()?
        .first()?
        .get("text")?
        .as_str()
        .map(str::trim)
        .filter(|t| !t.is_empty())
        .map(str::to_string)
}

fn music_card_year(renderer: &Value) -> Option<i64> {
    let text = runs_first_text(renderer, "subtitle")?;
    optional_release_year(&[&Value::String(text)])
}

/// Ordered unique Music album two-row cards (OLAK id, title, optional subtitle year).
fn music_album_cards(browse: &Value) -> Vec<MusicAlbumCard> {
    fn walk(node: &Value, found: &mut Vec<MusicAlbumCard>, seen: &mut HashSet<String>) {
        match node {
            Value::Object(map) => {
                if let Some(renderer) = map.get("musicTwoRowItemRenderer").filter(|r| r.is_object()) {
                    let blob = renderer.to_string();
                    if blob.contains("MUSIC_PAGE_TYPE_ALBUM") {
                        if let Some(id) = find_olak(&blob) {
                            if seen.insert(id.to_string()) {
                                found.push(MusicAlbumCard {
                                    olak_id: id.to_string(),
                                    title: runs_first_text(renderer, "title").unwrap_or_default(),
                                    year: music_card_year(renderer),
                                });
                            }
                        }
                    }
                }
                for value in map.values() {
                    walk(value, found, seen);
                }
            }
            Value::Array(items) => {
                for item in items {
                    walk(item, found, seen);
                }
            }
            _ => {}
        }
    }
    let mut found = Vec::new();
    walk(browse, &mut found, &mut HashSet::new());
    found
}

fn music_year_index(cards: &[MusicAlbumCard]) -> MusicYearIndex {
    let mut index = MusicYearIndex::default();
    for card in cards {
        let Some(year) = card.year else {
            continue;
        };
        index.by_olak.entry(card.olak_id.clone()).or_insert(year);
        let title = card.title.trim();
        if !title.is_empty() {
            index.by_title.entry(title.to_string()).or_insert(year);
        }
    }
    index
}

fn apply_music_release_year(upload: &mut Upload, olak_id: &str, years: &MusicYearIndex) {
    let music_year = years
        .by_olak
        .get(olak_id)
        .copied()
        .or_else(|| years.by_title.get(upload.title.trim()).copied());
    if let Some(year) = music_year {
        upload.release_year = Some(year);
    }
}

/// `^OLAK[0-9A-Za-z_-]+$`
fn is_olak_id(s: &str) -> bool {
    s.strip_prefix("OLAK").is_some_and(|rest| {
        !rest.is_empty() && rest.chars().all(|c| c.is_ascii_alphanumeric() || c == '_' || c == '-')
    })
}

fn olak_id_from_entry(entry: &Value) -> Option<String> {
    if !entry.is_object() {
        return None;
    }
    for key in ["id", "url", "webpage_url"] {
        let Some(value) = field(entry, key).as_str().filter(|s| !s.is_empty()) else {
            continue;
        };
        if is_olak_id(value) {
            return Some(value.to_string());
        }
        let query = urlparse(value).query;
        for list_id in query_values(&query, "list") {
            if is_olak_id(list_id) {
                return Some(list_id.to_string());
            }
        }
    }
    None
}

fn playlist_index(item: &Value, fallback: i64) -> i64 {
    let mut raw = field(item, "playlist_index");
    if raw.is_null() {
        raw = field(item, "playlist_autonumber");
    }
    if raw.is_null() {
        return fallback;
    }
    py_int(raw).unwrap_or(fallback)
}

fn normalize_thumb_url(url: &str) -> Option<String> {
    let cleaned = url.trim();
    let cleaned = if cleaned.starts_with("//") {
        format!("https:{cleaned}")
    } else {
        cleaned.to_string()
    };
    cleaned.starts_with("http").then_some(cleaned)
}

/// Pick a fetchable cover URL from yt-dlp playlist/video info.
///
/// Prefer the largest non-maxres thumbnail: OLAK `s_p` maxresdefault often
/// 404s while sddefault/hqdefault succeed.
fn cover_url(info: &Value) -> Option<String> {
    // (area, non-maxres flag, url)
    let mut candidates: Vec<(i64, i64, String)> = Vec::new();
    let mut add = |url: &Value, width: i64, height: i64| {
        if let Some(normalized) = url.as_str().and_then(normalize_thumb_url) {
            let flag = if normalized.contains("maxresdefault") { 0 } else { 1 };
            candidates.push((width * height, flag, normalized));
        }
    };
    add(field(info, "thumbnail"), 0, 0);
    if let Some(thumbs) = field(info, "thumbnails").as_array() {
        for item in thumbs.iter().filter(|i| i.is_object()) {
            let dim = |key: &str| {
                let v = field(item, key);
                if truthy(v) {
                    py_int(v).unwrap_or(0)
                } else {
                    0
                }
            };
            add(field(item, "url"), dim("width"), dim("height"));
        }
    }
    if !candidates.is_empty() {
        // Non-maxres first, then largest area; stable like Python's sort(reverse=True).
        candidates.sort_by(|a, b| (b.1, b.0).cmp(&(a.1, a.0)));
        return Some(candidates.swap_remove(0).2);
    }
    field(info, "entries")
        .as_array()?
        .iter()
        .filter(|e| e.is_object())
        .find_map(cover_url)
}

fn track_from_entry(item: &Value) -> Option<Track> {
    let video_id = field(item, "id").as_str().filter(|s| !s.is_empty())?;
    let title = field(item, "title");
    if !truthy(title) {
        return None;
    }
    let duration = field(item, "duration");
    let duration_seconds = if duration.is_null() {
        0
    } else {
        py_int_via_float(duration)?
    };
    Some(Track {
        platform_id: video_id.to_string(),
        title: py_str(title),
        url: format!("https://www.youtube.com/watch?v={video_id}"),
        duration_seconds,
        size_bytes: None,
    })
}

pub(crate) fn upload_from_playlist_info(info: &Value, olak_id: &str, album_url: &str) -> Option<Upload> {
    let title = ["title", "playlist_title"]
        .iter()
        .map(|k| field(info, k))
        .find(|v| truthy(v))
        .map(py_str)?;
    let raw_entries = field(info, "entries").as_array().filter(|a| !a.is_empty())?;
    let mut indexed: Vec<(i64, Track)> = Vec::new();
    for (position, item) in raw_entries.iter().enumerate() {
        if !item.is_object() {
            warn(&format!("youtube track skipped on {album_url}: non-dict entry"));
            continue;
        }
        let Some(track) = track_from_entry(item) else {
            warn(&format!("youtube track skipped on {album_url}: incomplete entry"));
            continue;
        };
        indexed.push((playlist_index(item, position as i64), track));
    }
    if indexed.is_empty() {
        return None;
    }
    indexed.sort_by_key(|(order, _)| *order); // stable
    let tracks: Vec<Track> = indexed.into_iter().map(|(_, t)| t).collect();

    let entry_years: Vec<Value> = raw_entries
        .iter()
        .filter(|i| i.is_object())
        .filter_map(|item| {
            optional_release_year(&[field(item, "upload_date"), field(item, "release_year")])
        })
        .map(Value::from)
        .collect();
    let mut year_inputs: Vec<&Value> = vec![
        field(info, "upload_date"),
        field(info, "release_year"),
        field(info, "release_date"),
    ];
    year_inputs.extend(entry_years.iter());

    Some(Upload {
        platform: Platform::YouTube,
        platform_id: olak_id.to_string(),
        title,
        url: album_url.to_string(),
        duration_seconds: tracks.iter().map(|t| t.duration_seconds).sum(),
        size_bytes: None,
        cover_url: cover_url(info),
        release_year: optional_release_year(&year_inputs),
        tracks,
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::{Arc, Mutex};

    fn album_info(title: &str) -> Value {
        json!({
            "title": title,
            "thumbnails": [
                {"url": "https://i.ytimg.com/vi/x/maxresdefault.jpg", "width": 1200, "height": 1200},
                {"url": "https://i.ytimg.com/vi/x/sddefault.jpg", "width": 640, "height": 480},
                {"url": "https://i.ytimg.com/vi/x/hqdefault.jpg", "width": 480, "height": 360},
            ],
            "entries": [
                {"id": "v2", "title": "Two", "duration": 700.0, "playlist_index": 2, "upload_date": "20190101"},
                {"id": "v1", "title": "One", "duration": 600, "playlist_index": 1},
                {"title": "no id"},
            ],
        })
    }

    #[test]
    fn music_search_keeps_artist_rows_only() {
        let payload = json!({
            "contents": {
                "tabbedSearchResultsRenderer": {
                    "tabs": [{
                        "tabRenderer": {
                            "content": {
                                "sectionListRenderer": {
                                    "contents": [{
                                        "musicShelfRenderer": {
                                            "contents": [
                                                {
                                                    "musicResponsiveListItemRenderer": {
                                                        "flexColumns": [{
                                                            "musicResponsiveListItemFlexColumnRenderer": {
                                                                "text": {"runs": [{"text": "Anadol"}]}
                                                            }
                                                        }],
                                                        "navigationEndpoint": {
                                                            "browseEndpoint": {
                                                                "browseId": "UCqF66EXAG6-nb3MYdTNuqDA",
                                                                "browseEndpointContextSupportedConfigs": {
                                                                    "browseEndpointContextMusicConfig": {
                                                                        "pageType": "MUSIC_PAGE_TYPE_ARTIST"
                                                                    }
                                                                }
                                                            }
                                                        },
                                                        "thumbnail": {
                                                            "musicThumbnailRenderer": {
                                                                "thumbnail": {
                                                                    "thumbnails": [
                                                                        {"url": "https://yt3.ggpht.com/a.jpg"}
                                                                    ]
                                                                }
                                                            }
                                                        }
                                                    }
                                                },
                                                {
                                                    "musicResponsiveListItemRenderer": {
                                                        "flexColumns": [{
                                                            "musicResponsiveListItemFlexColumnRenderer": {
                                                                "text": {"runs": [{"text": "Some Album"}]}
                                                            }
                                                        }],
                                                        "navigationEndpoint": {
                                                            "browseEndpoint": {
                                                                "browseId": "MPREb_album",
                                                                "browseEndpointContextSupportedConfigs": {
                                                                    "browseEndpointContextMusicConfig": {
                                                                        "pageType": "MUSIC_PAGE_TYPE_ALBUM"
                                                                    }
                                                                }
                                                            }
                                                        }
                                                    }
                                                }
                                            ]
                                        }
                                    }]
                                }
                            }
                        }
                    }]
                }
            }
        });
        let hits = parse_music_search_artist_hits(&payload, 10);
        assert_eq!(hits.len(), 1);
        assert_eq!(hits[0].name, "Anadol");
        assert_eq!(hits[0].platform_id, "UCqF66EXAG6-nb3MYdTNuqDA");
        assert_eq!(
            hits[0].url,
            "https://www.youtube.com/channel/UCqF66EXAG6-nb3MYdTNuqDA"
        );
    }

    #[test]
    fn music_search_includes_top_result_artist_card() {
        // Unfiltered YTM search puts "Nine Inch Nails" in a card shelf, not a list row.
        let payload = json!({
            "contents": {
                "tabbedSearchResultsRenderer": {
                    "tabs": [{
                        "tabRenderer": {
                            "content": {
                                "sectionListRenderer": {
                                    "contents": [{
                                        "musicCardShelfRenderer": {
                                            "title": {
                                                "runs": [{
                                                    "text": "Nine Inch Nails",
                                                    "navigationEndpoint": {
                                                        "browseEndpoint": {
                                                            "browseId": "UC8txE2ZyN2Sh8XxH5OkHLSw",
                                                            "browseEndpointContextSupportedConfigs": {
                                                                "browseEndpointContextMusicConfig": {
                                                                    "pageType": "MUSIC_PAGE_TYPE_ARTIST"
                                                                }
                                                            }
                                                        }
                                                    }
                                                }]
                                            },
                                            "subtitle": {
                                                "runs": [
                                                    {"text": "Artist"},
                                                    {"text": " • "},
                                                    {"text": "4.41M monthly audience"}
                                                ]
                                            },
                                            "onTap": {
                                                "browseEndpoint": {
                                                    "browseId": "UC8txE2ZyN2Sh8XxH5OkHLSw",
                                                    "browseEndpointContextSupportedConfigs": {
                                                        "browseEndpointContextMusicConfig": {
                                                            "pageType": "MUSIC_PAGE_TYPE_ARTIST"
                                                        }
                                                    }
                                                }
                                            },
                                            "thumbnail": {
                                                "musicThumbnailRenderer": {
                                                    "thumbnail": {
                                                        "thumbnails": [
                                                            {"url": "https://yt3.ggpht.com/nin.jpg"}
                                                        ]
                                                    }
                                                }
                                            },
                                            "contents": [{
                                                "musicResponsiveListItemRenderer": {
                                                    "flexColumns": [{
                                                        "musicResponsiveListItemFlexColumnRenderer": {
                                                            "text": {"runs": [{"text": "Hurt"}]}
                                                        }
                                                    }],
                                                    "navigationEndpoint": {
                                                        "watchEndpoint": {"videoId": "abc"}
                                                    }
                                                }
                                            }]
                                        }
                                    }, {
                                        "musicShelfRenderer": {
                                            "contents": [{
                                                "musicResponsiveListItemRenderer": {
                                                    "flexColumns": [{
                                                        "musicResponsiveListItemFlexColumnRenderer": {
                                                            "text": {"runs": [{"text": "Trent Reznor"}]}
                                                        }
                                                    }],
                                                    "navigationEndpoint": {
                                                        "browseEndpoint": {
                                                            "browseId": "UCcGXtfKGS9PIfH79sfSXu7Q",
                                                            "browseEndpointContextSupportedConfigs": {
                                                                "browseEndpointContextMusicConfig": {
                                                                    "pageType": "MUSIC_PAGE_TYPE_ARTIST"
                                                                }
                                                            }
                                                        }
                                                    }
                                                }
                                            }]
                                        }
                                    }]
                                }
                            }
                        }
                    }]
                }
            }
        });
        let hits = parse_music_search_artist_hits(&payload, 10);
        assert_eq!(hits.len(), 2);
        assert_eq!(hits[0].name, "Nine Inch Nails");
        assert_eq!(hits[0].platform_id, "UC8txE2ZyN2Sh8XxH5OkHLSw");
        // Search blurbs are not bios — description stays empty until browse enrich.
        assert_eq!(hits[0].description, None);
        assert_eq!(hits[1].name, "Trent Reznor");
        assert_eq!(hits[1].description, None);
    }

    #[test]
    fn music_artist_description_from_header_and_shelf() {
        let header_only = json!({
            "header": {
                "musicImmersiveHeaderRenderer": {
                    "title": {"runs": [{"text": "Trent Reznor"}]},
                    "description": {"runs": [{
                        "text": "Michael Trent Reznor is an American musician."
                    }]}
                }
            }
        });
        assert_eq!(
            music_artist_description(&header_only).as_deref(),
            Some("Michael Trent Reznor is an American musician.")
        );

        let shelf_only = json!({
            "header": {
                "musicImmersiveHeaderRenderer": {
                    "title": {"runs": [{"text": "Trent Reznor"}]}
                }
            },
            "contents": {
                "singleColumnBrowseResultsRenderer": {
                    "tabs": [{
                        "tabRenderer": {
                            "content": {
                                "sectionListRenderer": {
                                    "contents": [{
                                        "musicDescriptionShelfRenderer": {
                                            "description": {"runs": [
                                                {"text": "Founder of Nine Inch Nails."}
                                            ]}
                                        }
                                    }]
                                }
                            }
                        }
                    }]
                }
            }
        });
        assert_eq!(
            music_artist_description(&shelf_only).as_deref(),
            Some("Founder of Nine Inch Nails.")
        );
    }

    #[test]
    fn parse_compact_count_abbreviations() {
        assert_eq!(parse_compact_count("1.14M"), Some(1_140_000));
        assert_eq!(parse_compact_count("12.4K subscribers"), Some(12_400));
        assert_eq!(parse_compact_count("785"), Some(785));
        assert_eq!(parse_compact_count("1,234"), Some(1234));
        assert_eq!(parse_compact_count(""), None);
    }

    #[test]
    fn music_artist_subscribers_from_header() {
        let browse = json!({
            "header": {
                "musicImmersiveHeaderRenderer": {
                    "subscriptionButton": {
                        "subscribeButtonRenderer": {
                            "subscriberCountText": {"runs": [{"text": "1.14M"}]}
                        }
                    }
                }
            },
            "contents": [
                album_card("OLAK5uy_one", "One", "2019"),
                album_card("OLAK5uy_two", "Two", "2020"),
            ]
        });
        assert_eq!(music_artist_subscribers(&browse), Some(1_140_000));
        assert_eq!(music_album_cards(&browse).len(), 2);
    }

    #[test]
    fn music_artist_vanity_url_from_microformat() {
        let with_handle = json!({
            "microformat": {
                "microformatDataRenderer": {
                    "urlCanonical": "https://music.youtube.com/@NIN"
                }
            }
        });
        assert_eq!(
            music_artist_vanity_url(&with_handle).as_deref(),
            Some("https://www.youtube.com/@NIN")
        );
        let channel_only = json!({
            "microformat": {
                "microformatDataRenderer": {
                    "urlCanonical": "https://music.youtube.com/channel/UC8txE2ZyN2Sh8XxH5OkHLSw"
                }
            }
        });
        assert_eq!(music_artist_vanity_url(&channel_only), None);
        assert_eq!(music_artist_vanity_url(&json!({})), None);
    }

    #[test]
    fn search_artists_enriches_description_from_browse() {
        let src = YouTubeSource::new(None)
            .with_music_search(|_| {
                Ok(json!({
                    "contents": {
                        "tabbedSearchResultsRenderer": {
                            "tabs": [{
                                "tabRenderer": {
                                    "content": {
                                        "sectionListRenderer": {
                                            "contents": [{
                                                "musicShelfRenderer": {
                                                    "contents": [{
                                                        "musicResponsiveListItemRenderer": {
                                                            "flexColumns": [{
                                                                "musicResponsiveListItemFlexColumnRenderer": {
                                                                    "text": {"runs": [{"text": "Trent Reznor"}]}
                                                                }
                                                            }],
                                                            "navigationEndpoint": {
                                                                "browseEndpoint": {
                                                                    "browseId": "UCcGXtfKGS9PIfH79sfSXu7Q",
                                                                    "browseEndpointContextSupportedConfigs": {
                                                                        "browseEndpointContextMusicConfig": {
                                                                            "pageType": "MUSIC_PAGE_TYPE_ARTIST"
                                                                        }
                                                                    }
                                                                }
                                                            }
                                                        }
                                                    }]
                                                }
                                            }]
                                        }
                                    }
                                }
                            }]
                        }
                    }
                }))
            })
            .with_music_browse(|channel_id| {
                assert_eq!(channel_id, "UCcGXtfKGS9PIfH79sfSXu7Q");
                Ok(json!({
                    "header": {
                        "musicImmersiveHeaderRenderer": {
                            "title": {"runs": [{"text": "Trent Reznor"}]},
                            "description": {"runs": [{
                                "text": "Michael Trent Reznor is an American musician, singer, songwriter, and composer."
                            }]},
                            "subscriptionButton": {
                                "subscribeButtonRenderer": {
                                    "subscriberCountText": {"runs": [{"text": "245K"}]}
                                }
                            }
                        }
                    },
                    "microformat": {
                        "microformatDataRenderer": {
                            "urlCanonical": "https://music.youtube.com/@TrentReznor"
                        }
                    },
                    "contents": [
                        album_card("OLAK5uy_a", "Album A", "2019"),
                        album_card("OLAK5uy_b", "Album B", "2021"),
                    ]
                }))
            });
        let hits = src.search_artists("Trent Reznor", 5).unwrap();
        assert_eq!(hits.len(), 1);
        assert_eq!(hits[0].name, "Trent Reznor");
        assert_eq!(
            hits[0].description.as_deref(),
            Some(
                "Michael Trent Reznor is an American musician, singer, songwriter, and composer."
            )
        );
        assert_eq!(hits[0].followers, Some(245_000));
        assert_eq!(hits[0].track_count, Some(2));
        assert_eq!(hits[0].platform_id, "UCcGXtfKGS9PIfH79sfSXu7Q");
        assert_eq!(hits[0].url, "https://www.youtube.com/@TrentReznor");
    }

    #[test]
    fn search_artists_rewrites_topic_url_to_vanity() {
        let src = YouTubeSource::new(None)
            .with_music_search(|_| {
                Ok(json!({
                    "contents": {
                        "musicCardShelfRenderer": {
                            "title": {
                                "runs": [{
                                    "text": "Nine Inch Nails",
                                    "navigationEndpoint": {
                                        "browseEndpoint": {
                                            "browseId": "UC8txE2ZyN2Sh8XxH5OkHLSw",
                                            "browseEndpointContextSupportedConfigs": {
                                                "browseEndpointContextMusicConfig": {
                                                    "pageType": "MUSIC_PAGE_TYPE_ARTIST"
                                                }
                                            }
                                        }
                                    }
                                }]
                            },
                            "onTap": {
                                "browseEndpoint": {
                                    "browseId": "UC8txE2ZyN2Sh8XxH5OkHLSw",
                                    "browseEndpointContextSupportedConfigs": {
                                        "browseEndpointContextMusicConfig": {
                                            "pageType": "MUSIC_PAGE_TYPE_ARTIST"
                                        }
                                    }
                                }
                            }
                        }
                    }
                }))
            })
            .with_music_browse(|channel_id| {
                assert_eq!(channel_id, "UC8txE2ZyN2Sh8XxH5OkHLSw");
                Ok(json!({
                    "header": {
                        "musicImmersiveHeaderRenderer": {
                            "title": {"runs": [{"text": "Nine Inch Nails"}]}
                        }
                    },
                    "microformat": {
                        "microformatDataRenderer": {
                            "urlCanonical": "https://music.youtube.com/@NIN"
                        }
                    }
                }))
            });
        let hits = src.search_artists("Nine Inch Nails", 5).unwrap();
        assert_eq!(hits.len(), 1);
        assert_eq!(hits[0].name, "Nine Inch Nails");
        assert_eq!(hits[0].platform_id, "UC8txE2ZyN2Sh8XxH5OkHLSw");
        assert_eq!(hits[0].url, "https://www.youtube.com/@NIN");
    }

    #[test]
    fn playlist_info_to_album_upload() {
        let u = upload_from_playlist_info(&album_info("Album"), "OLAKabc", "https://www.youtube.com/playlist?list=OLAKabc").unwrap();
        assert_eq!(u.tracks.iter().map(|t| t.platform_id.as_str()).collect::<Vec<_>>(), ["v1", "v2"]);
        assert_eq!(u.duration_seconds, 1300);
        assert_eq!(u.release_year, Some(2019));
        assert_eq!(u.cover_url.as_deref(), Some("https://i.ytimg.com/vi/x/sddefault.jpg"));
        assert_eq!(u.tracks[0].url, "https://www.youtube.com/watch?v=v1");
        assert!(upload_from_playlist_info(&json!({"entries": []}), "OLAKx", "u").is_none());
    }

    #[test]
    fn olak_id_extraction() {
        assert_eq!(olak_id_from_entry(&json!({"id": "OLAK5uy_abc-1"})).as_deref(), Some("OLAK5uy_abc-1"));
        assert_eq!(
            olak_id_from_entry(&json!({"id": "x", "url": "https://www.youtube.com/playlist?list=OLAK5uy_zz"})).as_deref(),
            Some("OLAK5uy_zz")
        );
        assert_eq!(olak_id_from_entry(&json!({"id": "PLabc"})), None);
    }

    fn album_card(olak: &str, title: &str, subtitle: &str) -> Value {
        json!({
            "musicTwoRowItemRenderer": {
                "title": {"runs": [{"text": title}]},
                "subtitle": {"runs": [{"text": subtitle}]},
                "x": "MUSIC_PAGE_TYPE_ALBUM",
                "id": olak,
            }
        })
    }

    fn album_info_no_dates(title: &str) -> Value {
        json!({
            "title": title,
            "entries": [
                {"id": "v1", "title": "One", "duration": 600, "playlist_index": 1},
            ],
        })
    }

    #[test]
    fn music_browse_parsing() {
        let browse = json!({
            "header": {"musicImmersiveHeaderRenderer": {"title": {"runs": [{"text": "Artist - Topic"}]}}},
            "contents": [
                album_card("OLAK5uy_one", "One", "2019"),
                {"musicTwoRowItemRenderer": {
                    "title": {"runs": [{"text": "Skip"}]},
                    "subtitle": {"runs": [{"text": "Single"}]},
                    "x": "MUSIC_PAGE_TYPE_SINGLE",
                    "id": "OLAK5uy_skip",
                }},
                album_card("OLAK5uy_two", "Two", "EP"),
                album_card("OLAK5uy_one", "One again", "2020"),
            ],
        });
        assert_eq!(music_artist_name(&browse).as_deref(), Some("Artist"));
        let cards = music_album_cards(&browse);
        assert_eq!(
            cards.iter().map(|c| c.olak_id.as_str()).collect::<Vec<_>>(),
            ["OLAK5uy_one", "OLAK5uy_two"]
        );
        assert_eq!(cards[0].year, Some(2019));
        assert_eq!(cards[0].title, "One");
        assert_eq!(cards[1].year, None);
        assert_eq!(cards[1].title, "Two");
    }

    #[test]
    fn releases_tab_listing() {
        let src = YouTubeSource::new(None)
            .with_extractor(|url| {
                if url.ends_with("/@h/releases") {
                    Ok(json!({
                        "channel_id": "UC123", "channel": "Handle",
                        "entries": [{"id": "OLAK5uy_a"}, {"id": "OLAK5uy_a"}, {"id": "notolak"}],
                    }))
                } else if url.contains("OLAK5uy_a") {
                    Ok(album_info("A"))
                } else {
                    Err(format!("unexpected {url}"))
                }
            })
            .with_music_browse(|_| Ok(json!({"contents": []})));
        let l = src.list_uploads("https://www.youtube.com/@h").unwrap();
        assert_eq!(l.platform_id, "UC123");
        assert_eq!(l.name, "Handle");
        assert_eq!(l.url, "https://www.youtube.com/@h/releases");
        assert_eq!(l.uploads.len(), 1);
        assert_eq!(l.uploads[0].platform_id, "OLAK5uy_a");
    }

    #[test]
    fn releases_tab_applies_music_year_by_title() {
        let asked = Arc::new(Mutex::new(Vec::<String>::new()));
        let asked2 = asked.clone();
        let src = YouTubeSource::new(None)
            .with_extractor(|url| {
                if url.ends_with("/@h/releases") {
                    Ok(json!({
                        "channel_id": "UC123", "channel": "Handle",
                        "entries": [{"id": "OLAK5uy_releases"}],
                    }))
                } else if url.contains("OLAK5uy_releases") {
                    Ok(album_info_no_dates("Fear Inoculum"))
                } else {
                    Err(format!("unexpected {url}"))
                }
            })
            .with_music_browse(move |id| {
                asked2.lock().unwrap().push(id.to_string());
                Ok(json!({"contents": [
                    album_card("OLAK5uy_music", "Fear Inoculum", "2019"),
                ]}))
            });
        let l = src.list_uploads("https://www.youtube.com/@h").unwrap();
        assert_eq!(asked.lock().unwrap().as_slice(), ["UC123"]);
        assert_eq!(l.uploads.len(), 1);
        assert_eq!(l.uploads[0].platform_id, "OLAK5uy_releases");
        assert_eq!(l.uploads[0].release_year, Some(2019));
    }

    #[test]
    fn releases_tab_browse_failure_keeps_albums() {
        let src = YouTubeSource::new(None)
            .with_extractor(|url| {
                if url.ends_with("/@h/releases") {
                    Ok(json!({
                        "channel_id": "UC123", "channel": "Handle",
                        "entries": [{"id": "OLAK5uy_a"}],
                    }))
                } else if url.contains("OLAK5uy_a") {
                    Ok(album_info_no_dates("A"))
                } else {
                    Err(format!("unexpected {url}"))
                }
            })
            .with_music_browse(|_| Err(SourceError("browse down".into())));
        let l = src.list_uploads("https://www.youtube.com/@h").unwrap();
        assert_eq!(l.uploads.len(), 1);
        assert_eq!(l.uploads[0].release_year, None);
    }

    #[test]
    fn missing_releases_tab_falls_back_to_music_browse() {
        let asked = Arc::new(Mutex::new(Vec::<String>::new()));
        let asked2 = asked.clone();
        let src = YouTubeSource::new(None)
            .with_extractor(|url| {
                if url.ends_with("/releases") {
                    Err("ERROR: [youtube:tab] This channel does not have a Releases tab".into())
                } else if url.contains("OLAK5uy_m") {
                    Ok(album_info_no_dates("M"))
                } else {
                    Err(format!("unexpected {url}"))
                }
            })
            .with_music_browse(move |id| {
                asked2.lock().unwrap().push(id.to_string());
                Ok(json!({"contents": [
                    album_card("OLAK5uy_m", "M", "2001"),
                ]}))
            });
        let l = src.list_uploads("https://music.youtube.com/channel/UCtopic").unwrap();
        assert_eq!(asked.lock().unwrap().as_slice(), ["UCtopic"]);
        assert_eq!(l.platform_id, "UCtopic");
        assert_eq!(l.name, "UCtopic");
        assert_eq!(l.uploads.len(), 1);
        assert_eq!(l.uploads[0].release_year, Some(2001));
    }

    #[test]
    fn other_extract_errors_propagate() {
        let src = YouTubeSource::new(None).with_extractor(|_| Err("boom".into()));
        assert_eq!(src.list_uploads("https://www.youtube.com/@h").unwrap_err().0, "boom");
        assert!(src.list_uploads("https://youtu.be/x").is_err());
    }
}
