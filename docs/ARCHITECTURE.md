# Architecture — mac-touch-vm (ikernel-bridge + Dual Zero-Copy NVDIMM)

## 1. Design Summary

To preserve **100% native macOS 27.3 (`26C5047e`) touch identity** (`MacBook Pro` / `14-inch PROLED XDR Display` / `Apple M5 Max` / `C02MAC00IDRD` / Dynamic Island / native `Touch Display` settings / Liquid Glass) while running headlessly on a **Mac mini M6 (16 GB)** with zero host windows, `mac-touch-vm` bridges:

1. **Guest OS Execution**: `ikernel-linux-arm64` (upstream `6071077` with zero-copy NVDIMM `gpulink` & `scanout` extensions) running inside a headless **8 GB / 6 vCPU Debian 12 ARM64** QEMU HVF VM (`-display none -M virt,nvdimm=on -accel hvf -cpu host`).
2. **Native Apple Silicon GPU Offload**: `gpu-host` runs natively on macOS (Apple M6 Metal via `KosmicKrisp` + `reims-vgpu`), avoiding any nested software rendering.
3. **Dual Zero-Copy Cacheable NVDIMM Shared Memory**:
   - `tmp/mactouch-gpu-region.bin` (**1024 MiB** @ guest physical `0x240000000`, exposed via `/dev/mactouch_region`): zero-copy Metal/Vulkan buffer & texture memory region (`MACTOUCH_GPU_REGION_SHM`).
   - `tmp/mactouch-gpu-surface-ram.bin` (**256 MiB** @ guest physical `0x280000000`, exposed via `/dev/mactouch_surface`):
     - `@0..16 MiB`: 64-slot × 256 KiB lock-free shared-memory `gpulink` RPC ring (`IDROID_GPULINK_SHM=1`, TCP upgrade magic `0x53484D31 "SHM1"`).
     - `@192..256 MiB`: Double-buffered 2 × 32 MiB `BGRA8` scanout ring (`IDROID_SHM_SCANOUT=1`, 16-byte `'IDSH'` frame notification on `:27042`).
   - Custom Linux 6.1 ARM64 kernel module (`ikernel-bridge/linux-vm/mactouch_shm/mactouch_shm.c`) maps both NVDIMMs via `remap_pfn_range` with `MT_NORMAL` (`vm_get_page_prot`), eliminating both `/dev/pmem0` page-cache staleness and `/dev/mem` ARM64 `MT_DEVICE` unaligned `SIGBUS`.
4. **KosmicKrisp / `MTLCompilerService` Shader Stability Patch**:
   - `ikernel-bridge/src/metal2vulkan/crates/metal2vulkan/src/spirv/serialize/mod.rs` forces `Unrolling::DontUnroll` and omits `SignedZeroInfNanPreserve` / `NoContraction` on macOS hosts so macOS 27.3 Liquid Glass shaders (`fixed_frag_lph_cpf`) compile cleanly without blowing up `MTLCompilerService` XPC memory limits (**0 shader errors**).
5. **Zero-Copy Video Pipeline (`~9.1–9.8 ms` encode, `~15 ms` glass-to-photon)**:
   - `mac-touch-feeder` (`feeder/Sources/MacTouchFeeder/`) wraps the `mmap`'d NVDIMM BGRA8 scanout slot directly with `CVPixelBufferCreateWithBytes(kCVPixelFormatType_32BGRA)` (zero CPU pixel copy), encodes HEVC via `VideoToolbox` (`RealTime=true`, `MaxFrameDelayCount=0`, no B-frames), and streams over USB-C `adb reverse tcp:19000 tcp:19000` (`TCP_NODELAY`, instant cached-frame IDR on connect, Wi-Fi UDP fallback).
6. **Tablet Kiosk Client (`android/`)**:
   - `MacTouchKiosk` (`dev.mactouch.kiosk`) uses Android `MediaCodec` (`KEY_LOW_LATENCY`, `c2.xring.hevc.decoder` on Xiaomi Pad 7S Pro) in immersive fullscreen with `setSystemGestureExclusionRects`, raw multitouch `MotionEvent` forwarding (`TMTV`), and a floating `⌨` soft-keyboard overlay (`KMTV` -> `IDKY` HID injection).

## 2. Port & Memory Map

| Resource | Endpoint / Address | Purpose |
|---|---|---|
| Debian VM SSH | `127.0.0.1:2223` | Guest management (`tmp/debian_id_ed25519`) |
| `gpu-host` control | `10.0.2.2:19500` (guest) / `:19500` (host) | `gpulink` handshake & SHM ring upgrade (`SHM1`) |
| `ikernel` panel link | `127.0.0.1:27042` | `'IDSH'` scanout notify + touch (`IDMT`) / key (`IDKY`) inject |
| Video stream (USB-C) | `adb reverse tcp:19000 tcp:19000` | Zero-drop `TCP_NODELAY` HEVC video + reverse touch/key |
| Touch/Key fallback | UDP `127.0.0.1:19001` | Low-latency UDP `TMTV` / `KMTV` uplink |
| NVDIMM 0 | `0x240000000` (1024 MiB) | `mactouch-gpu-region.bin` (`/dev/mactouch_region`) |
| NVDIMM 1 | `0x280000000` (256 MiB) | `mactouch-gpu-surface-ram.bin` (`/dev/mactouch_surface`) |

## 3. Operational Constraints Respected
- Original `idroid/` and `vm-base/` directories are never modified.
- Host creates **zero** VM windows (`-display none`).
- Guest RAM fixed at **8 GB** (`-m 8G`); `start-ikernel-stack.sh` warns if Ollama is running.
- Host and guest pinned to macOS `26C5047e` (no OS updates).
- No `launchd` services installed; no credentials/keys stored in repo or logs.
