#!/bin/sh
# ci/ssot.d/tr069.sh: the shell side of g2425g-cwmp (init, DHCP hook,
# prerm) takes its paths and values from files/cwmp-paths.sh; each must be
# what g2425g.voice (voice.uc) or g2425g.cwmp (cwmp.uc) says, and the
# shipped config's mode and port the code defaults. No ucode needed: the
# values are read from the sources with sed/awk.
# packages/g2425g-cwmp/tests/run.sh (test-shared.uc) checks the same with
# the host ucode.
set -e
V=packages/g2425g-voice/files/voice.uc
C=packages/g2425g-cwmp/files
NAMES="STATE DHCP_ACS_URL FW_WAN FW_LAN OLT_IMAGE_DIR PRECONFIG_DIR MODES MODE_DEFAULT CONNREQ_PORT ACS_URL_MAX"
bad=0

# NAME=value of cwmp-paths.sh, as the shell sees it
sh_vals() {
	# shellcheck disable=SC2016
	sh -c '. "$1"; shift; for n in "$@"; do eval "v=\$$n"; printf "%s=%s\n" "$n" "$v"; done' _ "$C/cwmp-paths.sh" $NAMES
}

# NAME=value from the ucode sources
uc_vals() {
	# cwmp_paths(): let s = `${root ?? ''}<state>`, e = `${root ?? ''}<etc>`;
	state=$(sed -n 's/^.*let s = `\${root ?? '\'''\''}\([^`]*\)`, e = .*$/\1/p' "$V")
	etc=$(sed -n 's/^.*, e = `\${root ?? '\'''\''}\([^`]*\)`;.*$/\1/p' "$V")
	dhcp=$(sed -n 's/^.*dhcp_acs_url: `\${s}\([^`]*\)`.*$/\1/p' "$V")
	# CWMP_FW_INCLUDES = [ '<wan>', '<lan>' ]; (over two lines)
	fw=$(awk '/^export const CWMP_FW_INCLUDES = /, /\];/' "$V" | grep -o "'[^']*'" | tr -d "'")
	olt=$(sed -n "s/^export const OLT_IMAGE_DIR = '\([^']*\)';$/\1/p" "$C/cwmp.uc")
	pre=$(sed -n 's/^.*return `\${voice\.cwmp_paths(root)\.etc}\([^`]*\)`;.*$/\1/p' "$C/cwmp.uc")
	modes=$(sed -n "s/^export const CWMP_MODES = \[\(.*\)\];$/\1/p" "$V" | tr -d "'," | sed 's/^ *//; s/ *$//; s/  */ /g')
	mdef=$(sed -n "s/^export const CWMP_MODE_DEFAULT = '\([^']*\)';$/\1/p" "$V")
	port=$(sed -n 's/^export const CWMP_CONNREQ_PORT = { default: \([0-9]*\),.*$/\1/p' "$V")
	amax=$(sed -n 's/^export const ACS_URL_MAX = \([0-9]*\);$/\1/p' "$V")
	printf 'STATE=%s\nDHCP_ACS_URL=%s\nFW_WAN=%s\nFW_LAN=%s\nOLT_IMAGE_DIR=%s\nPRECONFIG_DIR=%s\nMODES=%s\nMODE_DEFAULT=%s\nCONNREQ_PORT=%s\nACS_URL_MAX=%s\n' \
		"$state" "$state$dhcp" "$(echo "$fw" | sed -n 1p)" "$(echo "$fw" | sed -n 2p)" "$olt" "$etc$pre" "$modes" "$mdef" "$port" "$amax"
}

a=$(sh_vals)
b=$(uc_vals)
if [ "$a" != "$b" ]; then
	echo "cwmp-paths.sh and voice.uc/cwmp.uc disagree (< cwmp-paths.sh, > ucode):"
	printf '%s\n' "$a" > "${TMPDIR:-/tmp}/tr069-ssot.$$.a"
	printf '%s\n' "$b" > "${TMPDIR:-/tmp}/tr069-ssot.$$.b"
	diff "${TMPDIR:-/tmp}/tr069-ssot.$$.a" "${TMPDIR:-/tmp}/tr069-ssot.$$.b" || true
	rm -f "${TMPDIR:-/tmp}/tr069-ssot.$$.a" "${TMPDIR:-/tmp}/tr069-ssot.$$.b"
	bad=1
fi

# paths.sh acs_url_ok() spells out voice.ACS_URL_RE as shell patterns
# (http:// or https://, then no blank, " < or >); a changed regex must
# change it too (tests/run.sh runs both on fixtures/acs-urls.txt)
re=$(sed -n "s/^export const ACS_URL_RE = '\(.*\)';$/\1/p" "$V")
if [ "$re" != '^https?://[^ \t\r\n"<>]+$' ]; then
	echo "voice.uc ACS_URL_RE is now '$re': update cwmp-paths.sh acs_url_ok() and this check"
	bad=1
fi
if [ "$(grep -c 'acs_url_ok' "$C/g2425g-cwmp.udhcpc")" = 0 ] || grep -qF '[[:space:]' "$C/g2425g-cwmp.udhcpc"; then
	echo "g2425g-cwmp.udhcpc: check the ACS URL with paths.sh acs_url_ok, not its own patterns"
	bad=1
fi

# the init names the other state files as "$STATE/<name>", the names
# cwmp_paths() gives them
for k in status inform rejected; do
	n=$(sed -n "s/^.*[^a-z_]$k: \`\${s}\/\([^\`]*\)\`.*$/\1/p" "$V")
	if [ -z "$n" ] || ! grep -qF "\"\$STATE/$n\"" "$C/g2425g-cwmp.init"; then
		echo "g2425g-cwmp.init does not use \$STATE/$n (cwmp_paths().$k)"
		bad=1
	fi
done

# the shipped config: mode and connection-request port are the defaults
eval "$(printf '%s\n' "$a" | grep -E '^(MODE_DEFAULT|CONNREQ_PORT)=')"
for kv in "mode:$MODE_DEFAULT" "port:$CONNREQ_PORT"; do
	if ! grep -qE "^[[:space:]]+option ${kv%%:*} '${kv#*:}'\$" "$C/g2425g-cwmp.config"; then
		echo "g2425g-cwmp.config: option ${kv%%:*} is not '${kv#*:}'"
		bad=1
	fi
done

[ "$bad" = 0 ] || exit 1
echo "cwmp-paths.sh: $(printf '%s\n' "$a" | wc -l) values match voice.uc/cwmp.uc"
