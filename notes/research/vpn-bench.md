# VPN throughput on the G-2425G: WireGuard and IPsec, baseline

Status: 2026-12-02. Baseline ("before") on the 2026-12-01 image; WireGuard "after" on r38665+32 in §7; the "after" run is for the combined
image (RPS spread, EIP-93 enabled, kernel with XFRM). Tools: `tools/bench/vpn/` (README there has
exact usage). Evidence tags as elsewhere: **[V]** measured/verified on this box, **[I]** inference.

## 1. Summary

- **WireGuard, PC↔box over lan1: line rate (~90 Mbit/s) in both directions [V].** It costs
  **275 cpu%/100Mb when the box decrypts** (PC→box TCP) and **197 when it encrypts** (box→PC TCP).
  That is about 1.6-2x the cost of plain box TCP (`hw-accel.md` §4.5). On the decrypt side **CPU0 is at
  98-99% busy (75-87% softirq)** at 90 Mbit/s, because all RX lands on CPU0 (`rps_cpus` = 0). So this
  image has no headroom above ~100 Mbit/s for a box-terminated WireGuard tunnel. WireGuard's own
  decrypt workers already spread over CPU1-3 (30-66% each).
- **WireGuard, box-only (box does both ends): 101-107 Mbit/s at 340-375% busy, all four CPUs**,
  320-370 cpu%/100Mb [V]. The same box moves 622-865 Mbit/s of plain TCP over a 1420-MTU loopback.
- **ChaCha20-Poly1305 is not the limit.** The MIPS asm does **293 Mbit/s on one VPE and 603 Mbit/s on
  all four** (1424 B, encrypt) [V]. At 107 Mbit/s each way, crypto is roughly 70 of the 343 busy points
  in the box-only run. The rest is packet handling: WireGuard's queues and workers, UDP
  encapsulation and the stack.
- **The second VPE of a core adds almost nothing to crypto**: +2% (ChaCha), +11% / +7% (AES-CBC+HMAC)
  [V]. The second core doubles it. For compute-bound work this box is **two cores, not four
  CPUs**, and a "busy" VPE whose sibling is also busy runs at about half speed. Read the per-CPU
  columns with that in mind.
- **IPsec: no tunnel numbers on this image.** The running kernel has **no `CONFIG_XFRM`**
  (`/proc/net/xfrm_stat` absent, `ip xfrm` unsupported). XFRM is a vmlinux bool, so kmod-ipsec4 cannot be
  hand-installed; the "after" image must be built with it (§6). The CPU baseline is the cryptobench
  ceiling: **ESP AES-CBC-128 + HMAC-SHA1 54 Mbit/s per core, 121 Mbit/s on all four; + HMAC-SHA256 59 /
  127 Mbit/s** [V], within 10% of `hw-accel.md` §7.3 tcrypt (7.5 / 7.6 MB/s = 60 / 61 Mbit/s). The EIP-93
  does 358 / 317 Mbit/s at that size, 6.6x / 5.4x one core and ~3x all four.
- **The PC end needs no root** [V]: the PC kernel (7.3) allows WireGuard and xfrm inside an
  unprivileged user + network namespace, and pasta connects it to the LAN. WireGuard was measured this way.
  The IPsec variant (ESP-in-UDP 4500 through pasta, static SAs) ran end to end in a two-namespace PC
  simulation (ping + iperf3 through ESP-in-UDP). On the box it waits for an XFRM kernel.

## 2. Image under test and what it can run

Image of 2026-12-01 (`6.18.66 #0 SMP Tue Dec 1 12:48:59 2026`), booted on slot B. It had been
**power-cycled minutes before the runs** (all three sessions ran 7-18 min after boot) after the box
stopped answering TCP/UDP for ~40 min. `box-bench.sh check` at the start of every session [V]:

| item | value |
|---|---|
| econet_eth | the image module (`/lib/modules`, loaded at boot; no `hwaccel-step` test module since the power cycle) |
| `eth0 rps_cpus` | `0`: all RX on CPU0 (econet_eth IRQ 26 counts only on CPU0) |
| XFRM / `ip xfrm` | **no** / no (ip-tiny; would need ip-full too) |
| veth | no (`kmod-veth` not built) |
| `ip netns` (ip-tiny) | yes |
| WireGuard | `kmod-wireguard` + `wireguard-tools` in the image (`g2425g-test.diffconfig`) |
| EIP-93 | DT node `disabled`, no driver loaded |
| crypto in use | `chacha20poly1305-lib` (MIPS asm ChaCha20/Poly1305); `authenc(hmac-sha1-lib,cbc(ecb(aes-generic)))`, `authenc(hmac-sha256-lib,cbc(ecb(aes-generic)))` |

