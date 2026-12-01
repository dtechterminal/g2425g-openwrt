# Chip documentation and unused hardware acceleration (Nokia G-2425G-A, EcoNet EN7528)

Status: 2026-12-01. A research note, no driver changes. It inventories the chips, lists where their
documentation is, compares what the Nokia stock firmware used with what this port uses, and ends in a
ranked plan. It builds on `hw-accel.md` (PPE port, QDMA RX fixes, EIP-93, soft lockup) and does not repeat it.

Evidence tags as elsewhere: **[V]** verified on this box, in a stock binary or in source; **[W]** web/doc
claim with a URL; **[I]** inference. No MACs, serials or IPs here.

Box checks for this note were read-only: `/proc/cpuinfo`, `/proc/interrupts`, `/sys/devices/system/cpu`,
PCI sysfs, `dmesg`, mt76 debugfs listings, `apk list -I`, `uci show`. No register reads, module loads or
config changes. `lspci` and `ethtool` are not installed on the box, so PCI data comes from sysfs and the
ethtool data from `hw-accel.md`.

## 1. Headlines

1. **The software flowtable is off.** `uci show firewall` has no `flow_offloading`, and `nft list flowtables`
   is empty [V]. fw4's software flow offload costs one setting. §8.4 of `hw-accel.md` measured about 10x
   less NAT forwarding CPU (27% → 3% at 8k pps), but that **did not reproduce** on the current driver:
   `hw-accel.md` §14 measured about 1.7x less CPU per forwarded 1400-byte packet and no gain per packet at
   64 B / 15k pps, because the ~3 econet_eth interrupts per packet dominate. Wi-Fi flows are not measured.
   The default is staged, not shipped (§14.4 go/no-go).
2. **The real WAN is not offloadable yet.** The PPE port binds flows only to GDM1 (the switch), and the
   internet leaves through GDM2/PON. Until the GDM2 egress work (in progress in another session) lands,
   HW NAT only helps LAN-to-LAN routing.
3. **Nokia used much more of the frame engine than we do.** From the stock `hw_nat.ko`, `qdma_*.ko` and
   kernel symbols [V]: PPE flows to and from **Wi-Fi** (via the CPU port with a driver-to-driver fast path),
   **IPv6 5-tuple, 6RD, DS-Lite, NPTv6**, **hardware multicast**, per-flow **meters** and **accounting**
   groups, GRE/L2TP/VXLAN tunnel offload, a part-SRAM FoE table, **QDMA hardware QoS** (32 channels × 8
   queues in the stock API, SP/WRR, trTCM shapers; on EN7528 only 8 channels have their own scheduler mode,
   see `hw-accel.md` §15.1), and **EIP-93 for IPsec ESP**.
4. **The CPU has DSP ASE rev 1, not rev 2.** `/proc/cpuinfo` shows `ASEs implemented: mips16 dsp mt` (no
   `dsp2`) on both stock and OpenWrt [V]. GCC 15.3 treats `-march=1004kc` as MIPS32r2 + DSP rev 1 with
   **exactly the 24Kc pipeline model** (`mips-cpus.def`: `MIPS_CPU ("1004kc", PROCESSOR_24KC, ...)`) [V].
   So `-mtune=1004kc` changes nothing, `-mdspr2` would fault, and a custom `CPU_TYPE` gains nothing for
   compiled C. The stock firmware did use DSP ASE, but only in hand-tuned voice code: its `lec.ko` and
   `acodec_x.ko` contain 923 and 1195 DSP instructions (`muleq_s.w.phr`, `dpaq_s.w.ph`, `maq_sa.w.ph*`) [V].
5. **MIPS16 is on for most userspace.** `CONFIG_USE_MIPS16=y`. `asterisk`, `uhttpd`, `libucode`, `libz`
   (zlib-ng) and our own `libopencore-amrnb` are MIPS16e (ELF flag `mips16`) [V]. OpenSSL and mbedTLS
   opt out (`PKG_BUILD_FLAGS:=no-mips16`). That trade-off (size for speed) is the one compiler knob that
   matters on this box.
6. **Same clock as stock.** BogoMIPS 597.6 on stock and on OpenWrt; ~900 MHz measured with the cycle
   counter (`hw-accel.md` §4.4) [V]. There is no headroom to recover from clocks, and no overclocking is
   proposed.
7. **NAND identified:** `spi-nand spi0.0: Micron SPI NAND was found. 256 MiB, block 128 KiB, page 2048,
   OOB 128` [V dmesg]. A Micron 2 Gbit part with 128-byte OOB is the MT29F2G01ABAGD [I]. That closes most
   of the open item in `board-hardware.md` §2. The DT runs it at 40 MHz dual-read; the stock driver
   logs "Enable Quad Mode" at init [V string]. Mainline `spi-airoha-snfi` declares only
   `SPI_RX_DUAL` in `mode_bits`, so a DT change alone would not give quad reads [W §3.6].
8. **A GPL Wi-Fi HW NAT path for exactly these radios already exists.** The `airoha_all` tree has
   `airoha_whnat.c`, a CPU-assisted PPE path for MT7603/MT7663 without WED (the same idea as stock's
   `ra_sw_nat_hook_*` fast path), plus TSO for EN7528 (`airoha_tso.c`, QDMA TX word 1 bit 28). Its EN7528
   dtsi also has `econet,en7528-wed` nodes for a "WED v1, TX only" driver, which contradicts the
   "no WED on EN7528" row of `hw-accel.md`. Unverified [W]; mt76's mt7603/mt7615 drivers have no WED
   hooks either way.

## 2. Chip inventory

| Function | Part (exact as far as known) | Evidence | Notes |
|---|---|---|---|
| SoC | **EcoNet EN7528** (now Airoha). Package suffix not visible without opening the case. | stock cpuinfo `system type: EcoNet EN7528 SOC`; stock `pcm1.ko` chip id `GET_HIR()==0xb` [V] | LE MIPS, GIC + CM/CPC, FE (GDM1/GDM2, PPE, 2× QDMA), GSW, 2× PCIe RC, xHCI, SNFI, EIP-93, PCM1/PCM2 + ZSI/ISI/CSI, xPON MAC/PHY, SIF I2C, GDMA, "unzip" |
| CPU | **MIPS 1004Kc V2.15**, PRId 0x0001992f; 2 cores × 2 VPEs = 4 Linux CPUs | cpuinfo, dmesg [V] | MIPS32r2, `mips16 dsp mt`, no FPU, 32 TLB entries, `wait` yes, perf counters + interrupt bit, CDMM, EJTAG, 4 watchpoints |
| Caches | L1 I 32 KB VIPT 4-way, L1 D 32 KB PIPT 4-way, 32-byte lines; **L2 256 KB 8-way unified**, enabled | dmesg, `/sys/devices/system/cpu/cpu0/cache` [V] | No IOCU in use: kernel is `CONFIG_DMA_NONCOHERENT=y` [V]; every DMA buffer is flushed or invalidated by the CPU |
| Clock | ~900 MHz CPU, 200 MHz HPT timer, 40 MHz SPI clock | cycle counter, dmesg `200.000 MHz high precision timer`, DTS [V] | Stock: BogoMIPS 597.6, the same [V] |
| RAM | 256 MiB DDR3; part number unknown | stock MemTotal, `board-hardware.md` [V]; part [open] | Needs a board photo; not read from registers |
| Switch | EN7528 GSW, **MT7530-family** (`econet,en7528-switch`, `mt753x_table[ID_EN7528]`, the MT7988 setup path) at 0x1fb58000; 4 internal GbE PHYs "EcoNet EN7528 PHY" at MDIO 9-12; CPU port 6 at 1 Gbps | dmesg, DTS, mt7530.c [V] | No switch IRQ (`no interrupt support`), so PHYs are polled |
| Wi-Fi 2.4 GHz | **MediaTek MT7603E**, PCI 14c3:7603, ASIC rev 76030010, EEPROM id 0x7592 (stock hcfg "MTK7592"); 2×2 11n | dmesg, sysfs [V] | PCIe gen1 x1 at 2.5 GT/s (the gen1-only PHY on pcie0) |
| Wi-Fi 5 GHz | **MediaTek MT7663** (sold as MT7613BE; stock hcfg "MTK7613"), PCI 14c3:7663; 2×2 11ac wave 2 | dmesg, sysfs [V] | PCIe gen2 x1, retrained to 5.0 GT/s [V]; N9 firmware 7663mp1827 (2020-09-04), the `_rebb` (AP) image |
| Voice SLIC | **MaxLinear PEF32001** (DXS / DUSLIC-xS family), 1 FXS, IBB12 DC/DC; HW 0xc, FW 0x2010100 | `fxs.md`, dmesg [V] | Control over the SoC CSI wrapper, audio over PCM1 |
| Optics | **UX3320S0** BOSA driver ("BOB UX3320"), I2C 0x51 on the SoC SIF | stock hcfg, `bosa_ux3320.ko` [V] | Not a performance part |
| NAND | Micron SPI-NAND, 2 Gbit, 2048 + 128 OOB, on-die ECC; most likely **MT29F2G01ABAGD** | dmesg [V], part [I] | DT: 40 MHz, TX x1, RX x2 |

## 3. Sources

Public or GPL unless marked. "Grey" means hosted by a distributor but carrying a vendor confidentiality
footer: cite it, do not copy it into the repo. "Leaked" means it exists only as an NDA document on a
sharing site: listed for completeness, not fetched.

