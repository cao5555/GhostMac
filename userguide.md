# GhostMac User Guide

Welcome to **GhostMac** — a native macOS virtualization stack and SwiftUI manager that lets you run spoofable **Apple Silicon Mac identities (M1–M6, including Pro, Max, and Ultra)** with hardware Metal GPU acceleration from **macOS 11 Big Sur to macOS 27.3**, experiment with **x86_64 macOS 10.15.7 Catalina** via Apple Linux Rosetta 2, and optionally stream headless to an **Android tablet** as a multitouch display.

> [!WARNING]
> **Guest OS Availability Notice**: **Guest macOS versions below 10.15 Catalina (10.14 Mojave and earlier) are not yet available.** **Apple Silicon A12Z DTK (`ADP3,2` / macOS 11.0 Beta 10 `20A5395g`) is also currently unavailable (WIP).**
> **macOS 10.15.7 Catalina (x86_64)** is currently **experimental (M4.34)**: full 15.34 GB Catalina desktop (`19H15`) runs with Metal acceleration, Catalina Island wallpaper, 10-icon translucent Dock + Trash, open-source `GhostMac Files.app`, top-right Menu Bar dropdowns, and switchable **Rosetta 2 / FEX-Emu** translators in both `GhostMac.app` and CLI.

---

## Table of Contents

