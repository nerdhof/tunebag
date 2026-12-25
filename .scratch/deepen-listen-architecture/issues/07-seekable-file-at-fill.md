# 07: Seekable File at Cache fill (incl. Android MediaMuxer port)

**What to build:** Cache fill remuxes multi-sidx / non-progressive audio before committing a **File** (origin and peer). Remux failure or missing remux capability refuses commit—non-seekable bytes must not become a complete File. Android fill uses a MediaMuxer (or equivalent) adapter at fill time, not Shell decode.

**Blocked by:** None (can start immediately)

**Status:** ready-for-agent

- [ ] Remux runs at fill commit for origin and peer; failure → fill error / retry, not silent non-seekable File
- [ ] Android Device core fill path can remux without Shell `DecodePort.load`
- [ ] New fills produce seekable Files without depending on play-time remux
- [ ] Tests cover remux-required refuse and successful progressive commit
