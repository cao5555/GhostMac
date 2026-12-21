#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
KEY="$ROOT_DIR/tmp/debian_id_ed25519"

for pidfile in "$ROOT_DIR/tmp/feeder.pid" "$ROOT_DIR/tmp/debian-vm.pid" "$ROOT_DIR/tmp/gpu-host.pid"; do
  if [[ -f "$pidfile" ]]; then
    PID="$(cat "$pidfile")"
    if kill -0 "$PID" 2>/dev/null; then
      kill "$PID" 2>/dev/null || true
    fi
    rm -f "$pidfile"
  fi
done

pkill -f "mac-touch-feeder" 2>/dev/null || true
pkill -f "ikernel-debian-arm64" 2>/dev/null || true
pkill -f "ikernel-bridge/dist/bin/gpu-host" 2>/dev/null || true
echo "[stop-ikernel-stack] Stopped feeder, Debian VM, and gpu-host."
