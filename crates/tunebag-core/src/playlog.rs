//! `playlog` and `playerState` snapshots (Python `DeviceAgent.playlog` + `_playlog_row` and
//! `DeviceCoreApi.player_state`): Device-owned DTOs the Shell reads verbatim.
//!
//! Playlog = Catalog-global **past** (newest Played Releases by Last heard and Skipped ones by
//! Skip time, each with its source Intent) + the mesh
//! **Focused Intent**'s full Sequence as **upcoming** (Current and the ◀ cushion omitted when
//! listed so they stay at 0 / −1; Assignment / device hours never clip it). Sticky past is
//! independent: a Release still (or again) in Sequence may appear in both past and upcoming.
//! Offset **0** is the mesh **Current Release** in any Listening mode (playing / paused /
//! stopped, any Intent); this Device's armed transport stands in only while the Catalog has no
//! Current. Rows carry Cache and Reject chrome so the list needs no second fetch.
//!
//! Titles are the raw Catalog titles: Python's display-time packaging cleanup
//! (`display_title`) is not ported (Cache snapshots do the same).

use std::collections::{BTreeMap, BTreeSet};

use serde_json::{json, Map, Value};
use uuid::Uuid;

use crate::catalog::{CoreError, Result};
use crate::event::{EventType, Stamp};
use crate::play_rule::is_playable_file;
use crate::file_retention::is_soft_rejected;
use crate::playback::{listening_device_wire, mode_wire, Listen};
use crate::projection::{ListeningMode, Mix};
use crate::release_cache::is_album;
use crate::sequence;
use crate::soft_skip::soft_skip_target;

pub(crate) const PLAYLOG_PAST_LIMIT: usize = 20;
/// Cap before `+100` — three digits overflow the Shell/companion offset column.
pub(crate) const PLAYLOG_UPCOMING_LIMIT: usize = 99;

/// Cache chrome shared by every row of one snapshot.
struct RowContext {
    local: BTreeSet<Uuid>,
    downloads: BTreeMap<Uuid, (u64, Option<u64>)>,
    failures: BTreeMap<Uuid, String>,
    now: Stamp,
}

