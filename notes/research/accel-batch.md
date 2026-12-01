# Acceleration batch: combined dev image (2026-12-01)

Status: **flashed 2026-12-02 01:02 IST** (dev image r38665+32, sha256 `8e0eafc3…3840`, the +31 build plus
the netifd SMT-sibling RPS change; `/etc/openwrt_release` still reads +31 because base-files was not rebuilt).
The owner approved it. Settings were kept; a `sysupgrade -b` copy is in `backups/pre-r32-*` (gitignored).
One image carries every item of the `chip-docs.md` §6 plan that was worked on in this batch, plus the
econet_eth (patches 104-110, steering) and EIP-93 work done alongside. Post-flash results are in §3.1.

## 1. The image

| | Before (on the box: r38665+16, built 2026-12-01 18:39 IST) | Accel batch (r38665+31) |
|---|---|---|
| Sysupgrade image | 15,360,267 B | **15,483,147 B** (+120 KiB) |
| Kernel (LZMA, HDR2 limit 0x5f0000 = 6,225,920 B) | 3,593,610 B | 3,594,446 B (+836 B; 2.6 MB headroom) |
| `root.squashfs` | 11,754,174 B | 11,881,498 B (+124 KiB) |
| factory.bin (kernel padded to 7 MiB + UBI, limit 34816 KiB) | 20,447,232 B | 20,578,304 B (+1 erase block; 15 MB headroom) |
| Overlay (UBI `rootfs_data`) | 8.3 MB, 7.7 MB free (measured on the box after the 18:41 IST sysupgrade) | **~8.2 MB estimated**: the rootfs volume grows by one LEB. Not measured. `cortex-speedtest`/`cortex-latency` move from the overlay into squashfs, which frees some overlay space on the owner's box |

- Built from `configs/g2425g-test.diffconfig` + the owner's `configs/local.diffconfig` (Asterisk built in),
  `make defconfig`, `make -j`. `configs/debug.diffconfig` is **not** included: no perf, no
  `PERF_EVENTS`.
- Built from openwrt branch `nokia-g2425g` at `5b66ce54c2` (31 commits on the base). These match
  `openwrt-patches/0001-0031` one for one by `git patch-id`. econet-eth patches 100-110 apply in order
  to the pinned source with no fuzz and no offset. The kernel prepare log shows no fuzz. One offset:
  backport 047 (EIP-93 typo fix) applies 42 lines off, which is harmless and was left as is.
- Saved copy (gitignored): `images/accel-batch-2026-12-01/` holds the sysupgrade and factory images,
  the manifest, the `.config` and `SHA256SUMS`. The sysupgrade sha256 is `89a6a64d…b343`.
- New in the image, compared with the manifest of the running image: `kmod-cortex-speedtest`,
  `cortex-speedtest`, `cortex-latency` (these were installed on the box by hand before),
  `ethtool` (the tiny variant) and `kmod-sched-ets`. The integration step added the last two to the
  tracked diffconfig, so that QDMA QoS (patch 110), RX moderation (patch 108) and the GRO check (flow
  offload gate) can be used without copying tools in.
- **Not in the image:** the staged uci-defaults (`configs/staged/uci-defaults/90-g2425g-igmp-snooping`,
  `95-g2425g-flow-offload`), so snooping and software flow offloading stay as configured; PPE autoload
  (`en75_ppe=1`, recommended in `hw-accel.md` §8.7, left for the owner to decide); Wi-Fi HW NAT.
- Checked in the built rootfs: the hot userspace (`libucode`, `ucode`, `uhttpd`, `rpcd`, `ubusd`,
  `libubus`, `libubox`, `libjson-c`, `libz`, `asterisk`, `chan_en75xx`) is plain MIPS32, and
  `dnsmasq`/`busybox` are still MIPS16. `/etc/uci-defaults` holds only `99-g2425g-slotb-test` of ours.
  The kernel has patches 130/131 (GIC) and 730 (mt7530). `econet-eth.ko` is built with 100-110.

## 2. Items

"Gain" is what was measured, on lan1 at 100 Mbit/s, as CPU per packet or per Mbit/s. [E] means
estimated, not measured.

