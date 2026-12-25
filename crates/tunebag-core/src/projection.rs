//! Catalog projection: pure Event -> `CatalogState` (port of Python `projection.py`).
//!
//! Merge rules, pending buffers, sticky sets and the disposable snapshot blob are kept
//! byte-for-byte compatible in meaning with Python so one bag can be opened by either host.
//! `apply` validates the whole payload before touching state, so a bad Event never leaves
//! the projection half-applied.

use std::collections::{BTreeMap, BTreeSet};

use serde::{Deserialize, Deserializer, Serialize, Serializer};
use serde_json::{json, Map, Value};
use uuid::Uuid;

use crate::bag::PROJECTION_VERSION;
use crate::catalog::{CoreError, Result};
use crate::event::{Event, EventType, Stamp};

pub const PLAYHEAD_NEAR_SECONDS: f64 = 120.0;
/// Auto-resume only when the stored Playhead is this young; older positions become a bookmark.
pub const PLAYHEAD_RESUME_MAX_AGE_SECONDS: i64 = 600;
pub(crate) const UNTAGGED_TAG: &str = "—";
const PLATFORMS: [&str; 5] = ["soundcloud", "hearthisat", "bandcamp", "youtube", "other"];
const DEFAULT_INTENT_PLATFORMS: [&str; 4] = ["soundcloud", "hearthisat", "bandcamp", "youtube"];
const DEFAULT_PRIORITY: i64 = 100;

