// Host tests for cortex.ims pure logic. FAKE identity only.
'use strict';

import * as ims from 'cortex.ims';
import * as voice from 'g2425g.voice';
import { popen, readfile } from 'fs';

let pass = 0, fail = 0;
function ok(cond, name) {
	if (cond) { pass++; }
	else { fail++; printf("NOT OK  %s\n", name); }
}

// md5 shim for the host (no digest.so): shell out to md5sum.
function md5_of(s) {
	let q = popen(`printf '%s' '${replace(s, "'", "'\\''")}' | md5sum | cut -d' ' -f1`);
	let hex = trim(q.read("all")); q.close();
	return hex;
}

// --- ims-profiles.json (single owner of the Jio constants) ------------------
// ARGV[0] is the tests dir (run.sh passes it); load the shipped source file.
const PROF = ims.load_profiles(`${ARGV[0]}/../files/ims-profiles.json`);
ok(PROF != null, 'load_profiles reads files/ims-profiles.json');
ok(sprintf('%J', ims.load_profiles()) == sprintf('%J', PROF), 'load_profiles: the default is the file next to ims.uc');
ok(ims.load_profiles(`${ARGV[0]}/does-not-exist.json`) == null, 'load_profiles: missing file => null');
ok(ims.load_profiles(`${ARGV[0]}/run.sh`) == null, 'load_profiles: malformed file => null');
// the Jio ASNs are g2425g-voice's (numbers); profiles.json has no copy
const ASNS = voice.PROVIDERS?.jio?.asns;
ok(type(ASNS) == 'array' && length(ASNS) > 0, 'Jio ASNs from g2425g-voice PROVIDERS');
ok(PROF?.jio_asns == null && PROF?._comment_asn == null, 'profiles.json: no ASN list of its own (voice.uc PROVIDERS owns it)');
ok(ims.is_jio('55836', [ '55836' ]) && ims.is_jio(55836, [ 55836 ]), 'is_jio: string or number lists');
const JIO = PROF?.profiles?.jio;
ok(sprintf('%J', sort(keys(PROF?.profiles ?? {}))) == sprintf('%J', sort([ ims.DEFAULT_PROFILE, ims.JIO_PROFILE ])),
	'profile ids: the keys of ims-profiles.json');
ok(JIO?.number == null, 'ims-profiles.json: no number rule of its own (g2425g-voice IN_NATIONAL)');

// --- settings: the UCI main defaults ------------------------------------------
ok(ims.MODE_OFF == 'off' && ims.DEFAULT_MODE == ims.MODE_OFF && ims.DEFAULT_PROFILE == 'standard' && ims.JIO_PROFILE == 'jio',
	'mode and profile vocabulary');
ok(sprintf('%J', ims.settings(null)) == sprintf('%J', { mode: 'off', profile: 'standard', asn_source: 'none', wan_interface: 'wan', interval: 3600 }),
	'settings: unset => defaults');
ok(sprintf('%J', ims.settings({ '.name': 'main', mode: 'auto', profile: 'jio', asn_source: 'cymru', wan_interface: 'wan6', interval: '600' })) ==
	sprintf('%J', { mode: 'auto', profile: 'jio', asn_source: 'cymru', wan_interface: 'wan6', interval: 600 }), 'settings: set values kept');
