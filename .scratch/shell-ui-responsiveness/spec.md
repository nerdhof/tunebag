Status: resolved

# Shell ↔ Rust-core action responsiveness

## Problem Statement

Shell taps (Skip, Mark played, Pause, Rate, Tag, Reject) often leave chrome waiting or non-interactive. The Dart isolate is fine; stalls come from the serial native host lane holding the Rust `SESSION` while multi-Event verbs rewrite the full catalog snapshot repeatedly, then from ShellViewHub awaiting heavy hard `mixes` refreshes before unlocking TagEditor / transport paint.

## Solution

Mirror the useful companion pattern: **pending / local chrome first**, then invoke, then confirmed section apply. On Rust, port Python `CatalogJournal.hold()` so multi-append verbs flush the disposable snapshot once. Skip no-op fillup drafts. Keep fillup + settle on the advance reply path (domain: `Advanced` names next Current). Fix `_loadAndPlay` silent drop and play-before-cover ordering. Move peer/cover network I/O off the invoke reply path; fix `playablePath` lock order.

## User Stories

1. As a listener, I want Skip / Mark played / Reject-and-continue to advance audio promptly, so that song change does not wait on mixes snapshot or cover fetch.
2. As a listener, I want Play / Pause chrome to flip immediately, so that transport feels local.
3. As a listener, I want Rate / Tag / Reject feedback without locking further annotate, so that the kit stays usable.
4. As a developer, I want one snapshot flush per outer journal hold, so that fillup does not rewrite a multi-MB blob per Event.
5. As a developer, I want fillup to omit no-op ASSIGNMENT_SET / SEQUENCE_BUILT, so that Events and peer traffic stay honest.
6. As a developer, I want syncCatalog / cover ensure not to block playback invokes on the host queue.

## Acceptance

- Skip / Mark played / Pause / Rate / Tag never leave UI non-interactive for the duration of a mixes hard pull.
- Audio starts without awaiting coverPath / mixes.
- Rapid Skip loads the latest Current (no silent `_loading` drop desync).
- Rust: N non-playhead appends under one `hold` → one `write_snapshot`.

## Out of scope

- Un-reject full rebuild product change; companion HTTP stack; Intent composer chrome; origin_cookie_pool snapshot shrink.
