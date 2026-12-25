//! Peer File share, serve side (the client side is `peer_bytes`).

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
    use crate::peer_http::{self, HttpResponse, PinnedClient};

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
    fn a_paired_peer_can_nudge_fill() {
        let served = served();

        let nudged = served.call("POST", "/api/fill");
        assert_eq!(nudged.status, 200);
        assert_eq!(nudged.json().expect("json")["ok"], json!(true));
        assert_eq!(served.call("GET", "/api/fill").status, 405);
    }
}
