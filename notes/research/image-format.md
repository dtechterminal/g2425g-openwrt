# On-flash image formats — Nokia G-2425G (EN7528)

Offline analysis of the read-only MTD backup `backups/mtd-2026-12-01/`. No device
queried. Values marked **[V]** are byte-verified from the dumps; **[I]** are inferred
(convention + consistent byte evidence, not proven from loader code). No per-unit
secret (serial / MAC / key) appears in this report.

Parser + round-trip tool:
`tools/hdr2.py`
(run with `python3 -I`). It re-parses each HDR2 header, recomputes the CRC, re-serializes
the image and byte-compares to the original.

---

## 1. HDR2 / tclinux image container (mtd2, mtd4, mtd5)

All three image slots start with the ASCII magic `HDR2` and share one fixed-field,
little-endian header of **280 (0x118)** bytes, followed by payload:

```
payload layout = HDR2 header (0x118) | kernel (LZMA) | rootfs (squashfs) | trailer (LZMA)
```

Verified header fields (byte offsets within the header):

| off  | size | field          | meaning                                                        | evidence |
|------|------|----------------|----------------------------------------------------------------|----------|
|0x00  | 4    | magic          | `"HDR2"` (48 44 52 32)                                          | [V]      |
|0x04  | 4    | header_len     | 0x118 = 280                                                    | [V] LZMA `5d` starts exactly at 0x118 |
|0x08  | 4    | total_len      | whole image length = header+kernel+rootfs+trailer              | [V] 0xFF pad begins exactly at this offset (mtd2, mtd5) |
|0x0C  | 4    | crc            | CRC-32/JAMCRC of the payload (see below)                        | [V] reproduced on all 3 |
|0x10  |~32   | version        | model/build string, NUL-padded (e.g. `3FE49362IJJK17`)         | [V]      |
|0x50  | 4    | kernel_len     | length of the LZMA kernel segment                              | [V] = (squashfs offset − 0x118) exactly |
|0x54  | 4    | rootfs_len     | length of the squashfs segment                                 | [V] = squashfs superblock `bytes_used` |
|0x7C  | 4    | load_addr      | kernel load/entry address = 0x80002000                         | [V]      |
|0x9C  | 4    | trailer_len    | length of the appended LZMA trailer blob                       | [V] total_len = 0x118+kernel_len+rootfs_len+trailer_len |

Bytes 0x58–0x7B, 0x80–0x9B and 0xA0–0x117 are zero in all three images.

**Segment offsets** (relative to image start): kernel at 0x118; rootfs at
`0x118 + kernel_len`; trailer at `0x118 + kernel_len + rootfs_len`; 0xFF erase-padding
after `total_len`.

- Kernel segment: raw LZMA stream (props `5d`, dict 0x00800000, entry 0x80002000). **[V]**
- rootfs segment: squashfs v4 (`hsqs`), 128 KiB blocks, LZMA compression (id 2). **[V]**
- trailer segment: a second raw LZMA stream appended after squashfs (props `5d`,
  dict 8 MiB). Purpose = default-config / appended tclinux data; **[I]** (not decompressed).

### CRC coverage — exact byte range
`crc@0x0C = (~zlib.crc32(image[header_len : total_len])) & 0xFFFFFFFF`
i.e. **CRC-32/JAMCRC** (reflected, poly 0x04C11DB7, init 0xFFFFFFFF, **no final XOR**),
computed over `[0x118 : total_len]` — the kernel + rootfs + trailer, **excluding** the
280-byte header and the trailing 0xFF pad. Reproduced exactly for mtd2, mtd4, mtd5. **[V]**
There is a single CRC field; the header itself is not separately checksummed.

### Two slots side by side

