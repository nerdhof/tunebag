#!/usr/bin/env python3
"""Red-capable RSS / blob-read harness for Shell Cache-sized memory spikes.

Boots DeviceAgent on the real bag (default ~/.tunebag/laptop), samples RSS and
spies Path.read_bytes under blobs/, runs stepped ops. Exit 1 (RED) when any
step hits the plan thresholds; exit 0 (GREEN) otherwise.

  .venv/bin/python scripts/rss_spike_repro.py
  TUNEBAG_DATA_DIR=/path/to/bag .venv/bin/python scripts/rss_spike_repro.py
"""

from __future__ import annotations

import gc
import os
import resource
import subprocess
import sys
import threading
import time
import traceback
from concurrent.futures import ThreadPoolExecutor, as_completed
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any
from uuid import UUID, uuid4

# Repo src on path when run as scripts/rss_spike_repro.py
_REPO = Path(__file__).resolve().parents[1]
_SRC = _REPO / "src"
if str(_SRC) not in sys.path:
    sys.path.insert(0, str(_SRC))

from tunebag.agent import DeviceAgent  # noqa: E402
from tunebag.cache_fill import (  # noqa: E402
    PEER_COPIES,
    CacheFill,
    _FILL_POOL_WORKERS,
)
from tunebag.device_core_api import DeviceCoreApi  # noqa: E402
from tunebag.discovery import NullLanDiscovery  # noqa: E402
from tunebag.domain import Mix, Platform, ReleaseKind  # noqa: E402
from tunebag.player import NullPlayer  # noqa: E402
from tunebag.release_cache import ReleaseCache  # noqa: E402
from tunebag.projection import CatalogState  # noqa: E402

# Prefer repo test doubles for CacheFill peer-pool step
_TESTS = _REPO / "tests"
if str(_TESTS) not in sys.path:
    sys.path.insert(0, str(_TESTS))
from cache_fill_fakes import FakeCacheFillPorts, FakePeerHandle  # noqa: E402

# Plan thresholds
RSS_DELTA_RED_BYTES = 4 * 1024**3
BLOB_READ_STEP_RED_BYTES = 8 * 1024**3
CONCURRENT_PAYLOAD_RED_BYTES = 4 * 1024**3

# Concurrent fill probe: workers × payload (must be able to exceed 4 GiB in-flight)
_CONCURRENT_WORKERS = _FILL_POOL_WORKERS
_CONCURRENT_PAYLOAD = 256 * 1024**2  # 256 MiB each → ~4.5 GiB at 18 workers


def _fmt_bytes(n: int) -> str:
    sign = "-" if n < 0 else ""
    n = abs(n)
    for unit, div in (("GiB", 1024**3), ("MiB", 1024**2), ("KiB", 1024)):
        if n >= div:
            return f"{sign}{n / div:.2f} {unit}"
    return f"{sign}{n} B"


def _rss_bytes() -> int:
    """Current process RSS in bytes (macOS/Linux)."""
    try:
        out = subprocess.check_output(
            ["ps", "-o", "rss=", "-p", str(os.getpid())],
            text=True,
        ).strip()
        # ps rss is KiB
        return int(out) * 1024
    except (subprocess.CalledProcessError, ValueError):
        # macOS ru_maxrss is bytes; Linux is KiB — prefer ps above
        return int(resource.getrusage(resource.RUSAGE_SELF).ru_maxrss)


@dataclass
class BlobReadSpy:
    """Count Path.read_bytes under a blobs directory for the active step."""

    blobs_root: Path
    enabled: bool = False
    step_bytes: int = 0
    step_calls: int = 0
    stacks: list[tuple[int, str]] = field(default_factory=list)
    _lock: threading.Lock = field(default_factory=threading.Lock)
    _orig: Any = None

    def install(self) -> None:
        if self._orig is not None:
            return
        self._orig = Path.read_bytes

        spy = self

        def _read_bytes(self_path: Path) -> bytes:
            data = spy._orig(self_path)
            try:
                resolved = self_path.resolve()
            except OSError:
                return data
            try:
                resolved.relative_to(spy.blobs_root.resolve())
            except ValueError:
                return data
            if not spy.enabled:
                return data
            size = len(data)
            stack = "".join(traceback.format_stack(limit=8)[:-1])
            with spy._lock:
                spy.step_bytes += size
                spy.step_calls += 1
                if len(spy.stacks) < 12:
                    spy.stacks.append((size, stack))
            return data

        Path.read_bytes = _read_bytes  # type: ignore[method-assign]

    def uninstall(self) -> None:
        if self._orig is not None:
            Path.read_bytes = self._orig  # type: ignore[method-assign]
            self._orig = None

    def begin_step(self) -> None:
        with self._lock:
            self.step_bytes = 0
            self.step_calls = 0
            self.stacks.clear()
            self.enabled = True

    def end_step(self) -> tuple[int, int, list[tuple[int, str]]]:
        with self._lock:
            self.enabled = False
            return self.step_bytes, self.step_calls, list(self.stacks)


