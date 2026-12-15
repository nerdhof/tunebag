"""Device core API: peers, pairing session, cache observations (ticket 05)."""

from __future__ import annotations

from datetime import datetime, timedelta
from pathlib import Path
from unittest.mock import PropertyMock, patch

import pytest

from tunebag.device_core_api import DeviceCoreApi, PlayablePath
from tunebag.domain import Platform, Stars
from tunebag.source import FakeSource


class FakeClock:
    def __init__(self, start: datetime | None = None) -> None:
        self._now = start or datetime(2024, 6, 1, 12, 0, 0)

    def __call__(self) -> datetime:
        return self._now

    def advance(self, seconds: float) -> None:
        self._now += timedelta(seconds=seconds)


def _shell(
    tmp_path: Path,
    name: str,
    source: FakeSource,
    *,
    origin_fetch: bool = True,
    priority: int = 100,
) -> DeviceCoreApi:
    return DeviceCoreApi.from_data_dir(
        name,
        tmp_path / name,
        source=source,
        clock=FakeClock(),
        origin_fetch=origin_fetch,
        priority=priority,
    )


def test_rename_device_updates_local_name_and_peers_snapshot(tmp_path: Path) -> None:
    source = FakeSource()
    host = _shell(tmp_path, "host", source, priority=1)
    guest = _shell(tmp_path, "guest", source, priority=10)
    host.connect(guest)
    host.start_pairing_session()
    guest.join_pairing_session(
        pin=host.pairing_session_status(include_pin=True)["pin"],
        host=host,
    )
    host.confirm_pairing_session()
    guest.confirm_pairing_session()

    before = host.peers_snapshot()
    assert before["localDevice"]["name"] == "host"
    guest_row = before["peers"][0]
    guest_pem = guest_row["public_key_pem"]
    guest_id = guest_row["id"]

    renamed = guest.rename_device("Kitchen Phone")
    assert renamed["ok"] is True
    assert renamed["unchanged"] is False
    assert renamed["name"] == "Kitchen Phone"
    assert guest._agent.name == "Kitchen Phone"
    assert guest.peers_snapshot()["localDevice"]["name"] == "Kitchen Phone"

    # Host learns the new label via sync of device_renamed.
    host.sync_catalog()
    host_peers = host.peers_snapshot()["peers"]
    assert len(host_peers) == 1
    assert host_peers[0]["id"] == guest_id
    assert host_peers[0]["name"] == "Kitchen Phone"
    assert host_peers[0]["public_key_pem"] == guest_pem

    same = guest.rename_device("Kitchen Phone")
    assert same["unchanged"] is True


def test_facade_pairing_session_dual_confirm_establishes_trust(tmp_path: Path) -> None:
    source = FakeSource()
    host = _shell(tmp_path, "host", source, priority=1)
    guest = _shell(tmp_path, "guest", source, priority=10)
    host.connect(guest)

    started = host.start_pairing_session()
    assert started["active"] is True
    pin = host.pairing_session_status(include_pin=True)["pin"]
    assert isinstance(pin, str)

    joined = guest.join_pairing_session(pin=pin, host=host)
    assert joined["state"] == "pending_confirm"
    assert host.pairing_session_status()["sas"] == guest.pairing_session_status()["sas"]

    host_confirm = host.confirm_pairing_session()
    assert host_confirm["waiting"] is True
    assert host_confirm["complete"] is False

    guest_confirm = guest.confirm_pairing_session()
    assert guest_confirm["complete"] is True
    assert guest_confirm["peer"]["name"] == "host"

    snap = host.peers_snapshot()
    assert len(snap["peers"]) == 1
    assert snap["peers"][0]["name"] == "guest"
    # No remembered Locator yet → no_locator (reachability is meet/locator-based).
    assert snap["peers"][0]["locator"] == ""
    assert snap["peers"][0]["status"] == "no_locator"

    guest_id = guest.device_id
    host._agent.remember_peer_url(guest_id, "https://guest.test:8443")
    # In-proc connect keeps guest on _reachable → online without HTTP meet.
    snap2 = host.peers_snapshot()
    assert snap2["peers"][0]["locator"] == "https://guest.test:8443"
    assert snap2["peers"][0]["status"] == "online"


