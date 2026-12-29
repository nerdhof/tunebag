//! Source listing DTOs and Upload → Catalog Release mapping (port of `source/models.py`).

use serde_json::{json, Map, Value};
use uuid::Uuid;

pub const DEFAULT_MIN_DURATION_SECONDS: i64 = 20 * 60;

/// Ingest platform; `as_str` matches `projection.rs` platform strings.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum Platform {
    SoundCloud,
    HearthisAt,
    Bandcamp,
    YouTube,
}

impl Platform {
    pub fn as_str(self) -> &'static str {
        match self {
            Platform::SoundCloud => "soundcloud",
            Platform::HearthisAt => "hearthisat",
            Platform::Bandcamp => "bandcamp",
            Platform::YouTube => "youtube",
        }
    }

    /// Parse ingest platform id (`soundcloud` / `hearthisat` / `bandcamp` / `youtube`).
    pub fn parse(s: &str) -> Option<Self> {
        match s.trim().to_ascii_lowercase().as_str() {
            "soundcloud" => Some(Platform::SoundCloud),
            "hearthisat" | "hearthis" => Some(Platform::HearthisAt),
            "bandcamp" => Some(Platform::Bandcamp),
            "youtube" => Some(Platform::YouTube),
            _ => None,
        }
    }

    pub const ALL: [Platform; 4] = [
        Platform::SoundCloud,
        Platform::HearthisAt,
        Platform::Bandcamp,
        Platform::YouTube,
    ];
}

/// Light artist hit from platform name search (not a full [`ArtistListing`] crawl).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ArtistSearchHit {
    pub platform: Platform,
    pub platform_id: String,
    pub name: String,
    /// Canonical root URL that `artistsAdd` already accepts.
    pub url: String,
    pub image_url: Option<String>,
    /// Platform bio / blurb when the search payload exposes one.
    pub description: Option<String>,
    /// Follower count when the search payload exposes one.
    pub followers: Option<i64>,
    /// Uploaded-track count when the search payload exposes one.
    pub track_count: Option<i64>,
}

impl ArtistSearchHit {
    pub fn to_json(&self) -> Value {
        let mut m = Map::new();
        m.insert("platform".into(), json!(self.platform.as_str()));
        m.insert("platformId".into(), json!(self.platform_id));
        m.insert("name".into(), json!(self.name));
        m.insert("url".into(), json!(self.url));
        if let Some(img) = &self.image_url {
            m.insert("imageUrl".into(), json!(img));
        }
        if let Some(desc) = self.description.as_ref().map(|s| s.trim()).filter(|s| !s.is_empty()) {
            m.insert("description".into(), json!(desc));
        }
        if let Some(n) = self.followers.filter(|n| *n >= 0) {
            m.insert("followers".into(), json!(n));
        }
        if let Some(n) = self.track_count.filter(|n| *n >= 0) {
            m.insert("trackCount".into(), json!(n));
        }
        Value::Object(m)
    }
}

/// Non-empty trimmed string from a JSON scalar (search bios / secondary lines).
pub(crate) fn optional_trimmed_str(v: &Value) -> Option<String> {
    let s = match v {
        Value::String(s) => s.trim().to_string(),
        Value::Null | Value::Bool(_) | Value::Array(_) | Value::Object(_) => return None,
        other => {
            let s = py_str(other);
            let t = s.trim();
            if t.is_empty() || t == "None" {
                return None;
            }
            t.to_string()
        }
    };
    if s.is_empty() {
        None
    } else {
        Some(s)
    }
}

/// Rank merged multi-platform search hits by name similarity to [query].
///
/// Higher similarity first. Ties keep relative order (stable), so each
/// platform's own top hit stays ahead of its weaker rows when scores match.
/// Truncates to [limit] after ranking.
pub fn rank_artist_search_hits(query: &str, hits: &mut Vec<ArtistSearchHit>, limit: usize) {
    if hits.len() > 1 {
        let mut indexed: Vec<(usize, ArtistSearchHit)> =
            hits.drain(..).enumerate().collect();
        indexed.sort_by(|(ia, a), (ib, b)| {
            artist_name_similarity(query, &b.name)
                .cmp(&artist_name_similarity(query, &a.name))
                .then_with(|| ia.cmp(ib))
        });
        hits.extend(indexed.into_iter().map(|(_, h)| h));
    }
    if hits.len() > limit {
        hits.truncate(limit);
    }
}

