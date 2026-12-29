use std::collections::HashSet;

use serde_json::{json, Value};
use uuid::Uuid;

use std::sync::Arc;

use crate::catalog::CoreError;
use crate::catalog_maintenance::CatalogChange;
use crate::catalog::Result;
use crate::event::{Event, EventType, Stamp};
use crate::event_summary::{event_source_name, summarize_event};
use crate::intents;
use crate::peer_http::FAST_PLAYER_TIMEOUT;
use crate::peer_sync::PeerSync;
use crate::playback::{with_listen, with_takeover, StartFrom};
use crate::playlog::{PLAYLOG_PAST_LIMIT, PLAYLOG_UPCOMING_LIMIT};
use crate::session::CoreSession;
use crate::takeover::{self, Takeover, TakeoverSource};

const DEFAULT_EVENTS_PAGE_LIMIT: usize = 64;
const MAX_EVENTS_PAGE_LIMIT: usize = 256;

/// Activity feed payload: redact sensitive origin cookie bodies.
fn activity_event_payload(event: &Event) -> Value {
    if event.event_type() != EventType::OriginCookiesSet {
        return event.payload().clone();
    }
    let payload = event.payload();
    let mut out = serde_json::Map::new();
    for key in ["hash", "kind", "browser", "user_agent"] {
        if let Some(v) = payload.get(key) {
            out.insert(key.into(), v.clone());
        }
    }
    Value::Object(out)
}

/// Methods Python `bridge_invoke` answers that Rust does not yet. Each fails loudly
/// with `NotImplemented` (never an empty success). The second field names the owner so
/// the error points at the work that will land it. Keep in sync with the invoke matrix
/// in `crates/tunebag-core/README.md` (a pytest guards the drift).
const NOT_IMPLEMENTED: &[(&str, &str)] = &[];

fn str_arg<'a>(args: &'a Value, key: &str) -> Option<&'a str> {
    args.get(key).and_then(Value::as_str)
}

fn uuid_arg(args: &Value, key: &str) -> Result<Uuid> {
    let raw = str_arg(args, key).ok_or_else(|| CoreError::Refused(format!("{key} required")))?;
    Uuid::parse_str(raw).map_err(|_| CoreError::Refused(format!("{key} is not a UUID")))
}

fn opt_uuid_arg(args: &Value, key: &str) -> Result<Option<Uuid>> {
    match args.get(key).filter(|v| !v.is_null()) {
        None => Ok(None),
        Some(Value::String(s)) if s.is_empty() => Ok(None),
        Some(_) => uuid_arg(args, key).map(Some),
    }
}

/// Python `float(payload[key])`: a JSON number or a numeric string.
fn f64_value(v: &Value, key: &str) -> Result<f64> {
    v.as_f64()
        .or_else(|| v.as_str().and_then(|s| s.trim().parse().ok()))
        .ok_or_else(|| CoreError::Refused(format!("{key} is not a number")))
}

fn f64_arg(args: &Value, key: &str) -> Result<f64> {
    let v = args.get(key).ok_or_else(|| CoreError::Refused(format!("{key} required")))?;
    f64_value(v, key)
}

fn opt_f64_arg(args: &Value, key: &str) -> Result<Option<f64>> {
    args.get(key).filter(|v| !v.is_null()).map(|v| f64_value(v, key)).transpose()
}

/// Python `int(payload[key])`: a JSON integer or a numeric string.
fn i64_arg(args: &Value, key: &str) -> Result<i64> {
    let v = args.get(key).ok_or_else(|| CoreError::Refused(format!("{key} required")))?;
    v.as_i64()
        .or_else(|| v.as_str().and_then(|s| s.trim().parse().ok()))
        .ok_or_else(|| CoreError::Refused(format!("{key} is not an integer")))
}

