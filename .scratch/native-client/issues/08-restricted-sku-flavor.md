# 08: Restricted SKU flavor (`origin_fetch` off)

**What to build:** A store-safe build flavor of the same codebase with `origin_fetch` off. Peer fill and Catalog sync remain; UI explains empty bag when no Peer can supply. Not a second app with divergent features.

**Blocked by:** 07 (Android full SKU)

**Status:** done

- [x] Restricted flavor does not attempt origin download
- [x] Peer Cache fill and Catalog sync still succeed when a Peer can supply
- [x] Listener sees clear waiting-for-peer / origin-unavailable messaging when Cache cannot fill
- [x] Full and restricted share one codebase gated by capability, not forked product logic

**Ticket:** `ticket/native-client-08-restricted-sku-flavor`

**Proven in repo:** `bridge_start(..., origin_fetch=False)`; Android `restricted` Gradle flavor + manifest `dev.tunebag.origin_fetch`; Kotlin `PythonHostBridge` / plugin wiring; packaging contracts in `tests/test_android_packaging_contract.py`; capability + headline matrix in `tests/test_device_core_*`.
