/*
 * libevs-fx checks, against the 3GPP command-line programs (EVS_cod and
 * EVS_dec built from the same source with -MIME -NO_DELAY_CMP):
 *
 *   evs_test enc RATE BAND in.raw out.mime    16 kHz PCM -> MIME storage file
 *   evs_test dec in.mime out.raw [hf]         MIME file -> 16 kHz PCM, each frame
 *                                             sent as one RTP payload (compact,
 *                                             or header-full with "hf")
 *   evs_test fuzz N                           N random payloads: no crash
 *   evs_test stack in.raw                     encode + decode + concealment in a
 *                                             thread with Asterisk's 240 KB stack;
 *                                             prints the deepest use
 *   evs_test par N RATE in.raw ref.mime ref.raw
 *                                             N threads encode and decode at once;
 *                                             each must match the references
 *
 * SPDX-License-Identifier: GPL-2.0-only
 */
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "evs.h"

#define FS 16000
#define SAMPLES (FS / 50)
#define MAGIC "#!EVS_MC1.0\n"

static const int primary_rates[] = { 2800, 7200, 8000, 9600, 13200, 16400, 24400, 32000,
	48000, 64000, 96000, 128000, 2400 };

static int rate_index(int bits)
{
	for (unsigned i = 0; i < sizeof(primary_rates) / sizeof(primary_rates[0]); i++)
		if (primary_rates[i] == bits * 50)
			return i;
	return -1;
}

static int die(const char *msg)
{
	fprintf(stderr, "evs_test: %s\n", msg);
	return 1;
}

static int encode(int rate, int band, const char *in, const char *out)
{
	FILE *fi = fopen(in, "rb"), *fo = fopen(out, "wb");
	struct evs_encoder *e = evs_encoder_new(FS, rate, band);
	short pcm[SAMPLES];
	unsigned char frame[EVS_MAX_FRAME_BYTES];
	static const unsigned char version[4] = { 0, 0, 0, 1 };
	size_t n;

	if (!fi || !fo || !e)
		return die("encoder setup");
	fwrite(MAGIC, 1, strlen(MAGIC), fo);
	fwrite(version, 1, 4, fo);
	while ((n = fread(pcm, sizeof(short), SAMPLES, fi)) > 0) {
		int bits, idx;

		if (n < SAMPLES)
			memset(pcm + n, 0, (SAMPLES - n) * sizeof(short));
		bits = evs_encode(e, pcm, frame);
		idx = rate_index(bits);
		if (idx < 0)
			return die("encoder gave a frame of unknown size");
		fputc(idx, fo);
		fwrite(frame, 1, (bits + 7) / 8, fo);
	}
	evs_encoder_free(e);
	fclose(fi);
	fclose(fo);
	return 0;
}

static int decode(const char *in, const char *out, int hf)
{
	FILE *fi = fopen(in, "rb"), *fo = fopen(out, "wb");
	struct evs_decoder *d = evs_decoder_new(FS);
	unsigned char hdr[16], payload[1 + EVS_MAX_FRAME_BYTES];
	short pcm[8 * SAMPLES];
	int toc;

	if (!fi || !fo || !d)
		return die("decoder setup");
	if (fread(hdr, 1, strlen(MAGIC) + 4, fi) != strlen(MAGIC) + 4 || memcmp(hdr, MAGIC, strlen(MAGIC)))
		return die("not an EVS MIME file");
	while ((toc = fgetc(fi)) != EOF) {
		int idx = toc & 0x0f, bytes = idx < 13 ? (primary_rates[idx] / 50 + 7) / 8 : 0;
		int off = hf ? 1 : 0, got;

		if (toc & 0x20)
			return die("AMR-WB IO frames are not part of this test");
		if (fread(payload + off, 1, bytes, fi) != (size_t)bytes)
			return die("short frame");
		if (hf)
			payload[0] = idx;
		got = evs_decode(d, payload, bytes + off, hf, pcm, 8);
		if (got != SAMPLES)
			return die("decoder did not return one frame");
		fwrite(pcm, sizeof(short), got, fo);
	}
	evs_decoder_free(d);
	fclose(fi);
	fclose(fo);
	return 0;
}

