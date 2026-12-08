#!/usr/bin/ucode -S
// SPDX-License-Identifier: GPL-2.0-only
//
// /usr/libexec/g2425g-cwmp/diag <ping|trace>: runs the IPPing or
// TraceRoute diagnostics the ACS requested (g2425g.cwmp diag_params,
// stored in diag-<kind>.json in the state dir by the data-model
// script), stores the results there and asks easycwmpd for an Inform
// with "8 DIAGNOSTICS COMPLETE", after which the ACS reads them.
// Started in the background by cwmp-dm.uc (start-stop-daemon -b).
//
// G2425G_CWMP_TEST_ROOT (host tests): the command is not run; its output
// is read from $ROOT/diag-<kind>.out and the Inform is logged to
// $ROOT/commands.log.
'use strict';

import * as fs from 'fs';
import * as ubusmod from 'ubus';
import * as voice from 'g2425g.voice';
import * as cwmp from 'g2425g.cwmp';

const ROOT = getenv('G2425G_CWMP_TEST_ROOT') ?? '';
const STATE = voice.cwmp_paths(ROOT).state;
const kind = ARGV[0];

function logmsg(msg) {
	if (ROOT != '') {
		let f = fs.open(`${ROOT}/syslog.log`, 'a');

		f?.write(`${msg}\n`);
		f?.close();
		return;
	}
	system([ 'logger', '-t', 'g2425g-cwmp', msg ]);
}

function load(file) {
	try { return json(fs.readfile(file) ?? 'null'); } catch (e) { return null; }
}

/* the command line: every argument is a number, a fixed flag or the
 * host, which diag_params only accepts as [A-Za-z0-9.:_-]; quoted anyway */
function run(argv) {
	if (ROOT != '')
		return fs.readfile(`${ROOT}/diag-${kind}.out`) ?? '';

	let p = fs.popen(join(' ', map(argv, (a) => `'${replace(a, /'/g, "'\\''")}'`)) + ' 2>&1', 'r');
	let out = p?.read('all') ?? '';

	p?.close();
	return out;
}

if (!(kind in cwmp.DIAG_KINDS)) {
	warn('usage: diag ping|trace\n');
	exit(2);
}

const FILE = `${STATE}/diag-${kind}.json`;
let stored = load(FILE);

if (stored?.state != 'Requested')
	exit(0);

let d = cwmp.diag_get({ store: { diag: () => stored } }, kind);
let res;

if (d.host == '')
	res = { state: 'Error_CannotResolveHostName' };
else {
	let out = run(kind == 'ping' ? cwmp.ping_argv(d) : cwmp.trace_argv(d));

	res = kind == 'ping' ? cwmp.parse_ping(out) : cwmp.parse_trace(out);
}

/* the ACS may have changed or cancelled the request meanwhile */
let now = load(FILE);

if (now?.state != 'Requested' || now?.host != stored.host)
	exit(0);

now.state = res.state;
delete res.state;
now.result = res;
now.time = time();
fs.writefile(`${FILE}.tmp`, sprintf('%J\n', now));
fs.rename(`${FILE}.tmp`, FILE);

logmsg(`${kind == 'ping' ? 'IPPing' : 'TraceRoute'} diagnostics finished: ${now.state}`);

if (ROOT != '') {
	let f = fs.open(`${ROOT}/commands.log`, 'a');

	f?.write('ubus tr069 inform 8 DIAGNOSTICS COMPLETE\n');
	f?.close();
}
else {
	let conn = ubusmod.connect();

	conn?.call('tr069', 'inform', { event: '8 DIAGNOSTICS COMPLETE' });
	conn?.disconnect();
}
