/* SPDX-License-Identifier: GPL-2.0-or-later
 * Time synchronous PCI configuration reads on the G-2425G's Wi-Fi endpoints.
 * The endpoint's configuration space supplies the ID for each read.
 */
#define _POSIX_C_SOURCE 200809L
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <time.h>
#include <unistd.h>

static uint64_t now_ns(void)
{
	struct timespec t;

	if (clock_gettime(CLOCK_MONOTONIC, &t)) {
		perror("clock_gettime");
		exit(1);
	}
	return (uint64_t)t.tv_sec * 1000000000 + t.tv_nsec;
}

static int measure(const char *path, unsigned device)
{
	int fd = open(path, O_RDONLY);
	if (fd < 0) {
		perror(path);
		return 1;
	}
	for (unsigned batch = 1; batch <= 8; batch *= 8) {
		uint64_t times[32];
		for (int sample = -3; sample < 32; sample++) {
			uint64_t start = now_ns();
			for (unsigned i = 0; i < batch; i++) {
				unsigned char id[4];
				ssize_t n = pread(fd, id, sizeof(id), 0);
				if (n != sizeof(id) || id[0] != 0xc3 || id[1] != 0x14 ||
				    id[2] != (device & 255) || id[3] != device >> 8) {
					fprintf(stderr, "%s: PCI ID read failed\n", path);
					close(fd);
					return 1;
				}
			}
			uint64_t elapsed = now_ns() - start;
			if (sample >= 0)
				times[sample] = elapsed;
		}
		for (unsigned i = 0; i < 32; i++)
			printf("%04x %u %.2f\n", device, batch, times[i] / 1000.0);
	}
	close(fd);
	return 0;
}

int main(void)
{
	return measure("/sys/bus/pci/devices/0000:01:00.0/config", 0x7603) ||
	       measure("/sys/bus/pci/devices/0001:01:00.0/config", 0x7663);
}
