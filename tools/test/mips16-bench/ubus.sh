#!/bin/sh
# ubus.sh [rounds] [calls]: ubusd + libubus + libubox + libblobmsg_json + json-c, MIPS16 vs
# MIPS32. A private ubusd on /tmp/m16b/ubus-NN.sock (the system bus is not touched), an
# echo server and a client, both ucode (ucode-mod-ubus/uloop). The MIPS16 stack is the
# installed one; the MIPS32 stack is ubusd, ucode, libucode, the ubus/uloop modules and
# all libraries from /tmp/m16b/m32 (LD_LIBRARY_PATH; the modules via ucode -L).
# CPU per stack = ticks (utime+stime, 10 ms) of ubusd + server + client over <calls>.
D=/tmp/m16b
ROUNDS=${1:-5} N=${2:-2000}
PIDS=
cleanup() { for p in $PIDS; do kill $p 2>/dev/null; done; sleep 1; for p in $PIDS; do kill -9 $p 2>/dev/null; done; rm -rf $D; }
trap cleanup EXIT INT TERM HUP
echo "accel-mips16: private ubusd benchmark on /tmp/m16b from /tmp" > /dev/kmsg
cd $D || exit 1
ticks() { awk '{print $14+$15}' /proc/$1/stat 2>/dev/null || echo 0; }
stack() { # 16|32
	S=$D/ubus-$1.sock
	if [ $1 = 16 ]; then
		/sbin/ubusd -s $S & U=$!
		sleep 1
		nice -n 5 ucode ubus-srv.uc $S & V=$!
	else
		LD_LIBRARY_PATH=$D/m32 $D/m32/ubusd -s $S & U=$!
		sleep 1
		LD_LIBRARY_PATH=$D/m32 nice -n 5 $D/m32/ucode -L "$D/m32/umod/*.so" ubus-srv.uc $S & V=$!
	fi
	PIDS="$PIDS $U $V"
	sleep 1
}
stack 16; U16=$U V16=$V
stack 32; U32=$U V32=$V
# which ELF objects the MIPS32 server really mapped (must all be /tmp/m16b/m32)
grep -o '/[^ ]*\.so[^ ]*' /proc/$V32/maps | sort -u | sed 's/^/m32 server maps /'
grep -o '/[^ ]*\.so[^ ]*' /proc/$U32/maps | sort -u | sed 's/^/m32 ubusd maps /'
cli() { # 16|32: run client, print its user+sys seconds
	if [ $1 = 16 ]; then
		{ time -p nice -n 5 ucode ubus-cli.uc $D/ubus-16.sock $N; } 2>&1
	else
		{ time -p env LD_LIBRARY_PATH=$D/m32 nice -n 5 $D/m32/ucode -L "$D/m32/umod/*.so" ubus-cli.uc $D/ubus-32.sock $N; } 2>&1
	fi | awk '/^calls/{c=$0}/^user/{u=$2}/^sys/{s=$2}END{printf "%s cli_ms=%d", c, (u+s)*1000}'
}
one() { # 16|32 round
	eval u=\$U$1 v=\$V$1
	a=$(ticks $u) b=$(ticks $v)
	r=$(cli $1)
	c=$(ticks $u) e=$(ticks $v)
	echo "r$2 mips$1 $r ubusd_ms=$(( (c-a)*10 )) srv_ms=$(( (e-b)*10 ))"
}
for round in $(seq $ROUNDS); do
	if [ $((round % 2)) = 1 ]; then one 16 $round; one 32 $round; else one 32 $round; one 16 $round; fi
done | tee $D/log
awk '{ for (i = 3; i <= NF; i++) { split($i, a, "="); if (a[1] ~ /_ms$/) { k = $2 " " a[1]; s[k] += a[2]; n[k]++; t[$2] += a[2] } } }
	END { for (k in s) printf "%-22s mean=%.0f ms\n", k, s[k] / n[k]; for (b in t) printf "%-22s total mean=%.0f ms\n", b, t[b] / n[b " cli_ms"] }' $D/log | sort
