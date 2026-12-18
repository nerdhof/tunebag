"""Golden JSON parity: Rust tunebag-core vs Python bridge_invoke (subprocess seam).

Loads the Rust cdylib only in a child ``cargo test`` process so we do not link
two SQLite runtimes in one interpreter (CPython embed + in-process ctypes).
"""

from __future__ import annotations

import os
import subprocess
import sys
from pathlib import Path

import pytest

from tunebag.device_shell_host import (
    _reset_bridge_for_tests,
    bridge_start,
    bridge_stop,
)

REPO_ROOT = Path(__file__).resolve().parents[1]


@pytest.fixture(autouse=True)
def _isolate_python_bridge(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setenv("TUNEBAG_SHELL_SKIP_BACKGROUND", "1")
    _reset_bridge_for_tests()
    yield
    _reset_bridge_for_tests()


@pytest.fixture
def seeded_bag(tmp_path: Path) -> Path:
    data_dir = tmp_path / "golden-bag"
    bridge_start("golden-oracle", data_dir=str(data_dir))
    bridge_stop()
    return data_dir


def _cargo_available() -> bool:
    from shutil import which

    return which("cargo") is not None


@pytest.mark.skipif(not _cargo_available(), reason="cargo not on PATH")
def test_rust_golden_parity_via_cargo(seeded_bag: Path) -> None:
    env = os.environ.copy()
    env["TUNEBAG_TEST_BAG"] = str(seeded_bag)
    env["PYTHONPATH"] = str(REPO_ROOT / "src")
    env["TUNEBAG_SHELL_SKIP_BACKGROUND"] = "1"
    proc = subprocess.run(
        [
            "cargo",
            "test",
            "-p",
            "tunebag-core",
            "rust_invoke_matches_python_oracle_on_seeded_bag",
            "--",
            "--nocapture",
        ],
        cwd=REPO_ROOT,
        env=env,
        capture_output=True,
        text=True,
    )
    if proc.returncode != 0:
        sys.stderr.write(proc.stdout)
        sys.stderr.write(proc.stderr)
    assert proc.returncode == 0, "cargo golden parity failed"


def test_cdylib_symbols_documented() -> None:
    header = REPO_ROOT / "crates" / "tunebag-core" / "include" / "tunebag_core.h"
    assert header.is_file()
    text = header.read_text()
    assert "tunebag_core_bridge_invoke_json" in text
    assert "bool origin_fetch" in text  # explicit start argument, not env

def test_rust_invoke_matrix_documents_every_python_bridge_method() -> None:
    """Agent-facing matrix must not drift from Python ``bridge_invoke`` (one row per name)."""
    import re

    host = (REPO_ROOT / "src" / "tunebag" / "device_shell_host.py").read_text()
    body = host.split("def bridge_invoke(", 1)[1].split("def bridge_invoke_json(", 1)[0]
    python_methods = set(re.findall(r'^\s+case "(\w+)":', body, flags=re.M))
    assert len(python_methods) >= 50  # guard against a parse that silently found nothing
    # Legacy companion-only: Rust has no Skip delay (ADR-0017); `commitPendingSkips` is unknown there.
    python_methods -= {"commitPendingSkips"}

    readme = (REPO_ROOT / "crates" / "tunebag-core" / "README.md").read_text()
    matrix = readme.split("## Invoke matrix", 1)[1]
    documented = set(re.findall(r"^\| `(\w+)` \|", matrix, flags=re.M))
    assert python_methods <= documented, sorted(python_methods - documented)
    # Mesh listening verbs (ADR-0017) are Rust Device core only; the Python companion has none.
    rust_only = {
        "focusIntent",
        "playIntent",
        "previousRestore",
        "rejectAndContinue",
        "artistAdhocIntent",
    }
    assert documented - rust_only <= python_methods, sorted(documented - rust_only - python_methods)
