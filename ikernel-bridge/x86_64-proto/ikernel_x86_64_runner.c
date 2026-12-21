// SPDX-License-Identifier: GPL-3.0-or-later
// GhostMac Phase 4 (M4.1): Minimal x86_64 macOS Mach-O Runner
//
// Runs as a Linux x86_64 ELF under Apple Linux Rosetta 2, FEX-Emu, or qemu-x86_64:
// 1. Parses a real x86_64 macOS Mach-O (or Fat universal binary's x86_64 slice).
// 2. Maps __TEXT / __DATA segments at their Mach-O vmaddr (or slide).
// 3. Rewrites every 2-byte `syscall` (0F 05) in guest __TEXT to 2-byte `ud2` (0F 0B).
// 4. Installs a SIGILL handler that decodes Darwin x86_64 syscalls (0x2000000 BSD,
//    0x1000000 Mach) via x86_64_abi.h and dispatches them on Linux!
// 5. Sets up %gs TLS (macOS pthread TSD) via arch_prctl(ARCH_SET_GS) without touching Linux %fs.

#define _GNU_SOURCE
#include <errno.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/syscall.h>
#include <ucontext.h>
#include <unistd.h>
#include "x86_64_abi.h"

#define ARCH_SET_GS 0x1001
#define MH_MAGIC_64 0xFEEDFACFu
#define FAT_MAGIC   0xCAFEBABEu
#define FAT_CIGAM   0xBEBAFECAu
#define LC_SEGMENT_64 0x19u
#define LC_UNIXTHREAD 0x05u
#define LC_MAIN       0x80000028u

extern void ghostmac_x86_64_enter_guest(uint64_t entry_rip, uint64_t guest_rsp, int argc, char** argv);

static uint32_t bswap32(uint32_t v) {
    return ((v & 0xFFu) << 24) | ((v & 0xFF00u) << 8) | ((v >> 8) & 0xFF00u) | ((v >> 24) & 0xFFu);
}

typedef struct {
    uint32_t magic, cputype, cpusubtype, filetype, ncmds, sizeofcmds, flags, reserved;
} MachHeader64;

typedef struct {
    uint32_t cmd, cmdsize;
} LoadCommand;

typedef struct {
    uint32_t cmd, cmdsize;
    char segname[16];
    uint64_t vmaddr, vmsize, fileoff, filesize;
    uint32_t maxprot, initprot, nsects, flags;
} SegmentCommand64;

static uint64_t g_text_start = 0, g_text_end = 0;

static void dispatch_darwin_x86_64(GhostMacX86_64Regs* r) {
    GhostMacDarwinSyscall sc = ghostmac_decode_x86_64_syscall(r);

    if (sc.syscall_class == DARWIN_SYSCALL_CLASS_UNIX) {
        switch (sc.number) {
            case 1: { // BSD exit(status)
                int code = (int)(sc.args[0] & 0xFF);
                const char msg[] = "[ikernel-x86_64] guest BSD exit() -> clean shutdown\n";
                (void)write(2, msg, sizeof(msg) - 1);
                syscall(SYS_exit_group, code);
                _exit(code);
            }
            case 4: { // BSD write(fd, buf, count)
                ssize_t n = write((int)sc.args[0], (const void*)(uintptr_t)sc.args[1], (size_t)sc.args[2]);
                if (n < 0) ghostmac_apply_x86_64_result(r, (uint64_t)errno, 0, true);
                else       ghostmac_apply_x86_64_result(r, (uint64_t)n, 0, false);
                return;
            }
            case 20: { // BSD getpid()
                ghostmac_apply_x86_64_result(r, (uint64_t)getpid(), 0, false);
                return;
            }
            case 24: { // BSD getuid()
                ghostmac_apply_x86_64_result(r, (uint64_t)getuid(), 0, false);
                return;
            }
            default:
                fprintf(stderr, "[ikernel-x86_64] unhandled BSD syscall %d -> ENOSYS\n", sc.number);
                ghostmac_apply_x86_64_result(r, 78 /* Darwin ENOSYS */, 0, true);
                return;
        }
    } else if (sc.syscall_class == DARWIN_SYSCALL_CLASS_MACH) {
        fprintf(stderr, "[ikernel-x86_64] Mach trap %d (stub -> 0)\n", sc.number);
        ghostmac_apply_x86_64_result(r, 0, 0, false);
        return;
    }

    fprintf(stderr, "[ikernel-x86_64] unknown syscall class=%u num=%d\n", sc.syscall_class, sc.number);
    ghostmac_apply_x86_64_result(r, 78, 0, true);
}

