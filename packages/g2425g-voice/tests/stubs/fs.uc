// Host-test wrapper of the ucode fs module for the cortex.voice plugin
// (test-status.uc): absolute paths are looked up under $VOICE_TEST_ROOT,
// popen() answers from global.POPEN ({ <command>: <output> }) and every
// command run, popen() or system(), is recorded in global.SPAWNS. The real
// fs module is loaded from $VOICE_TEST_HOSTLIB.
'use strict';

/* the real module, loaded once: this file is loaded again for each script
 * that imports fs, and by then require('fs') answers with this wrapper */
if (!global.VOICE_TEST_REAL_FS) {
	let save = REQUIRE_SEARCH_PATH;
	let cached = global.modules?.fs;

	if (global.modules) delete global.modules.fs;
	REQUIRE_SEARCH_PATH = [ getenv('VOICE_TEST_HOSTLIB') + '/*.so' ];
	global.VOICE_TEST_REAL_FS = require('fs');
	REQUIRE_SEARCH_PATH = save;
	if (cached) global.modules.fs = cached;
}

const real = global.VOICE_TEST_REAL_FS;

const ROOT = getenv('VOICE_TEST_ROOT');

global.SPAWNS ??= [];
global.POPEN ??= {};

function p(path) {
	return (type(path) == 'string' && substr(path, 0, 1) == '/') ? ROOT + path : path;
}

/* a pipe that reads the canned output of cmd ('' when there is none) */
export function popen(cmd, mode) {
	push(global.SPAWNS, cmd);

	let out = global.POPEN[cmd] ?? '';
	let done = false;

	return {
		read: () => { if (done) return ''; done = true; return out; },
		close: () => 0
	};
}

export function readfile(path, ...a) { return real.readfile(p(path), ...a); }
export function writefile(path, ...a) { return real.writefile(p(path), ...a); }
export function access(path, ...a) { return real.access(p(path), ...a); }
export function stat(path) { return real.stat(p(path)); }
export function lstat(path) { return real.lstat(p(path)); }
export function lsdir(path, ...a) { return real.lsdir(p(path), ...a); }
export function mkdir(path, ...a) { return real.mkdir(p(path), ...a); }
export function unlink(path) { return real.unlink(p(path)); }
export function rename(a, b) { return real.rename(p(a), p(b)); }
export function open(path, ...a) { return real.open(p(path), ...a); }
export function readlink(path) { return real.readlink(p(path)); }
export const error = real.error;

/* the require() above cached the real module as "fs": a later require('fs')
 * (g2425g.voice loads fs at run time) must get this wrapper too */
global.modules ??= {};
global.modules.fs = { popen, readfile, writefile, access, stat, lstat, lsdir, mkdir, unlink, rename, open, readlink, error };
