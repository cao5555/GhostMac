#!/usr/bin/env bash
# GhostMac Phase 4 (Route 2): Launch x86_64 macOS 10.15.7 Catalina under Apple Linux Rosetta 2 + ikernel-linux-x86_64 + Metal gpu-host
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
PROFILE="$ROOT_DIR/profiles/mbp16-catalina-i9.toml"
RAM_GB=4
DISK_PATH="$ROOT_DIR/downloads/Catalina-10.15.7-BaseSystem.dmg"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --profile) PROFILE="$2"; shift 2 ;;
    --ram-gb) RAM_GB="$2"; shift 2 ;;
    --disk) [[ -n "$2" ]] && DISK_PATH="$2"; shift 2 ;;
    *) shift ;;
  esac
done

eval "$(python3 "$ROOT_DIR/scripts/load-profile.py" --profile "$PROFILE" --shell)"
echo "[start-catalina-rosetta] Identity: $PROFILE_MODEL / $PROFILE_CPU_BRAND / ${PROFILE_PANEL_WIDTH}x${PROFILE_PANEL_HEIGHT}@${PROFILE_PANEL_PPI}"

mkdir -p "$ROOT_DIR/logs" "$ROOT_DIR/tmp" /tmp/catalina_full_mnt

# 1. Ensure native Apple Silicon Metal gpu-host is running
export MACTOUCH_GPU_REGION_SHM="$ROOT_DIR/tmp/mactouch-gpu-region.bin"
export MACTOUCH_GPU_SHM="$ROOT_DIR/tmp/mactouch-gpu-surface-ram.bin"
if ! pgrep -f "ikernel-bridge/dist/bin/gpu-host" >/dev/null 2>&1; then
  nohup "$ROOT_DIR/ikernel-bridge/dist/bin/gpu-host" --surface-ram 256 tcp:19500 \
    </dev/null >"$ROOT_DIR/logs/gpu-host-catalina.log" 2>&1 &
  sleep 1
fi

# 2. Ensure TCP bridge 0.0.0.0:19501 -> 127.0.0.1:19500 for VZNAT Rosetta VM
if ! lsof -nP -iTCP:19501 -sTCP:LISTEN >/dev/null 2>&1; then
  nohup python3 -c '
import socket, threading
def pipe(a, b):
    try:
        while True:
            d = a.recv(65536)
            if not d: break
            b.sendall(d)
    except Exception: pass
    finally:
        for x in (a, b):
            try: x.close()
            except Exception: pass
s = socket.socket()
s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
s.bind(("0.0.0.0", 19501))
s.listen(16)
while True:
    c, _ = s.accept()
    u = socket.create_connection(("127.0.0.1", 19500))
    threading.Thread(target=pipe, args=(c, u), daemon=True).start()
    threading.Thread(target=pipe, args=(u, c), daemon=True).start()
' </dev/null >/dev/null 2>&1 &
fi

# 3. Attach Catalina BaseSystem.dmg read-only
if [[ -f "$DISK_PATH" ]]; then
  hdiutil detach /tmp/catalina_full_mnt -force >/dev/null 2>&1 || true
  hdiutil attach -readonly -nobrowse -mountpoint /tmp/catalina_full_mnt "$DISK_PATH" >/dev/null
else
  echo "[start-catalina-rosetta] Missing Catalina image: $DISK_PATH" >&2
  exit 1
fi

# 4. Launch Apple Linux Rosetta 2 VM + ikernel-linux-x86_64
nohup bash -c '
(
  sleep 1
  printf "/bin/busybox --install -s >/dev/null 2>&1\n"
  printf "export PATH=/bin:/sbin:/usr/bin:/usr/sbin\n"
  printf "mount -t proc proc /proc; mount -t sysfs sys /sys\n"
  printf "mkdir -p /tmp /dev /mnt/rosetta /mnt/host /mnt/catalina /tmp/ov_upper /tmp/ov_work /mnt/root /tmp/ik_s\n"
  printf "modprobe virtiofs; modprobe overlay; modprobe virtio_net\n"
  printf "ip link set lo up; ip link set eth0 up\n"
  printf "printf \"#!/bin/sh\\n[ \\\"\\$1\\\" = bound ] && ip addr add \\$ip/\\$mask dev \\$interface && ip route add default via \\$router\\n\" > /tmp/dhcp.sh; chmod +x /tmp/dhcp.sh\n"
  printf "udhcpc -i eth0 -n -q -s /tmp/dhcp.sh\n"
  printf "GW=\$(ip route | awk \"/default/{print \\$3}\")\n"
  printf "mount -t virtiofs rosetta /mnt/rosetta\n"
  printf "mount -t virtiofs hostshare /mnt/host\n"
  printf "mount -t virtiofs catalina /mnt/catalina\n"
  printf "ln -sf /mnt/host/mactouch-gpu-region.bin /dev/mactouch_region\n"
  printf "ln -sf /mnt/host/mactouch-gpu-surface-ram.bin /dev/mactouch_surface\n"
  printf "mount -t overlay overlay -o lowerdir=/mnt/catalina,upperdir=/tmp/ov_upper,workdir=/tmp/ov_work /mnt/root\n"
  printf "mkdir -p /mnt/root/private/var/run /mnt/root/private/tmp /mnt/root/private/var/db /mnt/root/private/var/preferences /mnt/root/System/Library/Extensions /mnt/root/Library/GPUBundles\n"
  printf "cp -r /mnt/host/rosetta_test/reims-graphics.bundle /mnt/root/Library/GPUBundles/reims-graphics.bundle\n"
  printf "chown -R 0:0 /mnt/root/Library/GPUBundles/reims-graphics.bundle && chmod -R 755 /mnt/root/Library/GPUBundles/reims-graphics.bundle\n"
  printf "cp /mnt/host/rosetta_test/com.apple.WindowServer.plist /mnt/root/System/Library/LaunchDaemons/com.apple.WindowServer.plist\n"
  printf "GHOSTMAC_MODEL=\"'"$PROFILE_MODEL"'\" GHOSTMAC_CPU_BRAND=\"'"$PROFILE_CPU_BRAND"'\" GHOSTMAC_BOARD=\"'"$PROFILE_BOARD"'\" IDROID_PANEL_BIND=0.0.0.0 /mnt/rosetta/rosetta /mnt/host/rosetta_test/ikernel-linux-x86_64 --root /mnt/root --scratch /tmp/ik_s --panel '"${PROFILE_PANEL_WIDTH}x${PROFILE_PANEL_HEIGHT}@${PROFILE_PANEL_PPI}"' --panel-port 27042 --gpu tcp:\$GW:19501 /sbin/launchd\n"
  sleep 86400
) | "'"$ROOT_DIR"'/ikernel-bridge/x86_64-proto/rosetta-vz-runner" \
  --kernel "'"$ROOT_DIR"'/tmp/Image-virt" \
  --initrd "'"$ROOT_DIR"'/ikernel-bridge/linux-vm/initramfs-virt" \
  --cmdline "console=hvc0 rdinit=/bin/sh" \
  --share "'"$ROOT_DIR"'/tmp" \
  --ro-share catalina:/tmp/catalina_full_mnt \
  --cpus 4 --ram-gb "'"$RAM_GB"'"
' </dev/null >"$ROOT_DIR/logs/catalina-rosetta-vm.log" 2>&1 &

echo "[start-catalina-rosetta] Catalina Rosetta 2 VM launched (PID $!)"
