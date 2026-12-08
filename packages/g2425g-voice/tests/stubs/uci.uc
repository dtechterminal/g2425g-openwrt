// Host-test stub of the ucode uci module for test-status.uc: read-only,
// the configs come from global.UCI ({ config: { section: { '.type', ... } } }).
'use strict';

export function cursor() {
	let st = global.UCI ?? {};

	return {
		load: (conf) => st[conf] != null,
		get: function(conf, sec, opt) {
			let s = st[conf]?.[sec];

			if (!s) return null;
			return opt == null ? s['.type'] : s[opt];
		},
		get_all: (conf, sec) => st[conf]?.[sec] ? { ...st[conf][sec], '.name': sec } : null,
		foreach: function(conf, stype, cb) {
			for (let n, s in st[conf] ?? {})
				if (stype == null || s['.type'] == stype)
					cb({ ...s, '.name': n });
		}
	};
}
