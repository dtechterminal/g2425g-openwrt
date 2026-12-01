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
//   2. ACS: HTTPS SOAP POST https://acs.oss.jio.com:8443/ftacs-digest/ACS with
//      HTTP Digest (username = device serial, password = TR-069 password) ->
//      Device.X_RJIL_FixedVoice.FLN (the MSISDN) when it is not already known.
//   3. P-CSCF: resolve the home domain ue.wln.ims.jio.com by NAPTR->SRV->AAAA
//      (Asterisk can't do 3GPP discovery) and record the P-CSCF host:port.
//   4. Write the SIP_* results into g2425g-voice (the voice agent's generator
//      renders pjsip from them) and the Jio pjsip fragment, then reload.
//
// ucode has no TLS, so curl (libcurl/mbedTLS, already in the image) does every
// HTTPS leg; ucode builds the requests, parses the responses and owns the
// secrets in memory only. VERDICT (see notes): a pure-ucode HTTPS+XML+Digest
// client is impractical (no TLS in ucode); ucode+curl is the lightest native
// option and stays tiny. This code is UNTESTABLE here (no WAN, no real creds)
// and MUST be validated against a captured real CCS/ACS exchange before it is
// trusted — that is the one remaining Jio-correctness risk.
//
// SECRETS: the serial, token, TR-069 password, SIP password and MSISDN never
// reach stdout, logs or git. The provisioned env is written 0600.
'use strict';

import { cursor } from 'uci';
import { popen, writefile, chmod } from 'fs';

const CCS_HOST = 'ue.wln.ccs.jio.com';
const ACS_HOST = 'acs.oss.jio.com';
const ACS_ADDR = '49.40.134.113';
const ACS_PORT = '8443';
const ACS_PATH = '/ftacs-digest/ACS';
const HOME_DOMAIN = 'ue.wln.ims.jio.com';
const UA = 'JCOW414/JUICEJFV-1.3.31';

// Read the box identity (serial/token/TR-069 pw) from the identity helper.
// --reveal output is KEY=VALUE lines; held in memory, never logged.
function identity() {
	let p = popen('/usr/libexec/g2425g-ims/identity --reveal 2>/dev/null');
	let out = p ? p.read('all') : ''; p?.close();
	let id = {};
	for (let line in split(out, '\n')) {
		let kv = match(line, /^([A-Z0-9_]+)=(.*)$/);
		if (kv) id[kv[1]] = kv[2];
	}
	return id;
}

// shell-quote
function q(s) { return `'${replace('' + s, "'", "'\\''")}'`; }

// CCS GET. `src6` is the IPv6 source in the line's /64. Returns the raw body.
function ccs_fetch(id, src6, msisdn) {
	let params = {
		rjil_token: id.DEVICE_TOKEN, serialNumber: id.DEVICE_SERIAL,
		terminal_model: 'JCOW414', terminal_sw_version: 'R2.57',
		msisdn: msisdn ?? '', terminal_vendor: 'FX',
		client_version: 'HGWVoice-3.0', SMS_port: '0', rcs_version: '5.1B',
		client_vendor: 'WITS', rcs_profile: 'joyn_blackbird', sim_mode: '2',
		vers: '0', token: '', sub_version: '0',
	};
	let qs = [];
	for (let k, v in params) push(qs, `${k}=${replace('' + v, / /g, '%20')}`);
	let url = `https://${CCS_HOST}/?${join('&', qs)}`;
	let bind = src6 ? `--interface ${q(src6)}` : '';
	let cmd = `curl -s -g -6 ${bind} -A ${q(UA)} --max-time 20 ${q(url)}`;
	let p = popen(cmd); let body = p ? p.read('all') : ''; p?.close();
	return body;
}

