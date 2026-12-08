#!/bin/sh
# Host tests for g2425g-gpon (shell only, no OpenWrt tree needed).
set -e
here=$(cd "$(dirname "$0")" && pwd)
sh "$here/test-scripts.sh"
