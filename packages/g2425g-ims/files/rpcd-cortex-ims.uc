// SPDX-License-Identifier: GPL-2.0-only
//
// rpcd ucode plugin: object "cortex.ims" (read-only status for the UI).
//
//   status -> { mode, profile, is_jio, detection, asn_masked, isp,
//               identity: { serial_masked, token_present, acs_password,
//                           ri_readable, source },
//               provisioning: idle|waiting|failed|stale|staged|ok,
//               registration: registered|unregistered|unknown,
//               codec, blocked, note }
//
// provisioning (ims.provisioning_state): 'ok' only when sip.env is newer than
// the last failure, younger than 2x the re-provision interval AND the voice
// generator has rendered the ims-jio account from it; fresh credentials that
// no voice account consumes yet are 'staged'.
// registration: the 'ims-jio' registration only (the endpoint ims.uc emits),
// never "some SIP account is registered".
//
// Everything is MASKED: never the serial, token, ACS/SIP password or MSISDN.
// Read-only; it shells to the detect/identity helpers and reads state markers.
'use strict';

import { access, popen, readfile, stat } from 'fs';
import { cursor } from 'uci';
import * as ims from 'cortex.ims';
// The shared 'pjsip show registrations' wrapper (registrations) and parser
// (parse_registrations) live in g2425g-voice's g2425g.voice module (a package
// dependency). A namespace import still loads when they are absent;
// registration then reads 'unknown'.
import * as voice from 'g2425g.voice';

const RUN = '/var/run/g2425g-ims';
const ASTERISK_CTL = '/var/run/asterisk/asterisk.ctl';

function sh_json(cmd) {
	let p = popen(cmd); let out = p ? p.read('all') : ''; p?.close();
	try { return json(out); } catch (e) { return {}; }
}

function mtime(path) {
	return stat(path)?.mtime;
}

// Parsed registrations of the running Asterisk, or null (=> 'unknown') when
// it is not running or cannot be asked. Prefer g2425g-voice's own wrapper;
// the fallback applies the same guard (no control socket => not running), so
// an 'Unable to connect' message is never parsed as "nothing registered".
function registrations() {
	if (type(voice.registrations) == 'function')
		return voice.registrations();
	if (type(voice.parse_registrations) != 'function' || !access(ASTERISK_CTL))
		return null;
	let p = popen("/usr/sbin/asterisk -rx 'pjsip show registrations' 2>/dev/null");
	let out = p ? p.read('all') : ''; p?.close();
	if ((out ?? '') == '') return null;
	return voice.parse_registrations(out);
}

const methods = {
	status: {
		call: function() {
			let uci = cursor();
			let mode = uci.get('g2425g-ims', 'main', 'mode') ?? 'off';
			let det = sh_json('/usr/libexec/g2425g-ims/detect 2>/dev/null');
			let id = sh_json('/usr/libexec/g2425g-ims/identity 2>/dev/null');
			let prof = det.profile ?? 'standard';
			// did the voice generator render the IMS account from sip.env?
			let ims_on = ims.renders_account(readfile(ims.VOICE_PJSIP), ims.IMS_ID);
			let interval = ims.reprovision_interval(uci.get('g2425g-ims', 'main', 'interval'));
			return {
				mode,
				profile: prof,
				is_jio: prof == 'jio',
				detection: det.detection ?? 'manual',
				asn_masked: det.asn_masked ?? '(n/a)',
				isp: prof == 'jio' ? 'Reliance Jio' : 'standard/other',
				identity: id,
				provisioning: ims.provisioning_state({
					mode, now: time(), interval, consumed: ims_on,
					env: mtime(`${RUN}/sip.env`), ok: mtime(`${RUN}/last_ok`),
					err: mtime(`${RUN}/last_error`),
				}),
				registration: mode == 'off' ? 'unregistered' : ims.registration_state(registrations(), ims.IMS_ID),
				codec: prof == 'jio' ? 'AMR-NB (IMS) <-> G.711 (FXS)' : 'G.711',
				blocked: 'GPON dark (no WAN): live IMS registration not yet possible',
				note: ims_on ? null : 'provisioning only, no registration: g2425g-voice does not render the IMS account yet',
			};
		}
	}
};

return { 'cortex.ims': methods };
