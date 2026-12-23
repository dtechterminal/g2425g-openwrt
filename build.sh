#!/bin/bash
# Build this router's firmware on a PC, from the parent commit in parent.lock.
#
#   ./build.sh [stages of the parent's ci/build.sh]
#
#   PARENT_DIR   the parent checkout (default ./parent, cloned when missing).
#                One you name yourself is used as it is, at any commit
#   PARENT_URL   where to clone it from
#   OPENWRT_DIR  the OpenWrt tree (default ./openwrt)
#   DIST         where the images go (default ./dist)
set -euo pipefail
cd "$(dirname "$0")"
TOP=$PWD
pin=$(grep -Eo '^[0-9a-f]{40}$' parent.lock)
if [ -z "${PARENT_DIR:-}" ]; then
	PARENT_DIR=$TOP/parent
	[ -d "$PARENT_DIR/.git" ] || git clone "${PARENT_URL:-https://github.com/dtechterminal/DTTOS-wrt-main.git}" "$PARENT_DIR"
	git -C "$PARENT_DIR" cat-file -e "$pin^{commit}" 2>/dev/null || git -C "$PARENT_DIR" fetch origin
	git -C "$PARENT_DIR" checkout -q --detach "$pin"
elif [ "$(git -C "$PARENT_DIR" rev-parse HEAD)" != "$pin" ]; then
	echo "note: $PARENT_DIR is not at parent.lock ($pin)" >&2
fi
export DEVICE_DIR=$TOP/device OPENWRT_DIR=${OPENWRT_DIR:-$TOP/openwrt} DIST=${DIST:-$TOP/dist}
exec "$PARENT_DIR/ci/build.sh" "$@"
