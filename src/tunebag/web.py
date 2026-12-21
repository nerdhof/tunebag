"""HTTPS Peer listener FastAPI app (Event pull, File/cover, pairing, yield).

The cleartext companion UI listener (``create_ui_app`` / ``static/``) was removed
in the Python Device sunset; product UI is the Flutter Shell + Rust core.
"""

from __future__ import annotations

from collections.abc import Iterator
from typing import Any
from uuid import UUID

import httpx
from fastapi import FastAPI, HTTPException, Request
from fastapi.responses import FileResponse, Response, StreamingResponse
from pydantic import BaseModel, Field

from tunebag import __version__
from tunebag.agent import DeviceAgent
from tunebag.cover_cache import cover_media_type
from tunebag.domain import ReleaseKind
from tunebag.http_peer_bytes import TRACK_COUNT_HEADER
from tunebag.peer_mtls import require_trusted_peer_cert


class EventsPullBody(BaseModel):
    """Per-author seq watermarks for incremental Event log pull."""

    cursors: dict[str, int] = Field(default_factory=dict)
    # Optional batch cap (Peer clients loop while x-tunebag-truncated). Omitted = full delta.
    limit: int | None = Field(default=None, gt=0)


class PairJoinBody(BaseModel):
    """Host-facing join from a guest (PIN + signed transcript)."""

    session_id: str
    pin: str
    nonce: str
    signature: str
    payload: dict[str, Any]


class PairConfirmBody(BaseModel):
    """Guest Confirm to host (session_id + signature)."""

    session_id: str | None = None
    signature: str | None = None


class PairCancelBody(BaseModel):
    session_id: str | None = None


class ProveBody(BaseModel):
    nonce: str = Field(min_length=1)


