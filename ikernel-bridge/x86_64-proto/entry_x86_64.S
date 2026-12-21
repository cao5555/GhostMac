// SPDX-License-Identifier: GPL-3.0-or-later
// GhostMac Phase 4 (M4.1): x86_64 guest entry trampoline.
// Transfers execution from ikernel-linux-x86_64 into a loaded x86_64 Mach-O entry point
// with a Darwin-aligned stack (16-byte aligned before call / 8-byte at _start).

.text
.global ghostmac_x86_64_enter_guest
.type ghostmac_x86_64_enter_guest, @function

// void ghostmac_x86_64_enter_guest(uint64_t entry_rip, uint64_t guest_rsp, int argc, char** argv)
// SysV x86_64 args: rdi = entry_rip, rsi = guest_rsp, rdx = argc, rcx = argv
ghostmac_x86_64_enter_guest:
    mov %rsi, %rsp
    // Pass (argc, argv) in (rdi, rsi) for LC_MAIN C entry points as well as stack-based _start
    mov %rdi, %r11
    mov %rdx, %rdi
    mov %rcx, %rsi
    xor %rdx, %rdx
    xor %rcx, %rcx
    xor %rax, %rax
    jmp *%r11
.size ghostmac_x86_64_enter_guest, .-ghostmac_x86_64_enter_guest

.section .note.GNU-stack,"",@progbits
