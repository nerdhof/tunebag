Status: resolved

# Release FFI SESSION during takeover / peer RPC

Mirror `syncCatalog`: peer player RPCs and takeover verbs (`beginTransport` / `playIntent` / `resumeListening`) drop SESSION across HTTP, re-acquire for commit.

## Answer

`invoke::{peer_rpc_*,takeover_*}` helpers; `ffi::invoke_*_releasing_session`. In-process `session.invoke` still uses `with_takeover` (tests).

## Comments
