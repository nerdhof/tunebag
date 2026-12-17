# 01: Cover ensure parity

**What to build:** Port Python CoverCache fallbacks + peer-first ensure into tunebag-core; wire artist ingest and coverPath.

**Status:** resolved

## Comments

## Answer

- `cover_fetch.rs`: YouTube/hearthis URL rewrites, page scrape, default fetcher (403 Origin retry), `fetch_with_fallbacks`.
- `CacheFill::ensure_cover` / `ensure_covers`: local → peer → origin fallbacks + YouTube `vi` extras; `coverPath` ensures first.
- Artist add/refresh calls `fill.ensure_covers`; removed single-GET helpers from `artists.rs`.
- Proof: `cargo test -p tunebag-core cover` and `artists` green.
