"""Peer bind vs advertise host (Python parity with Rust PeerListenConfig)."""

from __future__ import annotations

import pytest

from tunebag.peer_listen import guess_lan_ipv4, resolve_peer_listen


def test_default_binds_all_interfaces_and_advertises_lan(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    monkeypatch.delenv("TUNEBAG_PEER_BIND", raising=False)
    monkeypatch.delenv("TUNEBAG_PEER_HOST", raising=False)
    monkeypatch.setattr("tunebag.peer_listen.guess_lan_ipv4", lambda: "192.168.2.152")
    bind, adv = resolve_peer_listen()
    assert bind == "0.0.0.0"
    assert adv == "192.168.2.152"


def test_explicit_loopback_host_advertises_loopback(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    monkeypatch.delenv("TUNEBAG_PEER_BIND", raising=False)
    monkeypatch.delenv("TUNEBAG_PEER_HOST", raising=False)
    bind, adv = resolve_peer_listen(host="127.0.0.1")
    assert bind == "127.0.0.1"
    assert adv == "127.0.0.1"


def test_cli_unspecified_host_advertises_lan_not_zero(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    monkeypatch.delenv("TUNEBAG_PEER_BIND", raising=False)
    monkeypatch.delenv("TUNEBAG_PEER_HOST", raising=False)
    monkeypatch.setattr("tunebag.peer_listen.guess_lan_ipv4", lambda: "192.168.2.152")
    bind, adv = resolve_peer_listen(host="0.0.0.0")
    assert bind == "0.0.0.0"
    assert adv == "192.168.2.152"


def test_env_overrides(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setenv("TUNEBAG_PEER_BIND", "0.0.0.0")
    monkeypatch.setenv("TUNEBAG_PEER_HOST", "192.168.2.152")
    bind, adv = resolve_peer_listen()
    assert bind == "0.0.0.0"
    assert adv == "192.168.2.152"


def test_guess_lan_ipv4_returns_something_usable() -> None:
    host = guess_lan_ipv4()
    assert host
    assert host != "0.0.0.0"
