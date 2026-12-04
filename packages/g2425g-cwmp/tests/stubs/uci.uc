// Host-test stub of the ucode uci module for cwmp-dm.uc (the host ucode
// has none). Committed state lives in $G2425G_CWMP_TEST_ROOT/uci.json
// ({ config: { section: { '.type', '.index', option: value } } });
// changes are staged in memory until commit(), revert() drops them.
'use strict';

import { readfile, writefile } from 'fs';

const FILE = `${getenv('G2425G_CWMP_TEST_ROOT')}/uci.json`;

function disk() {
	return json(readfile(FILE) ?? '{}');
}

export function cursor() {
	let st = disk();
	let seq = 1000;

	return {
		load: (conf) => st[conf] != null,
		get: function(conf, sec, opt) {
			let s = st[conf]?.[sec];

			if (!s) return null;
			return opt == null ? s['.type'] : s[opt];
		},
		get_all: function(conf, sec) {
			let s = st[conf]?.[sec];

			return s ? { ...s, '.name': sec } : null;
		},
		set: function(conf, sec, opt, val) {
			st[conf] ??= {};
			if (val == null) {
				st[conf][sec] ??= { '.index': seq++ };
				st[conf][sec]['.type'] = opt;
				return true;
			}
			if (!st[conf][sec]) return false;
			st[conf][sec][opt] = val;
			return true;
		},
		delete: function(conf, sec, opt) {
			if (!st[conf]?.[sec]) return false;
			if (opt == null) delete st[conf][sec];
			else delete st[conf][sec][opt];
			return true;
		},
		foreach: function(conf, stype, cb) {
			let names = sort(keys(st[conf] ?? {}), (a, b) => +(st[conf][a]['.index'] ?? 0) - +(st[conf][b]['.index'] ?? 0));

			for (let n in names)
				if (st[conf][n] && (stype == null || st[conf][n]['.type'] == stype))
					cb({ ...st[conf][n], '.name': n });
		},
		commit: function(conf) {
			let d = disk();

			d[conf] = st[conf];
			writefile(FILE, sprintf('%J', d));
			return true;
		},
		revert: function(conf) {
			let d = disk();

			if (d[conf] == null) delete st[conf];
			else st[conf] = d[conf];
			return true;
		}
	};
}
