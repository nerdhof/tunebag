//! Cover hydrate: gets cover image bytes (Release and artist) onto this Device, pulled from a
//! live Peer first, then origin (`cover_fetch` URL fallbacks). Kicked at the end of a Cache fill
//! pass, and on demand by `coverPath` / `artistCoverPath` and artist ingest. Cover bytes are not
//! File bytes and not Metered.
//!
//! Locking: the Journal lock is only held for short reads, never across network or disk copies.

use std::collections::BTreeSet;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, MutexGuard};

use serde_json::{json, Value};
use uuid::Uuid;

use crate::cache_fill::LivePeer;
use crate::cover_fetch::{fetch_with_fallbacks, youtube_vi_extras_for_mix};
use crate::journal::Journal;
use crate::notice::{self, Section};
use crate::projection::Mix;
use crate::release_cache::ReleaseCache;

/// Sequence-prefix Releases whose covers are hydrated besides the Assignment (Python `_COVER_HYDRATE_SEQUENCE_PREFIX`).
const SEQUENCE_PREFIX: usize = 3;

/// Meet the paired Peers now; on-demand hydrates need handles outside a fill pass.
pub(crate) type MeetPeers = Box<dyn Fn() -> Vec<LivePeer> + Send + Sync>;
/// HTTP GET for origin cover bytes.
pub(crate) type OriginGet = Box<dyn Fn(&str) -> Result<Vec<u8>, String> + Send + Sync>;

fn lock<T>(m: &Mutex<T>) -> MutexGuard<'_, T> {
    m.lock().unwrap_or_else(|poisoned| poisoned.into_inner())
}

fn path_reply(path: Option<String>) -> Value {
    json!({ "path": path })
}

pub(crate) struct CoverHydrate {
    journal: Arc<Mutex<Journal>>,
    cache: ReleaseCache,
    meet: MeetPeers,
    origin_get: OriginGet,
}

impl CoverHydrate {
    pub(crate) fn new(
        journal: Arc<Mutex<Journal>>,
        cache: ReleaseCache,
        meet: MeetPeers,
        origin_get: OriginGet,
    ) -> Arc<Self> {
        Arc::new(Self {
            journal,
            cache,
            meet,
            origin_get,
        })
    }

    // --- pass end ----------------------------------------------------------------------------------

    /// Assignment Releases plus the first few Sequence entries per Intent that lack a local cover.
    pub(crate) fn targets(&self) -> Vec<Uuid> {
        let journal = lock(&self.journal);
        let state = journal.state();
        let Some(local) = state.local_device_id else {
            return Vec::new();
        };
        let mut seen = BTreeSet::new();
        let mut out = Vec::new();
        let mut add = |id: Uuid| {
            if state.mixes.contains_key(&id) && !self.cache.has_cover(id) && seen.insert(id) {
                out.push(id);
            }
        };
        for intent in state.intents.values() {
            if let Some(assignment) = state.assignments.get(&(intent.id, local)) {
                assignment.mix_ids.iter().for_each(|id| add(*id));
            }
            if let Some(sequence) = state.sequences.get(&intent.id) {
                sequence
                    .entries
                    .iter()
                    .take(SEQUENCE_PREFIX)
                    .for_each(|e| add(e.mix_id));
            }
        }
        out
    }

    /// Hydrate Release covers with the pass's Peer handles; `stop` ends it between Releases.
    pub(crate) fn hydrate(&self, targets: &[Uuid], peers: &[LivePeer], stop: &AtomicBool) {
        let mut cached = 0;
        for mix_id in targets {
            if stop.load(Ordering::SeqCst) {
                break;
            }
            if self.ensure_cover_with_peers(*mix_id, None, peers) {
                cached += 1;
            }
        }
        if cached > 0 {
            notice::mark(&[Section::Intents, Section::Player, Section::Playlog]);
        }
    }

    // --- artist ingest -----------------------------------------------------------------------------

    /// Artist add/refresh: one peer meet, then ensure each cover job (URL is the listing URL).
    pub(crate) fn ensure_covers(&self, jobs: &[(Uuid, String)]) {
        if jobs.is_empty() {
            return;
        }
        let peers = (self.meet)();
        for (mix_id, cover_url) in jobs {
            let _ = self.ensure_cover_with_peers(*mix_id, Some(cover_url.as_str()), &peers);
        }
    }