Hand-installed for the runs and removed afterwards (`box-pkgs.sh`): `iperf3 libiperf3` and
`kmod-crypto-authenc kmod-crypto-cbc kmod-crypto-sha1 kmod-crypto-sha256`. The other crypto kmods were
already installed. After each session `apk list -I` and the lsmod set were identical to before [V].

## 3. Method

- **cryptobench** (`tools/bench/vpn/cryptobench/`): a kernel module that encrypts 1424 B packets in
  place in one kernel thread per CPU of a CPU set, for 4 s, and prints the aggregate rate. `alg=wg`
  calls `chacha20poly1305_encrypt_sg_inplace()`, the function WireGuard's encrypt worker uses (MIPS asm
  ChaCha20 and Poly1305 here). Otherwise it allocates an AEAD by name, ESP-shaped: 8 B assoc, 16 B IV,
  96-bit (SHA-1) or 128-bit (SHA-256) ICV, 8 requests in flight per thread. That is the
  `authenc(hmac(sha1),cbc(aes))` transform ESP uses, minus the echainiv IV wrapper. CPU sets `0`,
  `0,1` (both VPEs of core 0), `0,2` (one VPE on each core) and `0-3`. No stack, no copies: a ceiling.
- **box-only**: two network namespaces on the box with the tunnel between them; iperf3 client in
  one, server in the other, both on the box. WireGuard needs no veth: both wg links are created in the
  init netns, so their UDP sockets stay there and talk over 127.0.0.1. Then each link moves into its own
  netns, which is how the kernel's wireguard selftest is set up. IPsec uses a veth pair and static
  `ip xfrm` SAs. The box does **both ends** of every byte (encrypt + decrypt, two TCP stacks, two
  iperf3 processes), so the box-only Mbit/s is roughly half of what one end could do.
- **PC↔box** over lan1 (100 Mbit/s link, see `hw-accel.md` §2): the PC end lives in an unprivileged
  user + network namespace (`unshare -rn`) with pasta (passt) giving it the host's address. The PC
  kernel allows `ip link add type wireguard` and `ip xfrm state add` in a userns-owned netns [V], so
  the PC side is kernel WireGuard/xfrm, not a userspace implementation. pasta only carries TCP/UDP/ICMP,
  so IPsec goes as ESP-in-UDP 4500 (`encap espinudp`), with a small `encapsock` helper holding the
  UDP_ENCAP socket on each end. The box end is a netns `vbP` (WireGuard, same birthplace trick so
  fw4 never sees the inner traffic), or for IPsec a /32 on `lo` plus a /32 route, both removed at exit.
  `rx` = PC→box (box decrypts), `tx` = box→PC (box encrypts).
- CPU: per-CPU `/proc/stat` on the box over the middle 6 s of each 10 s iperf3 run (as in
  `hw-accel.md`). `total` = sum of four CPUs (400 = all busy); `/100Mb` = total per 100 Mbit/s of
  tunnel payload. UDP: 1360 B datagrams, rate stepped up from 70% of the TCP result until loss > 1%
  (or < 90% delivered); the last passing rate is reported.

## 4. Baseline results (before)

Columns: busy % per CPU (softirq % in brackets) over the middle 6 s of a 10 s run; `total` = sum
(400 = all busy); `/100Mb` = total per 100 Mbit/s. CPU0/1 = core 0, CPU2/3 = core 1. Raw files:
`tools/bench/vpn/results/` (gitignored); tables reproduced here.

### 4.1 cryptobench: crypto ceiling, 1424 B, encrypt, 4 s, no stack [V]

