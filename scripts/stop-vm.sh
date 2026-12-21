#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
PID_FILE="$ROOT_DIR/tmp/qemu.pid"
QMP_SOCK="$ROOT_DIR/tmp/qmp.sock"

if [[ ! -f "$PID_FILE" ]]; then
    echo "[stop-vm] No PID file found ($PID_FILE); VM does not appear to be running."
    exit 0
fi

PID="$(cat "$PID_FILE")"
if ! kill -0 "$PID" 2>/dev/null; then
    echo "[stop-vm] Stale PID $PID; cleaning up."
    rm -f "$PID_FILE" "$QMP_SOCK"
    exit 0
fi

echo "[stop-vm] Sending graceful shutdown (SIGTERM) to QEMU PID $PID..."
kill -TERM "$PID" || true

for _ in $(seq 1 20); do
    if ! kill -0 "$PID" 2>/dev/null; then
        echo "[stop-vm] QEMU exited cleanly."
        rm -f "$PID_FILE" "$QMP_SOCK"
        exit 0
    fi
    sleep 0.5
done

echo "[stop-vm] Force killing QEMU PID $PID (SIGKILL)..."
kill -KILL "$PID" 2>/dev/null || true
rm -f "$PID_FILE" "$QMP_SOCK"
echo "[stop-vm] Done."
