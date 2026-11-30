# G-2425G "100% OpenWrt" port plan

Date: 2026-12-01. Revision 2: revised after a brick-safety review and a technical review (see §7, Review notes).
Status: **plan only.** Nothing has been built for the board yet and nothing has been written to the device.

Inputs: `HANDOFF.md`, `notes/2026-12-01_status.md`, and the four reports in `notes/research/`
(`upstream-openwrt.md`, `kernel-upstream.md`, `board-hardware.md`, `build-env.md`). I also skimmed the community repo clone at
`<scratchpad>/community` (bhvym-sudo, commit `711f93c`) and the econet target in `openwrt/` at `cbfbf7c3cc`.
Revision 2 re-checked the review claims against `openwrt/` @ `cbfbf7c3cc`, the backups in `backups/mtd-2026-12-01/`,
`<scratchpad>/up-openwrt` (branch `pr-26932` @ `9e4317e77f`), `<scratchpad>/up-ext/econet_eth` (PR heads fetched with
`git fetch origin pull/N/head`) and `<scratchpad>/kup-linux/tip`.

Legend: **[V]** verified in a research report or in code/backups (source named). **[I]** inferred. **[GAP]** research that has
not been done yet; the plan gates on it. "G-140W-C" facts come from PR #26932 text/code for a *different* board and are **[I]** here.

> **Research gaps (missing steps, flagged throughout):**
> - **GAP-community-port:** no dedicated review of the community G-2425G-A port. Only the README/PROGRESS, the patch list and
>   the bootloader notes were skimmed. Their DTS, image recipe, mt76 patch and xmodem tooling have not been audited.
> - **GAP-stock-image-bootloader:** no disassembly yet of stage 1 (`mtd0` 0x0-0x20000), of the **LZMA bootram inside mtd0 at
>   0x20000** (props `5d`, 280,880 B unpacked) **[V backup]**, or of the two TRX-tail bootrams (slot A tail at 0x1ae5685, slot B
>   tail at 0x1ae54ce, 268,816 B each unpacked, differing in 12 bytes) **[V backup]**. Only the mtd0 copy contains
>   `BMT & BBT Init Success`, `bmt pool size`, `check_boot_version`, `Erase fail at block` and the `Bootbase1.1-Aug-11-2023`
>   string **[V backup, string search]**. Stage 1 has a secure-boot path (`get verify.img address fail`, `decrypt bootram image fail`,
>   `bootram verify fail`, `HMAC check failed`, `read EFUSE fail`, mtd0 0x1c214-0x1ce04) and a stage-1 upgrade window
>   (`Press 'x' or 'b' key in 1 secs to enter or skip bootloader upgrade`, mtd0 0x1c128) **[V backup]**. So we do not know which
>   bootram actually runs, what consumes the TRX tail, where slot B is read from, how flag/flagback are written, or whether there
>   is an "A-length" dependency. **Every flash-writing step (pre-M4 gates, M4+) is gated on closing this gap.**
> - **GAP-bmt-pool:** the stock "bmt pool size", the NAND chip ID/package and the bad-block list are unknown (`board-hardware.md` §2
>   "Chip ID unknown"). en75_bmt computes the reserve as 8% of 2048 blocks = 163 (`REQUIRED_GOOD_BLOCKS`, en75_bmt.c l.135); not
>   yet checked against stock.
> - **GAP-slot-B-location:** all three bootrams contain the default map `25m[tclinux],25m[tclinux_slave],8m[opt0],8m[opt1],56m[ubifs]`
>   **[V backup]**, and the community `bootram> mtd` capture shows `tclinux_slave` 0x1980000-0x3280000
>   (`<scratchpad>/community/analysis/bootram-mtd.txt`), while Linux has `image1` at 0x2280000. The stock TRX total (0x1af9a2b) is
>   larger than 25 MiB (`tclinux partition size < its real size` string). Where the bootloader really reads slot B is unknown.

---

## 0. Standing safety rules (apply to every milestone)

S1. **Fibre unplugged** (physically disconnected at the ONT) whenever any OpenWrt build runs, RAM or NAND, until M9 G5. The
    laser/BEN state under OpenWrt is unknown: no UX3320/PON driver, no identified TX-disable GPIO (GPIO18 is an input), unknown
    UX3320 power-on default. HANDOFF.md says LOS=0 while also saying the fibre is probably not attached; a read-only check by the
    reviewer showed PHY "unplug" (not re-checked here). Treat the fibre state as unknown and check it physically each session.
S2. **Bootram allow-list.** Only `help`, `mtd`, `xmdm`, `memrl`, `dump`, `jump` may be typed at `bootram>`. `imginfo`/`ImageInfo`
    are added only after M0 shows their handlers do not write flash or env. Everything else in `community/analysis/bootram-help.txt`
    is forbidden, explicitly including `serial_disable` (may persist a UART-off flag and remove the only console), `httpd` and any
    TFTP path (`StartMultiUpgrade` flashes by filename: `tcboot.bin` → bootloader, RI/RI backup/BOSA/flag/flagback/config/log,
    `flaginit.bin`; **[V bootram strings]**), `flash`, `go`, `decomp`, `ipaddr`, `miiw`, `memwl`, `switchImage`, `bdstore`,
    `bdswitch`, `ddrcalswitch`, `drambistswitch`, `cpufreq`, `ritool`, `spinand_rwtest`, `reset`.
S3. **Keys.** Press only Space or Enter, only once, only at the **second-stage** "Press any key in 3 secs" prompt. Never press `x`
    or `b` (or anything) during the stage-1 "Press 'x' or 'b'" window. The PC xmodem script starts only after `bootram>` is shown and
    the `xmdm` command has been typed, and sends nothing else. Use `picocom --noreset` and quit with C-a C-q, so DTR/RTS toggles
    on the ESP32 bridge cannot inject bytes at `bootram>`.
S4. **No BMT-enabled kernel without the dry-run patch.** Any kernel whose DTS has `econet,bmt` must carry
    `50-local-debug/0501-en75-bmt-dry-run.patch` (see §2.4) and a mandatory `econet,assert-reserve-size`, until M4 is approved.
S5. **Labels.** OpenWrt's `490-ubi-auto-attach-mtd-device-named-ubi-or-data-on-boot.patch` (generic/pending-6.18) auto-attaches
    an MTD named `ubi`, else `data` **[V]**. In every DTS, stock partitions are renamed (`nokia_data`, `nokia_config`, `nokia_log`,
    …). The labels `ubi` and `data` are used only for OpenWrt's own UBI. The DTB audit checks this.
S6. **Never written by anything we run:** bootloader, romfile, image1 (slot B), image_oflt, config, log, extfs, bosa, ri, riback,
    data, everything from logical 0xdcc0000 to the end of the chip, and the BMT/BBT pool. Flag/flagback only through the M3 tool,
    after M0 closes and with the owner's OK.
