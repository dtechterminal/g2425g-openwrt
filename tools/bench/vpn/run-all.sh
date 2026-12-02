#!/bin/bash
# VPN benchmark orchestrator (runs on the PC, no root). See README.md.
#
#   run-all.sh [-NT] [-l label] [-o outdir] [-b "box tunnels"] [-p "pc tunnels"] [-c "crypto cpu sets"]
#
#   -N  enable threaded NAPI on the temporary box WireGuard interfaces
#   -T  TCP only (omit UDP rate search)
#   -p  also accepts wg2 for TCP through two concurrent WireGuard peers
#   -b  box-only tunnels      default "plain wg ipsec-sha1 ipsec-sha256"
#   -p  PC<->box tunnels      default "wg ipsec-sha1 ipsec-sha256" ("" skips)
#   -c  cryptobench CPU sets  default "0 0,1 0,2 0-3"             ("" skips)
#   -l  label for the results file (e.g. before, after)
#
# Wrap the whole run in the box lock:
#   flock /path/to/.box.lock tools/bench/vpn/run-all.sh -l before
#
# Needs on the PC: wg, iperf3, pasta (PATH or $VPNBENCH_TOOLS, see
# pc-tools.sh), unshare/nsenter (util-linux) and kernel WireGuard/xfrm in
# user namespaces. Needs on the box: iperf3 (box-pkgs.sh), wg, and for
# IPsec an image with CONFIG_XFRM (kmod-ipsec4) plus kmod-veth.
set -u
W=$(cd "$(dirname "$0")" && pwd)
BOX=${BOX:-192.168.1.254}
BOX_SSH=${BOX_SSH:-"ssh -o BatchMode=yes -o ConnectTimeout=5 root@$BOX"}
TOOLS=${VPNBENCH_TOOLS:-$HOME/.cache/vpnbench/bin}
export PATH=$TOOLS:$PATH
DUR=${DUR:-10} OMIT=2 UDP_LEN=1360
NET_PC=10.98.0 PORT_P=51880
LABEL=run BOXT="plain wg ipsec-sha1 ipsec-sha256" PCT="wg ipsec-sha1 ipsec-sha256" CPUSETS="0 0,1 0,2 0-3"
OUT=$W/results
TCP_ONLY=0 WG_THREADED=0
while getopts NTl:o:b:p:c: o; do
	case $o in N) WG_THREADED=1 ;; T) TCP_ONLY=1 ;; l) LABEL=$OPTARG ;; o) OUT=$OPTARG ;; b) BOXT=$OPTARG ;; p) PCT=$OPTARG ;; c) CPUSETS=$OPTARG ;;
	*) sed -n '2,20p' "$0"; exit 1 ;; esac
done
mkdir -p "$OUT"
RES=$OUT/$LABEL-$(date +%Y%m%d-%H%M%S)
: > $RES.results; : > $RES.log
log() { echo "$*" | tee -a $RES.log >&2; }
box() { $BOX_SSH "$@"; }

umask 077
T=$(mktemp -d /tmp/vpnbench-pc.XXXXXX); chmod 700 $T
NSPID= COPID= ENCPID=
cleanup() {
	[ -n "${COPID:-}" ] && kill $COPID 2>/dev/null
	[ -n "$NSPID" ] && kill $NSPID 2>/dev/null	# takes the netns, pasta and the wg/xfrm state with it
	[ -n "${ENCPID:-}" ] && kill $ENCPID 2>/dev/null
	box "sh /tmp/vpnbench/box-bench.sh cleanup; rm -rf /tmp/vpnbench" 2>/dev/null
	rm -rf $T
}
trap cleanup EXIT
trap 'exit 1' INT TERM HUP

# -- copy the box side ---------------------------------------------------
box "mkdir -p /tmp/vpnbench" || { echo "box unreachable" >&2; exit 1; }
box "cat > /tmp/vpnbench/box-bench.sh" < $W/box-bench.sh
[ -f $W/cryptobench/cryptobench.ko ] && box "cat > /tmp/vpnbench/cryptobench.ko" < $W/cryptobench/cryptobench.ko
[ -f $W/encapsock ] && box "cat > /tmp/vpnbench/encapsock; chmod 755 /tmp/vpnbench/encapsock" < $W/encapsock

log "== $LABEL $(date -Is)"
box "sh /tmp/vpnbench/box-bench.sh check" 2>&1 | tee -a $RES.log >&2
box "lsmod" > $RES.lsmod 2>&1

collect() { grep '^RESULT|' | tee -a $RES.results >&2; }

