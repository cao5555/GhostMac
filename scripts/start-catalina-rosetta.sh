#!/usr/bin/env bash
# GhostMac Phase 4 (Route 2): Launch x86_64 macOS 10.15.7 Catalina under Apple Linux Rosetta 2 + ikernel-linux-x86_64 + Metal gpu-host
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
PROFILE="$ROOT_DIR/profiles/mbp16-catalina-i9.toml"
RAM_GB=4
FULL_CATALINA_ROOTFS="$ROOT_DIR/vm-base/catalina-10.15.7-rootfs"
if [[ -f "$FULL_CATALINA_ROOTFS/System/Library/CoreServices/SystemVersion.plist" ]]; then
  DISK_PATH="$FULL_CATALINA_ROOTFS"
else
  DISK_PATH="$ROOT_DIR/downloads/Catalina-10.15.7-BaseSystem.dmg"
fi
LAUNCH_APP=""
TRANSLATOR_MODE="${GHOSTMAC_X86_TRANSLATOR:-auto}"
TRANSLATOR_BIN="${GHOSTMAC_X86_TRANSLATOR_BIN:-}"
TRANSLATOR_ARGS="${GHOSTMAC_X86_TRANSLATOR_ARGS:-}"
DRY_RUN_TRANSLATOR=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --profile) PROFILE="$2"; shift 2 ;;
    --ram-gb) RAM_GB="$2"; shift 2 ;;
    --disk) [[ -n "$2" ]] && DISK_PATH="$2"; shift 2 ;;
    --app) LAUNCH_APP="$2"; shift 2 ;;
    --translator) TRANSLATOR_MODE="$2"; shift 2 ;;
    --translator-bin) TRANSLATOR_BIN="$2"; shift 2 ;;
    --translator-args) TRANSLATOR_ARGS="$2"; shift 2 ;;
    --dry-run-translator) DRY_RUN_TRANSLATOR=1; shift ;;
    *) shift ;;
  esac
done

# Prefer the extracted 15.34 GB Catalina rootfs over the Recovery BaseSystem.dmg when present
# so desktop wallpaper, GhostMac Desktop.app, GhostMac Files.app, and all Dock icons work out of the box.
if [[ "${GHOSTMAC_ALLOW_BASESYSTEM:-0}" != "1" ]] \
   && [[ ! -d "$DISK_PATH" ]] \
   && [[ "$DISK_PATH" == *BaseSystem.dmg ]] \
   && [[ -f "$FULL_CATALINA_ROOTFS/System/Library/CoreServices/SystemVersion.plist" ]]; then
  echo "[start-catalina-rosetta] Auto-upgraded BaseSystem.dmg -> full Catalina rootfs: $FULL_CATALINA_ROOTFS"
  DISK_PATH="$FULL_CATALINA_ROOTFS"
fi

if [[ -z "$LAUNCH_APP" ]]; then
  if [[ -d "$DISK_PATH" ]]; then
    LAUNCH_APP="desktop"
  else
    LAUNCH_APP="terminal"
  fi
fi

case "$TRANSLATOR_MODE" in
  auto|rosetta|a2x|fex|box64|qemu|custom) ;;
  *)
    echo "[start-catalina-rosetta] Unsupported --translator '$TRANSLATOR_MODE' (expected: auto|rosetta|a2x|fex|box64|qemu|custom)" >&2
    exit 2
    ;;
esac

eval "$(python3 "$ROOT_DIR/scripts/load-profile.py" --profile "$PROFILE" --shell)"
echo "[start-catalina-rosetta] Identity: $PROFILE_MODEL / $PROFILE_CPU_BRAND / ${PROFILE_PANEL_WIDTH}x${PROFILE_PANEL_HEIGHT}@${PROFILE_PANEL_PPI}"

mkdir -p "$ROOT_DIR/logs" "$ROOT_DIR/tmp" "$ROOT_DIR/tmp/rosetta_test" /tmp/catalina_full_mnt

# 0. Resolve & validate optional third-party Linux ARM64 x86_64->ARM64 translator (macOS 28+ post-Rosetta 2)
RESOLVED_TRANSLATOR_BIN=""
STAGED_TRANSLATOR_FLAG=0
if [[ -n "$TRANSLATOR_BIN" ]]; then
  RESOLVED_TRANSLATOR_BIN="$TRANSLATOR_BIN"
else
  case "$TRANSLATOR_MODE" in
    a2x)
      for cand in "$ROOT_DIR/ikernel-bridge/dist/bin/a2x" "$ROOT_DIR/third_party/a2x/a2x" "$ROOT_DIR/tmp/rosetta_test/a2x"; do
        if [[ -f "$cand" ]]; then RESOLVED_TRANSLATOR_BIN="$cand"; break; fi
      done
      ;;
    fex)
      for cand in "$ROOT_DIR/ikernel-bridge/dist/bin/FEXInterpreter" "$ROOT_DIR/third_party/fex/FEXInterpreter"; do
        if [[ -f "$cand" ]]; then RESOLVED_TRANSLATOR_BIN="$cand"; break; fi
      done
      ;;
    box64)
      for cand in "$ROOT_DIR/ikernel-bridge/dist/bin/box64" "$ROOT_DIR/third_party/box64/box64"; do
        if [[ -f "$cand" ]]; then RESOLVED_TRANSLATOR_BIN="$cand"; break; fi
      done
      ;;
    qemu)
      for cand in "$ROOT_DIR/ikernel-bridge/dist/bin/qemu-x86_64-static" "$ROOT_DIR/ikernel-bridge/dist/bin/qemu-x86_64"; do
        if [[ -f "$cand" ]]; then RESOLVED_TRANSLATOR_BIN="$cand"; break; fi
      done
      ;;
    auto)
      for cand in \
        "$ROOT_DIR/ikernel-bridge/dist/bin/a2x" \
        "$ROOT_DIR/third_party/a2x/a2x" \
        "$ROOT_DIR/ikernel-bridge/dist/bin/FEXInterpreter" \
        "$ROOT_DIR/third_party/fex/FEXInterpreter" \
        "$ROOT_DIR/ikernel-bridge/dist/bin/box64" \
        "$ROOT_DIR/third_party/box64/box64"; do
        if [[ -f "$cand" ]]; then RESOLVED_TRANSLATOR_BIN="$cand"; break; fi
      done
      ;;
  esac
fi

