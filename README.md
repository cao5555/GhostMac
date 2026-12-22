# GhostMac

**Run any Apple Silicon Mac identity — the M1–M6 series including Pro, Max, and Ultra variants — as a native macOS VM with hardware Metal GPU acceleration, from macOS 11 Big Sur to macOS 27. Includes experimental x86_64 macOS 10.15.7 Catalina support via Apple Linux Rosetta 2 *(not yet usable)*, a native SwiftUI VM manager (`GhostMac.app`), and an optional headless streaming mode to turn an Android tablet into a touch display.**

> **Minimum Host Requirement**: Apple Silicon Mac (M1–M6) running **macOS 13 Ventura or newer** with **16 GB unified memory minimum** *(Rosetta 2 is **not required** for ARM64 guest macOS 11–27; macOS 14 Sonoma+ with Rosetta 2 is only needed for experimental x86_64 guests)*.
> **Guest OS Notice**: **Guest** macOS versions below 10.15 Catalina (10.14 Mojave and earlier) are **not yet supported**, and 10.15.7 Catalina is **experimental / not yet usable** (boot/GPU milestones live; desktop compositor pending).

<p align="center">
  <img src="docs/assets/ghostmac-hero.jpg" alt="GhostMac running macOS 27.3 Liquid Glass with Dynamic Island" width="100%" />
</p>

## System Requirements

| Component | Minimum Requirement | Notes |
|---|---|---|
| **Host Mac** | Apple Silicon (M1–M6), **macOS 13 Ventura+** | Requires Hypervisor.framework (HVF); Rosetta 2 is **not required** for ARM64 guests (macOS 14 Sonoma+ w/ Rosetta 2 only for experimental x86_64 Catalina) |
| **Host Memory (RAM)** | **16 GB unified memory** | 8 GB for guest VM + 8 GB for host macOS, Metal `gpu-host`, and `VideoToolbox` |
| **Host Storage** | **40–50 GB free disk space** | ~32 GB guest macOS rootfs + ~5 GB Debian ARM64 VM + ~1.3 GB NVDIMM files + build/shader cache headroom (64 GB+ recommended if keeping IPSW locally) |
| **Android Tablet** *(optional)* | Android 11+ (API 30+), hardware HEVC decoder | Only required for Optional Headless Tablet Mode; USB-C cable (`adb`) or 5 GHz Wi-Fi LAN |