1. [Overview & Current Support Status](#1-overview--current-support-status)
2. [Requirements](#2-requirements)
3. [Installation](#3-installation)
4. [Using `GhostMac.app` (Desktop GUI)](#4-using-ghostmacapp-desktop-gui)
5. [Device-Tree Profiles & CLI Mode](#5-device-tree-profiles--cli-mode)
6. [Experimental: Running x86_64 macOS 10.15.7 Catalina](#6-experimental-running-x86_64-macos-10157-catalina)
7. [Optional: Headless Android Tablet Mode](#7-optional-headless-android-tablet-mode)
8. [Troubleshooting & FAQ](#8-troubleshooting--faq)

---

## 1. Overview & Current Support Status

GhostMac does **not** redistribute macOS installers, firmware, or proprietary Apple assets. You supply your own legally obtained macOS image (`.dmg`, `.img`, `.ipsw`, or `.raw`) and choose how you want to run it:

| Guest Target | Architecture | Status | Typical Use |
|---|---|---|---|
| **macOS 27.3 Golden Gate** | ARM64 | **Verified** | Daily showcase: 60 fps Liquid Glass, Dynamic Island, Touch Display, 0 Metal shader errors |
| **macOS 11–26 (Big Sur – Tahoe)** | ARM64 | Supported (catalog) | Multi-version ARM64 testing with spoofable M1–M6 identities (IOKit/Metal SPI compatibility expanding) |
| **macOS 10.15.7 Catalina** | x86_64 | **Experimental (M4.34)** | Full 15.34 GB Catalina desktop (`19H15`) via switchable Rosetta 2 / FEX-Emu + Metal (`GhostMac Files.app`, Dock, Menu Bar dropdowns, `Terminal`, `System Preferences`, `Activity Monitor`, `Disk Utility`) |
| **macOS 10.14 Mojave and earlier** | x86_64 / i386 | **Not yet available** | **Currently unsupported** |
| **Apple Silicon A12Z DTK (`ADP3,2` / macOS 11.0 Beta 10)** | arm64e | **Not yet available** | **Currently unavailable (WIP)** — reaches Login Screen & `Aqua` session bootstrap, blocked on `WindowServer` `IOSurface`/GPU region leak |

> **Why is Rosetta 2 optional?**
> Apple Silicon Macs natively shipped with **macOS 11 Big Sur** as their minimum host OS. GhostMac **never requires Rosetta 2 when running ARM64 macOS 11–27.3 guests**. Apple Linux Rosetta 2 (`VZLinuxRosettaDirectoryShare`, available on **macOS 14 Sonoma+**) is **only** required if you want to run the experimental **x86_64 macOS 10.15.7 Catalina** guest path.

---

## 2. Requirements

| Component | Minimum | Recommended |
|---|---|---|
| **Host Mac** | Apple Silicon (**M1–M6**, incl. Pro/Max/Ultra) | M1 Pro or newer for smooth multitasking |
| **Host macOS** | **macOS 13 Ventura+** *(ARM64 guests, no Rosetta 2 needed)* | **macOS 14 Sonoma+** *(required only for experimental x86_64 Catalina via Linux Rosetta 2)* |
| **Unified Memory (RAM)** | **16 GB minimum** | 24 GB+ if running heavy host apps alongside a guest VM |
| **Free Disk Space** | **40–50 GB free** | 64 GB+ if keeping IPSW/DMG installers locally |
| **Android Tablet** *(optional)* | Android 11+ (API 30+) with hardware HEVC decoder | USB-C cable (`adb`) or 5 GHz Wi-Fi LAN |

> **Memory Allocation Tip on 16 GB Macs**: Allocate **8 GB** to an ARM64 guest VM (leaving 8 GB for host macOS, Metal `gpu-host`, and system services). For experimental Catalina `BaseSystem.dmg` testing, **4 GB** (`--ram-gb 4`) is sufficient and keeps memory pressure low.

---

## 3. Installation

### Option A: Pre-Built `GhostMac.app` Preview Release

1. Download the latest `.dmg` or `.tar.gz` from [GitHub Releases (`v0.2.0`)](https://github.com/cao5555/GhostMac/releases/tag/v0.2.0).
2. Drag `GhostMac.app` into `/Applications/`.
3. Preview builds are ad-hoc signed. If macOS Gatekeeper warns that the app cannot be opened, clear the quarantine attribute in Terminal:
   ```bash
   xattr -cr /Applications/GhostMac.app
   ```
4. Launch **GhostMac** from `/Applications/GhostMac.app`.

### Option B: Build `GhostMac.app` from Source

No Xcode IDE is required (Command Line Tools with Swift are sufficient):

```bash
git clone https://github.com/cao5555/GhostMac.git
cd GhostMac
./scripts/build-app.sh
open dist/GhostMac.app
```

To build only the CLI executables (`ghostmac-window` and `mac-touch-feeder`):

```bash
cd feeder && swift build -c release
```

### Option C: Full Stack & Guest Rootfs Setup

If you are setting up the underlying `gpu-host`, `ikernel-linux-arm64`, Debian 12 ARM64 helper VM, `mactouch_shm.ko`, and guest macOS rootfs from scratch, follow the complete step-by-step instructions in **[docs/INSTALL.md](docs/INSTALL.md)**.

---

## 4. Using `GhostMac.app` (Desktop GUI)

### 4.1 Creating a New Virtual Machine

If you have no VMs yet, click **Create VM** in the main window (or use the toolbar action):

1. **Image Source**
   - **Local image**: Select your own `.dmg`, `.img`, `.ipsw`, or `.raw` file. GhostMac automatically inspects the filename/metadata to detect the macOS version (including `27.3`, `26.2 Tahoe`, `15.3 Sequoia`, `14.7 Sonoma`, `12.7.6 Monterey`, `11.7.10 Big Sur`, `10.15 Catalina`, and `10.14 Mojave`) and architecture.
   - **Download image**: Use the built-in multi-threaded CDN downloader (`MultiThreadDownloader`).
2. **macOS Version & Mac Identity**
   - GhostMac enforces architecture compatibility in a single unified identity menu: selecting **macOS 10.15 or earlier** automatically greys out Apple Silicon identities, while choosing an **Apple Silicon Mac** identity limits selection to **macOS 11 and newer**.
   - Available presets span **M1–M6** (including Pro, Max, and Ultra) as well as Intel x86_64 presets (`MacBookPro16,1`, `MacPro7,1`).
3. **Resources & Storage Folder**
   - Pick **RAM** (keep at least 8 GB free for host macOS on 16 GB Macs), **disk size**, and a **custom storage folder** for the VM disk files.
4. **GPU Optimization**
   - Leave **GPU Optimization** on `Auto` (or choose an explicit profile such as **M5 Pro (15+16)** or **M6 (12+12)** when tuning for those GPUs).
5. **x86_64 Binary Translator (macOS 10.15 / Intel VMs)**
   - When creating a **macOS 10.15 Catalina** (or Intel x86_64) VM, use the quick switcher buttons (**Apple Rosetta 2**, **FEX-Emu**, **Auto**) or full dropdown (`a2x`, `Box64`, `QEMU`, `Custom`) to pick the translator. When choosing **FEX-Emu** or another third-party backend, optionally browse to your ARM64 Linux ELF binary (e.g. `FEXInterpreter`), or leave blank to auto-detect inside the guest VM.

### 4.2 Importing an Existing Local VM

Use **Import Local VM…** to register an existing disk image or previously created VM directory in the sidebar. GhostMac automatically detects ARM64 vs. x86_64 Catalina images.

### 4.3 Managing & Viewing VMs

- **Sidebar Switching**: Click any VM in the left sidebar to switch its view.
- **Context Menu**: Right-click a VM in the sidebar to **Shut Down**, **Restart**, or open **Settings** (adjust RAM, identity, GPU optimization, **Rosetta 2 / FEX-Emu translator** for 10.15 VMs, and startup preference).
- **Startup Preference**: Choose whether GhostMac opens the last active VM by default or a specific VM on launch.
- **Pop-Out Display Window & Fullscreen**: While a VM is running, click the detached-window button in the top-right corner to open it in a standalone Metal window. Enter fullscreen to reveal a **draggable translucent Dynamic Island control bar** with quick **Shut Down**, **Restart**, and cursor controls.
- **Host / Guest Mouse Toggle (`⌃⌥G`)**: Press **`Control + Option + G`** (`⌃⌥G`) at any time to toggle mouse capture between the guest VM and your host Mac. On first launch, a tip sheet explains this shortcut; check **"Hide ⌃⌥G mouse-switch tip on VM launch"** (or toggle it in Settings) to silence it on future launches.
- **Touch-Enabled MacBook Cursor Behavior**: When running on a touch-enabled MacBook host, GhostMac suppresses guest pointer rendering until you actually use a mouse or trackpad.

### 4.4 Exporting Logs

Open a VM's **Settings** sheet to export logs for that single VM, or use the global export control to bundle logs for all VMs into a shareable archive for debugging or bug reports.

### 4.5 Recommended Guest Wallpaper

For the best thermal efficiency and responsiveness across all Apple Silicon Macs, use a **static wallpaper** inside the guest macOS (such as Sonoma Horizon or a static 4K Golden Gate image) rather than animated 4K 10-bit HEVC aerial wallpapers.

---

## 5. Device-Tree Profiles & CLI Mode

You can launch VMs directly from Terminal using declarative TOML profiles in `profiles/`.

### List Built-In Profiles

```bash
./scripts/load-profile.py --list
```

| Profile | Model ID | CPU Brand | Display | Description |
|---|---|---|---|---|
| `mbp14-touch` | `Mac17,11` | Apple M5 Max | `2560x1708@400` | MacBook Pro 14-inch PROLED XDR with Dynamic Island & native Touch Display |
| `mbp14-m1-pro` | `MacBookPro18,3` | Apple M1 Pro | `3024x1964@254` | MacBook Pro 14-inch Liquid Retina XDR with Apple M1 Pro |
| `mba13-notchless` | `MacBookAir10,1` | Apple M1 | `2560x1600@227` | Classic 13-inch MacBook Air (16:10 Retina, no notch/island) |
| `mbp16-xdr` | `Mac16,5` | Apple M4 Max | `3456x2234@254` | MacBook Pro 16-inch Liquid Retina XDR |
| `imac-4k` | `iMac21,1` | Apple M3 | `3840x2160@218` | Desktop iMac 16:9 4K Retina |
| `macstudio-m2-ultra` | `Mac14,14` | Apple M2 Ultra | `3840x2160@218` | Mac Studio with Apple M2 Ultra (4K 16:9) |
| `macstudio-m5-ultra` | `Mac17,14` | Apple M5 Ultra | `3840x2160@218` | Mac Studio with Apple M5 Ultra (4K 16:9) |
| `mbp16-catalina-i9` | `MacBookPro16,1` | Intel Core i9-9980HK | `3072x1920@226` | Experimental Intel x86_64 Catalina profile |
| `macpro71-xeon` | `MacPro7,1` | Intel Xeon W-3275M | `2560x1440@110` | Experimental Intel x86_64 Mac Pro profile |

### Start & Stop an ARM64 Guest Window

```bash
cp config/example.toml config/local.toml

# Launch in a native zero-copy Metal window (< 1 ms latency, no Android tablet needed)
./scripts/start-local-window.sh --profile mba13-notchless

# Stop all running GhostMac daemons cleanly (or use Apple Menu -> Shut Down inside the guest)
./scripts/stop-ikernel-stack.sh
```

### Creating a Custom Profile

Copy any file in `profiles/*.toml` and adjust its fields (`model`, `cpu_brand`, panel width/height/PPI, notch/Dynamic Island, and touch flags). Pass it to `start-local-window.sh --profile <name>` or `start-catalina-rosetta.sh --profile profiles/<file>.toml`.

---

## 6. Experimental: Running x86_64 macOS 10.15.7 Catalina

GhostMac's Phase 4 (Route 2) runs unmodified Apple-signed **x86_64 macOS 10.15.7 Catalina** userland on Apple Silicon using switchable **Apple Linux Rosetta 2** (`VZLinuxRosettaDirectoryShare`) or open-source **FEX-Emu** (plus `a2x`, `box64`, `qemu`), `ikernel-linux-x86_64`, and the native Catalina x86_64 Metal bundle (`reims-graphics.bundle`).

> [!WARNING]
> **Only macOS 10.15.7 Catalina is currently experimental.** **Guest macOS versions below 10.15 Catalina (10.14 Mojave and earlier) are not yet available.**

### Prerequisites

- Apple Silicon Mac with **16 GB unified memory minimum**
- Host **macOS 14 Sonoma or newer** with **Linux Rosetta 2** available (or an ARM64 Linux ELF **FEX-Emu** / `FEXInterpreter` binary for `--translator fex`)
- An extracted full Catalina 10.15.7 rootfs directory (e.g. `vm-base/catalina-10.15.7-rootfs`) or your own legally obtained `Catalina-10.15.7-BaseSystem.dmg`

### Launch Commands

```bash
# Default on full rootfs: boots Catalina Desktop (wallpaper, 10-icon Dock, Trash, GhostMac Files.app, Menu Bar dropdowns)
./scripts/start-catalina-rosetta.sh \
  --profile profiles/mbp16-catalina-i9.toml \
  --ram-gb 6 \
  --disk vm-base/catalina-10.15.7-rootfs

# Explicitly select Apple Rosetta 2
./scripts/start-catalina-rosetta.sh \
  --profile profiles/mbp16-catalina-i9.toml \
  --ram-gb 6 \
  --disk vm-base/catalina-10.15.7-rootfs \
  --translator rosetta

# Switch to open-source FEX-Emu (macOS 28+ ready; requires ARM64 Linux ELF FEXInterpreter)
./scripts/start-catalina-rosetta.sh \
  --profile profiles/mbp16-catalina-i9.toml \
  --ram-gb 6 \
  --disk vm-base/catalina-10.15.7-rootfs \
  --translator fex \
  --translator-bin path/to/FEXInterpreter

# Lightweight BaseSystem.dmg Recovery environment (defaults to Terminal.app)
./scripts/start-catalina-rosetta.sh \
  --profile profiles/mbp16-catalina-i9.toml \
  --ram-gb 4 \
  --disk path/to/Catalina-10.15.7-BaseSystem.dmg \
  --app terminal
```

### Verified Screenshots (M4.34)

<p align="center">
  <img src="docs/assets/catalina-desktop-dock.png" alt="Catalina 10.15.7 Desktop with wallpaper, 10-icon Dock, Trash, and Menu Bar extras" width="49%" />
  <img src="docs/assets/catalina-files-browser.png" alt="GhostMac Files.app floating over Catalina wallpaper and Dock" width="49%" />
</p>

### What Works Today vs. Known Limitations

- **Working (M4.34)**:
  - Full 15.34 GB unmodified Apple-signed Catalina (`19H15`) `/sbin/launchd` + daemons under switchable **Rosetta 2 / FEX-Emu** (`GhostMac.app` Create VM / Settings + CLI `--translator`)
  - Hardware Apple Silicon Metal GPU rendering via `reims-graphics.bundle` (no `IOGPU.framework` dependency; includes `dedicatedMemorySize` & `sharedMemorySize`)
  - Persistent Catalina Island wallpaper, 10-icon translucent Dock + Trash, desktop icons (`Macintosh HD`, `Applications`), open-source `GhostMac Files.app`, and non-modal top-right Menu Bar dropdowns (App Switcher, Wi-Fi, Battery, live Clock toggle)
  - Live `Terminal.app` (`sw_vers` -> `Mac OS X 10.15.7 / 19H15`), `System Preferences`, `Activity Monitor` (`sysmond` CPU/memory telemetry), `Disk Utility.app`, `IDKY` keyboard input, and smooth window dragging
- **Still In Progress / Limitations**:
  - Zero DSMOS bypass: Apple-encrypted `loginwindow`, `Dock`, `Finder`, and `SystemUIServer` are replaced by open-source AppKit equivalents; sandboxed apps depending on `secinitd` are not yet supported
  - **Versions below 10.15 Catalina (10.14 Mojave and earlier) are not yet available**
  - **Apple Silicon A12Z DTK (`ADP3,2` / macOS 11.0 Beta 10 `20A5395g`) is currently unavailable (WIP)**

For technical architecture details, see [docs/X86_64_ROSETTA_DESIGN.md](docs/X86_64_ROSETTA_DESIGN.md).

---

## 7. Optional: Headless Android Tablet Mode

GhostMac can run completely headless on your Mac (zero host VM windows) and stream low-latency HEVC video (`~9.1–9.8 ms` VideoToolbox encode, `~15 ms` glass-to-photon) to an Android 11+ tablet with raw multitouch, mouse/trackpad, and keyboard input.

### 7.1 Build & Install the Android Kiosk APK

```bash
./android/build-apk.sh
adb install -r android/build-cli/MacTouchKiosk-debug.apk
```

### 7.2 Start the Headless Host Stack

```bash
./scripts/start-ikernel-stack.sh --profile mbp14-touch
```

### 7.3 Connect via USB-C or Wi-Fi

- **USB-C (lowest latency)**: Enable USB debugging on the tablet, connect it over USB-C, and run:
  ```bash
  adb reverse tcp:19000 tcp:19000
  ```
- **5 GHz Wi-Fi LAN**: Long-press the **MacTouch Kiosk** icon on the Android home screen (or tap `⚙` in the top Liquid Glass bar) and enter your host Mac's LAN IP (`192.168.x.x`).

### 7.4 Liquid Glass Overlay Bar Controls

- Collapsible top shortcut bar with `Esc`, `Tab`, sticky `⌃` / `⌥` / `⌘` modifiers, `⌘Space`, soft keyboard toggle (`⌨`), and settings (`⚙`).
- Adjustable bar opacity (**10%–100%**).
- Automatically hides the soft keyboard icon when a hardware keyboard is attached.
- Supports touch input, external trackpad/mouse, and on-demand native macOS hardware cursor (`IDCB`/`IDCP`).

---

## 8. Troubleshooting & FAQ

### Gatekeeper blocks `GhostMac.app` on first launch
Preview builds are ad-hoc signed. Remove the macOS quarantine flag:
```bash
xattr -cr /Applications/GhostMac.app
```

### Switching between ARM64 and Catalina VMs fails (port conflict on `27042` / `19500`)
Both stacks share the local panel/GPU ports (`27042` and `19500`/`19501`). The launch scripts automatically clean up conflicting processes, but if a stale bridge or runner remains running, stop everything cleanly first:
```bash
./scripts/stop-ikernel-stack.sh
```

### High memory pressure or sluggish performance on a 16 GB Mac
- Close memory-heavy host apps (browsers, local LLM servers, IDEs) while running an 8 GB ARM64 guest.
- Switch the guest desktop to a **static wallpaper** instead of a 4K HEVC aerial wallpaper.
- Use `--ram-gb 4` when experimenting with Catalina `BaseSystem.dmg`.

### Mouse feels stuck inside the VM window
Press **`Control + Option + G`** (`⌃⌥G`) to release cursor capture back to host macOS.

### Do I need Rosetta 2 for macOS 11–27.3 guests?
**No.** ARM64 macOS guests run natively on Apple Silicon via Hypervisor.framework. Rosetta 2 is only used for experimental x86_64 macOS 10.15.7 Catalina guests.

### How do I collect diagnostic logs?
- **In `GhostMac.app`**: Open **Settings** on a VM to export logs for that VM, or use the global export option to capture all VM logs.
- **Via CLI**:
  ```bash
  ./scripts/collect-logs.sh
  ```

For additional low-level debugging steps, see [docs/TROUBLESHOOTING.md](docs/TROUBLESHOOTING.md).
