//! Intent Device-core verbs: snapshot / sequence reads and create / update / delete /
//! setHours / refreshSequence writes (Python `DeviceCoreApi` Intent surface).
//!
//! Reads paint the Flutter Intents tab. Writes append `INTENT_UPSERTED` / `INTENT_DELETED`
//! then rebuild that Intent's Sequence + Assignments (same as Catalog maintenance
//! `INTENT_UPSERT` / `INTENT_DELETE`).

use rand_core::{OsRng, RngCore};
use serde_json::{json, Map, Value};
use uuid::Uuid;

use crate::catalog::Result;
use crate::event::{EventType, Stamp};
use crate::playback::{is_soft_rejected, refuse, Listen};
use crate::projection::{
    Assignment, CatalogState, DeviceHours, Intent, Mix, StarDistribution, UNTAGGED_TAG,
};
use crate::sequence;

const DEFAULT_PLATFORMS: [&str; 4] = ["soundcloud", "hearthisat", "bandcamp", "youtube"];

/// Well-known Explore Intent id (Python `EXPLORE_INTENT_ID`) so independently seeded
/// Devices merge to one Explore on pair.
pub(crate) const EXPLORE_INTENT_ID: Uuid = Uuid::from_u128(0x0000_0000_0000_4000_8000_0000_0000_0001);
pub(crate) const EXPLORE_SEED: i64 = 1;
pub(crate) const EXPLORE_DEFAULT_BUDGET_SECONDS: i64 = 8 * 3600;

fn explore_distribution() -> StarDistribution {
    StarDistribution {
        five: 0.1,
        four: 0.1,
        three: 0.1,
        two: 0.1,
        one: 0.1,
        unrated: 0.5,
    }
}

fn default_distribution() -> StarDistribution {
    StarDistribution {
        five: 0.3,
        four: 0.2,
        three: 0.1,
        two: 0.05,
        one: 0.05,
        unrated: 0.3,
    }
}

fn random_seed() -> i64 {
    (OsRng.next_u32() & 0x7fff_ffff) as i64
}

/// Additive coverage for one device Assignment on an Intent.
fn coverage_entry(state: &CatalogState, assignment: &Assignment) -> Value {
    let assigned_seconds: i64 = assignment
        .mix_ids
        .iter()
        .filter_map(|id| state.mixes.get(id))
        .map(|m| m.duration_seconds)
        .sum();
    json!({
        "device_id": assignment.device_id.to_string(),
        "mix_count": assignment.mix_ids.len(),
        "assigned_seconds": assigned_seconds,
    })
}

fn hours_json(dh: &DeviceHours) -> Value {
    json!({
        "device_id": dh.device_id.to_string(),
        "budget_seconds": dh.budget_seconds,
        "expires_at": dh.expires_at.map(|at| at.isoformat()),
    })
}

/// One Intent row for `intentsSnapshot` (Python `intent_row` + additive `coverage`).
pub(crate) fn intent_row(state: &CatalogState, intent: &Intent) -> Value {
    let coverage: Vec<Value> = state
        .assignments
        .iter()
        .filter(|((intent_id, _), _)| *intent_id == intent.id)
        .map(|(_, assignment)| coverage_entry(state, assignment))
        .collect();
    json!({
        "id": intent.id.to_string(),
        "name": intent.name,
        "tags": intent.tags,
        "artist_ids": intent.artist_ids.iter().map(Uuid::to_string).collect::<Vec<_>>(),
        "platforms": intent.platforms,
        "distribution": {
            "five": intent.distribution.five,
            "four": intent.distribution.four,
            "three": intent.distribution.three,
            "two": intent.distribution.two,
            "one": intent.distribution.one,
            "unrated": intent.distribution.unrated,
        },
        "seed": intent.seed,
        "device_hours": intent.device_hours.iter().map(hours_json).collect::<Vec<_>>(),
        "adhoc": intent.adhoc,
        "coverage": coverage,
    })
}