| # | Item | In this image | Status | Measured gain | Untested |
|---|---|---|---|---|---|
| 1 | Software flow offloading (Cortex Off / Software / Hardware toggle) | toggle yes; default **staged** (not in image) | partial | 1400 B NAT hairpin: ~115 → 66-70 µs of CPU per packet (~1.7x). 64 B: no per-packet gain against an already-batched full path (`hw-accel.md` §14) | fw4's flowtable with every zone device and the `.sta*` hooks has never loaded on an EN7528 (`fw4-check.sh` not run); `ucitest.sh`; the uci-defaults script; the Cortex UI on the box; the fraglist-GRO explanation (`ethtool -k`); Wi-Fi; WAN/GPON |
| 3 | IGMP/MLD snooping with the box as querier | mt7530 patch 730 yes; toggle yes (opt-in); default **staged** | partial | known-group traffic stays off the CPU: eth0 RX +70 (background only) with a lan1 entry, against +2062 for an unknown group (`hw-accel.md` §12) | patch 730 on hardware (gate 1: 239.7.7.7 rerun); IPv6 ND/mDNS across LAN and Wi-Fi (gate 2, needs a Wi-Fi client); IPTV; several ports. With snooping off (the default) patch 730 is never called |
| 4 | MIPS16 off for hot userspace | yes (`CONFIG_PKG_NO_MIPS16`) | partial | ucode VM -45%, arrays -41%, JSON -21%; AMR-NB encode -52%, decode -51%; LuCI login page through uhttpd -16%; ubus client -18% (ubusd 0%); zlib -36 to -46%; uhttpd static 0% (settled, 10 rounds); +66 KB squashfs (`chip-docs.md` §10, §10.1). Every listed package stays MIPS32 (`chip-docs.md` §10.2) | rpcd (cannot be tested from `/tmp`); Asterisk transcoding; RAM |
| 5 | Faster `csum_partial` (maddu) | yes (already in the kernel since the 6.18 base, pending-6.18/344) | done-tested | 1460 B: 1.65x hot, 2.99x cold; 0 mismatches in 4.96M cases on the box. ~3.5% of one CPU per 100 Mbit/s of TCP receive [E] | no before/after iperf3 (would need a kernel without it); KUnit only in QEMU |
| 8 | QDMA hardware QoS (tc ETS + HTB offload, econet-eth patch 110) | yes, **off** (`hw-tc-offload` off); `ethtool` + `sch_ets` now in the image | done-tested (hand-loaded) | 20 Mbit/s cap held within 6%; strict priority vs FIFO and WRR 3:1/1:3 shown; ping under load 2.3 ms with an fq_codel leaf (47 ms with pfifo). No CPU saving for box traffic at 20 Mbit/s (`hw-accel.md` §15) | forwarded traffic; two real LAN clients (head-of-line); GDM2/PON; PPE-forwarded flows; the boot-time path (264 TX queues); memory cost while off (~100 KB [E]) |
| 9 | Profiling (perf + 1004K PMU, GIC patch 131) | patches 130/131 yes, inert without `PERF_EVENTS`; perf itself only in the debug image | partial | counters measured: 2 per VPE, overflow sets the owning VPE's GIC PERFCTR pending (`chip-docs.md` §9) | PERFCTR interrupt delivery to a handler (`irq_test=1` not run); everything that needs the debug image. 131 has never booted, here or in the debug image |
| — | Kernel speed test (`kmod-cortex-speedtest`), the in-kernel data path stock uses for TR-143 | yes (`=y`, not autoloaded; `engine.mode auto` loads it on demand) | **re-tested on the box with the fixed module (07671c3)** in this step; box files restored | CPU % per Mbit/s, kernel vs userspace engine: download 1.33 vs 1.45 (this session), 1.32 vs 1.89 (first session); upload 0.77 vs 1.19 (this session), 0.80 vs 1.14. A real speedtest.net run with the kernel engine: 93.3/94.3 Mbit/s at 121%/65% CPU (`speedtest.md` §3) | rates above 100 Mbit/s; IPv6 servers; the kmod installed from the image and loaded by `modprobe`; LuCI in a browser; a real `kthread_create` failure |
| — | econet-eth 104-109 + steering (econet_eth agent) | yes | done (see `hw-accel.md` §5, §6, §10, §13) | RPS on CPUs 1-3: CPU-path NAT of 4 × 10k pps 64 B went from 13% to 100% delivered; RX moderation: 12-27% fewer interrupts; per-flow PPE counters exact (79,999/79,999) | GDM2 egress (patch 107) has forwarded no packet (GPON dark); patch 109's PPE reset only matters with `en75_ppe=1` |
| — | EIP-93 crypto (EIP-93 agent) | DT node on; `kmod-crypto-hw-eip93` is `=m` (not installed) | done (`hw-accel.md` §7) | IPsec authenc(sha1,cbc(aes)) 44.8 vs 7.5 MB/s at 1424 B; all 36 self-tests pass | not on the boot path unless the apk is installed |
| 7 | Wi-Fi flows in the PPE (HW NAT for Wi-Fi) | **no** | not done: no report and no commit. A test build of econet_eth for it was swapped back around 21:00 IST, after which the box answered ICMP but no TCP/UDP until a power cycle (`hw-accel.md` §8.7; patch 109 is the fix for the state it left) | — | everything |

