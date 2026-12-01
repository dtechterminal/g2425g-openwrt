/* dnsq <port> <n> <names...>: n rounds of A queries for each name to 127.0.0.1:<port>,
 * one at a time (send, wait up to 2 s for the reply with the same id). Prints the
 * number of answers with rcode 0 and an answer RR, NXDOMAIN, and timeouts. */
#include <arpa/inet.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <unistd.h>

static int qname(unsigned char *p, const char *n)
{
	int o = 0;
	while (*n) {
		const char *d = strchr(n, '.');
		int l = d ? d - n : (int)strlen(n);
		p[o++] = l; memcpy(p + o, n, l); o += l;
		n += l; if (*n) n++;
	}
	p[o++] = 0;
	return o;
}

int main(int argc, char **argv)
{
	int port = atoi(argv[1]), n = atoi(argv[2]), i, j, ok = 0, nx = 0, to = 0;
	int s = socket(AF_INET, SOCK_DGRAM, 0);
	struct sockaddr_in a = { .sin_family = AF_INET, .sin_port = htons(port) };
	struct timeval tv = { 2, 0 };
	unsigned short id = 1;
	inet_pton(AF_INET, "127.0.0.1", &a.sin_addr);
	setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
	connect(s, (void *)&a, sizeof(a));
	for (i = 0; i < n; i++)
		for (j = 3; j < argc; j++) {
			unsigned char q[512] = { 0 }, r[1500];
			int l;
			id++;
			q[0] = id >> 8; q[1] = id; q[2] = 0x01; q[5] = 1;
			l = 12 + qname(q + 12, argv[j]);
			q[l + 1] = 1; q[l + 3] = 1; l += 4;
			send(s, q, l, 0);
			for (;;) {
				int k = recv(s, r, sizeof(r), 0);
				if (k < 0) { to++; break; }
				if (k < 12 || r[0] != (id >> 8 & 0xff) || r[1] != (id & 0xff)) continue;
				if ((r[3] & 15) == 0 && (r[6] | r[7])) ok++;
				else if ((r[3] & 15) == 3) nx++;
				break;
			}
		}
	printf("queries=%d ok=%d nxdomain=%d timeout=%d\n", n * (argc - 3), ok, nx, to);
	return 0;
}
