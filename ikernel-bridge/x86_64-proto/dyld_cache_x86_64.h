// SPDX-License-Identifier: GPL-3.0-or-later
// GhostMac Phase 4 (M4.2): macOS 10.13–10.15 dyld_shared_cache_x86_64(h) Loader &
// Darwin x86_64 struct stat64 / sysctl translation helpers.

#pragma once
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>

#ifdef __cplusplus
extern "C" {
#endif

// Standard macOS 10.13-10.15 x86_64 shared cache header ("dyld_v1  x86_64" / "dyld_v1 x86_64h")
typedef struct __attribute__((packed)) {
    char     magic[16];
    uint32_t mappingOffset;
    uint32_t mappingCount;
    uint32_t imagesOffset;
    uint32_t imagesCount;
    uint64_t dyldBaseAddress;
    uint64_t codeSignatureOffset;
    uint64_t codeSignatureSize;
    uint64_t slideInfoOffset;
    uint64_t slideInfoSize;
    uint64_t localSymbolsOffset;
    uint64_t localSymbolsSize;
    uint8_t  uuid[16];
} DyldCacheHeaderX86_64;

typedef struct __attribute__((packed)) {
    uint64_t address;
    uint64_t size;
    uint64_t fileOffset;
    uint32_t maxProt;
    uint32_t initProt;
} DyldCacheMappingInfo;

// Darwin x86_64 `struct stat64` (144 bytes, used by BSD #338 stat64 / #339 fstat64 / #340 lstat64)
typedef struct __attribute__((packed)) {
    int32_t  st_dev;
    uint16_t st_mode;
    uint16_t st_nlink;
    uint64_t st_ino;
    uint32_t st_uid;
    uint32_t st_gid;
    int32_t  st_rdev;
    int64_t  st_atimespec_sec;
    int64_t  st_atimespec_nsec;
    int64_t  st_mtimespec_sec;
    int64_t  st_mtimespec_nsec;
    int64_t  st_ctimespec_sec;
    int64_t  st_ctimespec_nsec;
    int64_t  st_birthtimespec_sec;
    int64_t  st_birthtimespec_nsec;
    int64_t  st_size;
    int64_t  st_blocks;
    int32_t  st_blksize;
    uint32_t st_flags;
    uint32_t st_gen;
    int32_t  st_lspare;
    int64_t  st_qspare[2];
} DarwinStat64;

static inline void linux_stat_to_darwin_stat64(const struct stat* src, DarwinStat64* dst) {
    memset(dst, 0, sizeof(*dst));
    dst->st_dev = (int32_t)src->st_dev;
    dst->st_mode = (uint16_t)src->st_mode;
    dst->st_nlink = (uint16_t)src->st_nlink;
    dst->st_ino = (uint64_t)src->st_ino;
    dst->st_uid = (uint32_t)src->st_uid;
    dst->st_gid = (uint32_t)src->st_gid;
    dst->st_rdev = (int32_t)src->st_rdev;
    dst->st_atimespec_sec = (int64_t)src->st_atim.tv_sec;
    dst->st_atimespec_nsec = (int64_t)src->st_atim.tv_nsec;
    dst->st_mtimespec_sec = (int64_t)src->st_mtim.tv_sec;
    dst->st_mtimespec_nsec = (int64_t)src->st_mtim.tv_nsec;
    dst->st_ctimespec_sec = (int64_t)src->st_ctim.tv_sec;
    dst->st_ctimespec_nsec = (int64_t)src->st_ctim.tv_nsec;
    dst->st_birthtimespec_sec = (int64_t)src->st_ctim.tv_sec;
    dst->st_birthtimespec_nsec = (int64_t)src->st_ctim.tv_nsec;
    dst->st_size = (int64_t)src->st_size;
    dst->st_blocks = (int64_t)src->st_blocks;
    dst->st_blksize = (int32_t)src->st_blksize;
}

typedef void (*ExecRangeAdder)(uint64_t start, uint64_t end);

// Maps a Catalina/Mojave dyld_shared_cache_x86_64(h) file and patches all `syscall` (0F 05) -> `ud2` (0F 0B)
static inline int map_dyld_shared_cache_x86_64(
    const char* cache_path,
    uint64_t* out_base_addr,
    ExecRangeAdder add_range
) {
    FILE* f = fopen(cache_path, "rb");
    if (!f) return -1;
    DyldCacheHeaderX86_64 hdr;
    if (fread(&hdr, 1, sizeof(hdr), f) != sizeof(hdr)) { fclose(f); return -1; }
    if (strncmp(hdr.magic, "dyld_v1", 7) != 0 || hdr.mappingCount == 0 || hdr.mappingCount > 16) {
        fclose(f);
        return -1;
    }

    DyldCacheMappingInfo maps[16];
    fseek(f, (long)hdr.mappingOffset, SEEK_SET);
    if (fread(maps, sizeof(DyldCacheMappingInfo), hdr.mappingCount, f) != hdr.mappingCount) {
        fclose(f);
        return -1;
    }

    int fd = fileno(f);
    *out_base_addr = maps[0].address;
    size_t total_patched = 0;

    for (uint32_t i = 0; i < hdr.mappingCount; ++i) {
        int prot = PROT_READ | ((maps[i].initProt & 2) ? PROT_WRITE : 0);
        int is_exec = (maps[i].initProt & 4) != 0;
        void* p = mmap((void*)(uintptr_t)maps[i].address, (size_t)maps[i].size,
                       is_exec ? (PROT_READ | PROT_WRITE) : prot,
                       MAP_PRIVATE | MAP_FIXED, fd, (off_t)maps[i].fileOffset);
        if (p == MAP_FAILED) { fclose(f); return -1; }
        if (is_exec) {
            uint8_t* b = (uint8_t*)p;
            if (add_range) add_range(maps[i].address, maps[i].address + maps[i].size);
            for (uint64_t k = 0; k + 1 < maps[i].size; ++k) {
                if (b[k] == 0x0F && b[k + 1] == 0x05) {
                    b[k] = 0x0F;
                    b[k + 1] = 0x0B;
                    ++total_patched;
                }
            }
            mprotect(p, (size_t)maps[i].size, PROT_READ | PROT_EXEC);
        }
    }
    fprintf(stderr, "[ikernel-x86_64] Mapped %s @0x%llx (%u mappings, %zu patched syscalls)\n",
            cache_path, (unsigned long long)*out_base_addr, hdr.mappingCount, total_patched);
    fclose(f);
    return 0;
}

#ifdef __cplusplus
}
#endif
