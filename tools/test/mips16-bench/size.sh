#!/bin/bash
# size.sh <m16 ipkg dir> <m32 ipkg dir> <label>: raw bytes and squashfs-xz bytes (image options), per package tree
O=${OPENWRT:-$(dirname "$0")/../../../openwrt}
MK=$O/staging_dir/host/bin/mksquashfs4
T=$(mktemp -d)
sq() { rm -f $T/x.sq; $MK "$1" $T/x.sq -nopad -noappend -root-owned -comp xz -Xpreset 9 -Xe -Xlc 0 -Xlp 2 -Xpb 2 -b 256k -no-xattrs -quiet >/dev/null 2>&1; stat -c %s $T/x.sq; }
raw() { find "$1" -type f ! -path '*/CONTROL/*' -printf '%s\n' | awk '{s+=$1}END{print s+0}'; }
a=$(raw "$1"); b=$(raw "$2"); c=$(sq "$1"); d=$(sq "$2")
echo "$3 raw $a -> $b (+$((b-a)), $(awk "BEGIN{printf \"%.0f\", ($b-$a)*100/$a}")%)  squashfs-xz $c -> $d (+$((d-c)))"
rm -rf $T
