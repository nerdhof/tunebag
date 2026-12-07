"""Shell Dart section ids must match the host's ViewNoticeBus sections."""

from __future__ import annotations

import re
from pathlib import Path

from tunebag.ui_notices import UIViewSection

_DART = (
    Path(__file__).resolve().parents[1]
    / "apps/shell/lib/device_core/section_notice.dart"
)


def test_dart_shell_section_enum_matches_ui_view_section() -> None:
    source = _DART.read_text()
    body = source.split("enum ShellSection {", 1)[1].split(";", 1)[0]
    dart_ids = re.findall(r"\w+\('([a-z_]+)'\)", body)

    assert dart_ids == [section.value for section in UIViewSection]
