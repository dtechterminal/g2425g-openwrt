#!/bin/sh
# Install Asterisk for the G-2425G phone port. Runs ON THE BOX.
#
# Asterisk is not in the image (about 5 MB of packages with libopenssl,
# sqlite and libxml2; see notes/research/voice-tr069.md). Copy these apks
# from the SAME build as the running image
# (openwrt/bin/packages/mipsel_24kc/{base,telephony,packages}) into one
# directory on the box, then run this script on it:
#
#   asterisk asterisk-pjsip asterisk-res-pjproject asterisk-res-sorcery
#   asterisk-res-http-websocket asterisk-res-rtp-asterisk
#   asterisk-bridge-simple asterisk-codec-ulaw asterisk-codec-alaw
#   asterisk-app-playtones asterisk-chan-en75xx, libpj*, and the
#   dependencies the image lacks (libopenssl3, libsqlite3-0, libxml2-16,
#   libcap, libedit, libncurses6, terminfo, libatomic1, libstdcpp6)
#
#   sh install-asterisk.sh /tmp/apks
#
# A sysupgrade removes installed packages (only config is kept), so run
# it again after each upgrade (or build Asterisk into your own image with
# configs/local.diffconfig, README section 7). The phone service itself is g2425g-voice
# (in the image): it runs Asterisk, so the stock asterisk service stays
# disabled here.
set -eu

DIR=${1:-.}

cd "$DIR"
ls ./*.apk >/dev/null 2>&1 || { echo "no .apk files in $DIR" >&2; exit 1; }
apk add --allow-untrusted ./*.apk

# g2425g-voice runs Asterisk; a second instance from the stock service
# would fight it for the line
uci -q set asterisk.general.enabled=0
uci commit asterisk
/etc/init.d/asterisk disable 2>/dev/null || true
/etc/init.d/asterisk stop 2>/dev/null || true

[ -x /etc/init.d/en75xx-fxs-perms ] && /etc/init.d/en75xx-fxs-perms start

# the service saw "no-asterisk" at boot; restart it so it picks Asterisk up
# (it runs only with g2425g-voice.main.enabled=1)
/etc/init.d/g2425g-voice enabled || /etc/init.d/g2425g-voice enable
/etc/init.d/g2425g-voice restart >/dev/null 2>&1 || true
if [ "$(uci -q get g2425g-voice.main.enabled)" = 1 ]; then
	echo "Installed; g2425g-voice restarted (/etc/init.d/g2425g-voice show)."
else
	echo "Installed. Turn the phone service on with:"
	echo "  uci set g2425g-voice.main.enabled=1; uci commit g2425g-voice"
fi
