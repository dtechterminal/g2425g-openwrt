#!/bin/sh
# Nokia G-2425G GPON, receive-only bring-up helper. Nothing here runs at boot.
#
#   g2425g-gpon laser          check that the laser is held off (GPIO21 + optics)
#   g2425g-gpon load optics    I2C master + UX3320 (read-only)
#   g2425g-gpon load phy       + PON PHY, started by gpon-rxmon with mac=0
#   g2425g-gpon load mac       + GPON MAC downstream monitor (held at O2)
#   g2425g-gpon unload         remove every GPON module (MAC, PHY, optics, I2C)
#   g2425g-gpon status         status of whatever is loaded
#
# Extra module options for the PHY: PHY_OPTS="pon_pinmux=1" g2425g-gpon load phy
# (routes pads 17-20 to the PHY, GPIO18 included: only with the owner's OK)
# The modules are built RX-only (g2425g_rx_only.h): no code path in them can
# enable the laser, and gpon-rxmon refuses to start unless GPIO21 is driven
# high and the optics report TX disabled.

MODDIR=${MODDIR:-/lib/modules/$(uname -r)}
UX=/sys/bus/i2c/drivers/ux3320b1
RXMON=/sys/bus/platform/drivers/gpon-rxmon

die() { echo "g2425g-gpon: $*" >&2; mark "failed: $*"; exit 1; }
# Marker in the kernel log (and so in ramoops) before every step.
mark() { echo "gpon-step: $*" > /dev/kmsg 2>/dev/null; }

# GPIO21 must be an output driven high: CTRL1 bit 10 (pin 21 output), OE and DATA bit 21.
txdis_gpio_ok() {
	local ctrl1 oe data
	ctrl1=$(devmem 0x1fbf0220 32) && oe=$(devmem 0x1fbf0214 32) && data=$(devmem 0x1fbf0204 32) || return 1
	[ $(( ctrl1 & 0x400 )) -ne 0 ] && [ $(( oe & 0x200000 )) -ne 0 ] && [ $(( data & 0x200000 )) -ne 0 ]
}

ux_status() {
	local f
	for f in "$UX"/*/status; do [ -r "$f" ] && { cat "$f"; return 0; }; done
	return 1
}

rxmon_status() {
	local f
	for f in "$RXMON"/*/status; do [ -r "$f" ] && { cat "$f"; return 0; }; done
	return 1
}

laser() {
	local pin
	if txdis_gpio_ok; then
		echo "GPIO21 TX_DISABLE: output, driven high (laser off)"
	else
		echo "GPIO21 TX_DISABLE: NOT driven high"
		return 1
	fi
	grep -E "gpio-21 " /sys/kernel/debug/gpio 2>/dev/null
	pin=$(ux_status 2>/dev/null | sed -n 's/^tx_disable_pin=//p')
	case "$pin" in
		1) echo "UX3320 sees TX_DISABLE asserted (A2 0x6e bit 7)" ;;
		0) echo "UX3320 does NOT see TX_DISABLE"; return 1 ;;
		*) echo "UX3320 not loaded: chip-side check unavailable" ;;
	esac
}

ins() {
	local m=$1; shift
	mark "insmod $m $*"
	grep -q "^$(echo "$m" | tr - _) " /proc/modules && return 0
	insmod "$MODDIR/$m.ko" "$@" || die "insmod $m failed"
}

load() {
	txdis_gpio_ok || die "GPIO21 is not driven high: refusing to load anything"
	case "$1" in
	optics|phy|mac) ;;
	*) die "load optics|phy|mac" ;;
	esac
	ins i2c-en7528-sif
	ins optical_frontend
	ins ux3320
	mark "laser-off check"
	sleep 1
	ux_status >/dev/null || die "ux3320 did not bind (see dmesg); not going further"
	laser || die "laser-off check failed after loading the optics driver"
	ux_status | grep -q '^tx_disable_pin=1$' || die "UX3320 does not see TX_DISABLE: not going further"
	[ "$1" = optics ] && return 0
	ins phy-airoha-xpon $PHY_OPTS
	ins phy-airoha-xpon-en7528
	if grep -q "^gpon_rxmon " /proc/modules; then
		rmmod gpon-rxmon || die "rmmod gpon-rxmon failed"
	fi
	if [ "$1" = phy ]; then
		ins gpon-rxmon mac=0
	else
		ins gpon-rxmon mac=1
	fi
}

unload() {
	local m
	for m in gpon_rxmon phy_airoha_xpon_en7528 phy_airoha_xpon ux3320 optical_frontend i2c_en7528_sif; do
		grep -q "^$m " /proc/modules && { mark "rmmod $m"; rmmod "$m"; }
	done
	laser
}

status() {
	echo "== laser"; laser
	echo "== optics"; ux_status || echo "(ux3320 not loaded)"
	echo "== gpon-rxmon"; rxmon_status || echo "(gpon-rxmon not loaded)"
}

case "$1" in
	laser) laser ;;
	load) load "$2" ;;
	unload) unload ;;
	status|"") status ;;
	*) sed -n '2,13p' "$0"; exit 1 ;;
esac
