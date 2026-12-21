"""Source listing DTOs and Upload → Catalog Release mapping."""

from __future__ import annotations

import re
from dataclasses import dataclass
from datetime import datetime, timezone
from uuid import UUID

from tunebag.domain import AlbumTrack, Mix, Platform, ReleaseKind

DEFAULT_MIN_DURATION_SECONDS = 20 * 60

_YEAR_RE = re.compile(r"^(\d{4})")
_YEAR_TOKEN_RE = re.compile(r"\b((?:19|20)\d{2})\b")
_YYYYMMDD_RE = re.compile(r"^(\d{4})\d{4}$")


@dataclass(frozen=True)
class Track:
    """One ordered track on an album-shaped upload listing."""

    platform_id: str
    title: str
    url: str
    duration_seconds: int
    size_bytes: int | None = None


@dataclass(frozen=True)
class Upload:
    platform: Platform
    platform_id: str
    title: str
    url: str
    duration_seconds: int
    size_bytes: int | None = None
    cover_url: str | None = None
    release_year: int | None = None
    tracks: tuple[Track, ...] = ()


@dataclass(frozen=True)
class ArtistListing:
    platform: Platform
    platform_id: str
    name: str
    url: str
    uploads: list[Upload]
    image_url: str | None = None


def release_from_upload(
    artist_id: UUID,
    upload: Upload,
    min_duration_seconds: int,
) -> Mix | None:
    """Build a Catalog Release from a source upload, or None if filtered out."""
    if upload.tracks:
        if len(upload.tracks) < 2:
            return None
        duration_seconds = sum(t.duration_seconds for t in upload.tracks)
        if duration_seconds < min_duration_seconds:
            return None
        sizes = [t.size_bytes for t in upload.tracks]
        size_bytes = sum(sizes) if all(s is not None for s in sizes) else None
        return Mix(
            artist_id=artist_id,
            platform=upload.platform,
            platform_id=upload.platform_id,
            title=upload.title,
            url=upload.url,
            duration_seconds=duration_seconds,
            size_bytes=size_bytes,
            cover_url=upload.cover_url,
            release_year=upload.release_year,
            kind=ReleaseKind.ALBUM,
            tracks=[
                AlbumTrack(
                    platform_id=t.platform_id,
                    title=t.title,
                    url=t.url,
                    duration_seconds=t.duration_seconds,
                    size_bytes=t.size_bytes,
                )
                for t in upload.tracks
            ],
        )
    if upload.duration_seconds < min_duration_seconds:
        return None
    return Mix(
        artist_id=artist_id,
        platform=upload.platform,
        platform_id=upload.platform_id,
        title=upload.title,
        url=upload.url,
        duration_seconds=upload.duration_seconds,
        size_bytes=upload.size_bytes,
        cover_url=upload.cover_url,
        release_year=upload.release_year,
        kind=ReleaseKind.MIX,
    )


def optional_size_bytes(raw: dict) -> int | None:
    for key in ("original_content_size", "filesize", "file_size", "size"):
        value = raw.get(key)
        if value is None:
            continue
        try:
            size = int(value)
        except (TypeError, ValueError):
            continue
        if size > 0:
            return size
    return None


def optional_release_year(*values: object) -> int | None:
    """Parse a calendar year from ISO, unix, or YYYYMMDD-like platform fields."""
    for value in values:
        year = _release_year_from_value(value)
        if year is not None:
            return year
    return None


def _release_year_from_value(value: object) -> int | None:
    if value is None or isinstance(value, bool):
        return None
    if isinstance(value, datetime):
        return _valid_year(value.year)
    if isinstance(value, (int, float)):
        number = int(value)
        if 1000 <= number <= 9999:
            return number
        # Unix seconds / milliseconds.
        if number >= 1_000_000_000_000:
            number //= 1000
        if number >= 1_000_000_000:
            try:
                return _valid_year(
                    datetime.fromtimestamp(number, tz=timezone.utc).year
                )
            except (OverflowError, OSError, ValueError):
                return None
        return None
    if isinstance(value, str):
        text = value.strip()
        if not text:
            return None
        yyyymmdd = _YYYYMMDD_RE.match(text)
        if yyyymmdd:
            return _valid_year(int(yyyymmdd.group(1)))
        year_match = _YEAR_RE.match(text)
        if year_match:
            return _valid_year(int(year_match.group(1)))
        try:
            return _valid_year(datetime.fromisoformat(text.replace("Z", "+00:00")).year)
        except ValueError:
            pass
        # Bandcamp-style "15 Jun 2016 00:00:00 GMT" and similar.
        token = _YEAR_TOKEN_RE.search(text)
        if token:
            return _valid_year(int(token.group(1)))
        return None
    return None


def _valid_year(year: int) -> int | None:
    if 1000 <= year <= 9999:
        return year
    return None
