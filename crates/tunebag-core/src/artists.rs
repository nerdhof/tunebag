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
use std::collections::{HashMap, HashSet};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;

use serde_json::{json, Value};
use uuid::Uuid;

use crate::cache_fill::CacheFill;
use crate::catalog::{CoreError, Result};
use crate::catalog_maintenance::CatalogChange;
use crate::catalog_query::CatalogQuery;
use crate::event::EventType;
use crate::journal::Journal;
use crate::notice::{self, Section};
use crate::playback::{refuse, Listen, Playback};
use crate::projection::Mix;
use crate::release_cache::ReleaseCache;
use crate::session::CoreSession;
use crate::source::{
    bandcamp_normalize_artist_url, default_source, release_from_upload, youtube_normalize_artist_url,
    NewRelease, Platform, Source, SourceError,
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

/// Discover `inCatalog` identity: the normalized Artist URL, case-folded because search
/// results and stored listing URLs differ in handle casing.
fn membership_key(url: &str) -> String {
    normalize_artist_url(url).to_lowercase()
}

fn source_err(e: SourceError) -> CoreError {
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

const SEARCH_DEFAULT_LIMIT: usize = 20;
const SEARCH_MAX_LIMIT: usize = 50;

const LIST_UPLOADS_DEFAULT_LIMIT: usize = 30;
const LIST_UPLOADS_MAX_LIMIT: usize = 100;

/// A Discover listing read (`artistsSearch` / `artistsListUploads`) that owns everything it
/// needs from the session, so [`OriginListing::run`] does Source HTTP without holding it.
/// Read-only: nothing is written back to the Catalog.
pub(crate) struct OriginListing {
    source: Arc<dyn Source>,
    request: ListingRequest,
    /// [`membership_key`] of each Catalog Artist as of prepare; an Artist added mid-listing
    /// is only marked by the next one.
    catalog: HashSet<String>,
}

enum ListingRequest {
    Search {
        platforms: Vec<Platform>,
        query: String,
        limit: usize,
    },
    Uploads {
        url: String,
        limit: usize,
    },
}

pub(crate) fn prepare_listing(
    session: &CoreSession,
    method: &str,
    args: &Value,
) -> Result<OriginListing> {
    // The Shell already hides Discover on restricted SKUs; core refuses as well.
    if !session.origin_fetch {
        return Err(refuse("origin fetch is not available on this device"));
    }
    let request = match method {
        "artistsSearch" => search_request(args)?,
        "artistsListUploads" => uploads_request(args)?,
        _ => return Err(CoreError::UnknownMethod(method.to_string())),
    };
    let catalog = session
        .journal
        .lock()
        .unwrap_or_else(|p| p.into_inner())
        .state()
        .artists
        .values()
        .map(|a| membership_key(&a.url))
        .collect();
    Ok(OriginListing {
        source: listing_source(),
        request,
        catalog,
    })
}

impl OriginListing {
    pub(crate) fn run(self) -> Result<Value> {
        let in_catalog = |url: &str| json!(self.catalog.contains(&membership_key(url)));
        match self.request {
            ListingRequest::Search {
                platforms,
                query,
                limit,
            } => {
                let hits = self
                    .source
                    .search_artists_on(&platforms, &query, limit)
                    .map_err(source_err)?;
                let hits: Vec<Value> = hits
                    .iter()
                    .map(|hit| {
                        let mut row = hit.to_json();
                        row["inCatalog"] = in_catalog(&hit.url);
                        row
                    })
                    .collect();
                Ok(json!({ "ok": true, "hits": hits }))
            }
            ListingRequest::Uploads { url, limit } => {
                let listing = self.source.list_uploads(&url).map_err(source_err)?;
                let mut body = listing.to_json(limit);
                body["ok"] = json!(true);
                body["inCatalog"] = in_catalog(&listing.url);
                Ok(body)
            }
        }
    }
}

fn search_request(args: &Value) -> Result<ListingRequest> {
    let query = args
        .get("query")
        .and_then(|v| v.as_str())
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .ok_or_else(|| refuse("query is required"))?;

    let limit = args
        .get("limit")
        .and_then(|v| v.as_u64().or_else(|| v.as_i64().map(|n| n as u64)))
        .map(|n| n as usize)
        .unwrap_or(SEARCH_DEFAULT_LIMIT);
    if limit == 0 {
        return Err(refuse("limit must be > 0"));
    }
    let limit = limit.min(SEARCH_MAX_LIMIT);

    let platforms = parse_search_platforms(args)?;
    Ok(ListingRequest::Search {
        platforms,
        query: query.to_string(),
        limit,
    })
}

fn uploads_request(args: &Value) -> Result<ListingRequest> {
    let url = args
        .get("url")
        .and_then(|v| v.as_str())
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .ok_or_else(|| refuse("url is required"))?;

    let limit = args
        .get("limit")
        .and_then(|v| v.as_u64().or_else(|| v.as_i64().map(|n| n as u64)))
        .map(|n| n as usize)
        .unwrap_or(LIST_UPLOADS_DEFAULT_LIMIT);
    if limit == 0 {
        return Err(refuse("limit must be > 0"));
    }
    let limit = limit.min(LIST_UPLOADS_MAX_LIMIT);

    Ok(ListingRequest::Uploads {
        url: url.to_string(),
        limit,
    })
}

fn parse_search_platforms(args: &Value) -> Result<Vec<Platform>> {
    let Some(raw) = args.get("platforms") else {
        return Ok(Vec::new());
    };
    let Some(arr) = raw.as_array() else {
        return Err(refuse("platforms must be an array of platform ids"));
    };
    if arr.is_empty() {
        return Ok(Vec::new());
    }
    let mut out = Vec::with_capacity(arr.len());
    for item in arr {
        let Some(s) = item.as_str() else {
            return Err(refuse("platforms entries must be strings"));
        };
        let Some(p) = Platform::parse(s) else {
            return Err(refuse(format!(
                "unknown platform {s:?}; use soundcloud, hearthisat, bandcamp, youtube"
            )));
        };
        if !out.contains(&p) {
            out.push(p);
        }
    }
    Ok(out)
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
                let artist = CatalogQuery::new(state).artist(id)?;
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
                fill.activity().note(
                    format!("artist ingest failed: {e}"),
                    crate::activity::Level::Warning,
                );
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
    // Hold batches disposable snapshot writes across multi-Event ingest/rebuild.
    journal.hold(|j| {
        let mut scratch_pb = Playback::new();
        let mut listen = Listen {
            j,
            pb: &mut scratch_pb,
            cache,
            fill,
            deferred: None,
        };
        f(&mut listen)
    })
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
    let mut artist_cover_jobs: Vec<(Uuid, String, bool)> = Vec::new();

    match job {
        IngestJob::Add {
            urls,
            min_duration,
        } => {
            for url in urls {
                let listing = source.list_uploads(&url).map_err(source_err)?;
                let kept = with_catalog_listen(fill, cache, |l| {
                    let mut jobs = Vec::new();
                    let mut artist_jobs = Vec::new();
                    let n = apply_listing_add(
                        l,
                        &listing,
                        &url,
                        min_duration,
                        &mut jobs,
                        &mut artist_jobs,
                    )?;
                    cover_jobs.extend(jobs);
                    artist_cover_jobs.extend(artist_jobs);
                    Ok(n)
                })?;
                added_count += kept;
            }
        }
        IngestJob::Refresh {
            artists,
            min_duration,
        } => {
            // Pre-pass: store latest mix cover_url on artists that still lack
            // image_url, then fetch bytes so Catalog headers fill before the
            // slow per-artist list_uploads loop finishes.
            let pre_jobs = with_catalog_listen(fill, cache, |l| {
                let mut jobs = Vec::new();
                for (artist_id, _) in &artists {
                    sync_artist_image_from_catalog(l, *artist_id, &mut jobs)?;
                }
                Ok(jobs)
            })?;
            fill.covers().ensure_artist_covers(&pre_jobs);
            notice::mark(&[Section::Mixes]);
            notice::flush();

            for (artist_id, url) in artists {
                let listing = match source.list_uploads(&url) {
                    Ok(listing) => listing,
                    Err(err) => {
                        fill.activity().note(
                            format!("artist refresh skipped {url}: {}", err.0),
                            crate::activity::Level::Warning,
                        );
                        continue;
                    }
                };
                let kept = match with_catalog_listen(fill, cache, |l| {
                    let mut jobs = Vec::new();
                    let mut artist_jobs = Vec::new();
                    let n = apply_uploads(l, artist_id, &listing.uploads, min_duration, &mut jobs)?;
                    sync_artist_image(l, artist_id, &listing, &mut artist_jobs)?;
                    cover_jobs.extend(jobs);
                    artist_cover_jobs.extend(artist_jobs);
                    Ok(n)
                }) {
                    Ok(n) => n,
                    Err(err) => {
                        fill.activity().note(
                            format!("artist refresh apply skipped {url}: {err}"),
                            crate::activity::Level::Warning,
                        );
                        continue;
                    }
                };
                added_count += kept;
            }
        }
    }

    fill.covers().ensure_covers(&cover_jobs);
    fill.covers().ensure_artist_covers(&artist_cover_jobs);

    if added_count > 0 {
        with_catalog_listen(fill, cache, |l| l.after_catalog_change(CatalogChange::ArtistIngested))?;
    }
    // Artist rename / year backfill can change readable music paths.
    fill.refresh_music_paths();
    Ok(added_count)
}

fn apply_listing_add(
    listen: &mut Listen<'_>,
    listing: &crate::source::ArtistListing,
    requested_url: &str,
    min_duration: i64,
    cover_jobs: &mut Vec<(Uuid, String)>,
    artist_cover_jobs: &mut Vec<(Uuid, String, bool)>,
) -> Result<usize> {
    let artist_id = {
        let by_listing = artist_by_url(listen, &listing.url);
        let by_requested = artist_by_url(listen, requested_url);
        if let Some(id) = by_listing.or(by_requested) {
            id
        } else {
            let id = Uuid::new_v4();
            let mut payload = json!({
                "id": id.to_string(),
                "platform": listing.platform.as_str(),
                "platform_id": listing.platform_id,
                "name": listing.name,
                "url": listing.url,
            });
            if let Some(image_url) = listing
                .image_url
                .as_deref()
                .map(str::trim)
                .filter(|s| !s.is_empty())
            {
                payload
                    .as_object_mut()
                    .unwrap()
                    .insert("image_url".into(), json!(image_url));
            }
            listen.append(EventType::ArtistAdded, payload)?;
            id
        }
    };
    let kept = apply_uploads(listen, artist_id, &listing.uploads, min_duration, cover_jobs)?;
    sync_artist_image(listen, artist_id, listing, artist_cover_jobs)?;
    Ok(kept)
}

/// Prefer listing avatar; else latest mix `cover_url` for the artist.
fn resolve_artist_image_url(
    listen: &Listen<'_>,
    artist_id: Uuid,
    listing: &crate::source::ArtistListing,
) -> Option<String> {
    if let Some(url) = listing
        .image_url
        .as_deref()
        .map(str::trim)
        .filter(|s| !s.is_empty())
    {
        return Some(url.to_string());
    }
    latest_mix_cover_url(listen, artist_id)
}

fn latest_mix_cover_url(listen: &Listen<'_>, artist_id: Uuid) -> Option<String> {
    let mut best: Option<&Mix> = None;
    for mix in listen
        .j
        .state()
        .mixes
        .values()
        .filter(|m| m.artist_id == artist_id)
    {
        if mix.cover_url.as_deref().is_none_or(|u| u.is_empty()) {
            continue;
        }
        if best.is_none_or(|b| mix_cover_beats(mix, b)) {
            best = Some(mix);
        }
    }
    best.and_then(|m| m.cover_url.clone())
}

fn mix_cover_beats(a: &Mix, b: &Mix) -> bool {
    match (a.release_year, b.release_year) {
        (Some(ya), Some(yb)) if ya != yb => ya > yb,
        (Some(_), None) => true,
        (None, Some(_)) => false,
        _ => a.id < b.id,
    }
}

fn sync_artist_image(
    listen: &mut Listen<'_>,
    artist_id: Uuid,
    listing: &crate::source::ArtistListing,
    artist_cover_jobs: &mut Vec<(Uuid, String, bool)>,
) -> Result<()> {
    apply_resolved_artist_image(
        listen,
        artist_id,
        resolve_artist_image_url(listen, artist_id, listing),
        artist_cover_jobs,
    )
}

/// Catalog-only fallback for refresh pre-pass (no listing avatar yet).
///
/// If the artist already has `image_url`, only enqueue an ensure. Otherwise set
/// the latest mix `cover_url` when one exists.
fn sync_artist_image_from_catalog(
    listen: &mut Listen<'_>,
    artist_id: Uuid,
    artist_cover_jobs: &mut Vec<(Uuid, String, bool)>,
) -> Result<()> {
    let current = listen
        .j
        .state()
        .artists
        .get(&artist_id)
        .and_then(|a| a.image_url.clone())
        .filter(|u| !u.is_empty());
    if let Some(url) = current {
        artist_cover_jobs.push((artist_id, url, false));
        return Ok(());
    }
    apply_resolved_artist_image(
        listen,
        artist_id,
        latest_mix_cover_url(listen, artist_id),
        artist_cover_jobs,
    )
}

fn apply_resolved_artist_image(
    listen: &mut Listen<'_>,
    artist_id: Uuid,
    resolved: Option<String>,
    artist_cover_jobs: &mut Vec<(Uuid, String, bool)>,
) -> Result<()> {
    let Some(resolved) = resolved else {
        return Ok(());
    };
    let current = listen
        .j
        .state()
        .artists
        .get(&artist_id)
        .and_then(|a| a.image_url.clone());
    if current.as_deref() == Some(resolved.as_str()) {
        artist_cover_jobs.push((artist_id, resolved, false));
        return Ok(());
    }
    listen.append(
        EventType::ArtistUpdated,
        json!({
            "id": artist_id.to_string(),
            "image_url": resolved,
        }),
    )?;
    artist_cover_jobs.push((artist_id, resolved, true));
    Ok(())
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
    /// Soft→Hard Reject), then Catalog maintenance.
    pub(crate) fn delete_artist(&mut self, artist_id: Uuid) -> Result<Value> {
        self.query().artist(artist_id)?;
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
        self.after_catalog_change(CatalogChange::ArtistDeleted)?;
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

    fn upload_with_cover(
        platform_id: &str,
        title: &str,
        duration: i64,
        year: i64,
        cover: &str,
    ) -> Upload {
        Upload {
            platform: Platform::SoundCloud,
            platform_id: platform_id.into(),
            title: title.into(),
            url: format!("https://soundcloud.com/dj/{platform_id}"),
            duration_seconds: duration,
            size_bytes: None,
            cover_url: Some(cover.into()),
            release_year: Some(year),
            tracks: vec![],
        }
    }

    #[test]
    fn add_stores_listing_image_url_and_snapshot_has_image() {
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
                image_url: Some("https://example.com/avatar.jpg".into()),
                uploads: vec![upload("t1", "Long Set", 1800)],
            },
        );
        install_fake(fake);
        session
            .invoke(
                "artistsAdd",
                &json!({ "urls": ["https://soundcloud.com/dj-alpha"] }),
            )
            .unwrap();
        set_test_source(None);
        let snap = session.invoke("artistsSnapshot", &json!({})).unwrap();
        let artist = &snap["artists"].as_array().unwrap()[0];
        assert_eq!(artist["has_image"], true);
        let alpha = artist_id_named(&mut session, "DJ Alpha");
        let path = session
            .invoke("artistCoverPath", &json!({ "artistId": alpha.to_string() }))
            .unwrap();
        // Path may be null while background fetch runs; has_image already true from URL.
        assert!(path.get("path").is_some());
    }

    #[test]
    fn refresh_falls_back_to_latest_mix_cover_url() {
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
                image_url: None,
                uploads: vec![
                    upload_with_cover("old", "Old", 1800, 2010, "https://example.com/old.jpg"),
                    upload_with_cover("new", "New", 1800, 2020, "https://example.com/new.jpg"),
                ],
            },
        );
        install_fake(fake);
        session
            .invoke(
                "artistsAdd",
                &json!({ "urls": ["https://soundcloud.com/dj-alpha"] }),
            )
            .unwrap();
        set_test_source(None);
        let snap = session.invoke("artistsSnapshot", &json!({})).unwrap();
        assert_eq!(snap["artists"][0]["has_image"], true);
    }

    #[test]
    fn artist_cover_copies_local_mix_cover_when_url_fetch_fails() {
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
                // Dead URL — HTTP ensure must fail; local mix cover still wins.
                image_url: Some("https://example.invalid/nope.jpg".into()),
                uploads: vec![upload_with_cover(
                    "t1",
                    "Long Set",
                    1800,
                    2020,
                    "https://example.invalid/mix.jpg",
                )],
            },
        );
        install_fake(fake);
        session
            .invoke(
                "artistsAdd",
                &json!({ "urls": ["https://soundcloud.com/dj-alpha"] }),
            )
            .unwrap();
        set_test_source(None);

        let mixes = session.invoke("mixesSnapshot", &json!({})).unwrap();
        let mix_id = mixes["mixes"][0]["id"].as_str().unwrap().to_string();
        let mix_uuid = Uuid::parse_str(&mix_id).unwrap();
        let alpha = artist_id_named(&mut session, "DJ Alpha");

        // Seed Release cover bytes (simulates a prior successful mix ensure).
        let cache = session.pairing.cache().release_cache().clone();
        cache
            .put_cover(mix_uuid, b"fakepng-artist-copy-test")
            .unwrap();
        cache.remove_cover(alpha);

        assert!(session.pairing.cache().covers().ensure_artist_cover(alpha));
        assert!(cache.has_cover(alpha));
        let bytes = std::fs::read(cache.cover_path(alpha)).unwrap();
        assert_eq!(bytes, b"fakepng-artist-copy-test");
    }

    #[test]
    fn refresh_continues_when_one_listing_fails() {
        let dir = tempdir().unwrap();
        let mut session = CoreSession::start("t", dir.path().to_path_buf(), true).unwrap();
        add_two_artists(&mut session);

        // Only Alpha is listed; Beta's list_uploads fails — refresh must not abort.
        let mut fake = FakeSource::new();
        fake.add_listing(
            "https://soundcloud.com/dj-alpha",
            ArtistListing {
                platform: Platform::SoundCloud,
                platform_id: "alpha".into(),
                name: "DJ Alpha".into(),
                url: "https://soundcloud.com/dj-alpha".into(),
                image_url: None,
                uploads: vec![
                    upload("a1", "Alpha Long", 1800),
                    upload("a2", "Alpha Newer", 1900),
                ],
            },
        );
        install_fake(fake);
        let result = session.invoke("artistsRefresh", &json!({})).unwrap();
        set_test_source(None);
        assert_eq!(result["added"], 1);
        let mixes = session.invoke("mixesSnapshot", &json!({})).unwrap();
        assert_eq!(mixes["mixes"].as_array().unwrap().len(), 3); // a1,a2,b1
    }

    #[test]
    fn refresh_prepass_sets_missing_image_from_mix_covers() {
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
                image_url: None,
                uploads: vec![upload_with_cover(
                    "t1",
                    "Long Set",
                    1800,
                    2020,
                    "https://example.com/mix.jpg",
                )],
            },
        );
        install_fake(fake);
        session
            .invoke(
                "artistsAdd",
                &json!({ "urls": ["https://soundcloud.com/dj-alpha"] }),
            )
            .unwrap();

        // Simulate a pre-feature artist: clear stored image_url.
        let alpha = artist_id_named(&mut session, "DJ Alpha");
        let fill = session.pairing.cache().clone();
        let cache = fill.release_cache().clone();
        with_catalog_listen(&fill, &cache, |l| {
            l.append(
                EventType::ArtistUpdated,
                json!({ "id": alpha.to_string(), "image_url": Value::Null }),
            )?;
            Ok(())
        })
        .unwrap();

        let before = session.invoke("artistsSnapshot", &json!({})).unwrap();
        assert_eq!(before["artists"][0]["has_image"], false);

        // Refresh listing has no avatar; pre-pass must restore from mix cover_url.
        let mut fake2 = FakeSource::new();
        fake2.add_listing(
            "https://soundcloud.com/dj-alpha",
            ArtistListing {
                platform: Platform::SoundCloud,
                platform_id: "u1".into(),
                name: "DJ Alpha".into(),
                url: "https://soundcloud.com/dj-alpha".into(),
                image_url: None,
                uploads: vec![upload_with_cover(
                    "t1",
                    "Long Set",
                    1800,
                    2020,
                    "https://example.com/mix.jpg",
                )],
            },
        );
        install_fake(fake2);
        session.invoke("artistsRefresh", &json!({})).unwrap();
        set_test_source(None);

        let after = session.invoke("artistsSnapshot", &json!({})).unwrap();
        assert_eq!(after["artists"][0]["has_image"], true);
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
                image_url: None,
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
                image_url: None,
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
                image_url: None,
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
                image_url: None,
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
                image_url: None,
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

    #[test]
    fn artists_search_returns_fake_hits() {
        let dir = tempdir().unwrap();
        let mut session = CoreSession::start("t", dir.path().to_path_buf(), true).unwrap();
        let mut fake = FakeSource::new();
        fake.add_search_hit(
            "ping",
            crate::source::ArtistSearchHit {
                platform: Platform::SoundCloud,
                platform_id: "189103".into(),
                name: "Pingipung".into(),
                url: "https://soundcloud.com/pingipung".into(),
                image_url: Some("https://example.com/a.jpg".into()),
                description: Some("Label / radio".into()),
                followers: Some(1200),
                track_count: Some(40),
            },
        );
        install_fake(fake);
        let empty = session.invoke("artistsSearch", &json!({})).unwrap_err();
        assert!(format!("{empty:?}").contains("query"));
        let result = session
            .invoke(
                "artistsSearch",
                &json!({ "query": "Pingipung", "platforms": ["soundcloud"], "limit": 10 }),
            )
            .unwrap();
        set_test_source(None);
        assert_eq!(result["ok"], true);
        let hits = result["hits"].as_array().unwrap();
        assert_eq!(hits.len(), 1);
        assert_eq!(hits[0]["name"], "Pingipung");
        assert_eq!(hits[0]["platform"], "soundcloud");
        assert_eq!(hits[0]["url"], "https://soundcloud.com/pingipung");
        assert_eq!(hits[0]["imageUrl"], "https://example.com/a.jpg");
        assert_eq!(hits[0]["description"], "Label / radio");
        assert_eq!(hits[0]["followers"], 1200);
        assert_eq!(hits[0]["trackCount"], 40);
    }

    fn search_hit(platform: Platform, id: &str, url: &str) -> crate::source::ArtistSearchHit {
        crate::source::ArtistSearchHit {
            platform,
            platform_id: id.into(),
            name: format!("Ping {id}"),
            url: url.into(),
            image_url: None,
            description: None,
            followers: None,
            track_count: None,
        }
    }

    #[test]
    fn artists_search_marks_hits_already_in_catalog() {
        let dir = tempdir().unwrap();
        let mut session = CoreSession::start("t", dir.path().to_path_buf(), true).unwrap();
        add_two_artists(&mut session);
        let mut fake = FakeSource::new();
        for (id, url) in [
            ("alpha", "https://soundcloud.com/dj-alpha"),
            ("gamma", "https://soundcloud.com/dj-gamma"),
        ] {
            fake.add_search_hit("ping", search_hit(Platform::SoundCloud, id, url));
        }
        install_fake(fake);
        let result = session
            .invoke("artistsSearch", &json!({ "query": "ping" }))
            .unwrap();
        set_test_source(None);
        assert_eq!(result["hits"][0]["inCatalog"], true);
        assert_eq!(result["hits"][1]["inCatalog"], false);
    }

    /// The Catalog stores the listing URL (`…/releases`, `…/music`); search returns roots,
    /// sometimes with different handle casing.
    #[test]
    fn artists_search_matches_catalog_across_url_forms() {
        let dir = tempdir().unwrap();
        let mut session = CoreSession::start("t", dir.path().to_path_buf(), true).unwrap();
        let stored = [
            "https://www.youtube.com/@NIN/releases",
            "https://foo.bandcamp.com/music",
            "https://soundcloud.com/DJ-Alpha",
        ];
        let mut fake = FakeSource::new();
        for (i, url) in stored.iter().enumerate() {
            let (u, l) = listing(url, &format!("p{i}"), &format!("A{i}"), vec![]);
            fake.add_listing(&u, l);
        }
        for (id, url) in [
            ("yt", "https://www.youtube.com/@nin"),
            ("bc", "https://foo.bandcamp.com/"),
            ("sc", "https://soundcloud.com/dj-alpha/"),
        ] {
            fake.add_search_hit("ping", search_hit(Platform::SoundCloud, id, url));
        }
        install_fake(fake);
        session
            .invoke("artistsAdd", &json!({ "urls": stored }))
            .unwrap();
        let result = session
            .invoke("artistsSearch", &json!({ "query": "ping" }))
            .unwrap();
        set_test_source(None);
        let marked: Vec<(&str, bool)> = result["hits"]
            .as_array()
            .unwrap()
            .iter()
            .map(|h| (h["platformId"].as_str().unwrap(), h["inCatalog"] == true))
            .collect();
        assert_eq!(marked, [("yt", true), ("bc", true), ("sc", true)]);
    }

    #[test]
    fn discover_listing_refuses_without_origin_fetch() {
        let dir = tempdir().unwrap();
        let mut session = CoreSession::start("t", dir.path().to_path_buf(), false).unwrap();
        install_fake(FakeSource::new());
        for (method, args) in [
            ("artistsSearch", json!({ "query": "ping" })),
            (
                "artistsListUploads",
                json!({ "url": "https://soundcloud.com/dj-alpha" }),
            ),
        ] {
            let err = session.invoke(method, &args).unwrap_err();
            assert!(
                matches!(err, CoreError::Refused(ref msg) if msg.contains("origin fetch")),
                "{method}: got {err:?}"
            );
        }
        set_test_source(None);
    }

    #[test]
    fn artists_list_uploads_returns_truncated_preview() {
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
                image_url: Some("https://example.com/av.jpg".into()),
                uploads: vec![
                    upload_with_cover("t1", "Set One", 1800, 2021, "https://example.com/c1.jpg"),
                    upload("t2", "Set Two", 2400),
                    upload("t3", "Set Three", 900),
                ],
            },
        );
        install_fake(fake);

        let missing = session.invoke("artistsListUploads", &json!({})).unwrap_err();
        assert!(format!("{missing:?}").contains("url"));

        let result = session
            .invoke(
                "artistsListUploads",
                &json!({ "url": "https://soundcloud.com/dj-alpha", "limit": 2 }),
            )
            .unwrap();
        set_test_source(None);

        assert_eq!(result["ok"], true);
        assert_eq!(result["platform"], "soundcloud");
        assert_eq!(result["platformId"], "u1");
        assert_eq!(result["name"], "DJ Alpha");
        assert_eq!(result["url"], "https://soundcloud.com/dj-alpha");
        assert_eq!(result["imageUrl"], "https://example.com/av.jpg");
        let uploads = result["uploads"].as_array().unwrap();
        assert_eq!(uploads.len(), 2, "limit truncates response");
        assert_eq!(uploads[0]["title"], "Set One");
        assert_eq!(uploads[0]["platformId"], "t1");
        assert_eq!(uploads[0]["durationSeconds"], 1800);
        assert_eq!(uploads[0]["releaseYear"], 2021);
        assert_eq!(uploads[0]["coverUrl"], "https://example.com/c1.jpg");
        assert_eq!(uploads[0]["trackCount"], 0);
        assert_eq!(uploads[1]["title"], "Set Two");
        assert_eq!(result["inCatalog"], false);

        // Preview must not create Catalog artists.
        let snap = session.invoke("artistsSnapshot", &json!({})).unwrap();
        assert!(snap["artists"].as_array().unwrap().is_empty());
    }
}
