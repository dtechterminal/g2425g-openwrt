#!/bin/sh
# hp.sh: UDP NAT hairpin on one LAN port, software flowtable vs the full path
# (notes/research/hw-accel.md §8.3 and §14).
#
#   PC=192.168.1.x NIC=<pc nic> OW=<box shell> ./hp.sh "idle 0 0" "cpu 4000 1400" "swft 4000 1400" ...
#
# Each argument is one case: MODE PPS LEN [NFLOWS], MODE = idle | cpu | swft.
#   idle  no traffic; takes the cyclesoak baseline (run it first in a session)
#   cpu   temporary NAT table, no flowtable: every flow takes the full path
#   swft  the same table plus its own software flowtable on $PORT
#
# The PC sends to box:7000, the box DNATs to PC:7001 and masquerades, so each
# packet goes in and out of $PORT. Everything runs in a temporary table
# "inet fo_test", deleted by the EXIT trap here and by a box-side timer after
# 240 s. fw4 and /etc/config are never touched. Hold the box lock around a
# run: flock <repo>/.box.lock ./hp.sh ...
#
# OW is a command that runs its arguments as a shell command on the box and
# passes stdin through, e.g. a wrapper around
#   ssh -o BatchMode=yes root@192.168.1.254 "$@"
# Build udpblast (PC) and soak (box) with `make` first.
#
# Output per case: cyclesoak CPU (share of one CPU over the 10 s window, against
# the idle baseline) and µs per sent packet; sent/received counts; conntrack
# [OFFLOAD]/total for the flow; the forward-chain counter (packets that took
# the full path; with fraglist GRO a GRO'd super-packet counts once, see
# "gro" in the header line); econet_eth IRQ deltas. The /proc/stat column is
# kept for reference only: at HZ=100 it is not usable for paced traffic (§14).

D=$(cd "$(dirname "$0")" && pwd)
OW=${OW:?set OW to a command that runs a shell command on the box}
PC=${PC:?set PC to this PC address on the box LAN (192.168.1.x)}
NIC=${NIC:?set NIC to this PC interface towards the box}
BOX=${BOX:-192.168.1.254}
PORT=${PORT:-lan1}
DUR=${DUR:-15}
OUT=${OUT:-$D/out}
SPORT=$((20000 + $(date +%s) % 2000 * 16))
mkdir -p "$OUT"

box() { $OW "$@"; }

cleanup() {
	box '[ -f /tmp/fo_test.dm ] && kill $(cat /tmp/fo_test.dm) 2>/dev/null
	     rm -f /tmp/fo_soak /tmp/fo.soak /tmp/fo_test.dm /tmp/fo_test.nft /tmp/fo.s0 /tmp/fo.s1 /tmp/fo.i0 /tmp/fo.i1
	     nft delete table inet fo_test 2>/dev/null
	     echo "accel-flowoffload: hairpin table removed" > /dev/kmsg
	     echo "fo_test tables left: $(nft list tables | grep -c fo_test)"'
}
trap cleanup EXIT INT TERM
box 'cat > /tmp/fo_soak; chmod +x /tmp/fo_soak' < "$D/soak" || exit 1

# The header: driver state and the GRO features that decide whether the full
# path sees one skb per packet (fraglist GRO is on by default in OpenWrt).
box "uptime; echo en75_ppe=\$(cat /sys/module/econet_eth/parameters/en75_ppe 2>/dev/null)
     for d in eth0 $PORT br-lan; do
	command -v ethtool >/dev/null && echo \"gro \$d: \$(ethtool -k \$d 2>/dev/null | grep -E '^(generic-receive-offload|rx-gro-list|rx-udp-gro-forwarding):' | tr -s ' ' | tr '\n' ' ')\"
     done"

load() {	# MODE
	case $1 in
	swft) FT="flowtable ft { hook ingress priority filter; devices = { $PORT }; counter; }"
	      ADD="ip daddr $PC udp dport 7001 flow add @ft" ;;
	*)    FT=""; ADD="" ;;
	esac
	cat > "$OUT/t.nft" <<NFT
table inet fo_test {
	$FT
	chain pre {
		type nat hook prerouting priority dstnat - 5; policy accept;
		iifname "br-lan" ip saddr $PC udp dport 7000 counter dnat ip to $PC:7001
	}
	chain post {
		type nat hook postrouting priority srcnat - 5; policy accept;
		ip daddr $PC udp dport 7001 counter masquerade
	}
	chain hp_forward {
		type filter hook forward priority filter - 5; policy accept;
		$ADD
		ip daddr $PC udp dport 7001 counter
	}
}
NFT
	box "nft delete table inet fo_test 2>/dev/null; cat > /tmp/fo_test.nft; nft -f /tmp/fo_test.nft || exit 1
	     [ -f /tmp/fo_test.dm ] && kill \$(cat /tmp/fo_test.dm) 2>/dev/null
	     (sleep 240; nft delete table inet fo_test 2>/dev/null) >/dev/null 2>&1 &
	     echo \$! > /tmp/fo_test.dm
	     conntrack -D -p udp --dport 7000 >/dev/null 2>&1; echo 'accel-flowoffload: hairpin $1' > /dev/kmsg" < "$OUT/t.nft" || exit 1
}

