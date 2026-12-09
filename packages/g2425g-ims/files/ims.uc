// SPDX-License-Identifier: GPL-2.0-only
//
// cortex.ims: pure logic for native IMS/VoLTE on the Nokia G-2425G.
//
// Pure functions only (no file / UCI / process / network access), so the same
// code runs in the detector, the provisioner, the rpcd plugin and the host
// tests. The only non-pure helper is load_profiles(path), isolated at the end
// (jio_pjsip_fragment() calls it when no profile is passed in).
//
// Who owns what:
//   ims-profiles.json (files/ims-profiles.json, installed next to this file)
//     the Jio values: CCS/ACS endpoints, UA, device model, and the wire
//     quirks the pjsip fragment renders (TLS cipher and version, SDP owner,
//     Contact parameters, INVITE headers, 100rel); its profiles' keys are
//     the profile ids (DEFAULT_PROFILE, JIO_PROFILE).
//   g2425g-voice (module g2425g.voice, a package dependency) the facts
//     voice and IMS share: the endpoint and dialplan context names, the
//     hand-off file sip.env (path and keys), India's number rule, Jio's
//     codecs, host names and ASNs, the re-provision period rule.
//   this module: the IMS settings defaults and the run directory's files.
//
//   select_profile(mode, asn, forced, asns)      -> JIO_PROFILE | DEFAULT_PROFILE
//   settings(main)                               -> UCI main section with defaults
//   is_jio(asn, asns)                            -> bool
//   ccs_url(jio, token, serial, msisdn)          -> CCS request URL | null
//   device_token(serial)                         -> "<urn:uuid:...>"  (md5)
//   mask(secret)                                 -> safe display string
//   curl_config(opts)                            -> curl -K file text
//   valid_ifname(s) / valid_ipv4(s)              -> bool (shell-safe inputs)
//   provisioning_state(s) / registration_state() -> status strings for rpcd
//   reprovision_interval(v)                      -> seconds (UCI main.interval)
//   renders_account(text, id)                    -> bool ([id] in pjsip.conf)
//   voice_reload_needed(s)                       -> bool (hand-off changed)
//   sip_env_text(vals)                           -> the sip.env hand-off text
//   naptr_target(text) / srv_target(text)        -> Jio P-CSCF from nslookup
//   codec_summary(profile)                       -> the codec line for status
//   tls_method(min, max)                         -> pjsip transport method= | null
//   jio_pjsip_fragment(p, jio)                   -> { transport, endpoint, aor,
//                                                     auth, registration, dialplan }
//
// SECURITY: nothing here logs. device_token() takes the serial but returns
// only the md5-derived token (the serial is never recoverable from it, and is
// never returned or stored). mask() is the ONLY way a secret is rendered.
'use strict';

import {
	PROVIDERS, ASTERISK_CODEC, IN_NATIONAL, JIO_HOST_RE, IMS_ENDPOINT, IMS_CONTEXT,
	IMS_RUN_DIR, SIP_ENV, IMS_ENV_FIELDS, IMS_INTERVAL, ims_interval, ETC_DIR, catalog, esc
} from 'g2425g.voice';
// SIP over TLS facts g2425g-voice owns once fix/sip-tls is in (CA_BUNDLE,
// SIP_TLS_METHOD); read through the namespace so this module still loads
// with a g2425g-voice that does not export them yet.
import * as voice from 'g2425g.voice';

// The profile ids: the keys of ims-profiles.json's "profiles" (tests check
// they match). DEFAULT_PROFILE is what every unknown case falls back to.
export const DEFAULT_PROFILE = 'standard';
export const JIO_PROFILE = 'jio';

// UCI g2425g-ims.main: what an unset option means. mode: off | manual | auto
// (g2425g-ims.init keeps a shell copy, checked by tests/run.sh).
export const MODE_OFF = 'off';
export const DEFAULT_MODE = MODE_OFF;
export const MAIN_DEFAULTS = {
	mode: DEFAULT_MODE, profile: DEFAULT_PROFILE, asn_source: 'none', wan_interface: 'wan'
};

