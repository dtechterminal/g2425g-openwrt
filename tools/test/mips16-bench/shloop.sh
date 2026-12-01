# shloop.sh <iterations>: an init/hotplug-like shell workload for busybox ash: config
# parsing with sed/awk/grep/cut over /etc and /usr/share, string and arithmetic
# builtins, case/test, functions, subshells and pipes. Read-only; output discarded.
n=${1:-20}
f() { local a="$1" b; b=${a#*=}; case "$b" in *[!0-9]*) echo "s:$b";; *) echo "n:$((b * 3 + 1))";; esac; }
i=0
while [ $i -lt $n ]; do
	for c in /etc/config/*; do
		sed -n "s/^[[:space:]]*option[[:space:]]\+\([a-z_0-9]*\)[[:space:]]\+'\?\([^']*\)'\?/\1=\2/p" "$c" | while read l; do f "$l"; done
		awk '/^config/{s++} /option/{o++} END{print FILENAME, s+0, o+0}' "$c"
		grep -c "list" "$c"
	done
	ls /usr/share/rpcd/acl.d/ | cut -d. -f1 | sort | uniq | tr 'a-z' 'A-Z'
	grep -h '"description"' /usr/share/rpcd/acl.d/*.json | sed 's/.*: *"\(.*\)".*/\1/' | wc -c
	j=0; s=; while [ $j -lt 50 ]; do s="$s${j}x"; j=$((j + 1)); [ -n "${s%%*9x}" ] || s=; done
	( cd /proc && for p in [0-9]*; do [ -r $p/comm ] && read c < $p/comm && echo "$c"; done ) | sort | head -n 3
	i=$((i + 1))
done
