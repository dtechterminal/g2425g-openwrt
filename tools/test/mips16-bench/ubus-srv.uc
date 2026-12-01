// ubus-srv.uc <socket>: publishes object "m16bench" with method "echo" (returns its
// argument) on a private ubusd, then runs uloop until killed.
import * as ubus from 'ubus';
import * as uloop from 'uloop';
uloop.init();
let c = ubus.connect(ARGV[0]);
if (!c) { warn(`connect failed: ${ubus.error()}\n`); exit(1); }
c.publish('m16bench', { echo: { call: (req) => req.args, args: { d: {} } } });
uloop.run();
