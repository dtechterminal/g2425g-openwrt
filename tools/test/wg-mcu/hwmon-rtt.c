/* SPDX-License-Identifier: GPL-2.0-or-later
 * Time successive read-only MT7663 hwmon temperature requests on Linux.
 */
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <time.h>
#include <unistd.h>

static double micros(void)
{
	struct timespec t;
	if (clock_gettime(CLOCK_MONOTONIC, &t) < 0) {
		perror("clock_gettime");
		exit(1);
	}
	return t.tv_sec * 1e6 + t.tv_nsec / 1e3;
}

int main(int argc, char **argv)
{
	if (argc != 2) {
		fprintf(stderr, "usage: %s path/to/temp1_input\n", argv[0]);
		return 1;
	}
	for (int i = 0; i < 35; i++) {
		char value[32];
		double start = micros();
		int fd = open(argv[1], O_RDONLY);
		if (fd < 0) {
			perror("open");
			return 1;
		}
		ssize_t n = read(fd, value, sizeof(value) - 1);
		if (n < 0) {
			perror("read");
			close(fd);
			return 1;
		}
		close(fd);
		double elapsed = micros() - start;
		value[n] = 0;
		char *end;
		(void)strtol(value, &end, 10);
		if (end == value || (*end != '\n' && *end != 0)) {
			fprintf(stderr, "missing sensor reply\n");
			return 1;
		}
		if (i >= 3)
			printf("%.2f\n", elapsed);
	}
	return 0;
}
