// Usage (router, root, rx_inject=1 on gpon-onu, WAN up): nft -f fwtest.nft;
// write /tmp/fwtest.json {ip4, ip6, ll6, p6other, bng, sid, me, lan4}; ucode fwtest.uc;
// nft delete table inet fwtest. Never commit the context file.
// fwtest.uc: inject downstream GEM frames (as the OLT delivers them) and
// check what fw4 does with them. Runs on the router as root.
'use strict';
import * as fs from 'fs';

const ctx = json(fs.readfile('/tmp/fwtest.json'));
const D = fs.glob('/sys/bus/platform/drivers/gpon-onu/*/rx_inject')[0];
const GEM = 257, NETVID = 2513;
const BNG = ctx.bng, ME = ctx.me, SID = ctx.sid;
const SRC4 = '192.0.2.10', SRC6 = '2001:db8:100::10';
const LL6 = 'fe80::1a5b:ff:fea1:c12c';	// the BNG's link-local, as in IPV6CP

function hex2(n) { return sprintf('%02x', n & 0xff); }
function h16(n) { return hex2(n >> 8) + hex2(n); }
function bytes(hex) { let a = []; for (let i = 0; i < length(hex); i += 2) push(a, hex(substr(hex, i, 2)) ?? 0); return a; }
function hexv(s) { return +('0x' + s); }
function mac(m) { return join('', split(m, ':')); }
function ip4(a) { return join('', map(split(a, '.'), (x) => hex2(+x))); }
function ip6(a) {
	let [ l, r ] = split(a, '::');
	let L = l ? split(l, ':') : [], R = (r != null && r != '') ? split(r, ':') : [];
	let mid = []; if (r != null) for (let i = 0; i < 8 - length(L) - length(R); i++) push(mid, '0');
	return join('', map([ ...L, ...mid, ...R ], (x) => sprintf('%04x', hexv(x))));
}
function csum(hex) {
	let s = 0;
	if (length(hex) % 4) hex += '00';
	for (let i = 0; i < length(hex); i += 4) s += hexv(substr(hex, i, 4));
	while (s > 0xffff) s = (s & 0xffff) + (s >> 16);
	return (~s) & 0xffff;
}
function l4fix(proto, src, dst, seg, ofs, v6) {
	// put the checksum at byte ofs of seg (hex)
	let ph = v6 ? src + dst + sprintf('%08x', length(seg) / 2) + '000000' + hex2(proto)
		    : src + dst + '00' + hex2(proto) + h16(length(seg) / 2);
	let c = csum(ph + seg);
	if (proto == 17 && c == 0) c = 0xffff;
	return substr(seg, 0, ofs * 2) + h16(c) + substr(seg, ofs * 2 + 4);
}
function tcp(sport, dport, flags) {
	return h16(sport) + h16(dport) + '00001000' + '00000000' + '50' + hex2(flags) + 'faf0' + '0000' + '0000';
}
function udp(sport, dport, payload) {
	payload ??= '00000000';
	return h16(sport) + h16(dport) + h16(8 + length(payload) / 2) + '0000' + payload;
}
function v4pkt(proto, src, dst, l4, extra) {
	let s = ip4(src), d = ip4(dst);
	if (proto == 6) l4 = l4fix(6, s, d, l4, 16, false);
	else if (proto == 17) l4 = l4fix(17, s, d, l4, 6, false);
	else if (proto == 1 || proto == 2) l4 = substr(l4, 0, 4) + h16(csum(substr(l4, 0, 4) + '0000' + substr(l4, 8))) + substr(l4, 8);
	let ttl = extra?.ttl ?? 64;
	let hdr = '4500' + h16(20 + length(l4) / 2) + '1234' + '4000' + hex2(ttl) + hex2(proto) + '0000' + s + d;
	hdr = substr(hdr, 0, 20) + h16(csum(hdr)) + substr(hdr, 24);
	return { ppp: '0021', ip: hdr + l4 };
}
function v6pkt(nh, src, dst, l4, hop) {
	let s = ip6(src), d = ip6(dst);
	if (nh == 6) l4 = l4fix(6, s, d, l4, 16, true);
	else if (nh == 17) l4 = l4fix(17, s, d, l4, 6, true);
	else if (nh == 58) l4 = l4fix(58, s, d, l4, 2, true);
	let hdr = '60000000' + h16(length(l4) / 2) + hex2(nh) + hex2(hop ?? 64) + s + d;
	return { ppp: '0057', ip: hdr + l4 };
}
function frame(p) {
	let pl = p.ppp + p.ip;
	return mac(ME) + mac(BNG) + '8100' + h16(NETVID) + '8864' + '1100' + h16(SID) + h16(length(pl) / 2) + pl;
}
function inject(p, n) {
	let f = frame(p);
	for (let i = 0; i < (n ?? 1); i++) {
		let w = fs.open(D, 'w');
		if (!w) return false;
		let ok = w.write(`${GEM} ${f}\n`);
		w.close();
		if (ok == null) return false;
	}
	return true;
}

