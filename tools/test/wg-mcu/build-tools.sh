#!/bin/sh
# Build a freestanding NDS32 C compiler and the Andes GNU instruction simulator.
# Input directory contains the two GNU tarballs from OpenWrt's dl directory.
set -eu
[ "$#" -eq 2 ] || { echo "usage: $0 archive-dir build-dir" >&2; exit 2; }
archives=$(realpath "$1")
mkdir -p "$2"
work=$(realpath "$2")
cd "$work"
jobs=${JOBS:-4}
target=nds32le-elf
prefix=$work/prefix
export PATH="$prefix/bin:$PATH"
sim_rev=4327fa948f903c0705e0d87eed4cb182e24a6b6c
(cd "$archives" && sha256sum -c - <<'SUMS'
e127a709cba24c76de8936cb7083dd768f28cd37eb010492e2f19b71eb1294e4  binutils-2.46.1.tar.xz
fa59c1beef8995f27c4d71c1df227587189315d3e6faff1bb4306e61b0c530eb  gcc-15.3.0.tar.xz
SUMS
)
if [ ! -f gdb-sim.tar.gz ]; then
	curl --fail --location --output gdb-sim.tar.gz.tmp \
		"https://codeload.github.com/andestech/gdb/tar.gz/$sim_rev"
	mv gdb-sim.tar.gz.tmp gdb-sim.tar.gz
fi
echo '6a870a817097cff784d856f4cffbca8d6f7bcf202a0e4ba994580a1578d25311  gdb-sim.tar.gz' | sha256sum -c -
tar -xf "$archives/binutils-2.46.1.tar.xz"
tar -xf "$archives/gcc-15.3.0.tar.xz"
tar -xf gdb-sim.tar.gz
mkdir -p obj-binutils obj-gcc obj-sim
cd obj-binutils
../binutils-2.46.1/configure --target="$target" --prefix="$prefix" --disable-nls \
	--disable-gdb --disable-sim --disable-werror --disable-gprofng --disable-multilib
make -j"$jobs" all-gas all-ld all-binutils
make install-gas install-ld install-binutils
cd ../obj-gcc
../gcc-15.3.0/configure --target="$target" --prefix="$prefix" --enable-languages=c \
	--without-headers --with-newlib --disable-bootstrap --disable-nls --disable-multilib \
	--disable-shared --disable-threads --disable-libssp --disable-libquadmath \
	--disable-libatomic --disable-libgomp --disable-libsanitizer --disable-libstdcxx \
	--disable-lto --disable-host-shared CFLAGS='-O0 -g0' CXXFLAGS='-O0 -g0'
make -j"$jobs" all-gcc
make install-gcc
cd ../obj-sim
# Older GNU sim sources predate GCC's stricter defaults for C.
sim_cflags='-O1 -g0 -fcommon -std=gnu11 -Wno-implicit-function-declaration -Wno-int-conversion -Wno-incompatible-pointer-types'
"../gdb-$sim_rev/configure" --target="$target" --disable-gdb --disable-gas --disable-ld \
	--disable-gprof --disable-werror --disable-nls CFLAGS="$sim_cflags"
make -j"$jobs" MAKEINFO=true CFLAGS="$sim_cflags" all-sim
install -m755 sim/nds32/run "$prefix/bin/nds32le-elf-run"
