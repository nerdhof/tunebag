# Cache presence Events (`release_cached` / `release_uncached`)

Assigned File **bytes** stay pull-only over Peer meet ([ADR-0011](0011-mtls-peer-meet-and-cache-file-share.md)). Peers still needed a way to learn **who holds a complete Release** without HEADing every live Peer on every fill pass, and restricted SKUs (no origin) needed a kick as soon as a Peer finished caching. We add signed Catalog Events `release_cached` / `release_uncached` (`mix_id`; author Device is the holder), project a LWW `cache_holders` index, and teach Rust Cache fill to try announced live holders first (by device priority) then fall back to probing other live Peers. HEAD before GET remains truth for stale announces. Emit and fill consume live in `tunebag-core` only ([ADR-0014](0014-rust-device-core-shell-host.md); the Python Device embed is removed).

## Considered Options

- Bulk inventory HTTP on the Peer listener — rejected for this pass; Event log already syncs Catalog and avoids a second inventory channel.
- Holders-only (never probe non-announced Peers) — rejected; stale announces / pre-feature bags would strand fills.
- Side-channel nudge with mix ids (not Event log) — rejected; presence would not survive restart or converge across Peers.

## Consequences

- Domain: File **bytes** remain local-only; **presence** replicates via the Event log ([CONTEXT.md](../CONTEXT.md)).
- `PROJECTION_VERSION` bumps when `cache_holders` lands.
- Implementation tracker: `.scratch/cache-presence-events/`.
