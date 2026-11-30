# Kernel upstream status: EcoNet EN751221 / EN7528 (for the Nokia G-2425G port)

Research date: 2026-12-01. Author: kernel-upstream research step (automated session).
Target SoC: EcoNet **EN7528** (little-endian MIPS 1004Kc, 2 cores / 4 VPEs, MIPS GIC + CM/CPC).

Legend: **[V]** = verified here from git trees or archives (commands and repos listed in "Method").
**[I]** = inferred, not proven.

---

## TL;DR

1. **Mainline cannot boot an EN7528 today.** **[V]** In v7.4-rc5, `arch/mips/econet` only knows `SOC_ECONET_EN751221`.
   `ECONET` is big-endian only (no `SYS_SUPPORTS_LITTLE_ENDIAN`), and there's no GIC/CPS SMP or LE UART base.
   OpenWrt's `100-econet-add-en7528-soc.patch` adds all of this. Nobody has posted it to linux-mips: no hits in the
   linux-mips archive since 2025-09 or in LKML subject indexes for Dec 2025 to Nov 2026.
2. **Most EN7528 peripheral drivers are already in mainline**, almost all of them through **v7.3** or **v7.4-rc1** **[V]**:
   - PCIe controller (v7.3) and PCIe PHY (v7.2)
   - MT7530 DSA switch (v7.3; also in 6.18.53 stable)
   - built-in GbE PHYs (v7.3)
   - pinctrl (v7.4-rc1)
   - Airoha 8250 UART driver (v7.4-rc1; it still needs an `ECONET` Kconfig dependency)
   - SNFI SPI-NAND driver (needs only a Kconfig dependency)
   - clk/reset (EN751221 in v7.1; EN7528 uses the `airoha,en7523-scu` path)
   - mt7603 0x7592 EEPROM ID (v7.3)
3. **Still out of tree or on-list**:
   - EN7528 SoC/SMP: not posted.
   - EN7528 timer: on-list **v12**, 2026-11-17, not yet in linux-next.
   - Ethernet (QDMA/GDM) driver: on-list v1, 2026-09-09, changes requested, no v2 seen. OpenWrt builds it as an out-of-tree package.
   - USB PHY: on-list v1, 2026-05-18; Rob Herring asked for changes and no v2 has been seen.
   - xHCI LTSSM quirk, the Kconfig `|| ECONET` enables for SNFI/UART/GPIO/xHCI, and the EcoNet BMT: OpenWrt-only, not posted.
   - GPON/xPON: no upstream work at all. OpenWrt PR #24577 is out-of-tree and still open.
4. **linux-next (next-20261127) has no EcoNet commits queued** beyond what is in v7.4-rc5. **[V]**
5. **Recommendation:** build the port on **OpenWrt main's econet target, kernel 6.18 LTS**. That is 6.18.64 in-tree today (corrected 2026-12-01, was "6.18.56"); 6.18.66 is the current LTS, and PR #26893 bumps to 6.18.65.
   Keep a separate "mainline-tracking" branch on **v7.4** (final release expected mid/late Dec 2026 **[I]**) carrying about 12 forward-ported patches, for upstreaming and testing.
   Do not try to build full OpenWrt on 7.x yet: OpenWrt main only has `generic/*-6.18`. **[V]**

---

## 1. Kernel landscape on 2026-12-01 [V]

From `https://www.kernel.org/releases.json` and the tag dates in torvalds/linux:

| Tag | Date |
|---|---|
| v6.16 | 2025-07-27 (first EcoNet support) |
| v6.18 | 2025-11-30 (LTS; OpenWrt main uses this) |
| v6.19 | 2026-02-08 |
| v7.0 | 2026-04-12 |
| v7.1 | 2026-06-14 |
| v7.2 | 2026-08-16 (EOL as of 7.2.15) |
| v7.3 | 2026-10-18 (stable 7.3.7 on 2026-11-30) |
| v7.4-rc1 / rc5 | 2026-11-01 / 2026-11-29 (mainline HEAD `fe6ff8d5d675`) |
| linux-next | next-20261127 / next-20261130 |
| longterm | 6.18.66, 6.12.120 (2026-11-30) |

