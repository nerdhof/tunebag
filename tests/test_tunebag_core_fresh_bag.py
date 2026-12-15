"""Rust-bootstrapped fresh bag opens in Python and read-only invokes match Python.

Seam: Rust ``CoreSession::start`` on an empty dir (child ``cargo test`` process, so we
never load two SQLite runtimes in one interpreter) -> on-disk bag -> Python Device
core API (``bridge_start`` / ``bridge_invoke``) on the same bag.
"""

from __future__ import annotations

import json
import os
import sqlite3
import subprocess
import sys
from datetime import UTC, datetime, timedelta
from pathlib import Path
from shutil import which
from typing import Any

import pytest
from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec, ed25519
from cryptography.x509.oid import ExtendedKeyUsageOID, NameOID

from tunebag.device_shell_host import (
    _reset_bridge_for_tests,
    bridge_invoke,
    bridge_start,
    bridge_stop,
)
from tunebag.device_tls import tls_cert_fingerprint

REPO_ROOT = Path(__file__).resolve().parents[1]
GOLDEN_METHODS = (
    "capabilities",
    "isMetered",
    "intents",
    "peersSnapshot",
    "cacheSnapshot",
    "cacheSupplyHeadline",
    "playerState",
)

# Keys Rust adds on purpose (honesty about what the core does not port); Python never sends them.
RUST_ONLY_KEYS: dict[str, frozenset[str]] = {"isMetered": frozenset({"supported"})}


def without_rust_only(method: str, value: Any) -> Any:
    drop = RUST_ONLY_KEYS.get(method, frozenset())
    return {k: v for k, v in value.items() if k not in drop} if drop else value


pytestmark = pytest.mark.skipif(which("cargo") is None, reason="cargo not on PATH")


