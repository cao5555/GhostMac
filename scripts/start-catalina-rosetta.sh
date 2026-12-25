#!/usr/bin/env bash
# GhostMac Phase 4 (Route 2): Launch x86_64 macOS 10.15.7 Catalina under Apple Linux Rosetta 2 + ikernel-linux-x86_64 + Metal gpu-host
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
PROFILE="$ROOT_DIR/profiles/mbp16-catalina-i9.toml"
RAM_GB=4
DISK_PATH="$ROOT_DIR/downloads/Catalina-10.15.7-BaseSystem.dmg"
LAUNCH_APP="terminal"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --profile) PROFILE="$2"; shift 2 ;;
    --ram-gb) RAM_GB="$2"; shift 2 ;;
    --disk) [[ -n "$2" ]] && DISK_PATH="$2"; shift 2 ;;
    --app) LAUNCH_APP="$2"; shift 2 ;;
    *) shift ;;
  esac
done

eval "$(python3 "$ROOT_DIR/scripts/load-profile.py" --profile "$PROFILE" --shell)"
echo "[start-catalina-rosetta] Identity: $PROFILE_MODEL / $PROFILE_CPU_BRAND / ${PROFILE_PANEL_WIDTH}x${PROFILE_PANEL_HEIGHT}@${PROFILE_PANEL_PPI}"

mkdir -p "$ROOT_DIR/logs" "$ROOT_DIR/tmp" "$ROOT_DIR/tmp/rosetta_test" /tmp/catalina_full_mnt
rm -f "$ROOT_DIR/tmp/catalina-vm-ip.txt"

# Stop any prior Catalina Rosetta runner or conflicting ARM64 VM cleanly
pkill -f "rosetta-vz-runner" 2>/dev/null || true
pkill -f "ghostmac_catalina_bridge" 2>/dev/null || true
pkill -f "ikernel-debian-arm64" 2>/dev/null || true

# 1. Ensure native Apple Silicon Metal gpu-host is running
export MACTOUCH_GPU_REGION_SHM="$ROOT_DIR/tmp/mactouch-gpu-region.bin"
export MACTOUCH_GPU_SHM="$ROOT_DIR/tmp/mactouch-gpu-surface-ram.bin"
if ! pgrep -f "ikernel-bridge/dist/bin/gpu-host" >/dev/null 2>&1; then
  nohup "$ROOT_DIR/ikernel-bridge/dist/bin/gpu-host" --surface-ram 256 tcp:19500 \
    </dev/null >"$ROOT_DIR/logs/gpu-host-catalina.log" 2>&1 &
  sleep 1
fi

# 2. Ensure TCP bridge 0.0.0.0:19501 -> 127.0.0.1:19500 (GPU) and 127.0.0.1:27042 -> <vm-ip>:27042 (Panel)
cat << 'PY' > "$ROOT_DIR/tmp/ghostmac_catalina_bridge.py"
import os, socket, sys, threading, time

ip_file = sys.argv[1]

def pipe(a, b):
    try:
        while True:
            d = a.recv(65536)
            if not d:
                break
            b.sendall(d)
    except Exception:
        pass
    finally:
        for x in (a, b):
            try: x.close()
            except Exception: pass

def serve_gpu():
    s = socket.socket()
    s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    try:
        s.bind(("0.0.0.0", 19501))
    except OSError:
        return
    s.listen(32)
    while True:
        c, _ = s.accept()
        try:
            u = socket.create_connection(("127.0.0.1", 19500), timeout=5)
            threading.Thread(target=pipe, args=(c, u), daemon=True).start()
            threading.Thread(target=pipe, args=(u, c), daemon=True).start()
        except Exception:
            c.close()

def serve_panel():
    s = socket.socket()
    s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    try:
        s.bind(("127.0.0.1", 27042))
    except OSError:
        return
    s.listen(16)
    while True:
        c, _ = s.accept()
        vm_ip = ""
        if os.path.exists(ip_file):
            try:
                vm_ip = open(ip_file).read().strip()
            except Exception:
                pass
        if not vm_ip:
            c.close()
            continue
        try:
            u = socket.create_connection((vm_ip, 27042), timeout=3)
            threading.Thread(target=pipe, args=(c, u), daemon=True).start()
            threading.Thread(target=pipe, args=(u, c), daemon=True).start()
        except Exception:
            c.close()

threading.Thread(target=serve_gpu, daemon=True).start()
threading.Thread(target=serve_panel, daemon=True).start()
while True:
    time.sleep(3600)
PY
nohup python3 "$ROOT_DIR/tmp/ghostmac_catalina_bridge.py" "$ROOT_DIR/tmp/catalina-vm-ip.txt" \
  </dev/null >"$ROOT_DIR/logs/catalina-tcp-bridge.log" 2>&1 &
