// Host-test stub of the ucode ubus module for test-status.uc: call()
// answers from global.UBUS ({ "<object> <method>": reply }) and is
// recorded in global.UBUS_CALLS.
'use strict';

global.UBUS_CALLS ??= [];

export function connect() {
	return {
		call: function(obj, method, args) {
			push(global.UBUS_CALLS, `${obj} ${method}`);
			return global.UBUS?.[`${obj} ${method}`];
		}
	};
}
