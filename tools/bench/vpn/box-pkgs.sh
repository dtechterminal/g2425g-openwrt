#!/bin/sh
# Hand-install benchmark packages on the box from the OpenWrt tree's bin/
# and take them off again, leaving the package set and the loaded modules
# as they were. Run from the PC (inside the box lock).
#
#   box-pkgs.sh install <pkg> ...   e.g. iperf3 libiperf3 kmod-crypto-authenc
#   box-pkgs.sh remove              apk del what install added, rmmod the
#                                   modules that were not loaded before
#   box-pkgs.sh status              diff against the recorded state
#
# State lives on the box in /tmp/vpnbench-pkgs/ (apk list -I and lsmod
# before the install, the list of packages added) and is kept until
# "remove" succeeds. Packages already installed are left alone.
set -e
W=$(cd "$(dirname "$0")" && pwd)
O=$(cd "$W/../../../openwrt" && pwd)
BOX_SSH=${BOX_SSH:-"ssh -o BatchMode=yes root@192.168.1.254"}
S=/tmp/vpnbench-pkgs
box() { $BOX_SSH "$@"; }
# busybox has no diff: print lines only in $1 as '-', only in $2 as '+'
D='ldiff() { awk '"'"'NR==FNR{a[$0]=1;next} {b[$0]=1} !($0 in a){print "+ " $0} END{for(k in a) if(!(k in b)) print "- " k}'"'"' "$1" "$2"; }'

find_apk() { # exact package name -> newest matching file
	ls -t $O/bin/packages/*/*/"$1"-[0-9]*.apk $O/bin/targets/*/*/packages/"$1"-[0-9]*.apk 2>/dev/null |
		grep -E "/$1-[0-9][^/]*\.apk$" | head -1
}

case $1 in
install)
	shift
	box "mkdir -p $S/apk; [ -f $S/apk-before.txt ] || { apk list -I | sort > $S/apk-before.txt; lsmod | awk 'NR>1{print \$1}' | sort > $S/lsmod-before.txt; }"
	add=
	for p; do
		if box "grep -q '^$p-[0-9]' $S/apk-before.txt"; then echo "$p: already installed, left alone"; continue; fi
		f=$(find_apk "$p"); [ -n "$f" ] || { echo "$p: no .apk under $O/bin (build it first)" >&2; exit 1; }
		box "cat > $S/apk/${f##*/}" < "$f"
		add="$add $S/apk/${f##*/}"
		box "echo $p >> $S/added.txt"
	done
	[ -n "$add" ] && box "apk add --allow-untrusted --no-network $add"
	box "cat $S/added.txt 2>/dev/null | sort -u | tr '\n' ' '; echo '<- added'"
	;;
remove)
	box "$D; set -e; [ -f $S/apk-before.txt ] || { echo 'nothing recorded'; exit 0; }
	     added=\$(sort -u $S/added.txt 2>/dev/null | tr '\n' ' ')
	     # unload only modules these packages ship, that were not loaded before and are unused
	     mods=\$(for p in \$added; do apk info -L \$p 2>/dev/null; done | sed -n 's|.*/\\([^/]*\\)\\.ko\$|\\1|p' | tr - _)
	     for i in 1 2 3; do
	       for m in \$mods; do
	         grep -qx \$m $S/lsmod-before.txt && continue
	         lsmod | awk -v m=\$m '\$1 == m && \$3 == 0 {f=1} END {exit !f}' && rmmod \$m 2>/dev/null || true
	       done
	     done
	     [ -n \"\$added\" ] && apk del \$added
	     apk list -I | sort > $S/apk-after.txt
	     lsmod | awk 'NR>1{print \$1}' | sort > $S/lsmod-after.txt
	     if cmp -s $S/apk-before.txt $S/apk-after.txt; then echo 'apk list -I: same as before'
	     else echo 'apk list -I differs:'; ldiff $S/apk-before.txt $S/apk-after.txt; exit 1; fi
	     if cmp -s $S/lsmod-before.txt $S/lsmod-after.txt; then echo 'lsmod: same set as before'
	     else echo 'lsmod differs (in use or loaded by someone else):'; ldiff $S/lsmod-before.txt $S/lsmod-after.txt; fi
	     rm -rf $S"
	;;
status)
	box "$D; [ -f $S/apk-before.txt ] || { echo 'no install recorded'; exit 0; }
	     apk list -I | sort > $S/apk-now.txt; lsmod | awk 'NR>1{print \$1}' | sort > $S/lsmod-now.txt
	     ldiff $S/apk-before.txt $S/apk-now.txt; ldiff $S/lsmod-before.txt $S/lsmod-now.txt"
	;;
*) sed -n '2,14p' "$0"; exit 1 ;;
esac