/// `intentsSnapshot`: Intent list + Catalog devices (including local) for the hours picker.
pub(crate) fn intents_snapshot(state: &CatalogState) -> Value {
    let mut intents: Vec<&Intent> = state.intents.values().collect();
    intents.sort_by(|a, b| a.name.cmp(&b.name).then(a.id.cmp(&b.id)));
    let devices: Vec<Value> = state
        .devices
        .values()
        .map(|d| {
            json!({
                "id": d.id.to_string(),
                "name": d.name,
            })
        })
        .collect();
    json!({
        "intents": intents.into_iter().map(|i| intent_row(state, i)).collect::<Vec<_>>(),
        "devices": devices,
    })
}

fn encode_intent(intent: &Intent, cleared_device_ids: &[Uuid]) -> Value {
    let mut payload = json!({
        "id": intent.id.to_string(),
        "name": intent.name,
        "tags": intent.tags,
        "artist_ids": intent.artist_ids.iter().map(Uuid::to_string).collect::<Vec<_>>(),
        "platforms": intent.platforms,
        "distribution": {
            "five": intent.distribution.five,
            "four": intent.distribution.four,
            "three": intent.distribution.three,
            "two": intent.distribution.two,
            "one": intent.distribution.one,
            "unrated": intent.distribution.unrated,
        },
        "device_hours": intent.device_hours.iter().map(hours_json).collect::<Vec<_>>(),
        "seed": intent.seed,
        "adhoc": intent.adhoc,
    });
    if !cleared_device_ids.is_empty() {
        payload.as_object_mut().unwrap().insert(
            "cleared_device_ids".into(),
            json!(cleared_device_ids
                .iter()
                .map(Uuid::to_string)
                .collect::<Vec<_>>()),
        );
    }
    payload
}

fn parse_uuid_list(raw: Option<&Value>, key: &str) -> Result<Vec<Uuid>> {
    let Some(v) = raw.filter(|v| !v.is_null()) else {
        return Ok(Vec::new());
    };
    let arr = v
        .as_array()
        .ok_or_else(|| refuse(format!("{key} must be an array")))?;
    arr.iter()
        .map(|item| {
            let s = item
                .as_str()
                .ok_or_else(|| refuse(format!("{key} entries must be UUID strings")))?;
            Uuid::parse_str(s).map_err(|_| refuse(format!("{key} entry is not a UUID")))
        })
        .collect()
}

fn parse_string_list(raw: Option<&Value>, key: &str) -> Result<Vec<String>> {
    let Some(v) = raw.filter(|v| !v.is_null()) else {
        return Ok(Vec::new());
    };
    let arr = v
        .as_array()
        .ok_or_else(|| refuse(format!("{key} must be an array")))?;
    arr.iter()
        .map(|item| {
            item.as_str()
                .map(str::to_string)
                .ok_or_else(|| refuse(format!("{key} entries must be strings")))
        })
        .collect()
}

fn parse_distribution(raw: Option<&Value>) -> Result<StarDistribution> {
    let Some(v) = raw.filter(|v| !v.is_null()) else {
        return Ok(default_distribution());
    };
    let map = v
        .as_object()
        .ok_or_else(|| refuse("distribution must be an object"))?;
    let get = |key: &str, default: f64| -> Result<f64> {
        match map.get(key) {
            None => Ok(default),
            Some(n) => n
                .as_f64()
                .ok_or_else(|| refuse(format!("distribution.{key} is not a number"))),
        }
    };
    let dist = StarDistribution {
        five: get("five", 0.3)?,
        four: get("four", 0.2)?,
        three: get("three", 0.1)?,
        two: get("two", 0.05)?,
        one: get("one", 0.05)?,
        unrated: get("unrated", 0.3)?,
    };
    let total = dist.five + dist.four + dist.three + dist.two + dist.one + dist.unrated;
    if (total - 1.0).abs() > 1e-6 {
        return Err(refuse(format!("star distribution must sum to 1.0, got {total}")));
    }
    Ok(dist)
}

