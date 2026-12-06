# 13: Efficient origin downloader

**What to build:** Replace the yt-dlp-backed origin path under `origin_fetch` with a more efficient downloader behind the same capability, without changing Shell UI or Device core API call sites.

**Blocked by:** 12 (tunebag-core Rust)

**Status:** in progress (Python `origin_download` seam; yt-dlp residual documented)

- [x] Full SKU still origin-fetches assigned Releases when no Peer can supply
- [x] Restricted SKU remains origin-off
- [x] Shell and core API call sites unchanged
- [x] Packaged binary no longer depends on embedding yt-dlp for the happy path (or documents residual use if any) — **residual documented**; embed unchanged (YouTube/SoundCloud/listing)

**Residual yt-dlp:** hearthis + Bandcamp **track** fill uses native HTTP (`src/tunebag/origin_download/`). YouTube, SoundCloud, and unresolved URLs use `ytdlp_backend`. YouTube **listing** in `source/youtube.py` still uses YoutubeDL (ingest). `pyproject.toml` keeps `yt-dlp` until those paths move.