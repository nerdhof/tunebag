//! The seekable-File gate of Cache fill: remux fragmented MP4 (multi-`sidx`) to progressive.
//!
//! SoundCloud HLS AAC lands as `iso5` fMP4 with hundreds of `sidx` boxes;
//! ExoPlayer cannot seek those. `ffmpeg -c copy -movflags +faststart` rewrites
//! a progressive m4a with a proper seek table.

use std::fs::{self, File};
use std::io::{self, Read, Seek, SeekFrom};
use std::path::{Path, PathBuf};

/// True for an MP4 with more than one segment index (`sidx` box).
pub(crate) fn needs_seekable_remux(path: &Path) -> io::Result<bool> {
    if !looks_like_mp4(path)? {
        return Ok(false);
    }
    let count = match count_sidx_boxes(path)? {
        Some(count) => count,
        // Not a clean box sequence: assume the worst about any `sidx` bytes.
        None => count_sidx_magic(path)?,
    };
    Ok(count > 1)
}

/// Top-level `sidx` boxes, or `None` when the boxes do not add up to the file.
/// Seeks over payloads, so audio bytes that happen to spell `sidx` are not counted.
fn count_sidx_boxes(path: &Path) -> io::Result<Option<usize>> {
    let mut file = File::open(path)?;
    let len = file.metadata()?.len();
    let mut at = 0u64;
    let mut count = 0usize;
    while at < len {
        if len - at < 8 {
            return Ok(None);
        }
        file.seek(SeekFrom::Start(at))?;
        let mut head = [0u8; 8];
        file.read_exact(&mut head)?;
        let (size, header_len) = match u32::from_be_bytes([head[0], head[1], head[2], head[3]]) {
            0 => (len - at, 8),
            1 if len - at >= 16 => {
                let mut large = [0u8; 8];
                file.read_exact(&mut large)?;
                (u64::from_be_bytes(large), 16)
            }
            size => (u64::from(size), 8),
        };
        if size < header_len || size > len - at {
            return Ok(None);
        }
        if &head[4..] == b"sidx" {
            count += 1;
        }
        at += size;
    }
    Ok(Some(count))
}

/// `sidx` fourccs anywhere, streamed so large podcasts (~400MB) are not loaded whole.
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

/// Gate for Cache fill commit: make `path` progressive/seekable, remuxing in place if needed.
///
/// `Err` means the bytes must not be committed as a File (no remuxer on this Device, or the
/// remux failed). Files that need no remux pass without any remuxer.
pub(crate) fn ensure_seekable(path: &Path) -> io::Result<()> {
    if !needs_seekable_remux(path)? {
        return Ok(());
    }
    let parent = path.parent().unwrap_or_else(|| Path::new("."));
    let tmp = unique_tmp_path(parent, path)?;
    let remuxed = platform_remux(path, &tmp).and_then(|()| {
        if looks_like_mp4(&tmp)? && !needs_seekable_remux(&tmp)? {
            Ok(())
        } else {
            Err(io::Error::new(
                io::ErrorKind::InvalidData,
                "audio is not seekable and the remux did not produce a seekable MP4",
            ))
        }
    });
    if let Err(e) = remuxed {
        let _ = fs::remove_file(&tmp);
        return Err(e);
    }
    // Prefer replace; fall back to copy+remove across filesystems.
    if fs::rename(&tmp, path).is_err() {
        fs::copy(&tmp, path)?;
        let _ = fs::remove_file(&tmp);
    }
    Ok(())
}

fn looks_like_mp4(path: &Path) -> io::Result<bool> {
    let mut head = [0u8; 8];
    match File::open(path)?.read_exact(&mut head) {
        Ok(()) => Ok(&head[4..] == b"ftyp"),
        Err(e) if e.kind() == io::ErrorKind::UnexpectedEof => Ok(false),
        Err(e) => Err(e),
    }
}

/// Android remux capability: the MediaMuxer adapter the plugin registers.
#[cfg(target_os = "android")]
fn platform_remux(src: &Path, dst: &Path) -> io::Result<()> {
    crate::android_jni::remux_with_fill_adapter(src, dst)
}

/// Desktop remux capability: `ffmpeg -y -i <src> -c copy -movflags +faststart <dst>`.
#[cfg(not(target_os = "android"))]
fn platform_remux(src: &Path, dst: &Path) -> io::Result<()> {
    let ffmpeg = which_ffmpeg().ok_or_else(|| {
        io::Error::new(
            io::ErrorKind::NotFound,
            "audio is not seekable and no remuxer is available (install ffmpeg or set TUNEBAG_FFMPEG)",
        )
    })?;
    let status = std::process::Command::new(ffmpeg)
        .arg("-y")
        .arg("-i")
        .arg(src)
        .args(["-c", "copy", "-movflags", "+faststart"])
        .arg(dst)
        .status()?;
    if !status.success() {
        return Err(io::Error::other(format!(
            "audio is not seekable and the ffmpeg remux failed with status {status}"
        )));
    }
    Ok(())
}

#[cfg(not(target_os = "android"))]
fn which_ffmpeg() -> Option<PathBuf> {
    let name = if cfg!(windows) { "ffmpeg.exe" } else { "ffmpeg" };
    // Empty / missing TUNEBAG_FFMPEG falls through to PATH + Homebrew / ~/.local/bin
    // (Finder-launched macOS apps do not inherit a shell PATH).
    if let Ok(path) = std::env::var("TUNEBAG_FFMPEG") {
        let trimmed = path.trim();
        if !trimmed.is_empty() {
            let p = PathBuf::from(trimmed);
            return p.is_file().then_some(p);
        }
    }
    crate::host_tools::find_host_binary(name)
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
        assert!(needs_seekable_remux(&path).unwrap());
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
        assert!(!needs_seekable_remux(&path).unwrap());

        let mut one = Vec::new();
        write_box(&mut one, b"ftyp", b"dash");
        write_box(&mut one, b"sidx", &[0u8; 8]);
        write_box(&mut one, b"moov", &[0u8; 8]);
        let path_one = dir.path().join("one.m4a");
        fs::write(&path_one, &one).unwrap();
        assert!(!needs_seekable_remux(&path_one).unwrap());
    }

    #[test]
    fn a_truncated_fragmented_file_still_needs_remux() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("cut.m4a");
        let mut bytes = Vec::new();
        write_box(&mut bytes, b"ftyp", b"iso5");
        write_box(&mut bytes, b"sidx", &[0u8; 12]);
        write_box(&mut bytes, b"sidx", &[0u8; 12]);
        write_box(&mut bytes, b"mdat", &[0u8; 64]);
        bytes.truncate(bytes.len() - 32);
        fs::write(&path, &bytes).unwrap();
        assert!(needs_seekable_remux(&path).unwrap());
    }
}
