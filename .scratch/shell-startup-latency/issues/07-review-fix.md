# 07: Review fix

**What to build:** Fix the review findings on `integrate/shell-startup-latency` before it merges on.

**Blocked by:** —

**Status:** resolved

## Answer

_Draft: ticket stays `claimed` until the merger resolves it._

## Review fix

1. `test_android_media_session_port_and_main_wiring` checks `production_media_session_port.dart` for the port selection, and `main.dart` only for calling it.
2. CONTEXT: **Play rule** and **File retention** removed; Soft Rejected, Discover and Soft Skip restored to their pre-`3a76309` wording. None of those claims holds in code (Soft Rejected: `playablePath` / `locate` do not check Rejected). `deepen-play-session/spec.md` now says so.
3. `PeersController.discovering` is true during the native browse **or** while the peers snapshot says core's pass is running, so "Scanning LAN…" stays until the `peers` notice. Background rediscovery now shows it too, and Refresh LAN is disabled meanwhile.
4. `syncTransfer` renamed to `peerOnline` (`PeersPage`, `PeersController`).
5. Spec Solution item 4 and the `04` testing line: legacy blob migrate is cold-ready, not warm.
6. `cache_fill.rs`: doc comment moved back to its test.
7. yt-dlp vs `requestFill` race: comment in `PhasedStart.kt` only.

### Verification

- New Flutter test for `discovering` failed before the change and passes after.
- `pytest tests`: 43 pass.
- `flutter test`: 10 fail, the same 10 names as on `4c33cb3` and on `3a76309~1`.
- `cargo test -p tunebag-core --no-fail-fast`: `annotate_notices` and `rejected_release_fills_up_before_the_verb_returns` fail here, on `4c33cb3` and on `3a76309~1`. The second passed in one full run and failed in the others.
- Not run: any device or desktop smoke, Android Kotlin tests.

### Left open

- **Host-lane stalls:** takeover and `syncCatalog` release FFI `SESSION` but still occupy the single host invoke lane while they wait on a Peer. Follow-up.
- **yt-dlp race:** not fixed (see `04` Answer).
- **Unrelated commits on the branch:** `2acd091` (Playlog upcoming) and `e192d36` (playhead tint) are not startup latency. Left in place.
- **Spec user story 3** still lists library prefs under cold-ready; CONTEXT says the Shell applies them after `start`.
