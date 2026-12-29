# GhostMac — Installation & Deployment Guide

This guide walks through building, configuring, and deploying **GhostMac** on an Apple Silicon Mac and an Android tablet from scratch.

---

## 1. System Requirements

### Host Mac (Required)
- **Chip**: Apple Silicon Mac (M1 / M2 / M3 / M4 / M5 / M6) with Hypervisor.framework (HVF) support.
- **Memory (RAM)**: **16 GB unified memory minimum** (8 GB fixed allocation for the headless guest VM + 8 GB reserved for the macOS host, native Metal `gpu-host`, and `VideoToolbox`).
  - *Tip*: Avoid running large local LLMs (e.g., Ollama) concurrently on a 16 GB host; `start-ikernel-stack.sh` prints a warning if `ollama` is detected.
- **Storage**: **50 GB free disk space minimum** (~32 GB for the guest macOS rootfs image, ~5 GB for the Debian ARM64 VM image, ~1.3 GB for NVDIMM shared-memory backing files, and ~10 GB headroom for build artifacts and shader caches).
  - *Recommended*: **64 GB+ free** if you keep the downloaded macOS IPSW archive locally.
- **Host OS**: **macOS 13 Ventura or newer** (tested on macOS 27.3 Beta `26C5047e`). Rosetta 2 is **not required** for ARM64 guest macOS 11–27; macOS 14 Sonoma+ with Rosetta 2 is only needed for experimental x86_64 guest macOS 10.15 Catalina.

