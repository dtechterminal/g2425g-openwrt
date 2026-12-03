#!/usr/bin/env bash
# ci/test-lint.sh - offline tests for the ci/build.sh drift checks
# (stages lint and base). Each case copies the files the checks read into
# a scratch tree, breaks one thing and expects the lint to fail.
set -euo pipefail

TOP=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT

FILES="ci/build.sh tools/flash/common.h configs/files/sbin/g2425g-deadman
installer/install.sh README.md packages/cortex-update/files/lib/cortex/update.uc
configs/files/usr/share/rpcd/ucode/g2425g-slot.uc configs/files/etc/rc.local
configs/files/etc/init.d/g2425g-bootcount packages/g2425g-voice/files/g2425g-voice.run"

pass=0 fail=0
fresh() {
	rm -rf -- "$tmp/t"
	mkdir -p "$tmp/t"
	(cd "$TOP" && cp --parents $FILES openwrt-patches/*.patch "$tmp/t/")
}
lint() { RELEASE=test "$tmp/t/ci/build.sh" lint >"$tmp/out" 2>&1; }
ok() { pass=$((pass + 1)); echo "ok   $1"; }
bad() { fail=$((fail + 1)); echo "FAIL $1"; sed 's/^/     /' "$tmp/out"; }
expect_pass() { if lint; then ok "$1"; else bad "$1"; fi; }
expect_fail() {
	if lint; then bad "$1 (lint passed)"
	elif grep -q -- "$2" "$tmp/out"; then ok "$1"
	else bad "$1 (wrong error)"; fi
}

fresh; expect_pass "unchanged tree"
[ "$(RELEASE=test "$tmp/t/ci/build.sh" base)" = "$(sed -n 's/^OPENWRT_BASE=//p' "$TOP/ci/build.sh")" ] &&
	ok "base prints OPENWRT_BASE" || { echo "base: wrong output" >"$tmp/out"; bad "base prints OPENWRT_BASE"; }

fresh; sed -i 's/LIMIT=900/LIMIT=1200/' "$tmp/t/configs/files/sbin/g2425g-deadman"
expect_fail "dead-man window changed, text not" '20 minutes'

fresh; sed -i 's/LIMIT=900/LIMIT=930/' "$tmp/t/configs/files/sbin/g2425g-deadman"
expect_fail "dead-man window not whole minutes" 'whole minutes'

fresh; printf '#define UBI_OFF\t\t(7u << 20)\n' >>"$tmp/t/tools/flash/common.h"
expect_pass "UBI_OFF in common.h, same value"

fresh; printf '#define UBI_OFF\t\t(8u << 20)\n' >>"$tmp/t/tools/flash/common.h"
expect_fail "UBI_OFF moved, installer not" 'UBI at 0x800000'

fresh; sed -i '/HDR2_MAX_KERNEL/d' "$tmp/t/tools/flash/common.h"
expect_fail "HDR2_MAX_KERNEL missing" 'no HDR2_MAX_KERNEL'

fresh; sed -i "s/^export const ASSET = '.*';/export const ASSET = 'other.bin';/" \
	"$tmp/t/packages/cortex-update/files/lib/cortex/update.uc"
expect_fail "updater ASSET renamed" "ASSET 'other.bin'"

fresh; sed -i "s/^export const SUMS = '.*';/export const SUMS = 'sha256sums';/" \
	"$tmp/t/packages/cortex-update/files/lib/cortex/update.uc"
expect_fail "updater SUMS renamed" "SUMS 'sha256sums'"

fresh; sed -i 's|/tmp/deadman.state|/tmp/deadman.st|g' "$tmp/t/configs/files/usr/share/rpcd/ucode/g2425g-slot.uc"
expect_fail "contract name drifted in g2425g-slot.uc" 'g2425g-slot.uc does not mention /tmp/deadman.state'

fresh; sed -i 's|/tmp/g2425g-boot-healthy|/tmp/boot-healthy|g' "$tmp/t/packages/g2425g-voice/files/g2425g-voice.run"
expect_fail "contract name drifted in g2425g-voice.run" 'g2425g-voice.run does not mention /tmp/g2425g-boot-healthy'

fresh; sed -i 's|/etc/g2425g-commit-pending|/etc/commit-pending|g' "$tmp/t"/openwrt-patches/*.patch
expect_fail "contract name gone from every patch" 'does not mention /etc/g2425g-commit-pending'

echo "$pass passed, $fail failed"
[ "$fail" = 0 ]
