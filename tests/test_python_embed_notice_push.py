"""Native CPython embed seam for section-id push (Shell host → Dart).

Compiles the shipped ``PythonEmbed`` sources against the current interpreter's
libpython and runs a tiny C harness. Skips when no compiler / embeddable
libpython is available (CI images without ``python3-config``).
"""

from __future__ import annotations

import json
import os
import shutil
import subprocess
import sys
import sysconfig
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[1]
EMBED_DIR = ROOT / "apps/shell/macos/TunebagDeviceCore/common"
HARNESS = ROOT / "tests/native_embed/notice_push_harness.c"


def _python_config() -> str | None:
    version = f"{sys.version_info.major}.{sys.version_info.minor}"
    base = Path(sys.base_prefix) / "bin"
    for name in (f"python{version}-config", "python3-config"):
        candidate = base / name
        if candidate.exists():
            return str(candidate)
    return shutil.which(f"python{version}-config")


def _flags(config: str, *args: str) -> list[str]:
    out = subprocess.run([config, *args], check=True, capture_output=True, text=True).stdout
    return out.split()


@pytest.fixture(scope="module")
def harness(tmp_path_factory: pytest.TempPathFactory) -> Path:
    compiler = shutil.which("clang++") or shutil.which("g++")
    config = _python_config()
    if compiler is None or config is None:
        pytest.skip("needs a C++ compiler and python3-config")
    out = tmp_path_factory.mktemp("embed") / "notice_push_harness"
    try:
        cmd = [
            compiler,
            "-std=c++17",
            "-w",
            *_flags(config, "--includes"),
            f"-I{EMBED_DIR}",
            "-x",
            "c++",
            str(EMBED_DIR / "python_embed.cc"),
            str(HARNESS),
            *_flags(config, "--ldflags", "--embed"),
            *(
                [f"-L{libdir}", f"-Wl,-rpath,{libdir}"]
                if (libdir := sysconfig.get_config_var("LIBDIR"))
                else []
            ),
            "-o",
            str(out),
        ]
        subprocess.run(cmd, check=True, capture_output=True, text=True)
    except subprocess.CalledProcessError as exc:
        pytest.skip(f"cannot link embeddable libpython: {exc.stderr[-400:]}")
    return out


def test_embed_pushes_section_ids_then_stops(harness: Path, tmp_path: Path) -> None:
    env = dict(os.environ)
    env["PYTHONPATH"] = os.pathsep.join(p for p in sys.path if p)
    result = subprocess.run(
        [str(harness), str(tmp_path / "bag")],
        check=False,
        capture_output=True,
        text=True,
        env=env,
        timeout=120,
    )
    assert result.returncode == 0, result.stdout + result.stderr

    notices = [
        json.loads(line.removeprefix("NOTICE "))
        for line in result.stdout.splitlines()
        if line.startswith("NOTICE ")
    ]
    assert notices, result.stdout
    for notice in notices:
        # ids only, never Catalog / Event payloads
        assert set(notice) == {"section"}
    assert "intents" in {n["section"] for n in notices}
    assert "AFTER_UNSUBSCRIBE 0" in result.stdout
