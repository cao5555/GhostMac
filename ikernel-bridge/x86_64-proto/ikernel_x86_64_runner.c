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
#include <sys/time.h>
#include <sys/uio.h>
#include <sys/wait.h>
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

#define MAX_EXEC_RANGES 512
static ExecRange g_exec_ranges[MAX_EXEC_RANGES];
static size_t g_exec_count = 0;
static const char* g_root_prefix = "";
static int g_trace = 0;
static uint64_t g_shared_cache_base = 0;
static uint64_t g_stack_top = 0;
static char g_self_exe[512] = "";
extern char** environ;

typedef struct {
    char sectname[16];
    char segname[16];
    uint64_t addr, size;
    uint32_t offset, align, reloff, nreloc, flags, r1, r2, r3;
} Section64;

static void add_exec_range(uint64_t start, uint64_t end);

static size_t patch_macho_text_syscalls(uint8_t* base, size_t map_len) {
    size_t count = 0;
    if (map_len < sizeof(MachHeader64) || *(uint32_t*)base != MH_MAGIC_64) return 0;
    const MachHeader64* hdr = (const MachHeader64*)base;
    size_t pos = sizeof(MachHeader64);
    for (uint32_t i = 0; i < hdr->ncmds && pos + sizeof(LoadCommand) <= map_len; ++i) {
        const LoadCommand* lc = (const LoadCommand*)(base + pos);
        if (lc->cmdsize < sizeof(LoadCommand) || pos + lc->cmdsize > map_len) break;
        if (lc->cmd == LC_SEGMENT_64 && lc->cmdsize >= sizeof(SegmentCommand64)) {
            const SegmentCommand64* seg = (const SegmentCommand64*)(base + pos);
            if (strncmp(seg->segname, "__TEXT", 6) == 0) {
                const Section64* sects = (const Section64*)(base + pos + sizeof(SegmentCommand64));
                for (uint32_t s = 0; s < seg->nsects; ++s) {
                    if (pos + sizeof(SegmentCommand64) + (s + 1) * sizeof(Section64) > map_len) break;
                    // Only patch pure-instruction sections (S_ATTR_PURE_INSTRUCTIONS = 0x80000000) or __text
                    if ((sects[s].flags & 0x80000000u) || strncmp(sects[s].sectname, "__text", 6) == 0) {
                        uint64_t off = sects[s].addr - seg->vmaddr;
                        uint64_t sz = sects[s].size;
                        if (off < map_len) {
                            uint64_t end = off + sz;
                            if (end > map_len) end = map_len;
                            add_exec_range((uint64_t)(uintptr_t)(base + off), (uint64_t)(uintptr_t)(base + end));
                            for (uint64_t k = off; k + 1 < end; ++k) {
                                if (base[k] == 0x0F && base[k + 1] == 0x05) {
                                    base[k] = 0x0F;
                                    base[k + 1] = 0x0B;
                                    ++count;
                                }
                            }
                        }
                    }
                }
                return count;
            }
        }
        pos += lc->cmdsize;
    }
    return count;
}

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
        size_t plen = strlen(g_root_prefix);
        if (strncmp(guest, g_root_prefix, plen) == 0 && (guest[plen] == '/' || guest[plen] == '\0')) {
            snprintf(out, cap, "%s", guest);
        } else {
            snprintf(out, cap, "%s%s", g_root_prefix, guest);
        }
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
                if (g_trace) log_str("[ikernel-x86_64] guest BSD exit() -> clean shutdown\n");
                syscall(SYS_exit_group, code);
                _exit(code);
            }
            case 2:   // fork
            case 66: { // vfork
                pid_t pid = (pid_t)syscall(SYS_fork);
                if (pid < 0) {
                    ghostmac_apply_x86_64_result(r, (uint64_t)errno, 0, true);
                } else if (pid == 0) {
                    // Darwin x86_64 fork child: rax = parent_pid, rdx = 1
                    ghostmac_apply_x86_64_result(r, (uint64_t)getppid(), 1, false);
                } else {
                    ghostmac_apply_x86_64_result(r, (uint64_t)pid, 0, false);
                }
                return;
            }
            case 7: { // wait4(pid, status, options, rusage)
                int status = 0;
                pid_t w = wait4((pid_t)(int32_t)sc.args[0], sc.args[1] ? &status : NULL, (int)sc.args[2], NULL);
                if (w < 0) {
                    ghostmac_apply_x86_64_result(r, (uint64_t)errno, 0, true);
                } else {
                    if (sc.args[1]) *(int*)(uintptr_t)sc.args[1] = status;
                    ghostmac_apply_x86_64_result(r, (uint64_t)w, 0, false);
                }
                return;
            }
            case 3:    // read
            case 396: { // read_nocancel
                ssize_t n = read((int)sc.args[0], (void*)(uintptr_t)sc.args[1], (size_t)sc.args[2]);
                if (n < 0) ghostmac_apply_x86_64_result(r, (uint64_t)errno, 0, true);
                else       ghostmac_apply_x86_64_result(r, (uint64_t)n, 0, false);
                return;
            }
            case 4:    // write
            case 397: { // write_nocancel
                ssize_t n = write((int)sc.args[0], (const void*)(uintptr_t)sc.args[1], (size_t)sc.args[2]);
                if (n < 0) ghostmac_apply_x86_64_result(r, (uint64_t)errno, 0, true);
                else       ghostmac_apply_x86_64_result(r, (uint64_t)n, 0, false);
                return;
            }
            case 5:    // open
            case 398: { // open_nocancel
                char hp[512];
                const char* gp = (const char*)(uintptr_t)sc.args[0];
                resolve_guest_path(gp ? gp : "", hp, sizeof(hp));
                int fd = open(hp, (int)sc.args[1] & 3, (mode_t)sc.args[2]);
                if (g_trace) {
                    char tb[600];
                    int tn = snprintf(tb, sizeof(tb), "  open(\"%s\" -> \"%s\", 0x%llx) = %d (errno=%d)\n",
                                      gp ? gp : "(null)", hp, (unsigned long long)sc.args[1], fd, fd < 0 ? errno : 0);
                    if (tn > 0) (void)write(2, tb, (size_t)tn);
                }
                if (fd < 0) ghostmac_apply_x86_64_result(r, (uint64_t)errno, 0, true);
                else        ghostmac_apply_x86_64_result(r, (uint64_t)fd, 0, false);
                return;
            }
            case 6:    // close
            case 399: { // close_nocancel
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
            case 33: { // access(path, mode)
                char hp[512];
                const char* gp = (const char*)(uintptr_t)sc.args[0];
                resolve_guest_path(gp ? gp : "", hp, sizeof(hp));
                int rc = access(hp, (int)sc.args[1]);
                if (g_trace) {
                    char tb[600];
                    int tn = snprintf(tb, sizeof(tb), "  access(\"%s\" -> \"%s\", %llu) = %d\n",
                                      gp ? gp : "(null)", hp, (unsigned long long)sc.args[1], rc);
                    if (tn > 0) (void)write(2, tb, (size_t)tn);
                }
                if (rc < 0) ghostmac_apply_x86_64_result(r, (uint64_t)errno, 0, true);
                else        ghostmac_apply_x86_64_result(r, 0, 0, false);
                return;
            }
            case 39: // getppid
                ghostmac_apply_x86_64_result(r, (uint64_t)getppid(), 0, false);
                return;
            case 41: { // dup
                int nfd = dup((int)sc.args[0]);
                if (nfd < 0) ghostmac_apply_x86_64_result(r, (uint64_t)errno, 0, true);
                else         ghostmac_apply_x86_64_result(r, (uint64_t)nfd, 0, false);
                return;
            }
            case 42: { // pipe() -> returns fd[0] in rax, fd[1] in rdx
                int fds[2] = {-1, -1};
                if (pipe(fds) < 0) ghostmac_apply_x86_64_result(r, (uint64_t)errno, 0, true);
                else               ghostmac_apply_x86_64_result(r, (uint64_t)fds[0], (uint64_t)fds[1], false);
                return;
            }
            case 43: // getegid
                ghostmac_apply_x86_64_result(r, (uint64_t)getegid(), 0, false);
                return;
            case 46: // sigaction (minimal stub)
                if (sc.args[2]) memset((void*)(uintptr_t)sc.args[2], 0, 24);
                ghostmac_apply_x86_64_result(r, 0, 0, false);
                return;
            case 47: // getgid
                ghostmac_apply_x86_64_result(r, (uint64_t)getgid(), 0, false);
                return;
            case 48: // sigprocmask
            case 329: // __pthread_sigmask
                ghostmac_apply_x86_64_result(r, 0, 0, false);
                return;
            case 54: // ioctl -> ENOTTY (25) so isatty() returns 0 cleanly
                ghostmac_apply_x86_64_result(r, 25 /* ENOTTY */, 0, true);
                return;
            case 58: { // readlink(path, buf, bufsiz)
                char hp[512];
                const char* gp = (const char*)(uintptr_t)sc.args[0];
                resolve_guest_path(gp ? gp : "", hp, sizeof(hp));
                ssize_t n = readlink(hp, (char*)(uintptr_t)sc.args[1], (size_t)sc.args[2]);
                if (n < 0) ghostmac_apply_x86_64_result(r, (uint64_t)errno, 0, true);
                else       ghostmac_apply_x86_64_result(r, (uint64_t)n, 0, false);
                return;
            }
            case 59: { // execve(path, argv, envp) -> self-reenter ikernel_x86_64_runner via binfmt_misc
                char hp[512];
                const char* gp = (const char*)(uintptr_t)sc.args[0];
                resolve_guest_path(gp ? gp : "", hp, sizeof(hp));
                if (g_trace) {
                    char tb[600];
                    int tn = snprintf(tb, sizeof(tb), "  execve(\"%s\" -> \"%s\")\n", gp ? gp : "(null)", hp);
                    if (tn > 0) (void)write(2, tb, (size_t)tn);
                }
                if (access(hp, X_OK) != 0) {
                    ghostmac_apply_x86_64_result(r, (uint64_t)errno, 0, true);
                    return;
                }
                char* const* gargv = (char* const*)(uintptr_t)sc.args[1];
                char* const* genvp = (char* const*)(uintptr_t)sc.args[2];
                char* new_argv[128];
                int k = 0;
                const char* exec_bin = g_self_exe;
                if (access("/mnt/rosetta/rosetta", X_OK) == 0 &&
                    access("/proc/sys/fs/binfmt_misc/rosetta", F_OK) != 0) {
                    exec_bin = "/mnt/rosetta/rosetta";
                    new_argv[k++] = (char*)exec_bin;
                }
                new_argv[k++] = g_self_exe;
                if (g_root_prefix[0]) {
                    new_argv[k++] = "--root";
                    new_argv[k++] = (char*)g_root_prefix;
                }
                if (g_trace) new_argv[k++] = "--trace";
                new_argv[k++] = hp;
                if (gargv && gargv[0]) {
                    for (int a = 1; gargv[a] && k < 126; ++a) new_argv[k++] = gargv[a];
                }
                new_argv[k] = NULL;
                sigset_t unblock;
                sigemptyset(&unblock);
                sigaddset(&unblock, SIGILL);
                sigaddset(&unblock, SIGSEGV);
                sigprocmask(SIG_UNBLOCK, &unblock, NULL);
                execve(exec_bin, new_argv, genvp ? genvp : environ);
                ghostmac_apply_x86_64_result(r, (uint64_t)errno, 0, true);
                return;
            }
            case 81: // getpgrp
                ghostmac_apply_x86_64_result(r, (uint64_t)getpgrp(), 0, false);
                return;
            case 82: { // setpgid
                int rc = setpgid((pid_t)sc.args[0], (pid_t)sc.args[1]);
                ghostmac_apply_x86_64_result(r, rc < 0 ? (uint64_t)errno : 0, 0, rc < 0);
                return;
            }
            case 90: { // dup2
                int nfd = dup2((int)sc.args[0], (int)sc.args[1]);
                if (nfd < 0) ghostmac_apply_x86_64_result(r, (uint64_t)errno, 0, true);
                else         ghostmac_apply_x86_64_result(r, (uint64_t)nfd, 0, false);
                return;
            }
            case 116: { // gettimeofday(tv, tz)
                struct timeval tv;
                int rc = gettimeofday(&tv, NULL);
                if (rc < 0) ghostmac_apply_x86_64_result(r, (uint64_t)errno, 0, true);
                else {
                    if (sc.args[0]) {
                        int64_t* out = (int64_t*)(uintptr_t)sc.args[0];
                        out[0] = (int64_t)tv.tv_sec;
                        *(int32_t*)(out + 1) = (int32_t)tv.tv_usec;
                    }
                    ghostmac_apply_x86_64_result(r, 0, 0, false);
                }
                return;
            }
            case 73: { // munmap
                int rc = munmap((void*)(uintptr_t)sc.args[0], (size_t)sc.args[1]);
                ghostmac_apply_x86_64_result(r, rc < 0 ? (uint64_t)errno : 0, 0, rc < 0);
                return;
            }
            case 74: { // mprotect
                int rc = mprotect((void*)(uintptr_t)sc.args[0], (size_t)sc.args[1], (int)sc.args[2]);
                ghostmac_apply_x86_64_result(r, rc < 0 ? (uint64_t)errno : 0, 0, rc < 0);
                return;
            }
            case 92:    // fcntl
            case 406: { // fcntl_nocancel
                int fd = (int)sc.args[0];
                int cmd = (int)sc.args[1];
                if (cmd == 50 /* F_GETPATH */ && sc.args[2]) {
                    char proc_fd[64], real_p[512];
                    snprintf(proc_fd, sizeof(proc_fd), "/proc/self/fd/%d", fd);
                    ssize_t n = readlink(proc_fd, real_p, sizeof(real_p) - 1);
                    if (n > 0) {
                        real_p[n] = '\0';
                        const char* out_p = real_p;
                        size_t plen = strlen(g_root_prefix);
                        if (plen > 0 && strncmp(real_p, g_root_prefix, plen) == 0) {
                            out_p = real_p[plen] ? (real_p + plen) : "/";
                        } else if (plen > 0) {
                            out_p = "/";
                        }
                        strncpy((char*)(uintptr_t)sc.args[2], out_p, 1023);
                        ((char*)(uintptr_t)sc.args[2])[1023] = '\0';
                        ghostmac_apply_x86_64_result(r, 0, 0, false);
                        return;
                    }
                    ghostmac_apply_x86_64_result(r, 9 /* EBADF */, 0, true);
                    return;
                }
                ghostmac_apply_x86_64_result(r, 0, 0, false);
                return;
            }
            case 120: { // readv
                ssize_t n = readv((int)sc.args[0], (const struct iovec*)(uintptr_t)sc.args[1], (int)sc.args[2]);
                if (n < 0) ghostmac_apply_x86_64_result(r, (uint64_t)errno, 0, true);
                else       ghostmac_apply_x86_64_result(r, (uint64_t)n, 0, false);
                return;
            }
            case 121: { // writev
                ssize_t n = writev((int)sc.args[0], (const struct iovec*)(uintptr_t)sc.args[1], (int)sc.args[2]);
                if (n < 0) ghostmac_apply_x86_64_result(r, (uint64_t)errno, 0, true);
                else       ghostmac_apply_x86_64_result(r, (uint64_t)n, 0, false);
                return;
            }
            case 153: { // pread
                ssize_t n = pread((int)sc.args[0], (void*)(uintptr_t)sc.args[1], (size_t)sc.args[2], (off_t)sc.args[3]);
                if (n < 0) ghostmac_apply_x86_64_result(r, (uint64_t)errno, 0, true);
                else       ghostmac_apply_x86_64_result(r, (uint64_t)n, 0, false);
                return;
            }
            case 169: // csops -> CS_VALID (0x1)
            case 170: // csops_audittoken -> CS_VALID (0x1)
                if (sc.args[2] && sc.args[3] >= 4) *(uint32_t*)(uintptr_t)sc.args[2] = 0x1u;
                ghostmac_apply_x86_64_result(r, 0, 0, false);
                return;
            case 194: { // getrlimit(resource, rlp)
                uint64_t* rlp = (uint64_t*)(uintptr_t)sc.args[1];
                if (rlp) { rlp[0] = 0x1000000ULL; rlp[1] = 0x1000000ULL; }
                ghostmac_apply_x86_64_result(r, 0, 0, false);
                return;
            }
            case 195: // setrlimit
                ghostmac_apply_x86_64_result(r, 0, 0, false);
                return;
            case 197: { // mmap (auto-patch PROT_EXEC mappings for Darwin `syscall` 0F 05)
                int req_prot = (int)sc.args[2];
                int is_exec = (req_prot & PROT_EXEC) != 0;
                int is_anon = ((int)sc.args[3] & 0x1000) != 0;
                int map_flags = (is_anon ? MAP_ANONYMOUS : 0) | MAP_PRIVATE;
                if ((int)sc.args[3] & 0x10) map_flags |= MAP_FIXED;
                int fd = is_anon ? -1 : (int)sc.args[4];
                off_t off = is_anon ? 0 : (off_t)sc.args[5];
                void* p = mmap((void*)(uintptr_t)sc.args[0], (size_t)sc.args[1],
                               is_exec ? (PROT_READ | PROT_WRITE) : req_prot,
                               map_flags, fd, off);
                if (p == MAP_FAILED) {
                    ghostmac_apply_x86_64_result(r, (uint64_t)errno, 0, true);
                } else {
                    if (is_exec && sc.args[1] >= 2) {
                        size_t scan_len = (size_t)sc.args[1];
                        if (!is_anon && fd >= 0) {
                            struct stat st;
                            if (fstat(fd, &st) == 0 && (off_t)st.st_size > off) {
                                size_t avail = (size_t)(st.st_size - off);
                                if (avail < scan_len) scan_len = avail;
                            }
                        }
                        uint8_t* b = (uint8_t*)p;
                        int should_patch = 0;
                        if (!is_anon && fd >= 0) {
                            char proc_fd[64], real_p[512];
                            snprintf(proc_fd, sizeof(proc_fd), "/proc/self/fd/%d", fd);
                            ssize_t rn = readlink(proc_fd, real_p, sizeof(real_p) - 1);
                            if (rn > 0) {
                                real_p[rn] = '\0';
                                if (strstr(real_p, "libsystem_kernel.dylib") != NULL ||
                                    strstr(real_p, "/usr/lib/dyld") != NULL) {
                                    should_patch = 1;
                                }
                            }
                        }
                        if (should_patch && scan_len >= sizeof(MachHeader64) && *(uint32_t*)b == MH_MAGIC_64) {
                            (void)patch_macho_text_syscalls(b, scan_len);
                        } else {
                            add_exec_range((uint64_t)(uintptr_t)p, (uint64_t)(uintptr_t)p + scan_len);
                        }
                        mprotect(p, (size_t)sc.args[1], req_prot);
                        if (g_trace) {
                            char tb[128];
                            int tn = snprintf(tb, sizeof(tb), "  mmap_exec -> %p (len=0x%llx)\n", p, (unsigned long long)sc.args[1]);
                            if (tn > 0) (void)write(2, tb, (size_t)tn);
                        }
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
                if (g_trace && mib && namelen >= 2) {
                    char tb[128];
                    int tn = snprintf(tb, sizeof(tb), "  sysctl(mib=[%d, %d], len=%u)\n", mib[0], mib[1], namelen);
                    if (tn > 0) (void)write(2, tb, (size_t)tn);
                }
                if (mib && namelen >= 2 && oldlenp) {
                    if (mib[0] == 6 && mib[1] == 1) { // CTL_HW, HW_MACHINE -> "x86_64"
                        const char* s = "x86_64";
                        size_t len = 7;
                        if (oldp && *oldlenp >= len) memcpy(oldp, s, len);
                        *oldlenp = len;
                        ghostmac_apply_x86_64_result(r, 0, 0, false);
                        return;
                    } else if (mib[0] == 6 && (mib[1] == 3 || mib[1] == 25)) { // HW_NCPU / HW_AVAILCPU
                        uint32_t v = 6;
                        if (oldp && *oldlenp >= 4) memcpy(oldp, &v, 4);
                        *oldlenp = 4;
                        ghostmac_apply_x86_64_result(r, 0, 0, false);
                        return;
                    } else if (mib[0] == 6 && mib[1] == 7) { // CTL_HW, HW_PAGESIZE -> 4096
                        uint32_t ps = 4096;
                        if (oldp && *oldlenp >= 4) memcpy(oldp, &ps, 4);
                        *oldlenp = 4;
                        ghostmac_apply_x86_64_result(r, 0, 0, false);
                        return;
                    } else if (mib[0] == 6 && mib[1] == 16) { // CTL_HW, HW_CACHELINE -> 64
                        uint32_t cl = 64;
                        if (oldp && *oldlenp >= 4) memcpy(oldp, &cl, 4);
                        *oldlenp = 4;
                        ghostmac_apply_x86_64_result(r, 0, 0, false);
                        return;
                    } else if (mib[0] == 6 && mib[1] == 24) { // CTL_HW, HW_MEMSIZE -> 8 GiB
                        uint64_t ms = 8ULL << 30;
                        if (oldp && *oldlenp >= 8) memcpy(oldp, &ms, 8);
                        *oldlenp = 8;
                        ghostmac_apply_x86_64_result(r, 0, 0, false);
                        return;
                    } else if (mib[0] == 1 && mib[1] == 2) { // CTL_KERN, KERN_OSRELEASE -> "19.6.0" (Catalina 10.15.7)
                        const char* s = "19.6.0";
                        size_t len = 7;
                        if (oldp && *oldlenp >= len) memcpy(oldp, s, len);
                        *oldlenp = len;
                        ghostmac_apply_x86_64_result(r, 0, 0, false);
                        return;
                    } else if (mib[0] == 1 && mib[1] == 59) { // CTL_KERN, KERN_USRSTACK64
                        uint64_t st = g_stack_top;
                        if (oldp && *oldlenp >= 8) memcpy(oldp, &st, 8);
                        *oldlenp = 8;
                        ghostmac_apply_x86_64_result(r, 0, 0, false);
                        return;
                    } else if (mib[0] == 1 && mib[1] == 65) { // CTL_KERN, KERN_OSVERSION -> "19H2" (10.15.7)
                        const char* s = "19H2";
                        size_t len = 5;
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
            case 336: { // proc_info(callnum, pid, flavor, arg, buffer, buffersize)
                uint32_t callnum = (uint32_t)sc.args[0];
                uint32_t flavor  = (uint32_t)sc.args[2];
                void* buf        = (void*)(uintptr_t)sc.args[4];
                size_t bufsz     = (size_t)sc.args[5];
                if (buf && bufsz > 0) {
                    memset(buf, 0, bufsz);
                    if (callnum == 2 /* PROC_INFO_CALL_PIDINFO */ && flavor == 3 /* PROC_PIDTBSDINFO */ && bufsz >= 32) {
                        uint32_t* u = (uint32_t*)buf;
                        u[3] = (uint32_t)getpid();  // pbi_pid
                        u[4] = (uint32_t)getppid(); // pbi_ppid
                        u[6] = (uint32_t)getuid();  // pbi_uid
                        u[7] = (uint32_t)getgid();  // pbi_gid
                    }
                }
                ghostmac_apply_x86_64_result(r, (uint64_t)bufsz, 0, false);
                return;
            }
            case 338: // stat64(path, buf)
            case 340: { // lstat64(path, buf)
                char hp[512];
                const char* gp = (const char*)(uintptr_t)sc.args[0];
                resolve_guest_path(gp ? gp : "", hp, sizeof(hp));
                struct stat st;
                int rc = (sc.number == 340) ? lstat(hp, &st) : stat(hp, &st);
                if (g_trace) {
                    char tb[600];
                    int tn = snprintf(tb, sizeof(tb), "  stat64(\"%s\" -> \"%s\") = %d (errno=%d)\n",
                                      gp ? gp : "(null)", hp, rc, rc < 0 ? errno : 0);
                    if (tn > 0) (void)write(2, tb, (size_t)tn);
                }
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
                if (g_trace) {
                    char tb[128];
                    int tn = snprintf(tb, sizeof(tb), "  fstat64(fd=%d) = %d (errno=%d)\n",
                                      (int)sc.args[0], rc, rc < 0 ? errno : 0);
                    if (tn > 0) (void)write(2, tb, (size_t)tn);
                }
                if (rc < 0) ghostmac_apply_x86_64_result(r, (uint64_t)errno, 0, true);
                else {
                    linux_stat_to_darwin_stat64(&st, (DarwinStat64*)(uintptr_t)sc.args[1]);
                    ghostmac_apply_x86_64_result(r, 0, 0, false);
                }
                return;
            }
            case 366: // bsdthread_register (PTHREAD_FEATURE_* mask >= 0x4000001e)
                ghostmac_apply_x86_64_result(r, 0x4000003fULL, 0, false);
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
            case 521: { // abort_with_payload(ns, code, payload, payload_sz, reason_str, flags)
                const char* reason = (const char*)(uintptr_t)sc.args[4];
                char tb[512];
                const uint64_t* stk = (const uint64_t*)(uintptr_t)r->rsp;
                int tn = snprintf(tb, sizeof(tb),
                                  "[ikernel-x86_64] guest abort_with_payload(ns=%llu, code=0x%llx, reason=\"%s\", rip=0x%llx)\n"
                                  "  stack: [0]=0x%llx [1]=0x%llx [2]=0x%llx [3]=0x%llx [4]=0x%llx [5]=0x%llx [6]=0x%llx [7]=0x%llx\n",
                                  (unsigned long long)sc.args[0], (unsigned long long)sc.args[1],
                                  reason ? reason : "(null)", (unsigned long long)r->rip,
                                  (unsigned long long)stk[0], (unsigned long long)stk[1],
                                  (unsigned long long)stk[2], (unsigned long long)stk[3],
                                  (unsigned long long)stk[4], (unsigned long long)stk[5],
                                  (unsigned long long)stk[6], (unsigned long long)stk[7]);
                if (tn > 0) (void)write(2, tb, (size_t)tn);
                syscall(SYS_exit_group, 134);
                _exit(134);
            }
            default:
                ghostmac_apply_x86_64_result(r, 78 /* Darwin ENOSYS */, 0, true);
                return;
        }
    } else if (sc.syscall_class == DARWIN_SYSCALL_CLASS_MACH) {
        if (g_trace) log_num("[ikernel-x86_64] Mach #", sc.number);
        switch (sc.number) {
            case 10: { // _kernelrpc_mach_vm_allocate_trap(target, addr_ptr, size, flags)
                uint64_t* addr_ptr = (uint64_t*)(uintptr_t)sc.args[1];
                size_t sz = (size_t)sc.args[2];
                int vm_flags = (int)sc.args[3];
                void* hint = (!(vm_flags & 1) && addr_ptr && *addr_ptr) ? (void*)(uintptr_t)*addr_ptr : NULL;
                int mflags = MAP_PRIVATE | MAP_ANONYMOUS | (hint ? MAP_FIXED : 0);
                void* p = mmap(hint, sz ? sz : 4096, PROT_READ | PROT_WRITE, mflags, -1, 0);
                if (p == MAP_FAILED) {
                    ghostmac_apply_x86_64_result(r, 3 /* KERN_NO_SPACE */, 0, false);
                } else {
                    if (addr_ptr) *addr_ptr = (uint64_t)(uintptr_t)p;
                    ghostmac_apply_x86_64_result(r, 0 /* KERN_SUCCESS */, 0, false);
                }
                return;
            }
            case 12: { // _kernelrpc_mach_vm_deallocate_trap(target, addr, size)
                if (sc.args[1] && sc.args[2]) (void)munmap((void*)(uintptr_t)sc.args[1], (size_t)sc.args[2]);
                ghostmac_apply_x86_64_result(r, 0 /* KERN_SUCCESS */, 0, false);
                return;
            }
            case 14: { // _kernelrpc_mach_vm_protect_trap(target, addr, size, set_max, new_prot)
                int prot = (int)sc.args[4] & (PROT_READ | PROT_WRITE | PROT_EXEC);
                if (sc.args[1] && sc.args[2]) (void)mprotect((void*)(uintptr_t)sc.args[1], (size_t)sc.args[2], prot);
                ghostmac_apply_x86_64_result(r, 0 /* KERN_SUCCESS */, 0, false);
                return;
            }
            case 15: { // _kernelrpc_mach_vm_map_trap(target, addr_ptr, size, mask, flags, cur_prot)
                uint64_t* addr_ptr = (uint64_t*)(uintptr_t)sc.args[1];
                size_t sz = (size_t)sc.args[2];
                if (sz == 0) sz = 4096;
                uint64_t mask = sc.args[3];
                int vm_flags = (int)sc.args[4];
                if (g_trace) {
                    char tb[192];
                    int tn = snprintf(tb, sizeof(tb), "  mach_vm_map(addr_in=0x%llx sz=0x%zx mask=0x%llx flags=0x%x prot=0x%llx)\n",
                                      addr_ptr ? (unsigned long long)*addr_ptr : 0ULL, sz,
                                      (unsigned long long)mask, vm_flags, (unsigned long long)sc.args[5]);
                    if (tn > 0) (void)write(2, tb, (size_t)tn);
                }
                void* hint = (!(vm_flags & 1) && addr_ptr && *addr_ptr) ? (void*)(uintptr_t)*addr_ptr : NULL;
                if (hint) {
                    void* p = mmap(hint, sz, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS | MAP_FIXED, -1, 0);
                    if (p == MAP_FAILED) {
                        ghostmac_apply_x86_64_result(r, 3 /* KERN_NO_SPACE */, 0, false);
                    } else {
                        if (addr_ptr) *addr_ptr = (uint64_t)(uintptr_t)p;
                        ghostmac_apply_x86_64_result(r, 0 /* KERN_SUCCESS */, 0, false);
                    }
                } else {
                    size_t alloc_sz = mask ? (sz + (size_t)mask + 1) : sz;
                    void* p = mmap(NULL, alloc_sz, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
                    if (p == MAP_FAILED) {
                        ghostmac_apply_x86_64_result(r, 3 /* KERN_NO_SPACE */, 0, false);
                    } else {
                        uint64_t aligned = mask ? (((uint64_t)(uintptr_t)p + mask) & ~mask) : (uint64_t)(uintptr_t)p;
                        if (addr_ptr) *addr_ptr = aligned;
                        ghostmac_apply_x86_64_result(r, 0 /* KERN_SUCCESS */, 0, false);
                    }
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
                    uint32_t msgh_bits = *(uint32_t*)(msg + 0);
                    uint32_t msgh_size = *(uint32_t*)(msg + 4);
                    uint32_t msgh_remote = *(uint32_t*)(msg + 8);
                    uint32_t msgh_local = *(uint32_t*)(msg + 12);
                    uint32_t msgh_id = *(uint32_t*)(msg + 20);
                    if (g_trace) {
                        char tb[192];
                        int tn = snprintf(tb, sizeof(tb), "  mach_msg(id=%u bits=0x%x sz=%u opt=0x%llx rcv=%llu)\n",
                                          msgh_id, msgh_bits, msgh_size,
                                          (unsigned long long)sc.args[1], (unsigned long long)sc.args[3]);
                        if (tn > 0) (void)write(2, tb, (size_t)tn);
                    }
                    // Swap remote/local ports and clear MACH_MSGH_BITS_COMPLEX
                    *(uint32_t*)(msg + 0)  = 0x12u; // MACH_MSG_TYPE_MOVE_SEND_ONCE
                    *(uint32_t*)(msg + 8)  = 0;
                    *(uint32_t*)(msg + 12) = msgh_local ? msgh_local : msgh_remote;
                    memset(msg + 24, 0, 8);         // NDR_record = {0,0,0,0,0,0,0,0}
                    if (msgh_id == 200) { // host_info(host, flavor, info, &cnt)
                        uint32_t flavor = *(uint32_t*)(msg + 32);
                        uint32_t req_cnt = *(uint32_t*)(msg + 36);
                        if (req_cnt == 0 || req_cnt > 12) req_cnt = 12;
                        uint32_t out_cnt = (flavor == 5) ? (req_cnt < 8 ? req_cnt : 8) : (req_cnt < 12 ? req_cnt : 12);
                        *(uint32_t*)(msg + 4)  = 40 + out_cnt * 4;
                        *(uint32_t*)(msg + 20) = 300;   // reply msgh_id
                        *(uint32_t*)(msg + 32) = 0;     // RetCode = KERN_SUCCESS
                        *(uint32_t*)(msg + 36) = out_cnt;
                        uint32_t* info = (uint32_t*)(msg + 40);
                        memset(info, 0, out_cnt * 4);
                        if (flavor == 5) { // HOST_PRIORITY_INFO
                            if (out_cnt > 0) info[0] = 80; // kernel_priority
                            if (out_cnt > 1) info[1] = 80; // system_priority
                            if (out_cnt > 2) info[2] = 64; // server_priority
                            if (out_cnt > 3) info[3] = 31; // user_priority
                            if (out_cnt > 7) info[7] = 95; // maximum_priority
                        } else { // HOST_BASIC_INFO (flavor == 1)
                            if (out_cnt > 0) info[0] = 6;                    // max_cpus
                            if (out_cnt > 1) info[1] = 6;                    // avail_cpus
                            if (out_cnt > 2) info[2] = 0x80000000u;          // memory_size (2 GiB clamped u32)
                            if (out_cnt > 3) info[3] = MACHO_CPU_TYPE_X86_64;// cpu_type = CPU_TYPE_X86_64
                            if (out_cnt > 4) info[4] = 8;                    // cpu_subtype = CPU_SUBTYPE_X86_64_H
                            if (out_cnt > 5) info[5] = 6;                    // physical_cpu
                            if (out_cnt > 6) info[6] = 6;                    // physical_cpu_max
                            if (out_cnt > 7) info[7] = 6;                    // logical_cpu
                            if (out_cnt > 8) info[8] = 6;                    // logical_cpu_max
                        }
                    } else if (msgh_id == 206 || msgh_id == 3409 || msgh_id == 3418) {
                        // host_get_clock_service (206), task_get_special_port (3409), semaphore_create (3418)
                        static uint32_t next_port = 0x503u;
                        *(uint32_t*)(msg + 0)  = 0x80000012u; // MACH_MSGH_BITS_COMPLEX | MOVE_SEND_ONCE
                        *(uint32_t*)(msg + 4)  = 40;          // 24 (hdr) + 4 (body) + 12 (port desc)
                        *(uint32_t*)(msg + 20) = msgh_id + 100;
                        *(uint32_t*)(msg + 24) = 1;           // msgh_descriptor_count = 1
                        *(uint32_t*)(msg + 28) = next_port;
                        next_port += 0x100u;
                        *(uint32_t*)(msg + 32) = 0;           // pad1
                        *(uint16_t*)(msg + 36) = 0;           // pad2
                        msg[38] = 17;                         // MACH_MSG_TYPE_PORT_SEND
                        msg[39] = 0;                          // MACH_MSG_PORT_DESCRIPTOR
                    } else if (msgh_id == 3405) { // task_info(task, flavor, info, &cnt)
                        uint32_t flavor = *(uint32_t*)(msg + 32);
                        uint32_t req_cnt = *(uint32_t*)(msg + 36);
                        if (req_cnt > 80) req_cnt = 80;
                        if (flavor == 15 /* TASK_AUDIT_TOKEN */) {
                            uint32_t out_cnt = req_cnt < 8 ? req_cnt : 8;
                            *(uint32_t*)(msg + 4)  = 40 + out_cnt * 4;
                            *(uint32_t*)(msg + 20) = 3505;
                            *(uint32_t*)(msg + 32) = 0;
                            *(uint32_t*)(msg + 36) = out_cnt;
                            uint32_t* tok = (uint32_t*)(msg + 40);
                            memset(tok, 0, out_cnt * 4);
                            if (out_cnt > 0) tok[0] = (uint32_t)getuid();
                            if (out_cnt > 1) tok[1] = (uint32_t)geteuid();
                            if (out_cnt > 2) tok[2] = (uint32_t)getegid();
                            if (out_cnt > 3) tok[3] = (uint32_t)getuid();
                            if (out_cnt > 4) tok[4] = (uint32_t)getgid();
                            if (out_cnt > 5) tok[5] = (uint32_t)getpid();
                            if (out_cnt > 6) tok[6] = 1;
                            if (out_cnt > 7) tok[7] = 1;
                        } else {
                            *(uint32_t*)(msg + 4)  = 40 + req_cnt * 4;
                            *(uint32_t*)(msg + 20) = 3505;
                            *(uint32_t*)(msg + 32) = 0; // RetCode = KERN_SUCCESS
                            *(uint32_t*)(msg + 36) = req_cnt;
                            memset(msg + 40, 0, req_cnt * 4);
                        }
                    } else {
                        *(uint32_t*)(msg + 4)  = 36;    // minimal mig_reply_error_t size
                        *(uint32_t*)(msg + 20) = msgh_id + 100;
                        *(uint32_t*)(msg + 32) = 0;
                    }
                }
                ghostmac_apply_x86_64_result(r, 0, 0, false);
                return;
            }
            case 89: { // mach_timebase_info_trap(mach_timebase_info_t info)
                uint32_t* info = (uint32_t*)(uintptr_t)sc.args[0];
                if (info) { info[0] = 1; info[1] = 1; } // numer=1, denom=1 (1 ns/tick)
                ghostmac_apply_x86_64_result(r, 0 /* KERN_SUCCESS */, 0, false);
                return;
            }
            default: ghostmac_apply_x86_64_result(r, 0, 0, false); return;
        }
    } else if (sc.syscall_class == DARWIN_SYSCALL_CLASS_MDEP) {
        if (g_trace) log_num("[ikernel-x86_64] MDEP #", sc.number);
        if (sc.number == 3) { // thread_fast_set_cthread_self64(void* tsd_base)
            (void)syscall(SYS_arch_prctl, ARCH_SET_GS, (unsigned long)sc.args[0]);
            ghostmac_apply_x86_64_result(r, 0, 0, false);
            return;
        }
        ghostmac_apply_x86_64_result(r, 0, 0, false);
        return;
    }
    ghostmac_apply_x86_64_result(r, 78, 0, true);
}

static void sigsegv_handler(int sig, siginfo_t* si, void* uctx_void) {
    (void)sig;
    ucontext_t* uc = (ucontext_t*)uctx_void;
    uint64_t rip = (uint64_t)uc->uc_mcontext.gregs[REG_RIP];
    uint64_t base = 0;
    for (size_t i = 0; i < g_exec_count; ++i) {
        if (rip >= g_exec_ranges[i].start && rip < g_exec_ranges[i].end) { base = g_exec_ranges[i].start; break; }
    }
    char buf[256];
    int n = snprintf(buf, sizeof(buf),
                     "[ikernel-x86_64] SIGSEGV at RIP=0x%llx (base=0x%llx +0x%llx) fault_addr=0x%llx RSP=0x%llx\n",
                     (unsigned long long)rip, (unsigned long long)base, (unsigned long long)(rip - base),
                     (unsigned long long)(uintptr_t)si->si_addr,
                     (unsigned long long)uc->uc_mcontext.gregs[REG_RSP]);
    if (n > 0) (void)write(2, buf, (size_t)n);
    {
        const uint64_t* stk = (const uint64_t*)(uintptr_t)uc->uc_mcontext.gregs[REG_RSP];
        for (int j = 0; j < 40; ++j) {
            for (size_t i = 0; i < g_exec_count; ++i) {
                if (stk[j] >= g_exec_ranges[i].start && stk[j] < g_exec_ranges[i].end) {
                    n = snprintf(buf, sizeof(buf), "  stk[%d]=0x%llx (range_start=0x%llx +0x%llx)\n",
                                 j, (unsigned long long)stk[j],
                                 (unsigned long long)g_exec_ranges[i].start,
                                 (unsigned long long)(stk[j] - g_exec_ranges[i].start));
                    if (n > 0) (void)write(2, buf, (size_t)n);
                    break;
                }
            }
        }
    }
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
        // Emulate x86_64 `sidt` (0F 01 /1), used by macOS libsystem_platform _os_cpu_number()
        // when running under Apple Linux Rosetta 2 (which traps sidt with SIGILL).
        if (insn[0] == 0x0F && insn[1] == 0x01 && ((insn[2] >> 3) & 7) == 1) {
            uint8_t mod = (insn[2] >> 6) & 3;
            uint8_t rm  = insn[2] & 7;
            uint64_t addr = 0;
            size_t ilen = 3;
            uint64_t base_reg = 0;
            if (rm == 4) { // SIB byte (typically (%rsp) = 0x24)
                uint8_t sib = insn[3];
                ilen = 4;
                if ((sib & 7) == 4) base_reg = (uint64_t)uc->uc_mcontext.gregs[REG_RSP];
                else if ((sib & 7) == 5) base_reg = (uint64_t)uc->uc_mcontext.gregs[REG_RBP];
            } else if (rm == 5) {
                base_reg = (uint64_t)uc->uc_mcontext.gregs[REG_RBP];
            } else if (rm == 0) base_reg = (uint64_t)uc->uc_mcontext.gregs[REG_RAX];
            else if (rm == 1) base_reg = (uint64_t)uc->uc_mcontext.gregs[REG_RCX];
            else if (rm == 2) base_reg = (uint64_t)uc->uc_mcontext.gregs[REG_RDX];
            else if (rm == 3) base_reg = (uint64_t)uc->uc_mcontext.gregs[REG_RBX];
            else if (rm == 6) base_reg = (uint64_t)uc->uc_mcontext.gregs[REG_RSI];
            else if (rm == 7) base_reg = (uint64_t)uc->uc_mcontext.gregs[REG_RDI];
            int64_t disp = 0;
            if (mod == 1) { disp = (int8_t)insn[ilen]; ilen += 1; }
            else if (mod == 2) { int32_t d32 = 0; memcpy(&d32, insn + ilen, 4); disp = d32; ilen += 4; }
            addr = (uint64_t)((int64_t)base_reg + disp);
            if (addr > 0x1000) memset((void*)(uintptr_t)addr, 0, 10);
            uc->uc_mcontext.gregs[REG_RIP] = (greg_t)(rip + ilen);
            return;
        }
    }
    {
        char fb[192];
        const uint8_t* p = (const uint8_t*)(uintptr_t)rip;
        int fn = snprintf(fb, sizeof(fb),
                          "[ikernel-x86_64] FATAL SIGILL at RIP=0x%llx (in_exec=%d) insn=%02x %02x %02x %02x\n",
                          (unsigned long long)rip, in_exec_range(rip), p[0], p[1], p[2], p[3]);
        if (fn > 0) (void)write(2, fb, (size_t)fn);
    }
    syscall(SYS_exit_group, 132);
    _exit(132);
}

typedef struct {
    uint64_t mh_addr;
    uint64_t entry_rip;
    size_t patched_sites;
    char dylinker[256];
} LoadedMachO;

static int load_macho_image(const char* path, uint64_t slide, int patch_syscalls, LoadedMachO* out) {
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
                    if (patch_syscalls) {
                        out->patched_sites += patch_macho_text_syscalls((uint8_t*)m, (size_t)seg.filesize);
                    } else {
                        add_exec_range(addr, addr + seg.filesize);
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
    ssize_t exelen = readlink("/proc/self/exe", g_self_exe, sizeof(g_self_exe) - 1);
    if (exelen > 0) g_self_exe[exelen] = '\0';
    if (exelen <= 0 || strstr(g_self_exe, "rosetta") != NULL) {
        snprintf(g_self_exe, sizeof(g_self_exe), "%s", argv[0]);
    }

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
    if (load_macho_image(argv[argi], 0, 0, &main_img) != 0) {
        fprintf(stderr, "[ikernel-x86_64] Failed to load %s\n", argv[argi]);
        return 1;
    }

    uint64_t entry_rip = main_img.entry_rip;
    int using_dyld = 0;
    if (!main_img.dylinker[0] && main_img.mh_addr) {
        // Static Mach-O (no dyld): patch its own __text syscalls
        mprotect((void*)(uintptr_t)main_img.mh_addr, 0x10000, PROT_READ | PROT_WRITE);
        main_img.patched_sites += patch_macho_text_syscalls((uint8_t*)(uintptr_t)main_img.mh_addr, 0x10000);
        mprotect((void*)(uintptr_t)main_img.mh_addr, 0x10000, PROT_READ | PROT_EXEC);
    }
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
        if (load_macho_image(dyld_host, 0x200000000ULL, 1, &dyld_img) == 0 && dyld_img.entry_rip) {
            if (g_trace) {
                fprintf(stderr, "[ikernel-x86_64] Loaded dyld %s @0x%llx (entry=0x%llx, %zu patched syscalls)\n",
                        dyld_host, (unsigned long long)dyld_img.mh_addr,
                        (unsigned long long)dyld_img.entry_rip, dyld_img.patched_sites);
            }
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
    sa.sa_flags = SA_SIGINFO | SA_ONSTACK | SA_NODEFER;
    if (sigaction(SIGILL, &sa, NULL) != 0) { perror("sigaction"); return 1; }

    struct sigaction sa_segv;
    memset(&sa_segv, 0, sizeof(sa_segv));
    sa_segv.sa_sigaction = sigsegv_handler;
    sa_segv.sa_flags = SA_SIGINFO | SA_ONSTACK;
    (void)sigaction(SIGSEGV, &sa_segv, NULL);

    size_t stack_sz = 2 * 1024 * 1024;
    void* stack = mmap(NULL, stack_sz, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    g_stack_top = (uint64_t)(uintptr_t)stack + stack_sz;
    uint64_t* sp = (uint64_t*)(((uint64_t)(uintptr_t)stack + stack_sz - 1024) & ~0xFULL);

    int guest_argc = argc - argi;
    if (using_dyld) {
        // Darwin x86_64 dyld initial stack: [mh_addr, argc, argv..., NULL, envp..., NULL, apple..., NULL]
        static char exec_path_kv[544];
        static char ptr_munge_kv[] = "ptr_munge=0x1122334455667788";
        static char stack_guard_kv[] = "stack_guard=0x0123456789abcdef";
        static char malloc_entropy_kv[] = "malloc_entropy=0x1122334455667788,0x99aabbccddeeff00";
        static char default_path_env[] = "PATH=/bin:/usr/bin:/sbin:/usr/sbin";
        snprintf(exec_path_kv, sizeof(exec_path_kv), "executable_path=%s", argv[argi]);
        int k = 0;
        sp[k++] = main_img.mh_addr;
        sp[k++] = (uint64_t)guest_argc;
        for (int a = 0; a < guest_argc; ++a) sp[k++] = (uint64_t)(uintptr_t)argv[argi + a];
        sp[k++] = 0; // end argv
        sp[k++] = (uint64_t)(uintptr_t)default_path_env;
        sp[k++] = 0; // end envp
        sp[k++] = (uint64_t)(uintptr_t)exec_path_kv;
        sp[k++] = (uint64_t)(uintptr_t)ptr_munge_kv;
        sp[k++] = (uint64_t)(uintptr_t)stack_guard_kv;
        sp[k++] = (uint64_t)(uintptr_t)malloc_entropy_kv;
        sp[k++] = 0; // end apple
    }

    if (g_trace) {
        fprintf(stderr, "[ikernel-x86_64] Loaded %s: entry=0x%llx, patched %zu syscall(0F 05) sites (dyld=%d) -> entering guest...\n",
                argv[argi], (unsigned long long)entry_rip, main_img.patched_sites, using_dyld);
    }

    ghostmac_x86_64_enter_guest(entry_rip, (uint64_t)(uintptr_t)sp, guest_argc, argv + argi);
    return 0;
}
