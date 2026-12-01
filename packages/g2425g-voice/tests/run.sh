#!/bin/sh
# Host tests for g2425g-voice. Needs the OpenWrt tree's host ucode
# (openwrt/staging_dir/hostpkg). UPDATE=1 rewrites tests/expected/.
set -e
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../.." && pwd)
U=${UCODE_HOST:-$root/openwrt/staging_dir/hostpkg}
mods=$(mktemp -d)
trap 'rm -rf "$mods"' EXIT
mkdir -p "$mods/g2425g"
ln -s "$here/../files/voice.uc" "$mods/g2425g/voice.uc"
LD_LIBRARY_PATH="$U/lib" "$U/bin/ucode" -L "$U/lib/ucode" -L "$mods" \
	"$here/test-voice.uc" "$here" ${UPDATE:+update}
