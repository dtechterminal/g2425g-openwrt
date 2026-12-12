#!/bin/sh
# Host test for configs/files/etc/uci-defaults/94-g2425g-country: the one
# country of the SSOT (cortex.setup.country, read through voice-paths.sh's
# COUNTRY_UCI) is applied, upper-cased, to every radio's wireless.*.country;
# an unset or malformed country is a no-op; a second run commits nothing.
# Runs against a fake "uci" over a flat file, never a router.
#   tools/test/country-apply/test.sh
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
TOP=$(cd "$HERE/../../.." && pwd)
S=$TOP/configs/files/etc/uci-defaults/94-g2425g-country
T=$(mktemp -d "${TMPDIR:-/tmp}/g2425g-country.XXXXXX")
trap 'rm -rf "$T"' EXIT

# a voice-paths.sh stub exporting only COUNTRY_UCI (the real one is checked
# against voice.uc by ci/ssot.d/voice.sh and the package test)
mkdir -p "$T/share"
echo 'COUNTRY_UCI=cortex.setup.country' >"$T/share/paths.sh"

# a minimal "uci" over $DB (lines key=value); commits bump $COMMITS
DB=$T/uci.db
COMMITS=$T/commits
mkdir -p "$T/bin"
cat >"$T/bin/uci" <<EOF
#!/bin/sh
DB='$DB'; COMMITS='$COMMITS'
while [ "\$1" = -q ]; do shift; done
cmd=\$1; shift
case \$cmd in
get) v=\$(sed -n "s|^\$1=||p" "\$DB" 2>/dev/null); [ -n "\$v" ] && { printf '%s\n' "\$v"; exit 0; }; exit 1 ;;
show) grep "^\$1\." "\$DB" 2>/dev/null; exit 0 ;;
set) k=\${1%%=*}; v=\${1#*=}; sed -i "\|^\$k=|d" "\$DB"; printf '%s=%s\n' "\$k" "\$v" >>"\$DB"; exit 0 ;;
commit) echo "\$1" >>"\$COMMITS"; exit 0 ;;
esac
exit 0
EOF
chmod +x "$T/bin/uci"

# the uci-default, patched only to source our paths.sh stub and find our uci
run() {
	: >"$COMMITS"
	sed "s|/usr/share/g2425g-voice/paths.sh|$T/share/paths.sh|" "$S" |
		PATH="$T/bin:$PATH" sh
}
countryOf() { sed -n "s|^wireless.$1.country=||p" "$DB"; }
seed() { printf '%s\n' "$@" >"$DB"; }

PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf 'PASS %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf 'FAIL %s\n' "$1"; }
eq()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (got '$2' want '$3')"; fi; }

# two radios, no country yet; cortex.setup.country=IN
seed 'cortex.setup.country=IN' 'wireless.radio0=wifi-device' 'wireless.radio1=wifi-device'
run; r=$?
eq "exit 0" "$r" 0
eq "radio0 gets IN" "$(countryOf radio0)" IN
eq "radio1 gets IN" "$(countryOf radio1)" IN
eq "wireless committed once" "$(cat "$COMMITS")" wireless

# lower case is upper-cased
seed 'cortex.setup.country=de' 'wireless.radio0=wifi-device'
run >/dev/null; eq "lowercase de -> DE" "$(countryOf radio0)" DE

# already applied: a second run changes nothing and commits nothing
seed 'cortex.setup.country=IN' 'wireless.radio0=wifi-device' 'wireless.radio0.country=IN'
run >/dev/null; eq "idempotent: no commit" "$(cat "$COMMITS")" ""
eq "idempotent: still IN" "$(countryOf radio0)" IN

# one stale radio, one unset: both end at the SSOT value
seed 'cortex.setup.country=IN' 'wireless.radio0=wifi-device' 'wireless.radio0.country=DE' 'wireless.radio1=wifi-device'
run >/dev/null
eq "stale radio0 corrected" "$(countryOf radio0)" IN
eq "unset radio1 set" "$(countryOf radio1)" IN

# country unset: no-op, no commit
seed 'wireless.radio0=wifi-device'
run; eq "unset country exits 0" "$?" 0
eq "unset country: no radio country" "$(countryOf radio0)" ""
eq "unset country: no commit" "$(cat "$COMMITS")" ""

# malformed country (not two letters): no-op
seed 'cortex.setup.country=INDIA' 'wireless.radio0=wifi-device'
run; eq "malformed exits 0" "$?" 0
eq "malformed: no radio country" "$(countryOf radio0)" ""

# no radios at all (early boot): no-op, no commit
seed 'cortex.setup.country=IN'
run; eq "no radios exits 0" "$?" 0
eq "no radios: no commit" "$(cat "$COMMITS")" ""

echo "$PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
