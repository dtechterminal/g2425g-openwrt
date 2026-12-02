# VPN throughput benchmark (WireGuard, IPsec ESP)

Measures what the G-2425G can do as a VPN endpoint, and what it costs in CPU.
Results and analysis: `notes/research/vpn-bench.md`.

Three methods, from no network at all to the real wire:

| method | what runs where | needs on the box |
|---|---|---|
| **cryptobench** (`box-bench.sh crypto`) | kernel threads pinned to 1, 2 or 4 CPUs encrypt 1424 B packets in place (a 1400 B inner packet padded to the block size, as both ESP and WireGuard do): ChaCha20-Poly1305 through the library call WireGuard uses, and `authenc(hmac(sha1\|sha256),cbc(aes))` as ESP uses it. Crypto only, no stack. | `cryptobench.ko` built from the same tree as the running kernel; the authenc/cbc/sha kmods |
| **box-only** (`box-bench.sh only <tunnel>`) | two network namespaces on the box with a tunnel between them, iperf3 client in one, server in the other. **The box does both ends**: both encrypt and decrypt, both TCP stacks and both iperf3 processes. | iperf3; for IPsec an image with `CONFIG_XFRM` (kmod-ipsec4) and kmod-veth |
| **PC↔box** (`run-all.sh -p ...`) | tunnel from a user namespace on the PC (no root) to a namespace on the box over lan1; `rx` = PC→box (box decrypts), `tx` = box→PC (box encrypts). | as above, plus `encapsock` for IPsec |

Tunnels: `plain` (control, no crypto: veth when the image has it, else lo at
MTU 1420), `wg`, `ipsec-sha1` (ESP AES-CBC-128 + HMAC-SHA1-96), `ipsec-sha256`
(AES-CBC-128 + HMAC-SHA256-128). IPsec uses static `ip xfrm` SAs, no IKE
daemon.

Each case: TCP with 1 and 4 streams, then UDP (1360 B datagrams): the offered
rate steps up from 70% of the TCP rate. A step passes with loss ≤ 1%. Stepping
stops at the first loss > 1%, or once less than 90% of the offered rate arrives
(sender or path saturated), and the highest passing received rate is reported.
If 70% already loses, the rate steps down (50/35/20/10%) instead. One iperf3
UDP sender on the box tops out near 150 Mbit/s. CPU is per-CPU
`/proc/stat` on the box over the middle of each 10 s run (2 s omitted at
the start, 1 s spare at each end).

For a TCP-only WireGuard comparison, use
`run-all.sh -T -b wg -p "wg wg2" -c "" -l queue-test` with the same
box lock and package setup. The `wg2` case uses two independent PC
WireGuard interfaces, each with its own key, UDP socket and inner address.
Both peers connect to one WireGuard interface on the router. Two iperf3
clients start together, with one stream per peer in each direction. The
table reports aggregate receiver goodput and CPU over one shared interval.
The log includes each peer's receiver goodput. A four-stream `wg` run still
uses one peer. Add `-N` to run the temporary box WireGuard interfaces
with threaded NAPI. This setting disappears when the namespaces are removed.

## Output

`run-all.sh` writes `results/<label>-<time>.{results,table,log,lsmod}` and
prints the table:

```
case                       P   Mbit/s  loss%  CPU0      CPU1     CPU2     CPU3     total  /100Mb
wg tcp                     1    ...      -    busy(si)  ...                         sum   total per 100 Mbit/s
```

- `CPUn` = busy % of that CPU, softirq % in brackets;
- `total` = sum of the four (400 = every CPU busy);
- `/100Mb` = total CPU % per 100 Mbit/s of tunnel payload.
- For box-only rows, payload Mbit/s is counted once, but the CPU is both
  ends'. For cryptobench rows the "P" column is the CPU set and Mbit/s is
  the encryption rate.

The CPU topology is 2 cores × 2 VPEs: CPU0/1 share core 0's pipeline, CPU2/3
core 1's. The cryptobench sets `0`, `0,1`, `0,2` and `0-3` show how much a second VPE on
the same core adds compared with the second core.

