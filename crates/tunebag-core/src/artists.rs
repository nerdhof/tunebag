//! Artist ingest + delete: `artistsAdd` / `artistsRefresh` / `artistDelete` (Python
//! `DeviceAgent.add_artists` / `refresh_artists` / `delete_artist`). Listing via
//! [`crate::source`]; Catalog writes are `artist_added` / `mix_added` / `artist_deleted`
//! Events; maintenance mirrors `ARTIST_INGEST` / `ARTIST_DELETE`.
//!
//! **Host queue:** Flutter serializes all bridge invokes on one queue. Listing + cover HTTP
//! must not run under that invoke — otherwise Refresh all starves Rate / Tag / snapshots.
//! Production schedules a `tunebag-artist-ingest` thread and returns `{ started: true }`.
//! Tests with a FakeSource override still run inline so counts stay assertable.
//!
//! Add / refresh must **not** run through `with_listen` (Journal already locked): dispatch
//! locks the Journal only for short Catalog writes. Delete is a sync Catalog verb and
//! **does** use `with_listen` (same shape as Un-reject).

use std::cell::RefCell;
use std::collections::HashMap;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;

use serde_json::{json, Value};
use uuid::Uuid;

use crate::cache_fill::CacheFill;
use crate::catalog::Result;
use crate::event::EventType;
use crate::journal::Journal;
use crate::notice::{self, Section};
use crate::playback::{refuse, Listen, Playback};
use crate::projection::Mix;
use crate::release_cache::ReleaseCache;
use crate::session::CoreSession;
use crate::source::{
    bandcamp_normalize_artist_url, default_source, release_from_upload, youtube_normalize_artist_url,
    NewRelease, Source, SourceError,
};

thread_local! {
    /// Test seam: inject [`FakeSource`] (or other) for invoke-level tests.
    static SOURCE_OVERRIDE: RefCell<Option<Arc<dyn Source>>> = const { RefCell::new(None) };
}

/// Single-flight: a second add/refresh while one runs returns `busy` instead of stacking.
static INGEST_BUSY: AtomicBool = AtomicBool::new(false);

/// Install a listing source for this thread (tests). Pass `None` to clear.
#[cfg(test)]
pub(crate) fn set_test_source(source: Option<Arc<dyn Source>>) {
    SOURCE_OVERRIDE.with(|slot| {
        *slot.borrow_mut() = source;
    });
}

fn listing_source() -> Arc<dyn Source> {
    SOURCE_OVERRIDE.with(|slot| {
        if let Some(s) = slot.borrow().as_ref() {
            return Arc::clone(s);
        }
        Arc::new(default_source(None))
    })
}

fn run_inline() -> bool {
    SOURCE_OVERRIDE.with(|slot| slot.borrow().is_some())
}

fn normalize_artist_url(url: &str) -> String {
    let cleaned = url.trim().trim_end_matches('/');
    bandcamp_normalize_artist_url(cleaned)
        .or_else(|| youtube_normalize_artist_url(cleaned))
        .unwrap_or_else(|| cleaned.to_string())
}

fn source_err(e: SourceError) -> crate::catalog::CoreError {
    refuse(e.0)
}

/// Bridge default when `minDurationSeconds` is omitted (Python `device_shell_host`).
pub(crate) const BRIDGE_DEFAULT_MIN_DURATION_SECONDS: i64 = 600;

enum IngestJob {
    Add {
        urls: Vec<String>,
        min_duration: i64,
    },
    Refresh {
        artists: Vec<(Uuid, String)>,
        min_duration: i64,
    },
}

pub(crate) fn dispatch_add(session: &mut CoreSession, args: &Value) -> Result<Value> {
    let urls = parse_urls(args)?;
    let min_duration = parse_min_duration(args);
    let fill = session.pairing.cache().clone();
    let cache = fill.release_cache().clone();
    schedule_ingest(fill, cache, IngestJob::Add { urls, min_duration })
}