static int fuzz(int rounds)
{
	struct evs_decoder *d = evs_decoder_new(FS);
	struct evs_encoder *e = evs_encoder_new(FS, 13200, 1);
	unsigned char payload[400];
	short pcm[8 * SAMPLES];
	int i, ok = 0;

	if (!d || !e)
		return die("setup");
	srand(1);
	/* start the decoder with a real frame, so concealment has state */
	for (i = 0; i < SAMPLES; i++)
		pcm[i] = (short)((rand() & 0x3fff) - 0x2000);
	i = evs_encode(e, pcm, payload);
	if (evs_decode(d, payload, (i + 7) / 8, 0, pcm, 8) != SAMPLES)
		return die("first frame");
	for (i = 0; i < rounds; i++) {
		int len = 1 + rand() % 330, j, got;

		for (j = 0; j < len; j++)
			payload[j] = rand();
		got = evs_decode(d, payload, len, rand() & 1, pcm, 8);
		if (got > 8 * SAMPLES || (got >= 0 && got % SAMPLES))
			return die("impossible sample count");
		ok += got > 0;
		if (!(i % 7))
			evs_decode_lost(d, pcm);
	}
	printf("fuzz: %d payloads, %d decoded, no crash\n", rounds, ok);
	evs_decoder_free(d);
	evs_encoder_free(e);
	return 0;
}

struct stack_job {
	const char *in;
	int rc;
};

static void *stack_run(void *arg)
{
	struct stack_job *job = arg;
	struct evs_encoder *e = evs_encoder_new(FS, 24400, 1);
	struct evs_decoder *d = evs_decoder_new(FS);
	FILE *fi = fopen(job->in, "rb");
	unsigned char frame[EVS_MAX_FRAME_BYTES];
	short pcm[SAMPLES], out[8 * SAMPLES];
	int n = 0;

	job->rc = 1;
	if (!e || !d || !fi)
		return NULL;
	while (fread(pcm, sizeof(short), SAMPLES, fi) == SAMPLES) {
		int bits = evs_encode(e, pcm, frame);

		if (++n % 10 == 0)
			evs_decode_lost(d, out);
		else if (evs_decode(d, frame, (bits + 7) / 8, 0, out, 8) != SAMPLES)
			return NULL;
	}
	fclose(fi);
	evs_encoder_free(e);
	evs_decoder_free(d);
	job->rc = 0;
	return NULL;
}

static int stack(const char *in)
{
	const size_t size = 240 * 1024;
	unsigned char *mem = malloc(size);
	struct stack_job job = { in, 1 };
	pthread_attr_t attr;
	pthread_t t;
	size_t untouched = 0;

	if (!mem)
		return die("no memory");
	memset(mem, 0xa5, size);
	pthread_attr_init(&attr);
	pthread_attr_setstack(&attr, mem, size);
	if (pthread_create(&t, &attr, stack_run, &job))
		return die("pthread_create");
	pthread_join(t, NULL);
	/* the stack grows down: count the untouched bytes from the bottom */
	while (untouched < size && mem[untouched] == 0xa5)
		untouched++;
	printf("stack: %zu of %zu bytes used\n", size - untouched, size);
	free(mem);
	return job.rc ? die("encode/decode in the thread failed") : 0;
}

struct par_job {
	int rate;
	const char *in;
	unsigned char *ref_bits, *ref_pcm;
	long ref_bits_len, ref_pcm_len;
	int rc;
};