impl Listen<'_> {
    /// The Intent's full Sequence in listening order (all Devices, any hours).
    fn sequence_ids(&self, intent_id: Uuid) -> Vec<Uuid> {
        self.j
            .state()
            .sequences
            .get(&intent_id)
            .map(|s| s.entries.iter().map(|e| e.mix_id).collect())
            .unwrap_or_default()
    }

    /// **Focus intent**: append `focused_intent_set` and nothing else (no Current, mode, or Peer
    /// yield). Re-focusing the already Focused Intent is a no-op. Leaving Focus deletes other
    /// adhoc Intents (keeps the new Focus if it is itself adhoc).
    pub(crate) fn focus_intent(&mut self, intent_id: Uuid) -> Result<Uuid> {
        self.query().intent(intent_id)?;
        if self.j.state().focused_intent_id != Some(intent_id) {
            self.append(EventType::FocusedIntentSet, json!({ "intent_id": intent_id.to_string() }))?;
            self.delete_adhoc_intents(Some(intent_id))?;
        }
        Ok(intent_id)
    }

    /// Intent whose Sequence Playlog shows: the mesh Focused Intent, else the caller's pick
    /// (nothing Focused yet).
    fn playlog_intent(&self, requested: Option<Uuid>) -> Result<Uuid> {
        let state = self.j.state();
        if let Some(focused) = state.focused_intent_id.filter(|id| state.intents.contains_key(id)) {
            return Ok(focused);
        }
        match requested {
            Some(id) => self.query().intent(id).map(|_| id),
            None => Err(CoreError::Refused("intentId required (no focused intent)".into())),
        }
    }

    /// The Release Playlog shows at offset 0: the mesh Current (ADR-0017), so a synced Peer
    /// shows it too; this Device's own armed transport only stands in while the Catalog has none.
    fn offset_zero_release(&self) -> Option<Uuid> {
        let state = self.j.state();
        state
            .current_release_id
            .filter(|c| state.mixes.contains_key(c))
            .or_else(|| {
                self.pb.current.filter(|c| self.pb.intent_id.is_some() && state.mixes.contains_key(c))
            })
    }

    /// When and how a Release left the head: Played (Last heard) or Skipped, whichever is newer.
    /// `None` for a Release that was never retired by listening (Played without Last heard).
    fn past_entry(&self, mix: &Mix) -> Option<(Stamp, &'static str)> {
        let played = mix.played.then_some(mix.last_heard_at).flatten().map(|at| (at, "played"));
        let skipped = mix
            .skipped
            .then(|| self.j.state().skipped_at_by_mix.get(&mix.id).copied())
            .flatten()
            .map(|at| (at, "skipped"));
        match (played, skipped) {
            (Some(p), Some(s)) => Some(if s.0 > p.0 { s } else { p }),
            (p, s) => p.or(s),
        }
    }

    /// Newest retired Releases (Played by Last heard, Skipped by Skip time), Catalog-global.
    /// Hard Rejected are omitted; Soft Rejected stay. `exclude` is the mesh Current (and any
    /// other id that must not also appear under a negative offset).
    fn global_past_ids(&self, exclude: &BTreeSet<Uuid>, limit: usize, now: Stamp) -> Vec<Uuid> {
        let mut retired: Vec<(Stamp, &Mix)> = self
            .j
            .state()
            .mixes
            .values()
            .filter(|m| !exclude.contains(&m.id))
            .filter(|m| !m.rejected || is_soft_rejected(m, now))
            .filter_map(|m| self.past_entry(m).map(|(at, _)| (at, m)))
            .collect();
        retired.sort_by(|a, b| b.0.cmp(&a.0));
        retired.into_iter().take(limit).map(|(_, m)| m.id).collect()
    }

    fn wanted_elsewhere(&self, mix_id: Uuid, except_intent: Uuid) -> bool {
        self.j
            .state()
            .intents
            .keys()
            .filter(|id| **id != except_intent)
            .any(|id| self.assignment(*id).is_some_and(|a| a.mix_ids.contains(&mix_id)))
    }

    /// Focus target for a past row that fails the browsed Intent's filter: source Intent
    /// when it still exists and matches the mix, else the first other matching Intent.
    fn switch_intent_for_past(
        &self,
        mix: &Mix,
        source: Option<Uuid>,
        browsed: Uuid,
    ) -> Option<Uuid> {
        let state = self.j.state();
        let takes = |id: Uuid| {
            state
                .intents
                .get(&id)
                .is_some_and(|intent| sequence::matches_filter(mix, intent))
        };
        if let Some(src) = source {
            if src != browsed && takes(src) {
                return Some(src);
            }
        }
        state
            .intents
            .keys()
            .copied()
            .find(|&id| id != browsed && takes(id))
    }

    /// Local cover, or a Catalog `cover_url` the Device could fetch.
    fn has_cover(&self, mix_id: Uuid) -> bool {
        self.cache.has_cover(mix_id)
            || self
                .j
                .state()
                .mixes
                .get(&mix_id)
                .is_some_and(|m| m.cover_url.as_deref().is_some_and(|u| !u.is_empty()))
    }

    fn playlog_row(&self, mix: &Mix, offset: i64, intent_id: Uuid, ctx: &RowContext) -> Value {
        let state = self.j.state();
        let artist = state.artists.get(&mix.artist_id);
        let soft = is_soft_rejected(mix, ctx.now);
        // Beyond this Device's Assignment, uncached rows are `later` — not actionable
        // `pending` fill backlog (parity with Intent Shared sequence / Python helper).
        let in_assignment = self.assignment(intent_id).is_some_and(|a| a.mix_ids.contains(&mix.id));
        let status = if ctx.local.contains(&mix.id) {
            "cached"
        } else if ctx.downloads.contains_key(&mix.id) {
            "loading"
        } else if offset < 0 {
            "absent"
        } else if !in_assignment {
            "later"
        } else if ctx.failures.contains_key(&mix.id) {
            "failed"
        } else {
            "pending"
        };
        let retained = self.pb.previous_retained(mix.id, ctx.now);
        let is_live_current = self.pb.current == Some(mix.id);

        let mut row = Map::new();
        row.insert("offset".into(), json!(offset));
        row.insert("id".into(), json!(mix.id.to_string()));
        row.insert("artist".into(), json!(artist.map_or("Unknown", |a| a.name.as_str())));
        row.insert("artist_url".into(), json!(artist.map(|a| a.url.clone())));
        row.insert("title".into(), json!(mix.title));
        row.insert("url".into(), json!(mix.url));
        row.insert("platform".into(), json!(mix.platform));
        row.insert("duration_seconds".into(), json!(mix.duration_seconds));
        row.insert("release_year".into(), json!(mix.release_year));
        row.insert("stars".into(), json!(mix.stars));
        row.insert("tags".into(), json!(mix.tags));
        row.insert("rejected".into(), json!(mix.rejected));
        row.insert("rejected_at".into(), json!(mix.rejected_at.map(|at| at.isoformat())));
        row.insert("soft_rejected".into(), json!(soft));
        row.insert("cache_status".into(), json!(status));
        row.insert("has_cover".into(), json!(self.has_cover(mix.id)));
        // Local + not Rejected (**Play rule** base): Assignment / cushion / live Current, any
        // past row (revise while the File stays), or upcoming Sequence (Play intent / row ▶
        // works with zero hours — ADR-0017 via_sequence; Assignment is Cache/budget only).
        row.insert(
            "playable".into(),
            json!(
                is_playable_file(mix, ctx.local.contains(&mix.id))
                    && (in_assignment || retained || is_live_current || offset != 0)
            ),
        );
        row.insert("wanted_elsewhere".into(), json!(self.wanted_elsewhere(mix.id, intent_id)));
        row.insert("retained_previous".into(), json!(retained));
        row.insert("last_heard_at".into(), json!(mix.last_heard_at.map(|at| at.isoformat())));
        if offset < 0 {
            // Past rows: Played vs Skipped chrome, source Intent, and whether the browsed
            // Intent can Queue / Previous this Release (else Shell shows ⇄ Focus).
            row.insert("past_kind".into(), json!(self.past_entry(mix).map(|(_, kind)| kind)));
            let source = state.past_source_intents.get(&mix.id).copied();
            row.insert(
                "source_intent_id".into(),
                json!(source.map(|id| id.to_string())),
            );
            let matches = state
                .intents
                .get(&intent_id)
                .is_some_and(|intent| sequence::matches_filter(mix, intent));
            row.insert("matches_intent_filter".into(), json!(matches));
            let switch = if matches {
                None
            } else {
                self.switch_intent_for_past(mix, source, intent_id)
            };
            row.insert(
                "switch_intent_id".into(),
                json!(switch.map(|id| id.to_string())),
            );
        }
        match status {
            "cached" => {
                if let Some(size) = self.cache.size(mix) {
                    row.insert("size_bytes".into(), json!(size));
                }
            }
            "loading" => {
                let (downloaded, total) = ctx.downloads[&mix.id];
                row.insert("downloaded_bytes".into(), json!(downloaded));
                row.insert("total_bytes".into(), json!(total));
            }
            "failed" => {
                if let Some(error) = ctx.failures.get(&mix.id) {
                    row.insert("cache_error".into(), json!(error));
                }
            }
            _ => {}
        }
        Value::Object(row)
    }

    /// `playlog`: Catalog-global Last-heard past + the Focused Intent's full Sequence as upcoming
    /// from +1 (Current and ◀ cushion omitted), capped at `upcoming_limit` (`upcoming_truncated` /
    /// `upcoming_remaining` when more remain). Sticky Played / Skipped / Hard Rejected still in
    /// Sequence are shown in upcoming; they may also appear in past. `requested` only applies
    /// until an Intent is Focused. Offset 0 is the mesh Current Release in any Listening mode
    /// (including `stopped`); local armed transport only stands in while the Catalog has none.
    pub(crate) fn playlog(
        &self,
        requested: Option<Uuid>,
        past_limit: usize,
        upcoming_limit: usize,
    ) -> Result<Value> {
        let state = self.j.state();
        let intent_id = self.playlog_intent(requested)?;
        let now = self.now();
        let ordered = self.sequence_ids(intent_id);
        let (downloads, failures) = self.fill.row_chrome();
        let ctx = RowContext {
            local: self.cache.local_ids(&state.mixes).into_iter().collect(),
            downloads,
            failures,
            now,
        };

        let playing = self.pb.playing && self.pb.intent_id == Some(intent_id);
        let offset_zero = self.offset_zero_release();
        let current =
            state.current_release_id.filter(|c| state.mixes.contains_key(c)).or(self.pb.current);
        // Play target for this Intent (Play intent / idle chrome) — not a foreign transport current.
        let anchor = self.play_target_for_intent(intent_id);

        let mut items: Vec<Value> = Vec::new();
        let mut included: BTreeSet<Uuid> = BTreeSet::new();
        let mut upcoming_truncated = false;
        let mut upcoming_remaining = 0usize;

        if let Some(id) = offset_zero {
            items.push(self.playlog_row(&state.mixes[&id], 0, intent_id, &ctx));
            included.insert(id);
        }

        // Upcoming is the whole Focused Sequence; Current (offset 0) is skipped via `included`.
        // The ◀ cushion Release (while still listed) shows at -1 instead of +N.
        // Sticky Played / Skipped / Hard Rejected are not filtered: Sequence membership wins.
        let cushion = self.pb.previous_entry().map(|(id, _)| id).filter(|id| self.pb.previous_retained(*id, now));
        let mut offset = 1usize;
        for id in ordered.iter() {
            if included.contains(id) || cushion == Some(*id) {
                continue;
            }
            let Some(mix) = state.mixes.get(id) else {
                continue;
            };
            if offset > upcoming_limit {
                upcoming_truncated = true;
                upcoming_remaining += 1;
                continue;
            }
            items.push(self.playlog_row(mix, offset as i64, intent_id, &ctx));
            included.insert(*id);
            offset += 1;
        }

        // Past is Catalog-global Played / Skipped. Exclude only the mesh Current so offset 0 is
        // not also listed as -1. Do **not** exclude Sequence members: fillup may re-queue a
        // retired Release into upcoming, and hiding those from past made history look like a
        // single replacing cushion row.
        let mut past_exclude = BTreeSet::new();
        if let Some(c) = offset_zero {
            past_exclude.insert(c);
        }
        let mut past = self.global_past_ids(&past_exclude, past_limit, now);
        // The cushion / Soft Rejected previous may lack Last heard yet: keep it at -1.
        if let Some((prev_id, _)) = self.pb.previous_entry() {
            let eligible = offset_zero != Some(prev_id)
                && !past.contains(&prev_id)
                && state.mixes.get(&prev_id).is_some_and(|m| {
                    self.pb.previous_retained(prev_id, now) || is_soft_rejected(m, now)
                });
            if eligible {
                past.insert(0, prev_id);
                past.truncate(past_limit);
            }
        }
        for (i, id) in past.iter().enumerate() {
            if let Some(mix) = state.mixes.get(id) {
                items.push(self.playlog_row(mix, -(i as i64 + 1), intent_id, &ctx));
            }
        }

        items.sort_by_key(|row| row["offset"].as_i64().unwrap_or(0));
        let (listening_device_id, listening_device_name) = listening_device_wire(state);
        Ok(json!({
            "intent_id": intent_id.to_string(),
            "focused_intent_id": state.focused_intent_id.map(|id| id.to_string()),
            "current_mix_id": current.map(|id| id.to_string()),
            "listening_mode": mode_wire(state.listening_mode),
            "listening_device_id": listening_device_id,
            "listening_device_name": listening_device_name,
            "current_is_focused_head": current.is_some() && ordered.first().copied() == current,
            "anchor_mix_id": anchor.map(|id| id.to_string()),
            "playing": playing,
            "past_limit": past_limit,
            "upcoming_limit": upcoming_limit,
            "upcoming_truncated": upcoming_truncated,
            "upcoming_remaining": upcoming_remaining,
            "items": items,
        }))
    }

    /// Release id Player chrome shows: this Device's armed transport while it is audibly
    /// playing a local File, else the mesh Current Release, else the Intent's play target
    /// (display-only; never mutates the live current). After yield / pause, `pb.current` can
    /// lag the mesh — prefer mesh so chrome matches Playlog offset 0 on non-audible Devices.
    fn player_display_mix_id(&self, intent_id: Uuid) -> Option<Uuid> {
        match self.pb.current {
            Some(current) if self.pb.playing && self.has_local(current) => Some(current),
            _ => self
                .j
                .state()
                .current_release_id
                .filter(|id| self.j.state().mixes.contains_key(id))
                .or_else(|| self.play_target_for_intent(intent_id)),
        }
    }

    /// `playerState`: Player chrome for the playing Intent (else `intent_id`, else the first).
    pub(crate) fn player_state(&self, intent_id: Option<Uuid>) -> Value {
        let state = self.j.state();
        let query = self.query();
        let resolved = intent_id.or(self.pb.intent_id).or_else(|| state.intents.keys().next().copied());
        let live_current = self.pb.current;
        let current = match resolved {
            Some(intent) => self.player_display_mix_id(intent),
            None => live_current,
        };
        let mix = current.and_then(|id| state.mixes.get(&id));
        let artist = mix.and_then(|m| state.artists.get(&m.artist_id));
        let artist_name = mix.map(|_| artist.map_or("Unknown", |a| a.name.as_str()));
        let tracks: Vec<Value> = match mix {
            Some(m) if is_album(m) => m
                .tracks
                .iter()
                .map(|t| json!({ "title": t.title, "duration_seconds": t.duration_seconds }))
                .collect(),
            _ => Vec::new(),
        };
        let now = self.now();
        // Playing / paused: live or last-committed position. Idle / stopped: age-gated
        // resume so the rail does not sit on a bookmark Play will not resume.
        let position = if live_current.is_some()
            && matches!(
                state.listening_mode,
                ListeningMode::Playing | ListeningMode::Paused
            ) {
            if self.pb.playing {
                self.pb.position
            } else {
                current
                    .and_then(|id| state.playheads.get(&id))
                    .map_or(self.pb.position, |h| h.position_seconds)
            }
        } else {
            current
                .map(|id| query.resume_position_seconds(id, now))
                .unwrap_or(0.0)
        };
        let bookmark = current.and_then(|id| query.bookmark_seconds(id, now));
        // Soft Skip seeks this Device's decode: its own playhead while it has the Release
        // armed (the published `position_seconds` can be a Peer's merged one).
        let soft_skip_from = if current == live_current { self.pb.position } else { position };
        let soft_skip = mix.and_then(|m| soft_skip_target(m, soft_skip_from, bookmark));
        // The ◀ cushion is Device-scoped: never filtered by `intent_id`. Absent while it is
        // the offset-0 Release again.
        let retained_previous = self
            .pb
            .retained_previous(now)
            .filter(|&id| self.offset_zero_release() != Some(id))
            .and_then(|id| state.mixes.get(&id))
            .map(|m| {
                json!({ "mix_id": m.id.to_string(), "playable": is_playable_file(m, self.cache.has(m)) })
            });
        let (listening_device_id, listening_device_name) = listening_device_wire(state);
        json!({
            "playing": self.pb.playing,
            "listening_mode": mode_wire(state.listening_mode),
            "listening_device_id": listening_device_id,
            "listening_device_name": listening_device_name,
            "focused_intent_id": state.focused_intent_id.map(|id| id.to_string()),
            "intent_id": self.pb.intent_id.map(|id| id.to_string()),
            "current_mix_id": current.map(|id| id.to_string()),
            "artist": artist_name,
            "artist_url": mix.and_then(|_| artist.map(|a| a.url.clone())),
            "platform": mix.map(|m| m.platform.clone()),
            "url": mix.map(|m| m.url.clone()),
            "title": mix.map(|m| m.title.clone()),
            "release_year": mix.and_then(|m| m.release_year),
            "kind": mix.map(|m| m.kind.clone()),
            "tracks": tracks,
            "album_index": mix.filter(|m| is_album(m)).and_then(|_| self.pb.album_index),
            "duration_seconds": mix.map(|m| m.duration_seconds),
            "size_bytes": mix.and_then(|m| m.size_bytes),
            "position_seconds": position,
            "bookmark_seconds": bookmark,
            "soft_skip_target_seconds": soft_skip,
            "stars": mix.and_then(|m| m.stars),
            "tags": mix.map_or_else(Vec::new, |m| m.tags.clone()),
            "played": mix.is_some_and(|m| m.played),
            "rejected": mix.is_some_and(|m| m.rejected),
            "rejected_at": mix.and_then(|m| m.rejected_at).map(|at| at.isoformat()),
            "has_cover": current.is_some_and(|id| self.has_cover(id)),
            "retained_previous": retained_previous,
        })
    }
}
