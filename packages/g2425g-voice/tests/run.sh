#!/bin/sh
# Host tests for g2425g-voice. Needs the OpenWrt tree's host ucode
# (openwrt/staging_dir/hostpkg). UPDATE=1 rewrites tests/expected/.
set -e
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../.." && pwd)
U=${UCODE_HOST:-$root/openwrt/staging_dir/hostpkg}
mods=$(mktemp -d)
trap 'rm -rf "$mods"' EXIT
# ucode regex has no \s, \d or \w inside [...]: "[^\s]" means "not s"
# (an https URL check once rejected every URL with an "s" in it)
if grep -nE '\[[^]]*\\[sdwSDW]' "$here"/../files/*.uc; then
	echo "ucode regex: use explicit classes ([ \\t\\r\\n], [0-9]) inside [...]" >&2
	exit 1
fi
mkdir -p "$mods/g2425g"
ln -s "$here/../files/voice.uc" "$mods/g2425g/voice.uc"
# the IMS handoff tests use the real fragment builder of g2425g-ims
mkdir -p "$mods/cortex"
ln -s "$root/packages/g2425g-ims/files/ims.uc" "$mods/cortex/ims.uc"
LD_LIBRARY_PATH="$U/lib" "$U/bin/ucode" -L "$U/lib/ucode" -L "$mods" \
	"$here/test-voice.uc" "$here" ${UPDATE:+update}
