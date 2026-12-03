// Host tests for g2425g.cwmp: the RPC policy matrix (mode guard) and the
// data model against an in-memory store. Run through ./run.sh.
'use strict';

import * as cwmp from 'g2425g.cwmp';

let failed = 0, passed = 0;
let matrix = [];

function ok(cond, what) {
	if (cond) { passed++; return; }
	failed++;
	warn(`FAIL: ${what}\n`);
}

/* ------------------------------------------------------- guard matrix */

const IGD = 'InternetGatewayDevice.';
const DEV = 'Device.';
const VIGD = `${IGD}Services.VoiceService.1.VoiceProfile.1.Line.1.SIP.AuthPassword`;
const VDEV = `${DEV}Services.VoiceService.1.SIP.Client.1.AuthPassword`;

/* [ label, request, expected per mode {voice-only, full, full+fw} ] */
const R = [
	[ 'GetRPCMethods', { method: 'GetRPCMethods' }, [ 'allow', 'allow', 'allow' ] ],
	[ 'GetParameterValues root', { method: 'GetParameterValues', parameters: [ IGD ] }, [ 'allow', 'allow', 'allow' ] ],
	[ 'GetParameterNames', { method: 'GetParameterNames', parameters: [ '' ] }, [ 'allow', 'allow', 'allow' ] ],
	[ 'SPV voice', { method: 'SetParameterValues', parameters: [ VIGD ] }, [ 'allow', 'allow', 'allow' ] ],
	[ 'SPV ManagementServer.URL', { method: 'SetParameterValues', parameters: [ `${IGD}ManagementServer.URL` ] }, [ '9001', 'allow', 'allow' ] ],
	[ 'SPV mixed voice + LAN', { method: 'SetParameterValues', parameters: [ VIGD, `${IGD}LANDevice.1.WLANConfiguration.1.SSID` ] }, [ '9001', 'allow', 'allow' ] ],
	[ 'SPV prefix trick', { method: 'SetParameterValues', parameters: [ `${IGD}Services.VoiceServiceX.1.Foo` ] }, [ '9001', 'allow', 'allow' ] ],
	[ 'SPV Device root in igd', { method: 'SetParameterValues', parameters: [ VDEV ] }, [ '9001', 'allow', 'allow' ] ],
	[ 'SPV PeriodicInformInterval', { method: 'SetParameterValues', parameters: [ `${IGD}ManagementServer.PeriodicInformInterval` ] }, [ '9001', 'allow', 'allow' ] ],
	[ 'SPA voice', { method: 'SetParameterAttributes', parameters: [ VIGD ] }, [ 'allow', 'allow', 'allow' ] ],
	[ 'SPA DeviceInfo', { method: 'SetParameterAttributes', parameters: [ `${IGD}DeviceInfo.SoftwareVersion` ] }, [ '9001', 'allow', 'allow' ] ],
	[ 'AddObject voice profile', { method: 'AddObject', parameters: [ `${IGD}Services.VoiceService.1.VoiceProfile.` ] }, [ 'allow', 'allow', 'allow' ] ],
	[ 'AddObject WAN', { method: 'AddObject', parameters: [ `${IGD}WANDevice.1.WANConnectionDevice.` ] }, [ '9001', 'allow', 'allow' ] ],
	[ 'DeleteObject voice', { method: 'DeleteObject', parameters: [ `${IGD}Services.VoiceService.1.VoiceProfile.2.` ] }, [ 'allow', 'allow', 'allow' ] ],
	[ 'DeleteObject other', { method: 'DeleteObject', parameters: [ `${IGD}Layer3Forwarding.Forwarding.1.` ] }, [ '9001', 'allow', 'allow' ] ],
	[ 'Download firmware', { method: 'Download', file_type: '1 Firmware Upgrade Image' }, [ '9001', '9001', 'allow' ] ],
	[ 'Download config', { method: 'Download', file_type: '3 Vendor Configuration File' }, [ '9001', '9001', '9001' ] ],
	[ 'Download tone file', { method: 'Download', file_type: '4 Tone File' }, [ '9001', '9003', '9003' ] ],
	[ 'Upload config', { method: 'Upload', file_type: '1 Vendor Configuration File' }, [ '9001', '9001', '9001' ] ],
	[ 'Upload log', { method: 'Upload', file_type: '2 Vendor Log File' }, [ '9001', 'allow', 'allow' ] ],
	[ 'Reboot', { method: 'Reboot' }, [ '9001', 'allow', 'allow' ] ],
	[ 'FactoryReset', { method: 'FactoryReset' }, [ '9001', 'allow', 'allow' ] ],
	[ 'ScheduleInform 0 s', { method: 'ScheduleInform', delay: '0' }, [ '9003', '9003', '9003' ] ],
	[ 'ScheduleInform 5 s', { method: 'ScheduleInform', delay: '5' }, [ '9001', 'allow', 'allow' ] ],
	[ 'ScheduleInform 600 s', { method: 'ScheduleInform', delay: '600' }, [ 'allow', 'allow', 'allow' ] ],
	[ 'ScheduleInform no delay', { method: 'ScheduleInform' }, [ '9003', '9003', '9003' ] ],
	[ 'unknown vendor RPC', { method: 'X_Vendor_Exec' }, [ '9001', 'allow', 'allow' ] ]
];