def create_peer_app(agent: DeviceAgent) -> FastAPI:
    """HTTPS Peer listener routes (Event pull, File/cover HEAD/GET, pairing, yield).

    Event pull / sync / yield / File / cover routes require a trusted Peer mTLS
    client cert. Pairing / prove stay open for TOFU.
    """
    app = FastAPI(title="Tunebag Peer", version=__version__)
    app.state.agent = agent

    def _require_peer_meet(request: Request) -> str:
        return require_trusted_peer_cert(request, agent)

    @app.get("/api/health")
    def health() -> dict:
        return {
            "ok": True,
            "version": __version__,
            "device": agent.name,
            "device_id": str(agent.device_id),
            "listener": "peer",
        }

    @app.get("/api/pairing")
    def pairing() -> dict:
        """Public identity for discovery / TOFU (includes Device TLS cert)."""
        return agent.pairing_payload()

    @app.get("/api/events")
    def events(request: Request) -> StreamingResponse:
        """Full Event log as NDJSON (one Event JSON object per line)."""
        _require_peer_meet(request)

        def generate() -> Iterator[str]:
            for event in agent.iter_events():
                yield event.model_dump_json() + "\n"

        return StreamingResponse(generate(), media_type="application/x-ndjson")

    @app.post("/api/events/pull")
    def events_pull(request: Request, body: EventsPullBody) -> StreamingResponse:
        """Events after per-author cursors as NDJSON (mTLS Peer meet required).

        Optional ``limit`` caps the batch; ``x-tunebag-truncated: true`` when more
        remain so clients can loop (playhead-heavy bags).
        """
        _require_peer_meet(request)
        batch_limit = body.limit
        # Peek one past the limit so we know whether to set the truncated header.
        peek_limit = None if batch_limit is None else batch_limit + 1
        wires = list(
            agent.iter_event_wires_after_cursors(body.cursors, limit=peek_limit)
        )
        truncated = False
        if batch_limit is not None and len(wires) > batch_limit:
            truncated = True
            wires = wires[:batch_limit]

        def generate() -> Iterator[str]:
            for wire in wires:
                yield wire + "\n"

        headers = {"x-tunebag-truncated": "true"} if truncated else None
        return StreamingResponse(
            generate(),
            media_type="application/x-ndjson",
            headers=headers,
        )

    @app.post("/api/sync")
    def peer_sync(request: Request) -> dict:
        """Peer nudge: run catalog sync (no fill). Requires mTLS Peer meet."""
        _require_peer_meet(request)
        try:
            agent.sync(fill=False)
        except httpx.HTTPError as exc:
            raise HTTPException(status_code=502, detail=f"peer sync failed: {exc}") from exc
        agent.request_fill()
        return {
            "ok": True,
            "mixes": len(agent.mixes()),
            "peers": len(agent.peers()),
            "files": len(agent.files()),
            "fill_in_progress": agent.fill_in_progress,
        }

    @app.post("/api/fill")
    def peer_fill(request: Request) -> dict:
        """Fill nudge: resume Cache fill only. Requires mTLS Peer meet."""
        _require_peer_meet(request)
        agent.request_fill()
        return {
            "ok": True,
            "files": len(agent.files()),
            "mixes": len(agent.mixes()),
            "metered": agent.is_metered(),
            "fill_in_progress": agent.fill_in_progress,
        }

    @app.post("/api/prove")
    def prove(body: ProveBody) -> dict:
        """Challenge–response: sign a meet nonce with this Device's private key."""
        return {"signature": agent.prove_possession(body.nonce)}

    @app.get("/api/pair/session")
    def pair_session_status(include_pin: bool = False) -> dict:
        return agent.pairing_session_status(include_pin=include_pin)

    @app.post("/api/pair/session/join")
    def pair_session_join(body: PairJoinBody) -> dict:
        """Host endpoint: guest joins with PIN + signature."""
        try:
            return agent.receive_pair_join(body.model_dump())
        except ValueError as exc:
            raise HTTPException(status_code=400, detail=str(exc)) from exc

    @app.post("/api/pair/session/confirm")
    def pair_session_confirm(body: PairConfirmBody) -> dict:
        """Guest posts signed confirm to host."""
        try:
            return agent.receive_pair_confirm(
                {"session_id": body.session_id, "signature": body.signature}
            )
        except ValueError as exc:
            raise HTTPException(status_code=400, detail=str(exc)) from exc

    @app.post("/api/pair/session/cancel")
    def pair_session_cancel(body: PairCancelBody) -> dict:
        try:
            if body.session_id:
                return agent.receive_pair_cancel(body.session_id)
            raise ValueError("session_id required")
        except ValueError as exc:
            raise HTTPException(status_code=400, detail=str(exc)) from exc

    @app.post("/api/player/yield")
    def player_yield(request: Request) -> dict:
        """Peer takeover: pause only if this Device is currently playing."""
        _require_peer_meet(request)
        yielded = agent.yield_playback()
        return {
            "ok": True,
            "yielded": yielded,
            "playing": agent.is_playing(),
        }

    @app.head("/api/files/{mix_id}")
    def file_head(request: Request, mix_id: UUID) -> Response:
        """Completeness probe: 200 only for complete Mix or complete Album."""
        _require_peer_meet(request)
        mix = agent.catalog.mixes.get(mix_id)
        if mix is None or not agent._has_local_file(mix_id):
            raise HTTPException(status_code=404, detail="file not present")
        if mix.kind is ReleaseKind.ALBUM:
            return Response(
                status_code=200,
                headers={TRACK_COUNT_HEADER: str(len(mix.tracks))},
            )
        return Response(status_code=200)

    @app.get("/api/files/{mix_id}")
    def file_get(request: Request, mix_id: UUID) -> Response:
        """Mix blob bytes. Albums use ``/tracks/{index}`` (complete-only)."""
        _require_peer_meet(request)
        mix = agent.catalog.mixes.get(mix_id)
        if mix is None or mix.kind is ReleaseKind.ALBUM:
            raise HTTPException(status_code=404, detail="mix file not present")
        path = agent._blob_path(mix_id)
        if not path.is_file():
            raise HTTPException(status_code=404, detail="mix file not present")
        return FileResponse(path, media_type="application/octet-stream")

    @app.get("/api/files/{mix_id}/tracks/{index}")
    def file_album_track(request: Request, mix_id: UUID, index: int) -> Response:
        """One Album track when the Album is complete on this Device."""
        _require_peer_meet(request)
        mix = agent.catalog.mixes.get(mix_id)
        if (
            mix is None
            or mix.kind is not ReleaseKind.ALBUM
            or not agent._has_local_file(mix_id)
            or index < 0
            or index >= len(mix.tracks)
        ):
            raise HTTPException(status_code=404, detail="album track not present")
        path = agent._cache.album_track_path(mix, index)
        if not path.is_file():
            raise HTTPException(status_code=404, detail="album track not present")
        return FileResponse(path, media_type="application/octet-stream")

    @app.head("/api/covers/{mix_id}")
    def cover_head(request: Request, mix_id: UUID) -> Response:
        """Local cover presence probe (no origin fetch)."""
        _require_peer_meet(request)
        if not agent.has_local_cover(mix_id):
            raise HTTPException(status_code=404, detail="cover not present")
        return Response(status_code=200)

    @app.get("/api/covers/{mix_id}")
    def cover_get(request: Request, mix_id: UUID) -> Response:
        """Local cover bytes only (no origin fetch on behalf of peer)."""
        _require_peer_meet(request)
        data = agent.local_cover_bytes(mix_id)
        if data is None:
            raise HTTPException(status_code=404, detail="cover not present")
        return Response(content=data, media_type=cover_media_type(data))

    return app
