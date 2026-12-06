# 06: macOS DMG full SKU

**What to build:** A drag-install macOS app (DMG/`.app`) that is the first shippable vertical slice: Player + Playlog + Peers + Cache, full `origin_fetch`, existing bag continuity—without requiring a separate Python/browser workflow for everyday use.

**Blocked by:** 04 (macOS play loop), 05 (macOS Peers + Cache)

**Status:** ready-for-agent

- [ ] Fresh machine can install from DMG and run the Shell without manual `pip`/`serve`
- [ ] Full origin capability is on; lone Device can fill Cache from origin when needed
- [ ] Opening the app reuses `~/.tunebag/<name>/` state when present
- [ ] Vertical slice behaviors from 04 and 05 work in the packaged build
