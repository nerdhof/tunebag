"""iOS restricted-SKU packaging contract (plugin + xcframework + release.yml)."""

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
    assert "flutter build ipa" in text or "build ipa" in text
    assert "Restricted" in text or "SCHEME" in text
    assert "bundle_tunebag_core_ios.sh" in text
    assert "ci_prepare_shell_ios.sh" in text
    assert "VERSION" in text
    assert "TunebagCore.xcframework" in text


def test_ci_prepare_shell_ios_exists() -> None:
    prepare = REPO_ROOT / "scripts" / "ci_prepare_shell_ios.sh"
    _assert_executable(prepare)
    text = prepare.read_text()
    assert "flutter create" in text
    assert "Restricted.xcconfig" in text
    assert "overrides" in text


def test_ci_import_apple_signing_exists() -> None:
    script = REPO_ROOT / "scripts" / "ci_import_apple_signing.sh"
    _assert_executable(script)
    text = script.read_text()
    assert "APPLE_CERTIFICATE_BASE64" in text
    assert "APPLE_PROVISIONING_PROFILE_BASE64" in text
    assert "APPLE_TEAM_ID" in text


def test_device_core_plugin_declares_ios_rust_host() -> None:
    pubspec = (PLUGIN / "pubspec.yaml").read_text()
    assert "ios:" in pubspec
    podspec = (PLUGIN / "ios" / "tunebag_device_core.podspec").read_text()
    assert "TunebagCore.xcframework" in podspec or "vendored_frameworks" in podspec
    plugin_swift = PLUGIN / "ios" / "Classes" / "TunebagDeviceCorePlugin.swift"
    assert plugin_swift.is_file()
    swift = plugin_swift.read_text()
    assert "dev.tunebag/device_core" in swift
    assert "dev.tunebag.origin_fetch" in swift
    assert "RustHostBridge" in swift
    assert (PLUGIN / "ios" / "Classes" / "RustHostBridge.swift").is_file()
    assert (PLUGIN / "ios" / "Classes" / "TunebagCoreEmbed.h").is_file()
    assert (PLUGIN / "ios" / "Classes" / "TunebagLanDiscovery.swift").is_file()
    assert not (PLUGIN / "ios" / "Classes" / "StubHostBridge.swift").exists()


def test_ios_platform_readme_and_overrides_exist() -> None:
    readme = SHELL / "ios" / "README.md"
    assert readme.is_file()
    text = readme.read_text()
    assert "flutter create" in text or "ci_prepare_shell_ios" in text
    assert "origin_fetch" in text
    assert "APPLE_CERTIFICATE_BASE64" in text
    plist = SHELL / "ios" / "overrides" / "Runner" / "Info.plist"
    assert plist.is_file()
    plist_text = plist.read_text()
    assert "UIBackgroundModes" in plist_text
    assert "audio" in plist_text
    assert "dev.tunebag.origin_fetch" in plist_text
    assert "NSBonjourServices" in plist_text
    assert "NSLocalNetworkUsageDescription" in plist_text
    assert "dev.tunebag.require_rust_core" in plist_text
    assert (SHELL / "ios" / "ExportOptions-development.plist").is_file()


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


def test_tunebag_core_ios_bundle_script_builds_xcframework() -> None:
    script = REPO_ROOT / "scripts" / "bundle_tunebag_core_ios.sh"
    _assert_executable(script)
    text = script.read_text()
    assert "xcframework" in text.lower()
    assert "create-xcframework" in text
    assert "build_tunebag_core_ios.sh" in text
    build = REPO_ROOT / "scripts" / "build_tunebag_core_ios.sh"
    _assert_executable(build)
    build_text = build.read_text()
    assert "aarch64-apple-ios" in build_text
    assert "staticlib" in build_text.lower() or "bundled-sqlite" in build_text
    core_readme = (REPO_ROOT / "crates" / "tunebag-core" / "README.md").read_text()
    assert "ios" in core_readme.lower()
    assert "TunebagCore.xcframework" in core_readme
    cargo = (REPO_ROOT / "crates" / "tunebag-core" / "Cargo.toml").read_text()
    assert "staticlib" in cargo
    assert 'target_os = "ios"' in cargo


def test_release_workflow_keeps_ios_job_parked_until_apple_secrets() -> None:
    """iOS CI is wired but disabled (if: false) so missing secrets do not block v*."""
    workflow = (REPO_ROOT / ".github" / "workflows" / "release.yml").read_text()
    assert "package_ipa_ios.sh" in workflow
    assert "ios-ipa" in workflow
    assert "tunebag-shell-ios-restricted" in workflow
    assert "ci_import_apple_signing.sh" in workflow
    assert "APPLE_CERTIFICATE_BASE64" in workflow
    # Job must stay parked (not in release needs) until Developer Program secrets exist.
    assert "if: false" in workflow
    release_needs = next(
        line for line in workflow.splitlines() if line.strip().startswith("needs:") and "macos" in line
    )
    assert "ios" not in release_needs
    assert "release-assets/ios-ipa" not in workflow.split("fail_on_unmatched_files")[0].split("files:")[-1]
