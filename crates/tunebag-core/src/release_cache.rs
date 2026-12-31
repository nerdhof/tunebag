//! Release Cache on disk (Rust host).
//!
//! * Bag dir holds sqlite/tls/covers and `music_index.json`.
//! * Audio lives under `music_dir` (default `bag_dir/music`) with a readable tree:
//!   - Mix: `artist/year - title/title.ext`
//!   - Album: `artist/year - release/NN - track.ext`
//! * Missing year omits the year segment. Extensions are sniffed (never `.bin`).
//! * Legacy `blobs/<mix_id>` remains readable until migrated into `music_dir`.
//!
//! Writes go to `music_dir/.partial/…` and are renamed into place.
//! A File is made in one place, `ensure_complete` (`ensure`).

use std::collections::BTreeMap;
use std::fs;
use std::io::{self, Read};
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};

use serde::{Deserialize, Serialize};
use uuid::Uuid;

use crate::projection::{AlbumTrack, Mix};

mod ensure;
pub(crate) use ensure::{is_complete_copy, FillGate, OriginSource, PeerSource};

const BLOBS: &str = "blobs";
const COVERS: &str = "covers";
const MUSIC_DEFAULT: &str = "music";
const PARTIAL: &str = ".partial";
const INDEX_FILE: &str = "music_index.json";

pub(crate) fn is_album(mix: &Mix) -> bool {
    mix.kind == "album"
}

/// Keep alphanumerics and `-_ .`, everything else becomes `_`.
fn cleaned(title: &str) -> String {
    title
        .chars()
        .map(|ch| if ch.is_alphanumeric() || "-_ .".contains(ch) { ch } else { '_' })
        .collect::<String>()
        .trim()
        .to_string()
}

fn segment(raw: &str, fallback: &str) -> String {
    let mut name = cleaned(raw);
    if name.is_empty() {
        name = fallback.into();
    }
    name.chars().take(80).collect()
}

/// Sniff common audio containers from a file head (or full small buffer).
pub(crate) fn sniff_audio_ext(head: &[u8]) -> &'static str {
    if head.len() >= 3 && head[0] == 0xff && (head[1] & 0xe0) == 0xe0 {
        return "mp3";
    }
    if head.len() >= 3 && &head[..3] == b"ID3" {
        return "mp3";
    }
    if head.len() >= 12 && &head[4..8] == b"ftyp" {
        return "m4a";
    }
    if head.len() >= 4 && &head[..4] == b"OggS" {
        // Opus usually lives in Ogg; prefer opus when the first page mentions it.
        if head.windows(8).any(|w| w == b"OpusHead") {
            return "opus";
        }
        return "ogg";
    }
    if head.len() >= 4 && &head[..4] == b"fLaC" {
        return "flac";
    }
    if head.len() >= 12 && &head[..4] == b"RIFF" && &head[8..12] == b"WAVE" {
        return "wav";
    }
    if head.len() >= 4 && (&head[..4] == b"\x1aE\xdf\xa3" || head.windows(4).any(|w| w == b"webm")) {
        return "webm";
    }
    "audio"
}

fn sniff_file_ext(path: &Path) -> io::Result<&'static str> {
    let mut file = fs::File::open(path)?;
    let mut buf = [0u8; 64];
    let n = file.read(&mut buf)?;
    Ok(sniff_audio_ext(&buf[..n]))
}

/// Staging / peer-write provisional track name inside a staging directory.
fn album_track_filename(index: usize, track: &AlbumTrack) -> String {
    let mut name = cleaned(&track.title);
    if name.is_empty() {
        name = "track".into();
    }
    let name: String = name.chars().take(60).collect();
    format!("{:02}-{}-{}.part", index + 1, name, track.platform_id)
}

fn mix_track_filename(index: usize, track: &AlbumTrack, ext: &str) -> String {
    let mut name = segment(&track.title, "track");
    name = name.chars().take(60).collect();
    format!("{:02} - {name}.{ext}", index + 1)
}

fn release_folder_name(year: Option<i64>, title: &str, mix_id: Uuid, collide: bool) -> String {
    let title = segment(title, "Untitled");
    let base = match year {
        Some(y) => format!("{y} - {title}"),
        None => title,
    };
    if collide {
        format!("{base} ({})", &mix_id.to_string()[..8])
    } else {
        base
    }
}

/// Relative directory under music_dir for a Release (no trailing slash).
pub(crate) fn release_dir_rel(
    artist: &str,
    year: Option<i64>,
    title: &str,
    mix_id: Uuid,
    collide: bool,
) -> String {
    let artist = segment(artist, "Unknown");
    let folder = release_folder_name(year, title, mix_id, collide);
    format!("{artist}/{folder}")
}

/// Seconds into an Album timeline where track `index` starts.
pub(crate) fn track_start(mix: &Mix, index: usize) -> f64 {
    mix.tracks.iter().take(index).map(|t| t.duration_seconds as f64).sum()
}

