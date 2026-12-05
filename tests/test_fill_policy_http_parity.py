"""HTTPS PeerHandle fill parity through Cache fill (fake HTTP client)."""

from __future__ import annotations

from uuid import uuid4

from cache_fill_fakes import FakeCacheFillPorts, http_peer_handle

from tunebag.cache_fill import CacheFill


def test_https_peers_shared_origin_once_then_peer_copy_and_nudge() -> None:
    """HttpPeerHandle + CacheFill: preferred wait, origin once, nudge, peer copy."""
    laptop = FakeCacheFillPorts(device_id=uuid4(), device_priority=1)
    phone = FakeCacheFillPorts(device_id=uuid4(), device_priority=10)
    first = laptop.add_mix(title="First", platform_id="http-first")
    second = laptop.add_mix(title="Second", platform_id="http-second")
    for mix in (first, second):
        phone.mixes[mix.id] = mix
        phone.origin_bytes[mix.id] = laptop.origin_bytes[mix.id]

    intent = laptop.add_intent(name="HTTPS fill", mix_ids=[first.id, second.id])
    for ports in (laptop, phone):
        ports.intent_rows = list(laptop.intent_rows)
        ports.set_assignment(
            intent.id, laptop.device_id, [first.id, second.id], 7200
        )
        ports.set_assignment(
            intent.id, phone.device_id, [first.id, second.id], 7200
        )

    phone_fill = CacheFill(phone)
    laptop_fill = CacheFill(laptop)

    laptop.live_peers = [
        http_peer_handle(
            device_id=phone.device_id,
            priority=phone.device_priority,
            name="phone",
            files=phone.local_files,
            on_request_fill=phone_fill.request_fill,
        )
    ]
    phone.live_peers = [
        http_peer_handle(
            device_id=laptop.device_id,
            priority=laptop.device_priority,
            name="laptop",
            files=laptop.local_files,
            on_request_fill=laptop_fill.request_fill,
        )
    ]

    # Preferred Peer live but missing bytes → phone waits (no origin).
    phone_fill.fill_caches()
    assert phone.local_files == {}
    assert phone.origin_calls == []

    # Laptop origin-fetches once and nudges phone; phone peer-copies via HEAD/GET.
    laptop_fill.fill_caches()
    phone_fill.wait_for_fill(timeout=5.0)

    assert set(laptop.local_files) == {first.id, second.id}
    assert set(phone.local_files) == {first.id, second.id}
    assert laptop.origin_calls.count(first.id) == 1
    assert laptop.origin_calls.count(second.id) == 1
    assert phone.origin_calls == []
