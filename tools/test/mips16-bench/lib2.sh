# lib2.sh: shared helpers for the second-batch box scripts (sourced, POSIX sh).
# Layout under /tmp/m16b (stage2.sh): m16/ and m32/ hold the same file names, the
# MIPS16 and MIPS32 builds of the candidate packages; bin/ holds the harnesses.
D=/tmp/m16b
PIDS=
# record the live services' PIDs; checked again at the end
svcpids() { for n in procd ubusd logd rpcd netifd uhttpd dnsmasq odhcpd hostapd wpa_supplicant asterisk nlbwmon collectd; do printf '%s=%s ' $n "$(pidof $n | tr ' ' ,)"; done; }
SVC0=$(svcpids)
cleanup() {
	for p in $PIDS; do kill $p 2>/dev/null; done
	sleep 1
	for p in $PIDS; do kill -9 $p 2>/dev/null; done
	pkill -9 -f '/tmp/m16b/' 2>/dev/null
	cd /
	rm -rf $D
	SVC1=$(svcpids)
	[ "$SVC0" = "$SVC1" ] && echo "services unchanged: $SVC1" || echo "SERVICES CHANGED: before $SVC0 after $SVC1"
}
trap cleanup EXIT INT TERM HUP
cd $D || exit 1
# ticks of a process (utime+stime+cutime+cstime), USER_HZ=100
ticks() { awk '{print $14+$15+$16+$17}' /proc/$1/stat 2>/dev/null || echo DEAD; }
# cpu <cmd...>: user+sys ms of a command incl. its waited-for children (bin/cpurun:
# wait4() rusage, us resolution), nice 5, output discarded
cpu() { $D/bin/cpurun "$@"; }
# ab <label> <rounds> <fn>: calls "<fn> 16" and "<fn> 32", order alternating per round;
# <fn> prints one number (ms), or key=value pairs. Lines: r<n> <label> mips<b> <out>
ab() {
	l=$1 R=$2 f=$3
	for r in $(seq $R); do
		if [ $((r % 2)) = 1 ]; then o="16 32"; else o="32 16"; fi
		for b in $o; do echo "r$r $l mips$b $($f $b)"; done
	done
}
# stats: mean, sample sd, min, max per "<label> <build> [key]" of the numeric fields
stats() {
	awk '{ for (i = 4; i <= NF; i++) { v = $i; k = "ms"; if (index(v, "=")) { split(v, a, "="); k = a[1]; v = a[2] }
		if (v !~ /^-?[0-9.]+$/) continue; id = $2 " " $3 " " k; n[id]++; s[id] += v; q[id] += v * v
		if (!(id in mn) || v + 0 < mn[id]) mn[id] = v + 0; if (!(id in mx) || v + 0 > mx[id]) mx[id] = v + 0 } }
	END { for (id in n) { m = s[id] / n[id]; var = n[id] > 1 ? (q[id] - n[id] * m * m) / (n[id] - 1) : 0
		printf "%-40s n=%d mean=%.1f sd=%.1f min=%g max=%g\n", id, n[id], m, sqrt(var > 0 ? var : 0), mn[id], mx[id] } }' "$@" | sort
}