OpenWrt main (HEAD `cbfbf7c3ccf7`, 2026-11-30): `target/linux/generic` contains only `backport-6.18`, `pending-6.18`, `hack-6.18`, `config-6.18`.
All targets use `KERNEL_PATCHVER:=6.18`, and there is no 7.x testing kernel yet.

---

## 2. Mainline EcoNet commits, by release [V]

Source: `git log -i --grep='econet\|en751221\|en7528\|en751627\|en7526'` on torvalds/linux, plus `git tag --contains`.

| Release | Commit | Author | Subject | Relevance to EN7528 |
|---|---|---|---|---|
| v6.16 | 9773c540441, 1902a59cf5f | Caleb James DeLisle | dt-bindings + irqchip: EcoNet EN751221 INTC | EN751221 only (EN7528 uses GIC) |
| v6.16 | 30fddbd5325, 3b4c33ac87d | Caleb James DeLisle | dt-bindings + clocksource: EcoNet Timer HPT driver | base for EN7528 timer |
| v6.16 | be8b4173719, 35fb26f94df, 0ec48870097, abc2d0bc2cb, 9e0dd98654a, faefb0a59c5 | Caleb James DeLisle | MIPS EcoNet platform, EN751221 DTS (SmartFiber XP8421-B), vendor prefixes, MAINTAINERS | platform base (BE only) |
| v6.16 | 79ee1d20e37 | Caleb James DeLisle | mips: econet: Fix incorrect Kconfig dependencies | |
| v6.18 | 09782e72eec | Aleksander Jan Bajkowski | mips: dts: econet: fix EN751221 core type | |
| v6.18 | d27b4e33c95 | Chen Ni | timer-econet-en751221: comma to semicolon | |
| v7.0 | a75a1dec037 | Ahmed Naseef | mtd: spinand: add Dosilicon DS35Q1GA/DS35M1GA | NAND chip used on EcoNet boards |
| v7.1 | 35af99f7482, d8b034525fd | Caleb James DeLisle | dt-bindings + clk: airoha: EcoNet EN751221 clock/reset in en7523-scu | clk driver now builds for `ECONET` |
| v7.1 | c7dd395d7b5 | Caleb James DeLisle | mips: dts: Add PCIe to EcoNet EN751221 | |
| v7.1 | 92427ab4378 | Ahmed Naseef | PCI: Prevent assignment to unsupported bridge windows | needed for EN7528 PCIe |
| v7.1 | 5c8009f3c18 | A. J. Bajkowski | crypto: inside-secure/eip93 selectable for ECONET | EIP93 crypto engine |
| v7.2 | 2cc066dbd3a, da1af492575 | Caleb James DeLisle (+ Ahmed Naseef) | dt-bindings + phy: **EcoNet PCIe PHY** for EN751221 and **EN7528** | **yes** |
| v7.2 | 843044971a5 | Caleb James DeLisle | dt-bindings: PCI: mediatek: EcoNet EN7528 | **yes** |
| v7.2 | 02bea6ff684, 2ee2a685ee8 | Caleb James DeLisle | irqchip/econet-en751221: MIPS 34Kc VEIC mode | EN751221 only |
| v7.3 | 2077ccb9baa | Caleb James DeLisle / Ahmed Naseef | **PCI: mediatek: Add support for EcoNet EN7528 SoC** | **yes** |
| v7.3 | 886f928a784, cf23fcc9437 | Ahmed Naseef | dt-bindings + **net: dsa: mt7530: add EN7528 support** | **yes** (LAN switch) |
| v7.3 | b6e2649fff1 | Ahmed Naseef | **net: phy: mediatek: add EcoNet EN7528 PHY support** | **yes** (LAN GPHYs) |
| v7.3 | bde5212360b | Ahmed Naseef | net: phy: mediatek: link/per-speed LED rules | LAN LEDs |
| v7.3 | d16447d7470 | Ahmed Naseef | **wifi: mt76: mt7603: add 0x7592 EEPROM chip ID** | **yes** (2.4 GHz radio) |
| v7.3 | 8ae6e79ee0c, 3b7711be026 | Caleb James DeLisle | EN751221 multi-VPE (34Kc) | EN751221 only |
| v7.3 | e261bfd3c04, fb5a08026a6, 09fbaddec89 | DeLisle / Julian Braha | EN751221 defconfig, Kconfig fixes | |
| v7.4-rc1 | 44993896813, ce80938ecae, 0619b18afa8 | Ahmed Naseef / Benjamin Larsson | **pinctrl: airoha: EN7528 pin controller** (+ GPIO IRQ limit) | **yes** |
| v7.4-rc1 | bce284b00ee, 92a8133c44d | Benjamin Larsson / Christian Marangi | **serial: 8250: Airoha UART/HSUART** (`airoha,en7523-uart`) | **yes** (driver; Kconfig still `ARCH_AIROHA` only) |
| v7.4-rc1 | 36790ef5780 | Wentao Liang | timer-econet-en751221: fix clock reference leak | |
| v7.4-rc1 | e5ed29f1560 | Daniel Golle | net: dsa: mt7530: port_change_conduit op | |

