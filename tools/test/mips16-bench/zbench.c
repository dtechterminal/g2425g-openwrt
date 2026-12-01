/* zlib CPU benchmark: compress2() at <level> and uncompress() of <file>, <iters> times.
 * The same binary runs against both libz builds (LD_LIBRARY_PATH picks the library).
 * Timing is CLOCK_PROCESS_CPUTIME_ID around the zlib calls only. Prints the zlib
 * version string, the compressed size, a CRC of the compressed stream (must match
 * between builds) and whether every round trip gave back the input. */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <zlib.h>

static double cpu(void)
{
	struct timespec t;
	clock_gettime(CLOCK_PROCESS_CPUTIME_ID, &t);
	return t.tv_sec + t.tv_nsec / 1e9;
}

int main(int argc, char **argv)
{
	if (argc < 4) {
		fprintf(stderr, "usage: zbench <file> <iters> <level>\n");
		return 2;
	}
	int iters = atoi(argv[2]), level = atoi(argv[3]), ok = 1;
	FILE *f = fopen(argv[1], "rb");
	if (!f) { perror(argv[1]); return 1; }
	fseek(f, 0, SEEK_END);
	long n = ftell(f);
	rewind(f);
	unsigned char *in = malloc(n), *back = malloc(n);
	uLongf cap = compressBound(n), clen = 0;
	unsigned char *z = malloc(cap);
	if (!in || !back || !z || fread(in, 1, n, f) != (size_t)n) { fprintf(stderr, "read\n"); return 1; }
	fclose(f);

	double tc = 0, td = 0, t0;
	for (int i = 0; i < iters; i++) {
		clen = cap;
		t0 = cpu();
		if (compress2(z, &clen, in, n, level) != Z_OK) { fprintf(stderr, "compress2\n"); return 1; }
		tc += cpu() - t0;
		uLongf blen = n;
		t0 = cpu();
		if (uncompress(back, &blen, z, clen) != Z_OK || blen != (uLongf)n) { fprintf(stderr, "uncompress\n"); return 1; }
		td += cpu() - t0;
		if (memcmp(in, back, n))
			ok = 0;
	}
	double mb = (double)n * iters / 1e6;
	printf("zlib=%s in=%ld out=%lu level=%d iters=%d comp=%.3f s (%.2f MB/s) decomp=%.3f s (%.2f MB/s) zcrc=%08lx roundtrip=%s\n",
	       zlibVersion(), n, (unsigned long)clen, level, iters, tc, mb / tc, td, mb / td,
	       crc32(0, z, clen), ok ? "ok" : "BAD");
	return 0;
}