const CTX = [
	{ mode: 'voice-only', datamodel: 'igd' },
	{ mode: 'full', datamodel: 'igd' },
	{ mode: 'full', datamodel: 'igd', allow_firmware_download: true }
];

for (let r in R) {
	let row = [ r[0] ];

	for (let i = 0; i < 3; i++) {
		let v = cwmp.guard(r[1], CTX[i]);
		let got = v.allow ? 'allow' : v.fault;

		push(row, got);
		ok(got == r[2][i], `guard ${r[0]} in ${CTX[i].mode}${CTX[i].allow_firmware_download ? '+fw' : ''}: ${got}, want ${r[2][i]}`);
	}

	push(matrix, row);
}

/* off denies everything, including reads */
for (let r in R)
	ok(!cwmp.guard(r[1], { mode: 'off' }).allow, `off allows ${r[0]}`);
ok(!cwmp.guard({ method: 'GetRPCMethods' }, {}).allow, 'missing mode allows');

/* per-parameter faults for SPV in voice-only */
let v = cwmp.guard({ method: 'SetParameterValues', parameters: [ VIGD, `${IGD}ManagementServer.URL`, `${IGD}X.Y` ] }, CTX[0]);
ok(length(v.faults) == 2 && v.faults[0][1] == '9008' && v.faults[0][0] == `${IGD}ManagementServer.URL`, 'SPV per-parameter 9008 faults');

/* voice_only_mgmt opens the soft ManagementServer parameters, never URL */
let soft = { mode: 'voice-only', datamodel: 'igd', voice_only_mgmt: true };
ok(cwmp.guard({ method: 'SetParameterValues', parameters: [ `${IGD}ManagementServer.ConnectionRequestPassword`, VIGD ] }, soft).allow, 'voice_only_mgmt soft allowed');
ok(!cwmp.guard({ method: 'SetParameterValues', parameters: [ `${IGD}ManagementServer.URL` ] }, soft).allow, 'voice_only_mgmt URL denied');
ok(!cwmp.guard({ method: 'SetParameterValues', parameters: [ `${IGD}ManagementServer.Password` ] }, soft).allow, 'voice_only_mgmt ACS password denied');

/* PeriodicInformInterval bounds, shared with cortex.voice through g2425g.voice */
ok(cwmp.PERIODIC_MIN == 30 && cwmp.PERIODIC_MAX == 604800 && cwmp.VOICE_ONLY_MIN_SCHEDULE == 300, 'periodic bounds');
ok(cwmp.periodic_min('full') == cwmp.PERIODIC_MIN && cwmp.periodic_min('voice-only') == cwmp.VOICE_ONLY_MIN_SCHEDULE && cwmp.periodic_min(null) == cwmp.VOICE_ONLY_MIN_SCHEDULE, 'periodic_min per mode');