def test_sync_catalog_pulls_peer_bytes_without_origin_on_guest(tmp_path: Path) -> None:
    source = FakeSource()
    clk = FakeClock()
    laptop = DeviceCoreApi.from_data_dir(
        "laptop",
        tmp_path / "laptop",
        source=source,
        clock=clk,
        priority=1,
        origin_fetch=True,
    )
    phone = DeviceCoreApi.from_data_dir(
        "phone",
        tmp_path / "phone",
        source=source,
        clock=clk,
        priority=10,
        origin_fetch=False,
    )
    laptop.connect(phone)
    phone.pair(laptop.pairing_payload())
    url = "https://example.com/sync-via-catalog"
    source.bytes_by_url[url] = b"audio:sync"
    mix = laptop.add_mix(
        title="Sync me",
        url=url,
        duration_seconds=60,
        platform=Platform.SOUNDCLOUD,
        platform_id="sync-via-catalog",
        artist_name="DJ Example",
    )
    laptop.rate_mix(mix.id, Stars.FIVE)
    laptop.create_intent(
        "Play",
        seed=1,
        device_hours=[(laptop.device_id, 3600), (phone.device_id, 3600)],
    )
    laptop.wait_for_sync()
    phone.wait_for_sync()
    laptop.fill_caches()
    laptop.wait_for_fill()
    source.fetch_calls.clear()

    phone.sync_catalog()
    phone.wait_for_fill()

    assert source.fetch_calls == []
    assert isinstance(
        phone.playable_path(phone.intents()[0].id, mix.id), PlayablePath
    )


def test_cache_snapshot_includes_groups_and_fill_flag(tmp_path: Path) -> None:
    source = FakeSource()
    shell = _shell(tmp_path, "cache", source, origin_fetch=False)
    url = "https://example.com/pending"
    source.bytes_by_url[url] = b"x"
    mix = shell.add_mix(
        title="Pending",
        url=url,
        duration_seconds=30,
        platform=Platform.SOUNDCLOUD,
        platform_id="pending",
        artist_name="DJ Example",
    )
    shell.rate_mix(mix.id, Stars.FIVE)
    shell.create_intent("Play", seed=1, device_hours=[(shell.device_id, 3600)])
    shell.wait_for_fill()

    snap = shell.cache_snapshot()
    assert "groups" in snap
    assert "cache_summary" in snap
    assert "fill_in_progress" in snap
    assert snap["fill_in_progress"] is False
    statuses = [
        row["status"]
        for group in snap["groups"]
        for row in group["mixes"]
        if row["id"] == str(mix.id)
    ]
    assert statuses == ["pending"]


@pytest.mark.parametrize(
    ("origin_fetch", "peer_count", "pending", "live_peers", "filling", "expected"),
    [
        (True, 0, True, False, False, "origin"),
        (False, 0, True, False, False, "origin_unavailable"),
        (False, 1, True, False, False, "waiting_for_peer"),
        (True, 1, True, True, False, "origin"),
        (True, 0, False, False, True, "filling"),
    ],
)
def test_cache_supply_headline_matrix(
    tmp_path: Path,
    origin_fetch: bool,
    peer_count: int,
    pending: bool,
    live_peers: bool,
    filling: bool,
    expected: str,
) -> None:
    source = FakeSource()
    # Keep origin off at fill time so assigned mixes stay pending unless we fill.
    shell = _shell(tmp_path, "banner", source, origin_fetch=False)
    if peer_count:
        other = _shell(tmp_path, "peer", source)
        shell.connect(other)
        shell._agent.pair_with(other._agent)

    if pending or filling:
        url = "https://example.com/banner"
        source.bytes_by_url[url] = b"z"
        mix = shell.add_mix(
            title="Banner",
            url=url,
            duration_seconds=10,
            platform=Platform.SOUNDCLOUD,
            platform_id="banner",
            artist_name="DJ Example",
        )
        shell.rate_mix(mix.id, Stars.FIVE)
        shell.create_intent("Play", seed=1, device_hours=[(shell.device_id, 3600)])
        if not filling:
            shell.wait_for_fill()

    with (
        patch.object(shell._agent, "origin_fetch_enabled", return_value=origin_fetch),
        patch.object(shell._agent, "live_peers_reachable", return_value=live_peers),
        patch.object(
            type(shell._agent),
            "fill_in_progress",
            new_callable=PropertyMock,
            return_value=filling,
        ),
    ):
        headline = shell.cache_supply_headline()
    assert headline["kind"] == expected