/* counters of every fw4 rule with a comment, plus the test table */
function counters() {
	let out = {};
	let j = json(fs.popen('nft -j list table inet fw4', 'r').read('all'));
	for (let o in j.nftables) {
		let r = o.rule; if (!r) continue;
		for (let e in r.expr) if (e.counter) {
			let k = `${r.chain}:${r.comment ?? r.handle}`;
			out[k] = (out[k] ?? 0) + e.counter.packets;
		}
	}
	let t = json(fs.popen('nft -j list table inet fwtest 2>/dev/null', 'r').read('all') || '{"nftables":[]}');
	for (let o in t.nftables) {
		let r = o.rule; if (!r) continue;
		for (let e in r.expr) if (e.counter) out[`T:${r.comment}`] = e.counter.packets;
	}
	return out;
}
function delta(a, b) { let d = {}; for (let k, v in b) if (v - (a[k] ?? 0)) d[k] = v - (a[k] ?? 0); return d; }

let results = [];
function test(name, pkt, expect, n) {
	let a = counters();
	let ok = inject(pkt, n);
	system('sleep 1');
	let d = delta(a, counters());
	let pass = ok;
	let miss = [];
	for (let k in expect.hit ?? []) if (!(d[k] > 0)) { pass = false; push(miss, `no hit: ${k}`); }
	for (let k in expect.none ?? []) if (d[k] > 0) { pass = false; push(miss, `unexpected: ${k}`); }
	let ks = filter(keys(d), (k) => !match(k, /^(mangle_|raw_|srcnat|output$|output_wan|T:out-any)/));
	push(results, { name, pass, ok, miss, seen: map(ks, (k) => `${k}+${d[k]}`) });
	printf('%-4s %-58s %s\n', pass ? 'PASS' : 'FAIL', name, pass ? join(', ', map(ks, (k) => `${k}+${d[k]}`)) : join('; ', miss) + ' | seen ' + join(', ', map(ks, (k) => `${k}+${d[k]}`)));
}

const ME4 = ctx.ip4, ME6 = ctx.ip6, LAN4 = ctx.lan4 ?? '192.168.1.100';
const IW = 'input_wan:!fw4: ', FW = 'forward_wan:!fw4: ', RJ = 'reject_from_wan:!fw4: reject wan IPv4/IPv6 traffic';

