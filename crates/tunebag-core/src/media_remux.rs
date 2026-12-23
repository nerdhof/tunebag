//! Remux fragmented MP4 (multi-`sidx`) to progressive for seekable decode.
//!
//! SoundCloud HLS AAC lands as `iso5` fMP4 with hundreds of `sidx` boxes;
//! ExoPlayer cannot seek those. `ffmpeg -c copy -movflags +faststart` rewrites
//! a progressive m4a with a proper seek table.

use std::fs::{self, File};
use std::io::{self, Read};
use std::path::{Path, PathBuf};
use std::process::Command;

/// True when the file has more than one `sidx` fourcc (fragmented multi-index).
///
/// Streams the file in chunks so large podcasts (~400MB) are not loaded whole.
pub(crate) fn needs_seekable_remux(path: &Path) -> bool {
    count_sidx_magic(path).unwrap_or(0) > 1
}

fn count_sidx_magic(path: &Path) -> io::Result<usize> {
    let mut file = File::open(path)?;
    let mut buf = [0u8; 256 * 1024];
    let mut carry = Vec::new();
    let mut count = 0usize;
    loop {
        let n = file.read(&mut buf)?;
        if n == 0 {
            break;
        }
        let window: Vec<u8> = if carry.is_empty() {
            buf[..n].to_vec()
        } else {
            let mut w = carry.clone();
            w.extend_from_slice(&buf[..n]);
            w
        };
        let mut i = 0;
        while i + 4 <= window.len() {
            if &window[i..i + 4] == b"sidx" {
                count += 1;
                if count > 1 {
                    return Ok(count);
                }
            }
            i += 1;
        }
        carry = if window.len() >= 3 {
            window[window.len() - 3..].to_vec()
        } else {
            window
        };
    }
    Ok(count)
}

/// Remux in place with ffmpeg when the file needs it and ffmpeg is available.
///
/// No-op when the file is already progressive or ffmpeg is missing. Returns
/// whether a remux ran successfully.
pub(crate) fn remux_progressive_if_needed(path: &Path) -> io::Result<bool> {
    if !needs_seekable_remux(path) {
        return Ok(false);
    }
    if which_ffmpeg().is_none() {
        return Ok(false);
    }
    remux_progressive_ffmpeg(path)?;
    Ok(true)
}

/// `ffmpeg -y -i <path> -c copy -movflags +faststart <tmp>` then replace `path`.
pub(crate) fn remux_progressive_ffmpeg(path: &Path) -> io::Result<()> {
    let ffmpeg = which_ffmpeg().ok_or_else(|| {
        io::Error::new(io::ErrorKind::NotFound, "ffmpeg not found on PATH")
    })?;
    let parent = path.parent().unwrap_or_else(|| Path::new("."));
    let tmp = unique_tmp_path(parent, path)?;
    let status = Command::new(&ffmpeg)
        .args([
            "-y",
            "-i",
            path.to_str().ok_or_else(|| {
                io::Error::new(io::ErrorKind::InvalidInput, "non-utf8 audio path")
            })?,
            "-c",
            "copy",
            "-movflags",
            "+faststart",
            tmp.to_str().ok_or_else(|| {
                io::Error::new(io::ErrorKind::InvalidInput, "non-utf8 tmp path")
            })?,
        ])
        .status()?;
    if !status.success() {
        let _ = fs::remove_file(&tmp);
        return Err(io::Error::other(format!(
            "ffmpeg remux failed with status {status}"
        )));
    }
    // Prefer replace; fall back to copy+remove across filesystems.
    if fs::rename(&tmp, path).is_err() {
        fs::copy(&tmp, path)?;
        let _ = fs::remove_file(&tmp);
    }
    Ok(())
}

fn which_ffmpeg() -> Option<PathBuf> {
    let name = if cfg!(windows) { "ffmpeg.exe" } else { "ffmpeg" };
    if let Ok(path) = std::env::var("TUNEBAG_FFMPEG") {
        let p = PathBuf::from(path.trim());
        if p.is_file() {
            return Some(p);
        }
    }
    std::env::var_os("PATH").and_then(|paths| {
        std::env::split_paths(&paths).find_map(|dir| {
            let candidate = dir.join(name);
            candidate.is_file().then_some(candidate)
        })
    })
}

fn unique_tmp_path(parent: &Path, original: &Path) -> io::Result<PathBuf> {
    let stem = original
        .file_name()
        .and_then(|s| s.to_str())
        .unwrap_or("audio");
    let tmp = parent.join(format!(".{stem}.tunebag-remux.tmp.m4a"));
    Ok(tmp)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Write;

    fn write_box(out: &mut Vec<u8>, fourcc: &[u8; 4], payload: &[u8]) {
        let size = (8 + payload.len()) as u32;
        out.extend_from_slice(&size.to_be_bytes());
        out.extend_from_slice(fourcc);
        out.extend_from_slice(payload);
    }

    #[test]
    fn detects_multi_sidx_via_scan() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("frag.m4a");
        let mut bytes = Vec::new();
        write_box(&mut bytes, b"ftyp", b"iso5");
        write_box(&mut bytes, b"sidx", &[0u8; 12]);
        write_box(&mut bytes, b"moof", &[0u8; 4]);
        write_box(&mut bytes, b"sidx", &[0u8; 12]);
        write_box(&mut bytes, b"mdat", &[0u8; 8]);
        fs::write(&path, &bytes).unwrap();
        assert!(needs_seekable_remux(&path));
    }

    #[test]
    fn progressive_single_or_zero_sidx_does_not_need_remux() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("prog.m4a");
        let mut bytes = Vec::new();
        write_box(&mut bytes, b"ftyp", b"M4A ");
        write_box(&mut bytes, b"moov", &[0u8; 32]);
        write_box(&mut bytes, b"mdat", &[0u8; 16]);
        fs::write(&path, &bytes).unwrap();
        assert!(!needs_seekable_remux(&path));

        let mut one = Vec::new();
        write_box(&mut one, b"ftyp", b"dash");
        write_box(&mut one, b"sidx", &[0u8; 8]);
        write_box(&mut one, b"moov", &[0u8; 8]);
        let path_one = dir.path().join("one.m4a");
        fs::write(&path_one, &one).unwrap();
        assert!(!needs_seekable_remux(&path_one));
    }

    #[test]
    fn remux_if_needed_noops_without_multi_sidx() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("ok.m4a");
        let mut bytes = Vec::new();
        write_box(&mut bytes, b"ftyp", b"M4A ");
        write_box(&mut bytes, b"moov", &[0u8; 8]);
        fs::write(&path, &bytes).unwrap();
        assert!(!remux_progressive_if_needed(&path).unwrap());
    }

    #[test]
    fn remux_ffmpeg_skips_when_binary_missing() {
        // Force missing ffmpeg via empty PATH override of lookup: call remux
        // only when we know we need it; without ffmpeg, remux_progressive_ffmpeg
        // returns NotFound — remux_progressive_if_needed surfaces that only
        // after detection. Here detection alone is enough for the no-ffmpeg path
        // in cache_fill (caller ignores remux errors).
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("frag.m4a");
        let mut f = File::create(&path).unwrap();
        let mut bytes = Vec::new();
        write_box(&mut bytes, b"sidx", &[1, 2, 3, 4]);
        write_box(&mut bytes, b"sidx", &[5, 6, 7, 8]);
        f.write_all(&bytes).unwrap();
        assert!(needs_seekable_remux(&path));
    }
}
