#!/bin/sh
# b2-dns.sh [rounds] [rounds of queries]: dnsmasq MIPS16 vs MIPS32. Two private dnsmasq
# instances on 127.0.0.1:18516 / :18532 (no DHCP, no config file, no resolv.conf, no
# ubus, no pid file, no lease file), both forwarding to a private stub on 127.0.0.1:18553
# that answers with TTL 0 so every query is forwarded (the dnsmasq work of a cache miss),
# plus a fixed --address entry (served locally) and a cached name. Server CPU = ticks
# of each dnsmasq per round. The live dnsmasq on :53 is not touched.
. ./lib2.sh
R=${1:-5} Q=${2:-300}
echo "mips16-b2: private dnsmasq on 127.0.0.1:18516/18532 from /tmp/m16b" > /dev/kmsg
bin/dnsstub 18553 & PIDS="$PIDS $!"
for b in 16 32; do
	LD_LIBRARY_PATH=$D/m$b $D/m$b/dnsmasq -k -C /dev/null -i lo --bind-interfaces \
		--listen-address=127.0.0.1 -p 185$b -r /dev/null --no-resolv --server=127.0.0.1#18553 --no-hosts \
		--address=/local.m16b/10.9.9.9 --cache-size=1000 -x $D/dnsmasq$b.pid --user=root --group=root \
		--log-facility=/dev/null 2>$D/dnsmasq$b.err &
	PIDS="$PIDS $!"; eval P$b=$!
done
sleep 2
for b in 16 32; do eval p=\$P$b; echo "dnsmasq$b pid $p $(bin/dnsq 185$b 1 fwd.example local.m16b) $(head -c 300 $D/dnsmasq$b.err)"; done
NAMES="a.fwd.example b.fwd.example c.fwd.example local.m16b"
one() { eval p=\$P$1; a=$(ticks $p); r=$(bin/dnsq 185$1 $Q $NAMES); b=$(ticks $p); echo "server_ms=$(( (b-a)*10 )) $r"; }
ab dnsmasq $R one | tee $D/log
stats $D/log
uptime
