// SPDX-License-Identifier: GPL-3.0-or-later
// GhostMac Phase 4 (Route 2) Prototype:
// Parses x86_64 Mach-O / Fat universal binaries, extracts LC_SEGMENT_64 & LC_MAIN,
// counts x86_64 `syscall` (0x0F 0x05) sites in __TEXT, and self-tests x86_64_abi.h.

#include <stdio.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include "x86_64_abi.h"

#define MH_MAGIC_64 0xFEEDFACFu
#define FAT_MAGIC   0xCAFEBABEu
#define FAT_CIGAM   0xBEBAFECAu
#define LC_SEGMENT_64 0x19u
#define LC_MAIN       0x80000028u

static uint32_t bswap32(uint32_t v) {
    return ((v & 0xFFu) << 24) | ((v & 0xFF00u) << 8) | ((v >> 8) & 0xFF00u) | ((v >> 24) & 0xFFu);
}

typedef struct {
    uint32_t magic;
    uint32_t cputype;
    uint32_t cpusubtype;
    uint32_t filetype;
    uint32_t ncmds;
    uint32_t sizeofcmds;
    uint32_t flags;
    uint32_t reserved;
} MachHeader64;

typedef struct {
    uint32_t cmd;
    uint32_t cmdsize;
} LoadCommand;

typedef struct {
    uint32_t cmd;
    uint32_t cmdsize;
    char segname[16];
    uint64_t vmaddr;
    uint64_t vmsize;
    uint64_t fileoff;
    uint64_t filesize;
    uint32_t maxprot;
    uint32_t initprot;
    uint32_t nsects;
    uint32_t flags;
} SegmentCommand64;

static int self_test_abi(void) {
    GhostMacX86_64Regs regs = {0};
    // Test BSD write(1, buf, 12): class=2 (0x2000000), num=4
    regs.rax = (DARWIN_SYSCALL_CLASS_UNIX << 24) | 4u;
    regs.rdi = 1;
    regs.rsi = 0x100004000ULL;
    regs.rdx = 12;
    GhostMacDarwinSyscall sc = ghostmac_decode_x86_64_syscall(&regs);
    if (sc.syscall_class != DARWIN_SYSCALL_CLASS_UNIX || sc.number != 4 || sc.args[0] != 1 || sc.args[2] != 12) {
        fprintf(stderr, "ABI test failed: BSD decode mismatch\n");
        return 1;
    }
    ghostmac_apply_x86_64_result(&regs, 12, 0, false);
    if (regs.rax != 12 || (regs.rflags & X86_64_RFLAGS_CF) != 0) {
        fprintf(stderr, "ABI test failed: success CF clear mismatch\n");
        return 1;
    }
    ghostmac_apply_x86_64_result(&regs, 2 /* ENOENT */, 0, true);
    if (regs.rax != 2 || (regs.rflags & X86_64_RFLAGS_CF) == 0) {
        fprintf(stderr, "ABI test failed: error CF set mismatch\n");
        return 1;
    }

    // Test Mach mach_msg_trap (31): class=1 (0x1000000)
    regs.rax = (DARWIN_SYSCALL_CLASS_MACH << 24) | 31u;
    sc = ghostmac_decode_x86_64_syscall(&regs);
    if (sc.syscall_class != DARWIN_SYSCALL_CLASS_MACH || sc.number != 31) {
        fprintf(stderr, "ABI test failed: Mach decode mismatch\n");
        return 1;
    }
    printf("[x86_64_macho_probe] Darwin x86_64 ABI self-test PASSED.\n");
    return 0;
}