static void sigill_handler(int sig, siginfo_t* si, void* uctx_void) {
    (void)sig; (void)si;
    ucontext_t* uc = (ucontext_t*)uctx_void;
    uint64_t rip = (uint64_t)uc->uc_mcontext.gregs[REG_RIP];

    if (rip >= g_text_start && rip + 2 <= g_text_end) {
        const uint8_t* insn = (const uint8_t*)(uintptr_t)rip;
        if (insn[0] == 0x0F && insn[1] == 0x0B) { // patched Darwin `syscall`
            GhostMacX86_64Regs r = {
                .rax    = (uint64_t)uc->uc_mcontext.gregs[REG_RAX],
                .rdi    = (uint64_t)uc->uc_mcontext.gregs[REG_RDI],
                .rsi    = (uint64_t)uc->uc_mcontext.gregs[REG_RSI],
                .rdx    = (uint64_t)uc->uc_mcontext.gregs[REG_RDX],
                .r10    = (uint64_t)uc->uc_mcontext.gregs[REG_R10],
                .r8     = (uint64_t)uc->uc_mcontext.gregs[REG_R8],
                .r9     = (uint64_t)uc->uc_mcontext.gregs[REG_R9],
                .rsp    = (uint64_t)uc->uc_mcontext.gregs[REG_RSP],
                .rip    = rip,
                .rflags = (uint64_t)uc->uc_mcontext.gregs[REG_EFL],
            };
            dispatch_darwin_x86_64(&r);
            uc->uc_mcontext.gregs[REG_RAX] = (greg_t)r.rax;
            uc->uc_mcontext.gregs[REG_RDX] = (greg_t)r.rdx;
            uc->uc_mcontext.gregs[REG_EFL] = (greg_t)r.rflags;
            uc->uc_mcontext.gregs[REG_RIP] = (greg_t)(rip + 2);
            return;
        }
    }

    fprintf(stderr, "[ikernel-x86_64] FATAL SIGILL at RIP=0x%llx\n", (unsigned long long)rip);
    _exit(132);
}

