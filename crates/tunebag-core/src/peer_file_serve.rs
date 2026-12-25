//! Peer File share, serve side (the client side is `peer_bytes`): `HEAD|GET /api/files/{id}`,
//! `GET /api/files/{id}/tracks/{n}` and `HEAD|GET /api/covers/{id}` on the Peer listener, pull-style
//! and only for a pinned Peer client cert (ADR-0011). Serves what the Release Cache already holds;
//! it never fills. The `POST /api/fill` nudge belongs to Cache fill.

use std::fs::File;
use std::io::Read;
use std::sync::{Arc, Mutex, MutexGuard};

use uuid::Uuid;

use crate::journal::Journal;
use crate::peer_http::{Request, Response};
use crate::peer_sync::PeerSync;
use crate::release_cache::{cover_media_type, is_album, ReleaseCache};

fn lock<T>(m: &Mutex<T>) -> MutexGuard<'_, T> {
    m.lock().unwrap_or_else(|poisoned| poisoned.into_inner())
}

pub(crate) struct PeerFileServe {
    journal: Arc<Mutex<Journal>>,
    sync: Arc<PeerSync>,
    cache: ReleaseCache,
}

impl PeerFileServe {
    /// `cache` must be the Cache that fill commits into (a clone), so a moved music dir is seen.
    pub(crate) fn new(journal: Arc<Mutex<Journal>>, sync: Arc<PeerSync>, cache: ReleaseCache) -> Self {
        Self { journal, sync, cache }
    }

    /// File / cover routes; `None` for anything else.
    pub(crate) fn route(&self, req: &Request) -> Option<Response> {
        let path = req.path.trim_end_matches('/');
        let is_ours = path.starts_with("/api/files/") || path.starts_with("/api/covers/");
        if !is_ours {
            return None;
        }
        // Pin gate first: an untrusted caller learns nothing about methods or ids.
        if let Err(denied) = self.sync.trusted_peer(req) {
            return Some(denied);
        }
        Some(self.serve(req.method.as_str(), path))
    }

    fn serve(&self, method: &str, path: &str) -> Response {
        let head_or_get = matches!(method, "HEAD" | "GET");
        if let Some(id) = path.strip_prefix("/api/covers/") {
            return match (head_or_get, Uuid::parse_str(id)) {
                (false, _) => Response::detail(405, "Method Not Allowed"),
                (true, Err(_)) => Response::detail(422, "mix_id is not a UUID"),
                (true, Ok(id)) => self.serve_cover(method == "HEAD", id),
            };
        }
        let rest = path.trim_start_matches("/api/files/");
        let (id, track) = match rest.split_once("/tracks/") {
            Some((id, index)) => (id, Some(index)),
            None => (rest, None),
        };
        let Ok(id) = Uuid::parse_str(id) else {
            return Response::detail(422, "mix_id is not a UUID");
        };
        if !head_or_get || (track.is_some() && method != "GET") {
            return Response::detail(405, "Method Not Allowed");
        }
        match track {
            None => self.serve_file(method == "HEAD", id),
            Some(index) => match index.parse::<i64>() {
                Ok(index) => self.serve_track(id, index),
                Err(_) => Response::detail(422, "track index is not an integer"),
            },
        }
    }

    /// `HEAD`: 200 only for a complete Mix / Album (Albums add `x-tunebag-tracks`).
    /// `GET`: Mix blob bytes (Albums are served per track).
    fn serve_file(&self, head: bool, mix_id: Uuid) -> Response {
        let journal = lock(&self.journal);
        let mix = journal.state().mixes.get(&mix_id);
        if head {
            return match mix.filter(|m| self.cache.has(m)) {
                None => Response::detail(404, "file not present"),
                Some(m) if is_album(m) => Response::probe(vec![("x-tunebag-tracks", m.tracks.len().to_string())]),
                Some(_) => Response::probe(Vec::new()),
            };
        }
        match mix.filter(|m| !is_album(m)) {
            Some(m) if self.cache.blob_path(m.id).is_file() => {
                Response::file(self.cache.blob_path(m.id), "application/octet-stream")
            }
            _ => Response::detail(404, "mix file not present"),
        }
    }