if [[ -n "$RESOLVED_TRANSLATOR_BIN" ]]; then
  if [[ ! -f "$RESOLVED_TRANSLATOR_BIN" ]]; then
    echo "[start-catalina-rosetta] Translator binary not found: $RESOLVED_TRANSLATOR_BIN" >&2
    exit 2
  fi
  python3 - "$RESOLVED_TRANSLATOR_BIN" << 'ELFPY'
import struct, sys

path = sys.argv[1]
with open(path, "rb") as f:
    hdr = f.read(20)
if len(hdr) >= 4 and hdr[:4] in (b"\xcf\xfa\xed\xfe", b"\xfe\xed\xfa\xcf", b"\xca\xfe\xba\xbe", b"\xbe\xba\xfe\xca", b"\xce\xfa\xed\xfe"):
    sys.stderr.write(
        f"[start-catalina-rosetta] ERROR: '{path}' is a macOS Mach-O binary.\n"
        "Guest translation of ikernel-linux-x86_64 requires an AArch64 Linux ELF translator binary "
        "(e.g. Linux ARM64 build of a2x, FEXInterpreter, box64, or qemu-x86_64-static).\n"
        "Host-side Mach-O translators (such as AArchX/ocerz) target host macOS Mach-O binaries instead.\n"
    )
    sys.exit(2)
if len(hdr) < 20 or hdr[:4] != b"\x7fELF" or hdr[4] != 2 or hdr[5] != 1:
    sys.stderr.write(
        f"[start-catalina-rosetta] ERROR: '{path}' is not a 64-bit little-endian Linux ELF binary.\n"
        "Provide an AArch64 Linux ELF translator (EM_AARCH64=183) to run ikernel-linux-x86_64.\n"
    )
    sys.exit(2)
e_machine = struct.unpack_from("<H", hdr, 18)[0]
if e_machine != 183:
    sys.stderr.write(
        f"[start-catalina-rosetta] ERROR: '{path}' is Linux ELF e_machine={e_machine}, expected 183 (EM_AARCH64).\n"
        "Guest translation inside the ARM64 Linux VM requires an AArch64 (arm64) Linux ELF translator binary.\n"
    )
    sys.exit(2)
ELFPY
  cp -f "$RESOLVED_TRANSLATOR_BIN" "$ROOT_DIR/tmp/rosetta_test/x86-translator"
  chmod 755 "$ROOT_DIR/tmp/rosetta_test/x86-translator"
  STAGED_TRANSLATOR_FLAG=1
  echo "[start-catalina-rosetta] Staged ARM64 Linux ELF translator ($TRANSLATOR_MODE): $RESOLVED_TRANSLATOR_BIN"
elif [[ "$TRANSLATOR_MODE" == "custom" ]]; then
  echo "[start-catalina-rosetta] ERROR: --translator custom requires --translator-bin <arm64-linux-elf>" >&2
  exit 2
else
  rm -f "$ROOT_DIR/tmp/rosetta_test/x86-translator"
  echo "[start-catalina-rosetta] Translator mode: $TRANSLATOR_MODE (no host-staged binary; will resolve inside guest VM)"
fi

RUNNER_ROSETTA_ARGS=()
case "$TRANSLATOR_MODE" in
  a2x|fex|box64|qemu|custom)
    RUNNER_ROSETTA_ARGS=(--no-rosetta)
    ;;
esac

if [[ "$DRY_RUN_TRANSLATOR" -eq 0 ]]; then
  rm -f "$ROOT_DIR/tmp/catalina-vm-ip.txt"

  # Stop any prior Catalina Rosetta runner or conflicting ARM64 VM cleanly
  pkill -f "rosetta-vz-runner" 2>/dev/null || true
  pkill -f "ghostmac_catalina_bridge" 2>/dev/null || true
  pkill -f "ikernel-debian-arm64" 2>/dev/null || true

  # 1. Ensure native Apple Silicon Metal gpu-host is running (restart fresh for desktop mode so log is live)
  export MACTOUCH_GPU_REGION_SHM="$ROOT_DIR/tmp/mactouch-gpu-region.bin"
  export MACTOUCH_GPU_SHM="$ROOT_DIR/tmp/mactouch-gpu-surface-ram.bin"
  if [[ "$LAUNCH_APP" == "desktop" || "$LAUNCH_APP" == "syspref" || "$LAUNCH_APP" == "calculator" || "$LAUNCH_APP" == "textedit" || "$LAUNCH_APP" == "safari" || -d "$DISK_PATH" ]]; then
    pkill -f "ikernel-bridge/dist/bin/gpu-host" 2>/dev/null || true
    sleep 0.5
  fi
  if ! pgrep -f "ikernel-bridge/dist/bin/gpu-host" >/dev/null 2>&1; then
    nohup "$ROOT_DIR/ikernel-bridge/dist/bin/gpu-host" --surface-ram 256 tcp:19500 \
      </dev/null >"$ROOT_DIR/logs/gpu-host-catalina.log" 2>&1 &
    sleep 1
  fi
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
if [[ "$DRY_RUN_TRANSLATOR" -eq 0 ]]; then
  nohup python3 "$ROOT_DIR/tmp/ghostmac_catalina_bridge.py" "$ROOT_DIR/tmp/catalina-vm-ip.txt" \
    </dev/null >"$ROOT_DIR/logs/catalina-tcp-bridge.log" 2>&1 &
  sleep 1
fi

# 3. Attach Catalina image read-only, or share an extracted rootfs directory directly
CATALINA_SHARE_DIR="/tmp/catalina_full_mnt"
if [[ -d "$DISK_PATH" ]]; then
  CATALINA_SHARE_DIR="$(cd "$DISK_PATH" && pwd)"
  echo "[start-catalina-rosetta] Using rootfs directory: $CATALINA_SHARE_DIR"
elif [[ "$DRY_RUN_TRANSLATOR" -eq 1 ]]; then
  CATALINA_SHARE_DIR="$DISK_PATH"
elif [[ -f "$DISK_PATH" ]]; then
  hdiutil detach /tmp/catalina_full_mnt -force >/dev/null 2>&1 || true
  hdiutil attach -readonly -nobrowse -mountpoint /tmp/catalina_full_mnt "$DISK_PATH" >/dev/null
else
  echo "[start-catalina-rosetta] Missing Catalina image/rootfs: $DISK_PATH" >&2
  exit 1
fi

