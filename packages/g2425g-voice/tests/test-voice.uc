// Host tests for g2425g.voice: fixtures/*.json -> expected/<name>/<file>.
// Run through ./run.sh (UPDATE=1 rewrites the expected files).
'use strict';

import * as fs from 'fs';
import * as voice from 'g2425g.voice';

const dir = ARGV[0];
const update = ARGV[1] == 'update';
let failed = 0, passed = 0;

function ok(cond, what) {
	if (cond) { passed++; return; }
	failed++;
	warn(`FAIL: ${what}\n`);
}

const stock = {
	stock_indications: fs.readfile(`${dir}/fixtures/stock-indications.conf`),
	stock_asterisk: fs.readfile(`${dir}/fixtures/stock-asterisk.conf`),
	etcdir: '/var/etc/g2425g-voice/asterisk'
};

for (let f in sort(fs.lsdir(`${dir}/fixtures`))) {
	let m = match(f, /^(.*)\.json$/);
	if (!m) continue;

	let name = m[1];
	let cfg = json(fs.readfile(`${dir}/fixtures/${f}`));
	let r = voice.render(cfg, stock);
	let out = { ...r.files, 'summary.json': sprintf('%.J\n', { accounts: r.accounts, lines: r.lines, warnings: r.warnings }) };
	let edir = `${dir}/expected/${name}`;

	if (update) {
		fs.mkdir(edir);
		for (let old in fs.lsdir(edir) ?? []) fs.unlink(`${edir}/${old}`);
		for (let fn, t in out) fs.writefile(`${edir}/${fn}`, t);
		print(`updated ${name}\n`);
		continue;
	}

	let want = fs.lsdir(edir) ?? [];

	ok(length(want) == length(out), `${name}: file set (${join(',', sort(keys(out)))} vs ${join(',', sort(want))})`);
	for (let fn, t in out)
		ok(fs.readfile(`${edir}/${fn}`) == t, `${name}/${fn} differs from expected`);
}

/* the summary never carries a field value, only names */
let inv = voice.render(json(fs.readfile(`${dir}/fixtures/invalid.json`)), stock);
ok(!match(join('\n', inv.warnings), /fake|leading|bad host/), 'warnings leak a value');
ok(length(inv.accounts) == 1 && inv.accounts[0] == 'sip3', 'only the valid enabled account is rendered');

/* passwords: ';' escaped, nothing else changed */
let b = voice.render(json(fs.readfile(`${dir}/fixtures/basic.json`)), stock).files['pjsip.conf'];
ok(index(b, 'password=fake\\;pass\\word\n') >= 0, 'password escaping');
ok(index(voice.render(json(fs.readfile(`${dir}/fixtures/basic.json`)), stock).files['extensions.conf'], 'fake') < 0, 'password in dialplan');

/* field checks */
const cases = [
	[ { enabled: '1', registrar: 'a.example.invalid', user: '1000' }, [] ],
	[ { enabled: '1', registrar: '', user: '1000' }, [ 'registrar' ] ],
	[ { enabled: '0', registrar: '', user: '' }, [] ],
	[ { registrar: 'x..y' }, [ 'registrar' ] ],
	[ { registrar: '300.1.1.1' }, [ 'registrar' ] ],
	[ { registrar: '[2001:db8::1]' }, [] ],
	[ { user: '1000;x' }, [ 'user' ] ],
	[ { user: '1000\n' }, [ 'user' ] ],
	[ { auth_user: 'a@b.c' }, [] ],
	[ { password: 'a\nb' }, [ 'password' ] ],
	[ { password: 'trailing ' }, [ 'password' ] ],
	[ { password: 'p;a"s$s{w}o#rd' }, [] ],
	[ { display_name: 'A "B"' }, [ 'display_name' ] ],
	[ { display_name: 'Röhm Haus' }, [] ],
	[ { transport: 'SCTP' }, [ 'transport' ] ],
	[ { transport: 'TLS' }, [] ],
	[ { expiry: '30' }, [ 'expiry' ] ],
	[ { codec: 'alaw,ulaw' }, [] ],
	[ { codec: 'alaw speex' }, [ 'codec' ] ],
	[ { dtmf_mode: 'rfc2833' }, [ 'dtmf_mode' ] ],
	[ { registrar_port: '70000' }, [ 'registrar_port' ] ],
	[ { src_password: 'tr069', src_bogus: 'manual' }, [ 'src_bogus' ] ],
	[ { src_user: 'isp' }, [ 'src_user' ] ]
];

for (let c in cases) {
	let e = sort(keys(voice.validate_account(c[0]).errors));
	ok(join(',', e) == join(',', c[1]), `validate_account(${c[0]}) -> ${e}, want ${c[1]}`);
}

ok(voice.validate_account({ transport: 'TLS' }).value.transport == 'tls', 'transport normalised');
ok(join(',', voice.validate_account({ codec: 'ULAW, alaw ulaw' }).value.codec) == 'ulaw,alaw', 'codec normalised');
ok(voice.region_from_iso('GB') == 'uk' && voice.region_from_iso('IN') == 'in' && voice.region_from_iso('ZZ') == null, 'region from ISO');
ok(voice.region_to_iso('uk') == 'GB', 'region to ISO');
ok(voice.field_source({ source: 'tr069', src_password: 'manual' }, 'password') == 'manual', 'field source override');
ok(voice.field_source({ source: 'tr069' }, 'user') == 'tr069', 'field source default');
ok(voice.field_source({}, 'user') == 'manual', 'field source fallback');
ok(length(voice.validate_main({ rtp_start: '20000', rtp_end: '10000' }).errors) == 1, 'rtp range');
ok(voice.validate_line({ callerid_number: '12a' }).errors.callerid_number != null, 'line callerid number');

if (!update)
	print(`g2425g-voice: ${passed} passed, ${failed} failed\n`);
exit(failed ? 1 : 0);
