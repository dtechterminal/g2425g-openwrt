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
# Syntax-only compile of the shipped scripts (the rpcd plugin and the
# generator have no host test of their own): a construct ucode does not
# have fails here instead of on the box. Target-only modules stay dynamic.
dyn=dynlink=uci,dynlink=ubus,dynlink=g2425g.voice,dynlink=cortex.ims
for f in cortex-voice.uc voice-generate.uc; do
	if ! out=$(LD_LIBRARY_PATH="$U/lib" "$U/bin/ucode" -c"$dyn" -L "$U/lib/ucode" \
			-o "$mods/out.uc" "$here/../files/$f" 2>&1) || \
	   printf '%s' "$out" | grep -q 'Syntax error'; then
		printf '%s\n' "$out" >&2
		echo "compile failed: $f" >&2
		exit 1
	fi
done
rm -f "$mods/out.uc"
mkdir -p "$mods/g2425g"
ln -s "$here/../files/voice.uc" "$mods/g2425g/voice.uc"
# the IMS handoff tests use the real fragment builder of g2425g-ims
mkdir -p "$mods/cortex"
ln -s "$root/packages/g2425g-ims/files/ims.uc" "$mods/cortex/ims.uc"
LD_LIBRARY_PATH="$U/lib" "$U/bin/ucode" -L "$U/lib/ucode" -L "$mods" \
	"$here/test-voice.uc" "$here" ${UPDATE:+update}
# the cortex.voice plugin's status against stub uci/ubus/fs and a fake root
st=$(mktemp -d)
mkdir -p "$st/root"
VOICE_TEST_ROOT="$st/root" VOICE_TEST_HOSTLIB="$U/lib/ucode" LD_LIBRARY_PATH="$U/lib" \
	"$U/bin/ucode" -L "$here/stubs" -L "$U/lib/ucode" -L "$mods" \
	"$here/test-status.uc" "$here/../files/cortex-voice.uc" "$st/root" || { rm -rf "$st"; exit 1; }
rm -rf "$st"
