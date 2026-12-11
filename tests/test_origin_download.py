"""Efficient origin download: native HTTP where possible, yt-dlp fallback."""

from __future__ import annotations

import json
from html import escape

import httpx
import pytest

from tunebag.origin_download import fetch_audio_bytes


def test_hearthis_fetch_uses_api_stream_without_ytdlp(monkeypatch: pytest.MonkeyPatch) -> None:
    def _boom(*args: object, **kwargs: object) -> None:
        raise AssertionError("yt-dlp should not run for hearthis when API resolves stream")

    monkeypatch.setattr("yt_dlp.YoutubeDL", _boom)

    def handler(request: httpx.Request) -> httpx.Response:
        if request.url.host == "api-v2.hearthis.at":
            return httpx.Response(
                200,
                json={
                    "stream_url": "https://hearthis.app/user/track/listen/?s=x",
                },
            )
        if "listen" in str(request.url):
            return httpx.Response(200, content=b"hearthis-mp3-bytes")
        return httpx.Response(404)

    transport = httpx.MockTransport(handler)
    client = httpx.Client(transport=transport)

    from tunebag.origin_download import http_client

    monkeypatch.setattr(http_client, "shared_http_client", lambda: client)

    data = fetch_audio_bytes("https://hearthis.at/user/track/")

    assert data == b"hearthis-mp3-bytes"


def test_bandcamp_track_fetch_parses_tralbum_stream(monkeypatch: pytest.MonkeyPatch) -> None:
    def _boom(*args: object, **kwargs: object) -> None:
        raise AssertionError("yt-dlp should not run for bandcamp track with stream file")

    monkeypatch.setattr("yt_dlp.YoutubeDL", _boom)

    tralbum = {
        "trackinfo": [
            {
                "file": {"mp3-128": "https://stream.bandcamp.com/mp3-128/track.mp3"},
            }
        ]
    }
    html = f'<div data-tralbum="{escape(json.dumps(tralbum), quote=True)}"></div>'

    def handler(request: httpx.Request) -> httpx.Response:
        url = str(request.url)
        if url.endswith("/track/one"):
            return httpx.Response(200, text=html)
        if "stream.bandcamp.com" in url:
            return httpx.Response(200, content=b"bandcamp-audio")
        return httpx.Response(404)

    transport = httpx.MockTransport(handler)
    client = httpx.Client(transport=transport)

    from tunebag.origin_download import http_client

    monkeypatch.setattr(http_client, "shared_http_client", lambda: client)

    data = fetch_audio_bytes("https://artist.bandcamp.com/track/one")

    assert data == b"bandcamp-audio"


def test_hearthis_http_progress_callback(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr("yt_dlp.YoutubeDL", lambda *a, **k: (_ for _ in ()).throw(AssertionError()))

    body = b"x" * 100

    def handler(request: httpx.Request) -> httpx.Response:
        if request.url.host == "api-v2.hearthis.at":
            return httpx.Response(200, json={"stream_url": "https://hearthis.app/u/t/listen/"})
        return httpx.Response(200, content=body, headers={"Content-Length": str(len(body))})

    transport = httpx.MockTransport(handler)
    client = httpx.Client(transport=transport)

    from tunebag.origin_download import http_client

    monkeypatch.setattr(http_client, "shared_http_client", lambda: client)

    progress: list[tuple[int, int | None]] = []

    def on_progress(downloaded: int, total: int | None) -> None:
        progress.append((downloaded, total))

    data = fetch_audio_bytes("https://hearthis.at/u/t/", on_progress=on_progress)

    assert data == body
    assert progress
    assert progress[-1][0] == len(body)
    assert progress[-1][1] == len(body)


def test_native_fetch_reuses_shared_client_across_downloads(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    """Regression: stream_url_to_bytes must not close the shared httpx client."""

    def _boom(*args: object, **kwargs: object) -> None:
        raise AssertionError("yt-dlp should not run")

    monkeypatch.setattr("yt_dlp.YoutubeDL", _boom)

    def handler(request: httpx.Request) -> httpx.Response:
        if request.url.host == "api-v2.hearthis.at":
            slug = request.url.path.strip("/").split("/")[-1]
            return httpx.Response(
                200,
                json={"stream_url": f"https://hearthis.app/listen/{slug}"},
            )
        if "listen" in str(request.url):
            return httpx.Response(200, content=f"audio-{request.url.path}".encode())
        return httpx.Response(404)

    transport = httpx.MockTransport(handler)
    client = httpx.Client(transport=transport)

    from tunebag.origin_download import http_client

    monkeypatch.setattr(http_client, "shared_http_client", lambda: client)

    first = fetch_audio_bytes("https://hearthis.at/user/track-a/")
    assert not client.is_closed
    second = fetch_audio_bytes("https://hearthis.at/user/track-b/")
    assert not client.is_closed
    assert first == b"audio-/listen/track-a"
    assert second == b"audio-/listen/track-b"