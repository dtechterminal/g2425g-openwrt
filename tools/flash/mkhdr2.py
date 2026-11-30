#!/usr/bin/env python3
"""Build a synthetic HDR2 image for tests (no real firmware content).

usage: python3 -I mkhdr2.py OUT KERNEL_LEN ROOTFS_LEN TRAILER_LEN [opts]
opts: --version S --seed N --bad-crc --bad-magic --hdr-len N --load-addr N
      --total-delta N (corrupt total_len) --junk-hdr (nonzero reserved byte)
      --trailer-byte N (first trailer byte, default 0x5d = LZMA props)
"""
import os, random, struct, sys
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
from hdr2 import crc_calc, parse  # tools/hdr2.py

HL = 0x118

def build(klen, rlen, tlen, version="OPENWRT-TEST", seed=1, load=0x80002000, t0=0x5d):
    r = random.Random(seed)
    # LZMA-looking kernel header: props 0x6d (lc1 lp2 pb2), dict 8 MiB, size
    kern = bytes([0x6d]) + struct.pack("<IQ", 0x800000, klen * 3) + r.randbytes(max(0, klen - 13))
    kern = kern[:klen]
    trl = (bytes([t0]) + r.randbytes(max(0, tlen - 1)))[:tlen]  # LZMA-props-looking trailer
    payload = kern + r.randbytes(rlen) + trl
    h = bytearray(HL)
    struct.pack_into("<4sII", h, 0, b"HDR2", HL, HL + len(payload))
    h[0x10:0x10 + len(version)] = version.encode()
    struct.pack_into("<II", h, 0x50, klen, rlen)
    struct.pack_into("<I", h, 0x7C, load)
    struct.pack_into("<I", h, 0x9C, tlen)
    struct.pack_into("<I", h, 0x0C, crc_calc(payload))
    return h, payload

def main(a):
    out, klen, rlen, tlen = a[0], int(a[1], 0), int(a[2], 0), int(a[3], 0)
    opts = a[4:]
    def opt(name, conv=str, default=None):
        return conv(opts[opts.index(name) + 1]) if name in opts else default
    h, payload = build(klen, rlen, tlen, opt("--version", str, "OPENWRT-TEST"),
                       opt("--seed", int, 1), opt("--load-addr", lambda x: int(x, 0), 0x80002000),
                       opt("--trailer-byte", lambda x: int(x, 0), 0x5d))
    if "--bad-crc" in opts:
        h[0x0C] ^= 0x01
    if "--bad-magic" in opts:
        h[0:4] = b"HDR3"
    if "--hdr-len" in opts:
        struct.pack_into("<I", h, 4, opt("--hdr-len", lambda x: int(x, 0)))
    if "--total-delta" in opts:
        struct.pack_into("<I", h, 8, struct.unpack_from("<I", h, 8)[0] + opt("--total-delta", int))
    if "--junk-hdr" in opts:
        h[0x60] = 0x42
    img = bytes(h) + payload
    if not any(o in opts for o in ("--bad-magic", "--bad-crc", "--hdr-len", "--total-delta", "--junk-hdr")):
        p = parse(img)
        assert crc_calc(img[HL:p["total_len"]]) == p["crc"]
    with open(out, "wb") as f:
        f.write(img)

if __name__ == "__main__":
    main(sys.argv[1:])