> **Wallpaper Recommendation (Public Release)**: Use a **static wallpaper** (e.g., Sonoma Horizon or static 4K Golden Gate) by default so lower-core Apple Silicon Macs stay cool and responsive without CPU-decoding 4K 10-bit HEVC aerial videos. See [docs/INSTALL.md](docs/INSTALL.md#6-prepare-the-guest-macos-rootfs-static-wallpaper-recommended) for details.

## Highlights

- **Native `GhostMac.app` GUI (SwiftUI, arm64)**:
  - Sidebar VM switcher, **Create VM** wizard (disk size, RAM, Mac identity, macOS version, custom storage folder, multi-threaded CDN image download, and local `.dmg`/`.img`/`.ipsw`/`.raw` auto-detection).
  - **Import Local VM…** wizard with automatic Catalina x86_64 / Mojave / ARM64 detection.
  - Pop-out standalone VM display window with fullscreen support and a **draggable translucent top Dynamic Island control bar** (Shutdown / Restart / Cursor Grab toggle), plus per-VM and all-VM log export.
- **Any-Mac Identity Spoofing (`profiles/*.toml`)**:
  - ARM64 Apple Silicon identities across the **M1–M6 series** including Pro / Max / Ultra variants (built-in presets: `M1 Pro`, `M2 Ultra`, `M5 Max`, `M5 Ultra`, `Mac17,11` touch MBP, notchless MacBook Air, 16-inch XDR MBP, 4K iMac; more can be added via `profiles/*.toml`).
  - Intel x86_64 presets (`MacBookPro16,1`, `MacPro7,1`, `iMac20,2`). Incompatible OS/identity combinations are automatically greyed out in unified menus.
- **Zero-Copy Dual NVDIMM + Apple Silicon Metal GPU**:
  - `1024 MiB` GPU region NVDIMM + `256 MiB` surface/RPC NVDIMM mapped as cacheable `MT_NORMAL` via a 55-line Linux kernel module (`mactouch_shm.ko`).
  - Native macOS `gpu-host` offloads Vulkan/Metal rendering directly to the host Apple Silicon Metal GPU (**0 Metal shader compilation errors** on Liquid Glass shaders).
  - Native **macOS 27.3 (`26C5047e`)** runs at 60 fps with full **Liquid Glass** MenuBar & Dock, **Dynamic Island**, and native **System Settings → Touch Display** gestures.
- **Experimental x86_64 macOS 10.15.7 Catalina (Phase 4 — Route 2)**:
  - Runs unmodified Apple-signed x86_64 Catalina `/sbin/launchd` + 45+ daemons under Apple Linux Rosetta 2 (`VZLinuxRosettaDirectoryShare`) via `ikernel-linux-x86_64`.
  - Native Catalina x86_64 `reims-graphics.bundle` (no `IOGPU.framework` dependency) achieves verified hardware Apple Silicon M6 Metal blit & pixel readback (**1.74 ms**).
  - Shared-`memfd` `IOFramebuffer` scans out live `3072×1920` frames on `:27042`; `WindowServer` passes `CoreDisplay` initialization with zero crashes *(compositor `IOSurface` swap to VRAM in progress)*.
- **Optional Headless Tablet Streaming Mode**:
  - Zero host VM windows; streams the guest via zero-copy `CVPixelBufferCreateWithBytes` → `VideoToolbox` HEVC (**~9.1–9.8 ms** encode, **~15 ms** glass-to-photon) over USB-C (`adb reverse`) or 5 GHz Wi-Fi LAN to an Android tablet.
  - Android kiosk client (`android/`) features an iOS 26+ Liquid Glass collapsible shortcut bar (`Esc`, `Tab`, sticky `⌃`/`⌥`/`⌘`, `⌘Space`, `⌨`, `⚙`), adjustable opacity (`10%–100%`), auto-hide soft keyboard icon when a hardware keyboard is connected, and on-demand native macOS hardware cursor (`IDCB`/`IDCP`).

<p align="center">
  <img src="docs/assets/ghostmac-cursor.jpg" alt="Native macOS cursor plane and Liquid Glass Dock" width="49%" />
  <img src="docs/assets/ghostmac-touch-settings.jpg" alt="Native macOS Touch Display settings on Android tablet" width="49%" />
</p>

## Architecture

### Primary Modes: Native Local GUI (`GhostMac.app`) & Window Viewer
```
Apple Silicon Mac Host (16 GB RAM min)
  ├─ GhostMac.app / ghostmac-window (SwiftUI + AppKit + Metal, < 1 ms local latency)
  │    ├─ Zero-copy BGRA8 NVDIMM scanout (no VideoToolbox encode overhead)
  │    └─ Full macOS keyboard / mouse / trackpad / scroll + hardware cursor ('IDCB'/'IDCP')
  ├─ gpu-host (native macOS arm64, KosmicKrisp -> Apple Silicon Metal)
  │    ├─ 1024 MiB GPU Region NVDIMM (/dev/mactouch_region)
  │    └─ 256 MiB Surface RAM + 64-slot lock-free gpulink RPC Ring (/dev/mactouch_surface)
  ├─ ARM64 Guest Path (macOS 11–27):
  │    └─ QEMU aarch64 HVF (Debian 12 ARM64) -> mactouch_shm.ko -> ikernel-linux-arm64 -> macOS /sbin/launchd
  └─ x86_64 Guest Path (Experimental Catalina 10.15.7):
       └─ Apple Virtualization.framework (VZLinuxRosettaDirectoryShare) -> ikernel-linux-x86_64 -> Catalina /sbin/launchd
```

### Optional Mode: Headless Android Tablet Streaming
```
Android Tablet (MacTouch Kiosk, Kotlin)
  ├─ MediaCodec Low-Latency HEVC Decoder ◀── USB-C adb reverse / Wi-Fi TCP (:19000) ──┐
  └─ Raw Multitouch (TMTV) + Mouse/Scroll (PMTV) + Keyboard (KMTV) ───────────────────┤
                                                                                      ▼
Apple Silicon Mac Host (Zero VM Windows, -display none)
  └─ mac-touch-feeder (Swift, Release)
       ├─ Zero-copy BGRA8 NVDIMM scanout -> CVPixelBufferCreateWithBytes -> VideoToolbox HEVC (~9 ms)
       └─ Touch ('IDTC') / Pointer ('IDPT') / Scroll ('IDCR') / Key ('IDKY') injector -> :27042
```

See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) for the full port map, memory layout, and NVDIMM design, and [docs/X86_64_ROSETTA_DESIGN.md](docs/X86_64_ROSETTA_DESIGN.md) for the Rosetta 2 x86_64 architecture.

