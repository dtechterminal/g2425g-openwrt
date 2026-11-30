# Upstream OpenWrt `econet` target: state as of 2026-12-01, and what it means for the G-2425G

Author: research subagent (upstream-openwrt task). Date: 2026-12-01.
Clone used: `/tmp/claude-1000/-home-ankur-g2425g-openwrt-port/158c0daf-2220-44a1-af43-427318b5f5ea/scratchpad/up-openwrt`
(blobless clone of github.com/openwrt/openwrt, `main` at **cbfbf7c3cc** "qualcommax: drop 0902 clock label patch", 2026-11-30).

Legend: **[V]** = verified by reading code, git history or device/backup data. **[I]** = inferred, not tested.
**[W]** = taken from a GitHub/LWN web page summary. I did not re-check every word against the source.

---

## 0. Bottom line

1. **[V]** EN7528 support exists only on OpenWrt `main` (snapshots). `openwrt-25.12` has only the
   `en751221` subtarget, on kernel 6.12. The target is `FEATURES:=source-only`, so there are no buildbot images.
2. **[V]** The only kernel is **6.18** (`target/linux/generic/kernel-6.18` = 6.18.64). No target in
   main has `KERNEL_TESTING_PATCHVER`, and there is no 7.x kernel anywhere in the tree. The only 7.x
   attempt was PR #25701, "qualcommax: add kernel 7.4 as testing kernel", a closed draft. kernel.org today: mainline 7.4-rc5,
   stable 7.3.7, longterm 6.18.66 **[W]**. "Latest upstream kernel" for OpenWrt therefore means 6.18.x LTS plus the econet
   backports, which already carry code merged in v7.1 to v7.4 (section 2).
3. **[V]** Upstream EN7528 coverage: UART, SPI-NAND (airoha-snfi + EcoNet BMT), QDMA ethernet
   (out-of-tree `econet-eth`), the on-die MT7530 as a **DSA** switch (lan1-4), the built-in GPHYs with LED offload,
   pinctrl/GPIO/IRQ, PCIe gen1+gen2 with PHYs (MT7603/MT7663 work), USB xHCI with the EN7528 USB PHY, clocks/resets,
   the timer, and SMP (2 cores / 4 VPEs). **Missing:** watchdog, HW crypto, PPE/HW NAT (only in an out-of-tree PR),
   I2C (EN751221 only, in an open PR), SLIC/PCM/VoIP, thermal, **GPON/xPON**.