Host tests (`packages/*/tests/run.sh`, run in this step): cortex-clientid 198, cortex-latency 171,
cortex-speedtest 67 + CLI end-to-end, g2425g-cwmp 233, g2425g-ims 38, g2425g-voice 107: all pass,
0 failed. luci-app-cortex `tests/vlan`: all cases pass.

## 3. After flashing: order of checks

Before flashing, two things:
- ~~Run what can only be measured against the current MIPS16 image~~ **done 2026-12-01**
  (`chip-docs.md` §10.1: `uh.sh static 10`, `uh.sh luci 4`, `ubus.sh 5 2000`, `zlib.sh 5`). No
  package goes back to MIPS16, so the image does not need a rebuild for this (`chip-docs.md` §10.2).
- Save a rollback image. The running r38665+16 sysupgrade file was **not kept**: this build replaced
  `bin/`. Keep `sysupgrade -b` of the config, and have a known-good image ready (§4).

Flash as before (`cat` the file over, then `start-stop-daemon -S -b -x /sbin/sysupgrade -- -v FILE`,
keeping settings). Then, in this order, stopping at the first failure:

1. **Boot health (first 5 minutes).** SSH on :22. `logread`: `bootcount: upgrade healthy, slot B
   committed again`. `dmesg`: no `WARNING`, `BUG:`, `Oops`, soft lockup or RCU stall. `/proc/interrupts`
   matches the old image apart from counts: GIC patch 131 must not change any mapping without perf.
   `cat /etc/openwrt_release` shows r38665+31.
2. **Phone.** `g2425g-voice` reaches "boot is healthy" and starts Asterisk (now MIPS32, `chan_en75xx`
   too). Owner: dial tone, 600 echo, 601 tone, softphone REGISTER and a call to 200.
3. **LuCI and RPC (the MIPS32 ucode/uhttpd/rpcd/ubus path).** Log in, open the Cortex dashboard and
   Settings pages, save a harmless setting and revert it. `logread | grep -iE 'rpcd|uhttpd'` shows no
   errors, and `ubus call system board` answers.
4. **Network and econet_eth.** lan1 up, DHCP, DNS, internet. `tc qdisc show dev eth0`: `mq` with
   `fq_codel`. `ethtool -c eth0`: 100 µs / 64 frames (patch 108). `ethtool -k eth0`: `hw-tc-offload`
   off. RPS: `/sys/class/net/eth0/queues/rx-0/rps_cpus` is `e`, and the `napi/phy*` threads are on
   core 1 (`hw-accel.md` §5.3). The PPE stays off (`en75_ppe=0`).
5. **Kernel speed test from the image.** `cortex-speedtest run --engine kernel` against the local fake
   server, then a UI run in `auto` mode. Expect `engines: {down: kernel, up: kernel}` and
   `/dev/cortex-speedtest` from `modprobe`. Then `rmmod cortex_speedtest` while idle: rc 0.
6. **Gated feature tests, one at a time, each with its own revert:**
   - Flow offload: `tools/test/flow-offload/fw4-check.sh` (read-only `nft -c`), `ucitest.sh`,
     `ethtool -k lan1`, then the §14 hairpin with Software selected in the Cortex UI. The staged default
     moves into `configs/files` only after these pass and the owner agrees (`hw-accel.md` §14.4).
   - IGMP: §12.3 gate 1 (the 239.7.7.7 rerun with snooping switched on temporarily, expecting about
     +2000 on eth0 RX to reach the CPU). Gate 2 needs a Wi-Fi client.
   - QoS: the §15 HTB 20 Mbit/s readback with `ethtool -K eth0 hw-tc-offload on`, then delete and turn it
     off. The boot-time path (264 TX queues) is checked by step 4 already.
   - EIP-93: only if the apk is installed (`hw-accel.md` §7).
7. **Soak.** 24 h of normal use: `uptime`, `dmesg` and `/proc/meminfo` MemAvailable compared with the
   old image (8 extra TX queues, MIPS32 text).

### 3.1 Results after the r32 flash (2026-12-02)