/// Python `album_timeline_location`: Album-timeline seconds -> (track index, offset in track).
pub(crate) fn album_timeline_location(mix: &Mix, position_seconds: f64) -> (usize, f64) {
    if mix.tracks.is_empty() {
        return (0, 0.0);
    }
    let mut remaining = position_seconds.max(0.0);
    let last = mix.tracks.len() - 1;
    for (index, track) in mix.tracks.iter().enumerate() {
        let duration = track.duration_seconds as f64;
        if index == last || remaining < duration {
            let offset = if duration > 0.0 { remaining.min(duration) } else { 0.0 };
            return (index, offset);
        }
        remaining -= duration;
    }
    (last, mix.tracks[last].duration_seconds as f64)
}

#[derive(Clone, Debug, Serialize, Deserialize)]
struct IndexEntry {
    kind: String,
    /// Relative path from music_dir: Mix file, or Album directory.
    rel: String,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    tracks: Vec<String>,
}

#[derive(Clone, Debug, Default, Serialize, Deserialize)]
struct MusicIndex {
    version: u32,
    #[serde(default)]
    entries: BTreeMap<String, IndexEntry>,
}

impl MusicIndex {
    fn load(path: &Path) -> Self {
        let Ok(raw) = fs::read_to_string(path) else {
            return Self {
                version: 1,
                entries: BTreeMap::new(),
            };
        };
        serde_json::from_str(&raw).unwrap_or(Self {
            version: 1,
            entries: BTreeMap::new(),
        })
    }

    fn save(&self, path: &Path) -> io::Result<()> {
        if let Some(parent) = path.parent() {
            fs::create_dir_all(parent)?;
        }
        let tmp = path.with_extension("json.tmp");
        fs::write(&tmp, serde_json::to_vec_pretty(self).unwrap_or_default())?;
        fs::rename(&tmp, path)
    }

    fn get(&self, mix_id: Uuid) -> Option<&IndexEntry> {
        self.entries.get(&mix_id.to_string())
    }

    fn insert(&mut self, mix_id: Uuid, entry: IndexEntry) {
        self.entries.insert(mix_id.to_string(), entry);
    }

    fn remove(&mut self, mix_id: Uuid) -> Option<IndexEntry> {
        self.entries.remove(&mix_id.to_string())
    }
}

/// The Cache of one bag. Cheap to clone: shared music_dir + in-memory index.
#[derive(Clone, Debug)]
pub(crate) struct ReleaseCache {
    bag_dir: PathBuf,
    music_dir: Arc<Mutex<PathBuf>>,
    /// Loaded once; mutated + persisted on commit / remove / migrate.
    index: Arc<Mutex<MusicIndex>>,
    /// Test stand-in for a slow disk: the next `remove` reports here, then waits.
    #[cfg(test)]
    pub(crate) remove_gate: Arc<Mutex<Option<RemoveGate>>>,
}

#[cfg(test)]
pub(crate) type RemoveGate = (std::sync::mpsc::Sender<()>, std::sync::mpsc::Receiver<()>);

impl ReleaseCache {
    pub(crate) fn new(bag_dir: &Path) -> Self {
        Self::with_music_dir(bag_dir, bag_dir.join(MUSIC_DEFAULT))
    }

    pub(crate) fn with_music_dir(bag_dir: &Path, music_dir: PathBuf) -> Self {
        let _ = fs::create_dir_all(&music_dir);
        // Prefer a persisted root if Shell / a prior setMusicDir wrote one.
        let persisted = bag_dir.join("music_root");
        let music = if let Ok(raw) = fs::read_to_string(&persisted) {
            let trimmed = raw.trim();
            if !trimmed.is_empty() {
                PathBuf::from(trimmed)
            } else {
                music_dir
            }
        } else {
            music_dir
        };
        let _ = fs::create_dir_all(&music);
        let index = MusicIndex::load(&bag_dir.join(INDEX_FILE));
        Self {
            bag_dir: bag_dir.to_path_buf(),
            music_dir: Arc::new(Mutex::new(music)),
            index: Arc::new(Mutex::new(index)),
            #[cfg(test)]
            remove_gate: Arc::default(),
        }
    }

    #[cfg(test)]
    fn wait_at_remove_gate(&self) {
        let gate = self.remove_gate.lock().unwrap_or_else(|p| p.into_inner()).take();
        if let Some((reached, release)) = gate {
            let _ = reached.send(());
            let _ = release.recv_timeout(std::time::Duration::from_secs(5));
        }
    }

    fn music_dir(&self) -> PathBuf {
        self.music_dir
            .lock()
            .unwrap_or_else(|p| p.into_inner())
            .clone()
    }

    fn index_path(&self) -> PathBuf {
        self.bag_dir.join(INDEX_FILE)
    }

    fn with_index<R>(&self, f: impl FnOnce(&MusicIndex) -> R) -> R {
        let guard = self.index.lock().unwrap_or_else(|p| p.into_inner());
        f(&guard)
    }

