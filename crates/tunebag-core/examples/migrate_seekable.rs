//! THROWAWAY (deepen-listen 08): remux a legacy Cache's non-seekable Files and delete sidecars.
//! Needs `ffmpeg` (`TUNEBAG_FFMPEG`, else `PATH`). Quit Shell first. Notes: crate README.
//!
//! ```text
//! cargo run -p tunebag-core --example migrate_seekable -- <music_dir>
//! ```

use std::env;
use std::path::PathBuf;
use std::process::ExitCode;

use tunebag_core::migrate_seekable_cache;

fn main() -> ExitCode {
    let Some(arg) = env::args_os().nth(1) else {
        eprintln!("usage: migrate_seekable <music_dir>");
        return ExitCode::FAILURE;
    };
    let music_dir = PathBuf::from(arg);
    let report = match migrate_seekable_cache(&music_dir) {
        Ok(report) => report,
        Err(err) => {
            eprintln!("migration failed: {}: {err}", music_dir.display());
            return ExitCode::FAILURE;
        }
    };
    for path in &report.remuxed {
        println!("remuxed {}", path.display());
    }
    for (path, why) in &report.failed {
        println!("failed {}: {why}", path.display());
    }
    println!(
        "scanned {}, remuxed {}, sidecars deleted {}, failed {}",
        report.scanned,
        report.remuxed.len(),
        report.sidecars_deleted,
        report.failed.len()
    );
    if report.failed.is_empty() {
        ExitCode::SUCCESS
    } else {
        ExitCode::FAILURE
    }
}
