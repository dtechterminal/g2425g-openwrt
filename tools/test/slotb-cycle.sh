#!/bin/sh
# One slot-B test cycle: compose the image with the stock bootram, write it
# to image1 (slot B), arm the one-shot flag, start the monitor, reboot.
# Every failure path returns to stock on its own (one-shot flag + watchdog).
#
# usage: tools/test/slotb-cycle.sh <test-name> [--boot-only]
#   --boot-only: do not write slot B, only arm the one-shot flag and boot
#                what is already there (e.g. to test that the overlay
#                persists across boots)
# env:   PY (python with paramiko<4), NOKIA_USER, NOKIA_PASS
set -eu
name=$1
boot_only=${2:-}
cd "$(dirname "$0")/../.."
PY=${PY:-python3}
N="$PY -I tools/test/nokia.py"
log=logs/$name
mkdir -p "$log"

if [ "$boot_only" = --boot-only ]; then
	echo "boot-only: slot B is not rewritten"
	$N run 'rm -rf /tmp/owrt; mkdir -p /tmp/owrt'
	$N put tools/flash/build/mipsel/bootflag /tmp/owrt/bootflag >/dev/null
	$N run "cd /tmp/owrt && chmod 755 bootflag &&
	mkdir -p save && ./bootflag oneshot-slot1 --write --save-dir /tmp/owrt/save > bf.log 2>&1 &&
	grep -q DONE bf.log && echo ARMED" | tee "$log/arm.txt"
else
	python3 -I tools/compose-slot.py openwrt/bin/targets/econet/en7528/openwrt-econet-en7528-nokia_g-2425g-squashfs-factory.bin backups/mtd-2026-12-01/mtd2_linux.bin images/g2425g-slotb-test-bootram.trx
	K=openwrt/build_dir/target-mipsel_24kc_musl/linux-econet_en7528
	if [ -f $K/linux-6.18.64/System.map ]; then
		cp $K/linux-6.18.64/System.map "$log/System.map"
	else
		openwrt/staging_dir/toolchain-mipsel_24kc_gcc-15.3.0_musl/bin/mipsel-openwrt-linux-nm -n $K/vmlinux.debug |
			grep -v -E ' [aNUw] ' > "$log/System.map"
	fi
	sha=$(sha256sum images/g2425g-slotb-test-bootram.trx | cut -d' ' -f1)
	echo "image sha256 $sha"

	$N run 'rm -rf /tmp/owrt; mkdir -p /tmp/owrt'
	for f in tools/flash/build/mipsel/slotwrite tools/flash/build/mipsel/bootflag images/g2425g-slotb-test-bootram.trx; do
		$N put "$f" "/tmp/owrt/$(basename "$f")" >/dev/null
	done
	$N run "cd /tmp/owrt && chmod 755 slotwrite bootflag &&
		[ \"\$(sha256sum g2425g-slotb-test-bootram.trx | cut -d' ' -f1)\" = $sha ] &&
		./slotwrite /dev/mtd4 image1 g2425g-slotb-test-bootram.trx --ubi-at 0x700000 --write > sw.log 2>&1 &&
		grep -q 'VERIFY OK' sw.log && grep -q 're-locked' sw.log &&
		mkdir -p save && ./bootflag oneshot-slot1 --write --save-dir /tmp/owrt/save > bf.log 2>&1 &&
		grep -q DONE bf.log && echo ARMED" | tee "$log/arm.txt"
fi
grep -q ARMED "$log/arm.txt" || { echo "not armed, not rebooting"; exit 1; }

setsid python3 -I tools/test/slotb-monitor.py "$log" --max 3600 --hold 1500 > "$log/monitor.out" 2>&1 &
echo $! > "$log/monitor.pid"
sleep 2
$N run 'sync; (sleep 2; reboot) >/dev/null 2>&1 & echo reboot-scheduled'