// --- domain rows (pydantic `model_dump(mode="json")` shape) ---------------------------------

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Artist {
    pub id: Uuid,
    pub platform: String,
    pub platform_id: String,
    pub name: String,
    pub url: String,
    #[serde(default)]
    pub image_url: Option<String>,
    pub added_at: Stamp,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct AlbumTrack {
    pub platform_id: String,
    pub title: String,
    pub url: String,
    pub duration_seconds: i64,
    #[serde(default)]
    pub size_bytes: Option<i64>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Mix {
    pub id: Uuid,
    pub artist_id: Uuid,
    pub platform: String,
    pub platform_id: String,
    pub title: String,
    pub url: String,
    pub duration_seconds: i64,
    #[serde(default)]
    pub size_bytes: Option<i64>,
    #[serde(default)]
    pub cover_url: Option<String>,
    #[serde(default)]
    pub release_year: Option<i64>,
    pub kind: String,
    #[serde(default)]
    pub tracks: Vec<AlbumTrack>,
    #[serde(default)]
    pub tags: Vec<String>,
    #[serde(default)]
    pub stars: Option<u8>,
    #[serde(default)]
    pub rejected: bool,
    #[serde(default)]
    pub rejected_at: Option<Stamp>,
    #[serde(default)]
    pub played: bool,
    #[serde(default)]
    pub skipped: bool,
    #[serde(default)]
    pub last_heard_at: Option<Stamp>,
    pub added_at: Stamp,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct StarDistribution {
    pub five: f64,
    pub four: f64,
    pub three: f64,
    pub two: f64,
    pub one: f64,
    pub unrated: f64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct DeviceHours {
    pub device_id: Uuid,
    pub budget_seconds: i64,
    #[serde(default)]
    pub expires_at: Option<Stamp>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Intent {
    pub id: Uuid,
    pub name: String,
    #[serde(default)]
    pub tags: Vec<String>,
    #[serde(default)]
    pub artist_ids: Vec<Uuid>,
    pub platforms: Vec<String>,
    pub distribution: StarDistribution,
    #[serde(default)]
    pub device_hours: Vec<DeviceHours>,
    pub seed: i64,
    pub created_at: Stamp,
    /// Temporary artist listen Intent: deleted when Focus moves elsewhere.
    #[serde(default)]
    pub adhoc: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SequenceEntry {
    pub mix_id: Uuid,
    pub position: i64,
    pub bucket: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Sequence {
    pub intent_id: Uuid,
    #[serde(default)]
    pub entries: Vec<SequenceEntry>,
    pub built_at: Stamp,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Assignment {
    pub intent_id: Uuid,
    pub device_id: Uuid,
    pub mix_ids: Vec<Uuid>,
    pub budget_seconds: i64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Device {
    pub id: Uuid,
    pub name: String,
    pub public_key_pem: String,
    #[serde(default = "default_priority")]
    pub priority: i64,
    pub paired_at: Stamp,
    #[serde(default)]
    pub tls_cert_fingerprint: Option<String>,
    #[serde(default)]
    pub tls_cert_pem: Option<String>,
}

fn default_priority() -> i64 {
    DEFAULT_PRIORITY
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Playhead {
    pub mix_id: Uuid,
    pub device_id: Uuid,
    pub position_seconds: f64,
    pub updated_at: Stamp,
}

/// Stored Playhead at any age (a paused Release holds it), else `0`. Positions at or past the
/// Release duration restart at `0`.
pub fn held_position_seconds(state: &CatalogState, mix_id: Uuid) -> f64 {
    let Some(head) = state.playheads.get(&mix_id) else {
        return 0.0;
    };
    let pos = head.position_seconds;
    let duration = state
        .mixes
        .get(&mix_id)
        .map_or(0.0, |m| m.duration_seconds as f64);
    if duration > 0.0 && pos >= duration {
        return 0.0;
    }
    pos
}

/// Transport start for a Release: [`held_position_seconds`] when the Playhead is younger than
/// [`PLAYHEAD_RESUME_MAX_AGE_SECONDS`], else `0` (caller may still expose the raw head as a
/// bookmark).
pub fn resume_position_seconds(state: &CatalogState, mix_id: Uuid, now: Stamp) -> f64 {
    let Some(head) = state.playheads.get(&mix_id) else {
        return 0.0;
    };
    let pos = held_position_seconds(state, mix_id);
    // Near-zero is not a resume target (decode noise / Stop).
    if pos < 1.0 {
        return 0.0;
    }
    if now.seconds_since(&head.updated_at) > PLAYHEAD_RESUME_MAX_AGE_SECONDS as f64 {
        return 0.0;
    }
    pos
}

/// Stale Playhead kept for soft-Skip / seekbar bookmark when auto-resume did not apply.
pub fn bookmark_seconds(state: &CatalogState, mix_id: Uuid, now: Stamp) -> Option<f64> {
    let head = state.playheads.get(&mix_id)?;
    let pos = head.position_seconds;
    // Near-zero is not shown as a bookmark on the seekbar.
    if pos < 1.0 {
        return None;
    }
    let duration = state
        .mixes
        .get(&mix_id)
        .map_or(0.0, |m| m.duration_seconds as f64);
    if duration > 0.0 && pos >= duration {
        return None;
    }
    if now.seconds_since(&head.updated_at) <= PLAYHEAD_RESUME_MAX_AGE_SECONDS as f64 {
        return None;
    }
    Some(pos)
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct OriginCookieEntry {
    pub netscape: String,
    pub source_device_id: Uuid,
    pub author_time: Stamp,
    /// Browser family that produced the Netscape dump (`firefox`, `chrome`, …).
    #[serde(default)]
    pub browser: Option<String>,
    /// Exact User-Agent to pair with these cookies on yt-dlp (mesh → Android).
    #[serde(default)]
    pub user_agent: Option<String>,
}

const ORIGIN_COOKIE_POOL_CAP: usize = 5;

/// `(author time, device_id, seq, event_id)`: author time first, then ties by the rest.
#[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord)]
pub struct MergeWin(pub Stamp, pub Uuid, pub i64, pub Uuid);

impl Serialize for MergeWin {
    fn serialize<S: Serializer>(&self, s: S) -> std::result::Result<S::Ok, S::Error> {
        (&self.0, self.1.to_string(), self.2, self.3.to_string()).serialize(s)
    }
}

impl<'de> Deserialize<'de> for MergeWin {
    fn deserialize<D: Deserializer<'de>>(d: D) -> std::result::Result<Self, D::Error> {
        let (at, device, seq, id) = <(Stamp, Uuid, i64, Uuid)>::deserialize(d)?;
        Ok(Self(at, device, seq, id))
    }
}

/// `{"<intent>/<device>": V}` JSON object <-> `BTreeMap<(Uuid, Uuid), V>`.
mod pair_map {
    use super::*;

    pub fn serialize<V: Serialize, S: Serializer>(
        map: &BTreeMap<(Uuid, Uuid), V>,
        s: S,
    ) -> std::result::Result<S::Ok, S::Error> {
        let keyed: BTreeMap<String, &V> =
            map.iter().map(|((a, b), v)| (format!("{a}/{b}"), v)).collect();
        keyed.serialize(s)
    }

    pub fn deserialize<'de, V: Deserialize<'de>, D: Deserializer<'de>>(
        d: D,
    ) -> std::result::Result<BTreeMap<(Uuid, Uuid), V>, D::Error> {
        use serde::de::Error;
        let raw = BTreeMap::<String, V>::deserialize(d)?;
        raw.into_iter()
            .map(|(key, value)| {
                let (a, b) = key
                    .split_once('/')
                    .ok_or_else(|| D::Error::custom(format!("bad pair key {key:?}")))?;
                let a = Uuid::parse_str(a).map_err(D::Error::custom)?;
                let b = Uuid::parse_str(b).map_err(D::Error::custom)?;
                Ok(((a, b), value))
            })
            .collect()
    }
}

/// Projected Catalog plus merge bookkeeping. Field names are the snapshot blob keys.
#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(default)]
pub struct CatalogState {
    pub local_device_id: Option<Uuid>,
    pub artists: BTreeMap<Uuid, Artist>,
    pub mixes: BTreeMap<Uuid, Mix>,
    pub intents: BTreeMap<Uuid, Intent>,
    pub sequences: BTreeMap<Uuid, Sequence>,
    #[serde(with = "pair_map")]
    pub assignments: BTreeMap<(Uuid, Uuid), Assignment>,
    pub devices: BTreeMap<Uuid, Device>,
    pub playheads: BTreeMap<Uuid, Playhead>,
    pub merge_wins: BTreeMap<String, MergeWin>,
    pub deleted_artists: BTreeSet<Uuid>,
    pub rejected_mix_ids: BTreeSet<Uuid>,
    pub rejected_at_by_mix: BTreeMap<Uuid, Stamp>,
    pub played_mix_ids: BTreeSet<Uuid>,
    pub skipped_mix_ids: BTreeSet<Uuid>,
    /// Author time of the (latest) `skipped` Event per Release: Playlog past ordering.
    pub skipped_at_by_mix: BTreeMap<Uuid, Stamp>,
    /// Source Intent a Release was retired from (`intent_id` on `played` / `skipped`, LWW):
    /// the Playlog past row remembers where Previous-restore returns it (ADR-0017).
    pub past_source_intents: BTreeMap<Uuid, Uuid>,
    pub pending_tag_presence: BTreeMap<Uuid, BTreeMap<String, bool>>,
    pub pending_stars: BTreeMap<Uuid, u8>,
    pub pending_last_heard: BTreeMap<Uuid, Stamp>,
    pub pending_sequences: BTreeMap<Uuid, Sequence>,
    #[serde(with = "pair_map")]
    pub pending_assignments: BTreeMap<(Uuid, Uuid), Option<Assignment>>,
    pub unpaired_device_ids: BTreeSet<Uuid>,
    /// LWW Cache presence per `(mix_id, holder device_id)`.
    #[serde(with = "pair_map")]
    pub cache_holders: BTreeMap<(Uuid, Uuid), bool>,
    /// Content-hash keyed proven Netscape cookie blobs (`origin_cookies_set`).
    pub origin_cookie_pool: BTreeMap<String, OriginCookieEntry>,
    /// Mesh-wide Focused Intent (`focused_intent_set`); `None` until first Event.
    pub focused_intent_id: Option<Uuid>,
    /// Mesh-wide Current Release (`current_release_set`); `None` when cleared.
    pub current_release_id: Option<Uuid>,
    /// Mesh-wide Listening mode (`listening_mode_set`); default `stopped`.
    pub listening_mode: ListeningMode,
    /// Author Device of the LWW-winning `listening_mode_set` (who last set mode).
    pub listening_device_id: Option<Uuid>,
    /// Tag → Mix count across the Catalog (suggestions / picker seed).
    pub available_tags: BTreeMap<String, u32>,
}

/// `playing` | `paused` | `stopped` (ADR-0017).
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum ListeningMode {
    Playing,
    Paused,
    #[default]
    Stopped,
}

impl CatalogState {
    fn delete_intent(&mut self, intent_id: Uuid) {
        self.intents.remove(&intent_id);
        self.sequences.remove(&intent_id);
        self.assignments.retain(|(intent, _), _| *intent != intent_id);
    }
}

/// Disposable Catalog snapshot blob: projection fields + `projection_version` + optional
/// `author_seq` (per-author max seq watermarks for Journal boot / ingest). Sorted keys.
pub fn dump_snapshot(state: &CatalogState, author_seq: &BTreeMap<Uuid, i64>) -> Result<Vec<u8>> {
    let mut value = serde_json::to_value(state)?;
    let obj = value.as_object_mut().expect("state is an object");
    obj.insert("projection_version".into(), json!(PROJECTION_VERSION));
    let seq_map: BTreeMap<String, i64> =
        author_seq.iter().map(|(id, seq)| (id.to_string(), *seq)).collect();
    obj.insert("author_seq".into(), json!(seq_map));
    Ok(serde_json::to_vec(&value)?)
}

/// Load Catalog projection from a snapshot blob. `author_seq` is `None` when the key is
/// absent (older / Python-written blobs); callers hydrate from SQL once and rewrite.
pub fn load_snapshot(blob: &[u8]) -> Result<(CatalogState, Option<BTreeMap<Uuid, i64>>)> {
    let mut value: Value = serde_json::from_slice(blob)?;
    let version = value.get("projection_version").and_then(Value::as_i64).unwrap_or(-1);
    if version != PROJECTION_VERSION {
        return Err(CoreError::BagNotReady(format!(
            "catalog snapshot projection_version {version} != {PROJECTION_VERSION}"
        )));
    }
    let author_seq = match value.as_object_mut().and_then(|o| o.remove("author_seq")) {
        None => None,
        Some(Value::Object(map)) => {
            let mut out = BTreeMap::new();
            for (key, val) in map {
                let id = Uuid::parse_str(&key)
                    .map_err(|e| CoreError::BagNotReady(format!("author_seq key: {e}")))?;
                let seq = val.as_i64().ok_or_else(|| {
                    CoreError::BagNotReady(format!("author_seq[{key}] must be an integer"))
                })?;
                out.insert(id, seq);
            }
            Some(out)
        }
        Some(_) => {
            return Err(CoreError::BagNotReady(
                "author_seq must be an object".into(),
            ));
        }
    };
    Ok((serde_json::from_value(value)?, author_seq))
}

/// Device-local reactions that are not part of the Catalog projection.
#[derive(Debug, Default, Clone)]
pub struct LocalEffects {
    pub delete_files: Vec<Uuid>,
    pub remove_intent_folders: Vec<Uuid>,
}

// --- payload decoding ----------------------------------------------------------------------

fn bad(msg: impl Into<String>) -> CoreError {
    CoreError::BadEvent(msg.into())
}

struct Payload<'a>(&'a Map<String, Value>);

impl<'a> Payload<'a> {
    fn of(event: &'a Event) -> Result<Self> {
        event
            .payload()
            .as_object()
            .map(Payload)
            .ok_or_else(|| bad("payload must be an object"))
    }

    fn raw(&self, key: &str) -> Result<&'a Value> {
        self.0.get(key).ok_or_else(|| bad(format!("payload missing {key:?}")))
    }

    fn str(&self, key: &str) -> Result<&'a str> {
        self.raw(key)?
            .as_str()
            .ok_or_else(|| bad(format!("payload {key:?} must be a string")))
    }

    fn uuid(&self, key: &str) -> Result<Uuid> {
        parse_uuid(self.str(key)?)
    }

    fn int(&self, key: &str) -> Result<i64> {
        py_int(self.raw(key)?, key)
    }

    fn float(&self, key: &str) -> Result<f64> {
        py_float(self.raw(key)?, key)
    }

    fn get(&self, key: &str) -> Option<&'a Value> {
        self.0.get(key)
    }

    /// `payload.get(key)` that is `None` for absent or JSON null.
    fn non_null(&self, key: &str) -> Option<&'a Value> {
        self.0.get(key).filter(|v| !v.is_null())
    }

    fn array(&self, key: &str) -> Result<&'a Vec<Value>> {
        self.raw(key)?
            .as_array()
            .ok_or_else(|| bad(format!("payload {key:?} must be a list")))
    }
}

fn parse_uuid(raw: &str) -> Result<Uuid> {
    Uuid::parse_str(raw).map_err(|_| bad(format!("bad uuid {raw:?}")))
}

fn py_int(value: &Value, what: &str) -> Result<i64> {
    match value {
        Value::Number(n) => n
            .as_i64()
            .or_else(|| n.as_f64().filter(|f| f.is_finite()).map(|f| f.trunc() as i64))
            .ok_or_else(|| bad(format!("{what}: bad int"))),
        Value::Bool(b) => Ok(*b as i64),
        Value::String(s) => s.trim().parse().map_err(|_| bad(format!("{what}: bad int {s:?}"))),
        _ => Err(bad(format!("{what}: expected int"))),
    }
}

fn py_float(value: &Value, what: &str) -> Result<f64> {
    match value {
        Value::Number(n) => n.as_f64().ok_or_else(|| bad(format!("{what}: bad float"))),
        Value::Bool(b) => Ok(*b as i64 as f64),
        Value::String(s) => s.trim().parse().map_err(|_| bad(format!("{what}: bad float {s:?}"))),
        _ => Err(bad(format!("{what}: expected float"))),
    }
}

fn py_str<'a>(value: &'a Value, what: &str) -> Result<&'a str> {
    value.as_str().ok_or_else(|| bad(format!("{what}: expected string")))
}

fn platform(raw: &str) -> Result<String> {
    if PLATFORMS.contains(&raw) {
        Ok(raw.to_string())
    } else {
        Err(bad(format!("unknown platform {raw:?}")))
    }
}

/// `Mix.normalize_tags`: strip + lowercase, drop empty / untagged sentinel, dedupe in order.
pub fn normalize_mix_tags<I, S>(tags: I) -> Vec<String>
where
    I: IntoIterator<Item = S>,
    S: AsRef<str>,
{
    let mut out: Vec<String> = Vec::new();
    for tag in tags {
        let cleaned = tag.as_ref().trim().to_lowercase();
        if !cleaned.is_empty() && cleaned != UNTAGGED_TAG && !out.contains(&cleaned) {
            out.push(cleaned);
        }
    }
    out
}

/// `Intent.normalize_tags`: like Mix tags, but `[untagged]` alone is kept.
fn normalize_intent_tags(tags: &[String]) -> Vec<String> {
    let mut out: Vec<String> = Vec::new();
    let mut has_untagged = false;
    for tag in tags {
        let cleaned = tag.trim().to_lowercase();
        if cleaned.is_empty() {
            continue;
        }
        if cleaned == UNTAGGED_TAG {
            has_untagged = true;
            continue;
        }
        if !out.contains(&cleaned) {
            out.push(cleaned);
        }
    }
    if !out.is_empty() {
        out
    } else if has_untagged {
        vec![UNTAGGED_TAG.to_string()]
    } else {
        Vec::new()
    }
}

fn normalize_tag(tag: &str) -> String {
    tag.trim().to_lowercase()
}

fn decode_mix_added(p: &Payload, now: Stamp) -> Result<Mix> {
    let size_bytes = match p.non_null("size_bytes") {
        Some(v) => Some(py_int(v, "size_bytes")?),
        None => None,
    };
    let kind = match p.get("kind") {
        Some(v) => py_str(v, "kind")?.to_string(),
        None => "mix".to_string(),
    };
    if kind != "mix" && kind != "album" {
        return Err(bad(format!("unknown release kind {kind:?}")));
    }
    let cover_url = match p.get("cover_url") {
        Some(Value::String(s)) if !s.is_empty() => Some(s.clone()),
        Some(Value::Null) | None | Some(Value::String(_)) => None,
        Some(other) if other.as_bool() == Some(false) => None,
        Some(other) => Some(other.to_string()),
    };
    let release_year = match p.non_null("release_year") {
        Some(v) => Some(py_int(v, "release_year")?),
        None => None,
    };
    let mut tracks = Vec::new();
    if let Some(raw) = p.get("tracks") {
        let list = raw.as_array().ok_or_else(|| bad("tracks must be a list"))?;
        for item in list {
            let t = item.as_object().ok_or_else(|| bad("track must be an object"))?;
            let t = Payload(t);
            tracks.push(AlbumTrack {
                platform_id: t.str("platform_id")?.to_string(),
                title: t.str("title")?.to_string(),
                url: t.str("url")?.to_string(),
                duration_seconds: t.int("duration_seconds")?,
                size_bytes: match t.non_null("size_bytes") {
                    Some(v) => Some(py_int(v, "size_bytes")?),
                    None => None,
                },
            });
        }
    }
    Ok(Mix {
        id: p.uuid("id")?,
        artist_id: p.uuid("artist_id")?,
        platform: platform(p.str("platform")?)?,
        platform_id: p.str("platform_id")?.to_string(),
        title: p.str("title")?.to_string(),
        url: p.str("url")?.to_string(),
        duration_seconds: p.int("duration_seconds")?,
        size_bytes,
        cover_url,
        release_year,
        kind,
        tracks,
        tags: Vec::new(),
        stars: None,
        rejected: false,
        rejected_at: None,
        played: false,
        skipped: false,
        last_heard_at: None,
        added_at: now,
    })
}

fn decode_distribution(raw: &Map<String, Value>) -> Result<StarDistribution> {
    let get = |key: &str, default: f64| -> Result<f64> {
        match raw.get(key) {
            Some(v) => py_float(v, key),
            None => Ok(default),
        }
    };
    let dist = if !raw.contains_key("unrated") && raw.contains_key("rest") {
        StarDistribution {
            five: get("five", 0.3)?,
            four: get("four", 0.2)?,
            three: get("three", 0.1)?,
            two: 0.0,
            one: 0.0,
            unrated: py_float(&raw["rest"], "rest")?,
        }
    } else {
        StarDistribution {
            five: get("five", 0.3)?,
            four: get("four", 0.2)?,
            three: get("three", 0.1)?,
            two: get("two", 0.05)?,
            one: get("one", 0.05)?,
            unrated: get("unrated", 0.3)?,
        }
    };
    let parts = [dist.five, dist.four, dist.three, dist.two, dist.one, dist.unrated];
    if parts.iter().any(|p| !(0.0..=1.0).contains(p)) {
        return Err(bad("star distribution probabilities must be within 0..1"));
    }
    let total: f64 = parts.iter().sum();
    if (total - 1.0).abs() > 1e-6 {
        return Err(bad(format!("star distribution must sum to 1.0, got {total}")));
    }
    Ok(dist)
}

fn decode_device_hours(raw: &Value) -> Result<DeviceHours> {
    let map = raw.as_object().ok_or_else(|| bad("device_hours entry must be an object"))?;
    let p = Payload(map);
    let budget_seconds = p.int("budget_seconds")?;
    if budget_seconds <= 0 {
        return Err(bad("device_hours budget_seconds must be > 0"));
    }
    let expires_at = match p.non_null("expires_at") {
        Some(v) if v.as_str() != Some("") => {
            Some(Stamp::parse(py_str(v, "expires_at")?)?.as_naive_utc())
        }
        _ => None,
    };
    Ok(DeviceHours {
        device_id: p.uuid("device_id")?,
        budget_seconds,
        expires_at,
    })
}

fn decode_intent(p: &Payload, now: Stamp) -> Result<Intent> {
    let dist_raw = match p.non_null("distribution") {
        Some(v) => v.as_object().ok_or_else(|| bad("distribution must be an object"))?.clone(),
        None => Map::new(),
    };
    let tags: Vec<String> = match p.non_null("tags") {
        Some(v) => v
            .as_array()
            .ok_or_else(|| bad("tags must be a list"))?
            .iter()
            .map(|t| py_str(t, "tag").map(str::to_string))
            .collect::<Result<_>>()?,
        None => Vec::new(),
    };
    let artist_ids: Vec<Uuid> = match p.non_null("artist_ids") {
        Some(v) => v
            .as_array()
            .ok_or_else(|| bad("artist_ids must be a list"))?
            .iter()
            .map(|a| parse_uuid(py_str(a, "artist_id")?))
            .collect::<Result<_>>()?,
        None => Vec::new(),
    };
    let platforms: Vec<String> = match p.get("platforms") {
        None => DEFAULT_INTENT_PLATFORMS.iter().map(|s| s.to_string()).collect(),
        Some(v) => {
            let mut out: Vec<String> = Vec::new();
            for item in v.as_array().ok_or_else(|| bad("platforms must be a list"))? {
                let plat = platform(py_str(item, "platform")?)?;
                if !out.contains(&plat) {
                    out.push(plat);
                }
            }
            if out.is_empty() {
                return Err(bad("platforms must include at least one source"));
            }
            out
        }
    };
    let device_hours: Vec<DeviceHours> = match p.non_null("device_hours") {
        Some(v) => v
            .as_array()
            .ok_or_else(|| bad("device_hours must be a list"))?
            .iter()
            .map(decode_device_hours)
            .collect::<Result<_>>()?,
        None => Vec::new(),
    };
    let adhoc = match p.non_null("adhoc") {
        None => false,
        Some(v) => v
            .as_bool()
            .ok_or_else(|| bad("adhoc must be a boolean"))?,
    };
    Ok(Intent {
        id: p.uuid("id")?,
        name: p.str("name")?.to_string(),
        tags: normalize_intent_tags(&tags),
        artist_ids,
        platforms,
        distribution: decode_distribution(&dist_raw)?,
        device_hours,
        seed: p.int("seed")?,
        created_at: now,
        adhoc,
    })
}

fn bucket_from_payload(raw: &Value) -> Result<String> {
    let s = py_str(raw, "bucket")?;
    match s {
        "rest" => Ok("unrated".into()),
        "5" | "4" | "3" | "2" | "1" | "unrated" => Ok(s.to_string()),
        other => Err(bad(format!("unknown star bucket {other:?}"))),
    }
}

fn decode_stars(p: &Payload) -> Result<u8> {
    let stars = p.int("stars")?;
    if !(1..=5).contains(&stars) {
        return Err(bad(format!("stars must be 1..5, got {stars}")));
    }
    Ok(stars as u8)
}

// --- apply ---------------------------------------------------------------------------------

/// Apply one Event to the projection; returns Device-local File/folder effects.
pub fn apply(
    state: &mut CatalogState,
    event: &Event,
    local_device_id: Uuid,
    now: Stamp,
) -> Result<LocalEffects> {
    let mut effects = LocalEffects::default();
    let p = Payload::of(event)?;
    match event.event_type() {
        EventType::DevicePaired => apply_device_paired(state, event, &p, local_device_id, now)?,
        EventType::DeviceUnpaired => {
            let device_id = p.uuid("id")?;
            if device_id != local_device_id
                && merge_beats(state, &key(&["device_trust", &device_id.to_string()]), event)
            {
                revoke_peer(state, device_id);
            }
        }
        EventType::DeviceRenamed => apply_device_renamed(state, event, &p)?,
        EventType::ArtistAdded => {
            let artist = Artist {
                id: p.uuid("id")?,
                platform: platform(p.str("platform")?)?,
                platform_id: p.str("platform_id")?.to_string(),
                name: p.str("name")?.to_string(),
                url: p.str("url")?.to_string(),
                image_url: p
                    .get("image_url")
                    .and_then(Value::as_str)
                    .map(str::trim)
                    .filter(|s| !s.is_empty())
                    .map(str::to_string),
                added_at: now,
            };
            if !state.deleted_artists.contains(&artist.id) {
                state.artists.insert(artist.id, artist);
            }
        }
        EventType::ArtistUpdated => {
            let artist_id = p.uuid("id")?;
            if let Some(artist) = state.artists.get_mut(&artist_id) {
                if let Some(v) = p.get("image_url") {
                    artist.image_url = v
                        .as_str()
                        .map(str::trim)
                        .filter(|s| !s.is_empty())
                        .map(str::to_string);
                }
                if let Some(name) = p
                    .get("name")
                    .and_then(Value::as_str)
                    .map(str::trim)
                    .filter(|s| !s.is_empty())
                {
                    artist.name = name.to_string();
                }
            }
        }
        EventType::ArtistDeleted => {
            let artist_id = p.uuid("id")?;
            state.deleted_artists.insert(artist_id);
            let removed = delete_artist(state, artist_id);
            effects.delete_files.extend(removed.iter().copied());
            strip_mix_ids(state, &removed.iter().copied().collect());
            strip_deleted_artist_from_intents(state, event, artist_id, &mut effects);
        }
        EventType::MixAdded => apply_mix_added(state, &p, now)?,
        EventType::MixTagAdded | EventType::MixTagRemoved => {
            let mix_id = p.uuid("mix_id")?;
            let tag = normalize_tag(py_str(p.raw("tag")?, "tag")?);
            let present = event.event_type() == EventType::MixTagAdded;
            set_mix_tag_presence(state, mix_id, &tag, present, event);
        }
        EventType::MixTagged => {
            let mix_id = p.uuid("mix_id")?;
            let tags: Vec<String> = p
                .array("tags")?
                .iter()
                .map(|t| py_str(t, "tag").map(str::to_string))
                .collect::<Result<_>>()?;
            if merge_beats(state, &key(&["mix_tagged", &mix_id.to_string()]), event) {
                let desired = normalize_mix_tags(&tags);
                let desired_set: BTreeSet<&String> = desired.iter().collect();
                let mut universe: BTreeSet<String> = BTreeSet::new();
                if let Some(mix) = state.mixes.get(&mix_id) {
                    universe.extend(mix.tags.iter().cloned());
                }
                if let Some(pending) = state.pending_tag_presence.get(&mix_id) {
                    universe.extend(pending.keys().cloned());
                }
                universe.extend(desired.iter().cloned());
                for tag in universe {
                    let present = desired_set.contains(&tag);
                    set_mix_tag_presence(state, mix_id, &tag, present, event);
                }
            }
        }
        EventType::MixRated => {
            let mix_id = p.uuid("mix_id")?;
            let stars = decode_stars(&p)?;
            if merge_beats(state, &key(&["stars", &mix_id.to_string()]), event) {
                state.pending_stars.insert(mix_id, stars);
                if let Some(mix) = state.mixes.get_mut(&mix_id) {
                    mix.stars = Some(stars);
                }
            }
        }
        EventType::MixRejected => {
            let mix_id = p.uuid("mix_id")?;
            if merge_beats(state, &key(&["reject", &mix_id.to_string()]), event) {
                state.rejected_mix_ids.insert(mix_id);
                state.rejected_at_by_mix.insert(mix_id, event.created_at());
                if let Some(mix) = state.mixes.get_mut(&mix_id) {
                    mix.rejected = true;
                    mix.rejected_at = Some(event.created_at());
                }
            }
        }
        EventType::MixUnrejected => {
            let mix_id = p.uuid("mix_id")?;
            if merge_beats(state, &key(&["reject", &mix_id.to_string()]), event) {
                state.rejected_mix_ids.remove(&mix_id);
                state.rejected_at_by_mix.remove(&mix_id);
                if let Some(mix) = state.mixes.get_mut(&mix_id) {
                    mix.rejected = false;
                    mix.rejected_at = None;
                }
            }
        }
        EventType::IntentUpserted => apply_intent_upserted(state, event, &p, now)?,
        EventType::IntentDeleted => {
            let intent_id = p.uuid("id")?;
            if merge_beats(state, &key(&["intent", &intent_id.to_string()]), event) {
                state.delete_intent(intent_id);
                state.pending_sequences.remove(&intent_id);
                state.pending_assignments.retain(|(intent, _), _| *intent != intent_id);
                effects.remove_intent_folders.push(intent_id);
            }
        }
        EventType::SequenceBuilt => {
            let intent_id = p.uuid("intent_id")?;
            let mut entries = Vec::new();
            for raw in p.array("entries")? {
                let e = Payload(raw.as_object().ok_or_else(|| bad("entry must be an object"))?);
                entries.push(SequenceEntry {
                    mix_id: e.uuid("mix_id")?,
                    position: e.int("position")?,
                    bucket: bucket_from_payload(e.raw("bucket")?)?,
                });
            }
            if merge_beats(state, &key(&["sequence", &intent_id.to_string()]), event) {
                let sequence = sequence_without_unknown_mixes(
                    Sequence { intent_id, entries, built_at: now },
                    &state.mixes,
                );
                if !state.intents.contains_key(&intent_id) {
                    state.pending_sequences.insert(intent_id, sequence);
                } else {
                    state.sequences.insert(intent_id, sequence);
                }
            }
        }
        EventType::AssignmentSet => {
            let intent_id = p.uuid("intent_id")?;
            let device_id = p.uuid("device_id")?;
            let mix_ids: Vec<Uuid> = p
                .array("mix_ids")?
                .iter()
                .map(|m| parse_uuid(py_str(m, "mix_id")?))
                .collect::<Result<_>>()?;
            let budget_seconds = p.int("budget_seconds")?;
            if state.unpaired_device_ids.contains(&device_id) {
                state.assignments.remove(&(intent_id, device_id));
                state.pending_assignments.remove(&(intent_id, device_id));
            } else if merge_beats(
                state,
                &key(&["assignment", &intent_id.to_string(), &device_id.to_string()]),
                event,
            ) {
                let assignment = assignment_without_unknown_mixes(
                    Assignment { intent_id, device_id, mix_ids, budget_seconds },
                    &state.mixes,
                );
                if !state.intents.contains_key(&intent_id) {
                    state.pending_assignments.insert((intent_id, device_id), Some(assignment));
                } else {
                    state.assignments.insert((intent_id, device_id), assignment);
                }
            }
        }
        EventType::AssignmentCleared => {
            let intent_id = p.uuid("intent_id")?;
            let device_id = p.uuid("device_id")?;
            if merge_beats(
                state,
                &key(&["assignment", &intent_id.to_string(), &device_id.to_string()]),
                event,
            ) {
                if !state.intents.contains_key(&intent_id) {
                    state.pending_assignments.insert((intent_id, device_id), None);
                } else {
                    state.assignments.remove(&(intent_id, device_id));
                }
            }
        }
        EventType::Playhead => {
            let mix_id = p.uuid("mix_id")?;
            let position = p.float("position_seconds")?;
            if playhead_should_apply(state, mix_id, event, position) {
                state.playheads.insert(
                    mix_id,
                    Playhead {
                        mix_id,
                        device_id: event.device_id(),
                        position_seconds: position,
                        updated_at: event.created_at(),
                    },
                );
            }
        }
        // Played / Skipped are sticky until a later `past_cleared` (Previous-restore) beats them:
        // last-by author time per Release and flag, so Apply order never changes the outcome.
        EventType::Played => {
            let mix_id = p.uuid("mix_id")?;
            if merge_beats(state, &key(&["played", &mix_id.to_string()]), event) {
                state.played_mix_ids.insert(mix_id);
                if let Some(mix) = state.mixes.get_mut(&mix_id) {
                    mix.played = true;
                }
            }
            apply_past_source(state, event, &p, mix_id)?;
        }
        EventType::Skipped => {
            let mix_id = p.uuid("mix_id")?;
            if merge_beats(state, &key(&["skipped", &mix_id.to_string()]), event) {
                state.skipped_mix_ids.insert(mix_id);
                if let Some(mix) = state.mixes.get_mut(&mix_id) {
                    mix.skipped = true;
                }
                state.skipped_at_by_mix.insert(mix_id, event.created_at());
            }
            apply_past_source(state, event, &p, mix_id)?;
        }
        EventType::PastCleared => {
            let mix_id = p.uuid("mix_id")?;
            if merge_beats(state, &key(&["played", &mix_id.to_string()]), event) {
                state.played_mix_ids.remove(&mix_id);
                if let Some(mix) = state.mixes.get_mut(&mix_id) {
                    mix.played = false;
                }
            }
            if merge_beats(state, &key(&["skipped", &mix_id.to_string()]), event) {
                state.skipped_mix_ids.remove(&mix_id);
                state.skipped_at_by_mix.remove(&mix_id);
                if let Some(mix) = state.mixes.get_mut(&mix_id) {
                    mix.skipped = false;
                }
            }
        }
        EventType::LastHeard => {
            let mix_id = p.uuid("mix_id")?;
            if merge_beats(state, &key(&["last_heard", &mix_id.to_string()]), event) {
                let heard_at = event.created_at();
                state.pending_last_heard.insert(mix_id, heard_at);
                if let Some(mix) = state.mixes.get_mut(&mix_id) {
                    mix.last_heard_at = Some(heard_at);
                }
            }
        }
        EventType::ReleaseCached => apply_cache_presence(state, event, &p, true)?,
        EventType::ReleaseUncached => apply_cache_presence(state, event, &p, false)?,
        EventType::OriginCookiesSet => apply_origin_cookies_set(state, event, &p)?,
        EventType::FocusedIntentSet => {
            let intent_id = p.uuid("intent_id")?;
            if merge_beats(state, &key(&["focused_intent"]), event) {
                state.focused_intent_id = Some(intent_id);
            }
        }
        EventType::CurrentReleaseSet => {
            let mix_id = match p.raw("mix_id")? {
                Value::Null => None,
                other => Some(parse_uuid(py_str(other, "mix_id")?)?),
            };
            if merge_beats(state, &key(&["current_release"]), event) {
                state.current_release_id = mix_id;
            }
        }
        EventType::ListeningModeSet => {
            let mode = match p.str("mode")? {
                "playing" => ListeningMode::Playing,
                "paused" => ListeningMode::Paused,
                "stopped" => ListeningMode::Stopped,
                other => return Err(bad(format!("unknown listening mode {other:?}"))),
            };
            if merge_beats(state, &key(&["listening_mode"]), event) {
                state.listening_mode = mode;
                state.listening_device_id = Some(event.device_id());
            }
        }
    }
    Ok(effects)
}

/// Optional `intent_id` on `played` / `skipped`: the Intent the Release was retired from.
/// Older writers omit it; the last author wins like the other single-value fields.
fn apply_past_source(state: &mut CatalogState, event: &Event, p: &Payload, mix_id: Uuid) -> Result<()> {
    let Some(raw) = p.0.get("intent_id").filter(|v| !v.is_null()) else {
        return Ok(());
    };
    let intent_id = parse_uuid(py_str(raw, "intent_id")?)?;
    if merge_beats(state, &key(&["past_source", &mix_id.to_string()]), event) {
        state.past_source_intents.insert(mix_id, intent_id);
    }
    Ok(())
}

fn apply_cache_presence(
    state: &mut CatalogState,
    event: &Event,
    p: &Payload,
    held: bool,
) -> Result<()> {
    let mix_id = p.uuid("mix_id")?;
    let holder = event.device_id();
    if merge_beats(
        state,
        &key(&["cache_holder", &mix_id.to_string(), &holder.to_string()]),
        event,
    ) {
        state.cache_holders.insert((mix_id, holder), held);
    }
    Ok(())
}

fn apply_origin_cookies_set(state: &mut CatalogState, event: &Event, p: &Payload) -> Result<()> {
    let hash = p.str("hash")?;
    if hash.is_empty() {
        return Err(bad("hash must be non-empty"));
    }
    let netscape = p.str("netscape")?;
    if netscape.is_empty() {
        return Err(bad("netscape must be non-empty"));
    }
    let kind = p.str("kind")?;
    if kind != "youtube" {
        return Err(bad(format!("origin_cookies_set kind must be youtube, got {kind:?}")));
    }
    let browser = p
        .0
        .get("browser")
        .and_then(Value::as_str)
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(str::to_string);
    let user_agent = p
        .0
        .get("user_agent")
        .and_then(Value::as_str)
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(str::to_string);
    if !merge_beats(state, &key(&["origin_cookie", hash]), event) {
        return Ok(());
    }
    state.origin_cookie_pool.insert(
        hash.to_string(),
        OriginCookieEntry {
            netscape: netscape.to_string(),
            source_device_id: event.device_id(),
            author_time: event.created_at(),
            browser,
            user_agent,
        },
    );
    trim_origin_cookie_pool(state);
    Ok(())
}

fn trim_origin_cookie_pool(state: &mut CatalogState) {
    while state.origin_cookie_pool.len() > ORIGIN_COOKIE_POOL_CAP {
        let Some(oldest_hash) = state
            .origin_cookie_pool
            .iter()
            .min_by(|(h1, e1), (h2, e2)| {
                e1.author_time
                    .cmp(&e2.author_time)
                    .then_with(|| h1.cmp(h2))
            })
            .map(|(hash, _)| hash.clone())
        else {
            break;
        };
        state.origin_cookie_pool.remove(&oldest_hash);
    }
}

fn key(parts: &[&str]) -> String {
    parts.join("\x1f")
}

fn merge_win_for(event: &Event) -> MergeWin {
    MergeWin(event.created_at(), event.device_id(), event.seq(), event.id())
}

/// Last-by author time, then (device_id, seq, event.id).
fn merge_beats(state: &mut CatalogState, key: &str, event: &Event) -> bool {
    let incoming = merge_win_for(event);
    match state.merge_wins.get(key) {
        Some(current) if incoming <= *current => false,
        _ => {
            state.merge_wins.insert(key.to_string(), incoming);
            true
        }
    }
}

fn adjust_available_tag(state: &mut CatalogState, tag: &str, delta: i32) {
    if tag.is_empty() || delta == 0 {
        return;
    }
    let entry = state.available_tags.entry(tag.to_string()).or_insert(0);
    let next = *entry as i32 + delta;
    if next <= 0 {
        state.available_tags.remove(tag);
    } else {
        *entry = next as u32;
    }
}

fn replace_mix_tags_in_available(state: &mut CatalogState, old_tags: &[String], new_tags: &[String]) {
    let old_set: BTreeSet<&str> = old_tags.iter().map(String::as_str).collect();
    let new_set: BTreeSet<&str> = new_tags.iter().map(String::as_str).collect();
    for tag in old_set.difference(&new_set) {
        adjust_available_tag(state, tag, -1);
    }
    for tag in new_set.difference(&old_set) {
        adjust_available_tag(state, tag, 1);
    }
}

fn forget_mix_tags_in_available(state: &mut CatalogState, tags: &[String]) {
    for tag in tags {
        adjust_available_tag(state, tag, -1);
    }
}

fn set_mix_tag_presence(state: &mut CatalogState, mix_id: Uuid, tag: &str, present: bool, event: &Event) {
    if tag.is_empty() {
        return;
    }
    if !merge_beats(state, &key(&["mix_tag", &mix_id.to_string(), tag]), event) {
        return;
    }
    state
        .pending_tag_presence
        .entry(mix_id)
        .or_default()
        .insert(tag.to_string(), present);
    let count_delta = if let Some(mix) = state.mixes.get_mut(&mix_id) {
        let had = mix.tags.iter().any(|t| t == tag);
        let mut tag_set: BTreeSet<String> = mix.tags.iter().cloned().collect();
        if present {
            tag_set.insert(tag.to_string());
        } else {
            tag_set.remove(tag);
        }
        // Sorted for deterministic Catalog regardless of Event apply order.
        mix.tags = normalize_mix_tags(tag_set);
        if present && !had {
            1
        } else if !present && had {
            -1
        } else {
            0
        }
    } else {
        0
    };
    adjust_available_tag(state, tag, count_delta);
}

/// Same-Device causal LWW; cross-Device hybrid (higher position wins inside the near window).
fn playhead_should_apply(
    state: &mut CatalogState,
    mix_id: Uuid,
    event: &Event,
    position: f64,
) -> bool {
    let merge_key = key(&["playhead", &mix_id.to_string()]);
    let incoming = merge_win_for(event);
    let Some(existing) = state.playheads.get(&mix_id).cloned() else {
        state.merge_wins.insert(merge_key, incoming);
        return true;
    };
    let by_time_then_merge = |state: &mut CatalogState| -> bool {
        if event.created_at() > existing.updated_at {
            state.merge_wins.insert(merge_key.clone(), incoming.clone());
            true
        } else if event.created_at() < existing.updated_at {
            false
        } else {
            merge_beats(state, &merge_key, event)
        }
    };
    if existing.device_id == event.device_id() {
        return by_time_then_merge(state);
    }
    let delta = event.created_at().seconds_since(&existing.updated_at).abs();
    if delta <= PLAYHEAD_NEAR_SECONDS {
        if position > existing.position_seconds {
            state.merge_wins.insert(merge_key.clone(), incoming.clone());
            return true;
        }
        if position < existing.position_seconds {
            return false;
        }
    }
    by_time_then_merge(state)
}

fn sequence_without_unknown_mixes(mut sequence: Sequence, mixes: &BTreeMap<Uuid, Mix>) -> Sequence {
    sequence.entries.retain(|e| mixes.contains_key(&e.mix_id));
    renumber(&mut sequence);
    sequence
}

fn renumber(sequence: &mut Sequence) {
    for (index, entry) in sequence.entries.iter_mut().enumerate() {
        entry.position = index as i64;
    }
}

fn assignment_without_unknown_mixes(mut a: Assignment, mixes: &BTreeMap<Uuid, Mix>) -> Assignment {
    a.mix_ids.retain(|id| mixes.contains_key(id));
    a
}

fn flush_pending_intent_projection(state: &mut CatalogState, intent_id: Uuid) {
    if let Some(sequence) = state.pending_sequences.remove(&intent_id) {
        let cleaned = sequence_without_unknown_mixes(sequence, &state.mixes);
        state.sequences.insert(intent_id, cleaned);
    }
    let keys: Vec<(Uuid, Uuid)> = state
        .pending_assignments
        .keys()
        .filter(|(intent, _)| *intent == intent_id)
        .copied()
        .collect();
    for key in keys {
        match state.pending_assignments.remove(&key).flatten() {
            None => {
                state.assignments.remove(&key);
            }
            Some(assignment) => {
                let cleaned = assignment_without_unknown_mixes(assignment, &state.mixes);
                state.assignments.insert(key, cleaned);
            }
        }
    }
}

fn delete_artist(state: &mut CatalogState, artist_id: Uuid) -> Vec<Uuid> {
    state.artists.remove(&artist_id);
    let removed: Vec<Uuid> = state
        .mixes
        .values()
        .filter(|m| m.artist_id == artist_id)
        .map(|m| m.id)
        .collect();
    for id in &removed {
        if let Some(mix) = state.mixes.remove(id) {
            forget_mix_tags_in_available(state, &mix.tags);
        }
        state.playheads.remove(id);
    }
    removed
}

fn strip_mix_ids(state: &mut CatalogState, removed: &BTreeSet<Uuid>) {
    if removed.is_empty() {
        return;
    }
    let strip_seq = |sequence: &mut Sequence| {
        let before = sequence.entries.len();
        sequence.entries.retain(|e| !removed.contains(&e.mix_id));
        if sequence.entries.len() != before {
            renumber(sequence);
        }
    };
    state.sequences.values_mut().for_each(strip_seq);
    state.pending_sequences.values_mut().for_each(strip_seq);
    for a in state.assignments.values_mut() {
        a.mix_ids.retain(|id| !removed.contains(id));
    }
    for a in state.pending_assignments.values_mut().flatten() {
        a.mix_ids.retain(|id| !removed.contains(id));
    }
}

/// Drop a deleted Artist from Intent filters; remove artistless Intents (and advance the
/// intent merge beat so an older upsert cannot resurrect them).
fn strip_deleted_artist_from_intents(
    state: &mut CatalogState,
    event: &Event,
    artist_id: Uuid,
    effects: &mut LocalEffects,
) {
    let affected: Vec<Uuid> = state
        .intents
        .values()
        .filter(|i| i.artist_ids.contains(&artist_id))
        .map(|i| i.id)
        .collect();
    for intent_id in affected {
        let intent = state.intents.get_mut(&intent_id).unwrap();
        let remaining: Vec<Uuid> =
            intent.artist_ids.iter().copied().filter(|a| *a != artist_id).collect();
        if !remaining.is_empty() {
            intent.artist_ids = remaining;
            continue;
        }
        merge_beats(state, &key(&["intent", &intent_id.to_string()]), event);
        state.delete_intent(intent_id);
        state.pending_sequences.remove(&intent_id);
        state.pending_assignments.retain(|(intent, _), _| *intent != intent_id);
        effects.remove_intent_folders.push(intent_id);
    }
}

fn apply_device_paired(
    state: &mut CatalogState,
    event: &Event,
    p: &Payload,
    local_device_id: Uuid,
    now: Stamp,
) -> Result<()> {
    let device_id = p.uuid("id")?;
    if device_id == local_device_id {
        return Ok(());
    }
    let public_key_pem = p.str("public_key_pem")?.to_string();
    let name = p.str("name")?.to_string();
    let priority = match p.get("priority") {
        Some(v) => py_int(v, "priority")?,
        None => DEFAULT_PRIORITY,
    };
    let tls_fp = p.get("tls_cert_fingerprint").and_then(Value::as_str).filter(|s| !s.is_empty());
    let tls_pem = p.get("tls_cert_pem").and_then(Value::as_str).filter(|s| !s.is_empty());

    if state.unpaired_device_ids.contains(&device_id) {
        // Only a local re-pair (QR / short code) may restore trust. Do not advance the
        // trust beat for a foreign pair — that would poison a later local re-pair.
        if event.device_id() != local_device_id {
            return Ok(());
        }
    }
    if !merge_beats(state, &key(&["device_trust", &device_id.to_string()]), event) {
        return Ok(());
    }
    state.unpaired_device_ids.remove(&device_id);
    let existing = state.devices.get(&device_id);
    if existing.is_none() && state.devices.values().any(|d| d.public_key_pem == public_key_pem) {
        return Ok(());
    }
    let pinned_fp = tls_fp
        .map(str::to_string)
        .or_else(|| existing.and_then(|d| d.tls_cert_fingerprint.clone()));
    let pinned_pem = tls_pem
        .map(str::to_string)
        .or_else(|| existing.and_then(|d| d.tls_cert_pem.clone()));
    let paired_at = existing.map(|d| d.paired_at).unwrap_or(now);
    state.devices.insert(
        device_id,
        Device {
            id: device_id,
            name,
            public_key_pem,
            priority,
            paired_at,
            tls_cert_fingerprint: pinned_fp,
            tls_cert_pem: pinned_pem,
        },
    );
    Ok(())
}

/// Self-rename: author may change only their own display `name` (ids/keys untouched).
fn apply_device_renamed(state: &mut CatalogState, event: &Event, p: &Payload) -> Result<()> {
    let device_id = p.uuid("id")?;
    if event.device_id() != device_id {
        return Ok(());
    }
    let name = p.str("name")?.to_string();
    if name.trim().is_empty() {
        return Ok(());
    }
    let Some(device) = state.devices.get_mut(&device_id) else {
        return Ok(());
    };
    device.name = name;
    Ok(())
}

/// Drop trust and hours/assignments for a Peer; Catalog rows stay.
fn revoke_peer(state: &mut CatalogState, device_id: Uuid) {
    state.unpaired_device_ids.insert(device_id);
    state.devices.remove(&device_id);
    for intent in state.intents.values_mut() {
        intent.device_hours.retain(|dh| dh.device_id != device_id);
    }
    state.assignments.retain(|(_, device), _| *device != device_id);
    state.pending_assignments.retain(|(_, device), _| *device != device_id);
    state.cache_holders.retain(|(_, device), _| *device != device_id);
}

fn apply_mix_added(state: &mut CatalogState, p: &Payload, now: Stamp) -> Result<()> {
    let mut mix = decode_mix_added(p, now)?;
    if state.deleted_artists.contains(&mix.artist_id) {
        return Ok(());
    }
    let mix_id = mix.id;
    let existing = state.mixes.get(&mix_id);
    let old_tags = existing.map(|m| m.tags.clone()).unwrap_or_default();
    let mut tags = old_tags.clone();
    let mut stars = existing.and_then(|m| m.stars);
    if let Some(pending) = state.pending_tag_presence.get(&mix_id) {
        tags = normalize_mix_tags(pending.iter().filter(|(_, present)| **present).map(|(t, _)| t));
    }
    if let Some(pending) = state.pending_stars.get(&mix_id) {
        stars = Some(*pending);
    }
    let rejected_now = state.rejected_mix_ids.contains(&mix_id);
    mix.tags = tags;
    mix.stars = stars;
    mix.rejected = rejected_now || existing.map(|m| m.rejected).unwrap_or(false);
    mix.rejected_at = if rejected_now {
        state.rejected_at_by_mix.get(&mix_id).copied()
    } else {
        existing.filter(|m| m.rejected).and_then(|m| m.rejected_at)
    };
    // The sets are the truth (a `past_cleared` removes from them, so `existing` must not revive it).
    mix.played = state.played_mix_ids.contains(&mix_id);
    mix.skipped = state.skipped_mix_ids.contains(&mix_id);
    mix.last_heard_at = state
        .pending_last_heard
        .get(&mix_id)
        .copied()
        .or_else(|| existing.and_then(|m| m.last_heard_at));
    replace_mix_tags_in_available(state, &old_tags, &mix.tags);
    state.mixes.insert(mix_id, mix);
    Ok(())
}

fn apply_intent_upserted(
    state: &mut CatalogState,
    event: &Event,
    p: &Payload,
    now: Stamp,
) -> Result<()> {
    let decoded = decode_intent(p, now)?; // validates the whole payload first
    let intent_id = decoded.id;
    let cleared: Vec<Uuid> = match p.non_null("cleared_device_ids") {
        Some(v) => v
            .as_array()
            .ok_or_else(|| bad("cleared_device_ids must be a list"))?
            .iter()
            .map(|d| parse_uuid(py_str(d, "device_id")?))
            .collect::<Result<_>>()?,
        None => Vec::new(),
    };

    let id_s = intent_id.to_string();
    let meta_wins = merge_beats(state, &key(&["intent", &id_s]), event);
    let existing = state.intents.get(&intent_id);
    let mut hours: Vec<DeviceHours> = existing.map(|i| i.device_hours.clone()).unwrap_or_default();
    let mut hours_changed = false;
    for raw in &decoded.device_hours {
        if state.unpaired_device_ids.contains(&raw.device_id) {
            continue;
        }
        if !merge_beats(state, &key(&["intent_hours", &id_s, &raw.device_id.to_string()]), event) {
            continue;
        }
        match hours.iter_mut().find(|h| h.device_id == raw.device_id) {
            Some(slot) => *slot = raw.clone(),
            None => hours.push(raw.clone()),
        }
        hours_changed = true;
    }
    for device_id in cleared {
        if !merge_beats(state, &key(&["intent_hours", &id_s, &device_id.to_string()]), event) {
            continue;
        }
        let before = hours.len();
        hours.retain(|h| h.device_id != device_id);
        if hours.len() != before {
            hours_changed = true;
        }
    }
    let before = hours.len();
    hours.retain(|h| !state.unpaired_device_ids.contains(&h.device_id));
    if hours.len() != before {
        hours_changed = true;
    }

    if meta_wins {
        let mut intent = decoded;
        intent.device_hours = hours;
        intent.artist_ids.retain(|a| !state.deleted_artists.contains(a));
        state.intents.insert(intent_id, intent);
        flush_pending_intent_projection(state, intent_id);
    } else if hours_changed {
        if let Some(intent) = state.intents.get_mut(&intent_id) {
            intent.device_hours = hours;
        }
    }
    Ok(())
}
