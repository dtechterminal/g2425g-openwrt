// SPDX-License-Identifier: GPL-2.0-only
//
// cortex.ims: pure logic for native IMS/VoLTE on the Nokia G-2425G.
//
// Pure functions only (no file / UCI / process / network access), so the same
// code runs in the detector, the provisioner, the rpcd plugin and the host
// tests. The only non-pure helper is load_profiles(path), isolated at the end.
// ims-profiles.json (files/profiles.json) is the single owner of the Jio
// constants (ASNs, CCS/ACS endpoints, UA, device model); callers load it once
// and pass the values in.
//
//   select_profile(mode, asn, forced, asns)      -> "jio" | "standard"
//   is_jio(asn, asns)                            -> bool
//   ccs_url(jio, token, serial, msisdn)          -> CCS request URL | null
//   device_token(serial)                         -> "<urn:uuid:...>"  (md5)
//   rewrite_number(n)                            -> "+<e164>" | null
//   mask(secret)                                 -> safe display string
//   curl_config(opts)                            -> curl -K file text
//   valid_ifname(s) / valid_ipv4(s)              -> bool (shell-safe inputs)
//   provisioning_state(s) / registration_state() -> status strings for rpcd
//   reprovision_interval(v)                      -> seconds (UCI main.interval)
//   renders_account(text, id)                    -> bool ([id] in pjsip.conf)
//   voice_reload_needed(s)                       -> bool (hand-off changed)
//   jio_pjsip_fragment(p)                        -> { transport, endpoint, aor,
//                                                     auth, registration, dialplan }
//
// SECURITY: nothing here logs. device_token() takes the serial but returns
// only the md5-derived token (the serial is never recoverable from it, and is
// never returned or stored). mask() is the ONLY way a secret is rendered.
'use strict';

// `asns` is Jio's public ASN list (ims-profiles.json `jio_asns`). Auto picks
// jio ONLY for these; unknown, anything else or no list => standard.
export function is_jio(asn, asns) {
	if (asn == null || type(asns) != 'array') return false;
	let s = '' + asn;
	// accept "AS55836" or "55836"
	if (substr(s, 0, 2) == 'AS' || substr(s, 0, 2) == 'as')
		s = substr(s, 2);
	return (s in asns);
}

// mode: 'off' | 'manual' | 'auto'
// forced: the owner's manual pick ('jio' | 'standard'), used in manual mode.
// detected_asn: the upstream ASN string, used in auto mode. Unknown => standard.
// asns: the Jio ASN list from ims-profiles.json (only used in auto mode).
export function select_profile(mode, detected_asn, forced, asns) {
	if (mode == 'auto')
		return is_jio(detected_asn, asns) ? 'jio' : 'standard';
	if (mode == 'manual')
		return (forced == 'jio') ? 'jio' : 'standard';
	return 'standard';	// 'off' or anything else
}

// The RJIL device token / SIP instance id: md5(serial) as an upper-case UUID
// in <urn:uuid:...>. Matches jiofiber-sip-proxy config.rs token_from_serial().
// `md5fn` lets host tests inject md5 (runtime uses the `digest` module).
export function device_token(serial, md5fn) {
	if (serial == null || serial == '') return null;
	md5fn ??= require('digest').md5;
	let hex = uc(md5fn('' + serial));
	return sprintf('<urn:uuid:%s-%s-%s-%s-%s>',
		substr(hex, 0, 8), substr(hex, 8, 4), substr(hex, 12, 4),
		substr(hex, 16, 4), substr(hex, 20, 12));
}

// The CCS HGWVoice GET URL. `jio` is profiles.jio from ims-profiles.json. The
// URL carries the token and serial: callers must keep it off any command line
// and log. Returns null when the profile lacks the provisioning block.
export function ccs_url(jio, token, serial, msisdn) {
	let prov = jio?.provisioning, dev = jio?.device;
	if (!prov?.ccs_host || type(prov.ccs_query_const) != 'object' || !dev)
		return null;
	let params = {
		rjil_token: token ?? '', serialNumber: serial ?? '',
		terminal_model: dev.model, terminal_sw_version: dev.sw_ver,
		msisdn: msisdn ?? '',
		...prov.ccs_query_const,
	};
	let qs = [];
	for (let k, v in params) push(qs, `${k}=${replace('' + (v ?? ''), / /g, '%20')}`);
	return `https://${prov.ccs_host}/?${join('&', qs)}`;
}

// Render a curl config file (curl -K) from { option: value }. true => bare
// flag, array => the option repeated, null/false => skipped. Every value is a
// JSON-quoted string, which curl's config parser reads back verbatim. Secrets
// (user, url with token/serial) go here, never on the popen() command line.
export function curl_config(opts) {
	let out = '';
	for (let k, v in opts) {
		for (let x in (type(v) == 'array' ? v : [ v ])) {
			if (x == null || x === false) continue;
			out += (x === true) ? `${k}\n` : sprintf('%s = %J\n', k, '' + x);
		}
	}
	return out;
}

