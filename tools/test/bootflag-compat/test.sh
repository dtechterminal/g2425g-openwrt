#!/usr/bin/env bash
# bootflag must behave exactly as it did before issue #67 on every flag
# record that does not hold 0x01000000 in w2/w3 (all G-2425G units known
# before #67). This builds tools/flash/bootflag from BASE (the commit before
# the #67 change) and from the working tree, runs both over a matrix of
# records and every command (dry run and --write) on fake partitions, and
# compares exit code, stdout, stderr, both flag partitions and the saved
# blocks byte for byte (compat.py).
#
# Then the same against BASE72 (the commit before the issue #72 change,
# which only changed bootflag on the 41.5 MiB-slot layout), with
# 0x01000000 in the matrix too: on the 15-partition layout every record
# must behave exactly as before.
#
#   tools/test/bootflag-compat/test.sh [--full]   BASE defaults to f1948c1
#   BOOTFLAG_BASE=<commit> BOOTFLAG_BASE72=<commit> tools/test/bootflag-compat/test.sh
#
# Each comparison is skipped when its base is not in the local clone (CI
# checks out one commit).
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
TOP=$(cd "$HERE/../../.." && pwd)
BASE=${BOOTFLAG_BASE:-f1948c1}
BASE72=${BOOTFLAG_BASE72:-080f419}
CC=${CC:-cc}

T=$(mktemp -d "${TMPDIR:-/tmp}/g2425g-bfcompat.XXXXXX")
trap 'rm -rf "$T"' EXIT

rc=0
compare() {	# compare BASE [compat.py options]
	local base=$1 v f
	shift
	if ! git -C "$TOP" cat-file -e "$base:tools/flash/bootflag.c" 2>/dev/null; then
		echo "SKIP bootflag-compat: $base is not in this clone"
		return 0
	fi
	rm -rf "$T/old" "$T/new" "$T/dev"
	mkdir -p "$T/old" "$T/new"
	for f in bootflag.c common.c common.h; do
		git -C "$TOP" show "$base:tools/flash/$f" > "$T/old/$f" || return 1
		cp "$TOP/tools/flash/$f" "$T/new/$f"
	done
	for v in old new; do
		$CC -std=gnu11 -O2 -D_FILE_OFFSET_BITS=64 -o "$T/$v/bootflag" \
			"$T/$v/bootflag.c" "$T/$v/common.c" || { echo "build ($v) failed"; return 1; }
	done
	python3 -I "$TOP/tools/flash/mkfixture.py" devset "$T/dev" || { echo "fixture failed"; return 1; }
	python3 -I "$HERE/compat.py" "$T/old/bootflag" "$T/new/bootflag" "$T/dev" "$T" "$@"
}
echo "=== bootflag $BASE vs working tree (records without 0x01000000)"
compare "$BASE" "$@" || rc=1
echo "=== bootflag $BASE72 vs working tree (with 0x01000000)"
compare "$BASE72" --with-be "$@" || rc=1
exit $rc
