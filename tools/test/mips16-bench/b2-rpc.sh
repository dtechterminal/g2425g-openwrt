#!/bin/sh
# b2-rpc.sh [rounds] [calls]: rpcd-mod-luci (luci.so) MIPS16 vs MIPS32. A private ubusd
# on /tmp/m16b/ubus.sock (the system bus is not touched) and two rpchost processes, each
# loading one build of luci.so with that build's libuci/libiwinfo (LD_LIBRARY_PATH); they
# register "luci-rpc" objects on the private bus (one at a time: the object name is the
# same, so each build gets its own ubusd). The client calls getNetworkDevices,
# getBoardJSON and getWirelessDevices (as LuCI's status pages do); CPU = ticks of the
# rpchost process. getHostHints/getDHCPLeases need the dhcp/odhcpd objects, which are
# not on the private bus, so they would measure only an error path; not run.
. ./lib2.sh
R=${1:-5} N=${2:-200}
echo "mips16-b2: private ubusd + rpcd-mod-luci host on /tmp/m16b" > /dev/kmsg
for b in 16 32; do
	/sbin/ubusd -s $D/ubus$b.sock & PIDS="$PIDS $!"
	sleep 1
	LD_LIBRARY_PATH=$D/m$b nice -n 5 bin/rpchost $D/ubus$b.sock $D/m$b/luci.so 2>$D/rpc$b.err & PIDS="$PIDS $!"; eval P$b=$!
done
sleep 2
for b in 16 32; do eval p=\$P$b; echo "rpchost$b $(cat $D/rpc$b.err) maps: $(grep -o '/tmp/m16b/m[0-9]*/[^ ]*' /proc/$p/maps | sort -u | tr '\n' ' ')"
	echo " getNetworkDevices bytes: $(ubus -s $D/ubus$b.sock call luci-rpc getNetworkDevices | wc -c)"; done
one() {
	eval p=\$P$1; a=$(ticks $p)
	i=0; while [ $i -lt $N ]; do
		ubus -s $D/ubus$1.sock call luci-rpc getNetworkDevices >/dev/null
		ubus -s $D/ubus$1.sock call luci-rpc getBoardJSON >/dev/null
		ubus -s $D/ubus$1.sock call luci-rpc getWirelessDevices >/dev/null 2>&1
		i=$((i+1)); done
	b=$(ticks $p); echo "server_ms=$(( (b-a)*10 ))"
}
ab rpcd-luci $R one | tee $D/log
stats $D/log
uptime
