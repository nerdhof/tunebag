Status: resolved

# Shell pending-first hub

`runPending` defaults `awaitRefresh: false`. `HubVerb.queue` on Catalog / Playlog / Intents Bring to front. Soft apply keeps Rate/Reject/Un-reject pending; clears Drop/Queue only when the entity left the snapshot. Hard apply clears section pending.

## Answer

Hub + controller wiring + `shell_view_hub_test` coverage. UI-ACTIONS rule 4 updated.

## Comments
