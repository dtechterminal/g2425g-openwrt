# Speed test: stock design and the in-kernel engine (kmod-cortex-speedtest)

Status: 2026-12-01. Package `packages/cortex-speedtest` in [luci-cortex](https://github.com/dtechterminal/luci-cortex) (ucode client + `kmod-cortex-speedtest`), UI in
`packages/luci-app-cortex` `cortex/speedtest.js`. Builds on `chip-docs.md` §7 and the box TCP costs in
`hw-accel.md`. Evidence tags as elsewhere: **[V]** verified on this box or in a stock binary, **[I]** inference.

## 1. What stock firmware did

Extracted from the stock rootfs dump (squashfs, `unsquashfs` into a scratch dir; nothing from it is committed).
Strings, symbol tables and the module's `.rodata.str1.4` only; no stock code is reused.

Stock has **two separate speed tests**, and the Ookla one is **not** the kernel one:

| What | Binary | Data path |
|---|---|---|
| UI / ACS "Ookla" test | `/sbin/speed_test ookla` → runs Ookla's own closed client `/sbin/ookla` (`ookla -c <config url> -I <iface>`, uci `ookla` with an embed config URL), results to `/flash/speedtest_result.json` | userspace [V] |
| older speedtest.net-style test | `/sbin/speedtest` (uClibc): HTTP download of `random*x*.jpg` with `curl -L -s -o … -w ct_start…`, upload by HTTP POST; while it runs it disables a "CPU WAN meter" through `libhal_dp.so` `hal_set_cpu_meter` and adds DSCP marking rules with iptables | userspace + curl [V] |
| TR-143 diagnostics (ACS: DownloadDiagnostics / UploadDiagnostics) | `/usr/sbin/tr143` → `insmod /lib/modules/speedtest.ko opt_mem=1`, `echo f > /proc/irq/32/smp_affinity` (spread the WAN IRQ over all CPUs; back to `8` after), commands to `/proc/tc3162/speed_test`, results from `/proc/tc3162/speedtest_result_tr143*`, then `rmmod speedtest` | **kernel** [V] |

`speedtest.ko` (vermagic 3.18.21, "version:1.7.17.7", one parameter `opt_mem`) is a **private TCP stack in
the driver hook**, not a user of the kernel's TCP [V from symbols]:
- It builds every frame itself: `speed_test_tcp_conn` (SYN, own ISN and local port pool `pre_gen_lport`),
  `speed_test_tcp_send_data`, `speed_test_tso_tcp_send` / `speed_test_no_tso_tcp_send`, `speed_test_ip_send`,
  `speed_test_ipv6_send`, `speed_test_dev_send` → `dev_queue_xmit` on the WAN netdev or
  `ra_sw_nat_hook_sendto_ppe` (straight into the frame engine). It resolves the gateway MAC with `arp_send`.
- Receive: it sets the Ethernet driver's `wan_speed_test_hook` / `wan_speed_test_pinpong_handle_hook` /
  `wan_speed_test_tso_hook`; frames of a test connection are consumed in the driver before the IP stack
  (`speed_test_handle`, `speed_test_handle_v6`, `speed_test_find_conn`).
- Its own congestion control and loss handling: `cwnd`, `cwnd_table` ("delay from 5 ms to 20 ms"),
  `dupacks_retran`, retransmit timers, window scale, `ack_num_big/small` (ACK decimation), MSS, upload
  "algorithm modes".
- HTTP on top: `GET`/`PUT`/`POST` request templates (HTTP/1.0 and 1.1, `User-Agent: curl/7.48.0`), status
  parser with 302 redirect following, FTP modes (`FGET_PASV`, `FPUT_ACTV`, …).
- Pre-allocated skb pool (`st_skbmgr_pool`, `skbmgr_alloc_skb2k`) when `opt_mem=1`.
- Rates: socket-free, so it counts its own bytes per 10 ms timeslice, and also samples the GDM2 (WAN MAC)
  counters (`speed_test_update_gdm2_rate`, `gdm2rxbyte_begin/end`, `g_average_gdm2_rate`), applies a
  measurement offset (ramp discard), picks the minimum-variance window and reports average/peak.
- Control is a text protocol on `/proc/tc3162/speed_test`: `wandev=`, `destip=`, `destport=`, `localip=`,
  `gateway=`, `mask=`, `host=`, `path=`, `action=`, `conns=` (1..N), `duration=`, `offset=`, `mss=`,
  `window=`, `scale=`, `dscp=`, `ethpri=`, `tso_enable=`, `start`, `stop`, `reset`, plus debug dumps.
  Results: `/proc/tc3162/speedtest_result{,_total,_conn,_time,_tr143,_tr143_ng,…}` with the TR-143 fields
  (ROMTime, BOMTime, EOMTime, TCPOpenRequest/ResponseTime, TestBytesReceived, TotalBytesReceived…).

Why stock went that far: a 900 MHz 1004Kc cannot terminate gigabit TCP through the normal stack, so the ACS
throughput test bypassed the stack entirely, used TSO and the PPE, and read the MAC counters. That design
needs the vendor Ethernet driver's hooks (absent in econet_eth), a private TCP implementation that must be
correct against arbitrary servers, and gateway/ARP/PPPoE handling of its own. It is not worth reproducing.

## 2. Design here: kernel data path, kernel TCP, userspace control

The client keeps everything that is not bulk data: server list (HTTPS via curl), server choice by ping, the
latency phase, and the Ookla text handshake on TCP 8080 (`HI`). For each transfer phase it opens the
connections as before and hands them to the module:

```
ucode client                                 kmod-cortex-speedtest (/dev/cortex-speedtest)
------------                                 ----------------------------------------------
open 4 TCP connections, HI/HELLO
open("/dev/cortex-speedtest")       ───────► session (one at a time, CAP_NET_ADMIN)
ioctl STREAM "<fd> down 25000000 2 DOWNLOAD 25000000"  ► sockfd_lookup(fd): own file ref; TCP, established
ioctl START "<ms>"                  ───────► one kthread per stream (nice 10), deadline = ms (≤ max_ms)
every 250 ms: ioctl STATS (read)    ◄─────── {"state","ns","bytes","per":[…],"active","errors","dev","dev_rx","dev_tx"}
  → live Mbit/s, progress, cancel
ioctl STOP; close                   ───────► shutdown(SHUT_RDWR) wakes the threads, kthread_stop, fput
```

- **Download**: send the request line `depth` (2) times; then `sock_recvmsg(MSG_TRUNC)` with a discard
  iterator (up to 1 MiB per call): TCP's receive path frees the skbs without copying. A new request goes out
  whenever at most one response is still owed (same as the userspace loop).
- **Upload**: request line, then payload from 16 random pages (64 KiB, filled once per session) with
  `MSG_SPLICE_PAGES`, the last byte `\n`, repeat. If the route device has no scatter-gather, TCP copies from
  the kernel pages instead (still no userspace copy). The server's `OK <n> <ms>` replies are discarded.
- **Counters**: socket byte counts are the measure (same as the userspace engine: bytes received; bytes
  accepted by `sendmsg`). The client computes the rate with the same ramp discard. The module also reports
  the first stream's route device and its rx/tx byte deltas (`dev_get_stats`, the cheap analogue of stock's
  GDM2 counters); the client records those as `nic` but does not use them for the result.
