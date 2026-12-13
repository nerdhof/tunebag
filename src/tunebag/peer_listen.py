"""Peer HTTPS listen bind vs advertise host (parity with Rust ``PeerListenConfig``).

* ``TUNEBAG_PEER_BIND`` — socket bind (default ``0.0.0.0``)
* ``TUNEBAG_PEER_HOST`` — host in Locator / offer URLs (default: LAN address of the
  outbound route when bind is unspecified, else the bind address)
"""

from __future__ import annotations

import os
import socket

_UNSPECIFIED = frozenset({"0.0.0.0", "::", ""})


def guess_lan_ipv4() -> str:
    """Best-effort LAN address (UDP connect picks the outbound interface; no packets sent)."""
    try:
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sock:
            sock.connect(("192.0.2.1", 9))
            host = sock.getsockname()[0]
            if host and host not in _UNSPECIFIED:
                return host
    except OSError:
        pass
    return "127.0.0.1"


def resolve_peer_listen(
    *,
    host: str | None = None,
    bind: str | None = None,
    advertise: str | None = None,
) -> tuple[str, str]:
    """Return ``(bind_host, advertise_host)`` for the Peer listener.

    Explicit kwargs win, then env, then defaults (bind all interfaces; advertise LAN).
    ``host`` is a single-value override used for both when bind/advertise are unset
    (CLI ``--host``).
    """
    env_bind = os.environ.get("TUNEBAG_PEER_BIND", "").strip() or None
    env_adv = os.environ.get("TUNEBAG_PEER_HOST", "").strip() or None

    bind_host = bind or env_bind or host or "0.0.0.0"
    if advertise is not None:
        adv_host = advertise
    elif env_adv is not None:
        adv_host = env_adv
    elif host is not None and bind is None and env_bind is None:
        # Lone ``host=`` (CLI): specific interface → advertise that; 0.0.0.0 → LAN.
        adv_host = guess_lan_ipv4() if host in _UNSPECIFIED else host
    elif bind_host in _UNSPECIFIED:
        adv_host = guess_lan_ipv4()
    else:
        adv_host = bind_host
    return bind_host, adv_host
