"""Compatibility exports for origin audio download (see ``origin_download``)."""

from __future__ import annotations

from tunebag.origin_download import (
    AudioFetcher,
    ProgressCallback,
    YtdlpCookies,
    apply_ytdlp_cookies,
    fetch_audio_bytes,
    youtube_anonymous_blocked_error,
    youtube_auth_challenge,
    ytdlp_cookies_from_specs,
)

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