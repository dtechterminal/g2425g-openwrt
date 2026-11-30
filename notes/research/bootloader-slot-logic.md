# G-2425G bootloader: boot-slot selection, fallback and kernel load path

Offline reverse engineering only; no device access. Date: 2026-12-01.

Inputs:
- **bootbase**: the LZMA-decompressed second stage from mtd0 (`mtd0_lzma_20000.bin`, 280880 B, runs at
  0x83fb0000; banner `Bootbase1.1-Aug-11-2023--14:13:56`). Addresses `0x83fb....` below refer to it.
- **bootram**: the LZMA "trailer" of the slot-B image (`mtd4_image1.bin`, located at
  `0x118 + kernel_len + rootfs_len` with length `hdr[0x9c]`). It decompresses to 268816 B and is linked at
  0x81f00000. Addresses `0x81f0....` below refer to it. I added it because the bootbase autoboot path does
  not load the kernel. It loads this per-image bootram, and the bootram loads the kernel (see section 0).
- Flag records in `backups/mtd-2026-12-01/mtd10_flag.bin` and `mtd11_flagback.bin`. Both currently hold
  `{0,0,1,1,0,0,...}`.

Tags: **[V]** means I read it directly in the disassembly at the cited addresses. **[I]** means it is inferred.

---

## 0. Overall boot chain [V]

```
main 0x83fb7be0 -> init 0x83fbb668 ... 0x83fbbdf8 jal 0x83fbb540   (OperatorID VIET/PSFU/PTXX -> boot at once via 0x83fb87ac)
                -> countdown loop; on timeout 0x83fbbff0 jal 0x83fb9310 (serial-disable policy)
                                               0x83fbbff8 jal 0x83fb94dc (AUTOBOOT)
0x83fb94dc  bootbase autoboot:
     slot = boot_flag_update()  [0x83fb8510, READ-MODIFY-WRITE of the flag record]
     read slot header: bootram_size=hdr+0x9c, kernel_len=hdr+0x50, rootfs_len=hdr+0x54
     LZMA-decompress slot's trailer ("bootram") -> 0x81f00000, flush cache, *(0xbfbf0100)=0, jump 0x81f00000
bootram (from the selected slot) main 0x81f07be0 ... autoboot 0x81f0bdd8 jal 0x81f085a8 (kernel loader)
0x81f085a8  kernel loader:
     slot = boot_flag_read()    [0x81f083bc, READ-ONLY: returns w5 "active", or 2 if OperatorID=="9999"]
     load kernel LZMA from that slot, decompress to decompAddr, flush, *(0xbfbf0100)=0, jump
```
The bootbase also contains its own copy of the kernel loader (0x83fb87ac). It is identical in structure to
0x81f085a8 but calls the read-modify-write 0x83fb8510. It is reached only through the `go` command
(handler 0x83fb21a8, command table at 0x83fe6f08) and through the init path for OperatorID VIET/PSFU/PTXX
(0x83fbb540 -> 0x83fbb654). Normal autoboot does not use it.

---

## 1. Boot-flag function: `0x83fb8510` (bootbase) [V]

Record: 124 (0x7c) bytes, read into `rec` at sp+68. The word names below come from the strings each word
is printed with at 0x83fb86cc..0x83fb8728 (`%%commit`=w0, `%%next_active`=w1, `%%active`=w5,
`%%image0_is_valid`=w2, `%%image1_is_valid`=w3, `%%boot_fail_num`=w4). The `leave bootloader-image0/1`
prints at 0x83fb86b0/0x83fb86c0 use w2/w3.

Helpers:
- `read_flags(len, &retlen, buf)` = 0x83fbf13c. It reads 0x6dc0000. If that fails it prints
  `flash_read error(ASB_FLAG_OFFSET)`, memsets the buffer and reads 0x6e00000. It returns -1 only if both
  reads fail. There is no magic or CRC check on the record.
- `write_flags(addr, len, &retlen, buf)` = 0x83fbf218. It erases (0x83fbedc0) and then writes (0x83fbf014).
- `ri_get` = 0x83fcc058, which reads the RI key "OperatorID".

