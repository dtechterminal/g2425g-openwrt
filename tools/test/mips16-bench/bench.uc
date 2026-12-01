// ucode CPU micro-benchmark: VM dispatch, strings, arrays, JSON.
let what = ARGV[0] || 'all';
function fib(n) { return n < 2 ? n : fib(n - 1) + fib(n - 2); }
function vm() { return fib(22); }
function str() {
	let s = '', n = 0;
	for (let i = 0; i < 5000; i++) {
		s = sprintf('%s-%d', 'k', i);
		n += length(split(s, '-')[1]);
		if (match(s, /^k-(\d+)$/)) n++;
	}
	return n;
}
function arr() {
	let a = [];
	for (let i = 0; i < 20000; i++) push(a, (i * 7919) % 10007);
	sort(a);
	let o = {};
	for (let i = 0; i < 20000; i++) o['k' + (i % 500)] = i;
	return length(a) + length(keys(o));
}
function rng(a, b) { let r = []; for (let i = a; i < b; i++) push(r, i); return r; }
let doc = { clients: map(rng(0, 200), (i) => ({ mac: 'aa:bb:cc:dd:ee:' + i, ip: '192.168.1.' + (i % 250), rx: i * 12345, tx: i * 54321, name: 'host' + i, up: true })) };
function js() {
	let n = 0;
	for (let i = 0; i < 100; i++) { let t = sprintf('%J', doc); n += length(json(t).clients); }
	return n;
}
let t = { vm, str, arr, js };
for (let k in t) if (what == 'all' || what == k) t[k]();
