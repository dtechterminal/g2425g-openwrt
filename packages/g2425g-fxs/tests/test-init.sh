#!/bin/sh
# Host test for /etc/init.d/g2425g-fxs: who may load the FXS stack at
# boot ("start"). Sources the init script with rc.common, UCI and the
# loader stubbed out; nothing touches the host's modules or /etc.
here=$(cd "$(dirname "$0")" && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
passed=0 failed=0

# rc.common / functions.sh stubs
config_load() { :; }
config_get_bool() { eval "$1=\${FXS_ENABLED:-0}"; }
config_get() { eval "$1=\${FXS_MODE:-$4}"; }
uci() { [ "$3" = g2425g-voice.main.enabled ] && echo "$VOICE_ENABLED"; }
logger() { shift 3; echo "$*" >> "$tmp/log"; }

. "$here/../files/g2425g-fxs.init"

BOOT_HEALTHY=$tmp/boot-healthy
COMMIT_PENDING=$tmp/commit-pending
BOOTCOUNT=$tmp/g2425g-bootcount
UPTIME=$tmp/uptime
do_load() { echo "load $1" >> "$tmp/loads"; }

# $1 label, $2 expected (load MODE | none); env: FXS_ENABLED VOICE_ENABLED
# healthy=0|1 pending=0|1, bootcount=0|1 (default 1), uptime (default 60)
check() {
	rm -f "$tmp/loads" "$BOOT_HEALTHY" "$COMMIT_PENDING" "$BOOTCOUNT"
	[ "$healthy" = 1 ] && touch "$BOOT_HEALTHY"
	[ "$pending" = 1 ] && touch "$COMMIT_PENDING"
	[ "${bootcount:-1}" = 1 ] && { echo '#!/bin/sh' > "$BOOTCOUNT"; chmod +x "$BOOTCOUNT"; }
	echo "${uptime:-60}.42 1.00" > "$UPTIME"
	start >/dev/null 2>&1
	got=$(cat "$tmp/loads" 2>/dev/null)
	[ -n "$got" ] || got=none
	if [ "$got" = "$2" ]; then
		passed=$((passed + 1))
	else
		failed=$((failed + 1))
		echo "FAIL: $1: got '$got', want '$2'" >&2
	fi
}

FXS_ENABLED=0 VOICE_ENABLED=0 healthy=1 pending=0 check "fxs disabled" none
FXS_ENABLED=1 VOICE_ENABLED=0 healthy=1 pending=0 check "healthy boot" "load identify"
FXS_ENABLED=1 FXS_MODE=voice VOICE_ENABLED=0 healthy=1 pending=0 check "healthy boot, mode voice" "load voice"
FXS_ENABLED=1 VOICE_ENABLED=1 healthy=1 pending=0 check "g2425g-voice owns the stack" none
FXS_ENABLED=1 VOICE_ENABLED=0 healthy=0 pending=0 check "boot not marked healthy" none
FXS_ENABLED=1 VOICE_ENABLED=0 healthy=1 pending=1 check "trial boot (commit pending)" none
FXS_ENABLED=1 VOICE_ENABLED=0 healthy=0 pending=0 uptime=4000 check "bootcount installed: uptime alone is not enough" none
FXS_ENABLED=1 VOICE_ENABLED=0 healthy=0 pending=0 bootcount=0 uptime=60 check "no bootcount, 1 minute up" none
FXS_ENABLED=1 VOICE_ENABLED=0 healthy=0 pending=0 bootcount=0 uptime=300 check "no bootcount, 5 minutes up" "load identify"
FXS_ENABLED=1 VOICE_ENABLED=0 healthy=0 pending=1 bootcount=0 uptime=4000 check "no bootcount, trial boot" none

# the message names the init script, not /etc/rc.common ($0)
rm -f "$tmp/log"
FXS_ENABLED=1 VOICE_ENABLED=0 healthy=0 pending=0 check "message check" none
if grep -q "Run '/etc/init.d/g2425g-fxs start'" "$tmp/log" && ! grep -q "rc.common" "$tmp/log"; then
	passed=$((passed + 1))
else
	failed=$((failed + 1))
	echo "FAIL: unhealthy-boot message must name /etc/init.d/g2425g-fxs: $(cat "$tmp/log")" >&2
fi

# the manual verb stays ungated (g2425g-voice's run wrapper calls it)
rm -f "$tmp/loads" "$BOOT_HEALTHY"
touch "$COMMIT_PENDING"
VOICE_ENABLED=1 load voice >/dev/null 2>&1
if [ "$(cat "$tmp/loads" 2>/dev/null)" = "load voice" ]; then
	passed=$((passed + 1))
else
	failed=$((failed + 1))
	echo "FAIL: 'load voice' must not be gated" >&2
fi

# firmware list: the shipped file, else the built-in names
FW_LIST=$here/../files/firmware.list
want="DXS_FW.bin DXS_BBD_IBB12.bin"
if [ "$(echo $(fw_files))" = "$want" ]; then passed=$((passed + 1)); else failed=$((failed + 1)); echo "FAIL: fw_files from firmware.list" >&2; fi
FW_LIST=$tmp/no-such-list
if [ "$(echo $(fw_files))" = "$want" ]; then passed=$((passed + 1)); else failed=$((failed + 1)); echo "FAIL: fw_files fallback" >&2; fi

echo "g2425g-fxs: $passed passed, $failed failed"
[ "$failed" = 0 ]
