// End-to-end host test of the provision mode: the real data-model script
// (files/cwmp-dm.uc) under a scratch root, fed easycwmpd's JSON lines,
// with stub uci/ubus modules (tests/stubs). Run through ./run.sh.
//   G2425G_DM_LIBARGS="-L ..." ucode test-dm.uc <ucode> <ld path> <cwmp-dm.uc> <scratch>
'use strict';

import * as fs from 'fs';

const UCODE = ARGV[0], LD = ARGV[1], DM = ARGV[2], ROOT = ARGV[3];
const LIBARGS = getenv('G2425G_DM_LIBARGS') ?? '';

let failed = 0, passed = 0;

function ok(cond, what) {
	if (cond) { passed++; return; }
	failed++;
	warn(`FAIL: ${what}\n`);
}

const IGD = 'InternetGatewayDevice.';
const VP = `${IGD}Services.VoiceService.1.VoiceProfile.1.`;
const C1 = `${IGD}WANDevice.1.WANConnectionDevice.1.WANPPPConnection.1.`;
const C2 = `${IGD}WANDevice.1.WANConnectionDevice.2.WANIPConnection.1.`;
const SSID = `${IGD}LANDevice.1.WLANConfiguration.1.SSID`;
/* fake values only; the test checks that the secrets never reach a log */
const PPP_PW = 'ppp-secret-fake-1';
const WIFI_PW = 'wifi-secret-fake-2';
const UI_PW = 'ui-secret-fake-3';

const FIXTURE = {
	'g2425g-voice': {
		main: { '.type': 'voice', '.index': 1, enabled: '1', region: 'us' },
		sip0: { '.type': 'account', '.index': 2, enabled: '0', instance: '1', source: 'tr069', transport: 'udp', codec: [ 'alaw' ], line: 'line0' },
		man0: { '.type': 'account', '.index': 3, enabled: '1', instance: '2', source: 'manual', registrar: 'manual.example.invalid', user: '7000', line: '' }
	},
	'g2425g-cwmp': {
		main: { '.type': 'cwmp', '.index': 1, mode: 'provision', apply_all: '0', datamodel: 'igd', interface: 'wan' },
		acs: { '.type': 'acs', '.index': 2, url: 'http://192.0.2.1:7547/acs', periodic_interval: '3600' },
		connreq: { '.type': 'connreq', '.index': 3, port: '7547', username: 'cr', password: 'cr-fake' },
		identity: { '.type': 'identity', '.index': 4, source: 'openwrt' }
	},
	network: {
		lan: { '.type': 'interface', '.index': 1, proto: 'static', device: 'br-lan', ipaddr: '192.168.1.1', netmask: '255.255.255.0' },
		brlan: { '.type': 'device', '.index': 2, name: 'br-lan', type: 'bridge', ports: [ 'lan1', 'lan2' ] },
		wan: { '.type': 'interface', '.index': 3, proto: 'dhcp', device: 'eth0', custom_option: 'keep-me' }
	},
	firewall: {
		zlan: { '.type': 'zone', '.index': 1, name: 'lan', network: [ 'lan' ] },
		zwan: { '.type': 'zone', '.index': 2, name: 'wan', network: [ 'wan', 'wan6' ], masq: '1' }
	},
	wireless: {
		default_radio0: { '.type': 'wifi-iface', '.index': 1, device: 'radio0', ssid: 'OldNet', encryption: 'psk2', key: 'old-wifi-fake' }
	},
	system: {
		ntp: { '.type': 'timeserver', '.index': 1, enabled: '1', server: [ '0.openwrt.pool.ntp.org' ] }
	},
	igmpproxy: {
		g: { '.type': 'igmpproxy', '.index': 1, quickleave: '1' },
		up: { '.type': 'phyint', '.index': 2, network: 'wan', zone: 'wan', direction: 'upstream' },
		down: { '.type': 'phyint', '.index': 3, network: 'lan', zone: 'lan', direction: 'downstream' }
	}
};

function wan_up(up) {
	fs.writefile(`${ROOT}/ubus.json`, sprintf('%J', { 'network.interface.wan': { up, 'ipv4-address': [ { address: '192.0.2.10' } ] } }));
}

function reset(apply_all) {
	system(`rm -rf '${ROOT}'`);
	for (let d in [ '', '/var/run', '/tmp', '/etc/config', '/etc/g2425g-cwmp' ])
		system(`mkdir -p '${ROOT}${d}'`);
	let fx = json(sprintf('%J', FIXTURE));
	fx['g2425g-cwmp'].main.apply_all = apply_all ? '1' : '0';
	fs.writefile(`${ROOT}/uci.json`, sprintf('%J', fx));
	fs.writefile(`${ROOT}/etc/config/igmpproxy`, '');
	wan_up(true);
}

