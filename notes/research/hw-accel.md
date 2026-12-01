# Hardware acceleration on the EN7528 (Nokia G-2425G)

Status: 2026-12-01. Covers what offload hardware the EN7528 has, what the OpenWrt port uses,
measurements on the box, what was changed, and the PPE (HW NAT) port.
Evidence tags as elsewhere: **[V]** verified on this box or in code/binaries, **[W]** web/PR claim,
**[I]** inference.

## 1. Summary matrix

| Block | On EN7528? | Evidence | Driver status | Gain on this box | Effort | Risk |
|---|---|---|---|---|---|---|
| PPE / FoE HW NAT (FE 0x1fb50c00) | yes | stock `hw_nat.ko`/`fe_core.ko`; SDK `foe_fdb_7528.h`; FE map in econet_eth | none upstream. Community econet_eth PR #13/#18 (out of tree) | large: NAT/routing at line rate instead of ~25-60k pps of CPU | large (≈2.7k LOC port) | medium: driver on the only network path |
| QDMA (2 engines, 4 IRQ banks each) | yes | stock `/proc/interrupts` qdma_lan 4 IRQs; airoha_all en7528.dtsi | econet_eth uses 1 IRQ per QDMA | small at 100 Mbit/s; IRQ banks could split RX/TX-done | medium | medium |
| RX checksum (GDM) | partly | GDM1 FWD_CFG 0x02300000 (TCP/UDP check bits 20-21 on). RX descriptor parser flags are **zero while the PPE is off** [V, §4.3] | econet_eth: was "trust everything"; now flag-checked (patch 101) | none until the PPE runs | — | — |
| TX checksum / SG / TSO | yes (TX desc ICO/UCO/TCO; TSO v1 per airoha_all) | `qdma_desc.h`; airoha_all `airoha_tso.c`; PR #13 commit cb9d4cf | not in econet_eth (`hw_features = 0`); PR #18 needs GDM stag/+0x0 bit 0 behind DSA | small: only box-terminated traffic (LuCI, iperf) | medium | medium |
| Interrupt coalescing | yes (QDMA `rx_int_delay`/`tx_int_delay`) | econet_eth debugfs `regs` shows both 0 [V] | not exposed (no ethtool -C) | small at 100 Mbit/s | small | low |
| MT7530 switch: bridge/FDB offload | yes | DSA mt7530-mmio | upstream, active (bridged LAN-LAN never touches the CPU) | already used | — | — |
| Switch VLAN filtering / IGMP snooping | yes | mt7530 DSA | upstream; VLAN handled by the VLAN agent; IGMP snooping = bridge `multicast_snooping` + mt7530 MDB offload | already available | — | — |
| EIP-93 crypto (0x1fb70000, GIC shared 28) | **yes** | stock `crypto_k.ko` (EIP93v2, base 0xbfb7xxxx); live read: REVISION 0x0301A25D (EIP 93 v3.0p1), OPTION_1 0x000FE007, out of reset [V] | upstream `drivers/crypto/inside-secure/eip93` in 6.18, Kconfig gated to MT7621/Airoha until v7.1 (5c8009f3c18) | IPsec ESP (authenc), dm-crypt AES-CBC, AF_ALG; **not** WireGuard (ChaCha20/Poly1305), **not** uhttpd/mbedtls TLS (userspace, no AF_ALG path) | small (Kconfig + DT node + kmods) | low (not on the boot path) |
| TRNG / hw_random | **no** | no RNG in the SDK EN7528 tables; airoha-trng is EN7581 only; EIP-93 PRNG is a seeded DRBG, not entropy | — | none; jitterentropy + urngd already run | — | — |
| GDMA (0x1fb30000, 8 memcpy channels) | yes | airoha_all `airoha-gdma.c` [W] | none for EcoNet | none for networking | — | — |
| "unzip" decompression block | exists (reset bit EN7528_FE_UNZIP_RST) | SDK; its SRAM is lent to the FE as PSE buffer [W] | none anywhere | none (kernel/squashfs use CPU LZMA/XZ) | — | — |
| SPI-NAND ECC/DMA | on-die ECC; NFI DMA | board-hardware.md; spi-airoha-snfi | upstream, used | already used | — | — |
| VoIP DSP / LEC | yes | stock DSPCore/lec; en75xx stack | out-of-tree en75xx (FXS work) | already used by the FXS stack | — | — |
| CPU: MIPS MT, FPU, idle, cpufreq | 2 cores × 2 VPEs, no FPU (soft-float), `wait` yes; 900 MHz measured [V] | cpuinfo, rdhwr cycle counter | `wait` used by r4k idle; no cpuidle driver; econet-cpufreq exists only in airoha_all (600-900 MHz OPPs) | cpufreq = power only, already at max | medium | medium (PLL changes can hang) |
| Wi-Fi WED/WO | **no** | WED is MT7622/MT7986/EN7581+; MT7603E/MT7663 on EN7528 PCIe have no WED path | — | — | — | — |