    fn persist_music_root(&self, path: &Path) -> io::Result<()> {
        fs::write(self.bag_dir.join("music_root"), path.to_string_lossy().as_bytes())
    }

    pub(crate) fn music_dir_path(&self) -> PathBuf {
        self.music_dir()
    }

    /// Free bytes on the filesystem that holds the music dir (tunes partition).
    pub(crate) fn data_free_bytes(&self) -> Option<u64> {
        data_dir_free_bytes(&self.music_dir())
    }

    fn legacy_blob_path(&self, mix_id: Uuid) -> PathBuf {
        self.bag_dir.join(BLOBS).join(mix_id.to_string())
    }

    /// Absolute path for a Mix file or Album directory (index or legacy).
    pub(crate) fn blob_path(&self, mix_id: Uuid) -> PathBuf {
        if let Some(rel) = self.with_index(|idx| idx.get(mix_id).map(|e| e.rel.clone())) {
            return self.music_dir().join(rel);
        }
        self.legacy_blob_path(mix_id)
    }

    pub(crate) fn album_track_path(&self, mix: &Mix, index: usize) -> PathBuf {
        if let Some(path) = self.with_index(|idx| {
            idx.get(mix.id).and_then(|entry| {
                entry
                    .tracks
                    .get(index)
                    .map(|name| self.music_dir().join(&entry.rel).join(name))
            })
        }) {
            return path;
        }
        // Legacy opaque album layout.
        let track = &mix.tracks[index];
        let mut name = cleaned(&track.title);
        if name.is_empty() {
            name = "track".into();
        }
        let name: String = name.chars().take(60).collect();
        let legacy = format!("{:02}-{name}-{}.bin", index + 1, track.platform_id);
        self.legacy_blob_path(mix.id).join(legacy)
    }

    pub(crate) fn cover_path(&self, mix_id: Uuid) -> PathBuf {
        self.bag_dir.join(COVERS).join(mix_id.to_string())
    }

    pub(crate) fn has_cover(&self, mix_id: Uuid) -> bool {
        fs::metadata(self.cover_path(mix_id)).is_ok_and(|m| m.is_file() && m.len() > 0)
    }

    /// Drop a local cover file (e.g. artist image URL changed on refresh).
    pub(crate) fn remove_cover(&self, id: Uuid) {
        let path = self.cover_path(id);
        let _ = fs::remove_file(path);
    }

    fn album_complete_with(&self, mix: &Mix, index: &MusicIndex) -> bool {
        if mix.tracks.is_empty() {
            return false;
        }
        if let Some(entry) = index.get(mix.id) {
            if entry.tracks.len() != mix.tracks.len() {
                return false;
            }
            let root = self.music_dir().join(&entry.rel);
            return entry.tracks.iter().all(|t| root.join(t).is_file());
        }
        let dir = self.legacy_blob_path(mix.id);
        if !dir.is_dir() {
            return false;
        }
        (0..mix.tracks.len()).all(|i| {
            let track = &mix.tracks[i];
            let mut name = cleaned(&track.title);
            if name.is_empty() {
                name = "track".into();
            }
            let name: String = name.chars().take(60).collect();
            let legacy = format!("{:02}-{name}-{}.bin", i + 1, track.platform_id);
            dir.join(legacy).is_file()
        })
    }

    fn album_complete(&self, mix: &Mix) -> bool {
        self.with_index(|idx| self.album_complete_with(mix, idx))
    }

    fn has_with(&self, mix: &Mix, index: &MusicIndex) -> bool {
        if is_album(mix) {
            self.album_complete_with(mix, index)
        } else if let Some(entry) = index.get(mix.id) {
            self.music_dir().join(&entry.rel).is_file()
        } else {
            self.legacy_blob_path(mix.id).is_file()
        }
    }

    /// Complete Mix blob or complete Album directory.
    pub(crate) fn has(&self, mix: &Mix) -> bool {
        self.with_index(|idx| self.has_with(mix, idx))
    }

    /// On-disk bytes of a complete Release (`None` when it is not complete).
    pub(crate) fn size(&self, mix: &Mix) -> Option<u64> {
        if is_album(mix) {
            if !self.album_complete(mix) {
                return None;
            }
            (0..mix.tracks.len())
                .map(|i| fs::metadata(self.album_track_path(mix, i)).ok().map(|m| m.len()))
                .sum()
        } else {
            fs::metadata(self.blob_path(mix.id))
                .ok()
                .filter(|m| m.is_file())
                .map(|m| m.len())
        }
    }

