/* pjsip CPU benchmark: parse + print a SIP INVITE with an SDP body, then parse +
 * print the SDP, N times. Links libpjsip, libpjmedia (SDP), libpjlib-util and libpj;
 * the same binary runs against both builds (LD_LIBRARY_PATH picks the libraries).
 * No endpoint, no sockets, no transport: only the parser/printer code that Asterisk's
 * res_pjsip runs for every SIP message. CLOCK_PROCESS_CPUTIME_ID around the loop. */
#include <pjlib.h>
#include <pjlib-util.h>
#include <pjsip.h>
#include <pjmedia/sdp.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

static const char sdp[] =
	"v=0\r\n"
	"o=- 3912345678 3912345679 IN IP4 10.0.0.2\r\n"
	"s=Asterisk\r\n"
	"c=IN IP4 10.0.0.2\r\n"
	"t=0 0\r\n"
	"m=audio 16384 RTP/AVP 96 8 0 101\r\n"
	"a=rtpmap:96 AMR/8000\r\n"
	"a=fmtp:96 octet-align=1;mode-change-capability=2\r\n"
	"a=rtpmap:8 PCMA/8000\r\n"
	"a=rtpmap:0 PCMU/8000\r\n"
	"a=rtpmap:101 telephone-event/8000\r\n"
	"a=fmtp:101 0-16\r\n"
	"a=ptime:20\r\n"
	"a=maxptime:240\r\n"
	"a=sendrecv\r\n";

static const char hdr[] =
	"INVITE sip:+15551234567@ims.example.net;user=phone SIP/2.0\r\n"
	"Via: SIP/2.0/UDP 10.0.0.2:5060;rport;branch=z9hG4bKPj1a2b3c4d5e6f7a8b9c0d\r\n"
	"Via: SIP/2.0/UDP 10.0.0.9:5070;branch=z9hG4bK776asdhds;received=10.0.0.9\r\n"
	"Max-Forwards: 70\r\n"
	"From: \"Line 1\" <sip:+15557654321@ims.example.net>;tag=8c7b6a5d-4e3f-2a1b\r\n"
	"To: <sip:+15551234567@ims.example.net;user=phone>\r\n"
	"Contact: <sip:+15557654321@10.0.0.2:5060;transport=udp>;+g.3gpp.icsi-ref=\"urn%3Aurn-7%3A3gpp-service.ims.icsi.mmtel\"\r\n"
	"Call-ID: 4f8e2c1a-9b7d-4e3f-a2c1-0d9e8f7a6b5c\r\n"
	"CSeq: 31415 INVITE\r\n"
	"Route: <sip:pcscf.ims.example.net:5060;lr>\r\n"
	"P-Preferred-Identity: <sip:+15557654321@ims.example.net>\r\n"
	"P-Access-Network-Info: IEEE-802.3\r\n"
	"Allow: OPTIONS, REGISTER, SUBSCRIBE, NOTIFY, PUBLISH, INVITE, ACK, BYE, CANCEL, UPDATE, PRACK, MESSAGE, REFER\r\n"
	"Supported: 100rel, timer, replaces, norefersub\r\n"
	"Session-Expires: 1800\r\n"
	"Min-SE: 90\r\n"
	"User-Agent: Asterisk PBX 23\r\n"
	"Accept: application/sdp\r\n"
	"Content-Type: application/sdp\r\n";

static double cpu(void)
{
	struct timespec t;
	clock_gettime(CLOCK_PROCESS_CPUTIME_ID, &t);
	return t.tv_sec + t.tv_nsec / 1e9;
}

int main(int argc, char **argv)
{
	int n = argc > 1 ? atoi(argv[1]) : 2000, i;
	pj_caching_pool cp;
	char msg[4096], out[4096];
	unsigned long sum = 0;
	int len, bad = 0;

	pj_log_set_level(0);
	if (pj_init() != PJ_SUCCESS || pjlib_util_init() != PJ_SUCCESS) return 1;
	pj_caching_pool_init(&cp, NULL, 0);
	/* the parser needs the endpoint-less init of its header tables */
	{
		pjsip_endpoint *ep;
		if (pjsip_endpt_create(&cp.factory, "bench", &ep) != PJ_SUCCESS) return 1;
	}
	len = snprintf(msg, sizeof(msg), "%sContent-Length: %d\r\n\r\n%s", hdr, (int)strlen(sdp), sdp);

	double t0 = cpu();
	for (i = 0; i < n; i++) {
		pj_pool_t *pool = pj_pool_create(&cp.factory, "m", 4000, 4000, NULL);
		char buf[4096];
		memcpy(buf, msg, len + 1);
		pjsip_msg *m = pjsip_parse_msg(pool, buf, len, NULL);
		if (!m || !m->body) { bad++; pj_pool_release(pool); continue; }
		pj_ssize_t o = pjsip_msg_print(m, out, sizeof(out));
		pjmedia_sdp_session *s;
		char sb[2048];
		memcpy(sb, m->body->data, m->body->len);
		if (pjmedia_sdp_parse(pool, sb, m->body->len, &s) != PJ_SUCCESS) { bad++; pj_pool_release(pool); continue; }
		int so = pjmedia_sdp_print(s, sb, sizeof(sb));
		sum += o + so + s->media[0]->desc.fmt_count;
		pj_pool_release(pool);
	}
	double t1 = cpu();
	printf("n=%d bad=%d sum=%lu cpu_s=%.3f us_per_msg=%.1f\n", n, bad, sum, t1 - t0, (t1 - t0) * 1e6 / n);
	return 0;
}
