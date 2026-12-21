"""Domain docs: packaged Flutter Shell uses Device core API; Python companion removed."""

from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[1]
CONTEXT = REPO_ROOT / "CONTEXT.md"
README = REPO_ROOT / "README.md"
ADR_PACKAGING = REPO_ROOT / "docs" / "adr" / "0013-flutter-shell-packaging.md"
ADR_RUST = REPO_ROOT / "docs" / "adr" / "0014-rust-device-core-shell-host.md"


def test_context_shell_uses_device_core_api() -> None:
    text = CONTEXT.read_text(encoding="utf-8")
    assert "**Shell**" in text
    assert "**Device core API**" in text
    assert "origin_fetch" in text
    assert "tunebag-core" in text or "`tunebag-core`" in text
    assert "native clients talking to the local agent" not in text


def test_packaging_adr_records_shell_contract() -> None:
    text = ADR_PACKAGING.read_text(encoding="utf-8")
    for phrase in ("Flutter", "Device core API", "origin_fetch", "Playback split", "~/.tunebag/"):
        assert phrase in text, f"missing {phrase!r} in packaging ADR"
    assert "removed" in text.lower() or "UI listener" in text
    for phrase in ("Shell-over-HTTP", "companion-in-webview"):
        assert phrase.lower() in text.lower()


def test_rust_host_adr_is_rust_only() -> None:
    text = ADR_RUST.read_text(encoding="utf-8")
    assert "Rust" in text
    assert "removed" in text.lower()


def test_ui_actions_is_shell_semantic_contract() -> None:
    ui_actions = (REPO_ROOT / "docs" / "UI-ACTIONS.md").read_text(encoding="utf-8")
    assert "Device core API" in ui_actions
    assert "listener app is the shell" in ui_actions.lower() or "Flutter Shell" in ui_actions
    assert "ShellViewHub" in ui_actions


def test_readme_points_listeners_at_shell() -> None:
    text = README.read_text(encoding="utf-8")
    assert "apps/shell" in text.lower()
    assert "flutter" in text.lower() or "Shell" in text


def test_context_ui_listener_removed() -> None:
    text = CONTEXT.read_text(encoding="utf-8")
    entry = text.split("**UI listener**", 1)[1].split("\n", 1)[0]
    assert "removed" in entry.lower()


def test_no_python_device_package() -> None:
    assert not (REPO_ROOT / "src" / "tunebag").exists()
    assert not (REPO_ROOT / "pyproject.toml").exists()


def test_shell_view_hub_glossary() -> None:
    text = CONTEXT.read_text(encoding="utf-8")
    marker = "- **ShellViewHub**"
    assert marker in text
    entry = text.split(marker, 1)[1].split("\n", 1)[0]
    assert "Device core API" in entry
