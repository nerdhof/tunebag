# 07: Shell UI process ~75GB while Python harness stays flat

**What to build:** Attribute Tunebag.app Memory (~75GB, tracks Cache) to Flutter/Dart vs embedded Python vs file-backed mappings; fix the owning layer.

**Blocked by:** —

**Status:** resolved

- [x] Python-only harness (`scripts/rss_spike_repro.py`) stays GREEN / low RSS on real bag — not sufficient to clear the Shell process
- [x] CoverImage: stop re-creating read futures every rebuild; decode at thumb `cacheWidth`/`cacheHeight`; refuse paths >5MB
- [x] HITL attribution: `scripts/watch_tunebag_rss.sh` + `scripts/tunebag_mem_attr.sh` (vmmap Dart / Python / blobs)
- [x] No ~75GB spike reproduced in dogfood after CoverImage + [06](06-rss-cache-sized-after-heap-unpin.md) peer-copy cap (2026-12-13 human: “seems solved”)
- [x] Attribution dump at spike not needed — acceptance met without tens-of-GB steady state

## Acceptance

Tunebag.app Activity Monitor Memory stays far below total Cache size (~51G blobs) during ordinary dogfood (browse Catalog, Playlog, play). A spike dump names the dominant vmmap bucket.

## Notes

Dogfood: harness RSS constant; **UI app ~75GB again**. Same process hosts Flutter + embedded CPython — Activity Monitor is not “UI only”. Covers on disk ≈565MB (max ~1.2MB); cannot alone explain 75GB unless audio blobs are mapped/read on the UI side or embed Python still balloons under UI-driven fill.

## Comments

- Cover path uses extensionless files → `Image.memory` after `readAsBytes` (cannot use `Image.file` type sniff). Prior StatelessWidget started a **new** disk read every rebuild.
- **2026-12-08 `mem-attr-20261208-203758-pid9811.txt`:** launch+14s baseline, **not** the 75GB event. `phys_footprint` **457 MB** (peak 711 MB). No `~/.tunebag/**/blobs` mappings. Dirty mostly `VM_ALLOCATE` ~285 MB + `MALLOC_SMALL` ~80 MB + IOSurface ~26 MB. Need a dump while Activity Monitor still shows tens of GB.
- **2026-12-13:** Ordinary dogfood no longer shows Cache-sized Memory in Tunebag.app; treat as closed unless spike returns (reopen with `mem-attr` at spike + last UI surface).
