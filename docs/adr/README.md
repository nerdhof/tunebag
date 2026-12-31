# Architecture decision records

Short decisions that shape Tunebag. Domain nouns: root [`CONTEXT.md`](../../CONTEXT.md). Shell verbs: [`docs/UI-ACTIONS.md`](../UI-ACTIONS.md).

| ADR | Title | Decision (one line) | Status |
|-----|-------|---------------------|--------|
| [0001](0001-event-log-durable-source-of-truth.md) | Event log is durable Catalog source of truth | Persist a signed append-only Event log and rebuild Catalog by replay | Accepted |
| [0002](0002-identity-locator-and-lan-meet.md) | Identity vs Locator, key proof, and LAN meet | Identity is `device_id` + keypair; Locators are ephemeral hints | Partially superseded (key proof → mTLS in 0011) |
| [0003](0003-unreject-clears-reject.md) | Un-reject clears Reject | Reject / Un-reject are last-write-wins by author time | Accepted |
| [0004](0004-secure-pairing-session.md) | Secure pairing via ephemeral session, PIN, dual SAS | Trust only from a short-lived PIN/QR session with mutual SAS confirm | Accepted (re-meet wording → 0011) |
| [0005](0005-release-mix-album.md) | Release umbrella: Mix and Album | Catalog items are Releases (Mix or Album) | Accepted |
| [0006](0006-per-tag-add-remove.md) | Per-tag add/remove replaces full-list tag LWW | Tags merge per `(mix_id, tag)` | Accepted |
| [0007](0007-reject-confirm-and-soft-window.md) | Reject confirm-click and 5-minute soft window | Confirm-click Reject; Soft/Hard is UI visibility; bytes wait 5 min | Accepted |
| [0008](0008-sqlite-durable-bag-and-incremental-pull.md) | SQLite durable bag, disposable snapshot, incremental pull | One `tunebag.sqlite`; Catalog snapshot disposable; pull by per-author seq | Accepted |
| [0009](0009-sequence-fillup-on-played-skipped.md) | Sequence fillup on Played, Skipped, Reject | Retire Release, keep queued order, append only to meet budget | Accepted |
| [0010](0010-sequence-drop.md) | Sequence Drop | Trim one upcoming Release + fillup; no durable Drop Event | Accepted |
| [0011](0011-mtls-peer-meet-and-cache-file-share.md) | mTLS Peer meet and Cache file share | Peer meet is mTLS with cert pin; Files pull-style | Accepted (UI listener split superseded by 0013/0014) |
| [0012](0012-sequence-queue.md) | Sequence Queue | Place a Release at front or back; no durable Queue Event | Accepted |
| [0013](0013-flutter-shell-packaging.md) | Flutter Shell packaging and Device core API | Packaged Shell hosts core in-process; dual SKU via `origin_fetch` | Accepted |
| [0014](0014-rust-device-core-shell-host.md) | Rust `tunebag-core` as Shell Device core host | Rust is the only core host; Python Device embed removed | Accepted |
| [0015](0015-cache-presence-events.md) | Cache presence Events | `release_cached` / `release_uncached` prefer announced holders | Accepted |
| [0016](0016-origin-cookie-events.md) | Origin cookie pool Events | Replicate proven YouTube cookie blobs (capped pool) | Accepted |
| [0017](0017-mesh-listening-focus-and-current.md) | Mesh Focused Intent, Current Release, Listening mode | Focus, Current, and mode are mesh-wide Event-log state | Accepted |
| [0018](0018-seekable-file-at-cache-fill.md) | Seekable File at Cache fill | Remux before commit; Shell never remuxes at play time | Accepted |
| [0019](0019-takeover-playhead-in-core.md) | Takeover Playhead is Device-core policy | Core arms takeover from the listening Peer’s Playhead | Accepted |
| [0020](0020-soft-skip-target-in-core.md) | Device core owns the Soft Skip target | Core picks where Soft Skip seeks; Shell seeks and owns the arm window | Accepted |
