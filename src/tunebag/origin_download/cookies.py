from __future__ import annotations

from dataclasses import dataclass
from typing import Any


@dataclass(frozen=True)
class YtdlpCookies:
    """Optional YouTube cookie escape hatch forwarded into YoutubeDL opts."""

    cookiefile: str | None = None
    cookiesfrombrowser: tuple[Any, ...] | None = None

    def __post_init__(self) -> None:
        if self.cookiefile and self.cookiesfrombrowser is not None:
            raise ValueError("set cookiefile or cookiesfrombrowser, not both")
        if not self.cookiefile and self.cookiesfrombrowser is None:
            raise ValueError("YtdlpCookies requires cookiefile or cookiesfrombrowser")

    @classmethod
    def from_cookiefile(cls, path: str) -> YtdlpCookies:
        return cls(cookiefile=path)

    @classmethod
    def from_browser(cls, spec: str) -> YtdlpCookies:
        """Parse yt-dlp --cookies-from-browser SPEC into the API tuple."""
        from yt_dlp import parse_options

        opts = parse_options(["--cookies-from-browser", spec]).ydl_opts
        value = opts.get("cookiesfrombrowser")
        if value is None:
            raise ValueError(f"invalid --cookies-from-browser spec: {spec!r}")
        return cls(cookiesfrombrowser=tuple(value))

    @property
    def configured(self) -> bool:
        return bool(self.cookiefile) or self.cookiesfrombrowser is not None


def apply_ytdlp_cookies(
    opts: dict[str, Any],
    cookies: YtdlpCookies | None,
    *,
    for_youtube: bool,
) -> None:
    """Merge cookie opts in-place for YouTube hosts only."""
    if not for_youtube or cookies is None:
        return
    if cookies.cookiefile:
        opts["cookiefile"] = cookies.cookiefile
    if cookies.cookiesfrombrowser is not None:
        opts["cookiesfrombrowser"] = cookies.cookiesfrombrowser