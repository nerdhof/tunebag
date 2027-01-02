"""Android SKU packaging contract (scripts + scaffold; no APK in CI)."""

from __future__ import annotations

import stat
from pathlib import Path


REPO_ROOT = Path(__file__).resolve().parents[1]
SHELL = REPO_ROOT / "apps" / "shell"
PLUGIN = SHELL / "macos" / "TunebagDeviceCore"


def test_apk_script_exists_and_is_executable() -> None:
    apk = REPO_ROOT / "scripts" / "package_apk_android.sh"
    assert apk.is_file()
    mode = apk.stat().st_mode
    assert mode & (stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH)
    text = apk.read_text()
    assert "bundle_python_android" not in text
    assert "TUNEBAG_PYTHON_ANDROID_STAGING" not in text
    # NDK arm64 core lands in the APK before flutter build (dogfood 07).
    assert "build_tunebag_core" in text
    assert "libtunebag_core.so" in text
    assert "arm64-v8a" in text


def test_android_ndk_core_build_script_exists_and_is_executable() -> None:
    script = REPO_ROOT / "scripts" / "build_tunebag_core_android.sh"
    assert script.is_file()
    mode = script.stat().st_mode
    assert mode & (stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH)
    text = script.read_text()
    assert "aarch64-linux-android" in text
    assert "libtunebag_core.so" in text
    assert "bundled" in text or "bundled-sqlite" in text


def test_android_app_gradle_has_no_chaquopy() -> None:
    app_gradle = (SHELL / "android" / "app" / "build.gradle").read_text()
    settings_gradle = (SHELL / "android" / "settings.gradle").read_text()
    plugin_gradle = (PLUGIN / "android" / "build.gradle").read_text()
    for text in (app_gradle, settings_gradle, plugin_gradle):
        assert "chaquo" not in text.lower()
        assert "chaquopy" not in text.lower()
    assert "requirements-chaquopy" not in app_gradle
    assert "TUNEBAG_PYTHON_ANDROID_STAGING" not in app_gradle
    assert 'abiFilters "arm64-v8a"' in app_gradle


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
    plugin_text = plugin_kt.read_text()
    assert "RustHostBridge()" in plugin_text
    assert "PythonHostBridge" not in plugin_text
    bridge = (
        PLUGIN
        / "android"
        / "src"
        / "main"
        / "kotlin"
        / "dev"
        / "tunebag"
        / "tunebag_device_core"
        / "RustHostBridge.kt"
    )
    assert bridge.is_file()
    bridge_text = bridge.read_text()
    assert "chaquo" not in bridge_text.lower()
    assert "AndroidPlatform" not in bridge_text
    assert "tunebag-core" in bridge_text or "tunebag_core" in bridge_text
    assert "System.loadLibrary" in bridge_text
    assert "originFetch" in bridge_text
    assert not (
        PLUGIN
        / "android"
        / "src"
        / "main"
        / "kotlin"
        / "dev"
        / "tunebag"
        / "tunebag_device_core"
        / "PythonHostBridge.kt"
    ).is_file()


def test_shell_android_manifest_foreground_media_service() -> None:
    manifest = SHELL / "android" / "app" / "src" / "main" / "AndroidManifest.xml"
    assert manifest.is_file()
    text = manifest.read_text()
    assert "FOREGROUND_SERVICE" in text
    assert "mediaPlayback" in text
    assert "dev.tunebag.playback" in text or "tunebag" in text.lower()
    # audio_service init requires AudioServiceActivity (not plain FlutterActivity).
    main_kt = (
        SHELL / "android/app/src/main/kotlin/dev/tunebag/shell/MainActivity.kt"
    ).read_text()
    assert "AudioServiceActivity" in main_kt
    assert "@mipmap/ic_launcher" in text
    adaptive = (
        SHELL / "android/app/src/main/res/mipmap-anydpi-v26/ic_launcher.xml"
    )
    assert adaptive.is_file()
    adaptive_text = adaptive.read_text()
    assert "adaptive-icon" in adaptive_text
    assert "@color/ic_launcher_background" in adaptive_text
    assert "@drawable/ic_launcher_foreground" in adaptive_text
    colors = SHELL / "android/app/src/main/res/values/colors.xml"
    assert colors.is_file()
    assert "ic_launcher_background" in colors.read_text()
    assert (
        SHELL / "android/app/src/main/res/drawable-xxxhdpi/ic_launcher_foreground.png"
    ).is_file()


def test_android_media_session_port_and_main_wiring() -> None:
    port = SHELL / "lib" / "playback" / "audio_service_media_session_port.dart"
    assert port.is_file()
    port_text = port.read_text()
    # audio_service rejects const AudioServiceConfig with ongoing=true and
    # stopForegroundOnPause=false (breaks macOS/iOS/Android compile).
    assert "androidStopForegroundOnPause: false" in port_text
    assert "androidNotificationOngoing: false" in port_text
    # Classic BT AVRCP: square art + one-item queue (see android-bt-cover-art research).
    assert "prepareMediaSessionArt" in port_text
    assert "mediaSessionPlaceholderArt" in port_text
    assert "buildSessionMediaItem" in port_text
    assert "queueIndex: 0" in port_text
    assert "artDownscaleWidth:" not in port_text
    assert "artDownscaleHeight:" not in port_text
    assert "id: metadata.id" in port_text
    art_helper = SHELL / "lib" / "playback" / "media_session_art.dart"
    assert art_helper.is_file()
    art_text = art_helper.read_text()
    assert "kMediaSessionArtEdge = 320" in art_text
    assert "mediaSessionPlaceholderArt" in art_text
    production = (SHELL / "lib" / "playback" / "production_media_session_port.dart").read_text()
    assert "AudioServiceMediaSessionPort.create()" in production
    assert "Platform.isAndroid" in production
    main_dart = (SHELL / "lib" / "main.dart").read_text()
    assert "productionMediaSessionPort" in main_dart


