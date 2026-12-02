# G-2425G performance round 4

The board started on `dev-perf-round3`. The wired benchmarks used lan1 at
100 Mbit/s and QDMA moderation at 180 µs / 64 frames. The normal image is
`dev-perf-round4`. The PPE trial has its own image and a persistent off
switch. See [the round 3 results](perf-round3.md) for the previous package
and network defaults.

## Image defaults and controls

| Item | Normal image default | Off switch and evidence |
|---|---|---|
| WireGuard peer RX crypto | On. WireGuard sets threaded NAPI before registering every interface. The NAPI core creates the poll thread when the peer is added. | Write `0` to `/sys/module/wireguard/parameters/peer_rx_crypt` for the current boot. To disable threading too, write `0` to `/sys/class/net/<wg-device>/threaded` on each interface. Remove `peer_rx_crypt=1` from the board's `/etc/modules.d/wireguard` line for subsequent boots. |
| WireGuard peer TX crypto | Off. The stock parallel TX workers remain in use. | Peer TX gave 75.6 rather than 108.7 Mbit/s in the prior parallel-RX box-only P1 comparison. Keep `/sys/module/wireguard/parameters/peer_tx_crypt` at `0`. [Prior comparison](wg-offload.md) |
| QDMA traffic-control offload | Inapplicable to shipped SQM. Cake egress is a software root qdisc and ingress is cake on an IFB. The EcoNet driver handles ETS and HTB setup. | The existing hardware comparison at a 20 Mbit/s cap gave 7.8% average CPU and 2.3/2.5 ms median/p90 RTT for HW HTB with fq_codel, versus 7.4% and 0.5/0.8 ms with cake. No equal-latency CPU saving. For an existing manually configured hardware profile, remove its root qdisc before `ethtool -K eth0 hw-tc-offload off`. [QoS measurements](hw-accel.md#153-results-v-lan1-at-100-mbits-box-terminated-iperf3-box-tx--r) |
| PPE hardware NAT | Off in the normal image. On in the separate test image while `/etc/econet-ppe` contains `on`. | Test image only. Write `off` to `/etc/econet-ppe`, then reboot to use the ordinary Ethernet path. Cortex can select Software immediately for the firewall. The prior live module swaps lost LAN access. Earlier wired UDP hardware measurements were 85,000 pps delivered at about 1% CPU versus 62,000 pps at 38% aggregate CPU on the CPU path. [PPE measurements and failure history](hw-accel.md#8-ppe-hw-nat-port-econet-eth-patch-102) |
| IGMP/MLD snooping | On for an unset LAN bridge, with the built-in querier and IGMPv3/MLDv2 queries unless those fields are already configured. Explicitly configured snooping is preserved on upgrade. | Set Multicast Snooping to Off in Cortex Settings › Networks › LAN › Advanced. Cortex writes an explicit zero. Round 3's patched kernel passed the guarded wired gate below. Both radios were disabled, so the Wi-Fi IPv6 ND and mDNS gate remains untested. |
| EIP-93 crypto | Included as a kernel module and autoloaded at priority 09. The EN7528 kernel runs the basic crypto self-tests at algorithm registration. | When the driver is idle, `rmmod crypto_hw_eip93` returns selection to available software providers. Remove the package's EIP-93 entry in `/etc/modules.d` to skip its autoload on a subsequent boot. Earlier full self-tests passed for all 36 tested registrations. At 1,424 B, IPsec authenc SHA1/AES-CBC encryption was 44.8 MB/s with the engine, 7.5 MB/s in software. [EIP-93 results](hw-accel.md#7-eip-93-crypto-engine) |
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

## PPE trial and automatic recovery

The trial image shadows both automatic econet-eth entries and loads the
driver once in preinit after mounting the overlay and restoring saved
configuration. It passes `en75_ppe=1` for the ROM default `on` and zero
for any other value. Failsafe loads plain Ethernet and can assign the
preinit LAN address without the trial. Normal LAN reachability starts after
overlay mount in this variant. The image's first-boot UCI defaults set
both fw4 flow-offload flags when the PPE module parameter reads `Y`. fw4
probes the device list and falls back to a software flowtable if hardware
registration is unavailable.

The procd service starts after netifd. It gives br-lan roughly three
minutes to ping the LAN route's gateway, the usual .1 fallback, or learn
a reachable IPv4 neighbour. After a timeout it writes `off` atomically,
checks the persistent UBIFS overlay copy, writes
`/etc/econet-ppe-recovery.log`, and syncs. It checks for an idle phone
before calling `reboot -f`. A RAM-only overlay prevents the fallback
reboot, since it would lose the off switch. A reachable gateway can
satisfy the watchdog even if higher-layer traffic fails. The health
checks below cover those paths. Neither the service nor the checker
modifies boot flags directly.

The offline fixture passed ICMP success, reachable-neighbour success,
persistent timeout, RAM-overlay timeout, and active-call deferral. It
also confirmed the preinit module argument for on, off and invalid
settings. Run it on a build host with
`python3 tools/test/perf-round4/ppe-watchdog-offline.py`.
The watchdog's real LAN-loss and reboot path has not been exercised.

After the normal image passes, the coordinator may flash the PPE image
with owner approval. From the wired LAN client run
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

## Further performance work

| Item | Evidence and disposition |
|---|---|
| UCI compiler flags | Enable `-O2` with the existing MIPS32 choice. Round 3's six alternating pairs measured 653.77 ± 2.54 to 647.88 ± 3.83 CPU ms per 100 scratch `uci show` calls, paired difference −5.88 ± 4.61 ms and +2,080 Squashfs bytes. Remove `uci` from `CONFIG_PKG_O2` to revert on rebuild. The ubus, RRD and Asterisk comparisons did not establish an improvement. [Prior measurements](perf-round3.md#1-per-package--o2) |
| Devices view nlbw work | Keep interface counters for device throughput and skip the per-client bandwidth query in both the initial snapshot and refresh. Five browser pairs had 20 → 19 cold RPC calls with 28 HTTP requests in both arms. The 32-second steady sample had 61 → 60 RPC calls and 980 → 960 server CPU ms. The four pairs after the initial warm-up had server CPU savings of 30–40 ms per load. Readiness shifted by −7 to +44 ms in those four pairs. Revert the Devices commit to restore the bandwidth request. |
| RX copybreak and recycling | Existing econet_eth uses DMA-mapped page-pool fragments, `napi_build_skb` and `skb_mark_for_recycle`. Copybreak would add a payload copy to that path. It needs a small-packet comparison with allocation, recycling and IRQ counters, followed by an image-only trial if it improves. |
| TSO and SG | Current TX maps a linear skb and has measured checksum offload. EN7528 plain TCP TSO needs the descriptor and MSS setup plus scatter-gather lifetime handling and DSA tests. TSO cannot segment WireGuard ciphertext into authenticated datagrams. The 100 Mbit/s box-terminated control already reached 94 Mbit/s. [Hardware and control](chip-docs.md#54-ethernet-fe-ppe-qdma-beyond-hw-accelmd) |
| IRQ affinity and RPS | Keep softirq Ethernet NAPI and RPS mask `c`. Prior steering measurements found a lockup with the threaded Ethernet NAPI path and the current policy keeps RX stack work off the IRQ core's two VPEs. The reboot-safe IGMP change and the PPE test use that existing policy. [Steering and lockup](hw-accel.md#5-offload-toggles-and-steering) |
| Conntrack and flowtable | A read-only baseline sample had 38 entries, 29,696 buckets and a 29,696-entry cap. Autosizing has room for this workload. Flowtable changes need forwarded traffic under sustained concurrency to justify higher occupancy or shorter timeouts. |
| Other defaults | PPE counters and lookup-only RX hash already default on when the PPE provides metadata. The kernel speed-test engine uses the automatic path with userspace fallback. The optional performance-counter debug image, trace knobs and unsafe checksum trust mode stay out of the production path. No new persistent sysctl setting is justified. |

## Build and verification

Both image targets use the port diffconfig plus the ignored local
diffconfig. The PPE build layers `configs/variants/ppe/` over
`configs/files/` in a temporary OpenWrt files overlay. Only the PPE
build sets its dev release label and contains the watchdog. Each image
directory contains the sysupgrade binary, manifest, expanded OpenWrt
config and `SHA256SUMS`. Use the normal image for the first flash, then
run the separate PPE check with the trial image.

| Image | Sysupgrade bytes | Squashfs bytes | Sysupgrade SHA-256 |
|---|---:|---:|---|
| [Normal round 4](../../images/perf-round4/) | 16,107,787 | 12,320,768 | `7abdcb7e9841c5fe03b6c24d1bb2910f5c6571fbf292b49fbb06fc86d9aef2aa` |
| [PPE trial](../../images/perf-round4-ppe/) | 16,107,787 | 12,321,792 | `3b265aa210eec475ba6a2ccb32f49f1b69e1658e812d80ddb4260abace3744db` |

The two images use the same 3,775,510-byte kernel from OpenWrt
`e0434ecef9`. Both archive checksums passed and rootfs extraction
confirmed the WireGuard parameter, EIP-93 module and autoload entry,
IGMP and software-flow defaults, and the measured Cortex code. Only the
PPE image contains the deferred driver load, UCI hardware selection,
and enabled recovery service.
