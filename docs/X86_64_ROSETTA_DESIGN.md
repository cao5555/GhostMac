# GhostMac Phase 4 (Route 2): Running Pre-Big Sur x86_64 macOS on Apple Silicon

## 1. The Core Insight: `ikernel-linux-x86_64` Under Rosetta 2 / FEX-Emu

macOS versions older than macOS 11 Big Sur (**macOS 10.15 Catalina**, **10.14 Mojave**, **10.13 High Sierra**) ship exclusively as **x86_64** binaries with no ARM64 slices. Rather than emulating an entire x86_64 PC + XNU kernel in slow QEMU TCG, GhostMac's **Route 2** extends our user-space Darwin architecture:

```
x86_64 macOS Userland (10.13–10.15: launchd, WindowServer, AppKit, x86_64 Mach-O)
   │  x86_64 instructions (translated at ~70–85% native speed)
   ▼
Apple Linux Rosetta 2 (VZLinuxRosettaDirectoryShare)  OR  FEX-Emu (in Linux ARM64 VM)
   │  executes ikernel-linux-x86_64 (standard x86_64 Linux ELF)
   ▼
ikernel-linux-x86_64 (Darwin x86_64 Syscall / Mach / IOKit User-Space Kernel)
   │  Zero-copy NVDIMM gpulink RPC Ring (/dev/mactouch_surface)
   ▼
Native ARM64 macOS gpu-host (KosmicKrisp -> Apple Silicon Metal) + GhostMac.app
```

### Why This Works Without Writing a Custom JIT
1. **Zero Custom CPU Emulator**: By compiling `ikernel` itself as an **x86_64 Linux ELF** (`ikernel-linux-x86_64`), Apple's official Linux Rosetta 2 (or FEX-Emu) translates both `ikernel` and every guest x86_64 Mach-O code page it `mmap`s into the same address space.
2. **Zero TLS Collision (`%fs` vs `%gs`)**: Linux x86_64 uses `%fs` for `glibc`/host TLS, while macOS x86_64 uses `%gs` (`%gs:0x00` for pthread TSD). `ikernel-linux-x86_64` sets `%gs` via `arch_prctl(ARCH_SET_GS, ...)` without ever touching Linux `%fs`.
3. **95% Kernel Code Reuse**: `bsd_*.cpp`, `mach_*.cpp`, `iokit.cpp`, `gpu.cpp`, and `hostlink.cpp` are architecture-neutral C++ and reuse the exact same zero-copy NVDIMM bridge to native ARM64 Apple Silicon Metal.

---

## 2. Darwin x86_64 vs ARM64 ABI Mapping

| Mechanism | ARM64 Darwin (`ikernel` today) | x86_64 Darwin (`ikernel-linux-x86_64`) |
|---|---|---|
| Syscall instruction | `svc #0x80` (`0xD4001001`) | `syscall` (`0x0F 0x05`) |
| Syscall number register | `x16` (signed: `>0` BSD, `<0` Mach) | `rax` (`0x2000000 \| n` BSD, `0x1000000 \| n` Mach, `0x3000000 \| n` MD) |
| Argument registers | `x0..x5` | `rdi, rsi, rdx, r10, r8, r9` |
| Return values | `x0, x1` | `rax, rdx` |
| Error flag | `NZCV.C` (bit 29) | `RFLAGS.CF` (bit 0) |
| Thread-Local Storage | `TPIDRRO_EL0` | `%gs` base (`ARCH_SET_GS`) |
| Mach-O CPU type | `CPU_TYPE_ARM64` (`0x0100000C`) | `CPU_TYPE_X86_64` (`0x01000007`) |

---

## 3. Staged Delivery Plan (Phase 4)

- **M4.0 (Completed — Foundation)**:
  - Architecture spec (`docs/X86_64_ROSETTA_DESIGN.md`).
  - Concrete x86_64 Darwin ABI header (`ikernel-bridge/x86_64-proto/x86_64_abi.h`) and x86_64 Mach-O + `0x0F 0x05` syscall site scanner (`x86_64_macho_probe.c`).
  - Experimental macOS 10.15 Catalina & 10.14 Mojave catalog entries in `GhostMac.app`.
