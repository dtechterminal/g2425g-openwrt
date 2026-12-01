/* dnsstub <port>: a minimal upstream DNS server on 127.0.0.1:<port>. Answers every A
 * query with one A record 10.<a>.<b>.<c> derived from the name (TTL 0, so the dnsmasq
 * under test forwards every query instead of serving its cache) and every other type
 * with an empty NOERROR. No external traffic. */
#include <arpa/inet.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <unistd.h>

int main(int argc, char **argv)
{
	int s = socket(AF_INET, SOCK_DGRAM, 0);
	struct sockaddr_in a = { .sin_family = AF_INET, .sin_port = htons(atoi(argv[1])) };
	inet_pton(AF_INET, "127.0.0.1", &a.sin_addr);
	if (bind(s, (void *)&a, sizeof(a))) { perror("bind"); return 1; }
	for (;;) {
		unsigned char b[1500];
		struct sockaddr_in f;
		socklen_t fl = sizeof(f);
		int k = recvfrom(s, b, 512, 0, (void *)&f, &fl), o = 12, h = 0;
		if (k < 17) continue;
		while (o < k && b[o]) { for (int i = 1; i <= b[o]; i++) h = h * 31 + b[o + i]; o += b[o] + 1; }
		o++;
		if (o + 4 > k) continue;
		int qtype = b[o] << 8 | b[o + 1];
		o += 4;
		b[2] = 0x81; b[3] = 0x80; b[6] = 0; b[7] = 0; b[8] = b[9] = b[10] = b[11] = 0;
		if (qtype == 1) {
			unsigned char rr[] = { 0xc0, 12, 0, 1, 0, 1, 0, 0, 0, 0, 0, 4, 10, h >> 16, h >> 8, h };
			memcpy(b + o, rr, sizeof(rr)); o += sizeof(rr); b[7] = 1;
		}
		sendto(s, b, o, 0, (void *)&f, fl);
	}
}
