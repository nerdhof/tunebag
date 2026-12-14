# 04: yt-dlp subprocess residual + cookies

**What to build:** YouTube / SoundCloud (and unresolved URLs) via external `yt-dlp` CLI.

**Blocked by:** 03

**Status:** resolved

- [x] Resolve binary: `TUNEBAG_YTDLP` → adjacent → `PATH`
- [x] Format / referer / tempfile parity with Python `ytdlp_backend`
- [x] Cookies from `TUNEBAG_COOKIES` / `TUNEBAG_COOKIES_FROM_BROWSER`
- [x] YouTube auth-challenge / anonymous-blocked error shaping