pub fn dispatch(session: &mut CoreSession, method: &str, args: &Value) -> Result<Value> {
    let name = method.trim();
    match name {
        "capabilities" => Ok(json!({ "origin_fetch": session.origin_fetch })),
        "isMetered" => Ok(json!({
            "metered": session.pairing.cache().is_metered(),
            "supported": true,
        })),
        "setMetered" => {
            let metered = args
                .get("metered")
                .and_then(Value::as_bool)
                .ok_or_else(|| CoreError::Refused("metered required".into()))?;
            session.pairing.cache().set_metered(metered);
            Ok(json!({ "ok": true, "metered": session.pairing.cache().is_metered() }))
        }
        "intents" => Ok(session.catalog().intents()),
        "peersSnapshot" => Ok(session.pairing.peers_snapshot()),
        "refreshDiscovery" => session.pairing.refresh_discovery(args),
        "discoveryAdvertisement" => Ok(session.pairing.discovery_advertisement()),
        "syncCatalog" => sync_catalog_full(session),
        "requestFill" => {
            let override_intent = opt_uuid_arg(args, "overrideIntentId")?;
            let override_all = args
                .get("overrideAllIntents")
                .and_then(Value::as_bool)
                .unwrap_or(false);
            session.pairing.cache().commit_reject_file_deletes();
            let scheduled = session
                .pairing
                .cache()
                .request_fill_with(override_intent, override_all)?;
            Ok(json!({ "ok": true, "scheduled": scheduled }))
        }
        "playablePath" => {
            let timeline = opt_f64_arg(args, "timelineSeconds")?;
            let (intent, mix) = (uuid_arg(args, "intentId")?, uuid_arg(args, "mixId")?);
            // Lock order: Journal (via now) before Playback — never Playback then Journal
            // (Peer yield takes Journal → Playback; inversion deadlocks under load).
            let now = session.now();
            let view = session
                .playback
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner())
                .view(now);
            Ok(session.pairing.cache().playable_path(intent, mix, timeline, view))
        }
        "playlog" => {
            let intent = opt_uuid_arg(args, "intentId")?;
            // Soft→Hard File deletes stay on fill pass / Sync / annotate — not this read.
            with_listen(session, |l| {
                l.playlog(intent, PLAYLOG_PAST_LIMIT, PLAYLOG_UPCOMING_LIMIT)
            })
        }
        "focusIntent" => {
            let intent = uuid_arg(args, "intentId")?;
            let focused = with_listen(session, |l| l.focus_intent(intent))?;
            Ok(json!({ "intentId": focused.to_string() }))
        }
        "beginTransport" => {
            let (intent, mix) = (uuid_arg(args, "intentId")?, opt_uuid_arg(args, "mixId")?);
            let from = StartFrom {
                explicit: opt_f64_arg(args, "positionSeconds")?,
                hold_playhead: args.get("holdPlayhead").and_then(Value::as_bool).unwrap_or(false),
            };
            with_takeover(
                session,
                |l| l.begin_takeover_source(intent, mix, from),
                |l, takeover| l.begin_transport(intent, mix, from, takeover),
            )
        }
        "playIntent" => {
            // Focused Intent's head (or `mixId`, row ▶) becomes Current and plays here.
            let (intent, mix) = (opt_uuid_arg(args, "intentId")?, opt_uuid_arg(args, "mixId")?);
            with_takeover(
                session,
                |l| l.play_intent_takeover_source(intent, mix),
                |l, takeover| l.play_intent(intent, mix, takeover),
            )
        }
        "resumeListening" => with_takeover(
            session,
            |l| l.resume_takeover_source(),
            |l, takeover| l.resume_listening(takeover),
        ),
        "previousRestore" => {
            // Previous on a Playlog past row: un-Play / un-Skip, Sequence[0] of its source
            // Intent, park displaced Current at its Intent Sequence[1], Focus, Current, play
            // here + peer yield.
            let mix = uuid_arg(args, "mixId")?;
            with_listen(session, |l| l.previous_restore(mix))
        }
        "tickPlayhead" => {
            let position = f64_arg(args, "positionSeconds")?;
            let head = with_listen(session, |l| l.tick_playhead(position))?;
            Ok(json!({ "positionSeconds": head }))
        }
        "reportPlayhead" => {
            let position = f64_arg(args, "positionSeconds")?;
            let head = with_listen(session, |l| l.report_playhead(position))?;
            Ok(json!({ "positionSeconds": head }))
        }
        "reportReleaseEnd" => with_listen(session, |l| l.release_end()).map(|v| {
            json!({
                "outcome": v["outcome"],
                "mixId": v["mix_id"],
                "positionSeconds": v["position_seconds"],
            })
        }),
        "skip" => {
            let intent = opt_uuid_arg(args, "intentId")?;
            with_listen(session, |l| l.skip(intent).map(|advanced| advanced.reply()))
        }
        "pause" => {
            let position = opt_f64_arg(args, "positionSeconds")?;
            with_listen(session, |l| l.pause(position))?;
            Ok(json!({ "ok": true }))
        }
        "yieldPlayback" => with_listen(session, |l| {
            let yielded = l.yield_playback()?;
            Ok(json!({ "ok": true, "yielded": yielded, "playing": l.pb.playing }))
        }),
        "peerPlayhead" => {
            let id = uuid_arg(args, "deviceId")?;
            session
                .pairing
                .sync()
                .peer_player_rpc(id, "GET", "/api/player/playhead", None)
        }
        "peerPause" => {
            let id = uuid_arg(args, "deviceId")?;
            session
                .pairing
                .sync()
                .peer_player_rpc(id, "POST", "/api/player/pause", None)
        }
        "peerPlay" => {
            let id = uuid_arg(args, "deviceId")?;
            session
                .pairing
                .sync()
                .peer_player_rpc(id, "POST", "/api/player/play", None)
        }
        "peerMarkPlayed" => {
            let id = uuid_arg(args, "deviceId")?;
            session
                .pairing
                .sync()
                .peer_player_rpc(id, "POST", "/api/player/mark_played", None)
        }
        "peerSkip" => {
            let id = uuid_arg(args, "deviceId")?;
            session
                .pairing
                .sync()
                .peer_player_rpc(id, "POST", "/api/player/skip", None)
        }
        "seek" => {
            let position = f64_arg(args, "positionSeconds")?;
            let head = with_listen(session, |l| l.seek(position))?;
            Ok(json!({ "positionSeconds": head }))
        }
        "stop" => {
            with_listen(session, |l| l.stop())?;
            Ok(json!({ "ok": true }))
        }
        "markPlayed" => {
            // Player "Mark played": no mixId, or the mesh Current, = Last heard + Played + advance
            // from the Focused Intent. Another mixId only marks it Played.
            let (mix, intent) = (opt_uuid_arg(args, "mixId")?, opt_uuid_arg(args, "intentId")?);
            with_listen(session, |l| match mix {
                Some(id) if Some(id) != l.current_release() => {
                    l.mark_played(Some(id)).map(|marked| json!({ "mixId": marked.to_string() }))
                }
                _ => l.mark_played_and_continue(intent).map(|advanced| advanced.reply()),
            })
        }
        "mixRate" => {
            let (mix, stars) = (uuid_arg(args, "mixId")?, i64_arg(args, "stars")?);
            with_listen(session, |l| l.rate_mix(mix, stars))
        }
        "mixTag" | "mixUntag" => {
            let mix = uuid_arg(args, "mixId")?;
            let tag = str_arg(args, "tag").ok_or_else(|| CoreError::Refused("tag required".into()))?;
            with_listen(session, |l| l.set_mix_tag(mix, tag, name == "mixTag"))
        }
        "tagsSuggest" => {
            let query = str_arg(args, "query").unwrap_or("");
            Ok(session.catalog().tags_suggest(query))
        }
        "mixMatchingIntents" => {
            let mix = uuid_arg(args, "mixId")?;
            session.catalog().matching_intents(mix)
        }
        "mixReject" => {
            let mix = uuid_arg(args, "mixId")?;
            with_listen(session, |l| l.reject_mix(mix))
        }
        "rejectAndContinue" => {
            // Player Reject of the mesh Current: MIX_REJECTED + fillup + settle next (no Skipped).
            let intent = opt_uuid_arg(args, "intentId")?;
            with_listen(session, |l| l.reject_and_continue(intent).map(|advanced| advanced.reply()))
        }
        "mixUnreject" => {
            let mix = uuid_arg(args, "mixId")?;
            with_listen(session, |l| l.un_reject_mix(mix))
        }
        "intentsSnapshot" => {
            let journal = session
                .journal
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner());
            Ok(intents::intents_snapshot(journal.state()))
        }
        "intentSequence" => {
            let intent = uuid_arg(args, "intentId")?;
            with_listen(session, |l| l.intent_sequence(intent))
        }
        "intentCreate" => with_listen(session, |l| l.intent_create(args)),
        "artistAdhocIntent" => {
            let artist = uuid_arg(args, "artistId")?;
            with_listen(session, |l| l.artist_adhoc_intent(artist))
        }
        "intentUpdate" => {
            let intent = uuid_arg(args, "intentId")?;
            with_listen(session, |l| l.intent_update(intent, args))
        }
        "intentDelete" => {
            let intent = uuid_arg(args, "intentId")?;
            with_listen(session, |l| l.intent_delete(intent))
        }
        "intentSetHours" => {
            let intent = uuid_arg(args, "intentId")?;
            let device = uuid_arg(args, "deviceId")?;
            let budget = i64_arg(args, "budgetSeconds")?;
            // Absent key → keep existing expiry (Python `_UNSET`). Explicit null clears.
            let expires_at = match args.get("expiresAt") {
                None => None,
                Some(Value::Null) => Some(None),
                Some(Value::String(s)) if s.is_empty() => Some(None),
                Some(Value::String(s)) => {
                    let stamp = Stamp::parse(s).map_err(|_| {
                        CoreError::Refused("expiresAt is not a datetime".into())
                    })?;
                    Some(Some(stamp))
                }
                Some(_) => {
                    return Err(CoreError::Refused(
                        "expiresAt must be an ISO datetime string or null".into(),
                    ))
                }
            };
            with_listen(session, |l| {
                l.intent_set_hours(intent, device, budget, expires_at)
            })
        }
        "intentRefreshSequence" => {
            let intent = uuid_arg(args, "intentId")?;
            with_listen(session, |l| l.intent_refresh_sequence(intent))
        }
        "intentSequenceDrop" => {
            let (intent, mix) = (uuid_arg(args, "intentId")?, uuid_arg(args, "mixId")?);
            with_listen(session, |l| {
                let _defer = l.fill.defer_nudge();
                l.sequence_committer().drop_release(intent, mix)
            })
        }
        "intentSequenceQueue" => {
            let (intent, mix) = (uuid_arg(args, "intentId")?, uuid_arg(args, "mixId")?);
            let position = str_arg(args, "position")
                .ok_or_else(|| CoreError::Refused("position required".into()))?;
            with_listen(session, |l| {
                let _defer = l.fill.defer_nudge();
                l.sequence_committer().queue_release(intent, mix, position)
            })
        }
        "coverPath" => Ok(session.pairing.cache().covers().cover_path(uuid_arg(args, "mixId")?)),
        "artistCoverPath" => {
            Ok(session
                .pairing
                .cache()
                .covers()
                .artist_cover_path(uuid_arg(args, "artistId")?))
        }
        "unpair" => {
            let id = uuid_arg(args, "deviceId")?;
            session.pairing.unpair(id)?;
            Ok(session.pairing.peers_snapshot())
        }
        "renameDevice" => {
            let name =
                str_arg(args, "name").ok_or_else(|| CoreError::Refused("name required".into()))?;
            session.pairing.rename_device(name)
        }
        "rememberPeerLocator" => {
            let id = uuid_arg(args, "deviceId")?;
            let url = str_arg(args, "url").ok_or_else(|| CoreError::Refused("url required".into()))?;
            session
                .journal
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner())
                .remember_locator(id, url)?;
            Ok(json!({ "ok": true }))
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
            let intent = opt_uuid_arg(args, "intentId")?;
            with_listen(session, |l| Ok(l.player_state(intent)))
        }
        "cacheSnapshot" => Ok(session.pairing.cache().snapshot()),
        "activitySnapshot" => Ok(session.pairing.activity().snapshot()),
        "cacheSupplyHeadline" => Ok(session.pairing.cache().headline(session.origin_fetch)),
        "musicDirSettings" => Ok(json!({
            "musicDir": session.pairing.cache().music_dir().to_string_lossy(),
        })),
        "setMusicDir" => {
            let path = str_arg(args, "path")
                .ok_or_else(|| CoreError::Refused("path required".into()))?;
            let path = std::path::Path::new(path);
            if path.as_os_str().is_empty() {
                return Err(CoreError::Refused("path required".into()));
            }
            session
                .pairing
                .cache()
                .set_music_dir(path)
                .map_err(CoreError::Refused)?;
            Ok(json!({
                "ok": true,
                "musicDir": session.pairing.cache().music_dir().to_string_lossy(),
            }))
        }
        "originCookiesSettings" => {
            let over = crate::origin_download::ytdlp_cookies_override();
            let env = crate::origin_download::ytdlp_cookies_from_process_env()
                .ok()
                .flatten();
            let active = over.clone().or(env);
            Ok(json!({
                "cookiefile": active.as_ref().and_then(|c| c.cookiefile.clone()),
                "cookiesFromBrowser": active.as_ref().and_then(|c| c.cookies_from_browser.clone()),
                "override": over.is_some(),
            }))
        }
        "setOriginCookies" => {
            let file = str_arg(args, "cookiefile")
                .map(str::trim)
                .filter(|s| !s.is_empty())
                .map(str::to_string);
            let browser = str_arg(args, "cookiesFromBrowser")
                .map(str::trim)
                .filter(|s| !s.is_empty())
                .map(str::to_string);
            match (file, browser) {
                (Some(_), Some(_)) => {
                    return Err(CoreError::Refused(
                        "set cookiefile or cookiesFromBrowser, not both".into(),
                    ));
                }
                (Some(path), None) => {
                    crate::origin_download::set_ytdlp_cookies_override(Some(
                        crate::origin_download::YtdlpCookies {
                            cookiefile: Some(path),
                            cookies_from_browser: None,
                            user_agent: None,
                        },
                    ));
                }
                (None, Some(spec)) => {
                    crate::origin_download::set_ytdlp_cookies_override(Some(
                        crate::origin_download::YtdlpCookies {
                            cookiefile: None,
                            cookies_from_browser: Some(spec),
                            user_agent: None,
                        },
                    ));
                }
                (None, None) => {
                    crate::origin_download::set_ytdlp_cookies_override(None);
                }
            }
            session
                .pairing
                .cache()
                .maybe_publish_origin_cookies_on_start();
            let over = crate::origin_download::ytdlp_cookies_override();
            Ok(json!({
                "ok": true,
                "cookiefile": over.as_ref().and_then(|c| c.cookiefile.clone()),
                "cookiesFromBrowser": over.as_ref().and_then(|c| c.cookies_from_browser.clone()),
            }))
        }
        "mixesSnapshot" => Ok(session.pairing.cache().mixes_snapshot()),
        "artistsSnapshot" => Ok(session.pairing.cache().artists_snapshot()),
        // Do not wrap add/refresh in `with_listen`: listing/cover I/O (and FakeSource
        // inline tests) must not re-enter the Journal mutex held by Listen.
        "artistsAdd" => crate::artists::dispatch_add(session, args),
        "artistsSearch" => crate::artists::dispatch_search(session, args),
        "artistsListUploads" => crate::artists::dispatch_list_uploads(session, args),
        "artistsRefresh" => crate::artists::dispatch_refresh(session, args),
        "artistDelete" => {
            let artist = uuid_arg(args, "artistId")?;
            with_listen(session, |l| l.delete_artist(artist))
        }
        "eventsPage" => {
            let mut limit = args
                .get("limit")
                .and_then(|v| v.as_u64().or_else(|| v.as_i64().map(|n| n as u64)))
                .map(|n| n as usize)
                .unwrap_or(DEFAULT_EVENTS_PAGE_LIMIT);
            if limit == 0 {
                return Err(CoreError::Refused("limit must be > 0".into()));
            }
            if limit > MAX_EVENTS_PAGE_LIMIT {
                limit = MAX_EVENTS_PAGE_LIMIT;
            }
            let before_rowid = args.get("beforeRowid").and_then(|v| {
                if v.is_null() {
                    None
                } else {
                    v.as_i64()
                        .or_else(|| v.as_u64().map(|n| n as i64))
                        .or_else(|| v.as_str().and_then(|s| s.trim().parse().ok()))
                }
            });
            let exclude_owned: Vec<String> = match args.get("excludeTypes") {
                None => vec!["playhead".into()],
                Some(Value::Null) => vec!["playhead".into()],
                Some(Value::Array(arr)) => arr
                    .iter()
                    .filter_map(Value::as_str)
                    .map(str::to_string)
                    .collect(),
                Some(_) => {
                    return Err(CoreError::Refused("excludeTypes must be an array".into()))
                }
            };
            let exclude: HashSet<&str> = exclude_owned.iter().map(String::as_str).collect();
            let journal = session
                .journal
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner());
            let (rows, has_more) = journal.events_newest(limit, before_rowid, &exclude)?;
            let state = journal.state();
            let entries: Vec<Value> = rows
                .iter()
                .map(|(rowid, event)| {
                    json!({
                        "rowid": rowid,
                        "id": event.id().to_string(),
                        "type": event.event_type().as_str(),
                        "device_id": event.device_id().to_string(),
                        "device_name": event_source_name(state, event.device_id()),
                        "seq": event.seq(),
                        "created_at": event.created_at().wire(),
                        "summary": summarize_event(event, state),
                        "payload": activity_event_payload(event),
                    })
                })
                .collect();
            let next_before_rowid = entries
                .iter()
                .filter_map(|e| e.get("rowid").and_then(Value::as_i64))
                .min();
            Ok(json!({
                "entries": entries,
                "has_more": has_more,
                "next_before_rowid": next_before_rowid,
            }))
        }
        _ => match NOT_IMPLEMENTED.iter().find(|(m, _)| *m == name) {
            Some((_, owner)) => Err(CoreError::NotImplemented(format!(
                "{name} is not implemented in tunebag-core yet ({owner})"
            ))),
            None => Err(CoreError::UnknownMethod(name.to_string())),
        },
    }
}

