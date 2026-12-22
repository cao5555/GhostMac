# GhostMac

**Run any Apple Silicon Mac identity — the M1–M6 series including Pro, Max and Ultra variants — as a native macOS VM with hardware Metal GPU acceleration, from macOS 11 Big Sur to macOS 27. Experimental x86_64 macOS 10.15 Catalina support via Apple Linux Rosetta 2. Manage everything in a native SwiftUI GUI, or stay headless and stream the guest to an Android tablet as its sole built-in touchscreen (~15 ms HEVC, Liquid Glass, Dynamic Island, native cursor).**

> **Minimum Host Requirement**: Apple Silicon Mac (M1–M6) with **16 GB unified memory minimum**. **macOS versions below 10.15 Catalina (10.14 Mojave and earlier) are not yet supported.**

### What's inside
- **Native `GhostMac.app` (SwiftUI, arm64)**: sidebar VM switcher, Create VM wizard (disk size / RAM / identity / macOS version, custom storage folder, multi-threaded CDN download, local image auto-detect), Import Local VM, pop-out and fullscreen VM windows with a draggable Dynamic Island control bar, per-VM and all-VM log export.
- **Any-Mac identity**: ARM64 identities across the M1–M6 series, including Pro / Max / Ultra variants (built-in presets cover M1 Pro, M2 Ultra, M5 Pro/Max/Ultra and M6; more can be added as `profiles/*.toml`) and Intel presets (MacBookPro16,1, MacPro7,1, iMac20,2). Incompatible OS/identity combos are greyed out.
- **Hardware Metal GPU**: `ikernel` + `reims-vgpu` + `gpu-host` route guest Metal to the host Apple Silicon GPU.
- **Experimental x86_64 Catalina (10.15.7)**: unmodified Apple-signed `launchd` and daemons run under Apple Linux Rosetta 2, with Catalina-side Metal on the host GPU. Desktop compositing is still in progress.
- **Headless touch mode (original use case)**: zero host windows, stream to an Android tablet over `adb` or Wi-Fi.

<p align="center">
  <img src="docs/assets/ghostmac-hero.jpg" alt="GhostMac running macOS 27.3 Liquid Glass with Dynamic Island and iOS 26+ Liquid Glass shortcut bar on Xiaomi Pad 7S Pro" width="100%" />
</p>

## System Requirements

| Component | Minimum Requirement | Notes |
|---|---|---|
| **Host Mac** | Apple Silicon (M1–M6), macOS 13+ | Requires Hypervisor.framework (HVF); macOS 14+ recommended for Rosetta 2 Linux VMs (x86_64 Catalina) |
| **Host Memory (RAM)** | **16 GB unified memory** | 8 GB for guest VM + 8 GB for host macOS, Metal `gpu-host`, and `VideoToolbox` |
| **Host Storage** | **40–50 GB free disk space** | ~32 GB guest macOS rootfs + ~5 GB Debian ARM64 VM + ~1.3 GB NVDIMM files + build/shader cache headroom (64 GB+ recommended if keeping IPSW locally) |
| **Android Tablet** *(optional)* | Android 11+ (API 30+), hardware HEVC decoder | Only required for Headless Tablet Mode; USB-C cable (`adb`) or 5 GHz Wi-Fi LAN |

