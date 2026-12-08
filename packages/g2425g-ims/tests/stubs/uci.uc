// Host stub for the target-only `uci` module. FAKE identity only.
// main.mode comes from $IMS_MODE (unset: no main section at all).
'use strict';

const V = {
	'identity.serial': 'test',
	'identity.acs_password': 'FAKEPW',
};
const MODE = getenv('IMS_MODE');
const S = { main: MODE ? { '.name': 'main', mode: MODE, interval: '7200' } : null };

export function cursor() {
	return {
		get: (conf, sect, opt) => S[sect]?.[opt] ?? V[`${sect}.${opt}`],
		get_all: (conf, sect) => S[sect]
	};
}
