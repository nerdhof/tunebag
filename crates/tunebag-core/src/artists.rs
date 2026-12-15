//! Artist ingest: `artistsAdd` / `artistsRefresh` (Python `DeviceAgent.add_artists` /
//! `refresh_artists`). Listing via [`crate::source`]; Catalog writes are `artist_added` /
//! `mix_added` Events; maintenance mirrors `ARTIST_INGEST`.

use std::cell::RefCell;
use std::collections::HashMap;
use std::sync::Arc;

use serde_json::{json, Value};
use uuid::Uuid;

use crate::catalog::Result;
use crate::event::EventType;
use crate::notice::{self, Section};
use crate::playback::{refuse, Listen};
use crate::projection::Mix;
use crate::source::{
    bandcamp_normalize_artist_url, default_source, release_from_upload, youtube_normalize_artist_url,
    NewRelease, Source, SourceError,
};

thread_local! {
    /// Test seam: inject [`FakeSource`] (or other) for invoke-level tests.
    static SOURCE_OVERRIDE: RefCell<Option<Arc<dyn Source>>> = const { RefCell::new(None) };
}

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

impl Listen<'_> {
    pub(crate) fn artists_add(&mut self, args: &Value) -> Result<Value> {
        let urls = parse_urls(args)?;
        let min_duration = parse_min_duration(args);
        let source = listing_source();
        self.ingest_from_urls(&urls, min_duration, source.as_ref())
    }

    pub(crate) fn artists_refresh(&mut self, args: &Value) -> Result<Value> {
        let min_duration = parse_min_duration(args);
        let source = listing_source();
        let artists = self.resolve_refresh_artists(args)?;
        self.ingest_refresh(&artists, min_duration, source.as_ref())
    }

    fn resolve_refresh_artists(&self, args: &Value) -> Result<Vec<(Uuid, String, String)>> {
        // (id, name, url)
        match args.get("artistIds").filter(|v| !v.is_null()) {
            None => Ok(self
                .j
                .state()
                .artists
                .values()
                .map(|a| (a.id, a.name.clone(), a.url.clone()))
                .collect()),
            Some(Value::Array(arr)) => {
                let mut out = Vec::with_capacity(arr.len());
                for item in arr {
                    let raw = item
                        .as_str()
                        .ok_or_else(|| refuse("artistIds entries must be strings"))?;
                    let id = Uuid::parse_str(raw)
                        .map_err(|_| refuse(format!("artistIds entry is not a UUID: {raw}")))?;
                    let artist = self
                        .j
                        .state()
                        .artists
                        .get(&id)
                        .ok_or_else(|| refuse(format!("unknown artist {id}")))?;
                    out.push((artist.id, artist.name.clone(), artist.url.clone()));
                }
                Ok(out)
            }
            Some(_) => Err(refuse("artistIds must be an array")),
        }
    }

    fn ingest_from_urls(
        &mut self,
        urls: &[String],
        min_duration: i64,
        source: &dyn Source,
    ) -> Result<Value> {
        let _defer = self.fill.defer_nudge();
        let mut added_count = 0usize;
        let mut cover_jobs: Vec<(Uuid, String)> = Vec::new();

        for url in urls {
            let listing = source.list_uploads(url).map_err(source_err)?;
            let mut jobs = Vec::new();
            let kept = self.apply_listing_add(&listing, url, min_duration, &mut jobs)?;
            added_count += kept;
            cover_jobs.extend(jobs);
        }

        for (mix_id, cover_url) in cover_jobs {
            let _ = self.ensure_cover_http(mix_id, &cover_url);
        }

        if added_count > 0 && self.commit_rebuild_unfilled(false)? {
            self.request_fill();
        }
        notice::mark(&[Section::Mixes]);
        Ok(self.artists_reply(added_count))
    }

    fn ingest_refresh(
        &mut self,
        artists: &[(Uuid, String, String)],
        min_duration: i64,
        source: &dyn Source,
    ) -> Result<Value> {
        let _defer = self.fill.defer_nudge();
        let mut added_count = 0usize;
        let mut cover_jobs: Vec<(Uuid, String)> = Vec::new();

        for (artist_id, _name, url) in artists {
            let listing = source.list_uploads(url).map_err(source_err)?;
            let mut jobs = Vec::new();
            let kept = self.apply_listing_refresh(*artist_id, &listing, min_duration, &mut jobs)?;
            added_count += kept;
            cover_jobs.extend(jobs);
        }

        for (mix_id, cover_url) in cover_jobs {
            let _ = self.ensure_cover_http(mix_id, &cover_url);
        }

        if added_count > 0 && self.commit_rebuild_unfilled(false)? {
            self.request_fill();
        }
        notice::mark(&[Section::Mixes]);
        Ok(self.artists_reply(added_count))
    }

    fn apply_listing_add(
        &mut self,
        listing: &crate::source::ArtistListing,
        requested_url: &str,
        min_duration: i64,
        cover_jobs: &mut Vec<(Uuid, String)>,
    ) -> Result<usize> {
        let artist_id = {
            let by_listing = self.artist_by_url(&listing.url);
            let by_requested = self.artist_by_url(requested_url);
            if let Some(id) = by_listing.or(by_requested) {
                id
            } else {
                let id = Uuid::new_v4();
                self.append(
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
        self.apply_uploads(artist_id, &listing.uploads, min_duration, cover_jobs)
    }

    fn apply_listing_refresh(
        &mut self,
        artist_id: Uuid,
        listing: &crate::source::ArtistListing,
        min_duration: i64,
        cover_jobs: &mut Vec<(Uuid, String)>,
    ) -> Result<usize> {
        self.apply_uploads(artist_id, &listing.uploads, min_duration, cover_jobs)
    }

    fn apply_uploads(
        &mut self,
        artist_id: Uuid,
        uploads: &[crate::source::Upload],
        min_duration: i64,
        cover_jobs: &mut Vec<(Uuid, String)>,
    ) -> Result<usize> {
        let mut kept = 0usize;
        let mut by_platform = self.mixes_by_platform_key();
        for upload in uploads {
            let Some(release) = release_from_upload(artist_id, upload, min_duration) else {
                continue;
            };
            let key = (release.platform.clone(), release.platform_id.clone());
            if let Some(existing_id) = by_platform.get(&key).copied() {
                if let Some(cover) = upload.cover_url.as_ref().filter(|c| !c.is_empty()) {
                    if !self.cache.has_cover(existing_id) {
                        cover_jobs.push((existing_id, cover.clone()));
                    }
                }
                self.backfill_release_year(existing_id, upload.release_year)?;
                // Refresh map in case year backfill rewrote (same id).
                by_platform.insert(key, existing_id);
                continue;
            }
            let mix_id = release.id;
            self.append(EventType::MixAdded, release.to_payload())?;
            by_platform.insert(key, mix_id);
            if let Some(cover) = upload.cover_url.as_ref().filter(|c| !c.is_empty()) {
                cover_jobs.push((mix_id, cover.clone()));
            }
            kept += 1;
        }
        Ok(kept)
    }

    fn backfill_release_year(&mut self, mix_id: Uuid, release_year: Option<i64>) -> Result<()> {
        let Some(year) = release_year else {
            return Ok(());
        };
        let Some(existing) = self.j.state().mixes.get(&mix_id) else {
            return Ok(());
        };
        if existing.release_year.is_some() {
            return Ok(());
        }
        let payload = encode_existing_mix_with_year(existing, year);
        self.append(EventType::MixAdded, payload)?;
        Ok(())
    }

    fn artist_by_url(&self, url: &str) -> Option<Uuid> {
        let key = normalize_artist_url(url);
        self.j
            .state()
            .artists
            .values()
            .find(|a| normalize_artist_url(&a.url) == key)
            .map(|a| a.id)
    }

    fn mixes_by_platform_key(&self) -> HashMap<(String, String), Uuid> {
        self.j
            .state()
            .mixes
            .values()
            .map(|m| ((m.platform.clone(), m.platform_id.clone()), m.id))
            .collect()
    }

    fn artists_reply(&self, added: usize) -> Value {
        let state = self.j.state();
        json!({
            "ok": true,
            "added": added,
            "mixes": state.mixes.len(),
            "artists": state.artists.len(),
        })
    }

    /// Soft-fail HTTP cover fetch into [`ReleaseCache`] (Python `ensure_cover` origin path).
    pub(crate) fn ensure_cover_http(&self, mix_id: Uuid, cover_url: &str) -> bool {
        if self.cache.has_cover(mix_id) {
            return true;
        }
        match fetch_cover_bytes(cover_url) {
            Ok(data) if !data.is_empty() => self.cache.put_cover(mix_id, &data).is_ok(),
            _ => false,
        }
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
        let _ = DEFAULT_MIN_DURATION_SECONDS; // agent default still exported
    }
}