// Shell-safe inputs: a netifd interface name and a dotted-quad IPv4.
export function valid_ifname(s) {
	return type(s) == 'string' && match(s, /^[A-Za-z0-9_.-]{1,15}$/) != null;
}

export function valid_ipv4(s) {
	if (type(s) != 'string') return false;
	let m = match(s, /^([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})$/);
	if (!m) return false;
	for (let i = 1; i <= 4; i++)
		if (+m[i] > 255) return false;
	return true;
}

// The re-provision period in seconds from UCI g2425g-ims.main.interval. The
// init script (ims_interval) applies the same rule, so the supervisor loop and
// the 'stale' threshold in cortex.ims always agree: a plain decimal (no sign,
// no leading zero) within 300..86400, anything else (unset, junk, out of
// range) => 3600.
export const DEFAULT_INTERVAL = 3600;
// The voice generator's rendered pjsip.conf and the IMS registration id in it.
export const VOICE_PJSIP = '/var/etc/g2425g-voice/asterisk/pjsip.conf';
export const IMS_ID = 'ims-jio';
export function reprovision_interval(v) {
	if (v == null || !match('' + v, /^[1-9][0-9]{2,4}$/)) return DEFAULT_INTERVAL;
	let n = +v;
	return (n >= 300 && n <= 86400) ? n : DEFAULT_INTERVAL;
}

// Does a rendered pjsip.conf text carry the section [id] (the IMS account)?
export function renders_account(text, id) {
	if (type(text) != 'string' || id == null) return false;
	let h = `[${id}]\n`;
	return substr(text, 0, length(h)) == h || index(text, `\n${h}`) >= 0;
}

// Should the provisioner reload g2425g-voice after writing sip.env? `s` =
// { hash, last_hash, had_env, rendered }: hash of the env just written, hash
// of the last env handed off (last_env.sha256, which stop does not delete),
// whether sip.env existed before this run, whether the voice config carries
// the IMS account. Reload when the credentials changed; also when a stop
// removed sip.env and the voice config no longer carries the account (voice
// may have re-rendered while sip.env was gone). An unknown hash => reload.
export function voice_reload_needed(s) {
	if (s.hash == null || s.hash != s.last_hash) return true;
	return !s.had_env && !s.rendered;
}

// Provisioning status for cortex.ims. `s` = { mode, env, ok, err, now,
// interval, consumed }: env/ok/err are the mtimes (or null) of sip.env,
// last_ok and last_error, consumed = the voice generator rendered ims-jio.
//   idle     mode off
//   failed   the last run failed (last_error newer than last_ok)
//   waiting  never provisioned yet
//   stale    last success older than 2x the re-provision interval
//   staged   fresh credentials, but no voice account consumes them yet
//   ok       fresh credentials and the voice config carries ims-jio
export function provisioning_state(s) {
	if (s.mode == 'off') return 'idle';
	if (s.err != null && (s.ok == null || s.err >= s.ok)) return 'failed';
	if (s.env == null || s.ok == null) return 'waiting';
	if (s.now - s.ok > 2 * s.interval) return 'stale';
	return s.consumed ? 'ok' : 'staged';
}

// Registration status of one pjsip registration id, from the parsed
// 'pjsip show registrations' map ({ id: { state, ... } }, null = no answer).
export function registration_state(regs, id) {
	if (type(regs) != 'object') return 'unknown';
	let e = regs[id];
	if (!e) return 'unregistered';
	return lc('' + e.state) == 'registered' ? 'registered' : 'unregistered';
}

// E.164 rewrite matching sip.rs target_uri(): bare 10-digit => +91, 91xxxxxxxxxx
// (12) => +<...>, already-+ passes through. Returns null if not a phone number.
export function rewrite_number(number) {
	if (number == null) return null;
	let n = '' + number;
	let intl = (substr(n, 0, 1) == '+');
	if (intl) n = substr(n, 1);
	if (length(n) == 0 || length(n) > 15 || !match(n, /^[0-9]+$/))
		return null;
	if (intl) return '+' + n;
	if (length(n) == 10) return '+91' + n;
	if (length(n) == 12 && substr(n, 0, 2) == '91') return '+' + n;
	return null;
}

// Render a secret for display: never the value. Keeps only a length hint.
export function mask(secret) {
	if (secret == null || secret == '') return '(unset)';
	let s = '' + secret;
	return sprintf('(set, %d chars)', length(s));
}

// Mask a phone number / identity to its last 2 digits, e.g. +91********90.
export function mask_msisdn(n) {
	if (n == null || n == '') return '(unset)';
	let s = '' + n;
	if (length(s) <= 2) return '**';
	return substr(s, 0, 1) == '+'
		? '+' + replace(substr(s, 1, length(s) - 3), /./g, '*') + substr(s, -2)
		: replace(substr(s, 0, length(s) - 2), /./g, '*') + substr(s, -2);
}

