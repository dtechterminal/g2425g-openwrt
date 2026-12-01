# G-2425G image flavour (sourced by preinit, rc.local, uci-defaults and the
# dead-man switch). It is fixed when the image is built, by whether the files
# overlay holds an SSH key (configs/files/etc/dropbear/authorized_keys):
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