```c
int boot_flag_update(void)                     /* 0x83fb8510 */
{
    char opid[32] = {0};                       /* sp+16 */
    u32  rec[31]; memset(rec, 0, 124);         /* 0x83fb8554; w0..w5 = rec[0..5] */
    int  ret;

    if (read_flags(124, &retlen, rec) == -1) {               /* 0x83fb8564 */
        printf("%s : read_flag_flash error", __func__);
        return -1;                                           /* 0x83fb858c: NOTHING written */
    }
    if (ri_get("OperatorID", opid) != 0)                     /* 0x83fb85b8 */
        printf("read OpreatorID error = %s", opid);
    else
        printf("read OpreatorID succeed = %s", opid);

    if (strcmp(opid, "9999") == 0) {                         /* 0x83fb85f0..0x83fb861c ("9999"@0x83ff2040) */
        rec.active /*w5*/ = 2;  ret = 2;                     /* 0x83fb8624..0x83fb8630 */
        goto print_and_write;                                /* boot_fail_num NOT incremented */
    }

    rec.boot_fail_num /*w4*/ += 1;                           /* 0x83fb8634 */
    if (rec.boot_fail_num >= 9) {                            /* 0x83fb863c slti 9 (signed) */
        if (rec.next_active /*w1*/ == 0) {                   /* 0x83fb864c */
            rec.next_active = 1; rec.commit /*w0*/ = 1;
            rec.image1_is_valid /*w3*/ = 1; rec.image0_is_valid /*w2*/ = 0;
        } else {                                             /* 0x83fb8668 */
            rec.next_active = 0; rec.commit = 0;
            rec.image0_is_valid = 1; rec.image1_is_valid = 0;
        }
        rec.boot_fail_num = 0;                               /* 0x83fb8678 */
    }
    ret = rec.next_active;                                   /* s0 = w1 (0x83fb8644 / 0x83fb867c) */
    rec.active /*w5*/ = ret;                                 /* 0x83fb8680 */
    if (ret != rec.commit) {                                 /* 0x83fb8688: one-shot trial */
        if (ret == 0) { rec.next_active = 1; rec.commit = 1; }   /* 0x83fb8698/0x83fb86a0 */
        else          { rec.next_active = 0; rec.commit = 0; }   /* 0x83fb86a4/0x83fb86a8 */
    }
    printf("leave bootloader-image0_is_valid = %d", rec.image0_is_valid);
    printf("leave bootloader-image1_is_valid = %d", rec.image1_is_valid);
print_and_write:
    printf("%%commit/%%next_active/%%active/%%image0_is_valid/%%image1_is_valid/%%boot_fail_num ...");
    if (write_flags(0x6dc0000, 124, &retlen, rec) == -1)     /* 0x83fb8738 */
        printf("%s : write_flags(ASB_FLAG_OFFSET) error", __func__);   /* continues */
    if (write_flags(0x6e00000, 124, &retlen, rec) == -1) {   /* 0x83fb876c */
        printf("%s : write_flags(ASB_FLAGBACK_OFFSET) error", __func__);
        return -1;
    }
    return ret;
}
```
Words 6..30 are read and written back unchanged. In the backup they contain version strings such as
`3FE49362IJJK17` and `...JK06`.

Note: image0_is_valid and image1_is_valid are only written here. Nothing on the boot path reads them to
make a decision.

## 2. Return value and how it maps to flash [V]

The function returns 0, 1, 2 or -1. Caller 0x83fb94dc (0x83fb9520 `jal`, then 0x83fb9528..0x83fb95c8 and
0x83fb98cc..0x83fb9964):

| ret | header base used | trailer (bootram) source | print |
|---|---|---|---|
| 0 | `flashbase + offset_of("tclinux")` (globals 0x83ff495c and 0x83ff4960; 0x83fd2c50 looks up "tclinux" in the partition table) = 0x80000 [I: value from proc_mtd layout] | hard-coded 0x80000 (0x83fb98d8) | `#######select0` |
| 1 | 0x2280000 (0x83fb9580) | 0x2280000 (0x83fb9904) | `#######select1` |
| 2 | 0x4480000 (0x83fb95a0) | 0x4480000 (0x83fb9934) | `#######select2(OFLT)` |
| other (-1) | same as 0 (0x83fb95a4) | 0x80000 (delay slot 0x83fb9928) | select0 |

In the bootram, the kernel loader 0x81f085a8 gets its slot from 0x81f083bc. That function returns
`strcmp(opid,"9999") ? rec.w5 : 2` (0x81f08528..0x81f08530) and **writes nothing**. On a read error it
returns -1. The loader then maps 0 to the global slot-A base, 1 to 0x2280000 (0x81f08cc4..), 2 to
0x4480000 (0x81f08e34..), and anything else to the slot-A base (0x81f08ef4..). The kernel therefore comes
from the same slot whose bootram was started. The bootbase records that slot in w5 before handing over.

**Flag read error:** the bootbase does not write the record and boots slot A's bootram. The bootram's
read probably also fails, which gives -1 and therefore the slot-A kernel. If only the second (backup)
write fails, the bootbase returns -1 and boots slot A, although the record may already say another slot
(edge case).

## 3. Worked examples (assuming OperatorID != "9999") [V from the code above]

**Record `{w0=0,w1=1,w2=1,w3=1,w4=0,w5=0}`** (commit=A, next_active=B):
- This power-on: w4 becomes 1 (<9). ret = w1 = 1, so w5 = 1. Because 1 != commit(0), the record is set to
  next_active=0 and commit=0. **Slot B boots.** Written before anything is loaded:
  `{0,0,1,1,1,1}`.
