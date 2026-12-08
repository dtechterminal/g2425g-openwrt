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
# Syntax-only compile of every shipped ucode file, so a construct ucode does not
# have (e.g. `new RegExp`) fails here instead of on the box. Target-only modules
# (uci, ubus, digest) and the package's own modules are left to runtime linking.
dyn=dynlink=uci,dynlink=ubus,dynlink=digest,dynlink=cortex.ims,dynlink=g2425g.voice
for f in ims-provision.uc ims-detect.uc ims-identity.uc rpcd-cortex-ims.uc; do
	if ! out=$(LD_LIBRARY_PATH="$U/lib" "$U/bin/ucode" -c"$dyn" -L "$U/lib/ucode" \
			-o "$mods/out.uc" "$here/../files/$f" 2>&1) || \
	   printf '%s' "$out" | grep -q 'Syntax error'; then
		printf '%s\n' "$out" >&2
		echo "compile failed: $f" >&2
		exit 1
	fi
done
if ! out=$(LD_LIBRARY_PATH="$U/lib" "$U/bin/ucode" -cmodule,dynlink=g2425g.voice \
		-o "$mods/out.uc" "$here/../files/ims.uc" 2>&1) || \
   printf '%s' "$out" | grep -q 'Syntax error'; then
	printf '%s\n' "$out" >&2
	echo "compile failed: ims.uc (module)" >&2
	exit 1
fi
rm -f "$mods/out.uc"

mkdir -p "$mods/cortex" "$mods/g2425g"
ln -s "$here/../files/ims.uc" "$mods/cortex/ims.uc"
# what voice and IMS share: g2425g-voice's g2425g.voice
ln -s "$root/packages/g2425g-voice/files/voice.uc" "$mods/g2425g/voice.uc"
LD_LIBRARY_PATH="$U/lib" "$U/bin/ucode" -L "$U/lib/ucode" -L "$mods" \
	"$here/test-ims.uc" "$here"

# The identity helper must use the same (tested) token derivation as ims.uc:
# run it with stub uci/digest modules and the FAKE serial 'test'.
tok=$(LD_LIBRARY_PATH="$U/lib" "$U/bin/ucode" -L "$U/lib/ucode" -L "$mods" \
	-L "$here/stubs" "$here/../files/ims-identity.uc" --reveal | sed -n 's/^DEVICE_TOKEN=//p')
if [ "$tok" != '<urn:uuid:098F6BCD-4621-D373-CADE-4E832627B4F6>' ]; then
	echo "NOT OK  identity helper token differs from ims.device_token ($tok)" >&2
	exit 1
fi
echo "identity helper token matches ims.device_token"

# The init script's interval rule must match cortex.ims reprovision_interval()
# (the supervisor sleep and the cortex.ims 'stale' threshold use one value).
init_fn=$(sed -n '/^ims_interval_norm() {/,/^}/p' "$here/../files/g2425g-ims.init")
[ -n "$init_fn" ] || { echo "NOT OK  ims_interval_norm missing from g2425g-ims.init" >&2; exit 1; }
for v in '' 0 1 299 300 301 600 0600 -600 1e4 3600 7200 86400 86401 99999 999999 abc '6 00' 12x; do
	sh_v=$(sh -c "$init_fn
ims_interval_norm \"\$1\"" sh "$v")
	uc_v=$(LD_LIBRARY_PATH="$U/lib" "$U/bin/ucode" -L "$U/lib/ucode" -L "$mods" \
		-e "import { reprovision_interval } from 'cortex.ims'; print(reprovision_interval(ARGV[0]))" -- "$v" 2>&1)
	if [ "$sh_v" != "$uc_v" ]; then
		echo "NOT OK  interval '$v': init=$sh_v cortex.ims=$uc_v" >&2
		exit 1
	fi
done
echo "init interval rule matches cortex.ims reprovision_interval"
