"""Domain docs: packaged Flutter Shell uses Device core API, not UI listener."""

from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[1]
CONTEXT = REPO_ROOT / "CONTEXT.md"
ADR_PACKAGING = REPO_ROOT / "docs" / "adr" / "0013-flutter-shell-packaging.md"


def test_context_shell_uses_device_core_api_not_ui_listener() -> None:
    text = CONTEXT.read_text(encoding="utf-8")
    assert "**Shell**" in text
    assert "**Device core API**" in text
    assert "**Device capability**" in text
    assert "origin_fetch" in text
    assert "Product Shell does not use the UI listener" in text or (
        "does not use the UI listener" in text and "Shell" in text
    )
    assert "native clients talking to the local agent" not in text
    assert "future native-client" not in text


def test_packaging_adr_records_shell_contract() -> None:
    text = ADR_PACKAGING.read_text(encoding="utf-8")
    required = (
        "Flutter",
        "Device core API",
        "origin_fetch",
        "Playback split",
        "~/.tunebag/",
        "UI listener",
        "companion",
    )
    for phrase in required:
        assert phrase in text, f"missing {phrase!r} in packaging ADR"
    forbidden = (
        "Shell-over-HTTP",
        "companion-in-webview",
        "webview Shell",
    )
    for phrase in forbidden:
        assert phrase.lower() in text.lower() or phrase.replace("-", " ") in text, (
            f"ADR should explicitly reject {phrase!r}"
        )


def test_ui_actions_scopes_listener_to_companion() -> None:
    ui_actions = (REPO_ROOT / "docs" / "UI-ACTIONS.md").read_text(encoding="utf-8")
    backend = ui_actions.split("## Backend ↔ UI", 1)[1].split("## Reactivity rules", 1)[0]
    assert "Native clients reimplement against this listener/store contract" not in backend
    assert "Device core API" in ui_actions