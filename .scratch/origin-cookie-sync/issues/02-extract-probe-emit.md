# 02: Extract / probe / emit

**Blocked by:** 01

**Status:** resolved

- [x] Startup emit when `TUNEBAG_COOKIES*` set (browser dump must yield `youtube.com` rows)
- [x] Seed Netscape header on yt-dlp `--cookies` tempfile (empty file rejected)
- [x] Accept browser dump even when probe URL exits non-zero, if youtube.com rows present
- [x] Auth-challenge probe failure still suppresses emit; extractor flake does not
- [x] Post-success YT origin download emit
- [x] Dedup by hash; quiet fail on extract/auth miss
