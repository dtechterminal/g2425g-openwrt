#!/usr/bin/ucode
// SPDX-License-Identifier: GPL-2.0-only
//
// g2425g-ims Jio provisioner (ucode orchestrator + curl transport).
//
// Reimplements the owner's jiofiber-sip-proxy `provision` flow (provisioner.rs
// / upstream.rs are the authoritative spec) WITHOUT shipping a Rust binary:
//   1. CCS: HTTPS GET https://ue.wln.ccs.jio.com/ with the HGWVoice query set,
//      sourced from an IPv6 in the line's /64 -> rotating SIP profile XML
//      (Public_User_Identity, realm, registrar, proxy, SIP password).
//   2. ACS: HTTPS SOAP POST to Jio's ACS (g2425g-voice jio_acs_url()) with
//      HTTP Digest (username = device serial, password = TR-069 password) ->
//      Device.X_RJIL_FixedVoice.FLN (the MSISDN) when it is not already known.
//   3. P-CSCF: resolve the home domain ue.wln.ims.jio.com by NAPTR->SRV->AAAA
//      (Asterisk can't do 3GPP discovery) and record the P-CSCF host:port.
//   4. Write the results to sip.env (0600; g2425g-voice SIP_ENV, keys
//      IMS_ENV_FIELDS: ims.sip_env_text) for the g2425g-voice generator, and
//      reload it only when they changed (compared against last_env.sha256,
//      which survives a service stop; see ims.voice_reload_needed).
//
// Every Jio constant above (hosts, UA, CCS query set, device model) comes from
// ims-profiles.json; the ACS host, address, port and path are g2425g-voice's
// JIO_ACS (shared with the TR-069 client's JioFiber preset). Nothing is
// hard-coded here. A missing or malformed profile file is an error, never a silent default.
// Which P-CSCF names are Jio's is g2425g-voice's JIO_HOST_RE (ims.naptr_target,
// ims.srv_target); the run directory's files are ims.RUN.
//
// ucode has no TLS, so curl (libcurl/OpenSSL, already in the image) does every
// HTTPS leg; ucode builds the requests, parses the responses and owns the
// secrets in memory only. VERDICT (see notes): a pure-ucode HTTPS+XML+Digest
// client is impractical (no TLS in ucode); ucode+curl is the lightest native
// option and stays tiny. This code is UNTESTABLE here (no WAN, no real creds)
// and MUST be validated against a captured real CCS/ACS exchange before it is
// trusted — that is the one remaining Jio-correctness risk.
//
// SECRETS: the serial, token, TR-069 password, SIP password and MSISDN never
// reach stdout, logs, git or any process command line (curl gets them from a
// 0600 -K config). The provisioned env is written 0600.
//
// STATE (read by cortex.ims): last_ok holds the time of the last success,
// last_error the reason of the last failure (fixed text, never a secret).
//
// One run at a time: the whole run holds an exclusive lock on provision.lock
// (a manual run waits for the procd loop's run and vice versa), so the fixed
// ccs.cfg/acs.cfg names can never be swapped under another run's curl.
'use strict';

import { cursor } from 'uci';
import * as fs from 'fs';
import * as ims from 'cortex.ims';
import * as voice from 'g2425g.voice';

const RUN = ims.RUN;
const IDENTITY = '/usr/libexec/g2425g-ims/identity';
const VOICE_INIT = '/etc/init.d/g2425g-voice';
const CFGS = [ 'ccs', 'acs' ];	// curl -K config names (curl(name, ...))
let lockf = null;	// held open (locked) until the process exits

// Read the box identity (serial/token/TR-069 pw) from the identity helper.
// --reveal output is KEY=VALUE lines; held in memory, never logged.
function identity() {
	let p = fs.popen(`${IDENTITY} --reveal 2>/dev/null`);
	let out = p ? p.read('all') : ''; p?.close();
	let id = {};
	for (let line in split(out ?? '', '\n')) {
		let kv = match(line, /^([A-Z0-9_]+)=(.*)$/);
		if (kv) id[kv[1]] = kv[2];
	}
	return id;
}

// Create `path` 0600 from the start (never wider, not even briefly).
function write600(path, data) {
	fs.unlink(path);
	let f = fs.open(path, 'w', 0o600);
	if (!f) return false;
	f.write(data); f.close();
	fs.chmod(path, 0o600);
	return true;
}

