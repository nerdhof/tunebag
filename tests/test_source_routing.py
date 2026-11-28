"""CompositeSource host dispatch — no network."""

from __future__ import annotations

import pytest

from tunebag.domain import Platform
from tunebag.source import ArtistListing, CompositeSource, Upload


class _Stub:
    def __init__(self, name: str) -> None:
        self.name = name
        self.listed: list[str] = []
        self.fetched: list[str] = []

    def list_uploads(self, artist_url: str) -> ArtistListing:
        self.listed.append(artist_url)
        return ArtistListing(
            platform=Platform.OTHER,
            platform_id=self.name,
            name=self.name,
            url=artist_url,
            uploads=[
                Upload(
                    platform=Platform.OTHER,
                    platform_id="1",
                    title="t",
                    url=artist_url + "/t",
                    duration_seconds=3600,
                )
            ],
        )

    def fetch_bytes(self, source_url: str, *, on_progress=None) -> bytes:
        self.fetched.append(source_url)
        if on_progress is not None:
            on_progress(len(b"x"), len(b"x"))
        return b"x"


def test_composite_routes_soundcloud_and_hearthis() -> None:
    sc = _Stub("sc")
    ht = _Stub("ht")
    source = CompositeSource(soundcloud=sc, hearthis=ht)

    source.list_uploads("https://soundcloud.com/dj-x")
    source.list_uploads("https://www.hearthis.at/dj-y/")
    source.fetch_bytes("https://soundcloud.com/dj-x/track")
    source.fetch_bytes("https://hearthis.at/dj-y/track/")

    assert sc.listed == ["https://soundcloud.com/dj-x"]
    assert ht.listed == ["https://www.hearthis.at/dj-y/"]
    assert sc.fetched == ["https://soundcloud.com/dj-x/track"]
    assert ht.fetched == ["https://hearthis.at/dj-y/track/"]


def test_composite_routes_bandcamp_artist_hosts() -> None:
    sc = _Stub("sc")
    ht = _Stub("ht")
    bc = _Stub("bc")
    source = CompositeSource(soundcloud=sc, hearthis=ht, bandcamp=bc)

    source.list_uploads("https://chrishuelsbeck.bandcamp.com/music")
    source.list_uploads("https://chrishuelsbeck.bandcamp.com")
    source.fetch_bytes("https://chrishuelsbeck.bandcamp.com/track/scores")

    assert bc.listed == [
        "https://chrishuelsbeck.bandcamp.com/music",
        "https://chrishuelsbeck.bandcamp.com",
    ]
    assert bc.fetched == ["https://chrishuelsbeck.bandcamp.com/track/scores"]
    assert sc.listed == []
    assert ht.listed == []


def test_composite_routes_youtube_hosts() -> None:
    sc = _Stub("sc")
    ht = _Stub("ht")
    bc = _Stub("bc")
    yt = _Stub("yt")
    source = CompositeSource(soundcloud=sc, hearthis=ht, bandcamp=bc, youtube=yt)

    source.list_uploads("https://www.youtube.com/@TOOLmusic")
    source.list_uploads("https://music.youtube.com/@TOOLmusic")
    source.fetch_bytes("https://www.youtube.com/watch?v=abc123")
    source.fetch_bytes("https://music.youtube.com/watch?v=def456")

    assert yt.listed == [
        "https://www.youtube.com/@TOOLmusic",
        "https://music.youtube.com/@TOOLmusic",
    ]
    assert yt.fetched == [
        "https://www.youtube.com/watch?v=abc123",
        "https://music.youtube.com/watch?v=def456",
    ]
    assert sc.listed == []
    assert ht.listed == []
    assert bc.listed == []


def test_composite_rejects_unknown_host() -> None:
    source = CompositeSource(
        soundcloud=_Stub("sc"),
        hearthis=_Stub("ht"),
        bandcamp=_Stub("bc"),
        youtube=_Stub("yt"),
    )
    with pytest.raises(
        ValueError,
        match=r"unsupported artist URL host.*youtube\.com",
    ):
        source.list_uploads("https://mixcloud.com/artist")


def test_soundcloud_upload_reads_optional_size_bytes() -> None:
    from tunebag.source.soundcloud import _soundcloud_upload

    upload = _soundcloud_upload(
        {
            "id": 99,
            "title": "Set",
            "permalink_url": "https://soundcloud.com/dj/set",
            "duration": 3_600_000,
            "original_content_size": 50_000_000,
        }
    )
    assert upload is not None
    assert upload.size_bytes == 50_000_000

    bare = _soundcloud_upload(
        {
            "id": 100,
            "title": "Bare",
            "permalink_url": "https://soundcloud.com/dj/bare",
            "duration": 3_600_000,
        }
    )
    assert bare is not None
    assert bare.size_bytes is None


def test_soundcloud_upload_reads_release_year() -> None:
    from tunebag.source.soundcloud import _soundcloud_upload

    upload = _soundcloud_upload(
        {
            "id": 103,
            "title": "Dated",
            "permalink_url": "https://soundcloud.com/dj/dated",
            "duration": 3_600_000,
            "created_at": "2019-06-15T12:00:00Z",
        }
    )
    assert upload is not None
    assert upload.release_year == 2019

    preferred = _soundcloud_upload(
        {
            "id": 104,
            "title": "Release date wins",
            "permalink_url": "https://soundcloud.com/dj/release",
            "duration": 3_600_000,
            "release_date": "2017-01-01",
            "created_at": "2019-06-15T12:00:00Z",
        }
    )
    assert preferred is not None
    assert preferred.release_year == 2017


def test_soundcloud_upload_upscales_artwork_url() -> None:
    from tunebag.source.soundcloud import _soundcloud_upload

    upload = _soundcloud_upload(
        {
            "id": 101,
            "title": "Art",
            "permalink_url": "https://soundcloud.com/dj/art",
            "duration": 3_600_000,
            "artwork_url": "https://i1.sndcdn.com/artworks-xyz-large.jpg",
        }
    )
    assert upload is not None
    assert upload.cover_url == "https://i1.sndcdn.com/artworks-xyz-t500x500.jpg"


def test_soundcloud_upload_falls_back_to_user_avatar() -> None:
    from tunebag.source.soundcloud import _soundcloud_upload

    upload = _soundcloud_upload(
        {
            "id": 102,
            "title": "No Art",
            "permalink_url": "https://soundcloud.com/dj/no-art",
            "duration": 3_600_000,
            "artwork_url": None,
            "user": {
                "avatar_url": "https://i1.sndcdn.com/avatars-xyz-large.jpg",
            },
        }
    )
    assert upload is not None
    assert upload.cover_url == "https://i1.sndcdn.com/avatars-xyz-t500x500.jpg"