/* configuration transfers: full mode with allow_config_transfer only */
let xfer = { mode: 'full', datamodel: 'igd', allow_config_transfer: true };
ok(cwmp.guard({ method: 'Download', file_type: cwmp.CONFIG_DOWNLOAD }, xfer).allow, 'allow_config_transfer: config Download allowed');
ok(cwmp.guard({ method: 'Upload', file_type: cwmp.CONFIG_UPLOAD }, xfer).allow, 'allow_config_transfer: config Upload allowed');
ok(cwmp.guard({ method: 'Download', file_type: cwmp.FIRMWARE }, xfer).fault == '9001', 'allow_config_transfer does not open firmware Download');
ok(cwmp.guard({ method: 'Download', file_type: cwmp.CONFIG_DOWNLOAD }, { ...xfer, mode: 'voice-only' }).fault == '9001', 'allow_config_transfer ignored in voice-only');
ok(cwmp.guard({ method: 'Upload', file_type: cwmp.CONFIG_UPLOAD }, { ...xfer, mode: 'voice-only' }).fault == '9001', 'allow_config_transfer Upload ignored in voice-only');
ok(cwmp.guard({ method: 'Upload', file_type: '2 Vendor Log File' }, CTX[1]).allow, 'log Upload needs no allow_config_transfer');

/* Device root */
let dctx = { mode: 'voice-only', datamodel: 'device' };
ok(cwmp.guard({ method: 'SetParameterValues', parameters: [ VDEV ] }, dctx).allow, 'device root voice allowed');
ok(!cwmp.guard({ method: 'SetParameterValues', parameters: [ VIGD ] }, dctx).allow, 'igd name under device root denied');

/* ------------------------------------------------------ data model */

function mkstore(init) {
	let db = json(sprintf('%J', init));

	return {
		db,
		accounts: () => db.accounts,
		account: (n) => db.accounts[n],
		set_account: function(n, f, val) { if (val == '' || val == null) delete db.accounts[n][f]; else db.accounts[n][f] = val; },
		add_account: function(n, vals) { db.accounts[n] = { ...vals }; },
		del_account: function(n) { delete db.accounts[n]; },
		voice_main: () => db.main,
		set_voice_main: function(f, val) { db.main[f] = val; },
		cwmp: (s, o) => db.cwmp[s]?.[o],
		set_cwmp: function(s, o, val) { db.cwmp[s] ??= {}; db.cwmp[s][o] = val; }
	};
}

function mksys(store, dm, mode) {
	return {
		store, datamodel: dm, mode: mode ?? 'voice-only', voice_only_mgmt: false,
		deviceinfo: () => ({ manufacturer: 'TESTVENDOR', oui: 'TEST', product_class: 'TEST-PC', model_name: 'TEST-MODEL', serial_number: 'TEST00000000', hardware_version: 'HW', software_version: 'SW', description: 'D' }),
		uptime: () => 42,
		acs_url: () => 'http://192.0.2.1:7547/acs',
		cr_url: () => 'http://192.0.2.2:7547/',
		registration: (n) => n == 'sip0' ? 'registered' : null
	};
}

const INIT = {
	main: { enabled: '1', region: 'us' },
	accounts: {
		sip0: { enabled: '0', instance: '1', source: 'tr069', transport: 'udp', codec: [ 'alaw', 'ulaw' ], line: 'line0', password: 'old-fake' },
		man0: { enabled: '1', instance: '2', source: 'manual', registrar: 'manual.example.invalid', user: '7000', password: 'manual-fake', line: '' }
	},
	cwmp: { acs: { url: 'http://192.0.2.1:7547/acs', password: 'acs-fake' }, connreq: { username: 'cr', password: 'cr-fake' } }
};

