# Tunebag

**Music packed for every device.**

Tunebag is an offline-first music player for people who listen across platforms and machines. You plan what you want to hear, for how long, and on which device — Tunebag keeps the shared catalog in sync and caches only the audio each device actually needs.

No central server. Paired devices exchange a signed event log over LAN (or a pasted locator). Audio stays local, fetched from peers when possible and from the origin otherwise.

<table>
  <tr>
    <td align="center" width="34%" valign="top" rowspan="2">
      <img src="docs/screenshots/playlog.jpg" alt="Tunebag Playlog on Android — past, current, and upcoming for the focused Intent" />
      <br /><sub>Playlog (Android)</sub>
    </td>
    <td align="center" width="66%" valign="top">
      <img src="docs/screenshots/intents.jpg" alt="Tunebag Intents on desktop — listening plans with device hours and overflow actions" />
      <br /><sub>Intents (desktop)</sub>
    </td>
  </tr>
  <tr>
    <td align="center" valign="top">
      <img src="docs/screenshots/cache.jpg" alt="Tunebag Cache on desktop — fill progress by Intent and metered mode" />
      <br /><sub>Cache (desktop)</sub>
    </td>
  </tr>
</table>

## Why

Listening often spans SoundCloud mixes, hearthis sets, Bandcamp albums, YouTube releases — and more than one device. Streaming assumes a good network; packing a bag for the train does not. Tunebag treats **hours on a device** as the unit of packing: the full catalog syncs everywhere; each machine only downloads what its plan requires.

## Concepts

### Catalog and Releases

The **Catalog** is fully replicated metadata on every paired device: artists, releases, tags, ratings, rejects, playheads, intents, sequences, and assignments. It is derived only from the **Event log** — a signed, append-only stream of changes. Same events ⇒ same catalog, independent of apply order (deterministic merge).

A **Release** is one listening item: either a **Mix** (single file, e.g. a DJ set) or an **Album** (ordered tracks). Played, skip, reject, rating, tags, and playhead attach to the Release as a whole.

Supported ingest today includes SoundCloud and hearthis (Mixes), Bandcamp and YouTube / YouTube Music (Albums). Full SKUs can also **Discover** artists by name search or paste URLs; restricted SKUs without `origin_fetch` rely on peers for Catalog growth.

### Intent, Sequence, Assignment

An **Intent** is a listening plan:

- *what* — tag filter (OR), optional artist filter, platform filter, and a rating draw distribution (5★ … 1★ + unrated)
- *how much* — **device hours** per device, with optional expiry

From an Intent, Tunebag builds a seeded **Sequence** (ordered releases) large enough for the biggest device budget. An **Assignment** maps each device’s hours onto a prefix of that sequence. Smaller budgets take the front of the same shared queue (2h phone ≡ first 2h of an 8h laptop plan).

A fresh bag seeds a default **Explore** Intent (8h local budget) so there is something to Focus before you create your own plans.

**Sequence fillup** (after Played, Skipped, Reject, Drop, Queue, artist delete, Intent edit) keeps the remaining upcoming order and appends draws only until device hours are covered — it does not reshuffle. **Regenerate sequence** is the explicit full rebuild with a new seed. **Drop** removes one upcoming Release from one Intent without Played / Skipped / Reject. **Queue** places a Release at the front or back of a matching Intent’s Sequence (UI: Catalog Queue popup; Intents “Bring to front”). Neither Drop nor Queue writes a durable exclusion/place Event; peers see the resulting Sequence / assignments. See [ADR-0009](docs/adr/0009-sequence-fillup-on-played-skipped.md), [ADR-0010](docs/adr/0010-sequence-drop.md), [ADR-0012](docs/adr/0012-sequence-queue.md).

### Cache (audio)

**Files** (audio bytes) are local only. The **Cache** fills assigned releases in urgency order: peer first when available, then **origin** (platform download via yt-dlp). USB file copy is a later transport. On a **metered** link, fill caps at the current release + one ahead per intent (with one-shot **Fill now** / **Fill all** overrides). Catalog sync is never gated on metered mode.