> **Wallpaper Recommendation (Public Release)**: Use a **static wallpaper** (e.g., Sonoma Horizon or static 4K Golden Gate) by default so lower-core Apple Silicon Macs stay cool and responsive without CPU-decoding 4K 10-bit HEVC aerial videos. See [docs/INSTALL.md](docs/INSTALL.md#6-prepare-the-guest-macos-rootfs-static-wallpaper-recommended) for details.

## Highlights

- **100% Headless on Mac Host**: Runs inside a zero-window QEMU HVF VM (`-display none`) on Apple Silicon (tested on Mac mini M6, 16 GB unified memory, fixed 8 GB guest RAM) — no floating VM windows, no screen mirroring clutter.
- **True Native Touch-Mac Identity**: Guest macOS 27.3 (`26C5047e`) boots as a single-display `MacBook Pro` (`14-inch PROLED XDR Display`, `Apple M5 Max`, `Mac17,11`) with **Dynamic Island**, **Liquid Glass** transparent MenuBar & Dock, and native **System Settings → Touch Display** gestures.
- **Zero-Copy Dual NVDIMM + Apple Metal GPU**:
  - `1024 MiB` GPU region NVDIMM + `256 MiB` surface/RPC NVDIMM mapped as cacheable `MT_NORMAL` via a 55-line Linux kernel module (`mactouch_shm.ko`).
  - Native macOS `gpu-host` offloads Vulkan/Metal rendering directly to Apple Silicon Metal (**0 Metal shader compilation errors** on Liquid Glass shaders).
  - Double-buffered `BGRA8` NVDIMM scanout wrapped directly into `CVPixelBufferCreateWithBytes` → hardware `VideoToolbox` HEVC encode (**~9.1–9.8 ms** encode, **~15 ms** glass-to-photon).
- **Two Display Modes (Tablet Stream OR Native Local macOS Window)**:
  - **Headless Tablet Mode** (`./scripts/start-ikernel-stack.sh`): Zero host VM windows; streams via VideoToolbox HEVC over USB-C (`adb reverse`, ~15 ms) or Wi-Fi LAN (`0.0.0.0:19000`) to an Android tablet.
  - **Native Local Window Mode** (`./scripts/start-local-window.sh`): Standalone 173 KB `ghostmac-window` AppKit + Metal viewer reading the same zero-copy NVDIMM `BGRA8` scanout directly (`< 1 ms` local latency, zero VideoToolbox encode, single-pass Metal scanout + hardware cursor plane, full macOS keyboard/mouse/scroll HID forwarding — **no Android tablet required**).
- **iOS 26+ Liquid Glass Android Kiosk Client**:
  - Collapsible top Liquid Glass shortcut bar (`Esc`, `Tab`, sticky `⌃`/`⌥`/`⌘`, `⌘Space`, `⌨`, `⚙`) with **adjustable glass opacity (`10%–100%`)** and launcher long-press shortcut to Settings.
  - **Auto-hide soft keyboard icon** when a Bluetooth/USB hardware keyboard is connected.
  - **On-Demand Native macOS Cursor**: Zero cursor when using finger touch; connect a Bluetooth/USB mouse or trackpad to get the native macOS hardware cursor plane (`IDCB`/`IDCP`) with hover, left/right/middle/back/forward buttons, and 2-axis scroll wheel.

<p align="center">
  <img src="docs/assets/ghostmac-cursor.jpg" alt="Native macOS cursor plane and Liquid Glass Dock" width="49%" />
  <img src="docs/assets/ghostmac-touch-settings.jpg" alt="Native macOS Touch Display settings on Android tablet" width="49%" />
</p>

## Architecture

```
Android Tablet (GhostMac / MacTouch Kiosk, Kotlin)
  ├─ MediaCodec Low-Latency HEVC Decoder ◀── USB-C adb reverse / Wi-Fi TCP (:19000) ──┐
  └─ Raw Multitouch (TMTV) + Mouse/Scroll (PMTV) + Keyboard (KMTV) ───────────────────┤
                                                                                      ▼
Apple Silicon Mac Host (Zero VM Windows)
  ├─ mac-touch-feeder (Swift, Release)
  │    ├─ Zero-copy BGRA8 NVDIMM scanout -> CVPixelBufferCreateWithBytes -> VideoToolbox HEVC (~9 ms)
  │    ├─ On-demand hardware cursor plane compositor ('IDCB'/'IDCP' when mouse active)
  │    └─ Touch ('IDTC') / Pointer ('IDPT') / Scroll ('IDCR') / Key ('IDKY') injector -> :27042
  ├─ gpu-host (native macOS arm64, KosmicKrisp -> Apple Silicon Metal)
  │    ├─ 1024 MiB GPU Region NVDIMM (/dev/mactouch_region)
  │    └─ 256 MiB Surface RAM + 64-slot lock-free gpulink RPC Ring (/dev/mactouch_surface)
  └─ QEMU aarch64 HVF (Headless 8 GB / 6 vCPU Debian 12 ARM64, -display none)
       └─ mactouch_shm.ko (MT_NORMAL cacheable NVDIMM) -> ikernel-linux-arm64 -> macOS 27.3 /sbin/launchd
```

See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) for the full port map, memory layout, and NVDIMM design.

## Repository Layout