run() {	# MODE PPS LEN NFLOWS
	MODE=$1 PPS=$2 LEN=$3 N=${4:-1}; SPORT=$((SPORT + 16))
	if [ "$MODE" = idle ]; then load cpu; else load "$MODE"; fi
	r0=$(cat /sys/class/net/$NIC/statistics/rx_packets)
	box '(sleep 2; /tmp/fo_soak 11 > /tmp/fo.soak) >/dev/null 2>&1 &
	     (sleep 3; grep "^cpu" /proc/stat > /tmp/fo.s0; grep -E "qdma|econet" /proc/interrupts > /tmp/fo.i0
	      sleep 10; grep "^cpu" /proc/stat > /tmp/fo.s1; grep -E "qdma|econet" /proc/interrupts > /tmp/fo.i1) >/dev/null 2>&1 &'
	if [ "$MODE" = idle ]; then
		sleep "$DUR"; SENT="sent 0"
	else
		i=0; : > "$OUT/sent"
		while [ $i -lt "$N" ]; do
			"$D/udpblast" "$BOX" 7000 $((SPORT + i)) $((PPS / N)) "$DUR" "$LEN" >> "$OUT/sent" &
			i=$((i + 1))
		done
		wait
		SENT="sent $(awk '{s+=$2} END {print s}' "$OUT/sent")"
	fi
	sleep 1
	r1=$(cat /sys/class/net/$NIC/statistics/rx_packets)
	box 'cat /tmp/fo.s0; echo --; cat /tmp/fo.s1' > "$OUT/stat"
	box 'cat /tmp/fo.soak' > "$OUT/soak.cur"
	[ "$MODE" = idle ] && cp "$OUT/soak.cur" "$OUT/soak.idle"
	irq=$(box 'cat /tmp/fo.i0; echo --; cat /tmp/fo.i1' | awk '/^--/{p=1; next} {s=$2+$3+$4+$5} !p{a[$NF]=s} p{printf "%s=%d ", $NF, s-a[$NF]}')
	off=$(box 'grep -c "dport=7000 .*\[OFFLOAD\]" /proc/net/nf_conntrack; grep -c "dport=7000 " /proc/net/nf_conntrack
		   nft list chain inet fo_test hp_forward | sed -n "s/.*dport 7001 counter packets \([0-9]*\).*/slowpath=\1/p"' | tr '\n' '/')
	python3 -I - "$OUT/stat" "$MODE" "$PPS" "$LEN" "$N" "$SENT" "$((r1 - r0))" "$off $irq" "$DUR" "$OUT/soak.cur" "$OUT/soak.idle" <<'PY'
import re, sys
a, b = [{l.split()[0]: list(map(int, l.split()[1:])) for l in p.strip().splitlines()} for p in open(sys.argv[1]).read().split('--\n')]
d = [y - x for x, y in zip(a['cpu'], b['cpu'])]; t = sum(d); busy = t - d[3] - d[4]
sent = int(sys.argv[6].split()[1]); dur = float(sys.argv[9]); rx = int(sys.argv[7])
pps = sent / dur if sent else 0
load = list(map(int, open(sys.argv[10]).read().split())); idle = list(map(int, open(sys.argv[11]).read().split()))
soak = sum(100 * (1 - l / i) for l, i in zip(load, idle))
soak_us = soak / 100 / pps * 1e6 if pps else 0
m = re.search(r'slowpath=(\d+)', sys.argv[8]); slow = int(m.group(1)) if m else 0
print(f"SOAK used={soak:5.1f}%-of-one-CPU us/pkt={soak_us:6.2f} | {sys.argv[2]:5} pps={sys.argv[3]:>6} len={sys.argv[4]:>5}"
      f" flows={sys.argv[5]} sent={sent} pc_rx={rx} ({100*rx/sent if sent else 0:5.1f}%)"
      f" slowpath/sent={100*slow/sent if sent else 0:5.1f}% offload/ct={sys.argv[8]}"
      f" procstat(unreliable)={busy/t*100*(len(a)-1):.1f}%")
PY
}

for c in "$@"; do
	set -- $c
	run "$@"
done