> **Guest OS Notice**: **Guest** macOS versions below 10.15 Catalina (10.14 Mojave and earlier) are **not yet supported**, **Apple Silicon A12Z DTK (`ADP3,2` / macOS 11.0 Beta 10 `20A5395g`) is currently unavailable (WIP)**, and 10.15.7 Catalina is **experimental** (full 15.34 GB Catalina desktop with wallpaper, Dock, `GhostMac Files.app`, top-right Menu Bar dropdowns, and switchable Rosetta 2 / FEX-Emu x86_64 translators). Pre-built `GhostMac.app` preview releases (`.dmg` / `.tar.gz`) are available on [GitHub Releases (`v0.2.0`)](https://github.com/cao5555/GhostMac/releases/tag/v0.2.0).

### Android Tablet (Required)
- **OS**: Android 11 or newer (API 30+).
- **Decoder**: Hardware HEVC (`MediaCodec` `video/hevc`) decoder.
- **Connection**: USB-C data cable (`adb` enabled) for ~15 ms zero-drop streaming, or 5 GHz Wi-Fi LAN.

---

## 2. Host Prerequisites

Install the required build toolchains on your Mac:

```bash
# 1. Xcode Command Line Tools (Swift, clang, Metal)
xcode-select --install

# 2. Homebrew packages (QEMU, Go, Rust, Android platform-tools)
brew install qemu go rust android-platform-tools
```

For building the Android APK (`./android/build-apk.sh`), ensure Android Studio (or standalone Android SDK build-tools + `kotlinc`) is installed and `ANDROID_HOME` points to your SDK directory (default: `~/Library/Android/sdk`).

---

## 3. Clone GhostMac & Apply Upstream Patches

GhostMac does not redistribute upstream copyleft source trees. Clone the upstream repositories into `ikernel-bridge/src/` and apply the 5 minimal patches provided in `ikernel-bridge/patches/`:

```bash
git clone https://github.com/cao5555/GhostMac.git
cd GhostMac
mkdir -p ikernel-bridge/src

# 1. Upstream iDroid (ikernel + fwprep) — ARM64 NVDIMM SHM + x86_64 Rosetta 2 port
git clone https://github.com/tiann/iDroid.git ikernel-bridge/src/idroid-upstream
git -C ikernel-bridge/src/idroid-upstream apply \
  "$(pwd)/ikernel-bridge/patches/0001-idroid-upstream-nvdimm-shm.patch"
git -C ikernel-bridge/src/idroid-upstream apply \
  "$(pwd)/ikernel-bridge/patches/0004-idroid-upstream-x86_64-rosetta.patch"

# 2. Upstream reims-vgpu (Metal/Vulkan bridge) — region SHM + Catalina x86_64 bundle
git clone <reims-vgpu-upstream-url> ikernel-bridge/src/reims-vgpu
git -C ikernel-bridge/src/reims-vgpu apply \
  "$(pwd)/ikernel-bridge/patches/0002-reims-vgpu-region-shm.patch"
git -C ikernel-bridge/src/reims-vgpu apply \
  "$(pwd)/ikernel-bridge/patches/0005-reims-vgpu-catalina-x86_64-bundle.patch"

# 3. Upstream metal2vulkan (macOS Liquid Glass DontUnroll fix)
git clone <metal2vulkan-upstream-url> ikernel-bridge/src/metal2vulkan
git -C ikernel-bridge/src/metal2vulkan apply \
  "$(pwd)/ikernel-bridge/patches/0003-metal2vulkan-macos-dontunroll.patch"
```

---

## 4. Build Native macOS `gpu-host` & `ikernel-linux-arm64`

1. **Build patched `libreims_vgpu.dylib`** (with the `metal2vulkan` macOS `DontUnroll` patch that prevents `MTLCompilerService` OOM crashes on macOS 27.3 Liquid Glass shaders):
   - Build `reims-vgpu` in release mode and place `libreims_vgpu.dylib` into `ikernel-bridge/dist/lib/`.
   - Ad-hoc codesign it:
     ```bash
     codesign -s - --force ikernel-bridge/dist/lib/libreims_vgpu.dylib
     ```
2. **Build native macOS `gpu-host`** from `ikernel-bridge/host/gpu-host.cpp` linked against `ikernel-bridge/dist/lib/libreims_vgpu.dylib`, outputting to `ikernel-bridge/dist/bin/gpu-host`.
3. **Cross-compile (or build inside the Debian ARM64 VM)** `ikernel-linux-arm64` from `ikernel-bridge/src/idroid-upstream` and place it at `ikernel-bridge/dist/bin/ikernel-linux-arm64`.
4. Clear any stale shader caches before first launch:
   ```bash
   rm -rf ~/.cache/reims-vgpu-rt ~/.cache/reims-vgpu-pipeline-answers
   ```

---

## 5. Set Up the Headless 8 GB Debian 12 ARM64 VM & `mactouch_shm.ko`

1. Download the official Debian 12 ARM64 `nocloud` qcow2 image into `ikernel-bridge/linux-vm/debian-work.qcow2` and generate an SSH keypair at `tmp/debian_id_ed25519`.
2. Ensure your `qemu-system-aarch64` binary has the `com.apple.security.hypervisor` entitlement (required for `-accel hvf` on Apple Silicon).
3. Boot the headless Debian VM once (`./ikernel-bridge/scripts/start-debian-vm.sh`), SSH in on port `2223`, and build the 55-line `mactouch_shm.ko` kernel module so QEMU's two NVDIMMs are exposed as cacheable `MT_NORMAL` shared memory (`/dev/mactouch_region` and `/dev/mactouch_surface`):

```bash
ssh -i tmp/debian_id_ed25519 -p 2223 root@127.0.0.1 '
  apt-get update && apt-get install -y linux-headers-$(uname -r) build-essential
  mkdir -p /root/mactouch_shm
  cp /mnt/host/linux-vm/mactouch_shm/* /root/mactouch_shm/
  make -C /root/mactouch_shm
  insmod /root/mactouch_shm/mactouch_shm.ko
  ls -la /dev/mactouch_region /dev/mactouch_surface
'
```

---

## 6. Prepare the Guest macOS Rootfs (Static Wallpaper Recommended)

1. Extract a legally obtained macOS IPSW (`26C5047e`) into a 32 GB `ext4` disk image (`ikernel-bridge/linux-vm/mac-pro-root.img`, mounted at `/srv/mac-pro` inside Debian) using `fwprep`.
2. **Enable Native MenuBar & Liquid Glass** (remove mobile-GPU fallback overrides if present in the prepared rootfs):
   ```bash
   ssh -i tmp/debian_id_ed25519 -p 2223 root@127.0.0.1 '
     rm -f /srv/mac-pro/root/Library/Preferences/FeatureFlags/Domain/MenuBar.plist
     rm -f /srv/mac-pro/root/Library/Preferences/FeatureFlags/Domain/IconServices.plist
   '
   ```
   Also ensure `reduceTransparency` is `false` in `/srv/mac-pro/root/Users/darwin/Library/Preferences/com.apple.universalaccess.plist` and `EnhancedBackgroundContrastEnabled` is `0` in `com.apple.Accessibility.plist`.
3. **Static Wallpaper Configuration (Recommended Default)**:
   - For broad Apple Silicon compatibility (M1–M6) and minimal idle CPU usage, **keep a static wallpaper** (such as `Sonoma Horizon.heic` or static 4K `DefaultAerial.jpg`) in `Users/darwin/Library/Application Support/com.apple.wallpaper/Store/Index.plist`.
   - To eliminate the solid-blue pre-login lock screen fallback, convert your chosen static wallpaper to PNG and place it at:
     ```text
     /srv/mac-pro/root/private/var/db/Wallpapers/<darwin-GeneratedUID>/Wallpaper.png
     ```
   - *(Optional — High-End Apple Silicon Only)*: If you want the animated 4K 10-bit HEVC `Golden Gate.mov` aerial wallpaper, set `Choices[0].Provider` to `"default"` in `Index.plist`. Note that guest video decoding runs on CPU; only enable this on high-core-count Apple Silicon hosts.

---

## 7. Build the macOS Feeder & Android Kiosk App

### Build `mac-touch-feeder` (Swift, Release)
```bash
cd feeder
swift build -c release
cd ..
cp config/example.toml config/local.toml
```

### Build & Install `MacTouch Kiosk` (Android APK)
Connect your Android tablet via USB-C with USB Debugging enabled, then run:
```bash
./android/build-apk.sh
adb install -r android/build-cli/MacTouchKiosk-debug.apk
```

---

## 8. Launch, Connect & Stop

### Start Everything
```bash
./scripts/start-ikernel-stack.sh
```
This script:
1. Checks host memory headroom (warns if Ollama is running).
2. Starts native `gpu-host` (`tcp:19500`, dual NVDIMM zero-copy SHM).
3. Boots the headless 8 GB Debian ARM64 HVF VM (`-display none`).
4. Loads `mactouch_shm.ko`, mounts `/srv/mac-pro`, and launches `ikernel-linux-arm64` under `/tmp/ikernel-supervisor.sh` (automatically handles macOS **Restart** and **Shut Down**).
5. Sets up `adb reverse tcp:19000 tcp:19000` and launches **MacTouch Kiosk** on the tablet.
6. Starts `mac-touch-feeder` (zero-copy NVDIMM scanout → VideoToolbox HEVC).

### Switching Between USB-C & Wi-Fi
- Long-press the **MacTouch Kiosk** icon on your tablet home screen (or tap `⚙` in the top iOS 26+ Liquid Glass bar) to open **Settings**:
  - **USB-C Mode**: Tap `USB-C (127.0.0.1)` (lowest latency, ~15 ms).
  - **Wi-Fi LAN Mode**: Enter your Mac's LAN IP (`192.168.x.x`). `mac-touch-feeder` listens on `0.0.0.0:19000` over full-duplex `TCP_NODELAY`.
  - **Liquid Glass UI**: Adjust the **Liquid Glass Opacity** slider (`10%–100%`), toggle the top shortcut bar, or enable auto-hiding the soft keyboard button when a Bluetooth/USB keyboard is connected.

### Stop Everything
Either click **Apple Menu → Shut Down** inside macOS (which automatically powers off the Debian VM and stops `feeder` & `gpu-host`), or run manually on your Mac:
```bash
./scripts/stop-ikernel-stack.sh
```
