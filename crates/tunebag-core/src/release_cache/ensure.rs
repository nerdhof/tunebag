//! `ensure_complete`: make a Release's local File.

use std::fs;
use std::io;
use std::path::Path;

use uuid::Uuid;

use super::{album_track_filename, is_album, ReleaseCache};
use crate::media_remux::ensure_seekable;
use crate::origin_download::CANCELLED;
use crate::peer_bytes::Held;
use crate::projection::Mix;

/// Fetch port: the bytes one Peer holds.
pub(crate) trait PeerSource {
    fn name(&self) -> &str;
    fn probe(&self, mix_id: Uuid) -> io::Result<Option<Held>>;
    fn fetch_mix(
        &self,
        mix_id: Uuid,
        dest: &Path,
        on_progress: &mut dyn FnMut(u64, Option<u64>) -> bool,
    ) -> io::Result<()>;
    fn fetch_album_track(
        &self,
        mix_id: Uuid,
        index: usize,
        dest: &Path,
        on_progress: &mut dyn FnMut(u64, Option<u64>) -> bool,
    ) -> io::Result<()>;
}

/// Fetch port: the audio behind one origin URL.
pub(crate) trait OriginSource {
    fn fetch(
        &self,
        url: &str,
        on_progress: &mut dyn FnMut(u64, Option<u64>) -> bool,
    ) -> Result<Vec<u8>, String>;
}

/// The caller's say in one `ensure_complete` call.
pub(crate) trait FillGate {
    /// Is the Release still wanted? Asked after a transfer, before commit.
    fn should_continue(&self) -> bool;
    /// The session is ending: start no origin fetch and report no Peer error.
    fn stopping(&self) -> bool;
    /// Live origin policy, asked once right before origin (after the Peers had their turn).
    fn enter_origin(&self) -> bool;
    /// A transfer from one source starts / ends.
    fn attempt_started(&self);
    fn attempt_finished(&self);
    /// Per chunk; `false` stops the transfer.
    fn progress(&self, downloaded: u64, total: Option<u64>) -> bool;
}

/// Whether what a Peer holds is this Release, whole (same kind, every track).
pub(crate) fn is_complete_copy(mix: &Mix, held: Held) -> bool {
    match held {
        Held::Mix => !is_album(mix),
        Held::Album(n) => is_album(mix) && n == mix.tracks.len(),
    }
}

/// Where one attempt's bytes come from.
#[derive(Clone, Copy)]
enum Source<'a> {
    Peer(&'a dyn PeerSource),
    Origin(&'a dyn OriginSource),
}

impl Source<'_> {
    /// Transfer the Mix (`track` = `None`) or one Album track into `dest`.
    fn transfer(
        self,
        mix: &Mix,
        track: Option<usize>,
        dest: &Path,
        on_progress: &mut dyn FnMut(u64, Option<u64>) -> bool,
    ) -> io::Result<()> {
        match (self, track) {
            (Source::Peer(peer), None) => peer.fetch_mix(mix.id, dest, on_progress),
            (Source::Peer(peer), Some(index)) => {
                peer.fetch_album_track(mix.id, index, dest, on_progress)
            }
            (Source::Origin(origin), _) => {
                let url = track.map_or(&mix.url, |index| &mix.tracks[index].url);
                let bytes = origin.fetch(url, on_progress).map_err(io::Error::other)?;
                fs::write(dest, bytes)
            }
        }
    }
}

