#!/bin/sh
# Build the box-side helpers from the OpenWrt tree:
#   cryptobench/cryptobench.ko  (only loads on a kernel from this build tree)
#   encapsock                   (static, for the PC<->box IPsec case)
# Run it under the build lock:  flock .build.lock tools/bench/vpn/build.sh
set -e
W=$(cd "$(dirname "$0")" && pwd)
O=$(cd "$W/../../../openwrt" && pwd)
TC=$(ls -d $O/staging_dir/toolchain-mipsel_24kc_gcc-*_musl | head -1)
export PATH=$TC/bin:$PATH STAGING_DIR=$O/staging_dir
"$W/cryptobench/build.sh"
mipsel-openwrt-linux-musl-gcc -Os -static -Wall -o "$W/encapsock" "$W/encapsock.c"
mipsel-openwrt-linux-musl-strip "$W/encapsock"
echo "built $W/encapsock"
