// SPDX-License-Identifier: GPL-3.0-or-later
// GhostMac Phase 4 (M4.2): x86_64 macOS Mach-O + dyld Dynamic Linker Runner
//
// Runs as a Linux x86_64 ELF under Apple Linux Rosetta 2, FEX-Emu, or qemu-x86_64:
// - Supports both static x86_64 Mach-O binaries AND dynamically linked Mach-O binaries
//   with LC_LOAD_DYLINKER (/usr/lib/dyld).
// - Tracks multiple executable __TEXT regions (main binary + dyld) and rewrites every
//   2-byte `syscall` (0F 05) -> 2-byte `ud2` (0F 0B) for exact SIGILL interception.
// - Builds the Darwin x86_64 initial stack layout ([mh, argc, argv, 0, envp, 0, apple, 0]).
// - Dispatches core Darwin x86_64 BSD syscalls & Mach traps needed for dyld bootstrap.

#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <ucontext.h>
#include <unistd.h>
#include "x86_64_abi.h"
#include "dyld_cache_x86_64.h"

#define ARCH_SET_GS   0x1001
#define MH_MAGIC_64   0xFEEDFACFu
#define FAT_MAGIC     0xCAFEBABEu
#define FAT_CIGAM     0xBEBAFECAu
#define LC_SEGMENT_64 0x19u
#define LC_UNIXTHREAD 0x05u
#define LC_LOAD_DYLINKER 0x0Eu
#define LC_MAIN       0x80000028u

extern void ghostmac_x86_64_enter_guest(uint64_t entry_rip, uint64_t guest_rsp, int argc, char** argv);

static uint32_t bswap32(uint32_t v) {
    return ((v & 0xFFu) << 24) | ((v & 0xFF00u) << 8) | ((v >> 8) & 0xFF00u) | ((v >> 24) & 0xFFu);
}

typedef struct {
    uint32_t magic, cputype, cpusubtype, filetype, ncmds, sizeofcmds, flags, reserved;
} MachHeader64;

typedef struct { uint32_t cmd, cmdsize; } LoadCommand;

typedef struct {
    uint32_t cmd, cmdsize;
    char segname[16];
    uint64_t vmaddr, vmsize, fileoff, filesize;
    uint32_t maxprot, initprot, nsects, flags;
} SegmentCommand64;

typedef struct {
    uint64_t start;
    uint64_t end;
} ExecRange;

#define MAX_EXEC_RANGES 32
static ExecRange g_exec_ranges[MAX_EXEC_RANGES];
static size_t g_exec_count = 0;
static const char* g_root_prefix = "";
static int g_trace = 0;
static uint64_t g_shared_cache_base = 0;

static void add_exec_range(uint64_t start, uint64_t end) {
    if (g_exec_count < MAX_EXEC_RANGES) {
        g_exec_ranges[g_exec_count].start = start;
        g_exec_ranges[g_exec_count].end = end;
        ++g_exec_count;
    }
}

static int in_exec_range(uint64_t rip) {
    for (size_t i = 0; i < g_exec_count; ++i) {
        if (rip >= g_exec_ranges[i].start && rip + 2 <= g_exec_ranges[i].end) return 1;
    }
    return 0;
}

static void log_str(const char* s) {
    (void)write(2, s, strlen(s));
}

static void log_num(const char* prefix, int64_t v) {
    char buf[96];
    size_t i = 0;
    while (prefix[i] && i < 64) { buf[i] = prefix[i]; ++i; }
    if (v < 0) { buf[i++] = '-'; v = -v; }
    char tmp[24];
    int n = 0;
    do { tmp[n++] = (char)('0' + (v % 10)); v /= 10; } while (v > 0);
    while (n > 0) buf[i++] = tmp[--n];
    buf[i++] = '\n';
    (void)write(2, buf, i);
}

static void resolve_guest_path(const char* guest, char* out, size_t cap) {
    if (g_root_prefix[0] && guest[0] == '/') {
        snprintf(out, cap, "%s%s", g_root_prefix, guest);
    } else {
        snprintf(out, cap, "%s", guest);
    }
}

