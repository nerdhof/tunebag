"""Domain docs: packaged Flutter Shell uses Device core API, not UI listener."""

from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[1]
CONTEXT = REPO_ROOT / "CONTEXT.md"
README = REPO_ROOT / "README.md"
ADR_PACKAGING = REPO_ROOT / "docs" / "adr" / "0013-flutter-shell-packaging.md"
CLI = REPO_ROOT / "src" / "tunebag" / "cli.py"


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
    assert "default listener app is the shell" in ui_actions.lower()


def test_readme_points_listeners_at_shell_before_serve_dev_path() -> None:
    text = README.read_text(encoding="utf-8")
    shell_idx = text.lower().find("apps/shell")
    serve_idx = text.lower().find("tunebag serve")
    assert shell_idx != -1, "README should link packaged Shell docs"
    assert serve_idx != -1, "README should still document serve for developers"
    assert shell_idx < serve_idx, "Shell listener path should appear before tunebag serve"
    assert "development companion" in text.lower() or "develop / debug" in text.lower()


def test_context_ui_listener_retired_as_default_product_ui() -> None:
    text = CONTEXT.read_text(encoding="utf-8")
    assert "Retained until Flutter surface parity" not in text
    assert "development" in text.split("**UI listener**", 1)[1].split("\n", 1)[0].lower()
    boundaries = text.split("## Boundaries", 1)[1]
    assert "Companion UI (**development**)" in boundaries
    playlog = text.split("**Playlog**", 1)[1].split("\n", 2)[0]
    assert "Flutter Shell" in playlog or "product surface" in playlog.lower()


def test_packaging_adr_ui_listener_dev_only_not_interim_product() -> None:
    text = ADR_PACKAGING.read_text(encoding="utf-8")
    assert "until Flutter surface parity" not in text
    assert "development" in text.lower() or "dev" in text.lower()
    lowered = text.lower()
    assert "retired as the default product ui" in lowered or (
        "companion + `tunebag serve` only" in lowered
    )


def test_cli_serve_help_describes_development_companion_ui() -> None:
    text = CLI.read_text(encoding="utf-8")
    assert 'help="Start agent and development companion UI (browser)"' in text
    assert 'help="Start this device\'s agent and web player"' not in text

def _context_term(term: str) -> str:
    """Glossary bullet for ``**term**`` (single line)."""
    text = CONTEXT.read_text(encoding="utf-8")
    marker = f"- **{term}**"
    assert marker in text, f"missing glossary entry {term!r}"
    return text.split(marker, 1)[1].split("\n", 1)[0]


def test_context_defines_shell_view_hub_distinct_from_companion_and_projection() -> None:
    entry = _context_term("ShellViewHub")
    for phrase in (
        "Shell",
        "Device core API",
        "soft",
        "hard",
        "pending",
        "Cache",
        "ViewSnapshotStore",
        "ViewNoticeBus",
        "Catalog projection",
    ):
        assert phrase in entry, f"ShellViewHub entry missing {phrase!r}"
    assert "not Catalog projection" in entry or "not the Catalog projection" in entry
    assert "UI listener" in entry or "SSE" in entry

    store = _context_term("ViewSnapshotStore")
    assert "ShellViewHub" in store
    assert "companion" in store.lower()


def test_ui_actions_cross_links_shell_reactivity_to_shell_view_hub() -> None:
    text = (REPO_ROOT / "docs" / "UI-ACTIONS.md").read_text(encoding="utf-8")
    assert "ShellViewHub" in text
    assert "Device core API" in text
    section = text.split("## Reactivity rules", 1)[1].split("## Out of product UI", 1)[0]
    assert "ShellViewHub" in section
    assert "companion" in section.lower()
    assert "ViewSnapshotStore" in section


def test_shell_view_hub_adds_no_new_adr_and_keeps_packaging_adr() -> None:
    adr_dir = REPO_ROOT / "docs" / "adr"
    for path in adr_dir.glob("*.md"):
        assert "ShellViewHub" not in path.read_text(encoding="utf-8"), path.name
    assert ADR_PACKAGING.exists()
    assert "Device core API" in ADR_PACKAGING.read_text(encoding="utf-8")
