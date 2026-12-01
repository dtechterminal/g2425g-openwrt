/* AMR-NB encode+decode CPU benchmark: N 20 ms frames of synthetic speech-like PCM. */
#include <stdio.h>
#include <stdlib.h>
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
	short pcm[160], out[160];
	unsigned char bits[64];
	unsigned int seed = 1, sum = 0;
	void *enc = Encoder_Interface_init(0);
	void *dec = Decoder_Interface_init();
	double te = 0, td = 0, t0;

	for (int f = 0; f < frames; f++) {
		for (int i = 0; i < 160; i++) {
			int n = f * 160 + i;
			seed = seed * 1103515245 + 12345;
			pcm[i] = (short)(6000 * sin(n * 0.0393) + 3000 * sin(n * 0.171) +
					 ((int)(seed >> 16) % 2000) - 1000);
		}
		t0 = cpu();
		int len = Encoder_Interface_Encode(enc, MR122, pcm, bits, 0);
		te += cpu() - t0;
		t0 = cpu();
		Decoder_Interface_Decode(dec, bits, out, 0);
		td += cpu() - t0;
		for (int i = 0; i < len; i++)
			sum = sum * 31 + bits[i];
		for (int i = 0; i < 160; i++)
			sum = sum * 31 + (unsigned short)out[i];
	}
	printf("frames=%d enc=%.3f s (%.1f us/frame) dec=%.3f s (%.1f us/frame) checksum=%08x\n",
	       frames, te, te * 1e6 / frames, td, td * 1e6 / frames, sum);
	Encoder_Interface_exit(enc);
	Decoder_Interface_exit(dec);
	return 0;
}
