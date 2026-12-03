#!/usr/bin/ucode -S
// SPDX-License-Identifier: GPL-2.0-only
//
// /usr/sbin/easycwmp: the data model side of easycwmpd for the G-2425G.
// easycwmpd starts it once per CWMP session as "easycwmp --json-input"
// and talks JSON lines over stdin/stdout; "easycwmp>" ends each reply.
//
// The data model and the RPC policy live in g2425g.cwmp (pure, host
// tested); this file binds them to UCI, the ri partition, ubus and
// Asterisk, applies changes, and keeps the status files the web UI reads:
//   /var/run/g2425g-cwmp/provisioning.json  last accepted change
//   /var/run/g2425g-cwmp/rejected(.json)    refused RPC counter and last
// Values are never logged; parameter names and RPC names are.
'use strict';

import * as fs from 'fs';
import { cursor } from 'uci';
import * as ubusmod from 'ubus';
import * as voice from 'g2425g.voice';
import * as cwmp from 'g2425g.cwmp';

const VCONF = 'g2425g-voice';
const CCONF = 'g2425g-cwmp';
const STATE = '/var/run/g2425g-cwmp';
const DELTA = `${STATE}/uci-delta`;
const DLDIR = '/tmp/g2425g-cwmp-dl';
const ATTR_FILE = '/etc/g2425g-cwmp/attributes.json';
const VALUES_FILE = `${STATE}/notify-values.json`;
const PROMPT = 'easycwmp>';

fs.mkdir(STATE, 0700);
fs.mkdir(DELTA, 0700);

let uci = cursor(null, DELTA);

uci.load(VCONF);
uci.load(CCONF);

function out(obj) {
	fs.stdout.write(sprintf('%J\n', obj));
}

function prompt() {
	fs.stdout.write(`${PROMPT}\n`);
	fs.stdout.flush();
}

function logmsg(msg) {
	system([ 'logger', '-t', 'g2425g-cwmp', msg ]);
}

function now() {
	return time();
}

function write_json(path, obj) {
	fs.writefile(`${path}.tmp`, sprintf('%J\n', obj));
	fs.rename(`${path}.tmp`, path);
}

/* ------------------------------------------------------------- the store */

function sect(conf, name) {
	let s = uci.get_all(conf, name);

	if (!s) return null;

	let o = {};

	for (let k, v in s)
		if (substr(k, 0, 1) != '.') o[k] = v;

	return o;
}

let dirty = { voice: false, cwmp: false, mgmt: false };

const store = {
	accounts: function() {
		let o = {};

		uci.foreach(VCONF, 'account', (s) => { o[s['.name']] = sect(VCONF, s['.name']); });
		return o;
	},
	account: (name) => (uci.get(VCONF, name) == 'account') ? sect(VCONF, name) : null,
	set_account: function(name, field, value) {
		if (value == '' || value == null)
			uci.delete(VCONF, name, field);
		else
			uci.set(VCONF, name, field, value);
		dirty.voice = true;
	},
	add_account: function(name, values) {
		uci.set(VCONF, name, 'account');
		for (let k, v in values)
			uci.set(VCONF, name, k, v);
		dirty.voice = true;
	},
	del_account: function(name) {
		uci.delete(VCONF, name);
		dirty.voice = true;
	},
	voice_main: () => sect(VCONF, 'main') ?? {},
	set_voice_main: function(field, value) {
		if (uci.get(VCONF, 'main') == null)
			uci.set(VCONF, 'main', 'voice');
		uci.set(VCONF, 'main', field, value);
		dirty.voice = true;
	},
	cwmp: (sec, opt) => uci.get(CCONF, sec, opt),
	set_cwmp: function(sec, opt, value) {
		if (uci.get(CCONF, sec) == null)
			uci.set(CCONF, sec, sec == 'main' ? 'cwmp' : sec);
		uci.set(CCONF, sec, opt, value);
		dirty.cwmp = true;
		if (sec in [ 'acs', 'connreq' ] && opt != 'parameter_key' && opt != 'provisioning_code')
			dirty.mgmt = true;
	}
};

