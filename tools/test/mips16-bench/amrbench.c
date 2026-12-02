/* AMR-NB encode+decode CPU benchmark: N 20 ms frames of synthetic speech-like PCM. */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <math.h>
#include <time.h>
#include <interf_enc.h>
#include <interf_dec.h>

static double cpu(void)
{
	struct timespec t;
	clock_gettime(CLOCK_PROCESS_CPUTIME_ID, &t);
	return t.tv_sec + t.tv_nsec / 1e9;
}

int main(int argc, char **argv)
{
	int frames = argc > 1 ? atoi(argv[1]) : 3000;	/* 3000 = 60 s of audio */
	int mode = argc > 2 ? atoi(argv[2]) : MR122;
	FILE *input = argc > 3 && strcmp(argv[3], "-") ? fopen(argv[3], "rb") : NULL;
	FILE *output = argc > 4 ? fopen(argv[4], "wb") : NULL;
	short pcm[160], out[160];
	unsigned char bits[64];
	unsigned int seed = 1, sum = 0;
	void *enc = Encoder_Interface_init(0);
	void *dec = Decoder_Interface_init();
	double te = 0, td = 0, t0;

	if (frames <= 0 || mode < MR475 || mode > MR122 || !enc || !dec ||
	    (argc > 3 && strcmp(argv[3], "-") && !input) || (argc > 4 && !output))
		return 2;

	for (int f = 0; f < frames; f++) {
		if (input && fread(pcm, sizeof(*pcm), 160, input) != 160)
			return 1;

		for (int i = 0; !input && i < 160; i++) {
			int n = f * 160 + i;
			seed = seed * 1103515245 + 12345;
			pcm[i] = (short)(6000 * sin(n * 0.0393) + 3000 * sin(n * 0.171) +
					 ((int)(seed >> 16) % 2000) - 1000);
		}
		t0 = cpu();
		int len = Encoder_Interface_Encode(enc, mode, pcm, bits, 0);
		te += cpu() - t0;
		if (len <= 0 || len > sizeof(bits))
			return 1;
		t0 = cpu();
		Decoder_Interface_Decode(dec, bits, out, 0);
		td += cpu() - t0;
		if (output && (fwrite(bits, 1, len, output) != (size_t)len ||
			       fwrite(out, sizeof(*out), 160, output) != 160))
			return 1;
		for (int i = 0; i < len; i++)
			sum = sum * 31 + bits[i];
		for (int i = 0; i < 160; i++)
			sum = sum * 31 + (unsigned short)out[i];
	}
	printf("frames=%d enc=%.3f s (%.1f us/frame) dec=%.3f s (%.1f us/frame) checksum=%08x\n",
	       frames, te, te * 1e6 / frames, td, td * 1e6 / frames, sum);
	Encoder_Interface_exit(enc);
	Decoder_Interface_exit(dec);
	if (input)
		fclose(input);
	if (output && fclose(output))
		return 1;
	return 0;
}