for (let dm in [ 'igd', 'device' ]) {
	let st = mkstore(INIT);
	let sys = mksys(st, dm);
	let m = cwmp.model(sys);
	let R0 = cwmp.root_of(dm);
	let V = `${R0}Services.VoiceService.1.`;
	let P = (dm == 'igd') ? {
		reg: `${V}VoiceProfile.1.SIP.RegistrarServer`,
		port: `${V}VoiceProfile.1.SIP.RegistrarServerPort`,
		tr: `${V}VoiceProfile.1.SIP.RegistrarServerTransport`,
		auth: `${V}VoiceProfile.1.Line.1.SIP.AuthUserName`,
		pw: `${V}VoiceProfile.1.Line.1.SIP.AuthPassword`,
		uri: `${V}VoiceProfile.1.Line.1.SIP.URI`,
		en: `${V}VoiceProfile.1.Enable`, enval: 'Enabled',
		dom: `${V}VoiceProfile.1.SIP.UserAgentDomain`,
		obp: `${V}VoiceProfile.1.SIP.OutboundProxy`,
		dtmf: `${V}VoiceProfile.1.DTMFMethod`, dtmfval: 'RFC2833',
		codec: `${V}VoiceProfile.1.X_G2425G_Codecs`,
		manreg: `${V}VoiceProfile.2.SIP.RegistrarServer`,
		manpw: `${V}VoiceProfile.2.Line.1.SIP.AuthPassword`,
		region: `${V}VoiceProfile.1.Region`,
		status: `${V}VoiceProfile.1.Line.1.Status`,
		table: `${V}VoiceProfile.`
	} : {
		reg: `${V}SIP.Network.1.RegistrarServer`,
		port: `${V}SIP.Network.1.RegistrarServerPort`,
		tr: `${V}SIP.Network.1.RegistrarServerTransport`,
		auth: `${V}SIP.Client.1.AuthUserName`,
		pw: `${V}SIP.Client.1.AuthPassword`,
		uri: `${V}SIP.Client.1.RegisterURI`,
		en: `${V}SIP.Client.1.Enable`, enval: 'true',
		dom: `${V}SIP.Network.1.UserAgentDomain`,
		obp: `${V}SIP.Network.1.OutboundProxy`,
		dtmf: `${V}VoIPProfile.1.DTMFMethod`, dtmfval: 'RFC4733',
		codec: `${V}SIP.Network.1.X_G2425G_Codecs`,
		manreg: `${V}SIP.Network.2.RegistrarServer`,
		manpw: `${V}SIP.Client.2.AuthPassword`,
		region: `${V}POTS.Region`,
		status: `${V}SIP.Client.1.Status`,
		table: `${V}SIP.Client.`
	};
	let set = (n, val) => cwmp.set_value(cwmp.model(sys), n, val, sys);
	let get = (n) => cwmp.get_values(cwmp.model(sys), n);

	ok(set(P.reg, 'sip.example.invalid') == null, `${dm}: set registrar`);
	ok(st.db.accounts.sip0.registrar == 'sip.example.invalid', `${dm}: registrar stored`);
	ok(set(P.port, '5070') == null && st.db.accounts.sip0.registrar_port == '5070', `${dm}: port`);
	ok(set(P.port, '0') == null && st.db.accounts.sip0.registrar_port == null, `${dm}: port 0 = default`);
	ok(set(P.port, '70000') == '9007', `${dm}: bad port`);
	ok(set(P.tr, 'TCP') == null && st.db.accounts.sip0.transport == 'tcp', `${dm}: transport`);
	ok(set(P.tr, 'SCTP') == '9007', `${dm}: SCTP refused`);
	ok(set(P.auth, '1000') == null, `${dm}: auth user`);
	ok(set(P.pw, 'new-fake-pass') == null && st.db.accounts.sip0.password == 'new-fake-pass', `${dm}: password`);
	ok(get(P.pw).values[0][1] == '', `${dm}: password reads back empty`);
	ok(set(P.pw, 'bad\npass') == '9007', `${dm}: password with newline refused`);
	ok(set(P.uri, dm == 'igd' ? '1000' : 'sip:1000@voice.example.invalid') == null, `${dm}: uri`);
	ok(st.db.accounts.sip0.user == '1000', `${dm}: user from uri`);
	if (dm == 'device') {
		ok(st.db.accounts.sip0.domain == 'voice.example.invalid', 'device: domain from RegisterURI');
		ok(get(P.uri).values[0][1] == 'sip:1000@voice.example.invalid', 'device: RegisterURI reads back');
	}
	ok(set(P.uri, '10;00') == '9007', `${dm}: uri injection refused`);
	ok(set(P.en, P.enval) == null && st.db.accounts.sip0.enabled == '1', `${dm}: enable`);
	ok(set(P.en, 'maybe') == '9007', `${dm}: bad enable`);
	ok(set(P.obp, 'bad host!') == '9007', `${dm}: bad outbound proxy`);
	ok(set(P.dtmf, P.dtmfval) == null && st.db.accounts.sip0.dtmf_mode == 'rfc4733', `${dm}: dtmf`);
	ok(set(P.dtmf, 'Whistle') == '9007', `${dm}: bad dtmf`);
	ok(set(P.codec, 'G.722,G.711ALaw') == null && join(',', st.db.accounts.sip0.codec) == 'g722,alaw', `${dm}: codecs`);
	ok(set(P.codec, 'G.723') == '9007', `${dm}: unknown codec`);
	ok(set(P.region, 'GB') == null && st.db.main.region == 'uk', `${dm}: region`);
	ok(set(P.region, 'XX') == '9007', `${dm}: bad region`);
	ok(get(P.status).values[0][1] == 'Up', `${dm}: status from registration`);

	/* manual-owned account: ACS writes are 9008, reads still work */
	ok(set(P.manreg, 'evil.example.invalid') == '9008', `${dm}: manual account protected`);
	ok(set(P.manpw, 'x') == '9008', `${dm}: manual password protected`);
	ok(st.db.accounts.man0.registrar == 'manual.example.invalid', `${dm}: manual registrar unchanged`);
	ok(get(P.manreg).values[0][1] == 'manual.example.invalid', `${dm}: manual registrar readable`);

	/* per-field override: user marked one field manual */
	st.db.accounts.sip0.src_auth_user = 'manual';
	ok(set(P.auth, '2000') == '9008', `${dm}: src_auth_user=manual protected`);
	delete st.db.accounts.sip0.src_auth_user;

	/* management server: read-only in voice-only, writable in full */
	ok(set(`${R0}ManagementServer.URL`, 'http://evil.example.invalid/') == '9008', `${dm}: URL read-only in voice-only`);
	ok(get(`${R0}ManagementServer.Password`).values[0][1] == '', `${dm}: ACS password reads empty`);
	ok(get(`${R0}ManagementServer.ConnectionRequestPassword`).values[0][1] == '', `${dm}: CR password reads empty`);
	sys.mode = 'full';
	ok(set(`${R0}ManagementServer.PeriodicInformInterval`, '120') == null && st.db.cwmp.acs.periodic_interval == '120', `${dm}: interval in full`);
	ok(set(`${R0}ManagementServer.PeriodicInformInterval`, `${cwmp.PERIODIC_MIN}`) == null, `${dm}: interval floor in full`);
	ok(set(`${R0}ManagementServer.PeriodicInformInterval`, `${cwmp.PERIODIC_MIN - 1}`) == '9007', `${dm}: below the floor in full`);
	ok(set(`${R0}ManagementServer.PeriodicInformInterval`, `${cwmp.PERIODIC_MAX + 1}`) == '9007', `${dm}: above the maximum`);
	ok(set(`${R0}ManagementServer.URL`, 'ftp://x') == '9007', `${dm}: bad URL`);
	sys.mode = 'voice-only';
	sys.voice_only_mgmt = true;
	ok(set(`${R0}ManagementServer.PeriodicInformInterval`, '120') == '9007', `${dm}: interval floor in voice-only`);
	ok(set(`${R0}ManagementServer.PeriodicInformInterval`, '900') == null, `${dm}: interval with voice_only_mgmt`);
	ok(set(`${R0}ManagementServer.Username`, 'x') == '9008', `${dm}: ACS username stays read-only`);
	sys.voice_only_mgmt = false;

	/* unknown and read-only names */
	ok(set(`${R0}LANDevice.1.Foo`, 'x') == '9005', `${dm}: unknown name`);
	ok(set(`${R0}DeviceInfo.SerialNumber`, 'x') == '9008', `${dm}: read-only`);

	/* GetParameterValues on objects and partial paths */
	let all = get(`${V}`).values;
	ok(length(all) > 20, `${dm}: voice subtree values`);
	ok(get(`${R0}Nope.`).fault == '9005', `${dm}: unknown object`);
	ok(length(filter(get('').values, (x) => x[1] == 'new-fake-pass' || x[1] == 'manual-fake' || x[1] == 'acs-fake' || x[1] == 'cr-fake')) == 0, `${dm}: no secret in a full dump`);

	/* GetParameterNames */
	let gn = cwmp.get_names(cwmp.model(sys), '', '1', sys);
	ok(length(gn.names) == 1 && gn.names[0][0] == R0, `${dm}: GPN root next level`);
	gn = cwmp.get_names(cwmp.model(sys), R0, '1', sys);
	ok(length(filter(gn.names, (x) => x[0] == `${R0}DeviceInfo.`)) == 1, `${dm}: GPN children`);
	ok(length(filter(gn.names, (x) => index(substr(x[0], length(R0)), '.') >= 0 && substr(x[0], -1) != '.')) == 0, `${dm}: GPN next level only`);
	gn = cwmp.get_names(cwmp.model(sys), P.table, '1', sys);
	ok(length(gn.names) == 2, `${dm}: GPN table instances`);
	ok(gn.names[0][1] == '1' && gn.names[1][1] == '0', `${dm}: ACS-owned instance writable, manual one not`);
	st.db.main.enabled = '0';
	ok(get(P.status).values[0][1] == 'Disabled', `${dm}: status Disabled when voice is off`);
	st.db.main.enabled = '1';
	sys.asterisk_running = () => false;
	sys.registration = () => null;
	ok(get(P.status).values[0][1] == 'Error', `${dm}: status Error without Asterisk`);
	delete sys.asterisk_running;
	sys.registration = (n) => n == 'sip0' ? 'registered' : null;
	let parent = replace(P.table, /[A-Za-z]+\.$/, '');
	ok(filter(cwmp.get_names(cwmp.model(sys), parent, '1', sys).names, (x) => x[0] == P.table)[0]?.[1] == '1', `${dm}: table writable`);
	ok(filter(cwmp.get_names(cwmp.model(sys), P.reg, '0', sys).names, (x) => x[0] == P.reg)[0]?.[1] == '1', `${dm}: param writable flag`);

	/* AddObject / DeleteObject */
	let a = cwmp.add_object(cwmp.model(sys), P.table, sys);
	ok(a.instance == '3' && st.db.accounts[a.account]?.source == 'tr069', `${dm}: AddObject -> instance 3`);
	ok(cwmp.add_object(cwmp.model(sys), `${R0}DeviceInfo.`, sys).fault == '9005', `${dm}: AddObject on non-table`);
	ok(cwmp.delete_object(cwmp.model(sys), `${P.table}3.`, sys) == null && st.db.accounts[a.account] == null, `${dm}: DeleteObject`);
	ok(cwmp.delete_object(cwmp.model(sys), `${P.table}2.`, sys) == '9001', `${dm}: DeleteObject of a manual account refused`);
	ok(cwmp.delete_object(cwmp.model(sys), `${P.table}9.`, sys) == '9005', `${dm}: DeleteObject unknown`);

	/* Inform */
	let inf = cwmp.inform_params(cwmp.model(sys));
	ok(length(filter(inf, (x) => x[0] == `${R0}ManagementServer.ConnectionRequestURL` && x[1] == 'http://192.0.2.2:7547/')) == 1, `${dm}: inform CR URL`);
	ok(cwmp.accounts_touched(cwmp.model(sys), [ P.reg ], sys)[0] == 'sip0', `${dm}: accounts_touched`);
}

/* print the matrix for the notes */
printf('%-28s %-10s %-10s %-10s\n', 'RPC', 'voice-only', 'full', 'full+fw');
for (let r in matrix)
	printf('%-28s %-10s %-10s %-10s\n', r[0], r[1], r[2], r[3]);

print(`g2425g-cwmp: ${passed} passed, ${failed} failed\n`);
exit(failed ? 1 : 0);
