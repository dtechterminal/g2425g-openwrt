#!/bin/sh
# tools/release/keygen.sh - make the owner's release signing keys, once.
#
#   tools/release/keygen.sh
#
# Writes one key pair per lib.sh SIG_ALGS algorithm (Ed25519 and the
# post-quantum ML-DSA-65) into lib.sh KEY_DIR (in HOME, or
# $G2425G_RELEASE_KEYS): <stem>.key.pem (private, mode 600) and
# <stem>.pub.pem. The directory is mode 700. Existing keys are never
# replaced: the boxes trust the public halves, so a lost or replaced key
# needs a new firmware first (key rotation: add the new public key to
# luci-cortex at lib.sh FEED_KEYS, sign with both for a while, then drop
# the old one).
#
# The private keys stay on the owner's PC. Never copy them into a
# repository, a CI secret or a chat. Needs OpenSSL 3.5 or later.
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
. "$HERE/lib.sh"

die() { echo "keygen: $*" >&2; exit 1; }
[ $# = 0 ] || die "usage: keygen.sh (no arguments; KEY_DIR is $KEY_DIR)"
need_openssl || die "cannot make ML-DSA keys with this openssl"

umask 077
for a in $SIG_ALGS; do
	s=$(alg_stem "$a")
	for f in "$KEY_DIR/$s.key.pem" "$KEY_DIR/$s.pub.pem"; do
		[ ! -e "$f" ] || die "$f exists: refusing to replace a release key"
	done
done
mkdir -p "$KEY_DIR"
chmod 700 "$KEY_DIR"

w=$(mktemp -d "$KEY_DIR/.keygen.XXXXXX")
trap 'rm -rf -- "$w"' EXIT
for a in $SIG_ALGS; do
	s=$(alg_stem "$a")
	openssl genpkey -algorithm "$(alg_ossl "$a")" -out "$w/$s.key.pem" 2>/dev/null ||
		die "openssl could not make a $a key"
	openssl pkey -in "$w/$s.key.pem" -pubout -out "$w/$s.pub.pem" ||
		die "openssl could not write the $a public key"
	[ "$(key_alg "$w/$s.pub.pem")" = "$a" ] || die "the new $a public key is not a $a key"
done
# ln refuses an existing name, so a key made meanwhile is never replaced
for a in $SIG_ALGS; do
	s=$(alg_stem "$a")
	for f in key pub; do
		ln "$w/$s.$f.pem" "$KEY_DIR/$s.$f.pem" || die "$KEY_DIR/$s.$f.pem appeared meanwhile: not replaced"
		chmod 600 "$KEY_DIR/$s.$f.pem"
	done
done

echo "keygen: release keys in $KEY_DIR"
echo "Public keys for luci-cortex $FEED_KEYS (the boxes trust these):"
for a in $SIG_ALGS; do
	s=$(alg_stem "$a")
	echo "  $KEY_DIR/$s.pub.pem -> $a-$(keyid "$KEY_DIR/$s.pub.pem").pem"
done
echo "Back up the private keys offline; never commit them."
