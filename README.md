<div align="center">

# GhostMac

**Run any Apple Silicon Mac identity — M1 through M6, including Pro, Max, and Ultra — with native Metal GPU acceleration across macOS 11 Big Sur to macOS 27.3. Plus experimental x86_64 macOS 10.15.7 Catalina via switchable Apple Linux Rosetta 2 or FEX-Emu, a native SwiftUI VM manager (`GhostMac.app`), and an optional headless Android tablet touch-display mode.**

<p>
  <a href="https://github.com/cao5555/GhostMac/releases/tag/v0.1.0"><img src="https://img.shields.io/badge/release-v0.1.0-0A84FF?style=for-the-badge&logo=github" alt="Release v0.1.0" /></a>
  <img src="https://img.shields.io/badge/platform-Apple%20Silicon%20M1%E2%80%93M6-1D1D1F?style=for-the-badge&logo=apple&logoColor=white" alt="Apple Silicon M1-M6" />
  <img src="https://img.shields.io/badge/host-macOS%2013%2B-30D158?style=for-the-badge&logo=apple&logoColor=white" alt="Host macOS 13+" />
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MITNC--1.0-5E5CE6?style=for-the-badge" alt="License MITNC-1.0" /></a>
  <a href="userguide.md"><img src="https://img.shields.io/badge/docs-User%20Guide-FF9F0A?style=for-the-badge&logo=readthedocs&logoColor=white" alt="User Guide" /></a>
</p>

<p>
  <a href="#highlights">Highlights</a> ·
  <a href="#gallery">Gallery</a> ·
  <a href="#compatibility-matrix">Compatibility</a> ·
  <a href="#architecture">Architecture</a> ·
  <a href="#quick-start">Quick Start</a> ·
  <a href="userguide.md">User Guide</a> ·
  <a href="#roadmap">Roadmap</a>
</p>

</div>

<p align="center">
  <img src="docs/assets/ghostmac-hero.jpg" alt="GhostMac running macOS 27.3 Liquid Glass with Dynamic Island" width="100%" />
</p>

> [!IMPORTANT]
> **Host Requirements**: Requires an **Apple Silicon Mac (M1–M6)** with **16 GB unified memory minimum** and **40–50 GB free disk space**.
> - For **ARM64 macOS 11–27.3 guests**: Host **macOS 13 Ventura or newer**. **Rosetta 2 is NOT required.**
> - For **experimental x86_64 macOS 10.15.7 Catalina guests**: Host **macOS 14 Sonoma or newer** with **Apple Linux Rosetta 2** enabled, or switch to open-source **FEX-Emu** *(macOS 28+ ready)* in `GhostMac.app` / CLI *(Apple Silicon Macs natively shipped with macOS 11 minimum; Catalina runs via Linux Rosetta 2 or FEX-Emu + `ikernel-linux-x86_64`)*.

> [!WARNING]
> **Guest OS Availability**: **Guest macOS versions below 10.15 Catalina (10.14 Mojave and earlier) are not yet available.** **Apple Silicon A12Z DTK (`ADP3,2` / macOS 11.0 Beta 10 `20A5395g`) is also currently unavailable (WIP).**
> **macOS 10.15.7 Catalina (x86_64)** is currently **experimental (M4.34)**: full 15.34 GB Catalina desktop (`19H15`) runs with native Metal GPU acceleration, Catalina Island wallpaper, 10-icon translucent Dock + Trash, open-source `GhostMac Files.app`, interactive top-right Menu Bar dropdowns (App Switcher, Wi-Fi, Battery, live Clock toggle), `Terminal.app`, `System Preferences`, `Activity Monitor`, `Disk Utility`, and switchable **Rosetta 2 / FEX-Emu** binary translators in both `GhostMac.app` and CLI.

---

## Highlights

