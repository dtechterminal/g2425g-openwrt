#!/bin/sh
# Router side. Run from the private RAM work directory under the host box lock.
set -eu
pci=/sys/bus/pci/devices/0001:01:00.0
stock=/sys/bus/pci/drivers/mt7615e
probe=/sys/bus/pci/drivers/wg_mt7663_probe
addr=0001:01:00.0

case "${1:-stock}" in
	stock) plaintext=0 ;;
	plaintext) plaintext=1 ;;
	*) exit 2 ;;
esac

stock_ready()
{
	[ "$(basename "$(readlink "$pci/driver")")" = mt7615e ] || return 1
	for sensor in "$pci"/ieee80211/phy*/hwmon*/temp1_input; do
		temp=$(timeout 4 cat "$sensor" 2>/dev/null) || continue
		case "$temp" in
			''|*[!0-9-]*) continue ;;
			*) printf 'Stock thermal reply %s\n' "$temp"; return 0 ;;
		esac
	done
	return 1
}

[ "$(cat "$pci/device")" = 0x7663 ]
[ "$(cat "$pci/vendor")" = 0x14c3 ]
[ -f ./wg_mt7663_probe.ko ]
[ ! -d "$probe" ]
[ ! -e guard.pid ]
[ ! -e ok ]
for radio in radio0 radio1; do
	[ "$(uci -q get "wireless.$radio.disabled")" = 1 ]
done
for net in /sys/class/net/*; do
	[ -e "$net/phy80211" ] || continue
	[ "$(( $(cat "$net/flags") & 1 ))" = 0 ]
done
[ "$(basename "$(readlink "$pci/driver")")" = mt7615e ]

work=$(pwd -P)
start-stop-daemon -S -b -x /bin/sh -p "$work/guard.pid" \
	-O "$work/guard.log" -- "$work/guard.sh" "$work" </dev/null
for try in 1 2 3; do
	[ -s guard.pid ] && break
	sleep 1
done
[ -s guard.pid ]
kill -0 "$(cat guard.pid)"
[ "$(cat "/proc/$(cat guard.pid)/comm")" = sh ]
printf 'Guard armed (PID %s)\n' "$(cat guard.pid)"
stock_ready

printf '%s\n' "$addr" > "$stock/unbind"
insmod ./wg_mt7663_probe.ko cycles=2 plaintext="$plaintext"
dmesg | grep 'wg_mt7663_probe' | tail -55
if [ "$(basename "$(readlink "$pci/driver")")" != wg_mt7663_probe ]; then
	echo 'MT7663 probe did not bind. See the firmware results above.' >&2
	probe_status=1
else
	probe_status=0
fi

rmmod wg_mt7663_probe
printf '%s\n' "$addr" > "$stock/bind"
for try in 1 2 3 4 5 6 7 8; do
	if stock_ready; then
		touch ok
		exit "$probe_status"
	fi
	sleep 1
done
echo 'Stock thermal reply missing. Guard remains armed.' >&2
exit 1
