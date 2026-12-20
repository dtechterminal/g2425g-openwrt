// Host test of the renderer (files/cwmp-render.uc): the real script under
// a scratch root with the stub uci/ubus modules (tests/stubs); checks its
// JSON summary and the easycwmp config it writes. Run through ./run.sh.
//   ucode test-render.uc <ucode> <"-L ... -L ..."> <cwmp-render.uc> <scratch>
// (G2425G_CWMP_TEST_ROOT=<scratch> in the environment)
'use strict';

import * as fs from 'fs';

const UCODE = ARGV[0], LIBARGS = ARGV[1], RENDER = ARGV[2], ROOT = ARGV[3];

let failed = 0, passed = 0;

function ok(cond, what) {
	if (cond) { passed++; return; }
	failed++;
	warn(`FAIL: ${what}\n`);
}

const BASE = {
	main: { '.type': 'cwmp', '.index': 1, mode: 'voice-only', interface: 'wan' },
	acs: { '.type': 'acs', '.index': 2, url: 'https://acs.example.net/cwmp', periodic_interval: '3600' },
	connreq: { '.type': 'connreq', '.index': 3, port: '7547', username: 'cr', password: 'cr-fake' }
};

/* change: { 'sec.opt': value (null: unset) } -> [ summary, easycwmp ] */
function render(change) {
	let c = json(sprintf('%J', BASE));

	for (let k, v in change ?? {}) {
		let p = split(k, '.');

		if (v == null) delete c[p[0]][p[1]];
		else c[p[0]][p[1]] = v;
	}
	system(`rm -rf '${ROOT}'`);
	system(`mkdir -p '${ROOT}/var/run/g2425g-cwmp'`);
	fs.writefile(`${ROOT}/uci.json`, sprintf('%J', { 'g2425g-cwmp': c }));
	fs.writefile(`${ROOT}/ubus.json`, sprintf('%J', { 'network.interface.wan': { l3_device: 'pppoe-wan' } }));

	let p = fs.popen(`${UCODE} -S ${LIBARGS} '${RENDER}' 2>&1`);
	let out = p.read('all');

	p.close();

	let s = null;

	try { s = json(out); } catch (e) { warn(`render: ${out}\n`); }

	return [ s, json(fs.readfile(`${ROOT}/uci.json`))?.easycwmp ];
}

let r = render();

ok(r[0]?.run == true && r[0]?.port == 7547 && r[0]?.acs_host == 'acs.example.net' && r[0]?.interface == 'wan', `runs: ${sprintf('%J', r[0])}`);
ok(r[1]?.local?.port == '7547' && r[1]?.local?.interface == 'pppoe-wan' && r[1]?.acs?.periodic_interval == '3600' &&
   r[1]?.acs?.periodic_enable == '1' && r[1]?.acs?.ssl_verify == 'enabled', `easycwmp config: ${sprintf('%J', r[1])}`);
ok(r[0]?.wan_rule == 'tcp dport 7547 counter accept comment "!g2425g-cwmp: TR-069 connection request"', 'WAN rule');

/* main.mode: unset or unknown is off */
for (let m in [ null, '', 'bogus', 'off' ]) {
	r = render({ 'main.mode': m });
	ok(r[0]?.run == false && r[0]?.mode == 'off' && r[0]?.reason == 'mode off' && r[1] == null, `mode '${m}' is off (${sprintf('%J', r[0])})`);
}

/* connreq.port: 1..65535, else 7547 */
for (let t in [ [ 'abc', 7547 ], [ '0', 7547 ], [ '65536', 7547 ], [ null, 7547 ], [ '1', 1 ], [ '65535', 65535 ], [ '8080', 8080 ] ]) {
	r = render({ 'connreq.port': t[0] });
	ok(r[0]?.port == t[1] && r[1]?.local?.port == '' + t[1], `connreq.port '${t[0]}' -> ${t[1]} (${r[0]?.port})`);
}

/* the ACS URL: http(s), no blanks, at most 500 characters */
r = render({ 'acs.url': 'ftp://acs.example.net/' });
ok(r[0]?.run == false && index(r[0]?.reason ?? '', 'no ACS URL') == 0, 'an ftp URL is refused');
r = render({ 'acs.url': 'http://acs.example.net/' + substr(sprintf('%0500d', 0), 0, 477) });
ok(r[0]?.run == true, 'a 500-character URL is taken');
r = render({ 'acs.url': 'http://acs.example.net/' + substr(sprintf('%0500d', 0), 0, 478) });
ok(r[0]?.run == false, 'a 501-character URL is refused');
r = render({ 'acs.url': 'http://user@[2001:db8::1]:7547/acs' });
ok(r[0]?.run == true && r[0]?.acs_host == null, 'an IPv6 literal: no host name to look up');
r = render({ 'acs.url': 'http://user@acs.example.net:8443/acs', 'acs.resolve_via_wan': null });
ok(r[0]?.acs_host == 'acs.example.net', `host name after a login and before a port (${r[0]?.acs_host})`);

/* acs.address: a fixed IPv4 address for the host name, else none */
r = render({ 'acs.address': '203.0.113.7' });
ok(r[0]?.acs_host == 'acs.example.net' && r[0]?.acs_address == '203.0.113.7', `acs.address taken (${sprintf('%J', r[0])})`);
for (let a in [ '203.0.113.0/24', 'x', '2001:db8::1' ]) {
	r = render({ 'acs.address': a });
	ok(r[0]?.run == true && r[0]?.acs_address == null, `acs.address '${a}' ignored`);
}
r = render({ 'acs.url': 'http://[2001:db8::1]:7547/acs', 'acs.address': '203.0.113.7' });
ok(r[0]?.acs_address == null, 'acs.address: no host name, no address');

/* the client's settings: defaults for unset, on unless '0' */
r = render({ 'main.interface': '', 'acs.periodic_enable': '0', 'acs.verify_tls': '0', 'acs.periodic_interval': 'x' });
ok(r[0]?.interface == 'wan' && r[1]?.acs?.periodic_enable == '0' && r[1]?.acs?.ssl_verify == 'disabled' && r[1]?.acs?.periodic_interval == '3600',
	`unset interface is wan, off switches, a bad interval is the default (${sprintf('%J', r[1]?.acs)})`);

/* connreq sources: IPv4 address or CIDR, anything else is dropped */
r = render({ 'connreq.lan_source': '192.0.2.0/24', 'connreq.wan_source': 'x' });
ok(index(r[0]?.lan_rule ?? '', 'ip saddr 192.0.2.0/24 tcp dport 7547') == 0 && index(r[0]?.wan_rule ?? '', 'tcp dport') == 0, 'lan_source taken, a bad wan_source dropped');

/* provision mode while waiting for the login: at most the wait interval */
r = render({ 'main.mode': 'provision', 'main.auto_mode': 'provision', 'acs.periodic_interval': '14400' });
ok(r[1]?.acs?.periodic_interval == '300', `waiting for the login: 300 s (${r[1]?.acs?.periodic_interval})`);

print(`g2425g-cwmp render: ${passed} passed, ${failed} failed\n`);
exit(failed ? 1 : 0);