/// Drop expired device hours before a Sync pull (Python `_sync_body` head).
pub(crate) fn sync_catalog_prepare(session: &mut CoreSession) -> Result<()> {
    with_listen(session, |l| {
        let _ = l.apply_expired_hours()?;
        Ok(())
    })
}

/// Soft→Hard deletes and expired hours, then Catalog maintenance for what the pull brought in.
pub(crate) fn sync_catalog_finish(session: &mut CoreSession) -> Result<()> {
    // Python `sync`: Soft -> Hard File deletes ride on Sync (after ingest, so a Reject
    // that arrived already aged loses its bytes in the same pass).
    session.pairing.cache().commit_reject_file_deletes();
    // Peer may have applied our expiry; drop exclusive locals after ingest.
    // Python SYNC maintenance: empty Assignment + non-empty Sequence (Explore seed
    // LWW) must redraw before Cache fill, or Playlog stays empty.
    with_listen(session, |l| {
        let _ = l.apply_expired_hours()?;
        let _defer = l.fill.defer_nudge();
        l.after_catalog_change(CatalogChange::Synced)
    })
}

/// Full Sync for in-process / test callers (holds the session for the whole pass).
/// The FFI path releases SESSION during peer HTTP — see `ffi::bridge_invoke_json`.
fn sync_catalog_full(session: &mut CoreSession) -> Result<Value> {
    sync_catalog_prepare(session)?;
    let synced = session.pairing.sync().sync_catalog()?;
    sync_catalog_finish(session)?;
    Ok(synced)
}

