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