/* ------------------------------------------------------- runtime facts */

/* the ri partition: per-unit identity written at the factory.
 * Layout: gpon/tools/ri_parse.py and notes/research/gpon.md §4 */
function read_ri() {
	let dev = null;

	for (let l in split(fs.readfile('/proc/mtd') ?? '', '\n')) {
		let m = match(l, /^(mtd[0-9]+): [0-9a-f]+ [0-9a-f]+ "ri"/);

		if (m) dev = m[1];
	}

	if (!dev) return null;

	let f = fs.open(`/dev/${dev}`, 'r');
	let b = f ? f.read(0x100) : null;

	f?.close();

	if (!b || length(b) != 0x100) return null;

	let ascii = function(off, len) {
		let s = '';

		for (let i = off; i < off + len; i++) {
			let c = ord(b, i);

			if (c == 0 || c == 0xff) break;
			if (c >= 0x20 && c < 0x7f) s += chr(c);
		}

		return trim(s);
	};

	let hex = '';

	for (let i = 0x58; i < 0x5c; i++)
		hex += sprintf('%02X', ord(b, i));

	return {
		vendor: ascii(0x02, 4),
		hardware: ascii(0x08, 12),
		model: ascii(0x30, 8) + ascii(0x4a, 4),
		serial: (hex == '00000000' || hex == 'FFFFFFFF') ? '' : ascii(0x02, 4) + hex
	};
}

function openwrt_release() {
	let o = {};

	for (let l in split(fs.readfile('/etc/openwrt_release') ?? '', '\n')) {
		let m = match(l, /^([A-Z_]+)='?([^']*)'?$/);

		if (m) o[m[1]] = m[2];
	}

	return o;
}

function lan_mac() {
	return uc(replace(trim(fs.readfile('/sys/class/net/br-lan/address') ?? fs.readfile('/sys/class/net/eth0/address') ?? ''), /:/g, ''));
}

let devinfo_cache = null;

function deviceinfo() {
	if (devinfo_cache) return devinfo_cache;

	let id = sect(CCONF, 'identity') ?? {};
	let src = id.source ?? 'ri';
	let rel = openwrt_release();
	let ri = (src == 'ri') ? read_ri() : null;
	let pick = (manual, auto) => (manual ?? '') != '' ? manual : (auto ?? '');
	let d = {
		description: 'Nokia G-2425G running OpenWrt',
		software_version: rel.DISTRIB_REVISION ?? 'unknown'
	};

	if (src == 'ri' && ri) {
		d.manufacturer = pick(id.manufacturer, ri.vendor);
		d.oui = pick(id.oui, ri.vendor);
		d.product_class = pick(id.product_class, ri.model);
		d.model_name = pick(id.model_name, ri.model);
		d.serial_number = pick(id.serial_number, ri.serial);
		d.hardware_version = ri.hardware;
	}
	else {
		d.manufacturer = pick(id.manufacturer, 'OpenWrt');
		d.oui = pick(id.oui, substr(lan_mac(), 0, 6));
		d.product_class = pick(id.product_class, 'G-2425G');
		d.model_name = pick(id.model_name, 'G-2425G');
		d.serial_number = pick(id.serial_number, lan_mac());
		d.hardware_version = 'G-2425G';
	}

	return (devinfo_cache = d);
}

function uptime() {
	return int(+split(fs.readfile('/proc/uptime') ?? '0', ' ')[0]);
}

function acs_url() {
	let a = sect(CCONF, 'acs') ?? {};

	if (a.discovery == 'dhcp') {
		let d = trim(fs.readfile(`${STATE}/dhcp_acs_url`) ?? '');

		if (d != '') return d;
	}

	return a.url ?? '';
}

function cr_url() {
	let iface = uci.get(CCONF, 'main', 'interface') ?? 'wan';
	let port = uci.get(CCONF, 'connreq', 'port') ?? '7547';
	let ip = null;
	let conn = ubusmod.connect();
	let st = conn?.call(`network.interface.${iface}`, 'status');

	ip = st?.['ipv4-address']?.[0]?.address;
	conn?.disconnect();

	return ip ? `http://${ip}:${port}/` : '';
}

