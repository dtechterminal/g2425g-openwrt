#!/bin/sh
# G-2425G status LEDs, polled every 5 s:
#   LINK     (green:pon)        on: GPON downstream locked   blink: searching
#   AUTH     (green:auth)       on: ONU in O5                blink: O2-O4
#   INTERNET (green:wan-online) on: a default route exists
#   VOIP     (green:voip)       on: a SIP account is registered
#   TEL1     (green:tel-1)      on: line ready  blink: off-hook or in a call
# Writes only on change. While /var/run/leds-off exists (LED button) nothing
# is touched, and everything is redrawn when it goes away. LEDs that a uci
# "led" section in /etc/config/system configures are left to /etc/init.d/led.

. /usr/share/libubox/jshn.sh

D=/sys/class/leds
FLAG=/var/run/leds-off
CLAIMED=" $(uci -q show system | sed -n "s/.*\.sysfs='\(.*\)'$/\1/p" | tr '\n' ' ') "

led() { # led <name> off|on|slow|fast
	local l=$D/$1 k d
	[ -d "$l" ] || return 0
	case "$CLAIMED" in *" $1 "*) return 0 ;; esac
	k=$(echo "$1" | tr -c 'a-z0-9\n' '_')
	eval "[ \"\$S_$k\" = \"$2\" ]" && return 0
	eval "S_$k=$2"
	case $2 in
	off|on)
		echo none > "$l/trigger"
		[ "$2" = on ] && echo 1 > "$l/brightness" || echo 0 > "$l/brightness"
		;;
	slow|fast)
		[ "$2" = slow ] && d=1000 || d=250
		echo timer > "$l/trigger"
		echo $d > "$l/delay_on"
		echo $d > "$l/delay_off"
		;;
	esac
}

forget() {
	for k in green_pon green_auth green_wan_online green_voip green_tel_1; do
		eval "S_$k="
	done
}

gpon() {
	local sync onu link=off auth=off
	json_init
	json_load "$(ubus -t 2 call cortex.gpon status 2>/dev/null)" 2>/dev/null && {
		json_get_var sync sync
		json_get_var onu onu_state
	}
	case "$sync" in
	locked) link=on ;;
	searching) link=slow ;;
	esac
	case "$onu" in
	O5) auth=on ;;
	O2|O3|O4) auth=slow ;;
	esac
	led green:pon $link
	led green:auth $auth
}

internet() {
	if [ -n "$(ip -4 route show default 2>/dev/null)$(ip -6 route show default 2>/dev/null)" ]; then
		led green:wan-online on
	else
		led green:wan-online off
	fi
}

# a SIP account is registered and its server still answers: Asterisk keeps
# a registration "Registered" until the next refresh (up to an hour) after
# the link to the server is gone, so an account whose server contact stopped
# answering OPTIONS (qualify, every 30 s) does not count (the same rule as
# reachable() in g2425g.voice)
voip_registered() {
	{
		asterisk -rx 'pjsip show contacts' 2>/dev/null
		echo '--registrations--'
		asterisk -rx 'pjsip show registrations' 2>/dev/null
	} | awk '
		$0 == "--registrations--" { regs = 1; next }
		!regs && $1 == "Contact:" {
			split($2, a, "/")
			if ($4 == "Unavail") { if (!(a[1] in ok)) down[a[1]] = 1 }
			else { ok[a[1]] = 1; delete down[a[1]] }
			next
		}
		regs && $1 ~ /\/sips?:/ {
			split($1, a, "/")
			for (i = 2; i <= NF; i++)
				if ($i == "Registered" && !(a[1] in down)) found = 1
		}
		END { exit !found }'
}

phone() {
	local hook state voip=off tel=off
	if pidof asterisk >/dev/null; then
		set -- $(asterisk -rx 'en75xx show lines' 2>/dev/null | awk '$1 == "0" { print $4, $5; exit }')
		hook=$1 state=$2
		if [ -n "$hook" ]; then
			if [ "$hook" = off ]; then
				tel=slow
			elif [ "$state" = idle ]; then
				tel=on
			else
				tel=fast
			fi
		fi
		voip_registered && voip=on
	fi
	led green:voip $voip
	led green:tel-1 $tel
}

n=0
while :; do
	if [ -e "$FLAG" ]; then
		forget
	else
		internet
		phone
		[ $((n % 2)) -eq 0 ] && gpon
	fi
	n=$((n + 1))
	sleep 5
done
