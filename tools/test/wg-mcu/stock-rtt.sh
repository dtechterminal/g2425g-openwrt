#!/bin/sh
# Run on the router with a native build of hwmon-rtt.c as the argument.
# Each read of temp1_input waits for a stock MT7663 thermal command reply.
set -eu
[ "$#" -eq 1 ] || { echo "usage: $0 path/to/hwmon-rtt" >&2; exit 2; }
timer=$1
pci=/sys/bus/pci/devices/0001:01:00.0
[ "$(cat "$pci/device")" = 0x7663 ]
[ "$(basename "$(readlink "$pci/driver")")" = mt7615e ]
for radio in radio0 radio1; do
	[ "$(uci -q get "wireless.$radio.disabled")" = 1 ]
done
set -- "$pci"/ieee80211/phy*
[ "$#" -eq 1 ] && [ -r "$1/index" ] || exit 1
control=$1/index
set -- "$1"/hwmon*/temp1_input
[ "$#" -eq 1 ] && [ -r "$1" ] || exit 1
sensor=$1
for run in 1 2 3; do
	# index comes from the same PHY and needs no MCU command.
	echo "phy_index $run"
	"$timer" "$control"
	echo "thermal $run"
	"$timer" "$sensor"
done
