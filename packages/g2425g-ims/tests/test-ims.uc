// Host tests for cortex.ims pure logic. FAKE identity only.
'use strict';

import * as ims from 'cortex.ims';
import { popen } from 'fs';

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

// --- is_jio / select_profile ------------------------------------------------
ok(ims.is_jio('55836'), 'is_jio 55836');
ok(ims.is_jio('AS64049'), 'is_jio AS64049');
ok(ims.is_jio('132410'), 'is_jio 132410');
ok(!ims.is_jio('15169'), 'not jio (Google)');
ok(!ims.is_jio(null), 'not jio (null)');

ok(ims.select_profile('off', '55836', 'jio') == 'standard', 'off => standard always');
ok(ims.select_profile('auto', '55836', null) == 'jio', 'auto + jio asn => jio');
ok(ims.select_profile('auto', '15169', null) == 'standard', 'auto + non-jio => standard');
ok(ims.select_profile('auto', null, null) == 'standard', 'auto + unknown => standard (never jio)');
ok(ims.select_profile('manual', null, 'jio') == 'jio', 'manual forced jio');
ok(ims.select_profile('manual', '55836', 'standard') == 'standard', 'manual forced standard overrides asn');

// --- rewrite_number ---------------------------------------------------------
ok(ims.rewrite_number('9876543210') == '+919876543210', '10-digit => +91');
ok(ims.rewrite_number('919876543210') == '+919876543210', '12-digit 91... => +');
ok(ims.rewrite_number('+14155551234') == '+14155551234', 'intl passes through');
ok(ims.rewrite_number('123') == '+91123' || ims.rewrite_number('123') == null, '3-digit not national');
ok(ims.rewrite_number('abc') == null, 'letters rejected');
ok(ims.rewrite_number(null) == null, 'null rejected');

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
ok(index(all, 'protocol=tlsv1_2') >= 0, 'quirk: TLS 1.2 transport');
ok(index(all, 'P-Access-Network-Info)=GPON') >= 0, 'quirk: P-Access-Network-Info GPON');
ok(index(all, 'P-Preferred-Identity)=') >= 0, 'quirk: P-Preferred-Identity');
ok(index(all, 'username=FAKESERIAL0001') >= 0, 'quirk: Digest username = serial');
ok(index(all, 'allow=amr') >= 0, 'quirk: AMR offered first');
ok(index(all, '+91') >= 0, 'quirk: +91 rewrite in dialplan');
// the password must appear ONLY in the auth section, never in the summary:
ok(index(frag.auth, 'FAKEPW') >= 0, 'password in auth section');
ok(index(sprintf('%J', frag.summary), 'FAKEPW') < 0, 'password NOT in summary');

// missing-field guard
ok(ims.jio_pjsip_fragment({ auth_user: 'x' }).error != null, 'fragment rejects incomplete record');

printf("\n%d passed, %d failed\n", pass, fail);
exit(fail ? 1 : 0);