    /// Ids of every Release with complete local Files.
    pub(crate) fn local_ids(&self, mixes: &BTreeMap<Uuid, Mix>) -> Vec<Uuid> {
        let mut ids: Vec<Uuid> = Vec::new();
        self.with_index(|index| {
            for key in index.entries.keys() {
                if let Ok(id) = Uuid::parse_str(key) {
                    if mixes.get(&id).is_some_and(|m| self.has_with(m, index)) {
                        ids.push(id);
                    }
                }
            }
        });
        // Legacy blobs not yet in the index.
        if let Ok(dir) = fs::read_dir(self.bag_dir.join(BLOBS)) {
            for entry in dir.flatten() {
                let Some(id) = entry
                    .file_name()
                    .to_str()
                    .and_then(|s| Uuid::parse_str(s).ok())
                else {
                    continue;
                };
                if ids.contains(&id) {
                    continue;
                }
                if mixes.get(&id).is_some_and(|m| self.has(m)) {
                    ids.push(id);
                }
            }
        }
        ids.sort();
        ids
    }

    /// Staging path under music_dir/.partial (never an indexed Release path).
    fn staging_path(&self, mix_id: Uuid) -> PathBuf {
        let root = self.music_dir().join(PARTIAL);
        let _ = fs::create_dir_all(&root);
        root.join(format!("{mix_id}.{}", Uuid::new_v4()))
    }

    pub(crate) fn ensure_blobs_dir(&self) -> io::Result<()> {
        fs::create_dir_all(self.music_dir())?;
        fs::create_dir_all(self.music_dir().join(PARTIAL))?;
        Ok(())
    }

    /// Drop leftover staging files from an interrupted fill. Only call while no fill runs.
    pub(crate) fn sweep_partials(&self) {
        let root = self.music_dir().join(PARTIAL);
        let Ok(dir) = fs::read_dir(&root) else {
            return;
        };
        for entry in dir.flatten() {
            let path = entry.path();
            let _ = if path.is_dir() {
                fs::remove_dir_all(&path)
            } else {
                fs::remove_file(&path)
            };
        }
        // Legacy partials next to blobs/.
        let Ok(dir) = fs::read_dir(self.bag_dir.join(BLOBS)) else {
            return;
        };
        for entry in dir.flatten() {
            let name = entry.file_name();
            let name = name.to_string_lossy();
            if name.starts_with('.') && name.ends_with(".partial") {
                let path = entry.path();
                let _ = if path.is_dir() {
                    fs::remove_dir_all(&path)
                } else {
                    fs::remove_file(&path)
                };
            }
        }
    }

    fn remove_indexed_files(&self, entry: &IndexEntry) {
        let path = self.music_dir().join(&entry.rel);
        let _ = if path.is_dir() {
            fs::remove_dir_all(&path)
        } else {
            fs::remove_file(&path)
        };
        // Prune empty artist folder when possible.
        if let Some(parent) = path.parent() {
            let _ = fs::remove_dir(parent);
        }
    }

    /// Drop a Release's local Files and cover. Returns whether Files were present.
    pub(crate) fn remove(&self, mix_id: Uuid) -> bool {
        #[cfg(test)]
        self.wait_at_remove_gate();
        let mut had = false;
        {
            let mut index = self.index.lock().unwrap_or_else(|p| p.into_inner());
            if let Some(entry) = index.remove(mix_id) {
                had = true;
                self.remove_indexed_files(&entry);
                let _ = index.save(&self.index_path());
            }
        }
        let legacy = self.legacy_blob_path(mix_id);
        if legacy.exists() {
            had = true;
            let _ = if legacy.is_dir() {
                fs::remove_dir_all(&legacy)
            } else {
                fs::remove_file(&legacy)
            };
        }
        let _ = fs::remove_file(self.cover_path(mix_id));
        had
    }

    fn choose_rel_dir(
        &self,
        artist: &str,
        mix: &Mix,
        index: &MusicIndex,
        want_file: bool,
    ) -> String {
        for collide in [false, true] {
            let rel = release_dir_rel(artist, mix.release_year, &mix.title, mix.id, collide);
            let full = self.music_dir().join(&rel);
            let conflict = if want_file {
                // Mix: folder may exist for another release's album, or a file at that path.
                full.exists()
                    && index
                        .entries
                        .values()
                        .any(|e| e.rel == rel || e.rel.starts_with(&format!("{rel}/")))
            } else {
                full.exists()
                    && index.entries.values().any(|e| e.rel == rel)
            };
            // Also treat a foreign unindexed path as a collision.
            let foreign = full.exists()
                && !index.entries.values().any(|e| e.rel == rel || e.rel.starts_with(&format!("{rel}/")));
            if !conflict && !foreign {
                return rel;
            }
            if collide {
                // Last resort: always unique with mix id suffix.
                return release_dir_rel(artist, mix.release_year, &mix.title, mix.id, true);
            }
        }
        release_dir_rel(artist, mix.release_year, &mix.title, mix.id, true)
    }