## Repository Layout

- `feeder/` — macOS Swift package containing `GhostMac.app` GUI (`GhostMacApp`), local viewer (`ghostmac-window`), and optional headless streamer (`VideoEncoder`, zero-copy `FrameSource`, `TcpStreamServer`, `UdpSender`, `TouchReceiver`, `InputInjector`)
- `android/` — *(Optional)* Kotlin Android Kiosk app (`MediaCodec` low-latency decoder, iOS 26+ Liquid Glass UI, raw multitouch + mouse/trackpad + soft keyboard) and standalone `build-apk.sh` (~2 s build, no Gradle required)
- `ikernel-bridge/linux-vm/mactouch_shm/` — 55-line Linux ARM64 kernel module exposing QEMU NVDIMM as `MT_NORMAL` cacheable shared memory
- `ikernel-bridge/patches/` — 5 minimal upstream patches for `idroid` (NVDIMM SHM + x86_64 Rosetta 2 port), `reims-vgpu` (region SHM + Catalina x86_64 bundle), and `metal2vulkan`
- `profiles/` — Declarative device-tree profiles:
  - ARM64: `mbp14-touch.toml`, `mbp14-m1-pro.toml`, `mba13-notchless.toml`, `mbp16-xdr.toml`, `imac-4k.toml`, `macstudio-m2-ultra.toml`, `macstudio-m5-ultra.toml`
  - Intel x86_64: `mbp16-catalina-i9.toml`, `macpro71-xeon.toml`
- `scripts/` — Build & lifecycle scripts (`build-app.sh`, `start-local-window.sh`, `start-catalina-rosetta.sh`, `start-ikernel-stack.sh`, `stop-ikernel-stack.sh`, `load-profile.py`, `calibrate-touch.sh`, `collect-logs.sh`)
- `config/` — `example.toml` (copy to `config/local.toml`, gitignored)
- `docs/` — [INSTALL.md](docs/INSTALL.md), [ARCHITECTURE.md](docs/ARCHITECTURE.md), [X86_64_ROSETTA_DESIGN.md](docs/X86_64_ROSETTA_DESIGN.md), [ACCEPTANCE.md](docs/ACCEPTANCE.md), [TROUBLESHOOTING.md](docs/TROUBLESHOOTING.md)

## Quick Start

> **Full step-by-step setup**: See the **[Installation & Deployment Guide (docs/INSTALL.md)](docs/INSTALL.md)** for complete toolchain prerequisites, upstream patch instructions, `mactouch_shm.ko` setup, and static wallpaper configuration.

> **Note**: GhostMac does **not** redistribute macOS images, firmware, or proprietary Apple assets. Supply your own legally obtained macOS image and build the upstream components with the patches in `ikernel-bridge/patches/`.

