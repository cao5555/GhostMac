#!/usr/bin/env bash
set -euo pipefail

# Launch GhostMac in Native Local macOS Window Mode (no Android tablet required).
# Uses the exact same dual zero-copy NVDIMM + Apple Silicon Metal gpu-host backend,
# rendering directly via CAMetalLayer (< 1 ms local latency, zero VideoToolbox encode).

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
BRIDGE_DIR="$ROOT_DIR/ikernel-bridge"
KEY="$ROOT_DIR/tmp/debian_id_ed25519"
WINDOW_BIN="$ROOT_DIR/feeder/.build/release/ghostmac-window"
PROFILE="${PROFILE:-mbp14-touch}"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --profile) PROFILE="$2"; shift 2 ;;
    --list-profiles) python3 "$ROOT_DIR/scripts/load-profile.py" --list; exit 0 ;;
    *) shift ;;
  esac
done
eval "$(python3 "$ROOT_DIR/scripts/load-profile.py" --profile "$PROFILE" --shell)"
echo "[start-local-window] Profile: $PROFILE_NAME ($PROFILE_MODEL / $PROFILE_CPU_BRAND / ${PROFILE_PANEL_WIDTH}x${PROFILE_PANEL_HEIGHT}@${PROFILE_PANEL_PPI})"

mkdir -p "$ROOT_DIR/logs" "$ROOT_DIR/tmp"

if [ ! -x "$WINDOW_BIN" ]; then
  echo "[start-local-window] Building ghostmac-window (Release)..."
  (cd "$ROOT_DIR/feeder" && swift build -c release --product ghostmac-window)
fi

if pgrep -x ollama >/dev/null 2>&1; then
  echo "[WARNING] Ollama is currently running. On a 16 GB Mac, consider stopping Ollama to preserve memory headroom."
fi

# 1. Start native macOS gpu-host (KosmicKrisp -> Apple Silicon Metal, dual NVDIMM SHM)
export MACTOUCH_GPU_REGION_SHM="$ROOT_DIR/tmp/mactouch-gpu-region.bin"
export MACTOUCH_GPU_SHM="$ROOT_DIR/tmp/mactouch-gpu-surface-ram.bin"
if ! pgrep -f "ikernel-bridge/dist/bin/gpu-host" >/dev/null 2>&1; then
  nohup "$BRIDGE_DIR/dist/bin/gpu-host" --surface-ram 256 tcp:19500 \
    </dev/null >"$ROOT_DIR/logs/gpu-host-daemon.log" 2>&1 &
  echo $! > "$ROOT_DIR/tmp/gpu-host.pid"
  sleep 1
  echo "[start-local-window] gpu-host started (PID $(cat "$ROOT_DIR/tmp/gpu-host.pid"))"
fi

# 2. Start headless 8 GB Debian 12 ARM64 HVF VM
"$BRIDGE_DIR/scripts/start-debian-vm.sh"

for _ in $(seq 1 25); do
  if ssh -i "$KEY" -p 2223 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ConnectTimeout=2 root@127.0.0.1 'true' 2>/dev/null; then
    break
  fi
  sleep 1
done

# 3. Mount 9p + ext4, load mactouch_shm.ko, and boot macOS under restart/shutdown supervisor
ISLAND_FLAG=""
if [[ "$PROFILE_DYNAMIC_ISLAND" == "always" ]]; then
  ISLAND_FLAG="--dynamic-island always"
fi
ssh -i "$KEY" -p 2223 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null root@127.0.0.1 "
set -e
mkdir -p /mnt/host /srv/mac-pro
mountpoint -q /mnt/host || mount -t 9p -o trans=virtio,version=9p2000.L hostbridge /mnt/host
mountpoint -q /srv/mac-pro || mount -o noatime /dev/vdb /srv/mac-pro
if [ ! -e /dev/mactouch_region ] && [ -f /root/mactouch_shm/mactouch_shm.ko ]; then
  insmod /root/mactouch_shm/mactouch_shm.ko
fi
if ! ss -tlpn | grep -q ':27042 '; then
  cat << 'SUP' > /tmp/ikernel-supervisor.sh
#!/bin/sh
export IDROID_PANEL_BIND=0.0.0.0
export IDROID_SHM_SCANOUT=1
export IDROID_GPULINK_SHM=1
export GHOSTMAC_MODEL='$PROFILE_MODEL'
export GHOSTMAC_CPU_BRAND='$PROFILE_CPU_BRAND'
export GHOSTMAC_BOARD='$PROFILE_BOARD'
export GHOSTMAC_TARGET_TYPE='$PROFILE_TARGET_TYPE'
export GHOSTMAC_HOSTNAME='$PROFILE_HOSTNAME'
MARKER='/srv/mac-pro/ikernel.reboot'
while true; do
  rm -f \"\$MARKER\"
  /mnt/host/dist/bin/ikernel-linux-arm64 \\
    --root /srv/mac-pro/root \\
    --gpu tcp:10.0.2.2:19500 \\
    --serial '$PROFILE_SERIAL' \\
    --panel '${PROFILE_PANEL_WIDTH}x${PROFILE_PANEL_HEIGHT}@${PROFILE_PANEL_PPI}' \\
    --touch-rotate '$PROFILE_TOUCH_ROTATE' \\
    $ISLAND_FLAG \\
    --panel-port 27042 \\
    /sbin/launchd >> /tmp/ikernel-launchd.log 2>&1
  rc=\$?
  for p in /proc/[0-9]*; do
    [ \"\$(readlink \"\$p/exe\" 2>/dev/null)\" = '/mnt/host/dist/bin/ikernel-linux-arm64' ] && kill -9 \"\${p#/proc/}\" 2>/dev/null || true
  done
  action=''
  [ -f \"\$MARKER\" ] && action=\$(tr -d ' \r\n' < \"\$MARKER\")
  rm -f \"\$MARKER\"
  if [ \"\$action\" = 'restart' ] || [ \"\$rc\" -eq 82 ]; then
    sleep 0.5
    continue
  elif [ \"\$action\" = 'halt' ] || [ \"\$rc\" -eq 72 ]; then
    sync
    poweroff
    exit 0
  else
    exit \"\$rc\"
  fi
done
SUP
  chmod +x /tmp/ikernel-supervisor.sh
  : > /tmp/ikernel-launchd.log
  nohup /tmp/ikernel-supervisor.sh </dev/null >/dev/null 2>&1 &
  echo \$! > /tmp/ikernel-launchd.pid
fi
"

# 4. Launch native zero-copy Metal macOS window viewer
echo "[start-local-window] Opening native zero-copy Metal window..."
exec "$WINDOW_BIN" \
  --panel-host 127.0.0.1 \
  --panel-port 27042 \
  --shm-scanout "$ROOT_DIR/tmp/mactouch-gpu-surface-ram.bin" \
  --panel-size "${PROFILE_PANEL_WIDTH}x${PROFILE_PANEL_HEIGHT}" \
  --title "$PROFILE_WINDOW_TITLE"