- **Safety**: requests are validated (printable, ≤ 63 chars; size 64 B..1 GiB; depth 1..4 for down, 1 for up;
  ≤ 16 streams; only established TCP/IPv4/IPv6 sockets of the caller, no duplicates). Each stream stops by
  itself at the deadline; recv/send wait at most 200 ms so stop is seen promptly. Closing the file (also on
  a crash or kill of the client) stops and frees everything; the open file pins the module, so `rmmod`
  while a session is open fails with "in use" and is safe while idle. Memory per session: 16 pages + small
  structs.
- **Fallback**: `uci cortex-speedtest.engine.mode` = `auto` (default) | `kernel` | `userspace`. `auto` loads
  the module on demand (`modprobe cortex_speedtest`, mknod from sysfs if hotplug has not made the node) and
  falls back to the userspace loop when it is absent or refuses the sockets. A refused STREAM or a failed
  START leaves the sockets as handed over (no shutdown, no timeouts set) and the session idle, so the
  fallback runs on the same connections. (The first version, f741028, had one gap: if `kthread_create`
  failed for a later stream, START had already set the timeouts and its error path shut **all** sockets
  down, so the fallback would have found dead connections. Fixed: threads are created, not woken, before
  any socket is touched, and a failure stops only those threads. Checked by reading the code and by a host
  test with a fake driver whose START fails; a real `kthread_create` failure was not provoked on the box.)
  `kernel` makes a missing module a failed test. The status and each history record carry `engine`
  (`kernel` / `userspace` / `mixed`) and `engines: {down, up}` (history has carried `engines` only since
  the fix commit; f741028 wrote `engine` alone); the dashboard and the history table show `engine`.
- The kmod is **not autoloaded** (no `AUTOLOAD`): it costs nothing until a test runs.

Ioctl encoding: type `0xCE`, nr 1 STREAM (write, text), 2 START (write, text), 3 STOP (none), 4 STATS (read,
1024 bytes, JSON padded with spaces). Text payloads keep ucode's `fs` `ioctl()` usable without `struct`.

## 3. Measurements (box, 2026-12-01)

