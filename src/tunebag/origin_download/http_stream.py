from __future__ import annotations

from collections.abc import Callable

import httpx

from tunebag.origin_download import http_client

ProgressCallback = Callable[[int, int | None], None]


def stream_url_to_bytes(
    stream_url: str,
    *,
    referer: str,
    on_progress: ProgressCallback | None = None,
    client: httpx.Client | None = None,
) -> bytes:
    """Download a progressive stream URL with optional Content-Length progress."""
    owns_client = client is None
    http = client or http_client.shared_http_client()
    try:
        headers = {"Referer": referer}
        with http.stream("GET", stream_url, headers=headers) as response:
            response.raise_for_status()
            total: int | None = None
            raw_len = response.headers.get("Content-Length")
            if raw_len is not None:
                try:
                    total = int(raw_len)
                except ValueError:
                    total = None
            chunks: list[bytes] = []
            downloaded = 0
            for chunk in response.iter_bytes():
                if not chunk:
                    continue
                chunks.append(chunk)
                downloaded += len(chunk)
                if on_progress is not None:
                    on_progress(downloaded, total)
        return b"".join(chunks)
    finally:
        if owns_client:
            http.close()