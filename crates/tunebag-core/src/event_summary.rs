//! Short human lines for Activity / Event feed rows (Python `event_summary`).

use serde_json::Value;
use uuid::Uuid;

use crate::event::{Event, EventType};
use crate::projection::CatalogState;

fn mix_label(catalog: &CatalogState, mix_id: Option<&Value>) -> Option<String> {
    let mid = mix_id.and_then(Value::as_str).and_then(|s| Uuid::parse_str(s).ok())?;
    let mix = catalog.mixes.get(&mid)?;
    match catalog.artists.get(&mix.artist_id) {
        Some(artist) if !artist.name.is_empty() => Some(format!("{} – {}", artist.name, mix.title)),
        _ => Some(mix.title.clone()),
    }
}

fn intent_label(catalog: &CatalogState, intent_id: Option<&Value>, payload: &Value) -> String {
    if let Some(name) = payload.get("name").and_then(Value::as_str).map(str::trim) {
        if !name.is_empty() {
            return name.to_string();
        }
    }
    if let Some(iid) = intent_id.and_then(Value::as_str).and_then(|s| Uuid::parse_str(s).ok()) {
        if let Some(intent) = catalog.intents.get(&iid) {
            return intent.name.clone();
        }
        return iid.to_string()[..8.min(iid.to_string().len())].to_string();
    }
    "intent".into()
}

/// Human author label for an Event's ``device_id`` (Activity source column).
pub fn event_source_name(catalog: &CatalogState, device_id: Uuid) -> String {
    match catalog.devices.get(&device_id) {
        Some(device) if !device.name.is_empty() => device.name.clone(),
        _ => device_id.to_string()[..8.min(device_id.to_string().len())].to_string(),
    }
}

fn device_label(catalog: &CatalogState, payload: &Value, device_id: Option<&Value>) -> String {
    if let Some(name) = payload.get("name").and_then(Value::as_str).map(str::trim) {
        if !name.is_empty() {
            return name.to_string();
        }
    }
    let raw = device_id
        .or_else(|| payload.get("device_id"))
        .or_else(|| payload.get("id"));
    if let Some(did) = raw.and_then(Value::as_str).and_then(|s| Uuid::parse_str(s).ok()) {
        return event_source_name(catalog, did);
    }
    "device".into()
}