pub(crate) fn dispatch_refresh(session: &mut CoreSession, args: &Value) -> Result<Value> {
    let min_duration = parse_min_duration(args);
    let fill = session.pairing.cache().clone();
    let cache = fill.release_cache().clone();
    let artists = resolve_refresh_artists(&fill, args)?;
    schedule_ingest(
        fill,
        cache,
        IngestJob::Refresh {
            artists,
            min_duration,
        },
    )
}

fn resolve_refresh_artists(fill: &CacheFill, args: &Value) -> Result<Vec<(Uuid, String)>> {
    let journal = fill
        .journal()
        .lock()
        .unwrap_or_else(|p| p.into_inner());
    let state = journal.state();
    match args.get("artistIds").filter(|v| !v.is_null()) {
        None => Ok(state
            .artists
            .values()
            .map(|a| (a.id, a.url.clone()))
            .collect()),
        Some(Value::Array(arr)) => {
            let mut out = Vec::with_capacity(arr.len());
            for item in arr {
                let raw = item
                    .as_str()
                    .ok_or_else(|| refuse("artistIds entries must be strings"))?;
                let id = Uuid::parse_str(raw)
                    .map_err(|_| refuse(format!("artistIds entry is not a UUID: {raw}")))?;
                let artist = state
                    .artists
                    .get(&id)
                    .ok_or_else(|| refuse(format!("unknown artist {id}")))?;
                out.push((artist.id, artist.url.clone()));
            }
            Ok(out)
        }
        Some(_) => Err(refuse("artistIds must be an array")),
    }
}

fn schedule_ingest(fill: Arc<CacheFill>, cache: ReleaseCache, job: IngestJob) -> Result<Value> {
    let source = listing_source();

    if run_inline() {
        let added = run_ingest_job(&fill, &cache, source.as_ref(), job)?;
        notice::mark(&[Section::Mixes]);
        return Ok(artists_reply_locked(&fill, added));
    }

    if INGEST_BUSY.swap(true, Ordering::SeqCst) {
        return Ok(json!({
            "ok": true,
            "started": false,
            "busy": true,
            "added": 0,
            "mixes": catalog_counts(&fill).0,
            "artists": catalog_counts(&fill).1,
        }));
    }

    let (mixes, artists) = catalog_counts(&fill);
    let reply = json!({
        "ok": true,
        "started": true,
        "busy": false,
        "added": 0,
        "mixes": mixes,
        "artists": artists,
    });

    let spawned = std::thread::Builder::new()
        .name("tunebag-artist-ingest".into())
        .spawn(move || {
            let _clear = BusyClear;
            if let Err(e) = run_ingest_job(&fill, &cache, source.as_ref(), job) {
                eprintln!("tunebag-core artist ingest failed: {e}");
            }
            notice::emit(&[Section::Mixes, Section::Intents, Section::Cache]);
        });
    if let Err(e) = spawned {
        INGEST_BUSY.store(false, Ordering::SeqCst);
        return Err(refuse(format!("failed to start artist ingest: {e}")));
    }
    Ok(reply)
}

struct BusyClear;
impl Drop for BusyClear {
    fn drop(&mut self) {
        INGEST_BUSY.store(false, Ordering::SeqCst);
    }
}

fn catalog_counts(fill: &CacheFill) -> (usize, usize) {
    let journal = fill
        .journal()
        .lock()
        .unwrap_or_else(|p| p.into_inner());
    let state = journal.state();
    (state.mixes.len(), state.artists.len())
}

fn artists_reply_locked(fill: &CacheFill, added: usize) -> Value {
    let (mixes, artists) = catalog_counts(fill);
    json!({
        "ok": true,
        "added": added,
        "mixes": mixes,
        "artists": artists,
    })
}

