//! Event wire model, Python-compatible signed bytes, sign / verify.
//!
//! Interop-critical: `canonical_bytes` must equal Python
//! `json.dumps(body, sort_keys=True, separators=(",", ":")).encode()` for
//! `agent._event_bytes` (ensure_ascii escapes, `isoformat()` author time, float `repr`).

use std::cmp::Ordering;
use std::fmt;

use base64::engine::general_purpose::STANDARD as B64;
use base64::Engine;
use ed25519_dalek::pkcs8::DecodePublicKey;
use ed25519_dalek::{Signature, Signer, SigningKey, Verifier, VerifyingKey};
use serde::de::Error as _;
use serde::{Deserialize, Deserializer, Serialize, Serializer};
use serde_json::{Map, Value};
use time::{Date, Month, OffsetDateTime, PrimitiveDateTime, Time, UtcOffset};
use uuid::Uuid;

use crate::catalog::{CoreError, Result};

/// Same string values as Python `events.EventType`.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum EventType {
    ArtistAdded,
    ArtistUpdated,
    ArtistDeleted,
    MixAdded,
    MixTagged,
    MixTagAdded,
    MixTagRemoved,
    MixRated,
    MixRejected,
    MixUnrejected,
    IntentUpserted,
    IntentDeleted,
    SequenceBuilt,
    AssignmentSet,
    AssignmentCleared,
    Played,
    Skipped,
    PastCleared,
    Playhead,
    LastHeard,
    DevicePaired,
    DeviceUnpaired,
    DeviceRenamed,
    ReleaseCached,
    ReleaseUncached,
    OriginCookiesSet,
    FocusedIntentSet,
    CurrentReleaseSet,
    ListeningModeSet,
}

const TYPES: [(EventType, &str); 29] = [
    (EventType::ArtistAdded, "artist_added"),
    (EventType::ArtistUpdated, "artist_updated"),
    (EventType::ArtistDeleted, "artist_deleted"),
    (EventType::MixAdded, "mix_added"),
    (EventType::MixTagged, "mix_tagged"),
    (EventType::MixTagAdded, "mix_tag_added"),
    (EventType::MixTagRemoved, "mix_tag_removed"),
    (EventType::MixRated, "mix_rated"),
    (EventType::MixRejected, "mix_rejected"),
    (EventType::MixUnrejected, "mix_unrejected"),
    (EventType::IntentUpserted, "intent_upserted"),
    (EventType::IntentDeleted, "intent_deleted"),
    (EventType::SequenceBuilt, "sequence_built"),
    (EventType::AssignmentSet, "assignment_set"),
    (EventType::AssignmentCleared, "assignment_cleared"),
    (EventType::Played, "played"),
    (EventType::Skipped, "skipped"),
    (EventType::PastCleared, "past_cleared"),
    (EventType::Playhead, "playhead"),
    (EventType::LastHeard, "last_heard"),
    (EventType::DevicePaired, "device_paired"),
    (EventType::DeviceUnpaired, "device_unpaired"),
    (EventType::DeviceRenamed, "device_renamed"),
    (EventType::ReleaseCached, "release_cached"),
    (EventType::ReleaseUncached, "release_uncached"),
    (EventType::OriginCookiesSet, "origin_cookies_set"),
    (EventType::FocusedIntentSet, "focused_intent_set"),
    (EventType::CurrentReleaseSet, "current_release_set"),
    (EventType::ListeningModeSet, "listening_mode_set"),
];

impl EventType {
    pub fn as_str(self) -> &'static str {
        TYPES.iter().find(|(t, _)| *t == self).map(|(_, s)| *s).unwrap()
    }

    pub fn parse(raw: &str) -> Option<Self> {
        TYPES.iter().find(|(_, s)| *s == raw).map(|(t, _)| *t)
    }
}

