#!/usr/bin/ucode -S
// SPDX-License-Identifier: GPL-2.0-only
//
// /usr/libexec/g2425g-cwmp/render
//
// Turns /etc/config/g2425g-cwmp into the configuration easycwmpd reads
// (UCI package "easycwmp" in uci/ of the state dir, mode 0600, read
// through $EASYCWMP_UCI_CONFDIR) and the firewall snippets the init
// script installs. Generates the connection-request credentials once if
// they are empty. Prints a JSON summary without any secret:
//   { mode, run, reason, port, wan_rule, lan_rule }
'use strict';

import * as fs from 'fs';
import { cursor } from 'uci';
import * as ubusmod from 'ubus';
import * as voice from 'g2425g.voice';
import * as cwmp from 'g2425g.cwmp';

const CCONF = 'g2425g-cwmp';
/* host tests (tests/test-render.sh) run this file under a scratch root */
const ROOT = getenv('G2425G_CWMP_TEST_ROOT') ?? '';
const PATHS = voice.cwmp_paths(ROOT);
const STATE = PATHS.state;
const CONFDIR = `${STATE}/uci`;

function random_token(n) {
	let f = fs.open('/dev/urandom', 'r');
	let b = f.read(n);
	let s = '';
	const A = 'abcdefghijkmnpqrstuvwxyzACDEFGHJKLMNPQRTUVWXYZ2346789';

	f.close();
	for (let i = 0; i < length(b); i++)
		s += substr(A, ord(b, i) % length(A), 1);

	return s;
}

let c = cursor();

c.load(CCONF);

let g = (s, o, d) => c.get(CCONF, s, o) ?? d;
let mode = cwmp.mode_of(g('main', 'mode'));
let summary = { mode, run: false, reason: null, port: null, wan_rule: null, lan_rule: null };

if (!cwmp.running(mode)) {
	summary.mode = cwmp.MODE_DEFAULT;
	summary.reason = 'mode off';
	print(summary, '\n');
	exit(0);
}

/* connection-request credentials: generated once, kept in UCI */
if (g('connreq', 'username', '') == '' || g('connreq', 'password', '') == '') {
	if (c.get(CCONF, 'connreq') == null)
		c.set(CCONF, 'connreq', 'connreq');
	if (g('connreq', 'username', '') == '')
		c.set(CCONF, 'connreq', 'username', `cpe-${random_token(8)}`);
	if (g('connreq', 'password', '') == '')
		c.set(CCONF, 'connreq', 'password', random_token(20));
	c.commit(CCONF);
	fs.chmod(`${ROOT}/etc/config/${CCONF}`, 0600);
	if (ROOT == '')
		system([ 'logger', '-t', 'g2425g-cwmp', 'generated connection-request credentials' ]);
}

/* datamodel, interface, discovery, periodic_enable, verify_tls: the
 * values as the client runs with them (defaults for unset ones) */
let cfg = voice.cwmp_settings(c.get_all(CCONF, 'main'), c.get_all(CCONF, 'acs'));
let url = g('acs', 'url', '');

if (cfg.discovery == 'dhcp') {
	let d = trim(fs.readfile(PATHS.dhcp_acs_url) ?? '');

	if (d != '') url = d;
}

if (!voice.valid_acs_url(url)) {
	summary.reason = 'no ACS URL (set g2425g-cwmp.acs.url or use DHCP discovery)';
	print(summary, '\n');
	exit(0);
}

let port = cwmp.cr_port(g('connreq', 'port'));

/* the l3 device of the ACS interface, for easycwmpd's IP change watch */
let iface = cfg.interface;
let conn = ubusmod.connect();
let st = conn?.call(`network.interface.${iface}`, 'status');
let l3dev = st?.l3_device ?? st?.device ?? '';

conn?.disconnect();

let https = match(url, /^https:/);
let verify = cfg.verify_tls;
let ca = g('acs', 'ca_bundle', '');
let interval = cwmp.inform_interval(g('acs', 'periodic_interval'), mode, g('main', 'auto_mode', ''));

/* write the easycwmp package: a fresh 0600 file, then fill it */
fs.mkdir(STATE, 0700);
fs.mkdir(CONFDIR, 0700);
fs.chmod(CONFDIR, 0700);

