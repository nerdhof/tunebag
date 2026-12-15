use std::io::Read;

use super::http_client::shared_agent;

/// Soft stop when the progress callback returns false (session end / metered cancel).
pub const CANCELLED: &str = "cancelled";

pub fn stream_url_to_bytes(
    stream_url: &str,
    referer: &str,
    mut on_progress: Option<&mut dyn FnMut(u64, Option<u64>) -> bool>,
) -> Result<Vec<u8>, String> {
    // No overall Request::timeout — see http_client.rs (Python idle-read parity).
    let response = shared_agent()
        .get(stream_url)
        .set("Referer", referer)
        .call()
        .map_err(|e| e.to_string())?;
    let status = response.status();
    if !(200..300).contains(&status) {
        return Err(format!("HTTP {status}"));
    }
    let total = content_length(&response);
    let mut reader = response.into_reader();
    let mut buf = Vec::new();
    let mut chunk = [0u8; 64 * 1024];
    let mut downloaded: u64 = 0;
    loop {
        let n = reader.read(&mut chunk).map_err(|e| e.to_string())?;
        if n == 0 {
            break;
        }
        buf.extend_from_slice(&chunk[..n]);
        downloaded += n as u64;
        if let Some(cb) = on_progress.as_deref_mut() {
            if !cb(downloaded, total) {
                return Err(CANCELLED.into());
            }
        }
    }
    Ok(buf)
}

fn content_length(response: &ureq::Response) -> Option<u64> {
    response
        .header("Content-Length")
        .and_then(parse_content_length)
}

pub(crate) fn parse_content_length(raw: &str) -> Option<u64> {
    raw.trim().parse().ok()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parse_content_length_valid() {
        assert_eq!(parse_content_length("1024"), Some(1024));
        assert_eq!(parse_content_length("nope"), None);
    }

    #[test]
    fn shared_agent_has_no_overall_deadline() {
        // Regression: Request::timeout(120s) killed long hearthis bodies with
        // "timed out reading response". Agent must rely on idle read only.
        let agent = super::super::http_client::shared_agent();
        let debug = format!("{agent:?}");
        assert!(
            !debug.contains("timeout: Some"),
            "overall timeout must stay unset, got {debug}"
        );
        assert!(
            debug.contains("timeout_read: Some"),
            "idle read timeout expected, got {debug}"
        );
    }
}
