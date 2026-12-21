#!/usr/bin/env python3
"""Minimal gpu_link v1 client test over length-prefixed TCP (matching macOS gpu-host)."""
import socket
import struct
import sys

MAGIC = 0x4B4C4749  # "IGLK"
OP_HELLO = 1
OP_OPEN = 2
OP_SURFACE_RAM = 12

# struct Request { u32 magic, u32 op, u64 client, u64 key, u32 selector,
#                  u32 scalars_in, u32 scalars_out, u32 struct_in_size,
#                  u64 struct_out_max, u64 in[16] } -> 48 + 128 = 176 bytes
REQ_FMT = "<IIQQIIIIQ16Q"
# struct Reply { i32 result, u32 scalars_out, u32 struct_out_size, u32 reserved,
#                u64 client, u64 key, u64 map_offset, u64 map_size, u64 out[16] } -> 48 + 128 = 176 bytes
REP_FMT = "<iIIIQQQQ16Q"

def recv_exact(sock, n):
    buf = bytearray()
    while len(buf) < n:
        chunk = sock.recv(n - len(buf))
        if not chunk:
            raise EOFError("connection closed")
        buf.extend(chunk)
    return bytes(buf)

def rpc(sock, op, client=0, key=0, scalars_in=0, scalars_out=0, struct_out_max=65536, ins=None):
    arr = list(ins or []) + [0] * (16 - len(ins or []))
    req = struct.pack(REQ_FMT, MAGIC, op, client, key, 0, scalars_in, scalars_out, 0, struct_out_max, *arr[:16])
    sock.sendall(struct.pack("<I", len(req)) + req)
    (frame_len,) = struct.unpack("<I", recv_exact(sock, 4))
    payload = recv_exact(sock, frame_len)
    rep_sz = struct.calcsize(REP_FMT)
    rep = struct.unpack(REP_FMT, payload[:rep_sz])
    extra = payload[rep_sz:]
    return rep, extra

def main():
    port = int(sys.argv[1]) if len(sys.argv) > 1 else 19500
    s = socket.create_connection(("127.0.0.1", port), timeout=10)
    rep, extra = rpc(s, OP_HELLO)
    result, s_out, st_sz, _, cid, key, moff, msz = rep[:8]
    print(f"[kHello] result={result} struct_out_size={st_sz} extra_len={len(extra)}")
    if result == 0 and len(extra) >= 44:
        magic, wire_ver, reg_sz, feat, taken, feat_ext, dev_sz, vid_sz = struct.unpack("<IIQQQIII", extra[:44])
        print(f"  record magic=0x{magic:08x} wire_ver={wire_ver} region_size={reg_sz >> 20} MiB features=0x{feat:x} taken=0x{taken:x}")

    rep2, _ = rpc(s, OP_SURFACE_RAM, scalars_out=1)
    print(f"[kSurfaceRam] result={rep2[0]} size={rep2[8] >> 20} MiB")

    rep3, _ = rpc(s, OP_OPEN)
    print(f"[kOpen] result={rep3[0]} client={rep3[4]} key=0x{rep3[5]:x}")
    s.close()

if __name__ == "__main__":
    main()
