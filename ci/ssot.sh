#!/bin/sh
# ci/ssot.sh - single source of truth guard for the firmware tree.
# Each rule in ci/ssot.d/<topic>.tsv is a pattern that marks a copy of a
# fact that has one home; a hit anywhere else fails. ci/ssot.d/<topic>.plant
# holds planted copies (one per line) that the rules must catch.
# ci/ssot.d/<topic>.sh are equality checks (see below).
#
# <topic>.tsv: <pattern (ERE)> TAB <where the fact lives> [TAB <the one file
# allowed to hold it, a path suffix; several separated by |>]
# Lines starting with # are comments.
set -e
TOP=$(cd "$(dirname "$0")/.." && pwd)
D=$TOP/ci/ssot.d
TAB=$(printf '\t')
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT

: >"$tmp/rules"
for f in "$D"/*.tsv; do [ -f "$f" ] && cat "$f" >>"$tmp/rules"; done

# check DIR...: every rule over the shipped sources in DIR (not tests)
check() {
	local bad=0 pat why own rc o
	while IFS="$TAB" read -r pat why own; do
		case $pat in ''|'#'*) continue ;; esac
		rc=0
		grep -rnE -I --exclude-dir=tests --exclude-dir=test --exclude-dir=.git -e "$pat" "$@" >"$tmp/hits" || rc=$?
		if [ -n "$own" ] && [ "$rc" = 0 ]; then
			cp "$tmp/hits" "$tmp/left"
			# shellcheck disable=SC2086
			for o in $(echo "$own" | tr '|' ' '); do
				grep -vF -- "$o:" "$tmp/left" >"$tmp/next" || true
				mv "$tmp/next" "$tmp/left"
			done
			[ -s "$tmp/left" ] || rc=1
			mv "$tmp/left" "$tmp/hits"
		fi
		case $rc in
		0) echo "copy of a single-source fact ($why):"; sed 's/^/    /' "$tmp/hits"; bad=1 ;;
		1) ;;
		*) echo "grep failed on rule: $pat"; bad=1 ;;
		esac
	done <"$tmp/rules"
	return $bad
}

pass=0 fail=0
cd "$TOP"
# what ships: package sources and files, the image overlay, installer, tools
ship=$(ls -d packages/*/files packages/*/src packages/*/Makefile configs/files installer tools 2>/dev/null)
# shellcheck disable=SC2086
if check $ship >"$tmp/out"; then pass=$((pass + 1)); echo "ok   no copies in the shipped tree"
else fail=$((fail + 1)); echo "FAIL the shipped tree has copies"; cat "$tmp/out"; fi

# ci/ssot.d/<topic>.sh: equality checks for facts that must stay literal
# in several files (patches, device tree, preinit shell). Each runs from
# the top of the tree and exits non-zero, saying what differs, on drift.
for f in "$D"/*.sh; do
	[ -f "$f" ] || continue
	if sh "$f" >"$tmp/out" 2>&1; then pass=$((pass + 1)); echo "ok   check $(basename "$f")"
	else fail=$((fail + 1)); echo "FAIL check $(basename "$f")"; sed 's/^/    /' "$tmp/out"; fi
done

n=0
for f in "$D"/*.plant; do
	[ -f "$f" ] || continue
	while IFS= read -r line; do
		[ -n "$line" ] || continue
		n=$((n + 1))
		rm -rf "$tmp/plant" && mkdir -p "$tmp/plant"
		printf '%s\n' "$line" >"$tmp/plant/x"
		if check "$tmp/plant" >/dev/null; then fail=$((fail + 1)); echo "FAIL self-test $n ($(basename "$f")) not caught: $line"
		else pass=$((pass + 1)); echo "ok   self-test $n caught ($(basename "$f"))"; fi
	done <"$f"
done

echo "$pass passed, $fail failed"
[ "$fail" = 0 ]
