//! Release Cache on disk: the same layout Python `release_cache.py` / `release_layout.py` use,
//! so bags stay interchangeable between hosts.
//!
//! * Mix: one blob file `blobs/<mix_id>`.
//! * Album: directory `blobs/<mix_id>/` holding `NN-<title>-<track platform id>.bin` per track;
//!   only a **complete** directory counts as present.
//! * Covers: `covers/<mix_id>` (extensionless image bytes, non-empty).
//!
//! Writes go to a dot-prefixed `.partial` sibling and are renamed into place, so a crash or
//! a cut connection never leaves a half-written File that looks complete.

use std::collections::BTreeMap;
use std::fs;
use std::io;
use std::path::{Path, PathBuf};

use uuid::Uuid;

use crate::projection::{AlbumTrack, Mix};

const BLOBS: &str = "blobs";
const COVERS: &str = "covers";

pub(crate) fn is_album(mix: &Mix) -> bool {
    mix.kind == "album"
}

/// Python `release_layout`: keep alphanumerics and `-_ .`, everything else becomes `_`.
fn cleaned(title: &str) -> String {
    title
        .chars()
        .map(|ch| if ch.is_alphanumeric() || "-_ .".contains(ch) { ch } else { '_' })
        .collect::<String>()
        .trim()
        .to_string()
}

