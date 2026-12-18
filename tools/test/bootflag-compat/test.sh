#!/usr/bin/env bash
# bootflag must behave exactly as it did before issue #67 on every flag
# record that does not hold 0x01000000 in w2/w3 (all G-2425G units known
# before #67). This builds tools/flash/bootflag from BASE (the commit before
# the #67 change) and from the working tree, runs both over a matrix of
# records and every command (dry run and --write) on fake partitions, and
# compares exit code, stdout, stderr, both flag partitions and the saved
# blocks byte for byte (compat.py).
#
#   tools/test/bootflag-compat/test.sh [--full]   BASE defaults to f1948c1
#   BOOTFLAG_BASE=<commit> tools/test/bootflag-compat/test.sh
#
# Skipped when BASE is not in the local clone (CI checks out one commit).
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
TOP=$(cd "$HERE/../../.." && pwd)
BASE=${BOOTFLAG_BASE:-f1948c1}
CC=${CC:-cc}

if ! git -C "$TOP" cat-file -e "$BASE:tools/flash/bootflag.c" 2>/dev/null; then
	echo "SKIP bootflag-compat: $BASE is not in this clone"
	exit 0
fi
T=$(mktemp -d "${TMPDIR:-/tmp}/g2425g-bfcompat.XXXXXX")
trap 'rm -rf "$T"' EXIT

mkdir -p "$T/old" "$T/new"
for f in bootflag.c common.c common.h; do
	git -C "$TOP" show "$BASE:tools/flash/$f" > "$T/old/$f" || exit 1
	cp "$TOP/tools/flash/$f" "$T/new/$f"
done
for v in old new; do
	$CC -std=gnu11 -O2 -D_FILE_OFFSET_BITS=64 -o "$T/$v/bootflag" \
		"$T/$v/bootflag.c" "$T/$v/common.c" || { echo "build ($v) failed"; exit 1; }
done
python3 -I "$TOP/tools/flash/mkfixture.py" devset "$T/dev" || { echo "fixture failed"; exit 1; }
echo "=== bootflag $BASE vs working tree (records without 0x01000000)"
python3 -I "$HERE/compat.py" "$T/old/bootflag" "$T/new/bootflag" "$T/dev" "$T" "$@"