/* feed JSON commands, return the replies (prompt lines dropped) */
function dm(cmds, args) {
	let inp = join('', map(cmds, (c) => sprintf('%J\n', c)));

	fs.writefile(`${ROOT}/in.json`, inp);
	system(`G2425G_CWMP_TEST_ROOT='${ROOT}' LD_LIBRARY_PATH='${LD}' '${UCODE}' ${LIBARGS} '${DM}' ${args ?? '--json-input'} < '${ROOT}/in.json' > '${ROOT}/out.json' 2>'${ROOT}/err.txt'`);

	let err = trim(fs.readfile(`${ROOT}/err.txt`) ?? '');

	ok(err == '', `data model ran without errors (${err})`);

	let o = [];

	for (let l in split(fs.readfile(`${ROOT}/out.json`) ?? '', '\n'))
		if (l != '' && l != 'easycwmp>') {
			try { push(o, json(l)); } catch (e) { push(o, { raw: l }); }
		}

	return o;
}

function uci() {
	return json(fs.readfile(`${ROOT}/uci.json`));
}

function log() {
	return map(filter(split(fs.readfile(`${ROOT}/var/run/g2425g-cwmp/pushed.log`) ?? '', '\n'), (l) => l != ''), (l) => json(l));
}

function entry(name) {
	return filter(log(), (e) => e.name == name)[0];
}

function text(f) {
	return fs.readfile(f) ?? '';
}

const set = (p, v) => ({ command: 'set', class: 'value', parameter: p, argument: v });
const MIXED = [
	set(`${VP}SIP.RegistrarServer`, 'sip.isp.example.invalid'),
	set(`${VP}Line.1.SIP.AuthUserName`, '0123456789'),
	set(`${C1}Username`, 'user@isp.example.invalid'),
	set(`${C1}Password`, PPP_PW),
	set(`${C1}X_ASB_COM_VlanMuxID`, '100'),
	set(`${C1}X_ASB_COM_VlanMux8021p`, '1'),
	set(`${C1}X_CT-COM_ServiceList`, 'TR069_VOIP_INTERNET'),
	set(`${C2}AddressingType`, 'DHCP'),
	set(`${C2}X_ASB_COM_VlanMuxID`, '200'),
	set(`${C2}X_CT-COM_ServiceList`, 'IPTV'),
	set(`${IGD}X_ASB_COM_IGMPCfg.IgmpMulticastSwitch`, 'true'),
	set(SSID, 'ISP-Pushed-Net'),
	set(`${IGD}LANDevice.1.WLANConfiguration.1.PreSharedKey.1.KeyPassphrase`, WIFI_PW),
	set(`${IGD}LANConfigSecurity.ConfigPassword`, UI_PW),
	set(`${IGD}ManagementServer.PeriodicInformInterval`, '600'),
	set(`${IGD}Time.NTPServer1`, 'ntp.isp.example.invalid'),
	set(`${C1}PortMapping.1.ExternalPort`, '8080'),
	{ command: 'apply', class: 'value', argument: 'key-1' }
];
const FW = { command: 'download', url: 'http://192.0.2.1/fw/image.bin', file_type: '1 Firmware Upgrade Image', file_size: '28000000', user_name: 'dl', password: 'dl-secret-fake' };

/* ------------------------------------------- apply_all off (default) */

reset(false);

let r = dm(MIXED);
let u = uci();

ok(length(r) == 1 && r[0].status == '1', `SPV answered with status 1 only (${sprintf('%J', r)})`);
ok(length(filter(r, (x) => x.fault_code)) == 0, 'SPV: no fault');
ok(u['g2425g-voice'].sip0.registrar == 'sip.isp.example.invalid', 'voice: registrar applied');
ok(u['g2425g-cwmp'].igd_1_1_ppp_1?.username == 'user@isp.example.invalid' && u['g2425g-cwmp'].igd_1_1_ppp_1?.vlan == '100', 'wan: PPPoE connection stored');
ok(u.wireless.default_radio0.ssid == 'OldNet' && u.wireless.default_radio0.key == 'old-wifi-fake', 'wifi: not applied with apply_all off');
ok(u['g2425g-cwmp'].acs.periodic_interval == '3600', 'mgmt: PeriodicInformInterval not applied');
ok(u.system.ntp.server?.[0] == '0.openwrt.pool.ntp.org' && length(u.system.ntp.server) == 1, 'ntp: not applied');
ok(u['g2425g-cwmp'].acs.parameter_key == 'key-1', 'ParameterKey stored');
ok(u.network.wan.proto == 'dhcp', 'network untouched until the end of the session');

