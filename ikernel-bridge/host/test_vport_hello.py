#!/usr/bin/env python3
"""Cross-VM zero-copy pmem0 + virtio-serial gpu_link kHello/kOpen test (runs inside Debian ARM64)."""
import os
import struct

print("=== 1. Zero-copy /dev/pmem0 check ===")
with open("/dev/pmem0", "rb") as f:
    magic = f.read(16)
print("pmem0[0:16] =", magic)

print("=== 2. Cross-VM virtio-serial /dev/vport1p1 -> macOS M6 gpu-host ===")
fd = os.open("/dev/vport1p1", os.O_RDWR)

def rpc(op):
    req = struct.pack("<IIQQIIIIQ16Q", 0x4B4C4749, op, 0, 0, 0, 0, 0, 0, 65536, *([0] * 16))
    os.write(fd, struct.pack("<I", len(req)) + req)
    hdr = bytearray()
    while len(hdr) < 4:
        hdr.extend(os.read(fd, 4 - len(hdr)))
    (flen,) = struct.unpack("<I", hdr)
    buf = bytearray()
    while len(buf) < flen:
        buf.extend(os.read(fd, flen - len(buf)))
    rep = struct.unpack("<iIIIQQQQ16Q", buf[:176])
    return rep, bytes(buf[176:])

rep, extra = rpc(1)  # kHello
rec = struct.unpack("<IIQQQIII", extra[:44])
print(f"[kHello] result={rep[0]} struct_out={rep[2]} magic=0x{rec[0]:08x} wire={rec[1]} region={rec[2]>>20}MiB taken=0x{rec[4]:x}")

rep2, _ = rpc(2)  # kOpen
print(f"[kOpen]  result={rep2[0]} client={rep2[4]} key=0x{rep2[5]:x}")
os.close(fd)
