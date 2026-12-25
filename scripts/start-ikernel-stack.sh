#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
BRIDGE_DIR="$ROOT_DIR/ikernel-bridge"
KEY="$ROOT_DIR/tmp/debian_id_ed25519"
ADB="${ADB:-$HOME/Library/Android/sdk/platform-tools/adb}"
TABLET_IP="${TABLET_IP:-127.0.0.1}"
MAC_IP="${MAC_IP:-127.0.0.1}"
PROFILE="${PROFILE:-mbp14-touch}"
NO_TABLET=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --profile) PROFILE="$2"; shift 2 ;;
    --no-tablet) NO_TABLET=1; shift ;;
    --list-profiles) python3 "$ROOT_DIR/scripts/load-profile.py" --list; exit 0 ;;
    *) shift ;;
  esac
done
eval "$(python3 "$ROOT_DIR/scripts/load-profile.py" --profile "$PROFILE" --shell)"
echo "[start-ikernel-stack] Profile: $PROFILE_NAME ($PROFILE_MODEL / $PROFILE_CPU_BRAND / ${PROFILE_PANEL_WIDTH}x${PROFILE_PANEL_HEIGHT}@${PROFILE_PANEL_PPI})"

mkdir -p "$ROOT_DIR/logs" "$ROOT_DIR/tmp"

# Stop any leftover Catalina Rosetta bridge holding port 27042/19501 before starting ARM64 VM
pkill -f "ghostmac_catalina_bridge" 2>/dev/null || true
pkill -f "rosetta-vz-runner" 2>/dev/null || true

# Constraint: warn if Ollama is running before starting the 8 GB guest
if pgrep -x ollama >/dev/null 2>&1; then
  echo "[WARNING] Ollama is currently running. On a 16 GB Mac mini, consider stopping Ollama to keep 8 GB guest + host headroom comfortable."
fi

# 1. Start native macOS gpu-host (KosmicKrisp -> Apple M6 Metal, dual NVDIMM SHM)
export MACTOUCH_GPU_REGION_SHM="$ROOT_DIR/tmp/mactouch-gpu-region.bin"
export MACTOUCH_GPU_SHM="$ROOT_DIR/tmp/mactouch-gpu-surface-ram.bin"
if ! pgrep -f "ikernel-bridge/dist/bin/gpu-host" >/dev/null 2>&1; then
  nohup "$BRIDGE_DIR/dist/bin/gpu-host" --surface-ram 256 tcp:19500 \
    </dev/null >"$ROOT_DIR/logs/gpu-host-daemon.log" 2>&1 &
  echo $! > "$ROOT_DIR/tmp/gpu-host.pid"
  sleep 1
  echo "[start-ikernel-stack] gpu-host started (PID $(cat "$ROOT_DIR/tmp/gpu-host.pid"))"
fi

# 2. Start headless 8 GB Debian 12 ARM64 HVF VM (dual NVDIMM + 9p + ext4 rootfs)
"$BRIDGE_DIR/scripts/start-debian-vm.sh"

# Wait for SSH
for _ in $(seq 1 25); do
  if ssh -i "$KEY" -p 2223 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ConnectTimeout=2 root@127.0.0.1 'true' 2>/dev/null; then
    break
  fi
  sleep 1
done

# 3. Mount 9p + ext4, load mactouch_shm.ko, and launch macOS under restart/shutdown supervisor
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
    echo \"[supervisor] macOS Restart requested (rc=\$rc) — rebooting ikernel...\" >> /tmp/ikernel-launchd.log
    sleep 0.5
    continue
  elif [ \"\$action\" = 'halt' ] || [ \"\$rc\" -eq 72 ]; then
    echo \"[supervisor] macOS Shut Down requested (rc=\$rc) — powering off VM...\" >> /tmp/ikernel-launchd.log
    sync
    poweroff
    exit 0
  else
    echo \"[supervisor] ikernel exited (rc=\$rc), stopping supervisor.\" >> /tmp/ikernel-launchd.log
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
echo "[start-ikernel-stack] macOS 27.3 Mac17,11 launchd booting inside Debian VM..."

# 4. Set up USB-C adb reverse zero-drop TCP_NODELAY tunnel & launch MacTouchKiosk
if [[ "$NO_TABLET" -eq 0 ]]; then
  if [[ -x "$ADB" ]] && "$ADB" devices | grep -q "device$"; then
    "$ADB" reverse tcp:19000 tcp:19000 >/dev/null 2>&1 || true
    "$ADB" shell am start -n dev.mactouch.kiosk/.MainActivity \
      --es mac_host "$MAC_IP" --ei video_port 19000 --ei touch_port 19001 >/dev/null 2>&1 || true
    echo "[start-ikernel-stack] MacTouchKiosk launched over USB-C adb reverse (mac_host=$MAC_IP)"
  fi

  # 5. Start mac-touch-feeder (VideoToolbox HEVC -> UDP :19000, Touch UDP :19001 -> WindowServer)
  if ! pgrep -f "mac-touch-feeder" >/dev/null 2>&1; then
    nohup "$ROOT_DIR/feeder/.build/release/mac-touch-feeder" \
      --config "$ROOT_DIR/config/local.toml" \
      --panel-host 127.0.0.1 \
      --panel-port 27042 \
      --tablet-host "$TABLET_IP" \
      --shm-scanout "$ROOT_DIR/tmp/mactouch-gpu-surface-ram.bin" \
      </dev/null >"$ROOT_DIR/logs/m2-feeder-live.log" 2>&1 &
    echo $! > "$ROOT_DIR/tmp/feeder.pid"
    echo "[start-ikernel-stack] mac-touch-feeder started (PID $(cat "$ROOT_DIR/tmp/feeder.pid"), tablet=$TABLET_IP)"
  fi
fi

# 6. Host-side poweroff watcher: when Debian VM powers off (macOS Shut Down), stop feeder & gpu-host too
if ! pgrep -f "ghostmac-poweroff-watcher" >/dev/null 2>&1; then
  nohup bash -c '
    exec -a ghostmac-poweroff-watcher bash -c "
      while pgrep -f ikernel-debian-arm64 >/dev/null 2>&1; do
        sleep 2
      done
      \"$0\" >/dev/null 2>&1 || true
    " "$1"
  ' "$ROOT_DIR/scripts/stop-ikernel-stack.sh" </dev/null >/dev/null 2>&1 &
fi