ok(entry(SSID)?.action == 'recorded' && entry(SSID)?.value == 'ISP-Pushed-Net' && entry(SSID)?.cat == 'wifi', 'log: SSID recorded with its value');
ok(entry(`${IGD}LANConfigSecurity.ConfigPassword`)?.action == 'recorded' && entry(`${IGD}LANConfigSecurity.ConfigPassword`)?.value == null, 'log: password recorded without value');
ok(entry(`${C1}Password`)?.action == 'applied' && entry(`${C1}Password`)?.value == null, 'log: PPPoE password applied, no value');
ok(entry(`${C1}PortMapping.1.ExternalPort`)?.cat == 'firewall' && entry(`${C1}PortMapping.1.ExternalPort`)?.action == 'recorded', 'log: port mapping under the WAN tree is firewall, recorded');
ok(entry(`${C2}X_ASB_COM_VlanMuxID`)?.cat == 'wan' && entry(`${C2}X_ASB_COM_VlanMuxID`)?.action == 'applied', 'log: IPTV connection VLAN taken');

/* read back (a later session): recorded values as pushed, secrets empty */
r = dm([ { command: 'get', class: 'value', parameter: SSID }, { command: 'get', class: 'value', parameter: `${IGD}LANConfigSecurity.ConfigPassword` } ]);
ok(r[0]?.value == 'ISP-Pushed-Net' && r[1]?.value == '', `GPV reads back the recorded SSID, a secret empty (${sprintf('%J', r)})`);

/* end of session (same easycwmpd session as the SPV): the network plan */
reset(false);
r = dm([ ...MIXED, { command: 'apply', class: 'service' } ]);
u = uci();
ok(u.network.wan.proto == 'pppoe' && u.network.wan.device == 'eth0.100' && u.network.wan.username == 'user@isp.example.invalid' && u.network.wan.password == PPP_PW, `network.wan: PPPoE on eth0.100 (${sprintf('%J', u.network.wan)})`);
ok(u.network.wan.custom_option == 'keep-me', 'network.wan: unknown option kept');
ok(u.network.isp_vlan_100?.type == '8021q' && u.network.isp_vlan_100?.egress_qos_mapping?.[0] == '0:1', 'network: 802.1p priority 1 on eth0.100');
ok(u.network.iptv?.proto == 'dhcp' && u.network.iptv?.device == 'eth0.200', 'network.iptv: DHCP on eth0.200');
ok('iptv' in u.firewall.zwan.network, 'firewall: iptv in the wan zone');
ok(u.firewall.isp_iptv_igmp?.proto == 'igmp' && u.firewall.isp_iptv_mcast?.dest_ip == '224.0.0.0/4', 'firewall: IGMP and multicast rules');
ok(u.igmpproxy.up.network == 'iptv', 'igmpproxy: upstream is iptv');
let cmds = text(`${ROOT}/commands.log`);
ok(index(cmds, '/etc/init.d/network reload') >= 0 && index(cmds, 'igmpproxy restart') >= 0 && index(cmds, '--wan-watch') >= 0, 'services: network reload, igmpproxy restart, WAN watch');
ok(index(cmds, 'g2425g-voice reload') >= 0, 'services: voice reload');
ok(fs.access(`${ROOT}/var/run/g2425g-cwmp/isp-undo.json`), 'WAN undo kept for the watch');

/* firmware Download: never fetched, TransferComplete 9001 */
r = dm([ FW ]);
ok(length(r) == 1 && r[0].fault_code == '9001', `firmware Download -> fault 9001 (${sprintf('%J', r)})`);
ok(!fs.access(`${ROOT}/tmp/g2425g-cwmp-dl`), 'firmware Download: nothing fetched');
let fwe = filter(log(), (e) => e.rpc == 'Download')[0];
ok(fwe?.action == 'ignored' && fwe?.host == '192.0.2.1' && fwe?.file_type == '1 Firmware Upgrade Image', 'firmware Download recorded (host only)');

/* Reboot: emulated */
r = dm([ { command: 'reboot' } ]);
cmds = text(`${ROOT}/commands.log`);
ok(index(cmds, 'g2425g-cwmp reload') >= 0 && index(cmds, 'sync; reboot') < 0, 'Reboot emulated by a client restart, no reboot');

