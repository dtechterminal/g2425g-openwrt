#!/bin/bash
# SPDX-License-Identifier: GPL-2.0
#
# Run checksum_kunit and csum_bench (built in) on a QEMU Malta mips32r2
# little-endian kernel made from the OpenWrt econet kernel tree, so the
# csum_partial() under test is the one the G-2425G kernel builds.
# No root needed.
#
#   W=<work dir on a disk with ~3 GB free> tools/test/csum-bench/qemu-kunit.sh
#
# Steps: build qemu-system-mipsel from source (if $QEMU is not set), copy the
# patched kernel source out of build_dir (minus objects), add csum_bench to
# lib/, configure malta_defconfig + LE + MIPS32R2 + KUNIT + CHECKSUM_KUNIT,
# build vmlinux, boot it under two CPU models, then once more with
# -icount shift=0 for instruction-count ratios.
set -e
REPO=$(cd "$(dirname "$0")/../../.." && pwd)
OWRT=$REPO/openwrt
W=${W:?set W to a work directory}
# the kernel version this tree builds (target/linux/generic/kernel-6.18)
KSRC=$OWRT/build_dir/target-mipsel_24kc_musl/linux-econet_en7528/linux-6.18$(sed -n "s/^LINUX_VERSION-6.18 = //p" "$OWRT/target/linux/generic/kernel-6.18")
TC=$OWRT/staging_dir/toolchain-mipsel_24kc_gcc-15.3.0_musl
QV=10.1.2
mkdir -p "$W/tmp"
export TMPDIR=$W/tmp

if [ -z "$QEMU" ]; then
	QEMU=$W/qemu-$QV/build/qemu-system-mipsel
	if [ ! -x "$QEMU" ]; then
		(cd "$W" && curl -sSfLO https://download.qemu.org/qemu-$QV.tar.xz &&
		 tar xf qemu-$QV.tar.xz --exclude="qemu-$QV/roms/*")
		(cd "$W/qemu-$QV" && mkdir -p build && cd build &&
		 ../configure --target-list=mipsel-softmmu --without-default-features \
			--enable-system --enable-tcg --disable-docs --disable-werror &&
		 ninja qemu-system-mipsel)
	fi
fi

flock "$REPO/.build.lock" rsync -a --exclude='*.o' --exclude='*.ko' --exclude='*.a' \
	--exclude='.*.cmd' --exclude='*.mod' --exclude='*.mod.c' --exclude='/vmlinux' \
	--exclude='/vmlinux.*' --exclude='.tmp_*' --exclude='*.dtb' --exclude='/lib/Makefile' \
	"$KSRC/" "$W/linux/"
[ -f "$W/linux/lib/Makefile" ] || cp "$KSRC/lib/Makefile" "$W/linux/lib/Makefile"
mkdir -p "$W/linux/lib/csumbench"
cp "$REPO"/tools/test/csum-bench/*.[cS] "$W/linux/lib/csumbench/"
echo 'obj-y += csum_bench.o csum_addc.o csum_maddu.o csum_maddu_nopref.o' \
	> "$W/linux/lib/csumbench/Makefile"
grep -q '^obj-y += csumbench/' "$W/linux/lib/Makefile" ||
	echo 'obj-y += csumbench/' >> "$W/linux/lib/Makefile"

export PATH=$TC/bin:$OWRT/staging_dir/host/bin:$PATH STAGING_DIR=$OWRT/staging_dir
K="make -C $W/linux ARCH=mips CROSS_COMPILE=mipsel-openwrt-linux-musl- O=$W/out"
make -C "$W/linux" ARCH=mips mrproper >/dev/null
$K malta_defconfig >/dev/null
"$W/linux/scripts/config" --file "$W/out/.config" -e CPU_LITTLE_ENDIAN -d CPU_BIG_ENDIAN \
	-e CPU_MIPS32_R2 -e KUNIT -e CHECKSUM_KUNIT -d MODULES -d KUNIT_ALL_TESTS \
	-d DRM -d SOUND -d USB -d WLAN -d NETFILTER
$K olddefconfig >/dev/null
flock "$REPO/.build.lock" nice $K -j"$(nproc)" vmlinux >"$W/build.log" 2>&1

for cpu in 24Kc 74Kf; do
	timeout 900 "$QEMU" -M malta -cpu $cpu -m 256 -nographic -no-reboot \
		-kernel "$W/out/vmlinux" \
		-append "console=ttyS0 panic=-1 kunit.filter_glob=checksum csumbench.bench=0" \
		>"$W/run-$cpu.log" 2>&1 || true
	echo "== $cpu"
	grep -E 'csum_bench: (kernel|verify|done)|MISMATCH|# checksum|not ok' "$W/run-$cpu.log"
done

# -icount shift=0: guest time follows the instruction count, so the ratios
# between variants are instruction-count ratios (absolute ns are not real).
timeout 900 "$QEMU" -M malta -cpu 24Kc -m 256 -nographic -no-reboot -icount shift=0 \
	-kernel "$W/out/vmlinux" \
	-append "console=ttyS0 panic=-1 kunit.enable=0 csumbench.verify_max=0" \
	>"$W/run-icount.log" 2>&1 || true
echo "== icount"
grep -E 'csum_bench: (hot|cold)' "$W/run-icount.log"
