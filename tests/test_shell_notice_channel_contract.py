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