/// Peer player RPCs that must not hold the FFI SESSION lock across HTTP.
pub(crate) fn is_peer_rpc_method(name: &str) -> bool {
    matches!(
        name,
        "peerPlayhead" | "peerPause" | "peerPlay" | "peerMarkPlayed" | "peerSkip"
    )
}

/// Takeover verbs: plan under SESSION, fetch outside, commit under SESSION.
pub(crate) fn is_takeover_method(name: &str) -> bool {
    matches!(name, "beginTransport" | "playIntent" | "resumeListening")
}

/// Clone the sync handle and parse the Peer RPC target (SESSION may drop after this).
pub(crate) fn peer_rpc_prepare(
    session: &CoreSession,
    method: &str,
    args: &Value,
) -> Result<(Arc<PeerSync>, Uuid, &'static str, &'static str)> {
    let id = uuid_arg(args, "deviceId")?;
    let (http_method, path) = match method {
        "peerPlayhead" => ("GET", "/api/player/playhead"),
        "peerPause" => ("POST", "/api/player/pause"),
        "peerPlay" => ("POST", "/api/player/play"),
        "peerMarkPlayed" => ("POST", "/api/player/mark_played"),
        "peerSkip" => ("POST", "/api/player/skip"),
        _ => return Err(CoreError::UnknownMethod(method.to_string())),
    };
    Ok((session.pairing.sync().clone(), id, http_method, path))
}

