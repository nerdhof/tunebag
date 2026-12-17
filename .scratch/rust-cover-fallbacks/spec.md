# Rust cover ensure parity

## Problem

Rust artist ingest downloaded covers with a single HTTP GET. Python `CoverCache` / `DeviceAgent.ensure_cover` retries YouTube thumb sizes, hearthis CDN rewrites, peer pull, `vi/{videoId}` extras, and hearthis page scrape. Many Release thumbs stayed missing on the Rust host after add/refresh.

## Outcome

Rust `CacheFill::ensure_cover` matches the Python order: local → live peer → primary URL → YouTube/hearthis rewrites → `vi` extras → hearthis page scrape. Artist add/refresh and `coverPath` use that path.

## Non-goals

- Catalog `cover_url` backfill via `MixAdded`
- Shell UI placeholder changes
