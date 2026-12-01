#!/usr/bin/ucode
// SPDX-License-Identifier: GPL-2.0-only
//
// g2425g-ims identity helper: read THIS box's device identity for IMS.
//
// On the G-2425G the box IS the ONT, so there is no telnet-into-another-ONT
// (the Sercomm path in the proxy README). The serial comes from the `ri`
// partition; the TR-069/ACS password is a per-unit factory secret that stock
// keeps in its config DB (romfile.cfg), NOT in `ri` and NOT derivable from the
// serial, so it is supplied by the owner in UCI (g2425g-ims.identity.acs_password)
// or read once from the stock config. See notes/research/ims-voice.md.
//
// Default output is MASKED. `--reveal` prints the real serial/token and is used
// ONLY by the provisioner, which pipes it straight into a 0600 env and never
// logs it. The serial/token/password must never reach stdout logs, git or status.
//
// Field layout: gpon/tools/ri_parse.py and cortex-hw.uc. We read only the first
// 256 bytes of `ri`, read-only, like cortex-hw.
'use strict';

import { open, readfile } from 'fs';
import { cursor } from 'uci';
import { md5 } from 'digest';

const RI_YPSERIAL = [ 0x16, 16 ];	// unit serial (sticker) = TR-069 SerialNumber
const RI_VENDOR   = [ 0x02, 4 ];	// MfrID (GPON vendor id)
const RI_VSSN     = [ 0x58, 4 ];	// G.984 vendor-specific serial (binary)

function mtd_dev(name) {
	for (let l in split(readfile('/proc/mtd') ?? '', '\n')) {
		const m = match(l, /^(mtd[0-9]+): [0-9a-f]+ [0-9a-f]+ "([^"]*)"/);
		if (m && m[2] == name) return m[1];
	}
	return null;
}

function read_ri() {
	const dev = mtd_dev('ri');
	if (!dev) return null;
	const fh = open(`/dev/${dev}`, 'r');
	const buf = fh ? fh.read(0x100) : null;
	fh?.close();
	return (buf && length(buf) == 0x100) ? buf : null;
}

function ascii(buf, f) {
	let s = '';
	for (let i = f[0]; i < f[0] + f[1]; i++) {
		const c = ord(buf, i);
		if (c == 0 || c == 0xff) break;
		if (c >= 0x20 && c < 0x7f) s += chr(c);
	}
	return trim(s) || null;
}

function hex(buf, f) {
	let s = '';
	for (let i = f[0]; i < f[0] + f[1]; i++) s += sprintf('%02X', ord(buf, i));
	return s;
}

function token_from_serial(serial) {
	if (!serial) return null;
	let h = uc(md5(serial));
	return sprintf('<urn:uuid:%s-%s-%s-%s-%s>',
		substr(h, 0, 8), substr(h, 8, 4), substr(h, 12, 4),
		substr(h, 16, 4), substr(h, 20, 12));
}

function mask_serial(s) {
	if (!s) return '(not found)';
	return length(s) <= 4 ? '****' : substr(s, 0, 2) + replace(substr(s, 2, length(s) - 4), /./g, '*') + substr(s, -2);
}

// Gather identity. UCI g2425g-ims.identity.{serial,acs_password} override ri.
function gather() {
	let uci = cursor();
	let cfg_serial = uci.get('g2425g-ims', 'identity', 'serial');
	let acs_pw = uci.get('g2425g-ims', 'identity', 'acs_password');	// per-unit secret
	let buf = read_ri();
	let ri_serial = buf ? ascii(buf, RI_YPSERIAL) : null;
	let gpon_serial = buf ? (ascii(buf, RI_VENDOR) ?? '') + hex(buf, RI_VSSN) : null;
	let serial = (cfg_serial && cfg_serial != '') ? cfg_serial : ri_serial;
	return {
		serial, gpon_serial, acs_password: acs_pw,
		token: token_from_serial(serial),
		ri_readable: buf != null,
	};
}

const reveal = (ARGV[0] == '--reveal');
let id = gather();

if (reveal) {
	// Machine-readable, for the provisioner's eyes only (0600 pipe). NOT logged.
	printf('DEVICE_SERIAL=%s\n', id.serial ?? '');
	printf('DEVICE_TOKEN=%s\n', id.token ?? '');
	printf('TR069_PASSWORD=%s\n', id.acs_password ?? '');
} else {
	// Masked status, safe for logs/UI.
	printf('%J\n', {
		serial_masked: mask_serial(id.serial),
		token_present: id.token != null,
		acs_password: (id.acs_password && id.acs_password != '') ? '(set)' : '(unset - owner must supply)',
		ri_readable: id.ri_readable,
		source: id.serial ? (id.ri_readable ? 'ri' : 'uci') : 'none',
	});
}
