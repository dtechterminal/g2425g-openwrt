// SPDX-License-Identifier: GPL-2.0-only
//
// rpcd ucode plugin: object "cortex.voice", the phone (SIP/FXS) and TR-069
// backend for the Cortex UI. Exact API: notes/research/voice-tr069.md §6.
//
//   status                     read-only state, never a secret
//   set_mode   { mode, allow_firmware_download?, voice_only_mgmt?, apply_all?, commit? }
//              mode: off | voice-only | provision | full
//   set_acs    { url?, username?, password?, ... , mode?, commit? }
//              mode: the mode set_mode stages in the same save; it only
//              picks the PeriodicInformInterval bounds, set_mode sets it
//   set_account{ id?, <fields>?, sources?, commit? }
//   del_account{ id, commit? }
//   set_voice  { enabled?, config_source?, region?, ..., call_log?,
//              call_log_keep?, commit? }
//   set_line   { id?, <fields>?, commit? }
//   set_service{ enabled, commit? }      g2425g-voice.main.enabled
//   set_softphone { enabled?, username?, extension?, line_extension?,
//                   regenerate_password?, commit? }
//   set_webphone  { enabled?, extension?, line_extension?, port?,
//                   regenerate_password?, commit? }   the browser phone
//   webphone_login {}  -> { ok, username, password, host, port, extension,
//                   line_extension }: the web phone's own credentials, for
//                   the dialer page (write ACL; LAN-only, random password)
//   inform     {}              ask the running CWMP client for an Inform
//   copy_firmware_from_stock {}  copy DXS_FW.bin + DXS_BBD_IBB12.bin from
//              this router's stock firmware (slot A, read-only) into
//              /lib/firmware/airoha-voice (g2425g-dxs-extract, SHA-256
//              pinned); restarts g2425g-voice when it is enabled
//   install_addon {}           download and install the voice add-on of this
//              release (Asterisk; /usr/libexec/g2425g-voice/addon) in the
//              background; status.addon reports its progress
//   call_log   { limit? }      -> { ok, enabled, keep, available, seen, missed,
//              calls: [ { id, time, direction, answered, status, number,
//              name, duration, account, device } ] } newest first (read ACL;
//              g2425g.voice call_list())
//   call_log_seen {}           the newest missed call has been seen: status
//              and call_log count missed calls after it (call_log.missed)
//   clear_call_log {}          delete the call log (RAM and flash copy)
//
// Writes go through rpcd's own "uci" object with the caller's
// ubus_rpc_session, i.e. they are staged in the caller's session exactly
// like LuCI form changes, and applied with LuCI's "Save & Apply"
// (uci apply/confirm) - or at once with commit=true (uci commit of that
// one config, which fires the procd reload triggers). Without a session
// (root on the shell) rpcd stages in /tmp/.uci; pass commit=true there.
//
// Passwords are write-only: status reports password_set, never the value.
'use strict';

import { readfile, writefile, access, lsdir, popen, stat, unlink, mkdir } from 'fs';
import { connect } from 'ubus';
import { cursor } from 'uci';
import * as voice from 'g2425g.voice';

/* persistent connection: deferred calls need it to outlive the handler */
const ubus = connect();

const VCONF = 'g2425g-voice';
const CCONF = 'g2425g-cwmp';
const STATE = '/var/run/g2425g-cwmp';
const ETCDIR = '/var/etc/g2425g-voice/asterisk';
const VSTATE = '/var/run/g2425g-voice';
const DXS_FW_DIR = '/lib/firmware/airoha-voice';
/* installed by g2425g-fxs; the literals are the fallback */
const DXS_FW_LIST = '/usr/share/g2425g-fxs/firmware.list';
const DXS_FW_LISTED = filter(split(trim(readfile(DXS_FW_LIST) ?? ''), /[ \t\r\n]+/), (n) => n != '');
const DXS_FW = length(DXS_FW_LISTED) ? DXS_FW_LISTED : [ 'DXS_FW.bin', 'DXS_BBD_IBB12.bin' ];
/* package g2425g-dxs-extract: reads the stock squashfs, never writes flash */
const DXS_EXTRACT = '/usr/sbin/g2425g-dxs-extract';
/* the voice add-on installer and its progress (JSON) */
const ADDON = '/usr/libexec/g2425g-voice/addon';
const ADDON_STATE = '/var/run/g2425g-voice/addon.json';
const MODES = [ 'off', 'voice-only', 'provision', 'full' ];
/* the call log helper (trim, flash copy) and the "seen up to" mark */
const CALLLOG = '/usr/libexec/g2425g-voice/calllog';
const CALLS_SEEN = '/var/run/g2425g-voice/calls.seen';
const CDR_MODULE = `${voice.MODULE_DIR}/cdr_custom.so`;
const CALLS_MAX = 200;
/* the CWMP firewall includes; $STATE/status.json names them, these are
 * the fallback for a g2425g-cwmp without status.json */
const FW_FILES = [ '/usr/share/nftables.d/chain-pre/input_wan/30-g2425g-cwmp.nft',
	'/usr/share/nftables.d/chain-pre/input_lan/30-g2425g-cwmp.nft' ];

function sections(c, conf, stype) {
	let out = {};

	c.foreach(conf, stype, function(s) {
		let o = {};

		for (let k, v in s)
			if (substr(k, 0, 1) != '.')
				o[k] = v;

		out[s['.name']] = o;
	});

	return out;
}