    /// Fetch/store artist images under `covers/<artist_id>`. `force` replaces bytes when the URL changed.
    pub(crate) fn ensure_artist_covers(&self, jobs: &[(Uuid, String, bool)]) {
        if jobs.is_empty() {
            return;
        }
        let peers = (self.meet)();
        for (artist_id, image_url, force) in jobs {
            if *force {
                self.cache.remove_cover(*artist_id);
            }
            let _ =
                self.ensure_artist_cover_with_peers(*artist_id, Some(image_url.as_str()), &peers);
        }
    }

    // --- on demand ---------------------------------------------------------------------------------

    /// `coverPath`: return a local cover path immediately, or `null` while a
    /// background ensure (peer / origin) runs. Never blocks the host invoke lane
    /// on meet / HTTP — Player / Now Playing refresh when the
    /// ensure marks Player (soft notice).
    pub(crate) fn cover_path(self: &Arc<Self>, mix_id: Uuid) -> Value {
        let path = self.cache.cover_path(mix_id);
        if path.is_file() {
            return path_reply(Some(path.to_string_lossy().into_owned()));
        }
        if !self.cache.has_cover(mix_id) {
            let this = Arc::clone(self);
            let _ = std::thread::Builder::new()
                .name("tunebag-cover".into())
                .spawn(move || {
                    let _ = this.ensure_cover(mix_id);
                    notice::flush();
                });
        }
        path_reply(None)
    }

    /// `artistCoverPath`: local artist image path, or `null` while a background ensure runs.
    pub(crate) fn artist_cover_path(self: &Arc<Self>, artist_id: Uuid) -> Value {
        let path = self.cache.cover_path(artist_id);
        if path.is_file() {
            return path_reply(Some(path.to_string_lossy().into_owned()));
        }
        if self.artist_image_url(artist_id).is_some() {
            let this = Arc::clone(self);
            let _ = std::thread::Builder::new()
                .name("tunebag-artist-cover".into())
                .spawn(move || {
                    let _ = this.ensure_artist_cover(artist_id);
                    notice::flush();
                });
        }
        path_reply(None)
    }

    // --- ensure ------------------------------------------------------------------------------------

    /// Python `DeviceAgent.ensure_cover`: local → peer pull → origin URL fallbacks.
    /// Soft-fails on network errors.
    fn ensure_cover(&self, mix_id: Uuid) -> bool {
        if self.cache.has_cover(mix_id) {
            return true;
        }
        let peers = (self.meet)();
        self.ensure_cover_with_peers(mix_id, None, &peers)
    }

    pub(crate) fn ensure_artist_cover(&self, artist_id: Uuid) -> bool {
        if self.cache.has_cover(artist_id) {
            return true;
        }
        let url = self.artist_image_url(artist_id);
        // Local mix copy works even when Catalog has no image_url.
        if url.is_none() && self.copy_local_mix_cover_to_artist(artist_id) {
            return true;
        }
        let peers = (self.meet)();
        self.ensure_artist_cover_with_peers(artist_id, url.as_deref(), &peers)
    }

    fn artist_image_url(&self, artist_id: Uuid) -> Option<String> {
        lock(&self.journal)
            .state()
            .artists
            .get(&artist_id)
            .and_then(|a| a.image_url.clone())
            .filter(|u| !u.is_empty())
    }

    /// Store the first live Peer's local cover bytes for `id` (Release or artist).
    fn pull_from_peers(&self, id: Uuid, peers: &[LivePeer]) -> bool {
        peers.iter().any(|peer| {
            matches!(peer.bytes.cover_bytes(id), Ok(Some(data)) if self.cache.put_cover(id, &data).is_ok())
        })
    }

    fn pull_from_origin(
        &self,
        id: Uuid,
        url: Option<&str>,
        page_url: Option<&str>,
        extras: &[String],
    ) -> bool {
        fetch_with_fallbacks(url, page_url, extras, &self.origin_get)
            .is_some_and(|data| self.cache.put_cover(id, &data).is_ok())
    }

