#!/bin/sh
# G-2425G FXS TEST CONFIG installer. Runs ON THE BOX.
#
# Installs Asterisk + chan_en75xx from apks of the SAME build as the running
# image, plus the hand-made LAN-only test configs in this directory, and
# leaves Asterisk disabled at boot. Not the product voice setup: package
# g2425g-voice generates the real configs from UCI.
#
# Usage, from the build host (see notes/research/fxs.md §9.6):
#   copy fxs/asterisk-test/* and the apks to /tmp/fxs-asterisk on the box, then
#   sh /tmp/fxs-asterisk/install.sh /tmp/fxs-asterisk
#
# Start it by hand afterwards (loads the FXS stack, then Asterisk; nothing
# of it survives a reboot):
#   g2425g-fxs-test start      (or: start hotline)
#   g2425g-fxs-test stop
set -eu

DIR=${1:-$(dirname "$0")}
CONF="en75xx.conf extensions.conf pjsip.conf rtp.conf modules.conf"

cd "$DIR"
ls ./*.apk >/dev/null 2>&1 || { echo "no .apk files in $DIR" >&2; exit 1; }
apk add --allow-untrusted ./*.apk

# Off at boot: the UCI switch stays 0 and the rc.d link goes away.
uci -q set asterisk.general.enabled=0
uci commit asterisk
/etc/init.d/asterisk disable 2>/dev/null || true
/etc/init.d/asterisk stop 2>/dev/null || true

for f in $CONF; do
	[ -f "/etc/asterisk/$f" ] && [ ! -f "/etc/asterisk/$f.orig" ] &&
		cp -p "/etc/asterisk/$f" "/etc/asterisk/$f.orig"
	cp "$DIR/$f" "/etc/asterisk/$f"
	chown root:asterisk "/etc/asterisk/$f"
	chmod 0640 "/etc/asterisk/$f"
done

PWFILE=/etc/asterisk/softphone.password
if [ ! -s "$PWFILE" ]; then
	# busybox here has no base64/od: 20 hex digits from sha256sum of random bytes
	head -c 32 /dev/urandom | sha256sum | cut -c1-20 > "$PWFILE"
	chmod 0600 "$PWFILE"
fi
[ -s "$PWFILE" ] || { echo "could not create $PWFILE" >&2; exit 1; }
sed -i "s/@PASSWORD@/$(cat "$PWFILE")/" /etc/asterisk/pjsip.conf

cp "$DIR/g2425g-fxs-test" /usr/sbin/g2425g-fxs-test
chmod 0755 /usr/sbin/g2425g-fxs-test

[ -x /etc/init.d/en75xx-fxs-perms ] && /etc/init.d/en75xx-fxs-perms start

echo "Installed. Asterisk is disabled at boot. Softphone account:"
echo "  server 192.168.1.254 (UDP 5060), user softphone, password in $PWFILE"