static int probe_macho(const char* path) {
    FILE* f = fopen(path, "rb");
    if (!f) { perror("fopen"); return 1; }
    fseek(f, 0, SEEK_END);
    long sz = ftell(f);
    fseek(f, 0, SEEK_SET);
    if (sz <= 0 || sz > 256 * 1024 * 1024) { fclose(f); return 1; }
    uint8_t* data = (uint8_t*)malloc((size_t)sz);
    if (!data) { fclose(f); return 1; }
    if (fread(data, 1, (size_t)sz, f) != (size_t)sz) { free(data); fclose(f); return 1; }
    fclose(f);

    uint32_t magic = 0;
    memcpy(&magic, data, 4);
    size_t slice_off = 0, slice_size = (size_t)sz;

    if (magic == FAT_CIGAM || magic == FAT_MAGIC) {
        uint32_t nfat = 0;
        memcpy(&nfat, data + 4, 4);
        if (magic == FAT_CIGAM) nfat = bswap32(nfat);
        bool found = false;
        for (uint32_t i = 0; i < nfat && 8 + (i + 1) * 20 <= (size_t)sz; ++i) {
            uint32_t cputype, off, ssz;
            memcpy(&cputype, data + 8 + i * 20 + 0, 4);
            memcpy(&off,     data + 8 + i * 20 + 8, 4);
            memcpy(&ssz,     data + 8 + i * 20 + 12, 4);
            if (magic == FAT_CIGAM) {
                cputype = bswap32(cputype);
                off = bswap32(off);
                ssz = bswap32(ssz);
            }
            if (cputype == MACHO_CPU_TYPE_X86_64) {
                slice_off = off;
                slice_size = ssz;
                found = true;
                break;
            }
        }
        if (!found) {
            printf("[x86_64_macho_probe] %s: no x86_64 slice in Fat binary\n", path);
            free(data);
            return 1;
        }
    }

    if (slice_off + sizeof(MachHeader64) > (size_t)sz) { free(data); return 1; }
    MachHeader64 hdr;
    memcpy(&hdr, data + slice_off, sizeof(hdr));
    if (hdr.magic != MH_MAGIC_64 || hdr.cputype != MACHO_CPU_TYPE_X86_64) {
        printf("[x86_64_macho_probe] %s: not an x86_64 Mach-O (magic=0x%x cpu=0x%x)\n", path, hdr.magic, hdr.cputype);
        free(data);
        return 1;
    }

    printf("[x86_64_macho_probe] %s: x86_64 Mach-O slice @0x%zx (%zu bytes, %u load cmds)\n",
           path, slice_off, slice_size, hdr.ncmds);

    size_t pos = slice_off + sizeof(MachHeader64);
    size_t syscall_sites = 0;
    for (uint32_t i = 0; i < hdr.ncmds && pos + sizeof(LoadCommand) <= slice_off + slice_size; ++i) {
        LoadCommand lc;
        memcpy(&lc, data + pos, sizeof(lc));
        if (lc.cmdsize < sizeof(LoadCommand)) break;
        if (lc.cmd == LC_SEGMENT_64 && lc.cmdsize >= sizeof(SegmentCommand64)) {
            SegmentCommand64 seg;
            memcpy(&seg, data + pos, sizeof(seg));
            printf("  SEG %-16.16s vm=0x%llx..0x%llx file=0x%llx (%llu bytes)\n",
                   seg.segname,
                   (unsigned long long)seg.vmaddr,
                   (unsigned long long)(seg.vmaddr + seg.vmsize),
                   (unsigned long long)seg.fileoff,
                   (unsigned long long)seg.filesize);
            if (strncmp(seg.segname, "__TEXT", 6) == 0 && seg.fileoff + seg.filesize <= slice_size) {
                const uint8_t* p = data + slice_off + seg.fileoff;
                for (uint64_t k = 0; k + 1 < seg.filesize; ++k) {
                    if (p[k] == 0x0F && p[k + 1] == 0x05) ++syscall_sites;
                }
            }
        } else if (lc.cmd == LC_MAIN && lc.cmdsize >= 16) {
            uint64_t entryoff = 0;
            memcpy(&entryoff, data + pos + 8, 8);
            printf("  LC_MAIN entryoff=0x%llx\n", (unsigned long long)entryoff);
        }
        pos += lc.cmdsize;
    }
    printf("  Scanned __TEXT: %zu candidate `syscall` (0F 05) sites\n", syscall_sites);
    free(data);
    return 0;
}

int main(int argc, char** argv) {
    if (self_test_abi() != 0) return 1;
    if (argc > 1) {
        return probe_macho(argv[1]);
    }
    return 0;
}
