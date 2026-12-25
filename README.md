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

Supported ingest today includes SoundCloud and hearthis (Mixes), Bandcamp and YouTube / YouTube Music (Albums).

### Intent, Sequence, Assignment

An **Intent** is a listening plan:

- *what* — tag filter (OR), optional artist filter, platform filter, and a rating draw distribution (5★ … 1★ + unrated)
- *how much* — hours per device, with optional expiry

From an Intent, Tunebag builds a seeded **Sequence** (ordered releases) large enough for the biggest device budget. An **Assignment** maps each device’s hours onto a prefix of that sequence. Smaller budgets take the front of the same shared queue (2h phone ≡ first 2h of an 8h laptop plan).

### Cache (audio)

**Files** (audio bytes) are local only. The **Cache** fills assigned releases in urgency order: peer / USB first when available, then origin. On a **metered** link, fill caps at the current release + one ahead per intent (with a one-shot “Fill now” override). Catalog sync is never gated on metered mode.

### Devices and pairing

A **Device** has a stable identity (`device_id` + keypair). Network addresses are **Locators** — ephemeral hints, not trust. Trust comes from an ephemeral pairing session (PIN / QR, then mutual SAS confirm). After that, peers rediscover on the LAN via mDNS and prove key possession before syncing. Unpair revokes future trust; past catalog effects remain.

### Playlog

The packaged **Shell** centers on a **Playlog**: past (Played and Skipped), the mesh Current Release, and upcoming (the Focused Intent’s Sequence) — with rate, tag, reject, play / pause / resume, and drop-from-sequence on supported surfaces. Soft reject keeps a short undo-friendly window before files are purged everywhere. The Shell uses mesh **Focus intent** / **Play intent** (Event-log Focus, Current Release and Listening mode shared by paired Devices; see [`docs/adr/0017-mesh-listening-focus-and-current.md`](docs/adr/0017-mesh-listening-focus-and-current.md)). See [`docs/UI-ACTIONS.md`](docs/UI-ACTIONS.md) for Shell verb semantics.

Deeper vocabulary and rules live in [`CONTEXT.md`](CONTEXT.md); design decisions are recorded under [`docs/adr/`](docs/adr/).

## Getting started

**Listeners:** install the packaged **Flutter Shell** (macOS DMG, Linux/Windows packages, or Android APK). Build and smoke steps live in [`apps/shell/README.md`](apps/shell/README.md) (desktop) and [`apps/shell/android/README.md`](apps/shell/android/README.md) (Android). Producing listener-ready DMG/APK/installers from a checkout requires local `flutter create` for the target platform and install smoke on that OS—packaging contract tests here do not replace that verification. Each install uses one bag directory — `~/.tunebag/<name>/` on macOS/Linux (`%USERPROFILE%\.tunebag\<name>\` on Windows) — SQLite event bag, cache, covers, and device identity.

### Listen with the Shell

1. Open **Playlog** (default tab) — pick an Intent (**Focus intent**) to see its full Sequence, **Play intent**, Pause / Stop, Skip / Mark played, Previous on a past row, rate, tag, reject.
2. **Catalog** — ingest artists; browse releases; queue onto an Intent when needed.
3. **Intents** — define listening plans, device hours, sequence rebuild, and fill overrides.
4. **Peers** — offer PIN / QR, join, confirm SAS, sync catalog.
5. **Cache** — inspect fill progress and metered mode.

### First listening loop (Shell)

1. Add artists from **Catalog** (paste SoundCloud / hearthis / Bandcamp / YouTube artist URLs).
2. Open or edit an **Intent** — tags, artists, platforms, hours.
3. Watch the **Sequence** build and **Cache** fill for this device’s assignment.
4. Play from **Playlog**; rate, tag, reject, and skip there or on the now-playing chrome.

### Pair a second device (Shell)

On the second install (another machine or phone APK with its own bag name):

1. On one device → **Peers** → offer to pair (PIN / QR).
2. On the other → join with that offer, then confirm matching SAS codes on both.
3. Catalog appears on the new peer; its **Cache** fills for *its* assigned hours.

Same-LAN discovery is automatic; otherwise paste a Locator. There is no relay yet — cross-network meet is still local paste / USB territory.

### Develop / test

Device core is **`tunebag-core` (Rust)** only. The Python companion UI and Device package are removed.

```bash
git clone https://github.com/wabu/tunebag.git
cd tunebag
cargo test -p tunebag-core
# packaging contract checks (no Device Python package):
python3 -m pytest tests/test_*packaging_contract.py tests/test_native_shell_domain_docs.py
```

Shell build/smoke: [`apps/shell/README.md`](apps/shell/README.md). Origin downloads use yt-dlp from the Rust host (desktop PATH / Android staged runtime).

## Status

Tunebag started as a hackathon prototype and is evolving into a durable multi-device player. Expect sharp edges; APIs and wire names may still say `mix` where the domain term is Release. See [`docs/LATER.md`](docs/LATER.md) for planned work. Historical companion demo script: [`docs/archive/companion-DEMO.md`](docs/archive/companion-DEMO.md).
