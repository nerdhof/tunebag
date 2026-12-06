from __future__ import annotations

import httpx

_client: httpx.Client | None = None


def shared_http_client() -> httpx.Client:
    global _client
    if _client is None:
        _client = httpx.Client(timeout=120.0, follow_redirects=True)
    return _client