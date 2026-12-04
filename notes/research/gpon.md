# GPON on the Nokia G-2425G: survey, reverse engineering, plan

Date: 2026-12-01. Scope: everything that can be done with no fibre and no physical access.
Tags: **[V]** VERIFIED (seen in a stock binary, in source, or on the live box),
**[I]** INFERRED, **[W]** web source checked by URL, **[O]** open question.
No per-unit values (serial, PLOAM password, MACs, calibration) appear in this file. The tools below print
structure only unless they are given `--reveal`.

Related notes: `board-hardware.md` §4/§8, `upstream-openwrt.md` §6 (PR #24577), `PORT_PLAN.md` M9.
Prototype files: `gpon/` (see §10).

---

## 0. Verdict

1. **A GPL-2.0-only EN7528 xPON stack exists:** Sirherobrine23 `airoha_kernel`, branch `airoha_all`
   (github.com/Sirherobrine23/airoha_kernel, head 83fc64e, 2026-11-30) **[W, V headers]**. It includes:
   - an xPON MAC driver (`drivers/net/ethernet/airoha/airoha_xpon.c`, 6958 lines, with an `airoha,en7528-xpon` compatible);
   - a PON PHY driver (`drivers/phy/airoha/xpon/en7528.c`);
   - an `optical_frontend` class with a **UX3320B1 driver** (`drivers/net/optical/ux/ux3320.c`). Its register layout was taken from
     the `bosa_ux3320.ko` of another Nokia ONT (AOT4221NK);
   - a `net/xpon` core with PLOAM, in-kernel OMCI and genetlink, plus LED triggers;
   - an EN7528 dtsi with the SIF I2C at 0x1fbf8000.

   Every file checked carries `SPDX GPL-2.0-only`, and the single author line is Matheus Sampaio Queiroga. **Caveat:** its comments
   say register sequences "follow the vendor xpon_1g / XC220 vendor phy_dev_init". A clean-room review was not done, so
   upstream acceptability is still open. That tree is the realistic base, not PR #24577.
2. **No vendor GPL tarball contains a GPL-licensed EN7528 xpon/qdma/phy source.**
   - TP-Link XC220-G3v (EN7528) GPL drops leave out `modules/private` entirely.
   - Every vendor copy found on GitHub carries "confidential and proprietary to EcoNet". This includes HyGw/test tclinux_phoenix,
     jhbsz/airoha_xpon_en757x, Yuzhii0718/airoha-collection, lotusmomo/airoha_sdk and PR #24577. **[W, V headers]**
3. **Legal lever (worth one email):** the stock G-2425G modules declare a GPL licence in their own modinfo.
   - `xpon.ko`, `phy.ko`, `soc.ko` and `mtk_xpon_multicast.ko` are `license=GPL`. `bosa_ux3320.ko` is `license=Dual BSD/GPL`
     (author "Afrit Hu") **[V modinfo]**.
   - `fe_core.ko` and Nokia `fwddrv.ko` say `Proprietary`. `qdma_wan.ko`, `qdma_lan.ko` and `sif.ko` carry no licence tag **[V]**.
   - A written GPL source request to Nokia for this firmware should therefore cover xpon/phy/soc/bosa.

   Even if Nokia answers, the files would likely still carry EcoNet "proprietary" headers. That makes them reference material,
   the same as the leaks, not upstreamable code **[I]**.
4. **Most of the remaining work is blocked on optics, not on the MAC:**
   - The UX3320 needs a per-unit 768-byte register image. Sirherobrine's driver expects it to be dumped from a running stock
     firmware, and **we may not boot stock**.
   - The fix is an offline generator that runs the stock `bosa_chip_init` on the unit's own `bosa` partition (§7.5, §9.3 step 3).
     **Done as a prototype** (`gpon/tools/ux3320_emu.py`): on the real backup it produces an image that passes the GPL
     driver's own `ux3320_check_image()`. No hardware was touched and no image was written.
5. **Blocked on fibre (and the owner):**
   - downstream sync and O2→O5;
   - OMCI interop with the ISP's (likely Nokia/ALU) OLT;
   - the datapath, VLAN and PPPoE.
6. **Blocked on a power meter:** proving the laser is off (G2b) and checking TX power after calibration (G4).

---

## 1. Survey of existing open work

| Source | Content | Licence | Usable? |
|---|---|---|---|
| **Sirherobrine23/airoha_kernel `airoha_all`** (+ forge sirherobrine23.com.br/airoha/kernel; OpenWrt side Sirherobrine23/openwrt `airoha`: `xpon-agent`, `luci-app-xpon`; draft PR openwrt#20104) | xPON MAC (GPON/EPON, staged XGS), PON PHY backends incl. `en7528.c`, `net/xpon` core (PLOAM, OMCI agent with MIB/profiles, genl, sysfs, LED triggers), `optical_frontend` + `ux3320.c`, `gn25l95.c`, EN7571/72; `i2c-mt7621` with `airoha,en7523-i2c` caps; EN7528 dtsi | GPL-2.0-only on all checked files **[V]** | **Yes, as the base.** There is no EN7528 O5 claim (XC220-G3v bring-up only) **[W]**. The tree uses its own Airoha ethernet driver (GDM2 + QDMA1), not econet-eth. |
| OpenWrt PR #24577 / AKoo7/openwrt-econet-gpon | vendor xpon + phy ported to 6.18, `econet-omcid` | 44 files with EcoNet proprietary headers **[V]**; reviewer: "can't be merged… licensing" **[W]** | Reference only (see upstream-openwrt.md §6). |
| HyGw/test `tclinux_phoenix/modules/private/{xpon,xpon_phy,qdma}` | full 2016 ECNT SDK (EN7512/7521) | proprietary headers **[W]** | Reference only. |
| jhbsz/airoha_xpon_en757x, Yuzhii0718/airoha-collection, lotusmomo/airoha_sdk | xpon_1g/10g, xpon_phy, lddla, BOB files, AN7581 SDK | proprietary headers, "leaked … documentation" **[W]** | No. |
| TP-Link XC220-G3v / XN020 / XX230v GPL (mirrored on sirherobrine23.com.br/devices_gpl) | EN7528 SDK 7.3.275.1, linux 3.18.21 | public parts only; **no `modules/private`** **[W]** | Nothing PON. |
| Nokia FOSS portal | | 403 to automated fetch **[W]** | Ask by email (see §0.3). |
| Mainline v7.4-rc5 `drivers/net/ethernet/airoha` | eth/npu/ppe only, **no PON** **[W]** | GPL | — |
| blogic "net: add the PON subsystem" RFC net-next 00/12 (2026-10-08) | core only, XGS-PON first, GPON as enum only, AN7581 PON MAC driver later; OMCI in userspace over genl. No EcoNet. Only v1 found. **[W]** | GPL | Long-term upstream target. |
| blogic/omcid | userspace OMCI daemon for net/pon | GPL-2.0 / libs LGPL-2.1 **[W]** | Candidate if we target net/pon. |
| AndreZiviani/odi-oss `src/omci` | userspace ONU OMCI (Realtek RTL9602C) | GPL-2.0-or-later **[W]** | Adaptable fallback. |
| MaxLinear pon_adapter / pon_lib | BSD-2-Clause wrappers; **OMCI core is binary-only** (SLA) **[W]** | — | No. |
| Lantiq falcon gpon_omci_onu 4.5 | Lantiq licence **[W]** | — | No. |
| opencord omci-lib-go | OMCI message codec (OLT side) | Apache-2.0 **[W]** | Codec reference only. |
| UX3320 datasheet (Xiamen UX / Uxfastic) | none public **[W]** | — | Use Sirherobrine `ux3320.c` + our RE (§8). Realtek `uxfastic.c` in BPI-RT2 is proprietary reference only. |

**Answer to "legally reusable GPL EN7528 xpon/qdma source":** no vendor drop qualifies. The clean GPL-2.0-only rewrite in
`Sirherobrine23/airoha_kernel` is the only reusable code. Its provenance is "follows vendor sequences", so for upstream it
needs the same scrutiny blogic applied to #24577. For our own OpenWrt image, GPL-2.0-only is enough.

---

## 2. Stock PON stack: modules, load order, interfaces

Source: `stockfs/usr/exe/sdk_moudles.sh` (sic) **[V]**. The order is:
`sif.ko` → `fe_core.ko` → `ifc.ko` → `qdma_lan.ko` → `eth.ko` → `eth_ephy.ko` → `mtk_xpon_multicast.ko`
→ **`phy.ko` → `qdma_wan.ko` → `xpon.ko`** → `hw_nat.ko`. After that it runs `ifconfig gpon0 up; ifconfig wan0 up; ifconfig omci up; ifconfig pon up`.
The BOSA is loaded separately by `usr/exe/bosa_load.bobnew.ux3320.sh`: `soc.ko` + `bosa_ux3320.ko`, then `mknod /dev/bosa`.

| module | size | licence [V modinfo] | exports [V nm] | key imports [V nm -u] |
|---|---|---|---|---|
| xpon.ko | 499 KB | GPL | `xmcs_*` (gem/tcont/llid/omcc/onu type), `pwan_net_start_xmit`, `xpon_set_qos`, `xpon_dying_gasp_action`, `get_pon_link_type` … | `__ECNT_HOOK`, `ecnt_register_hook`, `ra_sw_nat_hook_*`, `ledTurnOn/Off`, `led_xpon_status`, `xpon_los_status`, `qdma_wan_fwd_timer`, `alloc_netdev_mqs`, NAPI, `register_chrdev_region` |
| qdma_wan.ko | 398 KB | none | `qdma_wan_fwd_timer`, `storm_ctrl_shrehold_wan` | `__ECNT_HOOK`, `request_threaded_irq`, DMA ops |
| phy.ko | 446 KB | GPL | `phy_register_cb_handler`, `phy_unregister_cb_handler` | `SIF_X_Read/Write`, `en7571_delay1/2`, float helpers |
| sif.ko | 42 KB | none | `SIF_X_Read`, `SIF_X_Write`, `SIF_X_Imod_Write`, `en7571_delay1/2` | `I2CReaderPtr/WriterPtr`, `cmd_register` |
| soc.ko | 11 KB | GPL | `i2c_init`, `SMT_Read[_Bytes]`, `SMT_Write[_Bytes]`, `mtk_read/save_cfg` | `SIF_X_Read/Write`, `nand_read/write_skip_bad` |
| bosa_ux3320.ko | 40 KB | Dual BSD/GPL | none | `SMT_*`, `i2c_init`, `gpio_mgr_read_pin`, `nand_read_skip_bad`, `vfs_*` |
| mtk_xpon_multicast.ko | 33 KB | GPL | `mtk_*iptv*`, `mtk_xpon_*_hook` | hwnat hooks |

- Inter-module glue is EcoNet's **`ecnt_hook`** framework (`__ECNT_HOOK`, `ecnt_register_hook`), which lives in the
  stock 3.18 kernel. Nothing of this ABI can be reused on 6.18 **[V imports; I conclusion]**.
- Source paths embedded in the binaries **[V strings]**:
  - xpon: `/repo/builder/test/temp_0811/xs/GLOBAL_MTK_SDK40/modules/private/xpon/src/gpon/gpon_dev.c`, i.e. the ECNT SDK "private" tree,
    the same codebase as PR #24577's `src/gpon/*`; the function names match;
  - bosa: `/repo/builder/test/temp_0811/sysdrivers/bob/ux3320/bosa_main.c` (Nokia "sysdrivers").
- Stock netdevs: `gpon0`, `gpon0.ani`, `wan0`, `omci`, `pon` **[V sdk_moudles.sh, kernel log]**.
- `/proc` interfaces seen live on stock **[V scratchpad/live/proc1.txt]**:
  - `/proc/gpon/{debug,power_management,stage_chk_cnt}`;
  - `/proc/pon_phy/{LOS,BER,BiasCurrent,Temperature,VCC,RSSICurrent,ddmi,DDMI_check_8472,rogue,info,…}`;
  - `/proc/xpon/{ponInfo,los_led,rogue_mode,omci_oam_monitor,fe_reset_happened}`.
- The stock IRQ list has `qdma_wan_int1..4`, `dying_gasp` and no separate GPON MAC IRQ. That fits the PR #24577 observation that
  GPON/PHY events are dispatched from the QDMA1 interrupt **[V /proc/interrupts; I mechanism]**.

---

## 3. Register map

The full list is in `gpon/include/en7528-pon-regs.h` (compile-checked; static asserts tie it to the absolute addresses in the
stock debug strings).

| block | base | evidence |
|---|---|---|
| GPON MAC | **0x1fb64000** (xpon ioremaps 0x1fb60000; GPON at +0x4000) | **[V]** 110 register names with offsets 0x4000..0x43C8 printed by `gponDevDumpCsr` in xpon.ko (e.g. `0x40B0 Vendor ID`, `0x40B4 Vendor-specific serial number`, `0x40BC ONU STATE IN ACTIVATION`, `0x4020..0x403C Alloc-ID of T-CONT0..15`, `0x4048 OMCI GEM PORT ID`, `0x4050/0x4058 PLOAMu/PLOAMd FIFO STATUS`, `0x4064..0x4080 AES keys`, `0x43C4 O3 and O4 US PLOAM CONTROL`); debug prints use `0xBFB6430C` for TX GEM counter |
| PON PHY / SerDes | **0x1faf0000** (0x100..0x5ff used) | **[V]** 70 distinct addresses from phy.ko code (`gpon/tools/mmio_consts.py`); names `PHYSTA1 (0xBFAF0130)`, `XPON_STA (0xBFAF05E0)`, `PHYRX_STATUS (0xBFAF021C)` verbatim. PCIe PHY0 sits at 0x1faf2000 (our DTS) |
| QDMA1 (WAN) | **0x1fb55000** | **[V]** qdma_wan.ko `init_module`/`qdma_reset`; inside our DTS `ethernet@1fb50000` (0x8000 long). Sirherobrine's dtsi lists qdma0 0x1fb54000 and qdma1 0x1fb55000 **[W]** |
| SIF I2C master 0 | **0x1fbf8000** (master 1 at 0x1fbf8100, unused) | **[V]** sif.ko `sifBusMap = {1,0xbfbf8000},{0,0xbfbf8100}`; `doSirmDumpReg` reads 0x8040/44/50/54/5c/60/64 = ctrl0, ctrl1, data0, data1, int-en, int-sts, int-clr. **Same layout as the MT7621 SM0 block in `i2c-mt7621.c`** (offsets 0x40..0x64). The earlier note "0x1FBF0300" (from PR #24577) is wrong for EN7528: 0x1fbf0300 is UART2 there **[W]** |
| SCU bits | 0x1fb00070 WAN mode select; 0x1fb00084 dying gasp; 0x1fb00284 bit 9 strap; 0x1fb00830/0x834 PON resets; 0x1fb00860, 0x92c | **[V]** constants in xpon/phy/sif |
| chip-SCU 0x1fa2015c (`RG_PON_I2C_MODE`) | phy.ko `phy_dev_init` ORs in **0x00200001** | **[V]** disasm. Bit 21 = `GPIO_PON_MODE_MASK` (pinctrl group "pon" = pads 17..20) per upstream `pinctrl-en7528.c` **[V source]**. Bit 0 is unnamed **[O]** |

- The live OpenWrt box claims none of these blocks. `/proc/iomem` has no 0x1fb6xxxx, no 0x1faf0000 and no 0x1fbf8000, and
  there is no I2C adapter (`i2c_core` and `i2c_dev` are loaded, `/sys/class/i2c-adapter` is absent). Pinmux for pins 16..21 is
  UNCLAIMED **[V read-only /proc, debugfs pinmux-pins]**.
- The OpenWrt `en7528.dtsi` ethernet node already lists the `xpon-mac` / `xpon-phy` resets **[V]**.

---

## 4. Identity: how the serial number and PLOAM password reach the MAC

### 4.1 Where they are stored (`ri` partition)

**[V]** field table in `/lib/driver/scfg.ko` `.data`: 0x98-byte entries `{name, offset, length, ascii, …}`.

| field | offset | len | type | GPON use |
|---|---|---|---|---|
| MfrID | 0x02 | 4 | ASCII | **Vendor ID** (SN bytes 0..3) |
| MACAddress | 0x3e | 6 | bin | base MAC (already in our DTS) |
| Password | 0x4e | 10 | bin | **PLOAM password [I]** (10 bytes = `GPON_PASSWD_LENS`) |
| G984Serial | 0x58 | 4 | bin | **VSSN** (SN bytes 4..7) |
| SLID | 0xe4 | 16 | bin | Nokia subscriber location ID [I] |
| OperatorID | 0xe0 | 4 | ASCII | operator profile |

- Checksums **[V scfg_drv_checksum + checked on our backup, OK]**:
  - `Checksum@0x7c = -(Σ bytes 0x00..0x7b) & 0xffff`, stored LE;
  - `Checksum1@0xfc = -(Σ 0x80..0xfb)`, stored LE.
- A second record at 0x258 also validates. `ri` and `riback` are identical in the first 4 KiB.
- Parser: `gpon/tools/ri_parse.py`.

### 4.2 Path to the hardware

**[V]** unless marked. Nokia `cfgmgr`/HAL → `libhal_dp.so` → `libhal_ioctl.so` → **ioctl on `/dev/pon`** (`pon_mci_ioctl` in xpon.ko):
- `hal_gpon_modify_gponlink_sn` builds `{sn[8], passwd[10], …}` and sends `0x8004D902` = `_IOW(0xD9, 0x02, ptr)` = `GPON_IOS_SN`.
- `hal_gpon_modify_gponlink_pwd` rejects passwords longer than 10 bytes, copies 10 bytes and sends `0x8004D903` = `GPON_IOS_PASSWD`.
  These ioctl numbers match the SDK header `xmcs_gpon.h` (`GPON_MAGIC 0xD9`) **[V disasm vs PR header]**.
- In the driver, `gponDevSetSerialNumber` writes Vendor ID → `0x40B0` and VSSN → `0x40B4` **[V register names; I exact writes]**.
- The password stays in software. It goes out as a PLOAMu "Password" message when the OLT sends Request_Password
  (`PLOAM: Receive Request_Password message` / `Send password message`) **[V strings]**.
- Which RI field the HAL uses as the PLOAM password (`Password` or `SLID`) was not traced **[O]**.

**OpenWrt plan:**
- Expose MfrID, G984Serial and Password/SLID as `nvmem-cells` in the existing read-only `ri` fixed-layout
  (`gpon/dts/g2425g-pon.dtsi.proposal`).
- The PON driver or the agent reads them at runtime. There are no UCI secrets and nothing is hardcoded.
- Sirherobrine's stack takes identity through `xpon` genetlink/sysfs from its `xpon-agent` **[I, not traced]**. Either feed it from nvmem
  or from a small init script.

---

## 5. How OMCI is carried (stock)

**[V]** unless marked.
- xpon.ko creates an `omci` netdev (`pwan_create_net_interface`). The OMCI GEM port is programmed in `0x4048 OMCI GEM PORT ID`.
  There are drop and monitor knobs: `omci_drop`, `omci_oam_monitor`.
- Nokia's `omciMgr` (2.4 MB C++, proprietary Alcatel-Lucent) does not open the netdev. It uses `libhal_ioctl.so`
  `hal_write_omci`/`hal_read_dev`, which goes through **`/dev/fwddrv`** (`OG_DRV_IOC_READ/WRITE`) into Nokia's `fwddrv.ko`
  (`license=Proprietary`).
- `fwddrv.ko` hooks `NETDEV_SPECIAL_HANDLE_CB_HOOK` / `NETDEV_MT2_{US,DS}_HANDLE` and uses `dev_queue_xmit` on the PON netdevs.
- So stock OMCI is: GEM (OMCC) → xpon `omci` netdev path → fwddrv hook → char device → omciMgr **[I for the exact hand-off]**.
- PLOAM is also visible to userspace (`hal_write_ploam`, `ploamMsgHandle`, `ploamTxRx_thread`), but activation runs in the kernel driver.
- Stock OMCI capability files `etc/omci/120-*.cfg` (Alcatel-Lucent header) show:
  - `ONT_TYPE=HONT`, `OMCC_VERSION=0xA0`, `VEIP_CARD,14,1`. These are I-120/I-240 defaults. The G-2425G profile is selected elsewhere **[O]**.

**OpenWrt:**
- OMCI cannot reuse omciMgr: it is proprietary, C++ for uClibc, and needs fwddrv and ecnt_hook.
- Options:
  - (a) Sirherobrine's in-kernel `net/xpon/omci` agent (GPL);
  - (b) blogic's `omcid` over net/pon genl;
  - (c) odi-oss OMCI.
- Whichever is used must answer the ISP OLT with a Nokia-like identity: ONU-G vendor ALCL, equipment ID, software image version
  strings, VEIP. These values must be captured from stock OMCI traffic or config **[O, needs a stock capture we cannot make now]**.

---

## 6. How WAN traffic leaves (stock) and the OpenWrt equivalent

**[V]** unless marked.
- `qdma_wan.ko` drives QDMA1 at 0x1fb55000 (4 IRQs `qdma_wan_int1..4`). It exposes the `qdma_bm_*` transmit/receive hooks and
  per-channel (32) and per-queue (8) QoS: `Channel:%d, Type:%d, Q0..Q7`, trTCM, rate limits.
- xpon.ko maps **T-CONTs to QDMA channels** (`xmcs_create_tcont_info`, `xmcs_set_channel_scheduler`, `xpon_set_qdma_qos`).
  The GEM port goes into the descriptor message (`gpon_init_qdma_tx_buff`, `pwan_net_start_xmit`). Upstream data GEM IDs are
  tagged per packet **[I]**.
- In open code:
  - `econet-eth` (in tree, GPL) already instantiates **both** QDMA engines. Its descriptor header names "xPON RX / xPON TX"
    message formats but defines only Ethernet ones. ETX has `channel` (bits 10:3) and `oam` (bit 11) **[V econet-eth 3ba0abe qdma_desc.h]**.
  - The live box shows `econet_eth-0.0` / `econet_eth-1.0` IRQs **[V]**.
  - PR #24577's seam (`en75_qdma_register_pon[_rx]`, GEM-tagged RX callback, `en75_qdma_xmit`) shows the minimum API needed.
  - Sirherobrine's stack instead uses its own Airoha ethernet driver with **GDM2** as the PON WAN port.
- Datapath plan: one `pon0` netdev (GEM-mapped). VLANs/PPPoE are handled by the normal OpenWrt `wan` on top of it. The
  OMCI-provisioned GEM↔VLAN mapping lives in the OMCI agent.

---

## 7. Optics: UX3320 BOSA, TX disable, SerDes

### 7.1 Chip access

**[V bosa_ux3320.ko / soc.ko disasm]**
- I2C 7-bit address **0x51**, via `i2c_init(0x51)` → `SMT_*` → `SIF_X_*`.
- soc.ko defaults are clkDiv 0x00c7 and 2 address bytes. 20 MHz / (199+1) = **100 kHz**, which matches the 20 MHz SIF clock in
  Sirherobrine's dtsi **[I rate]**.
- SFF-8472-A2-like map:
  - `0x7F` = upper-bank select;
  - `0x6E` = status/control (bit0 data-not-ready, bit1 RX LOS, bit2 TX fault, bit6 soft TX disable, bit7 TX disable state;
    bit names per Sirherobrine `ux3320.c` **[W]**, use of 0x6E bit0 polling **[V]**);
  - chip ID = 8 bytes at **bank 3, 0xF5** = "UX3320B1" (first byte compared with 0x55 'U') **[V]**.

`ux3320_chip_init()` sequence **[V]**:
1. Poll 0x6E bit 0 until clear (≤10000 tries).
2. Write lower 0x00..0x79 from `digitalDiagnosticsFlash`.
3. Bank 0: write 0x80..0xFF from `userDefinedSettingsFlash`.
4. Bank 4: bias LUT, 105 B at 0x80. Bank 5: modulation LUT, 105 B.
5. Branch on `bob_param[42]` (loop mode).
6. Bank 3: read the chip ID, then write `deviceSettingsFlash`.
7. Write the calibration words from `bob_param` into bank 3, at 0x83, 0x95, 0x9d, 0xa8..0xb3, 0xb6/0xb7, 0xbc..0xbf and
   0xc0..0xc7 (MSB-first pairs).
8. Single/double closed-loop init (banks 6 and 9).

`Tx_power_ctrl()` is a stub (`return 0`), so **the BOSA driver never switches the laser** **[V]**.

### 7.2 Calibration storage

**[V `bosa_read_params_from_mtd` + `do_checksum`; validated on our backup: header OK, CRC OK]**

The `bosa` partition is read as 512 bytes from offset 0:
- LE16 `0x55AA` head;
- 128-byte `BOSA_PARAMS`, protected by **CRC-16/MODBUS** over 0x00..0x7d, stored LE at 0x7e. The module's split tables are the
  Modbus tables; this was checked by equivalence on random data;
- 0x80..0xff unused;
- **0x100..0x1ff = 256-byte modulation LUT**.

More data follows up to 0x1000, which this driver does not read. The fallback files are `/configs/bosa/cfg.bob` (128 B) and
`/configs/bosa/modlut.bob` (256 B). Checker: `gpon/tools/bosa_parse.py`.

### 7.3 Laser control lines

**[V gpio_mgr.ko table at init_module+0x4878 for G2425GA, logical n → .bss+4n]**
- **logical 73 → SoC GPIO21**. Stock `usr/exe/down_bosa_tx.sh` says "gpio enum 73 as OPT_TXDIS_GPIO … write 1 to down bosa tx
  power or disable tx" and runs `gpio_tool write 73 1`. So **GPIO21 = optical TX disable, active-high**.
- **logical 10 → GPIO18**, an input that `bosa_ux3320` reads in its status command next to A2 0x6E. It is RX-LOS/SD or TX-fault **[I]**.
- A stock register snapshot taken earlier (`scratchpad/stock_gpio.txt`) shows:
  - GPIO21 as an output driven **low** (TX allowed) and GPIO18 as an input;
  - GPIO16 also an output, driven low, function unknown **[O]**.
- Sirherobrine's XC220 dtsi uses `tx-disable-gpios = <&pinctrl 16 …>`; that board differs. For the G-2425G it must be
  **GPIO21** **[I from the above]**.
- Burst enable (BEN) and the TX_DISABLE handling during mode switches are owned by the PON PHY: phy.ko `phy_tx_burst_config`
  (`burst_en_inv`), `phy_tx_ctl` ("can not recognize tx_enable"), `gpio_tx_dis_reset`, `phy_rogue_prbs_config` **[V strings]**.
- Under our OpenWrt today, nothing claims GPIO16..21 and the PON PHY is untouched. The laser state is whatever the
  bootloader/reset leaves, and it is **not verified** (PORT_PLAN G2b still stands).

### 7.4 Sirherobrine `ux3320.c` vs our unit

- It matches our RE on bank select 0x7F, status 0x6E, chip ID at 0xF5 (8 bytes) and the bank order 0/3/4/5/6 **[V both]**.
- It needs a **768-byte final register image**: lower half plus banks 0, 3, 4, 5, 6. Its doc says to dump the image with
  `tools/net/optical/ux3320-stock-dump.c` on the *running stock* firmware (AOT4221NK ABI: ioctl 0x40044265, 0x2214-byte argument).
  It explicitly refuses cfg.bob/modlut.bob as inputs.
- We cannot boot stock, so see §7.5.

### 7.5 Offline register-image generator (`gpon/tools/ux3320_emu.py`)

- A small MIPS32r2-LE interpreter in pure Python (no Unicorn: no pip on this host). It loads the stock `bosa_ux3320.ko`
  as data, applies its ELF relocations (R_MIPS_32/26/HI16/LO16) and runs **`bosa_chip_init()`** **[V tool]**.
- The real code path runs: `bosa_read_cfg` → `bosa_read_params_from_mtd` (fed through a `nand_read_skip_bad` stub) →
  `ux3320_chip_init` → closed-loop and LUT helpers.
- External calls are stubbed:
  - `SMT_Read/Write[_Bytes]` go to a UX3320 model (lower A2 + 128-byte banks selected by 0x7F, 0x6E reports ready,
    chip ID "UX3320B1" read-only at bank 3 0xF5);
  - `vfs_stat`/`filp_open` fail, so the cfg.bob fallback is not taken;
  - `__floatsisf`/`__divsf3` are emulated; `printk` format strings are captured.
- Output: the 768-byte image in the `ux3320.c` layout (lower, banks 0/3/4/5/6), plus a mirror of its `ux3320_check_image()`.
- Tests **[V]**:
  - Synthetic `bosa` images (random params, valid CRC, `bob_param[42]` = 0/1/2):
    - `bosa_chip_init` returns 0 with no unhandled externals; `bob_param` and `base_mod_lut` equal the input;
    - all 15 checked bank-3 calibration registers in the final image equal the input bytes predicted by the static
      trace (§7.1);
    - mode 0 touches banks 0/3/4/5, modes 1 and 2 also bank 6;
    - all three images pass the check.
  - A corrupted-CRC image takes the stock "check BOSA CheckSum failed … use default value" path, as expected.
  - The **real backup** (summary only, nothing written or printed) takes the "read … from mtd ok!" path: 943 chip writes,
    banks 0/3/4/5/6, `update bias lut` + `update mod lut` executed, image check **PASS**.
- Limits **[I]**:
  - chip reads return the modelled value (written value, or 0). If stock init derives anything from live ADC readbacks
    (`ux3320_get_ibias` uses `SMT_Read_Bytes`), the image holds modelled values there;
  - bytes the stock code never writes stay 0 (on the real chip they keep their power-on or EEPROM content).
  - Before G4, compare the generated image with a read-only readback of the real chip (G2), and only then let `ux3320.c`
    write it.
- The generated image is **per-unit calibration**. Write it only with `--out` into `backups/` (git-ignored) or into the
  device's firmware directory. Never commit it.

---

## 8. LEDs (PON = GPIO6, "LOS" = GPIO7)

**[V libsal_led.so `SAL_ChangeLEDByPonStateG2425ga(ONU_STATE)`, GOT-resolved callees]**
- LED id 51 = GPIO6 (green PON) and id 54 = GPIO7 (red), as in board-hardware.md.

| ONU_STATE | stock action |
|---|---|
| 1 | PON (51) off, LED 54 off |
| 2 | LED 54 **blink** (`SAL_Author_LedBlinkOn`, i.e. "authenticating") |
| 3 | PON (51) **on**, LED 54 off |
| 4 | PON (51) off, LED 54 off |

- LED 54 is also driven by `SAL_Optical_Alarm_LedOn/Off/BlinkOn` (optical alarm / LOS) **[V]**.
- The enum meaning is **[I]**: 1 = down/initial, 2 = ranging/authenticating (O2–O4), 3 = operational (O5), 4 = failed/disabled.

OpenWrt mapping:
- `led-pon`: a trigger that is **on in O5** and off otherwise.
- `led-los`: a trigger that **blinks while O2–O4**, is **on (or fast-blink) on LOS/LOF** while the PON is enabled, and is off in O5.

The driver events behind this are: PHY LOS/LOF interrupt (`phy_los_handler`, PONPHY 0x5f4/0x5f8), PHY ready, and the GPON MAC
activation-state change (`gpon_act_change_gpon_state`, MAC 0x40BC). `net/xpon/leds.c` in Sirherobrine's tree already provides
LED triggers. Use them, and set `linux,default-trigger` in our DTS once the stack is in.

---

## 9. Architecture plan for OpenWrt

### 9.1 Recommended path: adopt the GPL Sirherobrine stack (path A)

| piece | open source | reuse stock binary? | effort (eng-days) | needs fibre? |
|---|---|---|---|---|
| SIF I2C (`i2c-mt7621` + `airoha,en7523-i2c` caps, Kconfig dep on ECONET) | yes | no | 0.5–1 | no |
| UX3320 driver (`ux3320.c`, optical_frontend + hwmon DDM) | yes | no | 1–2 to integrate | no (read-only probe); TX needs G2b |
| **UX3320 calibration image** from our `bosa` partition (offline emulation of stock `bosa_chip_init`, §7.5; prototype done) | ours | stock `.ko` used only as data, offline | 1–2 left | no |
| TX-disable GPIO21 hog / `tx-disable-gpios` | DT | no | 0.5 | needs a power meter to verify |
| PON PHY `en7528.c` | yes | no | 2–4 (EN7571-oriented paths must be skipped for a UX3320 BOB) | RX sync needs fibre |
| xPON MAC + PLOAM (`airoha_xpon.c`, `net/xpon`) | yes | no | 3–6 to build on 6.18 + OpenWrt packaging | O2..O5 need fibre |
| Ethernet: Sirherobrine Airoha eth (GDM2+QDMA1) **or** an econet-eth PON seam | yes | no | 3–8 (switching the eth driver changes LAN/DSA too) | partly |
| Identity from `ri` (nvmem cells) | ours | no | 1 | no |
| OMCI: in-kernel `net/xpon/omci` with a Nokia-like identity profile | yes | no | 5–15 | **yes**, plus OLT interop |
| Datapath (GEM→pon0, VLAN, PPPoE/DHCP/IPv6), LuCI status | yes | no | 3–6 | yes |
| LEDs via xpon triggers | yes | no | 0.5 | no (can be checked with simulated state) |

Total ≈ 25–50 engineer-days, of which roughly 10–15 can be done before fibre is connected.

### 9.2 Alternatives

- **B: clean-room driver on econet-eth, aimed at blogic's net/pon.**
  - Our register map (§3), PR #24577 (as reading only) and Sirherobrine's code would serve as documentation.
  - Effort: MAC + PLOAM 15–30 days, PHY 10–20, OMCI via blogic/omcid 10–20.
  - Best for upstream, too slow for "working WAN".
- **C: run stock binaries.** Impossible. They target Linux 3.18.21, and their ABI (ecnt_hook, qdma_bm, fwddrv, uClibc C++) has no
  6.18 equivalent **[V vermagic/imports]**.
- **D: GPL request to Nokia** (§0.3). Low cost, runs in parallel. Any answer is reference material only.

### 9.3 Order of work (maps onto PORT_PLAN M9)

1. **Now, offline:** register map, RI and bosa parsers, DT proposal (done, §10). Next: pull `ux3320.c` + optical core +
   `i2c-mt7621` caps into a `gpon/` OpenWrt package and compile it against our 6.18 tree.
2. **G2 (RAM-boot or slot-B test image, no fibre):** enable `i2c@1fbf8000` only. Do a **read-only** probe of 0x51:
   - chip ID at bank 3 0xF5, status 0x6E, DDM (temperature/VCC);
   - no writes except the bank selector 0x7F. Check with the owner whether that selector write is acceptable.
3. **Calibration image generator (offline, no hardware): prototype done** (§7.5). Remaining work:
   - diff the image against a G2 read-only chip readback;
   - check that `ux3320.c`'s write order (banks 0,4,5,6,3 and the loop-mode dance) matches stock's;
   - package the image as `/lib/firmware/ux/g2425g-ux3320b1-hwconfig.bin`, generated on-device from the `bosa` partition
     at first boot, so nothing per-unit ships in an image.
4. **G2b:** GPIO21 hog high (TX disabled). Measure with a power meter; the owner has to do this.
5. **G3 RX-only with fibre:** PON PHY + MAC to O2/O3 (downstream sync, PLOAM broadcast), laser held off.
6. **G4/G5:** load the calibration, TX enabled, ranging to O5 with the identity from `ri`, rogue-ONU guards.
7. **G6/G7:** OMCI identity profile matching the stock Nokia unit, then the datapath.

---

## 10. Files written (prototypes)

| file | what | checked |
|---|---|---|
| `gpon/include/en7528-pon-regs.h` | GPON MAC (110 regs), PON PHY (offsets used by stock), SIF, SCU, board GPIO map, each tagged [V]/[I] | cross-gcc compile with `_Static_assert`s against the absolute addresses in stock strings |
| `gpon/tools/mmio_consts.py` | recovers 32-bit MMIO constants (lui+ori/addiu/lw) per function from `objdump -d` | used for §3 |
| `gpon/tools/ri_parse.py` | RI field table + both checksums; structure-only unless `--reveal`; `--gpon` prints SN/password (reveal only) | both checksums OK on ri and riback backups (no values printed) |
| `gpon/tools/bosa_parse.py` | bosa/cfg.bob/modlut.bob validator (head code, CRC-16/MODBUS), bob_param→UX3320 register map | OK on bosa backup; synthetic CRC self-test |
| `gpon/tools/ux3320_emu.py` | MIPS interpreter running stock `bosa_chip_init` → 768-byte UX3320 image + `ux3320.c` validity check; prints summary only unless `--out` | synthetic modes 0/1/2 + bad-CRC path; real backup: PASS (no image written) |
| `gpon/dts/g2425g-pon.dtsi.proposal` | SIF i2c + ux3320b1@51, GPIO21 TX-disable hog (disabled), RI nvmem identity cells | not built (proposal) |

---

## 11. Open questions

- [O] Which RI field feeds the PLOAM password on stock: `Password` (10 B) or `SLID` (16 B)? Trace `cfgmgr` →
  `hal_gpon_modify_gponlink_pwd` callers.
- [O] The meaning of chip-SCU 0x15c bit 0, and of GPIO16 (an output, low, on stock).
- [O] Does writing only the UX3320 bank selector during a read-only probe have side effects? (The stock driver does it constantly.)
- [O] The ISP OLT vendor and OMCI profile: VEIP/HGU, required MEs, software-image strings. This needs a stock OMCI capture, which
  is not possible under the current rules.
- [O] Can the Sirherobrine Airoha eth driver replace econet-eth on the G-2425G (DSA switch, our working LAN)? Or should we write a
  PON seam into econet-eth instead?
- [O] Provenance: does the Sirherobrine code pass an upstream clean-room review? It does not matter for a private image; it
  does matter for upstreaming.

---

## 12. RX-only bring-up log (2026-12-01)

Goal: optics, PON PHY and the GPON MAC running **receive-only** on the box, with the laser held off throughout. The box
may be on a live ISP PON. No per-unit values (serial, password, BOSA calibration, PON-ID, measured levels) are recorded
here; they stayed on the box or in gitignored `backups/`.

### 12.1 What was built

- **Package `g2425g-gpon`** (`packages/g2425g-gpon`). Kernel modules, all out of tree and none autoloaded (no
  `/etc/modules.d` entries; nothing in the image loads them):
  - `i2c-en7528-sif`: SIF I2C master 0;
  - `optical_frontend` + `ux3320`: read-only UX3320 driver;
  - `phy-airoha-xpon` + `phy-airoha-xpon-en7528`: PON PHY;
  - `gpon-rxmon`: a new downstream-only GPON MAC monitor.

  The userspace part is `/usr/sbin/g2425g-gpon` (`laser | load optics|phy|mac | unload | status`, with `gpon-step:` kmsg
  markers before every step for ramoops) and the rpcd object `cortex.gpon`.
- **Source:** github.com/Sirherobrine23/airoha_kernel, branch airoha_all, commit
  `83fc64e197ba81758c38054245335d4d81ea7816`, GPL-2.0-only (`i2c-mt7621.c` GPL-2.0). The files are copied into `src/` and
  changed for RX-only; each carries an origin header.
- **`G2425G_GPON_RX_ONLY`:** defined in `src/g2425g_rx_only.h`, which every file includes. It is a compile-time constant
  that errors out if defined elsewhere, and no module parameter reads it.
- **openwrt patch 0011:**
  - `en7528_nokia_g-2425g-pon.dtsi`: GPIO21 `gpio-hog` output-high "pon-tx-disable", plus the I2C, UX3320, PON PHY and
    rxmon nodes (status okay; inert without the modules);
  - kernel patch `103-pinctrl-airoha-set-the-output-level-before-enabling-.patch`: `direction_output` latches the level
    before enabling the driver, so the hog cannot pulse GPIO21 low.

### 12.2 Results (values redacted)

| step | result |
|---|---|
| GPIO21 TX_DISABLE | Hogged output-high from boot (`/sys/kernel/debug/gpio`: `pon-tx-disable out hi`; CTRL1 bit 10, OE and DATA bit 21 set). **[V]** |
| GPIO21 reaches the optics | UX3320 A2 0x6E bit 7 (TX_DISABLE pin state) = 1 while GPIO21 is high. This settles the GPIO16 vs GPIO21 question from pad naming: GPIO21 is TX disable on this board. **[V]** |
| SIF I2C | 100 kHz from a 20 MHz fixed clock; the UX3320 answers at 0x51. **[V]** |
| Chip ID | **`UX3320S0`**, not B1. Stock `ux3320_chip_init()` checks for exactly "UX3320S0" and then uses `deviceSettingsFlash_3320s` for bank 3; everything else is shared. Upstream `ux3320.c` rejects UX3320S at probe. The RX-only driver accepts any "UX3320*" because it programs nothing. **[V]** |
| DDM | Temperature and Vcc are live and plausible. Bias = 0, TX power = 0 (laser off). The **RX power raw ADC (A2 0x68) = 0**. External calibration: Rx_PWR(1) is the only non-zero coefficient, so the reported RX power is 0 too. Status 0x6E = 0x80: RX_LOS = 0, TX_FAULT = 0, soft TX disable = 0. **[V]** |
| Chip vs offline image | See 12.3. |
| PON PHY | Started in GPON mode (WAN_CONF 3 → 0, restored to 3 on unload; LAN unaffected). XPON_SETTING 0x14f, delimiter 0xaaab5983. **LOS = 1, no frame sync**, PHY RX frame counters 0. |
| PON pads | Chip-SCU 0x15c bit 21 (PON pad mux) = 0: pads 17-20 (TX_FAULT, TX_SD, RX_SD, BURST_EN) are plain GPIO inputs, so the PHY does not get RX_SD from the optics. Stock sets 0x15c \|= 0x00200001. Read without touching direction: GPIO18 = 0, GPIO19 = 0 (stable). |
| GPON MAC (rxmon `mac=1`) | Started and held at **O2**: MBI/MPI stop = 0x81010101, ONU-ID 0xff, serial number registers 0, INT status at start 0x20000000 (bit 29, meaning unknown; no upstream bit). No sync, so no PLOAM, superframe or PON-ID. All TX counters (MAC bursts/GEM, PHY frames/bursts) stayed 0; no interlock fired. Unloaded cleanly. |

**Is there light on the fibre?** Unclear. Against: the RX power ADC reads 0. For: the chip's RX_LOS = 0, GPIO18/19 = 0, and
the earlier stock session saw LOS = 0. The UX3320S RSSI path may need what stock's init sets up (APD bias and the
temperature-scaled LUTs) before it measures. The PHY's LOS = 1 says nothing until RX_SD is routed to it.

### 12.3 UX3320 chip vs `ux3320_emu.py` (structure only)

`gpon/tools/ux3320_compare.py` (new) runs the stock `bosa_chip_init()` emulation with the chip ID read from the chip, then
compares it with a read-only 768-byte readback (debugfs `0-0051/image`). It reports only counts and offsets. Both inputs
live in gitignored `backups/`. `ux3320_emu.py` gained `--chip-id` (default UX3320B1; this board needs UX3320S0).

| region | stock-written | equal | differ |
|---|---|---|---|
| lower page 0x00-0x79 (DDM live bytes 0x60-0x6f, 0x7f skipped) | 106 | 104 | 0x70, 0x74 (alarm/warning flags, live) |
| bank 0 (user settings) | 128 | 128 | - |
| bank 3 (device settings + calibration) | 128 | 112 | 0xde, 0xe0-0xea, 0xf0, 0xf2-0xf4 |
| bank 4 (bias LUT) | 105 | 105 | - |
| bank 5 (modulation LUT) | 105 | 3 | 102 |
| bank 6 (APD LUT) | 93 | 93 | - |

Total: 545/665 stock-written registers equal. Banks 4-6 also have 23 non-zero bytes at 0xe9-0xff that stock never
writes. Reading:
- The chip still holds stock's configuration under OpenWrt: thresholds, user settings, bias and APD LUTs, most of bank 3.
  That is either NVM or the values persisted because the optics were never power-cycled since stock last ran **[O]**.
- Bank 5 differs because stock rewrites the modulation LUT at runtime (`ux3320_update_mod_lut`, temperature-scaled), while
  the emulation stops after init **[I]**.
- The bank-3 differences sit in a block that looks like live status/ADC **[I]**.
- The offline generator is right for everything static.

### 12.4 Two bus hangs (both watchdog resets, both recovered healthy)

1. A `devmem` read of the GPON MAC (0x1fb64000) while SCU WAN_CONF (0x1fb00070) low bits = 3. The MAC is not decoded until
   GPON (0) is selected. rxmon now checks WAN_CONF == 0 before any MAC access, and only touches the MAC after the PHY
   selected GPON.
2. A `devmem` read of PON PHY offset **0x000**. Stock `phy.ko` uses only 70 offsets in 0x100..0x5f8 (list from
   `mmio_consts.py`), and 0x000 is a hole. `phy-xpon-core.c` now has that list as an allowlist: any other offset reads 0
   and is not written (with a warning).

Rule: no raw `devmem` on PON blocks; go through the drivers.

### 12.5 TX-path audit (RX-only build)

Hardware layer:
- GPIO21 hog (TX_DISABLE high), verified at the chip.
- rxmon refuses to start, and halts at runtime (20 ms poll), if GPIO21 is not an output driven high.
- The optics must report TX disabled (checked every second).

| path | where | RX-only build |
|---|---|---|
| Laser enable / rearm / timing calibration | `optical-core.c` `optical_frontend_tx_enable(true)`, `_tx_rearm`, `_tx_timing_calibrate` | return -EPERM before reaching the provider |
| UX3320 TX gate, soft TX disable, bias/mod programming, calibration load | `ux3320.c` | not built: `ux3320_write()` refuses every register except bank select 0x7f; `tx_enable(true)`/`tx_rearm` → -EPERM; no hwconfig/firmware load |
| PHY TX enable | `phy-xpon-core.c` `set_tx_enable(true)` | -EPERM |
| PHY TX-disable GPIO | `set_tx_gpio` | always writes "asserted"; the board hog owns GPIO21 anyway |
| PHY TX calibration / PRBS23 test pattern | `set_tx_calibration_mode(true)` | -EPERM |
| GPON upstream framing (overhead, extended preamble, bit delay) | `set_gpon_overhead`, `_extended_preamble`, `_bit_delay` | -EPERM |
| Burst formatter RANGING / OPERATION | `set_gpon_oper_state` | -EPERM; only DISABLED is allowed |
| XGS-PON burst profile | `set_xgspon_profile` | -EPERM stub |
| BURST_EN pad | pinctrl "pon" state | not selected unless `pon_pinmux=1` (unused here: includes GPIO18) |
| ONU activation beyond O2 (O3 = HW answers SN requests) | `gpon-rxmon.c` `rxmon_set_activation` | only O1/O2 writable; poll halts if the HW state leaves O1/O2 |
| Serial number / Vendor-ID / ONU-ID / EqD | rxmon `mac_start` | written as 0 / 0 / 0xff (unassigned) / 0; RI and bosa are never read |
| PLOAM upstream (SN response, ranging, password, acks) | MAC PLOAMu FIFO 0x50/0x54 | no code writes it; an INT upstream-sent bit halts rxmon |
| OMCI / GEM upstream, upstream DMA | MBI/MPI stop, no QDMA/WAN DMA code, econet-eth untouched | datapath stopped at start; MAC TX burst/GEM and PHY TX frame/burst counters are interlocks (any change halts) |
| US FEC | GBL_CFG bit 16 | cleared |
| Halt | `rxmon_halt` | O1, MBI/MPI stop, IRQs off, PHY off, never restarts |

No PLOAM password, serial or BOSA value is read by any of these modules.

### 12.6 What is needed to go further

1. **Get downstream sync:**
   - the owner's OK to select the "pon" pad group (pads 17-20, GPIO18 included) so RX_SD reaches the PHY;
   - possibly also chip-SCU 0x15c bit 0, which stock sets (meaning unknown);
   - confirm light on the fibre (connector, an OLT port that is up).

   Then frame sync, superframe counter and downstream PLOAM types should appear in `g2425g-gpon status` with no further
   code.
2. **RX power:** find how the UX3320S RSSI starts measuring (the APD bias/LUT path in stock `ux3320_update_apd_lut`,
   `getVbrOn25C`). That likely needs a chip write, which is outside the read-only authorisation.
3. **TX enable test** (G2b/G4), only with the owner present and a power meter on a fibre **not** connected to the live PON:
   - generate and load the UX3320S0 calibration (`ux3320_emu.py --chip-id UX3320S0`, generated on-device);
   - release GPIO21, measure launch power, then re-assert;
   - build a separate non-RX-only package, never the same modules.
4. **PLOAM password source:** the stock `ri` partition (RI parser in `gpon/tools/ri_parse.py`), read in kernel memory only,
   or whatever the ISP has registered. Ranging (O3 → O5) needs the serial number from `ri` as well.
5. **OMCI:** an OMCI stack with an identity profile matching the stock Nokia unit (G6), then the WAN datapath via
   econet-eth/QDMA (G7).

### 12.7 `cortex.gpon` API (rpcd ucode, read-only)

`ubus call cortex.gpon status` returns:
- `build` ("rx-only") and `laser` ("off (RX-only build)");
- `tx_disable {gpio21: asserted|not-asserted|unknown, optics_pin: bool|null}`;
- `loaded {i2c, optics, phy, mac}` and `drivers {ux3320, gpon-rxmon}`;
- `rx_power_dbm`, `rx_power_uw`, `temperature_c`, `voltage_v`, `ddm_calibrated` (false) and `los`;
- `phy {powered, ready, los}`;
- `sync` (locked|searching|no-signal|not-running) and `sync_seconds`;
- `onu_state` (O1|O2|O3, logical) and `mac_state` (O1|O2|off, hardware);
- `upstream_overhead_seen`, `ds_frames` and `ds_superframe_delta`;
- `ploam {total, broadcast, types{name: count}}`;
- `upstream {mac_bursts, mac_gem, phy_frames, phy_bursts}`, which must stay 0;
- `halted` and `halt_reason`.

It only reads sysfs/debugfs files and never returns per-unit identity. The ACL is `cortex-gpon` (read: `cortex.gpon status`).

### 12.8 Stage 1 with the PON pads and the stock optics control write (owner OK, 2026-12-01)

The owner allowed switching pads 17-20 to the PON function, GPIO18 included, and stock's volatile optics runtime writes.
Tried in this order, with the laser still held off by GPIO21:
1. **PHY with `pon_pinmux=1`:** chip-SCU 0x15c bit 21 is set and pins 17-20 belong to `pon-phy`. The PHY still reports
   LOS (XPON_STA 0x5e0 bit 0 = 1). PHYSTA1 stays in state 3 ("waiting for fibre").
2. **RX_SD polarity:** XPON_SETTING 0x138 changed from 0x14f to 0x10f, then restored. LOS just follows the polarity bit
   (0x5e0 goes to 0), but PHYSTA1 never leaves state 3: no CDR lock and no frame sync. So the RX_SD pad is static, and
   with stock's polarity it means "no signal".
3. **UX3320 0x6E:** stock `ux3320_chip_init()` writes 0x02, 0x42, 0x02, its only write to the volatile status/control
   byte. Everything else stock writes is already on the chip (12.3), apart from the runtime-rewritten modulation LUT
   (TX only). The driver now has one opt-in write, `rx_ctrl` = 0x42 (stock value, soft TX disable kept on). After it,
   0x6E reads 0xC0: bit 1 is read-only, and nothing changed. The RX power ADC (0x68/0x69) is still exactly 0.

**Verdict: no light on the fibre.**
- The RX power ADC is 0.
- RX_SD is inactive.
- The PHY gets no CDR lock with either polarity.
- The UX3320 RX_LOS bit (0x6E bit 1) reads 0 throughout, so it does not indicate signal on this part. The earlier
  "LOS = 0 on stock" reading was probably this bit and is not evidence of a live fibre.

Stage 2 (TX) was therefore not started. Leftovers until the next reboot: the pad mux bit and the soft TX disable bit.
Next: check the fibre/connector and that the OLT port is live, then repeat 12.8 steps 1-3.

### 12.9 Repeat of 12.8 after the ISP fibre was connected (2026-12-04)

The box had a cold power cut at 03:59 (uptime matched, `en75_ppe` still Y, so not a warm reset). Steps 1-3 of 12.8 were
repeated with the laser held off (GPIO21 hog high throughout, upstream MAC/PHY counters 0, rxmon never halted), MAC off.

| reading | 12.8 (12-01) | 12.9 (12-04) |
|---|---|---|
| UX3320 configuration left by stock | present (12.3) | **gone**: bank 0 all zero; banks 3-6 hold only the 23-26 bytes stock never writes |
| A2 0x6E at load | 0x80 | **0x02**: bit 7 (TX_DISABLE pin sense) = 0 although GPIO21 is high, bit 1 = 1 |
| RX power ADC 0x68/0x69 | 0 | 0 |
| GPIO19 (RX_SD pad) | 0 | **1** (pads 17-20 read 0b0100 = only pin 19 high) |
| PHY LOS (0x5E0 bit 0) with XPON_SETTING 0x14f | 1 | **0** |
| PHYSTA1 state | 3 | 3 (sta1 0x000f1919) for 5 min, `rx_sync` 0, frames 0, LOF 0 |

Reading:
- The chip registers stock writes are **volatile**: one power cycle wiped them. This settles the 12.3 "NVM or not" question.
  It also means the receive chain is now unconfigured: no APD LUT (bank 6), none of bank 3's device settings.
- The RX_SD pad changed level together with A2 0x6E bit 1 (0 → 1), and both changes coincide with the chip losing its
  configuration. The pad most likely follows the chip's LOS/SD output in its unconfigured default, not light. With the PHY
  then reporting "signal present", it still never reaches CDR lock, and the RX power ADC stays at exactly 0.
- **No evidence of a live downstream.** Because the APD is now probably unbiased, this run also cannot prove the fibre is
  dark: the receiver may simply not be able to see light until the RX part of stock's chip init is replayed.
- The bit-7 pin sense is not a usable laser-off check on a blank chip. `g2425g-gpon` now sets the soft TX disable
  (stock value 0x42) first and accepts pin sense *or* soft disable; `cortex.gpon` reports `optics_soft` and
  `optics_tx_enabled` next to `optics_pin`.

#### 12.9.1 Receive-side volatile init replayed, then 12.8 repeated (same day)

The 12-01 clearance covers volatile optics init writes, so the RX part of stock `ux3320_chip_init()` was replayed into
the chip's volatile registers. Laser held off throughout: GPIO21 high, soft TX disable (0x6E bit 6) on, and bias and
TX power read 0 after every single register write.

What was written, and why only that (structure only, no values here):
- `ux3320_emu.py` on synthetic `bosa` images (random parameters, valid CRC) splits stock's writes into stock constants
  and per-unit calibration. **Bank 6 (93 bytes, 0x80..0xdc) is the APD table** that `ux3320_update_apd_lut()` copies
  from `apdTableFlash_p`. It is a stock constant, but which of two tables applies depends on the loop-mode byte
  (`bob_param[42]`); modes other than 1/2 write no bank 6. **Bank 3:** 33 registers depend on calibration (0x83, 0x95,
  0x9d, 0xa8..0xb3, 0xb6/0xb7, 0xbc..0xc9, 0xce/0xcf). The stock ioctl handler writes exactly these in its TX bias,
  modulation and APC calibration commands, so all 33 were treated as TX and skipped. Also skipped: the closed-loop
  registers 0x87..0x91 and 0x98 (`ux3320_*_closeloop_init` writes 0x89/0x8c/0x8f/0x91), 0xb4/0xb5 and 0xb8..0xbb next to
  them, 0xca..0xcd, the ADC mux 0xd1 (the stock RX/TX power ioctls set it to 0 before reading 0x68, and to 0x40 after),
  the live ADC/status bytes 0xde..0xea and 0xf0..0xf4, and the chip ID. **47 constant bank-3 device settings remained.**
- So no per-unit calibration value was needed or written. The box has no Python: the stock constants came from the
  emulator on the PC; on the box a `ucode` one-off read the `bosa` header (valid), CRC (valid) and the loop mode
  (mode 2), and the mode-2 APD table was used. Banks 0/4/5 and the lower page were not written (except 0x6E = 0x42).
- Write path: `ux3320.ko` (still RX-only) gained `rx_init`. `ux3320_write()` tracks the selected bank and lets through
  only bank 6 0x80..0xdc and a hardcoded list of non-TX bank-3 registers (`ux3320_rx_reg_ok()`); a batch is checked
  in full before the first write, the old values are read first, and if the laser-off check (soft TX disable on, bias
  0, TX power 0) fails after any byte, everything written is put back. Negative tests on the box: bank 4 0x80, bank 3
  0xa8 and bank 3 0x89 were all refused with -EPERM.

Results:

| reading | before replay | after replay (bank 6: 93/93, bank 3: 47/47 read back equal) |
|---|---|---|
| A2 0x6E | 0x42 | **0xC0**: pin sense of GPIO21 (bit 7) back to 1, bit 1 back to 0, as in 12.8 |
| bias / TX power | 0 / 0 | 0 / 0 (after every write and throughout) |
| RX power ADC 0x68/0x69 | 0 | **0** (bank 3 0xD1 = 0, the mux value stock uses for its RX-power read) |
| GPIO19 (RX_SD) | 1 | **0** (pads 17-20 = 0b0000) |
| PHY, XPON_SETTING 0x14f (stock) | LOS 0, state 3 | **LOS 1**, state 3 |
| PHY, 0x10f (`rx_sd_inv=0`, new module parameter) | - | LOS 0, PHYSTA1 state 3 (sta1 0x000f1919), `rx_sync` 0, frames 0, LOF 0 |

Reading:
- With its RX configuration back, the optics behave exactly as on 12-01: RX_SD inactive, RX power ADC 0, no CDR lock
  with either polarity. The 12.9 "RX_SD = 1" was the blank chip's default, not light.
- **Still no evidence of downstream light.** What has not been replayed is the per-unit calibration in bank 3 (which
  stock's TX calibration commands own) and the closed-loop block. If the APD bias (stock `getVbrOn25C()` takes the
  breakdown voltage from `bob_param[51..60, 83/84]`) only reaches the chip through those registers, the receiver could
  still be blind. That cannot be told apart from a dark fibre without an external reference.
- MAC not loaded (no sync), so no PLOAM, superframe or ONU-state readings. TX stage not started.

Next:
1. External check that the OLT port is lit: the ISP's view of the port, or an optical power meter on the drop
   (expected around -8 to -27 dBm at 1490 nm for class B+).
2. If it is lit: trace in the stock `.ko` where the APD high voltage is set (`getVbrOn25C` callers, bank 3 registers
   among the 33 per-unit ones) and decide with the owner whether those RX-only calibration registers may be written
   (per-unit values, generated on the box only, never in git).

Leftovers until the next reboot / optics power cycle: chip-SCU 0x15C bit 21 (PON pad mux); the UX3320 volatile
registers now hold the replayed RX init (bank 6, 47 bank-3 settings) and 0x6E = 0x42 (soft TX disable on). Those
writes are volatile and go at the next power cycle. All modules unloaded, WAN_CONF back to 3, router `/tmp` cleaned.

## Identity override and the PON port as WAN (web UI)

- `/etc/config/g2425g-gpon` (package g2425g-gpon, mode 0600, conffile):
  `config identity 'identity'` with `serial` (vendor ID + 8 hex digits),
  `ploam_password` (G.984 password up to 10 characters / 20 hex digits, or a
  G.987/G.9807 registration ID up to 36 characters / 72 hex digits), `loid`,
  `loid_password`. Empty means "use the ONU's own". Typed in by the owner
  under Settings › Internet › Advanced › GPON Identity Override (staged UCI,
  ACL group `cortex-gpon-identity`); the fields are never filled from the
  unit's own identity. Nothing reads it yet: registration (O3 → O5) does not
  exist while the stack is receive-only; when it does, it should take the
  serial number and PLOAM password from here first and fall back to `ri`.
- Settings › Internet offers the fibre port as a WAN port next to the
  Ethernet ports, as device `pon0` (the datapath plan in §6). Choosing it
  needs an explicit "stays down until fibre upstream works" confirmation;
  the connection is saved (proto, VLAN `pon0.<vid>`, PPPoE) and stays down.
  Nothing in the UI or the packages enables the laser.