- Next power-on, if nothing changes the record: w1=0 equals w0=0, w4 becomes 2. **Slot A boots.** Written:
  `{0,0,1,1,2,0}`.
- This is a **one-shot trial**. Slot B gets exactly one boot, and any later reset or power-cycle returns
  to the committed slot unless the running OS commits B (sets commit=1 and next_active=1).

**Record `{0,0,1,1,0,0}`** (the current state on the device):
- This power-on: **slot A**. Written `{0,0,1,1,1,0}`.
- Next power-on: **slot A**. Written `{0,0,1,1,2,0}`.

## 4. boot_fail_num and OperatorID [V, except where marked]

- boot_fail_num (w4) is incremented on **every** bootbase run (every power-on or reset, and also the
  `go` command). It is not tied to any failure detection.
- When the incremented value is >= 9, the bootbase flips to the other slot relative to **next_active**.
  It flips commit as well, so the change is permanent. It marks the old slot invalid and the new one valid,
  and resets w4 to 0. In practice, a stored w4 of 8 at power-on means this boot switches. Starting from 0,
  the 9th consecutive boot without a reset of the counter switches slots.
- Stock Linux clears the counter: `/etc/init.d/rcS:145` runs `/usr/exe/clean_boot_fail_counter.sh`, which
  waits 70 s and then runs `/usr/exe/Imagetool update` ("prepare to reset boot_fail_num" /
  "reset boot_fail_num = 0 done"). [V for the script text; I for exactly what Imagetool writes]
  **Consequence:** an OS that never clears w4 is moved to the other slot on every 9th boot.
- OperatorID (RI key, read at 0x83fb85b8) equal to `"9999"`: active is set to 2, the **factory/OFLT image
  at 0x4480000** boots, boot_fail_num and the trial/switch logic are skipped, and the record is still
  written back. The bootram reader applies the same "9999" rule, so 2 maps to 0x4480000.
- Separately, 0x83fbb540 (during init) compares OperatorID against VIET, PSFU and PTXX. If it matches one,
  it disables serial and boots immediately through the bootbase kernel loader 0x83fb87ac.

## 5. Slot-B load path [V]

