// Host-test stub of the ucode ubus module for test-status.uc: call()
// answers from global.UBUS ({ "<object> <method>": reply }) and is
// recorded in global.UBUS_CALLS. defer() hands the call to
// global.UBUS_DEFER(obj, method, args, cb) (rpcd's staged uci calls).
'use strict';

global.UBUS_CALLS ??= [];

export function connect() {
	return {
		call: function(obj, method, args) {
			push(global.UBUS_CALLS, `${obj} ${method}`);
			return global.UBUS?.[`${obj} ${method}`];
		},
		defer: function(obj, method, args, cb) {
			return global.UBUS_DEFER(obj, method, args, cb);
		}
	};
}