**Cache presence** Events (`release_cached` / `release_uncached`) advertise which Devices hold a complete Release so fill can prefer announced holders; File bytes still copy pull-style over Peer meet ([ADR-0015](docs/adr/0015-cache-presence-events.md)).

Desktop Cache fill remuxes with **ffmpeg** before committing a File so decode is seekable; install ffmpeg on `PATH` (or Homebrew’s usual locations). Android uses a MediaMuxer adapter. See [ADR-0018](docs/adr/0018-seekable-file-at-cache-fill.md).

**Origin cookies** (YouTube Netscape blobs) can be set from the Peers tab or launch-time `TUNEBAG_COOKIES*` and may replicate on the Event log for residual origin fetch ([ADR-0016](docs/adr/0016-origin-cookie-events.md)).

### Devices and pairing

A **Device** has a stable identity (`device_id` + keypair + Device TLS cert). Network addresses are **Locators** — ephemeral hints, not trust. Trust comes from an ephemeral pairing session (PIN / QR, then mutual SAS confirm). After that, peers rediscover on the LAN via mDNS and meet with **mTLS** pinned to the trusted Peer’s cert before syncing ([ADR-0011](docs/adr/0011-mtls-peer-meet-and-cache-file-share.md)). Unpair revokes future trust; past catalog effects remain.

### Playlog

The packaged **Shell** centers on a **Playlog**: past (Played and Skipped), the mesh Current Release, and upcoming (the Focused Intent’s Sequence) — with rate, tag, reject / Un-reject, play / pause / resume, and Drop on supported surfaces. **Reject** is confirm-click (no undo buffer); Soft / Hard Rejected is UI visibility only, and local File bytes wait ~5 minutes before Soft→Hard deletion ([ADR-0007](docs/adr/0007-reject-confirm-and-soft-window.md)). **Un-reject** clears Reject so the Release may re-enter Sequences ([ADR-0003](docs/adr/0003-unreject-clears-reject.md)).

The Shell uses mesh **Focus intent** / **Play intent** (Event-log Focused Intent, Current Release, and Listening mode shared by paired Devices; see [ADR-0017](docs/adr/0017-mesh-listening-focus-and-current.md)). When another Peer is listening, the Player bar offers takeover (**Play here**) and remote Pause / Skip / Mark played; Device core arms takeover from the peer’s Playhead ([ADR-0019](docs/adr/0019-takeover-playhead-in-core.md)). Verb labels and the surface matrix live in [`docs/UI-ACTIONS.md`](docs/UI-ACTIONS.md).

## Docs

| Doc | Role |
|-----|------|
| [`CONTEXT.md`](CONTEXT.md) | Domain glossary and boundaries |
| [`docs/UI-ACTIONS.md`](docs/UI-ACTIONS.md) | Shell surfaces, verbs, swipe map, reactivity |
| [`docs/adr/README.md`](docs/adr/README.md) | ADR index (0001–0019) |
| [`docs/LATER.md`](docs/LATER.md) | Planned / deferred work |
| [`docs/THIRD_PARTY.md`](docs/THIRD_PARTY.md) | Redistribution-relevant third-party notices (full Android) |
| [`docs/f-droid.md`](docs/f-droid.md) | F-Droid full-SKU build notes for maintainers |

## License

Tunebag is licensed under the **GNU GPL version 3 or later** — see [`LICENSE`](LICENSE).

Recent decisions worth reading with the Concepts above: [0015 cache presence](docs/adr/0015-cache-presence-events.md), [0016 origin cookies](docs/adr/0016-origin-cookie-events.md), [0017 mesh listening](docs/adr/0017-mesh-listening-focus-and-current.md), [0018 seekable File](docs/adr/0018-seekable-file-at-cache-fill.md), [0019 takeover playhead](docs/adr/0019-takeover-playhead-in-core.md).

