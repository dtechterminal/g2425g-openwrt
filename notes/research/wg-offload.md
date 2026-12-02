# WireGuard on the Nokia G-2425G

One established box-only TCP stream rose from 99.3–99.6 to
118.8–121.1 Mbit/s with decryption in threaded peer NAPI and parallel TX.
Adding QDMA interrupt coalescing at 500 µs / 64 frames on Ethernet gave
89.8 Mbit/s single-peer receive at 184 CPU% per 100 Mbit/s and 32.5%
busiest-VPE headroom. The same-boot stock-queue control at 100 µs / 64
frames used 322 CPU% per 100 Mbit/s with 1% headroom. Hardware batches
Ethernet interrupts. The MIPS CPUs perform ChaCha20-Poly1305.

## Data path and controls

Kernel patch 731 for the EcoNet target lets WireGuard's ordered per-peer
receive poll authenticate and decrypt a packet before it applies the existing
replay window, endpoint and allowed-IP checks and passes the inner skb to
GRO. This removes the device-wide decrypt ring and its worker wakeup from
the selected path. Each queue entry records which consumer owns its crypto,
so old and new entries can coexist when the mode changes. NAPI still charges
each packet to its poll budget. The separate TX experiment encrypts the
segmented skb list in the existing ordered peer transmit worker.

Both switches default to zero. They operate on the WireGuard module across
namespaces. Threaded NAPI is a Linux setting per interface. To use the RX
mode on this build, configure the peers first and run these commands on the
router, substituting the actual interface name for `wg0`.

```sh
echo 1 > /sys/class/net/wg0/threaded
echo 1 > /sys/module/wireguard/parameters/peer_rx_crypt
echo 0 > /sys/module/wireguard/parameters/peer_tx_crypt
```

Threading gives each configured peer a schedulable NAPI thread. This matters
when the receive poll would otherwise compete with the sender or input stack
on one VPE. Repeat the interface setting when recreating the device. All
three controls are volatile. To restore the stock queue behavior at runtime
from the above settings, use the following commands.

```sh
echo 0 > /sys/module/wireguard/parameters/peer_rx_crypt
echo 0 > /sys/module/wireguard/parameters/peer_tx_crypt
echo 0 > /sys/class/net/wg0/threaded
```

The hand-loaded module lived in RAM. The guarded swap checked that the
image module had zero references, started an independent session on the
router with its input and output detached, checked its guard PID from the
PC, then replaced only WireGuard. The guard allowed 150 seconds for a new
SSH connection to verify the new module. On timeout it would reload the
module from `/rom/lib/modules/$(uname -r)/`, with reboot as its fallback.
The next ordinary boot of the test router loads its original image module.
The dev image includes patch 731 in its regular WireGuard module with the two
new paths opt-in.

## Measurements