@pytest.fixture(autouse=True)
def _isolate_python_bridge(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setenv("TUNEBAG_SHELL_SKIP_BACKGROUND", "1")
    _reset_bridge_for_tests()
    yield
    _reset_bridge_for_tests()


@pytest.fixture
def rust_fresh_bag(tmp_path: Path) -> tuple[Path, dict[str, Any]]:
    bag = tmp_path / "rust-fresh-bag"  # does not exist yet: Rust must create it
    out = tmp_path / "rust_results.json"
    env = os.environ.copy()
    env["TUNEBAG_FRESH_BAG_DIR"] = str(bag)
    env["TUNEBAG_FRESH_BAG_OUT"] = str(out)
    proc = subprocess.run(
        ["cargo", "test", "-p", "tunebag-core", "--test", "fresh_bag_export"],
        cwd=REPO_ROOT,
        env=env,
        capture_output=True,
        text=True,
    )
    if proc.returncode != 0:
        sys.stderr.write(proc.stdout)
        sys.stderr.write(proc.stderr)
    assert proc.returncode == 0, "rust fresh-bag bootstrap failed"
    return bag, json.loads(out.read_text())


def _meta(bag: Path) -> dict[str, str]:
    conn = sqlite3.connect(str(bag / "tunebag.sqlite"))
    try:
        return dict(conn.execute("SELECT key, value FROM meta"))
    finally:
        conn.close()


def test_rust_bag_layout_matches_python_schema(rust_fresh_bag) -> None:
    bag, rust = rust_fresh_bag
    conn = sqlite3.connect(str(bag / "tunebag.sqlite"))
    try:
        tables = {r[0] for r in conn.execute("SELECT name FROM sqlite_master WHERE type='table'")}
        assert {"meta", "locator_hints", "events", "catalog_snapshot"} <= tables
        # Explore seed writes INTENT_UPSERTED + ASSIGNMENT_SET (no empty SEQUENCE_BUILT).
        assert conn.execute("SELECT COUNT(*) FROM events").fetchone()[0] >= 2
        assert conn.execute("SELECT COUNT(*) FROM locator_hints").fetchone()[0] == 0
        assert conn.execute("PRAGMA journal_mode").fetchone()[0] == "wal"
    finally:
        conn.close()
    meta = _meta(bag)
    assert meta["device_id"] == rust["_start"]["deviceId"]
    assert meta["projection_version"] in {"2", "3", "4"}
    assert int(meta["snapshot_tip_rowid"]) >= 2


def test_rust_identity_is_usable_by_python(rust_fresh_bag) -> None:
    bag, _ = rust_fresh_bag
    meta = _meta(bag)

    # Event-signing keypair: Python loads it, and public matches private.
    private = serialization.load_pem_private_key(meta["private_key_pem"].encode(), password=None)
    assert isinstance(private, ed25519.Ed25519PrivateKey)
    public = serialization.load_pem_public_key(meta["public_key_pem"].encode())
    assert isinstance(public, ed25519.Ed25519PublicKey)
    public.verify(private.sign(b"event-bytes"), b"event-bytes")

    # Device TLS: P-256, self-signed, 10y CA:TRUE pathlen 0, serverAuth+clientAuth,
    # CN tunebag:<name> at first mint, key matches cert.
    cert = x509.load_pem_x509_certificate(meta["tls_cert_pem"].encode())
    tls_key = serialization.load_pem_private_key(meta["tls_key_pem"].encode(), password=None)
    assert isinstance(tls_key, ec.EllipticCurvePrivateKey)
    assert isinstance(tls_key.curve, ec.SECP256R1)
    spki = serialization.Encoding.DER, serialization.PublicFormat.SubjectPublicKeyInfo
    assert cert.public_key().public_bytes(*spki) == tls_key.public_key().public_bytes(*spki)
    cert.public_key().verify(cert.signature, cert.tbs_certificate_bytes, ec.ECDSA(hashes.SHA256()))
    assert cert.subject == cert.issuer
    assert cert.subject.get_attributes_for_oid(NameOID.COMMON_NAME)[0].value == "tunebag:fresh-export"
    assert cert.subject.get_attributes_for_oid(NameOID.ORGANIZATION_NAME)[0].value == "tunebag"
    basic = cert.extensions.get_extension_for_class(x509.BasicConstraints)
    assert basic.critical and basic.value.ca and basic.value.path_length == 0
    eku = cert.extensions.get_extension_for_class(x509.ExtendedKeyUsage).value
    assert set(eku) == {ExtendedKeyUsageOID.SERVER_AUTH, ExtendedKeyUsageOID.CLIENT_AUTH}
    now = datetime.now(UTC)
    assert cert.not_valid_before_utc <= now
    assert timedelta(days=3649) < cert.not_valid_after_utc - now < timedelta(days=3651)
    assert len(tls_cert_fingerprint(meta["tls_cert_pem"])) == 64


def test_python_opens_rust_bag_with_same_device_id_and_reads_seeded_explore(
    rust_fresh_bag,
) -> None:
    bag, rust = rust_fresh_bag
    # Rust already seeded Explore; Python host start is a no-op on a non-empty log.
    started = bridge_start("fresh-export", data_dir=str(bag))
    try:
        assert started["deviceId"] == rust["_start"]["deviceId"]
        assert rust["intents"] == [
            {"id": "00000000-0000-4000-8000-000000000001", "name": "Explore"}
        ]
        for method in GOLDEN_METHODS:
            python_value = bridge_invoke(method, {})
            assert without_rust_only(method, rust[method]) == python_value, method
    finally:
        bridge_stop()


def test_rust_fresh_bag_explore_events_unchanged_after_python_open(
    rust_fresh_bag,
) -> None:
    bag, _ = rust_fresh_bag
    conn = sqlite3.connect(str(bag / "tunebag.sqlite"))
    try:
        before = conn.execute("SELECT COUNT(*) FROM events").fetchone()[0]
    finally:
        conn.close()
    assert before >= 2
    bridge_start("fresh-export", data_dir=str(bag))
    bridge_stop()
    conn = sqlite3.connect(str(bag / "tunebag.sqlite"))
    try:
        after = conn.execute("SELECT COUNT(*) FROM events").fetchone()[0]
    finally:
        conn.close()
    assert after == before
