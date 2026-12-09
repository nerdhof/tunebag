"""macOS full-SKU packaging contract (scripts + host seam; no DMG in CI)."""

from __future__ import annotations

import json
import os
import shutil
import stat
import subprocess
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
    classes = plugin_root / "macos" / "Classes"
    assert (classes / "PythonEmbed.mm").is_file()
    assert (classes / "RustHostBridge.swift").is_file()
    assert (classes / "DeviceCoreHostBridge.swift").is_file()
    assert (classes / "TunebagCoreEmbed.h").is_file()
    podspec = (plugin_root / "macos" / "tunebag_device_core.podspec").read_text()
    assert "TUNEBAG_CORE_BACKEND" not in podspec  # runtime env, not pod
    assert "TUNEBAG_CORE_LIB" in podspec
    # Linking the dylib drops the weak stubs (an archive listed before the dylib would shadow it).
    assert "s.exclude_files = 'Classes/RustHostStubs.c' unless core_lib.empty?" in podspec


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


def test_packaged_host_contract_origin_fetch_on(tmp_path: Path) -> None:
    path = tmp_path / "pkg"
    bridge_start("Packaged", data_dir=str(path))
    try:
        caps = json.loads(bridge_invoke_json("capabilities", None))
        assert caps["origin_fetch"] is True
    finally:
        bridge_stop()


def test_production_media_session_port_routes_macos_to_audio_service() -> None:
    port = (
        REPO_ROOT / "apps" / "shell" / "lib" / "playback" / "production_media_session_port.dart"
    ).read_text()
    assert "Platform.isMacOS" in port
    assert "AudioServiceMediaSessionPort" in port
    # Production path must not fall through to the desktop stub for macOS.
    assert "isAndroid || Platform.isIOS || Platform.isMacOS" in port

# --- ticket 09: packaged macOS defaults to the Rust Device core (ADR-0014) -------------------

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
// Unset / unrecognised: Rust when libtunebag_core is linked, else the dev Python fallback.
check(nil, linked: true, .rust)
check("", linked: true, .rust)
check("garbage", linked: true, .rust)
check(nil, linked: false, .python)
// A packaged build never falls back: unlinked still picks Rust (start then fails loudly).
check(nil, linked: false, packaged: true, .rust)
check("garbage", linked: false, packaged: true, .rust)
// The escape hatch still works on a packaged build.
check("python", linked: true, packaged: true, .python)
check("python", linked: false, packaged: true, .python)
// The escape hatch always wins; ``rust`` is forced even when unlinked (start then fails loudly).
check("python", linked: true, .python)
check(" Python\\n", linked: true, .python)
check("rust", linked: false, .rust)
check("RUST", linked: true, .rust)
print("ok")
"""


@pytest.mark.skipif(shutil.which("swiftc") is None, reason="swiftc not on PATH")
def test_backend_selection_defaults_to_rust_and_keeps_python_escape_hatch(
    tmp_path: Path,
) -> None:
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


def test_make_bridge_uses_the_selection_policy_and_link_probe() -> None:
    classes = SELECTION_SWIFT.parent
    host = (classes / "DeviceCoreHostBridge.swift").read_text()
    assert "DeviceCoreBackendSelection.resolve" in host
    assert "tunebag_core_ensure_initialized()" in host  # weak stub returns false when unlinked
    assert "RustHostBridge()" in host and "PythonHostBridge()" in host
    # Stubs must keep returning false so an unlinked dev build falls back instead of crashing.
    stubs = (classes / "RustHostStubs.c").read_text()
    assert "bool tunebag_core_ensure_initialized(void) {\n  return false;" in stubs


def test_dmg_script_links_and_bundles_the_rust_core_and_keeps_python() -> None:
    script = (REPO_ROOT / "scripts" / "package_dmg_macos.sh").read_text()
    # Built in release, exported to the pod (linked into the Runner), copied into the app.
    assert "RELEASE=1" in script and "build_tunebag_core.sh" in script
    assert "TUNEBAG_CORE_LIB" in script
    assert "@rpath/libtunebag_core.dylib" in script
    assert "Frameworks/libtunebag_core.dylib" in script
    # The packaged app must prove it links the core; Python stays bundled as the escape hatch.
    assert "otool" in script and "libtunebag_core" in script
    assert "Python.framework" in script


def test_packaged_build_cannot_fall_back_to_python_silently() -> None:
    classes = SELECTION_SWIFT.parent
    host = (classes / "DeviceCoreHostBridge.swift").read_text()
    assert "dev.tunebag.require_rust_core" in host
    assert "requireRust:" in host
    script = (REPO_ROOT / "scripts" / "package_dmg_macos.sh").read_text()
    # The DMG stamps the flag the runtime reads, so an unlinked packaged app fails at start.
    assert "dev.tunebag.require_rust_core" in script


def test_python_escape_hatch_honours_origin_fetch() -> None:
    """ADR-0013: the Python embed passes the SKU flag to ``bridge_start`` (no always-origin-on)."""
    classes = SELECTION_SWIFT.parent
    header = (classes / "PythonEmbed.h").read_text()
    assert "bool origin_fetch" in header
    embed = (classes / "PythonEmbed.mm").read_text()
    assert "bool origin_fetch" in embed
    assert '"origin_fetch"' in embed  # kwarg name of ``device_shell_host.bridge_start``
    swift = (classes / "PythonHostBridge.swift").read_text()
    assert "tunebag_python_bridge_start(name, dataDir, originFetch)" in swift
    host = (classes / "DeviceCoreHostBridge.swift").read_text()
    assert "always origin-on" not in host
