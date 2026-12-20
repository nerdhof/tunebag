Status: resolved

# 02 — Migrate + setMusicDir

Startup: move complete legacy `blobs/` into default `music_dir`. Verb `setMusicDir` relocates indexed files (rename same volume; copy+verify+delete cross-volume). Catalog artist/year changes refresh paths.