S7. **RAM-session budget.** The bootloader writes flag/flagback on every power-up (see R21). After each RAM session, power-cycle
    into stock, let it boot fully, and check read-only (`hexdump -C -n 32 /dev/mtd10` and `/dev/mtd11` via the helper) that word1
    (next_active) and word4 (boot_fail_num) are 0 **[I word meaning, from #26932]**. In each RAM session, read and log the counter
    from the RAM OS. At most **3** consecutive RAM sessions per full stock boot.
S8. A rollback/recovery path is listed as **available** only after it has been executed once on this unit.

---

## 1. Target end state and definition of done

"100% OpenWrt" means the stock Nokia firmware no longer runs, and every function the owner uses is served by an OpenWrt image
built from OpenWrt `main` on the newest kernel OpenWrt supports for `econet`. Today that kernel is **6.18 LTS** with the econet
backports, which already contain the EN7528 code merged in v7.1 to v7.4 (see §2). The stock image stays recoverable throughout.

| # | Function | Done when (all verified on hardware, after power cycles, from NAND, not RAM) |
|---|---|---|
| D1 | Boot | Power-on boots OpenWrt from NAND without UART interaction, 20/20 cold boots. `boot_fail_num` stays 0 (no silent fallback; the G-140W-C threshold is 9 **[I]**, ours is found in M0). 4 CPUs (2 cores / 4 VPEs) online. Passes the #25441 reproducer (M2 step 7) and 24 h mixed load without panic or slab corruption. |
| D2 | NAND install and sysupgrade | Documented install from RAM-boot. `sysupgrade` (keep settings) and `sysupgrade -n` both work 5/5, including Nokia bootram handling as determined in M0. Partitions OpenWrt must never write are `read-only` in the DTS. UBI survives 10 upgrades with no ECC or UBI errors. |
| D3 | LAN/DSA | lan1-lan4 (DSA on the on-die MT7530) at 1 Gbit/s, labels matching the front panel. Bridged LAN, DHCP, IPv6 RA. Line-rate L2 switching. Routed throughput measured against the stock baseline (B0). |
| D4 | Wi-Fi | MT7603E 2.4 GHz (PCIe0) and MT7663 5 GHz (PCIe1) as AP with **factory calibration** from an OpenWrt-owned `calibration` UBI volume populated from md5-checked extfs items. Client RSSI at fixed spots within ~2 dB of the B0 stock baseline per channel. MACs from ri (+9, +13). WPA2/WPA3, 24 h stable. |
| D5 | USB | One USB 2.0 port, VBUS via GPIO11. Mass storage works. Hot-plug works. |
| D6 | LEDs/buttons | All board LEDs mapped with correct polarity and sane default triggers, matching the B0 truth table. Reset (short = reboot, long = factory reset / failsafe), WPS, WLAN rfkill and LED-toggle buttons work. LAN LEDs via PHY LED offload with the per-port mapping measured in M2 (not assumed). |
| D7 | MACs | All MACs derived from `ri`+0x3e (gmac0 +0, 2.4G +9, 5G +13, WAN/PON as stock). No random MACs. No writes to `ri`/`riback`. |
| D8 | GPON | The ONT ranges to **O5** on the owner's ISP OLT using the unit's own identity read from `ri` at runtime. BOSA (UX3320 at I2C 0x51) is driven with this unit's calibration from `bosa`. Optical TX power / bias / temperature from UX3320 DDM match the stock baseline; extinction ratio is checked only if the owner has suitable optical equipment. OMCI completes MIB upload and provisioning (incl. safe handling of OLT software-download requests), and the ISP service comes up on an OpenWrt `wan`. Survives fibre unplug/replug and reboot. LOS/PON LEDs work. Laser is off by a verified mechanism until valid calibration and identity are present. |
| D9 | VoIP | **Decision required (§6).** Default proposal: out of scope (no driver for the PEF32001 DXS SLIC or the EN7528 PCM). Done = documented as unsupported, FXS left unpowered. |
| D10 | Web UI | LuCI included in the image (https via uhttpd + self-signed cert). Status, Wi-Fi, LAN, and later a GPON status page. |
| D11 | Easy install | A reproducible, documented install procedure: one PC script (bootram login manual, xmodem push, `jump`) and one command in the RAM-booted OpenWrt (`sysupgrade -n`). A non-UART install from the stock root shell is a stretch goal (M7). Bootram `httpd`/TFTP is **not** an install path (S2). |
| D12 | Recovery | Documented and **executed once** (S8): (a) OpenWrt failsafe, (b) RAM-boot via bootram, then the recovery initramfs restores slot A, (c) boot stock from slot B (only after the pre-M4 slot-B gate passed), (d) full return to stock (slot A rewrite + flag), (e) raw-NAND image for an external SPI-NAND programmer, proven by a read-only programmer dump. Optional research: stage-1 `x` upgrade path and `image_oflt` as bootloader-level rescue (read-only research, never used without a new decision). |
| D13 | Watchdog | Either a clean-room EN7528 watchdog driver (stock uses one, IRQ 51 **[V research]**) with a DT node, or a documented limitation ("hard hang never recovers"). M1/M2 confirm the bootloader does not leave a hardware watchdog armed (RAM OS idle > 30 min). |

"Latest upstream kernel" is defined as: the OpenWrt `main` kernel for `econet` (6.18.x, following every OpenWrt stable bump),
plus a **parallel mainline branch** on v7.4 that boots the board in RAM and is used to upstream our patches (M10). The product
moves to 7.x when OpenWrt `main` gains a generic 7.x kernel. That timing is **[I]**.

---

## 2. Base and patch queue

### 2.1 Base [V unless marked]
| Item | Pin | Note |
|---|---|---|
| OpenWrt | `main` @ `cbfbf7c3ccf713453f148cf1090d937d73a8d46a` (2026-11-30), cloned at `/home/ankur/g2425g-openwrt-port/openwrt` | Rebase weekly. EN7528 exists only on `main`; `openwrt-25.12` has en751221 only. |
| Kernel | 6.18.64 (`target/linux/generic/kernel-6.18`), `target/linux/econet/patches-6.18` (61 patches) | Follow PR #26893 (6.18.65) and later bumps. kernel.org LTS is 6.18.66. |
| Feeds | packages `cb5ea4b9aa92`, luci `50e4585f1064`, routing `ea8633da9c46`, telephony `06feffc2c154`, video `cad79c97f6aa` | Proposal: drop the `video` feed. |
| Toolchain | GCC 15.3.0, binutils 2.46.1, musl, `mipsel_24kc` | Built and installed 2026-12-01. |
| econet-eth | in-tree pin `3ba0abe30cfa` | Bump to `9644850` (master; 10 commits after `3ba0abe` **[V git]**). Update `PKG_SOURCE_VERSION`, `PKG_SOURCE_DATE` and `PKG_MIRROR_HASH`. |
| Nearest boards | DASAN H660GM-A, JioFiber JCOW407/414 (EN7528, same radios); Nokia G-240G-E (EN751221, same partition map); Nokia G-140W-C PR #26932 (Nokia bootram handling, EN751221 big-endian) | |

**No extra kernel patches are required for the first RAM boot (v0a).** The community port boots the same hardware on stock
upstream econet plus a board DTS **[V community PROGRESS]**. Any BMT-enabled boot needs the dry-run patch (S4).

### 2.2 What to carry (product, 6.18)
| ID | Source | What | When | Status |
|---|---|---|---|---|
| P-pr26893 | OpenWrt PR #26893 (head `994ec521a3`) | kernel 6.18.65 | when convenient. The PR is **not** based on BASE `cbfbf7c3cc`: generate 0101 by rebasing onto BASE, not by `format-patch` of the branch as-is. Drop once merged. | routine |
| P-ethbump | econet_eth `9644850` | version bump (+DATE, MIRROR_HASH) | M2 | carry |
| P-eth17 | econet_eth PR #17 head `6da7bcc` (base `9644850`) | 4 commits: `233f787` RX IP-header alignment, `dd08b8b` wake only stopped TX queues, `16a2536` threaded NAPI module param, `6da7bcc` 1024 RX descriptors per QDMA ring **[V git fetch]** | M2/M6. Review the RX-ring memory cost on a 256 MiB board before taking `6da7bcc`. | carry |
| P-eth19 | econet_eth PR #19 head `d57aac9` (base `9644850`) | don't lose the first RX IRQ | M2/M6 | carry |
| P-pr25441 | OpenWrt PR #25441 (head `6ecc4ee88f`) | post-DMA cache flush on 1004K/34K without IOCU | decided by the M2 step-7 reproducer (TCP TIME_WAIT churn from a Wi-Fi client), not by stress-ng alone; disputed upstream | conditional |
| P-pr26737 | OpenWrt PR #26737 (head `85a337e8eb`) | EN7528 PCIe RC0 Gen1 cap + skip retrain; TRX `--pad` | Probably **not needed** (community boots both radios without it **[V]**). | conditional |
| P-pr26932 | OpenWrt PR #26932 (head `9e4317e77f`) | Nokia bootram copy at sysupgrade, bootcount init, flag en75_chboot, calibration UBI volume, no-remap slot A | **Design reference only, with deliberate deviations** (§2.3): no `en75_chboot` in `platform_pre_upgrade` (it calls `/sbin/en75_chboot openwrt` there **[V platform.sh l.35]**), bootcount writes only when word4 ≠ 0 (theirs rewrites the flag on every flash boot **[V init.d/bootcount]**), verified flag+flagback writes (upstream `en75_chboot` does `flash_erase` then `dd`, no read-back, `flag` only **[V]**), commit word from M0 (theirs uses commit=1 for openwrt **[V]**, stock here has commit=0 **[V backup]**). Port only after M0 confirms the bootram model. | adapt |
| P-ppe | econet_eth PR #13 head `a31f0c4`, PR #18 head `36ad1d6` (both based on `3ba0abe`) | PPE/FOE hardware NAT (#18 adds DSA offload for EN7528) | after M6, optional. Expect rebase conflicts onto 9644850 + #17/#19. Known DSA+PPE and TCP-to-router issues. | later |
| P-pr24577 | OpenWrt PR #24577 (head `d7569c5e26`) | econet-xpon + omcid | **Never built or loaded on the G-2425G.** Reference reading only. | reference only |
| — | on-list `i2c-mt7621` EcoNet enable (2026-11-19) | possible I2C master for the BOSA | evaluate in M9 (G2) | evaluate |

### 2.3 Our own patches (new code)
- **DTS** `en7528_nokia_<model>.dts`: memory 256 MiB with `linux,usable-memory-range <0x20000 0x0efe0000>` [V community + stock iomem].
  - Compatible: derive from the `ri` model string, which reads `G-2425G` on this unit **[V backup]** (`board-hardware.md` says
    `G-2425G-A`; to be reconciled in M0 with the label on the unit). Proposed `nokia,g2425g`; optionally list the community name
    `nokia,g-2425g-a` in `SUPPORTED_DEVICES`. Settle before upstreaming.
  - Partitions: the Nokia map from `board-hardware.md` §2 under `econet,bmt` + `econet,bbt-table-size` (250 or 1000, decided by the
    M1a simulation) + mandatory `econet,assert-reserve-size = <stock bmt pool size>`. Stock partitions renamed (S5). Extra
    read-only partitions above `data` (see §4.1). `read-only` on everything except the OpenWrt kernel and `ubi`.
  - nvmem `mac-base` at ri+0x3e.
  - Wi-Fi EEPROM: nvmem cells on the OpenWrt static UBI volume `calibration` (MT7603 ≥ 0x400, MT7663 padded with 0xFF to
    ≥ 0x4da8 = `MT7615_EEPROM_FULL_SIZE`; `mt76_get_of_data_from_nvmem()` returns -EINVAL if the cell is shorter **[V review, mt76]**).
    RAM-boot DTS v1 (M2) uses read-only extfs cells (0x400 at extfs+0xa0044, 0x4da8 at extfs+0xe0044) plus a check (below).
  - LEDs, keys, USB VBUS regulator from `board-hardware.md` §3-§6. LAN LED pinmux: **unknown mapping**. `board-hardware.md` says
    GPIO31→phy1_led1 … GPIO37→phy4_led1 and calls it "the same shape as H660GM-A", but the H660 DTS maps phy1_led1→gpio37 …
    phy4_led1→gpio31 (reversed) **[V en7528_dasan_h660gm-a.dtsi l.178-200]**, and pinctrl allows any phyN_led1 on any of
    gpio31/33/35/37. Measured in M2.
  - Watchdog node only if D13 produces a driver.
- **Image** `image/en7528.mk`: `Device/nokia_<model>` derived from `Device/tclinux-ubi` with `IMAGES := sysupgrade.bin` (the
  default also builds `tclinux.trx` **[V image/Makefile l.68]**), `DEVICE_COMPAT_VERSION := 1.0` from the start, the Nokia 0x118 LE
  header, `TRX_LOADADDR 0x80002000`, and an initramfs-only test device. Whether `tclinux-free-bootbase-jump` and a bootram tail are
  used at all depends on M0 item (a).
- `image/tclinux-trx.sh`: add `--hdrlen 0x118` and LE kernel-length (0x50), rootfs-length (0x54) and bootram-length (0x9c) fields
  **[V backup headers]**. Keep the 256-byte default. Build-time check of compressed kernel size if M0 imposes a fixed klen.
- `base-files`:
  - `board.d/01_leds`, `02_network` (lan1-4, later `wan`), `10_fix_wifi_mac` if needed.
  - `lib/upgrade/nokia.sh` (only if M0 shows a TRX-tail bootram is consumed): source bootram from one fixed place decided by M0,
    read it into RAM **before** slot A is erased, compare its SHA-256 with a value pinned on the device at install time (never
    distributed), refuse anything else. `platform_check_image` checks the TRX magic, hdrlen 0x118 and that the bootram source is
    present and matches the pin (today it returns 0 for listed boards without checking).
  - `sbin/en75_chboot` LE case + `etc/init.d/bootcount` LE variant: read-modify-write of the **whole block** (keeps the version
    strings at 0x18-0x5f), write `flag`, read back and compare, then `flagback`, in the order M0 determines; bootcount writes only
    when word4 ≠ 0; never called from `pre_upgrade`. Unit-tested on scratch copies of `mtd10_flag.bin`/`mtd11_flagback.bin`. The
    commit word and any serial-disable field are written only after M0 gives their semantics.
- **Recovery initramfs** (M3): DTS with BMT on (dry-run patch removed only for this image, owner OK), `econet,assert-reserve-size`,
  no remap, one writable partition `nokia_slot_a` 0x80000/0x2200000, everything else `read-only`, no `ubi`/`data` label; a script
  that checks the backup's SHA-256, writes it with `mtd write`, reads back and hashes.
- mt76 changes: none planned.

### 2.4 Patch-queue layout (`/home/ankur/g2425g-openwrt-port/patches/`, to be created in M0)
```
patches/
  BASE                         # openwrt commit + feed commits this queue applies to; updated on every rebase
  series                       # ordered list (quilt-style); apply with `git am` onto branch g2425g
  apply.sh                     # resets openwrt/ to BASE on branch g2425g and runs `git am` over `series`
  00-feeds/                    # feeds.conf tweaks (drop video), feed pins
  10-openwrt-prs/              # PR# + head hash in the filename; rebased onto BASE
    0101-pr26893-994ec521a3-kernel-6.18.65.patch        (rebased onto BASE; drop when merged)
    0120-pr25441-6ecc4ee88f-mips-1004k-post-dma-flush.patch (conditional, see M2)
  20-econet-eth/               # PKG_SOURCE_VERSION/DATE/MIRROR_HASH bump + patches/ for PR17-6da7bcc, PR19-d57aac9
  30-kernel-6.18/              # extra target/linux/econet/patches-6.18/9xx-* (empty at start)
  40-board-g2425g/             # OUR board support
    0401-...-ramboot-v0a.patch            (M1a: initramfs-only, no econet,bmt, one read-only all_flash)
    0402-...-ramboot-v0b.patch            (M1b: BMT, renamed labels, all read-only, assert-reserve-size)
    0403-...-hw-complete.patch            (M2)
    0404-...-tclinux-trx-nokia-header.patch (M3)
    0405-...-nand-install-sysupgrade.patch (M3/M4)
    0406-...-recovery-initramfs.patch     (M3)
  50-local-debug/              # NEVER in production
    0501-en75-bmt-dry-run.patch  # MANDATORY for every econet,bmt boot before M4: w_write / w_erase_one / w_mark_bad /
                                 # w_erase_pending / w_sync_tables log "DRY-RUN would <op> block N" and return -EROFS
                                 # without touching NAND. Belt-and-braces: spinand/snfi program+erase return -EROFS too.
  60-gpon/                     # M9: clean-room PON PHY/MAC kmod, ux3320 optics, omci daemon, luci app
  70-voip/                     # empty unless the owner opts in
  mainline-7.x/                # separate series on torvalds v7.4 (M10), not applied to openwrt/
    BASE
    0001 mips: econet: add EN7528 SoC (OpenWrt 100; author Ahmed Naseef: post only with his authorship/SoB or coordination)
    0002 timer (OpenWrt 101, or Caleb's timer v12 + econet,en751627-timer)
    0003 pinctrl-airoha gpio direction fix (102 / Zhang 01/12)
    0004..7 Kconfig "|| ECONET" for SNFI (303), xHCI (310), GPIO (320), 8250_airoha (887)
    0008 en7528.dtsi (mainline has only en751221.dtsi [V kup-linux/tip arch/mips/boot/dts/econet/])
    0009 dt-bindings: econet,en7528 SoC + board compatible, en7528-xhci, USB PHY
    0010-11 USB PHY (914 or Caleb v1) + xHCI LTSSM quirk (915)
    0012 G-2425G DTS with a raw read-only all_flash (no BMT on the mainline branch), econet-eth as external module
configs/
  en7528-initramfs.seed        # exists
  g2425g-ramboot.seed          # M1 (initramfs, minimal, no luci, xz/lzma initramfs compression)
  g2425g-full.seed             # M6
```
Rules: every patch has `From:`/`Subject:`/provenance (PR number + head hash or upstream commit). No device secrets in any patch.
No vendor-derived (ECNT/Nokia) code in `40-` or `60-`. Bootram bytes are never committed.

---

## 3. Milestones

Legend: **PC** = runs on this PC unattended. **OWNER** = owner at the device with the UART (3.3 V adapter on J431, 115200 8N1;
check adapter levels first **[V community]**). **OpenWrt writes** = what our code writes. **Bootloader writes** = what the stock
bootloader writes by itself on power-up (flag/flagback, R21).

### M0: Preparation and closing research gaps (PC only, writes: none)
1. **GAP-stock-image-bootloader.** Disassemble stage 1 (`mtd0` 0x0-0x20000), the mtd0 LZMA bootram (0x20000) and both TRX-tail
   bootrams (Ghidra; venv; `python -I`). Answer, citing addresses:
   (a) **Which bootram runs**: mtd0+0x20000, tail of slot A, or tail of the active slot? Start at `get bootram address`,
       `bootram_start_addr`/`bootram_end_addr`. Is the HMAC/efuse `verify.img`/`decrypt` path enforced on this unit? What consumes
       the TRX tail (loaded, or a bootloader-update payload that stock upgrade writes into mtd0)?
   (b) Flag/flagback: word semantics (commit, next_active, image valid ×2, boot_fail_num **[I from #26932]**), who writes which
       copy and in which order, the `boot_fail_num` threshold, **which events increment it** (power-up, wrong bootram password,
       reset from 3 wrong tries), whether auth failures persist, and what `read_flag_flash error` / `flag erro prepare upgrade image A`
       do on a blank flag.
   (c) TRX validation: CRC range, rootfs length check, and the **A-length** question. Slot A klen=0x3960f9, slot B klen=0x396268
       (header 0x50; rlen 0x54; bootram length 0x9c; total = 0x118+k+r+b) **[V backup]**. Does booting B use A's klen or A's
       bootram offset?
   (d) `flash <dst> <src> <len> <oob>`: BMT/ECC behaviour (research only; never run).
   (e) `switchImage`, `imginfo`/`ImageInfo`, `httpd`/TFTP (filename → partition table), `serial_disable` (persistent?), stage-1
       `x`/`b` upgrade/xmodem path (last-resort research only, never used).
   (f) Auth routine vs the community analysis (their fw `JJIJ50`, ours `IJJK17`).
   (g) **Which partition map each command uses for slot B** (`25m[tclinux],25m[tclinux_slave]…` default table vs the Linux map),
       how the "A-length" and slave offsets are derived, and where the bootloader reads image1.
   (h) How `reservearea` (0xddc0000-0xe000000) relates to the BMT pool, the real pool size (`bmt pool size: %d`), and what the
       bootloader keeps in 0xdcc0000-pool (`MSTC read/write flag: commit_flag_addr`, `bdstore <flash dst>`; upstream
       `en75_chboot` stores the boot flag in `reservearea` block 12 on SmartFiber XP8421-B **[V en75_chboot]**).
   (i) Whether `check_boot_version` compares the TRX version string with the flag strings (flag+0x18 `…IJJK17`, +0x28 `…IJJK06`,
       +0x3c `Bootbase1.1-Aug-11-2023…` **[V mtd10_flag.bin]**), and who writes flagback.
   (j) **What boots `image_oflt`** and when (`oflt tclinux.bin read error!`, `start to upgrade oflt image`, `OFLT-TCLINUXFITS`).
       It holds a valid TRX: `HDR2`, hdrlen 0x118, total 0xce8b6e, version `3FE49107HJHK39` **[V backup]**.
   Output: `notes/research/stock-bootloader.md`. The password goes only under `backups/`. **M3's image design is gated on (a), (c), (g).**
2. **GAP-community-port.** Audit `community/patches/0001-0004` and their DTS against `board-hardware.md`. Output
   `notes/research/community-port.md`.
3. **TRX round-trip proof.** PC tool (ours) that parses the 0x118 LE header and re-packs kernel + rootfs + tail from
   `mtd2_linux.bin` into a byte-identical TRX. Also run it on `mtd4_image1.bin` and `mtd5_image_oflt.bin`.
4. **BMT simulator** (`tools/en75_bmt_sim.py`, ours): re-implements `r_scan_reserve`, `try_parse_bbt` (table size 250 and 1000),
   `try_parse_bmt` and `block_is_erased` over a raw dump with OOB/FDM bytes. Input arrives in M1a.
5. Create the `patches/` skeleton (§2.4), `apply.sh`, `configs/g2425g-ramboot.seed`, and `0501-en75-bmt-dry-run.patch`.
6. DTS **v0a**: no `econet,bmt`, one read-only `all_flash`. DTS **v0b**: BMT, renamed labels (S5), every partition `read-only`
   incl. the regions above `data` (§4.1), no `enable-remap`, no `can-write-factory-bbt`, `econet,assert-reserve-size` **mandatory**
   (value filled in after M1a; v0b is not built before that).
7. Build the images. Size criteria (kernel is zboot `vmlinuz.bin`: en7528 `KERNELNAME:=vmlinuz.bin`, `CONFIG_ZBOOT_LOAD_ADDRESS=0x80020000`
   **[V]**; the decompressor writes vmlinux to `load-$(CONFIG_ECONET) = 0xffffffff81000000` with no overlap check **[V kup-linux/tip
   arch/mips/econet/Platform]**):
   - 0x80020000 + (`_end` of the zboot ELF, which includes `.appended_dtb` and the `.heap` of `BOOT_HEAP_SIZE` in `.bss`
     **[V arch/mips/boot/compressed/ld.script, head.S]**, measured as `_end - load address`) + any DTB appended after the file
     **< 0x81000000** (≈ 15.8 MiB). Read `_end` from the ELF in `build_dir`.
   - The xmodem transfer (file size from 0x80020000) ends below the bootram link address 0x81f00000 **[V community]**.
   - Use xz/lzma initramfs compression for larger test images.
8. **DTB audit** (`dtc -I dtb`): `read-only` on every partition except those a milestone allows; no `ubi`/`data` label on any stock
   partition; `econet,assert-reserve-size` present whenever `econet,bmt` is; no `enable-remap`/`can-write-factory-bbt`; the
   dry-run patch present in the kernel (`strings` for "DRY-RUN") whenever `econet,bmt` is present.

Verification: round-trip TRX byte-identical; images build and pass size checks and the DTB audit; both gap reports written.

### B0: Stock baseline and stock UART capture (OWNER, before any OpenWrt boot; OpenWrt writes: none; bootloader writes: its usual)
1. With UART attached (picocom `--noreset`, no keys pressed), capture a **plain stock boot log**: NAND mfr/dev ID, `bmt pool size`,
   BMT/BBT init lines, printed version strings, which bootram prints (version string), watchdog hints.
2. Before any flash write: client RSSI at fixed spots per channel (2.4/5 GHz), iperf LAN↔LAN / LAN↔Wi-Fi, LED/button truth table.
3. **Owner decision:** connect fibre to stock for a provisioning capture or not (TR-069 may push firmware into slot B). If yes:
   read-only `cfgcli -g` WAN/VLAN/OMCI-related keys, `/proc` pon/omci status, ONU-G/ONU2-G/software-image values, UX3320 DDM
   values as stock reports them. Afterwards re-hash `image1` and refresh the backup if it changed. Then unplug fibre (S1).
4. Read-only `sha256sum /dev/mtdN` snapshot of every partition from stock (fresh reference for M1).

### M1a: First RAM boot, raw, no BMT (OWNER + PC; OpenWrt writes: **none**; bootloader writes: flag/flagback)
Pre-conditions: M0 done, B0 step 1 and 4 done, fibre unplugged, password stored under `backups/` only.
1. Power on, follow S3: one Space/Enter at the second-stage prompt, password once. 3 wrong entries reset the board **[V community]**.
2. At `bootram>`: only allow-list commands (S2): `help`, `mtd` (capture both).
3. Type `xmdm 80020000 <len-hex>`, then start the PC sender (≈10-12 min for 6-8 MB). `memrl`/`dump` first and last words. `jump 80020000`.
4. Capture the full boot log: SPI-NAND ID, ECC status, CPUs, memory. Read and log flag/flagback words (S7).
5. **Raw dumps, before any BMT kernel ever runs:** from the read-only `all_flash`:
   (1) `nanddump --noecc --oob --bb=dumpbad` of the whole chip; (2) an ECC-on `nanddump --oob --bb=dumpbad`. Stream both to the PC,
   dump each **twice** and compare hashes (stable reads), record the bad-block list. Verify first that spi-airoha-snfi + spinand
   support `MTD_OPS_RAW` OOB reads on this chip; if raw is unsupported, record that and treat D12(e) as unproven. Copy to
   `backups/raw-<date>/` (gitignored).
6. On the PC: run the BMT simulator over the raw dump. Proceed to M1b only if it predicts "BBT & BMT found", **zero** NEED_ERASE
   blocks in the reserve area, a reserve size equal to the stock `bmt pool size` (B0), and lists all BMT mappings.
7. Compare the static set (§3 gate definition below) at physical offsets derived from the raw dump + BBT/BMT (physical = logical
   only below the first bad/mapped block).
8. Leave the RAM OS idle > 30 min (watchdog check, D13). Power-cycle into stock; S7 check.

### M1b: RAM boot with BMT, dry-run (OWNER + PC; OpenWrt writes: **none**, enforced by 0501; bootloader writes: flag/flagback)
Pre-conditions: M1a step 6 passed; v0b built with `econet,assert-reserve-size` = stock pool size and the dry-run patch; DTB audit passed.
1. Same RAM-boot procedure. Check dmesg: "BBT & BMT found", reserve size, `usable space`, the `BMT mapped worn block` list.
2. **Abort** (power off, no further sessions until analysed) if dmesg shows any of: `DRY-RUN would`, `needing erase`, `BMT written`,
   `reconstruct`, `BBT found, BMT missing`, `LIKELY DATA LOSS`, `UBI: auto-attach`/`ubi0` on any stock partition, any MTD/UBI error.
3. Hash gate (below). Record every BMT mapping; feed it to M3 step 5.
Rollback: power cycle, S7 check.

**Hash gate (M1a, M1b, M4 and later re-hashes):**
- *Static set*, must match byte for byte the fresh B0 snapshot **and** `backups/mtd-2026-12-01/SHA256SUMS`: bootloader, romfile,
  linux (while still stock), image1, image_oflt, bosa, ri, riback, and the new read-only regions above `data` (B0 snapshot only;
  M1a raw dump is their first backup). `extfs` joins the static set if it matches between 2026-12-01 and B0.
- *Flag/flagback*: compare with word4 (boot_fail_num) masked; any other difference is an abort.
- *UBI partitions* (`nokia_config`, `nokia_log`, `nokia_data`): informational only (stock writes them); check the UBI EC/VID magic.
- *mtd3 `rootfs`*: computed as `linux` + 0x396211, length 0x1e69def (0x118 + slot-A klen **[V header]**); hashed as a slice of
  `linux`, not separately.
- No claim of an exact return to the 2026-12-01 state anywhere: UBI partitions and flag drift by design.

### M2: Full hardware bring-up in RAM (OWNER for physical checks, PC for builds; OpenWrt writes: **none**)
DTS v1 adds LEDs, keys, USB VBUS, PHY LED pinmux, mt76 nvmem cells (read-only extfs), ri MACs. econet_eth bump + #17/#19.
S1, S4 and S7 apply to every session.
1. LAN: one cable moved port by port; record link **and which front LED lights per port**, then fix the pinctrl mapping. iperf3
   compared with B0.
2. Wi-Fi: both radios as AP. Before enabling the AP, a preinit check: md5 of the extfs payload equals the item header's md5
   (verified on the backup: the md5 covers 0x200 bytes for the 2.4 GHz item at extfs+0xa0000 and 0x600 bytes for the 5 GHz item at
   +0xe0000; the +0x300000 mirrors are identical **[V backup]**) and the chip IDs read 0x7592 / 0x7663. Verify the EEPROM the driver
   uses via debugfs `mt76/eeprom` against the blob (the driver log does not show the source). RSSI vs B0.
3. MACs: compare with stock-derived offsets (values stay out of notes).
4. USB: enumerate, mount, VBUS toggle.
5. LEDs: each `/sys/class/leds/*` on/off → owner reports which LED; compare with B0 truth table. **Never export or drive GPIO2**;
   leave GPIO18, 21, 38 alone.
6. Buttons via `cat /sys/kernel/debug/gpio` (reset GPIO0 [I], WPS 34, WLAN 30, LED 32).
7. **SMP reproducer for #25441**: a Wi-Fi client runs a multi-thread short-connection TCP hammer (≈10 threads, hundreds of
   concurrent TIME_WAIT sockets, as in the PR) against a service on the router for ≥ 2 h. Run without P-pr25441, with it, and with
   `maxcpus=1`. Pass = 0 oops and 0 slab warnings. Then 24 h mixed load (LAN + 2× Wi-Fi + stress-ng). Budget the sessions under S7.
8. Watchdog idle test repeated on the full image (> 30 min).
Verification: D3-D7 criteria met in RAM. Rollback: power cycle.

### M3: Image format, sysupgrade, boot-flag tooling and recovery image (PC only, writes: none)
Gated on M0 (a), (b), (c), (g), (i).
1. `tclinux-trx.sh --hdrlen 0x118` LE (§2.3). Check against the M0 round-trip tool.
2. `Device/nokia_<model>`: `IMAGES := sysupgrade.bin`, `DEVICE_COMPAT_VERSION := 1.0`, kernel partition 4 MiB, kernel recipe per M0.
   **A-length:** if M0 shows booting B depends on A's klen or bootram offset, slot A's klen is written **equal to slot B's klen**
   (read at sysupgrade time) with the tail at hdr+klen, and the compressed kernel must fit in that (≈ 3.6 MiB, checked at build);
   otherwise put OpenWrt in slot B (owner decision 2). Padding like upstream (`tclinux-trx.sh` 4 MiB, #26932 `0x3e0000-hdr`) only keeps
   OpenWrt-vs-OpenWrt consistent and does not protect stock in B.
3. `lib/upgrade/nokia.sh` (only if needed per M0 (a)): fixed source, pinned SHA-256, read into RAM before erase, refuse otherwise.
   `platform_check_image` as in §2.3. No flag write in the same sysupgrade.
4. `en75_chboot` LE case and `init.d/bootcount` as in §2.3; unit tests on scratch copies of the flag backups (incl. simulated power
   cut between erase and write, and a blank flag).
5. NAND DTS v2: `tclinux_kernel` 0x80000/0x400000, `ubi` 0x480000/0x1e00000. **Only if** the M1b mapping list shows no BMT mapping
   with a `from` block inside 0x80000-0x2280000 (vendor BMT remaps on every boot wiped UBI on the G-140W-C **[I #26932 text]**);
   otherwise move the UBI start past the mapped blocks. No `enable-remap`. Also only if M0 (g) shows slot B is not read from inside
   0x480000-0x2280000 (e.g. 0x1980000).
6. **Calibration volume:** at install, copy both extfs blobs (md5 + chip-ID checked) into static UBI volume `calibration`, 5 GHz padded
   to 0x4da8; nvmem cells point there.
7. **Recovery initramfs** (§2.3) built and dry-run on the PC (script logic against scratch copies).
8. Offline test of nokia.sh / header logic against scratch copies; the M0 parser accepts the result.
Verification: images build; offline header/CRC validation; unit tests pass; code review against M0.

### Pre-M4 gates (each needs the owner's explicit OK; done while slot A is still stock)
- **G-recovery:** RAM-boot the recovery initramfs once with slot A still stock; run it in verify-only mode (read slot A, hash equals
  `mtd2_linux.bin`, no write). Its write mode is exercised only for real in a rollback.
- **G-slotB:** with UART attached: hash flag/flagback (stock, read-only) → bootram `switchImage` (owner OK; this writes the flag) →
  confirm from the UART log that IJJK06 boots and from where (0x2280000 vs 0x1980000) → in IJJK06, snapshot hashes of
  config/log/data/flag/linux and note any migration, image-sync, validity marking or TR-069 activity (fibre unplugged) → switch back
  to A → hash flag/flagback and the static set again. Document the observed behaviour. Until this passed, D12(c) is not available.
- **G-programmer:** NAND part identified (B0/M1a log); owner confirms a compatible SPI-NAND programmer and the ability to clip or
  desolder; a read-only programmer dump has been taken and matches the M1a raw dump (accounting for ECC/OOB). Until then D12(e) is
  not available.
- **G-docs:** the M7 recovery runbook drafted for the paths that exist.

### M4: First NAND install (OWNER + PC; OpenWrt writes: slot-A kernel + slot-A `ubi` only; **requires the owner's explicit OK**)
Pre-conditions: M0 GAP closed, M1a/M1b passed, M3 done, all pre-M4 gates passed, owner approves this exact step.
1. RAM-boot the M3 install initramfs. Re-run the hash gate.
2. `sysupgrade -n -v <...-squashfs-sysupgrade.bin>`. Writes only `tclinux_kernel` and `ubi`.
3. Flag changes only if M0 shows the active-slot flag must change, as a separate step after the image write (R17).
4. Reboot with UART attached; watch stage 1 → bootram (which one, per M0) → OpenWrt.
Verification: OpenWrt boots from NAND; config persists after `firstboot` + reboot; `boot_fail_num` stays 0 after 10 reboots.
Re-hash the static set (must match) and flag (word4 masked); UBI partitions informational.
Rollback (only paths marked executed count, S8):
1. bootram `switchImage` → stock IJJK06 in slot B (**executed in G-slotB**).
2. RAM-boot the recovery initramfs and write `mtd2_linux.bin` back to slot A (**verify-mode executed in G-recovery**). A power cut
   mid-write leaves slot A empty: then path 1.
3. Bootloader fallback after N failed boots — **[I], not counted as available**; the bootloader may crash before counting.
4. External programmer with the M1a raw dump (**available only after G-programmer**).
5. Research only, never used without a new decision: stage-1 `x` upgrade path, `image_oflt`.

### M5: Persistent operation and slot switching (OWNER; OpenWrt writes: OpenWrt partitions + flag via tested tools)
`sysupgrade` 5×, `sysupgrade -n` 5×, `en75_chboot factory` → stock boots → back → OpenWrt boots. 50 cold boots (smart plug if
available). UBI wear/ECC counters. Re-hash static set after each stock boot. Verification: D1, D2. Rollback as M4.

### M6: Product image (PC builds, OWNER tests)
LuCI (+ luci-ssl), wpad-mbedtls, USB storage/block-mount, LED triggers, `02_network` lan1-4 and an optional **interim WAN** (e.g.
lan4 as `wan` behind an external ONT/router). econet_eth with #17/#19. Optionally PPE (#13/#18, rebased) behind a config flag.
Verification: D3-D7, D10, D13 (driver or documented limitation).

### M7: Easy install and recovery documentation (PC + OWNER validation)
- `tools/g2425g-ramboot.sh`: waits for `bootram>` + the typed `xmdm` command (S3), then pushes; `memrl` checks. Password manual.
  Never sends `flash`, `switchImage` or anything outside S2.
- Bootram `httpd`/TFTP: **forbidden on the owner's unit** and never presented as an install or recovery path, unless M0 disassembly
  proves a RAM-only load mode; the flash-by-filename names (`tcboot.bin`, `tclinux.bin`, RI/BOSA/flag/config/log, `flaginit.bin`)
  are never used (JioFiber commit `193648a73a` warns that `tcboot.bin`/`tclinux.bin` auto-flash).
- Stock-root-shell install (write the inactive slot with stock tools, switch the flag with stock tools): research only until
  proven on our unit with a full rollback.
- Recovery runbook for D12 a-e, each path executed once on the owner's unit.

### M8: Upstream the board to OpenWrt (PC, owner approves posting identity)
Pre-condition: M7 runbook done (reviewers expect tested install/recovery instructions in the commit message, as in `193648a73a`).
Rebase onto `main`, split into board / trx-tool / nokia-upgrade commits, align with whatever #26932 becomes. No device data, no
bootram bytes. Verification: CI passes and review is addressed.

### M9: GPON (long pole; OWNER + fibre + ISP; OpenWrt writes: OpenWrt UBI only)
No usable upstream code; PR #24577 not applicable. Aligned with blogic's `net/pon` RFC (2026-10-08) where possible. S1 holds until G5.
- **G0 decision:** own clean-room vs net/pon + Sirherobrine23's EN7528 xPON (licence unknown). Owner decides (§6).
- **G1 spec (PC):** behaviour of `bosa_ux3320.ko` (I2C 0x51, page register 0x7F, init sequence, LUTs, **power-on/BEN/TX-disable
  defaults**), the `bosa` partition format, `cfg.bob`/`modlut.bob`, **and the vendor PON PHY/SerDes module** (stock `phy.ko`,
  ~446 KB). Spec first, then an independent implementation. Output `notes/research/ux3320-spec.md` and `pon-phy-spec.md`, no identity data.
- **G2 I2C (RAM, no fibre):** EN7528 SIF/I2C master (0x1fbf0300 [V source]; check `i2c-mt7621`). **Read-only** probe of UX3320 ID,
  DDM, TX-disable/status bits. No register writes to the laser driver. If a TX-disable GPIO is identified, add a DT `gpio-hog`
  holding it asserted in all pre-GPON images.
- **G2b laser-off method:** define a positive laser-off mechanism (GPIO hog, UX3320 TX-disable via a reviewed write, or PON PHY BEN
  held inactive) and confirm it with an optical power meter on the ONT port under OpenWrt with no PON driver loaded and with the
  driver loaded but idle. **No fibre is attached under OpenWrt before this passes.** If the owner has no power meter, G3 waits.
- **G3 RX only (RAM, fibre attached, laser verifiably off):** GPON MAC/SerDes bring-up (0x1fb64000 / 0x1faf0000) on econet-eth
  QDMA1 via a "PON conduit" seam. Target O1→O2/O3 (downstream sync, PLOAM broadcast). The OLT never sees us.
- **G4 TX calibration (bench, no fibre):** apply this unit's `bosa` calibration into a power meter + attenuator if available. Compare
  UX3320 DDM TX power/bias/temperature with the B0 stock values. Extinction ratio only with suitable equipment; otherwise DDM
  comparison is the criterion.
- **G5 ranging (live PON, owner present):** identity from `ri` at runtime. Authentication mode per ISP (serial, PLOAM password or
  registration ID). Reach O5. Rogue-ONU guard: retry limits, laser off on error.
- **G6 OMCI:** userspace daemon emulating the stock ME set with values from the B0 capture: ONU-G/ONU2-G identity (ALCL, version
  strings), software-image MEs reporting stock-equivalent data, **safe refusal/ignore of OLT software-download** (Software image ME),
  ANI-G optical levels from UX3320 DDM, VEIP/HGU as the ISP expects. Candidate open stacks not yet researched.
- **G7 datapath:** GEM/T-CONT → `wan` → ISP VLAN / PPPoE / DHCP / IPv6. LuCI status page. PON/LOS LEDs. Dying-gasp (GPIO2 / IRQ 41)
  signalling handled read-only (input/IRQ only; never driven).
Verification: D8. Rollback: unload modules (laser off by the G2b mechanism), `en75_chboot factory` if service is needed urgently.

### M10: Mainline-kernel track (PC, RAM-boot only; parallel from M2 onward)
v7.4 (final expected mid/late Dec 2026 **[I]**) + `patches/mainline-7.x` (§2.4, now incl. en7528.dtsi and bindings) + econet-eth as an
external module. Busybox initramfs; RAM-boot as M1a, raw read-only `all_flash`, **no BMT** on this branch.
Gate: econet_eth builds against 7.4. Optional, with owner approval: post the Kconfig enables, the xHCI quirk, en7528.dtsi and
bindings; patch 100 (EN7528 SoC) only with Ahmed Naseef's authorship/SoB or in coordination with him. Review the timer v12 binding.

---

## 4. Install strategy

### 4.1 Layout (BMT-logical offsets from `board-hardware.md` §2 [V]; DTS label in brackets)
| MTD (stock name) [DTS label] | Offset / size | OpenWrt use | Ever written by OpenWrt? |
|---|---|---|---|
| bootloader [`nokia_bootloader`] | 0x0 / 0x40000 (stage 1 + LZMA bootram at 0x20000) | none | **NEVER** |
| romfile [`nokia_romfile`] | 0x40000 / 0x40000 (all 0xFF) | none | **NEVER** |
| linux = slot A (image0, stock IJJK17, active) | 0x80000 / 0x2200000 | `tclinux_kernel` 0x80000/0x400000 + `ubi` 0x480000/0x1e00000, subject to M0 (g) and the M1b BMT-mapping check | yes (M4+) |
| image1 = slot B (stock IJJK06) [`nokia_image1`] | 0x2280000 / 0x2200000 (bootram's own map may say 0x1980000: GAP) | stock fallback | **NEVER** |
| image_oflt [`nokia_image_oflt`] | 0x4480000 / 0xf00000 | none. Holds a valid TRX (`3FE49107HJHK39`) **[V]**, probably a bootloader-level rescue/fallback image **[I]** | **NEVER** |
| config [`nokia_config`] (UBI /configs) | 0x5380000 / 0x800000 | none | **NEVER** |
| log [`nokia_log`] (UBI) | 0x5b80000 / 0xc00000 | none | **NEVER** |
| extfs [`nokia_extfs`] | 0x6780000 / 0x600000 | source of Wi-Fi EEPROM (copied into `calibration` at install) | **NEVER** |
| bosa [`nokia_bosa`] | 0x6d80000 / 0x40000 (no backup copy on flash) | GPON calibration (read) | **NEVER** |
| flag / flagback [`nokia_flag`/`nokia_flagback`] | 0x6dc0000 / 0x6e00000 | slot select + bootcount; **the bootloader itself writes these on power-up** | only via the M3 tool after M0 + owner OK |
| ri / riback [`nokia_ri`/`nokia_riback`] | 0x6e40000 / 0x6e80000 | MACs, GPON identity (read) | **NEVER** |
| data [`nokia_data`] (UBI /flash) | 0x6ec0000 / 0x6e00000 | none | **NEVER** |
| (unnamed in Linux) [`nokia_gap0`] | 0xdcc0000 / 0x100000 | none; not in the 2026-12-01 backup | **NEVER** |
| bootram `reservearea` [`nokia_reservearea`] | 0xddc0000 / 0x240000 **[V community bootram> mtd]**; may hold bootloader state (boot flag on other EcoNet boards) | none | **NEVER** |
| remainder of the user area [`nokia_tail`] | 0xe000000 / up to the logical end reported by en75_bmt in M1b (size filled in then) | none | **NEVER** |
| en75_bmt reserve pool (not an MTD partition) | top ~8% of the chip: 163 good blocks from the physical end (≈ 0xEBA0000 physical if no bad blocks) **[V en75_bmt.c l.135, 1061]**; real size from the stock `bmt pool size` | read by en75_bmt; **can be written by en75_bmt at init** (R5) unless the dry-run patch is present | **NEVER** (dry-run patch until M4; afterwards only if the M1a simulation predicts no writes) |

The regions from 0xdcc0000 upward are backed up for the first time by the M1a raw dump and join the hash gate from then on.

### 4.2 Slot choice: dual-image, OpenWrt in slot A (default), stock kept in slot B
- Follows upstream econet and #26932. Whether it is safe depends on M0 (c) and (g): slot A klen=0x3960f9 vs slot B klen=0x396268
  **[V]**; if B depends on A's klen/tail offset, OpenWrt in A must reproduce B's klen (M3 step 2) or OpenWrt goes to slot B.
- If the bootram's slot B is at 0x1980000 (`tclinux_slave`), OpenWrt's planned `ubi` 0x480000-0x2280000 would overlap it: the
  G-slotB gate answers this before M4.
- Cost of A: the active stock IJJK17 is replaced; IJJK06 stays in B; IJJK17 is restorable from `mtd2_linux.bin`.
- Alternative: OpenWrt in slot B (owner decision 2).
- **Full replace (no stock slot)** rejected: no gain, loses the fast fallback.

### 4.3 Return to stock
1. Fast: `en75_chboot factory` (or bootram `switchImage`) → stock IJJK06 in slot B, **only after G-slotB passed**. Effect of IJJK06
   on IJJK17's config/log/data and on flag/slot A is whatever G-slotB observed, not assumed.
2. Full: RAM-boot the recovery initramfs, write `mtd2_linux.bin` back to slot A, then set the flag to the stock words with the M3 tool.
   Result: slot A and the static set as on 2026-12-01; UBI partitions and flag counters as stock last left them (not an exact
   return to the 2026-12-01 state).
3. Last resort: external SPI-NAND programmer with the M1a raw dump (only after G-programmer).

### 4.4 Factory image
None (`IMAGES := sysupgrade.bin`). Nokia bootram bytes, if needed at all (M0 a), are copied from the unit's own flash at install
time, pinned by SHA-256 on the device, and never distributed. Install = RAM-boot → `sysupgrade -n`.

---

## 5. Risk register

| # | Risk | Likelihood / impact | Mitigation | Gate |
|---|---|---|---|---|
| R1 | Overwriting bootloader (mtd0) → hard brick | low / critical | `read-only`; nothing addresses mtd0; S2 forbids `flash`, `httpd`/TFTP (`tcboot.bin`), and stage-1 `x`/`b` | always |
| R2 | Bootram auth: 3 wrong passwords → reset; repeated keys → reset loop; resets may bump boot_fail_num | medium / low | S3; password pre-computed offline; S7 counter check | M1 |
| R3 | The bootram that runs is not the one nokia.sh handles (mtd0 copy vs TRX tails; HMAC/efuse verify) → OpenWrt install unbootable, no prompt | **unknown** / critical | M0 (a) disassembly + B0 UART capture decide the model; M3 design gated on it; pre-M4 gates | M0, M4 |
| R4 | "A-length": booting B uses A's klen/tail offset (A 0x3960f9 vs B 0x396268 **[V]**) → stock fallback breaks once OpenWrt is in A | unknown / high | M0 (c); match B's klen or use slot B; G-slotB test | M0, pre-M4 |
| R5 | **en75_bmt writes at init**: `pub_init()` always calls `w_sync_tables()` (l.1363-1371), which erases every reserve block classed `BS_NEED_ERASE` (l.1049-1056, 486-509) and, if the BMT fails to parse while the BBT parses, writes a reconstructed BMT and erases the old one (l.1296-1300, 849-874, 560-593). These go through the master MTD, so partition `read-only` does not block them **[V en75_bmt.c @cbfbf7c3cc]**. Also wrong table size/pool size → offsets shift → writes land in ri/flag/extfs. | medium / critical | M1a raw dump + PC simulator before any BMT boot; mandatory `assert-reserve-size`; 0501 dry-run patch (S4); M1b abort strings; no `enable-remap`, no `can-write-factory-bbt` | M1a, M1b, M4 |
| R6 | ECC/OOB mismatch between stock nand_drv and airoha-snfi for pages OpenWrt writes | low-medium / high | reads proven by M1 hashes; compare OOB of stock vs OpenWrt-written pages from raw dumps; first NAND boot with UART + G-slotB passed | M1a, M4 |
| R7 | Bad blocks / wear; vendor BMT remaps in slot A wipe UBI (G-140W-C **[I]**) | low-medium / medium | M1b mapping list; UBI start after any mapped block (M3 step 5); no remap | M3, M5 |
| R8 | Wrong flag/flagback write (BE patterns, commit semantics, missing flagback, power cut between erase and write) | medium / high | LE tool with RMW, read-back verify, flag then flagback, unit tests incl. blank flag; M0 (b)(i) | M3, M5 |
| R9 | Bootcount never cleared → silent fallback | high if forgotten / medium | conditional bootcount (word4 ≠ 0); 20-boot test | M4, M5 |
| R10 | 1004Kc SMP DMA cache corruption under Wi-Fi TCP churn (PR #25441) | medium / medium | explicit reproducer (M2 step 7) | M2 |
| R11 | GPIO2 driven → power cut or SLIC reset | low / low-medium | not in DTS; never exported | M2 |
| R12 | GPON rogue ONU / eye safety / ISP ban | medium / high | S1; G2b positive laser-off verified with a power meter; RX-only first; retry limits; owner present | all, M9 |
| R13 | OMCI mismatch with the ISP OLT; OLT pushes a software download | high / medium | B0 provisioning capture; G6 ME list incl. safe SW-download refusal | M9 |
| R14 | Licence: vendor-derived GPON/BOSA code | high if #24577 used / medium | clean-room spec → implementation | M9 |
| R15 | TR-069 auto-upgrade overwrites slot B while stock runs on fibre (B0 capture, fallbacks) | low-medium / high (slot B is the fallback) | owner decision before B0 step 3; re-hash `image1` afterwards; keep stock off fibre otherwise | B0, M5+ |
| R16 | UART adapter at 5 V damages the SoC UART | low / high | measure levels; 3.3 V adapter | M1a |
| R17 | Power loss during sysupgrade | low / medium | G-slotB passed; recovery initramfs; no flag change in the same step as the image write | M4+ |
| R18 | Wi-Fi calibration wrong/stale → out-of-spec TX power | low / medium | md5 + chip-ID check; own `calibration` volume; debugfs eeprom compare | M2, M3 |
| R19 | Upstream churn | high / low | weekly rebase, provenance, mainline branch | ongoing |
| R20 | Host build box low on RAM | medium / low | `-j12` or lower, 12 GB swap | ongoing |
| R21 | **Bootloader writes flag/flagback on every power-up** (`read_flags`, `write_flags(ASB_FLAG_OFFSET)`, `write_flags(ASB_FLAGBACK_OFFSET)`, `boot_fail_num`, `switch to image 1` in all bootrams **[V]**; flag+0x3c holds the mtd0 bootram's version string **[V]**, so the bootloader writes it **[I]**). RAM sessions never clear the counter → silent switch to slot B after N sessions | high / medium | S7 (check after each session, max 3 per stock boot); "OpenWrt writes nothing" is the only zero-write claim made | M1-M2 |
| R22 | UBI auto-attaches a stock partition named `data`/`ubi` and writes it | high if labels kept / high | S5 renames; DTB audit; abort string | M1b+ |
| R23 | A bootram command persists a setting or flashes (`serial_disable`, `httpd`, `ipaddr`, …) | medium / critical (`serial_disable` removes the console) | S2 allow-list; S3 key discipline; `--noreset` | M1+ |
| R24 | Raw dump not usable by a programmer (ECC-corrected data, missing parity/bad-block markers, raw OOB unsupported) | medium / high | two dumps (`--noecc --oob --bb=dumpbad` + ECC-on), twice each; G-programmer comparison | M1a, pre-M4 |
| R25 | Initramfs overlaps the zboot decompression target 0x81000000 → hang | medium / low | M0 step 7 size rule; compressed initramfs | M0 |
| R26 | No watchdog → hard hang never recovers; bootloader leaves a watchdog armed in RAM boots | medium / low | D13; > 30 min idle test | M1a, M2 |
| R27 | Bootram slot B not at 0x2280000 (SDK map `tclinux_slave` 0x1980000) → OpenWrt `ubi` overlaps what the bootram boots as B | unknown / high | M0 (g); G-slotB; M3 step 5 | M0, pre-M4 |
| R28 | Stock IJJK06 (older) migrates/resets IJJK17 config or rewrites flag/slot A when it boots | unknown / medium | G-slotB observes it once while A is still stock | pre-M4 |

---

## 6. Decisions and actions needing the owner

Decisions:
1. **Kernel definition.** Product on OpenWrt `main`'s 6.18 LTS (with v7.1-v7.4 EN7528 backports), a parallel v7.4 RAM-boot branch, move to 7.x when OpenWrt does.
2. **Slot.** OpenWrt in slot A (replaces IJJK17; default) or slot B (keeps IJJK17). Now depends on the M0 A-length and slot-B-map findings.
3. **image_oflt:** decision removed. It is never written (S6).
4. **GPON route.** (a) clean-room UX3320 + PON PHY + GPON MAC + OMCI, (b) net/pon + Sirherobrine23's work, or (c) interim external ONT with the G-2425G as router. Proposed: (c) now, then (a)/(b).
5. **VoIP.** Drop the FXS port (proposed), or fund a research spike.
6. **Upstreaming.** May we post the board to OpenWrt and EN7528 patches to linux-mips (patch 100 only with its author), and under which name/email?
7. **Feeds.** Drop the `video` feed (proposed).
8. **Ownership/ISP.** Confirm the unit is the owner's to modify and that third-party firmware on the ISP PON is acceptable. Which ISP/OLT, which service type, which ONU authentication (serial / PLOAM password / registration ID)?
9. **B0 fibre capture.** Connect fibre to stock once for a provisioning capture (risk: TR-069 push into slot B), or skip it.
10. **Model/compatible.** What the unit's label says (G-2425G vs G-2425G-A); `ri` reads `G-2425G`.

Actions at the device (each only when the plan reaches it):
- B0: UART attached, plain stock boot log (no keys pressed); Wi-Fi RSSI/iperf/LED/button baseline; fibre decision.
- Every OpenWrt session: fibre physically unplugged (S1); keys per S3; after the session power-cycle into stock for the S7 check.
- M1a/M1b: enter bootram once per session, run the transfer, stay for the raw dump (long transfer). No explicit flash-write OK is
  needed (OpenWrt writes nothing), but note that the bootloader itself updates flag/flagback on every power-up.
- **Explicit written OK** before: G-slotB (`switchImage` writes the flag), G-recovery, M4 (first NAND write), any flag write (M5),
  every GPON TX step (M9 G4/G5).
- G-programmer: confirm a compatible SPI-NAND programmer and clip/desolder ability; take a read-only programmer dump.
- M9: optical power meter (needed before any fibre is attached under OpenWrt, G2b), attenuator if available; present for live PON tests.
- Keep an off-PC copy of `backups/` (contains secrets).

---

## 7. Review notes (revision 2)

Two reviews (brick-safety, technical) raised 39 issues (19 brick-safety, 20 technical). Every claim I could check against code or backups held; none was rejected.
Checked in this revision: en75_bmt init write path (l.135, 486-509, 560-593, 849-874, 1049-1066, 1296-1300, 1363-1371 @cbfbf7c3cc);
the 490 auto-attach patch; mtd0 LZMA bootram at 0x20000 and the string distribution across the three bootrams; flag/flagback
contents; image_oflt TRX header; TRX klen/rlen/bootram-length at 0x50/0x54/0x9c for both slots; `bootram-mtd.txt`/`bootram-help.txt`;
#26932 `platform.sh`, `init.d/bootcount`, `en75_chboot` case (commit=1); upstream `en75_chboot` (erase+dd, `flag` only;
`reservearea` used for flags on SmartFiber boards); `Device/tclinux-ubi` IMAGES; zboot `_end`/heap/appended-DTB layout and
`load-$(CONFIG_ECONET)`; no `en7528.dtsi` in mainline tip; patch 100 author; H660 LED pinmux; econet_eth PR heads/bases (fetched);
kernel path and patch count; extfs md5 coverage (0x200 / 0x600) and mirrors.
Not re-checked (taken from the review, marked as such): the live PON "unplug" reading, the #25441 reproducer details, the
`MT7615_EEPROM_FULL_SIZE` arithmetic, IRQ 41 dying-gasp, JioFiber `193648a73a` warning text.

Accepted with adjustments:
- **Bootram allow-list:** the brick-safety review allowed `imginfo`; the technical review asked to wait for disassembly. The
  stricter version is used (S2).
- **"Writes: ZERO":** relabelled to "OpenWrt writes: none; bootloader writes: flag/flagback". The bootloader-writes claim rests on
  verified strings plus an inference (flag+0x3c holds the mtd0 bootram version); M0 (b) confirms it.
- **RAM-session cap of 3** per stock boot is a conservative choice, not derived from a measured threshold; revise after M0 (b).
- **Calibration:** both options in the review were kept for different phases: read-only extfs cells with md5/ID check for RAM
  boots (M2), an OpenWrt `calibration` UBI volume for NAND installs (M3).
- **v0a slice comparison:** physical offsets equal logical only below the first bad or BMT-mapped block; the M1a simulator
  supplies the translation.
- **M7/M8 swap:** recovery documentation is now M7 and upstreaming M8.
- Research-note figures (patch count 61, kernel 6.18.64, `target/linux/generic/kernel-6.18`) were corrected in
  `notes/research/upstream-openwrt.md`, `kernel-upstream.md` and `build-env.md`.