| Step | Result |
|---|---|
| 1. Boot health | Down 15 s after `sysupgrade`, SSH back after 79 s, `bootcount: upgrade healthy, slot B committed again` 2 min after. `dmesg` has no WARNING/BUG/Oops/lockup/stall. |
| 2. Phone | `g2425g-fxs` stage voice passed (DXS FW running, 1 FXS); `g2425g-voice` started Asterisk. The owner's handset test is still to do. |
| 3. LuCI/RPC | Login page served (0.14 s). No rpcd/uhttpd errors in `logread`. `cortex.latency` answers. |
| 4. Network | lan1 up, internet (1.1.1.1 at 3.6 ms) and DNS work. eth0: `mq` + `fq_codel`; `ethtool -c` 100 µs / 64; `hw-tc-offload` off; `en75_ppe` N. RPS `c` (CPUs 2-3) and the `napi/phy*` threads on `c`. |
| 5. Kernel speed test | `modprobe` makes `/dev/cortex-speedtest`. `run --engine kernel` against the fake server, through an SSH reverse tunnel (the PC firewall only lets SSH in from the LAN, so the box can't reach the server's port directly): `engines: {down: kernel, up: kernel}`, done, no error. Throughput there is tunnel-limited (61/65 Mbit/s) and not a benchmark. `rmmod` while idle: rc 0. |
| 6. Gated feature tests | Not run yet. |
| 7. Soak | Running. Free memory 1 min after boot: MemAvailable 101,000 kB; overlay 7.6 MB free. |

## 4. Rolling back

- **One feature at runtime** (no reflash):

  | Feature | Revert |
  |---|---|
  | RPS / NAPI steering | `uci set network.@globals[0].packet_steering=0`, then `/etc/init.d/packet_steering reload` |
  | RX moderation | `ethtool -C eth0 rx-usecs 0 rx-frames 1` |
  | PPE RX hash / counters | load econet-eth with `rx_ppe_hash=0` / `en75_ppe_acnt=0` |
  | QoS | `tc qdisc del dev eth0 root; ethtool -K eth0 hw-tc-offload off` |
  | Kernel speed test | `uci set cortex-speedtest.engine.mode=userspace` |
  | Snooping / flow offload | the Cortex toggles (both are off unless chosen) |

- **The whole image.** sysupgrade back to a known-good image. None was kept, so first either rebuild the
  pre-batch tree in a separate worktree or clone (openwrt `1e9bbed331` is the last commit of
  r38665+16; outer repo around `bc8e047`, the commit nearest the 18:39 IST build, plus
  `configs/local.diffconfig`; the build may also have had uncommitted work then), or use the last
  published release image. MIPS16/MIPS32 and the kernel patches (130, 131, 730, EIP-93 DT) can only be
  undone this way.
- **If it does not boot to a healthy state:** early SSH from preinit on :22 at .254 still allows a
  sysupgrade. Without that, every boot counts `boot_fail_num` up. At 9 the bootloader falls back to stock
  in slot A, and slot B is re-flashed from there (`tools/test/slotb-cycle.sh`, after `commit-slot0`; see
  the committed-state notes).

## 5. Secret scan

`git diff origin/main..main` (outer repo, including the new `openwrt-patches/`) was scanned for MACs,
IP addresses, IPv6 addresses, local paths (`/home`, `/tmp/claude`), private keys, passwords, serials,
SSIDs, hostnames, client device names, and ISP or speed-test server names. What it found:
- no MACs (only synthetic prefixes in tests);
- no private IPs other than 192.168.1.x placeholders. The other addresses are documentation ranges,
  synthetic test nets (10.97-10.99, box-only veth), multicast group addresses, and a public DNS
  example;
- no keys or serials;
- the only email is the author's own, in patch headers;
- "Ookla"/"speedtest.net" appear as protocol names only. No server sponsor is named anywhere, including
  the new speed-test rows.

## 6. Box state after the batch (read-only check, 2026-12-01 17:35 UTC)

Running image unchanged (r38665+16), up 64 min (the last boot, about 16:31 UTC, most likely the power cycle that ended
the 21:05-22:00 IST outage after the Wi-Fi HW NAT swap; not attributed from pstore. Nothing has rebooted it since). No test modules loaded (`cortex_speedtest`,
`csumbench`, `pmu_probe`, `sch_ets` all absent; nothing extra in `/lib/modules` or `/etc/modules.d`),
econet_eth on default parameters (`en75_ppe=N`, `rx_ppe_hash=N`). `tc`: `mq`/`fq_codel` on eth0,
`noqueue` elsewhere, no filters. `nft`: only `inet fw4`, no flowtable. br-lan: snooping 0, querier 0,
IGMP v2, MLD v1; no bridge-port flags changed. uci: `flow_offloading`, `igmp_snooping` and
`cortex-speedtest.engine.mode` unset, speed-test schedule `0`, root crontab empty. No iperf3, soak, extra
uhttpd or guard `sleep`; `/tmp` holds no test files. The speed-test files are back at the r38665+16 md5s and
the history has 5 lines. `ubus call cortex.voice status`: service running, line0 (EN75XX/0) idle on-hook;
dmesg has no WARNING, BUG, Oops, lockup or stall.
