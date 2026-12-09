# 09: Two-bag green proof + macOS default flip

**What to build:** Prove the full green loop on two desktop bags (Rust Shell ↔ Python Device), then flip the packaged macOS daily-driver default to Rust while keeping Python as an escape hatch.

**Blocked by:** 02, 05, 06, 07, 08

**Status:** resolved

- [x] Human (or documented scripted) smoke: fresh Rust bag → pair → Sync → peer fill → Playlog listen → annotate, with live Peers/Cache via notices — scripted: `tests/test_tunebag_core_two_bag_proof.py` (GUI pass below is still a human step)
- [x] Packaged macOS Shell defaults to Rust Device core after proof
- [x] Python backend remains selectable as desktop escape hatch
- [x] shell-dogfood 08 acceptance can be checked off; 01 unblocked for stickiness-on-Rust
- [x] Invoke matrix updated for anything still `NotImplemented` after the slice

## Answer

**Gist.** Ticket 09 landed: the two-bag green proof is scripted and passing, the packaged macOS default flips to Rust with Python kept as an escape hatch, and the invoke matrix is updated. **Resolved here means the scripted proof and the flip landed; the packaged Runner / DMG GUI pass is still a human gate** (checklist below; tracked on shell-dogfood 08, `ready-for-human`).

**SHAs.** Ticket tip `b386ea2`; integration merge `85524a6` (`merge: rust-core-green-slice ticket 09 two-bag proof macos flip`, `--no-ff` into `integrate/rust-core-green-slice`).

**Proof.** `tests/test_tunebag_core_two_bag_proof.py` runs one story on one bag, through the C ABI (`shell_driver`) against a live Python `DeviceAgent` on the real Peer HTTPS listener: fresh Rust bag (no seed) → pair (Rust guest) → Sync → peer fill of every Mix → Playlog listen (begin, playable path, playhead, Mark played) → annotate (Rate, Tag, Reject, Un-reject, Drop) → restart on the same bag. It asserts the section notices at each hop (`peers`, `pairing_session`, `intents`, `cache`, `player`, `playlog`, `mixes`) and that the Python Catalog converges on the Rust Shell's Events. Per-step depth stays in `test_tunebag_core_{fresh_bag,pairing,sync,cache_fill,listen,annotate}.py`.

**Flip.** macOS `DeviceCoreBackendSelection` (Swift, compiled by the contract test) resolves unset → Rust. `package_dmg_macos.sh` builds the release dylib, sets an `@rpath` install name, exports `TUNEBAG_CORE_LIB` (the podspec then links it and excludes the weak stubs), bundles it in `Contents/Frameworks/`, and fails the build if the Runner does not link it. An **unpackaged dev** build with no linked dylib logs `DEV FALLBACK` and runs Python; a **packaged** build (Info.plist `dev.tunebag.require_rust_core`, stamped by the script) never falls back and fails `start` loudly (review fix).

**Escape hatch.** `TUNEBAG_CORE_BACKEND=python` (packaged: `TUNEBAG_CORE_BACKEND=python open -a Tunebag`). The DMG still bundles CPython. Same on-disk bag; do not run both at once.

**Honesty after review.** `isMetered` answers `{metered:false, supported:false}` and `setMetered` stays `NotImplemented` (no silent "off"); the Python escape hatch now honours `originFetch`; Soft -> Hard Reject File deletes also run from `syncCatalog`, `requestFill`, `playlog` and every fill pass. Deferred (documented, not built): full mDNS advertise / browse, Peer play yield, preferred-Peer wait / Metered-aware fill order.

**Invoke matrix.** 17 names remain `NotImplemented` (Catalog browse, Intents tab/edit, Artists, Activity, Metered). Rows now say which Shell surface is affected; see `crates/tunebag-core/README.md`.

**Not proven by scripts (human, before trusting the DMG).** The Flutter platform tree (`macos/Runner`) is not checked in, so no `flutter build macos` / DMG ran here, and the real Runner link order, signing, audio decode, and UI were not exercised.

## Operator smoke checklist (human, packaged macOS Shell on Rust)

1. `./scripts/package_dmg_macos.sh`; the script must finish (it fails if the Runner does not link `libtunebag_core`). `otool -L Tunebag.app/Contents/MacOS/* | grep tunebag_core` shows `@rpath/libtunebag_core.dylib`; `Contents/Frameworks/libtunebag_core.dylib` exists.
2. Launch with a fresh data dir; Console shows no `DEV FALLBACK` line; `PlistBuddy -c "Print :dev.tunebag.require_rust_core" Tunebag.app/Contents/Info.plist` prints `true`.
3. Pair with a second Device (Python `tunebag serve` or a second Mac): Peers shows it without a manual refresh.
4. Sync; Cache fills from the Peer and the Cache page updates live.
5. Playlog: play, pause, seek, skip, Mark played; audio decodes.
6. Rate / Tag / Reject / Un-reject / Drop from Playlog; Peers see them after Sync.
7. Expected on Rust: Catalog, Intents and Activity tabs and the Metered switch show errors (the matrix `NotImplemented` rows); file any that block listening as a surgical dogfood issue.
8. Quit, relaunch: same Device, Peers and Cache. `TUNEBAG_CORE_BACKEND=python open -a Tunebag` opens the same bag on Python.
