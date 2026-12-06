from __future__ import annotations

import json
import re
from html import unescape
from urllib.parse import urlparse

from tunebag.origin_download import http_client
from tunebag.origin_download.hosts import is_bandcamp_track, is_hearthis, permalink_referer


def resolve_native_stream_url(source_url: str) -> tuple[str, str | None]:
    """Return (referer, direct_stream_url) when a native resolver applies."""
    referer = permalink_referer(source_url)
    if is_hearthis(source_url):
        stream = _resolve_hearthis_stream(source_url)
        if stream is not None:
            return referer, stream
    if is_bandcamp_track(source_url):
        stream = _resolve_bandcamp_track_stream(source_url)
        if stream is not None:
            return referer, stream
    return referer, None


def _resolve_hearthis_stream(source_url: str) -> str | None:
    path = urlparse(source_url).path.strip("/")
    parts = path.split("/")
    if len(parts) < 2:
        return None
    username, slug = parts[0], parts[1]
    api_url = f"https://api-v2.hearthis.at/{username}/{slug}/"
    response = http_client.shared_http_client().get(api_url)
    if response.status_code != 200:
        return None
    data = response.json()
    if not isinstance(data, dict):
        return None
    stream_url = data.get("stream_url")
    if isinstance(stream_url, str) and stream_url.startswith("http"):
        return stream_url
    return None


def _resolve_bandcamp_track_stream(source_url: str) -> str | None:
    response = http_client.shared_http_client().get(source_url)
    if response.status_code != 200:
        return None
    tralbum = _parse_data_attr(response.text, "data-tralbum")
    if not isinstance(tralbum, dict):
        return None
    trackinfo = tralbum.get("trackinfo")
    if not isinstance(trackinfo, list) or not trackinfo:
        return None
    first = trackinfo[0]
    if not isinstance(first, dict):
        return None
    file_info = first.get("file")
    if not isinstance(file_info, dict) or not file_info:
        return None
    # Prefer higher-quality keys when multiple anonymous streams exist.
    for key in sorted(file_info.keys(), reverse=True):
        url = file_info.get(key)
        if isinstance(url, str) and url.startswith("http"):
            return url
    return None


def _parse_data_attr(html: str, attr: str) -> object | None:
    match = re.search(rf'{attr}="([^"]*)"', html)
    if not match:
        return None
    try:
        return json.loads(unescape(match.group(1)))
    except json.JSONDecodeError:
        return None