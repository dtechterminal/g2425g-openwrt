#!/usr/bin/ucode -S
// SPDX-License-Identifier: GPL-2.0-only
//
// /usr/libexec/g2425g-voice/generate [--check]
//
// Renders the Asterisk configuration for the G-2425G phone port from
// /etc/config/g2425g-voice into ETCDIR (tmpfs):
//   pjsip.conf extensions.conf en75xx.conf rtp.conf (generated)
//   indications.conf asterisk.conf               (stock file, one line changed)
//   every other /etc/asterisk/* entry             (symlink to the stock file)
// Asterisk is pointed at ETCDIR with "-C ETCDIR/asterisk.conf" by
// /etc/init.d/g2425g-voice. /etc/asterisk itself is never written.
//
// Generated files are 0600, owned by the asterisk user when it exists.
// Prints one JSON object (state, accounts, changed files, warnings); it
// never prints file contents or field values.
//
// --check validates and prints the summary without writing anything.
'use strict';

import * as fs from 'fs';
import { cursor } from 'uci';
import * as voice from 'g2425g.voice';

const ETCDIR = '/var/etc/g2425g-voice/asterisk';
const STOCK = '/etc/asterisk';
const GENERATED = [ 'pjsip.conf', 'extensions.conf', 'en75xx.conf', 'rtp.conf', 'indications.conf', 'asterisk.conf' ];

function load() {
	let c = cursor();
	let cfg = { main: {}, lines: {}, accounts: {} };

	c.load('g2425g-voice');
	c.foreach('g2425g-voice', null, function(s) {
		let o = {};

		for (let k, v in s)
			if (substr(k, 0, 1) != '.')
				o[k] = v;

		if (s['.type'] == 'voice' && s['.name'] == 'main')
			cfg.main = o;
		else if (s['.type'] == 'line')
			cfg.lines[s['.name']] = o;
		else if (s['.type'] == 'account')
			cfg.accounts[s['.name']] = o;
	});

	return cfg;
}

function asterisk_ids() {
	for (let l in split(fs.readfile('/etc/passwd') ?? '', '\n')) {
		let f = split(l, ':');

		if (f[0] == 'asterisk')
			return [ +f[2], +f[3] ];
	}

	return null;
}

function rm_tree(dir) {
	for (let n in fs.lsdir(dir) ?? [])
		fs.unlink(`${dir}/${n}`);

	fs.rmdir(dir);
}

function write_secret(path, text, ids) {
	let tmp = `${path}.tmp`;

	fs.unlink(tmp);

	let f = fs.open(tmp, 'wx', 0600);

	if (!f) return false;

	fs.chmod(tmp, 0600);
	if (ids) fs.chown(tmp, ids[0], ids[1]);
	f.write(text);
	f.close();

	return fs.rename(tmp, path);
}

let check = (ARGV[0] == '--check');
let cfg = load();
let main = voice.validate_main(cfg.main);
let out = { state: null, etcdir: ETCDIR, accounts: [], changed: [], warnings: [] };

if (main.value.enabled != '1' || main.value.config_source == 'raw') {
	out.state = (main.value.enabled != '1') ? 'disabled' : 'raw';

	if (!check && fs.access(ETCDIR)) {
		rm_tree(ETCDIR);
		out.changed = [ 'removed' ];
	}

	print(out, '\n');
	exit(0);
}

let r = voice.render(cfg, {
	stock_indications: fs.readfile(`${STOCK}/indications.conf`),
	stock_asterisk: fs.readfile(`${STOCK}/asterisk.conf`),
	etcdir: ETCDIR
});

out.state = 'generated';
out.accounts = r.accounts;
out.warnings = r.warnings;

if (check) {
	print(out, '\n');
	exit(0);
}

let ids = asterisk_ids();

fs.mkdir('/var/etc', 0755);
fs.mkdir('/var/etc/g2425g-voice', 0750);
fs.mkdir(ETCDIR, 0750);
fs.chmod(ETCDIR, 0750);
if (ids) {
	fs.chown('/var/etc/g2425g-voice', 0, ids[1]);
	fs.chown(ETCDIR, 0, ids[1]);
}

for (let name, text in r.files) {
	let path = `${ETCDIR}/${name}`;

	if (fs.readfile(path) == text && fs.lstat(path)?.type == 'file')
		continue;

	fs.unlink(path);
	if (!write_secret(path, text, ids)) {
		push(out.warnings, `cannot write ${name}`);
		continue;
	}
	push(out.changed, name);
}

/* every stock file we do not generate: symlink */
let stock = fs.lsdir(STOCK) ?? [];

for (let n in stock) {
	if (n in GENERATED || !(r.files[n] == null)) continue;

	let path = `${ETCDIR}/${n}`;

	if (fs.readlink(path) == `${STOCK}/${n}`) continue;
	fs.unlink(path);
	fs.symlink(`${STOCK}/${n}`, path);
}

/* drop stale entries */
for (let n in fs.lsdir(ETCDIR) ?? []) {
	if (r.files[n] != null) continue;
	if (n in stock && !(n in GENERATED)) continue;
	fs.unlink(`${ETCDIR}/${n}`);
	push(out.changed, `-${n}`);
}

print(out, '\n');