// One curl request. Every option, including the secrets (user = serial:pw,
// a URL carrying the token and serial) and the UCI source addresses, goes
// into a 0600 config read with -K, so neither curl's argv nor the sh -c
// command line popen() spawns holds them (same idea as cwmp-dm.uc
// curl_args()). The config is removed as soon as curl has finished, on
// every path. Returns the response body ('' on any failure).
function curl(name, opts) {
	let cfg = `${RUN.dir}/${name}.cfg`;
	let body = '';
	if (write600(cfg, ims.curl_config({ silent: true, 'max-time': '20', ...opts }))) {
		let p = fs.popen(`curl -K ${cfg} 2>/dev/null`);
		body = p ? (p.read('all') ?? '') : '';
		p?.close();
	}
	fs.unlink(cfg);
	return body;
}

// CCS GET. `src6` is the IPv6 source in the line's /64. Returns the raw body.
function ccs_fetch(jio, id, src6, msisdn) {
	let url = ims.ccs_url(jio, id.DEVICE_TOKEN, id.DEVICE_SERIAL, msisdn);
	if (!url) return '';
	return curl('ccs', {
		globoff: true, ipv6: true, interface: src6 || null,
		'user-agent': jio.sip_invite?.user_agent, url,
	});
}

// ACS SOAP GetParameterValues for the MSISDN node, Digest auth. Returns FLN.
function acs_fln(jio, id, src4) {
	let prov = jio.provisioning;
	let acs = voice.JIO_ACS;	// host, fixed address, port, path
	let node = prov.datamodel_number_node;
	if (!node) return null;
	let env =
		'<?xml version="1.0"?>' +
		'<soap:Envelope xmlns:soap="http://schemas.xmlsoap.org/soap/envelope/" ' +
		'xmlns:cwmp="urn:dslforum-org:cwmp-1-0"><soap:Body>' +
		'<cwmp:GetParameterValues><ParameterNames soap:arrayType="xsd:string[1]">' +
		`<string>${node}</string>` +
		'</ParameterNames></cwmp:GetParameterValues></soap:Body></soap:Envelope>';
	// curl handles the 401 Digest challenge/response itself (digest).
	let body = curl('acs', {
		interface: src4 || null,
		resolve: `${acs.host}:${acs.port}:${acs.address}`,
		digest: true,
		user: `${id.DEVICE_SERIAL}:${id.TR069_PASSWORD}`,
		header: [ `Content-Type: ${prov.content_type}`, `SOAPAction: ${prov.soapaction}` ],
		data: env,
		url: voice.jio_acs_url(),
	});
	let leaf = replace(node, /^.*\./, '');
	let m = match(body, regexp(`${leaf}</Name>[^<]*<Value[^>]*>([^<]+)<`));
	return m ? m[1] : null;
}

// Parse the CCS profile XML (shape from provisioner.rs: parm name=.. value=..).
function parse_ccs(body) {
	function g(name) {
		let m = match(body, regexp(`name="${name}"[^>]*value="([^"]*)"`));
		return m ? m[1] : null;
	}
	let public_id = g('Public_User_Identity');
	if (!public_id) return null;	// provisioning not complete (OTP?/throttle)
	return {
		public_id,
		auth_user: g('Private_User_Identity') ?? g('Authentication_UserName'),
		password:  g('Authentication_Password') ?? g('Password'),	// rotates
		realm:     g('Realm') ?? g('Home_Network_Domain_Name'),
		registrar: g('Registrar') ?? g('Home_Network_Domain_Name'),
		proxy:     g('Proxy') ?? g('P-CSCF'),
	};
}

// NAPTR->SRV->AAAA discovery of the P-CSCF. Returns "host:port" or null.
function discover_pcscf(domain) {
	if (!match(domain ?? '', /^[A-Za-z0-9.-]{1,253}$/)) return null;
	let p = fs.popen(`nslookup -type=NAPTR ${domain} 2>/dev/null`);
	let out = p ? p.read('all') : ''; p?.close();
	// pick an SRV replacement target, then resolve SRV -> port + target.
	let target = ims.naptr_target(out) ?? `pcscf.${domain}`;
	let q2 = fs.popen(`nslookup -type=SRV ${target} 2>/dev/null`);
	let o2 = q2 ? q2.read('all') : ''; q2?.close();
	return ims.srv_target(o2);
}

