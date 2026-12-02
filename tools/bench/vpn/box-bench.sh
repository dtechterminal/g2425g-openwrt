#!/bin/sh
# VPN benchmark, box side. Runs on the G-2425G (busybox ash). Normally
# driven by run-all.sh from the PC; see README.md.
#
#   box-bench.sh check                  what this kernel/image can run
#   box-bench.sh only <tunnel>         box-only matrix, both ends on the box
#        tunnel: plain | wg | ipsec-sha1 | ipsec-sha256
#   box-bench.sh crypto [cpus]          cryptobench.ko ceilings (/tmp/vpnbench/cryptobench.ko)
#   box-bench.sh peer wg <pc-ip> <pc-pubkey>
#   box-bench.sh peer ipsec-sha1|ipsec-sha256 <pc-ip> <box-ip>   (keys on stdin)
#        box end of a PC<->box tunnel. Prints "BOXPUB <key>" / "READY",
#        then answers "stat" lines with /proc/stat and exits on "quit" or
#        EOF; everything is torn down on exit (ssh drop included).
#   box-bench.sh cleanup                remove anything this script creates
#
# Output lines for run-all.sh: "RESULT|case|streams|Mbit/s|loss%|b0|b1|b2|b3|si0|si1|si2|si3"
# (b = busy %, si = softirq % per CPU over the middle of the run).
#
# All state is named vb*: netns vbA/vbB/vbP, links vbwg*/vbv*, xfrm SPIs
# 0x7b0001-0x7b0004, iperf3 pidfiles under $T. Keys are generated here at
# run time under $T (/tmp/vpnbench.*) and deleted on exit.

PORT_A=51871 PORT_B=51872 PORT_P=51880
NET_IN=10.99.0      # inner (tunnel) addresses, box-only
NET_OUT=10.97.0     # outer (veth) addresses, box-only IPsec
NET_PC=10.98.0      # inner addresses, PC<->box
DUR=${DUR:-10} OMIT=2
UDP_LEN=1360        # fits every tunnel's inner MTU (wg 1420, ESP ~1430)
D=$(cd "$(dirname "$0")" && pwd)