impl ReleaseCache {
    /// Make the Release's File: the first Peer in `peers` holding a complete copy, else `origin`
    /// (pass `None` when this call may not use it). Bytes are staged, made seekable (ADR-0018)
    /// and only then committed; anything short of a commit leaves no staging behind.
    ///
    /// `Ok(true)`: the Release is complete in the Cache. `Ok(false)`: it is not, and there is
    /// nothing to report (nobody supplied it, or it is no longer wanted). An origin failure
    /// replaces any Peer failure; a refused or aborted origin fetch is `Err(CANCELLED)`.
    pub(crate) fn ensure_complete(
        &self,
        mix: &Mix,
        artist: &str,
        peers: &[&dyn PeerSource],
        origin: Option<&dyn OriginSource>,
        gate: &dyn FillGate,
    ) -> Result<bool, String> {
        if self.has(mix) {
            return Ok(true);
        }
        let mut peer_error = None;
        for &peer in peers {
            let failed = |e: io::Error| Some(format!("Peer {}: {e}", peer.name()));
            match peer.probe(mix.id) {
                Ok(Some(held)) if is_complete_copy(mix, held) => {}
                Ok(_) => continue,
                Err(e) => {
                    peer_error = failed(e);
                    continue;
                }
            }
            gate.attempt_started();
            let copied = self.stage_and_commit(Source::Peer(peer), mix, artist, gate);
            gate.attempt_finished();
            match copied {
                Ok(committed) => return Ok(committed),
                Err(e) => peer_error = failed(e),
            }
        }
        if let Some(origin) = origin.filter(|_| !gate.stopping()) {
            gate.attempt_started();
            let fetched = if gate.enter_origin() {
                self.stage_and_commit(Source::Origin(origin), mix, artist, gate)
                    .map_err(|e| e.to_string())
            } else {
                Err(CANCELLED.to_string())
            };
            gate.attempt_finished();
            return fetched;
        }
        peer_error
            .filter(|_| !gate.stopping())
            .map_or(Ok(false), Err)
    }

    /// One attempt from one source. `Ok(false)`: dropped, the Release is no longer wanted.
    fn stage_and_commit(
        &self,
        source: Source,
        mix: &Mix,
        artist: &str,
        gate: &dyn FillGate,
    ) -> io::Result<bool> {
        let album = is_album(mix);
        if album {
            self.clear_incomplete_album(mix);
        }
        let staged = self.staging_path(mix.id);
        let committed = if album {
            self.commit_staged_album(source, mix, artist, &staged, gate)
        } else {
            self.commit_staged_mix(source, mix, artist, &staged, gate)
        };
        if !matches!(committed, Ok(true)) {
            let _ = if album {
                fs::remove_dir_all(&staged)
            } else {
                fs::remove_file(&staged)
            };
            if album {
                self.clear_incomplete_album(mix);
            }
        }
        committed
    }

    fn commit_staged_mix(
        &self,
        source: Source,
        mix: &Mix,
        artist: &str,
        staged: &Path,
        gate: &dyn FillGate,
    ) -> io::Result<bool> {
        let mut on_progress = |received, total| gate.progress(received, total);
        source.transfer(mix, None, staged, &mut on_progress)?;
        if !gate.should_continue() {
            return Ok(false);
        }
        ensure_seekable(staged)?;
        self.commit_mix(mix, artist, staged)?;
        Ok(true)
    }

    /// All-or-nothing: tracks land in a staging directory renamed in once every track is whole.
    fn commit_staged_album(
        &self,
        source: Source,
        mix: &Mix,
        artist: &str,
        staged: &Path,
        gate: &dyn FillGate,
    ) -> io::Result<bool> {
        fs::create_dir_all(staged)?;
        // A Peer copy reports against the Release size; origin only knows each fetch's total.
        let release_size = mix.size_bytes.map(|b| b as u64);
        let mut base = 0u64;
        for (index, track) in mix.tracks.iter().enumerate() {
            let dest = staged.join(album_track_filename(index, track));
            let mut on_progress = |received, total| {
                let total = match source {
                    Source::Peer(_) => release_size,
                    Source::Origin(_) => total,
                };
                gate.progress(base + received, total)
            };
            source.transfer(mix, Some(index), &dest, &mut on_progress)?;
            ensure_seekable(&dest)?;
            base += fs::metadata(&dest)?.len();
        }
        if !gate.should_continue() {
            return Ok(false);
        }
        self.commit_album(mix, artist, staged)?;
        Ok(true)
    }
}

#[cfg(test)]
mod tests {
    use std::cell::{Cell, RefCell};
    use std::collections::BTreeMap;

    use tempfile::{tempdir, TempDir};

    use super::*;
    use crate::release_cache::tests::sample_mix;

    /// Bytes without an `ftyp` head pass the seekable gate without a remuxer.
    const AUDIO: &[u8] = b"ID3 peer audio";

