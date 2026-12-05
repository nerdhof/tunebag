"""ViewSnapshotStore facade unit tests (Node; no browser).

Issue 01 (view-snapshot-store): pending isolation, clear-on-apply, failure drop,
soft vs hard intake, section patch vs replace — driven at the public facade seam.

Issue 01 (companion-paint-seam): required apply strength, typed view causes
(pending / replaceSoft / replaceHard / patch), pending clear-on-apply, patch
does not clear pending — still facade-only, no DOM assertions.
"""

from __future__ import annotations

import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
TEST_FILE = ROOT / "tests" / "js" / "view_snapshot_store.test.mjs"


def test_view_snapshot_store_facade_node_suite() -> None:
    result = subprocess.run(
        ["node", "--test", str(TEST_FILE)],
        cwd=ROOT,
        capture_output=True,
        text=True,
        check=False,
    )
    if result.returncode != 0:
        sys.stdout.write(result.stdout)
        sys.stderr.write(result.stderr)
    assert result.returncode == 0, "ViewSnapshotStore facade node tests failed"
