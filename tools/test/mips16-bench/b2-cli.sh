#!/bin/sh
# b2-cli.sh [rounds]: CPU-bound command-line workloads, MIPS16 (/tmp/m16b/m16) vs MIPS32
# (/tmp/m16b/m32), same command and inputs, LD_LIBRARY_PATH picks the libraries; user+sys
# ms (bin/cpurun, wait4 rusage) per round, nice 5, order alternating. Read-only or
# under /tmp/m16b. Rows:
#  nft      nft -c -f <fw4 print ruleset> x10 (check only: libnftables parses, evaluates
#           and builds the netlink batch, which is never sent) - libnftables/libnftnl/libmnl
#  busybox  <busybox> sh shloop.sh 8, every applet linked to the same busybox (private PATH)
#  uci      uci show (all of /etc/config) x30 - libuci (uci CLI from the same build)
#  jsonfilter  jsonfilter over the board/ubus JSON documents x40
#  rrd      rrdtool create + 2000 updates (rrdtool - batch) on a temp RRD + 20x fetch
#  rrdgraph rrdtool graph x10 of the live collectd load/cpu RRDs (read-only, PNG to
#           /tmp/m16b), the call luci-app-statistics makes for every chart
#  nlbw     nlbw -c json x20 against the live nlbwmon socket (read-only query; the
#           client side of the nlbwmon binary, as nlbwmon-action/LuCI runs it)
#  curl     curl x50 of luci.js (29.6 KB) from the box's own uhttpd on 127.0.0.1:80
#  pjsip    pjbench 2000: SIP INVITE + SDP parse/print (pjsip, pjmedia, pjlib-util, pj)
#  iwinfo   iwbench 100 over the Wi-Fi interfaces (libiwinfo, read-only nl80211 queries)
. ./lib2.sh
R=${1:-5}
echo "mips16-b2: CLI benchmarks from /tmp/m16b (no system files touched)" > /dev/kmsg
fw4 print > $D/rules.nft 2>/dev/null
echo "ruleset: $(wc -l < $D/rules.nft) lines"
L() { echo $D/m$1; }
nft_() { cpu env LD_LIBRARY_PATH=$(L $1) sh -c "for i in 1 2 3 4 5 6 7 8 9 10; do $(L $1)/nft -c -f $D/rules.nft || exit 1; done"; }
# busybox: a private PATH where every applet is a link to that busybox
# (the applet list is taken from the installed links; busybox --list is not built in)
APPLETS=$(find /bin /sbin /usr/bin /usr/sbin -maxdepth 1 -type l | while read l; do case $(readlink $l) in *busybox) basename $l;; esac; done)
for b in 16 32; do mkdir -p $D/bb$b; for a in $APPLETS; do ln -sf $D/m$b/busybox $D/bb$b/$a; done; done
echo "busybox applets linked: $(echo $APPLETS | wc -w)"
bb_() { cpu env PATH=$D/bb$1 $D/m$1/busybox sh $D/shloop.sh 8; }
uci_() { cpu env LD_LIBRARY_PATH=$(L $1) sh -c "for i in \$(seq 30); do $(L $1)/uci show >/dev/null || exit 1; done"; }
ubus call system board > $D/board.json; ubus call network.interface dump > $D/ifdump.json
jf_() { cpu env LD_LIBRARY_PATH=$(L $1) sh -c "for i in \$(seq 40); do $(L $1)/jsonfilter -i $D/ifdump.json -e '@.interface[*].interface' -e '@.interface[@.up=true].device' -e '@.interface[*][\"ipv4-address\"][*].address' >/dev/null; $(L $1)/jsonfilter -i $D/board.json -e '@.release.revision' -e '@.model' >/dev/null; done"; }
rrd_() {
	r=$D/t$1.rrd; rm -f $r
	LD_LIBRARY_PATH=$(L $1) $(L $1)/rrdtool create $r --step 1 --start 1000000000 DS:rx:DERIVE:120:0:U DS:tx:DERIVE:120:0:U RRA:AVERAGE:0.5:1:3600 RRA:AVERAGE:0.5:60:1440 RRA:MAX:0.5:60:1440
	cpu env LD_LIBRARY_PATH=$(L $1) sh -c "t=1000000001; v=0; while [ \$t -lt 1000002001 ]; do echo \"update $r \$t:\$v:\$((v*2))\"; t=\$((t+1)); v=\$((v+12345)); done | $(L $1)/rrdtool - >/dev/null; for i in \$(seq 20); do $(L $1)/rrdtool fetch $r AVERAGE --start 1000000001 --end 1000002000 >/dev/null; done"
}
RRDDIR=/tmp/rrd/$(ls /tmp/rrd | head -n 1)
rrdg_() { cpu env LD_LIBRARY_PATH=$(L $1) sh -c "for i in 1 2 3 4 5 6 7 8 9 10; do $(L $1)/rrdtool graph $D/g$1.png -a PNG -s -3600 -w 600 -h 150 \
	DEF:a=$RRDDIR/load/load.rrd:shortterm:AVERAGE DEF:b=$RRDDIR/load/load.rrd:midterm:AVERAGE \
	DEF:c=$RRDDIR/memory/memory-used.rrd:value:AVERAGE LINE1:a#ff0000:short LINE1:b#00ff00:mid AREA:c#0000ff:mem \
	GPRINT:a:AVERAGE:%5.2lf GPRINT:c:MAX:%5.0lf || exit 1; done"; }
