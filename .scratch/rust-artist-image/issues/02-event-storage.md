# 02: Persist artist image_url + local bytes

**What to build:** `image_url` on Artist; `artist_added` payload; new `artist_updated`; `artistCoverPath` / `has_image` on snapshot; ensure cover bytes under `covers/<artist_id>`.

**Blocked by:** 01

**Status:** resolved

- [x] Artist.image_url + projection apply
- [x] ArtistUpdated event (Rust + Python)
- [x] ensure + artistCoverPath invoke
- [x] artists_snapshot.has_image

## Comments
