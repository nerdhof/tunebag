//! Annotate verbs: Rate, Tag add / remove, Reject, Un-reject and Drop (port of Python
//! `DeviceAgent.rate_mix` / `add_mix_tag` / `remove_mix_tag` / `reject_mix` / `un_reject_mix` /
//! `drop_from_sequence`).
//!
//! Each verb appends the same Events Python does, so a Peer merges them with its own
//! (`MIX_RATED`, `MIX_TAG_ADDED` / `MIX_TAG_REMOVED`, `MIX_REJECTED` / `MIX_UNREJECTED`).
//! `MIX_TAGGED` (full tag set) is never emitted. Repeats that change nothing append nothing.
//! Section notices come from the Event -> section map the Journal applies on append.

use serde_json::{json, Value};
use uuid::Uuid;

use crate::catalog::{CoreError, Result};
use crate::event::EventType;
use crate::playback::Listen;

fn refuse(message: impl Into<String>) -> CoreError {
    CoreError::Pairing(message.into())
}

impl Listen<'_> {
    fn require_mix(&self, mix_id: Uuid) -> Result<()> {
        if self.j.state().mixes.contains_key(&mix_id) {
            Ok(())
        } else {
            Err(refuse(format!("unknown mix {mix_id}")))
        }
    }

    /// `mixRate`: `MIX_RATED {mix_id, stars}` (always appended; the later author time wins).
    pub(crate) fn rate_mix(&mut self, mix_id: Uuid, stars: i64) -> Result<Value> {
        self.require_mix(mix_id)?;
        if !(1..=5).contains(&stars) {
            return Err(refuse(format!("stars must be 1..5, got {stars}")));
        }
        self.j.append_local(
            EventType::MixRated,
            json!({ "mix_id": mix_id.to_string(), "stars": stars }),
        )?;
        let mix = &self.j.state().mixes[&mix_id];
        Ok(json!({ "ok": true, "mix": { "id": mix_id.to_string(), "stars": mix.stars } }))
    }

    fn tags_reply(&self, mix_id: Uuid) -> Value {
        json!({ "ok": true, "mix": { "id": mix_id.to_string(), "tags": self.j.state().mixes[&mix_id].tags } })
    }

    /// `mixTag` / `mixUntag`: `MIX_TAG_ADDED` / `MIX_TAG_REMOVED {mix_id, tag}` with the tag
    /// trimmed and lower-cased. A blank tag, an already present tag (add) or an absent one
    /// (remove) appends nothing.
    pub(crate) fn set_mix_tag(&mut self, mix_id: Uuid, tag: &str, present: bool) -> Result<Value> {
        self.require_mix(mix_id)?;
        let cleaned = tag.trim().to_lowercase();
        let has = self.j.state().mixes[&mix_id].tags.contains(&cleaned);
        if cleaned.is_empty() || has == present {
            return Ok(self.tags_reply(mix_id));
        }
        let event_type = if present { EventType::MixTagAdded } else { EventType::MixTagRemoved };
        self.j.append_local(event_type, json!({ "mix_id": mix_id.to_string(), "tag": cleaned }))?;
        Ok(self.tags_reply(mix_id))
    }
}
