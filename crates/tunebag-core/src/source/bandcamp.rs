//! Bandcamp artist album listing (port of `source/bandcamp.py::list_uploads`).

use serde_json::Value;

use super::artist_urls::{bandcamp_normalize_artist_url, host_without_www, urlparse};
use super::models::{
    field, optional_release_year, optional_size_bytes, optional_trimmed_str, py_int,
    py_int_via_float, py_str, truthy, ArtistListing, ArtistSearchHit, Platform, Track, Upload,
};
use super::{http_get_json, http_get_text, http_search_post_json, warn, Source, SourceError};
use serde_json::json;

const AUTOCOMPLETE_URL: &str =
    "https://bandcamp.com/api/bcsearch_public_api/1/autocomplete_elastic";
const BAND_DETAILS_URL: &str = "https://bandcamp.com/api/mobile/24/band_details";

type BandDetails = Box<dyn Fn(&str) -> Result<Value, SourceError> + Send + Sync>;
type Autocomplete = Box<dyn Fn(&str) -> Result<Value, SourceError> + Send + Sync>;

/// List full albums from a Bandcamp artist page (albums with fully anonymous streams only).
pub struct BandcampSource {
    autocomplete_url: Option<String>,
    autocomplete: Option<Autocomplete>,
    band_details: Option<BandDetails>,
}

impl std::fmt::Debug for BandcampSource {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("BandcampSource")
            .field("autocomplete_url", &self.autocomplete_url)
            .field("autocomplete", &self.autocomplete.as_ref().map(|_| "Some(..)"))
            .field("band_details", &self.band_details.as_ref().map(|_| "Some(..)"))
            .finish()
    }
}

impl Default for BandcampSource {
    fn default() -> Self {
        Self::new()
    }
}

impl BandcampSource {
    pub fn new() -> Self {
        BandcampSource {
            autocomplete_url: None,
            autocomplete: None,
            band_details: None,
        }
    }

    /// Override autocomplete endpoint (tests / local mock).
    pub fn with_autocomplete_url(mut self, url: impl Into<String>) -> Self {
        self.autocomplete_url = Some(url.into());
        self
    }

    /// Replace autocomplete HTTP (tests).
    pub fn with_autocomplete(
        mut self,
        f: impl Fn(&str) -> Result<Value, SourceError> + Send + Sync + 'static,
    ) -> Self {
        self.autocomplete = Some(Box::new(f));
        self
    }

    /// Replace mobile `band_details` fetch (tests).
    pub fn with_band_details(
        mut self,
        f: impl Fn(&str) -> Result<Value, SourceError> + Send + Sync + 'static,
    ) -> Self {
        self.band_details = Some(Box::new(f));
        self
    }

    fn autocomplete_url(&self) -> &str {
        self.autocomplete_url.as_deref().unwrap_or(AUTOCOMPLETE_URL)
    }

    fn fetch_autocomplete(&self, query: &str) -> Result<Value, SourceError> {
        if let Some(f) = &self.autocomplete {
            return f(query);
        }
        let body = json!({
            "search_text": query,
            "search_filter": "b",
            "full_page": false,
            "fan_id": null,
        });
        http_search_post_json(self.autocomplete_url(), body)
    }

    fn fetch_band_details(&self, band_id: &str) -> Result<Value, SourceError> {
        if let Some(f) = &self.band_details {
            return f(band_id);
        }
        http_get_json(BAND_DETAILS_URL, &[("band_id", band_id)])
    }