/* AddObject on a WAN table: an instance, recorded */
r = dm([ { command: 'add', parameter: `${IGD}WANDevice.1.WANConnectionDevice.1.WANPPPConnection.` }, { command: 'apply', class: 'object', argument: 'key-2' } ]);
ok(r[0]?.status == '1' && r[0]?.instance == '2', `AddObject on the WAN table -> instance 2 (${sprintf('%J', r)})`);

/* secrets: nowhere in syslog, the persistent summary, shadow, log */
for (let f in [ `${ROOT}/syslog.log`, `${ROOT}/etc/g2425g-cwmp/pushed-summary.json`, `${ROOT}/var/run/g2425g-cwmp/pushed.log`, `${ROOT}/var/run/g2425g-cwmp/shadow.json` ])
	for (let s in [ PPP_PW, WIFI_PW, UI_PW, 'dl-secret-fake' ])
		ok(index(text(f), s) < 0, `no secret in ${substr(f, length(ROOT))}`);
ok(index(text(`${ROOT}/etc/g2425g-cwmp/pushed-summary.json`), 'ISP-Pushed-Net') < 0, 'summary holds no values');
let sm = json(text(`${ROOT}/etc/g2425g-cwmp/pushed-summary.json`));
ok(sm.counts?.wifi?.recorded >= 2 && sm.counts?.voice?.applied >= 1 && length(sm.firmware) == 1, 'summary counts and firmware list');

/* the WAN watch: WAN down -> previous settings back */
wan_up(false);
dm([], '--wan-watch');
u = uci();
ok(u.network.wan.proto == 'dhcp' && u.network.wan.device == 'eth0' && u.network.wan.username == null && u.network.isp_vlan_100 == null, `WAN watch rolled the WAN back (${sprintf('%J', u.network.wan)})`);
ok(u.network.wan.custom_option == 'keep-me', 'WAN watch: unknown option kept');

/* a vendor configuration file: only the wanted parameters */
reset(false);
system(`mkdir -p '${ROOT}/tmp/g2425g-cwmp-dl'`);
fs.writefile(`${ROOT}/tmp/g2425g-cwmp-dl/file`,
	`${C1}Username = cfg-user@isp.example.invalid\n${SSID} = "Cfg-Net"\n${VP}SIP.ProxyServer = proxy.isp.example.invalid\n`);
r = dm([ { command: 'apply', class: 'download', argument: '3 Vendor Configuration File' } ]);
u = uci();
ok(r[0]?.status == '1', 'config file: success');
ok(u['g2425g-cwmp'].igd_1_1_ppp_1?.username == 'cfg-user@isp.example.invalid' && u['g2425g-voice'].sip0.proxy == 'proxy.isp.example.invalid', 'config file: WAN and voice taken');
ok(u.wireless.default_radio0.ssid == 'OldNet', 'config file: Wi-Fi recorded only');
ok(!fs.access(`${ROOT}/tmp/g2425g-cwmp-dl/file`), 'config file deleted after use');

/* --------------------------------------------------- apply_all on */

reset(true);
r = dm([ ...MIXED, { command: 'apply', class: 'service' } ]);
u = uci();
ok(length(r) == 1 && r[0].status == '1', 'apply_all: SPV status 1');
ok(u.wireless.default_radio0.ssid == 'ISP-Pushed-Net' && u.wireless.default_radio0.key == WIFI_PW, 'apply_all: Wi-Fi applied');
ok(u['g2425g-cwmp'].acs.periodic_interval == '600', 'apply_all: PeriodicInformInterval applied');
ok(u.system.ntp.server?.[0] == 'ntp.isp.example.invalid', 'apply_all: NTP applied');
ok(entry(`${IGD}LANConfigSecurity.ConfigPassword`)?.action == 'ignored', 'apply_all: no OpenWrt mapping -> ignored');
ok(entry(`${C1}PortMapping.1.ExternalPort`)?.action == 'ignored', 'apply_all: port mapping not mapped -> ignored');
r = dm([ FW ]);
ok(length(r) == 1 && r[0].fault_code == '9001' && !fs.access(`${ROOT}/tmp/g2425g-cwmp-dl`), 'apply_all: firmware Download still ignored');
ok(index(text(`${ROOT}/commands.log`), 'wifi reload') >= 0, 'apply_all: wifi reload');

system(`rm -rf '${ROOT}'`);
print(`g2425g-cwmp data model: ${passed} passed, ${failed} failed\n`);
exit(failed ? 1 : 0);
