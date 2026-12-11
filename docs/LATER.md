# Tunebag — later / next steps

Show these at the end of the hackathon demo (also on `/about#planned`). Not in the build.

## Now (not later)

After alpha Flutter Shell + ShellViewHub beta: **dogfood reliability** of the daily listen + pack loop on **`tunebag-core` (Rust)** after the green slice ([ADR-0014](adr/0014-rust-device-core-shell-host.md)). Tracker: [`.scratch/shell-dogfood/`](../.scratch/shell-dogfood/spec.md). Order: Rust green slice (08) → macOS daily-driver on Rust (01) → Android host (07) → multi-device pack smoke (02) → one interaction-density or packing feature only when dogfood names it. Visual redesign, full companion chrome parity, *complete* Rust Device port beyond the green slice, and iOS App Store ship stay below — not the main track.

## Planned features

- **Bandcamp track-level UX** — the Artist → Album adapter is in; seek-bar track marks + hover titles are in; later: per-track skip/reject, and titles while playing.
- **OR tag filters** on intents (e.g. `tribal OR relaxing`). Own sequence per filter. A release may appear in multiple intents; deletes wait until no remaining intent on that device wants the file.
- **Library import** from the laptop: match on-disk files to `~/.music-snd-downloaded.txt` (SoundCloud, hearthis.at, and Bandcamp ids), seed the laptop cache, mark archive ids with no remaining file as already seen. Artist refresh itself is hackathon issue 09 (re-list known artists; do not resurrect committed rejects or old deletes).
- **Profile import**: SoundCloud and hearthis.at follow lists.
- **Artist reposts** in addition to own uploads.
- **Search** across the catalog (and later across platforms) by tag, artist, title.
- **Suggested tags and ratings** from titles/metadata, later from audio analysis.
- **Peer cache file share**: decided — mTLS Peer meet + File HEAD/GET + fill-policy parity for HTTPS Peers ([ADR-0011](adr/0011-mtls-peer-meet-and-cache-file-share.md), `.scratch/peer-cache-file-share/`); USB file copy still later.
- ~~**Catalog snapshot cache**~~ — done: disposable SQLite Catalog snapshot + tip watermark; Event log replay remains authoritative ([ADR-0008](adr/0008-sqlite-durable-bag-and-incremental-pull.md)).
- ~~**Incremental Event log sync**~~ — done: per-author seq watermarks via `POST /api/events/pull` + NDJSON ([ADR-0008](adr/0008-sqlite-durable-bag-and-incremental-pull.md)).
- ~~**SQLite (or similar) persistence**~~ — done: one `tunebag.sqlite` durable bag for events, identity, hints, snapshot ([ADR-0008](adr/0008-sqlite-durable-bag-and-incremental-pull.md)).
- **Cross-network meet relay**: reach a paired Peer outside the LAN multicast domain without pasting a Locator (optional server/relay peer).
- **Web player as a paired peer** for ad-hoc listening from anywhere (same sync protocol).
- **Foobar (macOS) and Vanilla Music (Android)** opening intent folders as dumb consumers of files; signal capture stays in Tunebag until adapters exist.

## Parked until dogfood says otherwise

- **Pretty UI / brand redesign** — alpha Shell chrome is unfinished on purpose; polish after sticky use.
- **Full companion gesture/chrome parity** (hover Queue halves, swipe chips, player soft-fold, sticky −2) as a bundle — promote one density pain at a time via `.scratch/shell-dogfood/issues/03`.
- **Complete `tunebag-core` Rust Device port** beyond the dogfood green slice (origin/`yt-dlp`, Catalog/Intents/Artist verbs, Explore seed, etc.) — green slice is [ADR-0014](adr/0014-rust-device-core-shell-host.md) / shell-dogfood 08; the rest is not the reliability track.
- **iOS App Store ship** — native-client ticket 14 scaffold/`ready-for-human` stub remains parked.
- **Retiring `tunebag serve` / companion as a development tool** — product UI is Shell; companion stays for hacking.

## Explicitly out of the first cut

- Custom blockchain / ledger productization beyond a signed append-only event log between paired devices.
- Server-hosted catalog as a required dependency (optional later peer / relay is fine; see cross-network meet above).
- Splitting DJ mixes into chapter tracks.
