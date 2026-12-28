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
- **M4.14–M4.20 (Completed — Live Interactive Catalina Recovery UI, Metal `dedicatedMemorySize`, `CI_ENABLE_CL_CPU=0`, Keyboard & Window Drag)**:
  - Fixed Catalina `CoreImage`/`CoreUI` crash on app activation (`-[RgfxMetalDevice dedicatedMemorySize]: unrecognized selector`) via `0005-reims-vgpu-catalina-dedicated-memory-size.patch`.
  - Fixed overlayfs `dyld` `(st_dev, st_ino)` collision via dedicated `tmpfs` at `/usr/local/lib` for `libghostmac_scanout.dylib` (`dlopen`/`dlsym`, clears `DYLD_INSERT_LIBRARIES` on load).
  - Added `export CI_ENABLE_CL_CPU=0` to eliminate Catalina `CoreImage` CPU OpenCL compiler `SIGSEGV` crashes and render the crisp `` Apple logo & Menu Bar.
  - Added built-in HID pointer/keyboard services (`PrimaryUsage=2`, 32-byte `IOFixed` `HidPointerEventData`) + shared-memory pointer bridge (`ghostmac_ptr.bin` -> `CGWarpMouseCursorPosition` with `0.0` suppression) and AppKit in-process mouse/titlebar drag dispatch.
  - **Verified Live**: Interactive `Terminal.app` + live `bash` PTY (`sw_vers` -> `Mac OS X 10.15.7 / 19H15`), `Disk Utility.app`, `IDKY` keyboard typing, pixel-accurate cursor, and smooth window dragging on `BaseSystem.dmg`.
- **M4.21 (Completed — Full 15.34 GB macOS 10.15.7 Catalina `19H15` `Core.pkg` Rootfs Boot & Zero-Crash Full-OS Daemons)**:
  - Extracted the full official macOS 10.15.7 (`19H15`, `001-68446`) `InstallESDDmg.pkg` -> `Core.pkg` (`pbzx` stream, `15.34 GB` / 380,415 files) and merged `System/Library/Templates/Data/{Applications,Library,Users,private,usr}` into the rootfs directory layout (gitignored under `vm-base/`).
  - Rebuilt `ikernel-linux-x86_64` including A12Z DTK's `/dev/auditsessions` (`securityd` fix) and `auditon(A_GETCOND)` fixes, and added `#if defined(__x86_64__)` `B_audit` / `B_auditctl` stubs in `kernel/bsd_misc.cpp` (resolving Catalina `launchd` `audit_quick_start: -311`, zero impact on ARM64 / A12Z DTK).
  - Extended `scripts/start-catalina-rosetta.sh` with directory `--disk` support, `--app desktop|syspref|calculator|textedit|safari|terminal`, RAM-overlay no-ops for bare-metal boot tasks (`mount`, `fsck`, `rootless-init`, `endpointsecurityd`, `cc_fips_test`, `kextcache`, `BootCacheControl`), a pruned `tmpfs` core LaunchDaemons allowlist (preventing 335-daemon `virtiofs` stalls), `OS_INSTALL=1` + `CI_ENABLE_CL_CPU=0`, `com.apple.secinitd.plist` support, and `systemkeychaincheck.done` keep-alive.
  - Updated `ikernel-bridge/x86_64-proto/libghostmac_scanout.c` to auto-activate LaunchDaemon-launched full-OS apps (`g_ticks >= 15`).
  - **Verified Live**: Full 15.34 GB Catalina 10.15.7 `/sbin/launchd` passes `Early boot complete` and `audit_quick_start`; `WindowServer`, `securityd`, `opendirectoryd`, `hidd`, `lsd`, `coreservicesd`, and `runningboardd` stay up with **zero crashes**; `gpu-host` compiles **75.9 MB** of Apple Silicon Metal pipelines; native **` System Preferences Edit View Window Help`** and **` Terminal Shell Edit View Window Help`** Menu Bars render live at `3072×1920` on `:27042`.
  - **Key Architectural Finding (`SG_PROTECTED_VERSION_1`)**: Exactly 4 CoreServices binaries in full Catalina 10.15.7 carry Mach-O `__TEXT` flag `SG_PROTECTED_VERSION_1 (0x8)` (Apple DSMOS encryption): `loginwindow`, `Dock`, `Finder`, and `SystemUIServer`. GhostMac does **not** bypass or decrypt DSMOS-protected binaries. `WindowServer` and all standard apps (`System Preferences`, `Terminal`, `Calculator`, `TextEdit`, `Safari`, `Disk Utility`) are unencrypted (`0x0`).
  - **Next (M4.22)**: Debug why full-OS LaunchDaemon apps (`Terminal.app`, `System Preferences.app`) show their active Menu Bar without opening their initial document/main window automatically, and diagnose `libsystem_secinit` init crash on sandboxed apps like `Calculator.app`.
