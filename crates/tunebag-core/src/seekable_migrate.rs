//! THROWAWAY (deepen-listen 08): one-shot conversion of a legacy Cache to seekable Files.
//! Delete after dogfood Caches are converted (ticket 09 / post-dogfood).
//!
//! The remux is the Cache fill gate (`media_remux::ensure_seekable`), not a second one.

use std::fs;
use std::io;
use std::path::{Path, PathBuf};

use crate::media_remux::{ensure_seekable, needs_seekable_remux};

const SIDECAR_SUFFIX: &str = ".tunebag-seekable";
const REMUX_TMP_SUFFIX: &str = ".tunebag-remux.tmp.m4a";
/// Cache fill's staging directory: never holds a File.
const STAGING_DIR: &str = ".partial";

#[derive(Debug, Default)]
pub struct SeekableMigrateReport {
    /// Audio files looked at.
    pub scanned: usize,
    pub remuxed: Vec<PathBuf>,
    pub sidecars_deleted: usize,
    /// Files left untouched, with why.
    pub failed: Vec<(PathBuf, String)>,
}

/// Remux every non-seekable File under `music_dir` and delete Shell's seekable sidecars.
pub fn migrate_seekable_cache(music_dir: &Path) -> io::Result<SeekableMigrateReport> {
    let mut report = SeekableMigrateReport::default();
    visit(music_dir, &mut report)?;
    Ok(report)
}

fn visit(dir: &Path, report: &mut SeekableMigrateReport) -> io::Result<()> {
    let mut entries = fs::read_dir(dir)?.collect::<io::Result<Vec<_>>>()?;
    entries.sort_by_key(|e| e.file_name());
    for entry in entries {
        let path = entry.path();
        let kind = entry.file_type()?;
        let name = entry.file_name();
        let name = name.to_string_lossy();
        if kind.is_dir() && name != STAGING_DIR {
            visit(&path, report)?;
        } else if kind.is_file() {
            if name.ends_with(SIDECAR_SUFFIX) {
                fs::remove_file(&path)?;
                report.sidecars_deleted += 1;
                continue;
            }
            if name.ends_with(REMUX_TMP_SUFFIX) {
                continue;
            }
            report.scanned += 1;
            match needs_seekable_remux(&path)
                .and_then(|needed| ensure_seekable(&path).map(|()| needed))
            {
                Ok(true) => report.remuxed.push(path),
                Ok(false) => {}
                Err(e) => report.failed.push((path, e.to_string())),
            }
        }
    }
    Ok(())
}
