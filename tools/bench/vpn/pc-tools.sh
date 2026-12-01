#!/bin/sh
# Build the PC-side tools without root into ~/.cache/vpnbench/bin (or $1):
# pasta (passt), wg (wireguard-tools), iperf3, encapsock. Skips any tool
# already on PATH except encapsock. Needs git, make, a C compiler, autoconf.
set -e
W=$(cd "$(dirname "$0")" && pwd)
B=${1:-$HOME/.cache/vpnbench/bin}
S=$(dirname "$B")/src
mkdir -p "$B" "$S"
if ! command -v pasta >/dev/null && [ ! -x "$B/pasta" ]; then
	[ -d "$S/passt" ] || git clone -q --depth 1 https://passt.top/passt "$S/passt"
	make -C "$S/passt" -s passt
	cp "$S/passt/passt" "$B/passt"; ln -sf passt "$B/pasta"
fi
if ! command -v wg >/dev/null && [ ! -x "$B/wg" ]; then
	[ -d "$S/wireguard-tools" ] || git clone -q --depth 1 https://git.zx2c4.com/wireguard-tools "$S/wireguard-tools"
	make -C "$S/wireguard-tools/src" -s wg
	cp "$S/wireguard-tools/src/wg" "$B/wg"
fi
if ! command -v iperf3 >/dev/null && [ ! -x "$B/iperf3" ]; then
	[ -d "$S/iperf" ] || git clone -q --depth 1 -b 3.18 https://github.com/esnet/iperf.git "$S/iperf"
	# gnu17: iperf 3.18 does not build with GCC 15's default C23
	(cd "$S/iperf" && ./configure -q --prefix="$S/iperf-inst" --disable-shared --without-openssl CFLAGS="-O2 -std=gnu17" &&
		make -s && make -s install)
	cp "$S/iperf-inst/bin/iperf3" "$B/iperf3"
fi
cc -O2 -Wall -o "$B/encapsock" "$W/encapsock.c"
ls -l "$B"
