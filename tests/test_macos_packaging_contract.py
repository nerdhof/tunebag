"""macOS full-SKU packaging contract (scripts + host seam; no DMG in CI)."""

from __future__ import annotations

import json
import os
import stat
from pathlib import Path

import pytest

from tunebag.device_shell_host import (
    _reset_bridge_for_tests,
    bridge_invoke_json,
    bridge_ping,
    bridge_start,
    bridge_stop,
)

REPO_ROOT = Path(__file__).resolve().parents[1]


@pytest.fixture(autouse=True)
def _isolate_bridge(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setenv("TUNEBAG_SHELL_SKIP_BACKGROUND", "1")
    _reset_bridge_for_tests()
    yield
    if bridge_ping():
        bridge_stop()
    _reset_bridge_for_tests()


def test_bundle_and_dmg_scripts_exist_and_are_executable() -> None:
    bundle = REPO_ROOT / "scripts" / "bundle_python_macos.sh"
    dmg = REPO_ROOT / "scripts" / "package_dmg_macos.sh"
    assert bundle.is_file()
    assert dmg.is_file()
    for path in (bundle, dmg):
        mode = path.stat().st_mode
        assert mode & (stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH)


def test_device_core_plugin_tree_exists() -> None:
    plugin_root = REPO_ROOT / "apps" / "shell" / "macos" / "TunebagDeviceCore"
    assert (plugin_root / "pubspec.yaml").is_file()
    assert (plugin_root / "macos" / "tunebag_device_core.podspec").is_file()
    embed = (
        plugin_root
        / "macos"
        / "Classes"
        / "PythonEmbed.mm"
    )
    assert embed.is_file()


def test_shell_pubspec_declares_local_device_core_plugin() -> None:
    pubspec = (REPO_ROOT / "apps" / "shell" / "pubspec.yaml").read_text()
    assert "tunebag_device_core:" in pubspec
    assert "path: macos/TunebagDeviceCore" in pubspec


def test_packaged_host_contract_origin_fetch_on(tmp_path: Path) -> None:
    path = tmp_path / "pkg"
    bridge_start("Packaged", data_dir=str(path))
    try:
        caps = json.loads(bridge_invoke_json("capabilities", None))
        assert caps["origin_fetch"] is True
    finally:
        bridge_stop()