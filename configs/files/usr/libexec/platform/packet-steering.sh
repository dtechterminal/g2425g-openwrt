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

# The EN7528 LAN RX measurements favor 180 us at the existing frame cap.
# Moderation is a QDMA setting and also applies with packet steering off.
if [ -e /sys/module/econet_eth/parameters/rx_coal_usecs ]; then
	ethtool -C eth0 rx-usecs 180 rx-frames 64 >/dev/null 2>&1 || true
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