fn with_catalog_listen<R>(
    fill: &Arc<CacheFill>,
    cache: &ReleaseCache,
    f: impl FnOnce(&mut Listen<'_>) -> Result<R>,
) -> Result<R> {
    let mut journal: std::sync::MutexGuard<'_, Journal> = fill
        .journal()
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    // Catalog-only path: scratch Playback is never written (append / rebuild only).
    let mut scratch_pb = Playback::new();
    let mut listen = Listen {
        j: &mut journal,
        pb: &mut scratch_pb,
        cache,
        fill,
    };
    f(&mut listen)
}

fn run_ingest_job(
    fill: &Arc<CacheFill>,
    cache: &ReleaseCache,
    source: &dyn Source,
    job: IngestJob,
) -> Result<usize> {
    let _defer = fill.defer_nudge();
    let mut added_count = 0usize;
    let mut cover_jobs: Vec<(Uuid, String)> = Vec::new();

    match job {
        IngestJob::Add {
            urls,
            min_duration,
        } => {
            for url in urls {
                let listing = source.list_uploads(&url).map_err(source_err)?;
                let kept = with_catalog_listen(fill, cache, |l| {
                    let mut jobs = Vec::new();
                    let n = apply_listing_add(l, &listing, &url, min_duration, &mut jobs)?;
                    cover_jobs.extend(jobs);
                    Ok(n)
                })?;
                added_count += kept;
            }
        }
        IngestJob::Refresh {
            artists,
            min_duration,
        } => {
            for (artist_id, url) in artists {
                let listing = source.list_uploads(&url).map_err(source_err)?;
                let kept = with_catalog_listen(fill, cache, |l| {
                    let mut jobs = Vec::new();
                    let n = apply_uploads(l, artist_id, &listing.uploads, min_duration, &mut jobs)?;
                    cover_jobs.extend(jobs);
                    Ok(n)
                })?;
                added_count += kept;
            }
        }
    }

    for (mix_id, cover_url) in cover_jobs {
        let _ = ensure_cover_on_cache(cache, mix_id, &cover_url);
    }

    if added_count > 0 {
        let rebuilt = with_catalog_listen(fill, cache, |l| l.commit_rebuild_unfilled(false))?;
        if rebuilt {
            let _ = fill.request_fill();
        }
    }
    Ok(added_count)
}

fn apply_listing_add(
    listen: &mut Listen<'_>,
    listing: &crate::source::ArtistListing,
    requested_url: &str,
    min_duration: i64,
    cover_jobs: &mut Vec<(Uuid, String)>,
) -> Result<usize> {
    let artist_id = {
        let by_listing = artist_by_url(listen, &listing.url);
        let by_requested = artist_by_url(listen, requested_url);
        if let Some(id) = by_listing.or(by_requested) {
            id
        } else {
            let id = Uuid::new_v4();
            listen.append(
                EventType::ArtistAdded,
                json!({
                    "id": id.to_string(),
                    "platform": listing.platform.as_str(),
                    "platform_id": listing.platform_id,
                    "name": listing.name,
                    "url": listing.url,
                }),
            )?;
            id
        }
    };
    apply_uploads(listen, artist_id, &listing.uploads, min_duration, cover_jobs)
}

fn apply_uploads(
    listen: &mut Listen<'_>,
    artist_id: Uuid,
    uploads: &[crate::source::Upload],
    min_duration: i64,
    cover_jobs: &mut Vec<(Uuid, String)>,
) -> Result<usize> {
    let mut kept = 0usize;
    let mut by_platform = mixes_by_platform_key(listen);
    for upload in uploads {
        let Some(release) = release_from_upload(artist_id, upload, min_duration) else {
            continue;
        };
        let key = (release.platform.clone(), release.platform_id.clone());
        if let Some(existing_id) = by_platform.get(&key).copied() {
            if let Some(cover) = upload.cover_url.as_ref().filter(|c| !c.is_empty()) {
                if !listen.cache.has_cover(existing_id) {
                    cover_jobs.push((existing_id, cover.clone()));
                }
            }
            backfill_release_year(listen, existing_id, upload.release_year)?;
            by_platform.insert(key, existing_id);
            continue;
        }
        let mix_id = release.id;
        listen.append(EventType::MixAdded, release.to_payload())?;
        by_platform.insert(key, mix_id);
        if let Some(cover) = upload.cover_url.as_ref().filter(|c| !c.is_empty()) {
            cover_jobs.push((mix_id, cover.clone()));
        }
        kept += 1;
    }
    Ok(kept)
}

fn backfill_release_year(
    listen: &mut Listen<'_>,
    mix_id: Uuid,
    release_year: Option<i64>,
) -> Result<()> {
    let Some(year) = release_year else {
        return Ok(());
    };
    let Some(existing) = listen.j.state().mixes.get(&mix_id) else {
        return Ok(());
    };
    if existing.release_year.is_some() {
        return Ok(());
    }
    let payload = encode_existing_mix_with_year(existing, year);
    listen.append(EventType::MixAdded, payload)?;
    Ok(())
}

fn artist_by_url(listen: &Listen<'_>, url: &str) -> Option<Uuid> {
    let key = normalize_artist_url(url);
    listen
        .j
        .state()
        .artists
        .values()
        .find(|a| normalize_artist_url(&a.url) == key)
        .map(|a| a.id)
}

fn mixes_by_platform_key(listen: &Listen<'_>) -> HashMap<(String, String), Uuid> {
    listen
        .j
        .state()
        .mixes
        .values()
        .map(|m| ((m.platform.clone(), m.platform_id.clone()), m.id))
        .collect()
}

fn ensure_cover_on_cache(cache: &ReleaseCache, mix_id: Uuid, cover_url: &str) -> bool {
    if cache.has_cover(mix_id) {
        return true;
    }
    match fetch_cover_bytes(cover_url) {
        Ok(data) if !data.is_empty() => cache.put_cover(mix_id, &data).is_ok(),
        _ => false,
    }
}

fn fetch_cover_bytes(url: &str) -> std::result::Result<Vec<u8>, String> {
    use crate::origin_download::http_client::shared_agent;
    use std::io::Read;
    let resp = shared_agent()
        .get(url)
        .call()
        .map_err(|e| e.to_string())?;
    let mut bytes = Vec::new();
    resp.into_reader()
        .read_to_end(&mut bytes)
        .map_err(|e| e.to_string())?;
    Ok(bytes)
}

fn encode_existing_mix_with_year(mix: &Mix, release_year: i64) -> Value {
    let release = NewRelease {
        id: mix.id,
        artist_id: mix.artist_id,
        platform: mix.platform.clone(),
        platform_id: mix.platform_id.clone(),
        title: mix.title.clone(),
        url: mix.url.clone(),
        duration_seconds: mix.duration_seconds,
        size_bytes: mix.size_bytes,
        cover_url: mix.cover_url.clone(),
        release_year: Some(release_year),
        kind: mix.kind.clone(),
        tracks: mix
            .tracks
            .iter()
            .map(|t| crate::source::NewReleaseTrack {
                platform_id: t.platform_id.clone(),
                title: t.title.clone(),
                url: t.url.clone(),
                duration_seconds: t.duration_seconds,
                size_bytes: t.size_bytes,
            })
            .collect(),
    };
    release.to_payload()
}

fn parse_urls(args: &Value) -> Result<Vec<String>> {
    let arr = args
        .get("urls")
        .and_then(Value::as_array)
        .ok_or_else(|| refuse("urls required"))?;
    let mut urls = Vec::new();
    for item in arr {
        let s = item
            .as_str()
            .ok_or_else(|| refuse("urls entries must be strings"))?
            .trim();
        if !s.is_empty() {
            urls.push(s.to_string());
        }
    }
    Ok(urls)
}

fn parse_min_duration(args: &Value) -> i64 {
    args.get("minDurationSeconds")
        .and_then(|v| {
            v.as_i64()
                .or_else(|| v.as_u64().map(|n| n as i64))
                .or_else(|| v.as_str().and_then(|s| s.trim().parse().ok()))
        })
        .unwrap_or(BRIDGE_DEFAULT_MIN_DURATION_SECONDS)
}

impl Listen<'_> {
    /// `artistDelete`: sticky `ARTIST_DELETED`, then verb-side File cleanup for the
    /// removed Releases (Journal discards projection `LocalEffects`; same pattern as
    /// Soft→Hard Reject), then maintenance rebuild + Cache re-kick (Python `ARTIST_DELETE`).
    pub(crate) fn delete_artist(&mut self, artist_id: Uuid) -> Result<Value> {
        if !self.j.state().artists.contains_key(&artist_id) {
            return Err(refuse(format!("unknown artist {artist_id}")));
        }
        let mix_ids: Vec<Uuid> = self
            .j
            .state()
            .mixes
            .values()
            .filter(|m| m.artist_id == artist_id)
            .map(|m| m.id)
            .collect();
        let _defer = self.fill.defer_nudge();
        self.append(
            EventType::ArtistDeleted,
            json!({ "id": artist_id.to_string() }),
        )?;
        let mut removed = false;
        for mix_id in mix_ids {
            if self.cache.remove(mix_id) {
                removed = true;
                let _ = self.announce_presence(mix_id, false);
            }
        }
        if removed {
            notice::mark(&[Section::Cache]);
        }
        self.commit_rebuild_all()?;
        self.request_fill();
        Ok(json!({ "ok": true, "deleted": artist_id.to_string() }))
    }
}