    struct FakePeer {
        name: &'static str,
        /// `Err` = the probe itself fails.
        held: Result<Option<Held>, &'static str>,
        /// Mix bytes under `None`, Album track bytes under `Some(index)`. A missing item fails.
        files: BTreeMap<Option<usize>, Vec<u8>>,
        probes: Cell<usize>,
    }

    impl FakePeer {
        fn mix(name: &'static str, bytes: &[u8]) -> Self {
            Self {
                name,
                held: Ok(Some(Held::Mix)),
                files: BTreeMap::from([(None, bytes.to_vec())]),
                probes: Cell::new(0),
            }
        }

        fn serve(
            &self,
            item: Option<usize>,
            dest: &Path,
            on_progress: &mut dyn FnMut(u64, Option<u64>) -> bool,
        ) -> io::Result<()> {
            let Some(bytes) = self.files.get(&item) else {
                fs::write(dest, b"partial")?;
                return Err(io::Error::other("connection reset"));
            };
            fs::write(dest, bytes)?;
            if !on_progress(bytes.len() as u64, Some(bytes.len() as u64)) {
                return Err(io::Error::other("cancelled"));
            }
            Ok(())
        }
    }

    impl PeerSource for FakePeer {
        fn name(&self) -> &str {
            self.name
        }

        fn probe(&self, _mix_id: Uuid) -> io::Result<Option<Held>> {
            self.probes.set(self.probes.get() + 1);
            self.held.map_err(io::Error::other)
        }

        fn fetch_mix(
            &self,
            _mix_id: Uuid,
            dest: &Path,
            on_progress: &mut dyn FnMut(u64, Option<u64>) -> bool,
        ) -> io::Result<()> {
            self.serve(None, dest, on_progress)
        }

        fn fetch_album_track(
            &self,
            _mix_id: Uuid,
            index: usize,
            dest: &Path,
            on_progress: &mut dyn FnMut(u64, Option<u64>) -> bool,
        ) -> io::Result<()> {
            self.serve(Some(index), dest, on_progress)
        }
    }

    struct FakeGate {
        wanted: bool,
        stopping: bool,
        origin_allowed: bool,
        log: RefCell<Vec<&'static str>>,
        progress: RefCell<Vec<(u64, Option<u64>)>>,
    }

    impl Default for FakeGate {
        fn default() -> Self {
            Self {
                wanted: true,
                stopping: false,
                origin_allowed: true,
                log: RefCell::default(),
                progress: RefCell::default(),
            }
        }
    }

    impl FillGate for FakeGate {
        fn should_continue(&self) -> bool {
            self.wanted
        }

        fn stopping(&self) -> bool {
            self.stopping
        }

        fn enter_origin(&self) -> bool {
            self.log.borrow_mut().push("origin");
            self.origin_allowed
        }

        fn attempt_started(&self) {
            self.log.borrow_mut().push("start");
        }

        fn attempt_finished(&self) {
            self.log.borrow_mut().push("finish");
        }

        fn progress(&self, downloaded: u64, total: Option<u64>) -> bool {
            self.progress.borrow_mut().push((downloaded, total));
            true
        }
    }

    fn release(album: bool) -> (TempDir, ReleaseCache, Mix) {
        let dir = tempdir().unwrap();
        let cache = ReleaseCache::new(dir.path());
        let mix = sample_mix(Uuid::new_v4(), Uuid::new_v4(), album);
        (dir, cache, mix)
    }

    fn leftovers(cache: &ReleaseCache) -> usize {
        fs::read_dir(cache.music_dir_path().join(".partial"))
            .map(|d| d.count())
            .unwrap_or(0)
    }

    #[test]
    fn a_peer_copy_becomes_the_mix_file() {
        let (_dir, cache, mix) = release(false);
        let peer = FakePeer::mix("kitchen", AUDIO);
        let gate = FakeGate::default();

        let held = cache.ensure_complete(&mix, "DJ One", &[&peer], None, &gate);

        assert_eq!(held, Ok(true));
        assert_eq!(fs::read(cache.blob_path(mix.id)).unwrap(), AUDIO);
        assert_eq!(*gate.log.borrow(), ["start", "finish"]);
        assert_eq!(leftovers(&cache), 0);
    }