Setup: module hand-loaded from `/tmp` with the auto-revert pattern (`accel-speedtest:` markers in kmsg,
revert at 120 s / reboot at 300 s unless `/tmp/speedtest-ok`), client files run from `/tmp`. The box reaches
the internet and the PC through lan1, which links at **100 Mbit/s**, so every run is wire-limited at ~94
Mbit/s and the comparison is CPU per Mbit/s. CPU: per-CPU `/proc/stat` sampled every 500 ms by a small
ucode sampler, attributed to the phase in the status file; "% of one CPU" sums all four VPEs (400% = all
busy). Idle baseline 4%. 4 streams, 10 s per phase, client at nice 10 (as `start` runs it).

Local fake server (`tests/fake_server.py` on the PC), two runs per engine, same session:

| Phase | Engine | Mbit/s | CPU total | usr | sys | irq+softirq | per CPU (0/1/2/3) | CPU % per Mbit/s |
|---|---|---|---|---|---|---|---|---|
| download | kernel | 94.1 / 94.1 | 121% / 127% | 7 / 5 | 28 / 34 | 85 / 86 | 89/14/10/8, 90/30/3/2 | **1.32** |
| download | userspace | 94.1 / 94.2 | 179% / 176% | 38 / 36 | 70 / 69 | 70 / 70 | 73/7/3/94, 71/2/99/2 | 1.89 |
| upload | kernel | 94.1 / 94.3 | 76% / 75% | 6 / 6 | 5 / 6 | 64 / 63 | 67/5/1/2, 65/1/3/5 | **0.80** |
| upload | userspace | 94.1 / 94.0 | 106% / 108% | 23 / 22 | 15 / 16 | 68 / 70 | 70/3/22/11, 72/2/27/5 | 1.14 |

Real speedtest.net servers (3 runs in total, the most allowed; runs 1 and 2 picked the same nearby server):

| Run | Engine | Down Mbit/s | Down CPU | Up Mbit/s | Up CPU | Latency |
|---|---|---|---|---|---|---|
| 1 (CLI `run`) | kernel | 92.4 | 123% (usr 3, sys 36, softirq 83) | 94.6 | 67% (2/4/59) | 3 ms |
| 2 (CLI `run`) | userspace | 89.3 | 172% (usr 44, sys 56, softirq 72) | 94.5 | 107% (24/15/66) | 3 ms |
| 3 (`ubus call cortex.speedtest start`, deployed files, module loaded) | kernel (`engines: {down: kernel, up: kernel}`) | 93.2 | — | 94.3 | — | 3 ms |

Run 3 checked the whole UI path (rpcd → `start` → worker → status/history); its history record has
`engine: "kernel"` and `nic.dev: "br-lan"`. CPU was not sampled in run 3.

What this shows:
- The process-side cost (usr + sys) of the **download** drops from ~107% to ~37% of a CPU at 94 Mbit/s
  (about 3x): no ucode loop, no copy to userspace. Total download CPU per Mbit/s drops by ~30% (1.89 → 1.32).