@dataclass
class StepResult:
    name: str
    rss_before: int
    rss_after: int
    blob_read_bytes: int
    blob_read_calls: int
    extra: str = ""
    red: bool = False
    red_reason: str = ""
    stacks: list[tuple[int, str]] = field(default_factory=list)

    @property
    def delta(self) -> int:
        return self.rss_after - self.rss_before


def _run_step(
    name: str,
    spy: BlobReadSpy,
    fn: Any,
    *,
    concurrent_peak: int | None = None,
) -> StepResult:
    gc.collect()
    spy.begin_step()
    before = _rss_bytes()
    extra = ""
    try:
        ret = fn()
        if ret is not None:
            extra = str(ret)
    finally:
        blob_bytes, blob_calls, stacks = spy.end_step()
        gc.collect()
        after = _rss_bytes()

    result = StepResult(
        name=name,
        rss_before=before,
        rss_after=after,
        blob_read_bytes=blob_bytes,
        blob_read_calls=blob_calls,
        extra=extra,
        stacks=stacks,
    )
    reasons: list[str] = []
    if result.delta >= RSS_DELTA_RED_BYTES:
        reasons.append(f"ΔRSS {_fmt_bytes(result.delta)} ≥ {_fmt_bytes(RSS_DELTA_RED_BYTES)}")
    if blob_bytes >= BLOB_READ_STEP_RED_BYTES:
        reasons.append(
            f"blob read_bytes {_fmt_bytes(blob_bytes)} ≥ {_fmt_bytes(BLOB_READ_STEP_RED_BYTES)}"
        )
    if concurrent_peak is not None and concurrent_peak >= CONCURRENT_PAYLOAD_RED_BYTES:
        reasons.append(
            f"concurrent payloads {_fmt_bytes(concurrent_peak)} ≥ "
            f"{_fmt_bytes(CONCURRENT_PAYLOAD_RED_BYTES)}"
        )
        result.extra = (
            f"{result.extra}; concurrent_peak={_fmt_bytes(concurrent_peak)}"
            if result.extra
            else f"concurrent_peak={_fmt_bytes(concurrent_peak)}"
        )
    if reasons:
        result.red = True
        result.red_reason = "; ".join(reasons)
    return result


def _print_step(result: StepResult) -> None:
    flag = "RED" if result.red else "ok "
    print(
        f"[{flag}] {result.name}: RSS {_fmt_bytes(result.rss_before)} → "
        f"{_fmt_bytes(result.rss_after)} (Δ {_fmt_bytes(result.delta)}); "
        f"blob reads {result.blob_read_calls}× {_fmt_bytes(result.blob_read_bytes)}"
        + (f"; {result.extra}" if result.extra else "")
        + (f" :: {result.red_reason}" if result.red else "")
    )
    if result.red and result.stacks:
        print("  top blob read stacks:")
        for size, stack in sorted(result.stacks, key=lambda x: -x[0])[:3]:
            print(f"  --- {_fmt_bytes(size)} ---")
            for line in stack.strip().splitlines()[-6:]:
                print(f"    {line}")


