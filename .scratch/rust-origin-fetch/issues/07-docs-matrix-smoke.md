# 07: README matrix + dogfood smoke checklist

**What to build:** Document origin as implemented; acceptance checklist for dogfood.

**Blocked by:** 05, 06

**Status:** resolved

- [x] `crates/tunebag-core/README.md` invoke/capability matrix updated
- [x] AGENTS.md / LATER.md current-focus pointer to this tracker
- [x] Dogfood acceptance checklist below

## Dogfood acceptance

1. Full-SKU Rust bag, no peers: assigned hearthis/Bandcamp → native HTTP → cached; failures → `failed` + `cache_error`.
2. YouTube/SoundCloud with `yt-dlp` available → origin fill; missing binary / auth → clear error.
3. Restricted / `origin_fetch=false` → never origin; chrome `origin_unavailable`.
4. Two-bag: preferred live peer without bytes → pending wait; peer supply → no origin; Fill now forces origin.
5. Metered: only current+next (or Fill now/all); `setMetered` / `isMetered` work.
6. Peer-first unchanged when a live peer holds the release complete.
