#!/usr/bin/env python3
"""Append the stock Nokia bootram trailer to an OpenWrt HDR2 kernel image.

The G-2425G bootbase picks a slot, then LZMA-unpacks that slot's trailer
(at 0x118 + kernel_len + rootfs_len, length hdr[0x9c]) to 0x81f00000 and
jumps into it with no checks; that bootram then loads the kernel. A slot
image without the trailer hangs. The trailer is Nokia code taken from the
owner's own backup, so the result must stay local (images/ is gitignored).

usage: add-bootram.py <openwrt-hdr2.bin> <stock-slot-dump.bin> <out.trx>
"""
import lzma, struct, sys, zlib

HL = 0x118
u32 = lambda b, o: struct.unpack_from("<I", b, o)[0]
jam = lambda p: (~zlib.crc32(p)) & 0xffffffff

def check(img, what):
    assert img[:4] == b"HDR2" and u32(img, 4) == HL, f"{what}: not a 0x118 HDR2 image"
    tl = u32(img, 8)
    assert tl <= len(img), f"{what}: total_len beyond file"
    assert jam(img[HL:tl]) == u32(img, 0xC), f"{what}: CRC mismatch"
    return tl

ow, stock, out = sys.argv[1:4]
o = open(ow, "rb").read()
s = open(stock, "rb").read()
check(s, "stock")
otl = check(o, "openwrt")
assert u32(o, 0x54) == 0 and u32(o, 0x9C) == 0, "openwrt image already has rootfs/trailer"
assert u32(o, 0x7C) == u32(s, 0x7C) == 0x80002000, "load address mismatch"

t_off = HL + u32(s, 0x50) + u32(s, 0x54)
t_len = u32(s, 0x9C)
trailer = s[t_off:t_off + t_len]
assert len(trailer) == t_len and trailer[0] == 0x5D, "stock trailer not LZMA"
boot = lzma.LZMADecompressor(format=lzma.FORMAT_ALONE).decompress(trailer)
print(f"stock trailer @{t_off:#x} len {t_len:#x} -> bootram {len(boot)} bytes")

klen = u32(o, 0x50)
assert otl == HL + klen

# Stock bootram rules (bootloader-slot-logic.md, reviewed): it copies the
# kernel to 0x80002000 + 4*len, len = (kernel_len + 0x10118) & ~0xffff,
# then decodes to 0x80002000 with its LZMA tables at 0x80002000 + 5*len.
# All of that must stay below the bootram itself at 0x81f00000.
MAX_KERNEL = 0x5F0000
blen = (klen + 0x10118) & ~0xFFFF
assert klen <= MAX_KERNEL, f"kernel_len {klen:#x} > {MAX_KERNEL:#x}: bootram would overwrite itself"
assert 0x80002000 + 5 * blen + 0x10000 <= 0x81F00000
props = o[HL]
lc, lp = props % 9, (props // 9) % 5
assert props < 225 and lc + lp <= 3, f"LZMA props {props:#x}: bootram needs lc+lp <= 3"
usize = struct.unpack_from("<Q", o, HL + 5)[0]
dec = lzma.LZMADecompressor(format=lzma.FORMAT_ALONE).decompress(o[HL:HL + klen])
assert usize == len(dec), f"LZMA header size {usize:#x} != real {len(dec):#x}"
assert usize <= 5 * blen - 276, "unpacked kernel too big for the bootram check"
print(f"bootram rules OK: kernel_len {klen:#x} (max {MAX_KERNEL:#x}), copy ends "
      f"{0x80002000 + 5 * blen:#x} < 0x81f00000, lc={lc} lp={lp}, unpacked {usize:#x}")
body = o[HL:HL + klen] + trailer
hdr = bytearray(o[:HL])
struct.pack_into("<I", hdr, 0x8, HL + len(body))
struct.pack_into("<I", hdr, 0x9C, t_len)
struct.pack_into("<I", hdr, 0xC, jam(body))
img = bytes(hdr) + body
check(img, "output")
# re-locate trailer the way the bootbase does and verify it unpacks to the same bootram
t2 = HL + u32(img, 0x50) + u32(img, 0x54)
assert lzma.LZMADecompressor(format=lzma.FORMAT_ALONE).decompress(img[t2:t2 + u32(img, 0x9C)]) == boot
open(out, "wb").write(img)
print(f"wrote {out}: total_len {len(img):#x} kernel_len {klen:#x} trailer_len {t_len:#x} crc {u32(img,0xC):#010x}")