pub fn summarize_event(event: &Event, catalog: &CatalogState) -> String {
    let payload = event.payload();
    let mix = mix_label(catalog, payload.get("mix_id"));
    match event.event_type() {
        EventType::ArtistAdded => {
            let name = payload
                .get("name")
                .or_else(|| payload.get("url"))
                .and_then(Value::as_str)
                .unwrap_or("artist");
            format!("Artist added — {name}")
        }
        EventType::ArtistUpdated => {
            let name = payload
                .get("name")
                .and_then(Value::as_str)
                .or_else(|| {
                    payload
                        .get("id")
                        .and_then(Value::as_str)
                        .map(|s| &s[..8.min(s.len())])
                })
                .unwrap_or("artist");
            format!("Artist updated — {name}")
        }
        EventType::ArtistDeleted => {
            let name = payload.get("name").and_then(Value::as_str);
            let aid = payload
                .get("artist_id")
                .or_else(|| payload.get("id"))
                .and_then(Value::as_str);
            let label = name
                .map(str::to_string)
                .or_else(|| aid.map(|s| s[..8.min(s.len())].to_string()))
                .unwrap_or_else(|| "artist".into());
            format!("Artist deleted — {label}")
        }
        EventType::MixAdded => {
            let title = payload
                .get("title")
                .and_then(Value::as_str)
                .map(str::to_string)
                .or(mix)
                .unwrap_or_else(|| "release".into());
            format!("Added — {title}")
        }
        EventType::MixTagged => {
            let base = mix.unwrap_or_else(|| "release".into());
            let tag_s = payload
                .get("tags")
                .and_then(Value::as_array)
                .map(|tags| {
                    tags.iter()
                        .filter_map(Value::as_str)
                        .collect::<Vec<_>>()
                        .join(", ")
                })
                .unwrap_or_default();
            if tag_s.is_empty() {
                format!("Tagged — {base}")
            } else {
                format!("Tagged — {base} ({tag_s})")
            }
        }
        EventType::MixTagAdded => {
            let base = mix.unwrap_or_else(|| "release".into());
            match payload.get("tag").and_then(Value::as_str) {
                Some(tag) if !tag.is_empty() => format!("Tag +{tag} — {base}"),
                _ => format!("Tag added — {base}"),
            }
        }
        EventType::MixTagRemoved => {
            let base = mix.unwrap_or_else(|| "release".into());
            match payload.get("tag").and_then(Value::as_str) {
                Some(tag) if !tag.is_empty() => format!("Tag −{tag} — {base}"),
                _ => format!("Tag removed — {base}"),
            }
        }
        EventType::MixRated => {
            let base = mix.unwrap_or_else(|| "release".into());
            match payload.get("stars").and_then(Value::as_i64) {
                Some(stars) => format!("Rated {stars}★ — {base}"),
                None => format!("Rated — {base}"),
            }
        }
        EventType::MixRejected => format!("Rejected — {}", mix.unwrap_or_else(|| "release".into())),
        EventType::MixUnrejected => {
            format!("Un-rejected — {}", mix.unwrap_or_else(|| "release".into()))
        }
        EventType::IntentUpserted => {
            let label = intent_label(
                catalog,
                payload.get("id").or_else(|| payload.get("intent_id")),
                payload,
            );
            format!("Intent — {label}")
        }
        EventType::IntentDeleted => {
            let label = intent_label(
                catalog,
                payload.get("intent_id").or_else(|| payload.get("id")),
                payload,
            );
            format!("Intent deleted — {label}")
        }
        EventType::SequenceBuilt => {
            let label = intent_label(catalog, payload.get("intent_id"), payload);
            format!("Sequence — {label}")
        }
        EventType::AssignmentSet => {
            format!("Assignment set — {}", mix.unwrap_or_else(|| "release".into()))
        }
        EventType::AssignmentCleared => {
            format!(
                "Assignment cleared — {}",
                mix.unwrap_or_else(|| "release".into())
            )
        }
        EventType::Played => format!("Played — {}", mix.unwrap_or_else(|| "release".into())),
        EventType::Skipped => format!("Skipped — {}", mix.unwrap_or_else(|| "release".into())),
        EventType::PastCleared => format!("Restored — {}", mix.unwrap_or_else(|| "release".into())),
        EventType::Playhead => format!("Playhead — {}", mix.unwrap_or_else(|| "release".into())),
        EventType::LastHeard => {
            format!("Last heard — {}", mix.unwrap_or_else(|| "release".into()))
        }
        EventType::DevicePaired => {
            format!("Paired — {}", device_label(catalog, payload, payload.get("id")))
        }
        EventType::DeviceUnpaired => format!(
            "Unpaired — {}",
            device_label(
                catalog,
                payload,
                payload.get("device_id").or_else(|| payload.get("id"))
            )
        ),
        EventType::DeviceRenamed => {
            let label = device_label(catalog, payload, payload.get("id"));
            let name = payload
                .get("name")
                .and_then(Value::as_str)
                .unwrap_or("")
                .trim();
            if name.is_empty() {
                format!("Renamed — {label}")
            } else {
                format!("Renamed — {label} → {name}")
            }
        }
        EventType::ReleaseCached => {
            format!("Cached — {}", mix.unwrap_or_else(|| "release".into()))
        }
        EventType::ReleaseUncached => {
            format!("Uncached — {}", mix.unwrap_or_else(|| "release".into()))
        }
        EventType::OriginCookiesSet => {
            let hash = payload.get("hash").and_then(Value::as_str).unwrap_or("");
            let prefix = &hash[..8.min(hash.len())];
            format!("Origin cookies — youtube ({prefix}…)")
        }
        EventType::FocusedIntentSet => {
            format!("Focus intent — {}", intent_label(catalog, payload.get("intent_id"), payload))
        }
        EventType::CurrentReleaseSet => match mix {
            Some(label) => format!("Current — {label}"),
            None => "Current — cleared".into(),
        },
        EventType::ListeningModeSet => {
            let mode = payload.get("mode").and_then(Value::as_str).unwrap_or("stopped");
            format!("Listening — {mode}")
        }
    }
}