4. **[V]** Nokia G-2425G is not in tree. The nearest boards are DASAN H660GM-A and JioFiber JCOW407/414 (same SoC,
   MT7603 + MT7663 on PCIe), plus the Nokia G-240G-E (EN751221, in tree) and Nokia G-140W-C (EN751221, open PR #26932). The
   last two share the G-2425G's Nokia flash layout and bootloader family.
5. **[V/W]** PR #24577 (econet-xpon + OMCI daemon) is **not mergeable and should not be carried as-is**:
   - An OpenWrt member said it can't be merged for licensing reasons, because it comes from vendor/leaked ECNT code.
   - blogic said ECNT-derived code "will never carry a DoC SoB", and has posted a generic `net/pon` subsystem to netdev.
   - Its board DTS no longer compiles on main (`&gpio0` was removed).
   - It hardcodes one DASAN unit's laser calibration.
   - It drives an **EN7571** optical front-end. **The G-2425G uses a UX3320 laser driver instead [V, stock lsmod].**
   It is useful as a **reference** for EN7528 GPON MAC registers and the QDMA "PON seam", not as code to ship.
6. **[V, backup]** The G-2425G's stock TRX differs from what upstream `tclinux-trx.sh` emits:
   - 0x118-byte header, not 256.
   - Decompress address 0x80002000 ("free bootbase").
   - A trailing LZMA **bootram** (second-stage bootloader with the image0/image1 flag logic), whose length is stored at header offset 0x9c.

   The image recipe must handle this, as PR #26932 does for the G-140W-C (256-byte header, field at 0x94).

---

## 1. `target/linux/econet` structure (main @ cbfbf7c3cc) [V]

```
Makefile                     BOARD econet, FEATURES dt source-only squashfs nand usb,
                             SUBTARGETS en751221 en751627 en7528, KERNEL_PATCHVER 6.18,
                             DEFAULT_PACKAGES nand-utils kmod-econet-eth kmod-leds-gpio kmod-gpio-button-hotplug
en7528/target.mk             ARCH mipsel, CPU_TYPE 24kc, KERNELNAME vmlinuz.bin, + wpad-basic-mbedtls
en7528/config-6.18           (see section 3)
dts/en7528.dtsi              SoC
dts/en7528_generic.dts       initramfs/test board (64 MiB RAM assumed, all_flash read-only)
dts/en7528_dasan_h660gm-a{.dtsi,-airtel.dts,-generic.dts}
dts/en7528_jiofiber{.dtsi,_jcow407.dts,_jcow414.dts}
dts/en751221*.dts(i), en751627*.dts(i), en7526f*.dts(i)   (other subtargets; nokia_g240g-e is here)
files/drivers/mtd/nand/en75_bmt.c   EcoNet BMT/BBT (hooks into OpenWrt's mtk_bmt)
image/Makefile, image/en7528.mk, image/tclinux-trx.sh
base-files/lib/upgrade/platform.sh  nand_do_upgrade with CI_KERNPART=tclinux_kernel
base-files/sbin/en75_chboot         per-board boot-slot flag switcher
base-files/etc/board.d/{01_leds,02_network}, lib/functions/econet.sh,
lib/preinit/09_mount_factory_data, etc/hotplug.d/ieee80211/10_fix_wifi_mac
patches-6.18/                        61 patches (section 2; corrected 2026-12-01, was "64")
package/kernel/econet-eth/Makefile   out-of-tree eth driver, git cjdelisle/econet_eth @ 3ba0abe (2026-07-21)
```

The EN7528 history is almost entirely by Ahmed Naseef ("naseef"). Caleb James DeLisle ("cjdelisle") wrote the target, econet-eth and the EN751221 work. Key commits:

| commit | date | what |
|---|---|---|
| fab098cb61 | 2025-12-29 | add EN7528 subtarget |
| 9ba87609b8 | 2025-12-30 | little-endian TRX support |
| 8440e79c9f | 2025-12-30 | DASAN H660GM-A |
| 32df0bdf59 | 2026-02-07 | basic ethernet (econet-eth LE) |
| be24a13ad5 | 2026-02-09 | PCIe + WiFi |
| 62c1c6a946 | 2026-03-19 | USB |
| 30db95936f | 2026-06-19 | kernel 6.18 by default, 6.12 dropped |
| c0e9507c32 | 2026-07-12 | on-die MT7530 managed by DSA (PR #24199) |
| 6ca3332676 | 2026-07-24 | UBI rootfs for H660GM-A, `Device/tclinux-ubi` template |
| 03926f769b | 2026-07-24 | en75_bmt: per-partition `econet,enable-remap` fix |
| 8b8e47906f | 2026-08-20 | per-device TRX_MODEL / TRX_LOADADDR, LE jump stub |
| f9002452a6, 193648a73a | 2026-08-20 | JioFiber JCOW414/JCO4032, JCOW407/407-IN (PR #24798) |
| 23aaf320ad | 2026-09-03 | EN7528 pinctrl (PR #25013) |
| 6150f5a5ad, f3614686ab | 2026-09-09 | EN7528 GPHY driver, LAN LED offload (PR #25098) |
| 411a8112dd | 2026-09-22 | 6.18.53: mt7530 EN7528 patch dropped, now in **stable** 6.18.53 (stable commit fe997254b17d) |
| a1b5d54cf9 | 2026-10-25 | kernel 6.18.56 (current main is 6.18.64) |

## 2. Kernel patches: what's upstream vs OpenWrt-only [V]

Backports already in mainline (the version tag in the filename is the mainline release):
- clk/reset EN7523/EN751221 (017/018/020 v6.19, 031-* v7.1)
- spi-airoha-snfi series (029-05..13, v6.19)
- PCI: MediaTek EN7528 (**041, v7.3**), AN7583 / quirks (034-036 v6.19), bridge-window fix (032 v7.1)
- EN751221 PCIe PHY (033-*, v7.2). It is also used for EN7528: `PHY_ECONET_PCIE`, `econet,en7528-pcie-gen1/gen2`
- pinctrl-airoha refactor + **EN7528 pinctrl (045-02/03, v7.4)**
- **EN7528 GPHY in mediatek-ge-soc (046, v7.3)**
- mt7530 EN7528 (v7.3, also in stable 6.18.53)

OpenWrt-only (not in mainline; must be forward-ported for any kernel newer than 6.18):
- `100-econet-add-en7528-soc.patch`: arch/mips/econet EN7528 Kconfig/init/zboot UART.
  **[V]** torvalds/master `arch/mips/econet/Kconfig` still only has EN751221.
- `101` EN7528 timer, `102` pinctrl GPIO-direction fix
- `300/301/303` legacy spi-en7523 + snfi enable on MIPS, `310` USB Kconfig, `320` gpio-en7523 on MIPS
- `886/887` 8250 EN7523 UART, `901/902` EcoNet BBT + SPI-NAND mtk_bmt hook
- `914` EN7528 USB PHY driver, `915` xhci-mtk EN7528 LTSSM quirk
- `econet-eth` (out-of-tree module, not even submitted upstream yet)

Moving to 7.3/7.4 drops most backports but needs those ~12 patches plus all OpenWrt `generic/{hack,pending}-6.18`
patches to be forward-ported. Nobody upstream has started this for econet. **[I]** For "latest kernel", 6.18.x LTS is the realistic
target. 7.x would be a self-maintained fork.

## 3. EN7528 driver inventory (en7528.dtsi + config-6.18) [V]

| Block | Status | Driver / compatible |
|---|---|---|
| CPU/SMP | yes | 1004Kc x2, MIPS_CPS/MT_SMP, NR_CPUS=4, GIC `mti,gic` |
| Timer | yes | `econet,en7528-timer` (patch 101) |
| UART | yes | `airoha,en7523-uart` (8250_en7523), 115200 |
| Clock/reset | yes | `airoha,en7523-scu` (COMMON_CLK_EN7523) |
| SPI-NAND | yes | `airoha,en7581-snand` (spi-airoha-snfi), spi-nand core, `econet,bmt` + `econet,bbt-table-size` (en75_bmt), MTD_VIRT_CONCAT, UBI/UBIFS/ubiblock |
| Ethernet | yes | `econet,en7528-eth`, out-of-tree `kmod-econet-eth`. QDMA, NAPI, gmac0 to switch port 6 (fixed 1G); gmac1 (RGMII) node disabled. No TSO/csum/PPE offload. |
| Switch | yes (DSA) | `econet,en7528-switch` via in-kernel mt7530-mmio (ID_EN7528); ports 1-4 = GPHY 9..12; EEE deliberately off |
| GPHY + LEDs | yes | MEDIATEK_GE_SOC_PHY + PHYLIB_LEDS; pinctrl `phyN_ledM` muxes |
| Pinctrl/GPIO/IRQ | yes | `econet,en7528-pinctrl` (GPIO0-41; only GPIO0-15 can interrupt, per H660 DTS comment) |
| PCIe | yes | `econet,en7528-pcie` x2 (pcie-mediatek), PHYs `econet,en7528-pcie-gen1` (RC0) / `-gen2` (RC1) |
| USB | yes | `econet,en7528-xhci` (xhci-mtk) + `econet,en7528-usb-phy` |
| LEDs/keys | yes | gpio-leds / gpio-keys(-polled) |
| Watchdog | **no** | no node, no driver |
| Crypto | **no** | |
| HW NAT / PPE / FOE | **no** (out-of-tree PRs) | econet_eth PR #13 (EmreYavuzalp, PPE/FOE for EN751221/EN7528), PR #18 (zortald, PPE behind EN7528 DSA; reports 838-939 Mbit/s NAT on a Nokia G-1426-MA EN7528DU) **[W]** |
| I2C | **no** | open PR #26794 adds EN751221 pinmux + I2C, not EN7528 |
| xPON / GPON | **no** | PR #24577 (section 6), Sirherobrine23 draft PR #20104, blogic `net/pon` RFC |
| VoIP (SLIC/PCM) | **no** | |

Also: newer econet_eth `master` (9644850, 2026-10-14) has TX-path fixes that main doesn't pin yet: PR #12, short-frame padding,
hrtimer TX completions, CPU-protection rate limiter disable. **Worth carrying [I].**

## 4. Image recipes and how the stock bootloader is satisfied [V]

### 4.1 `tclinux-trx.sh`
- Writes a **256-byte** TRX header: magic `HDR2` (LE) / `2RDH` (BE), header length, total length, CRC-32/JAMCRC (computed by calling `zytrx`),
  version (32 B), customer version (32 B), kernel length, rootfs length, romfile length (0), model (32 B),
  decompress/load address (default 0x80020000, `--loadaddr`), then 128 bytes reserved.
- The kernel is ff-padded so that header + kernel = 4 MiB, and the *padded* length is written as the kernel length. This works around
  the "A-length bug": the bootloader reads the kernel length from slot A even when it boots slot B.
- `--rootfs` is optional. Without it you get a "kernel-trx" for UBI layouts.

### 4.2 `image/Makefile`
- `Device/Default`: vmlinuz.bin (zboot, decompressed twice, because the bootloader only has about 7.5 MB for LZMA output),
  KERNEL_LOADADDR 0x80020000, BLOCKSIZE 128k, PAGESIZE 2048, `UBINIZE_OPTS := -E 5`.
- `Build/tclinux-free-bootbase-jump`: for bootloaders that decompress to **0x80002000**. It prepends a jump
  instruction plus 122876 bytes of zeros, so the real kernel lands at 0x80020000 (LE/BE encoding chosen from CONFIG_BIG_ENDIAN).
- `Device/tclinux-ubi`:
  - KERNEL = `kernel-bin | append-dtb | lzma | kernel-trx` (KERNEL_SIZE 4096k)
  - `tclinux.trx` = `append-kernel | pad-to 4M | append-ubi | check-size $(FACTORY_SIZE)` is the **factory** image. It is
    written linearly into the `tclinux` partition by the bootloader (`bldr> flash 80000 80020000 <len>`) or the vendor
    installer. FACTORY_SIZE must equal the slot size, or the write overruns into the other slot.
  - `sysupgrade.bin` = `sysupgrade-tar | append-metadata`. `platform.sh` runs `nand_do_upgrade` with
    `CI_KERNPART=tclinux_kernel`, so the TRX kernel goes into the 4 MiB `tclinux_kernel` partition and the squashfs root goes into
    the UBI volume on the `ubi` MTD.
- UBI layout (DASAN/JioFiber):
  - `tclinux` is split into `tclinux_kernel` (0x80000, 4 MiB, `econet,enable-remap` so BMT applies) and
    `tclinux_rootfs` (rest of slot A, no remap).
  - `mtd-concat` (`virtual_flash`) joins `tclinux_rootfs` with an unused flash region (`unknown`) into one `ubi`
    MTD (H660 Airtel 153 MB, JioFiber 43.25 MiB).
  - UBI holds rootfs (squashfs via ubiblock) + rootfs_data.
- JioFiber (`Device/jiofiber_en7528`):
  - `TRX_LOADADDR := 0x80002000`
  - KERNEL = `kernel-bin | append-dtb | tclinux-free-bootbase-jump | lzma | kernel-trx`
  - FACTORY_SIZE 40m
- DASAN: TRX_MODEL "Dewberry", FACTORY_SIZE 32m, default load address.
- Install path (from the JioFiber commit message, 193648a73a):
  1. Serial console.
  2. Load an initramfs into RAM by TFTP (any file name other than tcboot.bin/tclinux.bin) or `xmdm 80020000 <len>`.
  3. `jump 80020000`.
  4. Permanent install: load the `tclinux.trx` and run `flash 80000 80020000 <len>`, then set the slot flag.
- A/B slots: OpenWrt always goes into slot A (`tclinux`), and stock stays in `tclinux_slave`. `en75_chboot openwrt|factory`
  rewrites the per-board flag (byte/word patterns per board in `base-files/sbin/en75_chboot`).

### 4.3 Nokia-family specifics (relevant to G-2425G)
- **Nokia G-240G-E (EN751221, in tree):**
  - Partitions: bootloader 0, romfile 0x40000, tclinux 0x80000/0x2200000, kernel_slave 0x2280000, rootfs_slave, kernel_oflt 0x4480000,
    rootfs_oflt, config 0x5380000/0x800000, log 0x5b80000/0xc00000, extfs 0x6780000/0x600000, **bosa 0x6d80000**,
    **flag 0x6dc0000**, flagback 0x6e00000, **ri 0x6e40000** (MAC base at 0x3e), riback 0x6e80000.
  - Image is a plain `tclinux-trx` (squashfs in TRX).
  - en75_chboot flag pattern (BE u32 words): openwrt `0,0,1,1,0,0`, factory `0,1,1,1,0,0`, mask on word 1.
- **G-2425G stock `/proc/mtd` [V, backups/.../proc_mtd.txt]:**
  - Order and sizes: bootloader 256K, romfile 256K, linux 0x2200000, (rootfs nested), image1 0x2200000, image_oflt 0xf00000,
    config 0x800000, log 0xc00000, extfs 0x600000, bosa/flag/flagback/ri/riback 256K each, data 0x6e00000.
  - **[I]** If the partitions are contiguous (3.18 shows no offsets, and the cmdline is empty), the offsets are **identical to the G-240G-E**:
    linux=0x80000, image1=0x2280000, image_oflt=0x4480000, config=0x5380000, log=0x5b80000, extfs=0x6780000,
    bosa=0x6d80000, flag=0x6dc0000, ri=0x6e40000, and data=0x6ec0000..0xdcc0000.
- **G-2425G flag partition [V, backup]:** 24 bytes, LE u32 words `0,0,1,1,0,0`, then the version strings. This matches the
  G-140W-C PR's description: commit, next_active, image0_valid, image1_valid, boot_fail_num, unused. The bootloader
  switches slot after 9 failed boots. **[I]** The upstream `nokia,g240g-e` en75_chboot hex strings are BE and would need byte-swapping for the
  LE EN7528 (mask on byte 4 instead of byte 7).
- **G-2425G stock TRX header [V, backups mtd2/mtd4]:**
  - magic `HDR2`, **header length 0x118**, total, CRC, version "3FE49362IJJK17"/"IJJK06" at 0x10, kernel length @0x50, rootfs length @0x54,
    model empty, **decompress address @0x7c = 0x80002000** (free bootbase, so the JioFiber-style jump stub is needed),
    and **bootram length @0x9c** (0x143a6 / 0x143aa).
  - Total = 0x118 + kernel + rootfs + bootram, exactly.
  - The trailing blob is LZMA (props 0x5d, 268816 bytes unpacked). Its strings ("do_switchImage", "read_flags",
    "current image is: image%d", "image0_is_valid", "Jump to %X", "tclinux.trx") show it is the Nokia **bootram**.
  - The stock kernel is *not* padded to 4 MiB; the rootfs follows directly.
- **Nokia G-140W-C PR #26932 (open, EN751221, head 9e4317e77f):** the closest model for how to handle Nokia's bootram:
  - The bootloader loads the bootram from the slot it boots. Without it, the bootloader crashes, and after 9 failed boots it switches to the other slot.
  - `lib/upgrade/nokia.sh` copies the bootram from slot A or slot B at sysupgrade time. It places it at 0x3e0000 after the kernel, rewrites total/kernel/rootfs/bootram-length
    (BE header, field @148=0x94), and recomputes the JAMCRC (via gzip's CRC32).
  - Because of this there is no factory image. Install = RAM-boot initramfs → `sysupgrade -n`.
  - Other details: `init.d/bootcount` clears boot_fail_num, and the Wi-Fi calibration goes into a static UBI volume `calibration`.
  - It also notes that BMT remapping in slot A wiped UBI data; slot A gets no remap and UBI starts at block 59.
  - **[I]** For the G-2425G, the same approach needs an LE header variant with hdrlen 0x118 and the bootram-length field at 0x9c.
    `tclinux-trx.sh` has no option for a 0x118 header today.

## 5. Board-level references for a G-2425G DTS [V]
- RAM: the H660 uses `memory reg <0 0x10000000>` with usable range from 0x20000. The G-2425G has about 227 MB visible on stock, so check the bootloader's
  memory size before choosing.
- MAC: JioFiber reads `mac-base` from the bootloader partition at 0x3fe48, DASAN from `dzs`@0xa, and Nokia G-240G-E/G-140W-C from **`ri`@0x3e**.
  **[I]** The G-2425G will most likely be `ri`@0x3e (to verify against the backup; the MAC isn't recorded here).
- WiFi: `mediatek,mt76` under `&slot0`/`&slot1` with `nvmem-cells` for mac-address + eeprom. Kmods: `kmod-mt7603 kmod-mt7615e
  kmod-mt7663-firmware-ap`. **Caveat [W]:** PR #26737 found that RC0 is Gen1-only and that `mtk_pcie_retrain()` on RC0 with a
  Gen2-capable endpoint hangs the SoC. Check which radio sits on RC0 on the G-2425G.

## 6. PR #24577 in depth: "econet: add EN7528 GPON (xPON) ONT support"

Fetched as `pr-24577` (head **d7569c5e26**), 5 commits by AK Sharma (GitHub AKoo7), dated 2026-08-05,
based on main e9a6e45556 (2026-08-03). The commits carry `Co-Authored-By: Claude Opus 5`. Sources extracted for reading to
`scratchpad/pr24577-src/`.

### 6.1 Contents [V]
| commit | content |
|---|---|
| 7ef655b83d | `package/kernel/econet-xpon` (about 64k lines across 166 files): GPON MAC (`src/gpon/*`), xMCS ioctl layer, PWAN (`gpon_wan.c`, `xpon_netif.c` = `ponwan0` + `omci` netdevs), PHY (`phy/src/phy*.c`, `mt7570.c`, `i2c.c` = EN7571/EN7570 over SIF/I2C @0x70), large vendor headers (EN7521/MT7520 register maps), compat shims for 2.6.36→6.18 + SDK stubs. Also an econet-eth seam patch `patches/100-xpon-bench-spike.patch`, board `jio,jcow407` (DTS, board.d, en75_chboot, `79_provision_rootfs_data` UBI overlay on `opt0`, `IMAGE/tclinux.trx` raw-squashfs recipe). |
| d7cff0d1cb | `econet-xpon-config`: UCI `econet-xpon.identity.{gpon_sn,gpon_pw,wan_mac}`; init.d (START=41) insmods with those values and writes `/etc/modules.d/91-econet-xpon`. If no serial is set, it doesn't load at all. |
| e27eee81fd | `luci-app-econet-xpon`: status / MIB / identity pages, rpcd reading `/proc/econet_xpon_*`. |
| bd95d9e8b9 | `econet-omcid`: about 480-line userspace OMCI responder over the `omci` AF_PACKET netdev; datapath via `/proc/econet_xpon_mkgem`. |
| d7569c5e26 | unrelated tools/elfutils glibc-2.41 host fix. |

### 6.2 Architecture [V]
- No DT binding and no platform driver: the GPON MAC is `ioremap(CONFIG_GPON_BASE_ADDR)` (0x1FB60000/0xBFB64000), I2C is ioremapped
  the same way, and the dying-gasp IRQ is `request_irq`'d by hardcoded number. GPON/EPON/XPON interrupts are taken from **econet-eth's QDMA1
  IRQ handler** through the seam patch, because "even the request_irq() ATTEMPT corrupts the IPI's irqaction". The PON RX frames
  are diverted from QDMA1 to a callback carrying the GEM ID, and TX goes via the exported `en75_qdma_xmit`.
- The seam patch applies cleanly (dry-run) to econet_eth 3ba0abe (main's pin) **and** to econet_eth HEAD 9644850. Its
  `skb->dev==NULL` guard sits in the TX-completion path that HEAD reworked, so it needs re-review.
- Identity: `gpon_sn` (4 ASCII + 8 hex), `gpon_pw` (PLOAM password), `wan_mac` are module params. Nothing is hardcoded.
- Dozens of debug/experiment module params, with comments from "sessions" of tuning:
  `tx_laser_off`, `tx_ibias`, `tx_imod`, `apd_code`, `dcl_mode`, `tx_closeloop`, `erc_openloop`, `tx_xpon` (burst-enable polarity), `ncpo_val`, and others.
  Many /proc files accept writes that drive the laser, e.g. `echo b > /proc/econet_xpon_los` applies bias and `'c'` emits continuous CW.
- **The per-unit optical calibration is hardcoded:** `static const u32 h660_flash_cal[100]` in `phy/src/phy_init.c`
  is "FACTORY OPTICAL CAL for the DASAN H660GM-A (device 24) … PER-UNIT … a real port would read /tmp/7570_bob.conf at runtime".
- PHY path: EN7571 only. `mt7570_select` branches exist, but on EN7528 it is the en7571 path. **No UX3320, GN25L98 or other
  external laser-driver support.**
- omcid seeds a **DASAN/DZS** MIB: ONU-G version "RP0201", ONU2-G OMCC 0xA1 / product code 0x154, software images "V3.2.2120054"/"…040",
  vendor ME 0xFFFA, VEIP 0x0A01, 4x PPTP-UNI, 8 T-CONTs. It implements create/set/get/MIB-upload, GEM-CTP→mkgem, and a MIB file.
  It is not a general OMCI stack (the author says so).

### 6.3 What works (claims) [W]
- PR text: on a live **DASAN H660GM-A** on an ISP GPON line it reaches **O5**, completes the OMCI handshake, and gives internet with **PPPoE**
  and software flow offload. The runt-frame fix (`skb_put_padto` to ETH_ZLEN on WAN TX) is described as required for PPPoE.
  The boot log posted only shows O1→O2, so the O5/PPPoE claim rests on the author's word.
- The JCOW407 board itself says "This unit can't emit a registrable burst anyway (no laser cal)" (phy_init.c comment) and
  "the O3->O4 wall stays optical". So on the second board in the PR, GPON was **not** working.

### 6.4 Review / status [W]
- Open, last activity 2026-10-08. Reviewers: alexceltare2, Sirherobrine23, cjdelisle, merbanan, 981213, blogic.
- **981213 (OpenWrt member, 2026-09-04): cannot be merged for licensing reasons** (PON code taken from vendor GPL tarballs that likely contain proprietary code).
- **blogic (John Crispin, 2026-10-08):** code derived from leaked ECNT drops "will never carry a DoC SoB". He has posted
  `net/pon` upstream and asked for the discussion to pause.
- Sirherobrine23 says he has separate clean EN7528/EN7523 xPON implementations (O5 + PPPoE on an Askey RTF8225VW EN7523; EN7528
  bring-up on a TP-Link XC220-G3V, Ethernet unstable at the time), uses in-kernel OMCI, and won't expose an OMCI netdev. His code lives on his own
  forge (sirherobrine23.com.br/airoha/…, which needs login) and in draft PR #20104.
- The author offered to rebase onto Sirherobrine23's tree or close the PR. No answer was visible.
- Upstream since then added its own JioFiber JCOW407 (`jiofiber,jcow407`, PR #24798), which conflicts with the PR's `jio,jcow407`.

### 6.5 Does it apply to main? [V]
`git merge-tree main pr-24577` gives content conflicts in `board.d/02_network`, `image/en7528.mk` and `tools/elfutils/Makefile`.
Beyond the textual conflicts:
- `en7528_jio_jcow407.dts` uses `&gpio0`, which main removed when pinctrl landed (23aaf320ad), so the DTS won't compile.
- The board duplicates the upstream jiofiber,jcow407 board.
- The PR's JCOW407 uses raw squashfs `linux,rootfs` + an overlay on `opt0`, not the upstream `tclinux-ubi` layout.

### 6.6 How it would apply to the G-2425G
- **Optics: this is the main blocker.** The stock G-2425G loads `sif`, `phy` (vendor EN7570/EN7571-aware PON PHY, 446 KB) and
  **`bosa_ux3320`** (depends on `soc`, `gpio_mgr`, `nand_drv`) **[V lsmod + module strings]**.
  - `bosa_ux3320.ko` talks to the chip through `SMT_Read/SMT_Write[_Bytes]` (exported by sif) and `i2c_init`. Its functions are
    `ux3320_chip_init`, `ux3320_single/double_closeloop_init`, `ux3320_update_mod_lut/apd_lut`, `ux3320_scaling_bias_lut`, and the chip ID "UX3320B1".
  - Calibration comes from the **`bosa` MTD partition** (`bosa_read_params_from_mtd`, checksum + head code, `nand_read_skip_bad`) with fallback files
    `/configs/bosa/cfg.bob` and `/configs/bosa/modlut.bob`.
  - Live `/proc/pon_phy/info` currently says "PHY Status: unplug", and LOS=0 (read-only check).
  - PR #24577's EN7571 bring-up and its hardcoded H660 calibration do **not** apply. Running them on a G-2425G could
    drive the laser with wrong parameters, which is an eye-safety and rogue-ONU risk on a shared PON.

  A G-2425G GPON port needs:
  1. A clean-room **UX3320 driver** (no public datasheet found **[W search]**; it has to be reverse-engineered from `bosa_ux3320.ko`
     behaviour, I2C traffic, and the `bosa` partition format).
  2. Reading per-unit calibration from `bosa`.
  3. The EN7528 GPON MAC/PHY digital part (the PR's register knowledge is useful for this).
- **Serial / PLOAM password:** the PR takes them as module params from UCI. On the G-2425G they live in `ri`/`riback`
  (backed up; secrets not reproduced here). **[I]** A G-2425G port would read them from `ri` at boot via an nvmem cell or an init script,
  instead of asking the user, as the PR's comment suggests. OMCI identity (ONU-G vendor "ALCL", equipment ID,
  ONT2-G, software version 3FE49362…) would have to imitate the stock Nokia unit, not the DASAN values hardcoded in omcid.
  The OLT/ISP profile (VEIP vs SFU, Nokia-proprietary MEs) is unknown, and the fiber is not connected yet.
- **econet-eth seam:** reusable in concept (QDMA1 as PON engine, IRQ dispatch, GEM-tagged RX). It should become a proper API
  (cjdelisle and merbanan asked for one) or follow blogic's `net/pon` "conduit" contract.
- **Verdict [I]:** use PR #24577 as reverse-engineering documentation only. Don't build it into the G-2425G image and don't load it
  on the device. Track `net/pon` (LWN 1099452, John Crispin, RFC net-next 00/12, 2026-10-08: pon_dev object modelled on cfg80211,
  PLOAM in the MAC driver, OMCI in userspace over genetlink, GEM netdevs, XGS-PON first, AN7581 driver to follow) and
  Sirherobrine23's clean implementation as the long-term base.

## 7. Other open/recent econet PRs relevant to EN7528 / G-2425G
Source: github.com/openwrt/openwrt/pulls?q=econet (pages 1-2) and ?q=en7528, fetched 2026-12-01 **[W]**. Where marked, branches were
fetched into the clone **[V]**.

| PR | state | what | carry? |
|---|---|---|---|
| **#26932** Nokia G-140W-C (ShorterKing / Akshat Singh) | open | Nokia bootram handling in sysupgrade (`lib/upgrade/nokia.sh`), bootcount init, Nokia flag en75_chboot words, calibration UBI volume, no-remap slot A. Head 9e4317e77f [V]. Based on #25330. | **Yes, as design reference.** Port nokia.sh to LE / 0x118 header / field 0x9c. |
| **#26737** D-Link R18, EN7528 (taleodor) | open | `tclinux-trx.sh --pad`/`TRX_PAD`, **EN7528 PCIe RC0 Gen1-only: max-link-speed=1 + skip retrain** (fixes SoC hang with a Gen2 endpoint on RC0), 8 MiB kernel slot. Head 85a337e8eb [V]. | **Yes**: PCIe fix if a radio sits on RC0; padding option. |
| **#25441** post-DMA cache flush on 1004K/34K (EmreYavuzalp) | open, cjdelisle sceptical | adds CPU_1004K/34K to `cpu_needs_post_dma_flush()`. Fixes a kernel panic under TCP TIME_WAIT load with 4 VPEs on an EN7528. Head 6ecc4ee88f [V]. | **Probably yes** (EN7528 = 1004Kc without IOCU); stress-test first. |
| #26974 add missing CONFIG_MEDIATEK_GE_SOC_PHY (hauke) | open | config fix for en751221/en751627 only (en7528 already sets it) | no-op for EN7528 |
| #26893 kernel 6.18.65 (graysky2) | open | routine bump | follow main |
| #26872 stop image recipes at failing command (grische) | open | build robustness, touches econet image | nice to have |
| #26611 econet base-files cleanup (achterin) | open | refactor of board.d / upgrade scripts | watch, may conflict |
| #25330 Econet DSA Switch Support (cjdelisle) | open (v5) | vendored mt7530 in `kmod-econet-eth-mt7530` for EN751221 MCM/non-G. Touches en7528 config. A reviewer notes DSA breaks PPE NAT (930→275 Mbit/s). | Not needed for EN7528 (in-tree DSA already works). Watch for en7528 config changes. |
| #26744 en751221 odd interrupts | open | EN751221 only | no |
| #25704 second VPE on EN751221 | open | EN751221 only | no |
| #24825 Nokia G-140W-F (AKoo7) | open | EN751221 Nokia, LAN/WiFi only | reference only |
| #25889 / #25891 TP-Link Archer C5v / EX20v (EmreYavuzalp) | open | EX20v is EN7528 | reference |
| #24920 Raisecom MSG2100-UPON-AC, #25289 ZTE H267A, #25810 Keenetic, #26817/#25475 Zyxel EX3301/WX3100 | open | other boards | no |
| #20104 airoha + draft xPON (Sirherobrine23) | open draft | multi-SoC device list incl. EN7528 TP-Link XC220-G3V, xPON plans | watch |
| econet_eth PR #13 / #18 (EmreYavuzalp / zortald) | open | **PPE/FOE HW NAT**, incl. behind the EN7528 DSA switch | **Yes, later**, for wire-speed NAT. Status: functional with open TCP-to-router issue. |
| econet_eth PR #17 (zortald) | open | RX IP-header alignment (60 → 100 Mbit/s routing on EN751221 per #26932), wake only stopped TX queues | **Yes** |
| econet_eth PR #19 (ShorterKing) | open | don't lose first RX interrupt | **Yes** |
| econet_eth master 9644850 (merged PR #12, #10) | merged upstream of driver, not yet pinned by OpenWrt main | TX stall/double-free fixes, short-frame padding | **Yes**: bump PKG_SOURCE_VERSION |

Merged in 2026 that main already contains: #24199 (DSA), #24398 (UBI H660), #24504 (PCI backports), #24798 (JioFiber x4),
#25013 (pinctrl), #25098 (GPHY + LED offload), #25148 (pinctrl refresh), #25331 (6.18.53, mt7530 EN7528 now in stable),
#26063 (package names), #25437 (MAX_ORDER).

## 8. Implications for the G-2425G port (summary)
1. **Base:** OpenWrt `main` + kernel 6.18.x. New files: `en7528_nokia_g-2425g.dts`, `Device/nokia_g-2425g`, platform.sh/en75_chboot cases.
   Start with an **initramfs** built from `en7528_generic` or a G-2425G DTS, and RAM-boot it (`xmdm 80020000` + `jump 80020000`, per the owner's rule).
2. **Image:** LE TRX with `TRX_LOADADDR 0x80002000` + `tclinux-free-bootbase-jump` (same as JioFiber), **plus** Nokia bootram
   append with a **0x118 header** and length @0x9c (G-140W-C-style sysupgrade). Probably no factory image, because the bootram is per-unit/Nokia code.
   UBI layout: kernel 4 MiB at the start of slot A, UBI on the rest of `linux` (and possibly concat with `image_oflt`/`data`), with
   BMT remap only on the kernel partition (G-140W-C lesson).
3. **Flags:** the `flag`/`flagback` words are LE on the G-2425G. Nokia bootcount clearing is needed, or the bootloader falls back after 9 boots.
4. **Carry:** #26737 PCIe RC0 fix (if applicable), #25441 DMA flush, econet_eth master + PR #17/#19, later PPE #13/#18.
5. **GPON:** nothing upstream-usable yet. It needs a UX3320 optics driver + `bosa` calibration parser + a GPON MAC driver aligned with
   `net/pon`. This is the long pole and carries a licensing risk if derived from vendor code. Without GPON the G-2425G has **no WAN port**
   **[I]: stock has 4 LAN + PON; no Ethernet WAN was seen**, so until then it can only act as an AP/switch, or use a LAN port as WAN.

## 9. Open questions
- Exact G-2425G partition offsets: verify by locating the TRX/UBI magics in a raw read of the backup, since `/proc/mtd` on 3.18 has no offsets.
- Is the G-2425G bootloader also "free bootbase", and does it require the bootram in slot A (like the G-140W-C) or only in the booted slot?
  Check from `mtd0` and bootram disassembly (bootloader agent).
- Which PCIe RC hosts MT7603 vs MT7663 on the G-2425G (the RC0 Gen1 retrain hang)?
- UX3320 I2C address / register map, and the `bosa` partition layout (checksum, head code).
- Is the ISP OLT Nokia (likely, for an ALCL ONT)? Which OMCI MEs/profile (VEIP/HGU) does it expect?
- Will blogic's `net/pon` gain a GPON mode and an EcoNet conduit, or will Sirherobrine23's EN7528 code be published under a usable license?