if (getenv('ONLY') != 'fwd6') {
/* ---------------- IPv4 to the router ---------------- */
test('v4 ICMP echo-request -> router (Allow-Ping, reply sent)', v4pkt(1, SRC4, ME4, '0800000012340001' + 'abcdabcdabcdabcd'),
	{ hit: [ IW + 'Allow-Ping', 'T:reply4-icmp' ], none: [ RJ ] });
test('v4 UDP 68 -> router (Allow-DHCP-Renew)', v4pkt(17, SRC4, ME4, udp(67, 68)), { hit: [ IW + 'Allow-DHCP-Renew' ], none: [ RJ ] });
test('v4 IGMP -> router (Allow-IGMP)', v4pkt(2, SRC4, ME4, '1164000000000000', { ttl: 1 }), { hit: [ IW + 'Allow-IGMP' ], none: [ RJ ] });
for (let p in [ 22, 80, 443, 2222 ])
	test(`v4 TCP SYN :${p} -> router (rejected, RST sent)`, v4pkt(6, SRC4, ME4, tcp(40000 + p, p, 0x02)),
		{ hit: [ RJ, 'T:reply4-rst' ], none: [ IW + 'Allow-Ping' ] });
test('v4 TCP SYN :53 -> router (rejected)', v4pkt(6, SRC4, ME4, tcp(40053, 53, 0x02)), { hit: [ RJ ] });
test('v4 UDP :53 -> router (rejected, ICMP unreachable)', v4pkt(17, SRC4, ME4, udp(40053, 53)), { hit: [ RJ, 'T:reply4-unreach' ] });
test('v4 UDP :5060 -> router (rejected)', v4pkt(17, SRC4, ME4, udp(5060, 5060)), { hit: [ RJ ] });
test('v4 UDP :5353 -> router (rejected)', v4pkt(17, SRC4, ME4, udp(5353, 5353)), { hit: [ RJ ] });
test('v4 UDP :1900 (UPnP) -> router (rejected)', v4pkt(17, SRC4, ME4, udp(1900, 1900)), { hit: [ RJ ] });
test('v4 TCP ACK (no flow) :443 -> router (rejected)', v4pkt(6, SRC4, ME4, tcp(40443, 443, 0x10)), { hit: [ RJ ] });

/* ---------------- IPv4 forwarded (to the LAN) ---------------- */
test('v4 TCP SYN -> LAN host :22 (no DNAT: not forwarded)', v4pkt(6, SRC4, LAN4, tcp(41022, 22, 0x02)),
	{ none: [ 'forward_lan:!fw4: accept_to_wan', 'T:fwd4-lan' ] });
test('v4 ESP -> LAN (Allow-IPSec-ESP rule present)', v4pkt(50, SRC4, LAN4, '0000000100000001' + '0000000000000000'), { none: [ 'T:fwd4-lan-any-accepted' ] });

/* ---------------- IPv6 to the router ---------------- */
test('v6 ICMPv6 echo-request -> router (Allow-ICMPv6-Input, reply)', v6pkt(58, SRC6, ME6, '8000000012340001abcdabcd'),
	{ hit: [ IW + 'Allow-ICMPv6-Input', 'T:reply6-icmp' ], none: [ RJ ] });
for (let p in [ 22, 80, 443, 2222 ])
	test(`v6 TCP SYN :${p} -> router (rejected, RST sent)`, v6pkt(6, SRC6, ME6, tcp(42000 + p, p, 0x02)), { hit: [ RJ, 'T:reply6-rst' ] });
test('v6 UDP :53 -> router (rejected, ICMPv6 unreachable)', v6pkt(17, SRC6, ME6, udp(42053, 53)), { hit: [ RJ, 'T:reply6-unreach' ] });
test('v6 UDP :546 from global -> router (Allow-DHCPv6 needs fe80 dst: rejected)', v6pkt(17, SRC6, ME6, udp(547, 546)),
	{ hit: [ RJ ], none: [ IW + 'Allow-DHCPv6' ] });
test('v6 UDP :546 link-local -> fe80 (Allow-DHCPv6)', v6pkt(17, LL6, ctx.ll6, udp(547, 546)), { hit: [ IW + 'Allow-DHCPv6' ], none: [ RJ ] });
test('v6 MLD query from fe80 (Allow-MLD)', v6pkt(58, LL6, 'ff02::1', '82000000' + '00000000' + '00000000000000000000000000000000', 1),
	{ hit: [ IW + 'Allow-MLD' ], none: [ RJ ] });
test('v6 MLD query from global src (not Allow-MLD)', v6pkt(58, SRC6, 'ff02::1', '82000000' + '00000000' + '00000000000000000000000000000000', 1),
	{ none: [ IW + 'Allow-MLD' ] });
test('v6 Router Advert from fe80 (Allow-ICMPv6-Input)', v6pkt(58, LL6, 'ff02::1', '86000000' + '40000708' + '00000000' + '00000000', 255),
	{ hit: [ IW + 'Allow-ICMPv6-Input' ], none: [ RJ ] });
test('v6 Neighbor Solicit (Allow-ICMPv6-Input)', v6pkt(58, LL6, ctx.ll6, '87000000' + '00000000' + ip6(ctx.ll6), 255),
	{ hit: [ IW + 'Allow-ICMPv6-Input' ], none: [ RJ ] });
test('v6 ICMPv6 node-info (type 139, not allowed: rejected)', v6pkt(58, SRC6, ME6, '8b000000' + '0000000000000000'), { hit: [ RJ ] });

}
/* ---------------- IPv6 forwarded (prefix behind the router) ---------------- */
test('v6 ICMPv6 echo -> other address in the delegated /64 (Allow-ICMPv6-Forward)', v6pkt(58, SRC6, ctx.p6other, '8000000056780001abcdabcd'),
	{ hit: [ FW + 'Allow-ICMPv6-Forward' ] });
test('v6 TCP SYN -> other address in the /64 (forward: dropped)', v6pkt(6, SRC6, ctx.p6other, tcp(43022, 22, 0x02)),
	{ hit: [ 'T:fwd6-in' ], none: [ FW + 'Allow-ICMPv6-Forward', 'T:fwd6-out-lan' ] });
test('v6 UDP 443 -> /64 (no rule: forward rejected)', v6pkt(17, SRC6, ctx.p6other, udp(43443, 443)),
	{ hit: [ 'T:fwd6-in' ], none: [ 'T:fwd6-out-lan', FW + 'Allow-ISAKMP' ] });
test('v6 UDP 500 -> /64 (Allow-ISAKMP rule matches)', v6pkt(17, SRC6, ctx.p6other, udp(500, 500)), { hit: [ FW + 'Allow-ISAKMP' ] });

if (getenv('ONLY') != 'fwd6') {
/* ---------------- SYN flood limit ---------------- */
test('v4 50 SYNs to :443 (syn_flood limit 25/s burst 50: some dropped)', v4pkt(6, SRC4, ME4, tcp(44443, 443, 0x02)),
	{ hit: [ 'T:syn-in', RJ ] }, 80);

}
let pass = length(filter(results, (r) => r.pass));
printf('\n%d / %d passed\n', pass, length(results));
fs.writefile('/tmp/fwtest-results.json', sprintf('%J', results));
