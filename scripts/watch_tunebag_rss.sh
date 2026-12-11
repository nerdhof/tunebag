#!/usr/bin/env bash
# HITL: poll Tunebag Shell RSS; on ≥4 GiB jump in ≤10s dump diagnostics.
# Usage: scripts/watch_tunebag_rss.sh
# Optional: TUNEBAG_PID=12345 scripts/watch_tunebag_rss.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT_DIR="$ROOT/.scratch/shell-dogfood"
mkdir -p "$OUT_DIR"
STAMP="$(date +%Y%m%d-%H%M%S)"
LOG="$OUT_DIR/rss-spike-watch-$STAMP.log"
SPIKE_THRESHOLD_KB=$((4 * 1024 * 1024)) # 4 GiB in KiB (ps rss)
WINDOW=10

find_pid() {
  if [[ -n "${TUNEBAG_PID:-}" ]]; then
    echo "$TUNEBAG_PID"
    return
  fi
  # Prefer .app MacOS binary; fall back to any Tunebag process
  pgrep -nf 'Tunebag\.app/Contents/MacOS/Tunebag' 2>/dev/null \
    || pgrep -nf '/Tunebag$' 2>/dev/null \
    || true
}

pid="$(find_pid)"
if [[ -z "$pid" ]]; then
  echo "No Tunebag process found. Launch Debug Shell, then re-run."
  echo "Or: TUNEBAG_PID=<pid> $0"
  exit 2
fi

echo "watching pid=$pid log=$LOG threshold=4GiB window=${WINDOW}s"
echo "Do Fill / Sync / Catalog / play; leave this terminal visible."
echo "watch pid=$pid started $(date -Iseconds)" | tee "$LOG"

rss_of() {
  ps -o rss= -p "$1" 2>/dev/null | tr -d ' ' || echo ""
}

declare -a hist_ts=()
declare -a hist_rss=()

while true; do
  if ! kill -0 "$pid" 2>/dev/null; then
    echo "process $pid exited" | tee -a "$LOG"
    exit 0
  fi
  rss="$(rss_of "$pid")"
  if [[ -z "$rss" ]]; then
    echo "process $pid disappeared" | tee -a "$LOG"
    exit 0
  fi
  now="$(date +%s)"
  now_h="$(date -Iseconds)"
  # GiB for display
  gib="$(awk -v k="$rss" 'BEGIN { printf "%.2f", k/1024/1024 }')"
  echo "$now_h rss_kib=$rss rss_gib=$gib" | tee -a "$LOG"

  hist_ts+=("$now")
  hist_rss+=("$rss")
  # trim to window
  while [[ ${#hist_ts[@]} -gt 1 && $(( now - hist_ts[0] )) -gt $WINDOW ]]; do
    hist_ts=("${hist_ts[@]:1}")
    hist_rss=("${hist_rss[@]:1}")
  done

  if [[ ${#hist_rss[@]} -ge 2 ]]; then
    min="${hist_rss[0]}"
    for v in "${hist_rss[@]}"; do
      if (( v < min )); then min=$v; fi
    done
    delta=$((rss - min))
    if (( delta >= SPIKE_THRESHOLD_KB )); then
      delta_gib="$(awk -v k="$delta" 'BEGIN { printf "%.2f", k/1024/1024 }')"
      echo "SPIKE Δ=${delta_gib} GiB in ≤${WINDOW}s (now ${gib} GiB)" | tee -a "$LOG"
      printf '\a'
      dump="$OUT_DIR/rss-spike-$STAMP-pid${pid}.txt"
      {
        echo "SPIKE $(date -Iseconds) pid=$pid Δ_kib=$delta rss_kib=$rss"
        echo "=== ps ==="
        ps -o pid,rss,vsz,\%mem,command -p "$pid" || true
        echo "=== vmmap -summary (attribute Dart vs Python vs mapped) ==="
        vmmap -summary "$pid" 2>&1 | head -n 120 || true
        echo "=== vmmap blobs/covers/Dart/Python hits ==="
        vmmap "$pid" 2>&1 | grep -E 'blobs|covers|Python|Dart|IOSurface|CG image|MALLOC' | head -n 120 || true
        echo "=== sample 1s (may need sudo / developer tools) ==="
        sample "$pid" 1 2>&1 | tail -n 120 || true
      } | tee "$dump"
      # Also write a dated attribution sibling for issue triage
      if [[ -x "$ROOT/scripts/tunebag_mem_attr.sh" ]]; then
        "$ROOT/scripts/tunebag_mem_attr.sh" "$pid" || true
      fi
      echo "wrote $dump" | tee -a "$LOG"
      echo -n "What were you doing just now? (Fill/Sync/Catalog/play/idle/other): "
      read -r action || action="(no answer)"
      echo "action=$action" | tee -a "$LOG" | tee -a "$dump"
      echo "Spike captured. Continuing watch (Ctrl-C to stop)."
      # reset window so we don't re-trigger immediately
      hist_ts=("$now")
      hist_rss=("$rss")
      STAMP="$(date +%Y%m%d-%H%M%S)"
    fi
  fi
  sleep 1
done