// Build the Jio pjsip/dialplan config fragments from a provisioned record.
// `p` is the plain object:
//   { serial, auth_user, password, realm, public_id, registrar, proxy,
//     msisdn, bind_ipv6, cipher, codecs }
// codecs: Asterisk format names in offer order (the caller leaves out the
// ones whose module is missing); default evs, amr, ulaw, alaw.
// Returns text fragments for g2425g-voice's generator to splice in. The
// password is placed ONLY in `auth`; callers must keep that off any log and
// write it 0600. Returns { error } if required fields are missing.
export function jio_pjsip_fragment(p) {
	p ??= {};
	for (let k in [ 'auth_user', 'password', 'public_id', 'registrar', 'proxy' ])
		if (!p[k] || p[k] == '')
			return { error: `missing ${k}` };

	let token = p.token ?? device_token(p.serial);
	let cipher = p.cipher ?? 'AES128-SHA256';
	let codecs = (type(p.codecs) == 'array' && length(p.codecs)) ? p.codecs : [ 'evs', 'amr', 'ulaw', 'alaw' ];
	let bind = p.bind_ipv6 ? `[${p.bind_ipv6}]` : '::';
	let icsi = '+g.3gpp.icsi-ref="urn%3Aurn-7%3A3gpp-service.ims.icsi.mmtel"';
	let instance = token ? `+sip.instance="${token}"` : '';
	let contact_params = instance != '' ? `${instance};${icsi}` : icsi;

	let transport =
		'[transport-ims-tls]\n' +
		'type=transport\n' +
		'protocol=tlsv1_2\n' +
		`bind=${bind}\n` +
		`cipher=${cipher}\n` +
		'method=tlsv1_2\n';

	let endpoint =
		'[ims-jio]\n' +
		'type=endpoint\n' +
		'transport=transport-ims-tls\n' +
		'context=ims-in\n' +
		'disallow=all\n' +
		// EVS first: Jio answers it Jio-to-Jio (HD+); then AMR-WB (HD),
		// AMR-NB (IMS); G.711 for the local/FXS leg
		join('', map(codecs, (c) => `allow=${c}\n`)) +
		'100rel=require\n' +
		'rtp_symmetric=yes\n' +
		'force_rport=yes\n' +
		'sdp_owner=JioCall\n' +	// o=JioCall ... (verdict: username only; see notes)
		`from_user=${p.auth_user}\n` +
		`outbound_proxy=sip:${p.proxy};lr\n` +
		'aors=ims-jio\n' +
		'outbound_auth=ims-jio-auth\n';

	let aor =
		'[ims-jio]\n' +
		'type=aor\n' +
		`contact=sip:${p.public_id}\n`;

	let auth =
		'[ims-jio-auth]\n' +
		'type=auth\n' +
		'auth_type=userpass\n' +
		`username=${p.serial ?? p.auth_user}\n` +	// Digest username = serial
		`password=${p.password}\n`;			// SECRET - 0600, never logged

	let registration =
		'[ims-jio]\n' +
		'type=registration\n' +
		'transport=transport-ims-tls\n' +
		`outbound_proxy=sip:${p.proxy};lr\n` +
		`server_uri=sip:${p.registrar}\n` +
		`client_uri=sip:${p.public_id}\n` +
		'outbound_auth=ims-jio-auth\n' +
		`contact_user=${p.auth_user}\n` +
		`contact_header_params=${contact_params}\n` +
		'100rel=require\n';

	// Dialplan: +91 rewrite + the Jio INVITE P-headers on the IMS-bound leg.
	let dialplan =
		'[ims-out]\n' +
		'exten => _X.,1,Set(NUM=${EXTEN})\n' +
		// IF() (func_logic), not ExecIf: the voice add-on has no app_exec
		' same => n,Set(NUM=${IF($["${NUM:0:1}" != "+" & ${LEN(${NUM})} = 10]?+91${NUM}:${NUM})})\n' +
		' same => n,Set(PJSIP_HEADER(add,P-Access-Network-Info)=GPON)\n' +
		` same => n,Set(PJSIP_HEADER(add,P-Preferred-Identity)=<sip:${p.public_id}>)\n` +
		' same => n,Dial(PJSIP/${NUM}@ims-jio)\n';

	return {
		transport, endpoint, aor, auth, registration, dialplan,
		// masked summary for status/logs (NEVER the password):
		summary: {
			registrar: p.registrar, proxy: p.proxy,
			public_id_masked: mask_msisdn(p.msisdn ?? p.public_id),
			token_present: token != null,
			cipher,
		}
	};
}

// ---- impure boundary -------------------------------------------------------
// Load the shipped profile table (ims-profiles.json). Kept separate so the
// pure functions above stay testable without a filesystem.
// Returns null when the file is missing, malformed or lacks the Jio profile or
// the ASN list; callers must then fail loudly, never fall back silently.
export function load_profiles(path) {
	let fs = require('fs');
	let txt = fs.readfile(path ?? '/usr/share/ucode/cortex/ims-profiles.json');
	let p;
	try { p = txt ? json(txt) : null; } catch (e) { return null; }
	if (type(p?.profiles?.jio) != 'object' || type(p.jio_asns) != 'array')
		return null;
	return p;
}