let reg_cache = null;

function registration(name) {
	if (reg_cache == null) {
		reg_cache = {};

		if (fs.access('/var/run/asterisk/asterisk.ctl')) {
			let p = fs.popen('/usr/sbin/asterisk -rx "pjsip show registrations" 2>/dev/null');

			for (let l in split(p?.read('all') ?? '', '\n')) {
				let m = match(l, /^ *([a-z][a-z0-9_]*)\/sips?:[^ ]+ +[^ ]+ +([A-Za-z]+)/);

				if (m) reg_cache[m[1]] = lc(m[2]);
			}

			p?.close();
		}
	}

	return reg_cache[name];
}

function context() {
	let m = sect(CCONF, 'main') ?? {};

	return {
		mode: (m.mode in cwmp.MODES) ? m.mode : 'off',
		datamodel: m.datamodel == 'device' ? 'device' : 'igd',
		allow_firmware_download: m.allow_firmware_download == '1',
		allow_config_transfer: m.allow_config_transfer == '1',
		voice_only_mgmt: m.voice_only_mgmt == '1'
	};
}

/* the guard's Download/Upload policy, checked again at transfer time
 * (the mode may have changed since): anything that is not firmware is
 * restored with sysupgrade -r, so it needs allow_config_transfer */
function download_allowed(c2, file_type) {
	if (c2.mode != 'full')
		return false;

	return (file_type == cwmp.FIRMWARE) ? c2.allow_firmware_download : c2.allow_config_transfer;
}

function asterisk_running() {
	return fs.access('/var/run/asterisk/asterisk.ctl') ? true : false;
}

let ctx = context();
let sys = {
	store, deviceinfo, uptime, acs_url, cr_url, registration, asterisk_running,
	mode: ctx.mode, datamodel: ctx.datamodel, voice_only_mgmt: ctx.voice_only_mgmt
};

function M() {
	return cwmp.model(sys);
}

/* ------------------------------------------------------- session state */

let set_names = [];
let set_faults = [];
let notif_set = [];
let obj_events = [];

function record_provisioning(event, names) {
	let m = M();

	write_json(`${STATE}/provisioning.json`, {
		time: now(),
		event,
		parameters: slice(names, 0, 20),
		count: length(names),
		accounts: cwmp.accounts_touched(m, names, sys)
	});
}

function record_rejected(req, verdict) {
	let n = +(trim(fs.readfile(`${STATE}/rejected`) ?? '0')) || 0;
	let names = slice(req.parameters ?? [], 0, 5);

	fs.writefile(`${STATE}/rejected`, `${n + 1}\n`);
	write_json(`${STATE}/rejected.json`, {
		time: now(), method: req.method, fault: verdict.fault, reason: verdict.reason,
		parameters: names, count: length(req.parameters ?? [])
	});
	logmsg(`rejected ${req.method} from the ACS (fault ${verdict.fault}: ${verdict.reason})` +
		(length(names) ? `: ${join(' ', names)}${length(req.parameters) > 5 ? ' ...' : ''}` : ''));
}

function revert_all() {
	uci.revert(VCONF);
	uci.revert(CCONF);
	uci.load(VCONF);
	uci.load(CCONF);
	dirty = { voice: false, cwmp: false, mgmt: false };
}

let pending_services = { voice: false, cwmp_render: false };

function commit_all(param_key) {
	if (param_key != null)
		store.set_cwmp('acs', 'parameter_key', param_key);

	let mgmt = dirty.mgmt;

	if (dirty.voice) {
		uci.commit(VCONF);
		fs.chmod(`/etc/config/${VCONF}`, 0600);
		pending_services.voice = true;
	}

	if (dirty.cwmp) {
		uci.commit(CCONF);
		fs.chmod(`/etc/config/${CCONF}`, 0600);
	}

	if (mgmt) {
		/* re-render the client config now; the client reloads it at
		 * the end of the session (config_load) */
		system('/etc/init.d/g2425g-cwmp render >/dev/null 2>&1');
	}

	dirty = { voice: false, cwmp: false, mgmt: false };

	return mgmt;
}