/// Higher = closer name match to the search term (case-insensitive).
pub(crate) fn artist_name_similarity(query: &str, name: &str) -> i32 {
    let q = query.trim().to_ascii_lowercase();
    let n = name.trim().to_ascii_lowercase();
    if q.is_empty() || n.is_empty() {
        return 0;
    }
    if n == q {
        return 1_000_000;
    }
    // Prefer prefix matches; shorter names score slightly higher.
    let len_penalty = (n.len() as i32).min(50_000);
    if n.starts_with(&q) {
        return 900_000 - len_penalty;
    }
    if q.starts_with(&n) && n.len() >= 2 {
        return 850_000 - len_penalty;
    }
    // Any whitespace-/punct-separated token equals or starts with the query.
    let token_hit = n
        .split(|c: char| !c.is_ascii_alphanumeric())
        .filter(|t| !t.is_empty())
        .any(|t| t == q || t.starts_with(&q));
    if token_hit {
        return 800_000 - len_penalty;
    }
    if let Some(pos) = n.find(&q) {
        return 700_000 - (pos as i32) - len_penalty;
    }
    // Multi-word query: count overlapping tokens.
    let q_tokens: Vec<&str> = q.split_whitespace().filter(|t| !t.is_empty()).collect();
    if q_tokens.len() > 1 {
        let n_tokens: Vec<&str> = n.split_whitespace().filter(|t| !t.is_empty()).collect();
        let overlap = q_tokens
            .iter()
            .filter(|qt| {
                n_tokens
                    .iter()
                    .any(|nt| nt == *qt || nt.starts_with(*qt) || qt.starts_with(nt))
            })
            .count();
        if overlap > 0 {
            return 500_000 + (overlap as i32) * 10_000 - len_penalty;
        }
    }
    // Shared character prefix as a weak fallback.
    let prefix = q
        .chars()
        .zip(n.chars())
        .take_while(|(a, b)| a == b)
        .count();
    (prefix as i32) * 1_000
}

/// One ordered track on an album-shaped upload listing.
#[derive(Debug, Clone, PartialEq)]
pub struct Track {
    pub platform_id: String,
    pub title: String,
    pub url: String,
    pub duration_seconds: i64,
    pub size_bytes: Option<i64>,
}

#[derive(Debug, Clone, PartialEq)]
pub struct Upload {
    pub platform: Platform,
    pub platform_id: String,
    pub title: String,
    pub url: String,
    pub duration_seconds: i64,
    pub size_bytes: Option<i64>,
    pub cover_url: Option<String>,
    pub release_year: Option<i64>,
    pub tracks: Vec<Track>,
}

impl Upload {
    /// Discover preview / wire JSON (no Catalog ids).
    pub fn to_json(&self) -> Value {
        let mut m = Map::new();
        m.insert("platformId".into(), json!(self.platform_id));
        m.insert("title".into(), json!(self.title));
        m.insert("url".into(), json!(self.url));
        m.insert("durationSeconds".into(), json!(self.duration_seconds));
        m.insert("trackCount".into(), json!(self.tracks.len()));
        if let Some(cover) = &self.cover_url {
            m.insert("coverUrl".into(), json!(cover));
        }
        if let Some(year) = self.release_year {
            m.insert("releaseYear".into(), json!(year));
        }
        Value::Object(m)
    }
}

#[derive(Debug, Clone, PartialEq)]
pub struct ArtistListing {
    pub platform: Platform,
    pub platform_id: String,
    pub name: String,
    pub url: String,
    /// Platform artist avatar / photo when the listing exposes one.
    pub image_url: Option<String>,
    pub uploads: Vec<Upload>,
}

impl ArtistListing {
    /// Discover preview reply body; truncates [`uploads`] to [limit].
    pub fn to_json(&self, limit: usize) -> Value {
        let mut m = Map::new();
        m.insert("platform".into(), json!(self.platform.as_str()));
        m.insert("platformId".into(), json!(self.platform_id));
        m.insert("name".into(), json!(self.name));
        m.insert("url".into(), json!(self.url));
        if let Some(img) = &self.image_url {
            m.insert("imageUrl".into(), json!(img));
        }
        let uploads: Vec<Value> = self
            .uploads
            .iter()
            .take(limit)
            .map(Upload::to_json)
            .collect();
        m.insert("uploads".into(), json!(uploads));
        Value::Object(m)
    }
}