    fn ensure_cover_with_peers(
        &self,
        mix_id: Uuid,
        url_override: Option<&str>,
        peers: &[LivePeer],
    ) -> bool {
        if self.cache.has_cover(mix_id) {
            return true;
        }
        if self.pull_from_peers(mix_id, peers) {
            notice::mark(&[Section::Intents, Section::Player]);
            return true;
        }

        let (cover_url, page_url, extras) = {
            let journal = lock(&self.journal);
            let Some(mix) = journal.state().mixes.get(&mix_id) else {
                return false;
            };
            let cover_url = url_override
                .map(str::to_string)
                .or_else(|| mix.cover_url.clone())
                .filter(|u| !u.is_empty());
            let page_url = mix.url.clone();
            let track_ids: Vec<String> = mix.tracks.iter().map(|t| t.platform_id.clone()).collect();
            let extras = youtube_vi_extras_for_mix(&mix.platform, &mix.platform_id, &track_ids);
            (cover_url, page_url, extras)
        };

        if cover_url.is_none() && extras.is_empty() {
            return false;
        }
        let stored = self.pull_from_origin(
            mix_id,
            cover_url.as_deref(),
            Some(page_url.as_str()),
            &extras,
        );
        if stored {
            notice::mark(&[Section::Intents, Section::Player]);
        }
        stored
    }

    fn ensure_artist_cover_with_peers(
        &self,
        artist_id: Uuid,
        image_url: Option<&str>,
        peers: &[LivePeer],
    ) -> bool {
        if self.cache.has_cover(artist_id) {
            return true;
        }
        if self.pull_from_peers(artist_id, peers) {
            notice::mark(&[Section::Mixes, Section::Intents, Section::Player]);
            return true;
        }
        // YouTube OLAK `s_p` playlist thumbs often 404; reuse an already-cached
        // Release cover for this artist when present (no network).
        if self.copy_local_mix_cover_to_artist(artist_id) {
            return true;
        }
        let (page_url, extras) = self.artist_cover_fetch_hints(artist_id);
        let stored = self.pull_from_origin(
            artist_id,
            image_url.filter(|u| !u.is_empty()),
            page_url.as_deref(),
            &extras,
        );
        if stored {
            notice::mark(&[Section::Mixes, Section::Intents, Section::Player]);
        }
        stored
    }

    /// Newest dated Release that already has local cover bytes.
    fn best_local_mix_cover_id(&self, artist_id: Uuid) -> Option<Uuid> {
        let journal = lock(&self.journal);
        let mut best: Option<&Mix> = None;
        for mix in journal
            .state()
            .mixes
            .values()
            .filter(|m| m.artist_id == artist_id)
        {
            if !self.cache.has_cover(mix.id) {
                continue;
            }
            let beats = match best {
                None => true,
                Some(b) => match (mix.release_year, b.release_year) {
                    (Some(ya), Some(yb)) if ya != yb => ya > yb,
                    (Some(_), None) => true,
                    (None, Some(_)) => false,
                    _ => mix.id < b.id,
                },
            };
            if beats {
                best = Some(mix);
            }
        }
        best.map(|m| m.id)
    }

    fn copy_local_mix_cover_to_artist(&self, artist_id: Uuid) -> bool {
        let Some(mix_id) = self.best_local_mix_cover_id(artist_id) else {
            return false;
        };
        let path = self.cache.cover_path(mix_id);
        let Ok(data) = std::fs::read(&path) else {
            return false;
        };
        if data.is_empty() {
            return false;
        }
        if self.cache.put_cover(artist_id, &data).is_ok() {
            notice::mark(&[Section::Mixes, Section::Intents, Section::Player]);
            true
        } else {
            false
        }
    }

