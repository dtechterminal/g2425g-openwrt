// SPDX-License-Identifier: GPL-2.0-only
//
// g2425g.cwmp: the TR-069 data model and the RPC policy ("mode guard")
// of the G-2425G port. Pure code: every UCI read/write and runtime fact
// goes through the `store` and `sys` objects passed in, so the host tests
// drive it with an in-memory store.
//
// Roots (one per device, g2425g-cwmp.main.datamodel):
//   igd    InternetGatewayDevice. (TR-098 + TR-104 v1 VoiceProfile/Line),
//          what Nokia/ALCL ISP ACSs commonly expect
//   device Device. (TR-181 + TR-104 v2 SIP.Client/SIP.Network)
//
// Only DeviceInfo, ManagementServer and the voice service are modelled;
// anything else is "9005 Invalid parameter name" -- except in the
// "provision" mode, where every parameter the ACS sets is classified
// (provision_set below): VoIP, the WAN connection and IPTV are taken,
// everything else is recorded and answered as accepted.
'use strict';

import * as voice from 'g2425g.voice';

/* provision: take only what this router needs from the ISP (VoIP, the
 * WAN connection, IPTV); every other pushed setting is recorded and not
 * applied (unless main.apply_all), firmware is never downloaded */
export const MODES = [ 'off', 'voice-only', 'provision', 'full' ];

/* ---------------------------------------------------------------- policy */

export const FIRMWARE = '1 Firmware Upgrade Image';
/* config restore (sysupgrade -r: the ACS may replace any overlay file,
 * i.e. root) and config backup (sysupgrade -b: shadow, dropbear keys,
 * Wi-Fi PSKs, SIP passwords): full mode with allow_config_transfer=1 only */
export const CONFIG_DOWNLOAD = '3 Vendor Configuration File';
export const CONFIG_UPLOAD = '1 Vendor Configuration File';
export const DOWNLOAD_TYPES = [ FIRMWARE, CONFIG_DOWNLOAD ];
export const UPLOAD_TYPES = [ CONFIG_UPLOAD, '2 Vendor Log File' ];
export const VOICE_ONLY_MIN_SCHEDULE = voice.CWMP_VOICE_ONLY_MIN;
/* PeriodicInformInterval bounds (defined in g2425g.voice, which
 * cortex.voice shares; see there) */
export const PERIODIC_MIN = voice.CWMP_PERIODIC_MIN;
export const PERIODIC_MAX = voice.CWMP_PERIODIC_MAX;

/* lowest PeriodicInformInterval the ACS may set in this mode */
export function periodic_min(mode) {
	return voice.cwmp_periodic_min(mode);
}

export function root_of(dm) {
	return dm == 'device' ? 'Device.' : 'InternetGatewayDevice.';
}

export function voice_prefix(dm) {
	return `${root_of(dm)}Services.VoiceService.`;
}

/* ManagementServer parameters an ACS may set in voice-only mode when
 * g2425g-cwmp.main.voice_only_mgmt=1 (never URL/Username/Password). */
export const MGMT_SOFT = [
	'PeriodicInformEnable', 'PeriodicInformInterval', 'PeriodicInformTime',
	'ConnectionRequestUsername', 'ConnectionRequestPassword'
];

function in_voice(name, dm) {
	let p = voice_prefix(dm);

	return substr(name, 0, length(p)) == p;
}

function soft_mgmt(name, dm) {
	for (let m in MGMT_SOFT)
		if (name == `${root_of(dm)}ManagementServer.${m}`)
			return true;

	return false;
}

/*
 * guard(req, ctx) -> { allow: bool, fault: '9001'|..., faults: [[name, code]], reason }
 *   req: { method, parameters: [names], file_type, delay }
 *   ctx: { mode, datamodel, allow_firmware_download, allow_config_transfer,
 *          voice_only_mgmt, capture_firmware }
 */
export function guard(req, ctx) {
	let mode = ctx?.mode;
	let dm = ctx?.datamodel ?? 'igd';
	let m = req?.method;
	let names = req?.parameters ?? [];
	let deny = (fault, reason, faults) => ({ allow: false, fault, reason, faults: faults ?? [] });
	let allow = { allow: true, faults: [] };
	/* provision: the data model takes what it needs and records the rest,
	 * so the writes themselves are not refused here */
	let prov = (mode == 'provision');

	if (!(mode in [ 'voice-only', 'provision', 'full' ]))
		return deny('9001', 'cwmp mode is off');

	switch (m) {
	case 'GetRPCMethods':
	case 'GetParameterValues':
	case 'GetParameterNames':
	case 'GetParameterAttributes':
		/* reads: the data model only holds device info, management
		 * server and voice; passwords read back empty */
		return allow;

	case 'SetParameterValues': {
		if (mode == 'full' || prov) return allow;

		let bad = [];

		for (let n in names)
			if (!in_voice(n, dm) && !(ctx?.voice_only_mgmt && soft_mgmt(n, dm)))
				push(bad, [ n, '9008' ]);

		return length(bad) ? deny('9001', 'SetParameterValues outside the voice service', bad) : allow;
	}

	case 'SetParameterAttributes':
	case 'AddObject':
	case 'DeleteObject': {
		if (mode == 'full' || prov) return allow;

		for (let n in names)
			if (!in_voice(n, dm))
				return deny('9001', `${m} outside the voice service`);

		return allow;
	}

	case 'Download':
		/* firmware-capture mode (ctx.capture_firmware): accept a firmware
		 * Download we would otherwise refuse, in any mode, so the image the
		 * ACS offers can be kept for analysis. The data-model side fetches
		 * it and never flashes it; see capture_firmware_image in cwmp-dm.uc. */
		if (req?.file_type == FIRMWARE && ctx?.capture_firmware)
			return allow;
		/* provision: every Download is accepted so the ACS's RPC succeeds;
		 * firmware (and any other file type) is never fetched and ends in a
		 * TransferComplete with fault 9001, a vendor configuration file is
		 * fetched into tmpfs and only its wanted parameters are applied
		 * (cwmp-dm.uc, case 'download') */
		if (prov)
			return allow;
		if (mode != 'full')
			return deny('9001', 'Download refused in voice-only mode');
		if (req?.file_type == FIRMWARE && !ctx?.allow_firmware_download)
			return deny('9001', 'firmware Download refused (allow_firmware_download=0)');
		if (req?.file_type == CONFIG_DOWNLOAD && !ctx?.allow_config_transfer)
			return deny('9001', 'configuration Download refused (allow_config_transfer=0)');
		if (!(req?.file_type in DOWNLOAD_TYPES))
			return deny('9003', 'unsupported Download FileType');
		return allow;

	case 'Upload':
		/* nothing of this router (configuration, logs) goes to the ACS */
		if (prov)
			return deny('9001', 'Upload refused in provision mode');
		if (mode != 'full')
			return deny('9001', 'Upload refused in voice-only mode');
		if (req?.file_type == CONFIG_UPLOAD && !ctx?.allow_config_transfer)
			return deny('9001', 'configuration Upload refused (allow_config_transfer=0)');
		if (!(req?.file_type in UPLOAD_TYPES))
			return deny('9003', 'unsupported Upload FileType');
		return allow;

	case 'Reboot':
		/* provision: answered, then emulated (the client restarts with
		 * "1 BOOT" + "M Reboot"); the router itself does not reboot */
		if (prov) return allow;
		return mode == 'full' ? allow : deny('9001', `${m} refused in voice-only mode`);

	case 'FactoryReset':
		return mode == 'full' ? allow : deny('9001', `${m} refused in ${mode} mode`);

	case 'ScheduleInform': {
		let d = +(req?.delay ?? 0);

		if (!match(req?.delay ?? '', /^[0-9]+$/) || d < 1)
			return deny('9003', 'ScheduleInform needs DelaySeconds > 0');
		if (mode != 'full' && d < VOICE_ONLY_MIN_SCHEDULE)
			return deny('9001', `ScheduleInform below ${VOICE_ONLY_MIN_SCHEDULE} s refused in ${mode} mode`);
		return allow;
	}
	}

	/* anything else (vendor or future RPCs): refuse unless full */
	return mode == 'full' ? allow : deny('9001', `${m} refused in ${mode} mode`);
}