    fn album_peer(name: &'static str, tracks: &[(usize, &[u8])]) -> FakePeer {
        FakePeer {
            name,
            held: Ok(Some(Held::Album(2))),
            files: tracks
                .iter()
                .map(|(i, bytes)| (Some(*i), bytes.to_vec()))
                .collect(),
            probes: Cell::new(0),
        }
    }

    #[test]
    fn a_peer_copy_becomes_every_album_track() {
        let (_dir, cache, mut mix) = release(true);
        mix.size_bytes = Some(30);
        let peer = album_peer("kitchen", &[(0, b"ID3 one"), (1, b"ID3 second")]);
        let gate = FakeGate::default();

        let held = cache.ensure_complete(&mix, "DJ One", &[&peer], None, &gate);

        assert_eq!(held, Ok(true));
        assert_eq!(
            fs::read(cache.album_track_path(&mix, 0)).unwrap(),
            b"ID3 one"
        );
        assert_eq!(
            fs::read(cache.album_track_path(&mix, 1)).unwrap(),
            b"ID3 second"
        );
        // Album progress runs across tracks against the Release size.
        assert_eq!(*gate.progress.borrow(), [(7, Some(30)), (17, Some(30))]);
        assert_eq!(leftovers(&cache), 0);
    }

    #[test]
    fn peers_are_tried_in_order_until_one_supplies_a_complete_copy() {
        let (_dir, cache, mix) = release(false);
        let unreachable = FakePeer {
            held: Err("timed out"),
            ..FakePeer::mix("attic", AUDIO)
        };
        let without = FakePeer {
            held: Ok(None),
            ..FakePeer::mix("car", AUDIO)
        };
        let wrong_shape = FakePeer {
            held: Ok(Some(Held::Album(2))),
            ..FakePeer::mix("desk", AUDIO)
        };
        let drops = FakePeer {
            files: BTreeMap::new(),
            ..FakePeer::mix("hall", AUDIO)
        };
        let good = FakePeer::mix("kitchen", AUDIO);
        let unused = FakePeer::mix("loft", b"ID3 other");
        let gate = FakeGate::default();

        let held = cache.ensure_complete(
            &mix,
            "DJ One",
            &[&unreachable, &without, &wrong_shape, &drops, &good, &unused],
            None,
            &gate,
        );

        assert_eq!(held, Ok(true));
        assert_eq!(fs::read(cache.blob_path(mix.id)).unwrap(), AUDIO);
        assert_eq!(unused.probes.get(), 0);
        // Only Peers that hold a complete copy count as a transfer attempt.
        assert_eq!(*gate.log.borrow(), ["start", "finish", "start", "finish"]);
        assert_eq!(leftovers(&cache), 0);
    }

    #[test]
    fn the_last_peer_error_is_reported_when_no_peer_supplies() {
        let (_dir, cache, mix) = release(false);
        let unreachable = FakePeer {
            held: Err("timed out"),
            ..FakePeer::mix("attic", AUDIO)
        };
        let drops = FakePeer {
            files: BTreeMap::new(),
            ..FakePeer::mix("hall", AUDIO)
        };
        let gate = FakeGate::default();

        let held = cache.ensure_complete(&mix, "DJ One", &[&unreachable, &drops], None, &gate);

        assert_eq!(held, Err("Peer hall: connection reset".into()));
        assert!(!cache.has(&mix));
        assert_eq!(leftovers(&cache), 0);
    }

    #[test]
    fn a_release_nobody_holds_stays_missing_without_an_error() {
        let (_dir, cache, mix) = release(false);
        let without = FakePeer {
            held: Ok(None),
            ..FakePeer::mix("car", AUDIO)
        };

        let held = cache.ensure_complete(&mix, "DJ One", &[&without], None, &FakeGate::default());

        assert_eq!(held, Ok(false));
    }

    #[test]
    fn a_complete_release_is_not_fetched_again() {
        let (_dir, cache, mix) = release(false);
        let first = FakePeer::mix("kitchen", AUDIO);
        cache
            .ensure_complete(&mix, "DJ One", &[&first], None, &FakeGate::default())
            .unwrap();
        let again = FakePeer::mix("loft", b"ID3 other");

        let held = cache.ensure_complete(&mix, "DJ One", &[&again], None, &FakeGate::default());

        assert_eq!(held, Ok(true));
        assert_eq!(again.probes.get(), 0);
    }

