#!/bin/sh
# Pass a fresh, private directory on the router and start a new session.
# Create ok only after verifying the stock MCU is replying.
cd "$1" || reboot -f
umask 077
printf '%s\n' "$$" > guard.pid || exit 1
sleep 120
[ -f ok ] && exit 0
(
	if [ -d /sys/module/wg_mt7663_probe ]; then
		timeout 15 rmmod wg_mt7663_probe
	fi
	pci=/sys/bus/pci/devices/0001:01:00.0
	if [ "$(cat "$pci/device")" = 0x7663 ] && [ ! -L "$pci/driver" ]; then
		printf '%s\n' 0001:01:00.0 > /sys/bus/pci/drivers/mt7615e/bind
	fi
) </dev/null &
sleep 60
[ -f ok ] && exit 0
reboot -f
