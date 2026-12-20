Status: resolved

# Transport pending + load race

Optimistic play/pause chrome; `_loadAndPlay` latest-wanted slot; `decode.play` before coverPath / playerState metadata waits.

## Answer

Player `_playingOverride` + transport `awaitRefresh: false`. `_wantedLoad` drain loop; play before async metadata. Tests: rapid playMix + awaitRefresh false.

## Comments
