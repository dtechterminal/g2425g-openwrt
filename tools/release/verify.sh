#!/bin/sh
# tools/release/verify.sh - check a release signature (format v1, see
# lib.sh) on a PC, the way the box's cortex-sigverify does.
#
#   tools/release/verify.sh KEYDIR SIGFILE FILE
#
# KEYDIR holds the trusted public keys (PEM SubjectPublicKeyInfo, *.pem);
# a key's algorithm comes from its type and its key id from its DER. Key
# files of other types, or that do not load, are skipped.
# Exit 0: valid. 1: invalid. 2: usage, a file that cannot be read, or an
# openssl without ML-DSA. Anything but 0 says why on stderr.
# sign.sh runs it before an upload, check.sh before a release is promoted.
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
. "$HERE/lib.sh"

die() { echo "verify: $*" >&2; exit "${rc:-1}"; }
[ $# = 3 ] || { rc=2; die "usage: verify.sh KEYDIR SIGFILE FILE"; }
kd=$1 sig=$2 data=$3
rc=2
[ -d "$kd" ] || die "no key directory $kd"
[ -f "$sig" ] && [ -r "$sig" ] || die "cannot read $sig"
[ -f "$data" ] && [ -r "$data" ] || die "$data is not a readable regular file"
need_openssl || die "cannot check ML-DSA here"
rc=1

w=$(mktemp -d "${TMPDIR:-/tmp}/g2425g-verify.XXXXXX") || { rc=2; die "mktemp failed"; }
trap 'rm -rf -- "$w"' EXIT

[ "$(wc -c <"$sig")" -le "$SIG_MAX" ] || die "$sig is too large (over $SIG_MAX bytes)"
[ "$(wc -c <"$data")" -le "$DATA_MAX" ] || die "$data is too large (over $DATA_MAX bytes)"
cr=$(printf '\r')
! LC_ALL=C grep -q "$cr" "$sig" || die "$sig does not have LF line ends"
# every byte LF or printable ASCII (tr, not grep: grep takes NUL for a
# line break and would let it through, which the box refuses). tr writes
# to a file so that a missing or failing tr refuses, never passes
LC_ALL=C tr -d '\n -~' <"$sig" >"$w/nonascii" || { rc=2; die "tr failed: cannot check $sig"; }
[ ! -s "$w/nonascii" ] || die "$sig is not printable ASCII text"
[ "$(head -n 1 "$sig")" = "$SIG_HEADER" ] || die "the first line is not \"$SIG_HEADER\""

# the trusted keys: "alg keyid file" lines
: >"$w/keys"
for k in "$kd"/*.pem; do
	[ -f "$k" ] || continue
	a=$(key_alg "$k")
	[ -n "$a" ] || continue
	echo "$a $(keyid "$k") $k" >>"$w/keys"
done

: >"$w/ok"
no=1
tail -n +2 "$sig" >"$w/lines"
while IFS= read -r line || [ -n "$line" ]; do
	no=$((no + 1))
	[ -n "$line" ] || continue
	alg=${line%% *}
	case " $SIG_ALGS " in *" $alg "*) ;; *) continue ;; esac	# another algorithm
	n=$(alg_b64len "$alg")
	printf '%s\n' "$line" | grep -Eqx -- "$alg [0-9a-f]{16} [A-Za-z0-9+/]+={0,2}" ||
		die "line $no: malformed $alg line"
	rest=${line#* }
	id=${rest%% *}
	b64=${rest#* }
	[ ${#b64} = "$n" ] || die "line $no: a $alg signature is $n base64 characters, not ${#b64}"
	printf '%s' "$b64" | openssl base64 -d -A >"$w/sig.bin" 2>/dev/null
	[ "$(wc -c <"$w/sig.bin")" = "$(alg_siglen "$alg")" ] ||
		die "line $no: the signature is not base64 of $(alg_siglen "$alg") bytes"
	while read -r ka kid kf; do
		[ "$kid" = "$id" ] || continue
		[ "$ka" = "$alg" ] || die "line $no: key $kid is a $ka key, not $alg"
		openssl pkeyutl -verify -rawin -pubin -inkey "$kf" -in "$data" -sigfile "$w/sig.bin" >/dev/null 2>&1 ||
			die "line $no: the $alg signature of key $kid does not verify"
		echo "$alg" >>"$w/ok"
	done <"$w/keys"
done <"$w/lines"

for a in $SIG_ALGS; do
	grep -qx -- "$a" "$w/ok" || die "no $a signature by a trusted key verifies"
done
# shellcheck disable=SC2046
echo "verify: $sig is a valid signature of $data ($(echo $(sort -u "$w/ok")))"