function url_host(u) {
	let m = match(u ?? '', /^[A-Za-z][A-Za-z0-9+.-]*:\/\/([^@\/]*@)?(\[[^]]+\]|[^]:\/?#[]+)/);

	return m ? m[2] : null;
}

function read_json(path) {
	let t = readfile(path);

	if (!t) return null;
	try { return json(t); } catch (e) { return null; }
}

/* the registrations of the running Asterisk (voice.registrations(): a
 * registered account whose server stopped answering is "unreachable") */
function registrations() {
	let regs = voice.registrations();

	if (regs == null) return null;

	let out = {};

	for (let id, r in regs)
		out[id] = {
			state: r.state,
			server: url_host(replace(r.server_uri, /^sips?:/, 'sip://')),
			expires: r.expires
		};

	return out;
}

/* "en75xx show lines": "<n>  /dev/en75xx-fxs<n>  <slic>  on|off  <state>  <context>" */
function fxs_lines() {
	let out = {};
	let p = popen('/usr/sbin/asterisk -rx "en75xx show lines" 2>/dev/null');

	for (let l in split(p?.read('all') ?? '', '\n')) {
		let m = match(l, /^([0-9]+) +[^ ]+ +[^ ]+ +(on|off) +([a-z]+)/);

		if (m) out[m[1]] = { hook: m[2] == 'off' ? 'off-hook' : 'on-hook', state: m[3] };
	}

	p?.close();

	return out;
}

/* { <name>: true } of the running processes (/proc/<pid>/comm, as
 * busybox pidof matches them), read once per call: a pidof per name was a
 * fork and exec each, three per status */
function procs() {
	let out = {};

	for (let d in lsdir('/proc') ?? []) {
		if (!match(d, /^[0-9]+$/)) continue;

		let n = trim(readfile(`/proc/${d}/comm`) ?? '');

		if (n != '') out[n] = true;
	}

	return out;
}

/* the add-on installer holds this lock while it runs */
function addon_busy() {
	return access('/var/run/g2425g-voice/addon.lock') &&
		system('flock -n /var/run/g2425g-voice/addon.lock true >/dev/null 2>&1') != 0;
}

function account_out(name, a, reg) {
	let v = voice.validate_account(a);
	let o = { id: name };

	for (let k, val in v.value)
		if (k != 'password' && !match(k, /^src_/))
			o[k] = val;

	o.instance = a.instance ?? null;
	o.password_set = (a.password ?? '') != '';
	o.sources = {};
	for (let f in voice.ACCOUNT_FIELDS)
		o.sources[f] = voice.field_source(a, f);
	o.errors = keys(v.errors);
	o.registration = reg ? (reg[name] ?? { state: 'none' }) : null;

	return o;
}

/* provision mode's record of what the ISP pushed (g2425g-cwmp writes
 * it): the persistent summary (counts and names, no values) and the
 * newest 100 entries of the tmpfs log (values of non-secret parameters
 * only) */
function pushed_record() {
	let log = [];

	for (let l in split(trim(readfile(`${STATE}/pushed.log`) ?? ''), '\n')) {
		if (l == '') continue;
		try { push(log, json(l)); } catch (e) {}
	}

	return { summary: read_json('/etc/g2425g-cwmp/pushed-summary.json'), log: slice(log, -100) };
}

/* the calls of the call log (RAM, else the flash copy before the service
 * brought it back), cached while the file is unchanged */
let calls_cache = null;

function call_log_calls() {
	let path = access(voice.CALL_LOG) ? voice.CALL_LOG : voice.CALL_LOG_KEEP;
	let st = stat(path);
	let key = st ? `${path}:${st.size}:${st.mtime}` : null;

	if (!key)
		return [];
	if (calls_cache?.key != key)
		calls_cache = { key, calls: voice.call_list(voice.parse_call_log(readfile(path))) };

	return calls_cache.calls;
}

function calls_seen() {
	return +(trim(readfile(CALLS_SEEN) ?? '0')) || 0;
}

function call_log_state(m) {
	let on = (m?.call_log ?? '1') == '1';
	let seen = calls_seen();
	let calls = on ? call_log_calls() : [];

	return {
		enabled: on,
		keep: (m?.call_log_keep ?? '1') == '1',
		/* the voice add-on has the CDR backend (older add-ons do not) */
		available: access(CDR_MODULE) ? true : false,
		seen,
		missed: length(filter(calls, (c) => c.status == 'missed' && c.time > seen)),
		total: length(calls)
	};
}

/* whether the running Asterisk serves the web phone's websocket (/ws):
 * true/false, or null when Asterisk is not running. A /ws that is not
 * served is a missing module (res_http_websocket), not the certificate */
function websocket_served(running) {
	if (!running.asterisk)
		return null;

	let p = popen('/usr/sbin/asterisk -rx "http show status" 2>/dev/null');
	let t = p?.read('all') ?? '';

	p?.close();
	return match(t, /\/ws => /) ? true : false;
}

function status() {
	let c = cursor();
	let running = procs();
	let out = { voice: {}, cwmp: {}, accounts: [], lines: [] };

	out.voice.installed = c.load(VCONF) ? true : false;

	if (out.voice.installed) {
		let m = voice.validate_main(c.get_all(VCONF, 'main') ?? {}).value;

		out.voice.enabled = m.enabled == '1';
		out.voice.config_source = m.config_source;
		out.voice.region = m.region;
		out.voice.sip_port = m.sip_port;
		out.voice.rtp_start = m.rtp_start;
		out.voice.rtp_end = m.rtp_end;
		out.voice.wan_interface = m.wan_interface;
		out.voice.lan_interface = m.lan_interface;
		out.call_log = call_log_state(m);
		/* the interfaces SIP can register through (Settings > Phone: a
		 * provider's separate voice connection, e.g. a VLAN) */
		out.voice.interfaces = [];
		for (let i in (ubus.call('network.interface', 'dump', {})?.interface ?? []))
			if (!(i.interface in [ 'loopback', m.lan_interface ]))
				push(out.voice.interfaces, { name: i.interface, proto: i.proto, up: !!i.up,
					ipv4: length(i['ipv4-address'] ?? []) > 0, ipv6: length(i['ipv6-address'] ?? []) > 0 });
	}

	/* the procd service (/etc/init.d/g2425g-voice) */
	let svc = ubus.call('service', 'list', { name: VCONF })?.[VCONF];
	let st = read_json(`${VSTATE}/state.json`);
	let rj = read_json(`${VSTATE}/render.json`);

	out.service = {
		installed: access('/etc/init.d/g2425g-voice') ? true : false,
		enabled: out.voice.enabled ?? false,
		running: svc?.instances?.asterisk?.running ? true : false,
		state: st?.state ?? (out.voice.enabled ? 'unknown' : 'disabled'),
		detail: st?.detail || null,
		since: st?.time ?? null,
		firmware_missing: filter(DXS_FW, (f) => !((stat(`${DXS_FW_DIR}/${f}`)?.size ?? 0) > 0)),
		line_device: access('/dev/en75xx-fxs0') ? true : false,
		lan_ip: rj?.lan_ip ?? null,
		wan_ip: rj?.wan_ip ?? null,
		warnings: rj?.warnings ?? []
	};

	/* web phone (browsers, WebRTC): everything but the password */
	let wpc = c.get_all(VCONF, 'webphone');
	let wpv = voice.validate_webphone(wpc ?? {}).value;

	out.webphone = {
		configured: wpc != null,
		enabled: wpv.enabled == '1',
		active: rj?.webphone ?? false,
		password_set: (wpc?.password ?? '') != '',
		extension: wpv.extension,
		line_extension: wpv.line_extension,
		port: +wpv.port,
		srtp: access(`${voice.MODULE_DIR}/res_srtp.so`) ? true : false,
		websocket: (wpv.enabled == '1' && (rj?.webphone ?? false)) ? websocket_served(running) : null
	};

	/* codecs the installed voice add-on can transcode (Settings > Phone
	 * marks the others "not installed"), and every list Settings > Phone
	 * offers (codecs, providers, regions, ...): the UI has no copy of them */
	out.codecs = voice.codecs_installed();
	out.catalog = voice.catalog(out.codecs);

	/* the call trace (main.call_trace): its size; the issue report reads it */
	out.call_trace = {
		enabled: (c.get(VCONF, 'main', 'call_trace') ?? '1') != '0',
		bytes: (stat(voice.CALL_TRACE)?.size ?? 0) + (stat(`${voice.CALL_TRACE}.1`)?.size ?? 0)
	};

	/* LAN softphone: everything but the password */
	let spc = c.get_all(VCONF, 'lan_softphone');
	let sp = voice.validate_softphone(spc ?? {}).value;

	out.softphone = {
		configured: spc != null,
		enabled: sp.enabled == '1',
		username: sp.username,
		password_set: (spc?.password ?? '') != '',
		extension: sp.extension,
		line_extension: sp.line_extension,
		server: rj?.lan_ip ?? null,
		port: +(out.voice.sip_port ?? 5060),
		transport: 'udp'
	};

	out.voice.generated = access(`${ETCDIR}/pjsip.conf`) ? true : false;
	out.voice.asterisk = {
		installed: access('/usr/sbin/asterisk') ? true : false,
		enabled: false,
		running: false,
		uses_generated: false
	};

	/* asterisk.enabled: the stock asterisk service (conflicts with ours) */
	if (c.load('asterisk'))
		out.voice.asterisk.enabled = c.get('asterisk', 'general', 'enabled') == '1';
	out.voice.asterisk.uses_generated = out.service.running && rj?.state == 'generated';

	out.voice.asterisk.running = access('/var/run/asterisk/asterisk.ctl') && running.asterisk ? true : false;

	/* the voice add-on (Asterisk is not in release images; a sysupgrade
	 * removes it, so voice enabled + no asterisk asks for it again) */
	let ad = read_json(ADDON_STATE);

	out.addon = {
		available: access(ADDON, 'x') ? true : false,
		needed: !out.voice.asterisk.installed,
		state: ad?.state ?? 'none',
		detail: ad?.detail ?? null,
		time: ad?.time ?? null,
		busy: (ad?.state in [ 'starting', 'downloading', 'verifying', 'installing', 'restarting' ]) && addon_busy() ? true : false
	};

	let reg = out.voice.asterisk.running ? registrations() : null;

	for (let name, a in sections(c, VCONF, 'account')) {
		let o = account_out(name, a, reg);

		/* what the account offers now (codec "auto": chosen by provider) */
		o.offer = rj?.codecs?.[name] ?? null;
		if (o.offer?.provider)
			o.offer.provider_label = voice.PROVIDERS[o.offer.provider]?.label;
		push(out.accounts, o);
	}

	let fxs = out.voice.asterisk.running ? fxs_lines() : {};

	for (let name, l in sections(c, VCONF, 'line')) {
		let o = voice.validate_line(l).value;

		o.id = name;
		o.device = `EN75XX/${substr(name, 4)}`;
		o.hook = fxs[substr(name, 4)]?.hook ?? null;
		o.state = fxs[substr(name, 4)]?.state ?? null;
		push(out.lines, o);
	}

	/* ---- CWMP ---- */
	/* written by /etc/init.d/g2425g-cwmp together with the firewall
	 * rule (firewall, port, wan_file, lan_file). The include files
	 * themselves count too: an older g2425g-cwmp, an interrupted start
	 * or an upgrade of this package alone leaves them without it */
	let fwst = read_json(`${STATE}/status.json`);
	let fw_files = filter([ fwst?.wan_file, fwst?.lan_file ], (f) => type(f) == 'string' && f != '');
	let fw_on = fwst?.firewall == true ||
		length(filter(length(fw_files) ? fw_files : FW_FILES, (f) => access(f))) > 0;

	out.cwmp.installed = c.load(CCONF) ? true : false;

	if (out.cwmp.installed) {
		let m = c.get_all(CCONF, 'main') ?? {};
		let a = c.get_all(CCONF, 'acs') ?? {};
		let r = c.get_all(CCONF, 'connreq') ?? {};
		let i = c.get_all(CCONF, 'identity') ?? {};
		let dhcp = trim(readfile(`${STATE}/dhcp_acs_url`) ?? '');

		out.cwmp.mode = (m.mode in MODES) ? m.mode : 'off';
		out.cwmp.allow_firmware_download = m.allow_firmware_download == '1';
		out.cwmp.allow_config_transfer = m.allow_config_transfer == '1';
		out.cwmp.voice_only_mgmt = m.voice_only_mgmt == '1';
		out.cwmp.apply_all = m.apply_all == '1';
		out.cwmp.datamodel = m.datamodel ?? 'igd';
		out.cwmp.interface = m.interface ?? 'wan';
		out.cwmp.acs = {
			discovery: a.discovery ?? 'manual',
			host: url_host(a.discovery == 'dhcp' && dhcp != '' ? dhcp : a.url),
			scheme: match(a.url ?? '', /^https:/) ? 'https' : (a.url ? 'http' : null),
			username_set: (a.username ?? '') != '',
			password_set: (a.password ?? '') != '',
			periodic_enable: (a.periodic_enable ?? '1') == '1',
			periodic_interval: +(a.periodic_interval ?? 3600),
			periodic_min: voice.cwmp_periodic_min(out.cwmp.mode),
			periodic_max: voice.CWMP_PERIODIC_MAX,
			verify_tls: (a.verify_tls ?? '1') == '1',
			ca_bundle: a.ca_bundle ?? null,
			dhcp_host: dhcp != '' ? url_host(dhcp) : null
		};
		out.cwmp.connreq = {
			/* configured port, else the one the running client opened */
			port: r.port != null ? +r.port : (fwst?.port ?? null),
			username_set: (r.username ?? '') != '',
			password_set: (r.password ?? '') != '',
			lan_source: r.lan_source ?? ''
		};
		out.cwmp.identity = { source: i.source ?? 'ri' };

		/* one-shot provisioning of a fresh router (cwmp.preconfig_plan):
		 * the ISP's pre-configuration set up the fibre WAN with its
		 * bootstrap login and switched TR-069 on until the ISP sends the
		 * customer's own login (main.auto_mode 'provision'); 'done' once
		 * it came. provider: whose file the fibre network pushed. */
		let names = [];

		if (c.load('g2425g-omci'))
			c.foreach('g2425g-omci', 'image', (s) => {
				if (+(s.instance ?? 0) >= 2 && (s.version ?? '') != '') push(names, s.version);
			});

		let prov = voice.preconfig_provider(names);

		out.cwmp.provisioning = {
			waiting: m.auto_mode == 'provision' && out.cwmp.mode == 'provision',
			done: m.auto_mode == 'done',
			provider: prov,
			provider_label: prov ? voice.PROVIDERS[prov].label : null,
			interval: voice.CWMP_WAIT_INTERVAL
		};
	}

	out.cwmp.running = running.easycwmpd ?? false;
	out.cwmp.firewall = fw_on;
	out.cwmp.firewall_port = fw_on ? (fwst?.port ?? null) : null;
	out.cwmp.last_inform = read_json(`${STATE}/inform.json`);
	out.cwmp.last_provisioning = read_json(`${STATE}/provisioning.json`);
	out.cwmp.rejected = +(trim(readfile(`${STATE}/rejected`) ?? '0')) || 0;
	out.cwmp.last_rejected = read_json(`${STATE}/rejected.json`);
	out.cwmp.pushed = pushed_record();

	return out;
}

/* ---------------- writes ---------------- */

/* run [ [object, method, args], ... ] in order through rpcd, then reply */
function run_calls(req, calls, after) {
	let sid = req.args?.ubus_rpc_session;
	let i = 0;

	function step(rc) {
		if (rc != null && rc != 0)
			return req.reply({ ok: false, error: `uci ${calls[i - 1][1]} failed (${rc})` });

		if (i >= length(calls)) {
			if (after) after();
			return req.reply({ ok: true, staged: !req.args?.commit, session: sid != null });
		}

		let c = calls[i++];
		let args = { ...c[2] };

		if (sid) args.ubus_rpc_session = sid;

		return ubus.defer(c[0], c[1], args, (rc2) => step(rc2));
	}

	return step(null);
}

function err(msg, fields) {
	return { ok: false, error: msg, fields: fields ?? {} };
}

function commit_calls(req, conf) {
	return req.args?.commit ? [ [ 'uci', 'commit', { config: conf } ] ] : [];
}

/* option values for uci set: '' means delete */
function split_values(values) {
	let set = {}, del = [];

	for (let k, v in values) {
		if (v == null || v == '' || (type(v) == 'array' && !length(v)))
			push(del, k);
		else
			set[k] = v;
	}

	return [ set, del ];
}

function section_calls(conf, sid, stype, exists, values) {
	let sv = split_values(values);
	let calls = [];
	let c = cursor();

	/* only delete options that exist, rpcd fails on missing ones */
	c.load(conf);
	sv[1] = filter(sv[1], (k) => c.get(conf, sid, k) != null);

	if (!exists)
		push(calls, [ 'uci', 'add', { config: conf, type: stype, name: sid, values: sv[0] } ]);
	else {
		if (length(sv[0]))
			push(calls, [ 'uci', 'set', { config: conf, section: sid, values: sv[0] } ]);
		if (length(sv[1]))
			push(calls, [ 'uci', 'delete', { config: conf, section: sid, options: sv[1] } ]);
	}

	return calls;
}

function to_str(v) {
	if (type(v) == 'bool') return v ? '1' : '0';
	if (type(v) == 'int' || type(v) == 'double') return '' + v;
	return v;
}

function set_mode(req) {
	let c = cursor();
	let a = req.args ?? {};

	if (!c.load(CCONF))
		return err('package g2425g-cwmp is not installed');
	if (!(a.mode in MODES))
		return err('mode must be off, voice-only, provision or full', { mode: 'invalid' });

	let values = { mode: a.mode };

	if (a.apply_all != null)
		values.apply_all = a.apply_all ? '1' : '0';

	if (a.allow_firmware_download != null)
		values.allow_firmware_download = a.allow_firmware_download ? '1' : '0';
	if (a.voice_only_mgmt != null)
		values.voice_only_mgmt = a.voice_only_mgmt ? '1' : '0';

	return run_calls(req, [ [ 'uci', 'set', { config: CCONF, section: 'main', values } ], ...commit_calls(req, CCONF) ]);
}

const ACS_FIELDS = {
	url: (v) => (v == '' || (length(v) <= 500 && match(v, /^https?:\/\/[^ \t\r\n"<>]+$/))) ? null : 'must be an http:// or https:// URL',
	username: (v) => (length(v) <= 256 && !match(v, /[ \t\r\n"<>]/)) ? null : 'invalid',
	password: (v) => (length(v) <= 256 && match(v, /^[\x20-\x7e]*$/)) ? null : 'printable ASCII, up to 256 characters',
	periodic_enable: (v) => v in [ '0', '1' ] ? null : 'must be 0 or 1',
	/* the bounds the TR-069 data model applies in the current mode */
	periodic_interval: (v, mode) => {
		let min = voice.cwmp_periodic_min(mode), max = voice.CWMP_PERIODIC_MAX;

		return (match(v, /^[0-9]+$/) && +v >= min && +v <= max) ? null : `must be ${min}-${max} seconds`;
	},
	verify_tls: (v) => v in [ '0', '1' ] ? null : 'must be 0 or 1',
	ca_bundle: (v) => (v == '' || match(v, /^\/[A-Za-z0-9._\/-]+$/)) ? null : 'must be an absolute file path',
	discovery: (v) => v in [ 'manual', 'dhcp' ] ? null : 'must be manual or dhcp',
	provisioning_code: (v) => (length(v) <= 64 && match(v, /^[A-Za-z0-9.,_-]*$/)) ? null : 'invalid'
};

const CONNREQ_FIELDS = {
	cr_port: [ 'port', (v) => (match(v, /^[0-9]+$/) && +v >= 1 && +v <= 65535) ? null : 'must be a port number' ],
	cr_username: [ 'username', (v) => (length(v) <= 256 && match(v, /^[\x21-\x7e]*$/)) ? null : 'printable ASCII without spaces' ],
	cr_password: [ 'password', (v) => (length(v) <= 256 && match(v, /^[\x20-\x7e]*$/)) ? null : 'printable ASCII' ],
	lan_source: [ 'lan_source', (v) => (v == '' || match(v, /^[0-9]{1,3}(\.[0-9]{1,3}){3}(\/[0-9]{1,2})?$/)) ? null : 'must be an IPv4 address or CIDR' ]
};

const MAIN_FIELDS = {
	datamodel: (v) => v in [ 'igd', 'device' ] ? null : 'must be igd or device',
	interface: (v) => match(v, /^[A-Za-z0-9_]{1,15}$/) ? null : 'must be a logical interface name'
};

const IDENTITY_FIELDS = {
	source: (v) => v in [ 'ri', 'manual', 'openwrt' ] ? null : 'must be ri, manual or openwrt',
	manufacturer: (v) => (length(v) <= 64 && match(v, /^[\x20-\x7e]*$/) && !match(v, /[<>&"]/)) ? null : 'invalid',
	oui: (v) => (v == '' || match(v, /^[0-9A-Za-z]{1,6}$/)) ? null : 'up to 6 letters or hex digits',
	product_class: (v) => (length(v) <= 64 && match(v, /^[A-Za-z0-9._ -]*$/)) ? null : 'invalid',
	serial_number: (v) => (length(v) <= 64 && match(v, /^[A-Za-z0-9._-]*$/)) ? null : 'invalid',
	model_name: (v) => (length(v) <= 64 && match(v, /^[A-Za-z0-9._ -]*$/)) ? null : 'invalid'
};

function set_acs(req) {
	let c = cursor();
	let a = req.args ?? {};
	let errors = {};
	let acs = {}, connreq = {}, main = {}, ident = {};

	if (!c.load(CCONF))
		return err('package g2425g-cwmp is not installed');

	/* bounds of the mode this save ends in: set_mode in the same save
	 * is only staged (rpcd session), which this cursor does not see */
	let mode = (a.mode in MODES) ? a.mode : c.get(CCONF, 'main', 'mode');

	for (let k, chk in ACS_FIELDS) {
		if (a[k] == null) continue;
		let v = to_str(a[k]);
		let e = chk(v, mode);
		if (e) errors[k] = e; else acs[k] = v;
	}

	for (let k, spec in CONNREQ_FIELDS) {
		if (a[k] == null) continue;
		let v = to_str(a[k]);
		let e = spec[1](v);
		if (e) errors[k] = e; else connreq[spec[0]] = v;
	}

	for (let k, chk in MAIN_FIELDS) {
		if (a[k] == null) continue;
		let v = to_str(a[k]);
		let e = chk(v);
		if (e) errors[k] = e; else main[k] = v;
	}

	for (let k, chk in IDENTITY_FIELDS) {
		if (a.identity?.[k] == null) continue;
		let v = to_str(a.identity[k]);
		let e = chk(v);
		if (e) errors[`identity.${k}`] = e; else ident[k] = v;
	}

	if (length(errors))
		return err('invalid ACS settings', errors);

	let calls = [];

	if (length(acs)) push(calls, ...section_calls(CCONF, 'acs', 'acs', c.get(CCONF, 'acs') != null, acs));
	if (length(connreq)) push(calls, ...section_calls(CCONF, 'connreq', 'connreq', c.get(CCONF, 'connreq') != null, connreq));
	if (length(main)) push(calls, ...section_calls(CCONF, 'main', 'cwmp', c.get(CCONF, 'main') != null, main));
	if (length(ident)) push(calls, ...section_calls(CCONF, 'identity', 'identity', c.get(CCONF, 'identity') != null, ident));

	if (!length(calls))
		return err('nothing to change');

	return run_calls(req, [ ...calls, ...commit_calls(req, CCONF) ]);
}

function set_account(req) {
	let c = cursor();
	let a = req.args ?? {};

	if (!c.load(VCONF))
		return err('package g2425g-voice is not installed');

	let accounts = sections(c, VCONF, 'account');
	let id = a.id;
	let exists = id != null && accounts[id] != null;

	if (id == null) {
		for (let n = 0; n < 10; n++)
			if (!accounts[`sip${n}`]) { id = `sip${n}`; break; }
		if (id == null) return err('too many accounts');
	}

	if (!voice.valid_section_name(id))
		return err('invalid account id', { id: 'lower-case letters, digits and _ (max 16), starting with a letter' });
	if (!exists && length(accounts) >= 10)
		return err('too many accounts');

	let cur = accounts[id] ?? {};
	let values = {};

	for (let f in voice.ACCOUNT_FIELDS) {
		if (a[f] == null) continue;
		values[f] = (f == 'codec') ? a[f] : to_str(a[f]);
	}

	/* the merged account must validate; errors name fields only */
	let merged = { ...cur, ...values };
	let v = voice.validate_account(merged);
	let errors = {};

	for (let k, e in v.errors)
		if (values[k] != null || k in [ 'registrar', 'user' ])
			errors[k] = e;

	if (length(errors))
		return err('invalid account', errors);

	for (let k, val in values)
		values[k] = v.value[k];

	/* provisioning source: explicit, or edited fields become manual */
	if (a.source != null) {
		if (!(a.source in voice.SOURCES)) return err('invalid source', { source: 'must be manual or tr069' });
		values.source = a.source;
	}

	if (type(a.sources) == 'object') {
		for (let f, s in a.sources) {
			if (!(f in voice.ACCOUNT_FIELDS) || !(s in voice.SOURCES))
				return err('invalid sources', { [`sources.${f}`]: 'unknown field or source' });
			values[`src_${f}`] = s;
		}
	}
	else if (!a.keep_source) {
		for (let f in voice.ACCOUNT_FIELDS)
			if (values[f] != null && voice.field_source(cur, f) != 'manual')
				values[`src_${f}`] = 'manual';
	}

	if (!exists) {
		let max = 0;

		for (let n, x in accounts)
			if (+x.instance > max) max = +x.instance;

		values.instance = '' + (max + 1);
		if (values.source == null) values.source = 'manual';
		if (values.line == null) values.line = 'line0';
	}

	/* never stage an empty password over a set one by accident: '' clears
	 * it only when clear_password is true */
	if (values.password == '' && !a.clear_password)
		delete values.password;

	return run_calls(req, [ ...section_calls(VCONF, id, 'account', exists, values), ...commit_calls(req, VCONF) ]);
}

function del_account(req) {
	let c = cursor();
	let id = req.args?.id;

	if (!c.load(VCONF))
		return err('package g2425g-voice is not installed');
	if (id == null || c.get(VCONF, id) != 'account')
		return err('no such account', { id: 'unknown' });

	return run_calls(req, [ [ 'uci', 'delete', { config: VCONF, section: id } ], ...commit_calls(req, VCONF) ]);
}

function set_service(req) {
	let c = cursor();
	let a = req.args ?? {};

	if (!c.load(VCONF))
		return err('package g2425g-voice is not installed');
	if (type(a.enabled) != 'bool' && !(a.enabled in [ 0, 1, '0', '1' ]))
		return err('enabled must be true or false', { enabled: 'invalid' });

	let on = type(a.enabled) == 'bool' ? a.enabled : (+a.enabled == 1);
	let values = { enabled: to_str(on) };

	/* procd only reacts to the commit (reload trigger) when the service is
	 * registered: make sure the init script is enabled and started */
	function after() {
		let registered = ubus.call('service', 'list', { name: VCONF })?.[VCONF] != null;

		if (on)
			system('/etc/init.d/g2425g-voice enabled || /etc/init.d/g2425g-voice enable');
		if (!registered)
			system('/etc/init.d/g2425g-voice start >/dev/null 2>&1 &');
	}

	return run_calls(req, [ ...section_calls(VCONF, 'main', 'voice', c.get(VCONF, 'main') != null, values), ...commit_calls(req, VCONF) ], after);
}

function set_softphone(req) {
	let c = cursor();
	let a = req.args ?? {};
	let values = {};

	if (!c.load(VCONF))
		return err('package g2425g-voice is not installed');

	for (let k in [ 'enabled', 'username', 'extension', 'line_extension' ])
		if (a[k] != null) values[k] = to_str(a[k]);

	let cur = c.get_all(VCONF, 'lan_softphone') ?? {};
	let v = voice.validate_softphone({ ...cur, ...values });
	let errors = {};

	for (let k, e in v.errors)
		if (values[k] != null || k == 'line_extension') errors[k] = e;
	if (length(errors))
		return err('invalid softphone settings', errors);

	for (let k, val in values)
		values[k] = v.value[k];

	/* the service generates a new one on the next start/reload */
	if (a.regenerate_password && (cur.password ?? '') != '')
		values.password = '';

	if (!length(values))
		return err('nothing to change');

	return run_calls(req, [ ...section_calls(VCONF, 'lan_softphone', 'softphone', c.get(VCONF, 'lan_softphone') != null, values), ...commit_calls(req, VCONF) ]);
}

function set_webphone(req) {
	let c = cursor();
	let a = req.args ?? {};
	let values = {};

	if (!c.load(VCONF))
		return err('package g2425g-voice is not installed');

	for (let k in [ 'enabled', 'extension', 'line_extension', 'port' ])
		if (a[k] != null) values[k] = to_str(a[k]);

	let cur = c.get_all(VCONF, 'webphone') ?? {};
	let v = voice.validate_webphone({ ...cur, ...values });
	let errors = {};

	for (let k, e in v.errors)
		if (values[k] != null || k == 'line_extension') errors[k] = e;
	if (length(errors))
		return err('invalid web phone settings', errors);

	for (let k, val in values)
		values[k] = v.value[k];

	/* the service generates a new one on the next start/reload */
	if (a.regenerate_password && (cur.password ?? '') != '')
		values.password = '';

	if (!length(values))
		return err('nothing to change');

	return run_calls(req, [ ...section_calls(VCONF, 'webphone', 'webphone', c.get(VCONF, 'webphone') != null, values), ...commit_calls(req, VCONF) ]);
}

/* the dialer page's login: only once the service runs the web phone */
function webphone_login() {
	let c = cursor();

	if (!c.load(VCONF))
		return err('package g2425g-voice is not installed');

	let w = voice.validate_webphone(c.get_all(VCONF, 'webphone') ?? {}).value;
	let rj = read_json(`${VSTATE}/render.json`);

	if (w.enabled != '1')
		return err('the web phone is off (Settings > Phone > Web phone)');
	if (!rj?.webphone || w.password == '')
		return err('the phone service has not started the web phone yet: ' + join('; ', filter(rj?.warnings ?? [], (x) => match(x, /^webphone/))));

	/* the secure websocket listens on the LAN address (any address when
	 * the service binds to all): the page connects there, not to whatever
	 * name the browser used for the web interface */
	return { ok: true, username: 'webphone', password: w.password, host: rj.lan_ip ?? null, port: +w.port, extension: w.extension,
		line_extension: w.line_extension };
}

function set_voice(req) {
	let c = cursor();
	let a = req.args ?? {};
	let values = {};

	if (!c.load(VCONF))
		return err('package g2425g-voice is not installed');

	for (let k in [ 'enabled', 'config_source', 'region', 'sip_port', 'rtp_start', 'rtp_end', 'bind', 'test_extensions', 'lan_interface', 'wan_interface',
	                'call_log', 'call_log_keep' ])
		if (a[k] != null) values[k] = to_str(a[k]);

	let v = voice.validate_main({ ...(c.get_all(VCONF, 'main') ?? {}), ...values });
	let errors = {};

	for (let k, e in v.errors)
		if (values[k] != null || k == 'rtp_end') errors[k] = e;
	if (length(errors))
		return err('invalid voice settings', errors);
	if (!length(values))
		return err('nothing to change');

	for (let k, val in values)
		values[k] = v.value[k];

	return run_calls(req, [ ...section_calls(VCONF, 'main', 'voice', c.get(VCONF, 'main') != null, values), ...commit_calls(req, VCONF) ]);
}

function set_line(req) {
	let c = cursor();
	let a = req.args ?? {};
	let id = a.id ?? 'line0';
	let values = {};

	if (!c.load(VCONF))
		return err('package g2425g-voice is not installed');
	if (!match(id, /^line[0-9]$/))
		return err('invalid line id', { id: 'line0..line9' });

	for (let k in [ 'enabled', 'callerid_name', 'callerid_number', 'outgoing_account', 'hardware_dtmf', 'hotline' ])
		if (a[k] != null) values[k] = to_str(a[k]);

	let v = voice.validate_line({ ...(c.get_all(VCONF, id) ?? {}), ...values });

	if (length(v.errors))
		return err('invalid line settings', v.errors);
	if (!length(values))
		return err('nothing to change');

	for (let k, val in values)
		values[k] = v.value[k];

	return run_calls(req, [ ...section_calls(VCONF, id, 'line', c.get(VCONF, id) != null, values), ...commit_calls(req, VCONF) ]);
}

/*
 * The phone port's firmware from this router's own stock firmware: the
 * stock slot ("linux", else "image1") opened read-only, the two files
 * written to DXS_FW_DIR (tmp + rename) only when their SHA-256 matches
 * the stock G-2425G-A copies. Nothing is downloaded. A few seconds.
 */
function copy_firmware_from_stock() {
	if (!access(DXS_EXTRACT, 'x'))
		return err('package g2425g-dxs-extract is not installed');

	let p = popen(`${DXS_EXTRACT} -o ${DXS_FW_DIR} 2>&1`);

	if (!p)
		return err('cannot run g2425g-dxs-extract');

	let out = p.read('all') ?? '';
	let rc = p.close();
	let lines = filter(split(trim(out), '\n'), (l) => l != '');
	let missing = filter(DXS_FW, (f) => !((stat(`${DXS_FW_DIR}/${f}`)?.size ?? 0) > 0));

	if (rc != 0) {
		/* g2425g-dxs-extract: 2 not found, 3 SHA-256 mismatch, else I/O */
		let why = 'reading the stock firmware failed';

		if (rc == 2)
			why = 'the stock firmware or the files in it were not found on this router (slot A no longer holds the stock firmware?)';
		else if (rc == 3)
			why = 'the files in the stock firmware are not the expected version (SHA-256 mismatch); nothing was written';

		return { ok: false, error: why, code: rc, output: lines, firmware_missing: missing };
	}

	/* the service does not start without the files: start it now */
	let c = cursor();
	let restarted = false;

	if (!length(missing) && c.load(VCONF) && c.get(VCONF, 'main', 'enabled') == '1' && access('/etc/init.d/g2425g-voice')) {
		system('/etc/init.d/g2425g-voice restart >/dev/null 2>&1 &');
		restarted = true;
	}

	return { ok: length(missing) == 0, error: length(missing) ? 'files still missing after the copy' : null,
		output: lines, firmware_missing: missing, service_restarted: restarted };
}

/* start the add-on installer in the background; poll status.addon */
function install_addon() {
	if (!access(ADDON, 'x'))
		return err('the voice add-on installer is missing');
	if (access('/usr/sbin/asterisk'))
		return { ok: true, state: 'done', detail: 'Asterisk is already installed' };

	let ad = read_json(ADDON_STATE);

	if ((ad?.state in [ 'starting', 'downloading', 'verifying', 'installing', 'restarting' ]) && addon_busy())
		return { ok: true, state: ad.state, detail: ad.detail, busy: true };

	system(`mkdir -p ${VSTATE}; printf '{"state":"starting","detail":"","time":%s}\\n' "$(date +%s)" > ${ADDON_STATE}`);
	/* setsid: survives rpcd; the script locks, one run at a time */
	system(`setsid ${ADDON} install </dev/null >/dev/null 2>&1 &`);

	return { ok: true, state: 'starting', busy: true };
}

function call_log(req) {
	let c = cursor();

	if (!c.load(VCONF))
		return err('package g2425g-voice is not installed');

	let m = voice.validate_main(c.get_all(VCONF, 'main') ?? {}).value;
	let st = call_log_state(m);
	let limit = +(req.args?.limit ?? CALLS_MAX);

	if (!(limit >= 1 && limit <= CALLS_MAX)) limit = CALLS_MAX;

	return { ok: true, ...st, calls: st.enabled ? slice(call_log_calls(), 0, limit) : [] };
}

function call_log_seen() {
	let newest = filter(call_log_calls(), (c) => c.status == 'missed')[0];
	let t = newest?.time ?? 0;

	if (t > calls_seen()) {
		mkdir(VSTATE, 0700);
		writefile(CALLS_SEEN, `${t}\n`);
	}

	return { ok: true, seen: calls_seen(), missed: 0 };
}

function clear_call_log() {
	if (access(CALLLOG, 'x'))
		system(`${CALLLOG} clear`);
	else
		for (let f in [ voice.CALL_LOG, voice.CALL_LOG_KEEP, CALLS_SEEN ])
			unlink(f);
	calls_cache = null;

	return { ok: !access(voice.CALL_LOG) && !access(voice.CALL_LOG_KEEP) };
}

const methods = {
	status: { call: () => status() },

	call_log: { args: { limit: 200 }, call: call_log },

	call_log_seen: { call: () => call_log_seen() },

	clear_call_log: { call: () => clear_call_log() },

	install_addon: { call: () => install_addon() },

	copy_firmware_from_stock: { call: () => copy_firmware_from_stock() },

	set_mode: {
		args: { mode: 'mode', allow_firmware_download: false, voice_only_mgmt: false, apply_all: false, commit: false },
		call: set_mode
	},

	set_acs: {
		args: {
			url: 'url', username: 'username', password: 'password',
			periodic_enable: false, periodic_interval: 3600,
			verify_tls: false, ca_bundle: 'path', discovery: 'manual',
			provisioning_code: 'code',
			cr_port: 7547, cr_username: 'user', cr_password: 'pass', lan_source: 'ip',
			datamodel: 'igd', interface: 'wan',
			identity: {},
			mode: 'mode',
			commit: false
		},
		call: set_acs
	},

	set_account: {
		args: {
			id: 'id', enabled: false,
			registrar: 'host', registrar_port: 5060, proxy: 'host', proxy_port: 5060,
			outbound_proxy: 'host', outbound_proxy_port: 5060, domain: 'host',
			user: 'user', auth_user: 'user', password: 'pass', clear_password: false,
			display_name: 'name', transport: 'udp', ip_version: 'auto', expiry: 3600, codec: [],
			dtmf_mode: 'rfc4733', line: 'line0',
			source: 'manual', sources: {}, keep_source: false,
			commit: false
		},
		call: set_account
	},

	del_account: { args: { id: 'id', commit: false }, call: del_account },

	set_voice: {
		args: { enabled: false, config_source: 'generated', region: 'us', sip_port: 5060, rtp_start: 10000, rtp_end: 10200,
			bind: 'lan', test_extensions: false, lan_interface: 'lan', wan_interface: 'wan', call_log: false, call_log_keep: false, commit: false },
		call: set_voice
	},

	set_service: {
		args: { enabled: false, commit: false },
		call: set_service
	},

	set_softphone: {
		args: { enabled: false, username: 'user', extension: '100', line_extension: '200', regenerate_password: false, commit: false },
		call: set_softphone
	},

	set_webphone: {
		args: { enabled: false, extension: '101', line_extension: '200', port: '8089', regenerate_password: false, commit: false },
		call: set_webphone
	},

	webphone_login: {
		call: webphone_login
	},

	set_line: {
		args: { id: 'line0', enabled: false, callerid_name: 'name', callerid_number: 'num', outgoing_account: 'id', hardware_dtmf: false, hotline: 'num', commit: false },
		call: set_line
	},

	inform: {
		call: function(req) {
			if (!procs().easycwmpd)
				return err('the CWMP client is not running (mode off or no ACS URL)');

			return ubus.defer('tr069', 'inform', { event: '6 CONNECTION REQUEST' }, (rc) => req.reply({ ok: rc == 0 }));
		}
	}
};

return { 'cortex.voice': methods };