| field        | mtd2_linux (image0)      | mtd4_image1 (image1)     | mtd5_image_oflt (factory) |
|--------------|--------------------------|--------------------------|---------------------------|
| version      | `3FE49362IJJK17`         | `3FE49362IJJK06`         | `3FE49107HJHK39`          |
| header_len   | 0x118                    | 0x118                    | 0x118                     |
| total_len    | 0x01AF9A2B (28,285,483)  | 0x01AF9878 (28,285,048)  | 0x00CE8B6E (13,536,110)   |
| crc          | 0xACFEC3D2 (PASS)        | 0x2A9926ED (PASS)        | 0x1CC41ADD (PASS)         |
| kernel_len   | 0x003960F9 (3,760,377)   | 0x00396268 (3,760,744)   | 0x003DCEF5 (4,050,677)    |
| rootfs_len   | 0x0174F474 (24,441,972)  | 0x0174F14E (24,441,166)  | 0x008F7F0A (9,404,170)    |
| trailer_len  | 0x000143A6 (82,854)      | 0x000143AA (82,858)      | 0x00013C57 (80,983)       |
| load_addr    | 0x80002000               | 0x80002000               | 0x80002000                |
| partition    | 34 MiB (0x2200000)       | 34 MiB (0x2200000)       | 15 MiB (0xF00000)         |

Differences are only the expected per-build ones (version string, and kernel/rootfs
segment lengths differing by a few hundred bytes between the two near-identical builds).
Both active slots use identical header geometry; an installer must set kernel_len,
rootfs_len, trailer_len, total_len and the CRC per its own payload.

### Round-trip proof
Running `tools/hdr2.py` (python3 -I):
- **mtd2_linux: FULL round-trip PASS** — re-serialized `header(0x118) + payload + 0xFF pad`
  is byte-identical to the original 34 MiB file; header-field re-pack and CRC also PASS.
- mtd5_image_oflt: FULL round-trip PASS.
- mtd4_image1: header re-pack + CRC PASS, but full-file compare **FAILS** — **not a parser
  bug**: bytes `0x01AF9878`–`0x01AFBFFF` (within 128 KiB erase-block 215, right after the
  valid image) hold stale data from a previous firmware instead of 0xFF (10,084 non-FF bytes,
  1 erase block). The inactive slot was never fully re-erased; the boot path reads only
  `[0 : total_len]`, so this is cosmetic. **[V]**

---

## 2. Slot-selection flags — mtd10 (flag) and mtd11 (flagback)

`mtd10_flag.bin` and `mtd11_flagback.bin` are **byte-identical** (`cmp` → identical);
flagback is a redundant mirror of flag. **[V]** Layout, as little-endian 32-bit words:

| off   | word          | value | field (**[I]** names / meaning) |
|-------|---------------|-------|---------------------------------|
|0x00   | w0            | 0     | committed image index (0 = image0) |
|0x04   | w1            | 0     | next_active image index (0 = image0) |
|0x08   | w2            | 1     | img0_valid (= 1, image0 present/valid) |
|0x0C   | w3            | 1     | img1_valid (= 1, image1 present/valid) |
|0x10   | w4            | 0     | boot_fail_num (0 = last boot healthy) |
|0x14   | w5            | 0     | reserved / secondary counter |
|0x18   | 16 bytes      | ascii | image0 version `3FE49362IJJK17` (matches mtd2) |
|0x28   | 16 bytes      | ascii | image1 version `3FE49362IJJK06` (matches mtd4) |
|0x38   | 4             | FFFF… | gap |
|0x3C   | string        | ascii | bootbase stamp `Bootbase1.1-Aug-11-2023--14:13:56` |

**Byte evidence [V]:** exactly two words equal 1 (w2,w3) and four equal 0. The two `1`s
pair naturally with the two images that both carry a valid HDR2 (both slots verified in §1),
so w2/w3 = img0_valid/img1_valid. The embedded version strings at 0x18/0x28 match mtd2/mtd4
in order (image0 then image1), fixing the image-index convention. The remaining zero words
are the active/commit selector(s) and the fail counter; this unit booted image0 (`IJJK17`),
which is consistent with selector = 0.

**[I] The exact field order (which zero is commit vs next_active vs boot_fail_num) is not
proven** — no code that reads this structure is present in the dumps (mtd0 is first-stage
DRAM-init only; the flag-reading stage is an internal bootrom / second-stage not in the
backup, and a strings search of mtd0/rootfs/data found no field names).

**Loader behaviour (convention, [I]):** the first-stage/ROM loader reads `flag`, falling
back to `flagback` if `flag` is erased/corrupt; selects the image given by the active/commit
word; verifies that slot's HDR2 (magic + CRC per §1); if the selected image fails to boot
(watchdog reset before the system marks success), the loader increments `boot_fail_num` and,
after a threshold of consecutive failures, switches `next_active` to the other `*_valid`
image. `boot_fail_num` is incremented by a failed/watchdog-reset boot and cleared once
userspace confirms a good boot.

