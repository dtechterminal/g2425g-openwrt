#!/bin/sh
# tm.sh "<alg=driver;...>" [extra insmod params]; prints RESULT lines
cd /tmp/eip93
t="$1"; shift
m="crypto-step: eip93tm $$-$(date +%s) $t $*"
echo "$m" > /dev/kmsg
insmod ./eip93tm.ko tests="$t" "$@" 2>/dev/null
dmesg | awk -v m="$m" 'index($0, m) {p=1; next} p' | grep -E "eip93tm|alg:|eip93|WARNING|BUG|Oops" | head -${TM_LINES:-60}