static unsigned char *slurp(const char *path, long *len)
{
	FILE *f = fopen(path, "rb");
	unsigned char *buf;

	if (!f)
		return NULL;
	fseek(f, 0, SEEK_END);
	*len = ftell(f);
	rewind(f);
	buf = malloc(*len ? *len : 1);
	if (buf && fread(buf, 1, *len, f) != (size_t)*len) {
		free(buf);
		buf = NULL;
	}
	fclose(f);
	return buf;
}

/* encode the input and decode the reference bitstream, comparing as it goes */
static void *par_run(void *arg)
{
	struct par_job *job = arg;
	struct evs_encoder *e = evs_encoder_new(FS, job->rate, 1);
	struct evs_decoder *d = evs_decoder_new(FS);
	FILE *fi = fopen(job->in, "rb");
	unsigned char frame[EVS_MAX_FRAME_BYTES];
	short pcm[SAMPLES], out[8 * SAMPLES];
	long bpos = strlen(MAGIC) + 4, ppos = 0;
	size_t n;

	job->rc = 1;
	if (!e || !d || !fi)
		return NULL;
	while ((n = fread(pcm, sizeof(short), SAMPLES, fi)) > 0) {
		int bits, bytes, got;

		if (n < SAMPLES)
			memset(pcm + n, 0, (SAMPLES - n) * sizeof(short));
		bits = evs_encode(e, pcm, frame);
		bytes = (bits + 7) / 8;
		if (bpos + 1 + bytes > job->ref_bits_len || job->ref_bits[bpos] != rate_index(bits) ||
			memcmp(job->ref_bits + bpos + 1, frame, bytes))
			return NULL;
		got = evs_decode(d, job->ref_bits + bpos + 1, bytes, 0, out, 8);
		if (got != SAMPLES || ppos + got * 2 > job->ref_pcm_len ||
			memcmp(job->ref_pcm + ppos, out, got * 2))
			return NULL;
		bpos += 1 + bytes;
		ppos += got * 2;
	}
	fclose(fi);
	evs_encoder_free(e);
	evs_decoder_free(d);
	job->rc = bpos == job->ref_bits_len && ppos == job->ref_pcm_len ? 0 : 1;
	return NULL;
}

static int par(int threads, int rate, const char *in, const char *ref_bits, const char *ref_pcm)
{
	struct par_job jobs[16];
	pthread_t t[16];
	long bl, pl;
	unsigned char *b = slurp(ref_bits, &bl), *p = slurp(ref_pcm, &pl);
	int i, bad = 0;

	if (!b || !p || threads < 1 || threads > 16)
		return die("par setup");
	for (i = 0; i < threads; i++) {
		jobs[i] = (struct par_job) { rate, in, b, p, bl, pl, 1 };
		if (pthread_create(&t[i], NULL, par_run, &jobs[i]))
			return die("pthread_create");
	}
	for (i = 0; i < threads; i++) {
		pthread_join(t[i], NULL);
		bad += jobs[i].rc;
	}
	printf("par: %d threads at %d bit/s, %d differ from the reference\n", threads, rate, bad);
	return bad != 0;
}

int main(int argc, char **argv)
{
	if (argc == 6 && !strcmp(argv[1], "enc"))
		return encode(atoi(argv[2]), atoi(argv[3]), argv[4], argv[5]);
	if ((argc == 4 || argc == 5) && !strcmp(argv[1], "dec"))
		return decode(argv[2], argv[3], argc == 5);
	if (argc == 3 && !strcmp(argv[1], "fuzz"))
		return fuzz(atoi(argv[2]));
	if (argc == 3 && !strcmp(argv[1], "stack"))
		return stack(argv[2]);
	if (argc == 7 && !strcmp(argv[1], "par"))
		return par(atoi(argv[2]), atoi(argv[3]), argv[4], argv[5], argv[6]);
	fprintf(stderr, "usage: evs_test enc RATE BAND in.raw out.mime | dec in.mime out.raw [hf] | fuzz N | stack in.raw | par N RATE in.raw ref.mime ref.raw\n");
	return 2;
}