/* ------------------------------------------------------------ data model */

const T_STR = 'xsd:string';
const T_BOOL = 'xsd:boolean';
const T_UINT = 'xsd:unsignedInt';
const T_DATE = 'xsd:dateTime';

function parse_bool(v) {
	let l = lc(v ?? '');

	if (l in [ '1', 'true' ]) return '1';
	if (l in [ '0', 'false' ]) return '0';
	return null;
}

function parse_uint(v, min, max) {
	if (!match(v ?? '', /^[0-9]{1,10}$/)) return null;

	let n = +v;

	return (n >= (min ?? 0) && n <= (max ?? 4294967295)) ? n : null;
}

const TRANSPORT_TR = { udp: 'UDP', tcp: 'TCP', tls: 'TLS' };
const DTMF_V1 = { rfc4733: 'RFC2833', inband: 'InBand', info: 'SIPInfo', auto: 'RFC2833' };
const DTMF_V2 = { rfc4733: 'RFC4733', inband: 'InBand', info: 'SIPInfo', auto: 'RFC4733' };

function dtmf_from_tr(v) {
	switch (v) {
	case 'RFC2833': case 'RFC4733': return 'rfc4733';
	case 'InBand': return 'inband';
	case 'SIPInfo': return 'info';
	}
	return null;
}

function codecs_to_tr(list) {
	return join(',', map(list ?? [], (c) => voice.CODECS[c] ?? c));
}

function codecs_from_tr(v) {
	let out = [];

	for (let n in split(v ?? '', /[ ,]+/)) {
		if (n == '') continue;

		let found = null;

		for (let k, tr in voice.CODECS)
			if (lc(tr) == lc(n) || k == lc(n)) found = k;

		if (!found) return null;
		push(out, found);
	}

	return length(out) ? out : null;
}

/*
 * Account field accessor: get/set one field, checked with g2425g.voice.
 * set() returns a fault code or null.
 */
function acc_field(store, name, field, opts) {
	return {
		get: () => store.account(name)?.[field] ?? '',
		set: function(v) {
			let acc = store.account(name);

			if (acc == null) return '9005';
			if (voice.field_source(acc, field) == 'manual') return '9008';

			let probe = {};
			probe[field] = v;

			let r = voice.validate_account(probe);

			if (r.errors[field]) return '9007';

			store.set_account(name, field, r.value[field]);
			return null;
		}
	};
}

function port_param(store, name, field) {
	let f = acc_field(store, name, field);

	return {
		type: T_UINT,
		get: () => f.get() == '' ? '0' : f.get(),
		set: function(v) {
			let n = parse_uint(v, 0, 65535);

			if (n == null) return '9007';
			return f.set(n == 0 ? '' : '' + n);
		}
	};
}

function transport_param(store, name) {
	let f = acc_field(store, name, 'transport');

	return {
		type: T_STR,
		get: () => TRANSPORT_TR[f.get() || 'udp'],
		set: (v) => (lc(v) in voice.TRANSPORTS) ? f.set(lc(v)) : '9007'
	};
}

function enable_param(store, name, v1) {
	let f = acc_field(store, name, 'enabled');

	if (v1)
		return {
			type: T_STR,
			get: () => f.get() == '1' ? 'Enabled' : 'Disabled',
			set: function(v) {
				if (v == 'Enabled') return f.set('1');
				if (v in [ 'Disabled', 'Quiescent' ]) return f.set('0');
				return '9007';
			}
		};

	return {
		type: T_BOOL,
		get: () => f.get() == '1' ? '1' : '0',
		set: (v) => parse_bool(v) != null ? f.set(parse_bool(v)) : '9007'
	};
}

function str_param(store, name, field) {
	let f = acc_field(store, name, field);

	return { type: T_STR, get: f.get, set: f.set };
}

function secret_param(store, name, field) {
	let f = acc_field(store, name, field);

	/* GetParameterValues on a password returns an empty string (TR-098/181) */
	return { type: T_STR, secret: true, get: () => '', set: f.set };
}

function expiry_param(store, name) {
	let f = acc_field(store, name, 'expiry');

	return {
		type: T_UINT,
		get: () => f.get() || '3600',
		set: (v) => parse_uint(v, 60, 86400) != null ? f.set('' + +v) : '9007'
	};
}

function codecs_param(store, name) {
	let f = acc_field(store, name, 'codec');

	return {
		type: T_STR,
		get: () => codecs_to_tr(store.account(name)?.codec),
		set: function(v) {
			let c = codecs_from_tr(v);

			return c ? f.set(c) : '9007';
		}
	};
}

function dtmf_param(store, name, table) {
	let f = acc_field(store, name, 'dtmf_mode');

	return {
		type: T_STR,
		get: () => table[f.get() || 'rfc4733'],
		set: (v) => dtmf_from_tr(v) ? f.set(dtmf_from_tr(v)) : '9007'
	};
}

/* SIP URI "sip:user@domain" or a bare user; sets user (and domain) */
function uri_param(store, name, with_scheme) {
	let fu = acc_field(store, name, 'user');
	let fd = acc_field(store, name, 'domain');

	return {
		type: T_STR,
		get: function() {
			let a = store.account(name) ?? {};

			if (!with_scheme) return a.user ?? '';
			if ((a.user ?? '') == '') return '';
			return `sip:${a.user}@${voice.uri_host((a.domain ?? '') != '' ? a.domain : (a.registrar ?? ''))}`;
		},
		set: function(v) {
			let m = match(v, /^(sips?:)?([^@:;]+)(@([^;:>]+))?$/);

			if (v == '') return fu.set('');
			if (!m) return '9007';

			let e = fu.set(m[2]);

			if (e == null && m[4] != null) e = fd.set(m[4]);
			return e;
		}
	};
}

function line_ref_param(store, name, v1) {
	let f = acc_field(store, name, 'line');

	return {
		type: T_STR,
		get: function() {
			let l = f.get();

			if (l == '') return '';
			return v1 ? '' + (+substr(l, 4) + 1) : l;
		},
		set: function(v) {
			if (v == '') return f.set('');
			if (v1) {
				let n = parse_uint(v, 1, 10);

				return n == null ? '9007' : f.set(`line${n - 1}`);
			}
			return match(v, /^line[0-9]$/) ? f.set(v) : '9007';
		}
	};
}

function reg_status(sys, name, v1) {
	return {
		type: T_STR,
		get: function() {
			let acc = sys.store.account(name) ?? {};
			let st = sys.registration?.(name);

			if (acc.enabled != '1' || sys.store.voice_main()?.enabled != '1') return 'Disabled';
			if (st == 'registered') return 'Up';
			if (st in [ 'rejected', 'unregistered' ]) return 'Error';
			/* nothing to register with */
			if (sys.asterisk_running?.() === false) return 'Error';
			return 'Registering';
		}
	};
}

function ro(type, value) {
	return { type, get: () => '' + (value ?? '') };
}

function ro_fn(type, fn) {
	return { type, get: () => '' + (fn() ?? '') };
}