int main(int argc, char** argv) {
    if (argc < 2) {
        fprintf(stderr, "Usage: %s <x86_64-macho-binary> [args...]\n", argv[0]);
        return 1;
    }

    FILE* f = fopen(argv[1], "rb");
    if (!f) { perror("fopen"); return 1; }
    fseek(f, 0, SEEK_END);
    long sz = ftell(f);
    fseek(f, 0, SEEK_SET);
    uint8_t* data = (uint8_t*)malloc((size_t)sz);
    if (!data || fread(data, 1, (size_t)sz, f) != (size_t)sz) { return 1; }
    fclose(f);

    uint32_t magic = 0;
    memcpy(&magic, data, 4);
    size_t slice_off = 0, slice_size = (size_t)sz;
    if (magic == FAT_CIGAM || magic == FAT_MAGIC) {
        uint32_t nfat = 0;
        memcpy(&nfat, data + 4, 4);
        if (magic == FAT_CIGAM) nfat = bswap32(nfat);
        for (uint32_t i = 0; i < nfat; ++i) {
            uint32_t cpu, off, ssz;
            memcpy(&cpu, data + 8 + i * 20, 4);
            memcpy(&off, data + 8 + i * 20 + 8, 4);
            memcpy(&ssz, data + 8 + i * 20 + 12, 4);
            if (magic == FAT_CIGAM) { cpu = bswap32(cpu); off = bswap32(off); ssz = bswap32(ssz); }
            if (cpu == MACHO_CPU_TYPE_X86_64) { slice_off = off; slice_size = ssz; break; }
        }
    }

    MachHeader64 hdr;
    memcpy(&hdr, data + slice_off, sizeof(hdr));
    if (hdr.magic != MH_MAGIC_64 || hdr.cputype != MACHO_CPU_TYPE_X86_64) {
        fprintf(stderr, "[ikernel-x86_64] Not an x86_64 Mach-O binary\n");
        return 1;
    }

    // Reserve a clean 64 MiB guest address window for PIE/non-PIE mapping
    uint64_t base_vm = 0x100000000ULL;
    uint64_t entry_rip = 0;
    size_t patched_sites = 0;

    size_t pos = slice_off + sizeof(MachHeader64);
    for (uint32_t i = 0; i < hdr.ncmds; ++i) {
        LoadCommand lc;
        memcpy(&lc, data + pos, sizeof(lc));
        if (lc.cmd == LC_SEGMENT_64 && lc.cmdsize >= sizeof(SegmentCommand64)) {
            SegmentCommand64 seg;
            memcpy(&seg, data + pos, sizeof(seg));
            if (seg.vmsize > 0 && strncmp(seg.segname, "__PAGEZERO", 10) != 0) {
                if (strncmp(seg.segname, "__TEXT", 6) == 0) base_vm = seg.vmaddr;
                void* m = mmap((void*)(uintptr_t)seg.vmaddr, (size_t)seg.vmsize,
                               PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS | MAP_FIXED, -1, 0);
                if (m == MAP_FAILED) { perror("mmap segment"); return 1; }
                if (seg.filesize > 0 && seg.fileoff + seg.filesize <= slice_size) {
                    memcpy(m, data + slice_off + seg.fileoff, (size_t)seg.filesize);
                }
                if (strncmp(seg.segname, "__TEXT", 6) == 0) {
                    uint8_t* p = (uint8_t*)m;
                    g_text_start = seg.vmaddr;
                    g_text_end = seg.vmaddr + seg.filesize;
                    for (uint64_t k = 0; k + 1 < seg.filesize; ++k) {
                        if (p[k] == 0x0F && p[k + 1] == 0x05) {
                            p[k] = 0x0F;
                            p[k + 1] = 0x0B; // ud2 -> SIGILL trap
                            ++patched_sites;
                        }
                    }
                    mprotect(m, (size_t)seg.vmsize, PROT_READ | PROT_EXEC);
                }
            }
        } else if (lc.cmd == LC_MAIN && lc.cmdsize >= 16) {
            uint64_t entryoff = 0;
            memcpy(&entryoff, data + pos + 8, 8);
            entry_rip = base_vm + entryoff;
        } else if (lc.cmd == LC_UNIXTHREAD && lc.cmdsize >= 16 + 17 * 8) {
            // x86_THREAD_STATE64: rip is register index 16 (offset 16 + 16*8 = 144)
            memcpy(&entry_rip, data + pos + 16 + 16 * 8, 8);
        }
        pos += lc.cmdsize;
    }

    if (!entry_rip) {
        fprintf(stderr, "[ikernel-x86_64] No LC_MAIN or LC_UNIXTHREAD entry found\n");
        return 1;
    }

    // Set up macOS %gs TSD page (leaving Linux %fs untouched)
    void* tsd_page = mmap(NULL, 4096, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    if (tsd_page != MAP_FAILED) {
        (void)syscall(SYS_arch_prctl, ARCH_SET_GS, tsd_page);
    }

    // Install SIGILL handler for patched Darwin x86_64 syscalls
    struct sigaction sa;
    memset(&sa, 0, sizeof(sa));
    sa.sa_sigaction = sigill_handler;
    sa.sa_flags = SA_SIGINFO;
    if (sigaction(SIGILL, &sa, NULL) != 0) { perror("sigaction"); return 1; }

    // Allocate 2 MiB guest stack
    size_t stack_sz = 2 * 1024 * 1024;
    void* stack = mmap(NULL, stack_sz, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    uint64_t guest_rsp = ((uint64_t)(uintptr_t)stack + stack_sz - 128) & ~0xFULL;

    fprintf(stderr, "[ikernel-x86_64] Loaded %s: entry=0x%llx, patched %zu syscall(0F 05) sites -> entering guest...\n",
            argv[1], (unsigned long long)entry_rip, patched_sites);

    ghostmac_x86_64_enter_guest(entry_rip, guest_rsp, argc - 1, argv + 1);
    return 0;
}