## Getting started

**Listeners:** install the packaged **Flutter Shell** (macOS DMG, Linux/Windows packages, or Android APK). Build and smoke steps live in [`apps/shell/README.md`](apps/shell/README.md) (desktop) and [`apps/shell/android/README.md`](apps/shell/android/README.md) (Android). Producing listener-ready DMG/APK/installers from a checkout requires local `flutter create` for the target platform and install smoke on that OS—packaging contract tests here do not replace that verification.

Each install uses one **bag** directory — `~/.tunebag/<name>/` on macOS/Linux (`%USERPROFILE%\.tunebag\<name>\` on Windows) — for the SQLite event bag, TLS material, covers, and path index. Audio Files live under a configurable **`music_dir`** (default `…/<name>/music`). Desktop builds need **ffmpeg** and **yt-dlp** available for seekable Cache fill and origin download.

### Listen with the Shell

1. **Playlog** (default) — **Focus intent** to browse a Sequence, **Play intent**, Pause / Stop, Skip / Mark played, Previous on a past row, rate, tag, Reject / Un-reject, Drop on upcoming.
2. **Intents** — create / edit plans, device hours and coverage, Regenerate sequence, Fill now / Fill all, Drop / Bring to front on the shared sequence.
3. **Catalog** — paste artist URLs, Refresh, Delete artist, browse releases, Queue front/back onto an Intent, annotate.
4. **Discover** — search artists by name (full SKU / `origin_fetch`); Add into Catalog; paste URLs when available.
5. **Cache** — Metered toggle, Fill all, fill progress by Intent.
6. **Peers** — offer PIN / QR, join, confirm SAS, Sync catalog, rename device, music folder, Origin cookies.
7. **Activity** — read-only local agent work (fills, syncs).

Player bar: local transport and annotate; when a peer is listening, **Play here** (takeover) and remote Pause / Skip / Mark played. Full verb semantics: [`docs/UI-ACTIONS.md`](docs/UI-ACTIONS.md).

### First listening loop (Shell)

1. Add artists from **Catalog** (paste URLs) or **Discover** (name search on a full SKU).
2. Open or edit an **Intent** (or use seeded **Explore**) — tags, artists, platforms, hours.
3. Watch the **Sequence** build and **Cache** fill for this device’s assignment.
4. Play from **Playlog**; rate, tag, reject, and skip there or on the Player bar.

### Pair a second device (Shell)

On the second install (another machine or phone APK with its own bag name):

1. On one device → **Peers** → offer to pair (PIN / QR).
2. On the other → join with that offer, then confirm matching SAS codes on both.
3. Catalog appears on the new peer; its **Cache** fills for *its* assigned hours.

Same-LAN discovery is automatic; otherwise paste a Locator. There is no relay yet — cross-network meet is still local paste territory (USB copy remains later).

### Develop / test

Device core is **`tunebag-core` (Rust)** only. The Python companion UI and Device package are removed.

```bash
git clone https://github.com/wabu/tunebag.git
cd tunebag
cargo test -p tunebag-core
# packaging contract checks (no Device Python package):
python3 -m pytest tests/test_*packaging_contract.py tests/test_native_shell_domain_docs.py
```

Shell build/smoke: [`apps/shell/README.md`](apps/shell/README.md). Origin downloads use yt-dlp from the Rust host (desktop PATH / Android staged runtime). Desktop remux needs ffmpeg ([ADR-0018](docs/adr/0018-seekable-file-at-cache-fill.md)).

## Status

Tunebag started as a hackathon prototype and is evolving into a durable multi-device player. Expect sharp edges; APIs and wire names may still say `mix` where the domain term is Release. Catalog Queue, Explore seed, and artist delete are implemented in core + Shell (human smoke / dogfood remain). See [`docs/LATER.md`](docs/LATER.md) for planned work. Historical companion demo script: [`docs/archive/companion-DEMO.md`](docs/archive/companion-DEMO.md).
