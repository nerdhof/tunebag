use serde_json::{json, Value};

use crate::catalog::CoreError;
use crate::session::CoreSession;
use crate::catalog::Result;

pub fn dispatch(session: &mut CoreSession, method: &str, args: &Value) -> Result<Value> {
    let name = method.trim();
    match name {
        "capabilities" => Ok(json!({ "origin_fetch": session.origin_fetch })),
        "isMetered" => Ok(json!({ "metered": false })),
        "intents" => Ok(session.catalog.intents()),
        "peersSnapshot" | "refreshDiscovery" => Ok(session.catalog.peers_snapshot()),
        "playerState" => {
            let intent_id = args.get("intentId").and_then(|v| v.as_str());
            Ok(session.catalog.player_state(intent_id))
        }
        "cacheSnapshot" => Ok(session
            .catalog
            .cache_snapshot(session.fill_in_progress)),
        "cacheSupplyHeadline" => Ok(session
            .catalog
            .cache_supply_headline(session.fill_in_progress)),
        "syncCatalog" => Err(CoreError::NotImplemented(
            "syncCatalog requires event merge + peer sync".into(),
        )),
        "requestFill" => Err(CoreError::NotImplemented(
            "requestFill requires cache_fill + origin/peer supply".into(),
        )),
        "playablePath"
        | "beginTransport"
        | "reportPlayhead"
        | "reportReleaseEnd"
        | "skip"
        | "pause"
        | "seek"
        | "stop"
        | "commitPendingSkips"
        | "markPlayed"
        | "coverPath"
        | "playlog" => Err(CoreError::NotImplemented(format!(
            "{name} requires playback + event append port"
        ))),
        "unpair"
        | "pairSessionStart"
        | "pairSessionStatus"
        | "pairSessionJoin"
        | "pairSessionConfirm"
        | "pairSessionRefresh"
        | "pairSessionCancel" => Err(CoreError::NotImplemented(format!(
            "{name} requires pairing + peer mTLS port"
        ))),
        _ => Err(CoreError::UnknownMethod(name.to_string())),
    }
}