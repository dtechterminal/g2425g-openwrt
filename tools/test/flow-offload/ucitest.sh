#!/bin/sh
# ucitest.sh: run the flow-offload uci-defaults script against scratch config
# and delta directories on the box. /etc/config and /tmp/.uci are never used:
# the uci wrapper passes -c (config dir) and -t (change-file dir), because
# `uci -c` alone still keeps its changes in /tmp/.uci/<package>, where a
# commit would also take any pending changes of the live config.
#
#   cat configs/staged/uci-defaults/95-g2425g-flow-offload | OW ... 'cat > /tmp/fo-ucit.sh'
#   OW ... 'sh -s /tmp/fo-ucit.sh' < tools/test/flow-offload/ucitest.sh
#
# Prints one line per case and PASS/FAIL against the expected result.
SCRIPT=${1:-/tmp/fo-ucit.sh}
T=/tmp/fo-ucit; rm -rf $T; mkdir -p $T/bin $T/c $T/d
printf '#!/bin/sh\nexec /sbin/uci -c %s -t %s "$@"\n' $T/c $T/d > $T/bin/uci; chmod +x $T/bin/uci
fail=0

t() {	# NAME FIREWALL-OPTS SYSTEM-OPTS EXPECT-FO EXPECT-HW EXPECT-MARKER
	printf "config defaults\n\toption input 'REJECT'\n$2" > $T/c/firewall
	printf "config system\n\toption hostname 'x'\n$3" > $T/c/system
	rm -rf $T/d/*
	PATH=$T/bin:$PATH sh "$SCRIPT"; rc=$?
	fo=$($T/bin/uci -q get firewall.@defaults[0].flow_offloading)
	hw=$($T/bin/uci -q get firewall.@defaults[0].flow_offloading_hw)
	mk=$($T/bin/uci -q get system.@system[0].g2425g_flow_offload)
	# uci commit can leave a zero-length delta file behind. Check changes,
	# and read the committed files with an empty savedir as a second check.
	pend=$($T/bin/uci -q changes | wc -l)
	mkdir -p "$T/empty"
	cfo=$(/sbin/uci -c "$T/c" -t "$T/empty" -q get 'firewall.@defaults[0].flow_offloading')
	chw=$(/sbin/uci -c "$T/c" -t "$T/empty" -q get 'firewall.@defaults[0].flow_offloading_hw')
	cmk=$(/sbin/uci -c "$T/c" -t "$T/empty" -q get 'system.@system[0].g2425g_flow_offload')
	[ "$fo:$hw:$mk" = "$cfo:$chw:$cmk" ] || pend=commit-mismatch
	if [ "$rc" = 0 ] && [ "$fo" = "$4" ] && [ "$hw" = "$5" ] && [ "$mk" = "$6" ] && [ "$pend" = 0 ]; then r=PASS; else r=FAIL; fail=1; fi
	echo "$r $1: rc=$rc fo='$fo' hw='$hw' marker='$mk' uncommitted=$pend (want fo='$4' hw='$5' marker='$6')"
}

# fresh install: option unset, no marker -> on
t fresh                 ""                                                  ""                                   1 "" 1
# owner chose Off in Cortex ('0' written) -> kept
t owner-off             "\toption flow_offloading '0'\n"                    ""                                   0 "" 1
# owner chose Hardware -> kept, hw untouched
t owner-hw              "\toption flow_offloading '1'\n\toption flow_offloading_hw '1'\n" ""                     1 1  1
# The first image with the default, on an existing config where the owner
# unticked offloading in LuCI (LuCI deletes the option, no marker yet). This
# is indistinguishable from "never set", so offloading IS turned on. The
# notes and the script header say so; this case pins that behaviour.
t luci-unticked-no-marker ""                                                ""                                   1 "" 1
# a later image, owner unticked in LuCI after the first one -> not overridden
t luci-unticked-marker  ""                                                  "\toption g2425g_flow_offload '1'\n" "" "" 1
# no defaults section at all -> nothing written, no marker
printf "config system\n\toption hostname 'x'\n" > $T/c/system; : > $T/c/firewall; rm -rf $T/d/*
PATH=$T/bin:$PATH sh "$SCRIPT"; rc=$?
mk=$($T/bin/uci -q get system.@system[0].g2425g_flow_offload)
if [ "$rc" = 0 ] && [ -z "$mk" ] && [ ! -s $T/c/firewall ]; then echo "PASS no-defaults: rc=$rc marker='$mk'"; else echo "FAIL no-defaults: rc=$rc marker='$mk'"; fail=1; fi

rm -rf $T
# the live config must be unchanged by all of the above
echo "live firewall flow_offloading lines: $(grep -c flow_offloading /etc/config/firewall); live pending firewall changes: $(uci -q changes firewall | wc -l)"
exit $fail