# -- box-only ------------------------------------------------------------
for t in $BOXT; do
	log "== box-only $t"
	box "WG_THREADED=$WG_THREADED TCP_ONLY=$TCP_ONLY DUR=$DUR sh /tmp/vpnbench/box-bench.sh only $t" 2> >(tee -a $RES.log >&2) | tee -a $RES.log | collect
done
if [ -n "$CPUSETS" ]; then
	log "== cryptobench"
	box "sh /tmp/vpnbench/box-bench.sh crypto '$CPUSETS'" 2> >(tee -a $RES.log >&2) | tee -a $RES.log | collect
fi

# -- PC <-> box ----------------------------------------------------------
nsx() { nsenter --preserve-credentials -U -n -t $NSPID "$@"; }

# stat snapshot from the box end via the coprocess
bstat() { echo stat >&${CO[1]}; : > $1; while read -r -t 10 l <&${CO[0]}; do [ "$l" = END ] && break; echo "$l" >> $1; done; }

cpudiff() {
	awk 'NR==FNR { for (i = 2; i <= 9; i++) a[$1, i] = $i; next }
	     { t = 0; for (i = 2; i <= 9; i++) { d[i] = $i - a[$1, i]; t += d[i] }
	       if (t <= 0) t = 1
	       b[FNR] = int(100 * (t - d[5] - d[6]) / t + 0.5); s[FNR] = int(100 * d[8] / t + 0.5) }
	     END { for (i = 1; i <= 4; i++) printf "%s ", b[i]; for (i = 1; i <= 4; i++) printf "%s%s", s[i], (i < 4 ? " " : "\n") }' "$1" "$2"
}

# pc_iperf <rx|tx> <streams> <tcp|udp> [rate] -> "mbps loss", snapshots in $T/s1 $T/s2
pc_iperf() {
	local args="-c $NET_PC.1 -P $2 -t $DUR -O $OMIT -J"
	[ $1 = tx ] && args="$args -R"
	[ $3 = udp ] && args="$args -u -l $UDP_LEN -b $(($4 * 1000 / $2))K"
	nsx iperf3 $args > $T/ip.json 2>&1 &
	local c=$!
	sleep $((OMIT + 1)); bstat $T/s1
	sleep $((DUR - 4)); bstat $T/s2
	wait $c
	python3 -c "import json,sys
try: e=json.load(open(sys.argv[1]))['end']['sum_received']; print('%.1f %.2f' % (e['bits_per_second']/1e6, e.get('lost_percent', 0)))
except Exception: print('0 100')" $T/ip.json
}

pc_result() { # case streams mbps loss
	set -- "$1" "$2" "$3" "$4" $(cpudiff $T/s1 $T/s2)
	echo "RESULT|$1|$2|$3|$4|$5|$6|$7|$8|$9|${10}|${11}|${12}" | collect
}

# PC end in a user + network namespace; pasta gives it the host's address
# and carries its TCP/UDP out through host sockets, so no root is needed.
pc_ns_up() {
	command -v pasta >/dev/null || { log "SKIP PC<->box: pasta not found (pc-tools.sh)"; return 1; }
	unshare -rn sleep 7200 & NSPID=$!
	sleep 0.3
	pasta --config-net -q $NSPID 2>/dev/null || { log "SKIP PC<->box: pasta failed"; return 1; }
	for i in $(seq 20); do nsx ip -4 -o addr | grep -qv ' lo ' && break; sleep 0.2; done
	nsx ip link add vbtest type wireguard 2>/dev/null && nsx ip link del vbtest ||
		{ log "SKIP PC<->box: no WireGuard in a user netns on this PC"; return 1; }
	PCIF=$(nsx ip -4 -o route get $BOX | sed -n 's/.* dev \([^ ]*\).*/\1/p')
	PCIP=$(ip -4 -o route get $BOX | sed -n 's/.* src \([^ ]*\).*/\1/p')
}
pc_ns_down() { [ -n "$NSPID" ] && kill $NSPID 2>/dev/null; wait $NSPID 2>/dev/null; NSPID=; }

