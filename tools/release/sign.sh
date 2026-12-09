#!/bin/sh
# tools/release/sign.sh - sign a release's checksum file on the owner's PC
# and upload the signature next to it.
#
#   tools/release/sign.sh TAG [--dry-run] [--clobber]
#
# CI publishes a tag as a pre-release (release.yml). This downloads the
# release's checksum file with gh (repository and asset names from
# ci/build.sh facts), checks that it lists the sysupgrade image, signs its
# exact bytes with every lib.sh SIG_ALGS private key in KEY_DIR (format v1,
# lib.sh), checks the result with verify.sh, uploads it (gh release
# upload) and checks the uploaded copy again. Then promote the release:
#   gh workflow run release.yml -f promote=TAG
# whose promote job checks the signature against the keys the firmware at
# TAG trusts (check.sh) before it marks the release latest.
#
#   --dry-run  sign and check, print the signature, upload nothing
#   --clobber  replace a signature the release already has
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
TOP=$(cd "$HERE/../.." && pwd)
. "$HERE/lib.sh"

die() { echo "sign: $*" >&2; exit 1; }
usage() { echo "usage: sign.sh TAG [--dry-run] [--clobber]" >&2; exit 2; }
tag='' dry='' clobber=''
for a in "$@"; do
	case $a in
	--dry-run) dry=1 ;;
	--clobber) clobber=1 ;;
	-*) usage ;;
	*) [ -z "$tag" ] || usage; tag=$a ;;
	esac
done
[ -n "$tag" ] || usage
case $tag in v[0-9]*) ;; *) die "not a release tag: $tag" ;; esac
case $tag in *[!A-Za-z0-9._+-]*) die "bad tag name: $tag" ;; esac
need_openssl || die "cannot sign with ML-DSA here"
command -v gh >/dev/null 2>&1 || die "no gh (GitHub CLI) on PATH"

facts=$(RELEASE=$tag bash "$TOP/ci/build.sh" facts) || die "ci/build.sh facts failed"
fact() { printf '%s\n' "$facts" | sed -n "s/^$1=//p"; }
repo=$(fact repo) sums=$(fact sums) sig=$(fact sig) sup=$(fact sysupgrade)
[ -n "$repo" ] && [ -n "$sums" ] && [ -n "$sig" ] && [ -n "$sup" ] || die "ci/build.sh facts is incomplete"

# the key pairs: each private key must belong to its public key
for a in $SIG_ALGS; do
	s=$(alg_stem "$a")
	k=$KEY_DIR/$s.key.pem p=$KEY_DIR/$s.pub.pem
	[ -r "$k" ] && [ -r "$p" ] || die "no $a key pair in $KEY_DIR (tools/release/keygen.sh makes one)"
	[ "$(key_alg "$p")" = "$a" ] || die "$p is not a $a public key"
	[ -n "$(pub_pem "$p")" ] && [ "$(pub_pem "$k")" = "$(pub_pem "$p")" ] || die "$k does not belong to $p"
done

w=$(mktemp -d "${TMPDIR:-/tmp}/g2425g-sign.XXXXXX")
trap 'rm -rf -- "$w"' EXIT
mkdir "$w/dl" "$w/out" "$w/pub" "$w/back"

# the release: a pre-release with the checksum file and no signature yet
info=$(gh release view "$tag" --repo "$repo" --json isPrerelease,assets \
	--jq '"prerelease=\(.isPrerelease)", (.assets[].name)') || die "gh cannot see release $tag in $repo"
printf '%s\n' "$info" | grep -qxF "$sums" || die "release $tag has no $sums"
if printf '%s\n' "$info" | grep -qxF "$sig" && [ -z "$clobber" ] && [ -z "$dry" ]; then
	die "release $tag already has $sig (--clobber replaces it)"
fi
printf '%s\n' "$info" | grep -qx 'prerelease=true' ||
	echo "sign: note: $tag is not a pre-release: boxes may already be offered it unsigned" >&2

gh release download "$tag" --repo "$repo" --pattern "$sums" --dir "$w/dl" || die "cannot download $sums of $tag"
f=$w/dl/$sums
[ -s "$f" ] || die "$sums of $tag is empty"
[ "$(wc -c <"$f")" -le "$DATA_MAX" ] || die "$sums of $tag is over $DATA_MAX bytes"
bad=$(LC_ALL=C grep -Evnx '[0-9a-f]{64}  [A-Za-z0-9._+-]+' "$f" | head -n 3) || true
[ -z "$bad" ] || die "$sums of $tag has lines that are not '<sha256>  <name>': $bad"
cut -c67- "$f" | grep -qxF "$sup" || die "$sums of $tag does not list $sup"

{
	echo "$SIG_HEADER"
	for a in $SIG_ALGS; do
		s=$(alg_stem "$a")
		id=$(keyid "$KEY_DIR/$s.pub.pem")
		openssl pkeyutl -sign -rawin -inkey "$KEY_DIR/$s.key.pem" -in "$f" -out "$w/$s.bin" ||
			die "openssl could not sign with the $a key"
		printf '%s %s %s\n' "$a" "$id" "$(openssl base64 -A -in "$w/$s.bin")"
		cp "$KEY_DIR/$s.pub.pem" "$w/pub/$a-$id.pem"
	done
} >"$w/out/$sig"
rm -f "$w"/*.bin
sh "$HERE/verify.sh" "$w/pub" "$w/out/$sig" "$f" >&2 || die "the new signature does not verify: not uploaded"

if [ -n "$dry" ]; then
	echo "sign: dry run: $sig for $tag not uploaded" >&2
	cat "$w/out/$sig"
	exit 0
fi

gh release upload "$tag" "$w/out/$sig" --repo "$repo" ${clobber:+--clobber} || die "upload failed"
# what the boxes will download: the release's own copies
gh release download "$tag" --repo "$repo" --pattern "$sums" --pattern "$sig" --dir "$w/back" ||
	die "cannot download $sig back from $tag"
cmp -s "$w/out/$sig" "$w/back/$sig" || die "the uploaded $sig differs from the one signed here"
sh "$HERE/verify.sh" "$w/pub" "$w/back/$sig" "$w/back/$sums" >&2 || die "the uploaded $sig does not verify"
echo "sign: $tag signed ($SIG_ALGS). Promote it with:"
echo "  gh workflow run release.yml --repo $repo -f promote=$tag"