    /// Hearthis page scrape + YouTube `vi/{id}` extras from the artist's Releases.
    fn artist_cover_fetch_hints(&self, artist_id: Uuid) -> (Option<String>, Vec<String>) {
        let journal = lock(&self.journal);
        let mut page_url = None;
        let mut extras = Vec::new();
        for mix in journal
            .state()
            .mixes
            .values()
            .filter(|m| m.artist_id == artist_id)
        {
            if page_url.is_none() && !mix.url.is_empty() {
                page_url = Some(mix.url.clone());
            }
            if extras.is_empty() {
                let track_ids: Vec<String> =
                    mix.tracks.iter().map(|t| t.platform_id.clone()).collect();
                extras = youtube_vi_extras_for_mix(&mix.platform, &mix.platform_id, &track_ids);
            }
            if page_url.is_some() && !extras.is_empty() {
                break;
            }
        }
        (page_url, extras)
    }
}

#[cfg(test)]
mod tests {
    use std::net::SocketAddr;
    use std::sync::atomic::AtomicUsize;
    use std::time::{Duration, Instant};

    use serde_json::json;

    use super::*;
    use crate::bag;
    use crate::event::EventType;
    use crate::peer_bytes::PeerBytes;
    use crate::peer_http::{self, PeerServer, PinnedClient, Request, Response};

    const PREFIX_AND_ONE: usize = 5;

    /// A bag with one artist and `PREFIX_AND_ONE` Releases, all sequenced in order on one Intent
    /// whose local Assignment holds only the last one.
    struct Bag {
        dir: tempfile::TempDir,
        journal: Arc<Mutex<Journal>>,
        cache: ReleaseCache,
        artist: Uuid,
        mixes: Vec<Uuid>,
    }

    fn bag() -> Bag {
        let dir = tempfile::tempdir().expect("tempdir");
        bag::open_or_bootstrap("covers", dir.path()).expect("bootstrap");
        let mut journal = Journal::open(dir.path(), "covers").expect("journal");
        let device = journal.state().local_device_id.expect("local device");
        let mut append = |event, payload| {
            journal.append_local(event, payload).expect("append");
        };
        let artist = Uuid::new_v4();
        append(
            EventType::ArtistAdded,
            json!({ "id": artist.to_string(), "platform": "soundcloud", "platform_id": "a",
                    "name": "DJ One", "url": "https://origin.test/dj" }),
        );
        let mixes: Vec<Uuid> = (0..PREFIX_AND_ONE).map(|_| Uuid::new_v4()).collect();
        for (n, id) in mixes.iter().enumerate() {
            append(
                EventType::MixAdded,
                json!({ "id": id.to_string(), "artist_id": artist.to_string(), "platform": "soundcloud",
                        "platform_id": format!("m{n}"), "title": format!("Set {n}"),
                        "url": format!("https://origin.test/{n}"), "duration_seconds": 60,
                        "cover_url": format!("https://origin.test/{n}.jpg") }),
            );
        }
        let intent = Uuid::new_v4().to_string();
        append(
            EventType::IntentUpserted,
            json!({ "id": intent, "name": "Warmup", "seed": 7,
                    "device_hours": [{ "device_id": device.to_string(), "budget_seconds": 60 }] }),
        );
        append(
            EventType::SequenceBuilt,
            json!({ "intent_id": intent, "entries": mixes.iter().enumerate()
                .map(|(i, m)| json!({ "mix_id": m.to_string(), "position": i, "bucket": "unrated" }))
                .collect::<Vec<_>>() }),
        );
        append(
            EventType::AssignmentSet,
            json!({ "intent_id": intent, "device_id": device.to_string(),
                    "mix_ids": [mixes[PREFIX_AND_ONE - 1].to_string()], "budget_seconds": 60 }),
        );
        let cache = ReleaseCache::new(dir.path());
        Bag {
            journal: Arc::new(Mutex::new(journal)),
            cache,
            artist,
            mixes,
            dir,
        }
    }

    impl Bag {
        /// Cover hydrate with no live Peers and an origin that answers `origin:<url>`.
        fn hydrate(&self) -> (Arc<CoverHydrate>, Arc<AtomicUsize>) {
            let gets = Arc::new(AtomicUsize::new(0));
            let counter = gets.clone();
            let covers = CoverHydrate::new(
                self.journal.clone(),
                self.cache.clone(),
                Box::new(Vec::new),
                Box::new(move |url| {
                    counter.fetch_add(1, Ordering::SeqCst);
                    Ok(format!("origin:{url}").into_bytes())
                }),
            );
            (covers, gets)
        }

