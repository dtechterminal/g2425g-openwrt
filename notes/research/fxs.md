# FXS (analog phone port): hardware chain, open source, plan

Date: 2026-12-01. Desk research only. Nothing was written to the box; no
module, SPI, GPIO or register access. The only box access was read-only:
`/proc/interrupts`, `/proc/iomem`, `/proc/mtd` and dmesg.

Sources used:
- the stock rootfs (extracted read-only from `backups/mtd-2026-12-01/mtd3_rootfs.bin`);
- disassembly of `spi.ko`, `pcm1.ko`, `fxs3.ko`, `DSPCore.ko`, `lantiq/drv_dxs.ko`, `lantiq/drv_tapi.ko` and `/sbin/cvp_sip`, using the OpenWrt cross objdump;
- the public projects listed in §5.

Status tags:
- **[V]** means VERIFIED. The evidence (file, symbol or address) is cited, and it comes from this board's own stock binaries or scripts.
- **[I]** means INFERRED. It comes from another board, from public code, or from reasoning.
- **[O]** means OPEN.

## 1. Summary

- **Chip:** the SLIC/codec is one **MaxLinear (ex-Lantiq/Intel) PEF32001**, the "DUSLIC-xS", also sold as DXS101. It has one FXS channel and an on-chip DSP (DTMF, CID, tones, line test). Its DC/DC topology is **IBB12**. **[V]**
- **Control path:** the SLIC is **not on a normal SPI bus**. It is controlled through the EN7528 voice block's serial wrapper at **0x1fbd1000**, which runs in **"CSI" mode** (SYS SCU 0x94[3:0] = 5). The same PCM1 pins also carry the audio. **[V]** register usage, **[I]** pin sharing.
- **Audio path:** the EN7528 **PCM1** TDM engine at **0x1fbd0000** carries 16-bit linear audio at a 4.096 MHz DCL, with the SoC as clock master. **[V]**
- **Interrupt and reset:** the DXS has no interrupt line; stock polls it. Its reset is **GPIO2, active low**, the same pin as dying gasp. **[V]**
- **Software stack:** a public, GPL-licensed stack that targets exactly this hardware family already exists: [airoha_voip](https://github.com/Sirherobrine23/airoha_voip). It contains:
  - MaxLinear's dual GPL/BSD `drv_tapi_dxs` 1.0.0.0;
  - a PCM driver, a CSI/ISI `spi_controller` and a DXS bridge;
  - an Asterisk channel driver, `chan_en75xx`;
  - OpenWrt packages for `TARGET_econet`.

  That project reports the IBB12 variant **working on a sibling Nokia board** (G-1426G-C, AN7552 + PEF32001): the firmware boots, BBD calibration passes and `/dev/en75xx-fxs0` registers. Its `DXS_FW.bin` and `DXS_BBD_IBB12.bin` are **byte-identical** to ours.
- **The gap:** the only missing piece is an **EN7528 CSI quirk**, which is written here as a patch, plus board DTS and per-board PCM slot values.

## 2. Hardware chain (evidence)

### 2.1 SLIC identity
| Fact | Status | Evidence |
|---|---|---|
| PEF32001 ("DUSLIC XS"), 1 FXS | [V] | hcfg `POTS.0.SOLUTION PEF32001` (board-hardware.md §9). `drv_dxs.ko` modinfo `description=DUSLIC XS device driver`. `spi.ko` strings `Intel chip SLIC_CHIP_PEF32001_A1V1/A2V1 found!` |
| DC/DC topology IBB12 | [V] | `usr/exe/mtk_voice`: for PartNumber `3FE48300AC/BC/EC` it runs `insmod drv_dxs.ko major=93 dcdc_type="IBB12"`. Our unit is 3FE48300EC (hcfg 3FE48300ECAA). |
| Stock driver versions | [V] | drv_dxs 1.0.0.4 (`@(#)IFX DUSLIC XS device driver, version 1.0.0.4`, configure `--enable-chip-v1_4 --with-max-devices=2 --enable-dcdc-hw=CIBB12 --disable-proc`). TAPI `4.14.0.3` (`--enable-tapi4`). LL interface string `1.4.8.2`. IFXOS 1.5.19. All built for MTK SDK 4.0 / Linux 3.18.21. |

### 2.2 Control interface: CSI wrapper, not SPI
| Fact | Status | Evidence |
|---|---|---|
| drv_dxs forces CSI | [V] | `drv_dxs.ko` `dxs_init_spi` (.text 0x3a4): `slicInterfType = 3`, then `SPI_cfg(slicTypeLtq, slicFirstPhyId)` and `SPI_Reset(3)`. `dxs_spi_read` calls `spi.ko:SPI_bytes_read`. |
| `spi.ko` dispatch: Lantiq + interface 3 goes to `CSI_bytes_read/write`; other interfaces go to `New_SPI_bytes_*_lantiq` (0x1fbd4000) | [V] | `spi.ko` `SPI_bytes_read` 0x3f60…0x453c. Interface codes: 0 SPI, 1 ZSI, 2 ISI, 3 CSI, 4 wrapper-SPI. |
| Wrapper base 0x1fbd1000 + dev×0x2000 | [V] | `spi_wraper_cfgtime_cmd/write_cmd/write_data/read_data` (`spi.ko` 0x1e00–0x1fbc): `lui 0xbfbd; addiu 0x1000; sll devNum,13` |
| Wrapper registers | [V] | `+0x0` CFG: `(v & 0xe0ffffef) \| 0x0f000010`, written before each CSI transaction.<br>`+0x4` TXDATA.<br>`+0x8` STATUS: bit1 TX done, bit0 read start, bit2 RX ready. Acknowledged by **read/OR/write** (`lw; ori; sw`).<br>`+0xc` RXDATA.<br>`+0x10` enable: `SPI_cfg` does `\|= 0x19` (`spi.ko` 0x350). |
| CSI read framing | [V] | `CSI_bytes_read` (0x232c): CFG, then cmd byte, 10 µs, second byte, 10 µs, then N reads with 10 µs gaps. Read header `0xbe` (`lantiq_slic_verify_device`: `li a3,190`), write header `0x7e`. These match airoha_voip doc 09. |
| Interface-mode nibble | [V] | `SPI_Reset` (0x3f0): CSI and ZSI write SYS SCU `0x1fb00094[3:0] = 5`, ISI writes `0xf`, SPI writes `0`. |
| Wrapper reset pulse | [V] | `SPI_Reset`: SYS `0x1fb00834` bit 0 set, 5 ms, then clear. Bit 17 is pulsed the same way, except when the chip id is 0x8. In the upstream clk-en7523 reset map these bits are `EN7523_PCM1_ZSI_ISI_RST` (bank 1 = 0x834, bit 0) and `EN7523_PCM2_ZSI_ISI_RST` (bit 17). |
| Chip-SCU routing (chipScuReg table, entry 3 = `GET_HIR()==0xb` = EN7528) | [V] | `pcm1.ko` `.data` `chipScuReg`: entry 3 = `{0x15c, 0x130, 0x130, 0x12c, 0x11c, 0x120, 0xc00, 0x40000, 0x80000, 0x100000, 0xf0000, 0x104000, 0x10000, 0x1f4000}`. Entry 1 is identical. `spi.ko` `set_gpio_clocksrc(iface, dev=1)`: clears `0x15c` mask `0x1f4000`, then sets `0x80000` (ZSI) or `0x80000\|0x10000` (CSI). Both modes do `0x130 \|= 0xc00`. ISI clears `0xc00`. |
| Which pins | [I] | Bit 19 of chip SCU 0x15c is `GPIO_PCM1_MODE` in the upstream EN7528 pinctrl (patch 045-03, pcm1 = GPIO12–15). Bit 18 (`pcm_spi`, GPIO4–7) is **cleared** by `set_gpio_clocksrc`, and GPIO4–7 drive LEDs on this board. So CSI runs on the PCM1 pins. Per the task brief, stock live state had bit 19 set. |
| Not the NAND/NOR SPI controller | [V] | Nothing in the voice modules touches 0x1fa10000. The 0x1fbc0000 paths are for older chips (`SPI_bytes_read_lantiq`), and 0x1fbd4000 (`New_SPI_*`, `sf_manual_begin`) is a plain-SPI master in the voice block that CSI does not use. |

### 2.3 Reset and interrupt
| Fact | Status | Evidence |
|---|---|---|
| DXS reset = OEM logical GPIO 254, toggled `1, 0, 1` with 10 ms gaps after `insmod drv_dxs` | [V] | `usr/exe/mtk_voice` |
| Logical 254 = SoC GPIO2, active low; it is written 0 on reboot and on dying gasp, to hold the SLIC in reset | [V] | `usr/exe/voice_gpio_close.sh` (`# gpio enum 254 as SLIC_RST_GPIO … write 0 to close voice`), `dying_gasp.ko power_off_fun`, and board-hardware.md §4 (254 → GPIO2). |
| `spi.ko` does not drive a reset pad on this board | [V] | `CSI_reset_gpio` `.data` default = 2. `SPI_Reset(3)` skips the pad sequence when it is 2; pads are only used for 30 or 31. |
| `drv_dxs` `lantiq_slic_reset` uses logical 88 | [V] | That pin is unmapped on G2425GA (board-hardware.md). `SLIC_reset` (GPIO15 by direct register access) has no caller, so it is dead code. |
| **No DXS IRQ; polling** | [V] | `cvp_sip` 0x73dc2c: `ioctl(/dev/dxs, FIO_DXS_BASICDEV_INIT 0x800c44c8, {dev=0, nIrqNum=-1, nCfIrqNum=0})`. `drv_dxs` `DXS_ChipAccessInit`: `nIrqNum < 0` selects polling mode. GPIO1 (`pcm_spi_int`) stays free, and it is an LED here. |

### 2.4 PCM (audio)
| Fact | Status | Evidence |
|---|---|---|
| PCM1 registers at 0x1fbd0000 | [V] | `pcm1.ko`: `regGetAll` reads 0x24 (ISR). `pcmSend`/`pollingEnable` use 0x2c/0x30 (TX/RX poll). `dmaEnable`/`rxDescSet` use 0x40. These match airoha_voip `en75xx_pcm_regs.h`. |
| PCM2 at 0x1fbd2000 | [I] | 0x2000 stride: `SPI_cfg` loops over 0xbfbd1010 and 0xbfbd3010. airoha_voip en7528-voice.dtsi agrees. |
| PCM block reset | [V] | `pcm1.ko softReset`: SYS 0x834 bit 11 pulse = `EN7523_PCM1_RST` in the upstream map. |
| PCM clock (free-running) | [V] | `pcm1.ko pcmCheckXponMode` on EN7528 when GPON is not in O5: chip SCU `0x12c = 8`, `0x130 = 0x00230c01`. `init_module` also programs 0x120 and 0x12c and polls 0x130 bit 0. |
| **PCM clock locks to GPON** | [V] | Same function, when `0x1fb00070 & 3` (xPON WAN) and the GPON MAC state `0x1fb640bc & 7 == 5` (O5): `0x12c = 6`, `0x130 = 0x00540d01`. It is checked every second. *GPON-agent note:* voice wants a hook on the ONU state. |
| PCM IRQ | [I] | Stock `request_threaded_irq(37)` uses vendor numbering. airoha_voip derives `GIC_SHARED 11` (vendor `PCM_INT=12`). The airoha PCM driver can poll without it. |
| Stock channel count | [V] | `fxs3.ko seperate=1 typeSep="ZSI" fxsNum=1 fxoNum=0 devNumSep=1 pcm1ChNum=1 pcm2ChNum=0` (mtk_voice, our part numbers) |
| DXS PCM interface config | [V] | `cvp_sip` 0x73d0cc, `IFX_TAPI_PCM_IF_CFG_SET` (0x802c716d): `nOpMode=0` (slave, auto-frequency), `nDCLFreq=4` (**4.096 MHz**), single clock, `nSlopeTX=0` (rising), `nSlopeRX=1` (falling), `nOffsetTX=7`, `nOffsetRX=1`, drive entire. |
| DXS channel slots | [V] | `cvp_sip` 0x73ded0, `IFX_TAPI_PCM_CFG_SET` (0x801c716e) per channel `ch`: `nTimeslotRX = 2ch+4`, `nTimeslotTX = 2ch+3`, highway 0, `nResolution = 2` (NB linear 16-bit). Channel 0 is RX 4 / TX 3. |
| SoC-side slot table | [O] | `pcm1.ko timeSlotCfgInit` packs channels contiguously from bit 0, with TX equal to RX. Where SoC bit 0 sits relative to FSYNC (bit delay, `pcmBitDelaySet`) is not decoded. airoha_voip defaults channel 0 to bit 32 with interface control `0xf5071306`. **Find the slot on the bench (§6).** |

### 2.5 Firmware and data files stock loads (all in squashfs `/lib/modules/lantiq/`)
| File | Size | SHA-256 | Loaded by | Use on this board |
|---|---|---|---|---|
| `DXS_FW.bin` | 16984 | `708f929d…dd882` | `cvp_sip` (`dxs_download_fw`) | PRAM patch, header `DXSF` v2.1.0. Identical to the Nokia G-240G-E copy. Optional: the DXS falls back to its ROM firmware. |
| `DXS_BBD_IBB12.bin` | 498 | `6d4573c8…3a2be2` | `cvp_sip` (`dxs_bbd_download_file`, chosen by hcfg `LANTIQ.DCDC`) | **Required.** Line/DC-DC coefficients (`!bbdDXS!` tag). Identical to airoha_voip `firmware/dxs/DXS_BBD_IBB12.bin`. |
| `DXS_BBD_IB12.bin`, `DXS_BBD_CIBB12.bin` | 498 each | `eddc5040…`, `fadb4573…` | other variants | not used here |
| `DXS_BBD_IB12_STD.bin` | – | – | referenced by `cvp_sip` | not present in the rootfs |

Location on flash: inside the stock LZMA squashfs (compression id 2) of slot A. That is OpenWrt `mtd2 "linux"`, HDR2 image, squashfs at +0x396211, `bytes_used` 0x174f474. The squashfs is compressed, so the files have no raw flash offset.

The OpenWrt 6.18 kernel cannot mount LZMA squashfs, and OpenWrt's `unsquashfs` is built without `LZMA_XZ_SUPPORT`. Use `fxs/tools/extract-dxs-firmware.sh` on the build host instead. It was tested on both `mtd3_rootfs.bin` and the full `mtd2_linux.bin` backup, and the hashes verify. An on-box alternative is a `squashfs-tools` build with `LZMA_XZ_SUPPORT=1` that reads `/dev/mtd2` once.

**Do not redistribute the blobs.** They are MaxLinear binaries. airoha_voip ships copies anyway, but its README itself warns about redistribution.

### 2.6 Stock userspace sequence (`cvp_sip`, `slic_km_us_ltq_init.c`)
STEP 0 open `/dev/dxs` → 1 `FIO_DXS_BASICDEV_INIT` (polling) → 1 get version → 2 download `DXS_FW.bin` → 3 get version → 4 `IFX_TAPI_DEV_START` (0x80047101, dev 0) → 5 `IFX_TAPI_PCM_IF_CFG_SET` → 6 capability check, BBD download (IBB12), per-channel `PCM_CFG_SET` plus `PCM_ACTIVATION_SET`, linefeed DISABLED then STANDBY, ring cadence init, event enable (hook, pulse, flash, GR909, capacitance, CID). The airoha_voip bridge (`en75xx_slic_dxs.c`) does the same sequence in the kernel.

## 3. Our DTS / kernel vs what is needed
- `en7528.dtsi` (our tree): no voice nodes. `spi@1fa10000` is the SNFI/NAND controller and is unrelated. `scu` (`airoha,en7523-scu`) provides resets with the EN7523 IDs above. It is **not a syscon**, so the CSI node maps SYS SCU through a second `reg` ("sys") instead of `airoha,scu`. `chip_scu` is a syscon.
- Upstream EN7528 pinctrl has groups `pcm1`, `pcm2`, `pcm_spi`, `pcm_spi_int`, `pcm_spi_rst` and `pcm_spi_cs1..7` (patch 045-03).
- Live box: no voice driver; `/proc/iomem` shows nothing at 0x1fbd0000. GIC hwirq = GIC_SHARED + 7 in `/proc/interrupts` (UART shows "GIC 9" for `GIC_SHARED 2`).
- Kernel 6.18 has **no** upstream driver for the PCM engine, the CSI wrapper, TAPI or DXS. All of them come from out-of-tree airoha_voip.

## 4. Prototype written (first FXS session)
Since packaging (§8), the canonical copies are `packages/en75xx-voip/patches/001-…` (the `fxs/patches` file is a symlink to it) and `openwrt/target/linux/econet/dts/en7528_nokia_g-2425g-fxs.dtsi` (`fxs/dts` holds an identical copy).
- `fxs/patches/0001-en75xx-isi-spi-add-EN7528-CSI-for-Nokia-G-2425G.patch`: adds `econet,en7528-csi-spi` to airoha_voip `src/en75xx_isi_spi.c`. Settings: CSI, read/OR/write ACK, EN7528 PCM clock start, chipScuReg entry-3 routing (`0x15c` mask `0x1f4000` set `0x80000`, and `0x130 \|= 0xc00`), and mode nibble 5.
  - It deliberately does **not** set `0x10000`, which would turn GPIO2 into the PCM reset pad.
  - Syntax-checked with the OpenWrt MIPS gcc 15.3 against the 6.18.66 headers: clean. `en75xx_pcm.c`, `en75xx_zsi.c` and `vendor/oslec/echo.c` also pass.
- `fxs/dts/en7528_nokia_g-2425g-fxs.dtsi`: disabled `pcm0`, `csi0` + `dxs0` and `dxs_fxs` nodes, with the stock PCM interface values (4.096 MHz, edges 0/1, offsets 7/1), IBB12, and `reset-gpios` commented out.
  - Compiles with dtc when included at the end of `en7528_nokia_g-2425g.dts` and adds no warnings. The only warning is the existing switch one.
- `fxs/tools/extract-dxs-firmware.sh`: host-side extraction plus hash check (see §2.5).

## 5. Open-source survey
| Source | What | License | Kernel | Use |
|---|---|---|---|---|
| [Sirherobrine23/airoha_voip](https://github.com/Sirherobrine23/airoha_voip) (main @ 01cb43c, pushed 2026-11-27) | EN75xx PCM driver; ZSI/ISI/CSI transports; Le9642/Si3219x/**DXS** bridges; `vendor/maxlinear/drv_tapi_dxs-1.0.0.0` (MaxLinear "Standalone TAPI for DXS", 2024); `chan_en75xx` Asterisk driver; OpenWrt packages (`kmod-en75xx-*`, `kmod-en75xx-slic-dxs-ibb12`, `asterisk-chan-en75xx`) | src GPL-2.0 (SPDX, no top-level LICENSE file); drv_tapi_dxs dual GPL-2.0/BSD-2; blobs proprietary | built against 6.18.55 (x86 compile only per their doc 09) | **Primary base.** EN7528 Si32192 is validated on the XC220-G3v. IBB12 DXS is validated on the G-1426G-C (AN7552). EN751221 DXS is untested. |
| [prpl-foundation/intel/ltq-voice-tapi](https://gitlab.com/prpl-foundation/intel/ltq-voice-tapi) | TAPI v4 4.18.1.0 (LL IF 1.4.10.4) | GPL/BSD | 2.6–5.x | Not needed: drv_tapi_dxs bundles TAPI. Kept as a reference. |
| [prpl-foundation/intel/feed_voice_cpe](https://gitlab.com/prpl-foundation/intel/feed_voice_cpe) | UGW voice feed: tapi, vmmc-xrx500, sdd-mbx, kpi2udp | GPL/BSD | – | No drv_dxs. Reference only. |
| OpenWrt `package/kernel/lantiq/ltq-tapi` (3.13.0), `ltq-vmmc`, `ltq-ifxos` | TAPI v3 for the Lantiq VMMC DSP | GPL/BSD | patched for 6.18 | **Not usable for DXS.** It is TAPI3, and stock drv_dxs needs TAPI4 with LL IF 1.4.8.2, matched by exact string in `IFX_TAPI_Register_LL_Drv`. |
| feeds/telephony `asterisk` 23.2.2, `asterisk-chan-lantiq` | chan_lantiq needs `kmod-ltq-vmmc` (DSP/RTP inside the chip) | – | – | Not applicable: DXS audio goes over PCM to the SoC. Use `chan_en75xx`. |
| MaxLinear manuals (hosted by OpenWrt): [617580 DXS API driver PR rev3.0](https://openwrt.org/_media/media/manuals/617580_dxs_api_device_driver_pr_rev3.0.pdf), [617585 DXS UM SD rev2.2](https://openwrt.org/_media/media/manuals/617585_dxs_um_sd_rev2.2.pdf); [DXS101/PEF32001 product page](https://www.maxlinear.com/product/interface/voice/telephony-chipset-for-cpe/dxs101-pef32001) | API and system docs | – | – | ioctl/struct reference |

Stock binary reuse is impossible: the modules are 3.18.21 `.ko` files with a different ABI, and drv_dxs needs the exact TAPI 4.14 LL interface.

## 6. Plan

Status 2026-12-01: steps 1-3 are done (packages, DTS with the nodes disabled, firmware hook); see §8. Steps 4-6 and every stage below are still open.

| # | Piece | Work | Effort | Verifiable without touching the box? |
|---|---|---|---|---|
| 1 | Package import | Copy airoha_voip `openwrt/package/*` into an outer-repo package dir (like `luci-theme-cortex`). Point `EN75XX_VOIP_SOURCE_DIR` at a pinned tarball. Apply patch 0001. **Drop** `+en75xx-dxs-firmware`; firmware comes from step 3. Select `kmod-en75xx-slic-dxs-ibb12`, `asterisk`, `asterisk-chan-en75xx`. | 0.5–1 d | yes, build only (once the main session frees the tree) |
| 2 | DTS | Include `fxs/dts/en7528_nokia_g-2425g-fxs.dtsi`, enable `pcm0` and `csi0` and `dxs_fxs` in identify mode. | 1 h | dtc yes |
| 3 | Firmware | `extract-dxs-firmware.sh` on the host, then put the files in `/lib/firmware/airoha-voice/` in a private image or copy them over scp. | 1 h | yes (done on the backup) |
| 4 | Bridge slot override | Add an optional `maxlinear,pcm-slots = <rx tx>` to `en75xx_slic_dxs.c` (stock is 4/3), or tune `airoha,rx-slot-config`. | 2 h | compile only |
| 5 | GPON clock lock | Hook ONU O5 to chip SCU `0x12c/0x130` (values in §2.4); coordinate with the GPON agent. Optional for SIP. | 0.5 d | no |
| 6 | Asterisk config | SIP trunk/extension → `EN75XX/0`. UCI or LuCI later. | 0.5 d | partly |

**Stages that need the owner's go-ahead** (all are register/GPIO writes or module loads, so they are not allowed today). None of them needs a phone or physical access:

- **(a) Release the DXS from reset: GPIO2 high.** GPIO2 is shared with dying gasp, so the owner must approve driving it. Without this step the access test may fail. Its state after the bootloader is unknown; reading it is a register read, so do it later.
- **(b) Identify mode** (`/etc/init.d/g2425g-fxs start` with mode `identify`, §8.5). Expect `DXS access test passed` and a ROM version read over CSI. This proves the clock, mux, CSI framing and reset together.
- **(c) Voice mode.** FW download (expect FW 2.1.0), BBD IBB12 download, DC/DC start, calibration events, `/dev/en75xx-fxs0`.
- **(d) No-phone line checks.**
  - Hook state should read on-hook.
  - GR-909 / capacitance (REN) measurement should report an open line.
  - Ring on an open line, then confirm the ring and the absence of ring-trip via TAPI events.
- **(e) PCM slot discovery.** Have the DXS tone generator play into the PCM and capture on the SoC RX (`en75xx-fxs-bench-test`). Sweep the slot until the tone appears, then loop SoC TX back to check the other direction. airoha_voip doc 20 covers internal tone generation.
- **(f) Asterisk.** SIP registration, and an inbound call that rings `EN75XX/0` (ring voltage on an open line).

**Needs a phone or physical presence:**
- off-hook/on-hook and flash detection;
- DTMF and pulse dialing;
- speech quality in both directions;
- echo canceller tuning (OSLEC);
- caller-ID display;
- ringing a real phone (REN load);
- confirming GPIO2's polarity on a scope, if the access test is ambiguous;
- measuring the PCM DCL/FSYNC, if slot discovery fails.

**Risks:**
- *GPIO2:* the stock scripts show it is a SLIC reset, but the box's dying-gasp behaviour on it was never measured.
- *Clocks:* writing chip SCU 0x12c/0x130/0x15c reprograms the PCM clocks and the pin mux. That is harmless to the rest of the system as far as the code shows, but it is not proven.
- *Untested CSI timing:* airoha_voip's EN751221 CSI path is unvalidated, and EN7528 CSI exists only as our patch.
- *Toolchain risk:* drv_tapi_dxs had only been compiled for x86 upstream. It now builds for mipsel (§8.1), but it has not run there.

## 7. Open items
1. SoC PCM slot/bit-delay mapping against DXS slots 4/3 with offsets 1/7 (§2.4). This is bench work, not a phone.
2. Whether stock ever sets chip SCU 0x15c bit 16 (GPIO2 as PCM reset pad). The task brief saw only bit 19, which matches the ZSI-style `set_gpio_clocksrc` called by `fxs3` (`typeSep="ZSI"`).
3. PCM IRQ number (GIC_SHARED 11 is inferred).
4. Exact `0xbfb00094` and `0xbfa2011c` handling in `SPI_cfg` when bit 0 of 0x94 is clear. Not decoded: the CSI path sets bit 0 first, so that branch should not run.

## 8. Packages and bring-up procedure (2026-12-01)

Everything in this section builds. None of it has run on the box: no module was loaded, and no GPIO or register was touched.

### 8.1 What ships
Package dirs live in `packages/` and are symlinked into `openwrt/package/` like the Cortex packages. The airoha_voip source is pinned to commit `01cb43c19f3fd3b4b49d9e8fe03cb282b77eac15` with a `PKG_MIRROR_HASH`.

| Package | In image | Contents | Size (.apk) |
|---|---|---|---|
| `kmod-en75xx-lec` | yes | `en75xx-lec.ko` (OSLEC) | 3.4 KB |
| `kmod-en75xx-pcm` | yes | `en75xx-pcm.ko`, `en75xx-voice.ko` (`/dev/en75xx-fxsN`) | 14.8 KB |
| `kmod-en75xx-slic-serial` | yes | `en75xx-isi-spi.ko` (with our EN7528 CSI patch), `en75xx-zsi.ko` | 9.4 KB |
| `kmod-en75xx-slic-dxs-ibb12` | yes | `drv_tapi_dxs.ko` (MaxLinear TAPI+DXS 1.0.0.0, IBB12), `en75xx-slic-dxs.ko` (bridge) | 81.2 KB |
| `g2425g-fxs` | yes | `/etc/init.d/g2425g-fxs`, `/etc/config/g2425g-fxs`, uci-defaults, `keep.d` entry | 3.4 KB |
| `en75xx-fxs-bench-test` | yes | `/usr/bin/en75xx-test` | 5.9 KB |
| `asterisk-chan-en75xx` | no (`=m`) | `chan_en75xx.so`, `/etc/asterisk/en75xx.conf`, a dialplan sample, a device-permission init script | 15.2 KB |
| `asterisk`, `asterisk-pjsip`, `-res-rtp-asterisk`, `-codec-ulaw/alaw`, `-bridge-simple` | no (`=m`) | feeds/telephony Asterisk 23.2.2 | about 1.7 MB with pjproject and libopenssl |
| `g2425g-dxs-firmware` | no (off) | the two MaxLinear blobs from the owner's backup (§8.3) | 10.6 KB |

- Asterisk is left out of the image because of its size and because nothing can use it until voice mode works. Install it from the local build's package feed when needed (§8.5 step 6).
- `chan_en75xx` builds against the feed's Asterisk 23.2.2 headers with no warnings. Its line naming is `EN75XX/0` for `/dev/en75xx-fxs0`.
- Only the DXS path is packaged. The Le9642 and ProSLIC modules are compiled, because the upstream Kbuild builds them unconditionally, but they are not packaged.
- `drv_tapi_dxs` builds for MIPS. The only output is the usual upstream warnings (enum conversion, ignored qualifiers, missing MODULE_DESCRIPTION).

### 8.2 Default-off guarantees (the image as built)
- **DT:** `en7528_nokia_g-2425g.dts` includes `en7528_nokia_g-2425g-fxs.dtsi`. `pcm0`, `csi0` (with `dxs0`) and `dxs_fxs` are all `status = "disabled"`, so no platform or SPI device is created.
  - The `pcm1-pins` pinctrl state is defined but only an enabled node references it, so the PCM1 mux (GPIO12-15) is not applied.
  - `reset-gpios` is commented out, so nothing in the image requests GPIO2.
  - GPIO16/18/21/38 are not referenced anywhere.
- **Modules:** no FXS kmod has `AUTOLOAD`, so there are no `/etc/modules.d` entries, and OpenWrt does not autoload by modalias. Even if loaded by hand, the drivers have no enabled node to bind to.
- **Init script:** `/etc/init.d/g2425g-fxs` does nothing unless `g2425g-fxs.main.enabled=1`.
  - On first boot, `/etc/uci-defaults/90-g2425g-fxs` removes its `/etc/rc.d` link unless that option is already 1.
  - It also refuses to load anything while the DT nodes are disabled, and it refuses every mode except `identify` when the firmware is missing.
- **Asterisk:** not in the image. Asterisk's own `asterisk.general.enabled` defaults to 0.

### 8.3 Firmware (never committed, never downloaded)
```sh
fxs/tools/extract-dxs-firmware.sh backups/mtd-2026-12-01/mtd3_rootfs.bin /some/private/dir
```
This writes `/some/private/dir/airoha-voice/{DXS_FW.bin,DXS_BBD_IBB12.bin}` and checks their hashes. There are two ways to get the files onto the box:
- **In the image (private image only):** select `g2425g-dxs-firmware` in menuconfig, then build with `G2425G_DXS_FIRMWARE_DIR=/some/private/dir make ...`. The directory can also be set in the menuconfig string `CONFIG_G2425G_DXS_FIRMWARE_DIR`. If the package is selected and the files are missing, or their SHA-256 does not match the stock copies, the build stops with an explicit message. Run `make package/g2425g-dxs-firmware/clean` after changing the directory.
  - Do not add the package to `configs/g2425g-test.diffconfig`.
  - Do not publish an image built with it.
- **On the box:** copy the files to `/lib/firmware/airoha-voice/`. The `g2425g-fxs` package's keep.d entry keeps them across sysupgrade.

### 8.4 Build an FXS-capable image (step 1, build host only)
1. In `openwrt/target/linux/econet/dts/en7528_nokia_g-2425g-fxs.dtsi`, change `status = "disabled"` to `"okay"` on `pcm0`, `csi0` and `dxs_fxs`. Leave `reset-gpios` commented out.
2. Optionally add the firmware (§8.3).
3. Run `make -j$(nproc)`, then check the kernel size (`kernel_len` at 0x50 of the HDR2 `kernel` member of the sysupgrade tar must be ≤ 0x5f0000).
4. Install the image with the usual sysupgrade into slot B.

An image with the nodes enabled is still inert at boot: the modules are not loaded and the init script is off. Do not commit the `okay` edit to the default image.

### 8.5 Bring-up stages, each one needs the owner's go-ahead at that moment
All of these steps load modules that write SoC registers:
- PCM clock: chip SCU 0x12c/0x130;
- pin mux 0x15c: PCM1 pins GPIO12-15;
- SYS SCU 0x94 interface nibble = 5 (CSI);
- reset pulses: SYS 0x834 bit 0 (CSI wrapper) and bit 11 (PCM1).

0. **Read-only pre-check.**
   - `/etc/init.d/g2425g-fxs info` shows the DT status, the firmware hashes and the module state.
   - Optionally read the GPIO2 level: data register `0x1fbf0204` bit 2, output enable `0x1fbf0214` bit 2 (airoha pinctrl layout, INFERRED for EN7528). This is a register read, so it also needs the owner's OK. If GPIO2 is low, the DXS is held in reset and step 1 will fail.
1. **Identify, GPIO2 untouched.** This is a CSI access test only: no firmware, no line voltage.
   ```sh
   uci set g2425g-fxs.main.enabled=1; uci set g2425g-fxs.main.mode=identify; uci commit g2425g-fxs
   /etc/init.d/g2425g-fxs start; /etc/init.d/g2425g-fxs info
   ```
   Pass means dmesg shows `DXS access test passed`. Do not run `/etc/init.d/g2425g-fxs enable` yet; the stack then loads only on a manual `start`.
2. **Release the SLIC from reset: this DRIVES GPIO2.** It is the dying-gasp line (§2.3), so get the owner's explicit sign-off at this point.
   - Only do this if step 1 failed and GPIO2 reads low, or if a controlled reset is wanted.
   - Uncomment `reset-gpios = <&pinctrl 2 GPIO_ACTIVE_LOW>;` in the dtsi, rebuild, then sysupgrade.
   - When `drv_tapi_dxs` probes, it requests GPIO2 as an output: it drives it high (deasserted), then pulses it low for `reset-interval-ms` (10 ms). Afterwards GPIO2 stays claimed and driven high until the module is unloaded.
   - Repeat step 1 afterwards.
3. **Staged DXS start.** For each mode in turn, `firmware` → `start` → `bbd` → `calibrate` → `voice`, run:
   ```sh
   uci set g2425g-fxs.main.mode=<mode>; uci commit g2425g-fxs; /etc/init.d/g2425g-fxs restart
   ```
   - From `firmware` on, the firmware files are needed.
   - From `calibrate` on, the DC/DC converter starts and puts voltage on the line.
   - `voice` registers `/dev/en75xx-fxs0`.
   - The `stop` action (`rmmod` in reverse) is untested for `drv_tapi_dxs`. If it fails, reboot between stages; the modules come back only on a manual `start`.
4. **Line checks without a phone, and PCM slot discovery,** using `en75xx-test /dev/en75xx-fxs0 ...` (§6 (d) and (e)).
5. **Load at boot:** `/etc/init.d/g2425g-fxs enable`. The UCI option survives sysupgrade, and the uci-defaults script keeps the rc.d link as long as `enabled=1`.
6. **Asterisk.**
   - Copy the apks from `openwrt/bin/packages/mipsel_24kc/{base,telephony,packages}` (asterisk, asterisk-pjsip, asterisk-res-rtp-asterisk, asterisk-codec-ulaw, asterisk-codec-alaw, asterisk-bridge-simple, asterisk-chan-en75xx, and the libpj*/libopenssl dependencies) and run `apk add --allow-untrusted`. They must come from the same build as the running image.
   - Configure `/etc/asterisk/en75xx.conf` (`[line0]`), pjsip and the dialplan. A sample is in `/usr/share/asterisk-chan-en75xx/extensions.conf.sample`.
   - Then run `uci set asterisk.general.enabled=1; uci commit asterisk; /etc/init.d/asterisk restart`.

**Turn it off again:**
```sh
uci set g2425g-fxs.main.enabled=0; uci commit g2425g-fxs; /etc/init.d/g2425g-fxs disable
reboot
```
Or sysupgrade back to an image with the nodes disabled.

### 8.6 Untested
- Everything at runtime: CSI framing and timing on EN7528, the PCM clock and mux values, the GPIO2 polarity and its interaction with dying gasp.
- `drv_tapi_dxs` on MIPS, firmware and BBD download, calibration, slot mapping (§7.1), `rmmod` of the TAPI driver, and `chan_en75xx` with this SLIC.
- The init script was syntax-checked on the host only.

### 8.7 Image impact (build of 2026-12-01)
- HDR2 `kernel_len` went from 0x36d2c2 to 0x36d561. Only the DTB changed. That is well under the 0x5f0000 limit (margin 0x282a9f).
- The squashfs rootfs went from 6,301,696 to 6,386,688 bytes (+83 KB), and the sysupgrade file from 9,902,346 to 9,994,506 bytes.
