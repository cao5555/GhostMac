#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
if [[ "${1:-}" == "--config" ]]; then
    CONFIG_FILE="${2:-$ROOT_DIR/config/local.toml}"
else
    CONFIG_FILE="${1:-$ROOT_DIR/config/local.toml}"
fi
[[ -f "$CONFIG_FILE" ]] || CONFIG_FILE="$ROOT_DIR/config/example.toml"

mkdir -p "$ROOT_DIR/logs" "$ROOT_DIR/tmp" "$ROOT_DIR/vm-copies"
LOG_FILE="$ROOT_DIR/logs/vm-start-$(date +%Y%m%d-%H%M%S).log"
PID_FILE="$ROOT_DIR/tmp/qemu.pid"

log() { echo "[start-vm] $*" | tee -a "$LOG_FILE"; }

# 1. Host RAM safety check: warn if Ollama is running on 16 GB Mac mini.
if pgrep -x ollama >/dev/null 2>&1 || pgrep -f "ollama serve" >/dev/null 2>&1; then
    log "WARNING: Ollama is currently running! Guest VM uses 8 GB RAM on a 16 GB host; consider stopping Ollama to avoid swap thrashing."
fi

# 2. Prevent duplicate VM instances.
if [[ -f "$PID_FILE" ]] && kill -0 "$(cat "$PID_FILE")" 2>/dev/null; then
    log "ERROR: VM is already running (PID $(cat "$PID_FILE")). Run scripts/stop-vm.sh first."
    exit 1
fi

# 3. Parse required keys from TOML (simple flat key reader).
toml_get() {
    local key="$1"
    awk -F'=' -v k="$key" '
        $0 !~ /^[[:space:]]*#/ && $0 !~ /^[[:space:]]*\[/ {
            line = $0
            key_col = $1
            gsub(/^[[:space:]]+|[[:space:]]+$/, "", key_col)
            if (key_col == k) {
                val = substr(line, index(line, "=") + 1)
                sub(/#.*$/, "", val)
                gsub(/^[[:space:]]+|[[:space:]]+$/, "", val)
                gsub(/^"|"$/, "", val)
                print val
                exit
            }
        }
    ' "$CONFIG_FILE"
}

QEMU_BIN="$(toml_get qemu_bin)"
SOURCE_BUNDLE="$(toml_get source_bundle)"
WORK_BUNDLE="$(toml_get work_bundle_dir)"
MANIFEST_FILE="$(toml_get manifest_file)"
AVPBOOTER="$(toml_get avpbooter_bin)"
AUX_IMG="$(toml_get aux_img)"
DISK_IMG="$(toml_get disk_img)"
QMP_SOCK="$(toml_get qmp_socket)"
SERIAL_LOG="$(toml_get serial_log)"
MEM_MB="$(toml_get memory_mb)"
SMP="$(toml_get smp)"
VM_UUID="$(toml_get uuid)"
GUEST_SERIAL="$(toml_get serial)"
GUEST_MODEL="$(toml_get model)"
GUEST_SOC="$(toml_get soc_name)"