pub(crate) fn album_track_filename(index: usize, track: &AlbumTrack) -> String {
    let mut name = cleaned(&track.title);
    if name.is_empty() {
        name = "track".into();
    }
    let name: String = name.chars().take(60).collect();
    format!("{:02}-{}-{}.bin", index + 1, name, track.platform_id)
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

/// The Cache of one bag. Cheap to clone: it is only the bag directory.
#[derive(Clone, Debug)]
pub(crate) struct ReleaseCache {
    data_dir: PathBuf,
}

impl ReleaseCache {
    pub(crate) fn new(data_dir: &Path) -> Self {
        Self {
            data_dir: data_dir.to_path_buf(),
        }
    }

    /// Free bytes on the filesystem that holds the bag data dir (tunes partition).
    pub(crate) fn data_free_bytes(&self) -> Option<u64> {
        data_dir_free_bytes(&self.data_dir)
    }

    pub(crate) fn blob_path(&self, mix_id: Uuid) -> PathBuf {
        self.data_dir.join(BLOBS).join(mix_id.to_string())
    }

    pub(crate) fn album_track_path(&self, mix: &Mix, index: usize) -> PathBuf {
        self.blob_path(mix.id).join(album_track_filename(index, &mix.tracks[index]))
    }

    pub(crate) fn cover_path(&self, mix_id: Uuid) -> PathBuf {
        self.data_dir.join(COVERS).join(mix_id.to_string())
    }

    pub(crate) fn has_cover(&self, mix_id: Uuid) -> bool {
        fs::metadata(self.cover_path(mix_id)).is_ok_and(|m| m.is_file() && m.len() > 0)
    }

    fn album_complete(&self, mix: &Mix) -> bool {
        if mix.tracks.is_empty() || !self.blob_path(mix.id).is_dir() {
            return false;
        }
        (0..mix.tracks.len()).all(|i| self.album_track_path(mix, i).is_file())
    }

    /// Complete Mix blob or complete Album directory.
    pub(crate) fn has(&self, mix: &Mix) -> bool {
        if is_album(mix) {
            self.album_complete(mix)
        } else {
            self.blob_path(mix.id).is_file()
        }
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
            fs::metadata(self.blob_path(mix.id)).ok().filter(|m| m.is_file()).map(|m| m.len())
        }
    }

    /// Ids of every Release with complete local Files (Python `local_ids`).
    pub(crate) fn local_ids(&self, mixes: &BTreeMap<Uuid, Mix>) -> Vec<Uuid> {
        let Ok(dir) = fs::read_dir(self.data_dir.join(BLOBS)) else {
            return Vec::new();
        };
        let mut ids: Vec<Uuid> = dir
            .flatten()
            .filter_map(|entry| {
                let id = Uuid::parse_str(entry.file_name().to_str()?).ok()?;
                let kind = entry.file_type().ok()?;
                if kind.is_file() {
                    return Some(id);
                }
                if kind.is_dir() {
                    let mix = mixes.get(&id)?;
                    return self.album_complete(mix).then_some(id);
                }
                None
            })
            .collect();
        ids.sort();
        ids
    }

    /// A fresh staging path next to the final one (never parsed as a Release id).
    pub(crate) fn staging_path(&self, mix_id: Uuid) -> PathBuf {
        self.data_dir
            .join(BLOBS)
            .join(format!(".{mix_id}.{}.partial", Uuid::new_v4()))
    }

    pub(crate) fn ensure_blobs_dir(&self) -> io::Result<()> {
        fs::create_dir_all(self.data_dir.join(BLOBS))
    }

    /// Drop leftover staging files from an interrupted fill. Only call while no fill runs.
    pub(crate) fn sweep_partials(&self) {
        let Ok(dir) = fs::read_dir(self.data_dir.join(BLOBS)) else {
            return;
        };
        for entry in dir.flatten() {
            let name = entry.file_name();
            let name = name.to_string_lossy();
            if name.starts_with('.') && name.ends_with(".partial") {
                let path = entry.path();
                let _ = if path.is_dir() { fs::remove_dir_all(&path) } else { fs::remove_file(&path) };
            }
        }
    }

    /// Python `ReleaseCache.remove` + cover removal: drop a Release's local Files (blob file or
    /// Album directory) and its cover. Returns whether Files were present.
    pub(crate) fn remove(&self, mix_id: Uuid) -> bool {
        let path = self.blob_path(mix_id);
        let had = path.exists();
        let _ = if path.is_dir() { fs::remove_dir_all(&path) } else { fs::remove_file(&path) };
        let _ = fs::remove_file(self.cover_path(mix_id));
        had
    }

    /// Publish a fully written staging file as the Mix blob.
    pub(crate) fn commit_mix(&self, mix_id: Uuid, staged: &Path) -> io::Result<()> {
        fs::rename(staged, self.blob_path(mix_id))
    }

    /// Publish a fully written staging directory as the Album (replacing any older copy).
    pub(crate) fn commit_album(&self, mix_id: Uuid, staged: &Path) -> io::Result<()> {
        let target = self.blob_path(mix_id);
        if target.is_dir() {
            fs::remove_dir_all(&target)?;
        } else if target.exists() {
            fs::remove_file(&target)?;
        }
        fs::rename(staged, target)
    }

    /// Python `clear_incomplete_album`: a stranded partial Album directory is not Cache state.
    pub(crate) fn clear_incomplete_album(&self, mix: &Mix) {
        let dir = self.blob_path(mix.id);
        if dir.is_dir() && !self.album_complete(mix) {
            let _ = fs::remove_dir_all(dir);
        }
    }

    /// Store a Peer-supplied cover (`covers/<id>`), atomically.
    pub(crate) fn put_cover(&self, mix_id: Uuid, data: &[u8]) -> io::Result<()> {
        if data.is_empty() {
            return Err(io::Error::new(io::ErrorKind::InvalidData, "empty cover"));
        }
        let dir = self.data_dir.join(COVERS);
        fs::create_dir_all(&dir)?;
        let tmp = dir.join(format!("{mix_id}.{}.tmp", Uuid::new_v4()));
        fs::write(&tmp, data)?;
        fs::rename(&tmp, self.cover_path(mix_id)).inspect_err(|_| {
            let _ = fs::remove_file(&tmp);
        })
    }
}

/// Free bytes available on the volume that holds `path` (Unix `statvfs`).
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
    #[cfg(not(unix))]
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
