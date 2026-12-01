#!/bin/sh
# speed.sh MODE ALG [tcrypt params...]: one tcrypt run, prints result lines
cd /tmp/eip93
mode=$1; alg=$2; shift 2
m="crypto-step: tcrypt $$-$(date +%s) mode=$mode alg=$alg $*"
echo "$m" > /dev/kmsg
insmod ./tcrypt-p.ko mode=$mode alg="$alg" sec=1 "$@" 2>/dev/null
dmesg | awk -v m="$m" 'index($0, m) {p=1; next} p' | grep -E "testing speed|test +[0-9]+ \(|operations in|opers/sec|failed|error" | sed "s/^\[[^]]*\] *//; s/^/[$alg] /"
