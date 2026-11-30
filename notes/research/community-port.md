# Community port review: bhvym-sudo/openwrt-port-dev-nokia-G-2425G-a-

Date: 2026-12-01. Reviewer: offline engineering review for reuse.
Repo: https://github.com/bhvym-sudo/openwrt-port-dev-nokia-G-2425G-a-
Clone: scratchpad/community2, HEAD commit `711f93c` "Record successful button support build".
Scope of this review (as tasked): only `README.md`, `PROGRESS.md`, `configs/`, and
`patches/0001..0004`. The rest of the repo (`analysis/`, `cfgtool.py`, `send-xmodem.py`,
`progress-map.svg`, the embedded `openwrt/` checkout) was not read.

Legend: **[V]** verified by reading the repo files directly. **[I]** inferred.
No MAC/serial/key values from our backup appear here. (The community README prints their
own unit's MACs; those are their device, not ours, and are not reproduced here.)

## 0. License — reuse is legally constrained [V]

- **No license file.** `git ls-files | grep -i licen|copying|unlicen` returns nothing. With
  no license, the default is all-rights-reserved: we may read and learn from it, but may not
  copy, redistribute, or ship their files without the author's permission.
- The generated DTS inside patch 0001 carries `// SPDX-License-Identifier: GPL-2.0` in its own
  header, so that one *file's* content is offered as GPL-2.0, but that does not license the
  repository as a whole.
- Patches 0003 and 0004 have `From: bhvym-sudo <...@gmail.com>` git headers but **no
  `Signed-off-by:` line**; patches 0001 and 0002 are bare `diff` exports with no author trailer
  at all. For any upstream submission we would need a clean-room reimplementation or an explicit
  relicense + DCO sign-off from the author. Practical stance: use this repo as a **reference/
  cross-check**, author our own DTS and image recipe.

## 1. Device-tree and board content extracted from the patches

The device tree is built incrementally across patches 0001 (base) and 0002 (USB + radios + RI).
Patches 0003/0004 do not touch the DTS. The **button bindings described in PROGRESS
(2026-11-30) are NOT in patches 0001-0004** — they live in later commits the author did not
export. So the exported patch set has no button or LED nodes.

### 1a. Compatible / machine string [V] — note the variant mismatch
- `model = "Nokia G-2425G-A"`, `compatible = "nokia,g-2425g-a", "econet,en7528"`.
- Their unit is the **G-2425G-A**; ours is the **G-2425G** (ri model at ri+0x30 = `G-2425G`,
  theirs `G-2425G-A`). The strings differ. This matters functionally: the MT7663 EEPROM loader
  in patch 0001 gates on `of_machine_is_compatible("nokia,g-2425g-a")`, which would **not**
  match a `nokia,g2425g` / `nokia,g-2425g` compatible we choose. Any reuse must re-key that
  check (and `02_network`) to our compatible.

### 1b. DSA / switch LAN1-4 port map [V] — AGREES with board-hardware.md §3
- Patch 0001 DTS enables `&switch` and sets `&gsw_port1..4 { label = "lan1".."lan4"; }`.
- Patch 0001 also adds `nokia,g-2425g-a` to `target/linux/econet/base-files/etc/board.d/02_network`
  in the DSA-board case that runs `ucidef_set_interface_lan "lan1 lan2 lan3 lan4"`.
- This is identical to our board-hardware.md §3 conclusion (LAN1-4 = gsw ports 1-4, CPU port 6).
  Our §3 adds PHY addresses 9-12 and the fact that only lan4 was physically proven on both units.
  **Agreement.**

### 1c. GPIO LED and button bindings [V] — partial, and NOT in the exported patches
- **LEDs: none.** No `gpio-leds` node anywhere in patches 0001-0004. README and PROGRESS both
  state only the two mt76 radio-driver LEDs (`mt76-phy0/1`) appear in sysfs and "physical board
  LED outputs remain unmapped." So the community port gives us **nothing** on LEDs. Our
  board-hardware.md §3/§4 (decoded from led_drv.ko: power GPIO8, PON 6, LOS 7, internet 10,
  phone 3, usb 4, wps 23/5, etc.) is well ahead of theirs here.
- **Buttons: mapped but not in these patches.** PROGRESS (2026-11-30) records polled bindings
  WLAN=GPIO30→`KEY_RFKILL`, WPS=GPIO34→`KEY_WPS_BUTTON`, LED=GPIO32→`KEY_LIGHTS_TOGGLE`,
  Reset=GPIO0 deliberately left unbound (not pressed). This **agrees exactly** with our
  board-hardware.md §4. But these nodes are in a commit after `0004`; the exported patch files
  do not contain them, so there is no `gpio-keys` source to lift. Their GPIO30/32/34 finding was
  from a live active-low sysfs scan correlated to the user's press order — the same mapping our
  §4 reached from button_driver.ko disassembly. **Independent agreement, good cross-check.**

### 1d. NAND / MTD partition view [V] — DELIBERATELY INCOMPLETE
- Patch 0001 exposes the entire NAND as **one read-only `all_flash` partition** `reg = <0x0
  0x10000000>` (256 MiB), explicitly "RAM-boot testing only." This is a safety measure, not a
  flash map. README and PROGRESS repeat that the partition map "still needs validation."
- Patch 0002 adds **only one real partition**: `ri@6e40000`, `reg = <0x06e40000 0x00040000>`,
  read-only, 256 KiB.
- So the community port has **no usable partition table** for installation. Our board-hardware.md
  §2 (full 15-partition BMT-logical map decoded from vmlinux at file offset 0x97b888, plus the
  `econet,bmt` wrapper requirement) is far more complete. No reuse here beyond the ri offset,
  which we already have.
- Note: their single flat `fixed-partitions` view does **not** use the `econet,bmt` wrapper.
  A real install image will need the BMT wrapper (our §2); their RAM-only view sidesteps it.

### 1e. Factory MAC read from the ri partition [V] — AGREES with board-hardware.md §7
- Patch 0002 defines on the `ri@6e40000` partition:
  ```
  nvmem-layout { compatible = "fixed-layout"; ...
    macaddr_ri: macaddr@3e { compatible = "mac-base"; reg = <0x3e 0x6>;
                             #nvmem-cell-cells = <1>; };
  ```
- Base MAC at **ri + 0x3e, 6 bytes**, as a `mac-base` cell. Consumers:
  - `&gmac0  nvmem-cells = <&macaddr_ri 0>;`  (base + 0)
  - 2.4 GHz `wifi@0,0` on `&slot0`: `nvmem-cells = <&macaddr_ri 9>;`  (base + 9)
  - 5 GHz `wifi@0,0` on `&slot1`: `nvmem-cells = <&macaddr_ri 13>;`  (base + 13)
- This is **byte-for-byte the same logic** our board-hardware.md §7 derived (base@0x3e, gmac +0,
  2.4G +9, 5G +13), and PROGRESS confirms the 128 KiB ri backup SHA-256 matched the live NAND
  view at absolute 0x06e40000 — the same verification we did. **Strong agreement; this is the
  single most reusable idea**, though we must re-author the node (license) and re-key band/slot
  details to our DTSI.

### 1f. MT7663 EEPROM / calibration handling [V] — a different, weaker approach than ours
Two mechanisms appear:
1. **Runtime firmware-file loader** (patch 0001, the `999-mt7615-nokia-eeprom-firmware.patch`
   under `package/kernel/mt76/patches/`): adds `mt7663_nokia_eeprom_load()` that, only when
   `is_mt7663()` and `of_machine_is_compatible("nokia,g-2425g-a")`, `request_firmware()`s
   `mediatek/nokia-g2425ga-mt7663-eeprom.bin`, checks `fw->size == MT7663_EEPROM_SIZE` and
   `le16(fw->data) == 0x7663`, then memcpy's it into `dev->mt76.eeprom.data`. This EEPROM is the
   1,536-byte `configs/bin_ac/RT30xxEEPROM.bin` the author extracted from the stock config UBI.
2. **DT-embedded `mediatek,eeprom-data`** injected into slot1's `wifi@0,0` by their
   `make-calibrated-ram-image.py` helper (not in the patches; described in README/PROGRESS).

- Patch 0003 fixes a real ordering bug in mechanism 1: after `mt76_eeprom_init()` returns > 0
  (EEPROM already supplied by DT/NVMEM), return early instead of running the Nokia file loader
  and then the eFuse fallback. Worth noting the fix, but the whole file-loader path is a
  RAM-only hack they themselves call "temporary."
- **Size handling differs from our note.** They treat the MT7663 EEPROM as `MT7663_EEPROM_SIZE`
  (= the 0x600 / 1536-byte payload) and feed exactly 1536 bytes. Our board-hardware.md §6 says
  mt76 wants an `mt76x,eeprom` DT **cell** of 0x4da8 (`MT7615_EEPROM_FULL_SIZE`) with 0xFF
  padding. These are not contradictory: their file loader copies the 1536-byte payload into an
  already-allocated full-size buffer, whereas the NVMEM/DT-cell route needs the full 0x4da8 cell.
  The cleaner path for us (board-hardware §6) is a **NAND nvmem cell** pointing at the extfs copy
  (MT7603 extfs+0xa0044 size 0x400; MT7663 extfs+0xe0044 size 0x4da8), avoiding a firmware blob
  and a custom mt76 patch entirely. Their approach requires carrying a per-device EEPROM file and
  an out-of-tree mt76 patch — not upstreamable and privacy-sensitive (the blob contains a MAC).
- Their loaded MT7663 MAC `00:0c:43:26:60:00` is flagged by them as "may be a generic EEPROM
  default" — consistent with our plan to override the radio MAC from ri+13 via NVMEM rather than
  trust the EEPROM's own MAC.
- 2.4 GHz (MT7603) calibration: PROGRESS (2026-11-29) notes the stock 512-byte `0x7592`
  `RT30xxEEPROM.bin` is accepted by MT7603 but mt76 requests 1024 bytes, so it is left unsolved;
  radio MAC comes from ri+9. Same open state as our §6 (which additionally located the extfs
  item-2 copy at extfs+0xa0044).

## 2. Image build profile and package set [V]

- `configs/en7528-generic-initramfs.config` is only four lines and selects the **generic**
  `econet/en7528` target with `CONFIG_TARGET_ROOTFS_INITRAMFS=y` — it does **not** select the
  Nokia device. It is the starting generic defconfig, not the Nokia profile.
- The Nokia device is defined in patch 0001 → `target/linux/econet/image/en7528.mk`:
  ```
  define Device/nokia_g2425ga
    DEVICE_VENDOR := Nokia
    DEVICE_MODEL := G-2425G-A
    DEVICE_DTS := en7528_nokia_g2425ga
  endef
  TARGET_DEVICES += nokia_g2425ga
  ```
  Note it does **not** `$(call Device/tclinux-ubi)` the way the neighbouring `dasan_h660gm-a`
  does — so it produces a plain initramfs-kernel image, consistent with the RAM-only goal and
  **not** a flashable tclinux-ubi/TRX image. A real install image will need the tclinux-ubi
  recipe (matching our status note on the stock TRX format).
- Package set added in patch 0004:
  `kmod-mt7603 kmod-mt7615e kmod-mt7663-firmware-ap kmod-usb-storage kmod-fs-vfat kmod-fs-ext4
  block-mount iw`.
  - 5 GHz is driven by `kmod-mt7615e` + `kmod-mt7663-firmware-ap` (MT7663 is served by the
    mt7615e driver family). Matches our §6 radio inventory.
  - No LuCI, no uhttpd, no vsftpd, no GPON packages (README "Next work" lists these as pending).
- Build base: PROGRESS says upstream OpenWrt `main` at commit `9f5cd5e03`, `make defconfig`,
  `make -j2`, final image `openwrt-econet-en7528-nokia_g2425ga-initramfs-kernel.bin`
  (~7.6-8.0 MB across iterations).

## 3. What PROGRESS records as VERIFIED on hardware vs UNTESTED

Verified on real hardware (RAM boot, their G-2425G-A unit):
- RAM boot + UART console at 115200 8N1; 4 CPUs; ~256 MiB RAM (MemTotal ~247936 kB). **[V-theirs]**
- NAND probed: 256 MiB Micron SPI-NAND; ri partition at 0x06e40000 read-only; ri SHA matched live.
- DSA LAN bridge lan1-4 in br-lan; **only lan4 physically carrier-tested** (1 Gbps). lan1-3 untested.
- Host got DHCP 192.168.1.123/24 over wired; ping + TCP22 + password SSH login.
- 2.4 GHz MT7603 WPA2 AP: client associated, bridged to br-lan, got DHCP, bidirectional ping.
- 5 GHz MT7663 WPA2 AP: associated, DHCP; after loading recovered EEPROM, ch36 power 3→20 dBm,
  user reported 5 bars. `mon0` monitor iface can be created/up alongside AP.
- Factory MACs from ri verified live for wired/2.4G/5G.
- USB: port enumerates (ID 154b:6000 and later a PNY 8 GB); `/dev/sda1` FAT32 mounted read-only.
- Buttons: live active-low transitions observed on GPIO30/32/34 (WLAN/LED/WPS) by sysfs scan.

Explicitly UNTESTED / unsupported per PROGRESS + README:
- lan1-3 physical traffic; WiFi throughput/stability and post-calibration re-association.
- Independent 5 GHz monitor channel change (returned `Resource busy` while AP active); capture.
- Button **device-tree key events** end-to-end (bindings added in source, not yet boot-tested in
  the exported state); **Reset button deliberately never pressed/bound**.
- **Board LED outputs: entirely unmapped** (only radio LEDs in sysfs).
- USB VBUS GPIO (dummy regulator; VBUS enable pin unidentified); 2nd USB port; write/sustained xfer.
- 2.4 GHz calibration source (MAC from ri works; calibration unresolved).
- **No flash install at all** — every boot is RAM-only; no NAND partition map validated.
- **GPON: no support, no test** — stock proprietary xpon/qdma_wan/mtk_xpon_multicast only.
- No web UI (uhttpd/LuCI), no FTP.

## 4. Agreements and conflicts vs our board-hardware.md / device facts

Agreements (independent confirmation, strengthens confidence):
- ri base MAC @ 0x3e, derivations +0 / +9 / +13 (§7) — identical.
- LAN1-4 = gsw_port1-4, CPU port 6 (§3).
- Buttons GPIO30 RFKILL / 34 WPS / 32 lights / 0 reset (§4) — reached independently.
- Radios: MT7603 (2.4G) + MT7663 (5G), mt7615e family (§6).
- 256 MiB RAM, reserved high region, usable `<0x20000 0x0efe0000>`, memory `0x10000000` (§1).
- ri raw location at absolute 0x06e40000 confirmed by matching SHA (our §2/§7 did the same).

Conflicts / cautions:
- **Device variant:** their unit is **G-2425G-A** (compatible `nokia,g-2425g-a`); ours is
  **G-2425G**. Stock firmware also differs (ours `3FE49362IJJK17`, theirs `3FE49362JJIJ50` per
  our status note), so **bootloader/bootram behaviour and the per-unit password derivation may
  differ** — their `analysis/bootloader-auth.md` (not reviewed here) must be cross-checked
  against our mtd0/bootram before relying on it. Their hard-coded `of_machine_is_compatible`
  string will not match ours without edits.
- **NAND chip:** they detected Micron MT29F2G01; ours is [O] (boot log line was overwritten).
  Do not assume the same chip ID/timings until we read our own UART snand probe.
- **Partition map:** theirs is a deliberate single read-only `all_flash` + `ri` only — it does
  **not** corroborate our full 15-partition §2 map; it neither agrees nor conflicts, it is just
  absent. Our decoded map remains the authority.
- **MT7663 EEPROM size framing:** their 1536-byte file-copy vs our 0x4da8 full-cell NVMEM route
  (reconciled in §1f) — choose the NVMEM-from-NAND path, not their firmware-file patch.
- **LEDs:** no data from them; rely on our §3/§4.

## 5. Per-patch applicability to current OpenWrt main (econet target)

Base of comparison: they built against `main` @ `9f5cd5e03`; our upstream notes track `main`
kernel 6.18 @ `cbfbf7c3`. The econet target is young and moving, so label/line drift is the main
risk. I could not diff against the live tree in this review (reading limited to the patches), so
applicability is judged from the patch internals + our upstream-openwrt.md/board-hardware.md.

- **0001 (ram-bringup):** *Applies with light rework.* Four parts:
  - `02_network` hunk: adds a compatible to an existing case list — trivial, applies unless the
    case list was restructured. Re-key to our compatible.
  - New DTS: depends on labels `&switch`, `&gsw_port1..4`, `&pcie0/1`, `&gmac0`, `&nand`, `&uart`
    existing in `en7528.dtsi`. Our notes confirm these exist upstream; low risk. The `all_flash`
    read-only view is dev-only and we would **replace** it with the real BMT partition map.
  - `en7528.mk` Device block: applies; but we want a tclinux-ubi flashable variant, not just the
    initramfs they define.
  - The `999-mt7615-nokia-eeprom-firmware.patch` (a patch-within-the-patch): **highest drift
    risk.** It patches `mt7615/eeprom.c` by context/line number against a specific mt76 snapshot
    (`mt76-2026.10.28~...`). mt76 is refreshed frequently in OpenWrt; expect the hunks to need
    rebasing. Also it is an out-of-tree, non-upstreamable hack we likely drop in favour of NVMEM.
- **0002 (usb + ri-mac + radios):** *Applies with checks.* Needs labels `&usb`, `&slot0`,
  `&slot1` to exist in `en7528.dtsi` (the PCIe slot nodes). Our board-hardware.md and status
  reference pcie0/pcie1; the `slot0/slot1` child-node labels must be confirmed against the
  current dtsi — if upstream names them differently this hunk fails. The `mac-base` /
  `fixed-layout` nvmem bindings are standard and current. This is the **most reusable patch**
  conceptually (ri MAC NVMEM), but re-author under our own license.
- **0003 (mt7663 dt-eeprom fallback):** *Applies iff 0001 applied* — it edits the text of the
  0001 mt76 patch file. Self-consistent (adjusts an `@@ -80,6 +113 @@` hunk to `+115`). If we
  drop the mt76 file-loader hack, 0003 is moot. If we keep it, 0003 is a correct bug-fix to keep.
- **0004 (usb-storage profile):** *Applies as-is* (modulo the compatible/variant edits). It only
  appends `DEVICE_PACKAGES` to the Device block from 0001. Package names (`kmod-mt7603`,
  `kmod-mt7615e`, `kmod-mt7663-firmware-ap`, `kmod-usb-storage`, `kmod-fs-vfat`, `kmod-fs-ext4`,
  `block-mount`, `iw`) are all current OpenWrt packages. Low risk.

## 6. Bottom line for reuse

- **Reuse as reference, re-author for ship.** No license → do not copy files; the ideas are the
  value.
- Highest-value corroboration: the **ri NVMEM MAC scheme** (patch 0002) and the **LAN port map +
  02_network** entry (patch 0001) — both match our independent analysis and are the parts worth
  re-implementing first.
- Independent confirmation of **button GPIO30/32/34** mapping (from live testing) backs our
  disassembly-derived §4.
- Where we are **ahead of them:** full NAND/BMT partition map (§2), full board LED map (§3/§4),
  a cleaner NVMEM-from-NAND EEPROM path (§6). Their port has no LEDs, no real partition table,
  no flash install, and an out-of-tree mt76 EEPROM hack we should not adopt.
- **Variant and bootloader differences (G-2425G vs G-2425G-A; different stock fw)** mean their
  bootram access method and compatible strings must be re-verified against our unit before use.
- GPON: nothing here — still greenfield (our best lead remains upstream PR 24577).
