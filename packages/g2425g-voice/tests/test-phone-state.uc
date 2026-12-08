// Host test driver of files/phone-state.uc (the panel LEDs' helper) with the
// stub fs (stubs/): Asterisk runs, one account registered, line 0 off-hook.
//   ucode -L stubs -L <mods> test-phone-state.uc <phone-state.uc>
// run.sh compares what it prints.
'use strict';

import * as fs from 'fs';

global.POPEN = {
	'/usr/sbin/asterisk -rx "pjsip show registrations" 2>/dev/null':
		' sip0/sip:sip.example.net:5060   sip0   Registered   (exp. 3500s)\n',
	'/usr/sbin/asterisk -rx "en75xx show lines" 2>/dev/null': '0  /dev/en75xx-fxs0  dxs  off  dialing  line0-out\n'
};
fs.mkdir('/var', 0755);
fs.mkdir('/var/run', 0755);
fs.mkdir('/var/run/asterisk', 0755);
fs.writefile('/var/run/asterisk/asterisk.ctl', '');

loadfile(ARGV[0], { raw_mode: true, module: true })();