// `asns` is Jio's public ASN list (g2425g-voice PROVIDERS.jio.asns, numbers
// or strings). Auto picks
// jio ONLY for these; unknown, anything else or no list => standard.
export function is_jio(asn, asns) {
	if (asn == null || type(asns) != 'array') return false;
	let s = '' + asn;
	// accept "AS55836" or "55836"
	if (substr(s, 0, 2) == 'AS' || substr(s, 0, 2) == 'as')
		s = substr(s, 2);
	return (s in map(asns, (a) => '' + a));
}

// mode: 'off' | 'manual' | 'auto'
// forced: the owner's manual pick (a profile id), used in manual mode.
// detected_asn: the upstream ASN string, used in auto mode. Unknown => standard.
// asns: the Jio ASN list, g2425g-voice PROVIDERS.jio.asns (auto mode only).
export function select_profile(mode, detected_asn, forced, asns) {
	if (mode == 'auto')
		return is_jio(detected_asn, asns) ? JIO_PROFILE : DEFAULT_PROFILE;
	if (mode == 'manual')
		return (forced == JIO_PROFILE) ? JIO_PROFILE : DEFAULT_PROFILE;
	return DEFAULT_PROFILE;	// off or anything else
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

// The re-provision period in seconds from UCI g2425g-ims.main.interval:
// g2425g-voice's rule (ims_interval(), IMS_INTERVAL), which the init script
// also runs (through this function), so the supervisor loop and the 'stale'
// threshold in cortex.ims always agree.
export const DEFAULT_INTERVAL = IMS_INTERVAL.default;
export function reprovision_interval(v) {
	return ims_interval(v);
}

// The main section (uci get_all, or null) with the defaults filled in and
// the re-provision period normalised.
export function settings(main) {
	let s = {};
	for (let k, v in MAIN_DEFAULTS)
		s[k] = main?.[k] ?? v;
	s.interval = reprovision_interval(main?.interval);
	return s;
}

// The voice generator's rendered pjsip.conf and the names the IMS account
// has in it (the dialplan contexts are g2425g-voice's IMS_CONTEXT).
export const VOICE_PJSIP = `${ETC_DIR}/pjsip.conf`;
export const IMS_ID = IMS_ENDPOINT;
export const IMS_AUTH = `${IMS_ID}-auth`;
const IMS_TRANSPORT = 'transport-ims-tls';
// The transport's protocol=, and the ;transport= every URI that goes out
// through it carries: a plain sip:host:port URI makes pjsip and Asterisk's
// resolver pick UDP, which the TLS transport refuses (the REGISTER, the
// INVITE and the registration's Contact then fail).
const IMS_PROTOCOL = 'tls';

function ims_uri(hostport) {
	return `sip:${hostport};transport=${IMS_PROTOCOL}`;
}

// The pjsip transport's TLS settings. Asterisk's transport protocol= takes
// only udp, tcp, tls, ws or wss; the TLS version goes in method=, which
// takes ONE version (tlsv1_2, tlsv1_3) or sslv23 (pjproject: every
// version; OpenSSL 3 at its default security level then allows TLS 1.2
// and 1.3 only). 'default' and 'unspecified' mean TLS 1.0 only in pjsip.
// The CA bundle is the one file ca-bundle installs (g2425g-voice depends
// on it); the fallbacks are voice.uc's CA_BUNDLE and SIP_TLS_METHOD from
// fix/sip-tls, for a g2425g-voice without them.
const CA_BUNDLE = voice.CA_BUNDLE ?? '/etc/ssl/certs/ca-certificates.crt';
const TLS_ANY = voice.SIP_TLS_METHOD ?? 'sslv23';

// pjsip method= for a profile's tls.min_version and optional max_version,
// or null when pjsip cannot say it. A minimum of 1.2 with no maximum is
// TLS 1.2 and 1.3 (what the reference client did: OpenSSL with a minimum
// only), so TLS 1.3 and its post-quantum key exchange (X25519MLKEM768,
// OpenSSL's default first group) are offered for when the operator turns
// them on.
export function tls_method(min, max) {
	if (min == '1.3' && (max == null || max == '1.3')) return 'tlsv1_3';
	if (min == '1.2' && max == '1.2') return 'tlsv1_2';
	if (min == '1.2' && (max == null || max == '1.3')) return TLS_ANY;
	return null;
}

// The run directory (tmpfs, 0700): the hand-off file sip.env (g2425g-voice
// SIP_ENV) and the provisioner's markers, which cortex.ims and the init
// script read (g2425g-ims.init keeps a shell copy, tests/run.sh).
export const RUN = {
	dir: IMS_RUN_DIR,
	env: SIP_ENV,
	ok: `${IMS_RUN_DIR}/last_ok`,
	error: `${IMS_RUN_DIR}/last_error`,
	hash: `${IMS_RUN_DIR}/last_env.sha256`,
	lock: `${IMS_RUN_DIR}/provision.lock`,
	err: `${IMS_RUN_DIR}/provision.err`
};

// The sip.env text for the provisioned values `vals` (field -> value, the
// field names of g2425g-voice IMS_ENV_FIELDS): KEY=VALUE lines in that
// order, one for every field present in vals (null => empty). The
// provisioner leaves `serial` out, so the Digest username stays
// SIP_AUTH_USER.
export function sip_env_text(vals) {
	let out = '';
	for (let k, f in IMS_ENV_FIELDS)
		if (f in vals)
			out += `${k}=${vals[f] ?? ''}\n`;
	return out;
}

// P-CSCF discovery from busybox nslookup output, one line at a time: the
// last name on a line ("... naptr = ... <replacement>", "... service =
// <prio> <weight> <port> <target>"), kept only when it is one of Jio's
// servers (g2425g-voice JIO_HOST_RE).
function dns_name(s) {
	return replace(s, /\.$/, '');
}

// NAPTR replacement -> the SRV name to look up, or null
export function naptr_target(text) {
	for (let l in split(text ?? '', '\n')) {
		let m = match(l, /[ \t]([A-Za-z0-9._-]+)[ \t]*$/);
		let h = m ? dns_name(m[1]) : null;
		if (h && match(h, JIO_HOST_RE)) return h;
	}
	return null;
}

// SRV answer -> "target:port", or null
export function srv_target(text) {
	for (let l in split(text ?? '', '\n')) {
		let m = match(l, /([0-9]+)[ \t]+([A-Za-z0-9._-]+)[ \t]*$/);
		let h = m ? dns_name(m[2]) : null;
		if (h && match(h, JIO_HOST_RE)) return `${h}:${m[1]}`;
	}
	return null;
}

// The codec line cortex.ims status shows for a profile: the Jio offer
// (g2425g-voice PROVIDERS.jio.codecs, by the names Settings > Phone uses)
// to the network, G.711 on the phone port.
export function codec_summary(profile) {
	if (profile != JIO_PROFILE) return 'G.711';
	let names = {};
	for (let c in catalog().codecs) names[c.id] = c.name;
	return join(' > ', uniq(map(PROVIDERS.jio.codecs, (c) => names[c] ?? c))) + ' (IMS) <-> G.711 (FXS)';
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
// last_ok and last_error, consumed = the voice generator rendered the IMS
// account.
//   idle     mode off
//   failed   the last run failed (last_error newer than last_ok)
//   waiting  never provisioned yet
//   stale    last success older than 2x the re-provision interval
//   staged   fresh credentials, but no voice account consumes them yet
//   ok       fresh credentials and the voice config carries the IMS account
export function provisioning_state(s) {
	if (s.mode == MODE_OFF) return 'idle';
	if (s.err != null && (s.ok == null || s.err >= s.ok)) return 'failed';
	if (s.env == null || s.ok == null) return 'waiting';
	if (s.now - s.ok > 2 * s.interval) return 'stale';
	return s.consumed ? 'ok' : 'staged';
}

// Registration status of one pjsip registration id, from g2425g-voice
// registrations() ({ id: { state, ... } }, null = no answer).
export function registration_state(regs, id) {
	if (type(regs) != 'object') return 'unknown';
	let e = regs[id];
	if (!e) return 'unregistered';
	return lc('' + e.state) == 'registered' ? 'registered' : 'unregistered';
}

// Render a secret for display: never the value. Keeps only a length hint.
export function mask(secret) {
	if (secret == null || secret == '') return '(unset)';
	let s = '' + secret;
	return sprintf('(set, %d chars)', length(s));
}

// Mask a phone number / identity to its last 2 digits (a leading + is kept).
export function mask_msisdn(n) {
	if (n == null || n == '') return '(unset)';
	let s = '' + n;
	if (length(s) <= 2) return '**';
	return substr(s, 0, 1) == '+'
		? '+' + replace(substr(s, 1, length(s) - 3), /./g, '*') + substr(s, -2)
		: replace(substr(s, 0, length(s) - 2), /./g, '*') + substr(s, -2);
}

// ---- impure boundary (jio_pjsip_fragment() uses it only when not given a
// profile) ------------------------------------------------------------------
// Load the shipped profile table: ims-profiles.json next to this module
// (/usr/share/ucode/cortex on the box), or `path`. Kept separate so the
// pure functions above stay testable without a filesystem.
// Returns null when the file is missing, malformed or lacks the Jio profile;
// callers must then fail loudly, never fall back silently.
export function load_profiles(path) {
	let fs = require('fs');
	path ??= `${sourcepath(0, true)}/ims-profiles.json`;
	let txt = fs.readfile(path);
	let p;
	try { p = txt ? json(txt) : null; } catch (e) { return null; }
	if (type(p?.profiles?.[JIO_PROFILE]) != 'object')
		return null;
	return p;
}

// The wire values of the Jio profile the fragment renders, or a string
// naming the first one ims-profiles.json lacks.
function jio_wire(jio) {
	let w = {
		cipher: jio?.tls?.cipher_openssl, tls: tls_method(jio?.tls?.min_version, jio?.tls?.max_version),
		sdp_owner: jio?.sdp?.owner_username, contact: jio?.sip_register?.contact_header_params,
		headers: jio?.sip_invite?.headers, prack: jio?.sip_invite?.prack
	};
	for (let k, v in w)
		if (k == 'headers' ? (type(v) != 'object' || !length(v)) : (type(v) != 'string' || v == ''))
			return k;
	// the server's certificate is checked unless the profile says false
	w.verify = jio.tls.verify_server !== false;
	return w;
}

// Build the Jio pjsip/dialplan config fragments from a provisioned record.
// `p` is the plain object (g2425g-voice IMS_ENV_FIELDS, from sip.env):
//   { serial, auth_user, password, realm, public_id, registrar, proxy,
//     msisdn, token, bind_ipv6, codecs }
// codecs: Asterisk format names in offer order (the caller leaves out the
// ones whose module is missing); default Jio's offer, g2425g-voice
// PROVIDERS.jio.codecs.
// `jio`: the Jio profile (profiles.jio of ims-profiles.json); loaded with
// load_profiles() when not given. Without it nothing is rendered.
// Returns text fragments for g2425g-voice's generator to splice in. The
// password is placed ONLY in `auth`; callers must keep that off any log and
// write it 0600. Returns { error } if required fields are missing.
export function jio_pjsip_fragment(p, jio) {
	p ??= {};
	for (let k in [ 'auth_user', 'password', 'public_id', 'registrar', 'proxy' ])
		if (!p[k] || p[k] == '')
			return { error: `missing ${k}` };

	jio ??= load_profiles()?.profiles?.[JIO_PROFILE];
	let w = jio_wire(jio);
	if (type(w) != 'object')
		return { error: `ims-profiles.json has no Jio ${w ?? 'profile'}` };

	let token = p.token ?? device_token(p.serial);
	let codecs = (type(p.codecs) == 'array' && length(p.codecs))
		? p.codecs : map(PROVIDERS.jio.codecs, (c) => ASTERISK_CODEC[c] ?? c);
	let bind = p.bind_ipv6 ? `[${p.bind_ipv6}]` : '::';
	// "<device-token>" in the profile's Contact parameters; a parameter
	// that carries it is left out when there is no token. Values with ';'
	// (Contact parameters, ;transport, ;lr) go through g2425g-voice esc(): in
	// pjsip.conf a bare ';' starts a comment and drops the rest of the line.
	let contact_params = join(';', map(
		filter(split(w.contact, ';'), (x) => token || index(x, '<device-token>') < 0),
		(x) => replace(x, '<device-token>', () => token)));

	// cipher= limits TLS 1.2 to the profile's suite; TLS 1.3 keeps
	// OpenSSL's suites and groups. The certificate check matches the
	// reference client (OpenSSL's host name check, which takes wildcards;
	// pjsip alone refuses them, RFC 5922).
	let transport =
		`[${IMS_TRANSPORT}]\n` +
		'type=transport\n' +
		`protocol=${IMS_PROTOCOL}\n` +
		`bind=${bind}\n` +
		`cipher=${w.cipher}\n` +
		`method=${w.tls}\n` +
		(w.verify ? `verify_server=yes\nallow_wildcard_certs=yes\nca_list_file=${CA_BUNDLE}\n` : 'verify_server=no\n');

	let endpoint =
		`[${IMS_ID}]\n` +
		'type=endpoint\n' +
		`transport=${IMS_TRANSPORT}\n` +
		`context=${IMS_CONTEXT.incoming}\n` +
		'disallow=all\n' +
		// EVS first: Jio answers it Jio-to-Jio (HD+); then AMR-WB (HD),
		// AMR-NB (IMS); G.711 for the local/FXS leg
		join('', map(codecs, (c) => `allow=${c}\n`)) +
		`100rel=${w.prack}\n` +
		'rtp_symmetric=yes\n' +
		'force_rport=yes\n' +
		`sdp_owner=${w.sdp_owner}\n` +	// o=<owner> ... (username only; see notes)
		`from_user=${p.auth_user}\n` +
		`outbound_proxy=${esc(`${ims_uri(p.proxy)};lr`)}\n` +
		`aors=${IMS_ID}\n` +
		`outbound_auth=${IMS_AUTH}\n`;

	let aor =
		`[${IMS_ID}]\n` +
		'type=aor\n' +
		`contact=sip:${p.public_id}\n`;

	let auth =
		`[${IMS_AUTH}]\n` +
		'type=auth\n' +
		'auth_type=userpass\n' +
		`username=${p.serial ?? p.auth_user}\n` +	// Digest username = serial
		`password=${p.password}\n`;			// SECRET - 0600, never logged

	let registration =
		`[${IMS_ID}]\n` +
		'type=registration\n' +
		`transport=${IMS_TRANSPORT}\n` +
		`outbound_proxy=${esc(`${ims_uri(p.proxy)};lr`)}\n` +
		`server_uri=${esc(ims_uri(p.registrar))}\n` +
		`client_uri=sip:${p.public_id}\n` +
		`outbound_auth=${IMS_AUTH}\n` +
		`contact_user=${p.auth_user}\n` +
		`contact_header_params=${esc(contact_params)}\n` +
		`100rel=${w.prack}\n`;

	// Dialplan: India's national numbers (g2425g-voice IN_NATIONAL: the
	// line dialplan already took +CC/CC off) get +CC, then the profile's
	// INVITE headers on the IMS-bound leg ("<from-uri>": the public id).
	// Plain strings: ${...} here is Asterisk's, not ucode's.
	// IF() (func_logic), not ExecIf: the voice add-on has no app_exec
	let dialplan =
		`[${IMS_CONTEXT.outgoing}]\n` +
		'exten => _X.,1,Set(NUM=${EXTEN})\n' +
		' same => n,Set(NUM=${IF($["${NUM:0:1}" != "+" & ${LEN(${NUM})} = ' + IN_NATIONAL.digits +
			']?+' + IN_NATIONAL.cc + '${NUM}:${NUM})})\n';
	for (let h, v in w.headers)
		dialplan += ` same => n,Set(PJSIP_HEADER(add,${h})=${replace(v, '<from-uri>', () => `<sip:${p.public_id}>`)})\n`;
	dialplan += ' same => n,Dial(PJSIP/${NUM}@' + IMS_ID + ')\n';

	return {
		transport, endpoint, aor, auth, registration, dialplan,
		// masked summary for status/logs (NEVER the password):
		summary: {
			registrar: p.registrar, proxy: p.proxy,
			public_id_masked: mask_msisdn(p.msisdn ?? p.public_id),
			token_present: token != null,
			cipher: w.cipher, tls_method: w.tls, verify_server: w.verify,
		}
	};
}