pub(crate) fn peer_rpc_run(
    sync: &PeerSync,
    device_id: Uuid,
    http_method: &str,
    path: &str,
) -> Result<Value> {
    sync.peer_player_rpc(device_id, http_method, path, None)
}

/// Plan step for a takeover verb + sync clone (SESSION may drop before [`takeover_fetch`]).
pub(crate) fn takeover_plan(
    session: &mut CoreSession,
    method: &str,
    args: &Value,
) -> Result<(Option<TakeoverSource>, Arc<PeerSync>)> {
    let source = match method {
        "beginTransport" => {
            let (intent, mix) = (uuid_arg(args, "intentId")?, opt_uuid_arg(args, "mixId")?);
            let from = StartFrom {
                explicit: opt_f64_arg(args, "positionSeconds")?,
                hold_playhead: args.get("holdPlayhead").and_then(Value::as_bool).unwrap_or(false),
            };
            with_listen(session, |l| l.begin_takeover_source(intent, mix, from))?
        }
        "playIntent" => {
            let (intent, mix) = (opt_uuid_arg(args, "intentId")?, opt_uuid_arg(args, "mixId")?);
            with_listen(session, |l| l.play_intent_takeover_source(intent, mix))?
        }
        "resumeListening" => with_listen(session, |l| l.resume_takeover_source())?,
        _ => return Err(CoreError::UnknownMethod(method.to_string())),
    };
    Ok((source, session.pairing.sync().clone()))
}