    #[test]
    fn an_unwanted_release_is_dropped_after_the_transfer() {
        let (_dir, cache, mix) = release(false);
        let peer = FakePeer::mix("kitchen", AUDIO);
        let next = FakePeer::mix("loft", AUDIO);
        let gate = FakeGate {
            wanted: false,
            ..FakeGate::default()
        };

        let held = cache.ensure_complete(&mix, "DJ One", &[&peer, &next], None, &gate);

        assert_eq!(held, Ok(false));
        assert!(!cache.has(&mix));
        assert_eq!(next.probes.get(), 0);
        assert_eq!(leftovers(&cache), 0);
    }

    #[test]
    fn an_unwanted_album_is_dropped_with_its_staging_directory() {
        let (_dir, cache, mix) = release(true);
        let peer = album_peer("kitchen", &[(0, AUDIO), (1, AUDIO)]);
        let gate = FakeGate {
            wanted: false,
            ..FakeGate::default()
        };

        let held = cache.ensure_complete(&mix, "DJ One", &[&peer], None, &gate);

        assert_eq!(held, Ok(false));
        assert!(!cache.has(&mix));
        assert_eq!(leftovers(&cache), 0);
    }

    #[test]
    fn an_album_that_fails_part_way_leaves_nothing_behind() {
        let (_dir, cache, mix) = release(true);
        let peer = album_peer("kitchen", &[(0, AUDIO)]);

        let held = cache.ensure_complete(&mix, "DJ One", &[&peer], None, &FakeGate::default());

        assert_eq!(held, Err("Peer kitchen: connection reset".into()));
        assert!(!cache.has(&mix));
        assert_eq!(leftovers(&cache), 0);
    }

    /// Origin serving bytes per URL; an unknown URL fails.
    #[derive(Default)]
    struct FakeOrigin {
        audio: BTreeMap<String, Vec<u8>>,
        asked: RefCell<Vec<String>>,
    }

    impl FakeOrigin {
        fn serving(urls: &[(&str, &[u8])]) -> Self {
            Self {
                audio: urls
                    .iter()
                    .map(|(u, b)| (u.to_string(), b.to_vec()))
                    .collect(),
                asked: RefCell::default(),
            }
        }
    }

    impl OriginSource for FakeOrigin {
        fn fetch(
            &self,
            url: &str,
            on_progress: &mut dyn FnMut(u64, Option<u64>) -> bool,
        ) -> Result<Vec<u8>, String> {
            self.asked.borrow_mut().push(url.to_string());
            let bytes = self.audio.get(url).ok_or("HTTP 403")?;
            on_progress(bytes.len() as u64, Some(bytes.len() as u64));
            Ok(bytes.clone())
        }
    }

    const MIX_URL: &str = "https://example.com/r";
    const TRACK_1: &str = "https://example.com/t1";
    const TRACK_2: &str = "https://example.com/t2";

    #[test]
    fn origin_supplies_the_mix_when_no_peer_does() {
        let (_dir, cache, mix) = release(false);
        let drops = FakePeer {
            files: BTreeMap::new(),
            ..FakePeer::mix("hall", AUDIO)
        };
        let origin = FakeOrigin::serving(&[(MIX_URL, b"ID3 origin")]);
        let gate = FakeGate::default();

        let held = cache.ensure_complete(&mix, "DJ One", &[&drops], Some(&origin), &gate);

        assert_eq!(held, Ok(true));
        assert_eq!(fs::read(cache.blob_path(mix.id)).unwrap(), b"ID3 origin");
        // Origin policy is asked inside the attempt, after the Peers had their turn.
        assert_eq!(
            *gate.log.borrow(),
            ["start", "finish", "start", "origin", "finish"]
        );
    }