/// Album track inside a [`NewRelease`] (mirrors `AlbumTrack`).
#[derive(Debug, Clone, PartialEq)]
pub struct NewReleaseTrack {
    pub platform_id: String,
    pub title: String,
    pub url: String,
    pub duration_seconds: i64,
    pub size_bytes: Option<i64>,
}

/// All `mix_added` payload fields with a freshly generated id.
#[derive(Debug, Clone, PartialEq)]
pub struct NewRelease {
    pub id: Uuid,
    pub artist_id: Uuid,
    pub platform: String,
    pub platform_id: String,
    pub title: String,
    pub url: String,
    pub duration_seconds: i64,
    pub size_bytes: Option<i64>,
    pub cover_url: Option<String>,
    pub release_year: Option<i64>,
    /// `"mix"` or `"album"`.
    pub kind: String,
    pub tracks: Vec<NewReleaseTrack>,
}

impl NewRelease {
    /// `mix_added` event payload (same shape as Python `encode_mix_added`).
    pub fn to_payload(&self) -> Value {
        let mut m = Map::new();
        m.insert("id".into(), json!(self.id.to_string()));
        m.insert("artist_id".into(), json!(self.artist_id.to_string()));
        m.insert("platform".into(), json!(self.platform));
        m.insert("platform_id".into(), json!(self.platform_id));
        m.insert("title".into(), json!(self.title));
        m.insert("url".into(), json!(self.url));
        m.insert("duration_seconds".into(), json!(self.duration_seconds));
        m.insert("kind".into(), json!(self.kind));
        if let Some(size) = self.size_bytes {
            m.insert("size_bytes".into(), json!(size));
        }
        if let Some(cover) = self.cover_url.as_ref().filter(|c| !c.is_empty()) {
            m.insert("cover_url".into(), json!(cover));
        }
        if let Some(year) = self.release_year {
            m.insert("release_year".into(), json!(year));
        }
        if !self.tracks.is_empty() {
            let tracks: Vec<Value> = self
                .tracks
                .iter()
                .map(|t| {
                    let mut tm = Map::new();
                    tm.insert("platform_id".into(), json!(t.platform_id));
                    tm.insert("title".into(), json!(t.title));
                    tm.insert("url".into(), json!(t.url));
                    tm.insert("duration_seconds".into(), json!(t.duration_seconds));
                    if let Some(size) = t.size_bytes {
                        tm.insert("size_bytes".into(), json!(size));
                    }
                    Value::Object(tm)
                })
                .collect();
            m.insert("tracks".into(), Value::Array(tracks));
        }
        Value::Object(m)
    }
}

/// Build a Catalog Release from a source upload, or `None` if filtered out.
pub fn release_from_upload(
    artist_id: Uuid,
    upload: &Upload,
    min_duration_seconds: i64,
) -> Option<NewRelease> {
    if !upload.tracks.is_empty() {
        if upload.tracks.len() < 2 {
            return None;
        }
        let duration_seconds: i64 = upload.tracks.iter().map(|t| t.duration_seconds).sum();
        if duration_seconds < min_duration_seconds {
            return None;
        }
        let size_bytes = upload
            .tracks
            .iter()
            .map(|t| t.size_bytes)
            .collect::<Option<Vec<i64>>>()
            .map(|sizes| sizes.iter().sum());
        return Some(NewRelease {
            id: Uuid::new_v4(),
            artist_id,
            platform: upload.platform.as_str().to_string(),
            platform_id: upload.platform_id.clone(),
            title: upload.title.clone(),
            url: upload.url.clone(),
            duration_seconds,
            size_bytes,
            cover_url: upload.cover_url.clone(),
            release_year: upload.release_year,
            kind: "album".into(),
            tracks: upload
                .tracks
                .iter()
                .map(|t| NewReleaseTrack {
                    platform_id: t.platform_id.clone(),
                    title: t.title.clone(),
                    url: t.url.clone(),
                    duration_seconds: t.duration_seconds,
                    size_bytes: t.size_bytes,
                })
                .collect(),
        });
    }
    if upload.duration_seconds < min_duration_seconds {
        return None;
    }
    Some(NewRelease {
        id: Uuid::new_v4(),
        artist_id,
        platform: upload.platform.as_str().to_string(),
        platform_id: upload.platform_id.clone(),
        title: upload.title.clone(),
        url: upload.url.clone(),
        duration_seconds: upload.duration_seconds,
        size_bytes: upload.size_bytes,
        cover_url: upload.cover_url.clone(),
        release_year: upload.release_year,
        kind: "mix".into(),
        tracks: Vec::new(),
    })
}