sleep 1

# 3. Attach Catalina BaseSystem.dmg read-only
if [[ -f "$DISK_PATH" ]]; then
  hdiutil detach /tmp/catalina_full_mnt -force >/dev/null 2>&1 || true
  hdiutil attach -readonly -nobrowse -mountpoint /tmp/catalina_full_mnt "$DISK_PATH" >/dev/null
else
  echo "[start-catalina-rosetta] Missing Catalina image: $DISK_PATH" >&2
  exit 1
fi

# 4a. Compile zero-dep x86_64 in-process scanout helper dylib if missing or outdated
SCANOUT_SRC="$ROOT_DIR/ikernel-bridge/x86_64-proto/libghostmac_scanout.c"
SCANOUT_DYLIB="$ROOT_DIR/tmp/rosetta_test/libghostmac_scanout.dylib"
if [ -f "$SCANOUT_SRC" ] && { [ ! -f "$SCANOUT_DYLIB" ] || [ "$SCANOUT_SRC" -nt "$SCANOUT_DYLIB" ]; }; then
  clang -arch x86_64 -mmacosx-version-min=10.15 -O2 -dynamiclib \
    -install_name /usr/local/lib/libghostmac_scanout.dylib \
    "$SCANOUT_SRC" -o "$SCANOUT_DYLIB" 2>/dev/null || true
fi

case "$LAUNCH_APP" in
  terminal)
    RC_APP_CMD='exec "/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal"'
    ;;
  language-chooser)
    RC_APP_CMD='exec "/System/Library/CoreServices/Language Chooser.app/Contents/MacOS/Language Chooser" "/System/Installation/CDIS/macOS Utilities.app/Contents/MacOS/macOS Utilities" -ExternalLog YES -NSDisabledCharacterPaletteMenuItem YES'
    ;;
  diskutil|*)
    RC_APP_CMD='exec "/System/Applications/Utilities/Disk Utility.app/Contents/MacOS/Disk Utility"'
    ;;
esac

# 4. Write clean guest boot script (avoids serial shell quoting issues)
cat << EOF > "$ROOT_DIR/tmp/rosetta_test/guest-boot-catalina.sh"
#!/bin/sh
/bin/busybox --install -s >/dev/null 2>&1
export PATH=/bin:/sbin:/usr/bin:/usr/sbin
mount -t proc proc /proc 2>/dev/null
mount -t sysfs sys /sys 2>/dev/null
mkdir -p /tmp /dev /dev/pts /mnt/rosetta /mnt/catalina /tmp/ov_upper /tmp/ov_work /mnt/root /tmp/ik_s
mount -t devpts devpts /dev/pts 2>/dev/null
[ -e /dev/ptmx ] || mknod -m 666 /dev/ptmx c 5 2
modprobe overlay 2>/dev/null
modprobe virtio_net 2>/dev/null
ip link set lo up
ip link set eth0 up
cat << 'DHCP' > /tmp/dhcp.sh
#!/bin/sh
if [ "\$1" = bound ]; then
  ip addr flush dev "\$interface"
  ip addr add "\$ip/\$mask" dev "\$interface"
  ip route add default via "\$router"
  echo "\$ip" > /mnt/host/catalina-vm-ip.txt
