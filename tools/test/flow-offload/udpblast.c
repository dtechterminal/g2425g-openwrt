/* udpblast DST PORT SRCPORT PPS SECONDS LEN: paced UDP sender on the PC, prints packets sent.
 * Used by hp.sh (hw-accel.md §8.3 / §14). */
#include <arpa/inet.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>
static double now(void){struct timespec t; clock_gettime(CLOCK_MONOTONIC,&t); return t.tv_sec+t.tv_nsec/1e9;}
int main(int c, char **v) {
	if (c < 7) { fprintf(stderr, "usage\n"); return 1; }
	int s = socket(AF_INET, SOCK_DGRAM, 0), one = 1;
	struct sockaddr_in a = {0}, l = {0};
	a.sin_family = AF_INET; a.sin_port = htons(atoi(v[2])); inet_pton(AF_INET, v[1], &a.sin_addr);
	l.sin_family = AF_INET; l.sin_port = htons(atoi(v[3]));
	setsockopt(s, SOL_SOCKET, SO_REUSEADDR, &one, sizeof one);
	if (bind(s, (void *)&l, sizeof l) || connect(s, (void *)&a, sizeof a)) { perror("sock"); return 1; }
	double pps = atof(v[4]), secs = atof(v[5]); int len = atoi(v[6]);
	char buf[2000]; memset(buf, 0x5a, sizeof buf);
	long sent = 0, fail = 0; double t0 = now(), t;
	while ((t = now() - t0) < secs) {
		long due = (long)(t * pps);
		while (sent < due) {
			if (send(s, buf, len, 0) < 0) fail++;
			sent++;
			if (!(sent & 255) && now() - t0 >= secs) break;	/* blocking sends (PAUSE) must not overrun */
		}
	}
	printf("sent %ld fail %ld in %.2f s (%.0f pps)\n", sent, fail, t, sent / t);
	return 0;
}
