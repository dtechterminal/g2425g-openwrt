#!/bin/sh
# G-2425G (EN7528) receive steering. /etc/init.d/packet_steering runs this
# instead of the generic script when it exists; $1 is the packet_steering
# setting (0 off, 1 on, 2 all CPUs).
#
# The generic script does the Ethernet part: econet_eth takes its interrupt
# and runs its softirq NAPI on CPU0, and RPS spreads the stack work over
# CPUs 2-3, the core CPU0 does not share with its sibling VPE CPU1
# (notes/research/hw-accel.md §5).
#
# Wi-Fi: the two mt76 radios (MT7603E, MT7663) run RX and TX-done in NAPI
# threads, napi/phyN-M. Their interrupts (INTx on the MT7603E, MSI on the
# MT7663) come out of the PCIe controllers' chained handlers, which have no
# affinity to set, so they stay on CPU0; the threads are what can move. Keep them on core 1 (CPUs 2 and 3),
# away from CPU0 and its sibling VPE, CPU1, which share core 0's pipeline.
# The generic script only places them while a Wi-Fi netdev exists, by load,
# so this also covers radios brought up later and a load estimate that
# lands on core 0.

/usr/libexec/network/packet-steering.uc "$@"

# RX interrupt moderation: econet_eth sets its default (180 us / 64 frames,
# perf-round3 section 6) when preinit loads it. Only an explicit override in
# network.@globals[0].rx_coal_usecs / rx_coal_frames is applied here, and
# rx_coal_usecs 0 turns moderation off (the driver needs rx-frames <= 1 for
# that). Removing the override takes effect at the next boot. Moderation is
# a QDMA setting and also applies with packet steering off.
coal_usecs=$(uci -q get network.@globals[0].rx_coal_usecs)
coal_frames=$(uci -q get network.@globals[0].rx_coal_frames)
[ "$coal_usecs" = 0 ] && coal_frames=1
coal=
case "$coal_usecs" in
''|*[!0-9]*) ;;
*) coal="rx-usecs $coal_usecs" ;;
esac
case "$coal_frames" in
''|*[!0-9]*) ;;
*) coal="$coal rx-frames $coal_frames" ;;
esac
if [ -n "$coal" ] && [ -e /sys/module/econet_eth/parameters/rx_coal_usecs ]; then
	ethtool -C eth0 $coal >/dev/null 2>&1 || true
fi

[ "$1" = 0 ] && exit 0
[ -e /sys/bus/cpu/devices/cpu3 ] || exit 0

for comm in /proc/[0-9]*/comm; do
	read -r name < "$comm" 2>/dev/null || continue
	case "$name" in
	napi/phy*)
		pid=${comm#/proc/}
		pid=${pid%/comm}
		cpus=$(taskset -p "$pid" 2>/dev/null)
		cpus=${cpus##*: }
		# leave a placement on core 1 (mask 4, 8 or c) alone
		case "$cpus" in
		4|8|c) ;;
		*) taskset -p c "$pid" >/dev/null 2>&1 ;;
		esac
		;;
	esac
done
exit 0