    fn serve_track(&self, mix_id: Uuid, index: i64) -> Response {
        let journal = lock(&self.journal);
        let found = journal
            .state()
            .mixes
            .get(&mix_id)
            .filter(|m| is_album(m) && self.cache.has(m))
            .filter(|m| index >= 0 && (index as usize) < m.tracks.len());
        match found {
            Some(m) => {
                let path = self.cache.album_track_path(m, index as usize);
                if path.is_file() {
                    return Response::file(path, "application/octet-stream");
                }
                Response::detail(404, "album track not present")
            }
            None => Response::detail(404, "album track not present"),
        }
    }

    fn serve_cover(&self, head: bool, mix_id: Uuid) -> Response {
        if !self.cache.has_cover(mix_id) {
            return Response::detail(404, "cover not present");
        }
        let path = self.cache.cover_path(mix_id);
        let mut magic = [0u8; 12];
        let read = File::open(&path).and_then(|mut f| f.read(&mut magic)).unwrap_or(0);
        let content_type = cover_media_type(&magic[..read]);
        if head {
            let mut response = Response::probe(Vec::new());
            response.content_type = content_type;
            return response;
        }
        Response::file(path, content_type)
    }
}

#[cfg(test)]
mod tests {
    //! Observed at the Peer listener over the real mTLS wire, so dispatch and the pin gate are
    //! covered together with the routes.

    use std::fs;
    use std::net::{IpAddr, Ipv4Addr};
    use std::path::Path;
    use std::sync::{Arc, Mutex};

    use serde_json::json;
    use uuid::Uuid;

    use crate::bag;
    use crate::event::EventType;
    use crate::journal::Journal;
    use crate::pair_session::{PairingHub, PeerListenConfig};
    use crate::pairing::tls_cert_fingerprint;
    use crate::peer_http::{self, HttpResponse, PinnedClient, Request};
    use crate::release_cache::ReleaseCache;

    use super::PeerFileServe;

    const PNG: &[u8] = b"\x89PNG\r\n\x1a\ncover-bytes";

    struct Served {
        dir: tempfile::TempDir,
        journal: Arc<Mutex<Journal>>,
        hub: Arc<PairingHub>,
        url: String,
        /// Client holding the cert this bag pinned at pairing.
        paired: PinnedClient,
        /// Valid Device cert that no pairing pinned.
        stranger: PinnedClient,
    }

    impl Drop for Served {
        fn drop(&mut self) {
            self.hub.shutdown();
        }
    }

    /// A TLS identity of its own bag, plus a client that pins `server_cert`.
    fn device(name: &str, server_cert: &str) -> (String, PinnedClient) {
        let dir = tempfile::tempdir().expect("tempdir");
        bag::open_or_bootstrap(name, dir.path()).expect("bootstrap");
        let (cert, key) = bag::load_device_tls(dir.path()).expect("tls");
        let client = PinnedClient::new(&cert, &key, server_cert).expect("client");
        (cert, client)
    }

    fn served() -> Served {
        let dir = tempfile::tempdir().expect("tempdir");
        bag::open_or_bootstrap("serving", dir.path()).expect("bootstrap");
        let journal = Arc::new(Mutex::new(Journal::open(dir.path(), "serving").expect("journal")));
        let config = PeerListenConfig {
            bind: IpAddr::V4(Ipv4Addr::LOCALHOST),
            port: 0,
            advertise_host: Some("127.0.0.1".into()),
        };
        let hub = PairingHub::new(journal.clone(), dir.path(), config).expect("hub");
        hub.ensure_listener().expect("listener");
        let url = hub.discovery_advertisement()["locator"].as_str().expect("locator").to_string();

        let (server_cert, _) = bag::load_device_tls(dir.path()).expect("tls");
        let (paired_cert, paired) = device("paired", &server_cert);
        let (_, stranger) = device("stranger", &server_cert);
        journal
            .lock()
            .unwrap()
            .append_local(
                EventType::DevicePaired,
                json!({
                    "id": Uuid::new_v4().to_string(),
                    "name": "paired",
                    "public_key_pem": "paired-public-key",
                    "tls_cert_pem": paired_cert,
                    "tls_cert_fingerprint": tls_cert_fingerprint(&paired_cert).expect("fingerprint"),
                }),
            )
            .expect("pair");

        Served { dir, journal, hub, url, paired, stranger }
    }

