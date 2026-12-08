"""Android full-SKU packaging contract (scripts + embed tree; no APK in CI)."""

from __future__ import annotations

import json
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
SHELL = REPO_ROOT / "apps" / "shell"
PLUGIN = SHELL / "macos" / "TunebagDeviceCore"


@pytest.fixture(autouse=True)
def _isolate_bridge(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setenv("TUNEBAG_SHELL_SKIP_BACKGROUND", "1")
    _reset_bridge_for_tests()
    yield
    if bridge_ping():
        bridge_stop()
    _reset_bridge_for_tests()


def test_bundle_and_apk_scripts_exist_and_are_executable() -> None:
    bundle = REPO_ROOT / "scripts" / "bundle_python_android.sh"
    apk = REPO_ROOT / "scripts" / "package_apk_android.sh"
    assert bundle.is_file()
    assert apk.is_file()
    for path in (bundle, apk):
        mode = path.stat().st_mode
        assert mode & (stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH)


def test_bundle_python_android_stages_runtime_without_dev_extra() -> None:
    """Lean APK tree: install \"${ROOT}\" not tunebag[dev]; emit Chaquopy -r file."""
    script = (REPO_ROOT / "scripts" / "bundle_python_android.sh").read_text()
    assert '"${ROOT}[dev]"' not in script
    assert "pip install \\\n  --target" in script or '--target "${SITE_DEST}"' in script
    # Install line must be bare ROOT (runtime), not the [dev] extra.
    assert '  "${ROOT}"' in script
    assert "requirements-chaquopy.txt" in script


def test_android_app_gradle_wires_chaquopy_and_staging_pip() -> None:
    app_gradle = (SHELL / "android" / "app" / "build.gradle").read_text()
    root_gradle = (SHELL / "android" / "build.gradle").read_text()
    assert 'id "com.chaquo.python"' in app_gradle
    assert 'id "com.chaquo.python"' in root_gradle
    assert "requirements-chaquopy.txt" in app_gradle
    assert "TUNEBAG_PYTHON_ANDROID_STAGING" in app_gradle
    assert 'version "3.12"' in app_gradle
    assert 'abiFilters "arm64-v8a"' in app_gradle


def test_python_host_bridge_implements_chaquopy_embed_and_notices() -> None:
    bridge_kt = (
        PLUGIN
        / "android"
        / "src"
        / "main"
        / "kotlin"
        / "dev"
        / "tunebag"
        / "tunebag_device_core"
        / "PythonHostBridge.kt"
    ).read_text()
    assert "AndroidPlatform" in bridge_kt
    assert "Python.start" in bridge_kt
    assert "attachContext" in bridge_kt
    assert "bridge_subscribe_notices" in bridge_kt
    assert "NoticeCallable" in bridge_kt
    assert "Android CPython embed not bundled yet" not in bridge_kt
    plugin_kt = (
        PLUGIN
        / "android"
        / "src"
        / "main"
        / "kotlin"
        / "dev"
        / "tunebag"
        / "tunebag_device_core"
        / "TunebagDeviceCorePlugin.kt"
    ).read_text()
    assert "attachContext" in plugin_kt
    plugin_gradle = (PLUGIN / "android" / "build.gradle").read_text()
    assert "chaquopy_java" in plugin_gradle


def test_device_core_plugin_android_tree_exists() -> None:
    pubspec = (PLUGIN / "pubspec.yaml").read_text()
    assert "android:" in pubspec
    plugin_kt = (
        PLUGIN
        / "android"
        / "src"
        / "main"
        / "kotlin"
        / "dev"
        / "tunebag"
        / "tunebag_device_core"
        / "TunebagDeviceCorePlugin.kt"
    )
    assert plugin_kt.is_file()
    bridge = (
        PLUGIN
        / "android"
        / "src"
        / "main"
        / "kotlin"
        / "dev"
        / "tunebag"
        / "tunebag_device_core"
        / "PythonHostBridge.kt"
    )
    assert bridge.is_file()


def test_shell_android_manifest_foreground_media_service() -> None:
    manifest = SHELL / "android" / "app" / "src" / "main" / "AndroidManifest.xml"
    assert manifest.is_file()
    text = manifest.read_text()
    assert "FOREGROUND_SERVICE" in text
    assert "mediaPlayback" in text
    assert "dev.tunebag.playback" in text or "tunebag" in text.lower()


def test_android_media_session_port_and_main_wiring() -> None:
    port = SHELL / "lib" / "playback" / "audio_service_media_session_port.dart"
    assert port.is_file()
    port_text = port.read_text()
    # audio_service rejects const AudioServiceConfig with ongoing=true and
    # stopForegroundOnPause=false (breaks macOS/iOS/Android compile).
    assert "androidStopForegroundOnPause: false" in port_text
    assert "androidNotificationOngoing: false" in port_text
    main_dart = (SHELL / "lib" / "main.dart").read_text()
    assert "AudioServiceMediaSessionPort" in main_dart
    assert "Platform.isAndroid" in main_dart


def test_device_start_exposes_data_dir_in_dart_channel() -> None:
    channel = (SHELL / "lib" / "device_core" / "device_core_channel.dart").read_text()
    assert "dataDir" in channel
    bag = SHELL / "lib" / "device_bag_layout.dart"
    assert bag.is_file()


def test_packaged_host_contract_origin_fetch_on(tmp_path: Path) -> None:
    path = tmp_path / "pkg"
    bridge_start("PackagedAndroid", data_dir=str(path))
    try:
        caps = json.loads(bridge_invoke_json("capabilities", None))
        assert caps["origin_fetch"] is True
    finally:
        bridge_stop()


def test_android_gradle_declares_full_and_restricted_sku_flavors() -> None:
    gradle = (SHELL / "android" / "app" / "build.gradle").read_text()
    assert 'flavorDimensions += "sku"' in gradle
    assert "full {" in gradle
    assert "restricted {" in gradle


def test_restricted_flavor_manifest_origin_fetch_off() -> None:
    manifest = SHELL / "android" / "app" / "src" / "restricted" / "AndroidManifest.xml"
    assert manifest.is_file()
    text = manifest.read_text()
    assert 'android:name="dev.tunebag.origin_fetch"' in text
    assert 'android:value="false"' in text


def test_full_flavor_manifest_origin_fetch_on() -> None:
    manifest = SHELL / "android" / "app" / "src" / "full" / "AndroidManifest.xml"
    assert manifest.is_file()
    text = manifest.read_text()
    assert 'android:name="dev.tunebag.origin_fetch"' in text
    assert 'android:value="true"' in text


def test_python_host_bridge_start_payload_includes_origin_fetch() -> None:
    bridge_kt = (
        PLUGIN
        / "android"
        / "src"
        / "main"
        / "kotlin"
        / "dev"
        / "tunebag"
        / "tunebag_device_core"
        / "PythonHostBridge.kt"
    ).read_text()
    assert "origin_fetch" in bridge_kt
    plugin_kt = (
        PLUGIN
        / "android"
        / "src"
        / "main"
        / "kotlin"
        / "dev"
        / "tunebag"
        / "tunebag_device_core"
        / "TunebagDeviceCorePlugin.kt"
    ).read_text()
    assert "dev.tunebag.origin_fetch" in plugin_kt


def test_packaged_host_contract_origin_fetch_off(tmp_path: Path) -> None:
    path = tmp_path / "pkg-restricted"
    bridge_start("PackagedAndroidStore", data_dir=str(path), origin_fetch=False)
    try:
        caps = json.loads(bridge_invoke_json("capabilities", None))
        assert caps["origin_fetch"] is False
        headline = json.loads(bridge_invoke_json("cacheSupplyHeadline", "{}"))
        assert headline["kind"] != "origin"
    finally:
        bridge_stop()