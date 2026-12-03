// Host stub for the target-only `digest` module: md5 via md5sum.
// ims.uc loads digest with require(), which runs this file as a script, so
// it returns the module object instead of using `export`.
'use strict';

function md5(s) {
	let q = require('fs').popen(`printf '%s' '${replace('' + s, "'", "'\\''")}' | md5sum | cut -d' ' -f1`);
	let hex = trim(q.read('all')); q.close();
	return hex;
}

return { md5 };
