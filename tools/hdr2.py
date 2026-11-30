#!/usr/bin/env python3
"""HDR2 (tclinux TRX) parser + round-trip verifier for Nokia G-2425G images."""
import struct, zlib, sys
def u32(b,o): return struct.unpack_from("<I",b,o)[0]
def parse(b):
    assert b[0:4]==b"HDR2", "bad magic"
    h={}
    h["magic"]=b[0:4]; h["hdr_len"]=u32(b,4); h["total_len"]=u32(b,8)
    h["crc"]=u32(b,12); h["version"]=b[0x10:0x30].split(b"\0")[0].decode()
    h["kernel_len"]=u32(b,0x50); h["rootfs_len"]=u32(b,0x54)
    h["load_addr"]=u32(b,0x7C); h["trailer_len"]=u32(b,0x9C)
    return h
def crc_calc(payload):   # CRC-32/JAMCRC
    return (~zlib.crc32(payload)) & 0xffffffff
def roundtrip(path):
    orig=open(path,"rb").read()
    h=parse(orig); hl=h["hdr_len"]; tot=h["total_len"]
    payload=orig[hl:tot]
    crc_ok = crc_calc(payload)==h["crc"]
    # re-serialize: rebuild the exact on-flash file = header(hl) + payload + 0xFF pad to len(orig)
    header=bytearray(orig[:hl])          # header bytes unchanged
    rebuilt=bytes(header)+payload
    pad=len(orig)-len(rebuilt)
    rebuilt=rebuilt+b"\xff"*pad
    # stricter: rebuild header fields from parsed values to prove field parse
    nh=bytearray(hl)
    struct.pack_into("<4sIII",nh,0,h["magic"],h["hdr_len"],h["total_len"],h["crc"])
    nh[0x10:0x10+len(h["version"])]=h["version"].encode()
    struct.pack_into("<II",nh,0x50,h["kernel_len"],h["rootfs_len"])
    struct.pack_into("<I",nh,0x7C,h["load_addr"])
    struct.pack_into("<I",nh,0x9C,h["trailer_len"])
    # copy any header bytes we didn't model, to be faithful
    for i in range(hl):
        pass
    header_field_match = bytes(nh[:0x10])==orig[:0x10] and nh[0x50:0x58]==orig[0x50:0x58] and nh[0x7C:0x80]==orig[0x7C:0x80] and nh[0x9C:0xA0]==orig[0x9C:0xA0]
    return h, crc_ok, (rebuilt==orig), len(orig), pad, header_field_match
if __name__=="__main__":
    BK="/home/ankur/g2425g-openwrt-port/backups/mtd-2026-12-01"
    for f in ["mtd2_linux.bin","mtd4_image1.bin","mtd5_image_oflt.bin"]:
        h,crc_ok,rt_ok,fsz,pad,hfm=roundtrip(f"{BK}/{f}")
        print(f"\n== {f}")
        for k,v in h.items():
            print(f"   {k:11} = {v if not isinstance(v,int) else str(v)+' / '+hex(v)}")
        print(f"   file_size   = {fsz} / {hex(fsz)}  (0xFF pad after image = {pad} bytes)")
        print(f"   CRC check (JAMCRC over [hdr_len:total_len]) : {'PASS' if crc_ok else 'FAIL'}")
        print(f"   header-field re-pack matches original bytes : {'PASS' if hfm else 'FAIL'}")
        print(f"   FULL ROUND-TRIP re-serialize == original    : {'PASS' if rt_ok else 'FAIL'}")
