#!/bin/sh
# build2.sh <openwrt dir> <out dir>: cross-compile the second-batch harnesses (plain
# MIPS32, -O2) against the staging dir: cpurun, dnsq, dnsstub, pjbench (pjsip/pjmedia),
# rpchost (rpcd plugin host), iwbench (libiwinfo). Each harness is the same binary for
# both builds; LD_LIBRARY_PATH picks the libraries under test.
set -e
O=$1 OUT=$2 H=$(dirname "$0")
TC=$(echo "$O"/staging_dir/toolchain-mipsel_24kc_gcc-*_musl)
ST=$O/staging_dir/target-mipsel_24kc_musl
export STAGING_DIR=$ST
CC="$TC/bin/mipsel-openwrt-linux-musl-gcc -O2 -I$ST/usr/include -L$ST/usr/lib"
mkdir -p "$OUT"
for p in cpurun dnsq dnsstub; do $CC -o "$OUT"/$p "$H"/$p.c; done
$CC -DPJ_AUTOCONF=1 -DPJ_IS_BIG_ENDIAN=0 -DPJ_IS_LITTLE_ENDIAN=1 -o "$OUT"/pjbench "$H"/pjbench.c \
	-lpjsip -lpjmedia -lpjlib-util -lpj -Wl,--allow-shlib-undefined
$CC -o "$OUT"/rpchost "$H"/rpchost.c -Wl,--no-as-needed -lubus -lubox -lblobmsg_json -ljson-c -luci -ldl
$CC -o "$OUT"/iwbench "$H"/iwbench.c -liwinfo -Wl,--allow-shlib-undefined