/* ----------------------------------------------------- value changes */

function read_attrs() {
	let t = fs.readfile(ATTR_FILE);

	try { return t ? json(t) : {}; } catch (e) { return {}; }
}

function notify_snapshot(m, attrs) {
	let o = {};

	for (let n, a in attrs)
		if (m.params[n] && !m.params[n].secret)
			o[n] = m.params[n].get();

	return o;
}

/* --------------------------------------------------------- transfers */

function curl_args(url, user, pass) {
	let a = [ 'curl', '-fsS', '--max-time', '600', '--connect-timeout', '30', '--proto', '=http,https' ];
	let ca = uci.get(CCONF, 'acs', 'ca_bundle');

	if (uci.get(CCONF, 'acs', 'verify_tls') == '0') push(a, '-k');
	else if (ca && fs.access(ca)) push(a, '--cacert', ca);

	if ((user ?? '') != '' || (pass ?? '') != '') {
		/* credentials via a 0600 config file, never on the command line */
		let cfg = `${STATE}/curl.cfg`;
		let f = fs.open(cfg, 'w', 0600);

		f.write(sprintf('user = %J\n', `${user ?? ''}:${pass ?? ''}`));
		f.close();
		push(a, '--anyauth', '-K', cfg);
	}

	push(a, url);
	return a;
}

function run(argv) {
	let rc = system(argv);

	fs.unlink(`${STATE}/curl.cfg`);
	return rc;
}

/* -------------------------------------------------------- dispatcher */

