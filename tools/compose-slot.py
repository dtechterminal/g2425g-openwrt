#!/usr/bin/env python3
"""Build a G-2425G slot image from an OpenWrt factory.bin.

factory.bin = HDR2 header + LZMA kernel, padding to UBI_OFF (7 MiB),
then the UBI image (squashfs rootfs + rootfs_data). The bootloader needs
the stock bootram trailer right after the kernel; that trailer is Nokia
code taken from the owner's own slot backup, so it is inserted here
(by add-bootram.py) and the result stays local (images/ is gitignored).

usage: compose-slot.py <factory.bin> <stock-slot-dump.bin> <out.bin>
"""
import os, struct, subprocess, sys, tempfile

UBI_OFF = 7 << 20
SLOT = 0x2200000
HERE = os.path.dirname(os.path.abspath(__file__))
u32 = lambda b, o: struct.unpack_from("<I", b, o)[0]

factory, stock, out = sys.argv[1:4]
f = open(factory, "rb").read()
assert f[:4] == b"HDR2", "factory.bin does not start with HDR2"
tl = u32(f, 8)
assert tl <= UBI_OFF, f"HDR2 part {tl:#x} reaches into UBI at {UBI_OFF:#x}"
# pad-to fills with 0x00; the gap is rebuilt as 0xff (erased flash) below
assert set(f[tl:UBI_OFF]) <= {0x00, 0xff}, "unexpected data between kernel and UBI"
assert f[UBI_OFF:UBI_OFF + 4] == b"UBI#", "no UBI EC header at 7 MiB"
with tempfile.TemporaryDirectory() as d:
    k, kb = os.path.join(d, "k.bin"), os.path.join(d, "kb.bin")
    open(k, "wb").write(f[:tl])
    subprocess.run([sys.executable, "-I", os.path.join(HERE, "add-bootram.py"),
                    k, stock, kb], check=True)
    kb = open(kb, "rb").read()
assert len(kb) <= UBI_OFF, f"kernel+bootram {len(kb):#x} reaches into UBI"
img = kb + b"\xff" * (UBI_OFF - len(kb)) + f[UBI_OFF:]
assert len(img) <= SLOT, f"image {len(img):#x} larger than the slot {SLOT:#x}"
open(out, "wb").write(img)
print(f"wrote {out}: kernel+bootram {len(kb):#x}, UBI {len(f) - UBI_OFF:#x} "
      f"at {UBI_OFF:#x}, total {len(img):#x} of {SLOT:#x}")
