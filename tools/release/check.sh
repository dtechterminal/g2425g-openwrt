#!/bin/sh
# tools/release/check.sh - before a release is marked latest: its
# signature exists and verifies under the public keys the firmware at that
# tag trusts.
#
#   tools/release/check.sh TAG [--keys DIR]
#
# Downloads the release's checksum file and its signature with gh (names
# and repository from ci/build.sh facts). The trusted keys are luci-cortex's
# FEED_KEYS (lib.sh) at the cortex pin in this checkout's configs/feeds.conf
# (release.yml's promote job checks out TAG), fetched with git, not copied
# into this repository; --keys DIR uses a local directory instead.
# verify.sh does the check, with the host openssl when it has ML-DSA, else
# in lib.sh OPENSSL_IMAGE with docker (GitHub's ubuntu-24.04 runners have
# OpenSSL 3.0). CHECK_FEED_URL and CHECK_FEED_PIN override the feed (tests).
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
TOP=$(cd "$HERE/../.." && pwd)
. "$HERE/lib.sh"

die() { echo "check: $*" >&2; exit 1; }
usage() { echo "usage: check.sh TAG [--keys DIR]" >&2; exit 2; }
tag='' keys=''
while [ $# -gt 0 ]; do
	case $1 in
	--keys) [ $# -ge 2 ] || usage; keys=$2; shift ;;
	-*) usage ;;
	*) [ -z "$tag" ] || usage; tag=$1 ;;
	esac
	shift
done
[ -n "$tag" ] || usage
case $tag in v[0-9]*) ;; *) die "not a release tag: $tag" ;; esac
case $tag in *[!A-Za-z0-9._+-]*) die "bad tag name: $tag" ;; esac

facts=$(RELEASE=$tag bash "$TOP/ci/build.sh" facts) || die "ci/build.sh facts failed"
fact() { printf '%s\n' "$facts" | sed -n "s/^$1=//p"; }
repo=$(fact repo) sums=$(fact sums) sig=$(fact sig)
url=${CHECK_FEED_URL:-$(fact cortex_url)} pin=${CHECK_FEED_PIN:-$(fact cortex_pin)}
[ -n "$repo" ] && [ -n "$sums" ] && [ -n "$sig" ] || die "ci/build.sh facts is incomplete"

w=$(mktemp -d "${TMPDIR:-/tmp}/g2425g-check.XXXXXX")
trap 'rm -rf -- "$w"' EXIT
mkdir "$w/rel" "$w/keys"

names=$(gh release view "$tag" --repo "$repo" --json assets --jq '.assets[].name') ||
	die "gh cannot see release $tag in $repo"
printf '%s\n' "$names" | grep -qxF "$sums" || die "release $tag has no $sums"
printf '%s\n' "$names" | grep -qxF "$sig" ||
	die "release $tag has no $sig: sign it first (tools/release/sign.sh $tag)"
gh release download "$tag" --repo "$repo" --pattern "$sums" --pattern "$sig" --dir "$w/rel" ||
	die "cannot download $sums and $sig of $tag"

if [ -n "$keys" ]; then
	[ -d "$keys" ] || die "no key directory $keys"
	cp "$keys"/*.pem "$w/keys/" 2>/dev/null || true
else
	case $pin in *[!0-9a-f]* | '') die "no cortex pin (configs/feeds.conf)" ;; esac
	[ -n "$url" ] || die "no cortex feed URL (configs/feeds.conf)"
	git init -q "$w/feed"
	git -C "$w/feed" fetch -q --depth 1 "$url" "$pin" || die "cannot fetch luci-cortex $pin from $url"
	git -C "$w/feed" archive FETCH_HEAD "$FEED_KEYS" >"$w/keys.tar" 2>/dev/null ||
		die "luci-cortex $pin has no $FEED_KEYS: the firmware at $tag trusts no release key (bump configs/feeds.conf first)"
	mkdir "$w/tree" && tar -xf "$w/keys.tar" -C "$w/tree"
	cp "$w/tree/$FEED_KEYS"/*.pem "$w/keys/" 2>/dev/null || true
fi
ls "$w/keys"/*.pem >/dev/null 2>&1 || die "no trusted public keys (*.pem) found"
echo "check: trusted keys: $(cd "$w/keys" && ls ./*.pem | sed 's|^\./||' | tr '\n' ' ')"

if need_openssl 2>/dev/null; then
	sh "$HERE/verify.sh" "$w/keys" "$w/rel/$sig" "$w/rel/$sums" || die "$tag: $sig does not verify"
elif command -v docker >/dev/null 2>&1; then
	echo "check: host $(openssl version 2>/dev/null || echo 'openssl: none') has no ML-DSA: checking in $OPENSSL_IMAGE"
	docker run --rm -v "$HERE:/t:ro" -v "$w:/w:ro" -e TMPDIR=/tmp "$OPENSSL_IMAGE" \
		sh -c 'apk add -q --no-cache openssl >/dev/null && sh /t/verify.sh /w/keys "/w/rel/$1" "/w/rel/$2"' \
		sh "$sig" "$sums" || die "$tag: $sig does not verify"
else
	die "need OpenSSL 3.5 or later, or docker, to check ML-DSA"
fi
echo "check: $tag is signed"
