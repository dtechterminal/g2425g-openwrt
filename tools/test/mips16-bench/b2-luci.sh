#!/bin/sh
# b2-luci.sh [rounds] [N]: the LuCI request path with the shared-object modules LuCI
# loads and the libraries under them, MIPS16 vs MIPS32: lucihttp.so + liblucihttp,
# html.so, luci/core.so (luci-base), digest.so (libmd), libuci (under the installed,
# already MIPS32 uci.so). Two private uhttpd instances (the installed binary, MIPS32
# since r38665+32) on 127.0.0.1:18116 / :18132 with the real instance's options, each
# with its own handler (luci-h.uc) that puts /tmp/m16b/m<b>/umod first in require()'s
# search path, and LD_LIBRARY_PATH=/tmp/m16b/m<b>. Per round: N GETs of
#  - /cgi-bin/luci/                         the login page (rendered, status 403)
#  - /cgi-bin/luci/admin/status/overview    an authenticated page render (session cookie)
#  - /cgi-bin/luci/admin/translations/en    an authenticated catalog request (luci.core)
# The session is made with `ubus call session create/grant` (no password, no config
# change; destroyed on exit). Server CPU = ticks of uhttpd incl. reaped handler children.
. ./lib2.sh
R=${1:-5} N=${2:-5}
SID=
cleanup2() { [ -n "$SID" ] && ubus call session destroy "{\"ubus_rpc_session\":\"$SID\"}" >/dev/null 2>&1; cleanup; }
trap cleanup2 EXIT INT TERM HUP
echo "mips16-b2: private uhttpd/LuCI on 127.0.0.1:18116/18132 from /tmp/m16b" > /dev/kmsg
SID=$(ubus call session create '{"timeout":1800}' | jsonfilter -e @.ubus_rpc_session)
# LuCI checks named access groups, so grant each group of the ACL files (as rpcd does
# for root, whose ACL is read/write '*')
G=$(ucode -e 'import { glob, readfile } from "fs"; let g = {}; for (let f in glob("/usr/share/rpcd/acl.d/*.json")) for (let k in keys(json(readfile(f)) ?? {})) g[k] = 1; print(join(",", map(sort(keys(g)), k => sprintf("[\"%s\",\"read\"],[\"%s\",\"write\"]", k, k))));')
ubus call session grant "{\"ubus_rpc_session\":\"$SID\",\"scope\":\"access-group\",\"objects\":[$G]}"
echo "access groups granted: $(echo "$G" | tr ',' '\n' | grep -c read)"
ubus call session grant "{\"ubus_rpc_session\":\"$SID\",\"scope\":\"ubus\",\"objects\":[[\"*\",\"*\"]]}"
ubus call session set "{\"ubus_rpc_session\":\"$SID\",\"values\":{\"username\":\"root\",\"token\":\"0123456789abcdef0123456789abcdef\"}}"
UH="-f -h /www -r bench -x /cgi-bin -u /ubus -o /cgi-bin/luci -O $D/luci-h.uc -t 60 -T 30 -k 20 -A 1 -n 3 -N 100 -R"
for b in 16 32; do
	M16B_UMOD=$D/m$b/umod LD_LIBRARY_PATH=$D/m$b /usr/sbin/uhttpd $UH -p 127.0.0.1:181$b 2>$D/err$b & PIDS="$PIDS $!"; eval P$b=$!
done
sleep 2
cat > $D/hgetc.uc <<'EOU'
// hgetc.uc <port> <path> <n> <cookie>: like hget.uc, with a Cookie header
import * as socket from 'socket';
let port = +ARGV[0], path = ARGV[1], n = +ARGV[2], ck = ARGV[3];
let total = 0, bad = 0, empty = 0, first = null;
for (let i = 0; i < n; i++) {
	let s = socket.connect('127.0.0.1', port);
	if (!s) { bad++; continue; }
	s.setopt(socket.SOL_SOCKET, socket.SO_RCVTIMEO, { sec: 30, usec: 0 });
	s.send(`GET ${path} HTTP/1.0\r\nHost: 127.0.0.1\r\nCookie: sysauth_http=${ck}\r\n\r\n`);
	let b, got = 0, head = '';
	while (length(b = s.recv(16384)) > 0) { if (got == 0) head = b; got += length(b); }
	s.close(); total += got;
	if (!got) empty++; else if (first == null) first = split(head, '\r\n')[0];
}
printf('bytes=%d failed=%d empty=%d first="%s"\n', total, bad, empty, first ?? '');
EOU
# which .so files each instance's handler process mapped (luci-h.uc writes m<b>/maps once)
for b in 16 32; do
	echo "m$b check: $(ucode $D/hgetc.uc 181$b /cgi-bin/luci/admin/status/overview 1 $SID)"
	echo " maps: $(grep -oE '/[^ ]*(lucihttp|html|core|digest|libuci|libucode)[^ ]*' $D/m$b/maps | sort -u | tr '\n' ' ')"
done
PAGES="/cgi-bin/luci/ /cgi-bin/luci/admin/status/overview /cgi-bin/luci/admin/translations/en"
one() {
	eval p=\$P$1; o=
	for pg in $PAGES; do
		a=$(ticks $p); r=$(ucode $D/hgetc.uc 181$1 $pg $N $SID); c=$(ticks $p)
		o="$o $(basename $pg)=$(( (c-a)*10 ))"
		case "$r" in *failed=0\ empty=0*) ;; *) o="$o ERR[$r]";; esac
	done
	echo $o
}
ab luci $R one | tee $D/log
stats $D/log
for b in 16 32; do [ -s $D/err$b ] && { echo "== err$b"; tail -5 $D/err$b; }; done
uptime
