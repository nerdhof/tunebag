# 07: Seekable File at Cache fill (incl. Android MediaMuxer port)

**What to build:** Cache fill remuxes multi-sidx / non-progressive audio before committing a **File** (origin and peer). Remux failure or missing remux capability refuses commit—non-seekable bytes must not become a complete File. Android fill uses a MediaMuxer (or equivalent) adapter at fill time, not Shell decode.

**Blocked by:** None (can start immediately)

**Status:** resolved

- [x] Remux runs at fill commit for origin and peer; failure → fill error / retry, not silent non-seekable File
- [x] Android Device core fill path can remux without Shell `DecodePort.load`
- [x] New fills produce seekable Files without depending on play-time remux
- [x] Tests cover remux-required refuse and successful progressive commit

## Comments

Merged onto `integrate/deepen-listen-architecture` in `35d8004` (ticket commits `dd46f42`, `3e4987f`).

- Core: fill refuses to commit a File that needs remux when the remux fails or no remuxer exists (single file and album, origin and peer).
- Android: remux runs at fill through a `MediaMuxer` adapter (`ProgressiveMp4Muxer.kt`), called from Device core.
- Post-merge on macOS: `fill_seekable` 9/9 and core lib 116/116 pass. The merger did not compile or run the Android JNI/Kotlin path.
