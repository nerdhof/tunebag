# 03: Python intentsSnapshot coverage + devices

**What to build:** Mirror additive `coverage` and `devices` on Python `intent_row` / intents snapshot for bridge parity.

**Blocked by:** —

**Status:** resolved

- [x] `intent_row` (or snapshot wrapper) includes `coverage` from Catalog assignments + mix durations
- [x] Snapshot includes `devices: [{id, name}]` for Catalog devices
- [x] `tests/test_device_core_catalog_intents.py` covers the new keys

## Answer

Python `intents_snapshot` / `intent_row` now include `coverage` and `devices`; pytest asserts keys.
