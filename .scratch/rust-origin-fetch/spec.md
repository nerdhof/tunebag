Status: resolved

# Rust Device core — origin fetch (full Python parity)

## Problem Statement

Rust `tunebag-core` packs from Peers only. On a full SKU (`origin_fetch` true) a lone Device never downloads assigned Releases; gaps stay `pending` forever and Metered / preferred-origin / Fill now stay inert. Python already does peer-first then origin (native HTTP + yt-dlp residual). Daily-driver Rust bags that need origin still fall back to `TUNEBAG_CORE_BACKEND=python`.

## Solution

Port Python Cache-fill **origin parity** into `tunebag-core`: preferred-origin wait, Metered gating, Fill now/all overrides, `setMetered`/`isMetered`, `OriginFetch` after peer miss (hearthis/Bandcamp native HTTP; YouTube/SoundCloud via `yt-dlp` CLI), progress/failure chrome, and peer/origin concurrency caps. Artists listing verbs stay out of scope.

## User Stories

1. As a listener on a full-SKU Rust bag with no Peer, I want assigned Releases to download from origin so packing works alone.
2. As a listener on a restricted SKU, I want origin never attempted even when Peers cannot supply.
3. As a listener with a preferred live Peer that does not yet hold bytes, I want to wait (pending) instead of dual-fetching from origin.
4. As a listener using Fill now / Fill all, I want origin allowed despite preferred-Peer wait and Metered limits.
5. As a listener on Metered, I want origin only for current + next Assignment mixes (unless override).
6. As a developer, I want yt-dlp residual as an external CLI (not Python embed), with cookies from existing Shell env.

## Implementation Decisions

- Tracker: this directory; tickets 01–07 in dependency order.
- Policy before I/O before packaging.
- `yt-dlp` subprocess; resolve `TUNEBAG_YTDLP` → adjacent binary → `PATH`.
- Out of scope: `artistsAdd` / `artistsRefresh` / Explore seed.

## Testing Decisions

- In-crate policy unit tests mirroring `tests/test_cache_fill_policy.py`.
- Origin download unit tests with mocked HTTP / fake yt-dlp.
- Existing peer fill interop tests stay green.

## Out of Scope

- Catalog browse / Intent edit / Artist verbs.
- Replacing yt-dlp for YouTube/SoundCloud.
- shell-dogfood ticket 13 human resolve (independent).

## Answer

Origin fetch / yt-dlp on Rust shipped (AGENTS.md). Python escape hatch retired via python-sunset.
