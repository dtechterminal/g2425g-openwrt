#!/usr/bin/ucode
// SPDX-License-Identifier: GPL-2.0-only
//
// g2425g-ims detector: decide the active profile (jio|standard).
//
// PRIVACY (hard rule): determining your own ASN usually means revealing your
// public IP to a third party. This NEVER happens by default.
//   - mode=off     -> standard, nothing runs.
//   - mode=manual  -> the owner's forced pick (g2425g-ims.main.profile). No net.
//   - mode=auto    -> map the upstream ASN to a profile (ims.select_profile).
//                     The ASN is obtained ONLY by the method the owner
//                     opted into:
//        asn_source=none   (default): no lookup; unknown => standard.
//        asn_source=cymru  : Team Cymru IP->ASN over DNS TXT (reveals the WAN
//                            IP to Cymru's resolver only; no HTTP, no PII body).
//        asn_source=local  : a bundled/periodic IP->ASN table (not shipped yet).
//     Unknown ASN => standard, NEVER jio. Only the explicit Jio ASN set picks jio.
//
// There is no WAN yet (GPON is dark), so auto cannot run end to end. The mapping
// is unit-tested with fixtures; live detection waits for GPON.
'use strict';

import { cursor } from 'uci';
import { popen } from 'fs';
import { connect } from 'ubus';
import * as ims from 'cortex.ims';
import * as voice from 'g2425g.voice';

// Reverse an IPv4 for Team Cymru origin.asn.cymru.com.
function cymru_name_v4(ip) {
	let o = split(ip, '.');
	return (length(o) == 4) ? `${o[3]}.${o[2]}.${o[1]}.${o[0]}.origin.asn.cymru.com` : null;
}

// Team Cymru TXT lookup via the system resolver. Opt-in only. Returns the
// first ASN as a string, or null. Reveals the IP to Cymru's DNS by design;
// only called when the owner set asn_source=cymru.
function cymru_asn(ip) {
	// only digits and dots ever reach the shell
	if (!ims.valid_ipv4(ip)) return null;	// v6 omitted until GPON gives a real addr
	let name = cymru_name_v4(ip);
	if (!name) return null;
	let p = popen(`nslookup -type=TXT ${name} 2>/dev/null`);
	let out = p ? p.read('all') : ''; p?.close();
	// TXT reply looks like: "55836 | 49.44.0.0/16 | IN | apnic | ..."
	let m = match(out, /"([0-9]+)[ ]*\|/);
	return m ? m[1] : null;
}

function wan_ip(iface) {
	// Read the WAN interface address from netifd over ubus (no shell); returns
	// null while GPON is dark or when the UCI name is not a valid ifname.
	if (!ims.valid_ifname(iface)) return null;
	let j = connect()?.call(`network.interface.${iface}`, 'status');
	return j?.['ipv4-address']?.[0]?.address;
}

function detect() {
	let s = ims.settings(cursor().get_all('g2425g-ims', 'main'));
	let mode = s.mode, forced = s.profile, src = s.asn_source;

	// The Jio ASN list is g2425g-voice's (PROVIDERS.jio.asns, the codec
	// choice uses it too); auto mode cannot decide without it, so a missing
	// list is reported, not papered over.
	let asns = null;
	if (mode == 'auto') {
		asns = voice.PROVIDERS?.jio?.asns;
		if (!length(asns)) {
			warn('g2425g-ims: no Jio ASN list in g2425g-voice\n');
			return { mode, profile: ims.DEFAULT_PROFILE, is_jio: false, detection: src,
				asn_masked: '(not detected)', error: 'no Jio ASN list in g2425g-voice' };
		}
	}

	let asn = null;
	if (mode == 'auto' && src == 'cymru') {
		let ip = wan_ip(s.wan_interface);
		if (ip) asn = cymru_asn(ip);
	}
	let profile = ims.select_profile(mode, asn, forced, asns);
	return {
		mode, profile,
		asn_masked: asn ? `AS${substr(asn, 0, 2)}***` : (mode == 'auto' ? '(not detected)' : '(n/a)'),
		is_jio: profile == ims.JIO_PROFILE,
		detection: (mode == 'auto') ? src : 'manual',
	};
}

let res = detect();
printf('%J\n', res);
exit(res.error ? 1 : 0);
