#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
OUT_DIR="$ROOT_DIR/logs/diag-$(date +%Y%m%d-%H%M%S)"
mkdir -p "$OUT_DIR"

{
    echo "=== HOST ==="
    sw_vers
    uname -a
    sysctl -n machdep.cpu.brand_string hw.memsize
    echo "=== OLLAMA ==="
    pgrep -fl ollama || echo "not running"
    echo "=== QEMU ==="
    pgrep -fl qemu-system-aarch64 || echo "not running"
} > "$OUT_DIR/host-info.txt"

cp "$ROOT_DIR"/logs/*.log "$OUT_DIR/" 2>/dev/null || true
echo "[collect-logs] Saved diagnostics to $OUT_DIR"
