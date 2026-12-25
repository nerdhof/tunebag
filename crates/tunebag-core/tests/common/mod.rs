//! Bag fixtures for listen tests: a Catalog built only through public Events
//! (`CoreSession::append_local`) plus Files written where the Cache keeps them, so tests
//! observe behavior at `CoreSession::invoke` and never reach into Rust internals.

#![allow(dead_code)]

use std::fs;
use std::path::Path;
use std::time::{Duration, Instant};

use serde_json::{json, Value};
use tunebag_core::{CoreSession, EventType};
use uuid::Uuid;

pub const MIX_SECONDS: i64 = 100;

pub struct Bag {
    pub dir: tempfile::TempDir,
    pub session: CoreSession,
    pub intent: Uuid,
    /// Every Release in Catalog order of creation.
    pub mixes: Vec<Uuid>,
    pub artist: Uuid,
}

pub fn uuid() -> Uuid {
    Uuid::new_v4()
}

pub fn start(dir: &Path) -> CoreSession {
    let session = CoreSession::start("listener", dir.to_path_buf(), false).expect("start");
    // Advance verbs settle then fillup; keep fillup on the invoke path so sequence asserts
    // stay synchronous.
    session.set_inline_sequence_fillup(true);
    session
}

/// What a test bag holds. Every Release is a 100 s Mix unless `album` is set.
pub struct Spec {
    pub total: usize,
    /// Leading Releases in the Intent's Sequence.
    pub sequenced: usize,
    /// Leading Releases in this Device's Assignment (device budget `assigned * 100` s).
    pub assigned: usize,
    /// Leading Releases whose File is in the Cache.
    pub local: usize,
    /// Make the first Release a two-track Album (60 s + 90 s) instead of a Mix.
    pub album: bool,
}

/// A Catalog of `total` Mixes under one Intent whose Sequence is every Mix and whose
/// local Assignment is the first `assigned` of them. The first `local` have their File.
pub fn bag(total: usize, assigned: usize, local: usize) -> Bag {
    bag_with(Spec { total, sequenced: total, assigned, local, album: false })
}

pub fn bag_with(spec: Spec) -> Bag {
    let dir = tempfile::tempdir().unwrap();
    let mut session = start(dir.path());
    // Fixture owns its Intent; drop first-boot Explore so playerState / matching stay Warmup-only.
    let _ = session.invoke(
        "intentDelete",
        &json!({ "intentId": "00000000-0000-4000-8000-000000000001" }),
    );
    let me = session.device_id.clone();
    let artist = uuid();
    session
        .append_local(
            EventType::ArtistAdded,
            json!({
                "id": artist.to_string(),
                "platform": "soundcloud",
                "platform_id": "artist-1",
                "name": "DJ One",
                "url": "https://example.com/dj-one",
            }),
        )
        .unwrap();
    let mut mixes = Vec::new();
    for n in 0..spec.total {
        let id = uuid();
        let mut payload = json!({
            "id": id.to_string(),
            "artist_id": artist.to_string(),
            "platform": "soundcloud",
            "platform_id": format!("mix-{n}"),
            "title": format!("Set {n}"),
            "url": format!("https://example.com/{n}"),
            "duration_seconds": MIX_SECONDS,
        });
        if spec.album && n == 0 {
            payload["kind"] = json!("album");
            payload["duration_seconds"] = json!(150);
            payload["tracks"] = json!([
                { "platform_id": "t1", "title": "One", "url": "https://example.com/t1", "duration_seconds": 60 },
                { "platform_id": "t2", "title": "Two", "url": "https://example.com/t2", "duration_seconds": 90 },
            ]);
        }
        session.append_local(EventType::MixAdded, payload).unwrap();
        mixes.push(id);
    }
    let intent = uuid();
    let budget = spec.assigned as i64 * MIX_SECONDS;
    session
        .append_local(
            EventType::IntentUpserted,
            json!({
                "id": intent.to_string(),
                "name": "Warmup",
                "seed": 7,
                "device_hours": [{ "device_id": me, "budget_seconds": budget }],
            }),
        )
        .unwrap();
    session
        .append_local(
            EventType::SequenceBuilt,
            json!({
                "intent_id": intent.to_string(),
                "entries": mixes.iter().take(spec.sequenced).enumerate().map(|(i, m)| json!({
                    "mix_id": m.to_string(), "position": i, "bucket": "unrated",
                })).collect::<Vec<_>>(),
            }),
        )
        .unwrap();
    session
        .append_local(
            EventType::AssignmentSet,
            json!({
                "intent_id": intent.to_string(),
                "device_id": me,
                "mix_ids": mixes.iter().take(spec.assigned).map(|m| m.to_string()).collect::<Vec<_>>(),
                "budget_seconds": budget,
            }),
        )
        .unwrap();
    for (n, id) in mixes.iter().take(spec.local).enumerate() {
        if spec.album && n == 0 {
            write_album(dir.path(), *id);
        } else {
            write_blob(dir.path(), *id);
        }
    }
    Bag {
        dir,
        session,
        intent,
        mixes,
        artist,
    }
}

