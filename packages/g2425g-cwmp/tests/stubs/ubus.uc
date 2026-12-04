// Host-test stub of the ucode ubus module for cwmp-dm.uc: answers
// network.interface.<name> status from $G2425G_CWMP_TEST_ROOT/ubus.json.
'use strict';

import { readfile } from 'fs';

export function connect() {
	return {
		call: function(obj, method) {
			let st = json(readfile(`${getenv('G2425G_CWMP_TEST_ROOT')}/ubus.json`) ?? '{}');

			return st[obj] ?? null;
		},
		disconnect: () => true
	};
}
