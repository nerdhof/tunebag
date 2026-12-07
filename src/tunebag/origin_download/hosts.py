from __future__ import annotations

from urllib.parse import urlparse

from tunebag.origin_download.cookies import YtdlpCookies


def permalink_referer(source_url: str) -> str:
    parsed = urlparse(source_url)
    if parsed.scheme and parsed.netloc:
        return f"{parsed.scheme}://{parsed.netloc}/"
    return "https://hearthis.at/"


def is_hearthis(source_url: str) -> bool:
    host = (urlparse(source_url).hostname or "").lower()
    return host == "hearthis.at" or host.endswith(".hearthis.at")


def is_bandcamp_track(source_url: str) -> bool:
    host = (urlparse(source_url).hostname or "").lower()
    if "bandcamp.com" not in host:
        return False
    return "/track/" in (urlparse(source_url).path or "").lower()


def is_youtube(source_url: str) -> bool:
    host = (urlparse(source_url).hostname or "").lower()
    return "youtube.com" in host or host == "youtu.be"


def youtube_auth_challenge(exc: BaseException) -> bool:
    """True when yt-dlp failed due to login / bot / cookie gates."""
    text = str(exc).lower()
    markers = (
        "sign in",
        "login required",
        "confirm you're not a bot",
        "confirm you’re not a bot",
        "cookies are needed",
        "use --cookies",
        "cookie file",
    )
    return any(marker in text for marker in markers)


def youtube_anonymous_blocked_error(
    source_url: str,
    exc: BaseException,
    *,
    cookies: YtdlpCookies | None = None,
) -> ValueError:
    """Actionable error when YouTube access is blocked by auth / bot gates."""
    if cookies is not None and cookies.configured:
        hint = "cookies were configured but YouTube still blocked access"
    else:
        hint = (
            "pass tunebag serve --cookies FILE or "
            "--cookies-from-browser BROWSER "
            "(Shell: TUNEBAG_COOKIES / TUNEBAG_COOKIES_FROM_BROWSER) "
            "when anonymous access is blocked"
        )
    return ValueError(
        f"YouTube blocked anonymous access for {source_url}; {hint}. "
        f"Original error: {exc}"
    )