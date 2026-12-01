#!/bin/sh
# zlib.sh [rounds]: zlib-ng MIPS16 (the installed /usr/lib/libz.so.1) vs MIPS32
# (/tmp/m16b/z32/libz.so.1), same zbench binary, LD_LIBRARY_PATH picks the library.
# Inputs (read-only): luci.js (text, 29.6 KB) and the installed libucode (an ELF).
# Levels 6 (the zlib default) and 1. Order alternates every round, nice 5.
# Nothing outside /tmp/m16b is touched; the directory is removed on exit.
D=/tmp/m16b
ROUNDS=${1:-5}
trap 'rm -rf $D' EXIT INT TERM HUP
cd $D || exit 1
echo "accel-mips16: zlib benchmark from /tmp (no system files touched)" > /dev/kmsg
L16=$D/z16; mkdir -p $L16; ln -sf /usr/lib/libz.so.1 $L16/libz.so.1
md5sum /usr/lib/libz.so.1 z32/libz.so.1 | sed 's#  # #'
TXT=/www/luci-static/resources/luci.js
BIN=$(ls /usr/lib/libucode.so.* | head -n 1)
one() { # build file iters level
	if [ $1 = 16 ]; then l=$L16; else l=$D/z32; fi
	echo "mips$1 $(basename $2) $(LD_LIBRARY_PATH=$l nice -n 5 ./zbench $2 $3 $4)"
}
for round in $(seq $ROUNDS); do
	for c in "$TXT 100 6" "$TXT 200 1" "$BIN 20 6" "$BIN 40 1"; do
		if [ $((round % 2)) = 1 ]; then
			echo "r$round $(one 16 $c)"; echo "r$round $(one 32 $c)"
		else
			echo "r$round $(one 32 $c)"; echo "r$round $(one 16 $c)"
		fi
	done
done | tee $D/log
# mean and sample sd of compress and decompress seconds per build, file and level
awk 'function sdv(s, q, m) { v = m > 1 ? (q - s * s / m) / (m - 1) : 0; return sqrt(v > 0 ? v : 0) }
	{ k = $2 " " $3 " " $7; split($9, c, "="); split($13, d, "=");
	n[k]++; sc[k] += c[2]; qc[k] += c[2] * c[2]; sd[k] += d[2]; qd[k] += d[2] * d[2] }
	END { for (k in n) printf "%-38s n=%d comp mean=%.3f sd=%.3f  decomp mean=%.3f sd=%.3f\n", k, n[k],
		sc[k] / n[k], sdv(sc[k], qc[k], n[k]), sd[k] / n[k], sdv(sd[k], qd[k], n[k]) }' $D/log | sort -k2,3 -k1
uptime
