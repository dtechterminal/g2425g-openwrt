#!/bin/sh
# build.sh [openwrt dir]: cross-compile amrbench and zbench (plain MIPS32, -O2)
# against the staged libopencore-amrnb and libz. Each benchmark binary is the
# same for both runs; only the library it loads (LD_LIBRARY_PATH) changes.
set -e
O=${1:-$(dirname "$0")/../../../openwrt}
TC=$(echo "$O"/staging_dir/toolchain-mipsel_24kc_gcc-*_musl)
ST=$O/staging_dir/target-mipsel_24kc_musl
export STAGING_DIR=$ST
"$TC"/bin/mipsel-openwrt-linux-musl-gcc -O2 -o "$(dirname "$0")/amrbench" \
	"$(dirname "$0")/amrbench.c" -I"$ST"/usr/include/opencore-amrnb -L"$ST"/usr/lib -lopencore-amrnb -lm
"$TC"/bin/mipsel-openwrt-linux-musl-gcc -O2 -o "$(dirname "$0")/zbench" \
	"$(dirname "$0")/zbench.c" -I"$ST"/usr/include -L"$ST"/usr/lib -lz