static void dispatch_darwin_x86_64(GhostMacX86_64Regs* r) {
    GhostMacDarwinSyscall sc = ghostmac_decode_x86_64_syscall(r);

    if (sc.syscall_class == DARWIN_SYSCALL_CLASS_UNIX) {
        if (g_trace) log_num("[ikernel-x86_64] BSD #", sc.number);
        switch (sc.number) {
            case 1: { // exit
                int code = (int)(sc.args[0] & 0xFF);
                log_str("[ikernel-x86_64] guest BSD exit() -> clean shutdown\n");
                syscall(SYS_exit_group, code);
                _exit(code);
            }
            case 3: { // read
                ssize_t n = read((int)sc.args[0], (void*)(uintptr_t)sc.args[1], (size_t)sc.args[2]);
                if (n < 0) ghostmac_apply_x86_64_result(r, (uint64_t)errno, 0, true);
                else       ghostmac_apply_x86_64_result(r, (uint64_t)n, 0, false);
                return;
            }
            case 4: { // write
                ssize_t n = write((int)sc.args[0], (const void*)(uintptr_t)sc.args[1], (size_t)sc.args[2]);
                if (n < 0) ghostmac_apply_x86_64_result(r, (uint64_t)errno, 0, true);
                else       ghostmac_apply_x86_64_result(r, (uint64_t)n, 0, false);
                return;
            }
            case 5: { // open
                char hp[512];
                resolve_guest_path((const char*)(uintptr_t)sc.args[0], hp, sizeof(hp));
                int fd = open(hp, (int)sc.args[1] & 3, (mode_t)sc.args[2]);
                if (fd < 0) ghostmac_apply_x86_64_result(r, (uint64_t)errno, 0, true);
                else        ghostmac_apply_x86_64_result(r, (uint64_t)fd, 0, false);
                return;
            }
            case 6: { // close
                int rc = close((int)sc.args[0]);
                ghostmac_apply_x86_64_result(r, rc < 0 ? (uint64_t)errno : 0, 0, rc < 0);
                return;
            }
            case 20: // getpid
                ghostmac_apply_x86_64_result(r, (uint64_t)getpid(), 0, false);
                return;
            case 24: // getuid
                ghostmac_apply_x86_64_result(r, (uint64_t)getuid(), 0, false);
                return;
            case 25: // geteuid
                ghostmac_apply_x86_64_result(r, (uint64_t)geteuid(), 0, false);
                return;
            case 43: // getegid
                ghostmac_apply_x86_64_result(r, (uint64_t)getegid(), 0, false);
                return;
            case 47: // getgid
                ghostmac_apply_x86_64_result(r, (uint64_t)getgid(), 0, false);
                return;
            case 74: { // mprotect
                int rc = mprotect((void*)(uintptr_t)sc.args[0], (size_t)sc.args[1], (int)sc.args[2]);
                ghostmac_apply_x86_64_result(r, rc < 0 ? (uint64_t)errno : 0, 0, rc < 0);
                return;
            }
            case 92: // fcntl (minimal stub)
                ghostmac_apply_x86_64_result(r, 0, 0, false);
                return;
            case 153: { // pread
                ssize_t n = pread((int)sc.args[0], (void*)(uintptr_t)sc.args[1], (size_t)sc.args[2], (off_t)sc.args[3]);
                if (n < 0) ghostmac_apply_x86_64_result(r, (uint64_t)errno, 0, true);
                else       ghostmac_apply_x86_64_result(r, (uint64_t)n, 0, false);
                return;
            }
            case 169: // csops -> CS_VALID (0x1)
                if (sc.args[2] && sc.args[3] >= 4) *(uint32_t*)(uintptr_t)sc.args[2] = 0x1u;
                ghostmac_apply_x86_64_result(r, 0, 0, false);
                return;
            case 197: { // mmap (auto-patch PROT_EXEC mappings for Darwin `syscall` 0F 05)
                int req_prot = (int)sc.args[2];
                int is_exec = (req_prot & PROT_EXEC) != 0;
                int map_flags = ((int)sc.args[3] & 0x1000 ? MAP_ANONYMOUS : 0) | MAP_PRIVATE;
                if ((int)sc.args[3] & 0x10) map_flags |= MAP_FIXED;
                void* p = mmap((void*)(uintptr_t)sc.args[0], (size_t)sc.args[1],
                               is_exec ? (PROT_READ | PROT_WRITE) : req_prot,
                               map_flags, (int)sc.args[4], (off_t)sc.args[5]);
                if (p == MAP_FAILED) {
                    ghostmac_apply_x86_64_result(r, (uint64_t)errno, 0, true);
                } else {
                    if (is_exec && sc.args[1] >= 2) {
                        uint8_t* b = (uint8_t*)p;
                        add_exec_range((uint64_t)(uintptr_t)p, (uint64_t)(uintptr_t)p + sc.args[1]);
                        for (size_t k = 0; k + 1 < (size_t)sc.args[1]; ++k) {
                            if (b[k] == 0x0F && b[k + 1] == 0x05) { b[k] = 0x0F; b[k + 1] = 0x0B; }
                        }
                        mprotect(p, (size_t)sc.args[1], req_prot);
                    }
                    ghostmac_apply_x86_64_result(r, (uint64_t)(uintptr_t)p, 0, false);
                }
                return;
            }
            case 202: { // sysctl(name, namelen, oldp, oldlenp, newp, newlen)
                const int32_t* mib = (const int32_t*)(uintptr_t)sc.args[0];
                uint32_t namelen = (uint32_t)sc.args[1];
                void* oldp = (void*)(uintptr_t)sc.args[2];
                size_t* oldlenp = (size_t*)(uintptr_t)sc.args[3];
                if (mib && namelen >= 2 && oldlenp) {
                    if (mib[0] == 6 && mib[1] == 1) { // CTL_HW, HW_MACHINE -> "x86_64"
                        const char* s = "x86_64";
                        size_t len = 7;
                        if (oldp && *oldlenp >= len) memcpy(oldp, s, len);
                        *oldlenp = len;
                        ghostmac_apply_x86_64_result(r, 0, 0, false);
                        return;
                    } else if (mib[0] == 6 && mib[1] == 7) { // CTL_HW, HW_PAGESIZE -> 4096
                        uint32_t ps = 4096;
                        if (oldp && *oldlenp >= 4) memcpy(oldp, &ps, 4);
                        *oldlenp = 4;
                        ghostmac_apply_x86_64_result(r, 0, 0, false);
                        return;
                    } else if (mib[0] == 1 && mib[1] == 2) { // CTL_KERN, KERN_OSRELEASE -> "19.6.0" (Catalina 10.15.7)
                        const char* s = "19.6.0";
                        size_t len = 7;
                        if (oldp && *oldlenp >= len) memcpy(oldp, s, len);
                        *oldlenp = len;
                        ghostmac_apply_x86_64_result(r, 0, 0, false);
                        return;
                    }
                }
                ghostmac_apply_x86_64_result(r, 2 /* ENOENT */, 0, true);
                return;
            }
            case 294: { // shared_region_check_np(uint64_t *start_address)
                if (g_shared_cache_base && sc.args[0]) {
                    *(uint64_t*)(uintptr_t)sc.args[0] = g_shared_cache_base;
                    ghostmac_apply_x86_64_result(r, 0, 0, false);
                } else {
                    ghostmac_apply_x86_64_result(r, 22 /* EINVAL */, 0, true);
                }
                return;
            }
            case 327: // issetugid -> 0
                ghostmac_apply_x86_64_result(r, 0, 0, false);
                return;
            case 338: // stat64(path, buf)
            case 340: { // lstat64(path, buf)
                char hp[512];
                resolve_guest_path((const char*)(uintptr_t)sc.args[0], hp, sizeof(hp));
                struct stat st;
                int rc = (sc.number == 340) ? lstat(hp, &st) : stat(hp, &st);
                if (rc < 0) ghostmac_apply_x86_64_result(r, (uint64_t)errno, 0, true);
                else {
                    linux_stat_to_darwin_stat64(&st, (DarwinStat64*)(uintptr_t)sc.args[1]);
                    ghostmac_apply_x86_64_result(r, 0, 0, false);
                }
                return;
            }
            case 339: { // fstat64(fd, buf)
                struct stat st;
                int rc = fstat((int)sc.args[0], &st);
                if (rc < 0) ghostmac_apply_x86_64_result(r, (uint64_t)errno, 0, true);
                else {
                    linux_stat_to_darwin_stat64(&st, (DarwinStat64*)(uintptr_t)sc.args[1]);
                    ghostmac_apply_x86_64_result(r, 0, 0, false);
                }
                return;
            }
            case 366: // bsdthread_register
                ghostmac_apply_x86_64_result(r, 0x40000000ULL, 0, false);
                return;
            case 372: // thread_selfid
                ghostmac_apply_x86_64_result(r, (uint64_t)syscall(SYS_gettid), 0, false);
                return;
            case 381: // __mac_syscall (sandbox check -> allow)
                ghostmac_apply_x86_64_result(r, 0, 0, false);
                return;
            case 427: // fsgetpath -> ENOENT (fallback to executable_path)
                ghostmac_apply_x86_64_result(r, 2 /* ENOENT */, 0, true);
                return;
            case 483: // csr_check -> 0 (SIP disabled / allowed)
                ghostmac_apply_x86_64_result(r, 0, 0, false);
                return;
            case 500: { // getentropy(buf, size)
                ssize_t n = syscall(SYS_getrandom, (void*)(uintptr_t)sc.args[0], (size_t)sc.args[1], 0);
                ghostmac_apply_x86_64_result(r, n < 0 ? (uint64_t)errno : 0, 0, n < 0);
                return;
            }
            case 520: // terminate_with_payload
            case 521: // abort_with_payload
                log_str("[ikernel-x86_64] guest abort_with_payload -> exiting(134)\n");
                syscall(SYS_exit_group, 134);
                _exit(134);
            default:
                ghostmac_apply_x86_64_result(r, 78 /* Darwin ENOSYS */, 0, true);
                return;
        }
    } else if (sc.syscall_class == DARWIN_SYSCALL_CLASS_MACH) {
        if (g_trace) log_num("[ikernel-x86_64] Mach #", sc.number);
        switch (sc.number) {
            case 14: { // _kernelrpc_mach_vm_allocate_trap(target, addr_ptr, size, flags)
                uint64_t* addr_ptr = (uint64_t*)(uintptr_t)sc.args[1];
                size_t sz = (size_t)sc.args[2];
                void* p = mmap(NULL, sz ? sz : 4096, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
                if (p == MAP_FAILED) {
                    ghostmac_apply_x86_64_result(r, 3 /* KERN_NO_SPACE */, 0, false);
                } else {
                    if (addr_ptr) *addr_ptr = (uint64_t)(uintptr_t)p;
                    ghostmac_apply_x86_64_result(r, 0 /* KERN_SUCCESS */, 0, false);
                }
                return;
            }
            case 26: ghostmac_apply_x86_64_result(r, 0x103, 0, false); return; // mach_reply_port
            case 27: ghostmac_apply_x86_64_result(r, 0x203, 0, false); return; // thread_self_trap
            case 28: ghostmac_apply_x86_64_result(r, 0x303, 0, false); return; // task_self_trap
            case 29: ghostmac_apply_x86_64_result(r, 0x403, 0, false); return; // host_self_trap
            case 31: { // mach_msg_trap(msg, option, send_size, rcv_size, ...)
                uint8_t* msg = (uint8_t*)(uintptr_t)sc.args[0];
                if (msg) {
                    uint32_t msgh_id = *(uint32_t*)(msg + 20);
                    if (msgh_id == 200) { // host_info (HOST_BASIC_INFO)
                        *(uint32_t*)(msg + 20) = 300;   // reply msgh_id
                        *(uint32_t*)(msg + 32) = 0;     // RetCode = KERN_SUCCESS
                        *(uint32_t*)(msg + 36) = 12;    // host_info_outCnt (12 int32s)
                        uint32_t* info = (uint32_t*)(msg + 40);
                        memset(info, 0, 48);
                        info[0] = 6;                    // max_cpus
                        info[1] = 6;                    // avail_cpus
                        info[2] = 0x80000000u;          // memory_size (2 GiB clamped u32)
                        info[3] = MACHO_CPU_TYPE_X86_64;// cpu_type = CPU_TYPE_X86_64
                        info[4] = 8;                    // cpu_subtype = CPU_SUBTYPE_X86_64_H
                        info[5] = 6;                    // cpu_threadtype / physical_cpu
                        info[6] = 6;                    // physical_cpu_max
                        info[7] = 6;                    // logical_cpu
                        info[8] = 6;                    // logical_cpu_max
                    } else {
                        *(uint32_t*)(msg + 20) = msgh_id + 100;
                        *(uint32_t*)(msg + 32) = 0;
                    }
                }
                ghostmac_apply_x86_64_result(r, 0, 0, false);
                return;
            }
            default: ghostmac_apply_x86_64_result(r, 0, 0, false); return;
        }
    }
    ghostmac_apply_x86_64_result(r, 78, 0, true);
}

static void sigsegv_handler(int sig, siginfo_t* si, void* uctx_void) {
    (void)sig;
    ucontext_t* uc = (ucontext_t*)uctx_void;
    char buf[160];
    int n = snprintf(buf, sizeof(buf),
                     "[ikernel-x86_64] SIGSEGV at RIP=0x%llx fault_addr=0x%llx RSP=0x%llx\n",
                     (unsigned long long)uc->uc_mcontext.gregs[REG_RIP],
                     (unsigned long long)(uintptr_t)si->si_addr,
                     (unsigned long long)uc->uc_mcontext.gregs[REG_RSP]);
    if (n > 0) (void)write(2, buf, (size_t)n);
    syscall(SYS_exit_group, 139);
    _exit(139);
}

__attribute__((force_align_arg_pointer))
static void sigill_handler(int sig, siginfo_t* si, void* uctx_void) {
    (void)sig; (void)si;
    ucontext_t* uc = (ucontext_t*)uctx_void;
    uint64_t rip = (uint64_t)uc->uc_mcontext.gregs[REG_RIP];

    if (in_exec_range(rip)) {
        const uint8_t* insn = (const uint8_t*)(uintptr_t)rip;
        if (insn[0] == 0x0F && insn[1] == 0x0B) {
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
    log_str("[ikernel-x86_64] FATAL SIGILL outside patched syscall site\n");
    syscall(SYS_exit_group, 132);
    _exit(132);
}

typedef struct {
    uint64_t mh_addr;
    uint64_t entry_rip;
    size_t patched_sites;
    char dylinker[256];
} LoadedMachO;

static int load_macho_image(const char* path, uint64_t slide, LoadedMachO* out) {
    memset(out, 0, sizeof(*out));
    FILE* f = fopen(path, "rb");
    if (!f) { perror(path); return -1; }
    fseek(f, 0, SEEK_END);
    long sz = ftell(f);
    fseek(f, 0, SEEK_SET);
    uint8_t* data = (uint8_t*)malloc((size_t)sz);
    if (!data || fread(data, 1, (size_t)sz, f) != (size_t)sz) { fclose(f); free(data); return -1; }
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
        free(data);
        return -1;
    }

    size_t pos = slice_off + sizeof(MachHeader64);
    for (uint32_t i = 0; i < hdr.ncmds; ++i) {
        LoadCommand lc;
        memcpy(&lc, data + pos, sizeof(lc));
        if (lc.cmd == LC_SEGMENT_64 && lc.cmdsize >= sizeof(SegmentCommand64)) {
            SegmentCommand64 seg;
            memcpy(&seg, data + pos, sizeof(seg));
            if (seg.vmsize > 0 && strncmp(seg.segname, "__PAGEZERO", 10) != 0) {
                uint64_t addr = seg.vmaddr + slide;
                if (strncmp(seg.segname, "__TEXT", 6) == 0) out->mh_addr = addr;
                void* m = mmap((void*)(uintptr_t)addr, (size_t)seg.vmsize,
                               PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS | MAP_FIXED, -1, 0);
                if (m == MAP_FAILED) { perror("mmap seg"); free(data); return -1; }
                if (seg.filesize > 0 && seg.fileoff + seg.filesize <= slice_size) {
                    memcpy(m, data + slice_off + seg.fileoff, (size_t)seg.filesize);
                }
                if (strncmp(seg.segname, "__TEXT", 6) == 0) {
                    uint8_t* p = (uint8_t*)m;
                    add_exec_range(addr, addr + seg.filesize);
                    for (uint64_t k = 0; k + 1 < seg.filesize; ++k) {
                        if (p[k] == 0x0F && p[k + 1] == 0x05) {
                            p[k] = 0x0F;
                            p[k + 1] = 0x0B;
                            ++out->patched_sites;
                        }
                    }
                    mprotect(m, (size_t)seg.vmsize, PROT_READ | PROT_EXEC);
                }
            }
        } else if (lc.cmd == LC_MAIN && lc.cmdsize >= 16) {
            uint64_t entryoff = 0;
            memcpy(&entryoff, data + pos + 8, 8);
            out->entry_rip = out->mh_addr + entryoff;
        } else if (lc.cmd == LC_UNIXTHREAD && lc.cmdsize >= 16 + 17 * 8) {
            uint64_t rip = 0;
            memcpy(&rip, data + pos + 16 + 16 * 8, 8);
            out->entry_rip = rip + slide;
        } else if (lc.cmd == LC_LOAD_DYLINKER && lc.cmdsize > 12) {
            uint32_t name_off = 0;
            memcpy(&name_off, data + pos + 8, 4);
            if (name_off < lc.cmdsize) {
                size_t len = lc.cmdsize - name_off;
                if (len >= sizeof(out->dylinker)) len = sizeof(out->dylinker) - 1;
                memcpy(out->dylinker, data + pos + name_off, len);
                out->dylinker[len] = 0;
            }
        }
        pos += lc.cmdsize;
    }
    free(data);
    return 0;
}

int main(int argc, char** argv) {
    int argi = 1;
    while (argi < argc && argv[argi][0] == '-') {
        if (strcmp(argv[argi], "--root") == 0 && argi + 1 < argc) {
            g_root_prefix = argv[argi + 1]; argi += 2;
        } else if (strcmp(argv[argi], "--trace") == 0) {
            g_trace = 1; argi += 1;
        } else {
            break;
        }
    }
    if (argi >= argc) {
        fprintf(stderr, "Usage: %s [--root <macos-root>] [--trace] <x86_64-macho> [args...]\n", argv[0]);
        return 1;
    }

    LoadedMachO main_img;
    if (load_macho_image(argv[argi], 0, &main_img) != 0) {
        fprintf(stderr, "[ikernel-x86_64] Failed to load %s\n", argv[argi]);
        return 1;
    }

    uint64_t entry_rip = main_img.entry_rip;
    int using_dyld = 0;
    if (main_img.dylinker[0]) {
        // Attempt to pre-map macOS 10.13-10.15 dyld_shared_cache_x86_64(h) if present in --root
        if (g_root_prefix[0]) {
            char cache_path[512];
            snprintf(cache_path, sizeof(cache_path), "%s/System/Library/dyld/dyld_shared_cache_x86_64h", g_root_prefix);
            if (map_dyld_shared_cache_x86_64(cache_path, &g_shared_cache_base, add_exec_range) != 0) {
                snprintf(cache_path, sizeof(cache_path), "%s/System/Library/dyld/dyld_shared_cache_x86_64", g_root_prefix);
                (void)map_dyld_shared_cache_x86_64(cache_path, &g_shared_cache_base, add_exec_range);
            }
        }
        char dyld_host[512];
        resolve_guest_path(main_img.dylinker, dyld_host, sizeof(dyld_host));
        LoadedMachO dyld_img;
        if (load_macho_image(dyld_host, 0x200000000ULL, &dyld_img) == 0 && dyld_img.entry_rip) {
            fprintf(stderr, "[ikernel-x86_64] Loaded dyld %s @0x%llx (entry=0x%llx, %zu patched syscalls)\n",
                    dyld_host, (unsigned long long)dyld_img.mh_addr,
                    (unsigned long long)dyld_img.entry_rip, dyld_img.patched_sites);
            entry_rip = dyld_img.entry_rip;
            using_dyld = 1;
        }
    }

    // Map Darwin x86_64 commpage at 0x00007FFFFFE00000 (_COMM_PAGE64_BASE_ADDRESS)
    void* commpage = mmap((void*)0x00007FFFFFE00000ULL, 4096, PROT_READ | PROT_WRITE,
                          MAP_PRIVATE | MAP_ANONYMOUS | MAP_FIXED, -1, 0);
    if (commpage != MAP_FAILED) {
        uint8_t* cp = (uint8_t*)commpage;
        *(uint16_t*)(cp + 0x1E) = 13;        // _COMM_PAGE_VERSION
        *(uint8_t*)(cp + 0x22)  = 6;         // _COMM_PAGE_NCPUS
        *(uint32_t*)(cp + 0x20) = 0x0000201F; // _COMM_PAGE_CPU_CAPABILITIES (SSE..SSE4.2)
        *(uint64_t*)(cp + 0x10) = 0x0000201F; // _COMM_PAGE_CPU_CAPABILITIES64
        *(uint8_t*)(cp + 0x35)  = 6;         // _COMM_PAGE_PHYSICAL_CPUS
        *(uint8_t*)(cp + 0x36)  = 6;         // _COMM_PAGE_LOGICAL_CPUS
        *(uint64_t*)(cp + 0x38) = 8ULL << 30; // _COMM_PAGE_MEMORY_SIZE (8 GB)
        // _COMM_PAGE_NEWTIMEOFDAY_DATA / _COMM_PAGE_NT_* at 0x50..0x6F (used by _mach_absolute_time)
        *(uint64_t*)(cp + 0x50) = 0;           // nt_tsc_base
        *(uint32_t*)(cp + 0x58) = 0x10000000u; // nt_scale
        *(uint32_t*)(cp + 0x5C) = 0;           // nt_shift
        *(uint64_t*)(cp + 0x60) = 1;           // nt_ns_base
        *(uint32_t*)(cp + 0x68) = 1;           // nt_generation (nonzero unlocks _mach_absolute_time)
        *(uint8_t*)(cp + 0xC0)  = 12;          // _COMM_PAGE_USER_PAGE_SHIFT_64 (4 KiB)
        *(uint8_t*)(cp + 0xC1)  = 12;          // _COMM_PAGE_KERNEL_PAGE_SHIFT_64
        mprotect(commpage, 4096, PROT_READ);
    }

    void* tsd_page = mmap(NULL, 4096, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    if (tsd_page != MAP_FAILED) (void)syscall(SYS_arch_prctl, ARCH_SET_GS, tsd_page);

    // Install dedicated 64 KiB altstack so SIGILL handler always has 16-byte aligned RSP
    static uint8_t alt_stack_mem[65536] __attribute__((aligned(16)));
    stack_t ss;
    ss.ss_sp = alt_stack_mem;
    ss.ss_size = sizeof(alt_stack_mem);
    ss.ss_flags = 0;
    (void)sigaltstack(&ss, NULL);

    struct sigaction sa;
    memset(&sa, 0, sizeof(sa));
    sa.sa_sigaction = sigill_handler;
    sa.sa_flags = SA_SIGINFO | SA_ONSTACK;
    if (sigaction(SIGILL, &sa, NULL) != 0) { perror("sigaction"); return 1; }

    struct sigaction sa_segv;
    memset(&sa_segv, 0, sizeof(sa_segv));
    sa_segv.sa_sigaction = sigsegv_handler;
    sa_segv.sa_flags = SA_SIGINFO | SA_ONSTACK;
    (void)sigaction(SIGSEGV, &sa_segv, NULL);

    size_t stack_sz = 2 * 1024 * 1024;
    void* stack = mmap(NULL, stack_sz, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    uint64_t* sp = (uint64_t*)(((uint64_t)(uintptr_t)stack + stack_sz - 256) & ~0xFULL);

    int guest_argc = argc - argi;
    if (using_dyld) {
        // Darwin x86_64 dyld initial stack: [mh_addr, argc, argv..., NULL, envp..., NULL, apple..., NULL]
        static char exec_path_kv[544];
        snprintf(exec_path_kv, sizeof(exec_path_kv), "executable_path=%s", argv[argi]);
        int k = 0;
        sp[k++] = main_img.mh_addr;
        sp[k++] = (uint64_t)guest_argc;
        for (int a = 0; a < guest_argc; ++a) sp[k++] = (uint64_t)(uintptr_t)argv[argi + a];
        sp[k++] = 0; // end argv
        sp[k++] = 0; // end envp
        sp[k++] = (uint64_t)(uintptr_t)exec_path_kv;
        sp[k++] = 0; // end apple
    }

    fprintf(stderr, "[ikernel-x86_64] Loaded %s: entry=0x%llx, patched %zu syscall(0F 05) sites (dyld=%d) -> entering guest...\n",
            argv[argi], (unsigned long long)entry_rip, main_img.patched_sites, using_dyld);

    ghostmac_x86_64_enter_guest(entry_rip, (uint64_t)(uintptr_t)sp, guest_argc, argv + argi);
    return 0;
}