    /// Publish a fully written staging file as the Mix blob under the readable tree.
    fn commit_mix(&self, mix: &Mix, artist: &str, staged: &Path) -> io::Result<()> {
        let ext = sniff_file_ext(staged).unwrap_or("audio");
        let mut index = self.index.lock().unwrap_or_else(|p| p.into_inner());
        // Drop any prior copy.
        if let Some(old) = index.remove(mix.id) {
            self.remove_indexed_files(&old);
        }
        let legacy = self.legacy_blob_path(mix.id);
        if legacy.exists() {
            let _ = if legacy.is_dir() {
                fs::remove_dir_all(&legacy)
            } else {
                fs::remove_file(&legacy)
            };
        }

        let dir_rel = self.choose_rel_dir(artist, mix, &index, true);
        let file_name = format!("{}.{ext}", segment(&mix.title, "Untitled"));
        let file_rel = format!("{dir_rel}/{file_name}");
        let dest = self.music_dir().join(&file_rel);
        if let Some(parent) = dest.parent() {
            fs::create_dir_all(parent)?;
        }
        if dest.exists() {
            fs::remove_file(&dest)?;
        }
        rename_or_copy(staged, &dest)?;
        index.insert(
            mix.id,
            IndexEntry {
                kind: "mix".into(),
                rel: file_rel,
                tracks: Vec::new(),
            },
        );
        index.save(&self.index_path())
    }

    /// Publish a fully written staging directory as the Album.
    fn commit_album(&self, mix: &Mix, artist: &str, staged: &Path) -> io::Result<()> {
        let mut index = self.index.lock().unwrap_or_else(|p| p.into_inner());
        if let Some(old) = index.remove(mix.id) {
            self.remove_indexed_files(&old);
        }
        let legacy = self.legacy_blob_path(mix.id);
        if legacy.exists() {
            let _ = if legacy.is_dir() {
                fs::remove_dir_all(&legacy)
            } else {
                fs::remove_file(&legacy)
            };
        }

        let dir_rel = self.choose_rel_dir(artist, mix, &index, false);
        let dest_dir = self.music_dir().join(&dir_rel);
        if dest_dir.exists() {
            fs::remove_dir_all(&dest_dir)?;
        }
        fs::create_dir_all(&dest_dir)?;

        let mut track_names = Vec::with_capacity(mix.tracks.len());
        for (index_i, track) in mix.tracks.iter().enumerate() {
            let src = staged.join(album_track_filename(index_i, track));
            // Also accept already-final names or bare `NN.part`.
            let src = if src.is_file() {
                src
            } else {
                // Fall back: any file starting with NN-
                find_staged_track(staged, index_i).ok_or_else(|| {
                    io::Error::new(io::ErrorKind::NotFound, format!("missing staged track {index_i}"))
                })?
            };
            let ext = sniff_file_ext(&src).unwrap_or("audio");
            let name = mix_track_filename(index_i, track, ext);
            let dest = dest_dir.join(&name);
            rename_or_copy(&src, &dest)?;
            track_names.push(name);
        }
        let _ = fs::remove_dir_all(staged);
        index.insert(
            mix.id,
            IndexEntry {
                kind: "album".into(),
                rel: dir_rel,
                tracks: track_names,
            },
        );
        index.save(&self.index_path())
    }

    /// Clear a stranded incomplete Album (indexed or legacy).
    fn clear_incomplete_album(&self, mix: &Mix) {
        if self.album_complete(mix) {
            return;
        }
        {
            let mut index = self.index.lock().unwrap_or_else(|p| p.into_inner());
            if let Some(entry) = index.remove(mix.id) {
                self.remove_indexed_files(&entry);
                let _ = index.save(&self.index_path());
            }
        }
        let dir = self.legacy_blob_path(mix.id);
        if dir.is_dir() {
            let _ = fs::remove_dir_all(dir);
        }
    }

    /// Store a Peer-supplied cover (`covers/<id>`), atomically.
    pub(crate) fn put_cover(&self, mix_id: Uuid, data: &[u8]) -> io::Result<()> {
        if data.is_empty() {
            return Err(io::Error::new(io::ErrorKind::InvalidData, "empty cover"));
        }
        let dir = self.bag_dir.join(COVERS);
        fs::create_dir_all(&dir)?;
        let tmp = dir.join(format!("{mix_id}.{}.tmp", Uuid::new_v4()));
        fs::write(&tmp, data)?;
        fs::rename(&tmp, self.cover_path(mix_id)).inspect_err(|_| {
            let _ = fs::remove_file(&tmp);
        })
    }

