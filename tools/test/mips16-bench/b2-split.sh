#!/bin/sh
# b2-split.sh [rounds]: follow-ups to b2-cli.sh, MIPS16 vs MIPS32 (cpurun ms, nice 5):
#  nft-lib     nft -c -f <fw4 ruleset> x10, only libnftables (+ nft) swapped; libnftnl
#              and libmnl stay MIPS16 on both sides
#  nft-nl      the same with only libnftnl + libmnl swapped (libnftables MIPS16 on both)
#  uci-lib     uci show x30 with the MIPS16 uci CLI, only libuci swapped
#  digest      the installed ucode (MIPS32) hashing with ucode-mod-digest (static libmd):
#              2000x md5 + 2000x sha256 of a 1 KB string, the module from m16 or m32
. ./lib2.sh
R=${1:-6}
echo "mips16-b2: split benchmarks from /tmp/m16b (no system files touched)" > /dev/kmsg
fw4 print > $D/rules.nft 2>/dev/null
# nft-lib: m16 = all MIPS16; "32" = libnftables from m32, libnftnl/libmnl from m16
mkdir -p $D/nl16 $D/nl32 $D/nn16 $D/nn32 $D/ul16 $D/ul32
cp -a m16/libnftables.so* m16/libnftnl.so* m16/libmnl.so* $D/nl16/; cp -a m32/libnftables.so* m16/libnftnl.so* m16/libmnl.so* $D/nl32/
cp -a m16/libnftables.so* m16/libnftnl.so* m16/libmnl.so* $D/nn16/; cp -a m16/libnftables.so* m32/libnftnl.so* m32/libmnl.so* $D/nn32/
cp -a m16/libuci.so* $D/ul16/; cp -a m32/libuci.so* $D/ul32/
nftl_() { n=$( [ $1 = 32 ] && echo m32 || echo m16 ); cpu env LD_LIBRARY_PATH=$D/nl$1 sh -c "for i in 1 2 3 4 5 6 7 8 9 10; do $D/$n/nft -c -f $D/rules.nft || exit 1; done"; }
nftn_() { cpu env LD_LIBRARY_PATH=$D/nn$1 sh -c "for i in 1 2 3 4 5 6 7 8 9 10; do $D/m16/nft -c -f $D/rules.nft || exit 1; done"; }
ucil_() { cpu env LD_LIBRARY_PATH=$D/ul$1 sh -c "for i in \$(seq 30); do $D/m16/uci show >/dev/null || exit 1; done"; }
cat > $D/dg.uc <<'EOU'
import { md5, sha256 } from 'digest';
let s = '', h = '';
for (let i = 0; i < 64; i++) s += sprintf('%016x', i * 2654435761);
for (let i = 0; i < 2000; i++) { h = md5(s + i); h = sha256(h + s); }
print(h, '\n');
EOU
dg_() { cpu ucode -L "$D/m$1/umod/*.so" -L '/usr/lib/ucode/*.so' $D/dg.uc; }
for b in 16 32; do echo "check m$b: digest $(ucode -L "$D/m$b/umod/*.so" -L '/usr/lib/ucode/*.so' $D/dg.uc)" \
	"nft-lib $(LD_LIBRARY_PATH=$D/nl$b $D/m$b/nft -c -f $D/rules.nft && echo ok)" \
	"nft-nl $(LD_LIBRARY_PATH=$D/nn$b $D/m16/nft -c -f $D/rules.nft && echo ok)"; done
for w in nft-lib nft-nl uci-lib digest; do
	case $w in nft-lib) f=nftl_;; nft-nl) f=nftn_;; uci-lib) f=ucil_;; digest) f=dg_;; esac
	ab $w $R $f
done | tee $D/log
stats $D/log
uptime
