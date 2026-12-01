#!/bin/sh
# boxrun.sh <stage dir> <command...>: upload the staged tree to /tmp/m16b on the box and run
# <command> there; then show that /tmp/m16b is gone and no benchmark process is left.
# BOX_SSH is the ssh command (default: ssh root@192.168.1.1). Run it under the box lock.
ST=$1; shift
SSH=${BOX_SSH:-ssh root@192.168.1.1}
tar -C "$ST" -cf - . | $SSH 'rm -rf /tmp/m16b; mkdir -p /tmp/m16b && tar -C /tmp/m16b -xf -' || exit 1
$SSH "cd /tmp/m16b && $*"
$SSH 'ls -d /tmp/m16b 2>&1; pgrep -af "m16b|180[13][62]|m16bench" | grep -v pgrep; uptime'