Also verified: OpenWrt's 6.18.53 bump (`411a8112d`) dropped `econet/patches-6.18/781-v7.3-net-dsa-mt7530-add-en7528-support.patch` as "upstreamed".
So the EN7528 DSA support was backported into **6.18.53 stable**. The same bump also dropped the `USB_XHCI_MTK` `ARCH_AIROHA` dependency patch.

### What mainline v7.4-rc5 still lacks for EN7528 [V]

Checked in the `tip/` checkout of v7.4-rc5:

- `arch/mips/econet/Kconfig`: only the `SOC_ECONET_EN751221` choice.
  `arch/mips/Kconfig` `config ECONET` selects `SYS_SUPPORTS_BIG_ENDIAN` only.
  There is no GIC/`SYS_SUPPORTS_MIPS_CPS`/`register_cps_smp_ops()`, and `UART_BASE` is hardcoded to the BE byte offset `0x1fbf0003`.
- `drivers/clocksource/timer-econet-en751221.c`: only `econet,en751221-timer` (percpu IRQ). The EN7528 needs one GIC IRQ per VPE.
- Kconfig gates on `ARCH_AIROHA` only:
  - `SPI_AIROHA_SNFI` (`depends on ARCH_AIROHA || COMPILE_TEST`)
  - `SERIAL_8250_AIROHA`
  - `GPIO_EN7523`
  - `USB_XHCI_MTK` (`(MIPS && SOC_MT7621) || ARCH_MEDIATEK || ARCH_AIROHA`)

  `PCIE_MEDIATEK`, `PHY_ECONET_PCIE`, `COMMON_CLK_EN7523`, `PINCTRL_AIROHA` and `MEDIATEK_GE_SOC_PHY` already accept `ECONET`.
- There's no USB PHY driver for `econet,en7528-usb-phy`, no `econet,en7528-xhci` quirk, and no `drivers/net/ethernet/econet`.
- `mtk_bmt` / EcoNet BMT: never upstream. It's an OpenWrt-generic hack (`files/drivers/mtd/nand/mtk_bmt*.c`) plus `econet/files/drivers/mtd/nand/en75_bmt.c` (1256 lines).

---

## 3. On-list / pending series (not in mainline, not in linux-next) [V unless noted]

Archive sources: the lore linux-mips public-inbox git (`https://lore.kernel.org/linux-mips/git/0.git`, cloned since 2025-09-01), the lists.infradead.org linux-mediatek pipermail, and the lkml.iu.edu weekly indexes.
lore.kernel.org's web UI was blocked by its bot check from this host, so links below use `lore.kernel.org/<list>/<msgid>/` where the Message-Id was read from the archive, and lkml.iu.edu otherwise.

