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
	# the interface's DNS servers (acs_dns)
	if [ "$2" = '@["dns-server"][*]' ]; then
		python3 -c 'import json, sys
for x in json.load(sys.stdin).get("dns-server", []): print(x)'
		return
	fi
	python3 -c 'import json, sys
d = json.load(sys.stdin)
v = d.get(sys.argv[1][2:])
if v is True: print("true")
elif v is False: print("false")
elif v is not None: print(v)' "$2"
}

# the init sources /usr/share/g2425g-cwmp/paths.sh under $IPKG_INSTROOT:
# give it the package's own file
command mkdir -p "$tmp/inst/usr/share/g2425g-cwmp"
ln -s "$here/../files/cwmp-paths.sh" "$tmp/inst/usr/share/g2425g-cwmp/paths.sh"
IPKG_INSTROOT=$tmp/inst
. "$here/../files/g2425g-cwmp.init"
IPKG_INSTROOT=
ok '[ "$PRECONFIG" = "/var/run/g2425g-omci/config-images/* /etc/g2425g-cwmp/preconfig/*" ]' "pre-configuration search list from paths.sh ($PRECONFIG)"
ok '[ "$STATE" = /var/run/g2425g-cwmp ] && [ "$MODE_DEFAULT" = off ]' "paths.sh sourced"

# service_triggers: the WAN-up reload only in a mode that runs the client
# (an unset or unknown mode is off, as for the ucode side)
procd_add_reload_trigger() { :; }
procd_add_interface_trigger() { echo "$2" >> "$tmp/triggers"; }
uci() { case "$3" in g2425g-cwmp.main.mode) [ -n "$MODE" ] && echo "$MODE" || return 1 ;; *) return 1 ;; esac; }
for m in '' off bogus 'off full' provision voice-only full; do
	rm -f "$tmp/triggers"
	MODE=$m service_triggers
	case $m in provision|voice-only|full) want=wan ;; *) want= ;; esac
	ok '[ "$(cat "$tmp/triggers" 2>/dev/null)" = "$want" ]' "mode '$m': interface trigger '$want' ($(cat "$tmp/triggers" 2>/dev/null))"
done
unset -f uci

STATE=$tmp/state
FW_WAN=$tmp/nft/input_wan/30-g2425g-cwmp.nft
FW_LAN=$tmp/nft/input_lan/30-g2425g-cwmp.nft
fw_reload() { echo x >> "$tmp/reloads"; }
ACS_HOSTS=$tmp/hosts/g2425g-cwmp-acs
# sandbox the /etc/hosts the init maintains for musl's resolver (easycwmpd)
mkdir -p "$tmp/etc"
ACS_ETC_HOSTS=$tmp/etc/hosts
printf '127.0.0.1 localhost\n' > "$ACS_ETC_HOSTS"
# the ISP's DNS: the first server knows nothing, the second answers ($ANSWER)
ubus() { echo '{"up":true,"dns-server":["192.0.2.53","192.0.2.54"]}'; }
nslookup() {
	echo "Server:		$2"; echo "Address:	$2:53"; echo
	if [ "$2" = 192.0.2.54 ] && [ -n "$ANSWER" ]; then
		echo "Non-authoritative answer:"; echo "Name:	$1"
		for a in $ANSWER; do echo "Address: $a"; done
	else
		echo "** server can't find $1: NXDOMAIN"
	fi
}
killall() { echo x >> "$tmp/hups"; }
hups() { cat "$tmp/hups" 2>/dev/null | wc -l | tr -d ' '; }
reloads() { cat "$tmp/reloads" 2>/dev/null | wc -l | tr -d ' '; }
# what the renderer prints; $RUN, $PORT
render() {
	mkdir -p "$STATE"
	if [ "$RUN" = 1 ]; then
		printf '{"mode":"voice-only","run":true,"reason":null,"port":%s,"wan_rule":"tcp dport %s accept","lan_rule":"tcp dport %s drop"%s,"interface":"wan"}\n' \
			"$PORT" "$PORT" "$PORT" "${ACS_HOST:+,\"acs_host\":\"$ACS_HOST\"}${ACS_ADDR:+,\"acs_address\":\"$ACS_ADDR\"}"
	else
		echo '{"mode":"off","run":false,"reason":"mode off","port":null,"wan_rule":null,"lan_rule":null}'
	fi
}
# rc.common's procd stop/start/reload, minus ubus
stop() { service_stopped; }
start() { start_service; }
reload() { reload_service; }