All TCP rates below are receiver goodput. CPU cost is the sum of busy
percentages across four VPEs times 100 divided by Mbit/s. Headroom is
100 minus the busiest VPE's busy percentage. The router reported Linux
6.18.66 and r38665+31, RPS mask `c`, and a 100 Mbit/s LAN link.
The historical baseline records r38665+32. [VPN benchmark §7](vpn-bench.md#7-after-r3866532-rps-on-cpus-2-3-wireguard-only-2026-12-02). The comparisons below also use controls on the same boot.
The PC ran its stock kernel WireGuard inside a user-owned network namespace.
Two-peer tests used distinct keys, UDP sockets and inner addresses on the PC,
two concurrent iperf3 processes and one WireGuard device on the router.

### Same peer on the 100 Mbit/s Ethernet link

The same open tunnel ran through five settings and then the same settings
in reverse order. Each direction ran twice per setting. The frame threshold
was 64 throughout. The cells show mean **Mbit/s / cpu% per 100 Mbit/s /
busiest-VPE headroom (%)**. The IRQ column counts econet Ethernet interrupts
over the complete receiver test, including warm-up and the two SSH reads.
CPU samples cover the middle 6 seconds. Scheduling and hash placement can
differ between new tunnels, hence the same-peer comparison.

| Receive path | QDMA µs | NAPI | PC → router | Router → PC | RX-run IRQs |
|---|---:|---|---:|---:|---:|
| Parallel workers | 100 | Softirq | 88.2 / 322 / 1 | 89.9 / 232 / 21 | 138,030 |
| Peer poll | 100 | Softirq | 75.9 / 200 / 2 | 88.8 / 194 / 10 | 131,188 |
| Peer poll | 500 | Softirq | 89.9 / 160 / 1 | 89.8 / 171 / 21.5 | 55,416 |
| Peer poll | 500 | Threaded | 89.8 / 184 / 32.5 | 89.7 / 179 / 39.5 | 60,472 |
| Peer poll | 100 | Threaded | 87.3 / 221 / 6 | 90.0 / 208 / 29 | 132,298 |

At 500 µs the QDMA delivered the threaded single-peer RX run with about
54% fewer interrupts than at 100 µs. Moving decryption into NAPI with the
100 µs default was enough to reduce work per byte, but its softirq variant
lost throughput in this placement. The combined threaded / 500 µs setting
sustained line rate and left about one third of the busiest VPE idle. The
historical §7 one-stream RX and TX costs were 331 and 229. Busiest-VPE
headroom was 5% for RX and 41% for TX in §7.

### Two concurrent peers

The same two clients and the same two server addresses stayed up while the
settings changed in forward and reverse order. Each cell gives aggregate
receiver Mbit/s, CPU% per 100 Mbit/s and busiest-VPE headroom (%), averaged
over two runs. The final column lists the minimum of 15 idle tunnel pings
in each run. Those pings include the PC namespace and pasta.

| Decrypt / NAPI | QDMA µs | PC → router | Router → PC | Idle minimum RTT, ms |
|---|---:|---:|---:|---:|
| Stock / softirq | 100 | 90.0 / 390 / 3 | 90.1 / 260 / 28.5 | 0.731, 0.744 |
| Stock / softirq | 500 | 90.0 / 358 / 9.5 | 90.2 / 258 / 31 | 1.161, 1.128 |
| Peer / threaded | 100 | 90.1 / 352 / 11 | 90.2 / 235 / 37 | 0.709, 0.700 |
| Peer / threaded | 500 | 90.1 / 293 / 17.5 | 90.2 / 214 / 41.5 | 1.100, 1.125 |

With peer RX and 500 µs, both peers received about 45 Mbit/s concurrently. With threaded RX,
increasing moderation from 100 to 500 µs raised the measured idle RTT floor
by about 0.4 ms. The hardware setting applies to the shared Ethernet path.
The router's original 100 µs / 64 frame setting was restored after each
trial batch.

### Queue placement and repeatability

The first sweep created fresh peers per setting. QDMA used 100 µs / 64
frames and all peer NAPI polls ran in softirq. Each cell below gives
Mbit/s followed by CPU% per 100 Mbit/s. P1 and P4 use one peer with one
or four TCP streams. The last two columns use two peers simultaneously.

| Crypto consumer | Box P1 | Box P4 | PC RX P1 | PC TX P1 | Two peers RX | Two peers TX |
|---|---:|---:|---:|---:|---:|---:|
| Stock parallel RX and TX | 108.7 / 316 | 101.8 / 340 | 84.3 / 321 | 89.4 / 180 | 90.1 / 354 | 90.1 / 209 |
| Peer RX, parallel TX | 120.5 / 234 | 123.4 / 241 | 90.1 / 212 | 90.0 / 208 | 90.1 / 263 | 90.3 / 229 |
| Parallel RX, peer TX | 75.6 / 348 | 72.6 / 364 | 89.8 / 315 | 73.7 / 232 | 90.0 / 379 | 90.2 / 244 |
| Peer RX and TX | 90.7 / 196 | 78.4 / 251 | 89.6 / 233 | 83.0 / 289 | 90.0 / 381 | 89.8 / 232 |

Each 8-second measurement followed a 2-second warm-up and used a 4-second CPU sample.
Peer IDs affect the serial TX worker's CPU. Changing PC sockets can also
change RPS placement. In a second box-only trial we kept the same peers,
socket pair, MTU and route for all seven 10-second runs. A single bulk
stream crossed the tunnel. The table lists all runs, with CPU samples over
the middle 6 seconds.

| Box-only queue mode | Mbit/s | CPU% per 100 Mbit/s | Busiest-VPE headroom |
|---|---:|---:|---:|
| Stock, before and after | 99.6, 99.3 | 363, 362 | 0%, 0% |
| Peer RX in softirq, parallel TX | 48.3, 48.8 | 383, 369 | 0%, 0% |
| **Peer RX in threaded NAPI, parallel TX** | **118.8, 121.1** | **237, 235** | **4%, 4%** |
| Peer RX in threaded NAPI, peer TX | 89.1 | 219 | 0% |

The unthreaded RX trial cut the number of busy CPUs but concentrated work
on one VPE. Giving the decrypting poll a thread recovered throughput and
lowered CPU cost. The optional ordered TX mode remains disabled in the
tested operating profile.

## Hardware, segmentation and forwarding

- The EN7528 QDMA already provides RX interrupt moderation and Ethernet
  checksum support. Patch 104 can use the PPE flow hash for RPS when the
  descriptor identifies a PPE lookup. RPS schedules a CPU after DMA and
  NAPI receive. The GPL driver maps completion sources to IRQ banks. Its
  bank mapping alone does not supply a verified flow-to-RX-ring classifier
  for EN7528. Hardware RSS and single-peer striping remain unverified. [GPL
  QDMA implementation](https://github.com/Sirherobrine23/airoha_kernel/blob/83fc64e197ba81758c38054245335d4d81ea7816/drivers/net/ethernet/airoha/airoha_eth.c)
- The Ethernet RX path and WireGuard's decrypted inner RX path already use
  `napi_gro_receive`. On transmit, WireGuard segments inner GSO packets
  before assigning each segment its own nonce and tag. Its outer UDP socket
  in this kernel has no WireGuard GRO receive callback. The GPL EN7528 TSO
  path accepts plain TCPv4/v6. Its descriptor bit cannot segment ciphertext
  into authenticated WireGuard datagrams. There is no measured gain here for
  TSO, outer UDP GRO/GSO or a new DSP implementation. [GPL TSO feature
  checks](https://github.com/Sirherobrine23/airoha_kernel/blob/83fc64e197ba81758c38054245335d4d81ea7816/drivers/net/ethernet/airoha/airoha_tso.c)
- A separate router-only forwarding test sent TCP from a WireGuard namespace
  through a routing namespace to a third namespace over veth, an Ethernet
  stand-in. The temporary nftables software flowtable covered both ingress
  devices. Conntrack showed zero offloaded matching connections in the
  control and two with the flow rule (iperf3 opens control and data
  connections). Goodput was 91.5 and 93.2 Mbit/s, respectively. The physical
  switch and PPE were outside this path. This establishes software offload
  eligibility for the inner flow. Accelerating unrelated hardware-routable
  LAN/WAN flows is a separate use of the PPE. The first and last local UDP
  hops and the WireGuard transform still require the CPU. The namespace,
  veth module and temporary firewall table were removed after the test.
- IPv6 inner TCP delivered 96.6 Mbit/s while both kernel switches changed
  under load on the box. IPv6 pings with payloads of 0, 1, 15, 16, 17,
  1279 and 1372 bytes passed. The measured wire interoperability case used
  a stock Linux client and IPv4 outer UDP. The device-side cipher and packet
  format are standard WireGuard throughout.

## Where the saved CPU went

A separate same-peer PC → router TCP run used the hrtimer sampler from
[hw-accel §4.4](hw-accel.md#44-where-the-remaining-cpu-goes), 1 kHz per
VPE for 6 seconds in the middle of each transfer. Both settings carried
90.1 Mbit/s. Percentages below use all kernel-mode samples, including idle,
so these are shares of sampled time across the four VPEs. The sampler
recorded 23,748 and 23,759 kernel samples, respectively.

| Sampled function | Upstream queues | Peer RX, parallel TX, ordinary NAPI |
|---|---:|---:|
| `finish_task_switch` | 8.7% | 3.1% |
| `queue_work_on` | 2.8% | 0.9% |
| `process_one_work` | 1.5% | 0.3% |
| `handle_softirqs` | 4.9% | 1.0% |
| `chacha_crypt_arch` | 9.2% | 6.7% |
| `poly1305_blocks` | 2.6% | 2.1% |
| `default_idle_call` | 23.2% | 55.7% |

The scheduling and workqueue sample reductions are consistent with removing
the cross-CPU decrypt handoff. The ChaCha and Poly1305 machine code was the
same in both runs.

## Reproduce and revert

Use the PC tools, router package setup and box lock described in the
[benchmark README](../../tools/bench/vpn/README.md). With the two kernel
parameters set as above, run the following inside the lock.

```sh
tools/bench/vpn/run-all.sh -N -T -b wg -p 'wg wg2' -c '' -l wg-peer-rx-threaded
```

A fresh run of this command with the restored 100 µs moderation delivered
123.0 Mbit/s box-only with one stream and 124.5 with four streams. Single-peer
PC RX delivered 89.8 Mbit/s at 274 CPU% per 100 Mbit/s and 4% busiest-VPE
headroom. PC TX delivered 90.1 at 199 CPU% per 100 Mbit/s and 37% headroom.

For the corresponding control, set both parameters to zero and omit
`-N`. For a hardware moderation trial, record `ethtool -c eth0` first,
apply `ethtool -C eth0 rx-usecs 500 rx-frames 64` for the batch and
restore the recorded values in the cleanup trap. The setting affects all
traffic sharing that QDMA. The tested image default was 100 µs / 64 frames.
The driver also handles TX-done interrupts on the measured IRQ, so the
interrupt totals include more than RX completions.

The OpenWrt change is commit `115dc80999` on `nokia-g2425g`. The port
exports it in patch 0033 at `564ae7e`. The `-N` harness option is in
`bc1c854`. The local dev build uses the same expanded config as
`dev-f71f6bb67e`, including the owner's local packages. Its sysupgrade
file is in `images/dev-564ae7e26c/` with SHA-256
`a1743e8bba9497336dcca0e8999b8e6d460ebd619ed7ea8bd3b124cb6b8aba7d`.
The extracted root filesystem contained the expected dev release stamp,
bootflag helper and both boolean WireGuard module parameters. Hardware
tests used the hand-loaded module. The image awaits a separate boot test.

At the end of the trial the live router reported boot healthy, the
`dev-f71f6bb67e` release stamp, peer RX enabled and peer TX disabled.
QDMA was back at 100 µs / 64 frames. The test namespaces and WireGuard
interfaces had been removed. The installed package list and set of loaded
module names matched the pre-benchmark snapshot. The hand-loaded WireGuard
module remained in RAM and the original on-disk module kept its original
SHA-256.
