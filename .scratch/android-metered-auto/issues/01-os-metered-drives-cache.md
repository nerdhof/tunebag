# 01: OS metered drives Cache Metered (Android)

**What to build:** Drive Cache `setMetered` from Android `ConnectivityManager.isActiveNetworkMetered`. Keep the Cache Metered switch user-editable; the next network change re-asserts OS state. On metered→unmetered kick fill; on unmetered→metered abort in-flight origin downloads outside the current+next allowlist (back to pending).

**Blocked by:** None

**Status:** ready-for-human

## Acceptance

- [x] Android network change pushes OS metered into Device-core; Cache switch reflects it.
- [x] User can flip Metered between network changes; next OS edge overwrites.
- [x] Metered→unmetered triggers fill (deferred assignments become actionable).
- [x] Unmetered→metered aborts in-flight **origin** downloads outside current+next allowlist; those mixes show pending (not failed).
- [x] Peer copies, allowlisted mixes, and Fill now/all keep running under metered.
- [x] Peer-online FGS still keys off unmetered Wi‑Fi only (not inverted Cache Metered).

## Out of scope

macOS/iOS OS detection; read-only switch; persisting metered across process restarts; allowlist / Fill now/all policy changes.

## Comments

- Plan: network change re-asserts OS; between edges the switch stays editable. Detection uses `isActiveNetworkMetered`, separate from FGS `isUnmeteredWifi`.
- **2026-12-15 (agent):** Implemented — MainActivity default-network `onMetered`; coordinator mirrors to `setMetered`; Rust kick fill on unmetered + cancel non-essential origin (progress/yt-dlp kill); live metered reads in fill pass. Unit tests: coordinator + `unmetered_toggle_rekicks_fill` + cancelled-error policy.
- **2026-12-25 (agent):** Dogfood harden — yt-dlp cancel was dead (`--quiet`/`--no-progress` + stdout nulled); fixed with stdout progress + heartbeat cancel. Recheck live Metered before origin fallthrough after peers. Coordinator only commits `_lastOsMetered` after successful `setMetered` (retry on next poll). Tests: `ytdlp` cancel unit, `metered_abort` integration, coordinator fail-retry.
- **Manual smoke (Android):** (1) Start a SoundCloud/YouTube fill on Wi‑Fi. (2) Switch to cellular → non-allowlisted download stops within a few seconds; Cache shows pending (not failed). (3) Switch back to Wi‑Fi → fill resumes. (4) Confirm current + one ahead keep downloading under metered.