    /// Parallel mobile `band_details` enrich: bio + discography length (no followers).
    fn enrich_search_hits(&self, hits: &mut [ArtistSearchHit]) {
        if hits.is_empty() {
            return;
        }
        let enrichments: Vec<Option<(Option<String>, Option<i64>)>> =
            std::thread::scope(|scope| {
                let mut handles = Vec::with_capacity(hits.len());
                for hit in hits.iter() {
                    let band_id = hit.platform_id.as_str();
                    handles.push(scope.spawn(move || match self.fetch_band_details(band_id) {
                        Ok(details) => Some(band_details_enrichment(&details)),
                        Err(err) => {
                            warn(&format!(
                                "bandcamp band_details enrich failed for {band_id}: {err}"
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
            if let Some((bio, track_count)) = enrich {
                if hit.description.is_none() {
                    hit.description = bio;
                }
                if hit.track_count.is_none() {
                    hit.track_count = track_count;
                }
            }
        }
    }

    fn list_album(&self, album_url: &str) -> Result<Option<Upload>, SourceError> {
        let html = http_get_text(album_url, &[])?;
        match parse_data_attr(&html, "data-tralbum") {
            Some(tralbum) if tralbum.is_object() => Ok(upload_from_tralbum(&tralbum, album_url)),
            _ => Ok(None),
        }
    }
}

impl Source for BandcampSource {
    fn search_artists(
        &self,
        query: &str,
        limit: usize,
    ) -> Result<Vec<ArtistSearchHit>, SourceError> {
        let q = query.trim();
        if q.is_empty() || limit == 0 {
            return Ok(vec![]);
        }
        let payload = self.fetch_autocomplete(q)?;
        let results = payload
            .get("auto")
            .and_then(|a| a.get("results"))
            .and_then(Value::as_array)
            .map(Vec::as_slice)
            .unwrap_or(&[]);
        let mut hits = Vec::new();
        for item in results.iter().take(limit) {
            if let Some(hit) = bandcamp_search_hit(item) {
                hits.push(hit);
            }
        }
        self.enrich_search_hits(&mut hits);
        Ok(hits)
    }

    fn list_uploads(&self, artist_url: &str) -> Result<ArtistListing, SourceError> {
        let music_url = artist_music_url(artist_url)?;
        let html = http_get_text(&music_url, &[])?;
        let band = match parse_data_attr(&html, "data-band") {
            Some(b) if b.is_object() => b,
            _ => {
                return Err(SourceError(format!(
                    "Bandcamp artist page missing data-band: {music_url}"
                )))
            }
        };
        let parsed = urlparse(&music_url);
        let platform_id = if truthy(field(&band, "id")) {
            py_str(field(&band, "id"))
        } else {
            String::new()
        };
        let name = if truthy(field(&band, "name")) {
            py_str(field(&band, "name"))
        } else {
            parsed.netloc.split('.').next().unwrap_or("").to_string()
        };
        if platform_id.is_empty() {
            return Err(SourceError(format!(
                "Bandcamp artist page missing band id: {music_url}"
            )));
        }

        let base = format!("{}://{}", parsed.scheme, parsed.netloc);
        let mut uploads = Vec::new();
        for path in album_paths(&html) {
            let album_url = join(&base, &path);
            match self.list_album(&album_url) {
                Ok(Some(upload)) => uploads.push(upload),
                Ok(None) => {}
                Err(err) => warn(&format!("bandcamp album skipped {album_url}: {err}")),
            }
        }

        Ok(ArtistListing {
            platform: Platform::Bandcamp,
            platform_id,
            name,
            url: music_url,
            image_url: bandcamp_og_image(&html),
            uploads,
        })
    }
}

/// Bio + discography length from mobile `band_details` (followers unavailable logged-out).
fn band_details_enrichment(details: &Value) -> (Option<String>, Option<i64>) {
    let bio = optional_trimmed_str(field(details, "bio"));
    let track_count = field(details, "discography")
        .as_array()
        .map(|a| a.len() as i64)
        .filter(|n| *n > 0);
    (bio, track_count)
}

fn bandcamp_search_hit(item: &Value) -> Option<ArtistSearchHit> {
    // Autocomplete uses type "b" for bands; skip other result shapes.
    if let Some(t) = item.get("type").and_then(Value::as_str) {
        if t != "b" {
            return None;
        }
    }
    let url_raw = item
        .get("item_url_root")
        .and_then(Value::as_str)
        .map(str::trim)
        .filter(|s| !s.is_empty())?;
    let url = url_raw.trim_end_matches('/').to_string();
    let name = item
        .get("name")
        .and_then(Value::as_str)
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .unwrap_or("")
        .to_string();
    if name.is_empty() {
        return None;
    }
    let platform_id = if let Some(id) = item.get("id") {
        if let Some(n) = id.as_u64() {
            n.to_string()
        } else if let Some(s) = id.as_str().filter(|s| !s.is_empty()) {
            s.to_string()
        } else if !id.is_null() {
            py_str(id)
        } else {
            bandcamp_subdomain_id(&url)?
        }
    } else {
        bandcamp_subdomain_id(&url)?
    };
    let image_url = item
        .get("img")
        .and_then(Value::as_str)
        .filter(|s| s.starts_with("http"))
        .map(str::to_string);
    Some(ArtistSearchHit {
        platform: Platform::Bandcamp,
        platform_id,
        name,
        url,
        image_url,
        // Autocomplete rows are name/img/url only — no bio or counts.
        description: None,
        followers: None,
        track_count: None,
    })
}

fn bandcamp_subdomain_id(url: &str) -> Option<String> {
    let host = host_without_www(&urlparse(url).netloc);
    let sub = host.strip_suffix(".bandcamp.com")?;
    if sub.is_empty() || sub.contains('.') {
        return None;
    }
    Some(sub.to_string())
}

/// First `og:image` meta content on the artist `/music` page.
fn bandcamp_og_image(html: &str) -> Option<String> {
    const NEEDLES: [&str; 2] = [
        "property=\"og:image\" content=\"",
        "property='og:image' content='",
    ];
    for needle in NEEDLES {
        if let Some(pos) = html.find(needle) {
            let after = &html[pos + needle.len()..];
            let end = after.find(|c| c == '"' || c == '\'').unwrap_or(0);
            let url = &after[..end];
            if url.starts_with("http") {
                return Some(url.to_string());
            }
        }
    }
    // content-before-property order
    const ALT: &str = "content=\"";
    const PROP: &str = "property=\"og:image\"";
    let mut rest = html;
    while let Some(pos) = rest.find(ALT) {
        let after = &rest[pos + ALT.len()..];
        let Some(end) = after.find('"') else { break };
        let url = &after[..end];
        let tail = &after[end..];
        if url.starts_with("http") && tail.get(..80).is_some_and(|t| t.contains(PROP)) {
            return Some(url.to_string());
        }
        rest = &after[end + 1..];
    }
    None
}

/// `urljoin(base + "/", path.lstrip("/"))` for absolute-path inputs.
fn join(base: &str, path: &str) -> String {
    format!("{}/{}", base.trim_end_matches('/'), path.trim_start_matches('/'))
}

/// Normalize artist root or `/music` to the canonical `/music` URL.
///
/// Album and track page URLs are rejected with an actionable error.
fn artist_music_url(artist_url: &str) -> Result<String, SourceError> {
    let parsed = urlparse(artist_url.trim());
    let host = host_without_www(&parsed.netloc);
    if !host.contains("bandcamp.com") {
        return Err(SourceError(format!("not a Bandcamp URL: {artist_url}")));
    }
    if host == "bandcamp.com" {
        return Err(SourceError(format!(
            "Bandcamp artist URL needs an artist subdomain \
             (https://<artist>.bandcamp.com/music); got {artist_url}"
        )));
    }
    let path_lower = if parsed.path.is_empty() {
        "/".to_string()
    } else {
        parsed.path.to_lowercase()
    };
    if path_lower.contains("/album/") {
        return Err(SourceError(format!(
            "Bandcamp album URLs are not supported; \
             add the artist /music page (https://{host}/music) instead of {artist_url}"
        )));
    }
    if path_lower.contains("/track/") {
        return Err(SourceError(format!(
            "Bandcamp track URLs are not supported; \
             add the artist /music page (https://{host}/music) instead of {artist_url}"
        )));
    }
    if let Some(canonical) = bandcamp_normalize_artist_url(artist_url) {
        return Ok(canonical);
    }
    let scheme = if parsed.scheme.is_empty() {
        "https"
    } else {
        parsed.scheme.as_str()
    };
    Ok(format!("{scheme}://{host}/music"))
}

/// First `attr="..."` value, HTML-unescaped and parsed as JSON.
fn parse_data_attr(html: &str, attr: &str) -> Option<Value> {
    let needle = format!("{attr}=\"");
    let start = html.find(&needle)? + needle.len();
    let end = html[start..].find('"')?;
    serde_json::from_str(&html_unescape(&html[start..start + end])).ok()
}

fn html_unescape(s: &str) -> String {
    if !s.contains('&') {
        return s.to_string();
    }
    let mut out = String::with_capacity(s.len());
    let mut rest = s;
    while let Some(amp) = rest.find('&') {
        out.push_str(&rest[..amp]);
        let tail = &rest[amp..];
        let decoded = tail.find(';').filter(|&semi| semi <= 12).and_then(|semi| {
            let entity = &tail[1..semi];
            let ch = match entity {
                "quot" => Some('"'),
                "amp" => Some('&'),
                "lt" => Some('<'),
                "gt" => Some('>'),
                "apos" => Some('\''),
                "nbsp" => Some('\u{a0}'),
                _ => entity.strip_prefix('#').and_then(|num| {
                    let code = match num.strip_prefix(['x', 'X']) {
                        Some(hex) => u32::from_str_radix(hex, 16).ok()?,
                        None => num.parse::<u32>().ok()?,
                    };
                    char::from_u32(code)
                }),
            };
            ch.map(|c| (c, semi + 1))
        });
        match decoded {
            Some((c, consumed)) => {
                out.push(c);
                rest = &tail[consumed..];
            }
            None => {
                out.push('&');
                rest = &tail[1..];
            }
        }
    }
    out.push_str(rest);
    out
}

/// Ordered unique `href="(/album/[^"?#]+)"` paths.
fn album_paths(html: &str) -> Vec<String> {
    const NEEDLE: &str = "href=\"/album/";
    let mut seen = std::collections::HashSet::new();
    let mut paths = Vec::new();
    let mut rest = html;
    while let Some(pos) = rest.find(NEEDLE) {
        let after = &rest[pos + "href=\"".len()..];
        let Some(end) = after.find('"') else { break };
        let path = &after[..end];
        if path.len() > "/album/".len() && !path.contains(['?', '#']) && seen.insert(path.to_string())
        {
            paths.push(path.to_string());
        }
        rest = &after[end + 1..];
    }
    paths
}

fn upload_from_tralbum(tralbum: &Value, album_url: &str) -> Option<Upload> {
    let current_raw = field(tralbum, "current");
    let current = if truthy(current_raw) {
        current_raw
    } else {
        &Value::Null
    };
    let mut album_id = field(tralbum, "id");
    if album_id.is_null() {
        album_id = field(current, "id");
    }
    let title = field(current, "title");
    if album_id.is_null() || !truthy(title) {
        return None;
    }

    let raw_tracks = field(tralbum, "trackinfo").as_array().filter(|a| !a.is_empty())?;

    // Keep albums where every track exposes an anonymous stream `file`
    // (paid-but-fully-streamable OK). Partial/locked discs are skipped.
    let parsed = urlparse(album_url);
    let base = format!("{}://{}", parsed.scheme, parsed.netloc);
    let mut tracks = Vec::with_capacity(raw_tracks.len());
    for item in raw_tracks {
        if !item.is_object() {
            return None;
        }
        let file_info = field(item, "file");
        if !file_info.as_object().is_some_and(|o| !o.is_empty()) {
            return None;
        }
        let mut track_id = field(item, "track_id");
        if track_id.is_null() {
            track_id = field(item, "id");
        }
        let track_title = field(item, "title");
        let duration = field(item, "duration");
        let title_link = {
            let v = field(item, "title_link");
            if truthy(v) {
                py_str(v)
            } else {
                String::new()
            }
        };
        if track_id.is_null() || !truthy(track_title) || duration.is_null() || title_link.is_empty() {
            return None;
        }
        let url = if title_link.starts_with("http") {
            title_link
        } else {
            join(&base, &title_link)
        };
        tracks.push(Track {
            platform_id: py_str(track_id),
            title: py_str(track_title),
            url,
            duration_seconds: py_int_via_float(duration)?,
            size_bytes: optional_size_bytes(item),
        });
    }

    let duration_seconds: i64 = tracks.iter().map(|t| t.duration_seconds).sum();
    let size_bytes = tracks
        .iter()
        .map(|t| t.size_bytes)
        .collect::<Option<Vec<i64>>>()
        .map(|sizes| sizes.iter().sum());
    let url_field = field(tralbum, "url");
    let canonical_full = if truthy(url_field) {
        py_str(url_field)
    } else {
        album_url.to_string()
    };
    let canonical = canonical_full.split('?').next().unwrap_or("");
    let canonical = if canonical.ends_with('/') {
        canonical.trim_end_matches('/')
    } else {
        canonical
    };
    Some(Upload {
        platform: Platform::Bandcamp,
        platform_id: py_str(album_id),
        title: py_str(title),
        url: canonical.to_string(),
        duration_seconds,
        size_bytes,
        cover_url: cover_url(tralbum, current),
        release_year: optional_release_year(&[
            field(current, "release_date"),
            field(current, "publish_date"),
            field(tralbum, "album_release_date"),
            field(tralbum, "release_date"),
        ]),
        tracks,
    })
}

fn cover_url(tralbum: &Value, current: &Value) -> Option<String> {
    for key in ["artFullsizeUrl", "art_url", "thumbUrl", "thumb_url"] {
        for blob in [tralbum, current] {
            if let Some(raw) = field(blob, key).as_str().filter(|s| s.starts_with("http")) {
                return Some(raw.to_string());
            }
        }
    }
    let mut art_id = field(tralbum, "art_id");
    if art_id.is_null() {
        art_id = field(current, "art_id");
    }
    if art_id.is_null() {
        return None;
    }
    let art_num = py_int(art_id)?;
    // `_10` is a large square used by Bandcamp album pages.
    Some(format!("https://f4.bcbits.com/img/a{art_num}_10.jpg"))
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn search_hit_mapping() {
        let item = json!({
            "type": "b",
            "id": 1434940622u64,
            "name": "Pingipung",
            "item_url_root": "https://pingipung.bandcamp.com",
            "img": "https://f4.bcbits.com/img/x.jpg",
        });
        let hit = bandcamp_search_hit(&item).unwrap();
        assert_eq!(hit.platform_id, "1434940622");
        assert_eq!(hit.name, "Pingipung");
        assert_eq!(hit.url, "https://pingipung.bandcamp.com");
        assert_eq!(hit.image_url.as_deref(), Some("https://f4.bcbits.com/img/x.jpg"));
        assert!(bandcamp_search_hit(&json!({"type": "a", "name": "x"})).is_none());
    }

    #[test]
    fn band_details_enrichment_bio_and_discog() {
        let details = json!({
            "bio": "  Berlin label  ",
            "discography": [
                {"item_id": 1, "item_type": "a"},
                {"item_id": 2, "item_type": "t"},
                {"item_id": 3, "item_type": "a"},
            ],
        });
        let (bio, count) = band_details_enrichment(&details);
        assert_eq!(bio.as_deref(), Some("Berlin label"));
        assert_eq!(count, Some(3));
        assert_eq!(
            band_details_enrichment(&json!({"bio": "", "discography": []})),
            (None, None)
        );
    }

    #[test]
    fn search_artists_enriches_from_band_details() {
        let src = BandcampSource::new()
            .with_autocomplete(|_| {
                Ok(json!({
                    "auto": {
                        "results": [{
                            "type": "b",
                            "id": 1434940622u64,
                            "name": "Pingipung",
                            "item_url_root": "https://pingipung.bandcamp.com",
                            "img": "https://f4.bcbits.com/img/x.jpg",
                        }]
                    }
                }))
            })
            .with_band_details(|band_id| {
                assert_eq!(band_id, "1434940622");
                Ok(json!({
                    "bio": "Label / radio",
                    "discography": [
                        {"item_id": 1, "item_type": "a"},
                        {"item_id": 2, "item_type": "a"},
                    ],
                }))
            });
        let hits = src.search_artists("Pingipung", 5).unwrap();
        assert_eq!(hits.len(), 1);
        assert_eq!(hits[0].description.as_deref(), Some("Label / radio"));
        assert_eq!(hits[0].track_count, Some(2));
        assert_eq!(hits[0].followers, None);
    }

    #[test]
    fn music_url_rules() {
        assert_eq!(
            artist_music_url("https://foo.bandcamp.com").unwrap(),
            "https://foo.bandcamp.com/music"
        );
        assert!(artist_music_url("https://foo.bandcamp.com/album/x").is_err());
        assert!(artist_music_url("https://foo.bandcamp.com/track/x").is_err());
        assert!(artist_music_url("https://bandcamp.com/").is_err());
        assert!(artist_music_url("https://example.com/").is_err());
    }

    #[test]
    fn data_attr_unescapes_json() {
        let html = r#"<div data-band="{&quot;id&quot;:42,&quot;name&quot;:&quot;A &amp; B&quot;}">"#;
        let band = parse_data_attr(html, "data-band").unwrap();
        assert_eq!(band["id"], 42);
        assert_eq!(band["name"], "A & B");
        assert!(parse_data_attr(html, "data-tralbum").is_none());
    }

    #[test]
    fn album_path_scan_dedupes_and_skips_queries() {
        let html = r#"<a href="/album/one">1</a><a href="/album/one">1</a>
            <a href="/album/two?x=1">2</a><a href="/album/three">3</a>"#;
        assert_eq!(album_paths(html), vec!["/album/one", "/album/three"]);
    }

    fn tralbum() -> Value {
        json!({
            "id": 99, "url": "https://foo.bandcamp.com/album/x?foo=1",
            "art_id": 1234,
            "current": {"title": "Album", "release_date": "15 Jun 2016 00:00:00 GMT"},
            "trackinfo": [
                {"track_id": 1, "title": "a", "duration": 600.5, "title_link": "/track/a",
                 "file": {"mp3-128": "https://x"}},
                {"track_id": 2, "title": "b", "duration": 700, "title_link": "https://foo.bandcamp.com/track/b",
                 "file": {"mp3-128": "https://y"}},
            ],
        })
    }

    #[test]
    fn tralbum_mapping() {
        let u = upload_from_tralbum(&tralbum(), "https://foo.bandcamp.com/album/x").unwrap();
        assert_eq!(u.platform_id, "99");
        assert_eq!(u.url, "https://foo.bandcamp.com/album/x");
        assert_eq!(u.duration_seconds, 1300);
        assert_eq!(u.release_year, Some(2016));
        assert_eq!(u.tracks[0].url, "https://foo.bandcamp.com/track/a");
        assert_eq!(u.cover_url.as_deref(), Some("https://f4.bcbits.com/img/a1234_10.jpg"));
        assert_eq!(u.size_bytes, None);
    }

    #[test]
    fn locked_track_skips_album() {
        let mut t = tralbum();
        t["trackinfo"][1]["file"] = Value::Null;
        assert!(upload_from_tralbum(&t, "https://foo.bandcamp.com/album/x").is_none());
    }
}
