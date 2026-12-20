Status: resolved

# 01 — Readable music layout + path index

Replace opaque `blobs/<uuid>` with `music_dir` tree + `bag_dir/music_index.json`. Sniff audio extensions on commit. Legacy `blobs/` remains readable until migrated.
