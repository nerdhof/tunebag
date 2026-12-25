# Deepen listen architecture

Architecture deepening from the 2026-12-25 review + grilling. Goal: deep modules for Sequence commit / Catalog maintenance, Soft Skip, Playlog listen verbs, and seekable **File** at Cache fill.

## Locked decisions

- **SequenceCommitter** owns Drop, Queue, commit spine, deferred Sequence fillup. Queue refuses mesh **Current Release**.
- **Catalog maintenance** owns reason→rebuild/fillup and the advance→fillup kick after Playback settles. Cache fill keeps fill pass + `request_fill` only.
- **Soft Skip** stays Shell (ADR-0013); sticky **Skipped** stays Device core. SoftSkipPolicy owns target, arm, chrome, and 10s playhead-flush suppression.
- **ListenAction** (Shell) maps Focus / Skip-to / Play intent / resume / Previous onto existing core verbs; drop Focus optimistic empty wipe.
- **retained_previous** (or cushion target) on `playerState` so ◀ does not re-pull Playlog.
- **File** in Cache is progressive/seekable after fill; remux at fill only; remux failure refuses commit; Android fill uses MediaMuxer port; Shell drops play-time remux and sidecars.
- Legacy Cache: manual migrator, then delete the tool. ADR when seekable product path lands.
- Glossary: **Soft Skip** and seekable **File** already noted in `CONTEXT.md`.

## Slice order

See `issues/`. Frontier: 01, 04, 05, 07. Chain 01→02→03; 05→06; 07→08→09; 04 parallel.

**Orchestration status:** tickets 01–09 all resolved on `integrate/deepen-listen-architecture` (ticket 03 merged as `234006e`). Release gates closed for dogfood migrator, Finder Mac yt-dlp/ffmpeg, and Android MediaMuxer fill (2026-12-25). Flaky previous_restore/peer_yield (`mix has no local file`) resolved in issue 10 (sticky past keeps File bytes until `past_cleared`).
