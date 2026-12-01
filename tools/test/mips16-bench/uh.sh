#!/bin/sh
# uh.sh static|luci [rounds]: uhttpd MIPS16 (/usr/sbin/uhttpd) vs MIPS32 (/tmp/m16b/m32/uhttpd).
# Two private uhttpd instances on 127.0.0.1:18016 / :18032; the real instance on :80/:443
# is not touched. Server CPU = utime+stime+cutime+cstime of the uhttpd process from
# /proc/<pid>/stat (USER_HZ=100, so 10 ms ticks; cutime/cstime cover the forked LuCI
# handler children once reaped). Order alternates every round. Both instances are
# killed and /tmp/m16b is removed on exit.
#  static: 500 GETs of luci.js (29.6 KB) and of index.html per instance per round.
#  luci:   5 GETs of /cgi-bin/luci/ (the unauthenticated login page) per instance per
#          round, with the real instance's options (-r, -u /ubus, -k 20 -A 1 -R), and
#          each instance's stderr kept for the log.
D=/tmp/m16b
MODE=${1:-static} ROUNDS=${2:-10}
P16= P32=
cleanup() {
	for p in $P16 $P32; do kill $p 2>/dev/null; done
	sleep 1
	for p in $P16 $P32; do kill -9 $p 2>/dev/null; done
	pkill -9 -f 'uhttpd.*127.0.0.1:180[13][62]' 2>/dev/null
	for f in $D/err16 $D/err32; do [ -s $f ] && { echo "== $f"; tail -20 $f; }; done
	rm -rf $D
}
trap cleanup EXIT INT TERM HUP
echo "accel-mips16: uhttpd $MODE benchmark on 127.0.0.1:18016/18032 from /tmp" > /dev/kmsg
cd $D || exit 1
if [ "$MODE" = luci ]; then
	UHARGS="-f -h /www -r bench -x /cgi-bin -u /ubus -o /cgi-bin/luci -O /usr/share/ucode/luci/uhttpd.uc -t 60 -T 30 -k 20 -A 1 -n 3 -N 100 -R"
	PATHS="/cgi-bin/luci/" N=${N:-5}
else
	UHARGS="-f -h /www -x /cgi-bin -o /cgi-bin/luci -O /usr/share/ucode/luci/uhttpd.uc -t 60 -T 30 -k 0 -n 3 -N 100"
	PATHS="/luci-static/resources/luci.js /index.html" N=${N:-500}
fi
/usr/sbin/uhttpd $UHARGS -p 127.0.0.1:18016 2>$D/err16 & P16=$!
LD_LIBRARY_PATH=$D/m32 $D/m32/uhttpd $UHARGS -p 127.0.0.1:18032 2>$D/err32 & P32=$!
sleep 2
ticks() { awk '{print $14+$15+$16+$17}' /proc/$1/stat 2>/dev/null || echo DEAD; }
run() { # label pid port path n
	a=$(ticks $2); r=$(ucode hget.uc $3 "$4" $5); b=$(ticks $2)
	case "$a$b" in *DEAD*) d=DEAD;; *) d=$((b-a));; esac
	echo "$1 $4 n=$5 server_ticks=$d $r"
}
for round in $(seq $ROUNDS); do
	for p in $PATHS; do
		if [ $((round % 2)) = 1 ]; then
			run "r$round mips16" $P16 18016 $p $N; run "r$round mips32" $P32 18032 $p $N
		else
			run "r$round mips32" $P32 18032 $p $N; run "r$round mips16" $P16 18016 $p $N
		fi
	done
done | tee $D/log
for p in $P16 $P32; do echo "pid $p $(awk '{print "utime="$14" stime="$15" cutime="$16" cstime="$17}' /proc/$p/stat 2>/dev/null || echo DEAD)"; done
# per build and path: mean, sample sd and min/max of server ticks per round
awk '$5 ~ /server_ticks=[0-9]/ { split($5, a, "="); k = $2 " " $3; n[k]++; s[k] += a[2]; q[k] += a[2] * a[2];
	if (!(k in mn) || a[2] < mn[k]) mn[k] = a[2]; if (a[2] > mx[k]) mx[k] = a[2] }
	END { for (k in n) { m = s[k] / n[k]; v = n[k] > 1 ? (q[k] - n[k] * m * m) / (n[k] - 1) : 0;
		printf "%-45s rounds=%d mean=%.1f sd=%.1f min=%d max=%d\n", k, n[k], m, sqrt(v > 0 ? v : 0), mn[k], mx[k] } }' $D/log | sort
