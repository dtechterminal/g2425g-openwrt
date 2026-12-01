#!/bin/sh
# Host tests for g2425g-ims pure logic. Needs the OpenWrt tree's host ucode
# (openwrt/staging_dir/hostpkg). No network, no box, FAKE identity only.
set -e
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../.." && pwd)
U=${UCODE_HOST:-$root/openwrt/staging_dir/hostpkg}
mods=$(mktemp -d)
trap 'rm -rf "$mods"' EXIT
# ucode regex has no \s/\d/\w inside [...]; guard against it like g2425g-voice.
if grep -nE '\[[^]]*\\[sdwSDW]' "$here"/../files/*.uc; then
	echo "ucode regex: use explicit classes inside [...]" >&2
	exit 1
fi
mkdir -p "$mods/cortex"
ln -s "$here/../files/ims.uc" "$mods/cortex/ims.uc"
LD_LIBRARY_PATH="$U/lib" "$U/bin/ucode" -L "$U/lib/ucode" -L "$mods" \
	"$here/test-ims.uc" "$here"