| Series | Latest | Author | Date | Status | EN7528 relevance | Link |
|---|---|---|---|---|---|---|
| clocksource/timer-econet-en751221: Support irq number per timer (5 patches; adds `econet,en751627-timer` with one IRQ per VPE, "EN751627 / EN7528 (1004Kc)") | **v12** | Caleb James DeLisle | 2026-11-17 | Under review by Daniel Lezcano since v7 (2026-07-31); not in tip/linux-next as of next-20261127 | **High**: the upstream replacement for OpenWrt `101-…timer…` | https://lore.kernel.org/linux-mips/20261117095117.173316-1-cjd@cjdns.fr/ |
| net: econet: add EcoNet EN751221 ethernet driver (2 patches, ~6.4 kLOC, `drivers/net/ethernet/econet/`; cover letter says the same block is in EN7528 "with minor differences") | v1 | Caleb James DeLisle | 2026-09-09 | Jakub Kicinski asked to split it, build W=1-clean and pass kernel-doc (https://lkml.iu.edu/2609.1/12047.html). Andrew Lunn questioned `rgmii-rxid` in the binding. No v2 seen through 2026-11-30 | **High**: upstream form of the OpenWrt `econet-eth` package (github.com/cjdelisle/econet_eth @ `3ba0abe30cfa`) | https://lkml.iu.edu/2609.1/05772.html |
| Add support for EcoNet USB PHY (`phy-econet-usb.c`: `econet,en751221/en751627/en7528-usb-phy`; tested by Ahmed Naseef on EN7528 H660GM USB 2.0) | v1 | Caleb James DeLisle | 2026-05-18 | Rob Herring (2026-06-01) questioned a custom property. No v2 seen | **Medium**: would replace OpenWrt `914-phy-add-en7528-usb-phy-driver.patch` (a different driver, same compatible) | https://lore.kernel.org/linux-mips/20260518141343.401555-1-cjd@cjdns.fr/ |
| pinctrl: airoha: configure GPIO muxes explicitly and fix pad mappings (12 patches; 01/12 = "fix setting of GPIO direction") | v1 | Zhengping Zhang | 2026-11-10 | Fresh | **Medium**: 01/12 is OpenWrt `102-pinctrl-airoha-fix-setting-of-GPIO-direction.patch` (earlier posted 2026-03-12 by Daniel Schwierzeck as 1/4) | https://lkml.iu.edu/2611.1/06795.html |
| i2c: mt7621: enable for EcoNet devices (BE fix + Kconfig) | v1 | Caleb James DeLisle | 2026-11-19 | Fresh | **Low/Medium [I]**: possible I2C path to the BOSA (stock module `bosa_ux3320`) if EN7528 uses the same I2C IP; not verified | https://lkml.iu.edu/2611.2/13804.html |
| net: dsa: mt7530: support EcoNet EN751221 (7 patches, MCM passthrough + TRGMII) | v5 | Caleb James DeLisle | 2026-11-16 | Under netdev review | None (EN751221 only; EN7528 already merged in v7.3) | https://lkml.iu.edu/2611.2/02691.html |
| net: phy: mediatek: EcoNet FE SoC PHYs / EN751221 gbit SoC PHY | v2 | Caleb James DeLisle | 2026-08-26/27 | Not merged in v7.4-rc5 | None (EN751221) | https://lkml.iu.edu/2608.3/06843.html , https://lkml.iu.edu/2608.3/06191.html |
| irqchip/econet-en751221: Deliver odd interrupts without VEIC | v2 | Akshat Singh | 2026-11-24 | Fresh, with Caleb's Tested-by | None (EN751221 INTC; EN7528 uses GIC) | https://lore.kernel.org/linux-mips/20261124-en751221-intc-all-lines-v2-0-a33a520aac81@gmail.com/ |
| mips: econet: add EN751627 SoC Kconfig entry | v1 | kpursoty | 2026-04-15 | Not merged [V]; reportedly withdrawn (openwrt-devel thread, per a web-search summary, not read in full) [I] | Indirect: would share the 1004Kc SMP setup with EN7528 | https://lists.openwrt.org/pipermail/openwrt-devel/2026-April/044733.html |

Not posted anywhere I could find (linux-mips archive since 2025-09, LKML indexes Dec 2025 to Nov 2026, linux-mediatek/linux-mtd pipermail 2026):
- `mips: econet: add EN7528 SoC support` (LE, GIC, CPS SMP, LE UART base) by Ahmed Naseef.
- The Kconfig `|| ECONET` enables for SNFI, 8250_airoha, gpio-en7523 and xhci-mtk.
- The `econet,en7528-xhci` LTSSM quirk.
- The EcoNet BMT.

**Search coverage caveat:** linux-spi, linux-serial, linux-gpio, linux-usb and netdev were not searched in full, only through what is CC'd to LKML or linux-mediatek.

Related OpenWrt-side kernel work (GitHub PRs, open on 2026-12-01; read from the PR web pages):
- **#25441** "mips: DMA: post-DMA cache flush on 1004K/34K without IOCU" (EmreYavuzalp, 2026-09-27).
  It makes `cpu_needs_post_dma_flush()` treat `CPU_1004K`/`CPU_34K` like BMIPS5000. The author reports SMP panics in `inet_twsk_alloc` under Wi-Fi load on an EN7528 (TP-Link EX20v) that the patch fixes.
  It is unmerged, cjdelisle is skeptical, and it was not sent to linux-mips. **Relevant to us** because the G-2425G is 1004Kc SMP with PCIe Wi-Fi.
- **#26974** "econet: add missing CONFIG_MEDIATEK_GE_SOC_PHY option" (hauke, 2026-11-26).
- **#26893** "kernel: bump 6.18 to 6.18.65".
- **#24577** "econet: add EN7528 GPON (xPON) ONT support (econet-xpon driver, OMCI daemon, JCOW407 board)" (AKoo7, 2026-08-05). This is the only GPON path; out of tree, not upstreamable soon **[I]**.
- **#21275** [RFP] LZMA loader with SPI-NAND and BMT support for dual-image boot; **#22285** / **#23158** dual-boot rootfs selection.

---

## 4. OpenWrt `target/linux/econet/patches-6.18` mapped to upstream [V]

Each patch's Subject was matched against torvalds/linux up to v7.4-rc5 (`git log -F --grep`), and the first tag containing the match was taken.
OpenWrt's `0xx-vX.Y` prefixes are all correct.

Note: several 042/043/044 patch headers carry list or pinctrl-tree hashes rather than the final mainline hashes. For example, 044-* are "[PATCH v11 NN/37]" mails, 043-02 is `18d37511` vs mainline `27aa791db7e`, and 042-05 is `6eba2fbb` vs `f2596d9fa19`. Use the mainline hashes below when rebasing.

| OpenWrt patch(es) | Upstream | Mainline commit(s) | Action on a ≥7.4 kernel |
|---|---|---|---|
| 017, 018, 020 (clk en7523 reset; 020 duplicates 018) | v6.19 | 1c0608d860d, 94764350927 | drop |
| 029-05…13 (spi-airoha-snfi cleanups, dual/quad IO, 0xff fill) | v6.19 | 661856ca131 … 0743acf746a | drop |
| 030 (EN751221 PCIe DTS) | v7.1 | c7dd395d7b5 | drop |
| 031-01/02 (EN751221 clk/reset) | v7.1 | 35af99f7482, d8b034525fd | drop |
| 032 (PCI bridge windows) | v7.1 | 92427ab4378 | drop |
| 033-01/02 (EcoNet PCIe PHY) | v7.2 | 2cc066dbd3a, da1af492575 | drop |
| 034, 035, 036 (pcie-mediatek quirks, AN7583) | v6.19 | 04305367fab, 2d58bc77772, 09150ab1a7d | drop |
| 041 (pcie-mediatek EN7528) | v7.3 | 2077ccb9baa | drop |
| 042-05, 043-01/02 (pinctrl) | v6.19 / v7.2 | f2596d9fa19, 39b059c1889, 27aa791db7e | drop |
| 044-06…29 (Airoha pinctrl split, EN7523, AN7563, fixes) | v7.3 | bf76a61cf93 … 87b42c8b216 | drop |
| 045-01/02/03 (pinctrl EN7528) | v7.4-rc1 | 44993896813, ce80938ecae, 0619b18afa8 | drop on v7.4 |
| 046 (net phy EN7528) | v7.3 | b6e2649fff1 | drop |
| (removed earlier) 781 DSA mt7530 EN7528 | v7.3 and 6.18.53 stable | cf23fcc9437 | n/a |
| **100** econet: add EN7528 SoC (LE, GIC, CPS SMP) | **not posted** | none | **carry** (essential) |
| **101** timer: EN7528 per-VPE IRQs (`econet,en7528-timer`) | on-list as **v12** with a *different* compatible, `econet,en751627-timer` | none | carry, or replace with the v12 series plus a DTS compatible change (see §6) |
| 102 pinctrl: fix setting of GPIO direction | on-list (Zhang 12-patch series, 2026-11-10) | none | carry |
| 300 + 301 spi-en7523 (manual-mode SPI; EN751221 path) | not upstream | none | **not needed for EN7528** (`# CONFIG_SPI_AIROHA_EN7523 is not set` in `en7528/config-6.18`) |
| **303** `SPI_AIROHA_SNFI` depends on `ECONET` | not posted | none (driver in mainline since v6.10 **[I]**) | carry (1-line) |
| **310** `USB_XHCI_MTK` depends on `ECONET` (+ `DMA_NONCOHERENT` select) | not posted | none | carry |
| **320** `GPIO_EN7523` depends on `ECONET` | not posted | none | carry (en7528 config has `GPIO_EN7523` unset; GPIO comes from pinctrl-airoha) |
| 886 8250_en7523 (old Airoha UART driver) | superseded: mainline `8250_airoha.c` v7.4-rc1 (92a8133c44d) | 92a8133c44d | drop on v7.4; keep on 6.18 |
| **887** `SERIAL_8250_AIROHA` depends on `ECONET` | not posted | none | carry (1-line; applies to the mainline driver too) |
| **901 + 902** EcoNet BMT via OpenWrt `mtk_bmt` + `en75_bmt.c` | OpenWrt-only | none | carry together with OpenWrt generic `mtk_bmt` files |
| **914** EN7528 USB PHY (Ahmed's driver) | alternative on-list: Caleb's `phy-econet-usb` v1 | none | carry |
| **915** xhci-mtk EN7528 LTSSM quirk (`econet,en7528-xhci`) | not posted | none | carry |
| (package) `econet-eth` out-of-tree, cjdelisle/econet_eth `3ba0abe30cfa` (2026-07-21) | on-list v1 | none | carry as an external module |

On a v7.4 base the EN7528-relevant carry set is about 12 kernel patches:
100, 101 (or timer v12), 102, 303, 310, 320, 887, 901, 902, 914, 915, plus `en75_bmt.c`, OpenWrt's generic `mtk_bmt*`, and the econet-eth module. Compare that with roughly 50 patches on 6.18.

---

## 5. Airoha (EN7523 / EN7581 / AN758x) drivers reused by EcoNet [V]

| Function | Driver / compatible on EN7528 (OpenWrt `dts/en7528.dtsi`) | Shared with | Mainline state (v7.4-rc5) | Needed for EcoNet |
|---|---|---|---|---|
| SPI-NAND | `spi-airoha-snfi.c`, `airoha,en7581-snand` | EN7581/EN7523 | present; v6.19 cleanups merged | Kconfig `|| ECONET` (OpenWrt 303). Also BMT 901/902 (OpenWrt-only) |
| UART | `8250_airoha.c`, `airoha,en7523-uart` | EN7523/AN7581 | **new in v7.4-rc1** (92a8133c44d) | Kconfig `|| ECONET` (887). Early printk/zboot UART base needs LE offset (100) |
| PCIe controller | `pcie-mediatek.c`, `econet,en7528-pcie` | MediaTek gen2 / AN7583 | EN7528 in v7.3 | nothing |
| PCIe PHY | `phy-econet-pcie.c` (EcoNet-specific, not Airoha's `phy-airoha-pcie.c`) | EN751221 | v7.2 | nothing |
| Clocks/reset | `clk-en7523.c`, `airoha,en7523-scu` + `econet,en7528-chip-scu` syscon | EN7523 | present; EcoNet path v7.1 | needs `MFD_SYSCON` (OpenWrt c795dda61) **[V]** |
| Pinctrl/GPIO | `pinctrl/airoha/pinctrl-en7528.c`, `econet,en7528-pinctrl` | AN7581/AN7583/EN7523/AN7563 framework | v7.4-rc1 | GPIO direction fix (102, on-list) |
| Switch | `mt7530-mmio.c`, `econet,en7528-switch` | EN7581/AN7583/MT7988 | v7.3 (+ 6.18.53 stable) | nothing |
| LAN PHYs | `mtk-ge-soc.c` | MediaTek/Airoha SoC GPHY | v7.3 | nothing |
| xHCI | `xhci-mtk.c`, `econet,en7528-xhci` | MediaTek/Airoha | generic driver present | Kconfig (310) + LTSSM quirk (915) |
| Ethernet MAC/QDMA | `econet,en7528-eth` (out-of-tree `econet-eth`) | **not** `airoha_eth` (EN7581). The cover letter says "fairly similar to the MediaTek and Airoha drivers, but distinct enough that attempts to attach to those did not prove fruitful" | not upstream | econet-eth (on-list v1) |
| Crypto | `inside-secure/eip93` | MT7621/Airoha | ECONET-selectable since v7.1 | nothing |

Airoha-only work in linux-next (next-20261127), not relevant to EcoNet:
- AN7581 USB PHY, plus moving `phy-airoha-pcie` into a dedicated directory (Christian Marangi). Mind the path churn when rebasing.
- AN7581 PCM/ASoC, AN7589 MDIO/iomux (John Crispin).
- `clk: en7523: do not sleep in the EN7581 PCIe clock disable` (47ba4cdddaa). This touches the shared `clk-en7523.c`.

---

## 6. Recommendation

### 6.1 Production base: OpenWrt main econet target, Linux 6.18 LTS [V for facts, I for judgment]
- It's the only stack where EN7528 boots with SMP, timer, NAND+BMT, USB, PCIe Wi-Fi, DSA and Ethernet. DASAN H660GM-A and JioFiber JCOW407/414 are already supported.
- The community G-2425G-A RAM-boot work (bhvym-sudo) is built on it too. Its patches are board-only: DTS, image recipe, board.d and an mt76 EEPROM patch.
- 6.18 is LTS (6.18.66 on 2026-11-30). OpenWrt main is at 6.18.64 (corrected; 6.18.56 was the 2026-10-25 bump) with a bump PR to 6.18.65 open.
- Track OpenWrt main, rebase weekly, and keep our G-2425G DTS and image recipe as a small patch on top. Don't pin an older OpenWrt.

### 6.2 Patches to cherry-pick on top of OpenWrt main (6.18)
1. **None required for first RAM boot.** OpenWrt main already contains everything the H660GM-A/JioFiber boards use.
2. **Evaluate PR #25441** (1004K post-DMA flush) if we see SMP instability or slab corruption under Wi-Fi load.
   As a stopgap, test `maxcpus=1` versus full SMP. It's not upstream and it's disputed, so carry it locally only with evidence.
3. **PR #26974** (`CONFIG_MEDIATEK_GE_SOC_PHY` for econet) if our build hits the missing symbol.
4. **Optional/watch:**
   - Timer v12 (only when it lands in tip `timers/core`). It changes the EN7528 timer binding from `econet,en7528-timer` to `econet,en751627-timer`. Until OpenWrt switches, keep OpenWrt's 101 and DTS as-is.
   - Zhang's airoha pinctrl series: OpenWrt already carries its 01/12 as 102.
5. **For GPON later:** OpenWrt PR #24577 (econet-xpon + OMCI) is the only starting point. Kernel-side it is an out-of-tree module. Check whether it needs an I2C master for the BOSA; if so, the i2c-mt7621 EcoNet series and OpenWrt PR #26794 (EN751221 pinmux + I2C) are the closest upstream pieces **[I]**.

### 6.3 Mainline-tracking branch (for upstreaming, not for the product)
- Base: **v7.4** final (v7.4-rc5 today). All EN7528 peripheral drivers except Ethernet, USB PHY and timer are already in it.
- Carry: OpenWrt 100, 101, 102, 303, 310, 320, 887, 901+902 (+ `mtk_bmt` generic files + `en75_bmt.c`), 914, 915, plus the econet-eth module (or the on-list v1 driver).
- Drop: 886, 300/301 and all 0xx backports.
- Optionally replace 101 with the timer v12 series and switch the DTS timer compatible to `econet,en751627-timer`, which matches the v12 binding example's GIC IRQs 30/29/37/36. Those are the same IRQs as OpenWrt's `en7528.dtsi`.
- Realistic upstream gap to "EN7528 boots on vanilla mainline" **[I]**:
  - (a) post patch 100. This is a MIPS platform change and needs review by Thomas Bogendoerfer.
  - (b) land timer v12.
  - (c) send four one-line Kconfig enables (SNFI, UART, GPIO, xHCI).
  - (d) land a USB PHY driver plus the xHCI quirk.
  - (e) land econet-eth.
  - The BMT is the hard part. Mainline has no `mtk_bmt`, so a vanilla kernel can only safely use the NAND read-only or through a BMT-aware layer.
- Full OpenWrt userspace on 7.x would also need OpenWrt's generic `hack/pending` patches forward-ported. There's no `generic/*-7.x` in OpenWrt main yet, so don't do that ourselves.

---

## Method / reproducibility
- OpenWrt: `git clone --depth 1 --filter=blob:none --sparse https://github.com/openwrt/openwrt.git`, then deepened `--shallow-since=2025-01-01`. HEAD is `cbfbf7c3ccf713453f148cf1090d937d73a8d46a`.
  Path: `/tmp/claude-1000/-home-ankur-g2425g-openwrt-port/158c0daf-2220-44a1-af43-427318b5f5ea/scratchpad/kup-openwrt`.
- Mainline: `…/scratchpad/kup-linux/ml2.git`, from torvalds/linux `--shallow-since=2025-06-01` with tags v6.16…v7.4-rc5. Tree checkout of v7.4-rc5 is in `…/scratchpad/kup-linux/tip`.
  linux-next `master` (next-20261127) was fetched into `…/kup-linux/mainline.git` as `next/master`.
- lore linux-mips archive: `…/scratchpad/kup-lore/linux-mips.git` (since 2025-09-01, last message 2026-11-30).
- Mailing-list indexes: lists.infradead.org/pipermail/{linux-mediatek,linux-mtd} for 2026-01 to 2026-11, and lkml.iu.edu weekly indexes for 2512 to 2611, in `…/scratchpad/kup-lore/{pipermail,iu}`.
- No device data was sent anywhere. One read-only `dmesg` query to the Nokia returned nothing useful because the ring buffer had already been overwritten.
