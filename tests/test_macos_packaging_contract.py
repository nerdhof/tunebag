"""macOS full-SKU packaging contract (scripts + host seam; no DMG in CI)."""

from __future__ import annotations

import shutil
import stat
import subprocess
from pathlib import Path

import pytest

REPO_ROOT = Path(__file__).resolve().parents[1]


def test_dmg_script_exists_and_is_executable() -> None:
    dmg = REPO_ROOT / "scripts" / "package_dmg_macos.sh"
    assert dmg.is_file()
    mode = dmg.stat().st_mode
    assert mode & (stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH)
    assert not (REPO_ROOT / "scripts" / "bundle_python_macos.sh").exists()


def test_device_core_plugin_tree_exists() -> None:
    plugin_root = REPO_ROOT / "apps" / "shell" / "macos" / "TunebagDeviceCore"
    assert (plugin_root / "pubspec.yaml").is_file()
    assert (plugin_root / "macos" / "tunebag_device_core.podspec").is_file()
    classes = plugin_root / "macos" / "Classes"
    assert not (classes / "PythonEmbed.mm").exists()
    assert not (classes / "PythonHostBridge.swift").exists()
    assert (classes / "RustHostBridge.swift").is_file()
    assert (classes / "DeviceCoreHostBridge.swift").is_file()
    assert (classes / "TunebagCoreEmbed.h").is_file()
    podspec = (plugin_root / "macos" / "tunebag_device_core.podspec").read_text()
    assert "TUNEBAG_CORE_BACKEND" not in podspec  # runtime env, not pod
    assert "TUNEBAG_CORE_LIB" in podspec
    assert "Python" not in podspec or "libtunebag_core" in podspec
    assert "s.exclude_files = 'Classes/RustHostStubs.c' unless core_lib.empty?" in podspec
    assert not (plugin_root / "common" / "python_embed.cc").exists()


def test_tunebag_core_workspace_scaffold() -> None:
    assert (REPO_ROOT / "Cargo.toml").is_file()
    assert (REPO_ROOT / "crates" / "tunebag-core" / "include" / "tunebag_core.h").is_file()
    build = REPO_ROOT / "scripts" / "build_tunebag_core.sh"
    assert build.is_file()
    assert build.stat().st_mode & stat.S_IXUSR


def test_shell_pubspec_declares_local_device_core_plugin() -> None:
    pubspec = (REPO_ROOT / "apps" / "shell" / "pubspec.yaml").read_text()
    assert "tunebag_device_core:" in pubspec
    assert "path: macos/TunebagDeviceCore" in pubspec


def test_production_media_session_port_routes_macos_to_audio_service() -> None:
    port = (
        REPO_ROOT / "apps" / "shell" / "lib" / "playback" / "production_media_session_port.dart"
    ).read_text()
    assert "Platform.isMacOS" in port
    assert "AudioServiceMediaSessionPort" in port
    assert "isAndroid || Platform.isIOS || Platform.isMacOS" in port


SELECTION_SWIFT = (
    REPO_ROOT
    / "apps"
    / "shell"
    / "macos"
    / "TunebagDeviceCore"
    / "macos"
    / "Classes"
    / "DeviceCoreBackendSelection.swift"
)

_SELECTION_MAIN = """
func check(
  _ env: String?, linked: Bool, packaged: Bool = false, _ want: DeviceCoreBackendKind
) {
  let got = DeviceCoreBackendSelection.resolve(env: env, coreLinked: { linked }, requireRust: packaged)
  if got != want {
    print("FAIL env=\\(env ?? "nil") linked=\\(linked) packaged=\\(packaged) got=\\(got)")
    exit(1)
  }
}
check(nil, linked: true, .rust)
check("", linked: true, .rust)
check("garbage", linked: true, .rust)
check(nil, linked: false, .rust)
check(nil, linked: false, packaged: true, .rust)
check("python", linked: true, packaged: true, .rust)
check("rust", linked: false, .rust)
if !DeviceCoreBackendSelection.rejectsPython(env: "python") {
  print("FAIL rejectsPython")
  exit(1)
}
if DeviceCoreBackendSelection.rejectsPython(env: "rust") {
  print("FAIL rejectsPython rust")
  exit(1)
}
print("ok")
"""


@pytest.mark.skipif(shutil.which("swiftc") is None, reason="swiftc not on PATH")
def test_backend_selection_is_rust_only(tmp_path: Path) -> None:
    main = tmp_path / "main.swift"
    main.write_text("import Foundation\n" + _SELECTION_MAIN)
    exe = tmp_path / "selection_check"
    build = subprocess.run(
        ["swiftc", "-o", str(exe), str(SELECTION_SWIFT), str(main)],
        capture_output=True,
        text=True,
    )
    assert build.returncode == 0, build.stderr
    run = subprocess.run([str(exe)], capture_output=True, text=True)
    assert run.returncode == 0, run.stdout + run.stderr
    assert run.stdout.strip() == "ok"


def test_make_bridge_is_rust_only() -> None:
    classes = SELECTION_SWIFT.parent
    host = (classes / "DeviceCoreHostBridge.swift").read_text()
    assert "DeviceCoreBackendSelection.resolve" in host
    assert "tunebag_core_ensure_initialized()" in host
    assert "RustHostBridge()" in host
    assert "RejectedPythonHostBridge" in host
    assert "class PythonHostBridge" not in host
    assert "return PythonHostBridge()" not in host


def test_dmg_script_links_and_bundles_the_rust_core_without_python() -> None:
    script = (REPO_ROOT / "scripts" / "package_dmg_macos.sh").read_text()
    assert "RELEASE=1" in script and "build_tunebag_core.sh" in script
    assert "TUNEBAG_CORE_LIB" in script
    assert "@rpath/libtunebag_core.dylib" in script
    assert "Frameworks/libtunebag_core.dylib" in script
    assert "otool" in script and "libtunebag_core" in script
    assert "bundle_python" not in script
    assert "Python.framework" not in script


def test_packaged_build_requires_rust_core() -> None:
    classes = SELECTION_SWIFT.parent
    host = (classes / "DeviceCoreHostBridge.swift").read_text()
    assert "dev.tunebag.require_rust_core" in host
    script = (REPO_ROOT / "scripts" / "package_dmg_macos.sh").read_text()
    assert "dev.tunebag.require_rust_core" in script