fn parse_platforms(raw: Option<&Value>) -> Result<Vec<String>> {
    match raw.filter(|v| !v.is_null()) {
        None => Ok(DEFAULT_PLATFORMS.iter().map(|s| (*s).to_string()).collect()),
        Some(v) => {
            let list = parse_string_list(Some(v), "platforms")?;
            if list.is_empty() {
                return Err(refuse("platforms must include at least one source"));
            }
            Ok(list)
        }
    }
}

/// Bridge `deviceHours` entries: `{deviceId, budgetSeconds, expiresAt?}`.
fn parse_device_hours_arg(raw: Option<&Value>) -> Result<Vec<DeviceHours>> {
    let Some(v) = raw.filter(|v| !v.is_null()) else {
        return Ok(Vec::new());
    };
    let arr = v
        .as_array()
        .ok_or_else(|| refuse("deviceHours must be an array"))?;
    let mut out = Vec::with_capacity(arr.len());
    for entry in arr {
        let map = entry
            .as_object()
            .ok_or_else(|| refuse("deviceHours entry must be an object"))?;
        let device_id = map
            .get("deviceId")
            .and_then(Value::as_str)
            .ok_or_else(|| refuse("deviceHours.deviceId required"))
            .and_then(|s| {
                Uuid::parse_str(s).map_err(|_| refuse("deviceHours.deviceId is not a UUID"))
            })?;
        let budget_seconds = map
            .get("budgetSeconds")
            .and_then(|n| n.as_i64().or_else(|| n.as_u64().map(|u| u as i64)))
            .ok_or_else(|| refuse("deviceHours.budgetSeconds required"))?;
        if budget_seconds <= 0 {
            return Err(refuse("deviceHours.budgetSeconds must be > 0"));
        }
        let expires_at = match map.get("expiresAt").filter(|v| !v.is_null()) {
            None => None,
            Some(Value::String(s)) if s.is_empty() => None,
            Some(Value::String(s)) => Some(
                Stamp::parse(s)
                    .map(|t| t.as_naive_utc())
                    .map_err(|_| refuse("deviceHours.expiresAt is not a datetime"))?,
            ),
            Some(_) => {
                return Err(refuse("deviceHours.expiresAt must be an ISO datetime string"))
            }
        };
        out.push(DeviceHours {
            device_id,
            budget_seconds,
            expires_at,
        });
    }
    Ok(out)
}

