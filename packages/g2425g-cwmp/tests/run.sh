#!/bin/sh
# Host tests for g2425g-cwmp (policy matrix and data model). Needs the
# OpenWrt tree's host ucode (openwrt/staging_dir/hostpkg).
set -e
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../.." && pwd)
U=${UCODE_HOST:-$root/openwrt/staging_dir/hostpkg}
# musl (the target) rejects regex repetition counts above RE_DUP_MAX
# (255); glibc on the host does not, so check the sources here
if grep -noE '\{[0-9]*,?[0-9]+\}' "$here"/../files/*.uc "$root"/packages/g2425g-voice/files/*.uc |
	awk -F'[{,}]' '{ for (i = 2; i <= NF; i++) if ($i + 0 > 255) { print; bad = 1 } } END { exit !bad }'; then
	echo "regex repetition count above 255 (musl RE_DUP_MAX)" >&2
	exit 1
fi
mods=$(mktemp -d)
trap 'rm -rf "$mods"' EXIT
# ucode regex has no \s, \d or \w inside [...]: "[^\s]" means "not s"
# (an https URL check once rejected every URL with an "s" in it)
if grep -nE '\[[^]]*\\[sdwSDW]' "$here"/../files/*.uc; then
	echo "ucode regex: use explicit classes ([ \\t\\r\\n], [0-9]) inside [...]" >&2
	exit 1
fi
mkdir -p "$mods/g2425g"
ln -s "$root/packages/g2425g-voice/files/voice.uc" "$mods/g2425g/voice.uc"
ln -s "$here/../files/cwmp.uc" "$mods/g2425g/cwmp.uc"
LD_LIBRARY_PATH="$U/lib" "$U/bin/ucode" -L "$U/lib/ucode" -L "$mods" "$here/test-cwmp.uc"
# the data-model script end to end (provision mode), stub uci/ubus
cp "$here/stubs/uci.uc" "$here/stubs/ubus.uc" "$mods/"
G2425G_DM_LIBARGS="-L $U/lib/ucode -L $mods" LD_LIBRARY_PATH="$U/lib" \
	"$U/bin/ucode" -L "$U/lib/ucode" "$here/test-dm.uc" "$U/bin/ucode" "$U/lib" "$here/../files/cwmp-dm.uc" "$mods/root"
# init script: firewall include and status.json across start/reload/stop
sh "$here/test-init.sh"