    #[test]
    fn origin_supplies_every_album_track() {
        let (_dir, cache, mix) = release(true);
        let origin = FakeOrigin::serving(&[(TRACK_1, b"ID3 one"), (TRACK_2, b"ID3 second")]);
        let gate = FakeGate::default();

        let held = cache.ensure_complete(&mix, "DJ One", &[], Some(&origin), &gate);

        assert_eq!(held, Ok(true));
        assert_eq!(
            fs::read(cache.album_track_path(&mix, 1)).unwrap(),
            b"ID3 second"
        );
        // Origin totals are per fetch; bytes run across tracks.
        assert_eq!(*gate.progress.borrow(), [(7, Some(7)), (17, Some(10))]);
        assert_eq!(leftovers(&cache), 0);
    }

    #[test]
    fn a_peer_copy_leaves_origin_alone() {
        let (_dir, cache, mix) = release(false);
        let peer = FakePeer::mix("kitchen", AUDIO);
        let origin = FakeOrigin::serving(&[(MIX_URL, b"ID3 origin")]);

        cache
            .ensure_complete(
                &mix,
                "DJ One",
                &[&peer],
                Some(&origin),
                &FakeGate::default(),
            )
            .unwrap();

        assert!(origin.asked.borrow().is_empty());
    }

    #[test]
    fn origin_refused_by_live_policy_is_a_cancellation() {
        let (_dir, cache, mix) = release(false);
        let origin = FakeOrigin::serving(&[(MIX_URL, AUDIO)]);
        let gate = FakeGate {
            origin_allowed: false,
            ..FakeGate::default()
        };

        let held = cache.ensure_complete(&mix, "DJ One", &[], Some(&origin), &gate);

        assert_eq!(held, Err(CANCELLED.into()));
        assert!(origin.asked.borrow().is_empty());
        assert_eq!(*gate.log.borrow(), ["start", "origin", "finish"]);
    }

    #[test]
    fn an_origin_error_replaces_the_peer_error() {
        let (_dir, cache, mix) = release(true);
        let drops = album_peer("hall", &[]);
        let origin = FakeOrigin::serving(&[(TRACK_1, AUDIO)]);

        let held = cache.ensure_complete(
            &mix,
            "DJ One",
            &[&drops],
            Some(&origin),
            &FakeGate::default(),
        );

        assert_eq!(held, Err("HTTP 403".into()));
        assert!(!cache.has(&mix));
        assert_eq!(leftovers(&cache), 0);
    }

    #[test]
    fn a_stopping_session_starts_no_origin_fetch_and_reports_no_peer_error() {
        let (_dir, cache, mix) = release(false);
        let drops = FakePeer {
            files: BTreeMap::new(),
            ..FakePeer::mix("hall", AUDIO)
        };
        let origin = FakeOrigin::serving(&[(MIX_URL, AUDIO)]);
        let gate = FakeGate {
            stopping: true,
            ..FakeGate::default()
        };

        let held = cache.ensure_complete(&mix, "DJ One", &[&drops], Some(&origin), &gate);

        assert_eq!(held, Ok(false));
        assert!(origin.asked.borrow().is_empty());
    }

    #[test]
    fn bytes_that_cannot_be_made_seekable_are_not_committed() {
        // Two `sidx` boxes: fragmented, and not real audio, so any remuxer present fails too.
        let mut fragmented = Vec::new();
        for fourcc in ["ftyp", "sidx", "sidx"] {
            fragmented.extend_from_slice(&12u32.to_be_bytes());
            fragmented.extend_from_slice(fourcc.as_bytes());
            fragmented.extend_from_slice(&[0; 4]);
        }
        let (_dir, cache, mix) = release(false);
        let peer = FakePeer::mix("kitchen", &fragmented);
        let origin = FakeOrigin::serving(&[(MIX_URL, &fragmented)]);

        for (peers, origin) in [
            (vec![&peer as &dyn PeerSource], None),
            (vec![], Some(&origin as &dyn OriginSource)),
        ] {
            let held = cache.ensure_complete(&mix, "DJ One", &peers, origin, &FakeGate::default());

            assert!(
                held.as_ref().is_err_and(|e| e.contains("seekable")),
                "{held:?}"
            );
            assert!(!cache.has(&mix));
            assert_eq!(leftovers(&cache), 0);
        }
    }
}