impl Listen<'_> {
    fn require_intent(&self, intent_id: Uuid) -> Result<&Intent> {
        self.j
            .state()
            .intents
            .get(&intent_id)
            .ok_or_else(|| refuse(format!("unknown intent {intent_id}")))
    }

    fn require_known_devices(&self, device_ids: &[Uuid]) -> Result<()> {
        let state = self.j.state();
        let unknown: Vec<_> = device_ids
            .iter()
            .filter(|id| !state.devices.contains_key(id))
            .copied()
            .collect();
        if unknown.is_empty() {
            return Ok(());
        }
        let bad = unknown
            .iter()
            .map(Uuid::to_string)
            .collect::<Vec<_>>()
            .join(", ");
        Err(refuse(format!("unknown device_id(s) for hours: {bad}")))
    }

    fn require_known_artists(&self, artist_ids: &[Uuid]) -> Result<()> {
        let state = self.j.state();
        for artist_id in artist_ids {
            if !state.artists.contains_key(artist_id) {
                return Err(refuse(format!("unknown artist {artist_id}")));
            }
        }
        Ok(())
    }

    fn files_len(&self) -> usize {
        let state = self.j.state();
        self.cache.local_ids(&state.mixes).len()
    }

    fn fill_flag(&self) -> bool {
        // Best-effort: Shell only uses this as a hint; Cache section notices follow.
        false
    }

    fn intent_ok_reply(&self, intent: &Intent) -> Value {
        json!({
            "ok": true,
            "intent": { "id": intent.id.to_string(), "name": intent.name },
            "files": self.files_len(),
            "fill_in_progress": self.fill_flag(),
        })
    }

    /// Full redraw of one Intent's Sequence + Assignments (create / Regenerate / seed).
    fn rebuild_one_intent(&mut self, intent_id: Uuid) -> Result<()> {
        let drafts = {
            let state = self.j.state();
            match state.intents.get(&intent_id) {
                Some(intent) => sequence::rebuild_drafts(state, intent),
                None => return Ok(()),
            }
        };
        for (event_type, payload) in drafts {
            self.append(event_type, payload)?;
        }
        Ok(())
    }

    /// Keep matching Sequence entries in order, drop non-matching, append until budget
    /// (edit / setHours / expired hours).
    fn fillup_one_intent(&mut self, intent_id: Uuid) -> Result<()> {
        let drafts = {
            let state = self.j.state();
            match state.intents.get(&intent_id) {
                Some(intent) => sequence::fillup_drafts(state, intent, None, None),
                None => return Ok(()),
            }
        };
        for (event_type, payload) in drafts {
            self.append(event_type, payload)?;
        }
        Ok(())
    }

    fn upsert_intent(
        &mut self,
        intent: &Intent,
        cleared_device_ids: &[Uuid],
        fill: bool,
        rebuild: bool,
    ) -> Result<()> {
        let _defer = self.fill.defer_nudge();
        self.append(
            EventType::IntentUpserted,
            encode_intent(intent, cleared_device_ids),
        )?;
        if rebuild {
            self.rebuild_one_intent(intent.id)?;
        } else {
            self.fillup_one_intent(intent.id)?;
        }
        self.prune_unassigned_files();
        if fill {
            self.request_fill();
        }
        Ok(())
    }

    fn upsert_intent_and_rebuild(
        &mut self,
        intent: &Intent,
        cleared_device_ids: &[Uuid],
        fill: bool,
    ) -> Result<()> {
        self.upsert_intent(intent, cleared_device_ids, fill, true)
    }

    fn upsert_intent_and_fillup(
        &mut self,
        intent: &Intent,
        cleared_device_ids: &[Uuid],
        fill: bool,
    ) -> Result<()> {
        self.upsert_intent(intent, cleared_device_ids, fill, false)
    }

    /// `intentSequence`: Shared sequence + per-device assignments (Python snapshot).
    pub(crate) fn intent_sequence(&self, intent_id: Uuid) -> Result<Value> {
        let state = self.j.state();
        let sequence = state
            .sequences
            .get(&intent_id)
            .ok_or_else(|| refuse(format!("sequence not found for intent {intent_id}")))?;
        let local = self.assignment(intent_id);
        let assigned_ids: std::collections::BTreeSet<Uuid> = local
            .map(|a| a.mix_ids.iter().copied().collect())
            .unwrap_or_default();
        let now = self.now();
        let (downloads, failures) = self.fill.row_chrome();
        let local_ids: std::collections::BTreeSet<Uuid> =
            self.cache.local_ids(&state.mixes).into_iter().collect();

        let entries: Vec<Value> = sequence
            .entries
            .iter()
            .map(|entry| {
                let in_local = assigned_ids.contains(&entry.mix_id);
                let mix = state.mixes.get(&entry.mix_id);
                let mut row = Map::new();
                row.insert("mix_id".into(), json!(entry.mix_id.to_string()));
                row.insert("position".into(), json!(entry.position));
                row.insert("bucket".into(), json!(entry.bucket));
                match mix {
                    None => {
                        row.insert("artist".into(), Value::Null);
                        row.insert("artist_url".into(), Value::Null);
                        row.insert("title".into(), Value::Null);
                        row.insert("url".into(), Value::Null);
                        row.insert("platform".into(), Value::Null);
                        row.insert("duration_seconds".into(), Value::Null);
                        row.insert("release_year".into(), Value::Null);
                        row.insert("has_cover".into(), json!(false));
                        row.insert(
                            "cache_status".into(),
                            json!(if in_local { "pending" } else { "later" }),
                        );
                        row.insert("rejected".into(), json!(false));
                        row.insert("soft_rejected".into(), json!(false));
                    }
                    Some(mix) => {
                        let artist = state.artists.get(&mix.artist_id);
                        let soft = is_soft_rejected(mix, now);
                        let status = cache_status_for(
                            mix,
                            &local_ids,
                            &downloads,
                            &failures,
                            in_local,
                        );
                        row.insert(
                            "artist".into(),
                            json!(artist.map_or("Unknown", |a| a.name.as_str())),
                        );
                        row.insert("artist_url".into(), json!(artist.map(|a| a.url.clone())));
                        row.insert("title".into(), json!(mix.title));
                        row.insert("url".into(), json!(mix.url));
                        row.insert("platform".into(), json!(mix.platform));
                        row.insert("duration_seconds".into(), json!(mix.duration_seconds));
                        row.insert("release_year".into(), json!(mix.release_year));
                        row.insert(
                            "has_cover".into(),
                            json!(
                                self.cache.has_cover(mix.id)
                                    || mix
                                        .cover_url
                                        .as_deref()
                                        .is_some_and(|u| !u.is_empty())
                            ),
                        );
                        row.insert("cache_status".into(), json!(status));
                        row.insert("rejected".into(), json!(mix.rejected));
                        row.insert("soft_rejected".into(), json!(soft));
                    }
                }
                Value::Object(row)
            })
            .collect();

        let device_name = |id: Uuid| -> Option<String> {
            state.devices.get(&id).map(|d| d.name.clone())
        };
        let assignment_json = |a: &Assignment| {
            json!({
                "device_id": a.device_id.to_string(),
                "device_name": device_name(a.device_id),
                "mix_ids": a.mix_ids.iter().map(Uuid::to_string).collect::<Vec<_>>(),
                "budget_seconds": a.budget_seconds,
            })
        };
        let assignments: Vec<Value> = state
            .assignments
            .iter()
            .filter(|((iid, _), _)| *iid == intent_id)
            .map(|(_, a)| assignment_json(a))
            .collect();

        Ok(json!({
            "intent_id": sequence.intent_id.to_string(),
            "entries": entries,
            "assignment": local.map(assignment_json),
            "assignments": assignments,
        }))
    }

    /// On first durable boot (empty Event log), create the Explore Intent.
    /// Returns `true` if Explore was created. Idempotent for non-empty logs.
    pub(crate) fn seed_default_intents_if_empty(&mut self) -> Result<bool> {
        if !self.j.is_event_log_empty()? {
            return Ok(false);
        }
        let local_id = self.me();
        let intent = Intent {
            id: EXPLORE_INTENT_ID,
            name: "Explore".to_string(),
            tags: vec![UNTAGGED_TAG.to_string()],
            artist_ids: Vec::new(),
            platforms: DEFAULT_PLATFORMS.iter().map(|s| (*s).to_string()).collect(),
            distribution: explore_distribution(),
            device_hours: vec![DeviceHours {
                device_id: local_id,
                budget_seconds: EXPLORE_DEFAULT_BUDGET_SECONDS,
                expires_at: None,
            }],
            seed: EXPLORE_SEED,
            created_at: self.now(),
            adhoc: false,
        };
        // No request_fill here: empty Catalog has nothing to pack, and the Shell kicks
        // fill on first frame (Python bridge_start uses kick_fill=False after seed).
        self.upsert_intent_and_rebuild(&intent, &[], false)?;
        Ok(true)
    }

    /// `intentCreate`
    pub(crate) fn intent_create(&mut self, args: &Value) -> Result<Value> {
        let name = args
            .get("name")
            .and_then(Value::as_str)
            .ok_or_else(|| refuse("name required"))?
            .trim();
        if name.is_empty() {
            return Err(refuse("name required"));
        }
        let tags = parse_string_list(args.get("tags"), "tags")?;
        let artist_ids = parse_uuid_list(args.get("artistIds"), "artistIds")?;
        self.require_known_artists(&artist_ids)?;
        let platforms = parse_platforms(args.get("platforms"))?;
        let distribution = parse_distribution(args.get("distribution"))?;
        let device_hours = parse_device_hours_arg(args.get("deviceHours"))?;
        self.require_known_devices(
            &device_hours
                .iter()
                .map(|h| h.device_id)
                .collect::<Vec<_>>(),
        )?;
        let seed = args
            .get("seed")
            .and_then(|v| v.as_i64().or_else(|| v.as_u64().map(|u| u as i64)))
            .unwrap_or_else(random_seed);
        let adhoc = args
            .get("adhoc")
            .and_then(Value::as_bool)
            .unwrap_or(false);
        let intent = Intent {
            id: Uuid::new_v4(),
            name: name.to_string(),
            tags,
            artist_ids,
            platforms,
            distribution,
            device_hours,
            seed,
            created_at: self.now(),
            adhoc,
        };
        self.upsert_intent_and_rebuild(&intent, &[], true)?;
        let merged = self.require_intent(intent.id)?.clone();
        Ok(self.intent_ok_reply(&merged))
    }

    /// `artistAdhocIntent`: replace any existing adhoc with a temporary Intent filtered to
    /// one artist (local device, Explore-sized 8h budget). Shell then Focuses or Play-intents.
    pub(crate) fn artist_adhoc_intent(&mut self, artist_id: Uuid) -> Result<Value> {
        let (name, has_local) = {
            let state = self.j.state();
            let artist = state
                .artists
                .get(&artist_id)
                .ok_or_else(|| refuse(format!("unknown artist {artist_id}")))?;
            let name = artist.name.clone();
            let has_local = state
                .mixes
                .values()
                .any(|m| m.artist_id == artist_id && !m.rejected && self.cache.has(m));
            (name, has_local)
        };
        self.delete_adhoc_intents(None)?;
        let intent = Intent {
            id: Uuid::new_v4(),
            name,
            tags: Vec::new(),
            artist_ids: vec![artist_id],
            platforms: DEFAULT_PLATFORMS.iter().map(|s| (*s).to_string()).collect(),
            distribution: default_distribution(),
            device_hours: vec![DeviceHours {
                device_id: self.me(),
                budget_seconds: EXPLORE_DEFAULT_BUDGET_SECONDS,
                expires_at: None,
            }],
            seed: random_seed(),
            created_at: self.now(),
            adhoc: true,
        };
        self.upsert_intent_and_rebuild(&intent, &[], true)?;
        Ok(json!({
            "ok": true,
            "intentId": intent.id.to_string(),
            "hasLocal": has_local,
            "files": self.files_len(),
            "fill_in_progress": self.fill_flag(),
        }))
    }

    /// Delete every adhoc Intent except `keep` (the new Focus target, if any).
    pub(crate) fn delete_adhoc_intents(&mut self, keep: Option<Uuid>) -> Result<Vec<Uuid>> {
        let doomed: Vec<Uuid> = self
            .j
            .state()
            .intents
            .values()
            .filter(|i| i.adhoc && keep != Some(i.id))
            .map(|i| i.id)
            .collect();
        if doomed.is_empty() {
            return Ok(doomed);
        }
        let _defer = self.fill.defer_nudge();
        for id in &doomed {
            self.append(
                EventType::IntentDeleted,
                json!({ "id": id.to_string() }),
            )?;
        }
        self.prune_unassigned_files();
        Ok(doomed)
    }

    /// `intentUpdate`
    pub(crate) fn intent_update(&mut self, intent_id: Uuid, args: &Value) -> Result<Value> {
        let existing = self.require_intent(intent_id)?.clone();
        let mut updated = existing.clone();
        let mut cleared: Vec<Uuid> = Vec::new();
        let mut changed = false;

        if let Some(name) = args.get("name").and_then(Value::as_str) {
            let trimmed = name.trim();
            if trimmed.is_empty() {
                return Err(refuse("name must be non-empty"));
            }
            updated.name = trimmed.to_string();
            changed = true;
        }
        if args.get("tags").is_some() {
            updated.tags = parse_string_list(args.get("tags"), "tags")?;
            changed = true;
        }
        if args.get("artistIds").is_some() {
            let artists = parse_uuid_list(args.get("artistIds"), "artistIds")?;
            self.require_known_artists(&artists)?;
            updated.artist_ids = artists;
            changed = true;
        }
        if args.get("platforms").is_some() {
            updated.platforms = parse_platforms(args.get("platforms"))?;
            changed = true;
        }
        if args.get("distribution").is_some() {
            updated.distribution = parse_distribution(args.get("distribution"))?;
            changed = true;
        }
        if let Some(adhoc) = args.get("adhoc").and_then(Value::as_bool) {
            if updated.adhoc != adhoc {
                updated.adhoc = adhoc;
                changed = true;
            }
        }
        if args.get("deviceHours").is_some() {
            let hours = parse_device_hours_arg(args.get("deviceHours"))?;
            self.require_known_devices(
                &hours.iter().map(|h| h.device_id).collect::<Vec<_>>(),
            )?;
            let kept: std::collections::BTreeSet<Uuid> =
                hours.iter().map(|h| h.device_id).collect();
            cleared = existing
                .device_hours
                .iter()
                .map(|h| h.device_id)
                .filter(|id| !kept.contains(id))
                .collect();
            updated.device_hours = hours;
            changed = true;
        }
        if !changed {
            return Ok(self.intent_ok_reply(&existing));
        }
        self.upsert_intent_and_fillup(&updated, &cleared, true)?;
        let merged = self.require_intent(intent_id)?.clone();
        Ok(self.intent_ok_reply(&merged))
    }

    /// `intentDelete`
    pub(crate) fn intent_delete(&mut self, intent_id: Uuid) -> Result<Value> {
        self.require_intent(intent_id)?;
        let _defer = self.fill.defer_nudge();
        self.append(
            EventType::IntentDeleted,
            json!({ "id": intent_id.to_string() }),
        )?;
        self.prune_unassigned_files();
        Ok(json!({ "ok": true, "deleted": intent_id.to_string() }))
    }

    /// `intentSetHours`
    pub(crate) fn intent_set_hours(
        &mut self,
        intent_id: Uuid,
        device_id: Uuid,
        budget_seconds: i64,
        expires_at: Option<Option<Stamp>>,
    ) -> Result<Value> {
        if budget_seconds <= 0 {
            return Err(refuse("budgetSeconds must be > 0"));
        }
        self.require_known_devices(&[device_id])?;
        let existing = self.require_intent(intent_id)?.clone();
        let prior = existing
            .device_hours
            .iter()
            .find(|h| h.device_id == device_id);
        let resolved_expiry = match expires_at {
            None => prior.and_then(|h| h.expires_at),
            Some(explicit) => explicit.map(|s| s.as_naive_utc()),
        };
        let mut hours: Vec<DeviceHours> = existing
            .device_hours
            .iter()
            .filter(|h| h.device_id != device_id)
            .cloned()
            .collect();
        hours.push(DeviceHours {
            device_id,
            budget_seconds,
            expires_at: resolved_expiry,
        });
        let updated = Intent {
            device_hours: hours,
            ..existing
        };
        self.upsert_intent_and_fillup(&updated, &[], true)?;
        let merged = self.require_intent(intent_id)?.clone();
        Ok(json!({
            "ok": true,
            "intent": {
                "id": merged.id.to_string(),
                "device_hours": merged.device_hours.iter().map(hours_json).collect::<Vec<_>>(),
            },
            "files": self.files_len(),
            "fill_in_progress": self.fill_flag(),
        }))
    }

    /// `intentRefreshSequence`: new seed + rebuild.
    pub(crate) fn intent_refresh_sequence(&mut self, intent_id: Uuid) -> Result<Value> {
        let existing = self.require_intent(intent_id)?.clone();
        let updated = Intent {
            seed: random_seed(),
            ..existing
        };
        self.upsert_intent_and_rebuild(&updated, &[], true)?;
        let merged = self.require_intent(intent_id)?.clone();
        Ok(json!({
            "ok": true,
            "intent": {
                "id": merged.id.to_string(),
                "name": merged.name,
                "seed": merged.seed,
            },
            "files": self.files_len(),
            "fill_in_progress": self.fill_flag(),
        }))
    }

    /// Drop device hours whose `expires_at` has passed (Python `apply_expired_hours`).
    pub(crate) fn apply_expired_hours(&mut self) -> Result<Vec<(Uuid, Uuid)>> {
        let now = self.now();
        let expired: Vec<(Uuid, Intent, Vec<Uuid>)> = {
            let state = self.j.state();
            state
                .intents
                .values()
                .filter_map(|intent| {
                    let ids: Vec<Uuid> = intent
                        .device_hours
                        .iter()
                        .filter(|h| h.expires_at.is_some_and(|at| at <= now))
                        .map(|h| h.device_id)
                        .collect();
                    if ids.is_empty() {
                        None
                    } else {
                        Some((intent.id, intent.clone(), ids))
                    }
                })
                .collect()
        };
        let mut applied = Vec::new();
        for (intent_id, intent, expired_ids) in expired {
            let expired_set: std::collections::BTreeSet<Uuid> =
                expired_ids.iter().copied().collect();
            let remaining: Vec<DeviceHours> = intent
                .device_hours
                .iter()
                .filter(|h| !expired_set.contains(&h.device_id))
                .cloned()
                .collect();
            let updated = Intent {
                device_hours: remaining,
                ..intent
            };
            self.upsert_intent_and_fillup(&updated, &expired_ids, false)?;
            for device_id in expired_ids {
                applied.push((intent_id, device_id));
            }
        }
        if !applied.is_empty() {
            self.prune_unassigned_files();
        }
        Ok(applied)
    }
}

