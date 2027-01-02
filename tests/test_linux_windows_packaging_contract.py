"""Linux + Windows full-SKU packaging contract (Rust host + scripts; no installers in CI)."""

from __future__ import annotations

import stat
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[1]
PLUGIN_ROOT = REPO_ROOT / "apps" / "shell" / "macos" / "TunebagDeviceCore"


def _assert_executable(path: Path) -> None:
    assert path.is_file()
    mode = path.stat().st_mode
    assert mode & (stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH)


def test_linux_package_scripts_exist_and_are_executable() -> None:
    assert not (REPO_ROOT / "scripts" / "bundle_python_linux.sh").exists()
    package = REPO_ROOT / "scripts" / "package_linux.sh"
    prepare = REPO_ROOT / "scripts" / "ci_prepare_shell_linux.sh"
    _assert_executable(package)
    _assert_executable(prepare)
    text = package.read_text()
    assert "flutter build linux" in text
    assert "build_tunebag_core.sh" in text
    assert "TUNEBAG_CORE_LIB" in text
    assert "BUNDLED_SQLITE" in text
    assert "libtunebag_core.so" in text
    assert "TUNEBAG_REQUIRE_RUST_CORE" in text or "require_rust_core" in text
    assert "bundle_python" not in text


def test_windows_package_scripts_exist_and_are_executable() -> None:
    assert not (REPO_ROOT / "scripts" / "bundle_python_windows.sh").exists()
    package = REPO_ROOT / "scripts" / "package_windows.sh"
    prepare = REPO_ROOT / "scripts" / "ci_prepare_shell_windows.sh"
    _assert_executable(package)
    _assert_executable(prepare)
    text = package.read_text()
    assert "flutter build windows" in text
    assert "build_tunebag_core.sh" in text
    assert "TUNEBAG_CORE_LIB" in text
    assert "BUNDLED_SQLITE" in text
    assert "tunebag_core.dll" in text or "libtunebag_core.dll" in text
    assert "bundle_python" not in text


def test_device_core_plugin_declares_linux_and_windows_rust_bridge() -> None:
    pubspec = (PLUGIN_ROOT / "pubspec.yaml").read_text()
    assert "linux:" in pubspec
    assert "windows:" in pubspec
    assert (PLUGIN_ROOT / "linux" / "tunebag_device_core_plugin.cc").is_file()
    assert (PLUGIN_ROOT / "linux" / "CMakeLists.txt").is_file()
    assert (PLUGIN_ROOT / "windows" / "tunebag_device_core_plugin.cpp").is_file()
    assert (PLUGIN_ROOT / "windows" / "CMakeLists.txt").is_file()
    assert not (PLUGIN_ROOT / "common" / "python_embed.cc").exists()
    assert (PLUGIN_ROOT / "common" / "rust_host_bridge.cc").is_file()
    assert (PLUGIN_ROOT / "common" / "device_core_backend.cc").is_file()
    assert (PLUGIN_ROOT / "common" / "lan_discovery.hpp").is_file()
    assert (PLUGIN_ROOT / "linux" / "lan_discovery_avahi.cc").is_file()
    assert (PLUGIN_ROOT / "windows" / "lan_discovery_dnssd.cpp").is_file()

    linux_cmake = (PLUGIN_ROOT / "linux" / "CMakeLists.txt").read_text()
    assert "TUNEBAG_CORE_LIB" in linux_cmake
    assert "rust_host_bridge.cc" in linux_cmake
    assert "avahi" in linux_cmake.lower()
    assert "Python3" not in linux_cmake
    assert "python_embed" not in linux_cmake

    windows_cmake = (PLUGIN_ROOT / "windows" / "CMakeLists.txt").read_text()
    assert "TUNEBAG_CORE_LIB" in windows_cmake
    assert "rust_host_bridge.cc" in windows_cmake
    assert "Python3" not in windows_cmake
    assert "python_embed" not in windows_cmake


def test_linux_windows_platform_readmes_exist() -> None:
    linux_readme = REPO_ROOT / "apps" / "shell" / "linux" / "README.md"
    windows_readme = REPO_ROOT / "apps" / "shell" / "windows" / "README.md"
    assert linux_readme.is_file()
    assert windows_readme.is_file()
    linux_text = linux_readme.read_text()
    windows_text = windows_readme.read_text()
    assert "TUNEBAG_CORE_LIB" in linux_text
    assert "TUNEBAG_CORE_LIB" in windows_text
    assert "USERPROFILE" in windows_text or "%USERPROFILE%" in windows_text


def test_shell_readme_documents_linux_windows_packaging() -> None:
    readme = (REPO_ROOT / "apps" / "shell" / "README.md").read_text()
    assert "package_linux.sh" in readme
    assert "package_windows.sh" in readme
    assert "TUNEBAG_CORE_LIB" in readme or "libtunebag_core" in readme


def test_release_workflow_publishes_linux_and_windows_without_cpython_device() -> None:
    workflow = (REPO_ROOT / ".github" / "workflows" / "release.yml").read_text()
    assert "package_linux.sh" in workflow
    assert "package_windows.sh" in workflow
    assert "linux-tarball" in workflow
    assert "windows-zip" in workflow
    assert "linux-x64.tar.gz" in workflow
    assert "windows-x64.zip" in workflow
    # camera_desktop Linux CMake: gstreamer-1.0 / app / video via pkg-config
    assert "libgstreamer1.0-dev" in workflow
    assert "libgstreamer-plugins-base1.0-dev" in workflow
    assert "bundle_python" not in workflow
    assert "python-3.12.8-embed" not in workflow
    assert "escape hatch" not in workflow.lower()
