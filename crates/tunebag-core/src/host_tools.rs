//! Locate host CLIs (`yt-dlp`, `ffmpeg`) when the process PATH is thin.
//!
//! macOS apps launched from Finder do not inherit a Homebrew shell `PATH`.
//! Resolution: caller's env override → (optional sibling) → `PATH` → well-known dirs.

use std::env;
use std::path::PathBuf;

/// Absolute dirs that often hold Homebrew / pipx tools outside a GUI `PATH`.
pub(crate) fn well_known_bin_dirs() -> Vec<PathBuf> {
    let mut dirs = Vec::new();
    #[cfg(unix)]
    {
        dirs.push(PathBuf::from("/opt/homebrew/bin"));
        dirs.push(PathBuf::from("/usr/local/bin"));
        if let Some(home) = env::var_os("HOME") {
            dirs.push(PathBuf::from(home).join(".local/bin"));
        }
    }
    dirs
}

fn path_bin_dirs() -> Vec<PathBuf> {
    env::var_os("PATH")
        .map(|paths| env::split_paths(&paths).collect())
        .unwrap_or_default()
}

/// First existing file named `name` under `dirs` (in order).
pub(crate) fn find_in_dirs(name: &str, dirs: impl IntoIterator<Item = PathBuf>) -> Option<PathBuf> {
    for dir in dirs {
        let candidate = dir.join(name);
        if candidate.is_file() {
            return Some(candidate);
        }
    }
    None
}

/// `PATH`, then well-known install locations (Homebrew, `~/.local/bin`).
pub(crate) fn find_host_binary(name: &str) -> Option<PathBuf> {
    find_in_dirs(name, path_bin_dirs().into_iter().chain(well_known_bin_dirs()))
}

/// `well_known_bin_dirs` first, then `extra` (if any), then the process `PATH`.
/// Used when spawning host CLIs so Finder-launched apps still see Homebrew `deno` / friends.
pub(crate) fn path_with_host_bins(extra_prefix: Option<&str>) -> std::ffi::OsString {
    let mut parts: Vec<String> = well_known_bin_dirs()
        .into_iter()
        .map(|p| p.to_string_lossy().into_owned())
        .collect();
    if let Some(extra) = extra_prefix.map(str::trim).filter(|s| !s.is_empty()) {
        parts.push(extra.to_string());
    }
    if let Some(path) = env::var_os("PATH") {
        parts.push(path.to_string_lossy().into_owned());
    }
    parts.join(":").into()
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;
    use std::io::Write;
    use std::path::Path;

    #[cfg(unix)]
    fn make_executable(path: &Path) {
        use std::os::unix::fs::PermissionsExt;
        let mut f = fs::File::create(path).unwrap();
        f.write_all(b"#!/bin/sh\n").unwrap();
        let mut perms = fs::metadata(path).unwrap().permissions();
        perms.set_mode(0o755);
        fs::set_permissions(path, perms).unwrap();
    }

    #[test]
    fn find_in_dirs_prefers_earlier_dir() {
        let a = tempfile::tempdir().unwrap();
        let b = tempfile::tempdir().unwrap();
        let name = "tool-probe";
        #[cfg(unix)]
        {
            make_executable(&a.path().join(name));
            make_executable(&b.path().join(name));
        }
        #[cfg(not(unix))]
        {
            fs::write(a.path().join(name), b"x").unwrap();
            fs::write(b.path().join(name), b"x").unwrap();
        }
        let found = find_in_dirs(
            name,
            [a.path().to_path_buf(), b.path().to_path_buf()],
        )
        .unwrap();
        assert_eq!(found, a.path().join(name));
    }

    #[test]
    fn find_in_dirs_skips_missing_and_hits_later() {
        let missing = tempfile::tempdir().unwrap();
        let present = tempfile::tempdir().unwrap();
        let name = "tool-later";
        #[cfg(unix)]
        make_executable(&present.path().join(name));
        #[cfg(not(unix))]
        fs::write(present.path().join(name), b"x").unwrap();
        let found = find_in_dirs(
            name,
            [missing.path().to_path_buf(), present.path().to_path_buf()],
        )
        .unwrap();
        assert_eq!(found, present.path().join(name));
    }

    #[cfg(unix)]
    #[test]
    fn well_known_bin_dirs_include_homebrew_prefixes() {
        let dirs = well_known_bin_dirs();
        assert!(dirs.iter().any(|d| d == Path::new("/opt/homebrew/bin")));
        assert!(dirs.iter().any(|d| d == Path::new("/usr/local/bin")));
    }
}
