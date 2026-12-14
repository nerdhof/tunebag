"""Every packaged Shell host exposes the section-id EventChannel Dart listens on.

Text-level guard (like the packaging contracts): a host that drops the channel
makes ShellViewHub silently never refresh. Behavior of the push itself is locked
by ``test_device_shell_host_notice_push.py`` and ``test_python_embed_notice_push.py``.
"""

from __future__ import annotations

from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[1]
SHELL = ROOT / "apps/shell"
PLUGIN = SHELL / "macos/TunebagDeviceCore"
CHANNEL = "dev.tunebag/device_core/notices"

HOSTS = {
    "dart": SHELL / "lib/device_core/device_core_channel.dart",
    "macos": PLUGIN / "macos/Classes/TunebagDeviceCorePlugin.swift",
    "ios": PLUGIN / "ios/Classes/TunebagDeviceCorePlugin.swift",
    "android": PLUGIN
    / "android/src/main/kotlin/dev/tunebag/tunebag_device_core/TunebagDeviceCorePlugin.kt",
    "linux": PLUGIN / "linux/tunebag_device_core_plugin.cc",
    "windows": PLUGIN / "windows/tunebag_device_core_plugin.cpp",
}


@pytest.mark.parametrize("host", sorted(HOSTS))
def test_host_declares_notice_channel(host: str) -> None:
    assert CHANNEL in HOSTS[host].read_text(encoding="utf-8")


@pytest.mark.parametrize(
    "host",
    ["macos", "ios", "android", "linux", "windows"],
)
def test_host_declares_system_device_name(host: str) -> None:
    """Shell resolveDeviceName reads OS name via MethodChannel systemDeviceName."""
    text = HOSTS[host].read_text(encoding="utf-8")
    assert "systemDeviceName" in text


@pytest.mark.parametrize("host", ["macos", "android", "linux", "windows"])
def test_host_hops_off_the_python_callback_thread(host: str) -> None:
    text = HOSTS[host].read_text(encoding="utf-8")
    hops = (
        "DispatchQueue.main.async",  # macOS
        "mainHandler.post",  # Android
        "g_idle_add",  # Linux
        "PostMessage",  # Windows
    )
    assert any(h in text for h in hops), f"{host} must marshal to the platform thread"


def test_notice_payload_stays_ids_only() -> None:
    """Hosts forward the JSON string untouched; Dart parser only reads ``section``."""
    dart = (SHELL / "lib/device_core/section_notice.dart").read_text(encoding="utf-8")
    assert "decoded['section']" in dart


# --- Rust host (tunebag-core): notices must not fail closed -------------------------------

CLASSES = PLUGIN / "macos/Classes"
RUST_NOTICE_SYMBOLS = (
    "tunebag_core_bridge_subscribe_notices",
    "tunebag_core_bridge_unsubscribe_notices",
)


def test_rust_header_exports_notice_symbols() -> None:
    header = (ROOT / "crates/tunebag-core/include/tunebag_core.h").read_text(encoding="utf-8")
    assert "tunebag_core_notice_cb" in header
    for symbol in RUST_NOTICE_SYMBOLS:
        assert symbol in header


def test_rust_notice_symbols_are_declared_and_weakly_stubbed_for_macos() -> None:
    """Python-default builds link without libtunebag_core: every symbol Swift uses needs a stub."""
    embed = (CLASSES / "TunebagCoreEmbed.h").read_text(encoding="utf-8")
    stubs = (CLASSES / "RustHostStubs.c").read_text(encoding="utf-8")
    assert "tunebag_core_notice_cb" in embed
    for symbol in RUST_NOTICE_SYMBOLS:
        assert symbol in embed
        assert f"weak)) " in stubs and symbol in stubs


def test_rust_host_bridge_wires_notices_instead_of_throwing() -> None:
    swift = (CLASSES / "RustHostBridge.swift").read_text(encoding="utf-8")
    assert "not implemented in tunebag-core" not in swift
    assert "tunebag_core_bridge_subscribe_notices" in swift
    assert "tunebag_core_bridge_unsubscribe_notices" in swift


def test_android_rust_host_bridge_wires_notices() -> None:
    """Android Kotlin host mirrors macOS: subscribe/unsubscribe over the C ABI."""
    kt = (
        PLUGIN
        / "android/src/main/kotlin/dev/tunebag/tunebag_device_core/RustHostBridge.kt"
    ).read_text(encoding="utf-8")
    assert "subscribeNotices" in kt
    assert "unsubscribeNotices" in kt
    assert "tunebag_core_bridge_subscribe_notices" in kt or "nativeSubscribeNotices" in kt
    assert "not wired" not in kt.lower()
    assert "PythonHostBridge" not in kt
