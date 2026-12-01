# mips16-bench: MIPS16 vs plain MIPS32 userspace on the box

The measurements in `notes/research/chip-docs.md` §10 (plan #4) come from these
scripts. Everything runs from `/tmp/m16b` on the box with `LD_LIBRARY_PATH`; no
installed file is replaced and each box script removes `/tmp/m16b` on exit.
Hold the box lock (`flock .box.lock ...`) for every run.

| File | What it is |
|---|---|
| `stage.sh <openwrt> <out> [amr16 dir]` | collects the MIPS32 builds from `build_dir/.../ipkg-mipsel_24kc` (after a build with `CONFIG_PKG_NO_MIPS16`), builds `amrbench`, copies the scripts |
| `build.sh [openwrt]` | cross-compiles `amrbench.c` and `zbench.c` (`-O2`, plain MIPS32) against the staged `libopencore-amrnb` and `libz` |
| `bench.uc` | ucode CPU cases: `vm` (recursive `fib(22)`), `str`, `arr`, `js` |
| `amrbench.c` | AMR-NB MR122 encode + decode of N synthetic 20 ms frames, checksum of the output |
| `run.sh` | ucode + AMR rows: `ROUNDS=3 FRAMES=1500 sh run.sh` |
| `uh.sh static\|luci [rounds]` | two private uhttpd instances on 127.0.0.1:18016 (MIPS16) / :18032 (MIPS32); server ticks per round, mean/sd |
| `hget.uc` | N sequential HTTP/1.0 GETs, 15 s receive timeout, prints bytes/failures/first status line |
| `ubus.sh [rounds] [calls]` | private ubusd on a `/tmp` socket + ucode echo server (`ubus-srv.uc`) + client (`ubus-cli.uc`) |
| `zbench.c` | zlib `compress2()`/`uncompress()` of a file N times at a level; CPU time of the calls, CRC of the compressed stream |
| `zlib.sh [rounds]` | `zbench` against the installed libz (MIPS16) and `/tmp/m16b/z32` (MIPS32): `luci.js` and `libucode.so`, levels 6 and 1 |
| `boxrun.sh <stage> <cmd>` | uploads the staged tree to `/tmp/m16b`, runs `<cmd>`, checks nothing is left |
| `size.sh <m16 tree> <m32 tree> <label>` | raw and squashfs-xz (image options) size of two package trees |

### Second batch (§10.3)

Here both builds of every candidate run from `/tmp/m16b` (`m16/`, `m32/`): the MIPS16 side is a
saved copy of the `build_dir/.../ipkg-mipsel_24kc` trees from before the change (md5-checked against
the box), the MIPS32 side the same trees after `make package/<p>/compile CONFIG_PKG_NO_MIPS16="..."`
(the list on the command line, so the shared `.config` is not touched). Every box script records the
live services' PIDs and checks them again on exit, and removes `/tmp/m16b`.

| File | What it is |
|---|---|
| `stage2.sh <ipk16> <ipk32> <bin> <out>` | flattens the ELF files of both saved trees into `<out>/m16`, `<out>/m32` (ucode modules into `umod/`), adds the harnesses and scripts |
| `build2.sh <openwrt> <out>` | cross-compiles the harnesses below (plain MIPS32, -O2) |
| `cpurun.c` | runs a command at nice 5, prints user+sys ms from `wait4()` rusage (µs resolution) |
| `pjbench.c` | pjsip INVITE + SDP parse/print loop (libpjsip, libpjmedia, libpjlib-util, libpj) |
| `rpchost.c` | minimal rpcd plugin host: loads one rpcd plugin `.so` on a private ubusd (a second rpcd would purge the real one's UCI savedirs) |
| `iwbench.c` | the libiwinfo calls of rpcd/LuCI per radio, N times |
| `dnsq.c`, `dnsstub.c` | sequential UDP A-query client; TTL-0 stub upstream on 127.0.0.1 |
| `lib2.sh` | shared helpers: PID check, cleanup trap, `ab` (interleaved A/B), `stats` |
| `b2-cli.sh [rounds]` | nft -c, busybox (`shloop.sh`), uci, jsonfilter, rrdtool update and graph, nlbw, curl, pjsip, iwinfo |
| `b2-split.sh [rounds]` | nft split (libnftables vs libnftnl+libmnl), libuci alone, ucode-mod-digest |
| `b2-dns.sh [rounds] [q]` | two private dnsmasq on 127.0.0.1:18516/18532 + stub; server ticks |
| `b2-rpc.sh [rounds] [n]` | rpcd-mod-luci (`luci.so`) in `rpchost` on private ubusds; server ticks |
| `b2-luci.sh [rounds] [n]` | two private uhttpd/LuCI on 127.0.0.1:18116/18132 with `luci-h.uc`, which puts `m<b>/umod` first in require()'s search path; login page, an authenticated page (session made with `ubus call session create/grant`, destroyed on exit), translations |
| `b2-tls.sh [rounds] [n]` | libustream-ssl in two private HTTPS uhttpd; also prints the live daemons' CPU share since boot |

```sh
O=openwrt S=$SCRATCH
# MIPS16 trees: cp -a the build_dir ipkg trees to $S/ipk16/<dir> before switching; then
flock .build.lock make -C $O package/<p>/compile CONFIG_PKG_NO_MIPS16="<list>"   # per candidate
# ... copy the ipkg trees again to $S/ipk32/<dir>
tools/test/mips16-bench/build2.sh $O $S/bin
tools/test/mips16-bench/stage2.sh $S/ipk16 $S/ipk32 $S/bin $S/stage
for t in 'b2-cli.sh 6' 'b2-split.sh 6' 'b2-dns.sh 6 300' 'b2-rpc.sh 6 150' 'b2-luci.sh 6 10' 'b2-tls.sh 6 30'; do
	flock .box.lock tools/test/mips16-bench/boxrun.sh $S/stage "sh $t"
done
```

The MIPS16 side is always the installed system binary or library. For the
AMR MIPS16 library, keep a copy of `libopencore-amrnb.so.0*` from a build made
before the switch and pass its directory to `stage.sh`.

## Timing method

- ucode rows (`run.sh`): user+sys seconds from busybox `time -p` around the
  whole process, `nice -n 5`, MIPS16 and MIPS32 interleaved per round.
- AMR rows (`run.sh`): `CLOCK_PROCESS_CPUTIME_ID` around the
  `Encoder_Interface_Encode` and `Decoder_Interface_Decode` calls only (PCM
  generation and process start-up excluded), 1500 frames, `nice -n 5`. This is
  a different method from the ucode rows.
- zlib rows (`zlib.sh`): `CLOCK_PROCESS_CPUTIME_ID` around the zlib calls
  only, same method as the AMR rows.
- uhttpd and ubus rows: `utime+stime` (+`cutime+cstime` for uhttpd) ticks of
  the server processes from `/proc/<pid>/stat`, `USER_HZ=100`, so each reading
  has a 10 ms granularity; the scripts print the per-round spread.

## Typical run

```sh
tools/test/mips16-bench/stage.sh openwrt $S/stage $S/amr16
B=tools/test/mips16-bench/boxrun.sh   # BOX_SSH="ssh root@192.168.1.1" by default
flock .box.lock $B $S/stage sh run.sh                 # ROUNDS=3 FRAMES=1500
flock .box.lock $B $S/stage sh uh.sh static 10
flock .box.lock $B $S/stage N=5 sh uh.sh luci 2
flock .box.lock $B $S/stage sh ubus.sh 5 2000
flock .box.lock $B $S/stage sh zlib.sh 5
```

Sizes: copy the `ipkg-mipsel_24kc/<pkg>` trees aside before switching a
package, rebuild, then `size.sh old/<pkg> $O/build_dir/.../ipkg-mipsel_24kc/<pkg> <pkg>`.
