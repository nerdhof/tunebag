"""Tunebag command-line entry. The CLI only starts the agent; pairing is in the browser."""

from __future__ import annotations

import argparse
import logging
import threading
from pathlib import Path

from tunebag import __version__
from tunebag.agent import DeviceAgent
from tunebag.device_shell_host import _run_peer_listener, _start_discovery_ticker
from tunebag.discovery import MdnsLanDiscovery
from tunebag.web import create_ui_app
from tunebag.ytdlp_fetch import YtdlpCookies, ytdlp_cookies_from_specs


def default_data_dir(name: str) -> Path:
    """Per-instance state under ~/.tunebag/<safe_name>/ for multi-serve on one machine."""
    safe = name.strip().replace("/", "_").replace("\\", "_").replace("\0", "_")
    if not safe:
        raise ValueError("device name must not be empty")
    return Path.home() / ".tunebag" / safe


def ytdlp_cookies_from_args(args: argparse.Namespace) -> YtdlpCookies | None:
    """Build YouTube cookie config from serve --cookies / --cookies-from-browser."""
    return ytdlp_cookies_from_specs(
        cookiefile=args.cookies,
        cookies_from_browser=getattr(args, "cookies_from_browser", None),
    )


def main(argv: list[str] | None = None) -> None:
    parser = argparse.ArgumentParser(
        prog="tunebag",
        description="Tunebag — music packed for every device",
    )
    parser.add_argument("--version", action="version", version=f"tunebag {__version__}")
    sub = parser.add_subparsers(dest="command", required=True)

    serve = sub.add_parser(
        "serve", help="Start agent and development companion UI (browser)"
    )
    serve.add_argument("--name", required=True, help="This device's display name")
    serve.add_argument(
        "--host",
        default="0.0.0.0",
        help=(
            "Bind address for UI + Peer listeners (default 0.0.0.0). "
            "Peer Locator URLs advertise TUNEBAG_PEER_HOST or the LAN address "
            "when bind is unspecified (not 0.0.0.0 itself)."
        ),
    )
    serve.add_argument(
        "--port",
        type=int,
        default=8787,
        help="Cleartext UI listener port (companion browser)",
    )
    serve.add_argument(
        "--peer-port",
        type=int,
        default=None,
        help="HTTPS Peer mTLS listener port (default: UI port + 1)",
    )
    serve.add_argument(
        "--priority",
        type=int,
        default=100,
        help="Fetch priority (lower = preferred; laptop ahead of phone)",
    )
    cookies_group = serve.add_mutually_exclusive_group()
    cookies_group.add_argument(
        "--cookies",
        metavar="FILE",
        help="Netscape cookies file for YouTube (forwarded to yt-dlp)",
    )
    cookies_group.add_argument(
        "--cookies-from-browser",
        metavar="BROWSER[+KEYRING][:PROFILE][::CONTAINER]",
        help="Load YouTube cookies from a browser (forwarded to yt-dlp)",
    )

    args = parser.parse_args(argv)

    if args.command == "serve":
        import uvicorn

        logging.basicConfig(
            level=logging.INFO,
            format="%(asctime)s %(levelname)s %(name)s: %(message)s",
            datefmt="%H:%M:%S",
        )
        try:
            data_dir = default_data_dir(args.name)
        except ValueError as exc:
            parser.error(str(exc))
        try:
            cookies = ytdlp_cookies_from_args(args)
        except ValueError as exc:
            parser.error(str(exc))
        peer_port = args.peer_port if args.peer_port is not None else args.port + 1
        from tunebag.peer_listen import resolve_peer_listen

        bind_host, advertise_host = resolve_peer_listen(host=args.host)
        ui_url = f"http://{advertise_host}:{args.port}"
        # Peer Locators / mDNS / paste target the HTTPS Peer listener.
        peer_url = f"https://{advertise_host}:{peer_port}"
        discovery = MdnsLanDiscovery()
        agent = DeviceAgent(
            args.name,
            priority=args.priority,
            base_url=peer_url,
            ui_url=ui_url,
            data_dir=data_dir,
            discovery=discovery,
            cookies=cookies,
        )
        # Companion serve keeps subprocess playback; Shell uses NullPlayer in-process.
        if agent.seed_default_intents_if_empty():
            print(
                "seeded Explore intent (10|10|10|10|10|50, 8h this device)",
                flush=True,
            )
        # Replay leaves assignments without File bytes until fill runs.
        agent.request_fill()
        stop = threading.Event()
        _start_discovery_ticker(agent, stop)
        _run_peer_listener(
            agent=agent, host=bind_host, peer_port=peer_port, stop=stop
        )
        ui_app = create_ui_app(agent)
        print(f"tunebag UI {args.name!r} at {ui_url} (bind {bind_host})", flush=True)
        print(f"tunebag Peer listener at {peer_url} (bind {bind_host})", flush=True)
        print(f"data_dir={data_dir}", flush=True)
        print(f"fingerprint={agent.fingerprint()}", flush=True)
        print(f"tls_fingerprint={agent.tls_cert_fingerprint()}", flush=True)
        try:
            uvicorn.run(ui_app, host=bind_host, port=args.port)
        finally:
            stop.set()
            discovery.withdraw()
        return

    parser.error(f"unknown command {args.command}")


if __name__ == "__main__":
    main()