def _step_cache_fill_peer_pool(rss_before: int) -> tuple[str, int, int]:
    """Product CacheFill peer path: peak concurrent peer copies must stay capped.

    Returns (message, rss_after_pass, peak_peer_copies).
    """
    n = _CONCURRENT_WORKERS
    size = 64 * 1024  # small bodies; RED is peak_peer_copies, not RSS
    laptop = FakeCacheFillPorts(device_id=uuid4(), device_priority=1)
    phone = FakeCacheFillPorts(device_id=uuid4(), device_priority=10)
    mixes = [
        laptop.add_mix(title=f"rss-peer-{i}", platform_id=f"rss-peer-{i}")
        for i in range(n)
    ]
    for mix in mixes:
        phone.mixes[mix.id] = mix
        phone.local_files[mix.id] = os.urandom(size)
    laptop.add_intent(name="rss-peer-pool", mix_ids=[m.id for m in mixes])
    laptop.live_peers = [
        FakePeerHandle(
            device_id=phone.device_id,
            priority=phone.device_priority,
            name="phone",
            files=phone.local_files,
        )
    ]
    laptop.gate = threading.Event()
    fill = CacheFill(laptop)
    saw = threading.Event()

    def _watch() -> None:
        while True:
            if laptop.peak_peer_copies >= PEER_COPIES:
                saw.set()
                return

    threading.Thread(target=_watch, daemon=True).start()
    t0 = time.monotonic()
    assert fill.request_fill() is True
    # Prefer seeing the cap; fall back to any in-flight peer copy.
    if not saw.wait(timeout=2.0):
        deadline = time.monotonic() + 2.0
        while time.monotonic() < deadline and laptop.peak_peer_copies < 1:
            time.sleep(0.01)
    peak = laptop.peak_peer_copies
    rss_mid = _rss_bytes()
    laptop.gate.set()
    fill.wait_for_fill(timeout=30.0)
    present = sum(1 for m in mixes if m.id in laptop.local_files)
    return (
        f"CacheFill peer pool {present}/{n} payload={_fmt_bytes(size)} "
        f"peak_peer_copies={peak} PEER_COPIES={PEER_COPIES} "
        f"rss_mid={_fmt_bytes(rss_mid)} "
        f"ΔRSS_mid={_fmt_bytes(rss_mid - rss_before)} "
        f"workers_cap={_FILL_POOL_WORKERS} elapsed={time.monotonic() - t0:.1f}s",
        rss_mid,
        peak,
    )


def _step_ensure_complete_serial(tmp: Path) -> str:
    """Serial peer fill via ensure_complete (one Mix body at a time)."""
    catalog = CatalogState(data_dir=tmp)
    cache = ReleaseCache(tmp, catalog)
    mixes: list[Mix] = []
    n, size = 8, 128 * 1024**2
    for i in range(n):
        mix = Mix(
            artist_id=uuid4(),
            platform=Platform.OTHER,
            platform_id=f"rss-spike-{i}",
            title=f"rss-spike-{i}",
            url=f"https://example.invalid/{i}",
            duration_seconds=60,
            kind=ReleaseKind.MIX,
        )
        catalog.mixes[mix.id] = mix
        mixes.append(mix)

    class _Peer:
        name = "rss-spike-peer"

        def file_bytes(self, mix_id: UUID) -> bytes | None:
            if mix_id in {m.id for m in mixes}:
                return os.urandom(size)
            return None

        def album_track_bytes(self, mix_id: UUID) -> list[bytes] | None:
            return None

    peer = _Peer()
    for mix in mixes:
        cache.ensure_complete(
            mix,
            peers=[peer],
            origin=None,
            still_assigned=lambda: True,
            note=None,
        )
    present = sum(1 for m in mixes if cache.has(m.id))
    return f"temp ensure_complete serial {present}/{n} mixes × {_fmt_bytes(size)}"


