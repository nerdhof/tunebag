use serde_json::{json, Value};
use uuid::Uuid;

use crate::catalog::CoreError;
use crate::catalog::Result;
use crate::session::CoreSession;

/// Methods Python `bridge_invoke` answers that Rust does not yet. Each fails loudly
/// with `NotImplemented` (never an empty success). The second field names the owner so
/// the error points at the work that will land it. Keep in sync with the invoke matrix
/// in `crates/tunebag-core/README.md` (a pytest guards the drift).
const NOT_IMPLEMENTED: &[(&str, &str)] = &[
    // Playlog + Shell play signals (ticket 07)
    ("playlog", "Playlog (ticket 07)"),
    ("beginTransport", "play signals (ticket 07)"),
    ("reportPlayhead", "play signals (ticket 07)"),
    ("reportReleaseEnd", "play signals (ticket 07)"),
    ("skip", "play signals (ticket 07)"),
    ("pause", "play signals (ticket 07)"),
    ("seek", "play signals (ticket 07)"),
    ("stop", "play signals (ticket 07)"),
    ("commitPendingSkips", "play signals (ticket 07)"),
    ("markPlayed", "play signals (ticket 07)"),
    // Annotate (ticket 08)
    ("mixRate", "annotate (ticket 08)"),
    ("mixReject", "annotate (ticket 08)"),
    ("mixUnreject", "annotate (ticket 08)"),
    ("mixTag", "annotate (ticket 08)"),
    ("mixUntag", "annotate (ticket 08)"),
    ("intentSequenceDrop", "annotate Drop (ticket 08)"),
    // Out of the green slice (spec: Catalog browse, Intent edit, Artist, Queue, metered)
    ("setMetered", "out of green slice"),
    ("intentsSnapshot", "out of green slice"),
    ("intentCreate", "out of green slice"),
    ("intentUpdate", "out of green slice"),
    ("intentDelete", "out of green slice"),
    ("intentSetHours", "out of green slice"),
    ("intentRefreshSequence", "out of green slice"),
    ("intentSequence", "out of green slice"),
    ("intentSequenceQueue", "out of green slice"),
    ("mixesSnapshot", "out of green slice"),
    ("mixMatchingIntents", "out of green slice"),
    ("tagsSuggest", "out of green slice"),
    ("artistsSnapshot", "out of green slice"),
    ("artistsAdd", "out of green slice"),
    ("artistsRefresh", "out of green slice"),
    ("artistDelete", "out of green slice"),
    ("activitySnapshot", "out of green slice"),
];

fn str_arg<'a>(args: &'a Value, key: &str) -> Option<&'a str> {
    args.get(key).and_then(Value::as_str)
}

fn uuid_arg(args: &Value, key: &str) -> Result<Uuid> {
    let raw = str_arg(args, key).ok_or_else(|| CoreError::Pairing(format!("{key} required")))?;
    Uuid::parse_str(raw).map_err(|_| CoreError::Pairing(format!("{key} is not a UUID")))
}

pub fn dispatch(session: &mut CoreSession, method: &str, args: &Value) -> Result<Value> {
    let name = method.trim();
    match name {
        "capabilities" => Ok(json!({ "origin_fetch": session.origin_fetch })),
        "isMetered" => Ok(json!({ "metered": false })),
        "intents" => Ok(session.catalog().intents()),
        // `refreshDiscovery` is an alias until Peer discovery lands (ticket 05).
        "peersSnapshot" | "refreshDiscovery" => Ok(session.catalog().peers_snapshot()),
        "syncCatalog" => {
            let synced = session.pairing.sync().sync_catalog()?;
            // Python `sync_catalog`: after a pass, kick Cache fill (peer supply only here).
            // Best effort: the Sync result stands even if no fill thread could start.
            let _ = session.pairing.cache().request_fill();
            Ok(synced)
        }
        "requestFill" => {
            // Fill now / Fill all (`overrideIntentId` / `overrideAllIntents`) only widen
            // Metered *origin* gating, which Rust does not have; validate, then single-flight.
            if let Some(raw) = args.get("overrideIntentId").filter(|v| !v.is_null()) {
                raw.as_str()
                    .and_then(|s| Uuid::parse_str(s).ok())
                    .ok_or_else(|| CoreError::Pairing("overrideIntentId is not a UUID".into()))?;
            }
            let scheduled = session.pairing.cache().request_fill()?;
            Ok(json!({ "ok": true, "scheduled": scheduled }))
        }
        "playablePath" => {
            let timeline = match args.get("timelineSeconds").filter(|v| !v.is_null()) {
                None => None,
                Some(v) => Some(v.as_f64().ok_or_else(|| CoreError::Pairing("timelineSeconds is not a number".into()))?),
            };
            Ok(session.pairing.cache().playable_path(
                uuid_arg(args, "intentId")?,
                uuid_arg(args, "mixId")?,
                timeline,
            ))
        }
        "coverPath" => Ok(session.pairing.cache().cover_path(uuid_arg(args, "mixId")?)),
        "unpair" => {
            let id = uuid_arg(args, "deviceId")?;
            session.pairing.unpair(id)?;
            Ok(session.catalog().peers_snapshot())
        }
        "pairSessionStart" => session.pairing.start(),
        "pairSessionStatus" => Ok(session
            .pairing
            .status(args.get("includePin").and_then(Value::as_bool).unwrap_or(false))),
        "pairSessionJoin" => {
            let pin = str_arg(args, "pin").ok_or_else(|| CoreError::Pairing("pin required".into()))?;
            session
                .pairing
                .join(pin, str_arg(args, "peerUrl"), str_arg(args, "sessionId"))
        }
        "pairSessionConfirm" => session.pairing.confirm(),
        "pairSessionRefresh" => session.pairing.refresh(),
        "pairSessionCancel" => Ok(session.pairing.cancel()),
        "playerState" => {
            let intent_id = args.get("intentId").and_then(|v| v.as_str());
            Ok(session.catalog().player_state(intent_id))
        }
        "cacheSnapshot" => Ok(session.pairing.cache().snapshot()),
        "cacheSupplyHeadline" => Ok(session.pairing.cache().headline(session.origin_fetch)),
        _ => match NOT_IMPLEMENTED.iter().find(|(m, _)| *m == name) {
            Some((_, owner)) => Err(CoreError::NotImplemented(format!(
                "{name} is not implemented in tunebag-core yet ({owner})"
            ))),
            None => Err(CoreError::UnknownMethod(name.to_string())),
        },
    }
}
