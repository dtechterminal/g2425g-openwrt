#!/usr/bin/ucode -S
// SPDX-License-Identifier: GPL-2.0-only
//
// /usr/libexec/g2425g-voice/phone-state: the phone's state for the front
// panel LEDs (g2425g-leds), as shell assignments:
//   registered=0|1   a SIP account is registered and its server still
//                    answers (g2425g.voice registrations(): "unreachable"
//                    does not count)
//   hook=on|off|''   line 0's hook, '' when Asterisk has no line
//   line=<state>     line 0's state (idle, ringing, ...), or ''
// Prints nothing else; values are [a-z] words only. Asterisk not running:
// registered=0 and no line.
'use strict';

import * as voice from 'g2425g.voice';

let regs = voice.registrations();
let registered = length(filter(values(regs ?? {}), (r) => r?.state == 'registered')) > 0;
let l = voice.fxs_lines()[substr(voice.DEFAULT_LINE, 4)];
let word = (v) => match(v ?? '', /^[a-z]+$/) ? v : '';

printf('registered=%d\nhook=%s\nline=%s\n', registered ? 1 : 0,
	l ? (l.hook == 'off-hook' ? 'off' : 'on') : '', word(l?.state));
