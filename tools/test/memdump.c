// SPDX-License-Identifier: GPL-2.0
/*
 * memdump: write a physical memory range to stdout via mmap(/dev/mem).
 * Read-only. Used on the stock firmware to recover OpenWrt crash logs
 * (ramoops) from RAM that stock's /dev/mem read() refuses (above System RAM).
 *
 *   memdump <phys-addr> <length>
 */
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/mman.h>
#include <unistd.h>

int main(int argc, char **argv)
{
	unsigned long addr, len, pg, off;
	unsigned char *m;
	int fd;

	if (argc != 3) {
		fprintf(stderr, "usage: %s <phys-addr> <length>\n", argv[0]);
		return 2;
	}
	addr = strtoul(argv[1], NULL, 0);
	len = strtoul(argv[2], NULL, 0);
	pg = (unsigned long)sysconf(_SC_PAGESIZE);
	off = addr & (pg - 1);

	fd = open("/dev/mem", O_RDONLY | O_SYNC);
	if (fd < 0) {
		perror("/dev/mem");
		return 1;
	}
	m = mmap(NULL, len + off, PROT_READ, MAP_SHARED, fd, addr - off);
	if (m == MAP_FAILED) {
		perror("mmap");
		return 1;
	}
	if (fwrite(m + off, 1, len, stdout) != len) {
		perror("write");
		return 1;
	}
	return 0;
}
