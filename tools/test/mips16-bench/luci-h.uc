{%
// luci-h.uc: uhttpd ucode handler for the private LuCI instances (b2-luci.sh). The
// same as /usr/share/ucode/luci/uhttpd.uc, except that it puts this instance's module
// directory ($M16B_UMOD, set per uhttpd instance) first in the require() search path,
// so the shared-object modules LuCI imports (lucihttp.so, html.so, luci/core.so,
// digest.so) load from there. Module imports of .so files resolve at run time.
unshift(REQUIRE_SEARCH_PATH, getenv('M16B_UMOD') + '/*.so');

import dispatch from 'luci.dispatcher';
import request from 'luci.http';
import { access, readfile, writefile } from 'fs';

// once per instance: record which shared objects a handler process has mapped
const mapsfile = getenv('M16B_UMOD') + '/../maps';

global.handle_request = function(env) {
	let req = request(env, uhttpd.recv, uhttpd.send);

	dispatch(req);

	req.close();

	if (!access(mapsfile))
		writefile(mapsfile, readfile('/proc/self/maps'));
};