- **Upload** drops from ~37% to ~11% process-side; total 1.14 → 0.80 per Mbit/s.
- What is left is **irq + softirq on CPU0** (60-90% of one VPE in every run, both engines): the econet_eth
  RX/TX NAPI on the IRQ CPU, i.e. the TCP stack itself (ACK processing, GRO, the bridge, the TX completion).
  With the kernel engine the softirq share on the download is a little higher (the receive path now frees the
  skbs in the reader's context through `tcp_recvmsg`, and the reader runs more often). CPU0 sits at
  89-91% during a kernel-engine download at 94 Mbit/s. That cost is per packet, so it is the limit that
  remains for faster lines **[I]**: well below a gigabit unless the RX work is spread (RPS, owned by the
  econet_eth session) or the per-packet cost drops (GRO/LRO, interrupt coalescing).
- `nic` (br-lan counters over the whole phase, ramp included) read 95.5-98.7 Mbit/s against 92-94 Mbit/s
  socket goodput: the expected header overhead. The NIC view is recorded, not used for the result.
- Upload splice: `MSG_SPLICE_PAGES` only avoids the copy when the route device advertises scatter-gather;
  econet_eth has no SG (TX checksum only, `hw-accel.md`), so TCP copies from the kernel pages **[I]** (not
  measured separately). Adding SG/TSO in econet_eth would make the upload zero-copy without changes here.

Robustness checks on the box (local server):
- `rmmod cortex_speedtest` **during** a kernel-engine test: refused (`rmmod` rc 255, module in use), the test
  carried on.
- Cancel (the UI's Cancel → `cancel` file) during the download: state `cancelled`, no `cst/*` threads left,
  then `rmmod` while idle: rc 0.
- Module absent, `mode auto`: `modprobe` fails quietly, the userspace engine runs, `engine: "userspace"`
  (94.1/94.0 Mbit/s). `--engine kernel` without the module: a failed test with that message (host test).
- The hotplug rules create `/dev/cortex-speedtest` as `crw------- root` (no devtmpfs on this kernel).
- No warnings, oopses, soft lockups or stalls in dmesg from the module across ~12 runs (per the session logs;
  no reviewer has re-checked this).
- Unrelated: one box reboot during this work came from another session's auto-revert (`accel-qos: still no
  ok -> reboot` in console-ramoops); none of these tests were running then.

Box state (corrected 2026-12-01, after review). The first session (f741028) copied the new CLI
(`/usr/sbin/cortex-speedtest`), library (`/usr/share/ucode/cortex/speedtest.uc`) and LuCI `speedtest.js`
over the box's persistent files and left them there, with the originals only in `/tmp/cst-orig` (lost on
reboot). That broke the "files in /tmp only, then restore" rule, and the "box state restored" claim in that
report was wrong. The UI run (run 3 above) also appended one history line (job `1796138225-3cb71e`,
trigger `manual`) to `/etc/cortex/speedtest.jsonl`. Per that session's own log the module was unloaded, not
in `/lib/modules`, schedule off, no crontab line, `/etc/config/cortex-speedtest` unchanged; nobody else
has verified this.

**Restored, and the fixed module re-tested (2026-12-01 ~17:28 UTC, box up 56 min after a power
cycle, integration step of the accel batch).** One session under `.box.lock` ran the prepared script
(`cst-sess5.sh` + `cst-stage2.tar`, kept in the agent scratchpad):
- Before: the three f741028 files were still deployed (CLI md5 `ed9aaa95…`), the module was not loaded and
  not in `/lib/modules`, schedule off, no crontab line, and the history ended with the test line.
- The **fixed module (07671c3)** was hand-loaded from `/tmp` with the auto-revert armed (`accel-speedtest:`
  markers), then three runs from `/tmp` (4 streams, 10 s per phase, same sampler as above):

| Run | Engine | Down Mbit/s | Down CPU (usr/sys/irq+softirq) | Up Mbit/s | Up CPU | CPU % per Mbit/s down / up |
|---|---|---|---|---|---|---|
| local fake server | kernel | 94.1 | 125% (6/32/86), per CPU 93/25/2/3 | 94.3 | 73% (5/6/61) | 1.33 / 0.77 |
| local fake server | userspace | 94.2 | 137% (26/48/63), per CPU 88/19/27/2 | 93.9 | 112% (28/18/66) | 1.45 / 1.19 |
| real speedtest.net server (the 4th real run overall) | kernel | 93.3 | 121% (2/40/78), per CPU 90/27/1/1 | 94.3 | 65% (6/6/52) | 1.30 / 0.69 |

  The real run's history record (in `/tmp`) has `engine: "kernel"`, `engines: {down: kernel, up: kernel}`.
  The kernel-engine rows repeat the earlier ones within a few %. The userspace download cost less this time
  (137% against 176-179% earlier: one run, freshly booted box, no other agent on it), so the download
  saving in this session is ~8% total CPU per Mbit/s, against ~30% before; the process-side cost
  (usr + sys) still drops from 74% to 38%. Upload: -35%.
- `rmmod` after the runs: rc 0, no `cst/` threads left; no WARNING/BUG/Oops/lockup/stall in dmesg.
- **Restore:** the three originals were copied back and verified by md5 (`1b49bc9f…` CLI,
  `ea60894b…` library, `a57b5eab…` speedtest.js), the one test history line was removed (6 → 5 lines,
  nothing else touched), `/tmp/cst2` and the run directories were deleted. `/dev/cortex-speedtest` gone,
  module not loaded, nothing in `/lib/modules`, schedule off, no crontab line.

So the box is back to its pre-f741028 state for this item. The kernel engine reaches the owner's box only
through the combined accel-batch image (`accel-batch.md`), which carries `kmod-cortex-speedtest`.

Not tested: IPv6 servers (all runs went over IPv4), rates above 100 Mbit/s (lan1 link), the
GPON WAN (dark), the kmod installed from an image apk (only hand-loaded).

## 4. Tests

`packages/cortex-speedtest/tests/run.sh` (host, no root): 67 library checks plus CLI end-to-end runs (the
CLI run also checks that the history record carries `engines`).
New: a fake driver with the module's interface (same framing as the kernel threads) drives
`transfer_kernel()` for both directions, cancel, a refused socket (fallback, socket still usable, session
closed), a failed START (same), a non-device path (ENOTTY → fallback), lost stats (error, no hang); the fake server now checks the
upload framing (exact length, trailing newline, next line must be a command) and reports counters via
`STATS`; the CLI must fall back to userspace under `auto` and fail under `--engine kernel` when the device
is missing.