- **Native `GhostMac.app` GUI (SwiftUI + Metal, `< 1 ms` scanout)** — Multi-VM sidebar, **Create VM** wizard (RAM, disk size, custom storage folder, macOS version, Mac identity, multi-threaded CDN download, local `.dmg`/`.img`/`.ipsw`/`.raw` auto-detection), **Import Local VM…**, standalone pop-out display window, fullscreen mode with a **draggable translucent Dynamic Island bar** (Shutdown / Restart / Cursor Grab), `⌃⌥G` host/guest mouse toggle with a dismissible launch tip, smart cursor auto-hide on touch-enabled MacBooks, and single/all-VM log export.
- **Spoofable Any-Mac Identities & Device Trees (`profiles/*.toml`)** — Switch between **M1–M6 series** Apple Silicon presets (`M1`, `M1 Pro`, `M2 Ultra`, `M3`, `M4 Max`, `M5 Max`, `M5 Ultra`, `Mac17,11` touch MBP, notchless MacBook Air, 16-inch XDR MBP, 4K iMac) plus Intel x86_64 presets (`MacBookPro16,1`, `MacPro7,1`), with built-in **M5 Pro (15+16)** and **M6 (12+12)** GPU optimization profiles and automatic compatibility greying in unified menus.
- **Zero-Copy Dual NVDIMM + Native Metal GPU** — Maps a **1024 MiB** GPU region NVDIMM and **256 MiB** surface/RPC NVDIMM as cacheable `MT_NORMAL` memory via a 55-line Linux kernel module (`mactouch_shm.ko`). Host `gpu-host` executes rendering directly on the Apple Silicon Metal GPU — running **macOS 27.3 (`26C5047e`)** at **60 fps** with full **Liquid Glass** Menu Bar & Dock and **0 Metal shader compilation errors**.
- **Experimental x86_64 macOS 10.15.7 Catalina on Apple Silicon (M4.34)** — Runs full 15.34 GB unmodified Apple-signed x86_64 Catalina (`19H15`) `/sbin/launchd` + daemons under switchable **Apple Linux Rosetta 2** (`VZLinuxRosettaDirectoryShare`) or **FEX-Emu** / `a2x` / `box64` / `qemu` (selectable in `GhostMac.app` **Create VM** & **Settings**, plus CLI `--translator`), paired with native Catalina x86_64 `reims-graphics.bundle` (no `IOGPU.framework`), Catalina Island wallpaper, 10-icon translucent Dock + Trash, open-source `GhostMac Files.app`, interactive top-right Menu Bar dropdowns (App Switcher, Wi-Fi, Battery, live Clock toggle), `Terminal.app` (`sw_vers` verified live as `10.15.7 19H15`), `System Preferences`, `Activity Monitor`, and `Disk Utility`.
- **Optional Headless Android Tablet Touch Display** — Run with zero host VM windows and stream to an Android 11+ tablet via zero-copy `CVPixelBufferCreateWithBytes` → `VideoToolbox` HEVC (**~9.1–9.8 ms** encode, **~15 ms** glass-to-photon) over USB-C (`adb reverse`) or 5 GHz Wi-Fi LAN. The Kotlin kiosk app (`android/`) includes an iOS 26+ Liquid Glass collapsible shortcut bar (`Esc`, `Tab`, sticky `⌃`/`⌥`/`⌘`, `⌘Space`, `⌨`, `⚙`), adjustable opacity (`10%–100%`), auto-hide soft keyboard icon with hardware keyboards, and on-demand native macOS hardware cursor (`IDCB`/`IDCP`).

---

## Gallery

### ARM64 macOS 27.3 — Native Metal, Liquid Glass & Optional Touch Display

<p align="center">
  <img src="docs/assets/ghostmac-cursor.jpg" alt="Native macOS cursor plane and Liquid Glass Dock" width="49%" />
  <img src="docs/assets/ghostmac-touch-settings.jpg" alt="Native macOS Touch Display settings on optional Android tablet" width="49%" />
</p>

### Experimental x86_64 macOS 10.15.7 Catalina on Apple Silicon (M4.34)

<p align="center">
  <img src="docs/assets/catalina-desktop-dock.png" alt="Catalina 10.15.7 Desktop with Catalina Island wallpaper, 10-icon Dock, Trash, Desktop Icons, and top-right Menu Bar extras" width="49%" />
  <img src="docs/assets/catalina-files-browser.png" alt="GhostMac Files.app floating over Catalina wallpaper and Dock with native Menu Bar extras" width="49%" />
