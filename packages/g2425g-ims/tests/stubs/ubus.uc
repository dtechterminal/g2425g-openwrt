// Host stub for the target-only `ubus` module: no netifd, no WAN.
'use strict';

export function connect() {
	return { call: () => null };
}
