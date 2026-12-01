#!/bin/sh
# Read-only view of the EN7528 switch's per-port VLAN registers (mt7530-mmio)
# through regmap debugfs, to see whether bridge VLAN filtering is offloaded.
# Run on the box: sh mt7530-vlan.sh
#
# Each line is read by seeking to that register (lines are "xxxx: xxxxxxxx\n",
# 15 bytes), so nothing else in the switch is touched. Ports 1-4 = lan1-lan4,
# port 6 = CPU (eth0). Ports 0 and 5 do not exist on this switch (deadbeef).
#
#   PCR[1:0]    port VLAN mode: 0 matrix, 1 fallback (VLAN-unaware bridge),
#               3 security (VLAN-aware: forwarding by the VLAN table)
#   PCR[23:16]  port matrix (who it may forward to)
#   PVC[7:6]    VLAN_ATTR: 0 user (classifies VIDs), 3 transparent
#   PVC[1:0]    ACC_FRM: 0 all frames, 1 tagged only (no PVID)
#   PPBV1[11:0] PVID
#
# Before VLAN filtering (as shipped): lan ports PCR=..0001, PVC=810001c0, PVID 0.
# After (filtering on, offloaded):    lan ports PCR=..0003, PVC VLAN_ATTR 0,
#                                     PVID = the port's native VLAN (1 by default),
#                                     PVC ACC_FRM 1 on ports with "None" native.
R=/sys/kernel/debug/regmap/1fb58000.ethernet-switch-switch/registers
[ -r "$R" ] || { echo "no regmap debugfs for the switch ($R)"; exit 1; }
rd() { dd if=$R bs=15 skip=$(( $1 / 4 )) count=1 2>/dev/null | cut -d' ' -f2 | tr -d '\n'; }
for p in 1 2 3 4 6; do
	b=$((0x2000 + p * 0x100))
	pcr=$(rd $((b + 0x04))); pvc=$(rd $((b + 0x10))); ppbv=$(rd $((b + 0x14)))
	mode=$((0x$pcr & 3)); attr=$(((0x$pvc >> 6) & 3)); acc=$((0x$pvc & 3)); pvid=$((0x$ppbv & 0xfff))
	case $mode in 0) m=matrix ;; 1) m=fallback ;; 2) m=check ;; 3) m=security ;; esac
	case $attr in 0) a=user ;; 1) a=stack ;; 2) a=translation ;; 3) a=transparent ;; esac
	n=lan$p; [ $p = 6 ] && n=cpu
	echo "$n: PCR=$pcr ($m) PVC=$pvc (attr $a, acc $acc) PVID=$pvid"
done