fi
DHCP
chmod +x /tmp/dhcp.sh
udhcpc -i eth0 -n -q -s /tmp/dhcp.sh
GW=\$(ip route | awk '/default/{print \$3}')
echo "[guest] IP=\$(cat /mnt/host/catalina-vm-ip.txt 2>/dev/null) GW=\$GW"
mount -t virtiofs rosetta /mnt/rosetta
mount -t virtiofs catalina /mnt/catalina
ln -sf /mnt/host/mactouch-gpu-region.bin /dev/mactouch_region
ln -sf /mnt/host/mactouch-gpu-surface-ram.bin /dev/mactouch_surface
mount -t overlay overlay -o lowerdir=/mnt/catalina,upperdir=/tmp/ov_upper,workdir=/tmp/ov_work /mnt/root
mkdir -p /mnt/root/private/var/run /mnt/root/private/tmp /mnt/root/private/var/db /mnt/root/private/var/preferences /mnt/root/System/Library/Extensions /mnt/root/Library/GPUBundles /mnt/root/usr/local/lib
# Mount dedicated tmpfs on /usr/local/lib so libghostmac_scanout.dylib has a distinct st_dev
# and cannot collide with Catalina lowerdir inodes in Darwin dyld's (st_dev, st_ino) table.
mount -t tmpfs tmpfs /mnt/root/usr/local/lib
cp -r /mnt/host/rosetta_test/reims-graphics.bundle /mnt/root/Library/GPUBundles/reims-graphics.bundle
chown -R 0:0 /mnt/root/Library/GPUBundles/reims-graphics.bundle
chmod -R 755 /mnt/root/Library/GPUBundles/reims-graphics.bundle
cp /mnt/host/rosetta_test/libghostmac_scanout.dylib /mnt/root/usr/local/lib/libghostmac_scanout.dylib 2>/dev/null || true
chmod 755 /mnt/root/usr/local/lib/libghostmac_scanout.dylib 2>/dev/null || true
cp /mnt/host/rosetta_test/com.apple.WindowServer.plist /mnt/root/System/Library/LaunchDaemons/com.apple.WindowServer.plist
# Remove hanging tccd / fontd / crash-looping securityd / opaque InstallerProgress shield in RAM overlay
# (CoreText falls back to local fonts, launchservicesd + lsd run cleanly without securityd crash loop)
# and make dirhelper on-demand with zero throttle so WindowServer & AppKit never stall at boot
rm -f /mnt/root/System/Library/LaunchDaemons/com.apple.tccd.system.plist \
      /mnt/root/System/Library/LaunchAgents/com.apple.tccd.plist \
      /mnt/root/System/Library/LaunchDaemons/com.apple.fontd.plist \
      /mnt/root/System/Library/LaunchAgents/com.apple.fontd.useragent.plist \
      /mnt/root/System/Library/LaunchDaemons/com.apple.securityd.plist \
      /mnt/root/System/Library/LaunchDaemons/com.apple.InstallerProgress.plist
cat << 'DHPLIST' > /mnt/root/System/Library/LaunchDaemons/com.apple.bsd.dirhelper.plist
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>Label</key>
	<string>com.apple.bsd.dirhelper</string>
	<key>MachServices</key>
	<dict>
		<key>com.apple.bsd.dirhelper</key>
		<true/>
	</dict>
	<key>ProcessType</key>
	<string>Adaptive</string>
	<key>ProgramArguments</key>
	<array>
		<string>/usr/libexec/dirhelper</string>
	</array>
	<key>RunAtLoad</key>
	<false/>
	<key>ThrottleInterval</key>
	<integer>0</integer>
</dict>
</plist>
DHPLIST
# Replace /private/etc/rc.install in the RAM overlay so launchprogresswindow & Language Chooser.app
# launch cleanly without stalling on pmset / preheat.sh / mountrecursive / securityd
cat << 'RC' > /mnt/root/private/etc/rc.install
#!/bin/sh
exec >/private/var/log/rc_trace.log 2>&1
export DYLD_NO_FIX_PREBINDING=1
export CI_ENABLE_CL_CPU=0
export HOME=/var/root
export OS_INSTALL=1
sleep 4
touch /var/run/rc.install.done
RC
cat << RCAPP >> /mnt/root/private/etc/rc.install
DYLD_INSERT_LIBRARIES=/usr/local/lib/libghostmac_scanout.dylib \\
  $RC_APP_CMD
RCAPP
chmod 755 /mnt/root/private/etc/rc.install
export GHOSTMAC_MODEL="$PROFILE_MODEL"
export GHOSTMAC_CPU_BRAND="$PROFILE_CPU_BRAND"
export GHOSTMAC_BOARD="$PROFILE_BOARD"
export IDROID_PANEL_BIND=0.0.0.0
exec /mnt/rosetta/rosetta /mnt/host/rosetta_test/ikernel-linux-x86_64 \\
  --root /mnt/root --scratch /tmp/ik_s \\
  --panel "${PROFILE_PANEL_WIDTH}x${PROFILE_PANEL_HEIGHT}@${PROFILE_PANEL_PPI}" \\
  --panel-port 27042 \\
  --gpu "tcp:\$GW:19501" \\
  /sbin/launchd >/mnt/host/catalina-launchd.log 2>&1
EOF
chmod +x "$ROOT_DIR/tmp/rosetta_test/guest-boot-catalina.sh"

# 5. Launch Apple Linux Rosetta 2 VM (raise host fd limit so virtiofs never hits EIO under launchd)
ulimit -n 8192 2>/dev/null || true
nohup bash -c '
ulimit -n 8192 2>/dev/null || true
(
  sleep 1
  printf "/bin/busybox --install -s >/dev/null 2>&1\n"
  printf "export PATH=/bin:/sbin:/usr/bin:/usr/sbin\n"
  printf "modprobe virtiofs 2>/dev/null; mkdir -p /mnt/host; mount -t virtiofs hostshare /mnt/host\n"
  printf "sh /mnt/host/rosetta_test/guest-boot-catalina.sh\n"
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