### 1. Download or Build `GhostMac.app`
Pre-built preview releases (`.dmg` and `.tar.gz`) are available on [GitHub Releases (`v0.1.0`)](https://github.com/cao5555/GhostMac/releases/tag/v0.1.0) *(ad-hoc signed — run `xattr -cr /Applications/GhostMac.app` if Gatekeeper warns)*. To build from source:

```bash
# Build & codesign dist/GhostMac.app (native SwiftUI + zero-copy Metal GUI, no Xcode required)
./scripts/build-app.sh
open dist/GhostMac.app

# Or build the CLI binaries only
cd feeder && swift build -c release
```

### 2. Start / Stop VMs via CLI (Optional)
```bash
cp config/example.toml config/local.toml

# List built-in declarative device-tree profiles
./scripts/load-profile.py --list

# Option A: Native Local macOS Window Mode (no Android tablet required, < 1 ms zero-copy Metal)
./scripts/start-local-window.sh --profile mba13-notchless
# Or try --profile mbp16-xdr | --profile imac-4k | --profile mbp14-m1-pro | --profile macstudio-m5-ultra

# Option B (Experimental): Pre-Big Sur x86_64 macOS 10.15.7 Catalina via Rosetta 2 + Metal
./scripts/start-catalina-rosetta.sh --profile profiles/mbp16-catalina-i9.toml --ram-gb 4

# Option C (Optional): Headless Mac -> Android Tablet Touchscreen Mode (zero host windows)
./scripts/start-ikernel-stack.sh --profile mbp14-touch

# Stop all daemons (or simply click Apple Menu -> Shut Down inside guest macOS)
./scripts/stop-ikernel-stack.sh
```

### 3. *(Optional)* Android Kiosk Client Setup
Only needed for Headless Tablet Streaming Mode:

```bash
./android/build-apk.sh
adb install -r android/build-cli/MacTouchKiosk-debug.apk
```

Long-press the **MacTouch Kiosk** icon on your Android home screen (or tap `⚙` in the top Liquid Glass bar) to switch between **USB-C** (`adb reverse tcp:19000 tcp:19000`) and **Wi-Fi** (`192.168.x.x`).

## Roadmap

- [x] **Phase 1 — Native Local Zero-Copy Metal Window & `GhostMac.app` GUI**: Run GhostMac directly in a native SwiftUI/Metal macOS app without an Android tablet (`< 1 ms` latency, zero VideoToolbox encode, VM creation/import wizard, custom disk folder, pop-out fullscreen window with draggable Dynamic Island control bar, log export, full keyboard/mouse/scroll HID + hardware cursor plane).
- [x] **Phase 2 — Declarative Device-Tree Profiles**: Switch guest identity (`Mac17,11` touch MBP, `M1 Pro`, `M2 Ultra`, `M5 Ultra`, notchless MacBook Air, 16-inch XDR MBP, 4K iMac, Intel `MacBookPro16,1` / `MacPro7,1`, custom DPI/aspect ratio, Dynamic Island) via `profiles/*.toml` and `--profile`.
- [ ] **Phase 3 — Multi-Version ARM64 macOS Matrix** *(in progress)*: GUI catalog covers macOS 11–27 (live-verified on macOS 27.3 `26C5047e`). Expanding Darwin/IOKit/Metal SPI compatibility for older ARM64 macOS releases.
- [ ] **Phase 4 — Pre-Big Sur x86_64 macOS (Route 2: `ikernel-linux-x86_64` + Apple Linux Rosetta 2)** *(M4.0–M4.13 live; compositor surface swap remaining)*: Unmodified Apple-signed macOS 10.15.7 Catalina `/sbin/launchd` + 45+ daemons run under Apple Linux Rosetta 2 (`VZLinuxRosettaDirectoryShare`), native Catalina x86_64 `reims-graphics.bundle` achieves verified hardware Apple Silicon M6 Metal blit & pixel readback (`1.74 ms`), shared-`memfd` `IOFramebuffer` scans out `3072×1920` frames on `:27042`, and `WindowServer` passes `CoreDisplay` initialization with zero crashes. Next: **M4.14** (compositor `IOSurface`/`IOAccelSurface` swap to VRAM for the first desktop/installer window). **Versions below macOS 10.15 Catalina (10.14 Mojave and earlier) are not yet supported.** Details in [docs/X86_64_ROSETTA_DESIGN.md](docs/X86_64_ROSETTA_DESIGN.md).

## Documentation
- [Installation & Deployment Guide](docs/INSTALL.md)
- [Architecture & Memory Map](docs/ARCHITECTURE.md)
- [Phase 4: Pre-Big Sur x86_64 Rosetta 2 Design](docs/X86_64_ROSETTA_DESIGN.md)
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