- **M4.1 (Completed — Live x86_64 macOS Mach-O Execution on Apple Silicon ARM64)**:
  - Implemented `entry_x86_64.S`, `ikernel_x86_64_runner.c` (Mach-O 64-bit x86_64 loader + in-place 2-byte `syscall` `0F 05` → `ud2` `0F 0B` patcher + `SIGILL` Darwin BSD/Mach dispatcher + `%gs` TSD via `ARCH_SET_GS`), and `hello_darwin_x86_64.S`.
  - **Verified Live**: Compiled a real x86_64 macOS Mach-O (`clang -arch x86_64`), cross-compiled `ikernel_x86_64_runner` (`x86_64-linux-gnu-gcc`), and executed Darwin `getpid` (`0x2000014`) + `write` (`0x2000004`) + `exit(0)` (`0x2000001`) cleanly (`EXIT_CODE=0`) on Apple Silicon ARM64 Linux.
- **M4.2 (Completed — Real Apple macOS 10.15.7 Catalina x86_64 `/bin/echo` + `/usr/lib/dyld` + `libSystem` End-to-End Execution)**:
  - Implemented `dyld_cache_x86_64.h` (`dyld_shared_cache_x86_64(h)` mapper, Darwin x86_64 `struct stat64` translator), pure-instruction section (`S_ATTR_PURE_INSTRUCTIONS` / `__text`) `0F 05 -> 0F 0B` patching, Darwin x86_64 `commpage` at `0x00007FFFFFE00000`, `apple[]` stack tokens (`executable_path`, `ptr_munge`, `stack_guard`, `malloc_entropy`), Mach traps (`mach_vm_allocate #10`, `mach_vm_deallocate #12`, `mach_vm_protect #14`, `mach_vm_map #15` with mask alignment, `mach_timebase_info #89`, `mach_msg #31` MIG replies for `host_info` `HOST_BASIC_INFO`/`HOST_PRIORITY_INFO`, `host_get_clock_service #206`, `task_get_special_port #3409`, `semaphore_create #3418`, `task_info` `TASK_AUDIT_TOKEN #3405`), `MDEP #3` (`thread_fast_set_cthread_self64`), and BSD syscalls (`sysctl`, `bsdthread_register`, `csops_audittoken`, `proc_info`, `fcntl F_GETPATH`, `writev`, `*_nocancel`, `getrlimit`).
  - **Verified Live**: Extracted unmodified Apple-signed **macOS 10.15.7 Catalina** (`BaseSystem.dmg`) `/bin/echo`, `/usr/lib/dyld`, `/usr/lib/libSystem.B.dylib`, all `/usr/lib/system/*.dylib` (38 dylibs), `libobjc.A.dylib`, and `libc++.1.dylib`, and executed `qemu-x86_64 ./ikernel_x86_64_runner --root /root/catalina_root /root/catalina_root/bin/echo "GhostMac Phase 4 M4.2: macOS 10.15.7 Catalina x86_64 /bin/echo LIVE on Apple Silicon!"` — `dyld` dynamically loaded all 38 system dylibs, completed `libSystem_initializer`, ran `/bin/echo` `main()`, printed to stdout, and exited cleanly with `EXIT_CODE=0`.
- **M4.3 (Completed — Multi-Process `fork`/`execve`/`pipe`/`wait4` + Full Catalina 10.15.7 `/bin/sh` → `/bin/bash` Pipeline)**:
  - Restricted `0F 05 -> 0F 0B` patching strictly to `/usr/lib/dyld`, `/usr/lib/system/libsystem_kernel.dylib`, and static Mach-O binaries (preventing false-positive patching inside `libsystem_c.dylib` RIP-relative displacements and user binaries like `/bin/bash`).
  - Implemented Darwin x86_64 multi-process syscalls: `fork (#2)` / `vfork (#66)` (parent `rdx=0`, child `rdx=1`), `wait4 (#7)`, `execve (#59)` self-reentry via `binfmt_misc` with `SA_NODEFER` + `SIGILL` unblocking, `pipe (#42)` (`rax=fd0, rdx=fd1`), `dup (#41)`, `dup2 (#90)`, `readlink (#58)`, `getpgrp (#81)`, `setpgid (#82)`, `fcntl_nocancel (#406)`, `sigaction (#46)`, `ioctl (#54 -> ENOTTY)`, `gettimeofday (#116)`, `setrlimit (#195)`.
  - **Verified Live**: Executed `/bin/sh -c 'echo 1_BUILTIN_OK; /bin/echo 2_SUBPROCESS_ECHO_OK; echo 3_PIPE_CAT_OK | /bin/cat; /bin/pwd'` using unmodified Apple macOS 10.15.7 Catalina x86_64 `/bin/sh`, `/bin/bash`, `/bin/echo`, `/bin/cat`, and `/bin/pwd` — printed all 4 lines with zero warnings and `EXIT_CODE=0`.
