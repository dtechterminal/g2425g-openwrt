# G-2425G performance round 3

The baseline is the running dev-f71f6bb67e image on the EN7528 with 100 Mbit/s
negotiated on lan1. Benchmarks used private processes and libraries under
/tmp, or temporary runtime settings under the shared router lock. Package
results are six alternating pairs. Values are means ± sample standard
deviations. Δ is the candidate minus the baseline within each pair.
Squashfs deltas are separate package trees compressed with the image's XZ
settings. They are estimates of the contribution to a combined rootfs.

## 1. Per-package -O2

OpenWrt's new CONFIG_PKG_O2 takes source package names and changes the prepare
stamp when a name enters or leaves the list. The ucode, uhttpd, libubox and uci
upstream CMake files appended -Os, so the build option also sets their effective
optimization level. json-c and mbedTLS already select -O2 in Release builds and
were excluded from the comparison. libmd is linked into ucode-mod-digest
statically. The image has no standalone libmd workload and the digest
optimization was left at its existing setting. Musl chooses -O3 for its string,
allocator and internal hot files and -Os for most other files itself. Round 3
keeps that split and replaces the three measured string routines.

The timings use the existing cpurun, bench.uc, hget.uc, private ubus echo server,
zbench, amrbench and pjbench harnesses. UCI reads a fixed scratch config in a
separate savedir. RRD runs batch update and fetch on a scratch database. The
OpenSSL harness reinitializes one EVP context for each record, encrypts it and
gets its authentication tag. Asterisk used two private instances with separate
state, control sockets and G.711 modules.

| Package and operation | Unit | -Os | -O2 | Paired Δ | Squashfs bytes | Decision |
|---|---|---:|---:|---:|---:|---|
| ucode VM | CPU ms | 484.25 ± 2.04 | 423.67 ± 6.80 | −60.58 ± 5.79 | +26,336 | Keep |
| ucode strings | CPU ms | 859.77 ± 4.43 | 806.32 ± 5.36 | −53.45 ± 6.51 | — | Keep |
| ucode arrays | CPU ms | 1,430.10 ± 18.74 | 1,317.27 ± 10.33 | −112.83 ± 27.04 | — | Keep |
| ucode JSON | CPU ms | 2,332.73 ± 33.31 | 2,283.17 ± 14.05 | −49.57 ± 43.58 | — | Keep |
| uhttpd static, 350 GETs | Server CPU ms | 1,481.67 ± 82.56 | 1,365.00 ± 78.93 | −116.67 ± 72.30 | +1,024 | Keep |
| libubox, 1,500 private RPCs | Server CPU ms | 2,423.33 ± 35.59 | 2,395.00 ± 35.07 | −28.33 ± 13.29 | +2,004 | Keep, small and hot |
| ubus, 1,500 private RPCs | Server CPU ms | 2,480.00 ± 54.77 | 2,480.00 ± 14.14 | 0.00 ± 47.33 | −620 | Drop |
| zlib level 6, LuCI JS compression | MB/s | 3.21 ± 0.01 | 3.73 ± 0.09 | +0.52 ± 0.10 | +10,508 | Keep |
| zlib level 6, LuCI JS decompression | MB/s | 19.26 ± 0.10 | 28.90 ± 0.29 | +9.64 ± 0.32 | — | Keep |
| zlib level 6, ucode ELF compression | MB/s | 2.17 ± 0.04 | 2.37 ± 0.02 | +0.21 ± 0.05 | — | Keep |
| zlib level 6, ucode ELF decompression | MB/s | 16.74 ± 0.10 | 26.54 ± 0.10 | +9.80 ± 0.14 | — | Keep |
| AMR-NB MR475 encode | µs/frame | 1,090.50 ± 1.71 | 859.02 ± 1.94 | −231.48 ± 2.37 | +13,592 | Keep |
| AMR-NB MR475 decode | µs/frame | 241.83 ± 0.37 | 207.23 ± 0.81 | −34.60 ± 0.90 | — | Keep |
| AMR-NB MR122 encode | µs/frame | 1,102.97 ± 2.81 | 934.23 ± 4.82 | −168.73 ± 4.60 | — | Keep |
| AMR-NB MR122 decode | µs/frame | 226.98 ± 0.28 | 192.48 ± 1.36 | −34.50 ± 1.45 | — | Keep |
| pjproject, SIP INVITE and SDP parse/print | µs/message | 201.52 ± 1.63 | 188.40 ± 0.89 | −13.12 ± 1.70 | +87,552 | Keep |
| OpenSSL ChaCha20-Poly1305, 16 KiB | µs/record | 769.47 ± 13.35 | 711.12 ± 18.32 | −58.35 ± 24.49 | +118,969 | Keep |
| OpenSSL AES-128-GCM, 16 KiB | µs/record | 2,291.19 ± 4.14 | 2,235.11 ± 54.89 | −56.08 ± 52.02 | — | Keep |
| UCI show, 100 invocations | CPU ms | 653.77 ± 2.54 | 647.88 ± 3.88 | −5.88 ± 4.61 | +2,080 | Drop |
| RRD update/fetch | CPU ms | 1,184.68 ± 43.40 | 1,166.88 ± 9.62 | −17.80 ± 42.10 | +11,512 | Drop |
| Asterisk G.711 translation recalc | CPU ms | 10.00 ± 6.32 | 6.67 ± 5.16 | −3.33 ± 5.16 | +146,908 | Drop |