def test_device_start_exposes_data_dir_in_dart_channel() -> None:
    channel = (SHELL / "lib" / "device_core" / "device_core_channel.dart").read_text()
    assert "dataDir" in channel
    bag = SHELL / "lib" / "device_bag_layout.dart"
    assert bag.is_file()



def test_android_gradle_declares_full_and_restricted_sku_flavors() -> None:
    gradle = (SHELL / "android" / "app" / "build.gradle").read_text()
    assert 'flavorDimensions += "sku"' in gradle
    assert "full {" in gradle
    assert "restricted {" in gradle


def test_full_sku_packages_android_ytdlp_engine() -> None:
    """Full APK must ship bionic yt-dlp (jniLibs), not a glibc assets binary."""
    gradle = (SHELL / "android" / "app" / "build.gradle").read_text()
    assert "youtubedl-android:library" in gradle
    assert "fullImplementation" in gradle
    assert "useLegacyPackaging" in gradle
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
    assert "YtdlpAndroidEngine" in plugin_kt
    assert "assets.open(\"yt-dlp\")" not in plugin_kt
    engine = (
        PLUGIN
        / "android"
        / "src"
        / "main"
        / "kotlin"
        / "dev"
        / "tunebag"
        / "tunebag_device_core"
        / "YtdlpAndroidEngine.kt"
    )
    assert engine.is_file()
    engine_text = engine.read_text()
    assert "TUNEBAG_YTDLP_PYTHON" in engine_text
    assert "libpython.so" in engine_text
    assert "libpython.zip.so" in engine_text
    # Own unzip path — do not depend on YoutubeDL Java API (R8/Jackson brittle).
    assert "import com.yausername" not in engine_text
    assert "commons.compress" in engine_text or "ZipFile" in engine_text
    package_sh = (REPO_ROOT / "scripts" / "package_apk_android.sh").read_text()
    assert "bundle_ytdlp_android.sh" in package_sh
    bundle_sh = (REPO_ROOT / "scripts" / "bundle_ytdlp_android.sh").read_text()
    # Official zipapp (not AAR-embedded stale script, not glibc standalone).
    assert "github.com/yt-dlp/yt-dlp/releases" in bundle_sh
    assert "YTDLP_BUNDLE_SHA256" in bundle_sh or "EXPECTED_SHA256" in bundle_sh
    assert "res/raw/ytdlp" not in bundle_sh
    assert "yt-dlp_linux" not in bundle_sh
    proguard = (SHELL / "android" / "app" / "proguard-rules.pro").read_text()
    assert "commons.compress" in proguard
    app_gradle = (SHELL / "android" / "app" / "build.gradle").read_text()
    assert "proguard-rules.pro" in app_gradle





def test_android_plugin_packages_arm64_jni_libs() -> None:
    gradle = (PLUGIN / "android" / "build.gradle").read_text()
    assert 'abiFilters "arm64-v8a"' in gradle
    # Prebuilt NDK .so staged under jniLibs (or sourcedir that Gradle packs).
    assert "jniLibs" in gradle or "jniLibs.srcDirs" in gradle


def test_android_rust_notice_callback_survives_r8() -> None:
    """Pairing flushes notices; JNI must find onNotice after minify (not SAM invoke)."""
    bridge = (
        PLUGIN
        / "android/src/main/kotlin/dev/tunebag/tunebag_device_core/RustHostBridge.kt"
    ).read_text()
    assert "fun onNotice(json: String)" in bridge
    assert "fun interface NoticeCallback" not in bridge
    rules = (PLUGIN / "android" / "consumer-rules.pro").read_text()
    assert "onNotice" in rules
    assert "consumerProguardFiles" in (PLUGIN / "android" / "build.gradle").read_text()



def test_bundle_python_android_script_removed() -> None:
    assert not (REPO_ROOT / "scripts" / "bundle_python_android.sh").exists()


def test_shell_uses_flutter_zxing_not_mobile_scanner() -> None:
    """Pairing QR must not pull Google ML Kit via mobile_scanner (F-Droid)."""
    pubspec = (SHELL / "pubspec.yaml").read_text()
    assert "mobile_scanner" not in pubspec
    assert "flutter_zxing:" in pubspec
    scan = (SHELL / "lib" / "peers" / "pair_scan_page.dart").read_text()
    assert "package:mobile_scanner/" not in scan
    assert "package:flutter_zxing/" in scan


def test_repo_declares_gpl_license() -> None:
    license_text = (REPO_ROOT / "LICENSE").read_text()
    assert "GPL-3.0-or-later" in license_text or "any later version" in license_text
    assert "GNU GENERAL PUBLIC LICENSE" in license_text
    cargo = (REPO_ROOT / "crates" / "tunebag-core" / "Cargo.toml").read_text()
    assert 'license = "GPL-3.0-or-later"' in cargo
    assert (REPO_ROOT / "docs" / "f-droid.md").is_file()
    assert (REPO_ROOT / "docs" / "THIRD_PARTY.md").is_file()