    /// Move complete legacy `blobs/` entries into the readable music tree, then
    /// drop the Python-era `intents/` hardlink folders (Rust never uses them).
    pub(crate) fn migrate_legacy_blobs(
        &self,
        mixes: &BTreeMap<Uuid, Mix>,
        artists: &BTreeMap<Uuid, crate::projection::Artist>,
    ) -> io::Result<usize> {
        let blobs = self.bag_dir.join(BLOBS);
        let mut moved = 0;
        if let Ok(dir) = fs::read_dir(&blobs) {
            for entry in dir.flatten() {
                let name = entry.file_name();
                let Some(id_str) = name.to_str() else {
                    continue;
                };
                if id_str.starts_with('.') {
                    continue;
                }
                let Ok(mix_id) = Uuid::parse_str(id_str) else {
                    continue;
                };
                if self.with_index(|idx| idx.get(mix_id).is_some()) {
                    continue;
                }
                let Some(mix) = mixes.get(&mix_id) else {
                    continue;
                };
                if !self.has(mix) {
                    continue;
                }
                let artist = artists
                    .get(&mix.artist_id)
                    .map(|a| a.name.as_str())
                    .unwrap_or("Unknown");
                let legacy = entry.path();
                if is_album(mix) {
                    // Re-stage from legacy filenames into commit_album.
                    let staged = self.staging_path(mix.id);
                    fs::create_dir_all(&staged)?;
                    for (i, track) in mix.tracks.iter().enumerate() {
                        let src = self.album_track_path(mix, i);
                        let dest = staged.join(album_track_filename(i, track));
                        if src.is_file() {
                            fs::copy(&src, &dest)?;
                        }
                    }
                    self.commit_album(mix, artist, &staged)?;
                } else if legacy.is_file() {
                    let staged = self.staging_path(mix.id);
                    fs::copy(&legacy, &staged)?;
                    self.commit_mix(mix, artist, &staged)?;
                } else {
                    continue;
                }
                moved += 1;
            }
            // Drop empty legacy blobs tree when fully migrated.
            if let Ok(mut remaining) = fs::read_dir(&blobs) {
                let any = remaining.any(|e| {
                    e.ok()
                        .and_then(|e| e.file_name().into_string().ok())
                        .is_some_and(|n| !n.starts_with('.'))
                });
                if !any {
                    let _ = fs::remove_dir_all(&blobs);
                }
            }
        }
        // Python intent-folder hardlinks duplicate audio; Rust Cache never reads them.
        // Safe once music_index (or migrated music tree) owns the Files.
        self.sweep_legacy_intent_folders();
        Ok(moved)
    }

    /// Remove bag `intents/` when the readable music tree is in use.
    pub(crate) fn sweep_legacy_intent_folders(&self) {
        let intents = self.bag_dir.join("intents");
        if !intents.is_dir() {
            return;
        }
        // Prefer an indexed music tree; also allow music_dir with any files after migrate.
        let indexed = self.with_index(|idx| !idx.entries.is_empty());
        let music_populated = fs::read_dir(self.music_dir())
            .ok()
            .map(|mut d| d.any(|e| e.is_ok()))
            .unwrap_or(false);
        if indexed || music_populated {
            let _ = fs::remove_dir_all(&intents);
        }
    }

    /// Relocate every indexed Release into a new music_dir (and persist the root).
    pub(crate) fn set_music_dir(&self, new_dir: &Path) -> io::Result<()> {
        fs::create_dir_all(new_dir)?;
        let new_dir = new_dir.canonicalize().unwrap_or_else(|_| new_dir.to_path_buf());
        let old_dir = self.music_dir();
        if old_dir == new_dir {
            self.persist_music_root(&new_dir)?;
            return Ok(());
        }

        let entries: Vec<IndexEntry> = self.with_index(|idx| idx.entries.values().cloned().collect());
        for entry in &entries {
            let src = old_dir.join(&entry.rel);
            let dest = new_dir.join(&entry.rel);
            if !src.exists() {
                continue;
            }
            if let Some(parent) = dest.parent() {
                fs::create_dir_all(parent)?;
            }
            relocate_path(&src, &dest)?;
        }
        // Move leftover partials if any.
        let old_partial = old_dir.join(PARTIAL);
        if old_partial.exists() {
            let new_partial = new_dir.join(PARTIAL);
            fs::create_dir_all(&new_partial)?;
            if let Ok(dir) = fs::read_dir(&old_partial) {
                for entry in dir.flatten() {
                    let dest = new_partial.join(entry.file_name());
                    let _ = relocate_path(&entry.path(), &dest);
                }
            }
        }

        {
            let mut guard = self.music_dir.lock().unwrap_or_else(|p| p.into_inner());
            *guard = new_dir.clone();
        }
        self.persist_music_root(&new_dir)?;
        Ok(())
    }

