// hget.uc <port> <path> <n>: n sequential HTTP/1.0 GETs to 127.0.0.1:<port><path>.
// Prints total bytes, connect failures, empty replies (closed or 15 s receive
// timeout without data), the status line of the first reply and the wall time.
import * as socket from 'socket';
let port = +ARGV[0], path = ARGV[1], n = +ARGV[2];
let total = 0, bad = 0, empty = 0, first = null, t0 = clock();
for (let i = 0; i < n; i++) {
	let s = socket.connect('127.0.0.1', port);
	if (!s) { bad++; continue; }
	s.setopt(socket.SOL_SOCKET, socket.SO_RCVTIMEO, { sec: 15, usec: 0 });
	s.send(`GET ${path} HTTP/1.0\r\nHost: 127.0.0.1\r\nUser-Agent: hget\r\n\r\n`);
	let b, got = 0, head = '';
	while (length(b = s.recv(16384)) > 0) {
		if (got == 0) head = b;
		got += length(b);
	}
	s.close();
	total += got;
	if (!got) empty++;
	else if (first == null) first = split(head, '\r\n')[0];
}
let t1 = clock();
printf('bytes=%d failed=%d empty=%d first="%s" wall_ms=%d\n', total, bad, empty, first ?? '',
	(t1[0] - t0[0]) * 1000 + (t1[1] - t0[1]) / 1000000);
