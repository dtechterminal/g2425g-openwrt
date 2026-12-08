#!/bin/sh
# ci/ssot.sh - single source of truth guard for the firmware tree.
# Each rule in ci/ssot.d/<topic>.tsv is a pattern that marks a copy of a
# fact that has one home; a hit anywhere else fails. ci/ssot.d/<topic>.plant
# holds planted copies (one per line) that the rules must catch.
# ci/ssot.d/<topic>.sh are equality checks (see below).
#
# <topic>.tsv, one rule per line, TAB-separated (the same columns as the
# web UI's tests/ssot in luci-cortex):
#   1 pattern (ERE) that marks a copy
#   2 where the fact lives (shown on a hit)
#   3 the files allowed to hold it: path suffixes separated by | or ,
#     (optional)
#   4 scope (optional): path globs relative to the top, separated by , :
#     only those files are scanned (a topic scopes its rules to its own
#     files); empty = the whole shipped tree
#   5 a sample copy (optional): the self-test plants it at a path in the
#     scope (not an owner) and expects this rule to catch it
# Lines starting with # are comments. TAB is whitespace to read, so an
# empty column followed by a filled one is written as - .
set -e
TOP=$(cd "$(dirname "$0")/.." && pwd)
D=$TOP/ci/ssot.d
TAB=$(printf '\t')
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT

: >"$tmp/rules"
for f in "$D"/*.tsv; do [ -f "$f" ] && cat "$f" >>"$tmp/rules"; done

# in_scope PATH GLOBS: the path matches one of the comma-separated globs
in_scope() {
	local g r=1 IFS=,

	set -f
	for g in $2; do
		# shellcheck disable=SC2254
		case $1 in $g) r=0; break ;; esac
	done
	set +f

	return $r
}

# files BASE: the files under BASE, relative to it, not tests (a git
# checkout: what git lists, so the ignored openwrt/ build tree and
# backups/ are never walked)
files() {
	if [ "$(git -C "$1" rev-parse --show-toplevel 2>/dev/null)" = "$(cd "$1" && pwd -P)" ]; then
		git -C "$1" ls-files -co --exclude-standard
	else
		(cd "$1" && find . -name .git -prune -o -type f -print | sed 's|^\./||')
	fi | grep -vE '(^|/)tests?/' | sort
}

# check DIR...: every rule of $rules over the shipped sources in DIR (not
# tests); a scoped rule looks at the files under $base its scope names
check() {
	local bad=0 pat why own scope sample rc o f
	while IFS="$TAB" read -r pat why own scope sample; do
		case $pat in ''|'#'*) continue ;; esac
		[ "$own" != - ] || own=
		[ "$scope" != - ] || scope=
		rc=0
		printf '' | grep -E -e "$pat" >/dev/null 2>&1 || rc=$?
		if [ "$rc" -gt 1 ]; then echo "grep failed on rule: $pat"; bad=1; continue; fi
		rc=0
		if [ -n "$scope" ] && [ -z "$noscope" ]; then
			: >"$tmp/hits"
			files "$base" | while IFS= read -r f; do
				in_scope "$f" "$scope" && [ -f "$base/$f" ] && grep -nHE -I -e "$pat" "$base/$f" >>"$tmp/hits"
			done
			[ -s "$tmp/hits" ] || rc=1
		else
			grep -rnE -I --exclude-dir=tests --exclude-dir=test --exclude-dir=.git -e "$pat" "$@" >"$tmp/hits" || rc=$?
		fi
		if [ -n "$own" ] && [ "$rc" = 0 ]; then
			cp "$tmp/hits" "$tmp/left"
			# shellcheck disable=SC2086
			for o in $(echo "$own" | tr '|,' '  '); do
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
	done <"$rules"
	return $bad
}

pass=0 fail=0
cd "$TOP"
rules=$tmp/rules base=. noscope=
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

# <topic>.plant: one planted copy per line, scanned by every rule whatever
# its scope
n=0 noscope=1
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

noscope=

# column 5: each rule's sample, planted at a path in its scope (not an
# owner), is caught by that rule; plus the self-test's own rule, so the
# guard is known to bite with no topic rules at all
cp "$tmp/rules" "$tmp/all-rules"
printf 'ssot-selftest-[0-9]+\tthe self-test\t-\tpackages/*/files/*\tssot-selftest-42\n' >>"$tmp/all-rules"
rules=$tmp/one base=$tmp/plant
while IFS= read -r line; do
	case $line in ''|'#'*) continue ;; esac
	printf '%s\n' "$line" >"$tmp/one"
	IFS="$TAB" read -r pat why own scope sample <"$tmp/one"
	[ "$own" != - ] || own=
	[ "$scope" != - ] || scope=
	[ -n "$sample" ] || continue
	path=packages/x/files/x
	if [ -n "$scope" ]; then
		path=
		set -f
		for g in $(printf '%s' "$scope" | tr ',' ' '); do
			p=$(printf '%s' "$g" | sed 's/\*\*/x/g; s/\*/x/g; s/\?/x/g; s/\[[^]]*\]/x/g')
			hit=
			for o in $(printf '%s' "$own" | tr '|,' '  '); do case $p in *"$o") hit=1 ;; esac; done
			[ -n "$hit" ] || { path=$p; break; }
		done
		set +f
	fi
	n=$((n + 1))
	[ -n "$path" ] || { fail=$((fail + 1)); echo "FAIL self-test $n: no path in the scope of: $pat"; continue; }
	rm -rf "$tmp/plant" && mkdir -p "$tmp/plant/$(dirname "$path")"
	printf '%s\n' "$sample" >"$tmp/plant/$path"
	if check "$tmp/plant" >/dev/null; then fail=$((fail + 1)); echo "FAIL self-test $n (sample at $path) not caught: $sample"
	else pass=$((pass + 1)); echo "ok   self-test $n caught (sample at $path)"; fi
done <"$tmp/all-rules"

echo "$pass passed, $fail failed"
[ "$fail" = 0 ]