function handle(cmd) {
	let c = cmd.command;
	let cls = cmd.class;
	let m;

	switch (c) {
	case 'guard': {
		let v = cwmp.guard(cmd, ctx);

		if (v.allow) {
			out({ status: 'allow' });
			return;
		}

		for (let f in v.faults)
			out({ parameter: f[0], fault_code: f[1] });

		out({ status: 'deny', fault_code: v.fault });
		record_rejected(cmd, v);
		return;
	}

	case 'get':
		m = M();

		if (cls == 'value' || cls == null) {
			let r = cwmp.get_values(m, cmd.parameter ?? '');

			if (r.fault) out({ parameter: cmd.parameter, fault_code: r.fault });
			else for (let v in r.values) out({ parameter: v[0], value: v[1], type: v[2] });
		}
		else if (cls == 'name') {
			let r = cwmp.get_names(m, cmd.parameter ?? '', cmd.argument, sys);

			if (r.fault) out({ parameter: cmd.parameter, fault_code: r.fault });
			else for (let v in r.names) out({ parameter: v[0], writable: v[1] });
		}
		else if (cls == 'notification') {
			let attrs = read_attrs();
			let r = cwmp.get_values(m, cmd.parameter ?? '');

			if (r.fault) out({ parameter: cmd.parameter, fault_code: r.fault });
			else for (let v in r.values) out({ parameter: v[0], notification: attrs[v[0]] ?? '0' });
		}
		return;

	case 'set':
		m = M();

		if (cls == 'value' || cls == null) {
			let f = cwmp.set_value(m, cmd.parameter, cmd.argument ?? '', sys);

			push(set_names, cmd.parameter);
			if (f) push(set_faults, [ cmd.parameter, f ]);
		}
		else if (cls == 'notification') {
			let d = m.params[cmd.parameter];
			let n = cmd.argument ?? '0';

			if (!d) push(set_faults, [ cmd.parameter, '9005' ]);
			else if (!(n in [ '0', '1', '2' ])) push(set_faults, [ cmd.parameter, '9003' ]);
			else if (d.secret && n != '0') push(set_faults, [ cmd.parameter, '9009' ]);
			else push(notif_set, [ cmd.parameter, n ]);
		}
		return;

	case 'apply':
		if (cls == 'value' || cls == null) {
			if (length(set_faults)) {
				revert_all();
				for (let f in set_faults) out({ parameter: f[0], fault_code: f[1] });
				logmsg(`SetParameterValues refused by the data model: ${join(' ', map(slice(set_faults, 0, 5), (f) => `${f[0]}=${f[1]}`))}`);
			}
			else {
				let voice_changed = dirty.voice;
				let reload = commit_all(cmd.argument);

				if (voice_changed) {
					record_provisioning('SetParameterValues', set_names);
					logmsg(`provisioned ${length(set_names)} parameter(s) from the ACS: ${join(' ', slice(set_names, 0, 5))}${length(set_names) > 5 ? ' ...' : ''}`);
				}
				out(reload ? { status: '1', config_load: '1' } : { status: '1' });
			}
			set_names = [];
			set_faults = [];
		}
		else if (cls == 'notification') {
			if (length(set_faults)) {
				for (let f in set_faults) out({ parameter: f[0], fault_code: f[1] });
			}
			else {
				let attrs = read_attrs();

				for (let x in notif_set) {
					if (x[1] == '0') delete attrs[x[0]];
					else attrs[x[0]] = x[1];
				}

				fs.mkdir('/etc/g2425g-cwmp', 0700);
				write_json(ATTR_FILE, attrs);
				write_json(VALUES_FILE, notify_snapshot(M(), attrs));
				out({ status: '0' });
			}
			notif_set = [];
			set_faults = [];
		}
		else if (cls == 'object') {
			let voice_changed = dirty.voice;

			commit_all(cmd.argument);
			if (voice_changed) {
				record_provisioning(obj_events[0] ?? 'AddObject', map(obj_events, (e) => e));
				logmsg(`${join(', ', obj_events)} from the ACS`);
			}
			obj_events = [];
		}
		else if (cls == 'service') {
			/* end of session: drop anything not committed, apply services */
			revert_all();
			if (pending_services.voice && fs.access('/etc/init.d/g2425g-voice'))
				system('/etc/init.d/g2425g-voice reload >/dev/null 2>&1');
			pending_services.voice = false;
		}
		else if (cls == 'download') {
			let f = fs.lsdir(DLDIR)?.[0];
			let c2 = context();

			if (!f) { out({ fault_code: '9010' }); return; }

			if (!download_allowed(c2, cmd.argument)) {
				fs.unlink(`${DLDIR}/${f}`);
				out({ fault_code: '9001' });
				logmsg('downloaded file discarded: policy changed');
				return;
			}

			if (cmd.argument == cwmp.FIRMWARE) {
				if (system([ '/sbin/sysupgrade', '-T', `${DLDIR}/${f}` ]) != 0) {
					fs.unlink(`${DLDIR}/${f}`);
					out({ fault_code: '9018' });
					return;
				}
				logmsg('firmware from the ACS accepted, starting sysupgrade (slot B trial boot)');
				out({ status: '1' });
				system(`start-stop-daemon -S -b -x /sbin/sysupgrade -- ${DLDIR}/${f}`);
				return;
			}

			/* 3 Vendor Configuration File: a sysupgrade -b backup */
			if (system([ '/sbin/sysupgrade', '-r', `${DLDIR}/${f}` ]) != 0) {
				fs.unlink(`${DLDIR}/${f}`);
				out({ fault_code: '9018' });
				return;
			}
			fs.unlink(`${DLDIR}/${f}`);
			logmsg('configuration from the ACS restored, rebooting');
			out({ status: '1' });
			system('sync; (sleep 5; reboot) >/dev/null 2>&1 &');
		}
		return;

	case 'add':
		m = M();
		{
			let r = cwmp.add_object(m, cmd.parameter ?? '', sys);

			if (r.fault) out({ fault_code: r.fault });
			else {
				out({ status: '1', instance: r.instance });
				push(obj_events, `AddObject ${cmd.parameter}${r.instance}`);
			}
		}
		return;

	case 'delete':
		m = M();
		{
			let f = cwmp.delete_object(m, cmd.parameter ?? '', sys);

			if (f) out({ fault_code: f });
			else {
				out({ status: '1' });
				push(obj_events, `DeleteObject ${cmd.parameter}`);
			}
		}
		return;

	case 'download': {
		let c2 = context();

		if (!download_allowed(c2, cmd.file_type)) {
			out({ fault_code: '9001' });
			return;
		}

		system(`rm -rf ${DLDIR}`);
		fs.mkdir(DLDIR, 0700);

		let size = +(cmd.file_size ?? 0);
		let free = fs.statvfs('/tmp');

		if (size > 0 && free && size > free.bavail * free.bsize) {
			out({ fault_code: '9010' });
			return;
		}

		let rc = run([ ...slice(curl_args(cmd.url, cmd.user_name, cmd.password), 0, -1), '-o', `${DLDIR}/file`, cmd.url ]);

		out(rc == 0 ? { status: '1' } : { fault_code: '9010' });
		return;
	}

	case 'upload': {
		let c2 = context();

		if (c2.mode != 'full') {
			out({ fault_code: '9001' });
			return;
		}

		let file = `${STATE}/upload.bin`;
		let rc;

		if (index(cmd.file_type ?? '', 'Vendor Log File') >= 0)
			rc = system(`logread > ${file}`);
		else if (index(cmd.file_type ?? '', 'Vendor Configuration File') >= 0) {
			/* a full backup: shadow, dropbear keys, PSKs, SIP passwords */
			if (!c2.allow_config_transfer) {
				out({ fault_code: '9001' });
				logmsg('configuration Upload refused: allow_config_transfer=0');
				return;
			}
			rc = system([ '/sbin/sysupgrade', '-b', file ]);
		}
		else {
			out({ fault_code: '9003' });
			return;
		}

		if (rc == 0)
			rc = run([ ...slice(curl_args(cmd.url, cmd.user_name, cmd.password), 0, -1), '-T', file, cmd.url ]);

		fs.unlink(file);
		out(rc == 0 ? { status: '1' } : { fault_code: '9011' });
		return;
	}

	case 'factory_reset':
	case 'reboot':
		/* the guard refuses these unless mode is full; check again */
		if (context().mode != 'full') {
			logmsg(`${c} requested outside full mode: ignored`);
			return;
		}
		logmsg(`${c} requested by the ACS`);
		if (c == 'factory_reset')
			system('firstboot -y >/dev/null 2>&1; sync; reboot');
		else
			system('sync; reboot');
		return;

	case 'inform':
		m = M();
		if (cls == 'device_id') {
			let d = deviceinfo();

			out({ manufacturer: d.manufacturer, oui: d.oui, product_class: d.product_class, serial_number: d.serial_number });
		}
		else
			for (let v in cwmp.inform_params(m))
				out({ parameter: v[0], value: v[1], type: v[2] });
		return;

	case 'check_value_change': {
		let attrs = read_attrs();
		let old = {};

		try { old = json(fs.readfile(VALUES_FILE) ?? '{}'); } catch (e) {}

		m = M();
		for (let n, a in attrs) {
			let d = m.params[n];

			if (!d || d.secret) continue;

			let v = d.get();

			if (old[n] != null && old[n] != v)
				out({ parameter: n, value: v, notification: a, type: d.type });
		}
		return;
	}

	case 'update_value_change':
		write_json(VALUES_FILE, notify_snapshot(M(), read_attrs()));
		return;

	case 'end':
		prompt();
		return;

	case 'exit':
		revert_all();
		exit(0);
	}
}

/* ------------------------------------------------------------------ main */

if (ARGV[0] != '--json-input') {
	warn('usage: easycwmp --json-input (started by easycwmpd)\n');
	exit(1);
}

prompt();

for (let line = fs.stdin.read('line'); line != null && line != ''; line = fs.stdin.read('line')) {
	line = trim(line);
	if (line == '') continue;

	let cmd;

	try { cmd = json(line); } catch (e) { continue; }

	if (type(cmd) != 'object') continue;

	try {
		handle(cmd);
	}
	catch (e) {
		logmsg(`data model error in ${cmd.command}: ${e.message}`);
		if (cmd.command == 'guard')
			out({ status: 'deny', fault_code: '9002' });
		if (cmd.command == 'end')
			prompt();
	}
}

revert_all();
