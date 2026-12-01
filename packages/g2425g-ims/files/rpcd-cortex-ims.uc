// SPDX-License-Identifier: GPL-2.0-only
//
// rpcd ucode plugin: object "cortex.ims" (read-only status for the UI).
//
//   status -> { mode, profile, is_jio, detection, asn_masked, isp,
//               identity: { serial_masked, token_present, acs_password,
//                           ri_readable, source },
//               provisioning: idle|ok|waiting|failed,
//               registration: registered|unregistered|unknown,
//               codec, blocked }
//
// Everything is MASKED: never the serial, token, ACS/SIP password or MSISDN.
// Read-only; it shells to the detect/identity helpers and reads a state marker.
'use strict';

import { popen, readfile, stat } from 'fs';
import { cursor } from 'uci';

function sh_json(cmd) {
	let p = popen(cmd); let out = p ? p.read('all') : ''; p?.close();
	try { return json(out); } catch (e) { return {}; }
}

function registration_state() {
	// Best-effort: ask Asterisk, if present, without exposing identities.
	if (!stat('/usr/sbin/asterisk')) return 'unknown';
	let p = popen("asterisk -rx 'pjsip show registrations' 2>/dev/null");
	let out = p ? p.read('all') : ''; p?.close();
	if (out == '') return 'unknown';
	if (match(out, /Registered/)) return 'registered';
	if (match(out, /Rejected|Unregistered|No registrations/)) return 'unregistered';
	return 'unknown';
}

function provisioning_state(mode) {
	if (mode == 'off') return 'idle';
	let st = stat('/var/run/g2425g-ims/sip.env');
	if (st) return 'ok';
	let fail = readfile('/var/run/g2425g-ims/last_error');
	return fail ? 'failed' : 'waiting';
}

const methods = {
	status: {
		call: function() {
			let uci = cursor();
			let mode = uci.get('g2425g-ims', 'main', 'mode') ?? 'off';
			let det = sh_json('/usr/libexec/g2425g-ims/detect 2>/dev/null');
			let id = sh_json('/usr/libexec/g2425g-ims/identity 2>/dev/null');
			let prof = det.profile ?? 'standard';
			return {
				mode,
				profile: prof,
				is_jio: prof == 'jio',
				detection: det.detection ?? 'manual',
				asn_masked: det.asn_masked ?? '(n/a)',
				isp: prof == 'jio' ? 'Reliance Jio' : 'standard/other',
				identity: id,
				provisioning: provisioning_state(mode),
				registration: mode == 'off' ? 'unregistered' : registration_state(),
				codec: prof == 'jio' ? 'AMR-NB (IMS) <-> G.711 (FXS)' : 'G.711',
				blocked: 'GPON dark (no WAN): live IMS registration not yet possible',
			};
		}
	}
};

return { 'cortex.ims': methods };