umask 077
T=
cleanup() {
	set +e
	trap '' PIPE HUP INT TERM	# finish even when the ssh session is gone
	exec >/dev/null 2>&1
	for p in ${T:+$T/*.pid}; do [ -f "$p" ] && kill "$(cat "$p")" 2>/dev/null; done
	for ns in vbA vbB vbP; do
		ip netns pids $ns 2>/dev/null | xargs -r kill 2>/dev/null
		ip netns del $ns 2>/dev/null
	done
	for l in vbwgA vbwgB vbwgP vbvA vbvB; do ip link del $l 2>/dev/null; done
	if ip xfrm state >/dev/null 2>&1; then
		for s in 0x7b0003 0x7b0004; do ip xfrm state deleteall proto esp spi $s 2>/dev/null; done
		for dir in in out; do
			ip xfrm policy del src $NET_PC.1/32 dst $NET_PC.2/32 dir $dir 2>/dev/null
			ip xfrm policy del src $NET_PC.2/32 dst $NET_PC.1/32 dir $dir 2>/dev/null
		done
	fi
	ip route del $NET_PC.2/32 2>/dev/null
	ip addr del $NET_PC.1/32 dev lo 2>/dev/null
	[ -f "$T/encap.pid" ] && kill "$(cat "$T/encap.pid")" 2>/dev/null
	[ -n "$T" ] && rm -rf "$T"
	return 0
}

die() { echo "ERROR: $*" >&2; exit 1; }
skip() { echo "SKIP: $*"; exit 0; }
need() { command -v "$1" >/dev/null 2>&1 || die "$1 missing"; }

# -- CPU sampling --------------------------------------------------------
snap() { grep '^cpu[0-9]' /proc/stat > "$1"; }
# busy and softirq % per CPU between two snapshots: "b0 b1 b2 b3 si0 si1 si2 si3"
cpudiff() {
	awk 'NR==FNR { for (i = 2; i <= 9; i++) a[$1, i] = $i; next }
	     { t = 0; for (i = 2; i <= 9; i++) { d[i] = $i - a[$1, i]; t += d[i] }
	       if (t <= 0) t = 1
	       b[FNR] = int(100 * (t - d[5] - d[6]) / t + 0.5)
	       s[FNR] = int(100 * d[8] / t + 0.5); n = FNR }
	     END { o = ""; for (i = 1; i <= 4; i++) o = o (i in b ? b[i] : "-") " "
	           for (i = 1; i <= 4; i++) o = o (i in s ? s[i] : "-") (i < 4 ? " " : "")
	           print o }' "$1" "$2"
}
# sample the middle of an iperf3 run that just started (OMIT s warm-up)
sample_mid() {
	sleep $((OMIT + 1)); snap $T/s1
	sleep $((DUR - 4)); snap $T/s2
}

# -- iperf3 --------------------------------------------------------------
# run_iperf <ns> <server-ip> <streams> <tcp|udp> [total-rate-Mbit] -> "mbps loss"
run_iperf() {
	ns=$1 srv=$2 p=$3 proto=$4 rate=$5
	args="-c $srv -P $p -t $DUR -O $OMIT -J"
	[ "$proto" = udp ] && args="$args -u -l $UDP_LEN -b $((rate * 1000 / p))K"
	ip netns exec $ns iperf3 $args > $T/ip.json 2>&1 &
	cpid=$!
	sample_mid
	wait $cpid
	bps=$(jget $T/ip.json bits_per_second)
	loss=$(jget $T/ip.json lost_percent)
	[ -n "$bps" ] || { sed -n 1,5p $T/ip.json >&2; echo "0 100"; return; }
	awk -v b="$bps" -v l="${loss:-0}" 'BEGIN { printf "%.1f %.2f\n", b / 1e6, l }'
}

# end.sum_received.<key> of iperf3 -J (jsonfilter on the box, python3 elsewhere)
jget() {
	if command -v jsonfilter >/dev/null; then
		jsonfilter -i $1 -e "@.end.sum_received.$2" 2>/dev/null
	else
		python3 -c "import json,sys; print(json.load(open(sys.argv[1]))['end']['sum_received'].get(sys.argv[2], ''))" $1 $2 2>/dev/null
	fi
}

result() { # case streams mbps loss
	set -- "$1" "$2" "$3" "$4" $(cpudiff $T/s1 $T/s2)
	echo "RESULT|$1|$2|$3|$4|$5|$6|$7|$8|$9|${10}|${11}|${12}"
}

# TCP 1 and 4 streams, then UDP: offered rate steps up from 70% of the TCP
# rate; a step passes with loss <= 1%. Stepping stops at the first loss > 1%
# or once less than 90% of the offered rate arrives (sender or path
# saturated); the highest passing received rate is reported. If 70% already
# loses > 1%, it steps down (50 35 20 10%) to the first passing rate.
udp_steps() { # label client-ns server-ip streams tcp-mbps -> sets $T/s1 $T/s2, prints "mbps loss"
	pass= best=0
	for pct in 70 85 100 115 130 150 175 200 250 300; do
		udp_step "$@" $pct || break
	done
	if [ -z "$pass" ]; then
		for pct in 50 35 20 10; do udp_step "$@" $pct; [ -n "$pass" ] && break; done
	fi
	if [ -n "$pass" ]; then cp $T/p1 $T/s1; cp $T/p2 $T/s2; echo "$pass"; else echo "0 100"; fi
}
# one step; returns 1 when stepping up should stop (loss > 1% or saturated)
udp_step() { # label ns srv streams tcp pct
	rate=$(($5 * $6 / 100)); [ $rate -ge 1 ] || rate=1
	set -- "$1" "$2" "$3" "$4" "$5" "$6" $(run_iperf $2 $3 $4 udp $rate)
	v=$(awk -v m=$7 -v l=$8 -v r=$rate -v b=$best 'BEGIN { print (l <= 1) ? "pass" : "fail", (m < 0.9 * r) ? "sat" : "-", (l <= 1 && m > b) ? "best" : "-" }')
	echo "# $1 udp P$4 offered $rate: $7 Mbit/s, loss $8% -> $v" >&2
	case $v in pass*best) pass="$7 $8"; best=$7; cp $T/s1 $T/p1; cp $T/s2 $T/p2 ;; esac
	case $v in fail*|*sat*) return 1 ;; esac
	return 0
}

matrix() { # label client-ns server-ns server-ip
	label=$1 ns=$2 sns=$3 srv=$4
	ip netns exec $sns iperf3 -s -D -B $srv -I $T/iperf-$sns.pid || die "iperf3 server"
	sleep 1
	for p in 1 4; do
		set -- $(run_iperf $ns $srv $p tcp); result "$label tcp" $p $1 -
		[ "${TCP_ONLY:-0}" = 1 ] && continue
		tcp=${1%.*}; [ "$tcp" -gt 4 ] || tcp=4
		set -- $(udp_steps "$label" $ns $srv $p $tcp)
		result "$label udp" $p $1 $2
	done
	kill "$(cat $T/iperf-$sns.pid)" 2>/dev/null; rm -f $T/iperf-$sns.pid
}

# -- tunnels -------------------------------------------------------------
genkey() { wg genkey > $T/$1.key && wg pubkey < $T/$1.key > $T/$1.pub; }
hexkey() { tr -dc 0-9a-f < /dev/urandom | head -c $(($1 * 2)); }	# busybox has no od

mk_ns() { for ns; do ip netns add $ns && ip -n $ns link set lo up || die "netns $ns"; done; }

enable_wg_thread() {
	[ "${WG_THREADED:-0}" = 1 ] || return 0
	ip netns exec "$1" sh -c 'echo 1 > "/sys/class/net/$1/threaded"' sh "$2" ||
		die "enable threaded NAPI on $2"
}

# WireGuard without veth: the wg links are created in the init netns, so
# their UDP sockets stay there and talk over 127.0.0.1, then each link moves
# to its own netns (the setup of the kernel's wireguard selftest).
setup_wg_only() {
	need wg
	mk_ns vbA vbB
	genkey a; genkey b
	ip link add vbwgA type wireguard && ip link add vbwgB type wireguard || die "wg link"
	wg set vbwgA listen-port $PORT_A private-key $T/a.key \
		peer "$(cat $T/b.pub)" endpoint 127.0.0.1:$PORT_B allowed-ips $NET_IN.2/32
	wg set vbwgB listen-port $PORT_B private-key $T/b.key \
		peer "$(cat $T/a.pub)" endpoint 127.0.0.1:$PORT_A allowed-ips $NET_IN.1/32
	ip link set vbwgA netns vbA; ip link set vbwgB netns vbB
	ip -n vbA addr add $NET_IN.1/24 dev vbwgA; ip -n vbA link set vbwgA up
	ip -n vbB addr add $NET_IN.2/24 dev vbwgB; ip -n vbB link set vbwgB up
	enable_wg_thread vbA vbwgA
	enable_wg_thread vbB vbwgB
	ip netns exec vbA ping -c 2 -W 2 $NET_IN.2 >/dev/null || die "no ping through wg"
}

# veth between vbA and vbB, outer 10.97.0.1/.2, inner 10.99.0.1/.2 on lo
setup_veth() {
	mk_ns vbA vbB
	ip link add vbvA type veth peer name vbvB 2>/dev/null || die "no veth (kmod-veth)"
	ip link set vbvA netns vbA; ip link set vbvB netns vbB
	ip -n vbA addr add $NET_OUT.1/30 dev vbvA; ip -n vbA link set vbvA up
	ip -n vbB addr add $NET_OUT.2/30 dev vbvB; ip -n vbB link set vbvB up
	ip -n vbA addr add $NET_IN.1/32 dev lo; ip -n vbB addr add $NET_IN.2/32 dev lo
	ip -n vbA route add $NET_IN.2/32 via $NET_OUT.2 src $NET_IN.1
	ip -n vbB route add $NET_IN.1/32 via $NET_OUT.1 src $NET_IN.2
}

# auth: sha1 -> hmac(sha1) 160-bit key, 96-bit ICV; sha256 -> 256/128 (RFC 4868)
esp_algs() {
	case $1 in
	sha1) echo "enc cbc(aes) 0x$2 auth-trunc hmac(sha1) 0x$3 96" ;;
	sha256) echo "enc cbc(aes) 0x$2 auth-trunc hmac(sha256) 0x$3 128" ;;
	esac
}
# xfrm_pair <ip-cmd-prefix> <hash> <local-outer> <remote-outer> <local-in> <remote-in> <spi-out> <spi-in> <keyfile> [encap args]
xfrm_pair() {
	ipc=$1 h=$2 lo=$3 ro=$4 li=$5 ri=$6 so=$7 si=$8 kf=$9; shift 9
	. $kf
	$ipc xfrm state add src $lo dst $ro proto esp spi $so reqid 1 mode tunnel \
		$(esp_algs $h $EK1 $AK1) "$@" || die "xfrm state (CONFIG_XFRM, esp4, ip-full?)"
	$ipc xfrm state add src $ro dst $lo proto esp spi $si reqid 2 mode tunnel \
		$(esp_algs $h $EK2 $AK2) "$@" || die "xfrm state"
	$ipc xfrm policy add src $li/32 dst $ri/32 dir out tmpl src $lo dst $ro proto esp reqid 1 mode tunnel
	$ipc xfrm policy add src $ri/32 dst $li/32 dir in tmpl src $ro dst $lo proto esp reqid 2 mode tunnel
}
# keys for one run: EK1/AK1 for A->B (or PC->box), EK2/AK2 for the reverse
esp_keys() { # hash file
	al=20; [ $1 = sha256 ] && al=32
	{ echo EK1=$(hexkey 16); echo AK1=$(hexkey $al); echo EK2=$(hexkey 16); echo AK2=$(hexkey $al); } > $2
	chmod 600 $2
}

setup_ipsec_only() { # sha1|sha256
	ip xfrm state >/dev/null 2>&1 || skip "kernel has no XFRM (CONFIG_XFRM off; image needs kmod-ipsec4)"
	setup_veth
	esp_keys $1 $T/esp.keys
	# A sends with SPI 1 and receives with SPI 2; B mirrors it
	xfrm_pair "ip -n vbA" $1 $NET_OUT.1 $NET_OUT.2 $NET_IN.1 $NET_IN.2 0x7b0001 0x7b0002 $T/esp.keys
	sed 's/^EK1/X/;s/^AK1/Y/;s/^EK2/EK1/;s/^AK2/AK1/;s/^X/EK2/;s/^Y/AK2/' $T/esp.keys > $T/esp.keys.b
	xfrm_pair "ip -n vbB" $1 $NET_OUT.2 $NET_OUT.1 $NET_IN.2 $NET_IN.1 0x7b0002 0x7b0001 $T/esp.keys.b
	ip netns exec vbA ping -c 2 -W 2 -I $NET_IN.1 $NET_IN.2 >/dev/null || die "no ping through ESP"
}

# plain control without crypto. With veth (after image): the same veth path
# the IPsec cases use. Without veth: one netns over lo with MTU 1420.
setup_plain() {
	if ip link add vbvA type veth peer name vbvB 2>/dev/null; then
		ip link del vbvA; setup_veth; PLAIN_SNS=vbB PLAIN_SRV=$NET_IN.2; PLAIN=plain-veth
	else
		mk_ns vbA; ip -n vbA link set lo mtu 1420
		PLAIN_SNS=vbA PLAIN_SRV=127.0.0.1; PLAIN=plain-lo1420
	fi
}

# -- modes ---------------------------------------------------------------
mode_check() {
	echo "kernel: $(uname -r) $(uname -v)"
	echo "cpus: $(grep -c ^processor /proc/cpuinfo)"
	printf 'xfrm: '; [ -e /proc/net/xfrm_stat ] && echo yes || echo "no (CONFIG_XFRM off)"
	printf 'ip xfrm: '; ip xfrm state >/dev/null 2>&1 && echo yes || echo no
	printf 'ip netns: '; ip netns list >/dev/null 2>&1 && echo yes || echo no
	printf 'veth: '; if ip link add vbvA type veth peer name vbvB 2>/dev/null; then ip link del vbvA; echo yes; else echo no; fi
	printf 'wireguard: '; ip link add vbwgA type wireguard 2>/dev/null && { ip link del vbwgA; echo yes; } || echo no
	for c in wg iperf3 jsonfilter od; do printf '%s: %s\n' $c "$(command -v $c || echo missing)"; done
	echo "eth0 rps_cpus: $(cat /sys/class/net/eth0/queues/rx-0/rps_cpus 2>/dev/null)"
	grep -E 'econet_eth|eip93|crypto' /proc/interrupts | sed 's/^/irq: /'
	echo "econet_eth: $(lsmod | awk '$1 == "econet_eth" { print "loaded" }') $(dmesg | grep hwaccel-step | tail -1 | sed 's/^\[[^]]*\] //')"
	for f in /proc/device-tree/crypto@1fb70000/status /proc/device-tree/*/crypto@1fb70000/status; do
		[ -f "$f" ] && echo "eip93 DT node: $(tr -d '\0' < $f)"
	done
	echo "eip93 driver: $(lsmod | awk '$1 ~ /eip93/ { print $1 }')"
	grep -B1 -A3 'driver.*eip93' /proc/crypto 2>/dev/null | grep -E '^(name|driver|priority)' | awk '{ printf "%s%s", $0, (NR % 3 ? "  " : "\n") }' | sed 's/^/crypto: /'
}

mode_only() {
	need iperf3
	case $1 in
	plain) setup_plain; matrix $PLAIN vbA $PLAIN_SNS $PLAIN_SRV ;;
	wg) setup_wg_only; matrix wg vbA vbB $NET_IN.2 ;;
	ipsec-sha1) setup_ipsec_only sha1; matrix ipsec-sha1 vbA vbB $NET_IN.2 ;;
	ipsec-sha256) setup_ipsec_only sha256; matrix ipsec-sha256 vbA vbB $NET_IN.2 ;;
	*) die "tunnel: plain | wg | ipsec-sha1 | ipsec-sha256" ;;
	esac
}
mode_crypto() {
	ko=${KO:-/tmp/vpnbench/cryptobench.ko}
	[ -f "$ko" ] || die "$ko missing (cryptobench/build.sh)"
	sets=${1:-"0 0,1 0,2 0-3"}
	for c in $sets; do
		for a in wg "authenc(hmac(sha1),cbc(aes))" "authenc(hmac(sha256),cbc(aes))"; do
			case $a in *sha256*) ex="authsize=16 authkeylen=32" ;; *) ex="" ;; esac
			mk="cryptobench-$$-$(date +%s)"
			echo "$mk" > /dev/kmsg
			snap $T/s1
			insmod "$ko" alg="$a" cpus=$c secs=4 $ex 2>/dev/null
			snap $T/s2
			r=$(dmesg | sed -n "/$mk/,\$p" | grep 'cryptobench: RESULT' | tail -1)
			[ -n "$r" ] || { dmesg | sed -n "/$mk/,\$p" | grep cryptobench >&2; continue; }
			mbps=$(echo "$r" | sed 's/.* Mbps=//')
			drv=$(echo "$r" | sed 's/.* drv=\([^ ]*\).*/\1/')
			result "crypto $a [$drv] cpus=$c" "$(echo $c | tr , +)" $mbps -
		done
	done
}

