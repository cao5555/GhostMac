// SPDX-License-Identifier: GPL-3.0-or-later
// GhostMac Phase 4 (Route 2): x86_64 Darwin ABI & Syscall Trap Mapping
// Used by ikernel-linux-x86_64 running under Apple Linux Rosetta 2 or FEX-Emu.

#pragma once
#include <stdint.h>
#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

// Darwin x86_64 syscall class bits in RAX[31:24]
#define DARWIN_X86_64_SYSCALL_CLASS_SHIFT 24u
#define DARWIN_X86_64_SYSCALL_CLASS_MASK  (0xFFu << DARWIN_X86_64_SYSCALL_CLASS_SHIFT)
#define DARWIN_X86_64_SYSCALL_NUM_MASK    0x00FFFFFFu

#define DARWIN_SYSCALL_CLASS_NONE 0u
#define DARWIN_SYSCALL_CLASS_MACH 1u  // 0x01000000 | trap_num
#define DARWIN_SYSCALL_CLASS_UNIX 2u  // 0x02000000 | bsd_num
#define DARWIN_SYSCALL_CLASS_MDEP 3u  // 0x03000000 | machdep_num
#define DARWIN_SYSCALL_CLASS_DIAG 4u  // 0x04000000 | diag_num

// RFLAGS Carry Flag (CF) indicates Darwin syscall error on x86_64
#define X86_64_RFLAGS_CF (1ULL << 0)

// Mach-O CPU types
#define MACHO_CPU_TYPE_X86_64 0x01000007u
#define MACHO_CPU_TYPE_ARM64  0x0100000Cu

// Canonical x86_64 Darwin register frame (matches Linux ucontext_t gregs layout)
typedef struct GhostMacX86_64Regs {
    uint64_t rax;
    uint64_t rdi;
    uint64_t rsi;
    uint64_t rdx;
    uint64_t r10; // 4th syscall arg on x86_64 (rcx is clobbered by syscall insn)
    uint64_t r8;
    uint64_t r9;
    uint64_t rsp;
    uint64_t rip;
    uint64_t rflags;
} GhostMacX86_64Regs;

typedef struct GhostMacDarwinSyscall {
    uint32_t syscall_class; // DARWIN_SYSCALL_CLASS_*
    int32_t  number;        // BSD positive number, or Mach trap number
    uint64_t args[6];       // rdi, rsi, rdx, r10, r8, r9
} GhostMacDarwinSyscall;

static inline GhostMacDarwinSyscall ghostmac_decode_x86_64_syscall(const GhostMacX86_64Regs* r) {
    GhostMacDarwinSyscall sc;
    uint32_t raw = (uint32_t)(r->rax & 0xFFFFFFFFULL);
    sc.syscall_class = (raw & DARWIN_X86_64_SYSCALL_CLASS_MASK) >> DARWIN_X86_64_SYSCALL_CLASS_SHIFT;
    sc.number = (int32_t)(raw & DARWIN_X86_64_SYSCALL_NUM_MASK);
    sc.args[0] = r->rdi;
    sc.args[1] = r->rsi;
    sc.args[2] = r->rdx;
    sc.args[3] = r->r10;
    sc.args[4] = r->r8;
    sc.args[5] = r->r9;
    return sc;
}

static inline void ghostmac_apply_x86_64_result(
    GhostMacX86_64Regs* r,
    uint64_t ret0,
    uint64_t ret1,
    bool is_error
) {
    r->rax = ret0;
    r->rdx = ret1;
    if (is_error) {
        r->rflags |= X86_64_RFLAGS_CF;
    } else {
        r->rflags &= ~X86_64_RFLAGS_CF;
    }
}

#ifdef __cplusplus
}
#endif
