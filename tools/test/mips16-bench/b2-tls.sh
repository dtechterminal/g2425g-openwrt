#!/bin/sh
# b2-tls.sh [rounds] [N]: libustream-ssl (the uhttpd TLS glue; the crypto is libmbedtls,
# plain MIPS32 in both cases) MIPS16 vs MIPS32. Two private uhttpd instances (the
# installed binary) serving HTTPS only on 127.0.0.1:18416 / :18432 with the box's own
# certificate; uhttpd dlopen()s libustream-ssl.so, LD_LIBRARY_PATH points it at a
# directory holding only that library. Client: the installed curl, N GETs of luci.js
# (29.6 KB) per round, a new TLS handshake each. Server CPU = ticks per round.
# Also prints the CPU share since boot of the daemons that cannot be A/B tested.
. ./lib2.sh
R=${1:-6} N=${2:-30}
echo "mips16-b2: private uhttpd TLS on 127.0.0.1:18416/18432 from /tmp/m16b" > /dev/kmsg
for b in 16 32; do
	mkdir -p $D/ssl$b; cp -a m$b/libustream-ssl.so $D/ssl$b/
	LD_LIBRARY_PATH=$D/ssl$b /usr/sbin/uhttpd -f -h /www -s 127.0.0.1:184$b -C /etc/uhttpd.crt -K /etc/uhttpd.key \
		-t 60 -T 30 -k 0 -n 3 -N 100 2>$D/err$b & PIDS="$PIDS $!"; eval P$b=$!
done
sleep 2
for b in 16 32; do eval p=\$P$b; echo "m$b: $(curl -sk -o /dev/null -w '%{http_code} %{size_download}' https://127.0.0.1:184$b/luci-static/resources/luci.js) maps $(grep -o '/[^ ]*ustream[^ ]*' /proc/$p/maps | sort -u)"; done
one() { eval p=\$P$1; a=$(ticks $p); i=0; while [ $i -lt $N ]; do curl -sk -o /dev/null https://127.0.0.1:184$1/luci-static/resources/luci.js; i=$((i+1)); done; c=$(ticks $p); echo "server_ms=$(( (c-a)*10 ))"; }
ab ustream-ssl $R one | tee $D/log
stats $D/log
for b in 16 32; do [ -s $D/err$b ] && { echo "== err$b"; tail -3 $D/err$b; }; done
# CPU share since boot (utime+stime ticks / uptime) of the live daemons
up=$(cut -d' ' -f1 /proc/uptime)
for n in procd netifd logd odhcpd hostapd wpa_supplicant dnsmasq nlbwmon collectd ubusd rpcd uhttpd asterisk; do
	for p in $(pidof $n); do awk -v n=$n -v up=$up '{printf "cpu share since boot: %-15s %6d ticks  %.3f%% of one CPU\n", n, $14+$15, ($14+$15)/up}' /proc/$p/stat; done
done
uptime
