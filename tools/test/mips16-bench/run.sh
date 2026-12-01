#!/bin/sh
# run.sh: ucode + opencore-amr CPU benchmark, MIPS16 (installed) vs MIPS32 (/tmp).
# Runs from /tmp/m16b (see stage.sh); nothing outside /tmp/m16b is touched and
# the directory is removed on exit. Hold the box lock while it runs.
# Timing: ucode rows are user+sys from busybox `time -p` around the whole
# process; the AMR rows are CLOCK_PROCESS_CPUTIME_ID around the encode and the
# decode calls only (amrbench.c), so PCM generation and process start-up are
# excluded. Rounds are interleaved (16, 32, 16, 32, ...), all under nice 5.
D=/tmp/m16b
ROUNDS=${ROUNDS:-3}
FRAMES=${FRAMES:-1500}	# 1500 frames = 30 s of audio
trap 'rm -rf $D' EXIT INT TERM HUP
cd $D || exit 1
echo "accel-mips16: ucode + opencore-amr benchmark from /tmp (no system files touched)" > /dev/kmsg
t() { # label, cmd...: print user+sys seconds via busybox time
	l=$1; shift
	r=$( { time -p nice -n 5 "$@" >/dev/null; } 2>&1 | awk '/^user/{u=$2}/^sys/{s=$2}/^real/{r=$2}END{printf "real=%s user=%s sys=%s", r, u, s}')
	echo "$l $r"
}
md5sum /usr/lib/libucode.so.* m32/libucode.so.* | sed 's#  # #'
for round in $(seq $ROUNDS); do
	for w in vm str arr js; do
		t "r$round $w mips16 " /usr/bin/ucode bench.uc $w
		t "r$round $w mips32 " env LD_LIBRARY_PATH=$D/m32 $D/m32/ucode bench.uc $w
		t "r$round $w m32vm-only" env LD_LIBRARY_PATH=$D/m32vm $D/m32/ucode bench.uc $w
	done
done
for round in $(seq $ROUNDS); do
	echo "r$round amr mips16 $(LD_LIBRARY_PATH=$D/amr16 nice -n 5 ./amrbench $FRAMES)"
	echo "r$round amr mips32 $(LD_LIBRARY_PATH=$D/amr32 nice -n 5 ./amrbench $FRAMES)"
done
uptime
