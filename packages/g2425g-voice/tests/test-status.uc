// Host test of the cortex.voice rpcd plugin's status (files/cortex-voice.uc)
// with stub uci, ubus and fs modules (stubs/): a router whose phone service
// runs, with one SIP account. Checks what the UI reads from it and records
// the commands one status call runs.
//   ucode -L stubs -L <mods> test-status.uc <plugin> <fake root>
'use strict';

import * as fs from 'fs';

const plugin = ARGV[0];
const root = ARGV[1];
let failed = 0, passed = 0;

function ok(cond, what) {
	if (cond) { passed++; return; }
	failed++;
	warn(`FAIL: ${what}\n`);
}

/* the files of a running phone service (fs.writefile: under the fake root) */
for (let d in [ '/usr/sbin', '/etc/init.d', '/var/run/asterisk', '/var/run/g2425g-voice',
		'/usr/lib/asterisk/modules', '/var/etc/g2425g-voice/asterisk', '/dev',
		'/proc/1', '/proc/1234', '/proc/self' ]) {
	let p = '';

	for (let c in split(substr(d, 1), '/'))
		fs.mkdir(p = `${p}/${c}`, 0755);
}
for (let f in [ '/usr/sbin/asterisk', '/etc/init.d/g2425g-voice', '/var/run/asterisk/asterisk.ctl',
		'/var/etc/g2425g-voice/asterisk/pjsip.conf', '/dev/en75xx-fxs0' ])
	fs.writefile(f, '');
for (let m in [ 'codec_ulaw.so', 'codec_alaw.so', 'codec_amr.so', 'codec_amrwb.so', 'res_srtp.so', 'cdr_custom.so' ])
	fs.writefile(`/usr/lib/asterisk/modules/${m}`, 'x');
fs.writefile('/var/run/g2425g-voice/render.json', sprintf('%J', {
	state: 'generated', lan_ip: '192.0.2.1', webphone: true,
	codecs: { sip0: { codecs: [ 'amrwb', 'amr', 'alaw', 'ulaw' ], auto: true, provider: 'jio' } }
}));
/* the processes: init and Asterisk (no easycwmpd) */
fs.writefile('/proc/1/comm', 'procd\n');
fs.writefile('/proc/1234/comm', 'asterisk\n');
fs.writefile('/proc/self/comm', 'ucode\n');
fs.writefile('/var/run/g2425g-voice/state.json', sprintf('%J', { state: 'running', time: 1 }));

global.UCI = {
	'g2425g-voice': {
		main: { '.type': 'main', enabled: '1', region: 'in' },
		webphone: { '.type': 'webphone', enabled: '1' },
		sip0: { '.type': 'account', enabled: '1', registrar: 'sip.example.net', user: '5550100', password: 'x' },
		line0: { '.type': 'line' }
	}
};
global.UBUS = {
	'network.interface dump': { interface: [ { interface: 'wan', proto: 'pppoe', up: true, 'ipv4-address': [ { address: '203.0.113.5' } ] } ] },
	'service list': { 'g2425g-voice': { instances: { asterisk: { running: true, pid: 1234 } } } }
};
global.POPEN = {
	'/usr/sbin/asterisk -rx "pjsip show registrations" 2>/dev/null':
		' sip0/sip:sip.example.net:5060                        sip0                        Registered        (exp. 3500s)\n',
	'/usr/sbin/asterisk -rx "http show status" 2>/dev/null': '/ws => Asterisk HTTP WebSocket\n'
};
global.system = function(cmd) { push(global.SPAWNS, cmd); return 0; };

const methods = loadfile(plugin)()['cortex.voice'];
const st = methods.status.call({ args: {} });

/* the UI's lists come from the router */
let cat = st.catalog;

ok(type(cat?.codecs) == 'array' && length(cat.codecs) == 11, 'status.catalog.codecs: every codec');
ok(cat?.codecs?.[0]?.id == 'evs' && cat.codecs[0].installed === false, 'status.catalog: EVS not installed');
ok(cat?.codecs?.[1]?.id == 'amrwb' && cat.codecs[1].installed === true, 'status.catalog: AMR-WB installed');
ok(length(cat?.providers ?? []) == 3 && length(cat?.regions ?? []) > 30, 'status.catalog: providers and regions');
ok(st.codecs?.ulaw === true && st.codecs?.evs === false, 'status.codecs: the installed map (older UIs read it)');
ok(st.accounts?.[0]?.offer?.provider_label == 'Jio', 'status: offer with the provider label');
ok(st.accounts?.[0]?.registration?.state == 'registered', 'status: registration from Asterisk');
ok(st.webphone?.websocket === true && st.webphone?.srtp === true, 'status: web phone websocket and SRTP');
ok(st.voice?.asterisk?.running === true && st.service?.running === true, 'status: Asterisk running');
ok(st.voice?.interfaces?.[0]?.name == 'wan', 'status: SIP interfaces');
ok(st.cwmp?.running === false, 'status: CWMP client not running');

const n = length(global.SPAWNS);

/* Asterisk's own answers need its CLI (4); the process checks do not */
ok(length(filter(global.SPAWNS, (c) => match(c, /^pidof /))) == 0, 'status: no pidof (processes from /proc)');
ok(n <= 4, `status: at most 4 commands (${n})`);

print(`status: ${n} commands: ${join(' | ', global.SPAWNS)}\n`);
print(`status: ${length(global.UBUS_CALLS)} ubus calls: ${join(', ', global.UBUS_CALLS)}\n`);
print(`g2425g-voice status: ${passed} passed, ${failed} failed\n`);
exit(failed ? 1 : 0);