        fn cover(&self, id: Uuid) -> Option<Vec<u8>> {
            std::fs::read(self.cache.cover_path(id)).ok()
        }

        /// A loopback Peer holding cover bytes for exactly one id.
        fn peer_with_cover(&self, id: Uuid) -> (PeerServer, LivePeer) {
            let (cert, key) = bag::load_device_tls(self.dir.path()).expect("tls");
            let file = self.dir.path().join("peer-cover");
            std::fs::write(&file, b"from-peer").expect("write");
            let wanted = format!("/api/covers/{id}");
            let server = PeerServer::start(
                SocketAddr::from(([127, 0, 0, 1], 0)),
                peer_http::server_config(&cert, &key).expect("server tls"),
                Arc::new(move |req: &Request| match req.method.as_str() {
                    _ if req.path != wanted => Response::detail(404, "cover not present"),
                    "HEAD" => Response::probe(Vec::new()),
                    _ => Response::file(file.clone(), "image/jpeg"),
                }),
            )
            .expect("peer server");
            let client = PinnedClient::new(&cert, &key, &cert).expect("client");
            let url = format!("https://{}", server.local_addr());
            let peer = LivePeer {
                device_id: Uuid::new_v4(),
                priority: 1,
                bytes: PeerBytes::new("peer".into(), &url, client),
            };
            (server, peer)
        }
    }

    #[test]
    fn targets_are_assigned_and_leading_sequence_releases_without_a_cover() {
        let bag = bag();
        let (covers, _) = bag.hydrate();
        bag.cache.put_cover(bag.mixes[0], b"have").expect("put");

        let targets: BTreeSet<Uuid> = covers.targets().into_iter().collect();

        // Sequence prefix is three deep (0 already covered); 3 is neither prefix nor assigned.
        assert_eq!(
            targets,
            BTreeSet::from([bag.mixes[1], bag.mixes[2], bag.mixes[4]])
        );
    }

    #[test]
    fn hydrate_takes_live_peer_bytes_before_origin() {
        let bag = bag();
        let (covers, _) = bag.hydrate();
        let (held, missing) = (bag.mixes[0], bag.mixes[1]);
        let (_server, peer) = bag.peer_with_cover(held);

        covers.hydrate(&[held, missing], &[peer], &AtomicBool::new(false));

        assert_eq!(bag.cover(held).as_deref(), Some(&b"from-peer"[..]));
        assert_eq!(
            bag.cover(missing).as_deref(),
            Some(&b"origin:https://origin.test/1.jpg"[..])
        );
    }

    #[test]
    fn hydrate_stops_with_the_session() {
        let bag = bag();
        let (covers, gets) = bag.hydrate();

        covers.hydrate(&bag.mixes, &[], &AtomicBool::new(true));

        assert_eq!(gets.load(Ordering::SeqCst), 0);
    }

    #[test]
    fn cover_path_answers_null_then_hydrates_in_the_background() {
        let bag = bag();
        let (covers, _) = bag.hydrate();

        assert!(covers.cover_path(bag.mixes[0])["path"].is_null());

        let deadline = Instant::now() + Duration::from_secs(5);
        while covers.cover_path(bag.mixes[0])["path"].is_null() {
            assert!(Instant::now() < deadline, "cover never arrived");
            std::thread::sleep(Duration::from_millis(10));
        }
        assert_eq!(
            bag.cover(bag.mixes[0]).as_deref(),
            Some(&b"origin:https://origin.test/0.jpg"[..])
        );
    }

    #[test]
    fn forced_artist_cover_job_replaces_stored_bytes() {
        let bag = bag();
        let (covers, _) = bag.hydrate();
        bag.cache.put_cover(bag.artist, b"old").expect("put");
        let url = "https://origin.test/new-avatar.jpg".to_string();

        covers.ensure_artist_covers(&[(bag.artist, url.clone(), false)]);
        assert_eq!(bag.cover(bag.artist).as_deref(), Some(&b"old"[..]));

        covers.ensure_artist_covers(&[(bag.artist, url, true)]);
        assert_eq!(
            bag.cover(bag.artist).as_deref(),
            Some(&b"origin:https://origin.test/new-avatar.jpg"[..])
        );
    }
}