    /// Rebuild readable paths when Catalog artist/year/title change.
    pub(crate) fn refresh_paths(
        &self,
        mixes: &BTreeMap<Uuid, Mix>,
        artists: &BTreeMap<Uuid, crate::projection::Artist>,
    ) -> io::Result<usize> {
        let entries: Vec<(String, IndexEntry)> =
            self.with_index(|idx| idx.entries.iter().map(|(k, v)| (k.clone(), v.clone())).collect());
        let mut refreshed = 0;
        for (key, entry) in entries {
            let Ok(mix_id) = Uuid::parse_str(&key) else {
                continue;
            };
            let Some(mix) = mixes.get(&mix_id) else {
                continue;
            };
            if !self.has(mix) {
                continue;
            }
            let artist = artists
                .get(&mix.artist_id)
                .map(|a| a.name.as_str())
                .unwrap_or("Unknown");
            let want_dir = release_dir_rel(artist, mix.release_year, &mix.title, mix.id, false);
            let current_dir = if entry.kind == "album" {
                entry.rel.clone()
            } else {
                Path::new(&entry.rel)
                    .parent()
                    .map(|p| p.to_string_lossy().into_owned())
                    .unwrap_or_default()
            };
            if current_dir == want_dir
                || current_dir == release_dir_rel(artist, mix.release_year, &mix.title, mix.id, true)
            {
                continue;
            }
            // Re-commit from current files through staging.
            if is_album(mix) {
                let staged = self.staging_path(mix.id);
                fs::create_dir_all(&staged)?;
                for (i, track) in mix.tracks.iter().enumerate() {
                    let src = self.album_track_path(mix, i);
                    let dest = staged.join(album_track_filename(i, track));
                    fs::copy(&src, &dest)?;
                }
                self.commit_album(mix, artist, &staged)?;
            } else {
                let staged = self.staging_path(mix.id);
                fs::copy(self.blob_path(mix.id), &staged)?;
                self.commit_mix(mix, artist, &staged)?;
            }
            refreshed += 1;
        }
        Ok(refreshed)
    }
}

fn find_staged_track(staged: &Path, index: usize) -> Option<PathBuf> {
    let prefix = format!("{:02}-", index + 1);
    let dir = fs::read_dir(staged).ok()?;
    for entry in dir.flatten() {
        let name = entry.file_name();
        let name = name.to_string_lossy();
        if name.starts_with(&prefix) {
            return Some(entry.path());
        }
    }
    None
}

fn rename_or_copy(src: &Path, dest: &Path) -> io::Result<()> {
    match fs::rename(src, dest) {
        Ok(()) => Ok(()),
        Err(_) => {
            fs::copy(src, dest)?;
            let _ = if src.is_dir() {
                fs::remove_dir_all(src)
            } else {
                fs::remove_file(src)
            };
            Ok(())
        }
    }
}

fn relocate_path(src: &Path, dest: &Path) -> io::Result<()> {
    if src.is_dir() {
        fs::create_dir_all(dest)?;
        for entry in fs::read_dir(src)? {
            let entry = entry?;
            relocate_path(&entry.path(), &dest.join(entry.file_name()))?;
        }
        let _ = fs::remove_dir_all(src);
        Ok(())
    } else {
        if let Some(parent) = dest.parent() {
            fs::create_dir_all(parent)?;
        }
        rename_or_copy(src, dest)
    }
}

/// Free bytes available on the volume that holds `path` (Unix `statvfs`, Windows `GetDiskFreeSpaceExW`).
fn data_dir_free_bytes(path: &Path) -> Option<u64> {
    #[cfg(unix)]
    {
        use std::ffi::CString;
        let c_path = CString::new(path.to_str()?).ok()?;
        // SAFETY: path is a valid C string; `statvfs` writes into `st`.
        unsafe {
            let mut st: libc::statvfs = std::mem::zeroed();
            if libc::statvfs(c_path.as_ptr(), &mut st) != 0 {
                return None;
            }
            Some((st.f_bavail as u64).saturating_mul(st.f_frsize as u64))
        }
    }
    #[cfg(windows)]
    {
        use std::os::windows::ffi::OsStrExt;

        extern "system" {
            fn GetDiskFreeSpaceExW(
                lp_directory_name: *const u16,
                lp_free_bytes_available_to_caller: *mut u64,
                lp_total_number_of_bytes: *mut u64,
                lp_total_number_of_free_bytes: *mut u64,
            ) -> i32;
        }

        let wide: Vec<u16> = path.as_os_str().encode_wide().chain(std::iter::once(0)).collect();
        let mut free_bytes: u64 = 0;
        // SAFETY: `wide` is null-terminated UTF-16; out-params are valid stack slots.
        unsafe {
            if GetDiskFreeSpaceExW(
                wide.as_ptr(),
                &mut free_bytes,
                std::ptr::null_mut(),
                std::ptr::null_mut(),
            ) == 0
            {
                return None;
            }
        }
        Some(free_bytes)
    }
    #[cfg(not(any(unix, windows)))]
    {
        let _ = path;
        None
    }
}