/// The Album Cache layout Python writes: `blobs/<id>/NN-<title>-<track id>.bin`.
pub fn write_album(data_dir: &Path, mix: Uuid) {
    let dir = data_dir.join("blobs").join(mix.to_string());
    fs::create_dir_all(&dir).unwrap();
    fs::write(dir.join("01-One-t1.bin"), b"track-one").unwrap();
    fs::write(dir.join("02-Two-t2.bin"), b"track-two").unwrap();
}

pub fn write_blob(data_dir: &Path, mix: Uuid) {
    let blobs = data_dir.join("blobs");
    fs::create_dir_all(&blobs).unwrap();
    fs::write(blobs.join(mix.to_string()), b"audio-bytes").unwrap();
}

/// Wait until Cache fill is idle. Played / Skipped maintenance kicks an async fill pass that
/// can prune a retired File after the verb returns; tests that rewrite the blob or restore
/// must wait so they do not race that prune.
pub fn wait_fill_idle(session: &mut CoreSession) {
    let deadline = Instant::now() + Duration::from_secs(5);
    while session
        .invoke("cacheSnapshot", &json!({}))
        .expect("cacheSnapshot")["fill_in_progress"]
        == json!(true)
    {
        assert!(Instant::now() < deadline, "fill did not finish");
        std::thread::sleep(Duration::from_millis(20));
    }
}

impl Bag {
    pub fn invoke(&mut self, method: &str, args: Value) -> Value {
        self.session
            .invoke(method, &args)
            .unwrap_or_else(|e| panic!("{method} failed: {e}"))
    }

    pub fn refuses(&mut self, method: &str, args: Value) -> String {
        match self.session.invoke(method, &args) {
            Ok(v) => panic!("{method} should refuse, got {v}"),
            Err(e) => e.to_string(),
        }
    }

    pub fn playlog(&mut self) -> Value {
        self.invoke("playlog", json!({ "intentId": self.intent.to_string() }))
    }

    pub fn player(&mut self) -> Value {
        self.invoke("playerState", json!({}))
    }

    /// `(offset, mix id)` rows of the Playlog, in offset order.
    pub fn rows(&mut self) -> Vec<(i64, String)> {
        self.playlog()["items"]
            .as_array()
            .unwrap()
            .iter()
            .map(|r| (r["offset"].as_i64().unwrap(), r["id"].as_str().unwrap().to_string()))
            .collect()
    }

    pub fn begin(&mut self, mix: Uuid) -> Value {
        self.invoke(
            "beginTransport",
            json!({ "intentId": self.intent.to_string(), "mixId": mix.to_string() }),
        )
    }

    /// Wire event types in the Event log, oldest first (what a Peer pulling from empty sees).
    pub fn event_types(&self) -> Vec<String> {
        let mut events = self.session.events_after_cursors(&Default::default()).unwrap();
        events.sort_by_key(|e| (e.created_at(), e.seq()));
        events.iter().map(|e| e.event_type().as_str().to_string()).collect()
    }

    pub fn count_events(&self, event_type: &str) -> usize {
        self.event_types().iter().filter(|t| *t == event_type).count()
    }

    pub fn reopen(self) -> Bag {
        let Bag { dir, session, intent, mixes, artist } = self;
        drop(session);
        let session = start(dir.path());
        Bag { dir, session, intent, mixes, artist }
    }
}
