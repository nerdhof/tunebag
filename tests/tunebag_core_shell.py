"""Test harness: a Rust ``tunebag-core`` Shell as a child process, and live Python Peers.

The Rust Shell is the ``shell_driver`` example: it drives the same C ABI a Flutter host
calls (``tunebag_core_bridge_start`` / ``_invoke_json`` / notices) over stdin/stdout, in its
own process, so two SQLite runtimes never share one interpreter.

``LivePythonPeer`` is a real ``DeviceAgent`` behind the real Peer HTTPS listener
(``web.create_peer_app`` + mTLS context), the way ``tunebag serve`` exposes it.
"""

from __future__ import annotations

import json
import socket
import subprocess
import threading
import time
from pathlib import Path
from typing import Any

import uvicorn

from tunebag.agent import DeviceAgent
from tunebag.device_tls import write_tls_files
from tunebag.peer_mtls import (
    build_peer_server_ssl_context,
    install_uvicorn_client_cert_scope,
)
from tunebag.web import create_peer_app

REPO_ROOT = Path(__file__).resolve().parents[1]


def build_shell_driver() -> Path:
    """``cargo build`` the driver example and return the executable path."""
    proc = subprocess.run(
        [
            "cargo",
            "build",
            "-p",
            "tunebag-core",
            "--example",
            "shell_driver",
            "--message-format=json",
        ],
        cwd=REPO_ROOT,
        capture_output=True,
        text=True,
    )
    assert proc.returncode == 0, proc.stderr
    exe: str | None = None
    for line in proc.stdout.splitlines():
        try:
            msg = json.loads(line)
        except ValueError:
            continue
        if msg.get("reason") == "compiler-artifact" and msg.get("executable"):
            if msg["target"]["name"] == "shell_driver":
                exe = msg["executable"]
    assert exe, "cargo did not report the shell_driver executable"
    return Path(exe)


class RustShellError(RuntimeError):
    """A bridge call returned NULL; the message is ``tunebag_core_last_error``."""


class RustShell:
    """A Rust Device core session driven through the C ABI (see ``shell_driver``)."""

    def __init__(
        self,
        binary: Path,
        *,
        name: str,
        data_dir: Path,
        env: dict[str, str] | None = None,
        origin_fetch: bool = True,
    ) -> None:
        import os

        self.name = name
        self.data_dir = data_dir
        self._proc = subprocess.Popen(
            [str(binary)],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            env={**os.environ, **(env or {})},
        )
        started = self._call(
            {
                "cmd": "start",
                "name": name,
                "data_dir": str(data_dir),
                "origin_fetch": origin_fetch,
            }
        )
        self.device_id: str = started["deviceId"]

    def _call(self, cmd: dict[str, Any]) -> Any:
        assert self._proc.stdin is not None and self._proc.stdout is not None
        self._proc.stdin.write(json.dumps(cmd) + "\n")
        self._proc.stdin.flush()
        line = self._proc.stdout.readline()
        if not line:
            stderr = self._proc.stderr.read() if self._proc.stderr else ""
            raise RustShellError(f"shell driver died: {stderr}")
        reply = json.loads(line)
        if "error" in reply:
            raise RustShellError(reply["error"])
        return reply["ok"]

    def invoke(self, method: str, **args: Any) -> Any:
        return self._call({"cmd": "invoke", "method": method, "args": args})

    def notices(self) -> list[str]:
        """Section ids delivered since the last drain."""
        return self._call({"cmd": "notices"})

    def stop(self) -> None:
        if self._proc.poll() is None:
            try:
                self._call({"cmd": "stop"})
            except RustShellError:
                pass
            assert self._proc.stdin is not None
            self._proc.stdin.close()
            self._proc.wait(timeout=10)
        for stream in (self._proc.stdout, self._proc.stderr):
            if stream is not None:
                stream.close()


def _free_port() -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as sock:
        sock.bind(("127.0.0.1", 0))
        return int(sock.getsockname()[1])


class LivePythonPeer:
    """A Python Device with its Peer HTTPS listener running on localhost."""

    def __init__(self, name: str, data_dir: Path) -> None:
        self.host = "127.0.0.1"
        self.port = _free_port()
        self.url = f"https://{self.host}:{self.port}"
        self.agent = DeviceAgent(name, data_dir=data_dir, base_url=self.url)
        install_uvicorn_client_cert_scope()
        cert_path, key_path = write_tls_files(
            data_dir / "tls",
            cert_pem=self.agent.tls_cert_pem,
            key_pem=self.agent.tls_key_pem,
        )
        ssl_ctx = build_peer_server_ssl_context(
            cert_file=cert_path,
            key_file=key_path,
            trusted_client_pems=[],
        )
        self.agent.bind_peer_ssl_context(ssl_ctx)
        config = uvicorn.Config(
            create_peer_app(self.agent),
            host=self.host,
            port=self.port,
            ssl_certfile=str(cert_path),
            ssl_keyfile=str(key_path),
            ssl_context_factory=lambda _cfg, _default: ssl_ctx,
            log_level="warning",
        )
        self._server = uvicorn.Server(config)
        self._thread = threading.Thread(target=self._server.run, daemon=True)
        self._thread.start()
        deadline = time.monotonic() + 5.0
        while time.monotonic() < deadline:
            try:
                with socket.create_connection((self.host, self.port), timeout=0.2):
                    return
            except OSError:
                time.sleep(0.05)
        raise TimeoutError("python peer listener did not start")

    def stop(self) -> None:
        self._server.should_exit = True
        self._thread.join(timeout=5)
