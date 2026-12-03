#!/bin/sh
# Host test for /etc/init.d/g2425g-cwmp: the firewall include and
# status.json across start, reload and stop. Sources the init script with
# rc.common, procd, jsonfilter and the renderer stubbed out; fw4 reloads
# are counted, nothing touches the host's firewall.
here=$(cd "$(dirname "$0")" && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
passed=0 failed=0

ok() {
	if eval "$1"; then
		passed=$((passed + 1))
	else
		failed=$((failed + 1))
		echo "FAIL: $2" >&2
	fi
}

# rc.common / procd stubs
procd_open_instance() { :; }
procd_set_param() { :; }
procd_close_instance() { :; }
logger() { :; }
# start_service creates /etc/easycwmp: keep the host's /etc untouched
mkdir() { case " $* " in *" /etc/easycwmp "*) return 0 ;; esac; command mkdir "$@"; }
chmod() { case " $* " in *" /etc/easycwmp "*) return 0 ;; esac; command chmod "$@"; }
jsonfilter() {
	python3 -c 'import json, sys
d = json.load(sys.stdin)
v = d.get(sys.argv[1][2:])
if v is True: print("true")
elif v is False: print("false")
elif v is not None: print(v)' "$2"
}

. "$here/../files/g2425g-cwmp.init"

STATE=$tmp/state
FW_WAN=$tmp/nft/input_wan/30-g2425g-cwmp.nft
FW_LAN=$tmp/nft/input_lan/30-g2425g-cwmp.nft
fw_reload() { echo x >> "$tmp/reloads"; }
reloads() { cat "$tmp/reloads" 2>/dev/null | wc -l | tr -d ' '; }
# what the renderer prints; $RUN, $PORT
render() {
	mkdir -p "$STATE"
	if [ "$RUN" = 1 ]; then
		printf '{"mode":"voice-only","run":true,"reason":null,"port":%s,"wan_rule":"tcp dport %s accept","lan_rule":"tcp dport %s drop"}\n' "$PORT" "$PORT" "$PORT"
	else
		echo '{"mode":"off","run":false,"reason":"mode off","port":null,"wan_rule":null,"lan_rule":null}'
	fi
}
# rc.common's procd stop/start/reload, minus ubus
stop() { service_stopped; }
start() { start_service; }
reload() { reload_service; }

RUN=1 PORT=7547
start
ok '[ "$(reloads)" = 1 ] && [ -f "$FW_WAN" ] && [ -f "$FW_LAN" ]' "start installs the rule with one fw4 reload ($(reloads))"
ok 'grep -q "\"firewall\":true,\"port\":7547," "$STATE/status.json"' "start writes status.json"

reload
ok '[ "$(reloads)" = 1 ] && [ -f "$FW_WAN" ]' "steady-state reload: no fw4 reload ($(reloads))"
ok 'grep -q "\"port\":7547," "$STATE/status.json"' "reload keeps status.json"

PORT=8000 reload
ok '[ "$(reloads)" = 2 ] && grep -q "dport 8000" "$FW_WAN"' "port change: one fw4 reload ($(reloads))"
ok 'grep -q "\"port\":8000," "$STATE/status.json"' "status.json follows the port"

RUN=0 reload
ok '[ "$(reloads)" = 3 ] && [ ! -e "$FW_WAN" ] && [ ! -e "$FW_LAN" ]' "reload to mode off removes the rule ($(reloads))"
ok '[ ! -e "$STATE/status.json" ]' "mode off: no status.json"

RUN=1 PORT=7547
start
stop
ok '[ "$(reloads)" = 5 ] && [ ! -e "$FW_WAN" ] && [ ! -e "$STATE/status.json" ]' "stop removes the rule and status.json ($(reloads))"
ok '[ -z "$CWMP_RELOADING" ]' "reload flag cleared"

echo "g2425g-cwmp init: $passed passed, $failed failed"
[ "$failed" = 0 ]
