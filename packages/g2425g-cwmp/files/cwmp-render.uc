#!/usr/bin/ucode -S
// SPDX-License-Identifier: GPL-2.0-only
//
// /usr/libexec/g2425g-cwmp/render
//
// Turns /etc/config/g2425g-cwmp into the configuration easycwmpd reads
// (UCI package "easycwmp" in /var/run/g2425g-cwmp/uci, mode 0600, read
// through $EASYCWMP_UCI_CONFDIR) and the firewall snippets the init
// script installs. Generates the connection-request credentials once if
// they are empty. Prints a JSON summary without any secret:
//   { mode, run, reason, port, wan_rule, lan_rule }
'use strict';

import * as fs from 'fs';
import { cursor } from 'uci';
import * as ubusmod from 'ubus';
import * as cwmp from 'g2425g.cwmp';

const CCONF = 'g2425g-cwmp';
const STATE = '/var/run/g2425g-cwmp';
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

function cidr_ok(v) {
	return v == '' || match(v, /^[0-9]{1,3}(\.[0-9]{1,3}){3}(\/[0-9]{1,2})?$/) != null;
}

let c = cursor();

c.load(CCONF);

let g = (s, o, d) => c.get(CCONF, s, o) ?? d;
let mode = g('main', 'mode', 'off');
let summary = { mode, run: false, reason: null, port: null, wan_rule: null, lan_rule: null };

if (!(mode in [ 'voice-only', 'provision', 'full' ])) {
	summary.mode = 'off';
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
	fs.chmod(`/etc/config/${CCONF}`, 0600);
	system([ 'logger', '-t', 'g2425g-cwmp', 'generated connection-request credentials' ]);
}

let url = g('acs', 'url', '');

if (g('acs', 'discovery', 'manual') == 'dhcp') {
	let d = trim(fs.readfile(`${STATE}/dhcp_acs_url`) ?? '');

	if (d != '') url = d;
}

if (!match(url, /^https?:\/\/[^ \t\r\n"<>]+$/)) {
	summary.reason = 'no ACS URL (set g2425g-cwmp.acs.url or use DHCP discovery)';
	print(summary, '\n');
	exit(0);
}

let port = g('connreq', 'port', '7547');

if (!match(port, /^[0-9]+$/) || +port < 1 || +port > 65535)
	port = '7547';

/* the l3 device of the ACS interface, for easycwmpd's IP change watch */
let iface = g('main', 'interface', 'wan');
let conn = ubusmod.connect();
let st = conn?.call(`network.interface.${iface}`, 'status');
let l3dev = st?.l3_device ?? st?.device ?? '';

conn?.disconnect();

let https = match(url, /^https:/);
let verify = g('acs', 'verify_tls', '1') != '0';
let ca = g('acs', 'ca_bundle', '');
let interval = g('acs', 'periodic_interval', '3600');

if (!match(interval, /^[0-9]+$/) || +interval < cwmp.PERIODIC_MIN) interval = '3600';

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
e.set('easycwmp', 'acs', 'periodic_enable', g('acs', 'periodic_enable', '1') == '0' ? '0' : '1');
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

if (!cidr_ok(wan_src)) wan_src = '';
if (!cidr_ok(lan_src)) lan_src = '';

summary.run = true;
summary.port = +port;
/* the ACS host name for the init script to look up through the ACS
 * interface's own DNS (an ISP's ACS name often exists only there, while
 * the router itself may resolve through DoH or other servers); null for
 * an address, or with acs.resolve_via_wan=0 */
let acs_host = match(url, /^https?:\/\/([^\/?#@]*@)?([A-Za-z0-9.-]+)(:[0-9]+)?([\/?#]|$)/)?.[2];

if (g('acs', 'resolve_via_wan', '1') != '0' && acs_host != null && length(acs_host) <= 253 &&
    match(acs_host, /^[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?(\.[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?)*$/) &&
    !match(acs_host, /^[0-9.]+$/))
	summary.acs_host = lc(acs_host);
summary.interface = iface;
summary.wan_rule = `${wan_src != '' ? `ip saddr ${wan_src} ` : ''}tcp dport ${port} counter accept comment "!g2425g-cwmp: TR-069 connection request"`;
summary.lan_rule = (lan_src != '' ? `ip saddr ${lan_src} tcp dport ${port} counter accept comment "!g2425g-cwmp: TR-069 connection request (test source)"\n` : '') +
	`tcp dport ${port} counter drop comment "!g2425g-cwmp: connection-request port closed to LAN"`;

print(summary, '\n');