// ---------------------------------------------------------------------------
// JSON helpers with Python-ish semantics (shared by platform adapters)
// ---------------------------------------------------------------------------

static NULL: Value = Value::Null;

/// `obj.get(key)` → `Value::Null` when absent or `obj` is not an object.
pub(crate) fn field<'a>(obj: &'a Value, key: &str) -> &'a Value {
    obj.get(key).unwrap_or(&NULL)
}

/// Python truthiness of a JSON value.
pub(crate) fn truthy(v: &Value) -> bool {
    match v {
        Value::Null => false,
        Value::Bool(b) => *b,
        Value::Number(n) => n.as_f64().map(|f| f != 0.0).unwrap_or(true),
        Value::String(s) => !s.is_empty(),
        Value::Array(a) => !a.is_empty(),
        Value::Object(o) => !o.is_empty(),
    }
}

/// Python `str(v)` for scalar JSON values.
pub(crate) fn py_str(v: &Value) -> String {
    match v {
        Value::String(s) => s.clone(),
        Value::Bool(true) => "True".into(),
        Value::Bool(false) => "False".into(),
        Value::Null => "None".into(),
        other => other.to_string(),
    }
}

/// Python `int(v)` (numbers truncate, numeric strings parse).
pub(crate) fn py_int(v: &Value) -> Option<i64> {
    match v {
        Value::Bool(b) => Some(i64::from(*b)),
        Value::Number(n) => n
            .as_i64()
            .or_else(|| n.as_u64().and_then(|u| i64::try_from(u).ok()))
            .or_else(|| n.as_f64().filter(|f| f.is_finite()).map(|f| f.trunc() as i64)),
        Value::String(s) => s.trim().parse::<i64>().ok(),
        _ => None,
    }
}

/// Python `int(float(v))`.
pub(crate) fn py_int_via_float(v: &Value) -> Option<i64> {
    match v {
        Value::Bool(b) => Some(i64::from(*b)),
        Value::Number(n) => n.as_f64().filter(|f| f.is_finite()).map(|f| f.trunc() as i64),
        Value::String(s) => s
            .trim()
            .parse::<f64>()
            .ok()
            .filter(|f| f.is_finite())
            .map(|f| f.trunc() as i64),
        _ => None,
    }
}

pub fn optional_size_bytes(raw: &Value) -> Option<i64> {
    for key in ["original_content_size", "filesize", "file_size", "size"] {
        let value = field(raw, key);
        if value.is_null() {
            continue;
        }
        if let Some(size) = py_int(value) {
            if size > 0 {
                return Some(size);
            }
        }
    }
    None
}

/// Parse a calendar year from ISO, unix, or YYYYMMDD-like platform fields.
pub fn optional_release_year(values: &[&Value]) -> Option<i64> {
    values.iter().find_map(|v| release_year_from_value(v))
}

fn release_year_from_value(value: &Value) -> Option<i64> {
    match value {
        Value::Null | Value::Bool(_) => None,
        Value::Number(_) => {
            let mut number = py_int(value)?;
            if (1000..=9999).contains(&number) {
                return Some(number);
            }
            // Unix seconds / milliseconds.
            if number >= 1_000_000_000_000 {
                number /= 1000;
            }
            if number >= 1_000_000_000 {
                return valid_year(year_from_unix_seconds(number));
            }
            None
        }
        Value::String(s) => release_year_from_str(s.trim()),
        _ => None,
    }
}

fn release_year_from_str(text: &str) -> Option<i64> {
    if text.is_empty() {
        return None;
    }
    let bytes = text.as_bytes();
    // `^(\d{4})` (also covers `^\d{8}$` YYYYMMDD).
    if bytes.len() >= 4 && bytes[..4].iter().all(u8::is_ascii_digit) {
        let year: i64 = text[..4].parse().ok()?;
        return valid_year(year);
    }
    // Bandcamp-style "15 Jun 2016 00:00:00 GMT": `\b((?:19|20)\d{2})\b`.
    year_token(text)
}

