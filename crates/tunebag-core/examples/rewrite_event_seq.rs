//! One-shot: restore contiguous per-author Event `seq` on a bag (see `seq_rewrite`).
//!
//! Quit Shell first so the sqlite file is not locked.
//!
//! ```text
//! cargo run -p tunebag-core --example rewrite_event_seq -- ~/.tunebag/Mac
//! ```

use std::env;
use std::path::PathBuf;
use std::process::ExitCode;

use tunebag_core::rewrite_event_log_seqs;

fn main() -> ExitCode {
    let Some(arg) = env::args().nth(1) else {
        eprintln!("usage: rewrite_event_seq <data_dir>");
        eprintln!("example: rewrite_event_seq ~/.tunebag/Mac");
        return ExitCode::FAILURE;
    };
    let data_dir = PathBuf::from(arg);
    match rewrite_event_log_seqs(&data_dir) {
        Ok(report) => {
            println!("backup: {}", report.backup_path.display());
            println!(
                "rows {} → {} (playheads dropped {})",
                report.before_rows, report.after_rows, report.playheads_dropped
            );
            println!(
                "local rewritten {} | foreign kept {} | foreign rehomed {}",
                report.local_rewritten, report.foreign_kept, report.foreign_rehomed
            );
            if !report.gapped_foreign_authors.is_empty() {
                println!("rehomed gapped foreign authors:");
                for id in &report.gapped_foreign_authors {
                    println!("  {id}");
                }
            }
            println!("ok — start Shell once to rebuild the Catalog snapshot, then wipe/re-pair mobile");
            ExitCode::SUCCESS
        }
        Err(err) => {
            eprintln!("rewrite failed: {err}");
            ExitCode::FAILURE
        }
    }
}
