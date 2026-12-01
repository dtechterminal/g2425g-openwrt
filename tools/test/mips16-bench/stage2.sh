#!/bin/sh
# stage2.sh <ipk16 dir> <ipk32 dir> <harness bin dir> <out dir>
# Second batch: copies the ELF files of the candidate packages, MIPS16 and MIPS32 builds,
# from two saved copies of the build_dir ipkg trees (ipk16/<build dir name>/<pkg>/... and
# the same under ipk32) into <out>/m16 and <out>/m32 (flat; ucode modules into umod/, the
# LuCI core.so into umod/luci/), plus the harnesses and the box scripts.
set -e
A=$1 B=$2 H=$3 OUT=$4 S=$(dirname "$0")
for b in 16 32; do
	eval src=\$$( [ $b = 16 ] && echo A || echo B )
	d=$OUT/m$b; mkdir -p $d/umod/luci
	find "$src" -type f ! -path '*/CONTROL/*' | while read f; do
		head -c 4 "$f" | grep -q ELF || continue
		case $f in
		# ucode itself and its other modules are in the first batch (MIPS32 on the box
		# already); of the ucode package only ucode-mod-digest (static libmd) is a candidate
		*/ucode-2*/ucode-mod-digest/*) cp -a "$f" $d/umod/ ;;
		*/ucode-2*/*) ;;
		*/procd-ujail/*|*/procd-seccomp/*|*/hostapd-common/*) ;;
		*/usr/lib/ucode/luci/*) cp -a "$f" $d/umod/luci/ ;;
		*/usr/lib/ucode/*) cp -a "$f" $d/umod/ ;;
		*) cp -a "$f" $d/ ;;
		esac
	done
	# sonames the loader looks for
	( cd $d; for f in *.so.*; do s=$(echo $f | sed -E 's/(\.so\.[0-9]+).*/\1/'); [ -e $s ] || ln -s $f $s; done
	  for s in libnftables.so.1 libnftnl.so.11 libmnl.so.0 librrd.so.0 libcurl.so.4 libnghttp2.so.14 liblucihttp.so.0; do
		[ -e $s ] || ln -s $(ls $s.* | head -n 1) $s; done )
done
mkdir -p $OUT/bin
cp "$H"/* $OUT/bin/
cp "$S"/lib2.sh "$S"/b2-*.sh "$S"/luci-h.uc "$S"/shloop.sh "$S"/hget.uc $OUT/