function mgmt_params(R, sys) {
	let s = sys.store;
	let cw = (sec, opt) => s.cwmp(sec, opt) ?? '';
	let w = (sec, opt, check) => function(v) {
		let r = check ? check(v) : v;

		if (r == null) return '9007';
		s.set_cwmp(sec, opt, r);
		return null;
	};
	let url_ok = (v) => (length(v) <= 500 && match(v, /^https?:\/\/[^ \t\r\n"<>]+$/)) ? v : null;
	let txt_ok = (v) => (length(v) <= 256 && match(v, /^[\x20-\x7e]*$/)) ? v : null;
	let P = `${R}ManagementServer.`;
	let o = {};

	o[`${P}URL`] = { type: T_STR, get: () => sys.acs_url(), set: w('acs', 'url', url_ok), mgmt: true };
	o[`${P}Username`] = { type: T_STR, get: () => cw('acs', 'username'), set: w('acs', 'username', txt_ok), mgmt: true };
	o[`${P}Password`] = { type: T_STR, secret: true, get: () => '', set: w('acs', 'password', txt_ok), mgmt: true };
	o[`${P}PeriodicInformEnable`] = { type: T_BOOL, get: () => cw('acs', 'periodic_enable') == '0' ? '0' : '1', set: w('acs', 'periodic_enable', parse_bool), mgmt: true, soft: true };
	o[`${P}PeriodicInformInterval`] = {
		type: T_UINT, get: () => cw('acs', 'periodic_interval') || '3600',
		set: w('acs', 'periodic_interval', (v) => {
			/* voice-only: no tight loops */
			return parse_uint(v, periodic_min(sys.mode), PERIODIC_MAX) != null ? '' + +v : null;
		}),
		mgmt: true, soft: true
	};
	o[`${P}PeriodicInformTime`] = {
		type: T_DATE, get: () => cw('acs', 'periodic_time') || '0001-01-01T00:00:00Z',
		set: w('acs', 'periodic_time', (v) => match(v, /^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(Z|[+-][0-9]{2}:?[0-9]{2})?$/) ? v : null),
		mgmt: true, soft: true
	};
	o[`${P}ParameterKey`] = ro_fn(T_STR, () => cw('acs', 'parameter_key'));
	o[`${P}ConnectionRequestURL`] = ro_fn(T_STR, () => sys.cr_url());
	o[`${P}ConnectionRequestUsername`] = { type: T_STR, get: () => cw('connreq', 'username'), set: w('connreq', 'username', (v) => (length(v) <= 256 && match(v, /^[\x21-\x7e]+$/)) ? v : null), mgmt: true, soft: true };
	o[`${P}ConnectionRequestPassword`] = { type: T_STR, secret: true, get: () => '', set: w('connreq', 'password', (v) => (length(v) <= 256 && match(v, /^[\x20-\x7e]+$/)) ? v : null), mgmt: true, soft: true };
	o[`${P}UpgradesManaged`] = ro(T_BOOL, '0');

	return o;
}

function devinfo_params(R, sys, v1) {
	let d = sys.deviceinfo();
	let P = `${R}DeviceInfo.`;
	let o = {};

	o[`${P}Manufacturer`] = ro(T_STR, d.manufacturer);
	o[`${P}ManufacturerOUI`] = ro(T_STR, d.oui);
	o[`${P}ModelName`] = ro(T_STR, d.model_name);
	o[`${P}Description`] = ro(T_STR, d.description);
	o[`${P}ProductClass`] = ro(T_STR, d.product_class);
	o[`${P}SerialNumber`] = ro(T_STR, d.serial_number);
	o[`${P}HardwareVersion`] = ro(T_STR, d.hardware_version);
	o[`${P}SoftwareVersion`] = ro(T_STR, d.software_version);
	if (v1)
		o[`${P}SpecVersion`] = ro(T_STR, '1.0');
	o[`${P}ProvisioningCode`] = {
		type: T_STR,
		get: () => sys.store.cwmp('acs', 'provisioning_code') ?? '',
		set: function(v) {
			if (length(v) > 64 || !match(v, /^[A-Za-z0-9.,_-]*$/)) return '9007';
			sys.store.set_cwmp('acs', 'provisioning_code', v);
			return null;
		},
		mgmt: true
	};
	o[`${P}UpTime`] = ro_fn(T_UINT, () => sys.uptime());

	return o;
}

function region_param(sys) {
	return {
		type: T_STR,
		get: () => voice.region_to_iso(sys.store.voice_main()?.region ?? 'us'),
		set: function(v) {
			let r = voice.region_from_iso(v);

			if (!r) return '9007';
			sys.store.set_voice_main('region', r);
			return null;
		}
	};
}

/* "Apply all ISP-pushed settings" (provision mode, main.apply_all=1):
 * the other ISP settings that map onto OpenWrt -- the Wi-Fi network
 * names, passphrases and on/off (wifi-iface sections in order) and the
 * NTP servers. Only in the model while apply_all is on, so the ACS does
 * not even read them otherwise. */
function wifi_ssid(sys, sec) {
	return {
		type: T_STR,
		get: () => sys.store.wifi_get(sec, 'ssid') ?? '',
		set: function(v) {
			if (!match(v, /^[^\x01-\x1f\x7f]+$/) || length(v) > 32) return '9007';
			sys.store.set_wifi(sec, 'ssid', v);
			return null;
		}
	};
}

function wifi_key(sys, sec, hex) {
	return {
		type: T_STR, secret: true,
		get: () => '',
		set: function(v) {
			let okv = hex ? match(v, /^[0-9A-Fa-f]{64}$/) : (length(v) >= 8 && length(v) <= 63 && match(v, /^[\x20-\x7e]+$/));

			if (!okv) return '9007';
			if ((sys.store.wifi_get(sec, 'encryption') ?? 'none') in [ 'none', 'owe', '' ])
				sys.store.set_wifi(sec, 'encryption', 'psk2');
			sys.store.set_wifi(sec, 'key', v);
			return null;
		}
	};
}

function wifi_enable(sys, sec) {
	return {
		type: T_BOOL,
		get: () => sys.store.wifi_get(sec, 'disabled') == '1' ? '0' : '1',
		set: function(v) {
			let b = parse_bool(v);

			if (b == null) return '9007';
			sys.store.set_wifi(sec, 'disabled', b == '1' ? null : '1');
			return null;
		}
	};
}

function wifi_params(R, sys, v1) {
	let o = {};
	let ifs = sys.store.wifi_ifaces?.() ?? [];

	for (let i = 0; i < length(ifs); i++) {
		let sec = ifs[i];
		let P = v1 ? `${R}LANDevice.1.WLANConfiguration.${i + 1}.` : `${R}WiFi.SSID.${i + 1}.`;
		let A = v1 ? P : `${R}WiFi.AccessPoint.${i + 1}.Security.`;

		o[`${P}SSID`] = wifi_ssid(sys, sec);
		o[`${P}Enable`] = wifi_enable(sys, sec);
		o[`${A}KeyPassphrase`] = wifi_key(sys, sec, false);
		if (v1) {
			o[`${P}PreSharedKey.1.KeyPassphrase`] = wifi_key(sys, sec, false);
			o[`${P}PreSharedKey.1.PreSharedKey`] = wifi_key(sys, sec, true);
		}
	}

	return o;
}

function ntp_server(sys, i) {
	return {
		type: T_STR,
		get: () => sys.store.ntp_servers?.()?.[i] ?? '',
		set: function(v) {
			if (v != '' && (length(v) > 253 || !match(v, /^[A-Za-z0-9.:-]+$/))) return '9007';
			sys.store.set_ntp_server(i, v);
			return null;
		}
	};
}

function time_params(R, sys) {
	let o = {};

	if (!sys.store.ntp_servers) return o;

	for (let i = 0; i < 5; i++)
		o[`${R}Time.NTPServer${i + 1}`] = ntp_server(sys, i);

	return o;
}

/* accounts ordered by their TR instance number */
function instances(store) {
	let out = [];

	for (let name, a in store.accounts())
		push(out, [ +(a.instance ?? 0), name ]);

	return sort(filter(out, (x) => x[0] > 0), (a, b) => a[0] - b[0]);
}

/*
 * model(sys) -> { params: { name: desc }, tables: { prefix: desc }, objects: [names] }
 *   desc: { type, get(), set(v)?, secret?, mgmt?, soft? }
 *   tables: multi-instance tables AddObject/DeleteObject may use
 */
export function model(sys) {
	let dm = sys.datamodel ?? 'igd';
	let v1 = (dm != 'device');
	let R = root_of(dm);
	let V = `${R}Services.VoiceService.1.`;
	let st = sys.store;
	let p = {};
	let tables = {};
	let inst = instances(st);
	let caps = `${V}Capabilities.`;

	if (v1)
		p[`${R}DeviceSummary`] = ro(T_STR, 'InternetGatewayDevice:1.4[](Baseline:2), VoiceService:1.0[1](Endpoint:1, SIPEndpoint:1)');
	else
		p[`${R}RootDataModelVersion`] = ro(T_STR, '2.12');

	p = { ...p, ...devinfo_params(R, sys, v1), ...mgmt_params(R, sys) };

	p[`${R}Services.VoiceServiceNumberOfEntries`] = ro(T_UINT, 1);
	p[`${caps}MaxLineCount`] = ro(T_UINT, voice.MAX_ACCOUNTS);
	p[`${caps}SignalingProtocols`] = ro(T_STR, 'SIP');
	p[`${caps}Regions`] = ro(T_STR, join(',', map(filter(voice.REGIONS, (r) => r != 'us-old'), voice.region_to_iso)));
	p[`${caps}X_G2425G_Codecs`] = ro(T_STR, codecs_to_tr(keys(voice.CODECS)));

	if (v1) {
		p[`${caps}MaxProfileCount`] = ro(T_UINT, voice.MAX_ACCOUNTS);
		p[`${caps}DTMFMethods`] = ro(T_STR, 'InBand,RFC2833,SIPInfo');
		p[`${V}VoiceProfileNumberOfEntries`] = ro(T_UINT, length(inst));
		tables[`${V}VoiceProfile.`] = { kind: 'account' };

		for (let x in inst) {
			let n = x[1];
			let VP = `${V}VoiceProfile.${x[0]}.`;
			let L = `${VP}Line.1.`;

			p[`${VP}Enable`] = enable_param(st, n, true);
			p[`${VP}Region`] = region_param(sys);
			p[`${VP}DTMFMethod`] = dtmf_param(st, n, DTMF_V1);
			p[`${VP}NumberOfLines`] = ro(T_UINT, 1);
			p[`${VP}X_G2425G_Codecs`] = codecs_param(st, n);
			p[`${VP}SIP.ProxyServer`] = str_param(st, n, 'proxy');
			p[`${VP}SIP.ProxyServerPort`] = port_param(st, n, 'proxy_port');
			p[`${VP}SIP.ProxyServerTransport`] = transport_param(st, n);
			p[`${VP}SIP.RegistrarServer`] = str_param(st, n, 'registrar');
			p[`${VP}SIP.RegistrarServerPort`] = port_param(st, n, 'registrar_port');
			p[`${VP}SIP.RegistrarServerTransport`] = transport_param(st, n);
			p[`${VP}SIP.UserAgentDomain`] = str_param(st, n, 'domain');
			p[`${VP}SIP.OutboundProxy`] = str_param(st, n, 'outbound_proxy');
			p[`${VP}SIP.OutboundProxyPort`] = port_param(st, n, 'outbound_proxy_port');
			p[`${VP}SIP.RegisterExpires`] = expiry_param(st, n);
			p[`${L}Enable`] = enable_param(st, n, true);
			p[`${L}DirectoryNumber`] = uri_param(st, n, false);
			p[`${L}Status`] = reg_status(sys, n, true);
			p[`${L}PhyReferenceList`] = line_ref_param(st, n, true);
			p[`${L}SIP.AuthUserName`] = str_param(st, n, 'auth_user');
			p[`${L}SIP.AuthPassword`] = secret_param(st, n, 'password');
			p[`${L}SIP.URI`] = uri_param(st, n, false);
			p[`${L}CallingFeatures.CallerIDName`] = str_param(st, n, 'display_name');
		}
	}
	else {
		let S = `${V}SIP.`;

		p[`${caps}DTMFMethods`] = ro(T_STR, 'InBand,RFC4733,SIPInfo');
		p[`${V}POTS.Region`] = region_param(sys);
		p[`${V}POTS.FXSNumberOfEntries`] = ro(T_UINT, 1);
		p[`${V}POTS.FXS.1.Name`] = ro(T_STR, 'line0');
		p[`${S}ClientNumberOfEntries`] = ro(T_UINT, length(inst));
		p[`${S}NetworkNumberOfEntries`] = ro(T_UINT, length(inst));
		p[`${V}VoIPProfileNumberOfEntries`] = ro(T_UINT, length(inst));
		p[`${V}CallControl.LineNumberOfEntries`] = ro(T_UINT, length(inst));
		tables[`${S}Client.`] = { kind: 'account' };

		for (let x in inst) {
			let n = x[1], i = x[0];
			let N = `${S}Network.${i}.`, C = `${S}Client.${i}.`;
			let VP = `${V}VoIPProfile.${i}.`, CL = `${V}CallControl.Line.${i}.`;

			p[`${N}Enable`] = enable_param(st, n, false);
			p[`${N}ProxyServer`] = str_param(st, n, 'proxy');
			p[`${N}ProxyServerPort`] = port_param(st, n, 'proxy_port');
			p[`${N}ProxyServerTransport`] = transport_param(st, n);
			p[`${N}RegistrarServer`] = str_param(st, n, 'registrar');
			p[`${N}RegistrarServerPort`] = port_param(st, n, 'registrar_port');
			p[`${N}RegistrarServerTransport`] = transport_param(st, n);
			p[`${N}UserAgentDomain`] = str_param(st, n, 'domain');
			p[`${N}OutboundProxy`] = str_param(st, n, 'outbound_proxy');
			p[`${N}OutboundProxyPort`] = port_param(st, n, 'outbound_proxy_port');
			p[`${N}RegisterExpires`] = expiry_param(st, n);
			p[`${N}VoIPProfile`] = ro(T_STR, `${VP}`);
			p[`${N}X_G2425G_Codecs`] = codecs_param(st, n);
			p[`${C}Enable`] = enable_param(st, n, false);
			p[`${C}Status`] = reg_status(sys, n, false);
			p[`${C}AuthUserName`] = str_param(st, n, 'auth_user');
			p[`${C}AuthPassword`] = secret_param(st, n, 'password');
			p[`${C}RegisterURI`] = uri_param(st, n, true);
			p[`${C}Network`] = ro(T_STR, `${N}`);
			p[`${C}X_G2425G_DisplayName`] = str_param(st, n, 'display_name');
			p[`${C}X_G2425G_Line`] = line_ref_param(st, n, false);
			p[`${VP}DTMFMethod`] = dtmf_param(st, n, DTMF_V2);
			p[`${CL}Enable`] = enable_param(st, n, false);
			p[`${CL}DirectoryNumber`] = uri_param(st, n, false);
			p[`${CL}Provider`] = ro(T_STR, `${C}`);
			p[`${CL}Status`] = reg_status(sys, n, false);
		}
	}

	/* provision: the OpenWrt settings "Apply all ISP-pushed settings"
	 * opens, then what the ACS pushed and was not applied (read back as
	 * it was set, passwords empty), so its read-after-write checks pass */
	if (sys.mode == 'provision') {
		if (sys.apply_all)
			p = { ...p, ...wifi_params(R, sys, v1), ...time_params(R, sys) };

		for (let n, val in sys.shadow?.() ?? {})
			if (!p[n]) p[n] = { ...ro(T_STR, val), shadow: true };
	}

	/* object paths (every prefix of every parameter) */
	let objs = {};

	for (let name in keys(p)) {
		let parts = split(name, '.');

		for (let i = 1; i < length(parts); i++)
			objs[join('.', slice(parts, 0, i)) + '.'] = true;
	}

	for (let t in keys(tables))
		objs[t] = true;

	return { params: p, tables, objects: objs, root: R };
}

/* ----------------------------------------------------------- operations */

function writable(desc, sys) {
	if (!desc.set) return false;
	if (!desc.mgmt) return true;
	if (sys.mode == 'full' || (sys.mode == 'provision' && sys.apply_all)) return true;
	return (desc.soft && sys.voice_only_mgmt) ? true : false;
}

/* GetParameterValues: [ [name, value, type] ] or fault */
export function get_values(m, path) {
	let out = [];

	if (path == '' || substr(path, -1) == '.') {
		if (path != '' && !m.objects[path]) return { fault: '9005' };

		for (let n in sort(keys(m.params)))
			if (path == '' || substr(n, 0, length(path)) == path)
				push(out, [ n, m.params[n].get(), m.params[n].type ]);

		return { values: out };
	}

	let d = m.params[path];

	return d ? { values: [ [ path, d.get(), d.type ] ] } : { fault: '9005' };
}

/* account behind a table instance path "<table>.<i>.", or null */
function instance_account(m, path, sys) {
	for (let t in keys(m.tables)) {
		if (substr(path, 0, length(t)) != t) continue;

		let mm = match(substr(path, length(t)), /^([0-9]+)\.$/);

		if (!mm) continue;

		for (let x in instances(sys.store))
			if (x[0] == +mm[1]) return x[1];
	}

	return null;
}

/* GetParameterNames: an instance is writable when the ACS may delete it */
function deletable(m, path, sys) {
	let name = instance_account(m, path, sys);

	return name != null && (sys.store.account(name)?.source ?? 'manual') != 'manual';
}

/* GetParameterNames: [ [name, writable] ] or fault */
export function get_names(m, path, next_level, sys) {
	let out = [];
	let nl = (next_level in [ '1', 'true', true ]);

	if (path == '') path = '';
	else if (substr(path, -1) != '.') {
		let d = m.params[path];

		if (!d) return { fault: '9005' };
		if (nl) return { fault: '9003' };
		return { names: [ [ path, writable(d, sys) ? '1' : '0' ] ] };
	}
	else if (!m.objects[path])
		return { fault: '9005' };

	let depth = length(split(path, '.'));
	let seen = {};

	if (path == '') {
		push(out, [ m.root, '0' ]);
		if (nl) return { names: out };
	}

	for (let o in sort(keys(m.objects))) {
		if (o == path || substr(o, 0, length(path)) != path) continue;
		if (nl && length(split(o, '.')) != depth + 1) continue;
		if (!seen[o]) {
			seen[o] = true;
			push(out, [ o, (m.tables[o] || deletable(m, o, sys)) ? '1' : '0' ]);
		}
	}

	for (let n in sort(keys(m.params))) {
		if (substr(n, 0, length(path)) != path) continue;
		if (nl && length(split(n, '.')) != depth) continue;
		push(out, [ n, writable(m.params[n], sys) ? '1' : '0' ]);
	}

	return { names: out };
}

/* SetParameterValues (one parameter): fault code or null */
export function set_value(m, name, value, sys) {
	let d = m.params[name];

	if (!d) return '9005';
	if (!writable(d, sys)) return '9008';

	return d.set(value);
}

/* AddObject on a voice table: { instance } or { fault } */
export function add_object(m, path, sys) {
	let t = m.tables[path];

	if (!t) return { fault: m.objects[path] ? '9005' : '9005' };

	let accs = sys.store.accounts();

	if (length(keys(accs)) >= voice.MAX_ACCOUNTS * 2)
		return { fault: '9004' };

	let max = 0, name = null;

	for (let n, a in accs)
		if (+(a.instance ?? 0) > max) max = +a.instance;

	for (let i = 0; i < 10 && !name; i++)
		if (!accs[`sip${i}`]) name = `sip${i}`;

	if (!name) return { fault: '9004' };

	sys.store.add_account(name, {
		enabled: '0', instance: '' + (max + 1), source: 'tr069',
		transport: 'udp', expiry: '3600', codec: [ 'alaw', 'ulaw' ],
		dtmf_mode: 'rfc4733', line: 'line0'
	});

	return { instance: '' + (max + 1), account: name };
}

/* DeleteObject "<table>.<i>.": null or fault */
export function delete_object(m, path, sys) {
	for (let t in keys(m.tables)) {
		let mm = match(path, regexp('^' + replace(t, /\./g, '\\.') + '([0-9]+)\\.$'));

		if (!mm) continue;

		for (let x in instances(sys.store)) {
			if (x[0] != +mm[1]) continue;

			let acc = sys.store.account(x[1]);

			/* an account the user created by hand is not the ACS's to delete */
			if ((acc.source ?? 'manual') == 'manual') return '9001';

			sys.store.del_account(x[1]);
			return null;
		}

		return '9005';
	}

	return '9005';
}

/* Inform ParameterList */
export function inform_params(m) {
	let R = m.root;
	let list = [
		`${R}DeviceInfo.HardwareVersion`, `${R}DeviceInfo.SoftwareVersion`,
		`${R}DeviceInfo.ProvisioningCode`, `${R}ManagementServer.ConnectionRequestURL`,
		`${R}ManagementServer.ParameterKey`
	];

	unshift(list, R == 'Device.' ? 'Device.RootDataModelVersion' : 'InternetGatewayDevice.DeviceSummary');
	if (R != 'Device.') push(list, `${R}DeviceInfo.SpecVersion`);

	return map(filter(list, (n) => m.params[n]), (n) => [ n, m.params[n].get(), m.params[n].type ]);
}

/* the voice account sections a list of parameter names touches */
export function accounts_touched(m, names, sys) {
	let out = {};

	for (let x in instances(sys.store))
		for (let n in names)
			if (match(n, regexp(`\\.(VoiceProfile|Client|Network|VoIPProfile|Line)\\.${x[0]}\\.`)))
				out[x[1]] = true;

	return keys(out);
}

/* ------------------------------------------------- provisioning filter */

/*
 * The "provision" mode: from everything the ISP's ACS pushes, this router
 * takes only
 *   voice  Services.VoiceService. (the SIP accounts, g2425g-voice)
 *   wan    the WAN connection: PPPoE user/password or DHCP/static IPoE,
 *          VLAN ID and 802.1p priority (WANDevice. on IGD; PPP.Interface,
 *          Ethernet.VLANTermination, IP.Interface.IPv4Address on Device)
 *   iptv   the IPTV/multicast VLAN, IGMP proxy and snooping
 * Every other parameter is recorded (cwmp-dm.uc keeps a log and a summary)
 * and answered as accepted. main.apply_all=1 also applies the other
 * parameters that map onto OpenWrt (ManagementServer, ProvisioningCode,
 * Wi-Fi, NTP); the rest stays recorded even then.
 */
export const WANTED = [ 'voice', 'wan', 'iptv' ];

/* [ category, pattern ], first match wins. Wi-Fi comes before IPTV
 * (WLAN multicast rates are no IPTV setting), firewall and remote access
 * before WAN (port mappings and WAN access live under the WAN tree). */
const CAT_RULES = [
	[ 'wifi', /\.WLANConfiguration\.|^Device\.WiFi\./ ],
	[ 'iptv', /IGMP|Igmp|igmp|MLD|Mld|[Mm]ulticast|[Mm][Cc]ast|IPTV|Iptv|\.Layer2Bridging\.|^Device\.Bridging\./ ],
	[ 'firewall', /PortMapping|PortTrigger|WanAccessCfg|Firewall|DMZ|IPFilter|MACFilter|URLFilter|_ACL\./ ],
	[ 'ddns', /DDNS/ ],
	[ 'wan', /^InternetGatewayDevice\.WANDevice\.|^Device\.(PPP|Ethernet\.VLANTermination|Ethernet\.Link|IP\.Interface|DHCPv4\.Client|DHCPv6\.Client|Optical|NAT\.InterfaceSetting)\./ ],
	[ 'mgmt', /\.ManagementServer\./ ],
	[ 'security', /LANConfigSecurity|UserInterface|WebAccount|\.Users\.|_Telnet|_SSH/ ],
	[ 'lan', /\.LANDevice\.|^Device\.(DHCPv4\.Server|DHCPv6\.Server|Hosts|Ethernet\.Interface|DNS)\./ ],
	[ 'routing', /\.Layer3Forwarding\.|^Device\.Routing\./ ],
	[ 'qos', /\.QueueManagement\.|^Device\.QoS\./ ],
	[ 'time', /\.Time\./ ],
	[ 'diagnostics', /Diagnostics/ ],
	[ 'device', /\.DeviceInfo\./ ]
];

export function classify(name, dm) {
	if (in_voice(name, dm ?? 'igd') || in_voice(name, (dm ?? 'igd') == 'igd' ? 'device' : 'igd'))
		return 'voice';

	for (let r in CAT_RULES)
		if (match(name, r[1]))
			return r[0];

	return 'other';
}

/* never shown or logged with a value */
export function is_secret(name) {
	return match(name, /(Password|Passphrase|PreSharedKey|WEPKey|WPAKey|Secret|PSK)/i) != null ||
		match(name, /\.(Key|PIN|X_[^.]*_Key)$/) != null;
}

const CONN_FIELDS = [
	[ 'enable', /^Enable$/ ],
	[ 'conn_type', /^ConnectionType$/ ],
	[ 'username', /^Username$/ ],
	[ 'password', /^Password$/ ],
	[ 'addressing', /^AddressingType$/ ],
	[ 'ipaddr', /^(ExternalIPAddress|IPAddress)$/ ],
	[ 'netmask', /^SubnetMask$/ ],
	[ 'gateway', /^DefaultGateway$/ ],
	[ 'dns', /^DNSServers$/ ],
	[ 'mtu', /^Max(MRU|MTU)Size$/ ],
	[ 'nat', /^NATEnabled$/ ],
	[ 'name', /^Name$/ ],
	[ 'vlan', /^X_.+_(VlanMuxID|VLANID|VlanID|VLANIDMark|VLAN|Vlan)$/ ],
	[ 'prio', /^X_.+_(VlanMux8021p|8021p|802_1p|802-1pMark|802_1pMark|8021pMark|Priority|VLANPriority|Mark802_1p)$/ ],
	[ 'services', /^X_.+_(ServiceList|ConnectionService|ServiceType)$/ ],
	[ 'mvlan', /^X_.+_(MulticastVlan|McastVlan|MulticastVLAN|MulticastVLANID)$/ ],
	[ 'igmp', /^X_.+_(IGMPEnabled|IGMPEnable|IGMPProxyEnable|IGMPProxy)$/ ]
];

const CDEV_FIELDS = [
	[ 'vlan', /^(X_.+_)?(VLANIDMark|VLANID|VlanID|VLAN)$/ ],
	[ 'prio', /^(X_.+_)?(802-1pMark|802_1pMark|8021pMark|Mark802_1p|802_1p|8021p)$/ ]
];

function field_of(table, leaf) {
	for (let f in table)
		if (match(leaf, f[1]))
			return f[0];

	return null;
}

/* IPTV settings outside a WAN connection object */
function iptv_field(name) {
	let leaf = match(name, /([^.]+)$/)?.[1] ?? '';

	if (match(name, /MLD|Mld/)) return null;
	if (match(name, /Snooping/) && match(leaf, /(Enable|Mode)$/)) return 'snooping';
	if (match(leaf, /(IgmpMcVlan|MulticastVlan|McastVlan|MulticastVLAN|MulticastVLANID|MulticastVlanEnable)$/))
		return match(leaf, /Enable$/) ? null : 'mvlan';
	if (match(leaf, /^(X_.+_)?(IGMPEnable|IGMPEnabled|IgmpMulticastSwitch|ProxyEnable|IGMPProxyEnable|Enable)$/) && match(name, /IGMP|Igmp|IPTV/))
		return 'igmp';
	return null;
}

/*
 * isp_parse(name) -> where a WAN/IPTV parameter is kept, or null (no
 * OpenWrt mapping):
 *   { scope: 'conn', key, kind: 'ppp'|'ip', cdev, path, field }  one ISP
 *     WAN connection (IGD WANPPPConnection/WANIPConnection, Device
 *     PPP.Interface / IP.Interface)
 *   { scope: 'cdev', key, field }  a WANConnectionDevice link config or a
 *     Device VLANTermination: the VLAN/priority of its connections
 *   { scope: 'iptv', key: 'isp_iptv', field }
 * Device root: VLANTermination.i is taken as the VLAN of PPP.Interface.i
 * and IP.Interface.i (LowerLayers is not followed).
 */
export function isp_parse(name) {
	let m = match(name, /^InternetGatewayDevice\.WANDevice\.([0-9]+)\.WANConnectionDevice\.([0-9]+)\.(WANPPPConnection|WANIPConnection)\.([0-9]+)\.([^.]+)$/);

	if (m) {
		let kind = m[3] == 'WANPPPConnection' ? 'ppp' : 'ip';
		let f = field_of(CONN_FIELDS, m[5]);

		if (f == 'username' && kind != 'ppp') f = null;

		return f ? {
			scope: 'conn', key: `igd_${m[1]}_${m[2]}_${kind}_${m[4]}`, kind, cdev: `igd_${m[1]}_${m[2]}`,
			path: `InternetGatewayDevice.WANDevice.${m[1]}.WANConnectionDevice.${m[2]}.${m[3]}.${m[4]}.`, field: f
		} : null;
	}

	m = match(name, /^InternetGatewayDevice\.WANDevice\.([0-9]+)\.WANConnectionDevice\.([0-9]+)\.([A-Za-z0-9_-]*LinkConfig)\.([^.]+)$/);
	if (m) {
		let f = field_of(CDEV_FIELDS, m[4]);

		return f ? { scope: 'cdev', key: `igd_${m[1]}_${m[2]}`, field: f } : null;
	}

	m = match(name, /^Device\.PPP\.Interface\.([0-9]+)\.(Enable|Username|Password)$/);
	if (m)
		return { scope: 'conn', key: `dev_${m[1]}_ppp`, kind: 'ppp', cdev: `dev_${m[1]}`, path: `Device.PPP.Interface.${m[1]}.`, field: lc(m[2]) };

	m = match(name, /^Device\.IP\.Interface\.([0-9]+)\.IPv4Address\.[0-9]+\.(AddressingType|IPAddress|SubnetMask)$/);
	if (m)
		return { scope: 'conn', key: `dev_${m[1]}_ip`, kind: 'ip', cdev: `dev_${m[1]}`, path: `Device.IP.Interface.${m[1]}.`, field: field_of(CONN_FIELDS, m[2]) };

	m = match(name, /^Device\.IP\.Interface\.([0-9]+)\.([^.]+)$/);
	if (m && field_of(CONN_FIELDS, m[2]) == 'services')
		return { scope: 'conn', key: `dev_${m[1]}_ip`, kind: 'ip', cdev: `dev_${m[1]}`, path: `Device.IP.Interface.${m[1]}.`, field: 'services' };

	m = match(name, /^Device\.Ethernet\.VLANTermination\.([0-9]+)\.([^.]+)$/);
	if (m) {
		let f = field_of(CDEV_FIELDS, m[2]);

		return f ? { scope: 'cdev', key: `dev_${m[1]}`, field: f } : null;
	}

	let f = iptv_field(name);

	return f ? { scope: 'iptv', key: 'isp_iptv', field: f } : null;
}

function v4(v) {
	let m = match(v ?? '', /^([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})$/);

	return m && +m[1] < 256 && +m[2] < 256 && +m[3] < 256 && +m[4] < 256;
}

/* a pushed WAN/IPTV value, normalised for UCI ('' clears), or null */
export function isp_value(field, v) {
	v = trim('' + (v ?? ''));

	switch (field) {
	case 'enable': case 'nat': case 'igmp': case 'snooping':
		if (field == 'snooping' && match(v, /^[A-Za-z]+$/) && !(lc(v) in [ 'true', 'false' ]))
			return lc(v) in [ 'disabled', 'disable', 'off' ] ? '0' : '1';
		return parse_bool(v);
	case 'conn_type':
		return match(v, /^[A-Za-z_]{0,32}$/) ? v : null;
	case 'username': case 'password': case 'name':
		return (length(v) <= 128 && match(v, /^[\x20-\x7e]*$/)) ? v : null;
	case 'addressing':
		if (lc(v) == 'dhcp') return 'dhcp';
		if (lc(v) == 'static') return 'static';
		return null;
	case 'ipaddr': case 'netmask': case 'gateway':
		return (v == '' || v4(v)) ? v : null;
	case 'dns': {
		let l = filter(split(v, /[ ,]+/), (x) => x != '');

		return (length(l) <= 4 && length(filter(l, (x) => !v4(x))) == 0) ? join(' ', l) : null;
	}
	case 'mtu': {
		let n = parse_uint(v, 0, 9000);

		return n == null ? null : (n == 0 ? '' : (n >= 576 ? '' + n : null));
	}
	case 'vlan': case 'mvlan': {
		if (!match(v, /^-?[0-9]{1,5}$/)) return null;

		let n = +v;

		/* -1, 0 (priority tagged) and 4095 mean untagged */
		return (n >= 1 && n <= 4094) ? '' + n : ((n >= -1 && n <= 4095) ? '' : null);
	}
	case 'prio': {
		if (!match(v, /^-?[0-9]{1,2}$/)) return null;

		let n = +v;

		return (n >= 0 && n <= 7) ? '' + n : (n == -1 ? '' : null);
	}
	case 'services':
		return match(v, /^[A-Za-z0-9_, -]{0,96}$/) ? uc(v) : null;
	}

	return null;
}

/*
 * provision_set(m, name, value, sys) -> { name, cat, secret, action, reason }
 *   action: applied   taken (WAN/IPTV: stored, applied at the end of the session)
 *           recorded  not one of the wanted categories: nothing changed
 *           ignored   wanted, but nothing in OpenWrt to map it onto
 *           kept      a voice field the user set by hand keeps its value
 *           invalid   the value is not valid: nothing changed
 * Never a fault: the ACS always gets a success response.
 */
export function provision_set(m, name, value, sys) {
	let cat = classify(name, sys.datamodel ?? 'igd');
	let r = { name, cat, secret: is_secret(name) };

	if (!(cat in WANTED) && !sys.apply_all)
		return { ...r, action: 'recorded' };

	if (cat in [ 'wan', 'iptv' ]) {
		let p = isp_parse(name);

		if (!p) return { ...r, action: 'ignored', reason: 'no OpenWrt setting for this parameter' };

		let v = isp_value(p.field, value);

		if (v == null) return { ...r, action: 'invalid', reason: 'value not valid' };

		sys.store.isp_set(p, v);
		return { ...r, action: 'applied', field: p.field };
	}

	let d = m.params[name];

	if (!d || !d.set) return { ...r, action: 'ignored', reason: d && !d.shadow ? 'read-only' : 'no OpenWrt setting for this parameter' };
	if (!writable(d, sys)) return { ...r, action: 'ignored', reason: 'not writable' };

	let f = d.set(value);

	if (f == '9008') return { ...r, action: 'kept', reason: 'set by hand on this router' };
	if (f) return { ...r, action: 'invalid', reason: `fault ${f}` };

	return { ...r, action: 'applied' };
}

/* the next instance number of table path for an AddObject we only record:
 * one above every instance seen under it (names) and the last one handed out */
export function next_instance(path, names, last) {
	let max = +(last ?? 0);
	let re = regexp('^' + replace(path, /([.\[\]()*+?^$|\\])/g, '\\$1') + '([0-9]+)\\.');

	for (let n in names ?? []) {
		let mm = match(n, re);

		if (mm && +mm[1] > max) max = +mm[1];
	}

	return max + 1;
}

/* the WAN tables an ACS adds connections to (instance recorded, the
 * connection itself appears with its first SetParameterValues) */
export function is_wan_table(path) {
	return match(path, /^InternetGatewayDevice\.WANDevice\.[0-9]+\.WANConnectionDevice\.([0-9]+\.(WANPPPConnection|WANIPConnection)\.)?$/) != null ||
		match(path, /^Device\.(PPP\.Interface|IP\.Interface|Ethernet\.VLANTermination)\.$/) != null;
}

/* the stored ISP sections a DeleteObject of path removes */
export function isp_delete_keys(path, keys) {
	let m = match(path, /^InternetGatewayDevice\.WANDevice\.([0-9]+)\.WANConnectionDevice\.([0-9]+)\.((WANPPPConnection|WANIPConnection)\.([0-9]+)\.)?$/);

	if (m && m[3])
		return filter(keys, (k) => k == `igd_${m[1]}_${m[2]}_${m[4] == 'WANPPPConnection' ? 'ppp' : 'ip'}_${m[5]}`);
	if (m)
		return filter(keys, (k) => k == `igd_${m[1]}_${m[2]}` || substr(k, 0, length(`igd_${m[1]}_${m[2]}_`)) == `igd_${m[1]}_${m[2]}_`);

	m = match(path, /^Device\.(PPP|IP)\.Interface\.([0-9]+)\.$/);
	if (m)
		return filter(keys, (k) => k == `dev_${m[2]}_${lc(m[1]) == 'ppp' ? 'ppp' : 'ip'}`);

	m = match(path, /^Device\.Ethernet\.VLANTermination\.([0-9]+)\.$/);
	if (m)
		return filter(keys, (k) => k == `dev_${m[1]}`);

	return [];
}

function svc_list(c) {
	return filter(split(uc(c?.services ?? ''), /[^A-Z0-9]+/), (x) => x != '');
}

function bridged(c) {
	return match(c?.conn_type ?? '', /Bridged/) != null;
}

/*
 * plan_isp(st, ctx) -> what the stored ISP WAN/IPTV settings mean for
 * OpenWrt. Pure; cwmp-dm.uc applies it, writing only what differs.
 *   st:  { conns: { key: section }, cdevs: { key: section }, iptv: section }
 *   ctx: { port: base device of network.wan (eth0, pon0, ...) or null,
 *          wan: network.wan as it is now or null }
 * -> { network: { sid: { '.type', opt: value|null } }, zone_join: [ iface ],
 *      fw_rules: { sid: {...} }, igmpproxy: { upstream } | null,
 *      snooping: '0'|'1'|null, wan: bool, notes: [ text ] }
 * Roles by ServiceList: the INTERNET connection (or the only unlabelled
 * one) becomes "wan" on the WAN port (VLAN-tagged when it has one), a
 * routed IPTV connection or the multicast VLAN becomes "iptv" (with the
 * IGMP proxy and its firewall rules), a VOIP-only connection on its own
 * VLAN becomes "voip". TR069-only connections are left alone: the router
 * keeps the management link it has.
 */
export function plan_isp(st, ctx) {
	let out = { network: {}, zone_join: [], fw_rules: {}, igmpproxy: null, snooping: null, wan: false, notes: [] };
	let note = (t) => push(out.notes, t);
	let conns = st?.conns ?? {};
	let cdevs = st?.cdevs ?? {};
	let iptv = st?.iptv ?? {};
	let port = ctx?.port;
	let label = (k) => conns[k]?.path ?? k;
	let vlan_of = (c) => (c.vlan ?? '') != '' ? c.vlan : (cdevs[c.cdev]?.vlan ?? '');
	let prio_of = (c) => (c.prio ?? '') != '' ? c.prio : (cdevs[c.cdev]?.prio ?? '');
	let dev = (vid) => vid != '' ? `${port}.${vid}` : port;
	let roles = { internet: null, iptv: null, voip: null };
	let plain = [];

	if (iptv.snooping != null)
		out.snooping = iptv.snooping;

	for (let k in sort(keys(conns))) {
		let c = conns[k];
		let sv = svc_list(c);

		if (c.enable == '0') {
			note(`${label(k)}: disabled by the ISP, not applied`);
			continue;
		}

		if ('INTERNET' in sv) {
			if (!roles.internet) roles.internet = k;
			else note(`${label(k)}: a second INTERNET connection, not applied`);
		}
		else if ('IPTV' in sv || ('OTHER' in sv && (c.igmp == '1' || (c.mvlan ?? '') != ''))) {
			if (!roles.iptv) roles.iptv = k;
		}
		else if ('VOIP' in sv) {
			if (!roles.voip) roles.voip = k;
		}
		else if (length(sv))
			note(`${label(k)}: ${join('_', sv)} only, not applied (the router keeps its current management link)`);
		else
			push(plain, k);
	}

	if (!roles.internet && length(plain) == 1)
		roles.internet = plain[0];
	else if (length(plain) > 1)
		note(`${length(plain)} WAN connections without a service list: none applied`);

	if (!port) {
		if (roles.internet || roles.iptv || roles.voip || (iptv.mvlan ?? '') != '')
			note('no WAN port is configured (network.wan): WAN, IPTV and voice VLAN settings recorded, not applied');
		return out;
	}

	/* the Internet connection -> network.wan */
	let ivlan = null;

	if (roles.internet) {
		let c = conns[roles.internet];
		let vid = vlan_of(c);
		let w = { '.type': 'interface', device: dev(vid) };
		let ppp = (c.kind == 'ppp');
		let was = ctx?.wan?.proto;
		let ok = true;

		ivlan = vid;

		if (ppp) {
			if ((c.username ?? '') == '' && !(was == 'pppoe' && (ctx?.wan?.username ?? '') != '')) {
				note(`${label(roles.internet)}: no PPPoE user name pushed yet, WAN not changed`);
				ok = false;
			}
			w.proto = 'pppoe';
			if ((c.username ?? '') != '') w.username = c.username;
			if ((c.password ?? '') != '') w.password = c.password;
			if (was == 'static') { w.ipaddr = null; w.netmask = null; w.gateway = null; }
			if (bridged(c)) note(`${label(roles.internet)}: ${c.conn_type} taken as PPPoE on this router`);
		}
		else if (c.addressing == 'static') {
			if ((c.ipaddr ?? '') == '' || (c.netmask ?? '') == '') {
				note(`${label(roles.internet)}: static addressing without address and mask, WAN not changed`);
				ok = false;
			}
			w.proto = 'static';
			w.ipaddr = c.ipaddr;
			w.netmask = c.netmask;
			if ((c.gateway ?? '') != '') w.gateway = c.gateway;
			if ((c.dns ?? '') != '') w.dns = split(c.dns, ' ');
			if (was == 'pppoe') { w.username = null; w.password = null; }
		}
		else {
			w.proto = 'dhcp';
			if (was == 'pppoe') { w.username = null; w.password = null; }
			if (was == 'static') { w.ipaddr = null; w.netmask = null; w.gateway = null; }
			if (bridged(c)) note(`${label(roles.internet)}: ${c.conn_type} taken as DHCP on this router`);
		}

		if ((c.mtu ?? '') != '') w.mtu = c.mtu;
		if (c.nat == '0') note(`${label(roles.internet)}: NAT off requested, the firewall is left as it is`);

		if (ok) {
			out.network.wan = w;
			out.wan = true;

			let p = prio_of(c);

			if (vid != '' && p != '' && +p > 0)
				out.network[`isp_vlan_${vid}`] = { '.type': 'device', type: '8021q', ifname: port, vid, name: `${port}.${vid}`, egress_qos_mapping: [ `0:${p}` ] };
		}
	}

	/* IPTV: its own routed connection, else the multicast VLAN, else
	 * multicast on the Internet connection */
	let up = null;
	let mvlan = iptv.mvlan ?? '';

	for (let k in sort(keys(conns)))
		if (mvlan == '' && (conns[k].mvlan ?? '') != '')
			mvlan = conns[k].mvlan;

	if (roles.iptv) {
		let c = conns[roles.iptv];
		let vid = vlan_of(c);

		if (bridged(c))
			note(`${label(roles.iptv)}: bridged IPTV is not applied automatically (it needs a LAN port for the set-top box): recorded`);
		else if (vid == '' || vid == ivlan)
			up = 'wan';
		else {
			out.network.iptv = { '.type': 'interface', proto: 'dhcp', device: dev(vid) };
			up = 'iptv';
		}
	}

	if (!up && mvlan != '') {
		if (mvlan == ivlan || (roles.internet == null && ctx?.wan?.device == dev(mvlan)))
			up = 'wan';
		else {
			out.network.iptv = { '.type': 'interface', proto: 'dhcp', device: dev(mvlan) };
			up = 'iptv';
		}
	}

	if (!up && roles.internet && ('IPTV' in svc_list(conns[roles.internet]) || conns[roles.internet].igmp == '1'))
		up = 'wan';

	if (!up && iptv.igmp == '1' && ctx?.wan)
		up = 'wan';

	if (up == 'iptv')
		push(out.zone_join, 'iptv');

	if (up && iptv.igmp == '0')
		note('IGMP proxy turned off by the ISP: multicast not forwarded');
	else if (up) {
		out.igmpproxy = { upstream: up };
		out.fw_rules.isp_iptv_igmp = { '.type': 'rule', name: 'ISP-IPTV-IGMP', src: 'wan', proto: 'igmp', family: 'ipv4', target: 'ACCEPT' };
		out.fw_rules.isp_iptv_mcast = { '.type': 'rule', name: 'ISP-IPTV-Multicast', src: 'wan', dest: 'lan', proto: 'udp', dest_ip: '224.0.0.0/4', family: 'ipv4', target: 'ACCEPT' };
	}

	/* a VOIP-only connection on its own VLAN */
	if (roles.voip) {
		let c = conns[roles.voip];
		let vid = vlan_of(c);

		if (vid == '' || vid == ivlan)
			note(`${label(roles.voip)}: voice shares the WAN connection`);
		else {
			out.network.voip = { '.type': 'interface', proto: (c.kind != 'ppp' && c.addressing == 'static') ? 'static' : 'dhcp', device: dev(vid) };
			if (out.network.voip.proto == 'static') {
				out.network.voip.ipaddr = c.ipaddr;
				out.network.voip.netmask = c.netmask;
			}
			push(out.zone_join, 'voip');
			note(`${label(roles.voip)}: voice VLAN ${vid} set up as interface "voip"; the phone service keeps its own binding`);
		}
	}

	return out;
}

function xml_unescape(v) {
	return replace(replace(replace(replace(replace(v, /&lt;/g, '<'), /&gt;/g, '>'), /&quot;/g, '"'), /&apos;/g, "'"), /&amp;/g, '&');
}

/*
 * parse_config(text) -> [ [name, value] ] from a vendor configuration
 * file, when it is one of the plain forms: TR-069 ParameterValueStruct
 * XML (<Name>..</Name><Value>..</Value>) or "Path = Value" lines. Anything
 * else (binary, encrypted, vendor XML) gives [] and is only recorded.
 */
export function parse_config(text) {
	let out = [];

	if (type(text) != 'string' || index(substr(text, 0, 4096), '\x00') >= 0)
		return out;

	for (let mm in match(text, /<([A-Za-z]+:)?Name>[ \t\r\n]*((InternetGatewayDevice|Device)\.[^<]*)<\/([A-Za-z]+:)?Name>[ \t\r\n]*<([A-Za-z]+:)?Value[^>]*>([^<]*)<\/([A-Za-z]+:)?Value>/g) ?? []) {
		if (length(out) >= 2000) break;
		push(out, [ trim(mm[2]), xml_unescape(mm[6]) ]);
	}

	if (length(out))
		return out;

	for (let l in split(text, /\r?\n/)) {
		let mm = match(l, /^[ \t]*((InternetGatewayDevice|Device)\.[A-Za-z0-9_.-]+[A-Za-z0-9_-])[ \t]*=[ \t]*(.*)$/);

		if (!mm) continue;
		if (length(out) >= 2000) break;

		let v = trim(mm[3]);
		let q = match(v, /^"(.*)"$/);

		push(out, [ mm[1], q ? q[1] : v ]);
	}

	return out;
}
