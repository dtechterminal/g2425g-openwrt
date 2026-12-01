#!/bin/sh
# G-2425G (EN7528) receive steering. /etc/init.d/packet_steering runs this
# instead of the generic script when it exists.
#
# The generic script steers the wired RX stack work away from the CPU that
# takes the econet_eth interrupt. Measured on this box (notes/research/hw-accel.md),
# that only costs: 64-byte UDP, 4 flows, ~62k pps offered:
#   RPS off           62.5k pps received, 0% loss
#   RPS on CPU0       60.8k pps, 2.8% loss   (what the generic script chose)
#   RPS on CPUs 1-3   58.6k pps, 6.2% loss
#   RPS on all CPUs   18.7k pps, 70% loss
# On the 1004K the IRQ CPU's sibling VPE shares its pipeline, and GRO on the
# IRQ CPU batches better than an IPI to another CPU. So run the generic logic
# (Wi-Fi keeps its steering) and then leave RPS off on eth0 and the DSA ports.

/usr/libexec/network/packet-steering.uc "$@"

for q in /sys/class/net/eth0/queues/rx-*/rps_cpus \
	 /sys/class/net/lan[0-9]*/queues/rx-*/rps_cpus; do
	[ -w "$q" ] && echo 0 > "$q"
done
exit 0
