#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
SOURCE_BUNDLE="${SOURCE_BUNDLE:-$ROOT_DIR/vm-base/macos-27.3-26C5047e}"
WORK_BUNDLE="${WORK_BUNDLE:-$ROOT_DIR/vm-copies/vz-run}"
MANIFEST_FILE="$SOURCE_BUNDLE/manifest.sha256"
PID_FILE="$ROOT_DIR/tmp/vz-vm.pid"
BIN="$ROOT_DIR/tmp/run-vz-vm"

mkdir -p "$ROOT_DIR/logs" "$ROOT_DIR/tmp" "$ROOT_DIR/vm-copies"
LOG_FILE="$ROOT_DIR/logs/vz-vm-$(date +%Y%m%d-%H%M%S).log"

log() { echo "[start-vz-vm] $*" | tee -a "$LOG_FILE"; }

# 1. Ollama RAM warning on 16 GB host
if pgrep -x ollama >/dev/null 2>&1 || pgrep -f "ollama serve" >/dev/null 2>&1; then
    log "WARNING: Ollama is currently running! Guest VM uses 8 GB RAM on a 16 GB host."
fi

# 2. Duplicate instance guard
if [[ -f "$PID_FILE" ]] && kill -0 "$(cat "$PID_FILE")" 2>/dev/null; then
    log "ERROR: VZ VM is already running (PID $(cat "$PID_FILE")). Run scripts/stop-vz-vm.sh first."
    exit 1
fi

# 3. Compile & sign runner if needed
if [[ ! -x "$BIN" || "$ROOT_DIR/scripts/run-vz-vm.swift" -nt "$BIN" ]]; then
    log "Compiling headless VZ runner..."
    swiftc -O "$ROOT_DIR/scripts/run-vz-vm.swift" -o "$BIN"
    xattr -cr "$BIN"
    codesign -s - --entitlements "$ROOT_DIR/tmp/vz.entitlements" --force "$BIN" >> "$LOG_FILE" 2>&1
fi

# 4. Verify read-only source bundle manifest & APFS CoW clone
if [[ -f "$MANIFEST_FILE" ]]; then
    log "Verifying read-only base bundle manifest..."
    (cd "$SOURCE_BUNDLE" && shasum -a 256 -c manifest.sha256) | tee -a "$LOG_FILE"
fi

FIRST_BOOT=0
if [[ ! -d "$WORK_BUNDLE" ]]; then
    log "Cloning base bundle to working copy $WORK_BUNDLE (APFS CoW)..."
    cp -cR "$SOURCE_BUNDLE" "$WORK_BUNDLE"
    FIRST_BOOT=1
fi

EXTRA_ARGS=()
if [[ "$FIRST_BOOT" == "1" || "${FORCE_PROVISION:-0}" == "1" ]]; then
    EXTRA_ARGS+=(--provision)
fi

log "Launching headless macOS 27.3 VM (8192 MB RAM, 6 vCPU, 3024x1964@254ppi, zero host windows)..."
"$BIN" \
    --bundle "$WORK_BUNDLE" \
    --cpus "${SMP:-6}" \
    --memory-mb 8192 \
    --width 3024 \
    --height 1964 \
    --ppi 254 \
    --mac "02:da:7c:00:00:01" \
    "${EXTRA_ARGS[@]}" \
    >> "$LOG_FILE" 2>&1 &

VM_PID=$!
echo "$VM_PID" > "$PID_FILE"
log "VZ VM started with PID $VM_PID (log: $LOG_FILE)"
