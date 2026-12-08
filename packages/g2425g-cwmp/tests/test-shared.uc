// Host test: the copies g2425g-cwmp keeps outside ucode agree with the
// ucode sources (g2425g.voice, g2425g.cwmp):
//   files/cwmp-paths.sh (/usr/share/g2425g-cwmp/paths.sh) and the init's
//   $STATE file names, and the shipped /etc/config/g2425g-cwmp (a static
//   file: its values must be the code defaults the readers fall back to).
// ARGV: <NAME=value lines of paths.sh as sh sees them> <config> <init>
//       <fixtures/acs-urls.txt> <paths.sh acs_url_ok on each line: 1/0>
'use strict';

import * as fs from 'fs';
import * as voice from 'g2425g.voice';
import * as cwmp from 'g2425g.cwmp';

let failed = 0, passed = 0;

function ok(cond, what) {
	if (cond) { passed++; return; }
	failed++;
	warn(`FAIL: ${what}\n`);
}

/* paths.sh */
let sh = {};

for (let l in split(ARGV[0], '\n')) {
	let m = match(l, /^([A-Z_]+)=(.*)$/);

	if (m) sh[m[1]] = m[2];
}

let P = voice.cwmp_paths();
let want = {
	STATE: P.state, DHCP_ACS_URL: P.dhcp_acs_url, FW_WAN: P.fw_wan, FW_LAN: P.fw_lan,
	OLT_IMAGE_DIR: cwmp.OLT_IMAGE_DIR, PRECONFIG_DIR: cwmp.preconfig_dir(),
	MODES: join(' ', voice.CWMP_MODES), MODE_DEFAULT: voice.CWMP_MODE_DEFAULT,
	CONNREQ_PORT: '' + voice.CWMP_CONNREQ_PORT.default, ACS_URL_MAX: '' + voice.ACS_URL_MAX
};

for (let k, v in want)
	ok(sh[k] == v, `paths.sh ${k}=${sh[k]}, g2425g.voice/cwmp say ${v}`);

/* paths.sh acs_url_ok() takes what voice.valid_acs_url() takes, minus a ' */
let urls = split(rtrim(fs.readfile(ARGV[3]), '\n'), '\n'), got = split(ARGV[4], '\n');

ok(length(urls) > 5 && length(urls) == length(got), `acs_url_ok answered every sample (${length(got)} of ${length(urls)})`);
for (let i, u in urls) {
	let want = voice.valid_acs_url(u) && index(u, "'") < 0;

	ok(got[i] == (want ? '1' : '0'), `acs_url_ok(${u}) is ${got[i]}, voice.valid_acs_url says ${want}`);
}

/* the init names the state files the ucode side reads as $STATE/<name> */
let init = fs.readfile(ARGV[2]);

for (let k in [ 'status', 'inform', 'rejected' ]) {
	let name = replace(P[k], /^.*\//, '');

	ok(index(init, `"$STATE/${name}"`) >= 0, `init writes or reads $STATE/${name} (cwmp_paths().${k})`);
}

/* the shipped config: section.option -> the code default */
let conf = {}, sec = null;

for (let l in split(fs.readfile(ARGV[1]), '\n')) {
	let m = match(l, /^config [a-z_]+ '([a-z_]+)'/);

	if (m) { sec = m[1]; continue; }
	m = match(l, /^[ \t]+option ([a-z_]+) '([^']*)'/);
	if (m && sec) conf[`${sec}.${m[1]}`] = m[2];
}

let D = voice.CWMP_DEFAULTS;
let defaults = {
	'main.mode': voice.CWMP_MODE_DEFAULT,
	'main.datamodel': D.datamodel,
	'main.interface': D.interface,
	'acs.discovery': D.discovery,
	'acs.periodic_enable': D.periodic_enable,
	'acs.verify_tls': D.verify_tls,
	'acs.periodic_interval': '' + voice.CWMP_INFORM.default,
	'connreq.port': '' + voice.CWMP_CONNREQ_PORT.default,
	'identity.source': voice.CWMP_IDENTITY_DEFAULT
};

for (let k, v in defaults)
	ok(conf[k] == v, `g2425g-cwmp.config ${k} '${conf[k]}' is the code default '${v}'`);
/* capture_dir: the data model's default, the config only documents it */
ok(!exists(conf, 'main.capture_dir'), 'g2425g-cwmp.config leaves capture_dir to the data model');

print(`g2425g-cwmp shared values: ${passed} passed, ${failed} failed\n`);
exit(failed ? 1 : 0);
