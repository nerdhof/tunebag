# Origin cookie pool Events (`origin_cookies_set`)

Full-SKU Devices without a browser cookie DB (notably Android) still need YouTube auth for residual yt-dlp origin fetch. We replicate **proven Netscape YouTube cookie blobs** on the Event log as `origin_cookies_set` (`hash`, `netscape`, `kind: youtube`), project a content-hash keyed `origin_cookie_pool` (cap 5, drop oldest by author time), and teach Rust yt-dlp to try local env cookies first then the pool. Emit on startup probe when `TUNEBAG_COOKIES` / `TUNEBAG_COOKIES_FROM_BROWSER` works, and after a successful YouTube origin download. Same hash is never re-emitted. Activity redacts `netscape`. Restricted SKUs keep `origin_fetch` off (may still store Events from Peers). Personal-mesh credential replication is accepted; payloads are Event-signed only (no extra encryption).

## Considered Options

- Peer-meet cookie pull only (not Event log) — rejected; would not survive restart or converge without a live Peer.
- Single LWW cookie blob — rejected; a pool lets Devices keep a few recently proven sets when one expires.
- Encrypt cookie payloads with a mesh key — deferred; pairing already bounds who can pull Events.

## Consequences

- Domain: **Origin cookies** are mesh-shared Catalog state via the Event log ([CONTEXT.md](../CONTEXT.md)); not File bytes.
- `PROJECTION_VERSION` bumps when `origin_cookie_pool` lands.
- Implementation tracker: `.scratch/origin-cookie-sync/`.