- `feeder/` — macOS Swift package (`VideoEncoder`, zero-copy `FrameSource`, `TcpStreamServer`, `UdpSender`, `TouchReceiver`, `InputInjector`)
- `android/` — Kotlin Android Kiosk app (`MediaCodec` low-latency decoder, iOS 26+ Liquid Glass UI, raw multitouch + mouse/trackpad + soft keyboard) and standalone `build-apk.sh` (~2 s build, no Gradle required)
- `ikernel-bridge/linux-vm/mactouch_shm/` — 55-line Linux ARM64 kernel module exposing QEMU NVDIMM as `MT_NORMAL` cacheable shared memory
- `ikernel-bridge/patches/` — Minimal upstream patches for `idroid`, `reims-vgpu`, and `metal2vulkan`
- `profiles/` — Declarative device-tree profiles (ARM64: `mbp14-touch.toml`, `mbp14-m1-pro.toml`, `mba13-notchless.toml`, `mbp16-xdr.toml`, `imac-4k.toml`, `macstudio-m2-ultra.toml`, `macstudio-m5-ultra.toml`; Intel x86_64: `mbp16-catalina-i9.toml`, `macpro71-xeon.toml`)
- `scripts/` — Build & start/stop/profile/calibration scripts (`build-app.sh`, `start-ikernel-stack.sh`, `start-local-window.sh`, `start-catalina-rosetta.sh`, `stop-ikernel-stack.sh`, `load-profile.py`, `calibrate-touch.sh`, `collect-logs.sh`)
- `config/` — `example.toml` (copy to `config/local.toml`, gitignored)
- `docs/` — [ARCHITECTURE.md](docs/ARCHITECTURE.md), [ACCEPTANCE.md](docs/ACCEPTANCE.md), [TROUBLESHOOTING.md](docs/TROUBLESHOOTING.md)

## Quick Start

> **Full step-by-step setup**: See the **[Installation & Deployment Guide (docs/INSTALL.md)](docs/INSTALL.md)** for complete toolchain prerequisites, upstream patch instructions, `mactouch_shm.ko` setup, and static wallpaper configuration.

> **Note**: GhostMac does **not** redistribute macOS images, firmware, or proprietary Apple assets. Supply your own legally obtained macOS rootfs and build the upstream components with the patches in `ikernel-bridge/patches/`.