</p>
<p align="center">
  <sub>Full 15.34 GB Catalina 10.15.7 (<code>19H15</code>) running on Apple Silicon via switchable Linux Rosetta 2 / FEX-Emu + Metal <code>reims-graphics.bundle</code> — Catalina Island wallpaper, 10-icon translucent Dock + Trash, desktop icons, open-source <code>GhostMac Files.app</code>, interactive top-right Menu Bar dropdowns, and live unsandboxed Catalina apps (zero DSMOS bypass).</sub>
</p>

---

## Compatibility Matrix

| Guest macOS | Architecture | Translation Required on Host? | Status | Notes |
|---|---|---|---|---|
| **macOS 27.3 Golden Gate** | ARM64 | No (no Rosetta 2 needed) | **Verified** | 60 fps Liquid Glass, Dynamic Island, Touch Display, 0 shader errors |
| **macOS 26 Tahoe** | ARM64 | No (no Rosetta 2 needed) | Supported (catalog) | GUI preset + device-tree support |
| **macOS 13–15 (Ventura–Sequoia)** | ARM64 | No (no Rosetta 2 needed) | Supported (catalog) | GUI presets; IOKit/Metal SPI matrix expanding |
| **macOS 11–12 (Big Sur / Monterey)** | ARM64 | No (no Rosetta 2 needed) | Supported (catalog) | GUI presets; IOKit/Metal SPI matrix expanding |
| **macOS 10.15.7 Catalina** | x86_64 | **Yes** — Rosetta 2 (macOS 14+) or FEX-Emu / a2x / Box64 | **Experimental (M4.34)** | Full 15.34 GB Catalina desktop (`19H15`), wallpaper, 10-icon Dock + Trash, `GhostMac Files.app`, top-right Menu Bar dropdowns, `Terminal.app`, `System Preferences`, `Activity Monitor`, `Disk Utility`, and Rosetta 2 / FEX-Emu switcher |
| **macOS 10.14 Mojave and earlier** | x86_64 / i386 | — | **Not yet available** | **Currently unsupported — do not expect bootable images below 10.15 Catalina yet** |
| **Apple Silicon A12Z DTK (`ADP3,2` / macOS 11.0 Beta 10)** | arm64e | No (no Rosetta 2 needed) | **Not yet available** | **Currently unavailable (WIP)** — reaches Login Screen & `Aqua` session bootstrap, blocked on `WindowServer` `IOSurface`/GPU region leak before live Desktop ([details](docs/DTK_A12Z_BIGSUR.md)) |

---

## System Requirements

| Component | Minimum Requirement | Notes |
|---|---|---|
| **Host Mac** | Apple Silicon (**M1–M6**, incl. Pro/Max/Ultra), **macOS 13 Ventura+** | Requires Hypervisor.framework (HVF). **Rosetta 2 is NOT required for ARM64 guests.** Use macOS 14 Sonoma+ with Rosetta 2 only for experimental x86_64 Catalina. |
| **Unified Memory (RAM)** | **16 GB minimum** | Recommended split: 8 GB guest VM + 8 GB host macOS, Metal `gpu-host`, and `VideoToolbox` (use 4 GB for lightweight Catalina tests). |
| **Available Storage** | **40–50 GB free disk space** | ~32 GB guest macOS rootfs + ~5 GB Debian ARM64 VM + ~1.3 GB NVDIMM files + shader/build cache headroom (64 GB+ recommended if keeping IPSWs locally). |
| **Android Tablet** *(optional)* | Android 11+ (API 30+), hardware HEVC decoder | Only required for Optional Headless Tablet Mode; connects over USB-C (`adb`) or 5 GHz Wi-Fi LAN. |

