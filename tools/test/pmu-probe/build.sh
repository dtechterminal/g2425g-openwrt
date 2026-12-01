#!/bin/sh
# Build pmu_probe.ko against the kernel in openwrt/build_dir. It only loads on
# a kernel from the same build tree (same vermagic).
set -e
W=$(cd "$(dirname "$0")" && pwd)
O=$(cd "$W/../../../openwrt" && pwd)
K=$(ls -d $O/build_dir/target-mipsel_24kc_musl/linux-econet_en7528/linux-6.* | head -1)
TC=$(ls -d $O/staging_dir/toolchain-mipsel_24kc_gcc-*_musl | head -1)
export PATH=$TC/bin:$PATH STAGING_DIR=$O/staging_dir/target-mipsel_24kc_musl
make -s -C $K M=$W ARCH=mips CROSS_COMPILE=mipsel-openwrt-linux-musl- modules