# nlbwmon runs as the client when called as "nlbw"
for b in 16 32; do mkdir -p $D/n$b; ln -sf $D/m$b/nlbwmon $D/n$b/nlbw; done
nlbw_() { cpu env LD_LIBRARY_PATH=$(L $1) sh -c "for i in \$(seq 20); do $D/n$1/nlbw -c json >/dev/null || exit 1; done"; }
# no Host header: uhttpd redirects plain HTTP to HTTPS (93-g2425g-https-redirect)
# only for requests that carry one, so this still fetches the file itself
curl_() { cpu env LD_LIBRARY_PATH=$(L $1) sh -c "for i in \$(seq 50); do $(L $1)/curl -sf --http1.0 -H 'Host:' -o /dev/null http://127.0.0.1/luci-static/resources/luci.js || exit 1; done"; }
pj_() { LD_LIBRARY_PATH=$(L $1) nice -n 5 bin/pjbench 2000 | sed 's/.*cpu_s=\([0-9.]*\).*/\1/' | awk '{printf "%d", $1*1000}'; }
# the Wi-Fi netdevs if any are up, else the phys (libiwinfo accepts phy names too)
IFS_W=$(for n in /sys/class/net/*; do [ -d $n/wireless ] || [ -d $n/phy80211 ] && basename $n; done | tr '\n' ' ')
[ -n "$IFS_W" ] || IFS_W=$(ls /sys/class/ieee80211 | tr '\n' ' ')
iw_() { LD_LIBRARY_PATH=$(L $1) nice -n 5 bin/iwbench 100 $IFS_W | sed 's/.*cpu_s=\([0-9.]*\).*/\1/' | awk '{printf "%d", $1*1000}'; }
# sanity: same output from both builds
for b in 16 32; do
	echo "check m$b: nft $(LD_LIBRARY_PATH=$(L $b) $(L $b)/nft -c -f $D/rules.nft && echo ok)" \
	"uci $(LD_LIBRARY_PATH=$(L $b) $(L $b)/uci show | md5sum | cut -c1-8)" \
	"bb $(PATH=$D/bb$b $D/m$b/busybox sh $D/shloop.sh 1 | md5sum | cut -c1-8)" \
	"pj $(LD_LIBRARY_PATH=$(L $b) bin/pjbench 10)" "iw($IFS_W) $(LD_LIBRARY_PATH=$(L $b) bin/iwbench 1 $IFS_W)"
done
for b in 16 32; do echo "check m$b: rrdgraph $(LD_LIBRARY_PATH=$(L $b) $(L $b)/rrdtool graph $D/g$b.png -s -3600 DEF:a=$RRDDIR/load/load.rrd:shortterm:AVERAGE LINE1:a#ff0000 2>&1 | head -n 1)" \
	"nlbw $(LD_LIBRARY_PATH=$(L $b) $D/n$b/nlbw -c json | md5sum | cut -c1-8)"; done
for w in ${ROWS:-nft busybox uci jsonfilter rrd rrdgraph nlbw curl pjsip iwinfo}; do
	case $w in nft) f=nft_;; busybox) f=bb_;; uci) f=uci_;; jsonfilter) f=jf_;; rrd) f=rrd_;; rrdgraph) f=rrdg_;; nlbw) f=nlbw_;;
		curl) f=curl_;; pjsip) f=pj_;; iwinfo) f=iw_;; esac
	ab $w $R $f
done | tee $D/log
stats $D/log
uptime