# Resolve relative paths against ROOT_DIR
resolve_path() {
    case "$1" in
        /*|\<PLACEHOLDER*) echo "$1" ;;
        *) echo "$ROOT_DIR/${1#./}" ;;
    esac
}

QEMU_BIN="$(resolve_path "$QEMU_BIN")"
SOURCE_BUNDLE="$(resolve_path "$SOURCE_BUNDLE")"
WORK_BUNDLE="$(resolve_path "$WORK_BUNDLE")"
QMP_SOCK="$(resolve_path "$QMP_SOCK")"
SERIAL_LOG="$(resolve_path "$SERIAL_LOG")"

# 4. Guard against placeholders and missing files.
for item in "qemu_bin:$QEMU_BIN" "avpbooter_bin:$AVPBOOTER" "aux_img:$AUX_IMG" "disk_img:$DISK_IMG"; do
    name="${item%%:*}"
    val="${item#*:}"
    if [[ -z "$val" || "$val" == *"<PLACEHOLDER"* ]]; then
        log "ERROR: '$name' is not configured in $CONFIG_FILE (value: '$val'). Copy config/example.toml -> config/local.toml and fill in real paths."
        exit 1
    fi
done

if [[ ! -x "$QEMU_BIN" ]]; then
    log "ERROR: QEMU binary not found or not executable: $QEMU_BIN"
    exit 1
fi

# 5. Enforce fixed 8 GB guest RAM constraint.
if [[ "${MEM_MB:-8192}" != "8192" ]]; then
    log "WARNING: Overriding memory_mb=$MEM_MB -> 8192 (8 GB fixed constraint)."
    MEM_MB=8192
fi

# 6. Verify manifest on source bundle if configured (never modify source bundle).
if [[ -n "$SOURCE_BUNDLE" && "$SOURCE_BUNDLE" != *"<PLACEHOLDER"* && -d "$SOURCE_BUNDLE" ]]; then
    if [[ -f "$SOURCE_BUNDLE/$MANIFEST_FILE" ]]; then
        log "Verifying manifest $SOURCE_BUNDLE/$MANIFEST_FILE ..."
        (cd "$SOURCE_BUNDLE" && shasum -a 256 -c "$MANIFEST_FILE") | tee -a "$LOG_FILE"
    fi
    if [[ ! -d "$WORK_BUNDLE" ]]; then
        log "Cloning read-only source bundle to working copy $WORK_BUNDLE (APFS clonefile)..."
        cp -cR "$SOURCE_BUNDLE" "$WORK_BUNDLE" 2>/dev/null || cp -R "$SOURCE_BUNDLE" "$WORK_BUNDLE"
    fi
fi

# Resolve aux/disk inside WORK_BUNDLE if relative
[[ "$AUX_IMG" != /* ]] && AUX_IMG="$WORK_BUNDLE/$AUX_IMG"
[[ "$DISK_IMG" != /* ]] && DISK_IMG="$WORK_BUNDLE/$DISK_IMG"

for f in "$AVPBOOTER" "$AUX_IMG" "$DISK_IMG"; do
    if [[ ! -f "$f" ]]; then
        log "ERROR: Required VM file missing: $f"
        exit 1
    fi
done

rm -f "$QMP_SOCK"

# Resolve ECID from ecid.txt in WORK_BUNDLE if uuid is not explicitly set
if [[ -z "$VM_UUID" || "$VM_UUID" == *"<PLACEHOLDER"* ]] && [[ -f "$WORK_BUNDLE/ecid.txt" ]]; then
    VM_UUID="$(tr -d '[:space:]' < "$WORK_BUNDLE/ecid.txt")"
fi

MACHINE_OPT="vmapple"
[[ -n "$VM_UUID" && "$VM_UUID" != *"<PLACEHOLDER"* ]] && MACHINE_OPT="${MACHINE_OPT},uuid=${VM_UUID//,/,,}"
[[ -n "$GUEST_SERIAL" && "$GUEST_SERIAL" != *"<PLACEHOLDER"* ]] && MACHINE_OPT="${MACHINE_OPT},serial=${GUEST_SERIAL//,/,,}"
[[ -n "$GUEST_MODEL" && "$GUEST_MODEL" != *"<PLACEHOLDER"* ]] && MACHINE_OPT="${MACHINE_OPT},model=${GUEST_MODEL//,/,,}"
[[ -n "$GUEST_SOC" && "$GUEST_SOC" != *"<PLACEHOLDER"* ]] && MACHINE_OPT="${MACHINE_OPT},soc-name=${GUEST_SOC//,/,,}"

# 7. Launch headless QEMU + HVF (vmapple, single display, zero host windows).
QEMU_ARGS=(
    -name "mac-touch-vm"
    -accel hvf
    -M "$MACHINE_OPT"
    -cpu host
    -m "$MEM_MB"
    -smp "${SMP:-6}"
    -display none
    -bios "$AVPBOOTER"
    -serial "file:$SERIAL_LOG"
    -qmp "unix:$QMP_SOCK,server=on,wait=off"
    -drive "file=$AUX_IMG,if=pflash,format=raw"
    -drive "file=$DISK_IMG,if=pflash,format=raw"
    -drive "file=$AUX_IMG,if=none,id=aux,format=raw"
    -drive "file=$DISK_IMG,if=none,id=root,format=raw"
    -device "vmapple-virtio-blk-pci,variant=aux,drive=aux"
    -device "vmapple-virtio-blk-pci,variant=root,drive=root"
    -nic none
)

if [[ "${DRY_RUN:-0}" == "1" ]]; then
    log "DRY_RUN=1: would execute:"
    printf '  %q' "$QEMU_BIN" "${QEMU_ARGS[@]}" | tee -a "$LOG_FILE"
    echo | tee -a "$LOG_FILE"
    exit 0
fi

log "Starting headless QEMU (vmapple + HVF, 8 GB RAM, -display none)..."
"$QEMU_BIN" "${QEMU_ARGS[@]}" >>"$LOG_FILE" 2>&1 &
QEMU_PID=$!
echo "$QEMU_PID" > "$PID_FILE"
log "VM started with PID $QEMU_PID (QMP: $QMP_SOCK, serial: $SERIAL_LOG)"