- **M4.22 (Completed — Fast Font `tmpfs`, AppKit Reopen, `TTWindow` Live Proof & Exact `CGWindowList` Root Cause)**:
  - **Root cause of sandboxed app crashes**: Disassembled `libsystem_secinit.dylib` (`__libsecinit_appsandbox.cold.5 -> ud2` at `+0x217b`): `Calculator.app`, `TextEdit.app`, and `Safari.app` carry `com.apple.security.app-sandbox` (`sandbox=1`) and abort when `secinitd` returns `SECINITD_REPLY_MESSAGE_FAILURE_SIGNATURE`. Unsandboxed full-OS apps (`Terminal.app`, `System Preferences.app`, `Activity Monitor.app`, `Console.app`, `System Information.app`, `Disk Utility.app`) have `sandbox=0`.
  - **Fast ~25 MB font `tmpfs`**: Discovered full Catalina `/System/Library/Fonts` contains 332 files (`806 MB`), stalling CoreText fallback over `virtiofs` when `fontd` is disabled. Mounted a ~25 MB `tmpfs` subset of core fonts (`SFNS*`, `Helvetica*`, `LucidaGrande`, `Menlo`, `Courier`, `Geneva`, `LastResort`, `Keyboard`, `Apple Symbols`) in the RAM overlay (plus `XTYPE_IGNORE_SERVER=1` from Apple's `BaseSystem.dmg` `rc.cdrom`!).
  - **Session alignment & AppKit reopen**: Set `HOME=/var/root` with writable `/var/root/Library/{Preferences,Caches}` matching UID `0`, added `--app activity-monitor` and `--app sysinfo` presets in `scripts/start-catalina-rosetta.sh`, and added AppKit reopen/untitled-window poke (`applicationShouldHandleReopen:hasVisibleWindows:`, `applicationOpenUntitledFile:`, `newDocument:`) + window attribute diagnostics in `ikernel-bridge/x86_64-proto/libghostmac_scanout.c`.
  - **Exact `TTWindow` vs `CGWindowList` Proof**:
    - On full 15.34 GB Catalina 10.15.7 (`Core.pkg`), `Terminal.app` creates a real, key, visible, opaque window on the active space: `win[4] cls=NSKVONotifying_TTWindow wnum=8 vis=1 spc=1 key=1 lvl=0 alpha=1.00 frame=(40,1494 570x365)`.
    - However, `CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly, 0)` returned ONLY 5 `Window Server` (PID 28) windows (cursor layer `2147483630`, Menubar layer `24`, layer `-1`, Backstop Menubar `-20`, layer `-2147483626`) — `wnum=8` was excluded from on-screen compositing even with `setLevel:25` and `orderFrontRegardless`.
    - Found `SkyLight` checks `/System/Installation` (`0x2cd159`) and `/etc/rc.cdrom` (`0x2cd16e`) side-by-side. Creating `/System/Installation` alone kept zero crashes but did not admit `wnum=8`; adding a stub `/etc/rc.cdrom` triggered an early-boot `SIGSEGV` (`rip 0x...8e0`, `addr 0`) in `powerd` and `Terminal` (reverted pending M4.23 root-cause trace).
  - **Next (M4.23)**: Trace `0x...8e0` `SIGSEGV` triggered by `/etc/rc.cdrom` (likely `dyld`/`libxpc`/`launchd` boot-task timing or `Core.pkg`'s `SkyLight` SHA mismatch vs `BaseSystem.dmg`) and inspect `WindowServer`'s window-ordering gate so `wnum=8` renders on full 15.34 GB `Core.pkg` just like `BaseSystem.dmg` (`catalina-m418-final-live.png`).
- **M4.23 (Completed — Full 15.34 GB Catalina 10.15.7 Client Window Compositing Unlocked via `_SLSRunningOnInstallerDisk`)**:
  - **Root cause (`SkyLight` `_SLSRunningOnInstallerDisk`, `0x10c595–0x10c63b`)**: Disassembly proved `WindowServer` enters unlocked workspace mode (compositing client app windows without DSMOS `loginwindow`) if EITHER `(/System/Installation dir && /etc/rc.cdrom file)` OR `stat("/var/db/.AppleSetupDone") != 0` (`0x10c61c`). Because `.AppleSetupDone` existed in both the rootfs and RAM overlay, `WindowServer` stayed in locked pre-loginwindow mode and dropped client windows such as `Terminal.app` `wnum=8`.
  - **1-line fix in `scripts/start-catalina-rosetta.sh`**: Replaced `.AppleSetupDone` creation in the RAM overlay (`IS_DESKTOP_MODE=1`) with `rm -f /mnt/root/private/var/db/.AppleSetupDone` (and shortened session startup wait from `sleep 12` to `sleep 6`). No `/etc/rc.cdrom` stub is needed (eliminating the `powerd`/`Terminal` `SIGSEGV`), and zero DSMOS-protected binaries (`loginwindow`, `Dock`, `Finder`, `SystemUIServer`) are modified or bypassed.
  - **Verified Live at `3072×1920` on Apple Silicon Metal `gpu-host` (Zero `WindowServer`/`powerd`/App Crashes)**:
    - **`Terminal.app` (`--app terminal`)**: Renders native **`Terminal — login — 80×24`** window with traffic lights, block cursor, and ` Terminal Shell Edit View Window Help` menu bar; `IDKY` keyboard typing (`sw_vers; uname -a; ls /System/Applications | head -n 6`) echoed live inside the window (only `com.apple.AmbientDisplayAgent` hit the `secinitd` sandbox `+0x217b` `SIGILL`).
    - **`System Preferences.app` (`--app syspref`)**: Renders complete native Catalina System Preferences window (Apple ID banner, search bar, all 31 preference pane icons, and full menu bar).
    - **`Activity Monitor.app` (`--app activity-monitor`)**: Renders complete native `Activity Monitor (My Processes)` window (CPU / Memory / Energy / Disk / Network tabs, toolbar, search box, alternating list rows, CPU Load panel, and full menu bar).
  - **Next (M4.24)**: Unblock `Terminal.app`'s `login` -> `/bin/zsh` handoff (check PAM/`opendirectoryd`/`audit` or launch shell directly), add `sysmond` so `Activity Monitor` populates live process rows, and explore multi-app desktop launch + window management.
- **M4.24 (Completed — `sysmond` Live CPU Telemetry & Surgical `TTApplication` Shell Bypass)**:
  - **`sysmond` enabled in `scripts/start-catalina-rosetta.sh`**: Added `com.apple.sysmond.plist` to the curated LaunchDaemons allowlist. Verified live in full 15.34 GB Catalina `Activity Monitor.app` (`--app activity-monitor`) with **zero crashes**: live CPU telemetry now updates in real time (`System: 14.25%`, `User: 11.05%`, `Idle: 74.70%`, `Threads: 161`, live red/blue CPU Load bar). Process table rows remain empty (`Processes: 0`) because `Activity Monitor` defaults to `My Processes` / needs additional user-session or `sysmond` `task_for_pid` / proc-list support.
  - **Root cause of `Terminal.app` `/usr/bin/login` hang**: Disassembled `-[TTShell initShellArgs:userInfo:forCustomWorkingDirectory:]` (`0x100045e29`) and `+[TTApplication isRunningInInstallEnvironment]` (`0x100008c71`), proving `Terminal.app` checks `getenv("__OSINSTALL_ENVIRONMENT") != NULL` to bypass `/usr/bin/login` and spawn the `com.apple.Terminal.plist` `Shell` (`/bin/zsh`) directly.
  - **Global `__OSINSTALL_ENVIRONMENT=1` vs surgical override**: Setting `"__OSINSTALL_ENVIRONMENT": "1"` globally caused `Activity Monitor` to crash (`host fault signal 11 rip 0 addr 0` right after `registering /System/Library/Fonts/*`). Replaced it with a surgical `method_setImplementation` patch on `+[TTApplication isRunningInInstallEnvironment] -> YES` inside `ikernel-bridge/x86_64-proto/libghostmac_scanout.c`, plus `/var/root/Library/Preferences/com.apple.Terminal.plist` (`Shell=/bin/zsh`). Verified `Terminal.app` cleanly bypasses `/usr/bin/login` and spawns `{zsh}` directly (`[scanout] patched +[TTApplication isRunningInInstallEnvironment] -> YES`), though `{zsh}` currently stalls in `[path_helper]` (from `/etc/zprofile`) before `Terminal` finishes activation (`tick=15`).
  - **Next (M4.25)**: Bypass/stub `/usr/libexec/path_helper` (or remove its call in RAM-overlay `/etc/zprofile`) to unblock live interactive `/bin/zsh` + multi-app launch from `Terminal.app`, verify `Activity Monitor` process rows (`All Processes` / `sysmond` `libproc` path), and integrate optional third-party `a2x` translator support once confirmed.
- **M4.25 (Completed — Live Interactive `bash` Shell & Multi-App Launch on Full 15.34 GB Catalina 10.15.7)**:
  - **Root cause of shell startup stall**: Even after bypassing `/usr/libexec/path_helper` in `/etc/zprofile`, `zsh` paused on `[locale]` from `/etc/zshrc` (subshell command substitutions spawning child processes during startup).
  - **Fix in `scripts/start-catalina-rosetta.sh`**: Switched `com.apple.Terminal.plist` `Shell` to `/bin/bash` and wrote minimal zero-subprocess RAM-overlay `/etc/profile`, `/etc/bashrc`, `/etc/zprofile`, and `/etc/zshrc`.
  - **Verified Live at `3072×1920` (true-color red/yellow/green traffic lights, zero crashes)**:
    - **`Terminal — bash — 80×24`** reached interactive `Mac:~ root#` prompt immediately with `[scanout] tick=15 wins=5 visible=1 activated=1`.
    - Live `IDKY` command execution (`sw_vers; uname -a; ls /System/Applications | head -n 6`) printed real Catalina output: **`ProductName: Mac OS X`, `ProductVersion: 10.15.7`, `BuildVersion: 19H15`**, `x86_64` kernel banner, and `/System/Applications` listing (`App Store.app`, `Automator.app`, `Books.app`, `Calculator.app`, `Calendar.app`).
    - Launching `"/System/Applications/System Preferences.app/Contents/MacOS/System Preferences" &` from the live shell started `System Preferences` (PID `122`), built caches, and switched the active top Menu Bar to **` System Preferences Edit View Window Help`** while dimming `Terminal`'s traffic lights (note: child apps do not inherit `libghostmac_scanout.dylib` after `unsetenv`, so an in-guest scanout daemon/helper is needed for multi-app window compositing flush).
- **M4.26 (Completed — Pluggable Third-Party `a2x` & Open-Source Translator Architecture for macOS 28+ Post-Rosetta 2)**:
  - **Host VM runner (`ikernel-bridge/x86_64-proto/rosetta-vz-runner.swift`)**: Added `--no-rosetta` flag (and `ROSETTA_VZ_DISABLED` check output); skips attaching `VZLinuxRosettaDirectoryShare` when disabled or unavailable on macOS 28+.
  - **Launcher (`scripts/start-catalina-rosetta.sh`)**: Added `--translator <auto|rosetta|a2x|fex|box64|qemu|custom>`, `--translator-bin <path>`, `--translator-args <args>`, and `--dry-run-translator` (with `GHOSTMAC_X86_TRANSLATOR*` env overrides).
    - Auto-discovers host-staged **AArch64 Linux ELF** binaries (`a2x`, `FEXInterpreter`, `box64`, `qemu-x86_64-static`/`qemu-x86_64`) under `ikernel-bridge/dist/bin/` or `third_party/`.
    - Validates ELF magic & `e_machine == 183 (EM_AARCH64)`, cleanly rejecting macOS Mach-O binaries (e.g., `AArchX`/`ocerz`) or non-ARM64 ELFs with an actionable diagnostic (exit code `2`) rather than a guest `Exec format error`.
    - Makes guest `mount -t virtiofs rosetta /mnt/rosetta` non-fatal and resolves `TRANSLATOR_CMD` dynamically (`auto` fallback chain: Rosetta 2 -> host-staged binary -> `a2x` -> `FEXInterpreter` -> `box64` -> `qemu-x86_64-static` -> `qemu-x86_64`).
  - **Desktop UI (`feeder/Sources/GhostMacApp/{Models,VMSettingsSheet,VMStore}.swift`)**: Added `X86TranslatorBackend` selector and optional `customTranslatorPath` browser under `VMSettingsSheet` for x86_64 VMs (fully backward compatible with existing `vms.json`), forwarding `--translator` / `--translator-bin` on launch.
  - **Verified**: `swift build` clean (`0` errors); `rosetta-vz-runner --check` (`ROSETTA_VZ_READY`) & `--no-rosetta --check` (`ROSETTA_VZ_DISABLED`); `bash -n`; `--dry-run-translator` for `auto`, `a2x`, fake AArch64 ELF staging, and Mach-O guard rejection (`exit 2`).
- **M4.27 (Completed — Multi-App Live Launch via `flock` Single-Owner Scanout & `ghostmac-open`)**:
  - **`libghostmac_scanout.c`**: Added non-blocking `flock()` on `/private/tmp/ghostmac_scanout.lock` so only the first GUI app runs `pointer_thread` and continuous 8 FPS `CGWindowListCreateImage` (`role=primary-owner`), while additional apps (`role=secondary-app`) run with zero duplicate scanout loops and slow down to 500 ms idle after `g_ticks >= 45`. Moved `SLSInitialEnableOfDisplayUpdates(cid)` outside the owner check (it is per-connection) and added one-shot `CGWindowListCreateImage` flushes on secondary apps at `g_ticks == 20 || g_ticks == 40`.
  - **`scripts/start-catalina-rosetta.sh`**: Added `/usr/local/bin/ghostmac-open` (supports `--list`, app names under `/System/Applications`, `/System/Applications/Utilities`, `/Applications`, or direct binaries, injecting `libghostmac_scanout.dylib` cleanly with zero `/usr/bin/env` wrapper) and extended guest diagnostics to `i=180` including `/private/tmp/ghostmac_app_*.log`.
  - **Verified Live at `3072×1920` (zero crashes, true-color traffic lights)**:
    - `Terminal.app` booted as `role=primary-owner`, ran `sw_vers`, and executed `ghostmac-open "System Preferences" && ghostmac-open "Activity Monitor"`.
    - `System Preferences.app` (PID `121`, `role=secondary-app`, `wnum=13`, `vis=1`, `key=1`) launched cleanly, switched the active Menu Bar to **` System Preferences Edit View Window Help`**, and rendered the **full 31-icon native Catalina System Preferences window live**!
    - `Activity Monitor.app` (PID `124`, `role=secondary-app`, `wnum=11`, `vis=1`, `key=0`) simultaneously remained alive with zero crashes in the background.
  - **Architectural Finding**: In `_SLSRunningOnInstallerDisk` workspace mode (without DSMOS `Dock`/`loginwindow`), `WindowServer` composites only the **frontmost active app's** windows (`wnum=13` visible while `wnum=8` and `wnum=11` remain live in the background).
  - **Next (M4.28)**: Add a lightweight GhostMac app-switcher / hotkey (`Cmd+Tab` or menu/panel trigger calling `activateIgnoringOtherApps:`) to toggle seamlessly among all live Catalina apps, and test launching additional unsandboxed Catalina apps (27 unsandboxed apps catalogued, including `Automator`, `Font Book`, `Disk Utility`, `Console`, `System Information`, `Keychain Access`, `Script Editor`).
- **M4.28 (Completed — Live Round-Robin 3-App Window Switching & Active-App Scanout Ownership)**:
  - **App registry & focus switcher (`libghostmac_scanout.c`)**:
    - Registered every launched GUI app under `/private/tmp/ghostmac_apps/<pid>` (with `atexit` cleanup) and tracked active focus via atomic `/private/tmp/ghostmac_focus.txt` (`<seq> <pid>`).
    - Routed `pointer_thread` / `dispatch_mouse_on_main` clicks and window drags exclusively to the currently active app (`[NSApp isActive]`), and reserved top-right Menu Bar hot-corner click (`x >= 0.94, y <= 0.025`) on `primary-owner` to cycle focus round-robin across all live Catalina apps.
    - Added `/usr/local/bin/ghostmac-switch [--list|next|<pid>|<name>]` in `scripts/start-catalina-rosetta.sh`.
  - **Exact TCC Screen-Capture Discovery**: With `tccd` disabled, Catalina `WindowServer` restricts `CGWindowListCreateImage(kCGWindowListOptionOnScreenOnly)` to the Menu Bar + the **calling process's own windows**. Gating continuous 8 FPS scanout strictly to the currently focused app (`fpid == my_pid`) eliminated background overwrites and enabled instant, true-color full-window swapping with zero extra CPU.
  - **Verified Live at `3072×1920` on a single running 15.34 GB Catalina 10.15.7 VM (zero crashes, true-color traffic lights)**:
    - **`System Preferences.app`** (full 31 icons + active Menu Bar) → hot-corner click → **`Activity Monitor.app`** (live `System: 24.12%`, `User: 21.76%`, `Idle: 54.11%`, `Threads: 232` + active Menu Bar) → hot-corner click → **`System Preferences.app`** → hot-corner clicks → **`Terminal — bash — 80×24`** (`Mac:~ root#` + `sw_vers` `10.15.7 / 19H15` output + active Menu Bar)!
- **M4.29 (Completed — Open-Source Catalina Desktop & Dock Launcher `ghostmac-launcher`, Zero DSMOS)**:
  - **New AppKit desktop (`ikernel-bridge/x86_64-proto/ghostmac_launcher.m`, 39 KB x86_64)**: Pure Objective-C / Cocoa desktop & translucent bottom Dock with **9 verified unsandboxed Catalina 10.15.7 apps** (`Terminal`, `System Preferences`, `Activity Monitor`, `System Information`, `Disk Utility`, `Font Book`, `Console`, `Script Editor`, `Automator`), authentic `.icns` icons via `NSWorkspace`, live running-app dot indicators (polling `/private/tmp/ghostmac_apps/`), `Switch App ▸` top-right hot-corner badge, and 1-click launch/focus (`ghostmac-open` / `ghostmac-switch`). Zero DSMOS bypass (`Dock`/`Finder`/`loginwindow` untouched).
  - **Wallpaper & launcher integration (`scripts/start-catalina-rosetta.sh`)**: `--app desktop` now boots `/usr/local/bin/ghostmac-launcher`; host converts official `Catalina.heic` once via `sips` (`3072` JPEG, avoiding slow HEVC decode under Rosetta) and stages both binary and wallpaper into the RAM overlay.
  - **Verified Live End-to-End Flow at `3072×1920` (single running VM, zero crashes)**:
    - Authentic **Catalina Island wallpaper + translucent Dock + 9 native icons** rendered immediately.
    - Clicking Dock **`System Preferences`** launched full 31-icon native `System Preferences.app`.
    - Clicking top-right hot corner returned cleanly to Catalina Island desktop showing the **live running dot** beneath `System Preferences`.
    - Clicking Dock **`Disk Utility`** launched full native `Disk Utility.app` (true-color traffic lights, full toolbar & Menu Bar).
- **M4.30 (Completed — `kCFRunLoopCommonModes` Mouse Delivery, Native AppKit Tab Switching & Default Desktop Boot)**:
  - **Root cause of tracking-mode click starvation**: `dispatch_async_f(main_q, ...)` only drains in `NSDefaultRunLoopMode`, starving `LeftMouseUp` while AppKit controls track in `NSEventTrackingRunLoopMode`.
  - **Fix (`libghostmac_scanout.c`)**: Added a mutex-protected `MouseDispatch` ring buffer backed by a pure-C `CFRunLoopSourceRef` registered on `CFRunLoopGetMain()` in **`kCFRunLoopCommonModes`** (`CFRunLoopSourceSignal` + `CFRunLoopWakeUp`), delivering mouse clicks/drags across both default and event-tracking run loop modes.
  - **Desktop polish & defaults**:
    - Updated `ghostmac_launcher.m` to load `CFBundleIconFile` `.icns` resources directly (fixing `Script Editor`'s path under `/System/Applications/Utilities/Script Editor.app`), added a live `HH:MM | Switch App ▸` top-right pill with direct click support.
    - Updated `scripts/start-catalina-rosetta.sh` so extracted directory rootfs launches default directly to `--app desktop` (keeping `BaseSystem.dmg` Recovery images defaulting to `terminal`).
    - Saved resized flagship screenshot at `docs/assets/catalina-desktop-dock.png`.
  - **Verified Live at `3072×1920` (default boot without `--app`, zero crashes)**:
    - Booted directly into Catalina Island Desktop + translucent Dock + live clock pill **`06:38 | Switch App ▸`**.
    - Launched `Activity Monitor` from Dock (`CPU` tab: `System: 11.38%`, `User: 10.50%`, `Idle: 78.12%`, `Threads: 215`), then **clicked native `Memory` tab** and switched live to **`Memory` view** (live green `MEMORY PRESSURE` graph, `App Memory: 2.10 GB`, `Wired Memory: 79.7 MB`, `Cached Files: 356.4 MB`, `Swap Used: 0 bytes`).
    - Note: `System Preferences` icon grid `General` click still stayed on overview grid (likely requires `NSWindow` direct click or double-click / accessibility probe in M4.31).
- **M4.31 (Completed — Persistent Wallpaper & Interactive Dock Across All Apps, ` Desktop` Bundle, Local Timezone & `eventNumber` Fix)**:
  - **Root cause of black background behind running apps**: With `tccd` disabled, Catalina `WindowServer` restricts `CGWindowListCreateImage` to the Menu Bar + the **calling process's own windows**.
  - **In-process backdrop overlay (`ikernel-bridge/x86_64-proto/libghostmac_backdrop.m` + `libghostmac_scanout.c`)**:
    - Built a borderless, non-key, non-main `level = -1` (`ignoresMouseEvents = YES`) `GhostMacBackdropWindow` inside `libghostmac_scanout.dylib` (skipped automatically for `GhostMac Desktop.app` and non-AppKit processes).
    - Renders the Catalina Island wallpaper (1920px cached JPEG for fast per-app load), translucent 9-icon Dock (`CFBundleIconFile` `.icns` incl. `Script Editor`), live 1s-polled running-app dots (`/private/tmp/ghostmac_apps/` on `NSRunLoopCommonModes`), and clickable `HH:MM | Switch App ▸` clock pill behind every unsandboxed Catalina app window.
    - Updated `libghostmac_scanout.c` to exclude the backdrop window from hit-testing/visibility/ordering loops, keep it ordered behind normal windows, route unmatched `LeftMouseDown` clicks to `ghostmac_backdrop_handle_click`, and increment `ev_num` **only** on `MouseDown` (`ev_type == 1 || ev_type == 3`) so `Down`/`Drag`/`Up` share a matching `eventNumber`.
  - **App bundle & host timezone (`scripts/start-catalina-rosetta.sh`)**:
    - Compiled `libghostmac_scanout.dylib` from both `libghostmac_scanout.c` and `libghostmac_backdrop.m` (`-Wall -fobjc-arc -framework Cocoa`, zero warnings).
    - Packaged `ghostmac-launcher` inside `/System/Library/CoreServices/GhostMac Desktop.app` (`CFBundleName = Desktop`, `CFBundleIdentifier = com.ghostmac.Desktop`), keeping `/usr/local/bin/ghostmac-launcher` as a symlink so the Menu Bar displays **` Desktop`**.
    - Passed the host's IANA timezone (`TZ`) into both `com.ghostmac.catalina.session.plist` and `ghostmac-open`.
    - Updated `docs/assets/catalina-desktop-dock.png` and added `docs/assets/catalina-syspref-wallpaper.png`.
  - **Verified Live at `3072×1920` (default boot without `--app`, zero crashes)**:
    - Default boot showed **` Desktop`**, host local clock **`22:47 | Switch App ▸`**, 1920px Catalina Island wallpaper, and all 9 authentic Dock icons incl. `Script Editor`.
    - Clicking Dock **`System Preferences`** launched `System Preferences.app` **floating over the full Catalina wallpaper & Dock** with **1 running dot** lit and **` System Preferences`** Menu Bar.
    - Clicking **`Terminal`** on `System Preferences`'s backdrop Dock launched `Terminal — bash — 80×24` floating over wallpaper & Dock with **2 running dots** lit; `sw_vers` returned `Mac OS X 10.15.7 / 19H15`.
    - Clicking **`Activity Monitor`** on `Terminal`'s backdrop Dock launched `Activity Monitor` floating over wallpaper & Dock with **3 running dots** lit and live `sysmond` CPU telemetry (`System: 9.90%`, `User: 12.38%`, `Idle: 77.73%`, `Threads: 244`).
    - Note: `System Preferences` `General` icon click hit `NSKVONotifying_NSPrefWindow` (`loc=(46.5,366.6) ev=1`) with matched `eventNumber`, yet remained on the overview grid (to investigate hover/tracking rect or accessibility activation in a follow-up).
- **M4.32 (Completed — Native Open-Source `GhostMac Files.app`, 10-Icon Dock + Trash, Desktop Icons, About This Mac & Exit Focus Fallback)**:
  - **Shared Dock chrome (`ikernel-bridge/x86_64-proto/ghostmac_dock_common.h`)**:
    - Unified Dock definition across `GhostMac Desktop.app` and `libghostmac_backdrop.m`: **10 unsandboxed apps** (`Files` leftmost + `Terminal`, `System Preferences`, `Activity Monitor`, `System Information`, `Disk Utility`, `Font Book`, `Console`, `Script Editor`, `Automator`), frosted vertical divider, and **`Trash`** slot (opens `/var/root/.Trash` in `GhostMac Files.app`).
    - Added rounded dark translucent hover tooltip pill rendering and slot magnification.
  - **Native Finder-style file browser (`ikernel-bridge/x86_64-proto/ghostmac_files.m`, 69 KB x86_64 Cocoa, zero DSMOS)**:
    - Packaged as `/System/Library/CoreServices/GhostMac Files.app` (`CFBundleName = Files`, `CFBundleIdentifier = com.ghostmac.Files`, `FinderIcon.icns`) with symlink at `/usr/local/bin/ghostmac-files`.
    - Features Back/Forward/Up toolbar, live `NSSearchField` filter, Favorites sidebar (`Applications`, `Utilities`, `Desktop`, `Home`, `Macintosh HD`, `System`, `Trash` with Catalina `CoreTypes.bundle` icons), sortable view-based `NSTableView` with cached `.icns` icons, right Inspector/Preview pane (96×96 icon/image thumbnail + up to 4 KB monospace text preview + `Open` / `Launch App` button), and bottom status bar.
    - Double-clicking `.app` bundles launches via `ghostmac-open` (or focuses via `ghostmac-switch` if already running).
  - **Desktop Icons, Context Menu & About This Mac (`ghostmac_launcher.m`)**:
    - Added top-right `Macintosh HD` (`/`) and `Applications` (`/System/Applications`) desktop icons with single-click selection and double-click launch into `GhostMac Files.app`.
    - Added right-click desktop context menu (`About This Mac`, `Open Files`, `Open Terminal`, `System Preferences...`, `Switch to Next App`).
    - Added Catalina-styled `About This Mac` window (`520×300`) displaying live `sysctlbyname` `hw.model`, `machdep.cpu.brand_string`, `hw.memsize`, `3072 × 1920 Retina`, and a `System Report...` button launching `System Information.app`.
  - **Exit Focus Fallback & Hover/Click Diagnostics (`libghostmac_scanout.c`)**:
    - Updated `ghostmac_unregister_app()` to transfer focus automatically to `GhostMac Desktop.app` (or lowest live PID) if the exiting app held active focus.
    - Added throttled `MouseMoved` hover routing (`>= 4px`, `>= 50ms`, no `ev_num` increment) to `ghostmac_backdrop_handle_hover` / `DesktopCanvasView`.
    - Added `hitTest:` view logging on `LeftMouseDown` and `mouseUp` logging (`[scanout] click hit=... view=...`, `[scanout] mouseUp ...`).
  - **Verified Live at `3072×1920` (default boot without `--app`, zero crashes, zero `-Wall` warnings)**:
    - Default boot rendered **` Desktop`**, local clock **`07:02 | Switch App ▸`**, top-right **`Macintosh HD`** and **`Applications`** desktop icons, and 10-icon Dock (`Files` + divider + `Trash`).
    - Clicking Dock **`Files`** launched **`GhostMac Files.app`** floating over the Catalina wallpaper & Dock with **1 running dot** lit, **` Files  Go`** Menu Bar, Favorites sidebar, **36 `/System/Applications` entries** with authentic icons, right Preview pane, and status bar.
    - Clicking **`System Preferences`** on `Files`'s backdrop Dock launched `System Preferences.app` floating over wallpaper & Dock with **2 running dots** lit.
    - Note (follow-up for M4.33): Hover tooltip did not visibly flush on screen (borderless `GhostMac Desktop` window needs `canBecomeKeyWindow=YES` and `GhostMacBackdropView` should call `display` on hover state change); `System Preferences` `Dock` icon click remained on the overview grid (180s guest diag loop exited before `SysPref` logged, so extending diag loop will confirm `view=` hit).
- **M4.33 (Completed — Native Top-Right System Menu Bar Extras `NSStatusWindowLevel = 25`, Floating Pill Removed)**:
  - **Root cause & design**: Replaced the floating dark top-right pill below the Menu Bar with a dedicated `340×22` transparent, borderless `GhostMacMenuBarWindow` (`level = NSStatusWindowLevel` / `25`, `constrainFrameRect:toScreen:` overridden so AppKit does not clamp it below the 22px Menu Bar, `ignoresMouseEvents = YES`) inside `libghostmac_backdrop.m`. Unlike the `level = -1` wallpaper/Dock backdrop, the `level = 25` Menu Bar overlay renders identically in **every** AppKit process including `GhostMac Desktop.app`.
  - **Native Catalina light-mode Menu Bar extras (right-to-left, aligned to the measured `y=6..15` baseline of ` Desktop`)**:
    1. **Spotlight 🔍** (launches/focuses `GhostMac Files.app`)
    2. **Live local clock** (`[NSFont menuBarFontOfSize:14.0]`, `Tue 07:11` / click toggles `Dec 29  07:11`, refreshed via 1s `NSTimer` on `NSRunLoopCommonModes`)
    3. **Battery + `100%`** (launches/focuses `Activity Monitor`)
    4. **Wi-Fi** (launches/focuses `System Preferences`)
    5. **App Switcher dual-window icon** (runs `/usr/local/bin/ghostmac-switch next`)
  - **Cleanup & event routing**:
    - Removed `badgeRect` and floating pill rendering from `ghostmac_dock_common.h` and `ghostmac_launcher.m`; tucked desktop icons (`Macintosh HD`, `Applications`) neatly under the 22px Menu Bar.
    - Subclassed `GhostMacDesktopWindow` (`canBecomeKeyWindow = YES`, `canBecomeMainWindow = YES`) and added immediate `[self display]` on Dock hover change.
    - Removed the hardcoded top-right hot-corner hijack from `pointer_thread` in `libghostmac_scanout.c`, excluded `menubar` from normal window hit-test/ordering loops, routed `cg_y <= 24.0` `LeftMouseDown` clicks to `ghostmac_menubar_handle_click`, and extended the guest diag loop to `360s`.
  - **Verified Live at `3072×1920` (default boot without `--app`, zero crashes, zero `-Wall` warnings)**:
    - Default boot showed zero floating pill and crisp retina extras directly inside the native 22px white Menu Bar (`[App Switcher] [Wi-Fi] 100% [Battery] Tue 07:11 [Spotlight 🔍]`).
    - Clicking **Spotlight** in the native Menu Bar launched `GhostMac Files.app` floating over wallpaper & Dock with its own identical native top-right Menu Bar (`Tue 07:12`).
    - Clicking **App Switcher** in `Files`'s native Menu Bar switched straight back to ` Desktop` with `Files`'s running dot lit on the Dock.
    - Updated `docs/assets/catalina-desktop-dock.png` and `docs/assets/catalina-files-browser.png`.
    - Note: Dock hover tooltip still did not appear on simulated `buttons=0` moves (likely `idroid_panel` only forwards/flushes `ghostmac_ptr.bin` hover or needs explicit `NSTrackingArea` investigation next).
- **M4.34 (Completed — Non-Modal Catalina Menu Bar Dropdown Popups, Blue Active Highlight, Live `Show Date` Toggle & Native `Spotlight.app` Investigation)**:
  - **Why Apple's native `SystemUIServer` / `[NSStatusBar systemStatusBar]` cannot run directly**:
    - `SystemUIServer.app` `__TEXT` carries `SG_PROTECTED_VERSION_1 (0x8)` (DSMOS-encrypted); calling `[[NSStatusBar systemStatusBar] statusItemWithLength:]` without `SystemUIServer` deadlocked the main runloop and turned the 22px Menu Bar black.
    - Calling AppKit's modal `[menu popUpMenuPositioningItem:atLocation:inView:]` rendered an authentic Catalina dropdown, but HIToolbox `MenuSelectCore` entered a private modal loop that stopped pumping our `kCFRunLoopCommonModes` `CFRunLoopSourceRef` (preventing outside-click/Escape dismissal).
  - **Solution (`libghostmac_backdrop.m` + `libghostmac_scanout.c`)**:
    - Upgraded `GhostMacMenuBarWindow` (`NSStatusWindowLevel = 25`, `opaque = YES`, exact native Menu Bar fill `(251, 252, 251)` eliminating transparent compositing black flash) with Catalina electric blue active highlight (`#1A73F5`, crisp white icon/text) and a **non-modal `GhostMacPopupMenuWindow` (`NSPopUpMenuWindowLevel = 101`)** supporting disabled headers, hairline dividers, checkmarks, hover highlight, instant action execution, menu switching, and outside-click dismissal with zero modal deadlock.
    - Added 4 dynamic dropdown menus: **App Switcher** (live PIDs from `/private/tmp/ghostmac_apps/` + `Switch to Next App` / `Open Files...` / `Open Terminal...`), **Wi-Fi**, **Battery (`100%`)**, and **Clock** (full local date + live `Show Date in Menu Bar` toggle + `Open Date & Time Preferences...`).
    - Upgraded `libghostmac_scanout.c` with highest-`window.level` hit-testing, titlebar drag guard (`hit_lvl == 0 && height >= 40 && width < disp_w - 10`), and top-priority `ghostmac_menubar_handle_click` routing on `LeftMouseDown`.
  - **Native `Spotlight.app` Live Finding**:
    - Verified `/System/Library/CoreServices/Spotlight.app` is unencrypted (`PLAIN_UNENCRYPTED`), launches without crashing, creates `SPSearchField`, and finishes `[Apps query]` in `0.021–0.024s`, yet keeps `visible=0` (`SPAppDelegate` / `LSUIElement` agent; no visible search bar even after calling `-[SPAppDelegate showSearchWindow]`, turning the Menu Bar black while focused). Accordingly, the Menu Bar Spotlight 🔍 icon routes reliably to `GhostMac Files.app`, while `showSearchWindow` remains hooked in `libghostmac_scanout.c` for manual `Spotlight.app` testing.
  - **Verified Live at `3072×1920` (default boot without `--app`, zero crashes, zero `-Wall` warnings)**:
    - Seamless white 22px native Menu Bar with zero black box (`[App Switcher] [Wi-Fi] 100% [Battery] Tue 07:37 [Spotlight 🔍]`).
    - Clicking **Clock** lit `Tue 07:37` in Catalina blue and opened the rounded dropdown (`Tuesday, December 29, 2026`, `Show Date in Menu Bar`, `Open Date & Time Preferences...`).
    - Clicking **`Show Date in Menu Bar`** dismissed the popup cleanly and updated the Menu Bar **live** to **`Dec 29  07:39`**, automatically shifting all left items.
    - Clicking **App Switcher** opened the dynamic running-apps dropdown (`✓ GhostMac Desktop (25)`, `Switch to Next App`, `Open Files...`, `Open Terminal...`), and clicking `(0.50, 0.50)` dismissed it cleanly.
    - Updated `docs/assets/catalina-desktop-dock.png` and added `docs/assets/catalina-menubar-dropdown.png`.