# 4a. Compile x86_64 in-process scanout + Catalina wallpaper/Dock backdrop dylib if missing or outdated
DOCK_COMMON_HDR="$ROOT_DIR/ikernel-bridge/x86_64-proto/ghostmac_dock_common.h"
SCANOUT_SRC="$ROOT_DIR/ikernel-bridge/x86_64-proto/libghostmac_scanout.c"
BACKDROP_SRC="$ROOT_DIR/ikernel-bridge/x86_64-proto/libghostmac_backdrop.m"
SCANOUT_DYLIB="$ROOT_DIR/tmp/rosetta_test/libghostmac_scanout.dylib"
if [ -f "$SCANOUT_SRC" ] && [ -f "$BACKDROP_SRC" ] && { [ ! -f "$SCANOUT_DYLIB" ] || [ "$SCANOUT_SRC" -nt "$SCANOUT_DYLIB" ] || [ "$BACKDROP_SRC" -nt "$SCANOUT_DYLIB" ] || [ "$DOCK_COMMON_HDR" -nt "$SCANOUT_DYLIB" ]; }; then
  clang -arch x86_64 -mmacosx-version-min=10.15 -O2 -Wall -dynamiclib -fobjc-arc -framework Cocoa \
    -install_name /usr/local/lib/libghostmac_scanout.dylib \
    "$SCANOUT_SRC" "$BACKDROP_SRC" -o "$SCANOUT_DYLIB"
fi

# 4b. Compile native open-source Catalina Desktop & Dock launcher + Files browser (zero DSMOS)
LAUNCHER_SRC="$ROOT_DIR/ikernel-bridge/x86_64-proto/ghostmac_launcher.m"
LAUNCHER_BIN="$ROOT_DIR/tmp/rosetta_test/ghostmac-launcher"
if [ -f "$LAUNCHER_SRC" ] && { [ ! -f "$LAUNCHER_BIN" ] || [ "$LAUNCHER_SRC" -nt "$LAUNCHER_BIN" ] || [ "$DOCK_COMMON_HDR" -nt "$LAUNCHER_BIN" ]; }; then
  clang -arch x86_64 -mmacosx-version-min=10.15 -O2 -Wall -fobjc-arc -framework Cocoa \
    "$LAUNCHER_SRC" -o "$LAUNCHER_BIN"
fi
FILES_SRC="$ROOT_DIR/ikernel-bridge/x86_64-proto/ghostmac_files.m"
FILES_BIN="$ROOT_DIR/tmp/rosetta_test/ghostmac-files"
if [ -f "$FILES_SRC" ] && { [ ! -f "$FILES_BIN" ] || [ "$FILES_SRC" -nt "$FILES_BIN" ]; }; then
  clang -arch x86_64 -mmacosx-version-min=10.15 -O2 -Wall -fobjc-arc -framework Cocoa \
    "$FILES_SRC" -o "$FILES_BIN"
fi
WALLPAPER_JPG="$ROOT_DIR/tmp/rosetta_test/catalina-wallpaper.jpg"
if [ ! -f "$WALLPAPER_JPG" ] && [ -d "$CATALINA_SHARE_DIR/System/Library/Desktop Pictures" ]; then
  for wsrc in \
    "$CATALINA_SHARE_DIR/System/Library/Desktop Pictures/Catalina.heic" \
    "$CATALINA_SHARE_DIR/System/Library/Desktop Pictures/Catalina Sunset.heic" \
    "$CATALINA_SHARE_DIR/System/Library/Desktop Pictures/High Sierra.jpg"; do
    if [ -f "$wsrc" ]; then
      sips -s format jpeg -s formatOptions 82 -Z 1920 "$wsrc" --out "$WALLPAPER_JPG" >/dev/null 2>&1 && break || true
    fi
  done
fi

HOST_TZ="$(readlink /etc/localtime 2>/dev/null | sed 's|.*/zoneinfo/||' || echo UTC)"
[ -n "$HOST_TZ" ] || HOST_TZ="UTC"

IS_FULL_ROOTFS=0
[[ -d "$DISK_PATH" ]] && IS_FULL_ROOTFS=1

IS_DESKTOP_MODE=0
SESSION_APP_BIN="/System/Applications/System Preferences.app/Contents/MacOS/System Preferences"
case "$LAUNCH_APP" in
  desktop)
    IS_DESKTOP_MODE=1
    SESSION_APP_BIN="/System/Library/CoreServices/GhostMac Desktop.app/Contents/MacOS/GhostMac Desktop"
    RC_APP_CMD='exec "/System/Library/CoreServices/GhostMac Desktop.app/Contents/MacOS/GhostMac Desktop"'
    ;;
  syspref)
    IS_DESKTOP_MODE=1
    SESSION_APP_BIN="/System/Applications/System Preferences.app/Contents/MacOS/System Preferences"
    RC_APP_CMD='exec "/System/Applications/System Preferences.app/Contents/MacOS/System Preferences"'
    ;;
  calculator)
    IS_DESKTOP_MODE="$IS_FULL_ROOTFS"
    SESSION_APP_BIN="/System/Applications/Calculator.app/Contents/MacOS/Calculator"
    RC_APP_CMD='exec "/System/Applications/Calculator.app/Contents/MacOS/Calculator"'
    ;;
  textedit)
    IS_DESKTOP_MODE="$IS_FULL_ROOTFS"
    SESSION_APP_BIN="/System/Applications/TextEdit.app/Contents/MacOS/TextEdit"
    RC_APP_CMD='exec "/System/Applications/TextEdit.app/Contents/MacOS/TextEdit"'
    ;;
  safari)
    IS_DESKTOP_MODE="$IS_FULL_ROOTFS"
    SESSION_APP_BIN="/Applications/Safari.app/Contents/MacOS/Safari"
    RC_APP_CMD='exec "/Applications/Safari.app/Contents/MacOS/Safari"'
    ;;
  terminal)
    IS_DESKTOP_MODE="$IS_FULL_ROOTFS"
    SESSION_APP_BIN="/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal"
    RC_APP_CMD='exec "/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal"'
    ;;
  activity-monitor)
    IS_DESKTOP_MODE="$IS_FULL_ROOTFS"
    SESSION_APP_BIN="/System/Applications/Utilities/Activity Monitor.app/Contents/MacOS/Activity Monitor"
    RC_APP_CMD='exec "/System/Applications/Utilities/Activity Monitor.app/Contents/MacOS/Activity Monitor"'
    ;;
  sysinfo)
    IS_DESKTOP_MODE="$IS_FULL_ROOTFS"
    SESSION_APP_BIN="/System/Applications/Utilities/System Information.app/Contents/MacOS/System Information"
    RC_APP_CMD='exec "/System/Applications/Utilities/System Information.app/Contents/MacOS/System Information"'
    ;;
  language-chooser)
    RC_APP_CMD='exec "/System/Library/CoreServices/Language Chooser.app/Contents/MacOS/Language Chooser" "/System/Installation/CDIS/macOS Utilities.app/Contents/MacOS/macOS Utilities" -ExternalLog YES -NSDisabledCharacterPaletteMenuItem YES'
    ;;
  diskutil|*)
    SESSION_APP_BIN="/System/Applications/Utilities/Disk Utility.app/Contents/MacOS/Disk Utility"
    RC_APP_CMD='exec "/System/Applications/Utilities/Disk Utility.app/Contents/MacOS/Disk Utility"'
    ;;