### 1. Download or Build the Native macOS GUI App (`GhostMac.app`) & Feeder
Pre-built preview releases (`.dmg` and `.tar.gz`) are available on [GitHub Releases (`v0.1.0`)](https://github.com/cao5555/GhostMac/releases/tag/v0.1.0) *(ad-hoc signed — run `xattr -cr /Applications/GhostMac.app` if Gatekeeper warns)*. To build from source:
```bash
# Build & codesign dist/GhostMac.app (native SwiftUI + zero-copy Metal GUI, no Xcode required)
./scripts/build-app.sh
open dist/GhostMac.app

# Or build the headless CLI feeder only
cd feeder && swift build -c release
```

### 2. Build & Install the Android Kiosk APK
```bash
./android/build-apk.sh
adb install -r android/build-cli/MacTouchKiosk-debug.apk
```

### 3. Start / Stop (With Device-Tree Profiles)
```bash
cp config/example.toml config/local.toml

# List built-in declarative device-tree profiles
./scripts/load-profile.py --list

# Option A: Headless Mac -> Android Tablet Touchscreen Mode (zero host windows)
./scripts/start-ikernel-stack.sh --profile mbp14-touch

# Option B: Native Local macOS Window Mode (no Android tablet required, < 1 ms zero-copy Metal)
./scripts/start-local-window.sh --profile mba13-notchless
# Or try --profile mbp16-xdr | --profile imac-4k | --profile path/to/custom.toml

# Option C (Experimental): Pre-Big Sur x86_64 macOS 10.15.7 Catalina via Rosetta 2 + Metal
./scripts/start-catalina-rosetta.sh --profile profiles/mbp16-catalina-i9.toml --ram-gb 4

# Stop all daemons (or simply click Apple Menu -> Shut Down inside guest macOS)
./scripts/stop-ikernel-stack.sh
```

### 4. Switching Between USB-C & Wi-Fi
- Long-press the **MacTouch Kiosk** icon on your Android home screen (or tap `⚙` in the top Liquid Glass bar) to open Settings:
  - **USB-C**: tap `USB-C (127.0.0.1)` (uses `adb reverse tcp:19000 tcp:19000`).
  - **Wi-Fi**: enter your Mac's LAN IP (`192.168.x.x`).

## Roadmap

Because GhostMac decouples guest macOS userland from Apple's XNU kernel, hardware kexts, and AGX GPU generation, we are evolving it into a general-purpose **Apple Silicon multi-version & custom-device-tree ARM64 macOS runtime**:

- [x] **Phase 1 — Native Local Zero-Copy Metal Window (`ghostmac-window` & `GhostMac.app`)**: Run GhostMac directly in a native SwiftUI/Metal macOS GUI without an Android tablet (`< 1 ms` latency, zero VideoToolbox encode, VM creation/import wizard, custom disk folder, pop-out fullscreen window with draggable Dynamic Island control bar, log export, full keyboard/mouse/scroll HID + hardware cursor plane).
- [x] **Phase 2 — Declarative Device-Tree Profiles**: Switch guest identity (`Mac17,11` touch MBP, `M1 Pro`, `M2 Ultra`, `M5 Ultra`, notchless MacBook Air, 16-inch XDR MBP, 4K iMac, Intel `MacBookPro16,1` / `MacPro7,1`, custom DPI/aspect ratio, Dynamic Island) via `profiles/*.toml` and `--profile`.
- [ ] **Phase 3 — Multi-Version ARM64 macOS Matrix** *(in progress)*: GUI catalog covers macOS 11–27 (live-verified on macOS 27.3 `26C5047e`). Expanding Darwin/IOKit/Metal SPI compatibility for older ARM64 macOS releases.
- [ ] **Phase 4 — Pre-Big Sur x86_64 macOS (Route 2: `ikernel-linux-x86_64` + Apple Linux Rosetta 2)** *(M4.0–M4.13 live; compositor surface swap remaining)*: Unmodified Apple-signed macOS 10.15.7 Catalina `/sbin/launchd` + 45+ daemons run under Apple Linux Rosetta 2 (`VZLinuxRosettaDirectoryShare`), native Catalina x86_64 `reims-graphics.bundle` achieves verified hardware Apple Silicon M6 Metal blit & pixel readback (`1.74 ms`), shared-`memfd` `IOFramebuffer` scans out `3072×1920` frames on `:27042`, and `WindowServer` passes `CoreDisplay` initialization with zero crashes. Next: **M4.14** (compositor `IOSurface`/`IOAccelSurface` swap to VRAM for the first desktop/installer window). **Versions below macOS 10.15 Catalina (10.14 Mojave and earlier) are not yet supported.** Details in [docs/X86_64_ROSETTA_DESIGN.md](docs/X86_64_ROSETTA_DESIGN.md).

## Documentation
- [Installation & Deployment Guide](docs/INSTALL.md)
- [Architecture & Memory Map](docs/ARCHITECTURE.md)
- [Phase 4: Pre-Big Sur x86_64 Rosetta/FEX Design](docs/X86_64_ROSETTA_DESIGN.md)
- [Acceptance Checklist & Benchmarks](docs/ACCEPTANCE.md)
- [Troubleshooting Guide](docs/TROUBLESHOOTING.md)

## License

Original GhostMac code (`feeder/`, `android/`, `scripts/`, `config/`, `docs/`) is licensed under **[MITNC-1.0](LICENSE)** (`LicenseRef-MITNC-1.0`).

Upstream patches and the Linux kernel module remain strictly under their respective upstream copyleft licenses:
- `ikernel-bridge/linux-vm/mactouch_shm/`: **GPL-2.0-only**
- `ikernel-bridge/patches/0001-idroid-upstream-nvdimm-shm.patch`: **GPL-3.0-only**
- `ikernel-bridge/patches/0002-reims-vgpu-region-shm.patch`: **GPL-2.0-or-later OR LGPL-3.0-or-later**
- `ikernel-bridge/patches/0003-metal2vulkan-macos-dontunroll.patch`: **GPL-2.0-or-later OR LGPL-3.0-or-later**
- `ikernel-bridge/patches/0004-idroid-upstream-x86_64-rosetta.patch`: **GPL-3.0-only**
- `ikernel-bridge/patches/0005-reims-vgpu-catalina-x86_64-bundle.patch`: **GPL-2.0-or-later OR LGPL-3.0-or-later**
- `qemu-patches/`: **GPL-2.0-only**
