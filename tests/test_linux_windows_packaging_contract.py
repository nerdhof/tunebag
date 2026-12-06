"""Linux + Windows full-SKU packaging contract (scripts + plugin stubs; no installers in CI)."""

from __future__ import annotations

import stat
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[1]
PLUGIN_ROOT = REPO_ROOT / "apps" / "shell" / "macos" / "TunebagDeviceCore"


def _assert_executable(path: Path) -> None:
    assert path.is_file()
    mode = path.stat().st_mode
    assert mode & (stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH)


def test_linux_bundle_and_package_scripts_exist_and_are_executable() -> None:
    bundle = REPO_ROOT / "scripts" / "bundle_python_linux.sh"
    package = REPO_ROOT / "scripts" / "package_linux.sh"
    _assert_executable(bundle)
    _assert_executable(package)
    assert "python3.12" in bundle.read_text()
    assert "flutter build linux" in package.read_text()


def test_windows_bundle_and_package_scripts_exist_and_are_executable() -> None:
    bundle = REPO_ROOT / "scripts" / "bundle_python_windows.sh"
    package = REPO_ROOT / "scripts" / "package_windows.sh"
    _assert_executable(bundle)
    _assert_executable(package)
    assert "embed" in bundle.read_text().lower() or "EMBED" in bundle.read_text()
    assert "flutter build windows" in package.read_text()


def test_device_core_plugin_declares_linux_and_windows() -> None:
    pubspec = (PLUGIN_ROOT / "pubspec.yaml").read_text()
    assert "linux:" in pubspec
    assert "windows:" in pubspec
    assert (PLUGIN_ROOT / "linux" / "tunebag_device_core_plugin.cc").is_file()
    assert (PLUGIN_ROOT / "linux" / "CMakeLists.txt").is_file()
    assert (PLUGIN_ROOT / "windows" / "tunebag_device_core_plugin.cpp").is_file()
    assert (PLUGIN_ROOT / "windows" / "CMakeLists.txt").is_file()
    assert (PLUGIN_ROOT / "common" / "python_embed.cc").is_file()


def test_shared_python_embed_header_at_plugin_root() -> None:
    header = PLUGIN_ROOT / "common" / "PythonEmbed.h"
    assert header.is_file()
    text = header.read_text()
    assert "tunebag_python_bridge_start" in text
    assert "tunebag_python_bridge_invoke_json" in text


def test_linux_windows_platform_readmes_exist() -> None:
    linux_readme = REPO_ROOT / "apps" / "shell" / "linux" / "README.md"
    windows_readme = REPO_ROOT / "apps" / "shell" / "windows" / "README.md"
    assert linux_readme.is_file()
    assert windows_readme.is_file()
    assert "PYTHONHOME" in linux_readme.read_text()
    assert "PYTHONHOME" in windows_readme.read_text()
    assert "USERPROFILE" in windows_readme.read_text() or "%USERPROFILE%" in windows_readme.read_text()


def test_shell_readme_documents_linux_windows_packaging() -> None:
    readme = (REPO_ROOT / "apps" / "shell" / "README.md").read_text()
    assert "package_linux.sh" in readme
    assert "package_windows.sh" in readme