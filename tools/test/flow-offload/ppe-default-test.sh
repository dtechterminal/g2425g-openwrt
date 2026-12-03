#!/bin/sh
# ppe-default-test.sh: run uci-defaults/96-g2425g-ppe against scratch config
# and delta directories, with the en75_ppe flag read from a scratch file
# instead of /sys/module/econet_eth. /etc/config and /tmp/.uci are never used
# (see ucitest.sh). Runs on the box (/sbin/uci), or on a host with the uci
# that `make -C tools/test/flow-offload host-uci` builds into build/uci from
# OpenWrt's dl/ source (or any other one given as UCI=):
#
#   make -C tools/test/flow-offload host-uci
#   tools/test/flow-offload/ppe-default-test.sh [96-g2425g-ppe]
#
# The script must exit 1 (so boot keeps it in /etc/uci-defaults) on every
# boot without the PPE, and apply the default once on the first boot with it.
[ -n "$UCI" ] || [ ! -x /sbin/uci ] || UCI=/sbin/uci
UCI=${UCI:-$(cd "$(dirname "$0")" && pwd)/build/uci}
[ -x "$UCI" ] || { echo "SKIP: no uci at $UCI (make -C tools/test/flow-offload host-uci)"; exit 2; }
SRC=${1:-$(dirname "$0")/../../../configs/files/etc/uci-defaults/96-g2425g-ppe}
T=$(mktemp -d) || exit 1
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/c" "$T/d" "$T/empty"
printf '#!/bin/sh\nexec %s -c %s -t %s "$@"\n' "$UCI" "$T/c" "$T/d" > "$T/bin/uci"
chmod +x "$T/bin/uci"
sed "s|/sys/module/econet_eth/parameters/en75_ppe|$T/en75_ppe|" "$SRC" > "$T/96"
grep -q "$T/en75_ppe" "$T/96" || { echo "FAIL: no en75_ppe probe in $SRC"; exit 1; }
fail=0

get() {
	"$T/bin/uci" -q get "$1"
}

# NAME EN75_PPE FIREWALL SYSTEM EXPECT-RC EXPECT-FO EXPECT-HW EXPECT-MARKER
# EN75_PPE "-" means econet_eth is not loaded. FIREWALL "keep" keeps both
# configs from the case before (the next boot); "none" is an empty firewall.
t() {
	case "$3" in
	keep) ;;
	none) : > "$T/c/firewall" ;;
	*) printf "config defaults\n\toption input 'REJECT'\n$3" > "$T/c/firewall" ;;
	esac
	[ "$3" = keep ] || printf "config system\n\toption hostname 'x'\n$4" > "$T/c/system"
	rm -f "$T"/d/*
	rm -f "$T/en75_ppe"
	[ "$2" = - ] || echo "$2" > "$T/en75_ppe"
	PATH="$T/bin:$PATH" sh "$T/96" >/dev/null 2>&1; rc=$?
	fo=$(get 'firewall.@defaults[0].flow_offloading')
	hw=$(get 'firewall.@defaults[0].flow_offloading_hw')
	mk=$(get 'system.@system[0].g2425g_ppe_default')
	pend=$("$T/bin/uci" -q changes | wc -l)
	cfo=$("$UCI" -c "$T/c" -t "$T/empty" -q get 'firewall.@defaults[0].flow_offloading')
	chw=$("$UCI" -c "$T/c" -t "$T/empty" -q get 'firewall.@defaults[0].flow_offloading_hw')
	cmk=$("$UCI" -c "$T/c" -t "$T/empty" -q get 'system.@system[0].g2425g_ppe_default')
	[ "$fo:$hw:$mk" = "$cfo:$chw:$cmk" ] || pend=commit-mismatch
	if [ "$rc" = "$5" ] && [ "$fo" = "$6" ] && [ "$hw" = "$7" ] && [ "$mk" = "$8" ] && [ "$pend" = 0 ]; then
		r=PASS
	else
		r=FAIL fail=1
	fi
	echo "$r $1: rc=$rc fo='$fo' hw='$hw' marker='$mk' uncommitted=$pend (want rc=$5 fo='$6' hw='$7' marker='$8')"
}

# PPE switched off or recovered: nothing written, script kept (rc 1)
t ppe-off               N  ""                                   ""                                     1 "" "" ""
# the next boot loads the PPE: default applied, marker set, script removed
t then-ppe-on           Y  keep                                 ""                                     0 1 1 1
# driver not loaded at all: kept as well
t no-driver             -  ""                                   ""                                     1 "" "" ""
# a Cortex choice (Software here) before the first PPE boot sets the marker: kept as chosen
t cortex-choice-ppe-off N  "\toption flow_offloading '1'\n"     "\toption g2425g_ppe_default '1'\n"    0 1 "" 1
t cortex-choice-ppe-on  Y  keep                                 ""                                     0 1 "" 1
# flow_offloading_hw set by hand ('0'): neither flag touched, marker set
t hw-explicit-off       Y  "\toption flow_offloading '1'\n\toption flow_offloading_hw '0'\n" "" 0 1 0 1
# owner chose Off ('0'): left alone, marker set
t owner-off             Y  "\toption flow_offloading '0'\n"     ""                                     0 0 "" 1
# no defaults section: nothing written, no marker
t no-defaults           Y  none                                 ""                                     0 "" "" ""
exit $fail