// Every failure leaves a last_error marker newer than last_ok, so cortex.ims
// reports 'failed' instead of showing an old sip.env as ok.
// `msg` is a fixed string: never a secret.
function fail(code, msg) {
	warn(`g2425g-ims: ${msg}\n`);
	write600(RUN.error, `${msg}\n`);
	return code;
}

function run() {
	let uci = cursor();
	if (ims.settings(uci.get_all('g2425g-ims', 'main')).mode == ims.MODE_OFF)
		{ warn('g2425g-ims: mode=off, not provisioning\n'); return 0; }

	fs.mkdir(RUN.dir, 0o700);
	lockf = fs.open(RUN.lock, 'a', 0o600);
	if (!lockf || !lockf.lock('x'))
		return fail(1, 'cannot lock provision.lock');
	// A run killed mid-curl (stop/reload) can leave a config holding secrets;
	// under the lock no other run is using them, so sweep them first.
	for (let n in CFGS) fs.unlink(`${RUN.dir}/${n}.cfg`);

	let prof = ims.load_profiles();
	if (!prof) return fail(1, 'ims-profiles.json missing or malformed, not provisioning');
	let jio = prof.profiles[ims.JIO_PROFILE];

	let id = identity();
	if (!id.DEVICE_SERIAL || id.DEVICE_SERIAL == '')
		return fail(1, 'no device serial (ri unreadable and none in UCI)');
	if (!id.TR069_PASSWORD || id.TR069_PASSWORD == '')
		return fail(1, 'no TR-069/ACS password - set g2425g-ims.identity.acs_password');

	let src6 = uci.get('g2425g-ims', 'network', 'ccs_source_ipv6');
	let src4 = uci.get('g2425g-ims', 'network', 'acs_source_ipv4');
	let msisdn = uci.get('g2425g-ims', 'identity', 'msisdn') ?? '';

	// ACS first for the MSISDN if we don't have it (matches the proxy order
	// when DEVICE_MSISDN is unset).
	if (msisdn == '') msisdn = acs_fln(jio, id, src4) ?? '';

	let body = ccs_fetch(jio, id, src6, msisdn);
	let sip = parse_ccs(body);
	if (!sip) return fail(2, 'CCS did not return a SIP profile (no WAN / throttled / OTP)');

	let pcscf = discover_pcscf(jio.home_domain);
	if (pcscf) sip.proxy = pcscf;

	// Hand off to the voice generator: sip.env, our own 0600 staging file,
	// which g2425g-voice renders into pjsip (g2425g-ims handoff section).
	// No serial: the Digest username stays the CCS auth user.
	let env = ims.sip_env_text({ ...sip, msisdn, token: id.DEVICE_TOKEN });
	let had_env = fs.access(RUN.env) == true;
	if (!write600(RUN.env, env)) return fail(1, 'cannot write sip.env');
	write600(RUN.ok, `${time()}\n`);
	fs.unlink(RUN.error);
	warn('g2425g-ims: provisioned (SIP profile written 0600; secrets not logged)\n');

	// Regenerate the voice config only when the hand-off changed: a generator
	// reload, never an FXS module or PPE reload, and not hourly. stop deletes
	// sip.env but not last_env.sha256, so a g2425g-ims reload (e.g. the WAN-up
	// trigger) with unchanged credentials does not reload voice once voice
	// renders the IMS account. Until the generator renders it, the first
	// run after a stop still reloads voice once (harmless; voice also reloads
	// on WAN events).
	let sha256 = null;
	try { sha256 = require('digest').sha256; } catch (e) {}
	let hash = sha256 ? sha256(env) : null;
	let last = trim(fs.readfile(RUN.hash) ?? '');
	if (ims.voice_reload_needed({
		hash, last_hash: last != '' ? last : null, had_env,
		rendered: ims.renders_account(fs.readfile(ims.VOICE_PJSIP), ims.IMS_ID),
	}) && fs.access(VOICE_INIT, 'x'))
		system([ VOICE_INIT, 'reload' ]);
	if (hash) write600(RUN.hash, `${hash}\n`);
	else fs.unlink(RUN.hash);
	return 0;
}

exit(run());