esac

if [[ "$IS_DESKTOP_MODE" -eq 1 ]]; then
  DESKTOP_PREP_SCRIPT="
# Full macOS 10.15.7 Catalina desktop mode: keep securityd (fixed by /dev/auditsessions),
# opendirectoryd, WindowServer (CI_ENABLE_CL_CPU=0), and hidd running.
# Replace bare-metal disk/EFI/kext/FIPS boot tasks with /usr/bin/true inside RAM overlay only.
for bt in /sbin/mount /sbin/fsck /usr/libexec/rootless-init /usr/libexec/endpointsecurityd /usr/libexec/cc_fips_test /usr/sbin/kextcache /usr/sbin/BootCacheControl; do
  if [ -e \"/mnt/root\$bt\" ]; then
    cp -f /mnt/root/usr/bin/true \"/mnt/root\$bt\"
    chmod +x \"/mnt/root\$bt\"
  fi
done
# Mount a fast ~25 MB tmpfs subset of essential Catalina system fonts so CoreText fallback
# (without fontd) never stalls scanning 806 MB / 332 font files over virtiofs.
if [ -d /mnt/root/System/Library/Fonts ]; then
  mkdir -p /tmp/fonts_keep
  for fn in SFNS.ttf SFNSItalic.ttf SFNSMono.ttf SFNSMonoItalic.ttf SFNSRounded.ttf \\
            Helvetica.ttc HelveticaNeue.ttc HelveticaNeueDeskInterface.ttc \\
            LucidaGrande.ttc Menlo.ttc Courier.dfont Geneva.dfont LastResort.otf \\
            Keyboard.ttf \"Apple Symbols.ttf\"; do
    [ -f \"/mnt/root/System/Library/Fonts/\$fn\" ] && cp -f \"/mnt/root/System/Library/Fonts/\$fn\" \"/tmp/fonts_keep/\$fn\"
  done
  mount -t tmpfs tmpfs /mnt/root/System/Library/Fonts
  cp -f /tmp/fonts_keep/* /mnt/root/System/Library/Fonts/
  chmod 644 /mnt/root/System/Library/Fonts/* 2>/dev/null || true
fi
# Prune noisy bare-metal/background LaunchDaemons by mounting a fast tmpfs with only core GUI/system daemons.
mkdir -p /tmp/ld_keep
for p in \\
  com.apple.WindowServer.plist \\
  com.apple.hidd.plist \\
  com.apple.displaypolicyd.plist \\
  com.apple.opendirectoryd.plist \\
  com.apple.securityd.plist \\
  com.apple.securityd_service.plist \\
  com.apple.security.syspolicy.plist \\
  com.apple.configd.plist \\
  com.apple.notifyd.plist \\
  com.apple.syslogd.plist \\
  com.apple.logd.plist \\
  com.apple.distnoted.xpc.daemon.plist \\
  com.apple.cfprefsd.xpc.daemon.plist \\
  com.apple.coreservicesd.plist \\
  com.apple.coreservices.launchservicesd.plist \\
  com.apple.coreservices.appleevents.plist \\
  com.apple.coreservices.sharedfilelistd.plist \\
  com.apple.lsd.plist \\
  com.apple.iconservices.iconservicesd.plist \\
  com.apple.iconservices.iconservicesagent.plist \\
  com.apple.bsd.dirhelper.plist \\
  com.apple.diskarbitrationd.plist \\
  com.apple.powerd.plist \\
  com.apple.auditd.plist \\
  com.apple.authd.plist \\
  com.apple.xpc.smd.plist \\
  com.apple.xpc.roleaccountd.plist \\
  com.apple.colorsyncd.plist \\
  com.apple.colorsync.displayservices.plist \\
  com.apple.runningboardd.plist \\
  com.apple.secinitd.plist \\
  com.apple.sysmond.plist; do
  [ -f \"/mnt/root/System/Library/LaunchDaemons/\$p\" ] && cp -f \"/mnt/root/System/Library/LaunchDaemons/\$p\" \"/tmp/ld_keep/\$p\"
done
mount -t tmpfs tmpfs /mnt/root/System/Library/LaunchDaemons
cp -f /tmp/ld_keep/*.plist /mnt/root/System/Library/LaunchDaemons/
chown 0:0 /mnt/root/System/Library/LaunchDaemons/*.plist
chmod 644 /mnt/root/System/Library/LaunchDaemons/*.plist
rm -f /mnt/root/System/Library/LaunchAgents/com.apple.tccd.plist \\
      /mnt/root/System/Library/LaunchAgents/com.apple.fontd.useragent.plist
# Remove .AppleSetupDone in the RAM overlay so SkyLight _SLSRunningOnInstallerDisk() (0x10c61c)
# sees stat(\"/var/db/.AppleSetupDone\") != 0 and returns 1, unlocking WindowServer client window
# compositing without /etc/rc.cdrom (which triggered powerd/Terminal SIGSEGV) or DSMOS loginwindow.
mkdir -p /mnt/root/System/Installation /mnt/root/private/var/run /mnt/root/private/var/db /mnt/root/private/tmp \\
         /mnt/root/var/root/Library/Preferences /mnt/root/var/root/Library/Caches
chown -R 0:0 /mnt/root/var/root/Library 2>/dev/null || true
chmod 755 /mnt/root/var/root /mnt/root/var/root/Library /mnt/root/var/root/Library/Preferences /mnt/root/var/root/Library/Caches 2>/dev/null || true
: > /mnt/root/private/var/run/systemkeychaincheck.done
chmod 644 /mnt/root/private/var/run/systemkeychaincheck.done
rm -f /mnt/root/private/var/db/.AppleSetupDone
if [ ! -f /mnt/root/var/root/Library/Preferences/com.apple.Terminal.plist ]; then
  cat << 'TERMPLIST' > /mnt/root/var/root/Library/Preferences/com.apple.Terminal.plist
<?xml version=\"1.0\" encoding=\"UTF-8\"?>
<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">
<plist version=\"1.0\">
<dict>
  <key>Shell</key>
  <string>/bin/bash</string>
</dict>
</plist>
TERMPLIST
  chown 0:0 /mnt/root/var/root/Library/Preferences/com.apple.Terminal.plist 2>/dev/null || true
  chmod 644 /mnt/root/var/root/Library/Preferences/com.apple.Terminal.plist 2>/dev/null || true
fi
# Avoid subshell stalls (path_helper/locale/uuidgen) during Terminal login shell startup in RAM overlay.
cat << 'PROF' > /mnt/root/private/etc/profile
export PATH=\"/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin\"
export BASH_SILENCE_DEPRECATION_WARNING=1
[ -r /etc/bashrc ] && . /etc/bashrc
PROF
cat << 'BASHRC' > /mnt/root/private/etc/bashrc
[ -n \"\$PS1\" ] && PS1='\\h:\\W \\u\\$ '
BASHRC
cat << 'ZPROF' > /mnt/root/private/etc/zprofile
export PATH=\"/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin\"
ZPROF
cat << 'ZSHRC' > /mnt/root/private/etc/zshrc
PS1='%n@%m %1~ %# '
ZSHRC
chmod 644 /mnt/root/private/etc/profile /mnt/root/private/etc/bashrc /mnt/root/private/etc/zprofile /mnt/root/private/etc/zshrc 2>/dev/null || true
# Install /usr/local/bin/ghostmac-open so users can launch additional Catalina GUI apps from Terminal
# with libghostmac_scanout.dylib (secondary-app role via flock, zero duplicate scanout loops).
mkdir -p /mnt/root/usr/local/bin
cat << 'GMOPEN' > /mnt/root/usr/local/bin/ghostmac-open
#!/bin/sh
if [ \"\$#\" -lt 1 ] || [ \"\$1\" = \"--list\" ]; then
  echo \"=== /System/Applications ===\"
  for a in /System/Applications/*.app; do [ -d \"\$a\" ] && echo \"  \${a##*/}\"; done
  echo \"=== /System/Applications/Utilities ===\"
  for a in /System/Applications/Utilities/*.app; do [ -d \"\$a\" ] && echo \"  \${a##*/}\"; done
  exit 0
