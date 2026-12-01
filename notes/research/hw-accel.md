# Hardware acceleration on the EN7528 (Nokia G-2425G)

Status: 2026-12-01. Covers what offload hardware the EN7528 has, what the OpenWrt port uses,
measurements on the box, what was changed, and the PPE (HW NAT) port.
Evidence tags as elsewhere: **[V]** verified on this box or in code/binaries, **[W]** web/PR claim,
**[I]** inference.

## 1. Summary matrix

| Block | On EN7528? | Evidence | Driver status | Gain on this box | Effort | Risk |
|---|---|---|---|---|---|---|
| PPE / FoE HW NAT (FE 0x1fb50c00) | yes | stock `hw_nat.ko`/`fe_core.ko`; SDK `foe_fdb_7528.h`; FE map in econet_eth | **ported**: econet-eth patch 102 (from community PR #18), off unless `en75_ppe=1` [V, §8] | large: a NATed UDP flow at 85k pps for 1% CPU, where the CPU path tops out at ~60k pps for 86% of a CPU | done (≈2.9k LOC) | medium: driver on the only network path; off by default |
| QDMA (2 engines, 4 IRQ banks each) | yes | stock `/proc/interrupts` qdma_lan 4 IRQs; airoha_all en7528.dtsi | econet_eth uses 1 IRQ per QDMA | small at 100 Mbit/s; IRQ banks could split RX/TX-done | medium | medium |
| RX checksum (GDM) | partly | GDM1 FWD_CFG 0x02300000 (TCP/UDP check bits 20-21 on). RX descriptor parser flags are **zero while the PPE is off** [V, §4.3] | econet_eth: was "trust everything"; now flag-checked (patch 101) | none until the PPE runs | — | — |
| TX checksum / SG / TSO | yes (TX desc ICO/UCO/TCO; TSO v1 per airoha_all) | `qdma_desc.h`; airoha_all `airoha_tso.c`; PR #13 commit cb9d4cf | TX csum **on** with patch 102 (GDM +0x0 bit 0 for DSA), SG/TSO not | small: box TCP TX 94 → 81 cpu%/100Mb [V] | done | low (`ethtool -K eth0 tx off`) |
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
| econet-eth patch 102 (PPE flowtable offload, TX csum) | openwrt `package/kernel/econet-eth/patches/102-…`, exported as openwrt-patches/0014 | drop the patch; at runtime: PPE is off unless loaded with `en75_ppe=1`; `ethtool -K eth0 tx off` |
| On the box now | image driver (the box rebooted twice, §9); no test tables left | — |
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

Status 2026-12-01: enabling EIP-93 (DT node, kmod, self-tests, speed test) moved to a separate work item.
The EIP-93 node in `en7528.dtsi` comes from that work, not this one.

## 8. PPE (HW NAT) port: econet-eth patch 102

### 8.1 Source and licence

- Base: community pull request https://github.com/cjdelisle/econet_eth/pull/18, head
  `36ad1d6a00df3b2cdca54f3b1f07895026b10791`, based exactly on econet_eth `3ba0abe` (the commit OpenWrt
  builds) and on PR #13 (`a31f0c4451e5643bbc35ffb2e7dc05053eb6d755`). Authors Emre Yavuzalp and Sergey.
  Every new file is `SPDX-License-Identifier: GPL-2.0-only`, the same as econet_eth. Modelled on mainline
  `mtk_ppe.c` / `mtk_ppe_offload.c`.
- Rebased onto patches 100 + 101 (no rejects). The merged RX path was then fixed by hand.

### 8.2 How it works

nft flowtable with `flags offload` (fw4 `flow_offloading_hw=1`)
→ `ndo_setup_tc(TC_SETUP_FT)` on the DSA user port, passed to the conduit (econet_eth GDM1), or an
indirect flow block for bridge/VLAN uppers
→ `FLOW_CLS_REPLACE` builds an 80-byte FoE v1 entry
→ the entry is bound when the hardware reports the flow's slot.

The EN7528 hash can't be reproduced in software. Instead the engine learns an UNBIND entry by itself
(search-miss action FORWARD_BUILD) and asks for a bind with CPU reason 0x0e/0x0f in the RX descriptor.
The RX path then finds that slot from the descriptor's `ppe_entry` (scaled by 2.5, mod 16384) or by
scanning, and writes the prepared entry there as BIND.

| Offloaded | Not offloaded |
|---|---|
| IPv4 NAPT (SNAT/DNAT/masquerade, TCP+UDP) and IPv4 routing | IPv6 NAT; 6RD / DS-Lite (not wired) |
| IPv6 5-tuple routing | flows to or from Wi-Fi (PCIe radios, no WED on EN7528) |
| egress to a DSA port via the MTK special tag | egress to anything other than GDM1: today the GPON/PON path is not an FoE egress, so LAN→GPON NAT stays in software until that is added |
| up to two VLAN tags pushed; PPPoE session push | per-flow byte/packet counters (FoE v1 has none; conntrack counters stop growing once bound) |
| aging: lastused from the bind timestamp; flows expire from the flowtable and from the PPE | box-terminated traffic (that is plain CPU work) |

**Runtime switches.** The PPE stays off unless the module is loaded with `en75_ppe=1` (default 0). With it
off, `ndo_setup_tc` returns -EOPNOTSUPP like the stock driver, and fw4's `nft_try_hw_offload` probe falls
back to the software flowtable. With it on, nothing is bound until a flowtable with `flags offload` asks
for it (fw4 `flow_offloading=1` + `flow_offloading_hw=1`). `en75_hw_stag` (default 1) sets GDM `stag_en`,
and only when the PPE is on.

**Changes against PR #18:**
- `en75_ppe` defaults to off.
- `stag_en` is gated on the PPE being on.
- RX: patch 101's alignment and checksum handling are kept. The `ppe_entry` hint is always read; PPE
  hints are only acted on when the PPE exists. (The merge had left `hash` uninitialised when
  `rx_ppe_hash=0`.)
- Stats: PR #18 reported `lastused = jiffies` on every `FLOW_CLS_STATS`, so no flow ever expired. Now the
  idle time is computed as now − ib1 bind timestamp. The FE timestamp at FE+0x10 ticks at 1 Hz (measured:
  +5 in 5 s). If the engine has already aged the bind away, the flow is re-armed (debugfs diag
  `hw_aged`) and the next miss binds it again.
- Teardown: `FLOW_CLS_DESTROY` clears the slot. rmmod → `en75_ppe_stop` → flow-block unregister,
  rhashtables freed, PPE GLO_CFG=0. On link down, nf_flowtable's NETDEV_DOWN cleanup tears the flows down
  through `FLOW_CLS_DESTROY`.
- Debug: `/sys/kernel/debug/econet_ppe/{diag,foe,foe_slot,test_bind}`. `foe` prints table occupancy
  (`states: invalid/unbind/bind/fin`).

### 8.3 Test topology (no PC root, no owner)

A one-way UDP NAT hairpin on lan1. The PC sends UDP to 192.168.1.254:7000. A temporary nft table
`inet hwaccel_test` DNATs it to PC:7001 and masquerades it. The packet is routed in on lan1 and back out
on lan1 through br-lan, and arrives at the PC with the box as its source. That is a real forwarded and
NATed flow over the DSA port.

The table has its own flowtable on `lan1` (none, plain, or `flags offload`) and a `flow add` rule in a
forward chain at priority filter−5. fw4's ruleset and the live config were not touched; the table was
deleted after each run. Measured from the PC NIC `rx_packets` (delivery), box `/proc/stat` (CPU) and
econet_eth IRQ counts. Tools are in the session scratchpad (`hairpin/run.sh`, `udpblast.c`).

lan1 links at 100 Mbit/s (§2), so 1400-byte runs are wire-limited at ~8.5k pps. When the box can't keep
up, the switch sends PAUSE frames and the PC's sender slows down: the achieved rate is the forwarding
ceiling.

### 8.4 Results

| Run (15 s, single UDP flow) | CPU path (no flowtable) | SW flowtable (= fw4 `flow_offloading=1`) | HW flowtable (`flow_offloading_hw=1`, `en75_ppe=1`) |
|---|---|---|---|
| 1400 B, 8000 pps (92 Mbit/s wire) | 100% delivered, CPU 27% total (one CPU 67%) | 100%, CPU 3% | 100%, **CPU 1%** |
| 64 B, 85k pps offered | **capped at 62k pps** (PAUSE), CPU 38% total, one CPU 86% | capped at 59k pps, CPU 35% | **85k pps, all delivered, CPU 1%**; 342 econet_eth IRQs in 15 s vs 487k on the CPU path |
| 1400 B, 4000 pps for 50 s (longer than the 30 s flowtable UDP timeout) | — | — | stayed `[HW_OFFLOAD]`, bound once, 583 IRQs in 50 s |

- **Aging.** After the 50 s run, the flow was still bound 15 s later (the engine had aged the bind, UDP
  delta 12 s, which the stats path picked up as `hw_aged=1`). 45 s after the last packet the flowtable
  had expired it, and the FoE table was back to `bind=0`.
- **Teardown on rmmod.** rmmod was run with a bound flow carrying 2000 pps, followed by insmod of the
  image driver. No warnings. The flow fell back to the software flowtable (`[OFFLOAD]`) and the PC kept
  receiving 2002 pps.
- **Table occupancy** during the tests: 16384 entries. 1 bound per offloaded flow; 3-14 UNBIND entries
  the engine learned from other traffic (ARP, mDNS, SSH); the rest invalid.
- **TX checksum** (patch 102, PPE off): box TCP TX 94 → 81 cpu%/100Mb. UDP and TCP RX/TX were verified
  with iperf3.
- **Open issue.** One run offered 64 B at up to 300k pps. The PC achieved 80k, so the CPU was saturated
  before offload. The flow got a software flowtable entry (`[OFFLOAD]`), but the HW add never reached the
  driver in 25 s (`repl_ok` unchanged, so it was not rejected either). Possibly the nf_flowtable offload
  work is starved under that load. The same test at 85k pps bound at once. Not isolated; worth a retest
  once §9 is fixed.

### 8.5 Owner test plan

A real test needs two L3 segments behind the switch, for example WAN on a LAN port. lan1 stays as it is.

1. Install an image that has patch 102. It is inert until enabled.
2. Put lan4 in its own network with a second device, for example `wan2` 192.168.50.1/24 in the wan zone
   with masquerade. Or plug a real upstream router into lan4 as WAN.
3. Enable the PPE, which reloads the only LAN driver for about 15 s:

   ```
   rmmod econet_eth; insmod econet-eth en75_ppe=1
   ```

   To make it permanent: `echo "econet-eth en75_ppe=1" > /etc/modules.d/90-econet-eth`, and the same in
   `/etc/modules-boot.d/`.
4. In LuCI, Network > Firewall > Routing/NAT Offloading, choose "Hardware flow offloading". This is
   fw4 `flow_offloading=1`, `flow_offloading_hw=1`.
5. Run iperf3 from a LAN client to a host behind lan4.
   - Expect `[HW_OFFLOAD]` in `/proc/net/nf_conntrack`.
   - Expect `bind=` > 0 in `/sys/kernel/debug/econet_ppe/foe`.
   - Expect near-idle CPU in `top`.
   - Expect line rate if both links are at 1 Gbit/s.
6. Check expiry. After stopping traffic, the entry should leave `[HW_OFFLOAD]` within about 30-45 s and
   `bind=` should drop.
7. Revert:
   - Set offloading back to software or none.
   - `rmmod econet_eth; insmod econet-eth` (or reboot).
   - Remove `en75_ppe=1` from modules.d.

### 8.6 Next steps

| Item | Effort |
|---|---|
| GPON/PON egress as an FoE destination (needs the PON MAC netdev and its PSE port), so LAN→GPON NAT is offloaded | medium-large, after the PON driver works |
| Per-flow counters via the PPE accounting groups (FE+0x2400 `PPE_ACNT_*`, ib2 accounting group, limited number of groups) | medium |
| Upstream the stats fix to PR #18 | small |
| Retest the open issue in §8.4 | small |

## 9. Finding: soft lockup when software forwarding is overloaded (pre-existing)

Reproduced twice, the second time with the **image driver** (no patch 101/102, no PPE), so the HW NAT
port did not cause it.

- **Repro:** the hairpin of §8.3 on the CPU path (no flowtable), 1400-byte UDP offered at 84k pps from a
  1 Gbit/s PC. lan1 is at 100 Mbit/s with flow control rx/tx, so the switch is in a PAUSE storm.
- **What happens:** within about 2 s of the start, `napi/qdma0_eth` on CPU0 stops yielding. The watchdog
  reports "soft lockup - CPU#0 stuck for 22s", and `softlockup_panic=1` reboots the box. The box came
  back on slot B by itself both times, in about 60 s.
- **Traces** (ramoops): `gro_cell_poll` → `napi_complete_done` → `netif_receive_skb_list` →
  `br_handle_frame_finish`; the second time in `nft_do_chain`. Both under `napi_threaded_poll_loop` →
  `__local_bh_enable_ip` → `net_rx_action`.
- **Not a trigger:** the same flow at 8k pps, the 1 Gbit-offered HW-offloaded runs, and 64 B at 85k pps
  offered.
- **Likely cause:** something in the threaded NAPI / TX path under PAUSE never reschedules.
  `en75_qdma_rx_napi_poll` is budget-bounded, so the TX side (ring full under PAUSE) is the next place
  to look.
- **Why it matters:** any LAN host that sends routed traffic faster than 100 Mbit/s into a
  flow-controlled port can reboot the router. It needs a fix in econet_eth.
- **Interim mitigations to test:** `ethtool -A lan1 rx off tx off` (no PAUSE), or HW offload, which keeps
  the flow off the CPU.
- **Rule:** this was "two hangs on the same step", so overload tests stopped there.