---

## 3. romfile (mtd1) and image_oflt (mtd5)

- **mtd1_romfile.bin:** entirely `0xFF` (262,144 bytes, 0 non-FF). **No header, no version —
  the romfile partition is erased/empty on this unit.** **[V]** (Normally the stock
  config-defaults store; blank here. Keep the partition reserved — bootloader/stock expect it.)
- **mtd5_image_oflt.bin:** a factory HDR2 image (recovery/golden). Version string only:
  **`3FE49107HJHK39`**. Full HDR2 fields in §1, CRC PASS. **[V]**

---

## 4. Install guidance: keep-intact vs repurposable ranges

Offsets below are **[I]**, derived by summing the `proc_mtd` sizes in order (fixed linear
layout, mtd3 nested inside mtd2); not cross-checked against a DTS/bootloader partition table.
The 14 partitions span 0x0–0x0DCC0000 (220 MiB) of the 256 MiB SPI-NAND; the remaining
~36 MiB is reserved (BMT/factory, not exposed as MTD). **Per-unit data in ri/riback/bosa is
unrecoverable if erased — back it up and never write it blind.**

### MUST keep byte-intact (stock boot + recovery)

| mtd  | name        | offset (**[I]**) | size      | why |
|------|-------------|------------------|-----------|-----|
| mtd0 | bootloader  | 0x00000000       | 256 KiB   | first-stage loader (EN7528 DRAM init + boot). Bricks if lost. |
| mtd1 | romfile     | 0x00040000       | 256 KiB   | config-defaults store (blank now, but reserved/expected). |
| mtd5 | image_oflt  | 0x04480000       | 15 MiB    | factory recovery image `3FE49107HJHK39`. Keep for fallback. |
| mtd9 | bosa        | 0x06D80000       | 256 KiB   | GPON BOSA/optics calibration (per-unit). Unrecoverable. |
| mtd10| flag        | 0x06DC0000       | 256 KiB   | boot slot-selection flags. |
| mtd11| flagback    | 0x06E00000       | 256 KiB   | mirror of flag. |
| mtd12| ri          | 0x06E40000       | 256 KiB   | identity/radio info: GPON serial, MACs, WiFi cal. Per-unit, unrecoverable. |
| mtd13| riback      | 0x06E80000       | 256 KiB   | mirror of ri. |

(flag/flagback are "keep" but are the mechanism OpenWrt must *understand and set correctly*
to boot its own slot — not bytes to preserve verbatim once a slot layout is chosen.)

### Safe to repurpose for OpenWrt

| mtd  | name        | offset (**[I]**) | size      | note |
|------|-------------|------------------|-----------|------|
| mtd2 | linux       | 0x00080000       | 34 MiB    | image0: kernel+rootfs → OpenWrt firmware slot. |
| mtd3 | rootfs      | (nested in mtd2) | ~30 MiB   | dynamic view of the squashfs inside mtd2; same region. |
| mtd4 | image1      | 0x02280000       | 34 MiB    | image1: second slot → OpenWrt or dual-boot. |
| mtd6 | config      | 0x05380000       | 8 MiB     | UBIFS user config → OpenWrt overlay/ubi. |
| mtd7 | log         | 0x05B80000       | 12 MiB    | UBIFS logs → repurposable. |
| mtd8 | extfs       | 0x06780000       | 6 MiB     | UBIFS → repurposable. |
| mtd14| data        | 0x06EC0000       | 110 MiB   | large user data → OpenWrt overlay/storage. |

---

## Appendix — verified facts summary
- HDR2 header = 280 B fixed, LE; single CRC field = CRC-32/JAMCRC over `[0x118:total_len]`. [V]
- total_len = 0x118 + kernel_len + rootfs_len + trailer_len; 0xFF pad follows. [V]
- Images carry 3 payload segments (LZMA kernel, squashfs rootfs, LZMA trailer). [V]
- flag == flagback; two version strings + bootbase stamp embedded. [V]
- romfile = all 0xFF (empty). [V]
- mtd2 round-trips to an exact byte match (parser correctness proven). [V]
