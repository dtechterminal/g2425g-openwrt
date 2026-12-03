# G-2425G performance round 4

The board started on `dev-perf-round3`. The wired benchmarks used lan1 at
100 Mbit/s and QDMA moderation at 180 µs / 64 frames. The normal image is
`dev-perf-round4`. Since `dev-ppe-default` (2026-12-02) the PPE is on by
default in every image, with a persistent off switch and automatic
recovery (below). See [the round 3 results](perf-round3.md) for the previous package
and network defaults.

## Image defaults and controls

| Item | Normal image default | Off switch and evidence |
|---|---|---|
| WireGuard peer RX crypto | On. WireGuard sets threaded NAPI before registering every interface. The NAPI core creates the poll thread when the peer is added. | Write `0` to `/sys/module/wireguard/parameters/peer_rx_crypt` for the current boot. To disable threading too, write `0` to `/sys/class/net/<wg-device>/threaded` on each interface. Remove `peer_rx_crypt=1` from the board's `/etc/modules.d/wireguard` line for subsequent boots. |
| WireGuard peer TX crypto | Off. The stock parallel TX workers remain in use. | Peer TX gave 75.6 rather than 108.7 Mbit/s in the prior parallel-RX box-only P1 comparison. Keep `/sys/module/wireguard/parameters/peer_tx_crypt` at `0`. [Prior comparison](wg-offload.md) |
| QDMA traffic-control offload | Inapplicable to shipped SQM. Cake egress is a software root qdisc and ingress is cake on an IFB. The EcoNet driver handles ETS and HTB setup. | The existing hardware comparison at a 20 Mbit/s cap gave 7.8% average CPU and 2.3/2.5 ms median/p90 RTT for HW HTB with fq_codel, versus 7.4% and 0.5/0.8 ms with cake. No equal-latency CPU saving. For an existing manually configured hardware profile, remove its root qdisc before `ethtool -K eth0 hw-tc-offload off`. [QoS measurements](hw-accel.md#153-results-v-lan1-at-100-mbits-box-terminated-iperf3-box-tx--r) |
| PPE hardware NAT | On by default since `dev-ppe-default`, while `/etc/econet-ppe` contains `on` (the ROM default). It recovers by itself from a hang or lost LAN (see below). | Write `off` to `/etc/econet-ppe`, then reboot to use the ordinary Ethernet path. Cortex can select Software immediately for the firewall. The prior live module swaps lost LAN access. Earlier wired UDP hardware measurements were 85,000 pps delivered at about 1% CPU versus 62,000 pps at 38% aggregate CPU on the CPU path. [PPE measurements and failure history](hw-accel.md#8-ppe-hw-nat-port-econet-eth-patch-102) |
| IGMP/MLD snooping | On for an unset LAN bridge, with the built-in querier and IGMPv3/MLDv2 queries unless those fields are already configured. Explicitly configured snooping is preserved on upgrade. | Set Multicast Snooping to Off in Cortex Settings › Networks › LAN › Advanced. Cortex writes an explicit zero. Round 3's patched kernel passed the guarded wired gate below. Both radios were disabled, so the Wi-Fi IPv6 ND and mDNS gate remains untested. |
| EIP-93 crypto | Included with its CBC dependency and autoloaded at priority 09. The EN7528 kernel runs basic crypto self-tests at registration. IPsec authenc keeps the hardware default while standalone AES-CBC selects software due to the measured short-request cost. | When the driver is idle, `rmmod crypto_hw_eip93` returns selection to available software providers. Remove the package's EIP-93 entry in `/etc/modules.d` to skip its autoload on a subsequent boot. Earlier full self-tests passed for all 36 tested registrations. At 1,424 B, IPsec authenc SHA1/AES-CBC encryption was 44.8 MB/s with the engine, 7.5 MB/s in software. [EIP-93 results](hw-accel.md#7-eip-93-crypto-engine) |
| Software flow offload, QDMA RX moderation, packet steering | Keep the existing defaults. The firewall's first-upgrade default selects software offload for an unset choice. QDMA moderation is 180/64 and RPS is on the second core. | Choose Off in Cortex for flow offload, use `ethtool -C eth0 rx-usecs 100 rx-frames 64` for the legacy moderation during the current boot, or disable packet steering in the network globals and reload packet steering. The board hook sets 180/64 for all steering modes. [Round 3 flow and moderation results](perf-round3.md#5-staged-defaults) |

### Guarded wired snooping test

With the existing 730 kernel patch, the known group's lan1 MDB entry showed
`permanent offload`. Each arm sent 2,000 UDP frames at 500 pps.

| Arm | eth0 CPU RX delta | lan1 TX delta |
|---|---:|---:|
| Static lan1 MDB entry | +2,056 | +26 |
| Unregistered control group | +2,064 | +28 |

The two TX deltas are consistent with background traffic. The earlier
unpatched known-group result was +70 CPU RX against +2,062 for the
unregistered group. The guard was running before the first mutation. The
original bridge sysfs settings and network config SHA-256 matched after
cleanup, and the guard had exited before its directory was removed. The
default changes existing configurations whose LAN bridge snooping setting is
unset. [Wired method and Wi-Fi test](hw-accel.md#122-live-test-temporary-2026-12-01-runtime-sysfs-only-uci-untouched-auto-revert-armed-at-600-s)

### Live qualification at 180/64

The coordinator flashed the initial normal image, r38665+37. The post-boot checks
found no kernel warning, PPE off, the phone service up and 0 active calls,
and 101,352 KiB available memory. The bridge reported snooping and querier
on with IGMPv3 and MLDv2. fw4 had a software flowtable on lan1–lan4.
Conntrack had 54 entries against 29,696 buckets and the same entry limit.
Two freshly created WireGuard interfaces each reported `threaded=1`
and had a peer NAPI thread. The image module read `Y` for peer RX crypto
and `N` for peer TX crypto.

Each image ran three TCP matrices with
`tools/bench/vpn/run-all.sh -T -b wg -p 'wg wg2' -c ''` and its own
defaults. The iperf3 binary and library were staged in RAM. CPU cost is
the sum across four VPEs normalized to 100 Mbit/s. The figures are
means ± sample standard deviation.

| TCP run | Goodput, round 3 → 4, Mbit/s | CPU% per 100 Mbit/s, round 3 → 4 |
|---|---:|---:|
| Box-only, 1 stream | 104.2 ± 3.5 → 123.0 ± 3.0 | 320 ± 9 → 235 ± 6 |
| Box-only, 4 streams | 96.2 ± 3.9 → 120.3 ± 0.3 | 352 ± 9 → 251 ± 6 |
| PC → box, 1 stream | 90.1 ± 0.2 → 89.2 ± 1.3 | 310 ± 4 → 225 ± 38 |
| PC → box, 4 streams | 90.0 ± 0.1 → 90.0 ± 0.3 | 331 ± 12 → 242 ± 33 |
| Box → PC, 1 stream | 89.5 ± 0.4 → 90.0 ± 0.1 | 227 ± 6 → 198 ± 3 |
| Box → PC, 4 streams | 88.7 ± 1.6 → 90.1 ± 0.1 | 249 ± 15 → 224 ± 7 |
| PC → box, 2 peers | 90.0 ± 0.2 → 90.1 ± 0.0 | 370 ± 4 → 320 ± 37 |
| Box → PC, 2 peers | 90.1 ± 0.1 → 90.1 ± 0.0 | 249 ± 6 → 232 ± 10 |

Peer RX stays on. Box-only P1 goodput rose 18% and P4 rose 25%.
The single-stream Ethernet RX arm used 27% less CPU per delivered byte,
with one placement yielding 87.7 Mbit/s while the other two gave
89.9 and 90.1 Mbit/s. All two-peer RX runs sustained 90.1 Mbit/s.

Twelve fresh connections per suite fetched the LuCI login. All returned
the expected HTTP 403 with an 8,096-byte login page.

| TLS suite | Handshake, round 3 → 4, ms | Total, round 3 → 4, ms |
|---|---:|---:|
| TLS 1.2 ECDHE-ECDSA-AES128-GCM-SHA256 | 47.17 ± 0.69 → 46.92 ± 0.57 | 133.74 ± 0.77 → 134.63 ± 5.41 |
| TLS 1.3 TLS_AES_128_GCM_SHA256 | 51.06 ± 1.12 → 50.25 ± 0.89 | 138.09 ± 1.71 → 137.13 ± 2.14 |

LuCI uses the userspace mbedTLS ustream provider. The observed TLS timing
changes are each below 1 ms. WireGuard's ChaCha20-Poly1305 uses the kernel
crypto library. The kernel config excludes kTLS, dm-crypt, fscrypt, UBIFS
authentication, MACsec, XFRM userspace support and AF_ALG. The Wi-Fi
software CCMP/GCMP path asks for synchronous transforms. On the flashed
image the radio interfaces were down.

The userspace OpenSSL EVP harness fetched the same AES-GCM and
ChaCha20-Poly1305 ciphers on the live image. CPU time per record stayed
within the run-to-run spread of the earlier optimized OpenSSL build.

| EVP record | Previous optimized build, µs | Round 4 boot with EIP-93, µs |
|---|---:|---:|
| AES-128-GCM, 1 KiB | 156.39 ± 4.00 | 158.05 ± 2.24 |
| AES-128-GCM, 16 KiB | 2,235.11 ± 54.89 | 2,216.94 ± 27.27 |
| ChaCha20-Poly1305, 1 KiB | 62.67 ± 1.68 | 62.83 ± 2.91 |
| ChaCha20-Poly1305, 16 KiB | 711.12 ± 18.32 | 710.64 ± 18.84 |

The boot reported 32/32 EIP-93 registrations as `selftest: passed`.
The idle reference counts for hardware CBC, SHA-256 and HMAC-SHA256 were
each one, the registration reference. An explicit kernel CBC allocation
probe then exposed a missing dependency. Both the generic and EIP-93 CBC
transform allocations returned `-ENOENT` with the initial image. EIP-93
needs the generic CBC template when it opens its short-request fallback.
Patch 0038 makes the CBC module a package dependency so it enters both
images and its autoload file sorts before EIP-93.

The packaged CBC module was added temporarily in RAM to the live round 4
boot. Both transforms allocated and completed two one-second sweeps per
direction with one request in flight. Values are means in MB/s.

| Block size, bytes | Encrypt software | Encrypt EIP-93 provider | Decrypt software | Decrypt EIP-93 provider |
|---:|---:|---:|---:|---:|
| 16 | 8.35 | 7.79 | 7.50 | 7.02 |
| 64 | 11.44 | 11.25 | 11.10 | 10.85 |
| 256 | 12.78 | 12.60 | 12.54 | 12.43 |
| 512 | 12.95 | 12.94 | 12.83 | 12.96 |
| 1,024 | 13.15 | 18.70 | 13.07 | 17.80 |
| 1,424 | 13.07 | 17.32 | 13.02 | 16.89 |
| 4,096 | 13.25 | 39.12 | 13.19 | 40.07 |
| 8,192 | 13.16 | 50.76 | 13.25 | 51.22 |

The EIP-93 cipher sends AES-128 requests through 512 B to its software
fallback. Its extra dispatch cost was about 7% at 16 B, while the
hardware improved throughput at the larger sizes. Patch 0039 marks
only standalone EIP-93 AES-CBC as internal on EN7528. Generic
`cbc(aes)` allocations can then instantiate the software template from
the first call. The hardware implementation remains available to
internal tests and authenc keeps priority 1500. The temporary CBC and
tcrypt modules, VPN namespaces and scratch files were gone at the final
check. The out-of-tree tcrypt probe left the kernel's diagnostic taint
bit set until reboot.

## PPE default and automatic recovery

The PPE first shipped in a separate trial image (`configs/variants/ppe`,
`dev-ppe-recover`). After the on-box tests below it moved into
`configs/files`, so every image has it on by default.

Both automatic econet-eth entries are shadowed. `lib/preinit/05_wait_lan`
loads the driver at the start of preinit. UBI is already attached then, so
it mounts `rootfs_data` (looked up by name in `/sys/class/ubi`) read-only,
reads `upper/etc/econet-ppe` (on the first boot after a sysupgrade the copy
in `sysupgrade.tgz`, otherwise the ROM default `on`), sets or checks the
latch, unmounts, and loads econet-eth with `en75_ppe=1` only for `on`. A
volume that won't mount or remount read-write, or `failsafe=` on the kernel
command line, means plain Ethernet for that boot. A PPE insmod that has not
returned after 300 s reboots, and the latch then turns the PPE off.

On the first boot after a sysupgrade, fstools sees the new overlay in its
"pending" state and deletes its contents in `mount_root`, latch included
(seen on the box). `lib/preinit/81_g2425g_ppe_latch` sets the latch again
once the overlay is mounted.

`uci-defaults/96-g2425g-ppe` sets both fw4 flow-offload flags once, on
the first boot that loads the PPE; on boots without it the script changes
nothing and exits 1, so it stays in `/etc/uci-defaults` until one does. It
leaves an explicit `flow_offloading=0`, or a `flow_offloading_hw` that is
already set, alone. Its marker `system.@system[0].g2425g_ppe_default`, also
set by every Cortex flow offloading choice, keeps a Cortex Software or Off
choice over sysupgrades, including one made before the first PPE boot. A
stock LuCI Software choice made before then can't be told from the unset
default and is switched to hardware. fw4 probes the device list and falls
back to a software flowtable if hardware registration is unavailable.

**Early SSH.** econet-eth now loads at ~6 s and early SSH listens at ~8.5 s.
Stock `run_init` removed the preinit address from lan1 at ~13 s and netifd
only put it on br-lan at ~27 s, so port 22 first accepted at ~33 s (also
true of the earlier image that loaded the driver after `mount_root`).
`15_early_ssh` now overrides `preinit_ip_deconfig` in dev images: lan1 keeps
the address until br-lan has one (at most 180 s). Measured on the box: port
22 first accepted at 20.2 s, on both an unclean and a clean reboot. That is
lan1's link: it came up at 1 Gbit/s at 11.2 s, dropped, and only held once
it fell back to 100 Mbit/s at 19.5 s (the bench cable). Release images keep
the stock teardown.

The procd service starts after netifd while the PPE is loaded, or when it
was requested and econet-eth did not load at all (that is recovered 180 s
after the start), and runs for the whole boot (procd respawns it). Each
check needs a TCP connection on port 53, 80 or 443 to the default gateway
(br-lan's first) or an upstream DNS server; a ping reply is not enough,
because an earlier PPE wedge still answered ICMP but passed no TCP or UDP.
With neither target there is nothing to check and no clock runs. A failed
check counts as a wedge only with fresh evidence that the gateway is up:
it answers a ping, or ARP for its neighbour entry, which the watchdog
flushes first (an old REACHABLE entry outlives a gateway that has gone by
up to ~45 s). Without that it counts as an outage. With no good check
within 180 s of the first wedge check, or for 60 s after the last good one
(uptime seconds), it recovers. One outage check between wedge checks keeps
that clock; a second clears it, so a gateway rebooting through an L2
outage gets 60 s once it is back. No good check for 900 s recovers too,
outage or not. Recovery writes `off` atomically to `/etc/econet-ppe`,
checks the persistent UBIFS copy, appends the reason to
`/etc/econet-ppe-recovery.log` and syncs; `flow_offloading_hw` stays set
and fw4 falls back to the software flowtable. It waits at most 10 min for a
phone call to end, then calls `reboot -f`, with sysrq `b` as the fallback.
It reboots even when the off switch cannot be saved. `echo on >
/etc/econet-ppe; reboot` brings hardware NAT back.

Not validated on the box: the ARP and ping timing behind the wedge/outage
split (neighbour flush, a 3 s ping covering three ARP solicitations), and
how long real upstream routers answer ARP but not TCP while they boot. A
gateway that answers ARP or ping but no TCP for 60 s is treated as a
wedge.

The preinit hook also keeps a latch. `/etc/econet-ppe.running` is created
before every boot that loads the PPE and removed only by the service's
`shutdown()` on a clean shutdown or reboot (`K10`); a plain stop or restart
leaves it. `lib/preinit/81_g2425g_ppe_latch` and the service's start set it
again whenever the PPE runs and it is missing. If a boot finds the latch set with PPE
on, the previous PPE boot ended in a hang, panic, hardware watchdog reset
(airoha-wdt, 30 s; `softlockup_panic=1`, `panic=3`), forced reboot or power
cut, so it turns the PPE off before loading econet-eth. A latch left with
PPE off is cleared, so switching back on works. Without a persistent
overlay the PPE is not loaded. Neither the service nor the checker
modifies boot flags directly.

`python3 tools/test/perf-round4/ppe-watchdog-offline.py` runs the
offline cases with stub commands: the watchdog (healthy, never up, lost,
intermittent, RAM overlay, phone calls, DNS targets, no target, no driver,
outages, a lingering neighbour entry, outage turning into a wedge,
wedge/outage flapping, a target that vanishes and returns failing), the
init script and latch, the preinit decision, and that the PPE file names
agree across files. `make -C tools/test/flow-offload host-uci` builds a
host uci from OpenWrt's `dl/`, and then
`tools/test/flow-offload/ppe-default-test.sh` runs `96-g2425g-ppe` against
scratch uci directories (on the box it uses `/sbin/uci`).

**On the box (2026-12-02, image `dev-ppe-recover`):**
- First boot: PPE loaded (`en75_ppe=Y`), slot B committed, DNS and the
  LuCI login worked, and `ppe-firstboot.py` saw 2,337 hairpin UDP replies
  with an `[HW_OFFLOAD]` conntrack entry.
- Unclean reboot (`reboot -f`, standing in for a hang or power cut): the
  next boot logged "previous PPE boot did not shut down cleanly" and came
  up with PPE off. A clean reboot afterwards kept PPE on.
- TCP from the box to the gateway dropped by a temporary nft rule, ping
  left open (the earlier wedge): the watchdog turned PPE and the hardware
  flowtable off and rebooted 69 s after the block. The box came back
  healthy with PPE off and the latch clear, and turning PPE back on worked.
  A 10 min guard would have removed the rule and rebooted otherwise.

**Default-on image (`dev-ppe-default`, 2026-12-02):** first boot healthy
with PPE on, `flow_offloading_hw=1` and the default marker set;
`ppe-firstboot.py` saw 2,365 hairpin replies with `[HW_OFFLOAD]`. An
unclean reboot turned the PPE off on the next boot, and a clean reboot
after switching it back on kept it on. That forced reboot landed 43 s
after the voice service loaded the FXS stack, so its crash guard
(`/etc/g2425g-voice/fxs-load-attempt`, cleared after 60 s up) kept the
phone line down until `/etc/init.d/g2425g-voice retry`. The watchdog now
clears that marker before its `reboot -f` when `/dev/en75xx-fxs0` exists
(in the image since `dev-ppe-early`).

**Early-loader image (`dev-ppe-early`, 2026-12-03):** the upgrade boot came
up with PPE on and the latch re-armed after fstools' wipe. An unclean reboot
turned the PPE off through the early loader; switching it back on and a
clean reboot kept it on. No kernel warnings. 31 offline cases pass.

From the wired LAN client run
`BOX_SSH=<ssh-helper> tools/test/perf-round4/ppe-firstboot.py` after the
boot-health marker appears. The checker takes the shared lock, checks
ping and SSH, verifies DNS and the LuCI login, checks fw4's hardware
flowtable, and looks for an exact `[HW_OFFLOAD]` conntrack tuple on a
bidirectional UDP hairpin. It installs temporary NAT rules for that
tuple only, uses the fw4 forward hook and deletes the rules on exit.
If the trial has already recovered, the check fails at the module
parameter and the recovery log records the decision. This test needs the
wired client's firewall to allow the incoming UDP on its ephemeral
listener port.

In isolated Linux namespaces the same NAT tuple and default forward rule
returned 8/8 UDP replies through a software flowtable. The hardware flag
and conntrack `[HW_OFFLOAD]` still require the actual router.

## Further performance work

| Item | Evidence and disposition |
|---|---|
| UCI compiler flags | Enable `-O2` with the existing MIPS32 choice. Round 3's six alternating pairs measured 653.77 ± 2.54 to 647.88 ± 3.83 CPU ms per 100 scratch `uci show` calls, paired difference −5.88 ± 4.61 ms and +2,080 Squashfs bytes. Remove `uci` from `CONFIG_PKG_O2` to revert on rebuild. The ubus, RRD and Asterisk comparisons did not establish an improvement. [Prior measurements](perf-round3.md#1-per-package--o2) |
| Devices view nlbw work | Keep interface counters for device throughput and skip the per-client bandwidth query in both the initial snapshot and refresh. Five browser pairs had 20 → 19 cold RPC calls with 28 HTTP requests in both arms. The 32-second steady sample had 61 → 60 RPC calls and 980 → 960 server CPU ms. The four pairs after the initial warm-up had server CPU savings of 30–40 ms per load. Readiness shifted by −7 to +44 ms in those four pairs. Revert the Devices commit to restore the bandwidth request. |
| RX copybreak and recycling | Existing econet_eth uses DMA-mapped 2,048-byte page-pool fragments, `napi_build_skb` and `skb_mark_for_recycle`. The pool's device sync range is a full page. On MIPS the CPU sync helper does a post-DMA cache flush only when the CPU requires one, so shortening that helper's length alone does not establish a saving. Compare retaining and rearming short-packet buffers against the current path using small-packet CPU, sync and recycling counts in an image trial. |
| TSO and SG | Current TX maps one linear skb. The vendor EN7528 path puts MSS in the TCP checksum field, sets QDMA word 1 bit 28, chains payload descriptors and reserves room for the next scatter-gather packet. A port needs to preserve the current BQL and queue wake behavior and verify DSA tagging, IPv4 and IPv6 TCP in an image. The 100 Mbit/s box-terminated control already reached 94 Mbit/s, so measure CPU per byte as well as goodput. [Vendor QDMA path](https://github.com/Sirherobrine23/airoha_kernel/blob/83fc64e197ba81758c38054245335d4d81ea7816/drivers/net/ethernet/airoha/airoha_eth.c#L4164-L4177) |
| IRQ affinity and RPS | Keep softirq Ethernet NAPI and RPS mask `c`. Prior steering measurements found a lockup with the threaded Ethernet NAPI path and the current policy keeps RX stack work off the IRQ core's two VPEs. The reboot-safe IGMP change and the PPE test use that existing policy. [Steering and lockup](hw-accel.md#5-offload-toggles-and-steering) |
| Conntrack and flowtable | A read-only baseline sample had 38 entries, 29,696 buckets and a 29,696-entry cap. Autosizing has room for this workload. Flowtable changes need forwarded traffic under sustained concurrency to justify higher occupancy or shorter timeouts. |
| Other defaults | PPE counters and lookup-only RX hash already default on when the PPE provides metadata. The kernel speed-test engine uses the automatic path with userspace fallback. The optional performance-counter debug image, trace knobs and unsafe checksum trust mode stay out of the production path. No new persistent sysctl setting is justified. |

### Cortex pages that were unavailable in round 3

Four read-only Chromium pairs used the same live round 3 backend and alternated
the older assets and the shipped round 3 assets. The figures are means. Server
CPU includes uhttpd, rpcd and ubusd through the 2.3-second post-readiness
window. The separate Devices bandwidth experiment above changes the round 4
image.

| Page | Readiness, ms | HTTP requests | RPC calls | Response bytes | Server CPU, ms |
|---|---:|---:|---:|---:|---:|
| Clients | 1,356 → 1,449 | 38 → 37.5 | 20 → 20 | 622,643 → 623,166 | 1,073 → 1,075 |
| Devices | 1,406 → 1,415 | 28 → 28 | 20 → 20 | 612,480 → 612,998 | 1,078 → 1,073 |
| Settings overview | 1,411 → 1,330 | 32 → 31.8 | 28 → 15 | 643,110 → 618,770 | 1,125 → 1,040 |

One Clients and one Settings readiness sample differed from their
respective pair by more than 350 ms. The Settings RPC count was identical
within each arm and confirms the narrower Settings request path in the
shipped code. Clients and Devices used the same number of cold calls with
the two asset versions.

## Build and verification

Both image targets use the port diffconfig plus the ignored local
diffconfig. At the time, the PPE build layered `configs/variants/ppe/` over
`configs/files/` in a temporary OpenWrt files overlay. Only the PPE
build sets its dev release label and contains the watchdog. Each image
directory contains the sysupgrade binary, manifest, expanded OpenWrt
config and `SHA256SUMS`. Use the normal image for the first flash, then
run the separate PPE check with the trial image.

| Image | Sysupgrade bytes | Squashfs bytes | Sysupgrade SHA-256 |
|---|---:|---:|---|
| [Normal round 4](../../images/perf-round4/) | 16,107,787 | 12,321,792 | `e6c7d55fd30c27f2a2939f270980e5d22009f2d2cf5219d0396c12f2f1591e6b` |
| [PPE trial](../../images/perf-round4-ppe/) | 16,107,787 | 12,322,816 | `07c1c110cf49c239066425acc34383ae830da51714fe12137d992142e60ba6d8` |

The two images use the same 3,775,275-byte kernel from the build at
OpenWrt `05417728e9`. Both archive checksums passed. Rootfs extraction
confirmed the WireGuard parameter, the EIP-93 module, the CBC module and
their autoload entries, the IGMP and software-flow defaults, and the
measured Cortex code. Only the PPE image contains the deferred driver
load, UCI hardware selection, and enabled recovery service. The install
manifest has exactly one addition from the earlier round 4 build,
`kmod-crypto-cbc`. Comparing the 32 algorithm templates in the packaged
EIP-93 driver found only the intended internal flag change. All authenc
template bytes matched.

The MIPS UCI binary from the normal image passed scratch fixtures for
unset, explicit Off and explicit On snooping. The PPE UCI script set
both flow flags only for a loaded PPE. The Cortex VLAN fixtures passed.

The normal image with the two CBC fixes still needs an authorized boot
check. On that boot, verify that CBC is loaded from the image, the
EIP-93 standalone CBC entry is internal, and an ordinary `cbc(aes)`
allocation selects the software provider. The coordinator's separate,
owner-approved PPE flash remains the hardware NAT gate.
