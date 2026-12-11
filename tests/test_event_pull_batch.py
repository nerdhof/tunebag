"""Event pull batching (limit + x-tunebag-truncated) for large Peer catch-up."""

from __future__ import annotations

from pathlib import Path

from fastapi.testclient import TestClient

from tunebag.agent import DeviceAgent
from tunebag.domain import Platform
from tunebag.events import Event, EventType
from tunebag.peer_mtls import TEST_CLIENT_CERT_HEADER
from tunebag.web import create_peer_app


def _paired(tmp_path: Path) -> tuple[DeviceAgent, DeviceAgent]:
    host = DeviceAgent("host", data_dir=tmp_path / "host")
    guest = DeviceAgent("guest", data_dir=tmp_path / "guest")
    host.connect(guest)
    guest.pair(host.pairing_payload())
    return host, guest


def test_events_pull_honors_limit_and_truncated_header(tmp_path: Path) -> None:
    host, guest = _paired(tmp_path)
    for i in range(5):
        host.add_mix(
            title=f"Set {i}",
            url=f"https://example.com/{i}",
            duration_seconds=60,
            platform=Platform.SOUNDCLOUD,
            platform_id=f"id-{i}",
            artist_name="DJ",
        )

    app = create_peer_app(host)
    client = TestClient(app)
    headers = {TEST_CLIENT_CERT_HEADER: guest.tls_cert_pem}

    first = client.post(
        "/api/events/pull",
        json={"cursors": {}, "limit": 2},
        headers=headers,
    )
    assert first.status_code == 200
    assert first.headers.get("x-tunebag-truncated") == "true"
    lines = [ln for ln in first.text.splitlines() if ln.strip()]
    assert len(lines) == 2

    guest.sync(fill=False)
    cursors = guest.event_cursors()
    nxt = client.post(
        "/api/events/pull",
        json={"cursors": cursors, "limit": 50},
        headers=headers,
    )
    assert nxt.status_code == 200
    assert nxt.headers.get("x-tunebag-truncated") in (None, "")
    assert nxt.text.strip() == ""


def test_events_pull_without_limit_returns_full_delta(tmp_path: Path) -> None:
    host, guest = _paired(tmp_path)
    cursors = guest.event_cursors()
    host.add_mix(
        title="One",
        url="https://example.com/one",
        duration_seconds=60,
        platform=Platform.SOUNDCLOUD,
        platform_id="one",
        artist_name="DJ",
    )
    app = create_peer_app(host)
    client = TestClient(app)
    headers = {TEST_CLIENT_CERT_HEADER: guest.tls_cert_pem}
    response = client.post(
        "/api/events/pull",
        json={"cursors": cursors},
        headers=headers,
    )
    assert response.status_code == 200
    assert response.headers.get("x-tunebag-truncated") in (None, "")
    events = [
        Event.model_validate_json(line)
        for line in response.text.splitlines()
        if line.strip()
    ]
    assert any(e.type is EventType.MIX_ADDED for e in events)