    impl Served {
        /// A Catalog Release with no File yet; `tracks > 0` makes it an Album.
        fn release(&self, tracks: usize) -> Uuid {
            let id = Uuid::new_v4();
            let mut payload = json!({
                "id": id.to_string(),
                "artist_id": Uuid::new_v4().to_string(),
                "platform": "soundcloud",
                "platform_id": id.to_string(),
                "title": "Set",
                "url": "https://example.com/set",
                "duration_seconds": 100,
            });
            if tracks > 0 {
                payload["kind"] = json!("album");
                payload["tracks"] = (0..tracks)
                    .map(|n| {
                        json!({
                            "platform_id": format!("t{n}"),
                            "title": format!("Track {n}"),
                            "url": format!("https://example.com/t{n}"),
                            "duration_seconds": 50,
                        })
                    })
                    .collect();
            }
            self.journal
                .lock()
                .unwrap()
                .append_local(EventType::MixAdded, payload)
                .expect("mix");
            id
        }

        fn write(&self, rel: impl AsRef<Path>, bytes: &[u8]) {
            let path = self.dir.path().join(rel);
            fs::create_dir_all(path.parent().unwrap()).unwrap();
            fs::write(path, bytes).unwrap();
        }

        fn send(&self, client: &PinnedClient, method: &str, path: &str) -> HttpResponse {
            peer_http::request_pinned(client, method, &format!("{}{path}", self.url), None)
                .unwrap_or_else(|e| panic!("{method} {path}: {e}"))
        }

        fn call(&self, method: &str, path: &str) -> HttpResponse {
            self.send(&self.paired, method, path)
        }
    }

    #[test]
    fn a_complete_mix_is_probed_and_downloaded() {
        let served = served();
        let mix = served.release(0);
        served.write(format!("blobs/{mix}"), b"audio-bytes");

        let head = served.call("HEAD", &format!("/api/files/{mix}"));
        assert_eq!(head.status, 200);
        assert_eq!(head.header("x-tunebag-tracks"), None);
        assert!(head.body.is_empty());

        let got = served.call("GET", &format!("/api/files/{mix}/"));
        assert_eq!(got.status, 200);
        assert_eq!(got.header("content-type"), Some("application/octet-stream"));
        assert_eq!(got.body, b"audio-bytes");
    }

    #[test]
    fn a_complete_album_is_probed_whole_and_downloaded_per_track() {
        let served = served();
        let album = served.release(2);
        served.write(format!("blobs/{album}/01-Track 0-t0.bin"), b"track-one");
        served.write(format!("blobs/{album}/02-Track 1-t1.bin"), b"track-two");

        let head = served.call("HEAD", &format!("/api/files/{album}"));
        assert_eq!(head.status, 200);
        assert_eq!(head.header("x-tunebag-tracks"), Some("2"));
        assert_eq!(served.call("GET", &format!("/api/files/{album}")).status, 404);

        let second = served.call("GET", &format!("/api/files/{album}/tracks/1"));
        assert_eq!(second.status, 200);
        assert_eq!(second.body, b"track-two");

        assert_eq!(served.call("GET", &format!("/api/files/{album}/tracks/2")).status, 404);
        assert_eq!(served.call("GET", &format!("/api/files/{album}/tracks/-1")).status, 404);
        assert_eq!(served.call("GET", &format!("/api/files/{album}/tracks/x")).status, 422);
        assert_eq!(served.call("HEAD", &format!("/api/files/{album}/tracks/0")).status, 405);
    }