pub(crate) fn takeover_fetch(sync: &PeerSync, source: Option<TakeoverSource>) -> Option<Takeover> {
    takeover::fetch(sync, source, FAST_PLAYER_TIMEOUT)
}

/// Commit step after [`takeover_fetch`] (SESSION held again).
pub(crate) fn takeover_commit(
    session: &mut CoreSession,
    method: &str,
    args: &Value,
    takeover: Option<&Takeover>,
) -> Result<Value> {
    match method {
        "beginTransport" => {
            let (intent, mix) = (uuid_arg(args, "intentId")?, opt_uuid_arg(args, "mixId")?);
            let from = StartFrom {
                explicit: opt_f64_arg(args, "positionSeconds")?,
                hold_playhead: args.get("holdPlayhead").and_then(Value::as_bool).unwrap_or(false),
            };
            with_listen(session, |l| l.begin_transport(intent, mix, from, takeover))
        }
        "playIntent" => {
            let (intent, mix) = (opt_uuid_arg(args, "intentId")?, opt_uuid_arg(args, "mixId")?);
            with_listen(session, |l| l.play_intent(intent, mix, takeover))
        }
        "resumeListening" => with_listen(session, |l| l.resume_listening(takeover)),
        _ => Err(CoreError::UnknownMethod(method.to_string())),
    }
}