impl Serialize for EventType {
    fn serialize<S: Serializer>(&self, s: S) -> std::result::Result<S::Ok, S::Error> {
        s.serialize_str(self.as_str())
    }
}

impl<'de> Deserialize<'de> for EventType {
    fn deserialize<D: Deserializer<'de>>(d: D) -> std::result::Result<Self, D::Error> {
        let raw = String::deserialize(d)?;
        Self::parse(&raw).ok_or_else(|| D::Error::custom(format!("unknown event type {raw:?}")))
    }
}

/// A Python `datetime` as the Event log sees it: naive (the `utcnow` default) or
/// offset-aware. Ordering compares the UTC instant, like Python for same-kind values.
#[derive(Debug, Clone, Copy)]
pub struct Stamp {
    wall: PrimitiveDateTime,
    offset: Option<UtcOffset>,
}

impl Stamp {
    /// Naive UTC "now" with microsecond precision (`datetime.utcnow()`).
    pub fn utcnow() -> Self {
        let now = OffsetDateTime::now_utc();
        let micros = now.nanosecond() / 1_000;
        let wall = PrimitiveDateTime::new(
            now.date(),
            Time::from_hms_micro(now.hour(), now.minute(), now.second(), micros).unwrap(),
        );
        Self { wall, offset: None }
    }

    pub fn naive(wall: PrimitiveDateTime) -> Self {
        Self { wall, offset: None }
    }

    pub fn is_aware(&self) -> bool {
        self.offset.is_some()
    }

    /// `datetime.fromisoformat` / pydantic input (`T` or space separator, `Z` or `±HH:MM`).
    pub fn parse(raw: &str) -> Result<Self> {
        let bad = || CoreError::BadEvent(format!("bad datetime {raw:?}"));
        let b = raw.as_bytes();
        if b.len() < 19 || !raw.is_ascii() {
            return Err(bad());
        }
        let num = |range: std::ops::Range<usize>| -> Result<u32> {
            raw[range].parse::<u32>().map_err(|_| bad())
        };
        if b[4] != b'-' || b[7] != b'-' || !(b[10] == b'T' || b[10] == b' ') {
            return Err(bad());
        }
        if b[13] != b':' || b[16] != b':' {
            return Err(bad());
        }
        let (year, month, day) = (num(0..4)? as i32, num(5..7)?, num(8..10)?);
        let (hour, minute, second) = (num(11..13)?, num(14..16)?, num(17..19)?);
        let mut micros = 0u32;
        let mut rest = &raw[19..];
        if let Some(frac) = rest.strip_prefix('.') {
            let end = frac.find(|c: char| !c.is_ascii_digit()).unwrap_or(frac.len());
            if end == 0 {
                return Err(bad());
            }
            let digits = &frac[..end];
            let mut padded = digits.chars().take(6).collect::<String>();
            while padded.len() < 6 {
                padded.push('0');
            }
            micros = padded.parse().map_err(|_| bad())?;
            rest = &frac[end..];
        }
        let offset = match rest {
            "" => None,
            "Z" | "z" => Some(UtcOffset::UTC),
            tz if (tz.starts_with('+') || tz.starts_with('-')) && tz.len() == 6 && &tz[3..4] == ":" => {
                let sign = if tz.starts_with('-') { -1 } else { 1 };
                let h: i8 = tz[1..3].parse().map_err(|_| bad())?;
                let m: i8 = tz[4..6].parse().map_err(|_| bad())?;
                Some(UtcOffset::from_hms(sign * h, sign * m, 0).map_err(|_| bad())?)
            }
            _ => return Err(bad()),
        };
        let date = Date::from_calendar_date(
            year,
            Month::try_from(month as u8).map_err(|_| bad())?,
            day as u8,
        )
        .map_err(|_| bad())?;
        let time = Time::from_hms_micro(hour as u8, minute as u8, second as u8, micros)
            .map_err(|_| bad())?;
        Ok(Self {
            wall: PrimitiveDateTime::new(date, time),
            offset,
        })
    }