fi
TARGET=\"\$1\"
shift || true
APP=\"\"
EXE=\"\"
if [ -f \"\$TARGET\" ] && [ -x \"\$TARGET\" ]; then
  EXE=\"\$TARGET\"
else
  for cand in \"\$TARGET\" \"\$TARGET.app\" \"/System/Applications/\$TARGET.app\" \"/System/Applications/Utilities/\$TARGET.app\" \"/System/Library/CoreServices/\$TARGET.app\" \"/System/Library/CoreServices/GhostMac \$TARGET.app\" \"/Applications/\$TARGET.app\"; do
    if [ -d \"\$cand\" ] && [ -f \"\$cand/Contents/Info.plist\" ]; then
      APP=\"\$cand\"
      break
    fi
  done
  if [ -z \"\$APP\" ]; then
    echo \"[ghostmac-open] App not found: \$TARGET\" >&2
    exit 1
  fi
  BINNAME=\$(/usr/bin/awk '
    /<key>CFBundleExecutable<\\/key>/ { found=1; next }
    found && /<string>/ {
      sub(/^.*<string>/, \"\"); sub(/<\\/string>.*\$/, \"\"); print; exit
    }
  ' \"\$APP/Contents/Info.plist\")
  if [ -z \"\$BINNAME\" ]; then
    echo \"[ghostmac-open] Could not determine CFBundleExecutable in \$APP\" >&2
    exit 1
  fi
  EXE=\"\$APP/Contents/MacOS/\$BINNAME\"
fi
LOG=\"/private/tmp/ghostmac_app_\$\$.log\"
DYLD_INSERT_LIBRARIES=/usr/local/lib/libghostmac_scanout.dylib \\
  CI_ENABLE_CL_CPU=0 XTYPE_IGNORE_SERVER=1 OS_INSTALL=1 HOME=/var/root TZ=\"$HOST_TZ\" \\
  \"\$EXE\" \"\$@\" >\"\$LOG\" 2>&1 &
echo \"[ghostmac-open] Launched \${APP:-\$EXE} (PID \$!) log=\$LOG\"
GMOPEN
chmod 755 /mnt/root/usr/local/bin/ghostmac-open 2>/dev/null || true
cat << 'GMSW' > /mnt/root/usr/local/bin/ghostmac-switch
#!/bin/sh
APPS_DIR=\"/private/tmp/ghostmac_apps\"
FOCUS_FILE=\"/private/tmp/ghostmac_focus.txt\"
mkdir -p \"\$APPS_DIR\"
CUR_SEQ=0
CUR_PID=0
if [ -f \"\$FOCUS_FILE\" ]; then
  read -r CUR_SEQ CUR_PID < \"\$FOCUS_FILE\" 2>/dev/null || true
fi
case \"\$CUR_SEQ\" in ''|*[!0-9]*) CUR_SEQ=0 ;; esac
case \"\$CUR_PID\" in ''|*[!0-9]*) CUR_PID=0 ;; esac

PIDS=\"\"
for f in \"\$APPS_DIR\"/*; do
  [ -f \"\$f\" ] || continue
  p=\"\${f##*/}\"
  case \"\$p\" in ''|*[!0-9]*) continue ;; esac
  if kill -0 \"\$p\" 2>/dev/null; then
    PIDS=\"\$PIDS \$p\"
  else
    rm -f \"\$f\"
  fi
done
PIDS=\$(printf '%s\n' \$PIDS | /usr/bin/sort -n | /usr/bin/tr '\n' ' ')

ARG=\"\${1:-next}\"
if [ \"\$ARG\" = \"--list\" ]; then
  for p in \$PIDS; do
    nm=\$(cat \"\$APPS_DIR/\$p\" 2>/dev/null || echo \"app\")
    if [ \"\$p\" = \"\$CUR_PID\" ]; then
      echo \"* \$p  \$nm\"
    else
      echo \"  \$p  \$nm\"
    fi
  done
  exit 0
fi

if [ -z \"\$(echo \$PIDS)\" ]; then
  echo \"[ghostmac-switch] No registered GhostMac apps\" >&2
  exit 1
fi

TARGET=\"\"
if [ \"\$ARG\" = \"next\" ]; then
  FIRST=\"\"
  SEEN_CUR=0
  for p in \$PIDS; do
    [ -z \"\$FIRST\" ] && FIRST=\"\$p\"
    if [ \"\$SEEN_CUR\" -eq 1 ]; then
      TARGET=\"\$p\"
      break
    fi
    [ \"\$p\" = \"\$CUR_PID\" ] && SEEN_CUR=1
  done
  [ -z \"\$TARGET\" ] && TARGET=\"\$FIRST\"
else
  case \"\$ARG\" in
    *[!0-9]*)
      LARG=\$(printf '%s' \"\$ARG\" | /usr/bin/tr 'A-Z' 'a-z')
      for p in \$PIDS; do
        nm=\$(cat \"\$APPS_DIR/\$p\" 2>/dev/null | /usr/bin/tr 'A-Z' 'a-z')
        case \"\$nm\" in *\"\$LARG\"*) TARGET=\"\$p\"; break ;; esac
      done
      ;;
    *)
      [ -f \"\$APPS_DIR/\$ARG\" ] && TARGET=\"\$ARG\"
      ;;
  esac
fi

if [ -z \"\$TARGET\" ]; then
  echo \"[ghostmac-switch] App not found: \$ARG\" >&2
  exit 1
fi
NEXT_SEQ=\$((CUR_SEQ + 1))
TMP_F=\"/private/tmp/ghostmac_focus.tmp.\$\$\"
echo \"\$NEXT_SEQ \$TARGET\" > \"\$TMP_F\"
mv -f \"\$TMP_F\" \"\$FOCUS_FILE\"
echo \"[ghostmac-switch] focus -> PID \$TARGET (\$(cat \"\$APPS_DIR/\$TARGET\" 2>/dev/null || echo app)) seq=\$NEXT_SEQ\"
GMSW
chmod 755 /mnt/root/usr/local/bin/ghostmac-switch 2>/dev/null || true
mkdir -p /mnt/root/usr/local/share \"/mnt/root/System/Library/CoreServices/GhostMac Desktop.app/Contents/MacOS\"
cp -f /mnt/host/rosetta_test/ghostmac-launcher \"/mnt/root/System/Library/CoreServices/GhostMac Desktop.app/Contents/MacOS/GhostMac Desktop\" 2>/dev/null || true
chmod 755 \"/mnt/root/System/Library/CoreServices/GhostMac Desktop.app/Contents/MacOS/GhostMac Desktop\" 2>/dev/null || true
cat << 'DTPLIST' > \"/mnt/root/System/Library/CoreServices/GhostMac Desktop.app/Contents/Info.plist\"
<?xml version=\"1.0\" encoding=\"UTF-8\"?>
<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">
<plist version=\"1.0\">
<dict>
  <key>CFBundleName</key>
  <string>Desktop</string>
  <key>CFBundleDisplayName</key>
  <string>Desktop</string>
  <key>CFBundleExecutable</key>
  <string>GhostMac Desktop</string>
  <key>CFBundleIdentifier</key>
  <string>com.ghostmac.Desktop</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleVersion</key>
  <string>1.0</string>
  <key>CFBundleShortVersionString</key>
  <string>1.0</string>
  <key>LSMinimumSystemVersion</key>
  <string>10.15</string>
  <key>NSHighResolutionCapable</key>
  <true/>
</dict>
</plist>
DTPLIST
chmod 644 \"/mnt/root/System/Library/CoreServices/GhostMac Desktop.app/Contents/Info.plist\" 2>/dev/null || true
ln -sf \"/System/Library/CoreServices/GhostMac Desktop.app/Contents/MacOS/GhostMac Desktop\" /mnt/root/usr/local/bin/ghostmac-launcher 2>/dev/null || true
mkdir -p /mnt/root/var/root/Desktop /mnt/root/var/root/.Trash \"/mnt/root/System/Library/CoreServices/GhostMac Files.app/Contents/MacOS\" \"/mnt/root/System/Library/CoreServices/GhostMac Files.app/Contents/Resources\"
chmod 755 /mnt/root/var/root/Desktop /mnt/root/var/root/.Trash 2>/dev/null || true
cp -f /mnt/host/rosetta_test/ghostmac-files \"/mnt/root/System/Library/CoreServices/GhostMac Files.app/Contents/MacOS/GhostMac Files\" 2>/dev/null || true
chmod 755 \"/mnt/root/System/Library/CoreServices/GhostMac Files.app/Contents/MacOS/GhostMac Files\" 2>/dev/null || true
cp -f /mnt/root/System/Library/CoreServices/CoreTypes.bundle/Contents/Resources/FinderIcon.icns \"/mnt/root/System/Library/CoreServices/GhostMac Files.app/Contents/Resources/FinderIcon.icns\" 2>/dev/null || true
cat << 'FLPLIST' > \"/mnt/root/System/Library/CoreServices/GhostMac Files.app/Contents/Info.plist\"
<?xml version=\"1.0\" encoding=\"UTF-8\"?>
<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">
<plist version=\"1.0\">
<dict>
  <key>CFBundleName</key>
  <string>Files</string>
  <key>CFBundleDisplayName</key>
  <string>Files</string>
  <key>CFBundleExecutable</key>
  <string>GhostMac Files</string>
  <key>CFBundleIdentifier</key>
  <string>com.ghostmac.Files</string>
  <key>CFBundleIconFile</key>
  <string>FinderIcon</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleVersion</key>
  <string>1.0</string>
  <key>CFBundleShortVersionString</key>
  <string>1.0</string>
  <key>LSMinimumSystemVersion</key>
  <string>10.15</string>
  <key>NSHighResolutionCapable</key>
  <true/>
</dict>
</plist>
FLPLIST
chmod 644 \"/mnt/root/System/Library/CoreServices/GhostMac Files.app/Contents/Info.plist\" 2>/dev/null || true
ln -sf \"/System/Library/CoreServices/GhostMac Files.app/Contents/MacOS/GhostMac Files\" /mnt/root/usr/local/bin/ghostmac-files 2>/dev/null || true
cp -f /mnt/host/rosetta_test/catalina-wallpaper.jpg /mnt/root/usr/local/share/catalina-wallpaper.jpg 2>/dev/null || true
chmod 644 /mnt/root/usr/local/share/catalina-wallpaper.jpg 2>/dev/null || true
(
  i=0
  while [ \$i -lt 360 ]; do
    [ -e /mnt/root/private/var/run/systemkeychaincheck.done ] || { : > /mnt/root/private/var/run/systemkeychaincheck.done; chmod 644 /mnt/root/private/var/run/systemkeychaincheck.done; }
    if [ \$i -gt 0 ] && [ \$((i % 15)) -eq 0 ]; then
      {
        echo \"=== SNAPSHOT i=\$i ===\"
        ps
        echo \"=== /private/tmp ===\"
        ls -la /mnt/root/private/tmp/ 2>/dev/null || true
        echo \"=== ws.log ===\"
        cat /mnt/root/private/tmp/ws.log 2>/dev/null || echo \"(none)\"
        echo \"=== ghostmac_session.log ===\"
        cat /mnt/root/private/tmp/ghostmac_session.log 2>/dev/null || echo \"(none)\"
        for lf in /mnt/root/private/tmp/ghostmac_app_*.log; do
          [ -f \"\$lf\" ] || continue
          echo \"=== \$lf ===\"
          cat \"\$lf\" 2>/dev/null || true
        done
      } > /mnt/host/catalina-session-diag.txt 2>&1
    fi
    sleep 1
    i=\$((i + 1))
  done
) &
"
  # Generate desktop WindowServer & GhostMac session LaunchDaemons from the extracted rootfs,
  # preserving ALL original WindowServer MachServices while adding CI_ENABLE_CL_CPU=0 + OS_INSTALL=1 + RunAtLoad.
  python3 - "$CATALINA_SHARE_DIR" "$ROOT_DIR/tmp/rosetta_test" "$SESSION_APP_BIN" "$HOST_TZ" << 'PLPY'
import os, plistlib, sys

src_dir, out_dir, app_bin, host_tz = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]
ws_src = os.path.join(src_dir, "System/Library/LaunchDaemons/com.apple.WindowServer.plist")
if os.path.exists(ws_src):
    with open(ws_src, "rb") as f:
        pl = plistlib.load(f)
    env = dict(pl.get("EnvironmentVariables", {}))
    env.update({"CI_ENABLE_CL_CPU": "0", "DYLD_NO_FIX_PREBINDING": "1", "OS_INSTALL": "1"})
    pl["EnvironmentVariables"] = env
    pl["RunAtLoad"] = True
    pl["StandardOutPath"] = "/private/tmp/ws.log"
    pl["StandardErrorPath"] = "/private/tmp/ws.log"
    with open(os.path.join(out_dir, "com.apple.WindowServer.desktop.plist"), "wb") as f:
        plistlib.dump(pl, f, fmt=plistlib.FMT_XML, sort_keys=True)

session_pl = {
    "Label": "com.ghostmac.catalina.session",
    "RunAtLoad": True,
    "KeepAlive": {"SuccessfulExit": False},
    "ThrottleInterval": 3,
    "ProcessType": "Interactive",
    "POSIXSpawnType": "App",
    "StandardOutPath": "/private/tmp/ghostmac_session.log",
    "StandardErrorPath": "/private/tmp/ghostmac_session.log",
    "EnvironmentVariables": {
        "CI_ENABLE_CL_CPU": "0",
        "DYLD_NO_FIX_PREBINDING": "1",
        "OS_INSTALL": "1",
        "XTYPE_IGNORE_SERVER": "1",
        "HOME": "/var/root",
        "TZ": host_tz,
    },
    "ProgramArguments": [
        "/bin/sh",
        "-c",
        f'echo "[session] starting {app_bin}"; sleep 6; echo "[session] exec {app_bin}"; DYLD_INSERT_LIBRARIES=/usr/local/lib/libghostmac_scanout.dylib exec "{app_bin}"',
    ],
}
with open(os.path.join(out_dir, "com.ghostmac.catalina.session.plist"), "wb") as f:
    plistlib.dump(session_pl, f, fmt=plistlib.FMT_XML, sort_keys=True)
PLPY
  DESKTOP_PREP_SCRIPT="$DESKTOP_PREP_SCRIPT
if [ -f /mnt/host/rosetta_test/com.apple.WindowServer.desktop.plist ]; then
  cp /mnt/host/rosetta_test/com.apple.WindowServer.desktop.plist /mnt/root/System/Library/LaunchDaemons/com.apple.WindowServer.plist
  chown 0:0 /mnt/root/System/Library/LaunchDaemons/com.apple.WindowServer.plist
  chmod 644 /mnt/root/System/Library/LaunchDaemons/com.apple.WindowServer.plist
fi
if [ -f /mnt/host/rosetta_test/com.ghostmac.catalina.session.plist ]; then
  cp /mnt/host/rosetta_test/com.ghostmac.catalina.session.plist /mnt/root/System/Library/LaunchDaemons/com.ghostmac.catalina.session.plist
  chown 0:0 /mnt/root/System/Library/LaunchDaemons/com.ghostmac.catalina.session.plist
  chmod 644 /mnt/root/System/Library/LaunchDaemons/com.ghostmac.catalina.session.plist
fi
"
else
  DESKTOP_PREP_SCRIPT="
# Remove hanging tccd / fontd / crash-looping securityd / opaque InstallerProgress shield in RAM overlay
# (CoreText falls back to local fonts, launchservicesd + lsd run cleanly without securityd crash loop)
rm -f /mnt/root/System/Library/LaunchDaemons/com.apple.tccd.system.plist \\
      /mnt/root/System/Library/LaunchAgents/com.apple.tccd.plist \\
      /mnt/root/System/Library/LaunchDaemons/com.apple.fontd.plist \\
      /mnt/root/System/Library/LaunchAgents/com.apple.fontd.useragent.plist \\
      /mnt/root/System/Library/LaunchDaemons/com.apple.securityd.plist \\
      /mnt/root/System/Library/LaunchDaemons/com.apple.InstallerProgress.plist
cp /mnt/host/rosetta_test/com.apple.WindowServer.plist /mnt/root/System/Library/LaunchDaemons/com.apple.WindowServer.plist
# Replace /private/etc/rc.install in the RAM overlay so Recovery apps launch cleanly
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
DYLD_INSERT_LIBRARIES=/usr/local/lib/libghostmac_scanout.dylib \\\\
  $RC_APP_CMD
RCAPP
chmod 755 /mnt/root/private/etc/rc.install
"
fi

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
mount -t virtiofs rosetta /mnt/rosetta 2>/dev/null || true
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
# Make dirhelper on-demand with zero throttle so WindowServer & AppKit never stall at boot
$DESKTOP_PREP_SCRIPT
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
export GHOSTMAC_MODEL="$PROFILE_MODEL"
export GHOSTMAC_CPU_BRAND="$PROFILE_CPU_BRAND"
export GHOSTMAC_BOARD="$PROFILE_BOARD"
export IDROID_PANEL_BIND=0.0.0.0
TRANSLATOR_MODE="$TRANSLATOR_MODE"
TRANSLATOR_ARGS="$TRANSLATOR_ARGS"
TRANSLATOR_CMD=""
case "\$TRANSLATOR_MODE" in
  rosetta)
    [ -x /mnt/rosetta/rosetta ] && TRANSLATOR_CMD=/mnt/rosetta/rosetta
    ;;
  a2x)
    if [ -x /mnt/host/rosetta_test/x86-translator ]; then
      TRANSLATOR_CMD=/mnt/host/rosetta_test/x86-translator
    elif command -v a2x >/dev/null 2>&1; then
      TRANSLATOR_CMD="\$(command -v a2x)"
    elif [ -x /usr/local/bin/a2x ]; then
      TRANSLATOR_CMD=/usr/local/bin/a2x
    fi
    ;;
  fex)
    if [ -x /mnt/host/rosetta_test/x86-translator ]; then
      TRANSLATOR_CMD=/mnt/host/rosetta_test/x86-translator
    elif command -v FEXInterpreter >/dev/null 2>&1; then
      TRANSLATOR_CMD="\$(command -v FEXInterpreter)"
    fi
    ;;
  box64)
    if [ -x /mnt/host/rosetta_test/x86-translator ]; then
      TRANSLATOR_CMD=/mnt/host/rosetta_test/x86-translator
    elif command -v box64 >/dev/null 2>&1; then
      TRANSLATOR_CMD="\$(command -v box64)"
    fi
    ;;
  qemu)
    if [ -x /mnt/host/rosetta_test/x86-translator ]; then
      TRANSLATOR_CMD=/mnt/host/rosetta_test/x86-translator
    elif command -v qemu-x86_64-static >/dev/null 2>&1; then
      TRANSLATOR_CMD="\$(command -v qemu-x86_64-static)"
    elif command -v qemu-x86_64 >/dev/null 2>&1; then
      TRANSLATOR_CMD="\$(command -v qemu-x86_64)"
    fi
    ;;
  custom)
    [ -x /mnt/host/rosetta_test/x86-translator ] && TRANSLATOR_CMD=/mnt/host/rosetta_test/x86-translator
    ;;
  auto)
    if [ -x /mnt/rosetta/rosetta ]; then
      TRANSLATOR_CMD=/mnt/rosetta/rosetta
    elif [ -x /mnt/host/rosetta_test/x86-translator ]; then
      TRANSLATOR_CMD=/mnt/host/rosetta_test/x86-translator
    elif command -v a2x >/dev/null 2>&1; then
      TRANSLATOR_CMD="\$(command -v a2x)"
    elif command -v FEXInterpreter >/dev/null 2>&1; then
      TRANSLATOR_CMD="\$(command -v FEXInterpreter)"
    elif command -v box64 >/dev/null 2>&1; then
      TRANSLATOR_CMD="\$(command -v box64)"
    elif command -v qemu-x86_64-static >/dev/null 2>&1; then
      TRANSLATOR_CMD="\$(command -v qemu-x86_64-static)"
    elif command -v qemu-x86_64 >/dev/null 2>&1; then
      TRANSLATOR_CMD="\$(command -v qemu-x86_64)"
    fi
    ;;
esac
if [ -z "\$TRANSLATOR_CMD" ]; then
  echo "[guest] ERROR: No x86_64->ARM64 translator available for mode=\$TRANSLATOR_MODE." >/mnt/host/catalina-launchd.log
  echo "[guest] Hint: On macOS 28+ without Rosetta 2, pass --translator a2x --translator-bin <arm64-linux-elf> (or install a2x/FEXInterpreter/box64)." >>/mnt/host/catalina-launchd.log
  exit 127
fi
echo "[guest] x86_64 translator: \$TRANSLATOR_CMD (mode=\$TRANSLATOR_MODE)"
echo "[guest] x86_64 translator: \$TRANSLATOR_CMD (mode=\$TRANSLATOR_MODE)" >/mnt/host/catalina-launchd.log
# shellcheck disable=SC2086
exec "\$TRANSLATOR_CMD" \$TRANSLATOR_ARGS /mnt/host/rosetta_test/ikernel-linux-x86_64 \\
  --root /mnt/root --scratch /tmp/ik_s \\
  --panel "${PROFILE_PANEL_WIDTH}x${PROFILE_PANEL_HEIGHT}@${PROFILE_PANEL_PPI}" \\
  --panel-port 27042 \\
  --gpu "tcp:\$GW:19501" \\
  /sbin/launchd >>/mnt/host/catalina-launchd.log 2>&1
EOF
chmod +x "$ROOT_DIR/tmp/rosetta_test/guest-boot-catalina.sh"

if [[ "$DRY_RUN_TRANSLATOR" -eq 1 ]]; then
  echo "[start-catalina-rosetta] DRY_RUN_OK mode=$TRANSLATOR_MODE staged=$STAGED_TRANSLATOR_FLAG rosetta_args='${RUNNER_ROSETTA_ARGS[*]-}' guest_script=$ROOT_DIR/tmp/rosetta_test/guest-boot-catalina.sh"
  exit 0
fi

# 5. Launch Linux VM with Apple Rosetta 2 (auto/rosetta) or third-party x86_64 translator (a2x/fex/box64/qemu/custom)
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
  --ro-share "catalina:'"$CATALINA_SHARE_DIR"'" \
  --cpus 4 --ram-gb "'"$RAM_GB"'" '"${RUNNER_ROSETTA_ARGS[*]-}"'
' </dev/null >"$ROOT_DIR/logs/catalina-rosetta-vm.log" 2>&1 &

echo "[start-catalina-rosetta] Catalina VM launched (PID $!, translator=$TRANSLATOR_MODE)"