/// Python `cover_media_type` (magic bytes).
pub(crate) fn cover_media_type(head: &[u8]) -> &'static str {
    if head.starts_with(&[0xff, 0xd8, 0xff]) {
        "image/jpeg"
    } else if head.starts_with(b"\x89PNG\r\n\x1a\n") {
        "image/png"
    } else if head.starts_with(b"GIF87a") || head.starts_with(b"GIF89a") {
        "image/gif"
    } else if head.len() >= 12 && &head[..4] == b"RIFF" && &head[8..12] == b"WEBP" {
        "image/webp"
    } else {
        "application/octet-stream"
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::event::Stamp;
    use crate::projection::Artist;
    use tempfile::tempdir;

    fn stamp() -> Stamp {
        Stamp::utcnow()
    }

    pub(super) fn sample_mix(id: Uuid, artist_id: Uuid, album: bool) -> Mix {
        Mix {
            id,
            artist_id,
            platform: "bandcamp".into(),
            platform_id: "p1".into(),
            title: "Night Set".into(),
            url: "https://example.com/r".into(),
            duration_seconds: 100,
            size_bytes: None,
            cover_url: None,
            release_year: Some(2020),
            kind: if album { "album".into() } else { "mix".into() },
            tracks: if album {
                vec![
                    AlbumTrack {
                        platform_id: "t1".into(),
                        title: "Intro".into(),
                        url: "https://example.com/t1".into(),
                        duration_seconds: 50,
                        size_bytes: None,
                    },
                    AlbumTrack {
                        platform_id: "t2".into(),
                        title: "Outro".into(),
                        url: "https://example.com/t2".into(),
                        duration_seconds: 50,
                        size_bytes: None,
                    },
                ]
            } else {
                vec![]
            },
            tags: vec![],
            stars: None,
            rejected: false,
            rejected_at: None,
            played: false,
            skipped: false,
            last_heard_at: None,
            added_at: stamp(),
        }
    }

    #[test]
    fn sniff_mp3_id3_and_flac() {
        assert_eq!(sniff_audio_ext(b"ID3...."), "mp3");
        assert_eq!(sniff_audio_ext(b"fLaC...."), "flac");
        assert_eq!(sniff_audio_ext(b"????"), "audio");
    }

    #[test]
    fn commit_mix_writes_readable_path() {
        let dir = tempdir().unwrap();
        let cache = ReleaseCache::new(dir.path());
        let artist_id = Uuid::new_v4();
        let mix = sample_mix(Uuid::new_v4(), artist_id, false);
        let staged = cache.staging_path(mix.id);
        // ID3 header so sniff → mp3
        fs::write(&staged, b"ID3\x03fake-mp3-bytes").unwrap();
        cache.commit_mix(&mix, "DJ One", &staged).unwrap();
        assert!(cache.has(&mix));
        let path = cache.blob_path(mix.id);
        let s = path.to_string_lossy();
        assert!(s.contains("DJ One"));
        assert!(s.contains("2020 - Night Set"));
        assert!(s.ends_with("Night Set.mp3"));
    }

    #[test]
    fn migrate_legacy_blob_into_music() {
        let dir = tempdir().unwrap();
        let cache = ReleaseCache::new(dir.path());
        let artist_id = Uuid::new_v4();
        let mix = sample_mix(Uuid::new_v4(), artist_id, false);
        let blobs = dir.path().join("blobs");
        fs::create_dir_all(&blobs).unwrap();
        fs::write(blobs.join(mix.id.to_string()), b"ID3legacy").unwrap();
        let mut mixes = BTreeMap::new();
        mixes.insert(mix.id, mix.clone());
        let mut artists = BTreeMap::new();
        artists.insert(
            artist_id,
            Artist {
                id: artist_id,
                platform: "bandcamp".into(),
                platform_id: "a1".into(),
                name: "DJ One".into(),
                url: "https://example.com/a".into(),
                image_url: None,
                added_at: stamp(),
            },
        );
        let n = cache.migrate_legacy_blobs(&mixes, &artists).unwrap();
        assert_eq!(n, 1);
        assert!(cache.has(&mix));
        assert!(!blobs.join(mix.id.to_string()).exists());
    }

    #[test]
    fn migrate_sweeps_python_intent_folders() {
        let dir = tempdir().unwrap();
        let cache = ReleaseCache::new(dir.path());
        let artist_id = Uuid::new_v4();
        let mix = sample_mix(Uuid::new_v4(), artist_id, false);
        let staged = cache.staging_path(mix.id);
        fs::write(&staged, b"ID3bytes").unwrap();
        cache.commit_mix(&mix, "DJ One", &staged).unwrap();
        let intents = dir.path().join("intents").join(Uuid::new_v4().to_string());
        fs::create_dir_all(&intents).unwrap();
        fs::write(intents.join("orphan.bin"), b"hardlink-dupe").unwrap();
        cache.sweep_legacy_intent_folders();
        assert!(!dir.path().join("intents").exists());
    }

    #[test]
    fn set_music_dir_moves_files() {
        let dir = tempdir().unwrap();
        let cache = ReleaseCache::new(dir.path());
        let artist_id = Uuid::new_v4();
        let mix = sample_mix(Uuid::new_v4(), artist_id, false);
        let staged = cache.staging_path(mix.id);
        fs::write(&staged, b"ID3bytes").unwrap();
        cache.commit_mix(&mix, "DJ One", &staged).unwrap();
        let new_music = dir.path().join("external");
        cache.set_music_dir(&new_music).unwrap();
        assert!(cache.blob_path(mix.id).starts_with(&new_music.canonicalize().unwrap()));
        assert!(cache.has(&mix));
    }
}