# UDP stepping, same rule as box-bench.sh udp_steps(): up from 70% of the TCP
# rate while loss <= 1% and >= 90% arrives; down (50 35 20 10%) if 70% fails.
pc_udp_step() { # tunnel dir streams tcp pct -> return 1 to stop stepping up
	local rate=$(($4 * $5 / 100)) r v
	[ $rate -ge 1 ] || rate=1
	r=$(pc_iperf $2 $3 udp $rate); set -- "$@" $r
	v=$(awk -v m=$6 -v l=$7 -v r=$rate -v b=$best 'BEGIN { print (l <= 1) ? "pass" : "fail", (m < 0.9 * r) ? "sat" : "-", (l <= 1 && m > b) ? "best" : "-" }')
	log "# pc $1 $2 udp P$3 offered $rate: $6 Mbit/s, loss $7% -> $v"
	case $v in pass*best) pass="$6 $7"; best=$6; cp $T/s1 $T/p1; cp $T/s2 $T/p2 ;; esac
	case $v in fail*|*sat*) return 1 ;; esac
}
pc_udp_steps() { # tunnel dir streams tcp
	local pct
	pass= best=0
	for pct in 70 85 100 110 120 140; do pc_udp_step "$@" $pct || break; done
	[ -z "$pass" ] && for pct in 50 35 20 10; do pc_udp_step "$@" $pct; [ -n "$pass" ] && break; done
	if [ -n "$pass" ]; then cp $T/p1 $T/s1; cp $T/p2 $T/s2; set -- "$@" $pass; pc_result "pc $1 $2 udp" $3 $5 $6
	else pc_result "pc $1 $2 udp" $3 0 100; fi
}

# One independent client and server address per peer, on the same box WG device.
# Separate client keys and UDP sockets give RPS two real outer flows.
pc_two_peers() {
	local dir reverse n client server rate rc
	local -a publics=() pids=()
	local boxpub= line=
	for n in 1 2; do
		wg genkey > "$T/pc$n.key" || return 1
		publics+=("$(wg pubkey < "$T/pc$n.key")")
	done
	coproc CO { $BOX_SSH "WG_THREADED=$WG_THREADED sh /tmp/vpnbench/box-bench.sh peer wg2 $PCIP ${publics[*]}" 2>&1; }
	COPID=$CO_PID
	while read -r -t 30 line <&${CO[0]}; do
		case $line in BOXPUB*) boxpub=${line#BOXPUB } ;; READY) break ;; *) log "box: $line" ;; esac
	done
	[ -n "$boxpub" ] && [ "$line" = READY ] || return 1
	for n in 1 2; do
		client=$NET_PC.$((2*n))
		server=$NET_PC.$((2*n-1))
		nsx ip link add "vbwg$n" type wireguard &&
		nsx wg set "vbwg$n" private-key "$T/pc$n.key" peer "$boxpub" endpoint "$BOX:$PORT_P" allowed-ips "$server/32" &&
		nsx ip addr add "$client/32" dev "vbwg$n" &&
		nsx ip link set "vbwg$n" up &&
		nsx ip route add "$server/32" dev "vbwg$n" src "$client" &&
		nsx ping -c 2 -W 2 "$server" > /dev/null || return 1
	done
	for dir in rx tx; do
		reverse=; [ "$dir" = tx ] && reverse=-R
		pids=()
		for n in 1 2; do
			nsx iperf3 -c "$NET_PC.$((2*n-1))" -t "$DUR" -O "$OMIT" -J $reverse > "$T/peer$n.json" &
			pids+=("$!")
		done
		sleep $((OMIT+1)); bstat "$T/s1"
		sleep $((DUR-4)); bstat "$T/s2"
		rc=0
		for n in "${pids[@]}"; do wait "$n" || rc=1; done
		[ "$rc" = 0 ] || return 1
		rate=$(python3 - "$T/peer1.json" "$T/peer2.json" <<'PYRATE'
import json, sys
rates = [json.load(open(path))["end"]["sum_received"]["bits_per_second"] / 1e6
         for path in sys.argv[1:]]
if min(rates) <= 0:
    sys.exit("peer received no data")
print(" ".join(f"{r:.1f}" for r in [sum(rates), *rates]))
PYRATE
		) || return 1
		log "# two peers $dir Mbit/s (sum, peer 1, peer 2) $rate"
		pc_result "pc wg2 $dir tcp" 2 "${rate%% *}" -
	done
	echo quit >&${CO[1]}
	wait "$COPID"; COPID=
}