> [!TIP]
> **Static Wallpaper Recommended**: Use a static wallpaper (e.g., Sonoma Horizon or static 4K Golden Gate) by default so lower-core Apple Silicon Macs stay cool and responsive instead of continuously decoding 4K 10-bit HEVC aerial video. See [docs/INSTALL.md](docs/INSTALL.md#6-prepare-the-guest-macos-rootfs-static-wallpaper-recommended).

---

## Architecture

```mermaid
flowchart TB
  subgraph Host["Apple Silicon Mac Host (16 GB RAM min, macOS 13+)"]
    GUI["GhostMac.app / ghostmac-window\nSwiftUI + AppKit + Metal (< 1 ms local scanout)"]
    Feeder["mac-touch-feeder (Optional)\nVideoToolbox HEVC (~9.1–9.8 ms) + HID injector"]
    GPUHost["gpu-host (native arm64)\nKosmicKrisp → Apple Silicon Metal GPU"]
  end

  subgraph Tablet["Optional Android 11+ Tablet"]
    Kiosk["MacTouch Kiosk (Kotlin)\nMediaCodec HEVC (~15 ms) + Multitouch/Kbd"]
  end

  subgraph ARM64["ARM64 Guest Path (macOS 11–27.3 · No Rosetta 2)"]
    QEMU["QEMU aarch64 HVF\nDebian 12 ARM64 + mactouch_shm.ko\n(1024 MiB + 256 MiB NVDIMM)"]
    iKArm["ikernel-linux-arm64"]
    UserArm["Unmodified macOS /sbin/launchd\nWindowServer · AppKit · Metal"]
  end

  subgraph X86["x86_64 Guest Path (Experimental 10.15.7 · Rosetta 2 / FEX-Emu)"]
    VZ["Virtualization.framework\nVZLinuxRosettaDirectoryShare"]
    iKX86["ikernel-linux-x86_64\n+ memfd IOFramebuffer (:27042)"]
    UserX86["Unmodified Catalina /sbin/launchd\nreims-graphics.bundle (Metal)"]
  end

  GUI <-->|"Zero-copy BGRA8 NVDIMM + HID"| iKArm
  GUI <-->|"Scanout :27042 + IDKY/Ptr"| iKX86
  GPUHost <-->|"gpulink RPC (1024+256 MiB SHM)"| QEMU
  GPUHost <-->|"TCP :19501 → :19500"| iKX86
  QEMU --> iKArm --> UserArm
  VZ --> iKX86 --> UserX86
  Feeder <-->|"TCP :19000 + Touch/Mouse/Key"| Kiosk
  Feeder <-->|":27042"| iKArm
```

For full memory maps, port assignments, and Rosetta 2 internals, see [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) and [docs/X86_64_ROSETTA_DESIGN.md](docs/X86_64_ROSETTA_DESIGN.md).

---

## Quick Start

> For a complete walkthrough of GUI features, profiles, Catalina testing, optional tablet streaming, and troubleshooting, read the **[GhostMac User Guide (`userguide.md`)](userguide.md)**. For building the full upstream toolchain, `gpu-host`, `mactouch_shm.ko`, and guest rootfs from scratch, see **[docs/INSTALL.md](docs/INSTALL.md)**.

> **Legal Notice**: GhostMac does **not** redistribute macOS images, firmware, or proprietary Apple assets. Provide your own legally obtained macOS image.

### 1. Download or Build `GhostMac.app`

Pre-built preview packages (`.dmg` and `.tar.gz`) are published on [GitHub Releases (`v0.1.0`)](https://github.com/cao5555/GhostMac/releases/tag/v0.1.0). Because preview builds are ad-hoc signed, clear the quarantine attribute if Gatekeeper prompts:

```bash
xattr -cr /Applications/GhostMac.app
```

To build `GhostMac.app` locally (no Xcode IDE required):

```bash
./scripts/build-app.sh
open dist/GhostMac.app

# Or compile CLI targets only
cd feeder && swift build -c release
```

### 2. Run via CLI (Optional)

```bash
cp config/example.toml config/local.toml

# List built-in declarative device-tree profiles
./scripts/load-profile.py --list

# Option A: ARM64 macOS 11–27.3 in a native Metal window (< 1 ms latency, no Rosetta 2)
./scripts/start-local-window.sh --profile mba13-notchless
# Other presets: mbp14-m1-pro | mbp16-xdr | imac-4k | macstudio-m2-ultra | macstudio-m5-ultra

# Option B (Experimental): x86_64 macOS 10.15.7 Catalina (Rosetta 2 default, or --translator fex)
./scripts/start-catalina-rosetta.sh --profile profiles/mbp16-catalina-i9.toml --ram-gb 6 --disk vm-base/catalina-10.15.7-rootfs --translator rosetta
# Switch to open-source FEX-Emu (macOS 28+ ready; requires ARM64 Linux ELF FEXInterpreter)
./scripts/start-catalina-rosetta.sh --profile profiles/mbp16-catalina-i9.toml --ram-gb 6 --disk vm-base/catalina-10.15.7-rootfs --translator fex --translator-bin path/to/FEXInterpreter

# Option C (Optional): Headless Mac -> Android Tablet Touchscreen Mode (zero host windows)
./scripts/start-ikernel-stack.sh --profile mbp14-touch

# Stop all daemons cleanly (or use Apple Menu -> Shut Down inside the guest)
./scripts/stop-ikernel-stack.sh
```

### 3. *(Optional)* Android Kiosk Client

Only needed for Optional Headless Tablet Mode:

```bash
./android/build-apk.sh
adb install -r android/build-cli/MacTouchKiosk-debug.apk
```

---

## Roadmap

- [x] **Phase 1 — Native Local Zero-Copy Metal Window & `GhostMac.app` GUI**: SwiftUI + Metal desktop app (`< 1 ms` latency, zero `VideoToolbox` overhead), multi-VM sidebar, Create/Import VM wizards, custom disk folder, pop-out fullscreen window with draggable Dynamic Island bar, `⌃⌥G` mouse-switch shortcut, touch-MacBook cursor auto-hide, per-VM/all-VM log export, and optional headless Android tablet mode.
- [x] **Phase 2 — Declarative Device-Tree Profiles**: Spoof `Mac17,11` touch MBP, `M1 Pro`, `M2 Ultra`, `M5 Ultra`, notchless MacBook Air, 16-inch XDR MBP, 4K iMac, Intel `MacBookPro16,1` / `MacPro7,1`, custom DPI/aspect ratio, and Dynamic Island via `profiles/*.toml`.
- [ ] **Phase 3 — Multi-Version ARM64 macOS Matrix** *(in progress)*: GUI catalog covers macOS 11–27 (live-verified on macOS 27.3 `26C5047e`). Expanding Darwin/IOKit/Metal SPI compatibility across older ARM64 macOS versions.
- [ ] **Phase 4 — Pre-Big Sur x86_64 macOS (Route 2: `ikernel-linux-x86_64` + Rosetta 2 / FEX-Emu)** *(Experimental, M4.0–M4.34 live)*:
  - Full 15.34 GB unmodified Apple-signed macOS 10.15.7 Catalina (`19H15`) `/sbin/launchd` + daemons under switchable **Apple Linux Rosetta 2** or **FEX-Emu** (`--translator rosetta|fex|a2x|box64|qemu|custom`, selectable in `GhostMac.app` Create VM & Settings).
  - Native Catalina x86_64 `reims-graphics.bundle` (no `IOGPU.framework`) with Metal blit/readback and `dedicatedMemorySize`/`sharedMemorySize` selectors.
  - Persistent Catalina Island wallpaper, 10-icon translucent Dock + Trash, desktop icons (`Macintosh HD`, `Applications`), open-source `GhostMac Files.app`, non-modal top-right Menu Bar dropdowns (App Switcher, Wi-Fi, Battery, live Clock toggle), interactive `Terminal.app`, `System Preferences`, `Activity Monitor`, and `Disk Utility` (zero DSMOS bypass).
  - **Reminder: Guest macOS versions below 10.15 Catalina (10.14 Mojave and earlier) are not yet available.**

---

## Repository Layout

| Path | Description |
|---|---|
| `feeder/` | Swift package for `GhostMac.app` (`GhostMacApp`), local viewer (`ghostmac-window`), and optional headless streamer (`MacTouchFeeder`) |
| `android/` | *(Optional)* Kotlin Android Kiosk client + standalone `build-apk.sh` (~2 s build, no Gradle required) |
| `ikernel-bridge/linux-vm/mactouch_shm/` | 55-line Linux ARM64 kernel module mapping QEMU NVDIMMs as `MT_NORMAL` cacheable RAM |
| `ikernel-bridge/patches/` | 6 upstream patches: `0001-idroid-upstream-nvdimm-shm.patch`, `0002-reims-vgpu-region-shm.patch`, `0003-metal2vulkan-macos-dontunroll.patch`, `0004-idroid-upstream-x86_64-rosetta.patch`, `0005-reims-vgpu-catalina-x86_64-bundle.patch`, `0005-reims-vgpu-catalina-dedicated-memory-size.patch` |
| `profiles/` | Declarative TOML device-tree profiles (ARM64 Apple Silicon + Intel x86_64) |
| `scripts/` | Build and lifecycle scripts (`build-app.sh`, `start-local-window.sh`, `start-catalina-rosetta.sh`, `start-ikernel-stack.sh`, `stop-ikernel-stack.sh`, `load-profile.py`, `calibrate-touch.sh`, `collect-logs.sh`) |
| `config/` | `example.toml` (copy to `config/local.toml`, gitignored) |
| `userguide.md` | Comprehensive end-user guide |
| `docs/` | [INSTALL.md](docs/INSTALL.md), [ARCHITECTURE.md](docs/ARCHITECTURE.md), [X86_64_ROSETTA_DESIGN.md](docs/X86_64_ROSETTA_DESIGN.md), [ACCEPTANCE.md](docs/ACCEPTANCE.md), [TROUBLESHOOTING.md](docs/TROUBLESHOOTING.md) |

---

## Documentation

- **[User Guide](userguide.md)** — Setup, `GhostMac.app` workflows, profiles, Catalina testing, optional Android tablet streaming, and FAQ
- **[Installation & Deployment Guide](docs/INSTALL.md)** — Complete toolchain setup, upstream patching, `mactouch_shm.ko`, and static wallpaper configuration
- **[Architecture & Memory Map](docs/ARCHITECTURE.md)** — Dual NVDIMM layout, port map, and scanout pipeline
- **[Phase 4: Pre-Big Sur x86_64 Rosetta 2 Design](docs/X86_64_ROSETTA_DESIGN.md)** — Engineering notes for Catalina on Apple Silicon
- **[Acceptance Checklist & Benchmarks](docs/ACCEPTANCE.md)** — Performance metrics and verification targets
- **[Troubleshooting Guide](docs/TROUBLESHOOTING.md)** — Common issues and diagnostics

---

## Acknowledgments

GhostMac builds on the incredible work of the open-source virtualization and Metal translation community, including **idroid**, **reims-vgpu**, **metal2vulkan**, and **KosmicKrisp**.

## License

Original GhostMac code (`feeder/`, `android/`, `scripts/`, `config/`, `docs/`, `userguide.md`) is licensed under **[MITNC-1.0](LICENSE)** (`LicenseRef-MITNC-1.0`).

Upstream patches and the Linux kernel module remain strictly under their respective upstream copyleft licenses:
- `ikernel-bridge/linux-vm/mactouch_shm/`: **GPL-2.0-only**
- `ikernel-bridge/patches/0001-idroid-upstream-nvdimm-shm.patch`: **GPL-3.0-only**
- `ikernel-bridge/patches/0002-reims-vgpu-region-shm.patch`: **GPL-2.0-or-later OR LGPL-3.0-or-later**
- `ikernel-bridge/patches/0003-metal2vulkan-macos-dontunroll.patch`: **GPL-2.0-or-later OR LGPL-3.0-or-later**
- `ikernel-bridge/patches/0004-idroid-upstream-x86_64-rosetta.patch`: **GPL-3.0-only**
- `ikernel-bridge/patches/0005-reims-vgpu-catalina-x86_64-bundle.patch`: **GPL-2.0-or-later OR LGPL-3.0-or-later**
- `ikernel-bridge/patches/0005-reims-vgpu-catalina-dedicated-memory-size.patch`: **GPL-2.0-or-later OR LGPL-3.0-or-later**
- `qemu-patches/`: **GPL-2.0-only**