mode_peer() { # wg <pc-ip> <pc-pub> | ipsec-sha1|ipsec-sha256 <pc-ip> <box-ip> <keys...>
	need iperf3
	tun=$1; pcip=$2; shift 2
	case $tun in
	wg|wg2)
		need wg
		mk_ns vbP; genkey p
		ip link add vbwgP type wireguard || die "wg link"
		wg set vbwgP listen-port $PORT_P private-key $T/p.key peer "$1" allowed-ips $NET_PC.2/32
		ip link set vbwgP netns vbP
		ip -n vbP addr add $NET_PC.1/24 dev vbwgP; ip -n vbP link set vbwgP up
		ip netns exec vbP iperf3 -s -D -B $NET_PC.1 -I $T/iperf-peer.pid || die "iperf3 server"
		if [ "$tun" = wg2 ]; then
			ip netns exec vbP wg set vbwgP peer "$2" allowed-ips "$NET_PC.4/32" &&
			ip -n vbP addr add "$NET_PC.3/32" dev vbwgP &&
			ip netns exec vbP iperf3 -s -D -B "$NET_PC.3" -I "$T/iperf-peer2.pid" ||
				die "second WireGuard peer"
		fi
		enable_wg_thread vbP vbwgP
		echo "BOXPUB $(cat $T/p.pub)"
		;;
	ipsec-sha1|ipsec-sha256)
		ip xfrm state >/dev/null 2>&1 || die "kernel has no XFRM (CONFIG_XFRM off; image needs kmod-ipsec4)"
		boxip=$1
		# keys come on stdin, not argv: "KEYS <ek1> <ak1> <ek2> <ak2>"
		read -r k ek1 ak1 ek2 ak2
		[ "$k" = KEYS ] || die "expected KEYS line"
		printf 'EK1=%s\nAK1=%s\nEK2=%s\nAK2=%s\n' $ek1 $ak1 $ek2 $ak2 > $T/esp.keys
		# PC->box uses SPI 3 (keys 1), box->PC SPI 4 (keys 2). ESP-in-UDP on
		# 4500 because the PC end sits behind pasta, which only carries TCP/UDP.
		sed 's/^EK1/X/;s/^AK1/Y/;s/^EK2/EK1/;s/^AK2/AK1/;s/^X/EK2/;s/^Y/AK2/' $T/esp.keys > $T/esp.keys.b
		[ -x $D/encapsock ] || die "$D/encapsock missing (build.sh)"
		$D/encapsock 4500 & echo $! > $T/encap.pid
		ip addr add $NET_PC.1/32 dev lo
		# a route so the lookup before xfrm succeeds; the SA picks the outer path
		ip route add $NET_PC.2/32 dev "$(ip route get $pcip | sed -n 's/.* dev \([^ ]*\).*/\1/p')" src $NET_PC.1
		xfrm_pair ip ${tun#ipsec-} $boxip $pcip $NET_PC.1 $NET_PC.2 0x7b0004 0x7b0003 $T/esp.keys.b \
			encap espinudp 4500 4500 0.0.0.0
		iperf3 -s -D -B $NET_PC.1 -I $T/iperf-peer.pid || die "iperf3 server"
		;;
	*) die "peer: wg | ipsec-sha1 | ipsec-sha256" ;;
	esac
	echo READY
	while read -r cmd; do
		case $cmd in
		stat) grep '^cpu[0-9]' /proc/stat; echo END ;;
		quit) break ;;
		esac
	done
}

cmd=$1; [ -n "$cmd" ] && shift
case $cmd in
check) mode_check; exit 0 ;;
cleanup) cleanup; exit 0 ;;
only|crypto|peer) ;;
*) sed -n '2,20p' "$0"; exit 1 ;;
esac
[ "$(id -u)" = 0 ] || die "run as root (CAP_NET_ADMIN)"
T=$(mktemp -d /tmp/vpnbench.XXXXXX) || die mktemp
chmod 700 $T
trap 'cleanup' EXIT
trap 'exit 1' INT TERM HUP PIPE
mode_$cmd "$@"
