"""Document which platforms still require yt-dlp on the cache-fill path."""

from __future__ import annotations

import pytest

from tunebag.origin_download.resolvers import resolve_native_stream_url


@pytest.mark.parametrize(
    "url",
    [
        "https://www.youtube.com/watch?v=abcdefghijk",
        "https://music.youtube.com/watch?v=abcdefghijk",
        "https://soundcloud.com/dj-x/track",
    ],
)
def test_ytdlp_only_platforms_have_no_native_resolver(url: str) -> None:
    _referer, stream = resolve_native_stream_url(url)
    assert stream is None