    /// Python `datetime.isoformat()`: fractional part only when microseconds != 0.
    pub fn isoformat(&self) -> String {
        let mut out = self.naive_isoformat();
        if let Some(offset) = self.offset {
            let secs = offset.whole_seconds();
            let sign = if secs < 0 { '-' } else { '+' };
            let abs = secs.abs();
            out.push_str(&format!("{sign}{:02}:{:02}", abs / 3600, (abs % 3600) / 60));
        }
        out
    }

    /// Pydantic JSON style: like `isoformat`, but UTC is written `Z`.
    pub fn wire(&self) -> String {
        match self.offset {
            Some(offset) if offset.whole_seconds() == 0 => format!("{}Z", self.naive_isoformat()),
            _ => self.isoformat(),
        }
    }

    fn naive_isoformat(&self) -> String {
        let d = self.wall.date();
        let t = self.wall.time();
        let mut out = format!(
            "{:04}-{:02}-{:02}T{:02}:{:02}:{:02}",
            d.year(),
            u8::from(d.month()),
            d.day(),
            t.hour(),
            t.minute(),
            t.second()
        );
        let micros = t.microsecond();
        if micros != 0 {
            out.push_str(&format!(".{micros:06}"));
        }
        out
    }

    /// Microseconds since the epoch of the UTC instant (naive values are taken as UTC).
    pub fn utc_micros(&self) -> i128 {
        let mut dt = self.wall.assume_utc();
        if let Some(offset) = self.offset {
            dt = self.wall.assume_offset(offset);
        }
        dt.unix_timestamp() as i128 * 1_000_000 + (dt.nanosecond() / 1_000) as i128
    }

    /// Normalize to naive UTC (Python `_as_naive_utc`).
    pub fn as_naive_utc(&self) -> Self {
        match self.offset {
            None => *self,
            Some(offset) => {
                let utc = self.wall.assume_offset(offset).to_offset(UtcOffset::UTC);
                Self {
                    wall: PrimitiveDateTime::new(utc.date(), utc.time()),
                    offset: None,
                }
            }
        }
    }

    /// `datetime + timedelta(seconds=n)` (whole seconds; the offset, if any, is kept).
    pub fn plus_seconds(&self, seconds: i64) -> Self {
        Self {
            wall: self.wall + time::Duration::seconds(seconds),
            offset: self.offset,
        }
    }

    pub fn seconds_since(&self, other: &Stamp) -> f64 {
        (self.utc_micros() - other.utc_micros()) as f64 / 1_000_000.0
    }
}

impl PartialEq for Stamp {
    fn eq(&self, other: &Self) -> bool {
        self.utc_micros() == other.utc_micros()
    }
}
impl Eq for Stamp {}
impl PartialOrd for Stamp {
    fn partial_cmp(&self, other: &Self) -> Option<Ordering> {
        Some(self.cmp(other))
    }
}
impl Ord for Stamp {
    fn cmp(&self, other: &Self) -> Ordering {
        self.utc_micros().cmp(&other.utc_micros())
    }
}

impl Serialize for Stamp {
    fn serialize<S: Serializer>(&self, s: S) -> std::result::Result<S::Ok, S::Error> {
        s.serialize_str(&self.wire())
    }
}

impl<'de> Deserialize<'de> for Stamp {
    fn deserialize<D: Deserializer<'de>>(d: D) -> std::result::Result<Self, D::Error> {
        let raw = String::deserialize(d)?;
        Stamp::parse(&raw).map_err(|e| D::Error::custom(e.to_string()))
    }
}

/// Wire / durable row shape: same field order as pydantic `Event.model_dump_json()`.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Event {
    id: Uuid,
    #[serde(rename = "type")]
    event_type: EventType,
    device_id: Uuid,
    created_at: Stamp,
    #[serde(default)]
    seq: i64,
    #[serde(default = "empty_payload")]
    payload: Value,
    #[serde(default)]
    signature: Option<String>,
}