**Stage 1, bootbase 0x83fb94dc** (loads slot B's bootram):
- Reads bootram_size from flash 0x228009c (0x83fb95cc), kernel_len from 0x2280050 (0x83fb96cc) and
  rootfs_len from 0x2280054 (0x83fb97cc). Each read is one 32-bit read through the flash read-word helper
  (0x83fcf834 or 0x83fd8f44 depending on the strap).
- The LZMA input range is `[0x2280000+0x118+kernel_len+rootfs_len, +bootram_size)`, set by 0x83fe6ce8. It
  is read directly from flash offsets by the byte reader 0x83fe5f44, which reads RAM only for addresses
  0x80000000..0xbbffffff (0x83fe5f30).
- The LZMA output goes to 0x81f00000. The probs pointer is 0x80600000, and a2=0x80700000 is passed but
  unused. The output size comes from the LZMA header bytes 5..8.
- **No checks:** 0x83fe6d40 ignores the return value of LzmaDecode (0x83fe6054), prints " done." and
  returns 0. There is no magic, CRC, size or valid-flag check. Cache flush is 0x83fbc0a0(0x81f00000,
  0x81f00000+4*kernel_len). Then `sw zero,0x100(0xbfbf0000)` and `jalr 0x81f00000` (0x83fb9af8..0x83fb9b00).

**Stage 2, bootram 0x81f085a8** (loads the kernel; the bootbase copy at 0x83fb8e14..0x83fb8f80 is the
same):
- `kernel_len` is read from flash **0x2280050** (hdr+0x50) (0x81f08cf0/0x81f08d04).
- `len = (kernel_len + 0x118 + 0x10000) & 0xffff0000`. This rounds up to a 64 KiB multiple, and an exact
  multiple gets one extra 64 KiB (0x81f08d10..0x81f08d1c). The value is stored by 0x81f35828.
- The image is copied with `flash_read(0x2280118, len, &retlen, buf)` (0x81f08d4c), where
  `buf = (len + 0x20000800) << 2 = 0x80002000 + 4*len`. On a read error it prints `slave tclinux.bin read
  error!` and **returns to the caller**. For autoboot that is the bootram main loop, which then continues
  to its console/menu loop (0x81f0bde0 -> 0x81f0bdf8..). There is no reset. [V for the return; I that this
  ends at an interactive prompt]
- The LZMA input is `[0x2280118, 0x2280000+len)` (0x81f08d74). It is decoded **from flash offsets through
  the byte reader**, not from the RAM copy. The RAM copy effectively serves only as a readability (ECC)
  check.
- The destination is **decompAddr = slot A's header +0x7c (124)**: s0 is the global slot-A base at
  0x81f08654..0x81f08664 and the read is at 0x81f08854. The selected slot's own header field is not used.
  The stock value is 0x80002000. If it were 0, 0x80020000 would be used (0x81f08954/0x81f090c4). Before
  loading, the legacy "boot flag" byte is stored at decompAddr-1 (0x81f08a60).
- `free_mem_ptr` (printed) = `0x80002000 + 5*len - 280`. The probs pointer passed to LZMA is
  `0x80002000 + 5*len - 276`. `free_mem_ptr_end` = 0x807b0000 is printed and passed, but **not
  enforced**: a2 is unused in 0x81f35868.
- LZMA checks in the bootram (0x81f35868). Each one prints `<msg> -- System halted` through 0x81f34a20 and
  then **hangs forever** (`j .`, 0x81f34a50):
  - bad properties (0x81f358ac)
  - probs too large, `(768<<(lc+lp))+1846 >= 7991` (so lc+lp must be <= 3): "not enough memory"
    (0x81f358d4)
  - `free_mem_ptr < decompAddr + unpacked_size`: "linux.bin image too big" (0x81f3595c). **Effective
    maximum unpacked kernel is `5*len - 276` bytes.**
  - decoder return != 0: "decompression error" (0x81f3599c)
- 0x81f35834 hangs with "get kernel size error, loop here." if len==0. That cannot happen because len is
  at least 0x10000.
- **No magic, header CRC, signature or image1_is_valid check** anywhere on the boot path. The
  "check crc" strings are only used by the upgrade code (0x83fb6ea8 etc.). The legacy dual-image check
  0x83fb81e8 / 0x81f08094 is a stub that returns 0, so the "Dual image check failed" branch is dead.
- The kernel is entered at decompAddr after cache flush 0x81f0be90(decompAddr, decompAddr+4*kernel_len of
  slot A) and `sw zero,0x100(0xbfbf0000)` (0x81f090c0..0x81f090e0).
- If the bootbase stage-1 LZMA fails, it still jumps to 0x81f00000 (garbage). The likely result is an
  exception or hang [I]. The exception handler prints "Undefined Exception happen." [I: not traced].

## 6. Watchdog [V]

- The only timer-control writes are to 0xbfbf0100 (timer CTL) and 0xbfbf012c. On the boot path the
  bootbase writes **0 to 0xbfbf0100 immediately before jumping** (0x83fb9b00 delay slot; also 0x83fb92e4
  and 0x83fb1800/0x83fb1878), and the bootram does the same (0x81f090e0). This **disables all timers
  including the WDT**.
- The autoboot path only enables timer 1 (10 ms tick for the countdown, 0x83fbde48 -> 0x83fbdd38; ISR at
  0x83fbdbb0).
- The only WDT arming is at 0x83fbb7d4..0x83fbb7f0 in init (load 1000 into 0xbfbf012c, set CTL bits
  0x02000020, then `j .`). It is a deliberate reset taken only under a chip-ID condition
  (`bfb00064>>16 == 4`, low16 != 0, bfb00080 bit31 == 0). It does not apply on this board, which boots
  normally [I].
- No "watchdog"/"wdt" strings exist in either binary.
- **Result:** the bootloader leaves no watchdog running. A kernel that hangs stays hung until power-cycled,
  unless the kernel itself enables the hardware WDT.

---

## Implications for a fallback-safe slot-B OpenWrt (inferred from the above) [I]

1. Write the record as `commit=0, next_active=1, boot_fail_num=0`. The next power-on boots B once, and the
   bootbase writes next_active=0 back before loading. Any later reset or power-cycle returns to stock A.
   Nothing on the bootloader side reboots a hung B automatically, so recovery needs a power-cycle, or
   OpenWrt must arm the EcoNet WDT itself.
2. The slot-B image must keep a valid HDR2 header with correct kernel_len, rootfs_len and bootram_size, and
   carry a valid bootram trailer (for example, the stock one copied over). The bootbase decompresses that
   trailer **without any checks** and jumps into it. A bad trailer gives a hang, and a power-cycle then
   recovers to A.
3. The kernel must be LZMA (lc+lp <= 3) and must run at **slot A's decompAddr** (0x80002000 in the stock
   header). The unpacked size must be <= `5*round64k(kernel_len+0x118+0x10000) - 276`.
4. To make B permanent, OpenWrt must set commit=1 and next_active=1, and it must keep clearing
   boot_fail_num after each boot. Otherwise every 9th boot flips the slot.
5. OperatorID must not be "9999". Otherwise OFLT at 0x4480000 boots regardless of the record.
