# 02: OriginFetch seam + ensure_complete after peers

**What to build:** Inject optional origin after peer miss; progress and failure parity with Python.

**Blocked by:** 01

**Status:** resolved

- [x] Origin fetch after peer miss via `origin_download::fetch_audio_bytes`
- [x] Peer-first then origin in `ensure_complete`
- [x] Progress via existing download chrome; origin errors → `failed` + `cache_error`
- [x] `origin_fetch` false or policy deny → no origin (pending on miss)