fn empty_payload() -> Value {
    Value::Object(Map::new())
}

impl Event {
    pub fn new(
        id: Uuid,
        event_type: EventType,
        device_id: Uuid,
        created_at: Stamp,
        seq: i64,
        payload: Value,
    ) -> Self {
        Self {
            id,
            event_type,
            device_id,
            created_at,
            seq,
            payload,
            signature: None,
        }
    }

    pub fn id(&self) -> Uuid {
        self.id
    }
    pub fn event_type(&self) -> EventType {
        self.event_type
    }
    pub fn device_id(&self) -> Uuid {
        self.device_id
    }
    pub fn created_at(&self) -> Stamp {
        self.created_at
    }
    pub fn seq(&self) -> i64 {
        self.seq
    }
    pub fn payload(&self) -> &Value {
        &self.payload
    }
    pub fn signature(&self) -> Option<&str> {
        self.signature.as_deref()
    }

    /// Mutable payload (tests tamper with signed Events through this).
    pub fn payload_mut(&mut self) -> &mut Value {
        &mut self.payload
    }

    /// Durable / Peer-pull wire JSON. Floats use Python `repr` (same as [`Self::signed_bytes`])
    /// so a parse→re-serialize round-trip does not change signed payload digits — `serde_json`'s
    /// default float formatting (e.g. `2975.106` vs `2975.1059999999998`) breaks Peer verify.
    pub fn to_wire_json(&self) -> Result<String> {
        let mut body = Map::new();
        body.insert("id".into(), Value::String(self.id.to_string()));
        body.insert("type".into(), Value::String(self.event_type.as_str().into()));
        body.insert("device_id".into(), Value::String(self.device_id.to_string()));
        body.insert("created_at".into(), Value::String(self.created_at.wire()));
        body.insert("seq".into(), Value::from(self.seq));
        body.insert("payload".into(), self.payload.clone());
        if let Some(sig) = &self.signature {
            body.insert("signature".into(), Value::String(sig.clone()));
        }
        let mut out = String::new();
        write_canonical(&Value::Object(body), &mut out);
        Ok(out)
    }

    pub fn from_wire_json(raw: &str) -> Result<Self> {
        let event: Event = serde_json::from_str(raw)
            .map_err(|e| CoreError::BadEvent(format!("bad event json: {e}")))?;
        if !event.payload.is_object() {
            return Err(CoreError::BadEvent("event payload must be an object".into()));
        }
        Ok(event)
    }

    /// Python `agent._event_bytes(event)`.
    pub fn signed_bytes(&self) -> Vec<u8> {
        let mut body = Map::new();
        body.insert("id".into(), Value::String(self.id.to_string()));
        body.insert("type".into(), Value::String(self.event_type.as_str().into()));
        body.insert("device_id".into(), Value::String(self.device_id.to_string()));
        body.insert("created_at".into(), Value::String(self.created_at.isoformat()));
        body.insert("seq".into(), Value::from(self.seq));
        body.insert("payload".into(), self.payload.clone());
        let mut out = String::new();
        write_canonical(&Value::Object(body), &mut out);
        out.into_bytes()
    }

    /// Python `DeviceAgent._sign`: base64(Ed25519(signed_bytes)).
    pub fn sign(&mut self, key: &SigningKey) {
        let signature = key.sign(&self.signed_bytes());
        self.signature = Some(B64.encode(signature.to_bytes()));
    }

    /// Python `DeviceAgent._verify`: false without a signature or on mismatch.
    pub fn verify(&self, public_key_pem: &str) -> bool {
        let Some(raw) = self.signature.as_deref() else {
            return false;
        };
        let Ok(key) = VerifyingKey::from_public_key_pem(public_key_pem) else {
            return false;
        };
        let Ok(bytes) = B64.decode(raw) else {
            return false;
        };
        let Ok(signature) = Signature::from_slice(&bytes) else {
            return false;
        };
        key.verify(&self.signed_bytes(), &signature).is_ok()
    }
}

