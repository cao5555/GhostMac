#!/usr/bin/env bash
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
PID_FILE="$ROOT_DIR/tmp/vz-vm.pid"
if [[ ! -f "$PID_FILE" ]]; then
    echo "[stop-vz-vm] No PID file found."
    exit 0
fi
PID="$(cat "$PID_FILE")"
if kill -0 "$PID" 2>/dev/null; then
    echo "[stop-vz-vm] Sending SIGTERM to VZ VM PID $PID..."
    kill -TERM "$PID"
    for _ in $(seq 1 30); do
        kill -0 "$PID" 2>/dev/null || break
        sleep 1
    done
    if kill -0 "$PID" 2>/dev/null; then
        echo "[stop-vz-vm] Force killing PID $PID..."
        kill -9 "$PID" 2>/dev/null || true
    fi
fi
rm -f "$PID_FILE"
echo "[stop-vz-vm] Stopped."
