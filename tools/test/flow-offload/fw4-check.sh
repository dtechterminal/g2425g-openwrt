#!/bin/sh
# fw4-check.sh: would fw4 load its ruleset with flow_offloading=1 on this box?
# Read-only; runs on the box:  OW ... 'sh -s' < tools/test/flow-offload/fw4-check.sh
#
# fw4 builds the flowtable from the lower devices of every zone: all DSA ports
# and Wi-Fi members of br-lan, the WAN device, L3 devices such as WireGuard,
# and, on Linux >= 6.17, a "<wifi>.sta*" name-prefix hook per wireless member.
# If nft refused that ruleset, fw4 would load nothing at boot: no input
# filtering and no masquerade. This renders exactly what fw4 would generate
# and asks the kernel to check it:
#
# - /etc/config/firewall is copied to a scratch dir with flow_offloading=1
#   (and, with HW=1, a second pass with flow_offloading_hw=1).
# - fw4.uc is copied with its uci cursor pointed at that scratch dir and a
#   scratch change dir, and main.uc renders the ruleset ("fw4 print" path:
#   no state file is written).
# - `nft -c -f` checks the rendered ruleset. Check mode commits nothing; the
#   kernel builds the transaction (device lookup, hook registration) and
#   aborts it. fw4 itself does the same for its hardware-offload probe.
#
# The live firewall config, /tmp/.uci and the loaded fw4 table are untouched.
T=/tmp/fo-fw4chk
rm -rf $T; mkdir -p $T/config $T/delta $T/ucode $T/fw4
trap 'rm -rf $T' EXIT
echo "accel-flowoffload: fw4 check (nft -c, read-only)" > /dev/kmsg

sed 's|uci\.cursor()|uci.cursor("'$T'/config", "'$T'/delta")|' /usr/share/ucode/fw4.uc > $T/ucode/fw4.uc
grep -q "uci.cursor(\"$T/config\"" $T/ucode/fw4.uc || { echo "FAIL: fw4.uc has no plain uci.cursor() call to redirect"; exit 2; }
cp /usr/share/firewall4/main.uc $T/fw4/main.uc
ln -s /usr/share/firewall4/templates $T/fw4/templates

render() {	# HW(0|1)
	awk -v hw="$1" -v q="'" '$1 == "option" && ($2 == "flow_offloading" || $2 == "flow_offloading_hw") { next }
		{ print }
		/^config defaults/ { print "\toption flow_offloading " q "1" q; if (hw == 1) print "\toption flow_offloading_hw " q "1" q }' \
		/etc/config/firewall > $T/config/firewall
	ACTION=print utpl -L "$T/ucode/*.uc" -S $T/fw4/main.uc > $T/ruleset.nft 2> $T/render.err
}

# The shipped default is software only. HW=1 adds a flow_offloading_hw pass;
# fw4 then probes the PPE with its own `nft -c ... flags offload`, which binds
# and unbinds econet_eth's flow block, so run it only with the driver owner's OK.
rc=0
for hw in 0 ${HW:+1}; do
	echo "== flow_offloading=1 flow_offloading_hw=$hw"
	if ! render $hw; then echo "FAIL: render"; cat $T/render.err; rc=1; continue; fi
	[ -s $T/render.err ] && sed 's/^/  fw4: /' $T/render.err
	if ! grep -q "flowtable ft" $T/ruleset.nft; then echo "FAIL: no flowtable in the rendered ruleset (no zone devices?)"; rc=1; continue; fi
	sed -n '/flowtable ft {/,/}/p' $T/ruleset.nft
	grep -n "flow add @ft" $T/ruleset.nft | sed 's/^/  rule: /'
	if nft -c -f $T/ruleset.nft 2> $T/nft.err; then
		echo "PASS: nft -c accepts the ruleset"
	else
		echo "FAIL: nft -c refuses the ruleset:"; sed 's/^/  /' $T/nft.err; rc=1
	fi
done
echo "live: flow_offloading lines in /etc/config/firewall: $(grep -c flow_offloading /etc/config/firewall); flowtables: $(nft list flowtables 2>/dev/null | grep -c flowtable)"
exit $rc