## Setup (once)

PC, no root: `tools/bench/vpn/pc-tools.sh` builds pasta (passt), wg and
iperf3 (each only if it is not already on PATH), plus `encapsock`, into
`~/.cache/vpnbench/bin`. The PC kernel must allow WireGuard and xfrm in a
user-owned netns (`unshare -rn ip link add x type wireguard` works);
`run-all.sh` checks this and skips the PC cases if not.

Box helpers, built from the OpenWrt tree:

```
flock .build.lock tools/bench/vpn/build.sh     # cryptobench.ko + encapsock
```

`cryptobench.ko` only loads on a kernel built from the same tree
(vermagic), so rebuild it after building the image under test.

## Run: before (image of 2026-12-01: no XFRM, EIP-93 node off, RPS off)

```
cd <repo>
export BOX_SSH="ssh -o BatchMode=yes root@192.168.1.254"     # or the ow helper
flock .box.lock sh -c '
  tools/bench/vpn/box-pkgs.sh install iperf3 libiperf3 kmod-crypto-hash kmod-crypto-aead \
      kmod-crypto-null kmod-crypto-manager kmod-crypto-hmac kmod-crypto-sha1 \
      kmod-crypto-sha256 kmod-crypto-cbc kmod-crypto-authenc
  tools/bench/vpn/run-all.sh -l before
  tools/bench/vpn/box-pkgs.sh remove'
```

On this image the IPsec cases print `SKIP: kernel has no XFRM`. That is
expected, because the IPsec baseline is the cryptobench rows.

## Run: after (combined image)

The image must be built with (see `vpn-bench.md` §6):
`kmod-ipsec4` (selecting it makes the kernel `CONFIG_XFRM=y`; that cannot be
added later as a module), `kmod-crypto-echainiv` (ESP's IV generator for CBC),
`kmod-veth`, `kmod-crypto-hw-eip93`, and the RPS/econet_eth changes. ip-full
is needed only if ip-tiny lacks `ip xfrm` (`box-bench.sh check` tells).

```
flock .build.lock tools/bench/vpn/build.sh          # rebuild cryptobench.ko for the new kernel
flock .box.lock sh -c '
  tools/bench/vpn/box-pkgs.sh install iperf3 libiperf3 [ip-full] [missing crypto kmods]
  # 1. CPU only: EIP-93 driver not loaded (rmmod crypto_hw_eip93 if it autoloaded)
  tools/bench/vpn/run-all.sh -l after-cpu
  # 2. EIP-93: load it, check it is selected, then rerun IPsec + cryptobench
  ssh root@box "modprobe crypto-hw-eip93; grep -A3 eip93 /proc/crypto"
  tools/bench/vpn/run-all.sh -l after-eip93 -b "plain ipsec-sha1 ipsec-sha256" -p "ipsec-sha1 ipsec-sha256"
  tools/bench/vpn/box-pkgs.sh remove'
```

`box-bench.sh check` (run at the start of every `run-all.sh`) records the
econet_eth module and its last `hwaccel-step` line, `rps_cpus`, the EIP-93 DT
status and which driver serves `authenc(...)`. Compare runs only when those
match what you meant to test.

## Safety

- Everything is created under `vb*` names (netns `vbA vbB vbP`, links
  `vbwg* vbv*`, SPIs `0x7b0001-4`, test nets 10.97/10.98/10.99.0.0/24) and
  removed by an EXIT trap on the box, including when the ssh session drops.
  `run-all.sh` also calls `box-bench.sh cleanup` on exit.
- The PC↔box IPsec case adds 10.98.0.1/32 to the box's `lo` and a /32 route
  for the run (removed on exit). Nothing touches uci, firewall, DHCP, Wi-Fi
  or the default route.
- WireGuard keys and ESP keys are generated per run in `/tmp/vpnbench*`
  (mode 700) on both ends and deleted at exit; ESP keys reach the box on
  stdin, not argv.
- `box-pkgs.sh remove` restores `apk list -I` exactly and unloads only
  unused modules that its own packages shipped.
- Take the box lock for the whole run; several agents share the box.