| transform (selected driver) | 1 VPE (CPU0) | 2 VPEs, one core (0,1) | 2 cores (0,2) | all four (0-3) | per core, cpu%/100Mb |
|---|---|---|---|---|---|
| ChaCha20-Poly1305 (`chacha20poly1305-lib`, WireGuard's call) | **293** Mbit/s | 300 | 594 | **603** | 34 |
| ESP AES-CBC-128 + HMAC-SHA1-96 (`authenc(hmac-sha1-lib,cbc(ecb(aes-generic)))`) | **54** | 60 | 119 | **121** | 185 |
| ESP AES-CBC-128 + HMAC-SHA256-128 (`authenc(hmac-sha256-lib,cbc(ecb(aes-generic)))`) | **59** | 63 | 124 | **127** | 170 |
| *for comparison: EIP-93, `hw-accel.md` §7.3 tcrypt, 1420 B, 8 in flight* | sha1 **358**, sha256 **317** (one engine, CPU free while it works) | | | | |

### 4.2 Box-only: tunnel between two netns on the box, **box does both ends** [V]

| case | P | Mbit/s | CPU0 | CPU1 | CPU2 | CPU3 | total | /100Mb |
|---|---|---|---|---|---|---|---|---|
| plain, lo MTU 1420 (control) TCP | 1 | 621.9 | 3(0) | 4(0) | 92(8) | 75(5) | 174 | 28 |
| plain UDP¹ | 1 | 149.6 | 0(0) | 2(0) | 100(33) | 48(0) | 150 | 100 |
| plain TCP | 4 | 864.8 | 93(7) | 93(6) | 100(5) | 100(9) | 386 | 45 |
| plain UDP | 4 | 172.0 | 63(13) | 62(12) | 72(15) | 71(14) | 268 | 156 |
| **WireGuard TCP** | 1 | **107.1** | 66(0) | 99(50) | 90(2) | 88(0) | 343 | **320** |
| WireGuard UDP (loss 0.11%) | 1 | 89.9 | 83(1) | 91(26) | 75(0) | 75(0) | 324 | 360 |
| **WireGuard TCP** | 4 | **101.3** | 67(0) | 100(54) | 88(3) | 86(0) | 341 | **337** |
| WireGuard UDP (loss 0.14%) | 4 | 101.2 | 81(0) | 100(29) | 95(1) | 98(0) | 374 | 370 |
| IPsec ESP sha1 / sha256 | – | **skipped: no CONFIG_XFRM** | | | | | | |

¹ One iperf3 UDP sender on this CPU tops out at ~150 Mbit/s (CPU2 100%), so the plain UDP rows measure
iperf3, not the path. UDP steps for WireGuard: 1 stream 74/90 pass, 107 offered → 98.7 received, 8% loss;
4 streams 101 pass, 116 → 3.2% loss.

### 4.3 PC↔box over lan1 (100 Mbit/s link), PC end in an unprivileged userns netns [V]

`rx` = PC→box (the box decrypts and receives), `tx` = box→PC (the box encrypts and sends).

| case | P | Mbit/s | CPU0 | CPU1 | CPU2 | CPU3 | total | /100Mb |
|---|---|---|---|---|---|---|---|---|
| **WireGuard rx TCP** | 1 | 90.1 | **98(80)** | 33(0) | 59(0) | 58(0) | 248 | **275** |
| WireGuard rx UDP (0.29% loss) | 1 | 89.7 | 91(75) | 27(0) | 48(0) | 53(0) | 219 | 244 |
| WireGuard rx TCP | 4 | 90.2 | **99(87)** | 41(0) | 60(0) | 66(0) | 266 | 295 |
| WireGuard rx UDP | 4 | 90.0 | 97(78) | 38(0) | 40(0) | 45(0) | 220 | 244 |
| **WireGuard tx TCP** | 1 | 90.0 | 75(56) | 30(0) | 28(0) | 44(0) | 177 | **197** |
| WireGuard tx UDP² | 1 | 91.3 | 18(3) | 25(0) | 15(0) | 24(0) | 82 | 90 |
| WireGuard tx TCP | 4 | 90.1 | 80(63) | 38(0) | 44(0) | 54(0) | 216 | 240 |
| WireGuard tx UDP | 4 | 90.0 | 51(17) | 39(0) | 39(0) | 67(0) | 196 | 218 |
| IPsec ESP (NAT-T) | – | **skipped: box has no CONFIG_XFRM** | | | | | | |

All rates are at the lan1 wire limit (UDP: 99 Mbit/s offered → 91 received, 8% loss = the link). So the
metric is CPU. ² An outlier: offered 108 Mbit/s into a 100 Mbit/s link, so the box dropped at the
qdisc. The 4-stream row (218) is the representative UDP TX cost.

Reference costs without a tunnel, same box and link (`hw-accel.md` §4.5/§5.1, image driver, RPS off): TCP
RX 140-170, TCP TX 85-94, UDP RX 98, UDP TX 93 cpu%/100Mb.

## 5. Expected vs measured, and what it means

| question | expected (before measuring) | measured | verdict |
|---|---|---|---|
| ChaCha20-Poly1305 per VPE | MT7621-class 1004Kc with the MIPS asm: a few hundred Mbit/s [I] | 293 Mbit/s (36.6 MB/s) | as expected |
| scaling to "4 CPUs" | ~2x (two cores, MT gives little on ALU-bound code) [I] | 2.06x (603); the second VPE adds 2-11% | confirmed: plan in cores, not VPEs |
| HMAC-SHA1+AES-CBC per VPE | tcrypt §7.3: 7.5 MB/s = 60 Mbit/s | 54 Mbit/s (6.8 MB/s) | consistent (in place, IV rewrite per op) |
| HMAC-SHA256+AES-CBC | 7.6 MB/s = 61 | 59 | consistent; SHA-256 is not slower here |
| PC→box WireGuard | line rate, CPU0-bound because RPS is off | 90 Mbit/s, CPU0 98-99% (si 75-87%) | confirmed; CPU0 is the wall |
| box-only WireGuard | crypto-bound ≈ 293/2 ≈ 150 Mbit/s per direction (both ends on one box) | 101-107 Mbit/s, all CPUs busy | **lower**: packet handling, not crypto, is the cost |
| IPsec CPU-only tunnel | 54-59 Mbit/s per core of crypto, ESP decrypts inline on the RX CPU | not runnable (no XFRM) | estimate only (below) |

**Where WireGuard's CPU goes.** In the PC→box TCP run, 275 cpu%/100Mb splits roughly as follows: the
plain RX stack is ~140-170 (`hw-accel.md`), decrypting 100 Mbit/s is ~34 (cryptobench, one VPE), and the
remaining ~70-100 is WireGuard's per-packet machinery. That covers UDP receive and handoff to the
per-CPU decrypt workers (round-robin over all online CPUs), the ordered RX queue and its NAPI, and
cache traffic between cores. The box-only run says the same: 320-337 per 100 Mbit/s for both ends,
of which crypto (encrypt + decrypt) is ~68 and the plain stack 28-45.

**Why RPS matters for WireGuard, and why it is not everything.** WireGuard spreads its crypto itself:
CPU1-3 are 30-66% busy even with `rps_cpus` = 0. What stays on CPU0 is everything before the hand-off:
econet_eth NAPI, IP/UDP receive, the WireGuard receive path up to queueing, and the TCP ACK path for
`tx`. That is the 75-87% softirq on CPU0, and it is what saturates first. RPS `e` moves the IP/UDP
receive (and so the WireGuard enqueue) to CPU1-3 per outer flow. A single WireGuard peer is **one outer
UDP flow**, so RPS gives it **one** other CPU, not three. Expect CPU0 to drop to ~25-40% and one of
CPU1-3 to take the load. That unblocks rates above 100 Mbit/s but does not parallelise one tunnel's
receive path. Total cpu%/100Mb may even rise 6-25%, as RPS did for box TCP in `hw-accel.md` §5.1.

**Extrapolated ceilings (this image, CPU only) [I].** One box-terminated WireGuard tunnel: about 100
Mbit/s into the box (CPU0-bound, measured at the wire limit with no headroom) and roughly 150-200 Mbit/s
out of it (177-216 busy points at 90 Mbit/s, if spread). With RPS in the after image, ~130-180 Mbit/s
into the box, limited by the busier core. Routed WireGuard (LAN client → tunnel → WAN) adds
forwarding/NAT on top and will be lower. **WireGuard can't go much above ~200 Mbit/s on this SoC
whatever the steering**: it is bounded by two in-order cores, not by the cipher.

**IPsec ESP before the EIP-93 [I].** With software crypto, ESP decrypts synchronously in the receiving
softirq: no worker spread. With RPS off that is CPU0, so a PC→box ESP tunnel on a kernel with XFRM would
peak near 54 Mbit/s × the share of CPU0 left after the RX stack: **~30-45 Mbit/s, CPU0 at 100%,
about 350-450 cpu%/100Mb**. RPS cannot split one SA either: the outer flow is one hash. Outgoing ESP
encrypts on the sending CPU.

**IPsec with the EIP-93 [I, from §7.3].** The engine does 358 / 317 Mbit/s at 1420 B (sha1/sha256)
asynchronously, more than the CPU's 121-127 Mbit/s on all four VPEs and far more than one core. On the
100 Mbit/s lan1 link the after run should show **ESP at line rate with cpu%/100Mb close to the plain stack
(~140-180 RX) plus a few tens for the driver**, far below WireGuard's 275. With a gigabit link the
limit becomes the RX stack on whichever CPU takes the outer flow, not the engine. **On this SoC,
EIP-93 IPsec should cost less CPU than WireGuard at equal throughput.** WireGuard's cipher on two cores
(603 Mbit/s) is faster than the engine, but WireGuard pays the per-packet overhead that the CPU here
cannot afford.

## 7. After: r38665+32 (RPS on CPUs 2-3), WireGuard only (2026-12-02)

Image r38665+32 (kernel built 2026-12-01 18:06): `eth0 rps_cpus` = `c` (CPUs 2-3, the other core; see
`hw-accel.md` §5.1), RX coalescing 100 µs / 64, PPE off, EIP-93 not loaded. Still **no `CONFIG_XFRM`**,
so no IPsec rows, and cryptobench was skipped (crypto is unchanged; its module would need a rebuild for
this kernel). Same scripts and link: `run-all.sh -l after-r32-wg -b "plain wg" -p "wg" -c ""`, with iperf3
hand-installed and removed (`apk list -I` and lsmod identical afterwards) [V].

### 7.1 PC↔box over lan1 (100 Mbit/s): before → after

| case | P | Mbit/s | CPU0 before → after | busiest CPU after | total before → after | /100Mb before → after |
|---|---|---|---|---|---|---|
| **WireGuard rx TCP** (box decrypts) | 1 | 90.1 → 90.1 | **98(80) → 83(41)** | CPU2 95(75) | 248 → 298 | 275 → 331 |
| WireGuard rx TCP | 4 | 90.2 → 90.1 | **99(87) → 86(39)** | CPU2 98(77) | 266 → 311 | 295 → 345 |
| WireGuard rx UDP | 4 | 90.0 → 90.0 | 97(78) → 75(32) | CPU2 92(71) | 220 → 261 | 244 → 290 |
| **WireGuard tx TCP** (box encrypts) | 1 | 90.0 → 90.1 | 75(56) → 59(35) | CPU0/2 59 | 177 → 206 | 197 → 229 |
| WireGuard tx TCP | 4 | 90.1 → 90.3 | 80(63) → 62(36) | CPU2 72(45) | 216 → 237 | 240 → 262 |
| WireGuard tx UDP | 4 | 90.0 → 90.0 | 51(17) → 60(17) | CPU3 69 | 196 → 224 | 218 → 249 |

(The 1-stream RX UDP row passed at 75.6 Mbit/s after vs 89.7 before: one step at 90 lost 0.5-1% and the
stepper stops at the first failing step. The 4-stream row reached 90.0 with 0% loss.)

### 7.2 Box-only (box does both ends): before → after

| case | P | Mbit/s before → after | total before → after | /100Mb before → after |
|---|---|---|---|---|
| WireGuard TCP | 1 | 107.1 → 105.3 | 343 → 349 | 320 → 331 |
| WireGuard TCP | 4 | 101.3 → 95.9 | 341 → 346 | 337 → 361 |
| WireGuard UDP | 4 | 101.2 → 94.3 | 374 → 371 | 370 → 393 |

### 7.3 What it shows

- **The CPU0 wall is gone, as predicted in §5.** The receive softirq moved: CPU0 softirq fell from 75-87%
  to 32-41%, and CPU2 now carries 71-77%. A single WireGuard peer is one outer UDP flow, so RPS hands it
  to **one** CPU of the other core, which is now the busiest (92-98%).
- **Total CPU per Mbit/s went up 15-20%** (RX TCP 275 → 331, TX TCP 197 → 229). The packet now crosses
  cores (CPU0 NAPI → CPU2 IP/UDP/WireGuard enqueue → the per-CPU decrypt workers), which costs cache
  traffic and an IPI per batch. On a 100 Mbit link that is the price of the headroom: no CPU is pinned
  at 99% any more, so the box can take other load (routing, Wi-Fi, the web UI) while the tunnel runs.
- **The headroom at 90 Mbit/s is now on CPU2 (92-98%)**, so the box-terminated WireGuard ceiling stays
  near 100 Mbit/s for **one** peer. Several peers (several outer flows) spread over CPUs 2 and 3; a
  single peer above 100 Mbit/s would need the econet_eth RX itself spread (RSS-like multi-queue, which
  this QDMA has only as 4 IRQ banks, `chip-docs.md` §5.4) or the per-packet work cut.
- Box-only runs are within noise of before (both ends on one box already used every CPU).
- **Takeaway:** keep RPS (CPU0 is free for everything else, one stuck CPU no longer stalls the box), but
  it is not a WireGuard speed-up. Per-packet cost, not crypto, remains the limit (§5).

## 6. "After" checklist (combined image)

The combined image must be **built** with these. `CONFIG_XFRM` is a bool in vmlinux and cannot be
hand-installed later:

| package | why |
|---|---|
| `kmod-ipsec4` (pulls `kmod-ipsec`: authenc, cbc, hmac, sha1, echainiv, des, md5, deflate, `kmod-iptunnel4`) | selecting it is what makes the kernel `CONFIG_XFRM=y`, `XFRM_USER`, `INET_ESP`; ESP for CBC allocates `echainiv(authenc(...))` |
| `kmod-crypto-sha256` | the HMAC-SHA256 case |
| `kmod-crypto-hw-eip93` | EIP-93 driver (`=m` already; with the DT node now `okay`, installing it autoloads it) |
| `kmod-veth` | box-only IPsec (two netns over veth) and the `plain-veth` control |
| `kmod-wireguard`, `wireguard-tools` | already in `g2425g-test.diffconfig` |
| `ip-full` (only if `box-bench.sh check` says `ip xfrm: no`) | ip-tiny may lack the xfrm object |

Hand-installed for the run only (`box-pkgs.sh`): `iperf3 libiperf3`. Rebuild `cryptobench.ko`
against the new tree (`tools/bench/vpn/build.sh`) before the run.

Runs, in order (same box lock session, nothing else loaded):

1. `box-bench.sh check`: `econet_eth` must be the image module (`hwaccel-step: idle, module=image`),
   `eth0 rps_cpus` must show the spread (expected `e`), `xfrm: yes`, `veth: yes`, `eip93 DT node: okay`.
2. **CPU-only IPsec + WireGuard with RPS**: `run-all.sh -l after-cpu` with the EIP-93 driver **not**
   loaded (`rmmod crypto_hw_eip93` if it autoloaded). That gives the RPS effect on WireGuard and the
   real CPU IPsec numbers, which the baseline could only estimate from cryptobench.
3. **EIP-93**: `modprobe crypto-hw-eip93`, then check that it is actually selected:
   `grep -A3 eip93 /proc/crypto` must list `authenc(hmac(sha1),cbc(aes))` and
   `authenc(hmac(sha256),cbc(aes))` with drivers `authenc(hmac(sha1-eip93),cbc(aes-eip93))` and
   `authenc(hmac(sha256-eip93),cbc(aes-eip93))` at priority 1500 (the software template instances in
   the baseline were `authenc(hmac-sha1-lib,cbc(ecb(aes-generic)))`). After the first ESP packet,
   `grep -B2 -A3 echainiv /proc/crypto` should show the `echainiv(...)` instance with an eip93
   driver underneath. The cryptobench rows print the selected driver in brackets. If they still say
   `aes-generic`/`sha1-lib`, the engine is not in use. Then
   `run-all.sh -l after-eip93 -b "plain ipsec-sha1 ipsec-sha256" -p "ipsec-sha1 ipsec-sha256"`, and
   compare the CPU per 100 Mbit/s with step 2. Also check that the eip93 line in `/proc/interrupts` is counting.
4. If lan1 is still at 100 Mbit/s, the PC rows only give CPU cost. Box-only and cryptobench give
   the ceilings.
5. What to compare against this baseline:
   - WireGuard rx (PC→box): CPU0 busy/softirq (98-99 / 75-87 here) should fall to ~25-40% with one of
     CPU1-3 taking the outer flow; cpu%/100Mb (275-295) may stay the same or rise up to ~25%.
   - WireGuard box-only (101-107 Mbit/s): should not change much. It is bound by both cores, not by
     steering.
   - cryptobench `authenc` rows after `modprobe crypto-hw-eip93`: driver in brackets must say `eip93`.
     Expect ~300-360 Mbit/s whatever the CPU set (one engine), with CPU well below 100% per thread.
   - IPsec PC↔box with EIP-93 vs CPU-only: cpu%/100Mb, and CPU0 softirq. §5 predicts ~350-450 CPU-only
     vs ~150-220 with the engine at the lan1 limit.
