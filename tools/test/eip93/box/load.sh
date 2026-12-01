#!/bin/sh
# load the EIP-93 test stack (everything from /tmp/eip93, nothing persistent)
cd /tmp/eip93
for m in libdes des_generic libmd5 md5 sha1 sha256 authenc cbc; do
	grep -q "^$m " /proc/modules || insmod ./$m.ko || echo "insmod $m failed"
done
if ! grep -q "^eip93bind " /proc/modules; then
	echo "crypto-step: insmod eip93bind (create 1fb70000.crypto)" > /dev/kmsg
	insmod ./eip93bind.ko || exit 1
fi
echo "crypto-step: insmod crypto-hw-eip93 ${1:-}" > /dev/kmsg
insmod ./crypto-hw-eip93.ko || exit 1
sleep 1
dmesg | tail -5
grep -c eip93 /proc/crypto
