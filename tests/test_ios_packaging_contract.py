"""iOS restricted-SKU packaging contract (plugin + plist; no IPA in CI)."""

from __future__ import annotations

import stat
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[1]
SHELL = REPO_ROOT / "apps" / "shell"
PLUGIN = SHELL / "macos" / "TunebagDeviceCore"


def _assert_executable(path: Path) -> None:
    assert path.is_file()
    mode = path.stat().st_mode
    assert mode & (stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH)


def test_ios_package_script_exists_and_is_executable() -> None:
    package = REPO_ROOT / "scripts" / "package_ipa_ios.sh"
    _assert_executable(package)
    text = package.read_text()
    assert "flutter build ios" in text or "flutter build ipa" in text
    assert "restricted" in text.lower() or "FLAVOR" in text or "SCHEME" in text


def test_device_core_plugin_declares_ios_platform() -> None:
    pubspec = (PLUGIN / "pubspec.yaml").read_text()
    assert "ios:" in pubspec
    assert (PLUGIN / "ios" / "tunebag_device_core.podspec").is_file()
    plugin_swift = PLUGIN / "ios" / "Classes" / "TunebagDeviceCorePlugin.swift"
    assert plugin_swift.is_file()
    swift = plugin_swift.read_text()
    assert "dev.tunebag/device_core" in swift
    assert "dev.tunebag.origin_fetch" in swift
    assert (PLUGIN / "ios" / "Classes" / "StubHostBridge.swift").is_file()


def test_ios_platform_readme_and_overrides_exist() -> None:
    readme = SHELL / "ios" / "README.md"
    assert readme.is_file()
    text = readme.read_text()
    assert "flutter create" in text
    assert "origin_fetch" in text
    plist = SHELL / "ios" / "overrides" / "Runner" / "Info.plist"
    assert plist.is_file()
    plist_text = plist.read_text()
    assert "UIBackgroundModes" in plist_text
    assert "audio" in plist_text
    assert "dev.tunebag.origin_fetch" in plist_text


def test_ios_sku_configs_restricted_origin_fetch_off() -> None:
    restricted = SHELL / "ios" / "Config" / "Restricted.xcconfig"
    full = SHELL / "ios" / "Config" / "Full.xcconfig"
    assert restricted.is_file()
    assert full.is_file()
    rtext = restricted.read_text()
    assert "dev.tunebag.shell.store" in rtext
    assert "origin_fetch" in rtext.lower() or "ORIGIN_FETCH" in rtext
    assert "false" in rtext.lower() or "NO" in rtext
    ftext = full.read_text()
    assert "dev.tunebag.shell" in ftext


def test_device_bag_layout_includes_ios_sandbox_documents() -> None:
    bag = (SHELL / "lib" / "device_bag_layout.dart").read_text()
    assert "Platform.isIOS" in bag
    assert ".tunebag" in bag


def test_production_media_session_port_routes_ios_to_audio_service() -> None:
    port = (SHELL / "lib" / "playback" / "production_media_session_port.dart").read_text()
    assert "Platform.isIOS" in port
    assert "AudioServiceMediaSessionPort" in port


def test_shell_pubspec_documents_ios_platform() -> None:
    pubspec = (SHELL / "pubspec.yaml").read_text()
    assert "ios" in pubspec.lower()


def test_tunebag_core_ios_bundle_script_documents_blocker() -> None:
    script = REPO_ROOT / "scripts" / "bundle_tunebag_core_ios.sh"
    _assert_executable(script)
    text = script.read_text()
    assert "xcframework" in text.lower() or "static" in text.lower()
    core_readme = (REPO_ROOT / "crates" / "tunebag-core" / "README.md").read_text()
    assert "ios" in core_readme.lower()