ok(ims.settings({ interval: '86401' }).interval == ims.DEFAULT_INTERVAL, 'settings: interval normalised');
// the shipped config: its values are the defaults; the commented ones are
// what unset means (interval, the hand-off account and line)
{
	let conf = readfile(`${ARGV[0]}/../files/g2425g-ims.config`), sec = null, c = {};
	for (let l in split(conf, '\n')) {
		let m = match(l, /^config [a-z]+ '([a-z]+)'$/);
		if (m) { sec = m[1]; c[sec] = {}; continue; }
		m = match(l, /^\t#?option ([a-z_]+) '(.*)'$/);
		if (m && sec) c[sec][m[1]] = m[2];
	}
	for (let k, v in ims.MAIN_DEFAULTS)
		ok(c.main?.[k] == v, `config: main.${k} is the default (${c.main?.[k]})`);
	ok(+c.main?.interval == ims.DEFAULT_INTERVAL && match(conf, /\n\t#option interval /), 'config: interval unset, documented as the default');
	ok(c.handoff?.voice_account == voice.IMS_HANDOFF.account && c.handoff?.line == voice.IMS_HANDOFF.line &&
		match(conf, /\n\t#option voice_account /) && match(conf, /\n\t#option line /),
		'config: hand-off unset, documented as g2425g-voice IMS_HANDOFF');
}

// --- is_jio / select_profile ------------------------------------------------
ok(ims.is_jio('55836', ASNS), 'is_jio 55836');
ok(ims.is_jio('AS64049', ASNS), 'is_jio AS64049');
ok(ims.is_jio('132410', ASNS), 'is_jio 132410');
ok(!ims.is_jio('15169', ASNS), 'not jio (Google)');
ok(!ims.is_jio(null, ASNS), 'not jio (null)');
ok(!ims.is_jio('55836', null), 'no ASN list => never jio');

ok(ims.select_profile('off', '55836', 'jio', ASNS) == 'standard', 'off => standard always');
ok(ims.select_profile('auto', '55836', null, ASNS) == 'jio', 'auto + jio asn => jio');
ok(ims.select_profile('auto', '15169', null, ASNS) == 'standard', 'auto + non-jio => standard');
ok(ims.select_profile('auto', null, null, ASNS) == 'standard', 'auto + unknown => standard (never jio)');
ok(ims.select_profile('auto', '55836', null, null) == 'standard', 'auto + no ASN list => standard');
ok(ims.select_profile('manual', null, 'jio', ASNS) == 'jio', 'manual forced jio');
ok(ims.select_profile('manual', '55836', 'standard', ASNS) == 'standard', 'manual forced standard overrides asn');

// --- ccs_url: the CCS query set comes from profiles.json, in proxy order ----
let url = ims.ccs_url(JIO, '<urn:uuid:T>', 'FAKESERIAL0001', '');
ok(url == 'https://ue.wln.ccs.jio.com/?rjil_token=<urn:uuid:T>&serialNumber=FAKESERIAL0001' +
	'&terminal_model=JCOW414&terminal_sw_version=R2.57&msisdn=&terminal_vendor=FX' +
	'&client_version=HGWVoice-3.0&SMS_port=0&rcs_version=5.1B&client_vendor=WITS' +
	'&rcs_profile=joyn_blackbird&sim_mode=2&vers=0&token=&sub_version=0', `ccs_url matches the proxy query (${url})`);
ok(ims.ccs_url({}, 't', 's', '') == null, 'ccs_url: no provisioning block => null');
ok(JIO?.sip_invite?.user_agent == 'JCOW414/JUICEJFV-1.3.31', 'profile: UA');
ok(ims.valid_ipv4(voice.JIO_ACS.address) && type(voice.JIO_ACS.port) == 'int', 'voice.JIO_ACS: ipv4 address and a port');
ok(voice.jio_acs_url() == 'https://acs.oss.jio.com:8443/ftacs-digest/ACS', `voice.jio_acs_url (${voice.jio_acs_url()})`);
ok(JIO?.provisioning?.acs_host == null && JIO?.provisioning?.acs_address == null && JIO?.provisioning?.acs_path == null,
	'profile: no copy of the ACS host, address or path (voice.JIO_ACS owns them)');
ok(JIO?.device?.model == voice.JIO_ONT.model_name && JIO?.device?.sw_ver == voice.JIO_ONT.software_version,
	'profile: device model and software version match voice.JIO_ONT');
ok(JIO?.provisioning?.datamodel_number_node == 'Device.X_RJIL_FixedVoice.FLN', 'profile: FLN node');
ok(JIO?.home_domain == 'ue.wln.ims.jio.com', 'profile: home domain');

// --- curl_config: secrets go into the -K file, JSON-quoted ------------------
let cc = ims.curl_config({ silent: true, interface: null, digest: false,
	user: 'SER:p"w\\x', header: [ 'A: 1', 'B: 2' ], url: 'https://h/?a=<x>&b=1' });
ok(cc == 'silent\nuser = "SER:p\\"w\\\\x"\nheader = "A: 1"\nheader = "B: 2"\nurl = "https://h/?a=<x>&b=1"\n',
	`curl_config renders flags, repeats and quoted values (${cc})`);

// --- shell-safe input validation --------------------------------------------
ok(ims.valid_ifname('wan') && ims.valid_ifname('wan_6') && ims.valid_ifname('pon0.100'), 'valid_ifname accepts names');
ok(!ims.valid_ifname('wan;reboot') && !ims.valid_ifname('') && !ims.valid_ifname('a b') &&
	!ims.valid_ifname('abcdefghijklmnop') && !ims.valid_ifname(null), 'valid_ifname rejects shell/overlong');
ok(ims.valid_ipv4('192.0.2.1') && ims.valid_ipv4('198.51.100.254') && ims.valid_ipv4('0.0.0.0') && ims.valid_ipv4('255.255.255.255'), 'valid_ipv4 accepts dotted quads');
ok(!ims.valid_ipv4('256.1.1.1') && !ims.valid_ipv4('1.2.3') && !ims.valid_ipv4('1.2.3.4;id') &&
	!ims.valid_ipv4('2001:db8::1') && !ims.valid_ipv4(null), 'valid_ipv4 rejects junk');

// --- provisioning_state: no stale 'ok' --------------------------------------
const H = 3600, NOW = 100000;
function ps(o) { return ims.provisioning_state({ mode: 'manual', env: null, ok: null, err: null, now: NOW, interval: H, consumed: false, ...o }); }
ok(ps({ mode: 'off', env: NOW, ok: NOW }) == 'idle', 'prov: off => idle');
ok(ps({}) == 'waiting', 'prov: nothing yet => waiting');
ok(ps({ err: NOW }) == 'failed', 'prov: only error => failed');
ok(ps({ env: NOW - 10, ok: NOW - 10, err: NOW }) == 'failed', 'prov: error newer than ok => failed (old sip.env not ok)');
ok(ps({ env: NOW - 10, ok: NOW - 10 }) == 'staged', 'prov: fresh but unconsumed => staged');
ok(ps({ env: NOW - 10, ok: NOW - 10, consumed: true }) == 'ok', 'prov: fresh + consumed => ok');
ok(ps({ env: NOW - 10, ok: NOW - 10, err: NOW - 100, consumed: true }) == 'ok', 'prov: older error ignored');
ok(ps({ env: NOW - 3 * H, ok: NOW - 3 * H, consumed: true }) == 'stale', 'prov: older than 2x interval => stale');
ok(ps({ ok: NOW - 10 }) == 'waiting', 'prov: last_ok without sip.env => waiting');

// --- reprovision_interval: one rule for init loop and stale threshold -------
ok(ims.reprovision_interval(null) == 3600, 'interval: unset => 3600');
ok(ims.reprovision_interval('600') == 600, 'interval: 600');
ok(ims.reprovision_interval(7200) == 7200, 'interval: number 7200');
ok(ims.reprovision_interval('300') == 300 && ims.reprovision_interval('86400') == 86400, 'interval: bounds');
ok(ims.reprovision_interval('299') == 3600 && ims.reprovision_interval('86401') == 3600, 'interval: out of range => 3600');
ok(ims.reprovision_interval('0600') == 3600 && ims.reprovision_interval('-600') == 3600 &&
	ims.reprovision_interval('1e4') == 3600 && ims.reprovision_interval('600 ') == 3600 &&
	ims.reprovision_interval('') == 3600 && ims.reprovision_interval('abc') == 3600, 'interval: junk => 3600');
ok(ps({ env: NOW - 3 * H, ok: NOW - 3 * H, consumed: true, interval: ims.reprovision_interval('7200') }) == 'ok',
	'prov: stale threshold follows the UCI interval');

// --- renders_account / voice_reload_needed ----------------------------------
ok(ims.renders_account('[ims-jio]\ntype=endpoint\n', 'ims-jio'), 'renders: section at start');
ok(ims.VOICE_PJSIP == `${voice.ETC_DIR}/pjsip.conf`, 'VOICE_PJSIP: in g2425g-voice ETC_DIR');
ok(ims.renders_account('; hdr\n[sip0]\n\n[ims-jio]\ntype=aor\n', 'ims-jio'), 'renders: section later');
ok(!ims.renders_account('[ims-jio-x]\n[xims-jio]\n', 'ims-jio'), 'renders: no prefix/suffix match');
ok(!ims.renders_account(null, 'ims-jio'), 'renders: no file => false');
ok(ims.IMS_ID == 'ims-jio' && ims.IMS_ID == voice.IMS_ENDPOINT && ims.IMS_AUTH == 'ims-jio-auth', 'IMS_ID is g2425g-voice IMS_ENDPOINT');
ok(ims.reprovision_interval('600') == voice.ims_interval('600') && ims.DEFAULT_INTERVAL == voice.IMS_INTERVAL.default,
	'interval: g2425g-voice ims_interval()');
function vr(o) { return ims.voice_reload_needed({ hash: 'h1', last_hash: 'h1', had_env: true, rendered: true, ...o }); }
ok(!vr({}), 'reload: unchanged => no');
ok(vr({ last_hash: 'h0' }), 'reload: credentials changed => yes');
ok(vr({ last_hash: null }), 'reload: first hand-off => yes');
ok(vr({ hash: null }), 'reload: no hash available => yes');
ok(!vr({ had_env: false }), 'reload: after stop, unchanged, voice still renders ims-jio => no');
ok(vr({ had_env: false, rendered: false }), 'reload: after stop, voice lost ims-jio => yes');
ok(!vr({ rendered: false }), 'reload: env kept, unchanged, voice not rendering => no (not hourly)');

// --- registration_state: keyed on ims-jio only ------------------------------
ok(ims.registration_state(null, 'ims-jio') == 'unknown', 'reg: no asterisk answer => unknown');
ok(ims.registration_state({ sip0: { state: 'registered' } }, 'ims-jio') == 'unregistered', 'reg: other account registered => not ims');
ok(ims.registration_state({ 'ims-jio': { state: 'registered' } }, 'ims-jio') == 'registered', 'reg: ims-jio registered');
ok(ims.registration_state({ 'ims-jio': { state: 'Rejected' } }, 'ims-jio') == 'unregistered', 'reg: ims-jio rejected');

// --- India's numbers: g2425g-voice in_national() and the ims-out dialplan --
{
	// a fake national number of IN_NATIONAL.digits digits
	let nat = replace(sprintf(`%${voice.IN_NATIONAL.digits}s`, ''), / /g, '5'), cc = voice.IN_NATIONAL.cc;
	ok(voice.in_national(`+${cc}${nat}`) == nat && voice.in_national(`${cc}${nat}`) == nat &&
		voice.in_national(nat) == nat && voice.in_national(`+1${nat}`) == `+1${nat}`,
		'in_national (g2425g-voice): +CC/CC + national digits -> the digits');
}

// --- run directory and the sip.env hand-off ---------------------------------
ok(ims.RUN.dir == voice.IMS_RUN_DIR && ims.RUN.env == voice.SIP_ENV && index(ims.RUN.ok, `${voice.IMS_RUN_DIR}/`) == 0,
	'RUN: g2425g-voice IMS_RUN_DIR and SIP_ENV');
{
	// the provisioner's values (no serial): byte for byte what it wrote
	// before sip_env_text() (fixed key order, the hash in last_env.sha256)
	let vals = { public_id: 'fakeuser@ims.example.net', auth_user: 'fakeuser', password: 'FAKEPW',
		realm: 'ims.example.net', registrar: 'pcscf.example.net:5061', proxy: '[2001:db8::1]:5061',
		msisdn: '', token: null };
	let want = 'SIP_AUTH_USER=fakeuser\nSIP_PASSWORD=FAKEPW\nSIP_REALM=ims.example.net\n' +
		'PUBLIC_ID=fakeuser@ims.example.net\nREGISTRAR_HOST=pcscf.example.net:5061\nPROXY_HOST=[2001:db8::1]:5061\n' +
		'DEVICE_MSISDN=\nDEVICE_TOKEN=\n';
	let env = ims.sip_env_text(vals);
	ok(env == want, `sip.env text unchanged (${env})`);
	ok(index(ims.sip_env_text({ ...vals, serial: 'S' }), 'DEVICE_SERIAL=S\n') > 0, 'sip.env: serial only when given');
	let back = voice.parse_sip_env(env);
	ok(sprintf('%J', sort(keys(back))) == sprintf('%J', sort(filter(voice.SIP_ENV_KEYS, (k) => k != 'DEVICE_SERIAL'))),
		'sip.env: g2425g-voice reads back its keys');
}

// --- P-CSCF discovery: Jio's names only (g2425g-voice JIO_HOST_RE) ----------
ok(ims.naptr_target('Server:\t\t192.0.2.53\n\nims.jio.com\tnaptr = 10 50 "s" "SIPS+D2T" "" _sips._tcp.pcscf.jio.com\n\n') == '_sips._tcp.pcscf.jio.com',
	'naptr_target: the replacement on its line (output ends in blank lines)');
ok(ims.naptr_target('x\tnaptr = 10 50 "s" "SIPS+D2T" "" _sips._tcp.pcscf.example.net\n') == null, 'naptr_target: not Jio => null');
ok(ims.naptr_target('x\tnaptr = 10 50 "s" "SIPS+D2T" "" pcscf.notjio.com.\n') == null, 'naptr_target: a name ending in jio.com is not Jio');
ok(ims.srv_target('_sips._tcp.pcscf.jio.com\tservice = 10 50 5061 pcscf1.jio.com.\n') == 'pcscf1.jio.com:5061', 'srv_target: target:port');
ok(ims.srv_target('_sips._tcp.x\tservice = 10 50 5061 pcscf1.example.net\n') == null, 'srv_target: not Jio => null');
ok(ims.srv_target(null) == null && ims.naptr_target('') == null, 'discovery: no answer => null');

// --- codec line for status (g2425g-voice PROVIDERS.jio) --------------------
ok(ims.codec_summary('jio') == 'EVS > AMR-WB > AMR-NB > G.711 (IMS) <-> G.711 (FXS)', `codec_summary jio (${ims.codec_summary('jio')})`);
ok(ims.codec_summary('standard') == 'G.711', 'codec_summary standard');

// --- device_token (md5 vector from proxy config.rs) -------------------------
// md5("test") = 098f6bcd4621d373cade4e832627b4f6
let tok = ims.device_token('test', md5_of);
ok(tok == '<urn:uuid:098F6BCD-4621-D373-CADE-4E832627B4F6>', `device_token vector (got ${tok})`);
ok(ims.device_token('', md5_of) == null, 'device_token empty => null');

// --- masking (never reveal) -------------------------------------------------
ok(ims.mask('s3cr3tpw') == '(set, 8 chars)', 'mask hides value');
ok(ims.mask('') == '(unset)', 'mask unset');
ok(index(ims.mask('supersecret'), 'supersecret') < 0, 'mask leaks nothing');
let mm = ims.mask_msisdn('+919876543210');
ok(substr(mm, -2) == '10' && index(mm, '9876') < 0, `mask_msisdn keeps last2 only (${mm})`);

// --- jio_pjsip_fragment: Jio quirk conformance ------------------------------
// FAKE provisioned record.
let frag = ims.jio_pjsip_fragment({
	serial: 'FAKESERIAL0001', token: '<urn:uuid:AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE>',
	auth_user: '919000000000', password: 'FAKEPW', realm: 'ims.jio.test',
	public_id: '+919000000000@ims.jio.test',
	registrar: 'pcscf.example.test:5061', proxy: '[2001:db8::1]:5061',
	msisdn: '+919000000000', bind_ipv6: '2001:db8::2',
});
ok(frag.error == null, `fragment builds (${frag.error})`);

let all = frag.transport + frag.endpoint + frag.aor + frag.auth + frag.registration + frag.dialplan;
// Each Jio expectation must appear in the generated Asterisk config:
ok(index(all, 'sdp_owner=JioCall') >= 0, 'quirk: o=JioCall via sdp_owner');
ok(index(all, '+g.3gpp.icsi-ref="urn%3Aurn-7%3A3gpp-service.ims.icsi.mmtel"') >= 0, 'quirk: icsi-ref (encoded)');
ok(index(all, '+sip.instance="<urn:uuid:AAAAAAAA') >= 0, 'quirk: +sip.instance token');
ok(index(all, 'contact_header_params=') >= 0, 'quirk: contact_header_params carries the tags');
ok(index(all, 'cipher=AES128-SHA256') >= 0, 'quirk: legacy TLS cipher');
ok(index(frag.transport, '\nprotocol=tls\n') > 0 && index(all, 'protocol=tlsv') < 0, 'transport: protocol=tls (Asterisk takes udp/tcp/tls/ws/wss only)');
ok(index(frag.transport, `\nmethod=${ims.tls_method(JIO.tls.min_version, JIO.tls.max_version)}\n`) > 0, 'transport: method= from the profile\'s TLS versions');
// the CA bundle is g2425g-voice's
ok(voice.CA_BUNDLE != null && index(frag.transport, `\nverify_server=yes\nallow_wildcard_certs=yes\nca_list_file=${voice.CA_BUNDLE}\n`) > 0 &&
	index(frag.transport, 'ca_list_path') < 0, 'transport: server certificate checked against the CA bundle file');
ok(frag.summary.tls_method == ims.tls_method(JIO.tls.min_version, JIO.tls.max_version) && frag.summary.verify_server === true, 'summary: TLS method and certificate check');
// ';' starts a comment in pjsip.conf: the ;lr and the Contact parameters stay escaped
// every URI that goes out through the TLS transport says ;transport=tls
// (a plain sip:host:port is UDP to pjsip, which the TLS transport refuses)
ok(index(frag.endpoint, 'outbound_proxy=sip:[2001:db8::1]:5061\\;transport=tls\\;lr\n') >= 0 &&
	index(frag.registration, 'outbound_proxy=sip:[2001:db8::1]:5061\\;transport=tls\\;lr\n') >= 0,
	'transport: outbound_proxy says ;transport=tls and keeps ;lr (escaped)');
ok(index(frag.registration, 'server_uri=sip:pcscf.example.test:5061\\;transport=tls\n') >= 0,
	'transport: server_uri says ;transport=tls (escaped), so the Contact is TLS too');
ok(match(frag.endpoint, /[^\\];/) == null, 'escaping: no bare ; in the endpoint');
ok(index(frag.registration, '"\\;+g.3gpp.icsi-ref=') > 0 && match(frag.registration, /[^\\];/) == null, 'escaping: no bare ; in the registration');
ok(index(all, 'P-Access-Network-Info)=GPON') >= 0, 'quirk: P-Access-Network-Info GPON');
ok(index(all, 'P-Preferred-Identity)=') >= 0, 'quirk: P-Preferred-Identity');
ok(index(all, 'username=FAKESERIAL0001') >= 0, 'quirk: Digest username = serial');
ok(index(frag.endpoint, 'disallow=all\n' + join('', map(voice.PROVIDERS.jio.codecs, (c) => `allow=${voice.ASTERISK_CODEC[c] ?? c}\n`))) >= 0,
	'codecs: no list => g2425g-voice PROVIDERS.jio.codecs (EVS first)');
{
	let wb = ims.jio_pjsip_fragment({
		auth_user: '919000000000', password: 'FAKEPW', public_id: '+919000000000@ims.jio.test',
		registrar: 'pcscf.example.test:5061', proxy: '[2001:db8::1]:5061',
		codecs: [ 'evs', 'amr-wb', 'amr', 'ulaw', 'alaw' ]
	});
	ok(index(wb.endpoint, 'disallow=all\nallow=evs\nallow=amr-wb\nallow=amr\nallow=ulaw\nallow=alaw\n') >= 0,
		'codecs: the caller\'s offer order (EVS, AMR-WB, AMR-NB, G.711)');
}
ok(index(frag.dialplan, `\${LEN(\${NUM})} = ${voice.IN_NATIONAL.digits}]?+${voice.IN_NATIONAL.cc}\${NUM}:`) >= 0,
	'dialplan: national numbers get +CC (g2425g-voice IN_NATIONAL)');
ok(index(frag.endpoint, `\ncontext=${voice.IMS_CONTEXT.incoming}\n`) > 0 && index(frag.dialplan, `[${voice.IMS_CONTEXT.outgoing}]\n`) == 0 &&
	substr(frag.endpoint, 0, length(ims.IMS_ID) + 2) == `[${ims.IMS_ID}]` && index(frag.dialplan, `@${ims.IMS_ID})`) > 0,
	'names: g2425g-voice IMS_ENDPOINT and IMS_CONTEXT');
// the password must appear ONLY in the auth section, never in the summary:
ok(index(frag.auth, 'FAKEPW') >= 0, 'password in auth section');
ok(index(sprintf('%J', frag.summary), 'FAKEPW') < 0, 'password NOT in summary');

// missing-field guard
ok(ims.jio_pjsip_fragment({ auth_user: 'x' }).error != null, 'fragment rejects incomplete record');

// the wire values come from ims-profiles.json: none => nothing rendered
{
	let rec = { auth_user: 'fakeuser', password: 'FAKEPW', public_id: 'fakeuser@ims.example.net',
		registrar: 'pcscf.example.net:5061', proxy: 'pcscf.example.net:5068' };
	let e1 = ims.jio_pjsip_fragment(rec, { ...JIO, tls: { min_version: '1.2' } });
	ok(e1.error == 'ims-profiles.json has no Jio cipher' && e1.transport == null, `profile without the cipher => error (${e1.error})`);
	let e2 = ims.jio_pjsip_fragment(rec, { ...JIO, sip_invite: { ...JIO.sip_invite, headers: {} } });
	ok(e2.error == 'ims-profiles.json has no Jio headers', `profile without INVITE headers => error (${e2.error})`);
	let alt = ims.jio_pjsip_fragment(rec, { ...JIO, sdp: { owner_username: 'Example' }, tls: { cipher_openssl: 'X', min_version: '1.3' } });
	ok(index(alt.endpoint, '\nsdp_owner=Example\n') > 0 && index(alt.transport, '\ncipher=X\nmethod=tlsv1_3\n') > 0,
		'fragment renders the profile\'s values');
	let pin = ims.jio_pjsip_fragment(rec, { ...JIO, tls: { ...JIO.tls, max_version: '1.2' } });
	ok(index(pin.transport, '\nprotocol=tls\n') > 0 && index(pin.transport, '\nmethod=tlsv1_2\n') > 0, 'profile max_version 1.2 pins TLS 1.2');
	let nov = ims.jio_pjsip_fragment(rec, { ...JIO, tls: { ...JIO.tls, verify_server: false } });
	ok(index(nov.transport, '\nverify_server=no\n') > 0 && index(nov.transport, 'ca_list_file') < 0 && nov.summary.verify_server === false,
		'profile verify_server false: no certificate check');
	let old_tls = ims.jio_pjsip_fragment(rec, { ...JIO, tls: { ...JIO.tls, min_version: '1.1' } });
	ok(old_tls.error == 'ims-profiles.json has no Jio tls' && old_tls.transport == null, `profile with a TLS version pjsip cannot say => error (${old_tls.error})`);
}

// --- tls_method: the profile's TLS versions -> pjsip method= ---------------
// sslv23 is pjproject's "every version" (OpenSSL 3 keeps TLS 1.2 and 1.3);
// never 'default'/'unspecified' (TLS 1.0 only in pjsip)
{
	const ANY = voice.SIP_TLS_METHOD;
	ok(ANY != null, 'tls_method: g2425g-voice exports SIP_TLS_METHOD');
	ok(ims.tls_method('1.2') == ANY && ims.tls_method('1.2', '1.3') == ANY, 'tls_method: 1.2 and up => TLS 1.2 and 1.3');
	ok(ims.tls_method('1.2', '1.2') == 'tlsv1_2', 'tls_method: 1.2 only');
	ok(ims.tls_method('1.3') == 'tlsv1_3' && ims.tls_method('1.3', '1.3') == 'tlsv1_3', 'tls_method: 1.3 only');
	ok(ims.tls_method('1.0') == null && ims.tls_method('1.1') == null && ims.tls_method(null) == null &&
	   ims.tls_method('1.3', '1.2') == null && ims.tls_method('1.2', '1.1') == null, 'tls_method: anything else => null');
}

// --- golden: the Jio fragment is byte for byte what it was (tests/golden) ---
{
	const CASES = [
		[ 'full', { serial: 'FAKESERIAL0001', token: '<urn:uuid:AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE>',
			auth_user: 'fakeuser', password: 'FAKEPW', realm: 'ims.example.net',
			public_id: 'fakeuser@ims.example.net', registrar: 'pcscf.example.net:5061', proxy: '[2001:db8::1]:5061',
			msisdn: '+910000000', bind_ipv6: '2001:db8::2', codecs: [ 'evs', 'amr-wb', 'amr', 'alaw', 'ulaw' ] } ],
		[ 'no-token', { auth_user: 'fakeuser', password: 'FAKEPW', public_id: 'fakeuser@ims.example.net',
			registrar: 'pcscf.example.net:5061', proxy: 'pcscf.example.net:5068', codecs: [ 'amr', 'alaw', 'ulaw' ] } ]
	];
	let out = '';
	for (let c in CASES) {
		let f = ims.jio_pjsip_fragment(c[1]);
		out += `=== ${c[0]}\n`;
		for (let k in [ 'transport', 'endpoint', 'aor', 'auth', 'registration', 'dialplan' ])
			out += `--- ${k}\n${f[k]}`;
		out += sprintf('--- summary\n%J\n', f.summary);
	}
	let want = readfile(`${ARGV[0]}/golden/jio-fragment.txt`);
	ok(want != null && out == want, 'golden: Jio pjsip/dialplan fragment unchanged');
	if (want != null && out != want)
		printf('%s', out);
}

printf("\n%d passed, %d failed\n", pass, fail);
exit(fail ? 1 : 0);