pc_case() { # tunnel
	local t=$1 ok=1
	if ! pc_ns_up; then
		pc_ns_down
		[ "$t" = wg2 ] && exit 1
		return
	fi
	case $t in
	wg2)
		pc_two_peers || { log "two-peer WireGuard benchmark failed"; exit 1; }
		pc_ns_down
		return
		;;
	wg)
		wg genkey > $T/pc.key; local pub=$(wg pubkey < $T/pc.key)
		coproc CO { $BOX_SSH "WG_THREADED=$WG_THREADED sh /tmp/vpnbench/box-bench.sh peer wg $PCIP $pub" 2>&1; }
		COPID=$CO_PID
		local l boxpub=
		while read -r -t 30 l <&${CO[0]}; do
			case $l in BOXPUB*) boxpub=${l#BOXPUB }; ;; READY) break ;; *) log "box: $l" ;; esac
		done
		[ -n "$boxpub" ] || { log "box peer did not start"; ok=0; }
		if [ $ok = 1 ]; then
			nsx ip link add vbwg type wireguard
			nsx wg set vbwg private-key $T/pc.key peer "$boxpub" endpoint $BOX:$PORT_P \
				allowed-ips $NET_PC.1/32 persistent-keepalive 5
			nsx ip addr add $NET_PC.2/24 dev vbwg; nsx ip link set vbwg up
		fi
		;;
	ipsec-sha1|ipsec-sha256)
		local h=${t#ipsec-} al=20; [ $h = sha256 ] && al=32
		hk() { head -c $1 /dev/urandom | od -An -v -tx1 | tr -d ' \n'; }
		local ek1=$(hk 16) ak1=$(hk $al) ek2=$(hk 16) ak2=$(hk $al)
		coproc CO { $BOX_SSH "sh /tmp/vpnbench/box-bench.sh peer $t $PCIP $BOX" 2>&1; }
		COPID=$CO_PID
		echo "KEYS $ek1 $ak1 $ek2 $ak2" >&${CO[1]}
		local l
		while read -r -t 30 l <&${CO[0]}; do
			case $l in READY) break ;; SKIP*|ERROR*) log "box: $l"; ok=0; break ;; *) log "box: $l" ;; esac
		done
		[ "${l:-}" = READY ] || ok=0
		if [ $ok = 1 ]; then
			# PC->box: SPI 0x7b0003 with keys 1; box->PC: 0x7b0004 with keys 2 (ESP in UDP 4500)
			local alg="enc cbc(aes) 0x" auth
			[ $h = sha1 ] && auth="hmac(sha1)" || auth="hmac(sha256)"
			local tr=96; [ $h = sha256 ] && tr=128
			nsx $TOOLS/encapsock 4500 & ENCPID=$!
			nsx ip addr add $NET_PC.2/32 dev lo
			nsx ip route add $NET_PC.1/32 dev $PCIF src $NET_PC.2
			nsx ip xfrm state add src $PCIP dst $BOX proto esp spi 0x7b0003 reqid 1 mode tunnel \
				enc 'cbc(aes)' 0x$ek1 auth-trunc "$auth" 0x$ak1 $tr encap espinudp 4500 4500 0.0.0.0
			nsx ip xfrm state add src $BOX dst $PCIP proto esp spi 0x7b0004 reqid 2 mode tunnel \
				enc 'cbc(aes)' 0x$ek2 auth-trunc "$auth" 0x$ak2 $tr encap espinudp 4500 4500 0.0.0.0
			nsx ip xfrm policy add src $NET_PC.2/32 dst $NET_PC.1/32 dir out tmpl src $PCIP dst $BOX proto esp reqid 1 mode tunnel
			nsx ip xfrm policy add src $NET_PC.1/32 dst $NET_PC.2/32 dir in tmpl src $BOX dst $PCIP proto esp reqid 2 mode tunnel
		fi
		;;
	esac
	if [ $ok = 1 ] && nsx ping -c 3 -W 2 -I $NET_PC.2 $NET_PC.1 >/dev/null 2>&1; then
		log "== PC<->box $t (lan1; rx = PC->box, box decrypts; tx = box->PC, box encrypts)"
		local d p tcp r
		for d in rx tx; do
			for p in 1 4; do
				r=$(pc_iperf $d $p tcp); set -- $r
				pc_result "pc $t $d tcp" $p $1 -
				[ "$TCP_ONLY" = 1 ] && continue
				tcp=${1%.*}; [ "$tcp" -gt 4 ] || tcp=4
				pc_udp_steps $t $d $p $tcp
			done
		done
	else
		log "PC<->box $t: tunnel did not come up, skipped"
	fi
	echo quit >&${CO[1]} 2>/dev/null; wait $COPID 2>/dev/null; COPID=
	[ -n "$ENCPID" ] && kill $ENCPID 2>/dev/null; ENCPID=
	pc_ns_down
}

for t in $PCT; do pc_case $t; done

# -- table ---------------------------------------------------------------
"$W/table.sh" $RES.results | tee $RES.table
echo "results: $RES.{results,table,log,lsmod}" >&2