    #[test]
    fn incomplete_and_unknown_releases_are_not_served() {
        let served = served();
        let missing = served.release(0);
        let half = served.release(2);
        served.write(format!("blobs/{half}/01-Track 0-t0.bin"), b"track-one");

        for id in [missing, half, Uuid::new_v4()] {
            assert_eq!(served.call("HEAD", &format!("/api/files/{id}")).status, 404);
            assert_eq!(served.call("GET", &format!("/api/files/{id}")).status, 404);
        }
        assert_eq!(served.call("GET", &format!("/api/files/{half}/tracks/0")).status, 404);
        assert_eq!(served.call("HEAD", "/api/files/nope").status, 422);
        assert_eq!(served.call("POST", &format!("/api/files/{missing}")).status, 405);
    }

    #[test]
    fn local_cover_bytes_are_probed_and_downloaded() {
        let served = served();
        let id = Uuid::new_v4();
        let path = format!("/api/covers/{id}");
        assert_eq!(served.call("HEAD", &path).status, 404);
        assert_eq!(served.call("GET", &path).status, 404);

        served.write(format!("covers/{id}"), PNG);

        let head = served.call("HEAD", &path);
        assert_eq!(head.status, 200);
        assert_eq!(head.header("content-type"), Some("image/png"));
        assert!(head.body.is_empty());

        let got = served.call("GET", &path);
        assert_eq!(got.status, 200);
        assert_eq!(got.header("content-type"), Some("image/png"));
        assert_eq!(got.body, PNG);

        assert_eq!(served.call("GET", "/api/covers/nope").status, 422);
        assert_eq!(served.call("POST", &path).status, 405);
    }

    #[test]
    fn untrusted_callers_get_401_before_any_method_or_id_check() {
        let served = served();
        let mix = served.release(0);
        served.write(format!("blobs/{mix}"), b"audio-bytes");
        served.write(format!("covers/{mix}"), PNG);

        for (method, path) in [
            ("GET", format!("/api/files/{mix}")),
            ("GET", format!("/api/files/{mix}/tracks/0")),
            ("GET", format!("/api/covers/{mix}")),
            ("POST", format!("/api/files/{mix}")),
            ("POST", format!("/api/covers/{mix}")),
            ("GET", "/api/files/nope".to_string()),
            ("GET", "/api/covers/nope".to_string()),
            ("POST", "/api/fill".to_string()),
            ("GET", "/api/fill".to_string()),
        ] {
            let url = format!("{}{path}", served.url);
            let no_cert = peer_http::request(method, &url, None).expect("no client cert");
            assert_eq!(no_cert.status, 401, "{method} {path} without a cert");
            assert_eq!(served.send(&served.stranger, method, &path).status, 401, "{method} {path} unpinned");
        }
    }

    #[test]
    fn the_adapter_leaves_every_other_route_to_the_rest_of_the_listener() {
        let served = served();
        let sync = served.hub.sync().clone();
        let files = PeerFileServe::new(served.journal.clone(), sync, ReleaseCache::new(served.dir.path()));

        for path in ["/api/fill", "/api/files", "/api/covers/", "/api/events", "/api/health"] {
            let request = Request {
                method: "GET".into(),
                path: path.into(),
                body: Vec::new(),
                peer_fingerprint: None,
            };
            assert!(files.route(&request).is_none(), "{path}");
        }
    }

    #[test]
    fn a_paired_peer_can_nudge_fill() {
        let served = served();

        let nudged = served.call("POST", "/api/fill");
        assert_eq!(nudged.status, 200);
        assert_eq!(nudged.json().expect("json")["ok"], json!(true));
        assert_eq!(served.call("GET", "/api/fill").status, 405);
    }
}
