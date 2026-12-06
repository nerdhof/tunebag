# 13: Efficient origin downloader

**What to build:** Replace the yt-dlp-backed origin path under `origin_fetch` with a more efficient downloader behind the same capability, without changing Shell UI or Device core API call sites.

**Blocked by:** 12 (tunebag-core Rust)

**Status:** resolved (native HTTP on hearthis/Bandcamp track fill; yt-dlp residual on YouTube/SoundCloud/listing)

- [x] Full SKU still origin-fetches assigned Releases when no Peer can supply
- [x] Restricted SKU remains origin-off
- [x] Shell and core API call sites unchanged
- [x] Packaged binary no longer depends on embedding yt-dlp for the happy path (or documents residual use if any) — **residual documented**; embed unchanged (YouTube/SoundCloud/listing)

## Answer

`origin_fetch` cache-fill routes through `src/tunebag/origin_download/` (`fetch_audio_bytes`): hearthis and Bandcamp **track** permalinks resolve to direct stream URLs and download via native HTTP (`resolvers`, `http_stream`). YouTube, SoundCloud, and URLs with no native resolver still use `ytdlp_backend` (logic extracted from former `ytdlp_fetch.py`). YouTube **listing** in `source/youtube.py` still uses YoutubeDL for ingest. `pyproject.toml` keeps `yt-dlp` until those paths move. Shell / Device core API call sites unchanged (`ytdlp_fetch` re-exports the seam).

**Proven in repo (pytest):** `tests/test_origin_download.py`, `tests/test_origin_download_residual.py` (YouTube/SoundCloud have no native resolver), `tests/test_ytdlp_fetch.py` (delegation preserved).

**Not verified in this integration (no live origin-fill AFK here):** end-to-end hearthis/Bandcamp fill on a real Device bag; packaged-binary size/embed without yt-dlp on non-residual platforms.

Tests: `tests/test_origin_download.py`, `tests/test_origin_download_residual.py`, `tests/test_ytdlp_fetch.py`.

- Ticket: `ticket/native-client-13-efficient-origin-downloader` @ `51d8d7c`
- Integrated on: `integrate/native-client` @ `a6335f5` (merge commit)