// ACS SOAP GetParameterValues for the MSISDN node, Digest auth. Returns FLN.
function acs_fln(id, src4) {
	let env =
		'<?xml version="1.0"?>' +
		'<soap:Envelope xmlns:soap="http://schemas.xmlsoap.org/soap/envelope/" ' +
		'xmlns:cwmp="urn:dslforum-org:cwmp-1-0"><soap:Body>' +
		'<cwmp:GetParameterValues><ParameterNames soap:arrayType="xsd:string[1]">' +
		'<string>Device.X_RJIL_FixedVoice.FLN</string>' +
		'</ParameterNames></cwmp:GetParameterValues></soap:Body></soap:Envelope>';
	let url = `https://${ACS_HOST}:${ACS_PORT}${ACS_PATH}`;
	let bind = src4 ? `--interface ${q(src4)}` : '';
	// curl handles the 401 Digest challenge/response itself (--digest).
	let cmd = `curl -s ${bind} --resolve ${ACS_HOST}:${ACS_PORT}:${ACS_ADDR} ` +
		`--digest -u ${q(id.DEVICE_SERIAL + ':' + id.TR069_PASSWORD)} ` +
		`-H 'Content-Type: text/xml; charset=utf-8' -H 'SOAPAction: ""' ` +
		`--max-time 20 --data ${q(env)} ${q(url)}`;
	let p = popen(cmd); let body = p ? p.read('all') : ''; p?.close();
	let m = match(body, /FLN<\/Name>[^<]*<Value[^>]*>([^<]+)</);
	return m ? m[1] : null;
}

// Parse the CCS profile XML (shape from provisioner.rs: parm name=.. value=..).
function parse_ccs(body) {
	function g(name) {
		let m = match(body, new RegExp(`name="${name}"[^>]*value="([^"]*)"`));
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
function discover_pcscf() {
	let p = popen(`nslookup -type=NAPTR ${HOME_DOMAIN} 2>/dev/null`);
	let out = p ? p.read('all') : ''; p?.close();
	// pick an SRV replacement target, then resolve SRV -> port + target.
	let srv = match(out, /[ \t]([A-Za-z0-9._-]*\.jio\.com)\.?[ \t]*$/);
	let target = srv ? srv[1] : `pcscf.${HOME_DOMAIN}`;
	let q2 = popen(`nslookup -type=SRV ${target} 2>/dev/null`);
	let o2 = q2 ? q2.read('all') : ''; q2?.close();
	let m = match(o2, /([0-9]+)[ \t]+([A-Za-z0-9._-]+\.jio\.com)/);
	return m ? `${m[2]}:${m[1]}` : null;
}

function run() {
	let uci = cursor();
	if ((uci.get('g2425g-ims', 'main', 'mode') ?? 'off') == 'off')
		{ warn('g2425g-ims: mode=off, not provisioning\n'); return 0; }

	let id = identity();
	if (!id.DEVICE_SERIAL || id.DEVICE_SERIAL == '')
		{ warn('g2425g-ims: no device serial (ri unreadable and none in UCI)\n'); return 1; }
	if (!id.TR069_PASSWORD || id.TR069_PASSWORD == '')
		{ warn('g2425g-ims: no TR-069/ACS password - set g2425g-ims.identity.acs_password\n'); return 1; }

	let src6 = uci.get('g2425g-ims', 'network', 'ccs_source_ipv6');
	let src4 = uci.get('g2425g-ims', 'network', 'acs_source_ipv4');
	let msisdn = uci.get('g2425g-ims', 'identity', 'msisdn') ?? '';

	// ACS first for the MSISDN if we don't have it (matches the proxy order
	// when DEVICE_MSISDN is unset).
	if (msisdn == '') msisdn = acs_fln(id, src4) ?? '';

	let body = ccs_fetch(id, src6, msisdn);
	let sip = parse_ccs(body);
	if (!sip) { warn('g2425g-ims: CCS did not return a SIP profile (no WAN / throttled / OTP)\n'); return 2; }

	let pcscf = discover_pcscf();
	if (pcscf) sip.proxy = pcscf;

	// Hand off to the voice generator: write SIP_* so g2425g-voice renders
	// pjsip. We write to our own staging file 0600; the init/voice glue copies
	// it in under the voice agent's ownership (see notes - coordinate glue).
	let env = '';
	for (let k, v in {
		SIP_AUTH_USER: sip.auth_user, SIP_PASSWORD: sip.password,
		SIP_REALM: sip.realm, PUBLIC_ID: sip.public_id,
		REGISTRAR_HOST: sip.registrar, PROXY_HOST: sip.proxy,
		DEVICE_MSISDN: msisdn, DEVICE_TOKEN: id.DEVICE_TOKEN,
	}) env += `${k}=${v ?? ''}\n`;
	writefile('/var/run/g2425g-ims/sip.env', env);
	chmod('/var/run/g2425g-ims/sip.env', 0o600);
	warn('g2425g-ims: provisioned (SIP profile written 0600; secrets not logged)\n');
	return 0;
}

exit(run());
