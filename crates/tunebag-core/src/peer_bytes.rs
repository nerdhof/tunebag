//! Peer File share, client side: Python `HttpPeerBytes` over mTLS.
//!
//! Probes with `HEAD /api/files/{mix_id}` before any body `GET` (200 = the Peer holds a complete
//! Mix or complete Album; `x-tunebag-tracks` carries an Album's track count), then streams the
//! Files into staging paths the caller owns. Never talks to origin.

use std::fs::File;
use std::io::{self, BufWriter, Write};
use std::path::Path;

use uuid::Uuid;

use crate::peer_http::{self, PinnedClient};
use crate::release_cache::PeerSource;

const TRACK_COUNT_HEADER: &str = "x-tunebag-tracks";

/// What a Peer reports for a Release it holds completely.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum Held {
    Mix,
    /// Album with this many tracks.
    Album(usize),
}

pub(crate) struct PeerBytes {
    pub(crate) name: String,
    base: String,
    client: PinnedClient,
}

fn other(msg: String) -> io::Error {
    io::Error::other(msg)
}

impl PeerBytes {
    pub(crate) fn new(name: String, base_url: &str, client: PinnedClient) -> Self {
        Self {
            name,
            base: base_url.trim_end_matches('/').to_string(),
            client,
        }
    }

    fn url(&self, path: &str) -> String {
        format!("{}{path}", self.base)
    }

    fn download(
        &self,
        path: &str,
        dest: &Path,
        on_progress: &mut dyn FnMut(u64, Option<u64>) -> bool,
    ) -> io::Result<()> {
        let mut sink = BufWriter::new(File::create(dest)?);
        let response = peer_http::download_pinned(&self.client, &self.url(path), &mut sink, on_progress)?;
        if response.status != 200 {
            return Err(other(format!("Peer {} answered HTTP {} for {path}", self.name, response.status)));
        }
        sink.flush()
    }

    /// Peer fill nudge (`POST /api/fill`); errors are ignored (best-effort).
    pub(crate) fn request_fill(&self) {
        let _ = peer_http::request_pinned(&self.client, "POST", &self.url("/api/fill"), None);
    }

    /// Local cover bytes the Peer holds (`HEAD` probe, then `GET`), or `None`.
    pub(crate) fn cover_bytes(&self, mix_id: Uuid) -> io::Result<Option<Vec<u8>>> {
        let path = format!("/api/covers/{mix_id}");
        let head = peer_http::request_pinned(&self.client, "HEAD", &self.url(&path), None)?;
        if head.status != 200 {
            return Ok(None);
        }
        let got = peer_http::request_pinned(&self.client, "GET", &self.url(&path), None)?;
        Ok((got.status == 200 && !got.body.is_empty()).then_some(got.body))
    }
}

impl PeerSource for PeerBytes {
    fn name(&self) -> &str {
        &self.name
    }

    /// `HEAD /api/files/{id}`: `None` for anything but a 200 (incomplete / unknown / refused).
    fn probe(&self, mix_id: Uuid) -> io::Result<Option<Held>> {
        // Test hook: slow HEAD so peer_meet_stall can prove Journal is not held across probe.
        if let Ok(raw) = std::env::var("TUNEBAG_TEST_PEER_PROBE_DELAY_MS") {
            if let Ok(ms) = raw.parse::<u64>() {
                if ms > 0 {
                    std::thread::sleep(std::time::Duration::from_millis(ms));
                }
            }
        }
        let head = peer_http::request_pinned(
            &self.client,
            "HEAD",
            &self.url(&format!("/api/files/{mix_id}")),
            None,
        )?;
        if head.status != 200 {
            return Ok(None);
        }
        Ok(match head.header(TRACK_COUNT_HEADER) {
            None => Some(Held::Mix),
            Some(raw) => match raw.parse::<usize>() {
                Ok(n) if n >= 1 => Some(Held::Album(n)),
                _ => None,
            },
        })
    }

    /// `GET /api/files/{id}` into `dest`.
    fn fetch_mix(
        &self,
        mix_id: Uuid,
        dest: &Path,
        on_progress: &mut dyn FnMut(u64, Option<u64>) -> bool,
    ) -> io::Result<()> {
        self.download(&format!("/api/files/{mix_id}"), dest, on_progress)
    }

    /// `GET /api/files/{id}/tracks/{index}` into `dest`.
    fn fetch_album_track(
        &self,
        mix_id: Uuid,
        index: usize,
        dest: &Path,
        on_progress: &mut dyn FnMut(u64, Option<u64>) -> bool,
    ) -> io::Result<()> {
        self.download(&format!("/api/files/{mix_id}/tracks/{index}"), dest, on_progress)
    }
}
