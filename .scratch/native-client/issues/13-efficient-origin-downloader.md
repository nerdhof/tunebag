# 13: Efficient origin downloader

**What to build:** Replace the yt-dlp-backed origin path under `origin_fetch` with a more efficient downloader behind the same capability, without changing Shell UI or Device core API call sites.

**Blocked by:** 12 (tunebag-core Rust)

**Status:** ready-for-agent

- [ ] Full SKU still origin-fetches assigned Releases when no Peer can supply
- [ ] Restricted SKU remains origin-off
- [ ] Shell and core API call sites unchanged
- [ ] Packaged binary no longer depends on embedding yt-dlp for the happy path (or documents residual use if any)
