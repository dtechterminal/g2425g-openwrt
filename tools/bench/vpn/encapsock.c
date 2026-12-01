// SPDX-License-Identifier: GPL-2.0
/*
 * encapsock <port>: hold a UDP socket with UDP_ENCAP_ESPINUDP so the
 * kernel decapsulates ESP-in-UDP (RFC 3948) arriving on <port>. Static
 * xfrm SAs with "encap espinudp" need one on the receiving side; an IKE
 * daemon would normally own it. Runs until killed.
 */
#include <netinet/in.h>
#include <netinet/udp.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/socket.h>
#include <unistd.h>

#ifndef UDP_ENCAP
#define UDP_ENCAP 100
#endif
#ifndef UDP_ENCAP_ESPINUDP
#define UDP_ENCAP_ESPINUDP 2
#endif

int main(int argc, char **argv)
{
	struct sockaddr_in sa = { .sin_family = AF_INET };
	int fd, type = UDP_ENCAP_ESPINUDP;

	if (argc != 2)
		return fprintf(stderr, "usage: %s <port>\n", argv[0]), 2;
	sa.sin_port = htons(atoi(argv[1]));
	fd = socket(AF_INET, SOCK_DGRAM, 0);
	if (fd < 0 || bind(fd, (struct sockaddr *)&sa, sizeof(sa)) ||
	    setsockopt(fd, IPPROTO_UDP, UDP_ENCAP, &type, sizeof(type)))
		return perror("encapsock"), 1;
	for (;;)
		pause();
}
