# 07: Android full SKU + MediaSession / Bluetooth

**What to build:** An Android Flutter Shell (sideload / open-store full SKU) that is a full Device: MediaSession notification, lock screen, and Bluetooth headset controls; origin fetch on; same Device core API and bag layout as macOS.

**Blocked by:** 06 (macOS DMG full SKU)

**Status:** ready-for-agent

- [x] Installable Android build runs as a Device with identity, Catalog, Cache, and Peer meet via core — **scaffold + channel parity; Chaquopy embed required for on-device core**
- [x] Bluetooth / lock-screen / notification controls play, pause, skip, and previous with Tunebag semantics — **`audio_service` port + manifest; manual BT smoke pending embed**
- [x] Screen-off playback works via a media foreground service — **manifest + `AudioServiceConfig`; manual smoke pending embed**
- [x] `origin_fetch` is on for this flavor; Peer fill still preferred when available — **default host + `capabilities` contract test**
