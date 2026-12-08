# G-2425G image flavour (sourced by preinit, rc.local, uci-defaults and the
# dead-man switch; Cortex's cortex.update and rpcd cortex-setup run
# g2425g_flavour rather than restate the rule, and cortex.update keeps one
# fallback copy for a router without this file). It is fixed when the image is
# built, by whether the files overlay holds an SSH key
# (configs/files/etc/dropbear/authorized_keys):
#
#   dev      key baked in (your own builds): key-only SSH on :22 from preinit,
#            the normal dropbear on :2222, static LAN behind an existing
#            router (gateway/DNS .1), no DHCP/RA server, 10 min dead-man.
#   release  no key (CI images for everyone): LAN 192.168.1.254 with the DHCP
#            server on like stock, the normal dropbear on :22 with password
#            logins (root has no password until one is set), no preinit SSH,
#            15 min dead-man.
#
# The key is read from the read-only image: /rom once the overlay is
# mounted, / during preinit (before mount_root, / is the squashfs). Adding a
# key at runtime therefore never changes the flavour.
g2425g_flavour() {
	local k=/rom/etc/dropbear/authorized_keys

	[ -d /rom/etc ] || k=/etc/dropbear/authorized_keys
	if [ -s "$k" ]; then
		echo dev
	else
		echo release
	fi
}

# $1: kmsg (preinit) or logger, $2: the message
g2425g_early_ssh_log() {
	if [ "$1" = kmsg ]; then
		echo "early_ssh: $2" >/dev/kmsg
	else
		logger -t early_ssh "$2"
	fi
}

# 0 if $1 is a host key dropbear can load
g2425g_early_ssh_key_ok() {
	[ -s "$1" ] && dropbearkey -y -f "$1" </dev/null >/dev/null 2>&1
}

# The dev flavour's early SSH on :22, started by /lib/preinit/15_early_ssh
# and restarted by /etc/rc.local if it died; both check the flavour first.
# Key-only (-s), and not managed by procd, so it runs for the whole boot.
# $1: kmsg or logger, $2: the caller (for the log). Returns 0 if it listens.
#
# Host key: once the overlay is mounted (rc.local), the box's own
# /etc/dropbear key, which the procd dropbear on :2222 shows too. Else
# /tmp/early_ssh_ed25519_host_key, which 05_wait_lan copies from the overlay
# (or, after a sysupgrade, from sysupgrade.tgz) in preinit when it can.
# Without a usable one (failsafe, fresh overlay, unreadable volume) a new
# key for this boot. Never ship a fixed host key: the images are public.
g2425g_early_ssh_start() {
	local log=$1 from=$2 key=/tmp/early_ssh_ed25519_host_key

	if [ -d /rom/etc ] && g2425g_early_ssh_key_ok /etc/dropbear/dropbear_ed25519_host_key; then
		key=/etc/dropbear/dropbear_ed25519_host_key
	elif ! g2425g_early_ssh_key_ok "$key"; then
		rm -f "$key"
		dropbearkey -t ed25519 -f "$key" </dev/null >/dev/null 2>&1
		[ -s "$key" ] || dropbearkey -t rsa -s 2048 -f "$key" </dev/null >/dev/null 2>&1
		[ -s "$key" ] || { g2425g_early_ssh_log "$log" "no host key"; return 1; }
		chmod 0400 "$key"
	fi

	if dropbear -s -p 22 -r "$key" -P /tmp/early_ssh.pid </dev/null >/dev/null 2>&1; then
		g2425g_early_ssh_log "$log" "dropbear listening on :22 ($from)"
	else
		g2425g_early_ssh_log "$log" "dropbear failed to start ($from)"
		return 1
	fi
}
