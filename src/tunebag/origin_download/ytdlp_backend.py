"""yt-dlp fallback when native stream URL resolution is unavailable.

Residual dependency: YouTube (and SoundCloud until a resolver exists) still
require yt-dlp for URL extraction. YouTube artist listing in ``source/youtube.py``
also uses YoutubeDL directly (ingest-only, not cache-fill happy path).
"""

from __future__ import annotations

import tempfile
from pathlib import Path
from typing import Any

from tunebag.origin_download.cookies import YtdlpCookies, apply_ytdlp_cookies
from tunebag.origin_download.hosts import (
    is_hearthis,
    is_youtube,
    permalink_referer,
    youtube_anonymous_blocked_error,
    youtube_auth_challenge,
)
from tunebag.origin_download.http_stream import ProgressCallback


def _is_forbidden(exc: BaseException) -> bool:
    text = str(exc).lower()
    return "403" in text or "forbidden" in text


def fetch_via_ytdlp(
    source_url: str,
    *,
    on_progress: ProgressCallback | None = None,
    cookies: YtdlpCookies | None = None,
) -> bytes:
    from yt_dlp import YoutubeDL
    from yt_dlp.utils import DownloadError

    def _hook(info: dict[str, Any]) -> None:
        if on_progress is None or info.get("status") != "downloading":
            return
        downloaded = int(info.get("downloaded_bytes") or 0)
        total = info.get("total_bytes")
        if total is None:
            total = info.get("total_bytes_estimate")
        total_int = int(total) if total is not None else None
        on_progress(downloaded, total_int)

    youtube = is_youtube(source_url)
    # Shell decode (AVFoundation) needs AAC/m4a; free WebM/Opus will not open.
    formats = [
        "bestaudio[ext=m4a]/bestaudio[acodec^=mp4a]/bestaudio/best"
        if youtube
        else "bestaudio/best"
    ]
    if is_hearthis(source_url):
        formats = [
            "bestaudio[url*=listen]/bestaudio/best",
            "bestaudio/best",
        ]

    last_error: BaseException | None = None
    with tempfile.TemporaryDirectory() as tmp:
        outtmpl = str(Path(tmp) / "audio.%(ext)s")
        for index, fmt in enumerate(formats):
            for leftover in Path(tmp).iterdir():
                if leftover.is_file():
                    leftover.unlink()
            opts: dict[str, Any] = {
                "quiet": True,
                "no_warnings": True,
                "noprogress": True,
                "format": fmt,
                "outtmpl": outtmpl,
                "noplaylist": True,
                "prefer_free_formats": not youtube,
                "http_headers": {"Referer": permalink_referer(source_url)},
            }
            if youtube:
                opts["remote_components"] = ["ejs:github"]
                apply_ytdlp_cookies(opts, cookies, for_youtube=True)
            if on_progress is not None:
                opts["progress_hooks"] = [_hook]
            try:
                with YoutubeDL(opts) as ydl:
                    ydl.download([source_url])
            except DownloadError as exc:
                last_error = exc
                if index + 1 < len(formats) and _is_forbidden(exc):
                    continue
                if youtube and youtube_auth_challenge(exc):
                    raise youtube_anonymous_blocked_error(
                        source_url, exc, cookies=cookies
                    ) from exc
                raise
            files = [p for p in Path(tmp).iterdir() if p.is_file()]
            if files:
                return files[0].read_bytes()
            last_error = ValueError(f"yt-dlp produced no audio for {source_url}")
            if index + 1 < len(formats):
                continue
            raise last_error
        if last_error is not None:
            raise last_error
        raise ValueError(f"yt-dlp produced no audio for {source_url}")