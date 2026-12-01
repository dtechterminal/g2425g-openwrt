// ubus-cli.uc <socket> <n>: n calls of m16bench.echo with a 20-entry document
// (LuCI-like status payload, ~2 KB as JSON); prints the number of good replies.
import * as ubus from 'ubus';
let c = ubus.connect(ARGV[0]), n = +ARGV[1], ok = 0;
if (!c) { warn(`connect failed: ${ubus.error()}\n`); exit(1); }
let d = { clients: map([0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19], (i) => ({
	mac: sprintf('02:00:00:00:00:%02x', i), ip: '192.168.1.' + (100 + i),
	rx: i * 123456, tx: i * 654321, name: 'host' + i, up: true })) };
for (let i = 0; i < n; i++) {
	let r = c.call('m16bench', 'echo', { d });
	if (r?.d?.clients?.[19]?.name == 'host19') ok++;
}
print(`calls=${n} ok=${ok}\n`);
