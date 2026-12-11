#!/usr/bin/env bash
# Attribute Tunebag.app memory: Dart / Python / mapped blobs / other.
# Usage: scripts/tunebag_mem_attr.sh [pid]
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT_DIR="$ROOT/.scratch/shell-dogfood"
mkdir -p "$OUT_DIR"
STAMP="$(date +%Y%m%d-%H%M%S)"

pid="${1:-}"
if [[ -z "$pid" ]]; then
  pid="$(pgrep -nf 'Tunebag\.app/Contents/MacOS/Tunebag' 2>/dev/null || true)"
fi
if [[ -z "$pid" ]]; then
  echo "No Tunebag.app process. Pass pid or launch Shell first."
  exit 2
fi

out="$OUT_DIR/mem-attr-$STAMP-pid${pid}.txt"
{
  echo "tunebag_mem_attr $(date -Iseconds) pid=$pid"
  echo "=== ps ==="
  ps -o pid,rss,vsz,\%mem,command -p "$pid" || true
  echo
  echo "=== vmmap -summary ==="
  vmmap -summary "$pid" 2>&1 || true
  echo
  echo "=== vmmap regions touching blobs/covers (sample) ==="
  vmmap "$pid" 2>&1 | grep -E 'blobs|covers|Python|Dart|IOSurface|CG image|MALLOC|mapped file' | head -n 200 || true
  echo
  echo "=== footprint (if available) ==="
  footprint -p "$pid" 2>&1 | head -n 60 || true
} | tee "$out"

echo "wrote $out"