#[cfg(test)]
fn install_fake(fake: crate::source::FakeSource) {
    set_test_source(Some(Arc::new(fake)));
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::session::CoreSession;
    use crate::source::{ArtistListing, FakeSource, Platform, Upload, DEFAULT_MIN_DURATION_SECONDS};
    use tempfile::tempdir;

    fn upload(platform_id: &str, title: &str, duration: i64) -> Upload {
        Upload {
            platform: Platform::SoundCloud,
            platform_id: platform_id.into(),
            title: title.into(),
            url: format!("https://soundcloud.com/dj/{platform_id}"),
            duration_seconds: duration,
            size_bytes: None,
            cover_url: None,
            release_year: Some(2020),
            tracks: vec![],
        }
    }

    #[test]
    fn add_artists_via_fake_source() {
        let dir = tempdir().unwrap();
        let mut session = CoreSession::start("t", dir.path().to_path_buf(), true).unwrap();
        let mut fake = FakeSource::new();
        fake.add_listing(
            "https://soundcloud.com/dj-alpha",
            ArtistListing {
                platform: Platform::SoundCloud,
                platform_id: "u1".into(),
                name: "DJ Alpha".into(),
                url: "https://soundcloud.com/dj-alpha".into(),
                uploads: vec![
                    upload("t1", "Long Set", 1800),
                    upload("t2", "Short", 60),
                ],
            },
        );
        install_fake(fake);
        let result = session
            .invoke(
                "artistsAdd",
                &json!({ "urls": ["https://soundcloud.com/dj-alpha"] }),
            )
            .unwrap();
        set_test_source(None);
        assert_eq!(result["ok"], true);
        assert_eq!(result["added"], 1);
        assert_eq!(result["artists"], 1);
        assert_eq!(result["mixes"], 1);
    }

    #[test]
    fn refresh_adds_new_upload_only() {
        let dir = tempdir().unwrap();
        let mut session = CoreSession::start("t", dir.path().to_path_buf(), true).unwrap();
        let mut fake = FakeSource::new();
        fake.add_listing(
            "https://soundcloud.com/dj-alpha",
            ArtistListing {
                platform: Platform::SoundCloud,
                platform_id: "u1".into(),
                name: "DJ Alpha".into(),
                url: "https://soundcloud.com/dj-alpha".into(),
                uploads: vec![upload("t1", "Long Set", 1800)],
            },
        );
        install_fake(fake);
        session
            .invoke(
                "artistsAdd",
                &json!({ "urls": ["https://soundcloud.com/dj-alpha/"] }),
            )
            .unwrap();

        let mut fake2 = FakeSource::new();
        fake2.add_listing(
            "https://soundcloud.com/dj-alpha",
            ArtistListing {
                platform: Platform::SoundCloud,
                platform_id: "u1".into(),
                name: "DJ Alpha".into(),
                url: "https://soundcloud.com/dj-alpha".into(),
                uploads: vec![
                    upload("t1", "Long Set", 1800),
                    upload("t3", "Newer Long", 2000),
                ],
            },
        );
        install_fake(fake2);
        let result = session.invoke("artistsRefresh", &json!({})).unwrap();
        set_test_source(None);
        assert_eq!(result["added"], 1);
        assert_eq!(result["mixes"], 2);
    }

    #[test]
    fn default_min_duration_bridge_keeps_10_min() {
        let dir = tempdir().unwrap();
        let mut session = CoreSession::start("t", dir.path().to_path_buf(), true).unwrap();
        let mut fake = FakeSource::new();
        fake.add_listing(
            "https://soundcloud.com/dj",
            ArtistListing {
                platform: Platform::SoundCloud,
                platform_id: "u1".into(),
                name: "DJ".into(),
                url: "https://soundcloud.com/dj".into(),
                uploads: vec![upload("mid", "Ten Min", 600)],
            },
        );
        install_fake(fake);
        let result = session
            .invoke("artistsAdd", &json!({ "urls": ["https://soundcloud.com/dj"] }))
            .unwrap();
        set_test_source(None);
        assert_eq!(result["added"], 1);
        let _ = DEFAULT_MIN_DURATION_SECONDS;
    }

    #[test]
    fn production_path_returns_started_without_blocking_on_network() {
        let dir = tempdir().unwrap();
        let mut session = CoreSession::start("t", dir.path().to_path_buf(), true).unwrap();
        set_test_source(None);
        let result = session.invoke("artistsRefresh", &json!({})).unwrap();
        assert_eq!(result["ok"], true);
        assert_eq!(result["started"], true);
        for _ in 0..50 {
            if !INGEST_BUSY.load(Ordering::SeqCst) {
                break;
            }
            std::thread::sleep(std::time::Duration::from_millis(10));
        }
        assert!(!INGEST_BUSY.load(Ordering::SeqCst));
    }

    fn listing(url: &str, platform_id: &str, name: &str, uploads: Vec<Upload>) -> (String, ArtistListing) {
        (
            url.to_string(),
            ArtistListing {
                platform: Platform::SoundCloud,
                platform_id: platform_id.into(),
                name: name.into(),
                url: url.into(),
                uploads,
            },
        )
    }

    fn add_two_artists(session: &mut CoreSession) {
        let mut fake = FakeSource::new();
        let (u1, l1) = listing(
            "https://soundcloud.com/dj-alpha",
            "alpha",
            "DJ Alpha",
            vec![upload("a1", "Alpha Long", 1800)],
        );
        let (u2, l2) = listing(
            "https://soundcloud.com/dj-beta",
            "beta",
            "DJ Beta",
            vec![upload("b1", "Beta Long", 1800)],
        );
        fake.add_listing(&u1, l1);
        fake.add_listing(&u2, l2);
        install_fake(fake);
        session
            .invoke("artistsAdd", &json!({ "urls": [u1, u2] }))
            .unwrap();
        set_test_source(None);
    }

    fn artist_id_named(session: &mut CoreSession, name: &str) -> Uuid {
        let snap = session.invoke("artistsSnapshot", &json!({})).unwrap();
        snap["artists"]
            .as_array()
            .unwrap()
            .iter()
            .find(|a| a["name"] == name)
            .and_then(|a| a["id"].as_str())
            .and_then(|s| Uuid::parse_str(s).ok())
            .unwrap_or_else(|| panic!("artist {name} missing"))
    }

    #[test]
    fn delete_unknown_artist_refuses() {
        let dir = tempdir().unwrap();
        let mut session = CoreSession::start("t", dir.path().to_path_buf(), true).unwrap();
        let err = session
            .invoke(
                "artistDelete",
                &json!({ "artistId": "00000000-0000-4000-8000-000000000099" }),
            )
            .unwrap_err();
        assert!(
            matches!(err, crate::catalog::CoreError::Refused(ref msg) if msg.contains("unknown artist")),
            "got {err:?}"
        );
    }

    #[test]
    fn delete_artist_removes_artist_and_mixes() {
        let dir = tempdir().unwrap();
        let mut session = CoreSession::start("t", dir.path().to_path_buf(), true).unwrap();
        add_two_artists(&mut session);
        let alpha = artist_id_named(&mut session, "DJ Alpha");
        let reply = session
            .invoke("artistDelete", &json!({ "artistId": alpha.to_string() }))
            .unwrap();
        assert_eq!(reply["ok"], true);
        assert_eq!(reply["deleted"], alpha.to_string());

        let artists = session.invoke("artistsSnapshot", &json!({})).unwrap();
        let names: Vec<_> = artists["artists"]
            .as_array()
            .unwrap()
            .iter()
            .map(|a| a["name"].as_str().unwrap().to_string())
            .collect();
        assert_eq!(names, vec!["DJ Beta"]);

        let mixes = session.invoke("mixesSnapshot", &json!({})).unwrap();
        let titles: Vec<_> = mixes["mixes"]
            .as_array()
            .unwrap()
            .iter()
            .map(|m| m["title"].as_str().unwrap().to_string())
            .collect();
        assert_eq!(titles, vec!["Beta Long"]);
    }

    #[test]
    fn delete_artist_strips_intent_artists_and_drops_artistless() {
        let dir = tempdir().unwrap();
        let mut session = CoreSession::start("t", dir.path().to_path_buf(), true).unwrap();
        add_two_artists(&mut session);
        let alpha = artist_id_named(&mut session, "DJ Alpha");
        let beta = artist_id_named(&mut session, "DJ Beta");
        let device = session.device_id.clone();

        let only_alpha = session
            .invoke(
                "intentCreate",
                &json!({
                    "name": "Alpha only",
                    "artistIds": [alpha.to_string()],
                    "deviceHours": [{ "deviceId": device, "budgetSeconds": 3600 }],
                }),
            )
            .unwrap();
        let both = session
            .invoke(
                "intentCreate",
                &json!({
                    "name": "Both",
                    "artistIds": [alpha.to_string(), beta.to_string()],
                    "deviceHours": [{ "deviceId": device, "budgetSeconds": 3600 }],
                }),
            )
            .unwrap();
        let only_id = only_alpha["intent"]["id"].as_str().unwrap().to_string();
        let both_id = both["intent"]["id"].as_str().unwrap().to_string();

        session
            .invoke("artistDelete", &json!({ "artistId": alpha.to_string() }))
            .unwrap();

        let snap = session.invoke("intentsSnapshot", &json!({})).unwrap();
        let intents = snap["intents"].as_array().unwrap();
        assert!(
            intents.iter().all(|i| i["id"] != only_id),
            "artistless Intent should be gone: {intents:?}"
        );
        let both_row = intents.iter().find(|i| i["id"] == both_id).expect("Both remains");
        let remaining: Vec<_> = both_row["artist_ids"]
            .as_array()
            .unwrap()
            .iter()
            .map(|v| v.as_str().unwrap().to_string())
            .collect();
        assert_eq!(remaining, vec![beta.to_string()]);
    }

    #[test]
    fn delete_artist_removes_local_files() {
        let dir = tempdir().unwrap();
        let data_dir = dir.path().to_path_buf();
        let mut session = CoreSession::start("t", data_dir.clone(), true).unwrap();
        add_two_artists(&mut session);
        let alpha = artist_id_named(&mut session, "DJ Alpha");
        let mixes = session.invoke("mixesSnapshot", &json!({})).unwrap();
        let alpha_mix = mixes["mixes"]
            .as_array()
            .unwrap()
            .iter()
            .find(|m| m["artist_id"] == alpha.to_string())
            .and_then(|m| m["id"].as_str())
            .map(|s| Uuid::parse_str(s).unwrap())
            .expect("alpha mix");
        let blob = data_dir.join("blobs").join(alpha_mix.to_string());
        std::fs::create_dir_all(blob.parent().unwrap()).unwrap();
        std::fs::write(&blob, b"audio:alpha").unwrap();
        assert!(blob.is_file());

        session
            .invoke("artistDelete", &json!({ "artistId": alpha.to_string() }))
            .unwrap();
        assert!(!blob.exists(), "deleted artist File should be removed");
    }
}