# the ISP pre-configuration runs before render, with the files that exist
mkdir -p "$tmp/pc"
PRECONFIG="$tmp/pc/* $tmp/omci/*"
DM="$tmp/dm"
printf '#!/bin/sh\necho "$*" >> "%s/dm.log"\n' "$tmp" > "$DM"
command chmod +x "$DM"
RUN=0 start
ok '[ ! -e "$tmp/dm.log" ]' "no pre-configuration file: the data model is not run"
echo x > "$tmp/pc/PRETEST001"
RUN=0 start
ok '[ "$(cat "$tmp/dm.log")" = "--preconfig --no-reload $tmp/pc/PRETEST001" ]' "pre-configuration file handed over ($(cat "$tmp/dm.log" 2>&1))"
rm -f "$tmp/pc/PRETEST001" "$tmp/reloads"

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

# the ACS name through the WAN's DNS (never a dnsmasq SIGHUP)
RUN=1 PORT=7547 ACS_HOST=acs.isp.example.invalid ANSWER="198.51.100.10 2001:db8::10"
start
ok '[ "$(cat "$ACS_HOSTS")" = "$(printf "198.51.100.10 acs.isp.example.invalid\n2001:db8::10 acs.isp.example.invalid")" ]' "ACS name published from the second DNS server ($(cat "$ACS_HOSTS" 2>&1 | tr '\n' ' '))"
ok 'grep -q "^198.51.100.10 acs.isp.example.invalid # g2425g-cwmp-acs$" "$ACS_ETC_HOSTS" && grep -q "^127.0.0.1 localhost$" "$ACS_ETC_HOSTS"' "ACS name also in /etc/hosts for musl (easycwmpd), existing lines kept"
ANSWER="198.51.100.11" reload
ok 'grep -q "^198.51.100.11 acs" "$ACS_HOSTS" && [ "$(wc -l < "$ACS_HOSTS")" = 1 ] && [ ! -e "$ACS_HOSTS.tmp" ]' "new address: entry rewritten"
ANSWER="" reload
ok 'grep -q "^198.51.100.11 acs.isp.example.invalid$" "$ACS_HOSTS"' "no answer: the last answer stays"
ACS_HOST=other.isp.example.invalid ANSWER="" reload
ok '[ ! -e "$ACS_HOSTS" ]' "no answer for a new ACS host: the old host's entry goes"
ANSWER="192.0.2.99;reboot evil" reload
ok '[ ! -e "$ACS_HOSTS" ]' "a malformed answer is never written"
ANSWER="198.51.100.10" reload
stop
ok '[ ! -e "$ACS_HOSTS" ]' "stop removes the entry"
ok '! grep -q g2425g-cwmp-acs "$ACS_ETC_HOSTS" && grep -q "^127.0.0.1 localhost$" "$ACS_ETC_HOSTS"' "stop removes the /etc/hosts entry, keeps the rest"
ANSWER="198.51.100.10" start
RUN=0 reload
ok '[ ! -e "$ACS_HOSTS" ]' "mode off removes the entry"
RUN=1 ACS_HOST= ANSWER="198.51.100.10" start
ok '[ ! -e "$ACS_HOSTS" ]' "an ACS address (no host name): no entry"
stop
RUN=1 ACS_HOST=acs.isp.example.invalid ACS_ADDR=203.0.113.7 ANSWER="198.51.100.10" start
ok '[ "$(cat "$ACS_HOSTS")" = "203.0.113.7 acs.isp.example.invalid" ]' "acs.address: the fixed address, no lookup ($(cat "$ACS_HOSTS" 2>&1))"
stop
ok '[ "$(hups)" = 0 ]' "dnsmasq never sent SIGHUP ($(hups))"

echo "g2425g-cwmp init: $passed passed, $failed failed"
[ "$failed" = 0 ]
