// Real x86_64 macOS Mach-O test binary (compiled on macOS with clang -arch x86_64)
// Executes genuine Darwin x86_64 syscalls:
//   - BSD getpid() (0x2000014)
//   - BSD write(1, msg, len) (0x2000004)
//   - BSD exit(0) (0x2000001)

.section __TEXT,__text,regular,pure_instructions
.globl _main
_main:
    // 1. Darwin BSD getpid() -> rax = 0x2000014
    movl $0x2000014, %eax
    syscall

    // 2. Darwin BSD write(1, msg, len) -> rax = 0x2000004
    movl $0x2000004, %eax
    movq $1, %rdi
    leaq msg(%rip), %rsi
    movq $(msg_end - msg), %rdx
    syscall

    // 3. Darwin BSD exit(0) -> rax = 0x2000001
    movl $0x2000001, %eax
    xorq %rdi, %rdi
    syscall
    ud2

.section __TEXT,__const
msg:
    .ascii "Hello from a REAL x86_64 macOS Mach-O running on Apple Silicon via GhostMac ikernel-x86_64!\n"
msg_end:
