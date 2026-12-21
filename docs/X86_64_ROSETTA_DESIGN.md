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
- **M4.2 (In Progress — Real Apple x86_64 `dyld` Loaded + Commpage + `dyld_shared_cache_x86_64` Loader)**:
  - Implemented `dyld_cache_x86_64.h` (`dyld_shared_cache_x86_64(h)` mapper with automatic `0F 05 -> 0F 0B` patching, Darwin x86_64 `struct stat64` translator) and Darwin x86_64 `commpage` mapping at `0x00007FFFFFE00000` (`_COMM_PAGE_VERSION`, `_COMM_PAGE_CPU_CAPABILITIES64`, `_COMM_PAGE_USER_PAGE_SHIFT_64 = 12`).
  - **Verified Live**: Loaded Apple's real x86_64 `/usr/lib/dyld` (`@0x200000000`, 169 patched `syscall` sites) + `/bin/echo`, mapped Darwin x86_64 `commpage` (`0x00007FFFFFE00000` including `_COMM_PAGE_NT_GENERATION` for `_mach_absolute_time`), added `SA_ONSTACK` + `force_align_arg_pointer`, and observed real live Darwin x86_64 syscalls from `dyld` (`Mach #28 task_self_trap`, `Mach #26 mach_reply_port`, `BSD #372 thread_selfid`, `Mach #14 mach_vm_allocate_trap`, `BSD #500 getentropy`, `BSD #5 open`, `BSD #20 getpid`, `BSD #4 write`: `dyld[7622]: dyld calling abort()`).
  - Next: mount a Catalina/Mojave `dyld_shared_cache_x86_64h` rootfs to complete full dynamic `/bin/echo` and `/bin/zsh` execution.
- **M4.3 — OpenGL → Metal Bridge & `WindowServer`**:
  - Wire legacy macOS OpenGL (`CGL` / `OpenGL.framework`) through Zink/ANGLE → `reims-vgpu` → Apple Silicon Metal so pre-Big Sur `WindowServer` and 10.14/10.15 GUI apps run hardware-accelerated.
