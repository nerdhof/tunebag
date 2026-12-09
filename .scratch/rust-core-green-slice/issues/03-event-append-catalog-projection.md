# 03: Event append + Catalog projection spine

**What to build:** Rust can append and ingest Events on the shared bag layout and project Catalog the same way Python does, so snapshot invokes reflect applied Events (signing, types, per-author seq unchanged).

**Blocked by:** 01

**Status:** ready-for-agent

- [ ] Local append + foreign ingest + replay rebuild Catalog on the durable bag
- [ ] Event types / signing / seq rules match Python Peer interop expectations
- [ ] After apply, Device core snapshot invokes (`intents`, peers-related, etc. as applicable) reflect projection state
- [ ] Bridge / golden tests cover append → snapshot update at the Device core API seam (not Rust internals)
