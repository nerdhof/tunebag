"""Origin audio download under the ``origin_fetch`` capability.

Native HTTP streaming is used for platforms where a direct stream URL is known
(hearthis, Bandcamp tracks). YouTube, SoundCloud, and unresolved URLs still use
the yt-dlp backend (see module doc on ``ytdlp_backend``).
"""

from __future__ import annotations

from collections.abc import Callable

from tunebag.origin_download.cookies import (
    YtdlpCookies,
    apply_ytdlp_cookies,
    ytdlp_cookies_from_specs,
)
from tunebag.origin_download.hosts import youtube_anonymous_blocked_error, youtube_auth_challenge
from tunebag.origin_download.http_stream import stream_url_to_bytes
from tunebag.origin_download.resolvers import resolve_native_stream_url
from tunebag.origin_download.ytdlp_backend import fetch_via_ytdlp

AudioFetcher = Callable[[str], bytes]
ProgressCallback = Callable[[int, int | None], None]

__all__ = [
    "AudioFetcher",
    "ProgressCallback",
    "YtdlpCookies",
    "apply_ytdlp_cookies",
    "fetch_audio_bytes",
    "youtube_anonymous_blocked_error",
    "youtube_auth_challenge",
    "ytdlp_cookies_from_specs",
]


def fetch_audio_bytes(
    source_url: str,
    *,
    fetcher: AudioFetcher | None = None,
    on_progress: ProgressCallback | None = None,
    cookies: YtdlpCookies | None = None,
) -> bytes:
    """Return audio bytes for a track permalink (SoundCloud, hearthis, Bandcamp, YouTube)."""
    if fetcher is not None:
        return fetcher(source_url)
    referer, stream_url = resolve_native_stream_url(source_url)
    if stream_url is not None:
        return stream_url_to_bytes(
            stream_url,
            referer=referer,
            on_progress=on_progress,
        )
    return fetch_via_ytdlp(source_url, on_progress=on_progress, cookies=cookies)