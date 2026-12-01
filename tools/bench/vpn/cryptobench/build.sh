#!/bin/sh
# Build cryptobench.ko against the kernel in openwrt/build_dir (same pattern
# as tools/test/eip93/build.sh). It only loads on a kernel built from that
# tree (same vermagic); rebuild it after the "after" image is built.
set -e
W=$(cd "$(dirname "$0")" && pwd)
O=$(cd "$W/../../../../openwrt" && pwd)
K=$(ls -d $O/build_dir/target-mipsel_24kc_musl/linux-econet_en7528/linux-6.* | head -1)
TC=$(ls -d $O/staging_dir/toolchain-mipsel_24kc_gcc-*_musl | head -1)
export PATH=$TC/bin:$PATH STAGING_DIR=$O/staging_dir
make -s -C $K M=$W ARCH=mips CROSS_COMPILE=mipsel-openwrt-linux-musl- modules
echo "built $W/cryptobench.ko ($(strings $W/cryptobench.ko | grep -m1 vermagic=))"
