// Host stub for the target-only `uci` module. FAKE identity only.
'use strict';

const V = {
	'identity.serial': 'test',
	'identity.acs_password': 'FAKEPW',
};

export function cursor() {
	return { get: (conf, sect, opt) => V[`${sect}.${opt}`] };
}
