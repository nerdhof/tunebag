# 03: Resolve image_url on add/refresh

**What to build:** After uploads apply, set Artist.image_url from listing avatar else latest mix cover_url; emit artist_updated when changed; refetch bytes.

**Blocked by:** 02

**Status:** resolved

- [x] Resolve helper (platform URL else latest cover_url)
- [x] Hook add + refresh paths
- [x] Tests for URL change / no-op

## Comments
