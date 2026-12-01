#!/bin/sh
# stage.sh <openwrt dir> <out dir> [amr16 dir]
# Collects the MIPS32 builds (from build_dir ipkg trees, after a build with
# CONFIG_PKG_NO_MIPS16 set) into <out dir>, laid out as the box scripts expect:
#   m32/          ucode, libucode, libjson-c, libubox, libblobmsg_json, libubus,
#                 ubusd, uhttpd, uhttpd_ucode.so
#   m32/umod/    ucode modules (ubus.so, uloop.so, socket.so, ...)
#   m32vm/        libucode only (to split VM vs json-c gains)
#   amr32/        libopencore-amrnb (MIPS32)
#   z32/          libz (zlib-ng, MIPS32); the MIPS16 side is the installed one
#   amr16/        libopencore-amrnb built with MIPS16 (copy the .so from a
#                 build made before the switch; pass its directory as $3)
# plus the scripts. Then: tar -C <out dir> -cf - . | ssh box 'mkdir -p /tmp/m16b && tar -C /tmp/m16b -xf -'
set -e
O=$1 OUT=$2 A16=$3
B=$O/build_dir/target-mipsel_24kc_musl
H=$(dirname "$0")
ipk() { echo "$B"/$1/ipkg-mipsel_24kc/$2; }
mkdir -p "$OUT"/m32/umod "$OUT"/m32vm "$OUT"/amr32 "$OUT"/amr16 "$OUT"/z32
cp -a "$(ipk 'ucode-*' ucode)"/usr/bin/ucode "$OUT"/m32/
cp -a "$(ipk 'ucode-*' libucode)"/usr/lib/libucode.so.* "$OUT"/m32/
cp -a "$(ipk 'ucode-*' libucode)"/usr/lib/libucode.so.* "$OUT"/m32vm/
for m in "$B"/ucode-*/ipkg-mipsel_24kc/ucode-mod-*/usr/lib/ucode/*.so; do cp -a "$m" "$OUT"/m32/umod/; done
cp -a "$(ipk 'json-c-*' libjson-c)"/usr/lib/libjson-c.so* "$OUT"/m32/
cp -a "$(ipk 'libubox-*' libubox)"/lib/libubox.so.* "$OUT"/m32/
cp -a "$(ipk 'libubox-*' libblobmsg-json)"/lib/libblobmsg_json.so.* "$OUT"/m32/
cp -a "$(ipk 'ubus-*' libubus)"/lib/libubus.so.* "$OUT"/m32/
cp -a "$(ipk 'ubus-*' ubusd)"/sbin/ubusd "$OUT"/m32/
cp -a "$(ipk 'uhttpd-*' uhttpd)"/usr/sbin/uhttpd "$OUT"/m32/
cp -a "$(ipk 'uhttpd-*' uhttpd-mod-ucode)"/usr/lib/uhttpd_ucode.so "$OUT"/m32/
cp -a "$(ipk 'uhttpd-*' uhttpd-mod-ubus)"/usr/lib/uhttpd_ubus.so "$OUT"/m32/
cp -a "$(ipk 'opencore-amr-*' libopencore-amrnb)"/usr/lib/libopencore-amrnb.so* "$OUT"/amr32/
cp -a "$(ipk 'zlib-*' zlib)"/usr/lib/libz.so.* "$OUT"/z32/
[ -n "$A16" ] && cp -a "$A16"/libopencore-amrnb.so* "$OUT"/amr16/
"$H"/build.sh "$O"
mv "$H"/amrbench "$H"/zbench "$OUT"/
cp "$H"/bench.uc "$H"/run.sh "$H"/uh.sh "$H"/hget.uc "$H"/ubus.sh "$H"/ubus-srv.uc "$H"/ubus-cli.uc "$H"/zlib.sh "$OUT"/
