#!/usr/bin/env python3
"""Print Explore (or named Intent) hours + Assignment sizes vs paired Peers.

Usage (repo root, companion bag default ~/.tunebag/laptop):

  PYTHONPATH=src python3 scripts/diagnose_peer_assignments.py
  PYTHONPATH=src python3 scripts/diagnose_peer_assignments.py --bag ~/.tunebag/laptop --intent Explore
  PYTHONPATH=src python3 scripts/diagnose_peer_assignments.py --nudge-peer Tunebag

Does not mutate Catalog unless --nudge-peer is set (POST /api/sync only).
"""

from __future__ import annotations

import argparse
import json
import sqlite3
import sys
from pathlib import Path
from uuid import UUID

from tunebag.projection import CatalogState, load_catalog_snapshot


def _load_state(bag: Path) -> tuple[CatalogState, sqlite3.Connection, str]:
    db = bag / "tunebag.sqlite"
    if not db.is_file():
        raise SystemExit(f"no bag db at {db}")
    con = sqlite3.connect(db)
    me = con.execute("SELECT value FROM meta WHERE key='device_id'").fetchone()
    if me is None:
        raise SystemExit("bag has no device_id meta")
    row = con.execute("SELECT blob FROM catalog_snapshot WHERE id=1").fetchone()
    if row is None:
        raise SystemExit("bag has no catalog_snapshot")
    state = CatalogState()
    load_catalog_snapshot(state, row[0])
    return state, con, me[0]


def _find_intent(state: CatalogState, name_or_id: str):
    try:
        iid = UUID(name_or_id)
        intent = state.intents.get(iid)
        if intent is None:
            raise SystemExit(f"unknown intent id {iid}")
        return intent
    except ValueError:
        matches = [i for i in state.intents.values() if i.name == name_or_id]
        if not matches:
            raise SystemExit(f"unknown intent name {name_or_id!r}")
        if len(matches) > 1:
            raise SystemExit(f"ambiguous intent name {name_or_id!r}")
        return matches[0]


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--bag",
        type=Path,
        default=Path.home() / ".tunebag" / "laptop",
        help="Device bag directory (default: ~/.tunebag/laptop)",
    )
    parser.add_argument(
        "--intent",
        default="Explore",
        help="Intent name or UUID (default: Explore)",
    )
    parser.add_argument(
        "--nudge-peer",
        metavar="NAME_OR_ID",
        help="POST /api/sync to that Peer's Locator (ask them to pull)",
    )
    args = parser.parse_args()

    state, con, me = _load_state(args.bag.resolve())
    intent = _find_intent(state, args.intent)
    locators = {
        device_id: url
        for device_id, url in con.execute("SELECT device_id, url FROM locator_hints")
    }

    print(f"bag: {args.bag}")
    print(f"local device_id: {me}")
    print(f"intent: {intent.name} ({intent.id})")
    seq = state.sequences.get(intent.id)
    print(f"sequence entries: {len(seq.entries) if seq else 0}")
    print()
    print("paired devices / hours / assignment / locator:")
    hours_by = {str(h.device_id): h for h in intent.device_hours}
    for did, device in sorted(state.devices.items(), key=lambda kv: kv[1].name.lower()):
        sid = str(did)
        hours = hours_by.get(sid)
        assignment = state.assignments.get((intent.id, did))
        mix_n = len(assignment.mix_ids) if assignment else None
        budget = hours.budget_seconds if hours else None
        loc = locators.get(sid, "—")
        mark = " (me)" if sid == me else ""
        print(
            f"  {device.name}{mark}  id={sid}\n"
            f"    hours_budget_s={budget}  assignment_mixes={mix_n}  locator={loc}"
        )
        if hours is None and assignment is not None:
            print("    ⚠ assignment exists but device is not in intent.device_hours")
        if hours is not None and (assignment is None or not assignment.mix_ids):
            print("    ⚠ hours set but assignment missing or empty (Peer Playlog/Cache stay empty)")

    if args.nudge_peer:
        raw = args.nudge_peer.strip()
        peer_id = None
        try:
            peer_id = str(UUID(raw))
        except ValueError:
            for did, device in state.devices.items():
                if device.name == raw:
                    peer_id = str(did)
                    break
        if peer_id is None:
            raise SystemExit(f"unknown peer {raw!r}")
        url = locators.get(peer_id)
        if not url:
            raise SystemExit(f"no locator_hint for peer {peer_id}")
        print()
        print(f"nudge {peer_id} at {url}/api/sync …")
        from tunebag.agent import DeviceAgent

        agent = DeviceAgent(Path(args.bag).name, data_dir=args.bag)
        try:
            with agent._http_mtls_client(url, peer_id=UUID(peer_id)) as client:
                resp = client.post(f"{url.rstrip('/')}/api/sync", json={})
            print(f"  HTTP {resp.status_code} {resp.text[:200]}")
            if resp.status_code >= 400:
                sys.exit(1)
            print("  Peer should pull laptop Events (heal empty Assignment + fill).")
        except Exception as exc:
            raise SystemExit(f"nudge failed: {exc}") from exc


if __name__ == "__main__":
    main()