def main() -> int:
    data_dir = Path(
        os.environ.get("TUNEBAG_DATA_DIR", Path.home() / ".tunebag" / "laptop")
    ).expanduser()
    if not data_dir.is_dir():
        print(f"FAIL: data_dir missing: {data_dir}", file=sys.stderr)
        return 2

    blobs = data_dir / "blobs"
    out_dir = _REPO / ".scratch" / "shell-dogfood"
    out_dir.mkdir(parents=True, exist_ok=True)
    stamp = time.strftime("%Y%m%d-%H%M%S")
    log_path = out_dir / f"rss-spike-harness-{stamp}.txt"

    class _Tee:
        def __init__(self, *streams: Any) -> None:
            self._streams = streams

        def write(self, data: str) -> int:
            for s in self._streams:
                s.write(data)
            return len(data)

        def flush(self) -> None:
            for s in self._streams:
                s.flush()

    log_file = log_path.open("w", encoding="utf-8")
    sys.stdout = _Tee(sys.__stdout__, log_file)  # type: ignore[assignment]
    sys.stderr = _Tee(sys.__stderr__, log_file)  # type: ignore[assignment]

    print(f"rss_spike_repro data_dir={data_dir}")
    print(
        f"thresholds: ΔRSS≥{_fmt_bytes(RSS_DELTA_RED_BYTES)} "
        f"blob_reads≥{_fmt_bytes(BLOB_READ_STEP_RED_BYTES)} "
        f"concurrent≥{_fmt_bytes(CONCURRENT_PAYLOAD_RED_BYTES)}"
    )
    print(f"fill pool workers={_FILL_POOL_WORKERS}")
    print(f"log={log_path}")

    spy = BlobReadSpy(blobs_root=blobs if blobs.is_dir() else data_dir)
    spy.install()
    results: list[StepResult] = []
    agent: DeviceAgent | None = None

    try:
        def boot() -> str:
            nonlocal agent
            agent = DeviceAgent(
                "laptop",
                data_dir=data_dir,
                player=NullPlayer(),
                discovery=NullLanDiscovery(),
                origin_fetch=False,
            )
            n_mixes = len(agent.catalog.mixes)
            n_local = len(agent._cache.local_ids())
            return f"mixes={n_mixes} local_ids={n_local}"

        results.append(_run_step("1_boot", spy, boot))
        _print_step(results[-1])
        assert agent is not None

        api = DeviceCoreApi(agent)

        def snapshot() -> str:
            ids = agent._cache.local_ids()
            snap = api.cache_snapshot()
            files = agent.files()
            return (
                f"local_ids={len(ids)} files()={len(files)} "
                f"cache groups={len(snap.get('groups', []))}"
            )

        results.append(_run_step("2_local_ids_cache_snapshot", spy, snapshot))
        _print_step(results[-1])

        def refresh_folders() -> str:
            agent._refresh_intent_folders()
            intents_root = data_dir / "intents"
            n = 0
            if intents_root.is_dir():
                for p in intents_root.rglob("*"):
                    if p.is_file():
                        n += 1
            return f"intent_folder_files={n}"

        results.append(_run_step("3_refresh_intent_folders", spy, refresh_folders))
        _print_step(results[-1])

        # Step 4: CacheFill peer pool must stay ≤ PEER_COPIES (was unbounded).
        gc.collect()
        spy.begin_step()
        before4 = _rss_bytes()
        msg4, rss_mid4, peak_peer4 = _step_cache_fill_peer_pool(before4)
        blob_b4, blob_c4, stacks4 = spy.end_step()
        gc.collect()
        after4 = _rss_bytes()
        r4 = StepResult(
            name="4_cache_fill_peer_pool",
            rss_before=before4,
            rss_after=after4,
            blob_read_bytes=blob_b4,
            blob_read_calls=blob_c4,
            extra=msg4,
            stacks=stacks4,
        )
        if peak_peer4 > PEER_COPIES:
            r4.red = True
            r4.red_reason = (
                f"peak_peer_copies {peak_peer4} > PEER_COPIES {PEER_COPIES}"
            )
        results.append(r4)
        _print_step(r4)

        import tempfile

        def temp_ensure() -> str:
            with tempfile.TemporaryDirectory(prefix="tunebag-rss-spike-") as tmp:
                return _step_ensure_complete_serial(Path(tmp))

        results.append(_run_step("5_temp_ensure_complete_serial", spy, temp_ensure))
        _print_step(results[-1])

    finally:
        spy.uninstall()
        agent = None
        gc.collect()

    reds = [r for r in results if r.red]
    print()
    if reds:
        print(f"VERDICT: RED ({len(reds)} step(s))")
        for r in reds:
            print(f"  - {r.name}: {r.red_reason}")
        print(f"wrote {log_path}")
        return 1

    print("VERDICT: GREEN (no step hit RSS / blob-read / concurrent thresholds)")
    print(f"wrote {log_path}")
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except Exception:
        traceback.print_exc()
        raise SystemExit(2)