### 3.1 SoC (EN7528)
| Doc | URL | Status / what it gives |
|---|---|---|
| Vendor datasheet / programming guide | none found (airoha.com has no EN7528 page; econet-inc.com does not resolve) | no leaked EN7528 datasheet found either |
| OpenWrt EN7528 DT (our base) | https://github.com/openwrt/openwrt/blob/main/target/linux/econet/dts/en7528.dtsi | public; block addresses, IRQs, PCIe gen1/gen2 PHYs |
| GPL kernel with the EcoNet SDK headers (xPON, QDMA, FE, cpufreq) | https://github.com/Sirherobrine23/airoha_kernel/tree/airoha_all | GPL-2.0; see `gpon.md` |
| econet_eth (QDMA/GDM driver; PR #18 = PPE) | https://github.com/cjdelisle/econet_eth , https://github.com/cjdelisle/econet_eth/pull/18 | GPL-2.0; `qdma_regs.h` names the QoS registers |
| EN7528 variants and clocks (community wiki) | https://techinfodepot.shoutwiki.com/wiki/Frontier_FOG421 (G-2425G-B: EN7528DU + 2× MT7615N) | [W] snippets list EN7528DU at 900 MHz; an "EN7528GT" at 1.3 GHz is unconfirmed |
| Stock firmware (this unit) | `backups/mtd-2026-12-01` (rootfs), `notes/g2425g_hwinfo.txt` (stock lsmod/cpuinfo) | primary evidence for §4 |
| FCC filing, internal photos (DDR/NAND markings) | https://fccid.io/2ADZRG2425GA | public |
| Nokia quick reference | https://www.nokia.com/asset/210843/ | public |
| Related, leaked: MT7621 datasheet / programming guide (same FE/PPE/QDMA lineage) | wenku.csdn.net / download.csdn.net copies watermarked "MediaTek Confidential" | leaked; not fetched |

### 3.2 CPU (MIPS 1004K) — Imagination/MIPS public documents (the old S3 links now 403; Wayback copies work)
| Doc | URL | Key facts |
|---|---|---|
| MIPS32 1004K product brief | https://web.archive.org/web/2025/https://s3-eu-west-1.amazonaws.com/downloads-mips/documents/MIPS32_1004K_1211.pdf | "Revision 1 of MIPS32 DSP ASE", 9-stage pipeline, 1-4 cores × 2 VPEs, optional IOCU, 1.6 DMIPS/MHz |
| 1004K datasheet MD00584 rev 01.20 | https://web.archive.org/web/2025/https://s3-eu-west-1.amazonaws.com/downloads-mips/documents/MD00584-2B-1004K-DTS-01.20.pdf | IOCU is a build option (GCR_CONFIG.NUMIOCU); DSP optional; L2 = separate SOC-it L2 controller |
| 1004K Software User's Manual MD00622 rev 01.21 | https://web.archive.org/web/2025/https://s3-eu-west-1.amazonaws.com/downloads-mips/documents/MD00622-2B-1004K-SUM-01.21.pdf | CP0, caches, perf counters, MT |
| Programming the 1004K CPS MD00638 rev 01.20 | https://web.archive.org/web/20250813222213/https://s3-eu-west-1.amazonaws.com/downloads-mips/documents/MD00638-2B-1004K-PRG-01.20.pdf | CM/CPC/GIC, coherence |
| MIPS32 DSP ASE MD00374 rev 3.01 | https://web.archive.org/web/20251028205255/https://s3-eu-west-1.amazonaws.com/downloads-mips/documents/MD00374-2B-MIPS32DSP-AFP-03.01.pdf (mirror https://docs.alexrp.com/mips/mips32_dsp_v3_01.pdf) | instruction set for §5.1 |
| MIPS32 MT ASE MD00378 rev 1.12 | https://web.archive.org/web/20250813222154/https://s3-eu-west-1.amazonaws.com/downloads-mips/documents/MD00378-2B-MIPS32MT-AFP-01.12.pdf | VPE/TC model |
| MIPS MT Principles of Operation MD00452 | https://www.cipunited.com/xlx/files/document/202008/1206042661800.pdf | public (CIP United) |
| GCC CPU table / DSP spec | https://github.com/gcc-mirror/gcc/blob/master/gcc/config/mips/mips-cpus.def , https://github.com/gcc-mirror/gcc/blob/master/gcc/config/mips/mips.h | 1004kc = PROCESSOR_24KC tuning, `-mdsp` (rev 1) only; checked locally in gcc-15.3.0 [V] |

### 3.3 Wi-Fi
| Doc | URL | Status / key facts |
|---|---|---|
| MT7603E product page | https://www.mediatek.com/products/broadband-wifi/mt7603e | public; PCIe 1.1, 2T2R 2.4 GHz 11n 300 Mbit/s |
| MT7613BEN datasheet rev 1.0 (= MT7663 PCIe) | https://atta.szlcsc.com/upload/public/pdf/source/20250711/E43FDEA41AE19AA1F4D2FEF73DD78529.pdf | **grey** (LCSC-hosted, "MediaTek Confidential"); PCIe 2.1, MU-MIMO, beamformer/ee, HW CCMP/GCMP/TKIP, A-MPDU/A-MSDU |
| MT7663BSN brief v1.3 (SDIO sibling) | https://i.mediatek.com/hubfs/MediaTek%20Assets/Pdfs/Genio%20Documents/MT7663BSN-Datasheet-Brief_v1.3.pdf | public; full datasheet under NDA |
| mt76 driver | https://github.com/openwrt/mt76 (`mt7603/`, `mt7615/`; `prefer_offload_fw` in `mt7615/mcu.c`) | GPL/ISC; checked locally at 0936617d [V] |

### 3.4 Voice
| Doc | URL | Status / key facts |
|---|---|---|
| DXS101 / PEF32001 product page | https://www.maxlinear.com/product/interface/voice/telephony-chipset-for-cpe/dxs101-pef32001 | public (more behind myMxL login) |
| DUSLIC-xS product brief (617583) | https://www.mouser.com/datasheet/2/146/MAXL_S_A0019252887_1-3503737.pdf | public ("made public, no NDA needed") |
| DUSLIC-xS datasheet rev 2.0 (617575) | https://atta.szlcsc.com/upload/public/pdf/source/20240806/BC0061E325834B44B079A8FF69906660.pdf | public per its cover; 2 tone generators, DTMF receiver, CID FSK (V.23/Bell 202) type 1/2, universal tone detector, TTX metering, ring generator, line test beyond GR-909, wideband; **no line echo canceller** |
| MaxLinear TAPI for DXS (GPL/BSD) | https://github.com/Sirherobrine23/airoha_voip (`vendor/maxlinear/drv_tapi_dxs-1.0.0.0`) | public; built here [V] |

### 3.5 Optics, NAND
| Doc | URL | Status / key facts |
|---|---|---|
| UX3320 (Xiamen UX High-Speed IC, uxfastic.com) | http://zt.irencai.gov.cn/html/2017/9/15/20170915105715202.html , http://www.iccsz.com/Site/CN/2016tp/PCV_product.asp?id=2&Tid=5 | public summaries only; an application note exists on a document-sharing site (leaked, not fetched). 2.5G LA + 1.25G burst LD, SFF-8472 DDM. Not a speed part. |
| Micron MT29F2G01ABAGD datasheet (m79a, rev F) | https://datasheet.lcsc.com/datasheet/pdf/ffd06a082343e1977d2aef48b94b67d3.pdf | distributor copy of a normally public Micron datasheet; 133 MHz max, x1/x2/x4 read, x1/x4 program, 8-bit on-die ECC, tR 25 µs (ECC off) / 70 µs (ECC on), page 2048+128, read-page-cache mode, no continuous read |

### 3.6 Upstream Linux (drivers checked in the local 6.18.66 tree [V]; same paths on elixir)
| Driver | URL | What matters here |
|---|---|---|
| airoha_eth (EN7581/AN7583 QDMA+PPE, same QDMA family) | https://elixir.bootlin.com/linux/v6.18/source/drivers/net/ethernet/airoha/airoha_eth.c , `airoha_ppe.c`, `airoha_regs.h` | ETS + HTB qdisc offload, matchall police (QDMA RX meter), TSO/SG/csum, MTU 9216, trTCM set-up — the code to port for §5.4 QoS |
| mtk_eth_soc PPE (MT7621 PPE v1) | https://elixir.bootlin.com/linux/v6.18/source/drivers/net/ethernet/mediatek/mtk_ppe_offload.c | Wi-Fi egress only through WED (`DEV_PATH_MTK_WDMA`); no CPU-port Wi-Fi path |
| mt7530 DSA | https://elixir.bootlin.com/linux/v6.18/source/drivers/net/dsa/mt7530.c | `ID_EN7528`; MDB, mirror, TBF offload, ~15 KB MTU; no flower/storm control |
| EIP-93 | https://elixir.bootlin.com/linux/v6.18/source/drivers/crypto/inside-secure/eip93/eip93-main.c | algorithm list (§5.7); look-aside only |
| spi-airoha-snfi | https://elixir.bootlin.com/linux/v6.18/source/drivers/spi/spi-airoha-snfi.c | DMA dirmap; dual/quad ops (OpenWrt backports 029-08 "support of dualio/quadio flash reading") |
| MIPS lib crypto | https://elixir.bootlin.com/linux/v6.18/source/lib/crypto/mips | ChaCha20/Poly1305 MIPS32r2 asm, in use [V config] |
| MIPS idle | https://elixir.bootlin.com/linux/v6.18/source/arch/mips/kernel/idle.c | `r4k_wait` for CPU_1004K |
| OpenSSL MIPS asm | https://github.com/openssl/openssl/tree/openssl-3.5/crypto/aes/asm (`aes-mips.pl`), `crypto/sha/asm/sha1-mips.pl`, `sha512-mips.pl`, `crypto/bn/asm/mips*.pl` | built here: AES, SHA-1, SHA-256, bignum; no ChaCha asm, no DSP paths [V build dir] |

### 3.7 Community
| Page | URL |
|---|---|
| OpenWrt forum: build for Nokia G-2425G-A | https://forum.openwrt.org/t/build-for-nokia-g-2425g-a/106936 |
| OpenWrt ToH, DASAN H660GM-A (EN7528) | https://openwrt.org/toh/dasan/h660gm-a |
| OpenWrt xPON PR | https://github.com/openwrt/openwrt/pull/24577 |
| JioFiber JCOW414 community port | https://github.com/UdayKhare09/jcow414-openwrt |

### 3.8 Kernel commits and GPL-tree files cited (K = https://git.kernel.org/pub/scm/linux/kernel/git/torvalds/linux.git)
| Item | URL |
|---|---|
| airoha_eth ETS offload (v6.14) | K/commit/?id=20bf7d07c956 |
| airoha_eth HTB offload (v6.14) | K/commit/?id=ef1ca9271313 |
| airoha_eth matchall + police (v6.16) | K/commit/?id=df8398fb7bb7 |
| airoha_eth flowtable / NPU (v6.15), Wi-Fi via NPU (v6.18) | K/commit/?id=00a7678310fe , K/commit/?id=a8bdd935d1dd |
| airoha_eth HW LRO (v7.4-rc) | K/commit/?id=a952507ca094 , https://lore.kernel.org/r/20260909-airoha-eth-lro-v7-1-e6317be79067@kernel.org |
| airoha_eth QoS channel for offloaded flows (v7.2), per-flow queue (v7.3) | K/commit/?id=286efd34d1a1 , K/commit/?id=9df92875d6d7 |
| mtk_ppe accounting (v6.4, not on MT7621) | K/commit/?id=3fbe4d8c0e53 |
| mt7530 TBF offload (v6.13), EN7528 switch (v7.3) | K/commit/?id=2e570cd187e3 , K/commit/?id=cf23fcc9437e |
| EIP-93 driver (v6.15), ECONET Kconfig (v7.1) | K/commit/?id=9739f5f93b78 , K/commit/?id=5c8009f3c188 |
| SNFI dual/quad read series (v6.19) | K/commit/?id=80b09137aeab , K/commit/?id=edd2e261b1ba |
| mt7663 `_rebb` "more complete in AP mode"; offload-fw WTBL 32 | K/commit/?id=f2dc8ea11fbe , K/commit/?id=5360522a2ce2 |
| OpenWrt MIPS32r2 `maddu` csum (realtek) | https://github.com/openwrt/openwrt/commit/3d1645ee26d6 |
| OpenWrt mt7621 stays on 24kc ("1004kc is just a SMP capable 34kc") | https://github.com/openwrt/openwrt/commit/b962da4d9293 |
| airoha_all: EN7528 eth, Wi-Fi HNAT, WED, TSO, cpufreq, GDMA | https://github.com/Sirherobrine23/airoha_kernel/blob/airoha_all/drivers/net/ethernet/airoha/airoha_eth.c , `.../airoha_whnat.c` , `.../airoha_wed.c` , `.../airoha_tso.c` , https://github.com/Sirherobrine23/airoha_kernel/blob/airoha_all/drivers/cpufreq/econet-cpufreq.c , https://github.com/Sirherobrine23/airoha_kernel/blob/airoha_all/drivers/dma/airoha-gdma.c , https://github.com/Sirherobrine23/airoha_kernel/blob/airoha_all/arch/mips/boot/dts/econet/en7528.dtsi |
| econet_eth PRs #13 (PPE), #15 (NAPI latency), #18 (PPE behind the EN7528 switch) | https://github.com/cjdelisle/econet_eth/pull/13 , https://github.com/cjdelisle/econet_eth/pull/15 , https://github.com/cjdelisle/econet_eth/pull/18 |
| OpenWrt forum: "EcoNet Hardware NAT+QoS" (design only) | https://forum.openwrt.org/t/econet-hardware-nat-qos/244162 |

## 4. What stock used, from its modules and kernel

The stock kernel is 3.18.21 with EcoNet's "ECNT hooks" (`ecnt_register_hook`, `ra_sw_nat_hook_*`).
Loaded modules come from the stock `lsmod` capture in `notes/g2425g_hwinfo.txt` [V].

| Area | Stock evidence [V] | What it did |
|---|---|---|
| PPE / HW NAT | `hw_nat.ko` "Ralink Hardware NAT v2.01", params `FOE_NUM`, `SRAM_FOE_NUM`, `PPE_FOE_LEN`; strings "Create IPv6 5-Tuple / 3-Tuple / 6RD entry", "Create IPv4 Ds-Lite entry", "nptv6", `ecnt_multicast_hwnat_*` (state handlers lan_only / wlan_only / lan_wlan), `ecnt_ppe_meter_*`, `ecnt_ppe_account_*`, `ecnt_offload_gre_tunnel_offload`, `..._vxlan_...`, `ecnt_offload_ipsec_passthrough`, `FoeDelSramEntryAll` | IPv4 NAPT and routing; IPv6 routing; 6RD and DS-Lite; NPTv6; IPv4/IPv6 multicast replication to LAN and Wi-Fi; per-flow and per-group meters (rate limit by LAN port, SSID or IP); 3 accounting-group banks; GRE/VXLAN/L2TP tunnel offload; FoE table split between on-chip SRAM and DRAM |
| PPE ↔ Wi-Fi | kernel: `ra_sw_nat_hook_rx/tx`, `ra_sw_nat_hook_wifi_tx`, `ra_sw_nat_to_wifi_fast_tx`, `qdma_to_wifi_fast_tx_hook`, `wifi_eth_fast_tx_hook`, `ra_sw_nat_hook_sendto_ppe`, `ecnt_7603_shortcut_hook`, `ecnt_7612_shortcut_hook` | Wi-Fi flows bound in the PPE with the CPU as the egress port; the Ethernet driver hands the already-NATed frame straight to the Wi-Fi driver (no IP stack), and Wi-Fi RX frames are pushed into the PPE through QDMA TX. This is the pre-WED design for PCIe radios. |
| QDMA | `qdma_lan.ko`/`qdma_wan.ko`: `QDMA_CSR_TXWRR_*`, `PERCHNL_QOS_MODE`, trTCM get/set (CIR/CBS/PIR/PBS per channel), `EGRESS_RATELIMIT`, `RX_RATELIMIT`, `TXQ_CNGST_*`/`STATIC_QUEUE_THR`, `RX/TX_DELAY_INT_CFG`, `HWFWD_*`; `/proc` "echo [chnlId:0~31] sp / wrr…"; stock `/proc/interrupts` shows 4 IRQs per QDMA | 32 channels × 8 queues with strict priority / WRR, per-channel trTCM shaping, TX and RX policers, per-queue drop thresholds with DEI drop, interrupt delay (coalescing), hardware-forward buffers. `xpon.ko` maps GPON T-CONTs onto QDMA1 channels (`gpon.md`). |
| Multicast | `kigmp.ko`, `mtk_xpon_multicast.ko`, profile `TCSUPPORT_IGMP_SNOOPING`, `MLD_SNOOPING`, `XPON_IGMP` | IGMP/MLD snooping and proxy with PPE multicast entries |
| Crypto | `crypto_k.ko` (loaded): Inside Secure EIP-93 SDK (`Adapter_EIP93_*`), `cbc(aes)`, `cbc(des3_ede)`, `hmac(md5/sha1/sha256)`, `ipsec_esp_input_finish` | EIP-93 used for IPsec ESP through a hook in the ESP path |
| CPU / cache | kernel: `l2c_lock_range`, "l2c_lock_range for module: OK", "for 7528 boot2", `__l2cmem`; `alloc_sram`/`is_sram_addr` | Locked hot code/data into L2 ways; an on-chip SRAM allocator |
| Wi-Fi | `mt7603eap.ko` (MT7603) and the MT7663 driver built into vmlinux (`mt7663_init`, `/etc/wireless/mt7663e/*.dat`); `sw_rps_for_wifi.ko` ("WifitolanRps / Wifi_bind_cpu / lanto2GWifiRps / lan_bind_cpu"); `asic_pcie_aspm_dym_ctrl` | Vendor drivers with "shortcut" fast paths; Wi-Fi RX/TX pinned to chosen CPUs; dynamic PCIe ASPM |
| Voice | `acodec_x.ko` (G.711/722/723/726/729), `lec.ko` (LEC with NLP, CNG, VAD), `ortp.ko` (RTP + adaptive jitter buffer in the kernel), `ovdsp.ko`, `DSPCore.ko`, `pcm1.ko`, `fxs3.ko`, `drv_dxs`/`drv_tapi` | Everything on the MIPS CPU, in the kernel; codecs and LEC hand-written with **DSP ASE** (see §1.4). The SoC has PCM DMA only, no voice DSP core. |
| Speed test | `speedtest.ko` (`opt_mem`), `/sbin/speedtest`: TR-143 HTTP download/upload in the kernel, rate from GDM2 counters | Box-terminated speed tests without userspace copies |
| Other | `l2tp_offload.ko`, `gre_hw_offload.ko`, `soft_rate_limit.ko`, `bandwidth.ko`, `flowstats.ko`, `koffload.ko` (Nokia "Wifi offload": DHCP-snoop/netlink control plane, not hardware) | |

Not seen in stock: cpufreq or cpuidle, any hardware RNG, USB or PCIe tuning beyond Wi-Fi ASPM.
`TCSUPPORT_HW_CRYPTO is not set` in `/userfs/profile.cfg`, but `crypto_k.ko` was loaded, so the profile
file is not a reliable record of the build [V both].

## 5. Unused-acceleration matrix

Columns: **Chip has it** (evidence) · **Stock used** · **We use now** · **Gain on this box** · **Effort** · **Risk**.

### 5.1 CPU and compiler

| Feature | Chip has it | Stock used | We use now | Gain | Effort | Risk |
|---|---|---|---|---|---|---|
| `-march=1004kc` / `-mtune=1004kc` for all packages | ISA MIPS32r2 + DSP r1 + MT [V cpuinfo] | built with its own toolchain; not determinable | `CPU_TYPE:=24kc` (`-mips32r2 -mtune=24kc`) [V] | **≈0**: GCC schedules 1004kc as 24kc [V `mips-cpus.def`]; the only difference is permission to emit DSP r1, which GCC almost never does from plain C | large (custom subtarget/CPU_TYPE, all packages rebuilt; breaks binary compatibility with the `mipsel_24kc` package feeds) | medium (feed apks no longer installable) |
| `-mdspr2` | **no**: no `dsp2` in cpuinfo [V] | — | — | none; would SIGILL | — | — |
| MIPS16 off for hot userspace | MIPS32 is the native encoding | n/a | MIPS16e for asterisk, uhttpd, ucode, zlib-ng, opencore-amr [V ELF flags] | typically 10-40% faster in those binaries [I]; matters for AMR transcoding, LuCI/ucode RPC, the ucode speed-test client | small: `PKG_BUILD_FLAGS:=no-mips16` per package, or `CONFIG_USE_MIPS16=n` globally | low (size grows ~20-30% for those packages) |
| DSP ASE in codecs (AMR-NB basic ops) | DSP r1: `addq_s.w`, `muleq_s.w.phl`, `shll_s.w`, `dpaq_s.w.ph` map one-to-one onto 3GPP `L_add`, `L_mult`, `L_shl`, `L_mac` [V GCC builtins exist] | yes, in `acodec_x.ko` and `lec.ko` [V disasm] | no: opencore-amr has only ARMv5E and C `basic_op` variants [V source] | AMR-NB encode maybe 1.5-2.5x faster [I]; for the single FXS line that is a few % of one VPE during a VoLTE call | medium (inline-asm `basic_op_mips_dsp.h`, verify bit-exact against the 3GPP vectors) | low (userspace, bit-exactness testable) |
| DSP ASE in OSLEC (kernel LEC) | as above | yes (`lec.ko`, uses `$ac1-3`) | no (plain C) | <1% of one VPE: a 128-tap LMS at 8 kHz is ~2-4 MMAC/s [I] | medium | **medium**: kernel code that touches DSPControl or `$ac1-3` must save/restore the user task's DSP state |
| Kernel crypto/lib asm | — | — | ChaCha20 and Poly1305 MIPS32r2 asm are used (`CONFIG_CRYPTO_LIB_CHACHA_ARCH=y`, `..._POLY1305_ARCH=y`, `lib/crypto/mips/*.S`); `csum_partial.S`, `memcpy.S` with `pref` [V config] | already optimal for WireGuard/csum | — | — |
| `csum_partial` with `maddu` | MIPS32r2 multiply-accumulate | — | **already in our kernel**: OpenWrt generic `pending-6.18/344-MIPS-lib-use-maddu-and-prefetch-in-csum_partial.patch` (upstream 818516b92c, 2026-10-23, which replaced realtek's 3d1645ee26d6 patch and adds a 256-byte-ahead `pref`) is in the tree we build on, so every econet image since that base has it [V disasm, box `csum_bench`] | measured on the box (`hw-accel.md` §11): 1460 B cold (as after RX DMA) 6.6 → 2.2 µs, hot 1.79 → 1.08 µs. Estimated, not measured: about 3.5% of one CPU less per 100 Mbit/s of 1460-byte RX (8.1k segments/s × 4.4 µs saved; no before/after iperf3) | done | — |
| OpenSSL / mbedTLS | — | — | OpenSSL `CONFIG_OPENSSL_WITH_ASM=y`, both libraries already `no-mips16` [V] | none left from flags; OpenSSL builds MIPS32 asm for AES, SHA-1/256 and bignum, none with DSP paths [V build dir] | — | — |
| musl string routines | — | — | musl 1.2.6 has no MIPS asm for `memcpy` & co. (only aarch64/arm/i386/x86_64 dirs) [V] | small | medium (carry a MIPS32r2 `memcpy.S`) | medium |
| Hardware perf counters | yes (`perf_cntr_intr_bit`, `perf` in cpuinfo) [V] | — | `CONFIG_PERF_EVENTS` not set [V] | indirect: real profiles instead of the hrtimer sampler `hw-accel.md` §4.4 had to write | small (kernel config + `perf` package in a debug image) | low |
| eBPF JIT | MIPS32 JIT | — | `CONFIG_BPF_JIT=y` [V] | — | — | — |

### 5.2 Caches, memory, coherence

| Feature | Chip has it | Stock used | We use now | Gain | Effort | Risk |
|---|---|---|---|---|---|---|
| L2 256 KB | yes, enabled [V dmesg] | yes | yes (`MIPS_CPU_SCACHE`) | — | — | — |
| L2 way locking | stock code does it (`l2c_lock_range`) [V] | yes (kernel hot sections, "boot2") | no | unknown, probably small: the hot path (GRO, bridge, nft, conntrack) is wide and flat (`hw-accel.md` §4.4), so pinning a few KB does not cover it [I] | medium | medium |
| IOCU / hardware DMA coherence | optional block in the 1004K CPS; no sign of one here: `CONFIG_DMA_NONCOHERENT=y`, no `dma-coherent` in any EN7528 DT, MT7621 (same core) is non-coherent [I] | no (stock uses `_dma_cache_inv`/`wback_inv`) | no | — | — | — |
| Cache maintenance cost | — | — | measured: `dma_sync_single_for_device(4 KB)` 1.6 µs (`hw-accel.md` §4.4) | syncing only the bytes used (page_pool `max_len`/`dma_sync_size`) saves ~1 µs per RX frame [I] | small, **in the econet_eth driver (owned by another session)** | low |
| SRAM-resident FoE table | stock `SRAM_FOE_NUM`, `sramSetEntryValue` [V] | yes | no (DRAM table, 16384 entries) | small: the PPE already forwards at line rate from DRAM; SRAM saves DDR bandwidth | medium | medium |
| DDR clock / bandwidth | not readable without registers | — | — | none to gain without overclocking | — | — |

### 5.3 Clocks and power

| Feature | Chip has it | Stock used | We use now | Gain | Effort | Risk |
|---|---|---|---|---|---|---|
| CPU clock | ~900 MHz [V]; same as stock [V] | 900 MHz | 900 MHz | none: 900 MHz is the top non-turbo point; turbo steps are not proposed | — | — |
| cpufreq | `econet-cpufreq.c` in `airoha_all`: 600-1000 MHz in 25 MHz steps; 900 MHz is the highest non-turbo point, 925-1000 MHz are marked turbo [W §3.1] | no | no (no `/sys/devices/system/cpu/cpufreq`) [V] | power only | medium | medium (PLL changes can hang) |
| cpuidle / `wait` | `wait` yes [V]; Linux uses `r4k_wait` for CPU_1004K [V `idle.c`] | `wait` | `wait`; `CONFIG_CPU_IDLE` off | none for speed: `wait` on an idle VPE already gives its issue slots to the sibling VPE | — | — |
| Tick | — | — | `HZ=100`, periodic | none measurable | — | — |

### 5.4 Ethernet: FE, PPE, QDMA (beyond `hw-accel.md`)

| Feature | Chip has it | Stock used | We use now | Gain | Effort | Risk |
|---|---|---|---|---|---|---|
| **Software flowtable** (not hardware, listed because it is the cheapest win) | n/a | its own fast paths | **off** [V] | ~1.7x less CPU per forwarded 1400-byte packet, none at 64 B / 15k pps (`hw-accel.md` §14; §8.4's ~10x did not reproduce); Wi-Fi not measured | trivial (fw4 `flow_offloading=1`) | low |
| PPE to GDM2/PON (WAN) | yes (stock binds LAN→WAN) | yes | no (GDM1 only) | the big one: internet NAT at line rate instead of ~60k pps per CPU | medium-large; **in progress elsewhere** | medium |
| PPE flows to/from Wi-Fi | yes, through the CPU port (§4 "PPE ↔ Wi-Fi") | yes | no | Ethernet→Wi-Fi: skips netfilter/routing per packet; Wi-Fi→Ethernet: PPE does the NAT. Over the software flowtable maybe 1.3-2x less CPU per Wi-Fi packet [I] | medium-large: port `airoha_whnat.c` from `airoha_all` onto econet_eth + an mt76 hook; not upstreamable as is | medium-high |
| PPE IPv6 5-tuple | yes [V stock] | yes | **yes** (patch 102, routing) | done | — | — |
| PPE 6RD / DS-Lite / NPTv6 | yes [V stock strings] | yes | no | only if the ISP uses them; Jio-style dual stack needs none [I] | medium each | medium |
| PPE multicast | yes [V] | yes (LAN + Wi-Fi) | no | IPTV only | medium | medium |
| PPE meters (trTCM per flow/group) | yes [V] | yes (per-port/SSID/IP limits) | no | per-client rate limits without CPU; not AQM | medium | medium |
| PPE accounting groups | yes [V] | yes | no; **in progress elsewhere** (`hw-accel.md` §10) | correct per-client counters with HW NAT | medium | low |
| **QDMA hardware QoS** (channels × queues, SP/WRR, trTCM shaping, queue thresholds) | yes: same block and register names as EN7581's QDMA [V stock strings; `econet_eth` `qdma_regs.h` already names them] | yes (LAN and GPON T-CONTs) | no | shaping and priority at line rate, which CPU cake cannot do (cake on a 1004K manages roughly 100-200 Mbit/s [I]) and which stays compatible with HW NAT. Not a full SQM: no fq/AQM, only FIFO queues with thresholds | medium-large: port mainline `airoha_eth` ETS (v6.14), HTB (v6.14) and matchall/police (v6.16) offload (`airoha_tc_setup_qdisc_ets/htb`, `airoha_dev_tc_matchall`, 6.18 tree [V]); `airoha_all` has not wired these for EcoNet [W]; no econet_eth QoS PR exists [W] | medium |
| Interrupt coalescing (`RX/TX_DELAY_INT_CFG`) | yes [V] | yes | registers 0 (`hw-accel.md` §1) | at high pps, fewer IRQs (64-byte RX is IRQ-bound on CPU0) | small (`ethtool -C` in econet_eth) | low; **econet_eth is owned by another session** |
| 4 IRQ banks per QDMA | yes [V stock] | yes | 1 IRQ per QDMA | spreads RX/TX-done; with the RPS work in progress elsewhere | medium | medium |
| TSO / SG | yes: `airoha_all` `airoha_tso.c` drives EN7528 TSO (QDMA TX word 1 bit 28, default off) [W]; mainline `airoha_eth` advertises TSO/TSO6/SG [V] | unknown | no (TX csum only) | box-terminated TCP TX only (speed test, file serving) | medium | medium |
| HW LRO | EN7581 QDMA has 8 hardware LRO queues (mainline `airoha_eth` LRO, v7.4-rc [W]); for EN7528 no evidence: stock `lro_receive_skb` is the generic software inet_lro [V] | software LRO | GRO | none for forwarding (LRO is unusable on a router); box-terminated TCP only | — | — |
| Jumbo frames | GDM long-length field; `airoha_eth` allows 9216 [V]; MT7530 allows ~15 KB [V]; eth0 `maxmtu 2048` [V] | `TCSUPPORT_MAX_PACKET_2000` (2000-byte frames) | max 2048 | none for internet traffic; GPON baby jumbo (1508/2000 for PPPoE) is covered | small | low |
| HWFWD buffers | yes (`QDMA_CSR_HWFWD_*`) | yes | unknown | QDMA-internal buffering for PPE-forwarded frames; required for PPE→GDM2 at full rate [I] | part of GDM2 work | — |
| GDMA memcpy engine | yes (8 channels, `hw-accel.md` §1) | no sign | no | none: a DMA memcpy round-trip costs more than a 1.5 KB CPU copy | — | — |

### 5.5 Switch (MT7530 family)

| Feature | Chip has it | Stock used | We use now | Gain | Effort | Risk |
|---|---|---|---|---|---|---|
| Bridge/FDB offload | yes | yes | yes (DSA) | done | — | — |
| IGMP/MLD snooping, MDB offload | yes (`port_mdb_add`; entries offloaded on the box [V]) | yes | off by default; Cortex toggle (opt-in). MDB entries lacked the CPU port, dropping known groups before the CPU (measured, `hw-accel.md` §12): openwrt patch 730 fixes it, build-only. A default-on uci-defaults (v3/v2 querier) is staged, not shipped: once shipped it applies on first boot **and after every settings-keeping sysupgrade** wherever `igmp_snooping` is unset, the owner's box included | stops multicast floods to every port and to Wi-Fi; IPTV only | partial: gated on patch 730 passing `hw-accel.md` §12.3 | low |
| Port egress rate limit | yes: `TC_SETUP_QDISC_TBF` offload in mt7530 [V 6.18] | unknown | not configured | per-port caps at line rate | trivial (`tc qdisc add dev lanN root tbf …`) | low |
| Port mirroring | yes (`port_mirror_add`) [V] | — | available | debugging aid, no speed | trivial | low |
| Flow control | yes; CPU port and lan1 negotiate pause [V dmesg] | yes | on | patch 103 made PAUSE storms safe | — | — |
| Storm control, ACL/flower | not in the mainline DSA driver [V ops list] | unknown | — | small | large | medium |
| Jumbo | ~15 KB [V] | — | 1500 | none | — | — |

### 5.6 Wi-Fi (mt76: mt7603, mt7615e for MT7663)

| Feature | Chip has it | Stock used | We use now | Gain | Effort | Risk |
|---|---|---|---|---|---|---|
| HW CCMP/GCMP, A-MPDU, firmware rate/beacon | yes | yes | yes (`hw-accel.md` §1) | done | — | — |
| WED / Wi-Fi offload to the frame engine | `hw-accel.md` says none; `airoha_all` claims an `econet,en7528-wed` TX-only block [W, unverified]. mt76 reports a WDMA forward path only from mt7915/mt7996 [W] | used the CPU-port PPE path instead (§5.4) | no | see §5.4 | — | — |
| RX 802.11→802.3 decap offload | MT7663 yes (`SUPPORTS_RX_DECAP_OFFLOAD`), MT7603 no; TX encap only on mt7915+ [W] | — | on by default in mt76 for MT7663 | done | — | — |
| MT7663 offload firmware (`mt7663_n9_v3.bin` + `mt7663pr2h.bin` patch) | yes | — | `kmod-mt7663-firmware-ap` only; dmesg "mt7663pr2h.bin not found, switching to mt7663pr2h_rebb.bin" [V] | none for an AP: the offload image is the client-mode firmware (mt76 `prefer_offload_fw` "client mode offload": PS, HW/sched scan, P2P), and it shrinks the station table to 32 entries; `_rebb` is "more complete in AP mode" [V mt76 source, W commit] | — | — |
| PCIe link | MT7603 gen1 x1 (2 Gbit/s), MT7663 gen2 x1 at 5 GT/s [V] | same | same | none: both exceed the radios' PHY rates | — | — |
| PCIe ASPM | yes | dynamic ASPM in the vendor driver | `CONFIG_PCIEASPM` off [V] | power only; ASPM adds latency | — | — |
| CPU steering for Wi-Fi | — | `sw_rps_for_wifi.ko` pinned Wi-Fi RX/TX to chosen CPUs | mt76 threaded NAPI (`napi_threaded = 1` on both phys [V]); the PCIe IRQs are chained off GIC lines on CPU0 [V `/proc/interrupts`] | keeps Wi-Fi work off the econet_eth CPU | small (pin the mt76 NAPI threads with `taskset`, part of the packet-steering hook) | low |

### 5.7 Crypto and RNG

| Feature | Chip has it | Stock used | We use now | Gain | Effort | Risk |
|---|---|---|---|---|---|---|
| EIP-93 v3.0p1 | DES/3DES, AES-128/192/256 (ECB/CBC/CTR), MD5, SHA-1/224/256, HMAC, ESP-style authenc combos; PE_OPTION_1 also has ARC4, which Linux does not register [V `eip93-main.c`, DTS comment] | **yes, IPsec ESP** (`crypto_k.ko`) | disabled pending the alignment fix (**another session**) | IPsec ESP (strongSwan/xfrm) and dm-crypt with AES-CBC. Not WireGuard, not TLS, not AES-GCM. There is no inline xfrm offload in the driver; it is look-aside crypto through `authenc()` [V] | after the fix: small | low |
| TRNG | none found: no RNG in the SDK tables, airoha-trng is EN7581 only, the EIP-93 PRNG is a DRBG (`hw-accel.md` §1); no stock hw_random user [V] | no | jitterentropy + urngd | none | — | — |

### 5.8 Voice

| Feature | Chip has it | Stock used | We use now | Gain | Effort | Risk |
|---|---|---|---|---|---|---|
| DXS DTMF detection | yes (TAPI `IFX_TAPI_DTMF_RX_CFG`) [V headers] | yes | no (`hardware_dtmf=no`, Asterisk software detector) | detection quality (talk-off), CPU negligible | small (config + test) | low |
| DXS tone generation | yes (TAPI tone tables, `hardware_tones`) [V] | yes | no (`hardware_tones=no`) | negligible CPU | small | low |
| DXS caller-ID FSK generation | yes (`IFX_TAPI_CID_TX_INFO_START`) [V headers] | yes | not wired in the bridge/chan_en75xx [V grep] | a feature, not speed | medium | low |
| DXS metering, message-waiting lamp, GR-909 line test | yes [V headers] | partly | no | features | medium | low |
| DXS line echo canceller | **none**: no LEC symbols in `drv_tapi_dxs` [V], and the DXS datasheet has no echo canceller [W §3.4] | stock LEC was software `lec.ko` on the CPU [V] | OSLEC (software) | — | — | — |
| SoC voice DSP | **none**: stock codecs, LEC, RTP and jitter buffer are MIPS code in the kernel (`acodec_x`, `lec`, `ortp`, `ovdsp`) [V]; the hardware is PCM DMA only | — | userspace Asterisk RTP | an in-kernel RTP path saves ~2 copies × 50 pps per call: negligible | — | — |

### 5.9 Storage

| Feature | Chip has it | Stock used | We use now | Gain | Effort | Risk |
|---|---|---|---|---|---|---|
| SNFI DMA (dirmap) | yes | yes (`SPI_NAND_Flash_Set_DmaMode`) [V] | yes (`spi-airoha-snfi` dirmap read/write use DMA) [V source] | done | — | — |
| Quad (x4) read | flash yes [I part]; controller yes (mainline supports quad in/out ops [V source]) | likely: "Unlock all block and Enable Quad Mode" at init [V string] | **dual** (`spi-rx-bus-width = <2>`) on every EcoNet/Airoha DT [V] | up to 2x raw NAND read: faster UBI attach, squashfs reads on cold cache, sysupgrade verify. Seconds at boot, not runtime | small: DT `spi-rx-bus-width = <4>` **and** `SPI_RX_QUAD` in the driver's `mode_bits` (today `SPI_RX_DUAL` only, so the spi core would drop quad [W]); only if the IO2/IO3 pads are wired | medium: wrong wiring means unreadable flash; test only in slot B with a one-shot boot |
| SPI clock above 40 MHz | flash up to 133 MHz [W §3.5] | unknown | 40 MHz fixed clock in the DT | same class as quad | needs the SNFI clock source; the EN7528 SPI clock is a fixed 40 MHz in our DT | medium |
| ECC | on-die (flash) | on-die | on-die | — | — | — |

### 5.10 USB, PCIe

| Feature | Chip has it | Stock used | We use now | Gain | Effort | Risk |
|---|---|---|---|---|---|---|
| xHCI USB 3 | `Host supports USB 3.1 Enhanced SuperSpeed` [V]; stock hcfg says one USB 2.0 port | USB 2.0 | xHCI up | storage speed limited by CPU (filesystem + copy), not the bus | — | — |
| PCIe gen2 on pcie1 | yes, in use [V] | yes | yes | done | — | — |

## 6. Prioritised plan (gain ÷ effort, with risk)

Items owned by other sessions (econet_eth RPS/steering, PPE accounting, GDM2 egress, EIP-93) are not
repeated as work items here; where an item depends on them it says so.

| # | Change | Expected gain | Effort | Risk | How to measure |
|---|---|---|---|---|---|
| 1 | **Turn on fw4 software flow offloading by default** (`firewall.@defaults[0].flow_offloading=1` in a uci-defaults file; keep `flow_offloading_hw` off until GDM2 egress works). **Partial 2026-12-01** (`hw-accel.md` §14): Cortex Off / Software / Hardware toggle committed (build-only, not run on the box); the default is staged in `configs/staged/` until the §14.4 go/no-go (ucitest, `nft -c` of fw4's real flowtable, owner OK for the first-upgrade behaviour). Measured gain ~1.7x per 1400-byte packet, not ~10x. | ~10x less CPU per forwarded packet after a flow's first packets, Wi-Fi included (`hw-accel.md` §8.4: 27% → 3% CPU at 8k pps); the NAT ceiling moves from ~60k pps per CPU towards the wire/radio limit | 1 h | low | the §8.3 hairpin with and without; `[OFFLOAD]` in `/proc/net/nf_conntrack`; a Wi-Fi client iperf3 to a LAN host with per-CPU `/proc/stat` |
| 2 | **PPE → GDM2/PON egress** (in progress in another session), then `en75_ppe=1` + `flow_offloading_hw=1` by default, with the QDMA1 HWFWD buffers stock set up. | internet (LAN→GPON) NAT at line rate for ~1% CPU, as measured LAN↔LAN (85k pps at 1% CPU vs 62k pps capped at 86%); econet_eth PR #18 reports 838-939 Mbit/s at 93-97% idle on a sibling EN7528DU board [W] | (other session) | medium | iperf3 through the real WAN, `bind=` in `/sys/kernel/debug/econet_ppe/foe`, `top` |
| 3 | **IGMP snooping on br-lan** (`option igmp_snooping '1'` on the bridge device), so the mt7530 MDB offload is used. **Partial 2026-12-01, gated on patch 730** (`hw-accel.md` §12): Cortex toggle shipped; live test on the box (temporary, reverted) found the MDB/CPU-port bug; mt7530 patch 730 fixes it (build-only, never run on hardware). The default-on uci-defaults is staged in `configs/staged/` and ships only with patch 730 after the §12.3 go/no-go (239.7.7.7 rerun, IPv6 ND/mDNS across LAN and Wi-Fi). | multicast stops flooding every LAN port and both radios (IPTV, busy mDNS/SSDP); Wi-Fi airtime saved | 1 h | low | `bridge mdb show`; a multicast iperf3 stream and per-port switch MIB counters |
| 4 | **MIPS16 off for hot userspace** (partial, §10: ucode VM -41-45%, AMR-NB -52% CPU, +66 KB squashfs; uhttpd not settled, ubus/rpcd/zlib not measured, first in an image with the accel batch): `PKG_BUILD_FLAGS:=no-mips16` in `packages/opencore-amr`; asterisk, ucode and uhttpd through local feed patches, or `CONFIG_USE_MIPS16=n` in the diffconfig. | 10-40% less CPU in those processes [I]: AMR transcoding, LuCI RPC latency, the ucode speed-test client | 0.5 d (+ flash-space check; the UBI slot is 27 MiB) | low | `time` a 60 s AMR encode on the box; a `ubus call` latency loop; rootfs size before/after |
| 5 | ~~**MIPS32r2 `maddu` checksum**~~ **already done upstream**: OpenWrt moved the realtek patch (3d1645ee26d6) to generic `pending-6.18/344` (818516b92c, with a prefetch), so the econet kernel already builds it; nothing to carry. | measured on the box with a test module (`hw-accel.md` §11): 1.65x hot, 3.0x cold for a 1460-byte segment | 0 | — | `checksum_kunit` 5/5 and an exhaustive 4.96M-case check in QEMU and on the box (`tools/test/csum-bench`) |
| 6 | **QDMA interrupt coalescing via `ethtool -C`** (the QDMA RX/TX delay-interrupt registers). Hand this to the econet_eth session rather than doing it here. Mainline airoha_eth has no `.set_coalesce` to copy either [W]. | small-packet RX is IRQ/softirq-bound on CPU0 (39k pps of 64-byte RX = 100% CPU0); batching polls maybe gives 10-30% more pps [I] | 0.5 d | low (defaults stay 0) | 64-byte UDP RX pps at 0% loss, IRQ counts in `/proc/interrupts` |
| 7 | **Wi-Fi flows in the PPE**: port `airoha_whnat.c` (airoha_all, GPL) onto econet_eth + a small mt76 RX/TX hook. This is the GPL counterpart of stock's `ra_sw_nat_hook_*` / `qdma_to_wifi_fast_tx` path. Do it only after #1 and #2, and only if #1's measurements show Wi-Fi NAT still CPU-bound. **Not done (2026-12-01 accel batch)**: no commit and no measurement; a test build of econet_eth for it was swapped out again and left the box needing a power cycle (`hw-accel.md` §8.7). Not in the combined image (`accel-batch.md`). | Ethernet→Wi-Fi frames arrive already NATed and go driver-to-driver; Wi-Fi→WAN NAT runs in the PPE. Maybe 1.3-2x less CPU per Wi-Fi packet than the software flowtable [I] | 1-2 weeks | medium-high (two drivers, out-of-tree hooks) | Wi-Fi client iperf3 to WAN/LAN at the radios' real rates, with per-CPU load |
| 8 | **QDMA hardware QoS** ported from mainline `airoha_eth`: ETS (SP/WRR per channel), HTB leaf rates on the channel trTCMs, matchall police on RX. **Done for ETS + HTB, 2026-12-01** (`hw-accel.md` §15): econet-eth patch 110, revised after review, tested on the box with a hand-loaded module. Only channels 0..7 are used: on EN7528 the per-channel mode words alias. A 20 Mbit/s HTB cap gave 18.8 (TCP) and 19.1 (UDP) Mbit/s. With two 30 Mbit/s flows under the cap, FIFO split them 9.5/9.6, strict priority 19.1/0.02, and WRR 3:1 gave 14.35/4.78. Latency under load (ping during a 20 Mbit/s upload): 2.3 ms with fq_codel on the HTB leaf, 47 ms with the default pfifo leaf (the same as tbf), 0.5 ms with cake. A per-queue in-flight cap stops a throttled or starved queue from filling the shared TX ring: a starved queue held 33 descriptors without it and 6 with it. There is no CPU gain over tbf for box-generated traffic at 20 Mbit/s. The image cannot turn it on yet: it lacks `ethtool` (and `kmod-sched-ets` for ETS). Still to do: matchall police, the FoE channel/queue for PPE flows, GDM2/PON (dark), and a test with forwarded traffic and two LAN clients. Then a "HW SQM-lite" profile: voice/EF in a strict queue, bulk shaped just under the GPON rate with fq_codel on the leaf. | shaping and priority at line rate that coexist with HW NAT; CPU cake caps the line at roughly what one VPE can do [I] | 3-5 d | medium (QDMA is the only network path; off by default) | `tc -s qdisc` counters; latency under load (flent `rrul`, or ping during an upload); CPU |
| 9 | **Kernel profiling in a debug image**: `CONFIG_PERF_EVENTS=y` + `perf`. The 1004K has the counters and their interrupt (measured: 2 per VPE, per-TC; overflow sets the VPE's GIC PERFCTR pending). **Partial (build-only), §9**: `configs/debug.diffconfig` + kernel patches 130 and 131 (131: the GIC never unmasked PERFCTR on a single cluster). Counter → GIC PERFCTR wiring measured on the box. Interrupt delivery is untested. | indirect but large: real call graphs for every later change, instead of the hrtimer sampler `hw-accel.md` §4.4 had to write | 0.5 d | low (debug image only) | `perf top` during the §8.3 hairpin |
| 10 | **Wi-Fi CPU steering**: pin the mt76 NAPI threads (`napi/phy0-*`, `napi/phy1-*`) to the other core (CPU2/3) in the board packet-steering hook, agreed with the econet_eth RPS work so they do not fight over CPU0. Stock did the same with `sw_rps_for_wifi.ko`. | Wi-Fi throughput while Ethernet RX already loads CPU0; mostly visible once #1 is on | 0.5 d | low | Wi-Fi iperf3 with a parallel wired load; per-CPU `/proc/stat` |

Not ranked; revisit later:
- **SPI-NAND quad read** (§5.9). Needs a driver `mode_bits` change and DT, with a slot-B one-shot test. The gain is seconds at boot.
- **AMR-NB DSP ASE `basic_op`** for opencore-amr. Stock voice code used DSP ASE. AMR maybe 1.5-2.5x faster, but that is only a few % of one VPE per call on a one-line box. Verify against the 3GPP TS 26.074 vectors.
- **TSO** from `airoha_tso.c`. Helps only box-terminated TCP (speed test upload, file serving).
- **EIP-93 for IPsec**, after the other session's fix. Nothing on the box uses IPsec today.
- **6RD / DS-Lite / multicast PPE entries and PPE meters.** Only for ISPs or features that need them. Mainline airoha/mtk do not build these entries from flowtables either [W].
- **DXS hardware DTMF, tones and caller-ID.** Quality and features, not speed.

Not worth doing: `-march/-mtune=1004kc` (same scheduling model as 24kc), DSPr2 (absent), cpufreq/cpuidle
(already at max clock; `wait` already used), GDMA memcpy, L2 locking (flat profile), PCIe link or ASPM
changes, kernel crc32/csum (already asm, no CRC instructions on MIPS32r2).

## 7. Notes for the speed-test work

The new `cortex-speedtest` is a ucode client, so its TCP is box-terminated: every byte crosses the CPU
(`hw-accel.md` measured 81-119 cpu%/100 Mbit/s for box TCP). With all four VPEs that tops out at a few
hundred Mbit/s, below a gigabit GPON plan. Stock worked around this with an in-kernel HTTP tester
(`speedtest.ko`) and read the rate from GDM2 counters. Options: run the test on a LAN client and only
orchestrate from the box; use several TCP streams spread over the VPEs; and build the client
`no-mips16` (#4). TSO (§5.4) would help the upload direction.

Done 2026-12-01: `kmod-cortex-speedtest` moves the data in the kernel (recvmsg `MSG_TRUNC` / `MSG_SPLICE_PAGES`
from kernel pages, per-stream kthreads) while the ucode client keeps control; the userspace loop stays as the
fallback. Stock's own kernel tester turned out to be the TR-143 one (a private TCP stack in the driver hook);
stock's Ookla test was Ookla's userspace binary. Details and measurements: `speedtest.md`.

## 8. Open items

1. DDR part number and DDR clock: needs a board photo (no register reads).
2. NAND part: confirm MT29F2G01ABAGD from the package marking or the SPI-NAND ID; `spinand` does not print it.
3. Whether IO2/IO3 of the SPI-NAND reach the SoC (quad read, §5.9), and whether the SNFI block can drive x4 at all. A slot-B one-shot test answers both.
4. Stock QoS on LAN: which QDMA channels and queues stock programmed (stock `/proc/tc3162/*` dumps would
   show it; read from a stock boot only).
5. SRAM size available to the PPE on EN7528 (stock `SRAM_FOE_NUM` default not decoded).

## 9. Profiling debug image (plan #9): what was done

Status: **built and link-checked off the box. The counter → GIC wiring was measured on the box with a
probe module. A perf kernel was never booted, and interrupt delivery to a handler is untested.** It needs a
debug image, which a later step builds.

**Config.** `configs/debug.diffconfig` layers onto `g2425g-test.diffconfig` (build line in the README):
`KERNEL_PERF_EVENTS` (then `HW_PERF_EVENTS` defaults to y), `KERNEL_PROFILING` (sets `CONFIG_PROFILING`;
more usefully, `rules.mk` then strips kmods with `KEEP_SYMBOLS=1`, so perf can name static functions in
`econet_eth`, mt76 and `nf_*` instead of the nearest exported symbol), `KERNEL_KALLSYMS` (already on by
default) and `PACKAGE_perf`. `make defconfig` also pulls in libdw, libelf, libtraceevent, objdump, libbfd,
libopcodes, libctf, libbz2 and musl-fts. The apks total about 3.3 MB (perf itself 2.0 MB). The current
sysupgrade image is 15.4 MB and the UBI slot is 27 MiB, so `=y` fits. The debug kernel config gets a
different vermagic, so kmods from a normal build do not load on it, and the other way round.

**Counters: kernel support.** `arch/mips/kernel/perf_event_mipsxx.c` (6.18.66) has `CPU_1004K` as
`mips/1004K`, with the 24K/34K event and cache maps plus the 1004K raw-event ranges.
`CONFIG_MIPS_PERF_SHARED_TC_COUNTERS=y` (from MT SMP) would split each core's counters between its two
VPEs, but `cpu-probe.c` skips the split when Config7 bit 19 (`MTI_CONF7_PTC`, per-TC counters) is set.
**Measured on the box: Config7 = 0x80090500 (PTC set) on all four VPEs, with Config1.PC = 1 and two counters
in the PerfCtl M chain.** So each CPU gets its own 2 counters, and the debug image should print
`Performance counters: mips/1004K PMU enabled, 2 32-bit counters available to each CPU, irq N`.

**Counters: overflow interrupt — two patches are needed.**

1. *Which IRQ perf asks for* (patch `130-mips-econet-route-the-perf-counter-interrupt-through-the-GIC.patch`).
   The box's cpuinfo shows `veic`, and the GIC runs in EIC mode. The econet platform code had no
   `get_c0_perfcount_int()`, so `init_hw_perf_events()` would fall back to `MIPS_CPU_IRQ_BASE + IntCtl.IPPCI`,
   a CPU line that never fires in EIC mode. Patch 130 adds the hook MT7621 and the generic platform use:
   `gic_get_c0_perfcount_int()` when a GIC is present, else the IPPCI line. All it does is create the
   irq-domain mapping for GIC local PERFCTR. A DT change could not do this: GIC local interrupts are not
   in DT, and the MIPS PMU has no DT node.
2. *Programming the GIC for it* (patch `131-irqchip-mips-gic-program-all-VPE-local-interrupts-on-a-single-cluster.patch`,
   added after review). An earlier version of this section said patch 130 "maps GIC local PERFCTR as a
   per-CPU interrupt on all VPEs". **That was wrong.** Since v6.13 (commit d1cb1437b785, still in mainline
   master), `irq-mips-gic.c` behaves like this on single-cluster systems:
   - `gic_mask_local_irq_all_vpes()` and `gic_unmask_local_irq_all_vpes()` return early, and
     `gic_irq_domain_map()` writes no per-VPE map register.
   - perf calls `request_irq()` on the first event, after all CPUs are up. So `cd->mask` stays false, and
     the PERFCTR mask/map registers are never written. `gic_cpu_startup()` only re-unmasks lines whose
     `cd->mask` is set, and CPU0's map was written at GIC init, before the mapping existed.
   - The result would have been: the PMU registers an irq, `request_irq` succeeds, and no overflow
     interrupt ever arrives.
   - The early return also avoids `for_each_online_cpu_gic()`. Its CM "other" redirect does not steer the
     GIC VP-other window on CM < 3, so it cannot simply be dropped.

   Patch 131 restores the v6.12 code for single-cluster systems: `write_gic_vl_other(mips_cm_vp_id(cpu))`,
   then the VO map, smask or rmask register, for each online CPU, under `gic_lock`. Multi-cluster systems
   keep the iterator. On MIPS R2, `cpu_cluster()` is the constant 0, so the EN7528 build compiles only the
   VL_OTHER path. Without `CONFIG_PERF_EVENTS` the econet kernel maps no all-VPE local interrupt (no
   `CEVT_R4K`, no EJTAG FDC), so patch 131 changes nothing in normal images.

**Measured on the box (running non-perf kernel, `tools/test/pmu-probe`, module loaded once, 2026-12-01; it
returns `-ECANCELED`, so it never stays loaded).** On each CPU in turn, with interrupts off, it loads counter 0
with 0x7fffff00, counts cycles for this VPE with IE set, lets it overflow, then clears it. GIC registers are
only read, apart from GIC_VL_OTHER, which it saves and puts back. The PERFCTR line stays masked throughout.

| | cpu0 (core0 vpe0) | cpu1 (core0 vpe1) | cpu2 (core1 vpe0) | cpu3 (core1 vpe1) |
|---|---|---|---|---|
| GIC VL ctl / VL mask / PERFCTR map | 0x1f / 0 / 0 | same | same | same |
| Cause.PCI on overflow, then after clearing | 1, then 0 | 1, then 0 | 1, then 0 | 1, then 0 |
| GIC pend bit 3 (PERFCTR) on overflow, then after clearing | set, then clear | set, then clear | set, then clear | set, then clear |
| VO pend of the four VPEs during overflow | 0xc/0x4/0x4/0x4 | 0x4/0xc/0x4/0x4 | 0x4/0x4/0xc/0x4 | 0x4/0x4/0x4/0xc |

What this shows:
- A counter overflow reaches the GIC as the local PERFCTR interrupt of the VPE that owns the counter, and
  of no other VPE. The pending bit follows the counter's level.
- The VP numbering is core × 2 + vpe, which matches `mips_cm_vp_id()`. Bit 2 (CP0 timer) is always
  pending and masked; it is unused here.
- VL ctl 0x1f means EIC mode with every local interrupt routable. VL mask 0 means no local interrupt is
  unmasked on any VPE, which is what the analysis above predicts for this kernel.

**Not measured:** delivery of the interrupt to a handler. The probe has a second mode, `irq_test=1`. It maps
PERFCTR through the real GIC domain, requests it with perf's flags, programs map/smask through
VL_OTHER/VO exactly as patch 131 does, overflows a counter on each CPU in turn, and waits up to 100 ms
for the handler. A controller on another CPU masks the line again afterwards. **It was built but never
ran.** Before it could be loaded, the box rebooted (about 15:00 UTC) and later stopped answering SSH and
HTTP while still answering ping (from about 15:25 UTC). Possibly that reboot came from this item's own
auto-revert guard. It was armed for 300 s after the passive probe, the reboot came at about that moment,
and the guard was stopped with `kill` while the ok file was then deleted. If the kill failed, the guard
rebooted the box; this was not confirmed. The second outage happened while this item had nothing loaded.
Lesson for the guard pattern: leave `/tmp/<item>-ok` in place until the guard's deadline has passed.

**Call graphs.** MIPS has no `CONFIG_FRAME_POINTER` (not an `ARCH_WANT_FRAME_POINTERS` arch). Kernel
call graphs (`perf record -g`) use `perf_callchain_kernel()`, which unwinds by prologue analysis
through kallsyms. That is why KALLSYMS stays on. There are no user-space call graphs: perf is built
`NO_LIBUNWIND=1`, perf's libdw DWARF unwinder does not support MIPS, and the userland is sstripped and
MIPS16. User samples resolve to `.dynsym` names at best.

**Verification done (off the box, 2026-12-01):**
- Patches 130 and 131 apply to the prepared 6.18.66 tree (the GIC file there is identical to mainline
  master). A copy of the tree had the build's `.config` plus `PERF_EVENTS=y`, `PROFILING=y`, then
  `olddefconfig`, which added `HW_PERF_EVENTS=y`. In that copy:
  - `irq-mips-gic.o` and `econet/init.o` compile at W=1 with no warnings, and `kernel-doc` is clean.
  - The full `vmlinux` built and linked (rc 0).
- Disassembly of that vmlinux:
  - `init_hw_perf_events` calls the econet `get_c0_perfcount_int`, which tail-calls
    `gic_get_c0_perfcount_int`.
  - `gic_{mask,unmask}_local_irq_all_vpes` tail-call the new `gic_write_local_all_vpes`. For each online
    CPU, it computes core × (PVPE+1) + vpe, writes GIC + 0x8080 (VL_OTHER), then the VO map (0xc0xx),
    rmask (0xc00c) or smask (0xc010).
- EN751221, built from the same copy after `mrproper`: generic + `en751221/config-6.18`, plus
  `PERF_EVENTS=y`, `PROFILING=y`.
  - There is no `MIPS_GIC`. `init.o` compiles at W=1, and `vmlinux` links (rc 0).
  - Its `get_c0_perfcount_int` returns the IPPCI line or -1, with no reference to
    `gic_get_c0_perfcount_int`.
- The `perf` package and its dependencies built (perf 6.18.66-r8). The shared `.config` was changed only
  for that build, under the build lock, and restored byte for byte.
- On the box, running the non-perf kernel: perf was run from `/tmp` and then removed. `perf version 6.18.66`
  runs, and `perf stat`/`perf record` get ENOSYS, as expected without PERF_EVENTS.

**Not tested (needs the debug image):**
- that the PMU probes as `mips/1004K` with 2 counters and an irq;
- that overflow interrupts are delivered on all four VPEs with patches 130 + 131;
- sampling accuracy;
- kernel call-graph quality;
- `perf top` during the §8.3 hairpin of `hw-accel.md` (the plan's measurement).

First commands on the debug image:
1. `dmesg | grep -i 'performance counters'`
2. `perf stat -a -e cycles,instructions sleep 5`
3. **The gate:** run `perf record -a -e cycles -- sleep 5`, then `grep mips_perf_pmu /proc/interrupts`. It
   must show a non-zero count on all four CPUs.
4. `perf record -a -g -- sleep 10`
5. `perf report --stdio | head -50`

If the gate fails, `-e cycles` sampling gets no samples, and 32-bit counts wrap every 2^31 events
(about 2.4 s of cycles at 900 MHz). Until it passes, use `-e cpu-clock` (the hrtimer software event)
as the sampler: `perf record -a -g -e cpu-clock -F 999 -- sleep 10`. `perf stat` of short runs is
still fine.

## 10. MIPS16 off for hot userspace (plan #4): what was done

Status: **partial. Built; ucode, opencore-amr, uhttpd (static and LuCI), the ubus path and zlib
measured on the box from `/tmp` (the last four on 2026-12-01, §10.1, before the accel-batch flash);
rpcd and Asterisk transcoding not measured; first in an image with the combined accel-batch build
(`accel-batch.md`).** Persistent box state was not changed. The first harness left its two private
uhttpd instances running after it exited (its own log shows them); the box has rebooted since, so their
removal can no longer be checked. The §10.1 runs left nothing behind (checked). A second batch
(§10.3, 2026-12-02) measured 25 more candidate packages; libmd, uci, rrdtool1 and pjproject joined the list.

**Reproducing.** The scripts behind every number below are in `tools/test/mips16-bench/` (README there:
staging from `build_dir`, the box runner, the timing method of each row). The ubus benchmark there
(`ubus.sh`, a private `ubusd` on a `/tmp` socket) and the zlib one (`zlib.sh` + `zbench.c`) ran in §10.1.

**How it is switched off.** OpenWrt's own per-package switch is `PKG_BUILD_FLAGS:=no-mips16` (the old
`PKG_USE_MIPS16:=0` is gone). `include/package.mk` adds `-mips16 -minterlink-mips16` to a package's CFLAGS
when `CONFIG_USE_MIPS16=y` unless the package opts out. Three ways were considered:
- `CONFIG_USE_MIPS16=n` for the whole image: simple, but it grows every binary (busybox, hostapd,
  dnsmasq, ...) for no gain, since only a few processes are CPU-hot.
- Patching each feed Makefile (ucode, uhttpd, rpcd, ...) and the telephony feed's asterisk: core-package
  edits are one commit, but the telephony and other feeds are pinned clones with no patch mechanism in
  `ci/build.sh`, and every feed bump would have to carry the edits.
- **Chosen:** one small build-system commit on the openwrt branch ("build: add CONFIG_PKG_NO_MIPS16, a
  per-image list of packages built without MIPS16"), so the list lives in the tracked diffconfig:
  `CONFIG_PKG_NO_MIPS16="asterisk ucode uhttpd rpcd ubus libubox json-c zlib"`. A listed source package
  (`PKG_NAME`) gets `no-mips16` added to its build flags. Feed packages need no edits.
  Listing or unlisting a package changes its *prepare* stamp, so the build directory is recreated. A
  first version used the configure stamp; ucode then reconfigured but stayed MIPS16, because
  `cmake.mk` passes CFLAGS through the environment and CMake only reads them on the first run of a build
  directory (`CMakeCache.txt` kept `-mips16`). A clean tree (CI) is not affected either way.
- Our own packages set `PKG_BUILD_FLAGS:=no-mips16` in their Makefiles: `opencore-amr`,
  `asterisk-chan-en75xx` (runs for every 20 ms voice frame) and `asterisk-codec-amr`.

Hot set and why: asterisk (all its subpackages: core, `res_rtp_asterisk`, codecs, `res_pjsip*`); ucode
(`libucode` is the VM for LuCI's `uhttpd-mod-ucode`, rpcd's ucode plugins, `cortex-clientid` and the
`cortex-speedtest` client) plus its modules; uhttpd; rpcd; the RPC path under them (`libubus`/`ubusd`,
`libubox`/`libblobmsg_json`, `json-c`); zlib(-ng). pjproject was left MIPS16: in Asterisk it only parses
SIP signalling, a few messages per call. No profiler shows other hot userspace on this box (no
`PERF_EVENTS`, §9); at idle `top` shows no userspace process above 0%.

**Measured on the box** (`time -p` user+sys seconds, mean of 3 interleaved rounds, nice 5, box otherwise
idle, box lock held; MIPS16 = the installed `/usr/bin/ucode` and libraries; MIPS32 = the rebuilt
binaries run from `/tmp` with `LD_LIBRARY_PATH`):

| Benchmark | MIPS16 | MIPS32 | CPU change |
|---|---|---|---|
| ucode VM: recursive `fib(22)` | 0.873 s | 0.477 s | **-45%** |
| ucode strings: 5000× `sprintf`/`split`/regex | 0.967 s | 0.863 s | -11% |
| ucode arrays/objects: push, `sort` 20k, 20k key writes | 2.467 s | 1.447 s | **-41%** |
| ucode JSON: 100× `sprintf('%J')` + `json()` of a 200-client document | 2.953 s | 2.343 s | -21% (-10% with only `libucode` swapped; `json-c` gives the rest) |
| AMR-NB encode, MR122, per 20 ms frame (1500 frames) | 2294 µs | 1107 µs | **-52%** |
| AMR-NB decode, per 20 ms frame | 468 µs | 228 µs | **-51%** |
| uhttpd static file, 500 GETs per round, server ticks (first 3 rounds) | `luci.js` 211/195/203 (mean 203); `index.html` 102/119/97 (mean 106) | `luci.js` 165/206/210 (mean 194); `index.html` 121/119/123 (mean 121) | superseded by the 10-round run in §10.1: no difference |

The AMR output is bit-identical (same checksum over 1500 encoded+decoded frames). One AMR call
(encode + decode every 20 ms) goes from 13.8% to 6.7% of one VPE. The AMR benchmark is a 50-line C
program linked against `libopencore-amrnb` (`Encoder_Interface_Encode`/`Decoder_Interface_Decode` on
synthetic speech-like PCM); the ucode one is a script with the four cases above.

**Not measured:** Asterisk transcoding (G.711 ↔ slin): the FXS line is in use, so Asterisk was not
touched. LuCI page rendering: the first attempt (a private uhttpd without the real `-u /ubus -r`
options) hung, cause not established; with the real options (`uh.sh luci`) it works, see §10.1.
**rpcd cannot be tested from `/tmp`:**
a second rpcd started without `RPC_HANGUP` calls `rpc_uci_purge_savedirs()` and would wipe the real
rpcd's unsaved LuCI changes. It stays in the list; only an image boot tests it (`accel-batch.md`).
`asterisk-codec-amr` carries the flag but has never been built (it is not enabled, see `ims-voice.md`).

**Size.** Per package, installed files (raw) and the package's own files squashed with the image's
options (xz, 256 KiB blocks):

| Package (all subpackages) | Raw MIPS16 → MIPS32 | squashfs-xz |
|---|---|---|
| asterisk (10 subpackages in the image) | 3.87 → 4.86 MB (+25%) | +45.2 KB |
| ucode (+ 10 modules) | 570 → 705 KB (+24%) | +12.0 KB |
| opencore-amr (amrnb + amrwb) | 186 → 227 KB (+22%) | +2.7 KB |
| libubox | 78 → 103 KB (+31%) | +1.5 KB |
| json-c | 50 → 66 KB (+33%) | +1.2 KB |
| rpcd | 102 → 122 KB (+20%) | +1.2 KB |
| zlib-ng | 83 → 107 KB (+30%) | +1.2 KB |
| ubus | 59 → 67 KB (+14%) | +1.0 KB |
| uhttpd | 93 → 110 KB (+18%) | +0.7 KB |

MIPS32 code compresses much better than MIPS16, so the flash cost is small. The whole-image check:
the last image's `root.squashfs` (owner config, Asterisk built in) unpacked, the MIPS32 files swapped in
(143 files) and re-squashed: **11,754,126 → 11,822,006 bytes (+66 KB)**, raw +1.23 MB. The sysupgrade
image is 15.4 MB in a 27 MiB UBI slot, so it fits with ample room. When Asterisk is installed as apks
into the overlay instead (the test diffconfig has it `=m`), Asterisk's 10 subpackages plus
`asterisk-chan-en75xx` grow from 1,632,539 to 1,808,010 bytes (+175 KB, gzip apks), against ~7.5 MB free
in the overlay. (An earlier version said 232 KB: that was the total over all 42 rebuilt apks, most of
which go into squashfs.) There is no MIPS16 apk of opencore-amr to compare. RAM: the larger text is
shared and paged from squashfs; not measured.

Build note: the shared `.config` now carries the `CONFIG_PKG_NO_MIPS16` line and `libopencore-amrnb/wb=m`
(both already in the tracked diffconfig), and `bin/packages` holds the MIPS32 apks of these packages.

### 10.1 Pre-flash run: uhttpd, ubus, zlib (2026-12-01, last chance against the MIPS16 image)

Run on r38665+16 (one boot, boot_id unchanged across all runs, 17:49-18:10 UTC), box lock held for each
run, other agents' tests between runs. **MIPS16** = the installed binaries and libraries; their md5s
match the saved pre-switch MIPS16 build trees, so both sides are the same source versions and differ
only in `-mips16`. **MIPS32** = the accel-batch (r38665+31) `build_dir` files, `stage.sh` → `/tmp/m16b`,
`LD_LIBRARY_PATH`. Every run interleaves the two builds and alternates the order each round. Scripts:
`tools/test/mips16-bench/` (`uh.sh`, `ubus.sh`, `zlib.sh` + `zbench.c`). Spread is the sample
standard deviation over rounds.

**uhttpd, static files** (`uh.sh static 10`: two private instances on 127.0.0.1:18016/18032, 500
sequential HTTP/1.0 GETs per path per round; server CPU in 10 ms ticks; n = 10 rounds):

| Path | MIPS16 ticks, mean ± sd (min-max) | MIPS32 ticks | Paired difference (MIPS32 − MIPS16) |
|---|---|---|---|
| `luci.js` (29.6 KB) | 185.5 ± 13.8 (171-204) | 186.4 ± 9.8 (174-202) | +0.9 ± 18.1, t = 0.16: **none** (+0.5%) |
| `index.html` (857 B) | 114.0 ± 8.4 (101-126) | 111.7 ± 10.1 (100-125) | −2.3 ± 11.2, t = −0.65: **none** (−2%) |

Over the whole run the two servers used utime 414 vs 412 ticks and stime 2595 vs 2579: 86% of the
server's CPU is kernel time (accept, sendfile, close), and the user part did not change. Client wall
time was the same as well (2522 vs 2531 ms per 500 × `luci.js`). **Settled: MIPS32 gives no measurable
gain for static serving.**

**uhttpd + LuCI** (`N=5 uh.sh luci 4`: the real instance's options, `-r -u /ubus`, the
`uhttpd-mod-ucode` handler; 5 GETs of `/cgi-bin/luci/` per round, which is the rendered login page,
8,185 B, served with status 403 as LuCI does for the sysauth page; server ticks including the reaped
request children; n = 4 rounds):

| | MIPS16 | MIPS32 | Change |
|---|---|---|---|
| Server CPU per 5 pages | 53.0 ± 0.8 ticks (52-54) | 44.8 ± 0.5 ticks (44-45) | **−15.6%** (106 → 90 ms per page) |
| Client wall time per 5 pages | 549 ms | 463 ms | −16% |

The earlier hang did not occur; both instances served every request and exited cleanly. On the MIPS32
side uhttpd, `uhttpd_ucode.so`, `uhttpd_ubus.so`, libucode, json-c, libubox and libubus were all
MIPS32 together, so this row cannot say how much is uhttpd's own code. The static run says very
little of it is. The ucode modules LuCI loads (`fs`, `uci`, `ubus`, ...) came from `/usr/lib/ucode`
(MIPS16), and the ubus calls went to the real MIPS16 ubusd and rpcd, so the image should do somewhat
better.

**ubus path** (`ubus.sh 5 2000`: a private ubusd on `/tmp/m16b/ubus-NN.sock`, a ucode echo server and a
ucode client; 2000 calls with a 20-entry, ~2 KB document per round; CPU ms from `/proc/<pid>/stat`
(server, ubusd) and `time -p` (client); 2000/2000 good replies in every round; the MIPS32 server and
ubusd were checked to map only the `/tmp/m16b/m32` libraries; n = 5 rounds):

| Process (what it exercises) | MIPS16 ms, mean ± sd (min-max) | MIPS32 ms | Change |
|---|---|---|---|
| client: ucode + `ubus.so` + libubus + blobmsg_json + json-c, builds the document and decodes the reply | 3410 ± 49 (3350-3469) | 2802 ± 24 (2770-2830) | **−17.8%** |
| ubusd (libubox, blob routing, socket I/O) | 772 ± 78 (690-860) | 766 ± 40 (710-810) | −0.8%: **none** |
| echo server: ucode + uloop, blob ↔ ucode both ways | 2994 ± 57 (2910-3070) | 2910 ± 39 (2870-2960) | −2.8% |
| all three | 7176 ± 129 (7090-7399) | 6478 ± 36 (6450-6540) | **−9.7%** |

ubusd itself does not gain: its work is mostly syscalls. The gain is in the processes that turn blobs
into script values and back (libucode, json-c, libubus/blobmsg). The ubus and libubox source packages
cannot be separated from that in this test; ubusd is part of the ubus package.

**zlib-ng** (`zlib.sh 5`: one `zbench` binary, `compress2()`/`uncompress()` CPU time only,
`CLOCK_PROCESS_CPUTIME_ID`; inputs `luci.js` and the installed `libucode.so` (166 KB ELF); compressed
streams byte-identical between builds, every round trip ok; n = 5 rounds; seconds):

| Case | MIPS16 compress | MIPS32 compress | Change | MIPS16 decompress | MIPS32 decompress | Change |
|---|---|---|---|---|---|---|
| `luci.js`, level 6, 100× | 1.450 ± 0.010 | 0.922 ± 0.005 | **−36%** | 0.285 ± 0.001 | 0.154 ± 0.001 | **−46%** |
| `luci.js`, level 1, 200× | 1.812 ± 0.040 | 1.168 ± 0.012 | **−36%** | 0.613 ± 0.009 | 0.329 ± 0.003 | **−46%** |
| ELF, level 6, 20× | 2.365 ± 0.017 | 1.456 ± 0.021 | **−38%** | 0.372 ± 0.001 | 0.203 ± 0.002 | **−45%** |
| ELF, level 1, 40× | 3.258 ± 0.016 | 1.967 ± 0.004 | **−40%** | 0.781 ± 0.007 | 0.421 ± 0.002 | **−46%** |

In throughput: inflate 8.4-10.4 → 15.7-19.4 MB/s, deflate level 6 1.4-2.1 → 2.3-3.2 MB/s. Users of
libz on the running box: nlbwmon, collectd and asterisk (from `/proc/*/maps`), plus apk when it
installs packages.

### 10.2 Keep or revert, per package in `CONFIG_PKG_NO_MIPS16`

The list is in `configs/g2425g-test.diffconfig`. Flash cost is from the size table above (squashfs-xz,
the package's own files).

| Source package | Measured gain | Flash cost | Decision |
|---|---|---|---|
| ucode | VM −45%, arrays −41%, JSON −21%; LuCI page −16% together with the RPC libraries | +12.0 KB | **keep MIPS32** |
| json-c | about half the JSON −21% (§10); part of the ubus client −18% | +1.2 KB | **keep** |
| libubox | part of the ubus client −18% (blobmsg ↔ JSON, blob code); ubusd does not gain | +1.5 KB | **keep** |
| ubus | libubus is part of the client −18%; ubusd itself −0.8% (no gain) | +1.0 KB | **keep**: the cost is 1 KB, and ubusd cannot be split from libubus in this list (one source package) |
| zlib | compress −36% to −40%, decompress −45% to −46% | +1.2 KB | **keep** |
| uhttpd | static serving: none (±2%, 86% kernel time); the LuCI −16% cannot be attributed to uhttpd's own code | +0.7 KB (raw +17 KB) | **keep, neutral**: no measured gain, but reverting saves 0.7 KB of flash and would need a rebuild of an image that is ready to flash. `uhttpd_ucode.so`, on every LuCI request, is in the same source package |
| rpcd | **not measured** (a second rpcd purges the real one's UCI savedirs) | +1.2 KB | **unchanged** (MIPS32); test it in the image (`accel-batch.md` §3 step 3) |
| asterisk | not measured here (transcoding untested; the AMR gain is in `opencore-amr`, a separate package) | +45.2 KB | **unchanged** |

**No package goes back to MIPS16, so the diffconfig is unchanged and no rebuild is needed for this:**
the accel-batch image (r38665+31) can be flashed as built. Not measured: RAM (larger text of
the long-running processes: uhttpd, ubusd, rpcd, asterisk); compare MemAvailable in the soak
(`accel-batch.md` §3 step 7).

### 10.3 Second batch (2026-12-02): web UI, firewall, scripts, DNS, SIP, graphs, fetches

Run on the accel-batch image (flashed 2026-12-02; `/etc/openwrt_release` says r38665+31), one boot,
box lock held per script, about 20 minutes in all. On this image the first batch (`asterisk ucode uhttpd rpcd ubus
libubox json-c zlib`) is already MIPS32, so it is the baseline on both sides. **MIPS16** = the
candidates' build trees from before the change (the box's 64 ELF files of these packages and the
image's root squashfs match them byte for byte); **MIPS32** = the same sources rebuilt with the
package added to `CONFIG_PKG_NO_MIPS16` (passed on the make command line, the shared `.config`
untouched; e_flags checked: 0x7400xxxx vs 0x7000xxxx on every file). Both builds were run from
`/tmp/m16b` with `LD_LIBRARY_PATH` or private binaries, interleaved, order alternating each round,
n = 6 rounds, nice 5. CPU = user+sys from `wait4()` rusage (`cpurun`, µs) for commands, or the
server process's ticks (10 ms) for daemons. ± is the sample sd over rounds; "paired" is the mean
± sd of the per-round difference (MIPS32 − MIPS16). Scripts: `tools/test/mips16-bench/` (`b2-*.sh`).
Before and after every script, the live services' PIDs (procd, ubusd, logd, rpcd, netifd, uhttpd,
dnsmasq, hostapd, wpa_supplicant, asterisk, nlbwmon, collectd) were the same; nothing was left in
`/tmp`, and no ruleset was applied.

| Workload (what is swapped) | MIPS16 | MIPS32 | Paired | Change |
|---|---|---|---|---|
| **pjsip**: SIP INVITE (20 headers, IMS-style) + SDP parse and print, 2000× (`pjbench`: libpjsip, libpjmedia, libpjlib-util, libpj; no endpoint I/O) | 525.0 ± 2.1 ms | 407.0 ± 4.1 ms | −118.0 ± 4.5 | **−22.5%** (262 → 204 µs per message) |
| **rrdtool graph** ×10, 600×150 PNG of the live collectd load/memory RRDs (rrdtool + librrd, as luci-app-statistics draws every chart) | 1731.7 ± 5.7 ms | 1240.1 ± 5.1 ms | −491.6 ± 3.7 | **−28.4%** |
| rrdtool: create + 2000 updates + 20 fetches on a temp RRD | 1181.6 ± 2.6 ms | 1160.1 ± 0.9 ms | −21.5 ± 2.4 | −1.8% |
| **digest**: ucode (MIPS32, installed) + `digest.so` 2000× md5 + 2000× sha256 of 1 KB (libmd is linked statically into ucode-mod-digest) | 644.1 ± 2.3 ms | 302.2 ± 1.0 ms | −341.9 ± 3.0 | **−53.1%** |
| **uci show** ×30, whole `/etc/config` (uci CLI + libuci) | 816.4 ± 2.2 ms | 755.1 ± 1.9 ms | −61.2 ± 3.4 | **−7.5%** |
| uci show ×30, MIPS16 CLI, only libuci swapped | 816.2 ± 4.9 ms | 762.0 ± 2.9 ms | −54.2 ± 6.7 | −6.6% |
| nft -c -f <`fw4 print`, 181 lines> ×10 (check only; all of nft, libnftables, libnftnl, libmnl) | 480.5 ± 1.2 ms | 449.5 ± 0.9 ms | −31.1 ± 1.6 | −6.5% |
| the same, only nft + libnftables swapped | 482.5 ± 0.9 ms | 451.0 ± 4.1 ms | −31.5 ± 3.6 | −6.5% |
| the same, only libnftnl + libmnl swapped | 482.0 ± 0.7 ms | 483.1 ± 2.5 ms | +1.1 ± 2.8 | **none** |
| busybox: `sh shloop.sh 8` (config parsing with sed/awk/grep/cut, ash builtins, subshells; every applet linked to the busybox under test) | 6956.1 ± 24.8 ms | 6889.4 ± 18.4 ms | −66.7 ± 31.6 | −1.0% |
| dnsmasq: private instance on 127.0.0.1, 1200 queries/round (3 forwarded to a TTL-0 stub, 1 local `--address`), server CPU | 611.7 ± 53.1 ms | 586.7 ± 30.1 ms | −25.0 ± 36.2 | −4% (within noise) |
| LuCI login page `/cgi-bin/luci/` ×10 (lucihttp.so + liblucihttp, html.so, luci/core.so, libuci; uhttpd, ucode MIPS32 on both) | 1191.7 ± 11.7 ms | 1183.3 ± 10.3 ms | −8.3 ± 19.4 | −0.7%: none |
| LuCI `admin/status/overview` ×10, authenticated (200, 11.8 KB) | 1066.7 ± 8.2 ms | 1065.0 ± 8.4 ms | −1.7 ± 11.7 | −0.2%: none |
| LuCI `admin/translations/en` ×10 (catalog via luci/core.so) | 615.0 ± 8.4 ms | 610.0 ± 0.0 ms | −5.0 ± 8.4 | −0.8%: none |
| rpcd-mod-luci `luci.so` in a plugin host on a private ubusd: getNetworkDevices + getBoardJSON + getWirelessDevices ×150 | 2686.7 ± 23.4 ms | 2661.7 ± 9.8 ms | −25.0 ± 24.3 | −0.9%: none |
| libustream-ssl: private HTTPS uhttpd, 30 fresh TLS connections + luci.js per round, server CPU (mbedtls MIPS32 on both) | 1681.7 ± 97.7 ms | 1741.7 ± 113.0 ms | +60 ± 145 | none |
| jsonfilter ×40 over `network.interface dump` + board JSON | 475.3 ± 1.3 ms | 474.6 ± 3.9 ms | −0.6 ± 4.3 | none |
| nlbw -c json ×20 (client side of the nlbwmon binary, against the live daemon) | 169.9 ± 0.7 ms | 168.3 ± 1.4 ms | −1.6 ± 1.6 | −0.9%: none |
| curl ×50 of luci.js from 127.0.0.1:80 (curl, libcurl, libnghttp2) | 864.4 ± 12.8 ms | 867.3 ± 14.9 ms | +3.0 ± 25.6 | none |
| libiwinfo: 15 calls × 2 phys ×100 (`iwbench`; nl80211 queries) | 3520.7 ± 19.9 ms | 3533.8 ± 15.8 ms | +13.2 ± 21.7 | none |

Why the large gains are where they are: rrdtool's graph path is floating-point and pixel loops in
librrd (soft-float, so MIPS16 pays for every libgcc call and spill); the digest and pjsip parsers are
tight byte loops. Everything else spends its time in syscalls, the kernel (nl80211, sockets, TLS
handshakes in MIPS32 mbedtls) or in libucode/libc, which are already MIPS32: the LuCI pages are
dominated by the ucode VM, so the small C modules under it do not show.

**Not measured, decided by analogy** (no safe private instance):
- **procd / init**: PID 1; a second instance cannot run. **netifd**, **odhcpd**: a second instance
  would fight the live one for the same netlink objects and sockets (odhcpd is not running on this
  box: IPv4-only LAN). **logd**: its syslog socket is fixed at `/dev/log`, which it unlinks on start
  (would cut off the live logd). **wpad/hostapd**: owns the radios through nl80211.
- CPU share since boot of the live daemons (1 h 18 min uptime, ticks/uptime): netifd 0.19%,
  procd 0.10%, logd 0.05%, hostapd 0.04%, wpa_supplicant 0.04%, dnsmasq 0.03% of one CPU (for
  comparison: rpcd 1.2%, asterisk 1.6%, uhttpd 0.2-0.7%). None is visible, so none goes MIPS32 now;
  an image A/B (§10.2's soak) can revisit netifd/procd if their share grows (e.g. on link flaps).

**Flash cost.** Per source package, the image's subpackages, the package's own files squashed with
the image options (`size.sh` method), and the whole-image check: the r38665+31 root squashfs unpacked,
the MIPS32 files of the kept packages swapped in (33 files) and re-squashed:

| Source package (subpackages in the image) | Raw MIPS16 → MIPS32 | squashfs-xz, own files | Whole image, this package alone |
|---|---|---|---|
| pjproject (libpj, -lib-util, -media, -nath, -sip, -sip-simple, -sip-ua, -sua, -sua2) | 1.80 → 2.21 MB (+23%) | −4.1 KB | −3.5 KB |
| rrdtool1 (librrd1, rrdtool1) | 552 → 622 KB (+13%) | −0.0 KB | +0.0 KB |
| libmd (in ucode-mod-digest) | 33 → 37 KB (+12%) | −1.3 KB | −1.2 KB |
| uci (libuci, uci) | 46 → 58 KB (+27%) | +1.4 KB | +1.2 KB |
| *rejected:* nftables-json | 744 → 879 KB (+18%) | +10.1 KB | +10.2 KB |
| *rejected:* libnftnl + libmnl | 152 → 206 KB | −0.3 KB | −0.8 KB |
| *rejected, for the record:* busybox +14.2 KB, curl+libcurl +9.3 KB, hostapd/wpad +4.8 KB, dnsmasq +3.5 KB, netifd +2.9 KB, ubox +2.0 KB, nghttp2 +1.9 KB, libiwinfo +1.4 KB, odhcpd +1.3 KB, nlbwmon +1.2 KB, procd +0.9 KB, jsonfilter +0.8 KB, rpcd-mod-luci +0.8 KB, luci-base +0.7 KB, lucihttp +0.6 KB, ucode-mod-html +0.2 KB, luci-mod-status +0.1 KB, ustream-ssl +0.1 KB (own files) | | | |

**Kept set together: root squashfs 11,881,646 → 11,878,242 bytes (−3.4 KB)**, raw +492 KB. The
negative deltas are real and repeatable: MIPS32 code compresses better than MIPS16 under xz (as in
§10's size table), enough that some libraries come out smaller in flash than before.

**Decision** (keep if ≥ ~10% on its workload, or tiny and on a hot path):

| Source package | Gain | Flash | Decision |
|---|---|---|---|
| pjproject | SIP parse/print −22.5% (Asterisk's res_pjsip runs it for every SIP message; the IMS bridge will add REGISTER/SUBSCRIBE refreshes) | −3.5 KB | **MIPS32** |
| rrdtool1 | graph −28% (every luci-app-statistics chart; collectd's rrdtool plugin links librrd too); update −1.8% | ±0 | **MIPS32** |
| libmd | digest −53% (cortex-clientid's md5, any ucode digest user) | −1.2 KB | **MIPS32** (the flag on `libmd`, not ucode, since it is linked statically into `digest.so`) |
| uci | −7.5% on `uci show` (−6.6% libuci alone); every init script, uci-defaults, LuCI/rpcd UCI call, ucode's uci.so | +1.2 KB | **MIPS32**: under 10%, but tiny and on the hottest config path |
| nftables | −6.5% on a ruleset check (all in libnftables) | +10.2 KB | **MIPS16**: under the bar, the biggest cost, and only on firewall reloads |
| libnftnl, libmnl | none | ±0 | MIPS16 |
| busybox, dnsmasq, lucihttp, luci-base, rpcd-mod-luci, ucode-mod-html, ustream-ssl, jsonfilter, nlbwmon, luci-mod-status, curl, nghttp2, libiwinfo | none measurable (≤ ±1%, dnsmasq −4% within noise) | +0.1 to +14 KB | MIPS16 |
| procd, ubox (logd), netifd, odhcpd, hostapd | not measurable from `/tmp`; ≤ 0.2% CPU each | | MIPS16; revisit in an image A/B |

`CONFIG_PKG_NO_MIPS16` is now `"asterisk ucode uhttpd rpcd ubus libubox json-c zlib libmd uci
rrdtool1 pjproject"`. No package needed a fix to build without MIPS16. Rebuilding with the new list
re-prepares those four packages (the prepare stamp changes); `build_dir` currently holds them as
MIPS32 and every rejected candidate back as MIPS16 (byte-identical to the box).