fn cache_status_for(
    mix: &Mix,
    local_ids: &std::collections::BTreeSet<Uuid>,
    downloads: &std::collections::BTreeMap<Uuid, (u64, Option<u64>)>,
    failures: &std::collections::BTreeMap<Uuid, String>,
    in_local_assignment: bool,
) -> &'static str {
    if local_ids.contains(&mix.id) {
        "cached"
    } else if downloads.contains_key(&mix.id) {
        "loading"
    } else if failures.contains_key(&mix.id) {
        "failed"
    } else if in_local_assignment {
        "pending"
    } else {
        "later"
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::projection::Assignment;

    #[test]
    fn coverage_sums_mix_durations() {
        let mut state = CatalogState::default();
        let mix_id = Uuid::new_v4();
        let device_id = Uuid::new_v4();
        let intent_id = Uuid::new_v4();
        state.mixes.insert(
            mix_id,
            Mix {
                id: mix_id,
                artist_id: Uuid::new_v4(),
                platform: "youtube".into(),
                platform_id: "p".into(),
                title: "t".into(),
                url: "u".into(),
                duration_seconds: 120,
                size_bytes: None,
                cover_url: None,
                release_year: None,
                kind: "mix".into(),
                tracks: Vec::new(),
                tags: Vec::new(),
                stars: None,
                rejected: false,
                rejected_at: None,
                played: false,
                skipped: false,
                last_heard_at: None,
                added_at: Stamp::utcnow(),
            },
        );
        let assignment = Assignment {
            intent_id,
            device_id,
            mix_ids: vec![mix_id],
            budget_seconds: 3600,
        };
        let cov = coverage_entry(&state, &assignment);
        assert_eq!(cov["mix_count"], 1);
        assert_eq!(cov["assigned_seconds"], 120);
    }
}