fn is_word(c: char) -> bool {
    c.is_alphanumeric() || c == '_'
}

fn year_token(text: &str) -> Option<i64> {
    let chars: Vec<char> = text.chars().collect();
    let mut i = 0;
    while i + 4 <= chars.len() {
        let window = &chars[i..i + 4];
        let digits = window.iter().all(|c| c.is_ascii_digit());
        let prefix_ok = digits && (window[0] == '1' && window[1] == '9' || window[0] == '2' && window[1] == '0');
        let before_ok = i == 0 || !is_word(chars[i - 1]);
        let after_ok = i + 4 == chars.len() || !is_word(chars[i + 4]);
        if prefix_ok && before_ok && after_ok {
            let s: String = window.iter().collect();
            return valid_year(s.parse().ok()?);
        }
        i += 1;
    }
    None
}

fn valid_year(year: i64) -> Option<i64> {
    if (1000..=9999).contains(&year) {
        Some(year)
    } else {
        None
    }
}

/// Civil year (UTC) for a unix timestamp in seconds.
fn year_from_unix_seconds(secs: i64) -> i64 {
    let days = secs.div_euclid(86_400);
    // Howard Hinnant's civil_from_days.
    let z = days + 719_468;
    let era = z.div_euclid(146_097);
    let doe = z.rem_euclid(146_097);
    let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365;
    let y = yoe + era * 400;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let m = if mp < 10 { mp + 3 } else { mp - 9 };
    if m <= 2 {
        y + 1
    } else {
        y
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn upload(duration: i64) -> Upload {
        Upload {
            platform: Platform::SoundCloud,
            platform_id: "1".into(),
            title: "Mix".into(),
            url: "https://soundcloud.com/a/mix".into(),
            duration_seconds: duration,
            size_bytes: Some(10),
            cover_url: Some("https://img/x.jpg".into()),
            release_year: Some(2020),
            tracks: vec![],
        }
    }

    fn track(id: &str, dur: i64, size: Option<i64>) -> Track {
        Track {
            platform_id: id.into(),
            title: format!("t{id}"),
            url: format!("https://x/{id}"),
            duration_seconds: dur,
            size_bytes: size,
        }
    }

    #[test]
    fn mix_below_min_duration_is_filtered() {
        let artist = Uuid::new_v4();
        assert!(release_from_upload(artist, &upload(1199), DEFAULT_MIN_DURATION_SECONDS).is_none());
    }

    #[test]
    fn mix_at_min_duration_is_kept() {
        let artist = Uuid::new_v4();
        let r = release_from_upload(artist, &upload(1200), DEFAULT_MIN_DURATION_SECONDS).unwrap();
        assert_eq!(r.kind, "mix");
        assert_eq!(r.platform, "soundcloud");
        assert_eq!(r.artist_id, artist);
        assert_eq!(r.size_bytes, Some(10));
        assert_eq!(r.release_year, Some(2020));
        assert!(r.tracks.is_empty());
    }

    #[test]
    fn album_needs_two_tracks_and_min_total_duration() {
        let artist = Uuid::new_v4();
        let mut up = upload(0);
        up.platform = Platform::Bandcamp;
        up.tracks = vec![track("1", 2000, Some(1))];
        assert!(release_from_upload(artist, &up, 1200).is_none());

        up.tracks = vec![track("1", 500, Some(1)), track("2", 600, Some(2))];
        assert!(release_from_upload(artist, &up, 1200).is_none());

        up.tracks = vec![track("1", 700, Some(1)), track("2", 600, Some(2))];
        let r = release_from_upload(artist, &up, 1200).unwrap();
        assert_eq!(r.kind, "album");
        assert_eq!(r.platform, "bandcamp");
        assert_eq!(r.duration_seconds, 1300);
        assert_eq!(r.size_bytes, Some(3));
        assert_eq!(r.tracks.len(), 2);
    }

    #[test]
    fn album_size_is_none_when_any_track_size_missing() {
        let artist = Uuid::new_v4();
        let mut up = upload(0);
        up.tracks = vec![track("1", 700, Some(1)), track("2", 600, None)];
        let r = release_from_upload(artist, &up, 1200).unwrap();
        assert_eq!(r.size_bytes, None);
    }

    #[test]
    fn release_ids_are_fresh() {
        let artist = Uuid::new_v4();
        let a = release_from_upload(artist, &upload(1300), 1200).unwrap();
        let b = release_from_upload(artist, &upload(1300), 1200).unwrap();
        assert_ne!(a.id, b.id);
    }

    #[test]
    fn payload_matches_python_encode_mix_added() {
        let artist = Uuid::new_v4();
        let mut up = upload(0);
        up.cover_url = None;
        up.release_year = None;
        up.tracks = vec![track("1", 700, None), track("2", 600, None)];
        let r = release_from_upload(artist, &up, 1200).unwrap();
        let p = r.to_payload();
        assert_eq!(p["kind"], "album");
        assert_eq!(p["platform"], "soundcloud");
        assert!(p.get("size_bytes").is_none());
        assert!(p.get("cover_url").is_none());
        assert!(p.get("release_year").is_none());
        assert_eq!(p["tracks"][1]["platform_id"], "2");
        assert!(p["tracks"][0].get("size_bytes").is_none());
    }

    #[test]
    fn size_bytes_prefers_first_positive_key() {
        assert_eq!(
            optional_size_bytes(&json!({"original_content_size": 0, "filesize": 5, "size": 9})),
            Some(5)
        );
        assert_eq!(optional_size_bytes(&json!({"size": "12"})), Some(12));
        assert_eq!(optional_size_bytes(&json!({"size": "x"})), None);
        assert_eq!(optional_size_bytes(&json!({})), None);
        assert_eq!(optional_size_bytes(&json!({"size": -3})), None);
    }

    #[test]
    fn release_year_parsing() {
        let y = |v: Value| optional_release_year(&[&v]);
        assert_eq!(y(json!("2016-06-15T00:00:00Z")), Some(2016));
        assert_eq!(y(json!("20160615")), Some(2016));
        assert_eq!(y(json!("15 Jun 2016 00:00:00 GMT")), Some(2016));
        assert_eq!(y(json!(2019)), Some(2019));
        assert_eq!(y(json!(1_465_948_800)), Some(2016)); // unix seconds
        assert_eq!(y(json!(1_465_948_800_000i64)), Some(2016)); // unix ms
        assert_eq!(y(json!("")), None);
        assert_eq!(y(json!("nope")), None);
        assert_eq!(y(json!(true)), None);
        assert_eq!(y(Value::Null), None);
        assert_eq!(y(json!("0999-01-01")), None);
    }

    #[test]
    fn release_year_takes_first_hit() {
        let a = Value::Null;
        let b = json!("2011-01-01");
        let c = json!("2022-01-01");
        assert_eq!(optional_release_year(&[&a, &b, &c]), Some(2011));
    }

    fn hit(platform: Platform, id: &str, name: &str) -> ArtistSearchHit {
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
    fn name_similarity_prefers_exact_then_prefix() {
        let q = "Pingipung";
        assert!(artist_name_similarity(q, "Pingipung") > artist_name_similarity(q, "Pingipung Radio"));
        assert!(
            artist_name_similarity(q, "Pingipung Radio")
                > artist_name_similarity(q, "DJ Pingipung")
        );
        assert!(
            artist_name_similarity(q, "DJ Pingipung") > artist_name_similarity(q, "Something Else")
        );
    }

    #[test]
    fn rank_interleaves_best_matches_across_platforms() {
        // Platform-order concat would keep all SoundCloud rows first.
        let mut hits = vec![
            hit(Platform::SoundCloud, "sc-weak", "ZZZ Ping Collective"),
            hit(Platform::SoundCloud, "sc-exact", "Pingipung"),
            hit(Platform::HearthisAt, "ht-exact", "Pingipung"),
            hit(Platform::Bandcamp, "bc-prefix", "Pingipung Label"),
            hit(Platform::YouTube, "yt-other", "Unrelated Channel"),
        ];
        rank_artist_search_hits("Pingipung", &mut hits, 4);
        assert_eq!(hits.len(), 4);
        assert_eq!(hits[0].platform_id, "sc-exact");
        assert_eq!(hits[1].platform_id, "ht-exact");
        assert_eq!(hits[2].platform_id, "bc-prefix");
        assert_eq!(hits[3].platform_id, "sc-weak");
        assert!(hits.iter().all(|h| h.platform_id != "yt-other"));
    }
}