The Asterisk difference was smaller than a 10 ms accounting tick. A live SIP/RTP
workload was outside that private codec trial. Level-1 zlib round trips matched
and were 11–15% faster to compress and 51–61% faster to decompress. OpenSSL
1 KiB ChaCha20-Poly1305 also improved from 66.17 ± 0.17 to 62.67 ± 1.68 µs/record.
The existing MIPS16 choices remain in the diffconfig. Remove a package name from
CONFIG_PKG_O2 and rebuild to revert its optimization level.

## 2. Musl string routines

The EN7528 toolchain patch ports the BSD-licensed Bionic forward copy and
unrolled fill, sharing the forward path with memmove. The backward path handles
overlap. The port uses read-prefetch hints and skips the cache-line-zeroing
store hint. [Bionic memcpy source](https://android.googlesource.com/platform/bionic/+/android-5.1.1_r38/libc/arch-mips/string/memcpy.S)
[Bionic memset source](https://android.googlesource.com/platform/bionic/+/pie-dev/libc/arch-mips/string/memset.S)

QEMU MIPS32r2 checked each length 0–4096 with all source and destination
offsets modulo 16, both directions of overlap, word and cache-line boundaries
up to 2 MiB and inaccessible guard pages. Output content, return pointers and
writes outside the range matched the reference.

| Workload | Unit | Baseline | Candidate | Paired Δ |
|---|---|---:|---:|---:|
| memcpy, 64 B aligned | MiB/s | 539.85 ± 2.31 | 703.70 ± 2.99 | +163.85 ± 2.17 |
| memcpy, 1,536 B unaligned source | MiB/s | 557.70 ± 2.84 | 744.71 ± 2.48 | +187.01 ± 3.83 |
| memcpy, 2 MiB aligned | MiB/s | 149.03 ± 0.74 | 214.53 ± 11.90 | +65.50 ± 11.69 |
| memmove, 1,536 B overlapping and misaligned | MiB/s | 120.08 ± 0.22 | 368.51 ± 1.18 | +248.42 ± 1.13 |
| memset, 64 B aligned | MiB/s | 599.01 ± 6.94 | 1,105.59 ± 4.97 | +506.58 ± 9.31 |
| memset, 64 B misaligned | MiB/s | 600.82 ± 8.00 | 558.27 ± 2.14 | −42.55 ± 9.46 |
| memset, 1,536 B misaligned | MiB/s | 2,168.96 ± 14.60 | 2,501.01 ± 14.97 | +332.04 ± 28.82 |
| memset, 2 MiB aligned | MiB/s | 303.30 ± 19.44 | 297.73 ± 16.02 | −5.57 ± 28.25 |
| ucode JSON with substituted memory symbols | CPU ms | 2,340.13 ± 17.69 | 2,309.47 ± 21.15 | −30.67 ± 22.75 |
| uhttpd 350 static GETs with candidate libc | Server CPU ms | 1,398.33 ± 117.37 | 1,395.00 ± 166.58 | −3.33 ± 150.69 |

Keep the three routines for their copy and fill improvements. The small
misaligned fill regressed, JSON improved slightly, and static HTTP was within
the measurement spread. Revert OpenWrt's EN7528 musl commit and rebuild the
toolchain and image.

## 3. AMR-NB DSP ASE revision 1

Keep the EN7528-only -mdsp build with saturating add/subtract, fractional
multiplication, rounding and shifts. The reference and candidate used -O2.
QEMU 34Kf compared the encoded bytes and decoded PCM for 1,500 synthetic frames
in every mode and 21 linear PCM inputs from TS 26.074 in each mode, 176 streams
in total. The comparisons passed byte for byte. The timed router runs also reported
matching combined checksums. [3GPP TS 26.074 archive](https://www.3gpp.org/ftp/Specs/archive/26_series/26.074/)

| Mode/operation | C, µs/frame | DSP r1, µs/frame | Paired Δ |
|---|---:|---:|---:|
| MR475 encode | 848.07 ± 5.48 | 833.22 ± 1.79 | −14.85 ± 5.67 |
| MR475 decode | 201.65 ± 1.59 | 195.12 ± 0.57 | −6.53 ± 1.49 |
| MR740 encode | 907.28 ± 2.35 | 879.37 ± 26.79 | −27.92 ± 25.23 |
| MR740 decode | 183.95 ± 0.52 | 179.15 ± 5.49 | −4.80 ± 5.10 |
| MR122 encode | 908.00 ± 8.04 | 891.27 ± 8.03 | −16.73 ± 10.30 |
| MR122 decode | 187.88 ± 1.91 | 180.48 ± 1.58 | −7.40 ± 1.90 |

Revert the OpenCORE package commit to go back to the C basic operations.

## 4. LuCI and Cortex

Chromium opened fresh read-only contexts through the existing Playwright support
with a temporary SSH-created rpcd session. The session was destroyed when the
dashboard batch completed. The candidate used the build's JS minifier and
substituted the changed JS responses while leaving the router backend live.
Readiness was the first visible dashboard chart. Server CPU includes uhttpd,
rpcd and ubusd through the following 2.3-second capture window. The proxy
blocked the automatic update check in both arms. One baseline run had a
browser error and issued only 33 requests, so the table excludes that pair.

| Page | Cold readiness, ms | HTTP requests | JSON-RPC calls and CGI invocations | Response bytes | Server CPU ms |
|---|---:|---:|---:|---:|---:|
| Dashboard, baseline → candidate, five clean pairs | 1,430 ± 18 → 1,453 ± 74 | 43 → 43 | 33 → 33 | 692,384 ± 142 → 692,924 ± 82 | 1,624 ± 26 → 1,638 ± 33 |
| Clients | Blocked by LAN outage | — | — | — | — |
| Devices | Blocked by LAN outage | — | — | — | — |
| Settings overview | Blocked by LAN outage | — | — | — | — |

The paired dashboard readiness difference was +22 ± 85 ms and server CPU
difference was +14 ± 53 ms. One 65-second steady window per arm had 44 → 42
calls, 13 → 13 HTTP requests, 91,626 → 91,192 response bytes and 760 → 760 ms
of server CPU. The two fewer calls were one board lookup and one built-in
port lookup. There is no demonstrated cold-load speedup from the JS changes.

Keep the slow-field cache and the narrower settings request path. Polls
reuse board and built-in port details for up to 60 seconds. The per-MAC
bandwidth queries can reuse data for 25 seconds on polls, in line with
the 30-second source cadence. Fresh loads and user actions use the original
shorter cache interval. Settings already loads interfaces, leases and network
configuration, so it requests wireless associations without fetching and
building a second full client snapshot. Offline fixtures confirmed identical
wireless associations and snapshot fields with a radio up and down. The
Settings load called 21 RPC methods in the baseline and 8 in the candidate
with the disabled-radio fixture. Revert the Cortex commit to restore the
earlier request schedule.

Keep the private one-day immutable hint on versioned LuCI CSS, scripts,
fonts and icon responses. The packaged uhttpd returned it on 200 and 304 in
QEMU and omitted it on unversioned resources, extra query parameters and
URLs outside LuCI's static directory. In a two-page browser fixture both
servers reused the asset on the second navigation, so that fixture showed
no incremental warm-load transfer gain. Revert the uhttpd cache commit to
return to ETag and Last-Modified alone.

Keep identity transfer for static assets. Stock uhttpd served the original
asset when a gzip sibling existed and the request accepted gzip. The observed
dashboard's compressible static files fell from 489,748 to 137,594 bytes when
gzipped offline, with +145,276 bytes of Squashfs for the additional copies.
That saves about 28 ms of serialization at 100 Mbit/s on a cold fetch.
Serving a second representation would need new negotiation and validation
logic. The data did not justify that change for this round.

The running image already has CONFIG_LUCI_UTMIN=y and both Cortex header and
login templates contain ucode bytecode. A host-compiled module loaded through
a static import in the target VM under QEMU. uhttpd compiles the main LuCI
handler when it initializes its persistent VM and invokes that cached handler
for subsequent requests. Additional module bytecode for that handler mainly
addresses startup and reload time, so no additional bytecode change ships.

## 5. Staged defaults

**Software flow offload.** All six scratch UCI cases passed after the test was
corrected to count pending operations and read the committed files. UCI can
leave an empty file in its delta directory. fw4 emitted the lan1–lan4
flowtable and nft -c accepted the generated ruleset. The live firewall and
system configuration digests and pending firewall changes were unchanged.
The earlier 1,400-byte hairpin measured about 40% less forwarding CPU, with no
gain at 64 bytes and 15 kpps. [Method and prior forwarding results](hw-accel.md#143-results)

Release note — The first upgrade to this image enables software flow
offloading whenever the firewall option is unset. This includes a prior LuCI
untick before the first-upgrade marker exists. An explicit Off or Hardware
choice is kept, and later LuCI unticks are kept. The owner approved this
upgrade behavior for this batch. Verify the ruleset and an offloaded flow on
first boot using hw-accel.md §14.4. Revert by removing the default from the
overlay or choosing Off in Cortex on the upgraded router.

**PPE.** Drop autoload for this build. The image module and parameters were
checked, the other worker cleared the window and Asterisk had zero active
calls. The first attempt exposed that the router lacks nohup and did not
reach the module swap. The retry verified the rollback guard process with
start-stop-daemon before starting the swap. LAN connectivity then dropped and
the PC still had carrier with unanswered ARP after the 120-second rollback
deadline. The rollback guard retried the image module without rebooting, which
was required by the original no-reboot constraint. The coordinator paused
all router access and requested owner recovery. No PPE option ships. The
measured wired performance changes in this report precede that incident.

**IGMP snooping.** Keep the script staged. The wired check found the
239.7.7.7 entry on lan1 marked offload and CPU RX increased by 2,053 packets
for 2,000 sends. The group without an entry increased CPU RX by 2,060.
lan1 transmitted 30 and 26 background packets respectively, with no evidence
the test stream was sent back. Bridge sysfs values and the network config
digest were verified after restoration. That first check used an unavailable
nohup wrapper and therefore lacked a verified fallback process. The guarded
rerun was blocked by the LAN outage. Gate 2 also needs an active Wi-Fi client
and the radios were disabled.

## 6. QDMA RX moderation

Five interleaved rounds used plain TCP receive and 18-byte UDP datagrams
(64-byte minimum Ethernet frames) at about 34.7 kpps from the LAN host.
CPU is the sum of busy time across the four VPEs divided by TCP goodput
and normalized to 100 Mbit/s. Idle RTT is from ten probes per setting.

| rx-usecs / rx-frames | TCP Mbit/s | CPU% / 100 Mbit/s | UDP pps received | Idle RTT, ms |
|---|---:|---:|---:|---:|
| 0 / 1 | 93.99 ± 0.12 | 136.78 ± 11.70 | 20,294 ± 12,770 | 0.34 ± 0.02 |
| 40 / 32 | 93.91 ± 0.06 | 146.31 ± 10.64 | 24,634 ± 12,037 | 0.37 ± 0.01 |
| 100 / 64, running image | 93.97 ± 0.09 | 143.18 ± 13.19 | 28,537 ± 3,505 | 0.43 ± 0.03 |
| 180 / 64 | 94.01 ± 0.08 | 99.32 ± 3.10 | 33,809 ± 533 | 0.51 ± 0.02 |

The paired 100 to 180 µs changes were −43.86 ± 13.60 CPU%/100 Mbit/s,
+5,272 ± 3,192 pps and +0.08 ± 0.04 ms idle RTT. The comparison against disabled
moderation added 0.17 ms on average. The independent WireGuard experiment's
500 µs setting added about 0.4 ms to idle tunnel RTT and exceeded this round's
latency limit. Keep 180/64 from the board packet-steering hook, including when
RPS is disabled. Remove that hook stanza to revert the image default, or set
100/64 with ethtool for the current boot. The live trial returned to 100/64.
[WireGuard comparison](wg-offload.md)

## 7. Background processes

The one-hour per-process CPU snapshot is outstanding. The initial status
sample was at 2,087 seconds of uptime and the guarded PPE incident prevented
the longer observation. No collectd collection interval or plugin, nlbwmon
interval, Cortex daemon, rpcd, Asterisk or dnsmasq scheduling change ships.
There is no new evidence that altering these services would reduce CPU time
without changing UI behavior.

## 8. Kernel settings

| Candidate | Evidence and decision |
|---|---|
| HZ=100 periodic vs NO_HZ_IDLE | The stock and final kernel select periodic HZ=100. The alternate requires a kernel boot and the idle IRQ sample was blocked. No power reading is available. Keep periodic. |
| Allocator and slab | SLUB and CPU partial slabs are enabled. Runtime slab and fragmentation counters were blocked. Without a measured bottleneck, keep the current configuration. |
| Conntrack hash | On 32-bit Linux 6.18 this kernel defaults to one bucket per 8 KiB of total RAM, roughly 29,000 buckets and 115 KiB at 230 MiB before page rounding. The installed sysctls do not override the bucket count. Runtime occupancy was unavailable. Keep autosizing. |
| Box-terminated TCP | Existing CUBIC and automatic buffers sustained 93.9–94.1 Mbit/s on the 100 Mbit/s LAN link in the QDMA trials. Alternate buffers and a faster or higher-RTT link were not measured. Keep the existing TCP defaults. |

The build retains stack protection, FORTIFY, RELRO, freelist hardening and
hardened usercopy.

## 9. Other hardware avenues

Keep the current cache configuration. The 256 KiB secondary cache is already
enabled and the user-space copy trial is the evidence for the source prefetch
change in §2. The earlier negative results for CPU tuning, GDMA, L2 locking,
PCIe ASPM and kernel CRC32 still apply.

SPI-NAND quad read remains unapplied. The DT advertises dual reads and enabling
quad requires both the controller mode mask and the DT bus-width change, plus
a hardware boot to verify that IO2 and IO3 are wired and work. This batch had no
authorized boot test. [Hardware evidence and test conditions](chip-docs.md#59-storage)

## Combined image and commits

Directory [images/perf-round3](../../images/perf-round3) contains the Nokia
sysupgrade binary, manifest, expanded dot-config and SHA256SUMS. It was built
with the tracked diffconfig plus the local Asterisk selection and carries the
opt-in WireGuard patch. The image was not flashed.

| Artifact | Value |
|---|---|
| Sysupgrade size | 15,862,027 bytes |
| Squashfs payload | 11,930,624 → 12,258,304 bytes |
| Sysupgrade SHA-256 | 544ec0a1a6fa1d61f22fa3343547c5cbecb81860d90c371b64b244ea92824c1d |
| OpenWrt source commit | bb4b1dcfb2 |
| Port source commit | c213594 |

The build records show -O2 for all selected packages. The extracted ELF
headers identify the optimized binaries as little-endian MIPS32r2, without
MIPS16. The packaged AMR-NB library advertises DSP ASE r1 without r2.
The packaged libc also passed the QEMU memory checks, and the packaged
AMR-NB encoder and decoder matched C in all eight synthetic mode trials.
The extracted rootfs has the new libc routines, versioned-cache code,
minified Cortex assets, the 180/64 board hook and the software flow-offload
default. IGMP, PPE and the WireGuard runtime experiments have no default-on
overlay entry. All seven package host test scripts passed.

Port commits for this round are 8faea6a (software flow offload), b4604cb
(DSP AMR-NB), 39b5925 (OpenWrt exports and -O2 list), dd5e81c (QDMA and
OpenSSL), ad6863c (AMR-NB in the rootfs) and c213594 (Cortex requests).
OpenWrt commits are 9d34ce346b (musl), 1cece4e20e (build options) and
bb4b1dcfb2 (uhttpd cache), exported as patches 0034–0036.

Owner actions are to recover and verify the current router and to decide
whether to flash the dev image after recovery. The first-upgrade flow-offload
behavior is described in §5. After router access is cleared, the outstanding
live checks are the other three Cortex pages, the one-hour daemon snapshot,
allocator and conntrack counters, and the stock timer baseline. A
timer-policy comparison and SPI-NAND quad-read trial require an authorized
test boot.
