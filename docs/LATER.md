# Tunebag — later / next steps

Show these at the end of the hackathon demo (also on `/about#planned`). Not in the build.

## Now (not later)

macOS listen + pack on **`tunebag-core` (Rust)** is sticky (shell-dogfood 01 + 08 done); Android full SKU host + peer smoke done (07 + 10); origin fetch resolved. Catalog Queue / Explore seed / `artistDelete` are **implemented** in core + Shell ([`AGENTS.md`](../AGENTS.md)) — **now** is human smoke / dogfood on those; multi-device pack smoke remains [shell-dogfood 02](../.scratch/shell-dogfood/issues/02-multi-device-pack-loop.md); Python Device sunset done ([`.scratch/python-sunset/`](../.scratch/python-sunset/spec.md)). Promote interaction-density or other LATER packing only when dogfood names it. Visual redesign, Artist/Catalog chrome, and iOS **App Store** ship stay below — not the main track. Restricted dogfood IPA on `v*` is unparked (ticket 14).

## Planned features

- **Bandcamp track-level UX** — soft Skip / resume bookmark / `[` seekbar markers are in ([`.scratch/shell-soft-skip/`](../.scratch/shell-soft-skip/)); later: per-track Reject / Played.
- **Richer tag filter UX** on intents (e.g. explicit multi-clause OR UI). Catalog already uses OR membership for Intent tags (`CONTEXT.md`); deletes wait until no remaining intent on that device wants the file.
- **Library import** from the laptop: match on-disk files to `~/.music-snd-downloaded.txt` (SoundCloud, hearthis.at, and Bandcamp ids), seed the laptop cache, mark archive ids with no remaining file as already seen. Artist refresh itself is hackathon issue 09 (re-list known artists; do not resurrect committed rejects or old deletes).
- **Profile import**: SoundCloud and hearthis.at follow lists.
- **Artist reposts** in addition to own uploads.
- **Search** across the local Catalog by tag, artist, title. Platform artist name search ships in Shell **Discover** (`artistsSearch`).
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
- **Shell interaction-density polish** — promote one density pain at a time via `.scratch/shell-dogfood/issues/03` (companion chrome parity is wontfix; companion removed).
- ~~**Explore seed / Catalog Queue / `artistDelete`**~~ — implemented in `tunebag-core` + Shell; human smoke / dogfood remains (see `AGENTS.md`). Green slice / origin done ([ADR-0014](adr/0014-rust-device-core-shell-host.md)).
- **iOS App Store / TestFlight store pipeline** — dogfood Restricted IPA on `v*` is unparked (ticket 14); App Store review/signing still later.
- ~~**Retiring `tunebag serve` / companion**~~ — done: companion UI removed; Python Device package sunset in [`.scratch/python-sunset/`](../.scratch/python-sunset/spec.md).

## Explicitly out of the first cut

- Custom blockchain / ledger productization beyond a signed append-only event log between paired devices.
- Server-hosted catalog as a required dependency (optional later peer / relay is fine; see cross-network meet above).
- Splitting DJ mixes into chapter tracks.