impl fmt::Display for Event {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "{} {} seq={} by {}", self.id, self.event_type.as_str(), self.seq, self.device_id)
    }
}

/// `json.dumps(value, sort_keys=True, separators=(",", ":"))` with Python's default
/// `ensure_ascii=True` and float `repr`.
pub(crate) fn write_canonical(value: &Value, out: &mut String) {
    match value {
        Value::Null => out.push_str("null"),
        Value::Bool(true) => out.push_str("true"),
        Value::Bool(false) => out.push_str("false"),
        Value::Number(n) => {
            if let Some(i) = n.as_i64() {
                out.push_str(&i.to_string());
            } else if let Some(u) = n.as_u64() {
                out.push_str(&u.to_string());
            } else {
                out.push_str(&python_float_repr(n.as_f64().unwrap_or(f64::NAN)));
            }
        }
        Value::String(s) => write_python_string(s, out),
        Value::Array(items) => {
            out.push('[');
            for (i, item) in items.iter().enumerate() {
                if i > 0 {
                    out.push(',');
                }
                write_canonical(item, out);
            }
            out.push(']');
        }
        Value::Object(map) => {
            let mut keys: Vec<&String> = map.keys().collect();
            keys.sort();
            out.push('{');
            for (i, key) in keys.into_iter().enumerate() {
                if i > 0 {
                    out.push(',');
                }
                write_python_string(key, out);
                out.push(':');
                write_canonical(&map[key], out);
            }
            out.push('}');
        }
    }
}

fn write_python_string(s: &str, out: &mut String) {
    out.push('"');
    for c in s.chars() {
        match c {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            '\u{8}' => out.push_str("\\b"),
            '\u{c}' => out.push_str("\\f"),
            ' '..='~' => out.push(c),
            _ => {
                let mut units = [0u16; 2];
                for unit in c.encode_utf16(&mut units) {
                    out.push_str(&format!("\\u{unit:04x}"));
                }
            }
        }
    }
    out.push('"');
}

/// CPython `float.__repr__` (shortest round-trip digits; exponent form outside 1e-4..1e16).
pub(crate) fn python_float_repr(f: f64) -> String {
    if f.is_nan() {
        return "NaN".into();
    }
    if f.is_infinite() {
        return if f > 0.0 { "Infinity".into() } else { "-Infinity".into() };
    }
    if f == 0.0 {
        return if f.is_sign_negative() { "-0.0".into() } else { "0.0".into() };
    }
    // `{:e}` yields the shortest round-trip digits: "d.ddde<exp>".
    let sci = format!("{:e}", f.abs());
    let (mantissa, exp) = sci.split_once('e').unwrap();
    let exp: i32 = exp.parse().unwrap();
    let digits: String = mantissa.chars().filter(|c| *c != '.').collect();
    let sign = if f < 0.0 { "-" } else { "" };
    if (-4..16).contains(&exp) {
        let point = exp + 1; // digits before the decimal point
        let body = if point <= 0 {
            format!("0.{}{}", "0".repeat((-point) as usize), digits)
        } else if digits.len() as i32 <= point {
            format!("{}{}.0", digits, "0".repeat((point - digits.len() as i32) as usize))
        } else {
            format!("{}.{}", &digits[..point as usize], &digits[point as usize..])
        };
        format!("{sign}{body}")
    } else {
        let frac = if digits.len() > 1 {
            format!(".{}", &digits[1..])
        } else {
            String::new()
        };
        let exp_sign = if exp < 0 { '-' } else { '+' };
        format!("{sign}{}{frac}e{exp_sign}{:02}", &digits[..1], exp.abs())
    }
}
