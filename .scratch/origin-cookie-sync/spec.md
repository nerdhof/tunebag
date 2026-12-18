Status: resolved

# Origin cookie pool via Event log

## Problem Statement

Full-SKU Android (and other Devices without browser cookie DBs) cannot use `TUNEBAG_COOKIES_FROM_BROWSER`. YouTube origin fills fail auth while a paired laptop already has working cookies. Peer fill alone does not help a lone phone packing YT.

## Solution

Replicate **proven Netscape YouTube cookie blobs** on the Event log as `origin_cookies_set` (content-hash keyed pool, cap 5). Emit on startup probe when local `TUNEBAG_COOKIES*` works, and after a successful YT origin download. Rust yt-dlp tries local env cookies first, then pool (newest author time). Python accepts the wire / projects the pool; emit/consume live in Rust first.

## User Stories

1. As a listener with a laptop that has working YT cookies, I want those cookies to Sync to my phone so the phone can origin-fetch YouTube.
2. As a Device, I want not to re-emit the same cookie blob (same hash).
3. As a listener viewing Activity, I want cookie payloads redacted (hash + kind only).

## Implementation Decisions

- Durable Event (personal mesh credentials accepted).
- Pool by content hash, cap 5, drop oldest by author time.
- Unpair does not wipe the pool.
- Restricted SKU still never origin-fetches; may store Events from Peers.
- Tracker tickets 01–04.

## Out of Scope

- Google Account / WebView login on Android.
- Encrypting payloads beyond Event signing.
- SoundCloud cookie kinds.
- Auto-bundling yt-dlp APK binary.

## Comments

- **2026-12-15 (human):** Cookie sync works and tested across Devices. Tracker closed.