let path = `${CONFDIR}/easycwmp`;
let tmp = `${path}.new`;

fs.unlink(tmp);
let f = fs.open(tmp, 'wx', 0600);

f.write('');
f.close();
fs.chmod(tmp, 0600);
fs.rename(tmp, path);

let e = cursor(CONFDIR, `${STATE}/uci-render-delta`);

fs.mkdir(`${STATE}/uci-render-delta`, 0700);
e.load('easycwmp');
e.set('easycwmp', 'local', 'local');
e.set('easycwmp', 'local', 'enable', '1');
e.set('easycwmp', 'local', 'interface', l3dev != '' ? l3dev : 'lo');
e.set('easycwmp', 'local', 'port', port);
e.set('easycwmp', 'local', 'ubus_socket', fs.access('/var/run/ubus/ubus.sock') ? '/var/run/ubus/ubus.sock' : '/var/run/ubus.sock');
e.set('easycwmp', 'local', 'username', g('connreq', 'username', ''));
e.set('easycwmp', 'local', 'password', g('connreq', 'password', ''));
e.set('easycwmp', 'local', 'authentication', 'Digest');
e.set('easycwmp', 'local', 'logging_level', '2');
e.set('easycwmp', 'acs', 'acs');
e.set('easycwmp', 'acs', 'url', url);
if (g('acs', 'username', '') != '') e.set('easycwmp', 'acs', 'username', g('acs', 'username'));
if (g('acs', 'password', '') != '') e.set('easycwmp', 'acs', 'password', g('acs', 'password'));
e.set('easycwmp', 'acs', 'periodic_enable', cfg.periodic_enable ? '1' : '0');
e.set('easycwmp', 'acs', 'periodic_interval', interval);
if (g('acs', 'periodic_time', '') != '') e.set('easycwmp', 'acs', 'periodic_time', g('acs', 'periodic_time'));
/* easycwmpd skips certificate checks unless ssl_verify is "enabled" */
e.set('easycwmp', 'acs', 'ssl_verify', verify ? 'enabled' : 'disabled');
if (https && verify && ca != '' && fs.access(ca))
	e.set('easycwmp', 'acs', 'ssl_cacert', ca);
e.set('easycwmp', 'device', 'device');
e.set('easycwmp', 'device', 'software_version', trim(fs.readfile('/etc/openwrt_version') ?? 'unknown'));
e.commit('easycwmp');
fs.chmod(path, 0600);

/* firewall snippets (nft rules for fw4 chain-pre includes) */
let wan_src = g('connreq', 'wan_source', '');
let lan_src = g('connreq', 'lan_source', '');

if (!voice.cidr4_ok(wan_src)) wan_src = '';
if (!voice.cidr4_ok(lan_src)) lan_src = '';

summary.run = true;
summary.port = +port;
/* the ACS host name for the init script to look up through the ACS
 * interface's own DNS (an ISP's ACS name often exists only there, while
 * the router itself may resolve through DoH or other servers); null for
 * an address, or with acs.resolve_via_wan=0 */
let acs_host = voice.url_host(url);

if (g('acs', 'resolve_via_wan', '1') != '0' && acs_host != null && length(acs_host) <= 253 &&
    match(acs_host, /^[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?(\.[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?)*$/) &&
    !match(acs_host, /^[0-9.]+$/))
	summary.acs_host = lc(acs_host);
/* acs.address: the ACS host's fixed IPv4 address (a preset's ACS that is
 * not in DNS, voice.JIO_ACS), used instead of looking the name up */
let acs_addr = g('acs', 'address', '');

if (summary.acs_host && acs_addr != '' && voice.cidr4_ok(acs_addr) && index(acs_addr, '/') < 0)
	summary.acs_address = acs_addr;
summary.interface = iface;
summary.wan_rule = `${wan_src != '' ? `ip saddr ${wan_src} ` : ''}tcp dport ${port} counter accept comment "!g2425g-cwmp: TR-069 connection request"`;
summary.lan_rule = (lan_src != '' ? `ip saddr ${lan_src} tcp dport ${port} counter accept comment "!g2425g-cwmp: TR-069 connection request (test source)"\n` : '') +
	`tcp dport ${port} counter drop comment "!g2425g-cwmp: connection-request port closed to LAN"`;

print(summary, '\n');
