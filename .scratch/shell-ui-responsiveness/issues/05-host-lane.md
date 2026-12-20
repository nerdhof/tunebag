Status: resolved

# Host lane: syncCatalog / cover / playablePath

Move network I/O off SESSION+hostQueue reply path; fix playablePath Journal→Playback lock order.

## Answer

FFI releases SESSION during `syncCatalog` peer HTTP. `coverPath` returns local or null and ensures on a background thread. `playablePath` reads `now` before Playback lock.

## Comments