- **M4.4a (Completed — Live Apple Linux Rosetta 2 (`VZLinuxRosettaDirectoryShare`) Execution + Full `ikernel` Port Audit)**:
  - Built native Swift `Virtualization.framework` launcher (`ikernel-bridge/x86_64-proto/rosetta-vz-runner.swift` + `rosetta-vz.entitlements`) that attaches Apple's official Linux Rosetta 2 (`VZLinuxRosettaDirectoryShare`, tag `rosetta`) and boots ARM64 Linux in `0.16s`.
  - Added `sidt (0F 01 /1)` emulation in `sigill_handler` (used by macOS `libsystem_platform`'s `_os_cpu_number()`, which Linux Rosetta 2 traps with `SIGILL`) and direct `/mnt/rosetta/rosetta` `execve` chaining.
  - **Verified Live under Real Apple Linux Rosetta 2**: Executed the full 5-process macOS 10.15.7 Catalina `/bin/sh` → `/bin/bash` → `fork`+`execve` `/bin/echo` → `pipe`+`dup2`+`fork`+`execve` `/bin/cat` → `/bin/pwd` pipeline under `/mnt/rosetta/rosetta` on Apple Silicon M6 in **`0.17s`** (`EXIT_CODE=0`, vs `0.26s` on `qemu-x86_64` even over `virtiofs`).
  - Audited `ikernel-bridge/src/idroid-upstream/kernel/` (127 files): **110/127 files (87%) are already architecture-neutral**; ARM64-specific code is localized to 17 files (primarily `entry.S`, `trap.cpp`, `signals.cpp`, `loader.cpp`, `isa_compat.cpp`, `commpage.cpp`).
- **M4.4b (Completed — Full 53-File Static `ikernel-linux-x86_64` Compiled & Verified Under Apple Linux Rosetta 2)**:
  - Ported all 14 arch-dependent files in `idroid-upstream` (`CMakeLists.txt`, `entry_x86_64.S`, `trap.h`/`trap.cpp`, `signals.h`/`signals.cpp`, `commpage.cpp`, `counter.cpp`, `isa_compat.cpp`, `loader.cpp`, `bsd_sysctl.cpp`, `threads.cpp`, `shm.cpp`, `hostlink.cpp`, `avc.cpp`) under `#if defined(__x86_64__)` without disturbing the ARM64 build; exported as `ikernel-bridge/patches/0004-idroid-upstream-x86_64-rosetta.patch`.
  - Cross-compiled and statically linked all 53 C++/ASM translation units with `x86_64-linux-gnu-g++` into `ikernel-bridge/dist/bin/ikernel-linux-x86_64` (4.8 MB static x86_64 ELF) with zero errors.
  - **Verified Live**: Executed `ikernel-linux-x86_64` under real Apple Linux Rosetta 2 (`/mnt/rosetta/rosetta`) inside `rosetta-vz-runner` (`Virtualization.framework`).
- **M4.5 (Completed — Full 4.8 MB `ikernel-linux-x86_64` Running Real Catalina 10.15.7 `/bin/sh` Under Apple Linux Rosetta 2 + Intel Profiles)**:
  - Wired x86_64 Mach-O (`kCpuTypeX86_64`), 4 KiB pages (`vm::kPage = 0x1000`), Darwin x86_64 `commpage` (`0x00007FFFFFE00000`), `LC_UNIXTHREAD` (`x86_THREAD_STATE64`), on-disk dylib fallback (`shared_region_check_np -> EINVAL` when `g_cache.base == 0`), `dyld`/`libsystem_kernel.dylib`-scoped `0F 05 -> 0F 0B` patching, `mig.cpp`/`bsd_sysctl.cpp` `CPU_TYPE_X86_64`, `copy_in`/`copy_out` `ENOSYS` fallback, and direct `validate_exec_image` into the full 53-file `ikernel-linux-x86_64` binary.
  - **Verified Live**: Executed the full 5-process macOS 10.15.7 Catalina `/bin/sh` → `/bin/bash` → `fork`+`execve` `/bin/echo` → `pipe`+`dup2` `/bin/cat` → `/bin/pwd` pipeline through the **full 4.8 MB `ikernel-linux-x86_64`** under **real Apple Linux Rosetta 2** (`rosetta-vz-runner`, `FULL_IK_ROSETTA_EXIT=0`).
  - Added Intel x86_64 device-tree profiles (`profiles/mbp16-catalina-i9.toml`, `profiles/macpro71-xeon.toml`) using the same `GHOSTMAC_*` override system.
- **M4.6 (Completed — Live Intel Device-Tree Identity Spoofing + Multi-Threaded Catalina `/sbin/launchd` Under Apple Linux Rosetta 2)**:
  - Fixed `identity.cpp` (`GHOSTMAC_*` env overrides when no iDroid identity file exists) and `bsd_sysctl.cpp` (`hw.machine = "x86_64"`). **Verified Live** with Catalina `/usr/sbin/sysctl`: dynamically switched between `MacBookPro16,1` (`Intel(R) Core(TM) i9-9980HK`) and `MacPro7,1` (`Intel(R) Xeon(R) W-3275M`) with `hw.cputype = 16777223` (`CPU_TYPE_X86_64`).
  - Fixed x86_64 stack syscall arguments `a[6..8]` (`rsp+8..24`, unlocking 8-arg `kevent_qos` / `kevent_id` workloops), `bsd_fs.cpp` `at_path` pointer guard, worker thread `ARCH_SET_GS`, and `create_host_thread` default-attr fallback for glibc 2.36 under Apple Linux Rosetta 2.
  - **Verified Live**: Unmodified Apple macOS 10.15.7 Catalina `/sbin/launchd` (PID 1) booted cleanly under Apple Linux Rosetta 2 + full 4.8 MB `ikernel-linux-x86_64`, configured `lo0`, registered Mach special ports (`task_set_special_port`), spawned workqueue threads with zero thread/crash errors, and exited cleanly (`status 0x100`) on the minimal rootfs.
> **⚠️ Support Notice**: **macOS versions below 10.15 Catalina (10.14 Mojave and earlier) are not yet supported.**

- **M4.7a (Completed — Full 1.2 GB Catalina `/sbin/launchd` + 45+ Daemons Live Under Rosetta 2)**:
  - Fixed x86_64 `ud2` syscall class validation (`cls == 1 || 2 || 3`), crash backtrace/register dump, and `REG_RIP = pc + 2` ordering in `signals.cpp` & `trap.cpp`.
  - Fixed Catalina `<56`-byte `pthread_registration_data` (`tsd_offset = 0xe0`, `mach_thread_self_offset = 0x18`) in `bsd.cpp`.
  - Fixed classic 56-byte `OOL_PORTS` `mach_ports_lookup` (MIG `3404`) reply and `MACH_MSG_OOL_PORTS_DESCRIPTOR` (`type == 2`) unpacking in `mig.cpp` (`xpcproxy` crashes dropped from 31 to **0**).
  - **Verified Live**: `launchd` (PID 1) ran `Early boot complete.` and spawned **45+ real Catalina daemons & apps** (`syslogd`, `notifyd`, `opendirectoryd`, `configd`, `hidd`, `displaypolicyd`, `WindowServer -daemon`, `Installer Progress.app`, etc.).
- **M4.7b (Completed — Live Hardware Apple Silicon M6 Metal GPU Inside x86_64 Catalina)**:
  - Synthesized built-in Mac IOKit registry (`IOPlatformExpertDevice`, `IOResources`, `IOHIDSystem`, `IODisplayWrangler`, `IOSurfaceRoot`, `IOPMrootDomain`, `IOMobileFramebufferShim`/`IOFramebuffer`, `RgfxAccelerator`) in `iokit.cpp` when `registry.bin` is absent.
  - Enabled SIP-disabled `csrctl` (`0x77`) on `__x86_64__` in `bsd_misc.cpp` and added Catalina `IOAccelDevice2` (`type == 5`) handling in `gpu.cpp`.
  - Built native Catalina x86_64 `reims-graphics.bundle` (`-mmacosx-version-min=10.15 -DRGFX_CATALINA_BASE`, subclassing Catalina's `_MTLDevice` with `-_setAcceleratorService:`, zero `IOGPU.framework` dependency; exported as `ikernel-bridge/patches/0005-reims-vgpu-catalina-x86_64-bundle.patch`).
  - **Verified Live**: `CATALINA_MTL_DEVICE_NAME=AMD - Apple M6`, `CATALINA_MTL_MAX_BUFFER=150994944`, `CATALINA_MTL_BUFFER_VAL=0xcafebabe`.
- **M4.8 (Completed — `GhostMac.app` Integration & `virtiofs` GPU Prep)**:
  - Integrated Intel Mac presets (`MacBookPro16,1`, `MacPro7,1`, `iMac20,2`), `macOS 10.15.7 Catalina`, **Import Local VM…**, **VM Disk Storage Folder** picker, and auto-detect local image with unified architecture-aware `Menu`s (greyed-out incompatible items) into `GhostMac.app`.
  - Added `scripts/start-catalina-rosetta.sh` with `ghostmac_catalina_bridge.py` (`0.0.0.0:19501 -> 127.0.0.1:19500` GPU and `127.0.0.1:27042 -> <vm-ip>:27042` panel forwarding) and `ulimit -n 8192` to prevent `virtiofs` `EIO`.
- **M4.9 (Completed — Live Hardware M6 Metal Blit & Pixel Readback in 1.74 ms)**:
  - In `RgfxRingWriter.cpp` (`RGFX_CATALINA_BASE`), flushed held creates separately and rang `kRgfxAccelMethodDoorbell` unconditionally so `virtiofs` `msync` never clobbers host `consumerIdle=1`.
  - In `gpu.cpp`, kept pre-RPC `msync` + `fsync` and added post-`WaitCompletions` `madvise(MADV_DONTNEED)` → `posix_fadvise(POSIX_FADV_DONTNEED)` cache eviction.
  - **Verified Live**: `GPU_CB_STATUS=4 ERR=NONE`, `GPU_BLIT_RESULT=0x12345678_0xdeadbeef` (0.13 ms schedule, **1.74 ms** complete on Apple Silicon M6).
- **M4.10–M4.11 (Completed — Classic `IOFramebuffer` Modes & Live `3072×1920` Shared-VRAM Scanout)**:
  - Implemented classic x86_64 `IOFramebuffer` UserClient selectors (`1`, `2`, `5`, `6`, `7`, `8`, `18`) and fixed aperture types (`kIOFBSystemAperture=0`, `kIOFBCursorMemory=100`, `kIOFBVRAMMemory=110`).
  - Added `-acceleratorPort` and `-sharedMemorySize` to `RgfxMetalDevice` under `RGFX_CATALINA_BASE`.
  - Allocated shared `memfd_create("ghostmac_fb")` VRAM in PID 1 and registered 30 Hz `hostlink::set_scanout`; verified live `IDFB` `3072×1920` frames on `127.0.0.1:27042`.
- **M4.12–M4.13 (Completed — Zero-Crash Catalina `WindowServer` `CoreDisplay` Init)**:
  - Fixed `selector 5` to return the full **204-byte (`0xCC`)** `IOFBDisplayModeDescription` (`IODisplayModeInformation` + `IOTimingInformation`) and fixed `kIORGBDirectPixels = 2`.
  - Linked `disp0` to `RgfxAccelerator` with dynamic `IOAccelTypes` / `IOAccelIndex` (read by `IOKit.framework`'s `_IOAccelFindAccelerator`), added monotonic IDs for `IODisplayWrangler` `selector 0` (`_IOAccelCreateAccelID`) and `IOHIDSystem` `selector 7` (`_IOHIDRegisterVirtualDisplay`), and opened `type 0..5` `IOAccel` clients.
  - **Verified Live**: `WindowServer` passes `_CGXDisplayDriverInitialize` with **zero crashes**, connects to `gpu-host`, and streams live `3072×1920` frames to `GhostMac.app`.
- **M4.14 (Next — Compositor Surface Swap to VRAM & First Desktop/Installer Window)**:
  - Copy `WindowServer`'s composited `IOSurface` / `IOAccelSurface` into the shared `memfd` VRAM aperture so the boot progress bar transitions into the live Catalina installer/desktop UI.
  - Resolve periodic `securityd` restart (`SIGILL`) on the recovery `BaseSystem.dmg` overlay.
