#!/bin/sh
# ci/ssot.d/hw-wifi.sh: the "wifi-cal" block (issue #28) has its one home in
# configs/files/lib/g2425g/wifi-cal.sh. The device tree (openwrt-patches
# 0052) has to write the partition and the EEPROM cells out, and the flash
# tools decide where the kernel ends; all of them must agree with it.
# Runs from the top of the tree; plain sh/sed.
set -e
LIB=configs/files/lib/g2425g/wifi-cal.sh
P0002=$(ls openwrt-patches/0002-*.patch)
P0052=$(ls openwrt-patches/0052-*.patch)
COMMON=tools/flash/common.h
KW=tools/flash/kernelwrite.c
bad=0

same() {
	if [ "$2" = "$3" ]; then :; else echo "$1: '$2', want '$3'"; bad=1; fi
}

# NAME's value in wifi-cal.sh, as the shell sees it
val() {
	# shellcheck disable=SC2016
	sh -c '. "$1"; eval "printf %s \"\$$2\""' _ "$LIB" "$1"
}
# a "#define NAME 0x..u" of common.h, as a number
def() {
	v=$(sed -n "s/^#define $1 *\(0x[0-9a-fA-F]*\)u*.*$/\1/p" "$COMMON")
	echo $((v))
}

part=$(val WIFICAL_PART)
slot_off=$(($(val WIFICAL_SLOT_OFF)))
size=$(($(val WIFICAL_SIZE)))

# the partition: in image1, at the last erase block below the UBI
same "common.h UBI_OFF - ERASE_BLK = WIFICAL_SLOT_OFF" \
	$(($(def UBI_OFF) - $(def ERASE_BLK))) "$slot_off"
same "common.h ERASE_BLK = WIFICAL_SIZE" "$(def ERASE_BLK)" "$size"
grep -q 'if (total > UBI_OFF - ERASE_BLK) {' "$KW" ||
	{ echo "kernelwrite.c no longer refuses a kernel that reaches $part"; bad=1; }
img1=$(sed -n '/^+[[:space:]]*label = "image1";$/{n;s/^+[[:space:]]*reg = <\(0x[0-9a-f]*\) .*$/\1/p}' "$P0002")
reg=$(sed -n "/^+[[:space:]]*label = \"$part\";\$/{n;s/^+[[:space:]]*reg = <\\(0x[0-9a-f]*\\) \\(0x[0-9a-f]*\\)>;\$/\\1 \\2/p}" "$P0052")
same "patch 0052 $part offset = image1 (patch 0002) + WIFICAL_SLOT_OFF" \
	"$(( ${reg%% *} ))" "$(( img1 + slot_off ))"
same "patch 0052 $part size = WIFICAL_SIZE" "$(( ${reg#* } ))" "$size"

# the cells: one per radio, as WIFICAL_ITEMS lays them out
cells=$(sed -n '/^+[[:space:]]*eeprom_wifical_[0-9a-f]*: eeprom@[0-9a-f]* {$/{n;s/^+[[:space:]]*reg = <\(0x[0-9a-f]*\) \(0x[0-9a-f]*\)>;$/\1 \2/p}' "$P0052")
want=$(val WIFICAL_ITEMS | awk 'NF { print $2, $3 }')
same "patch 0052 EEPROM cells = WIFICAL_ITEMS" "$(echo $cells)" "$(echo $want)"
# both radios point at them, 2.4 GHz first (slot0, then slot1)
refs=$(sed -n 's/^+[[:space:]]*nvmem-cells = <&macaddr_ri [0-9]*>, <&eeprom_wifical_\([0-9a-f]*\)>;$/0x\1/p' "$P0052")
same "patch 0052 radio cells = WIFICAL_ITEMS offsets" "$(echo $refs)" \
	"$(val WIFICAL_ITEMS | awk 'NF { print $2 }' | tr '\n' ' ' | sed 's/ $//')"

[ "$bad" = 0 ] && echo "hw-wifi: wifi-cal agrees with the device tree and the flash tools"
exit $bad