Wi-Fi offloads that are already on (mt76): hardware CCMP/GCMP/TKIP encryption (mac80211 HW crypto,
`nohwcrypt` not set), A-MPDU aggregation in hardware, A-MSDU TX in mt76 (software-built, hardware-sent),
MT7663 firmware offloads (beacon, TX status). Nothing more to enable.

## 2. Test setup and its limits

- Only wired client: this PC on lan1. **lan1 links at 100 Mbit/s**: at a driver reload it came up at
  1 Gbps, dropped, and came back at 100 Mbps (downshift), and the link partner then advertised 10/100 only.
  That points at the cable or a pair, not the PC NIC (1 Gbps). **Owner: try another cable on lan1**; every
  number below is capped at ~94 Mbit/s of wire.
- So the metric is CPU cost, not throughput: per-CPU `/proc/stat` over the middle 10 s of a 13 s iperf3 run
  (`hwbench.sh`), cross-checked with a niced per-CPU spin counter ("cyclesoak", independent of the
  kernel's tick accounting). Both agree. `cpu%/100Mb` = percent of one CPU per 100 Mbit/s.
- iperf3 server on the box (the PC firewall blocks inbound), client on the PC, `-R` for box TX.
- iperf3 3.22.1 and ethtool 7.2 were built from the tree and installed on the box with `apk add --allow-untrusted`.
  Remove with `apk del iperf3 libiperf3 ethtool`.

## 3. Baseline (image as of 2026-12-01, econet_eth 3ba0abe + patch 100)

| Test | Mbit/s | CPU0 | total cpu%/100Mb | unaligned traps/s |
|---|---|---|---|---|
| TCP PC→box (box RX) | 94.1 | 100% (si 85%) | 178 | ~395k |
| TCP box→PC (box TX) | 94.0 | 49-59% | 106 | ~177k (from the RX'd ACKs) |
| TCP RX, 4 flows | 94.0 | 100% | 183 | ~472k |

Idle: ~4-5% CPU. Unaligned-access counter (`/sys/kernel/debug/mips/unaligned_instructions`) read
21.9 M after 1.5 h of uptime.

## 4. Findings in the RX path

### 4.1 Unaligned IP headers (fixed, econet-eth patch 101)
econet_eth gave the QDMA buffers with no headroom and the QDMA wrote frames at offset 0. Behind the
14-byte Ethernet header plus the 4-byte MTK tag the IP header was 2-byte aligned, so every 32-bit
header load trapped (~50 traps per packet). The QDMA has `QDMA_CFG.RX_2B_OFFSET` (bit 31). The stock
firmware sets it (stock QDMA0 cfg 0x94180075), econet_eth did not (live 0x140800F5). Patch 101 reserves
NET_SKB_PAD and sets the bit (now 0x940800F5). Verified: the RX dump shows two pad bytes then the frame;
`len` excludes the pad (146 for a 100-byte ping); pings 0-8000 bytes (fragmented) pass; traps 0/s under load.

### 4.2 Constant RX hash (fixed, patch 101)
econet_eth set `skb_set_hash(jhash(ppe_entry))`. With the PPE off, `ppe_entry` is constant, so RPS put
every flow on one CPU (seen: 4 TCP flows with RPS over CPUs 1-3 all landed on CPU1). Now off unless
`rx_ppe_hash=1`.

### 4.3 RX checksum flags
The descriptor's ip4/ip6/l4f bits are **zero with the PPE off** (RX msg word 1 = 0x000f8000: sport=1 (GDM1),
CPU reason bits only). econet_eth marked everything CHECKSUM_UNNECESSARY regardless. Patch 101 trusts the
flags only (`rx_csum_mode=1`, default), so today the stack checksums in software; the cost difference at
94 Mbit/s was within noise (RX 161 vs 170 cpu%/100Mb). Once the PPE parses frames the flags may fill in.

### 4.4 Where the remaining CPU goes
After the fix the RX cost only fell ~5-10% (traps cost less than they look). A one-shot microbenchmark
module measured: `dma_sync_single_for_device(4 KB)` 1.6 µs, `for_cpu` 55 ns, MMIO readl 230 ns,
uncached descriptor read 105 ns, skb alloc+free 1.2 µs, memcpy 1500 B 1.2 µs. The driver's own per-packet
overhead is a few µs. A hrtimer PC-sampling profiler (no perf/ftrace/kprobes in this kernel) under 64-byte
UDP RX gives a flat profile: GRO (incl. fraglist re-segmentation), `dsa_switch_rcv`/`mtk_tag_rcv`, bridge
(`br_handle_frame*`, `fdb_find_rcu`), nft/conntrack, siphash, UDP; no single hotspot, 11% idle.
That is the normal Linux stack on a single-issue MT core: ~25-60k pps per VPE, the same order as MT7621
without HW NAT. **This is why the PPE matters**: routed/NATed traffic at gigabit is out of reach in software.

The CPU is at 900 MHz (`rdhwr` cycle counter: 450 MHz count rate × CCRes 2). L1 32+32 KB, L2 256 KB.

### 4.5 After patch 101

| Test | Mbit/s | cpu%/100Mb | traps/s |
|---|---|---|---|
| TCP RX | 94.1 | 161-170 | 0 |
| TCP TX | 94.0 | 94 | 0 |
| UDP 1470 B RX | 90.0 | 98 | 0 |
| UDP 1470 B TX | 90.0 | 93 | 0 |
| UDP 64 B RX, 1 flow | 20 Mbit/s offered (39k pps): CPU0 100% si, 0.01% loss | | |

## 5. Offload toggles and steering

`ethtool -k eth0`: everything except GRO/GSO is `[fixed] off` (econet_eth `hw_features = 0`), so the
only toggles are software ones. Measured (TCP, cpu%/100Mb, RX / TX), all reverted afterwards:

| Setting | RX | TX |
|---|---|---|
| default (GRO on, rx-gro-list on) | 183 | 89 |
| rx-gro-list off (eth0+lan1) | 162 | 85 |
| eth0 GRO off | 166 | 89 |
| eth0+lan1 GRO off | 170 | 98 |

All within run-to-run noise (±10%). At 100 Mbit/s frames arrive about one per interrupt, so there is
nothing to aggregate. Defaults kept.

Receive steering, 64-byte UDP, 4 flows, ~62.5k pps offered, received rate:

| eth0 rx-0 rps_cpus | received pps | loss |
|---|---|---|
| 0 (RPS off) | **62.5k** | **0%** |
| 1 (what OpenWrt's packet steering chose) | 60.8k | 2.8% |
| e (CPUs 1-3) | 58.6k | 6.2% |
| c (core 1) | 53.4k | 14.6% |
| f (all) | 18.7k | 70% |

Why the generic script chose CPU0: `packet-steering.uc` maps DT interrupts to hwirqs with ARM GIC
numbering (SPI + 32); the MIPS GIC numbers shared interrupts at +7, so it never finds the econet_eth IRQ
CPU and falls back to "least loaded" = CPU0, the IRQ CPU. Fixing the numbering would make it pick
CPUs 1-3, which measures worse than RPS off. So the board gets a platform hook instead:
`configs/files/usr/libexec/platform/packet-steering.sh` runs the generic script (Wi-Fi keeps its steering)
and then sets RPS to 0 on eth0 and lan*. IRQ affinity: left on CPU0 (econet_eth has one IRQ per QDMA;
irqbalance would only move it around).

## 6. What was changed (and how to revert)

| Change | Where | Revert |
|---|---|---|
| econet-eth patch 101 (alignment, flag-checked RX csum, no PPE hash) | openwrt `package/kernel/econet-eth/patches/101-…`, exported as openwrt-patches/0012 | drop the patch; at runtime `rx_csum_mode=0` / `rx_ppe_hash=1` |
| On the box now: patched econet-eth loaded by hand from /tmp | live only, image unchanged | reboot (the image module loads) |
| Board RPS hook | `configs/files/usr/libexec/platform/packet-steering.sh`; also copied to the box | delete the file, `/etc/init.d/packet_steering reload` |
| iperf3, libiperf3, ethtool | box overlay | `apk del iperf3 libiperf3 ethtool` |

Driver swaps on the box use `/tmp/ethswap.sh`: arm an auto-revert (stock module back after 120 s unless
`/tmp/hwaccel-ok` exists, reboot at 300 s), rmmod/insmod, rebind `mt7530-mmio` if needed. Each swap is a
~15 s LAN outage. DSA holds a device link to econet_eth, so the switch is unbound and rebinds itself.

## 7. EIP-93 crypto engine

Present and alive (see matrix). Linux 6.18 already has the driver; only the Kconfig dependency
(`ECONET`, upstream in v7.1) and a DT node are missing:

```
crypto@1fb70000 {
	compatible = "inside-secure,safexcel-eip93ies";
	reg = <0x1fb70000 0x1000>;
	interrupts = <GIC_SHARED 28 IRQ_TYPE_LEVEL_HIGH>;
};
```

OPTION_1 0x000FE007 should be checked against `EIP93_PE_OPTION_*` before choosing `eip93ies` vs `eip93i`.
What it would serve: kernel IPsec ESP (authenc(hmac(sha1/sha256),cbc(aes))), dm-crypt/LUKS with
aes-cbc, AF_ALG users (`openssl` with the afalg engine, `cryptsetup`). What it can't serve: WireGuard
(ChaCha20-Poly1305 only), uhttpd/mbedtls/OpenSSL TLS without AF_ALG, AES-GCM (not an EIP-93 mode),
SSH. On a box with no IPsec it is low value; plan: add the Kconfig patch + DT node + `kmod-crypto-hw-eip93`
as an optional package, not autoloaded. Building the module out of tree against the current kernel works
but needs `authenc`, `libdes`, md5/sha1/sha256 shash, which this kernel config doesn't build.
