/*
 * Frame-at-a-time wrapper around the 3GPP EVS fixed-point code (TS 26.452)
 * for RTP: encode 20 ms of PCM into one EVS primary frame, decode one RTP
 * payload (compact or header-full, TS 26.445 Annex A) into PCM, and
 * conceal lost frames. The per-frame steps mirror the reference encoder
 * main loop (lib_enc/encoder.c) and the VoIP receiver (lib_dec/EvsRXlib.c).
 *
 * Port of evs/shim.c from dtechterminal/jiofiber-sip-proxy (floating-point
 * code) to the fixed-point code.
 *
 * SPDX-License-Identifier: GPL-2.0-only (this wrapper)
 */
#include <pthread.h>
#include <stdlib.h>
#include <string.h>

#include "options.h"
#include "stl.h"
#include "prot_fx.h"
#include "stat_enc_fx.h"
#include "stat_dec_fx.h"
#include "evs_rtp_payload.h"

#define EVS_API __attribute__((visibility("default")))
#include "evs.h"

/* Frame counter the reference code expects from its main programs */
long frame = 0;

/*
 * The basic operators keep a global Overflow flag that the codec reads
 * back, so two streams must not run at the same time.
 */
static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;

struct evs_encoder {
	Encoder_State_fx st;
	Indice_fx indices[MAX_NUM_INDICES];
};

struct evs_decoder {
	Decoder_State_fx st;
	UWord16 bit_stream[MAX_BITS_PER_FRAME + 16];
	/* AMR-WB IO frames in the compact format are unpacked into here */
	unsigned char frame_buf[(MAX_BITS_PER_FRAME + 7) / 8 + 8];
	int started;
};

static int valid_fs(int fs)
{
	return fs == 8000 || fs == 16000 || fs == 32000 || fs == 48000;
}

/* Codec mode for each primary rate, as io_ini_enc_fx() sets it */
static Word16 codec_mode_for(Word32 brate)
{
	switch (brate) {
	case 9600: case 16400: case 24400: case 48000: case 96000: case 128000:
		return MODE2;
	default:
		return MODE1;
	}
}

static int valid_brate(int brate)
{
	switch (brate) {
	case 7200: case 8000: case 9600: case 13200: case 16400: case 24400:
	case 32000: case 48000: case 64000: case 96000: case 128000:
		return 1;
	default:
		return 0;
	}
}

EVS_API struct evs_encoder *evs_encoder_new(int input_fs, int bitrate, int max_band)
{
	struct evs_encoder *e;
	Encoder_State_fx *st;

	if (!valid_fs(input_fs) || !valid_brate(bitrate) || max_band < NB || max_band > FB)
		return NULL;
	e = calloc(1, sizeof(*e));
	if (!e)
		return NULL;
	st = &e->st;

	/* io_ini_enc_fx() defaults, then the command line we would give */
	st->input_Fs_fx = input_fs;
	st->total_brate_fx = bitrate;
	st->Opt_AMR_WB_fx = 0;
	st->Opt_RF_ON = 0;
	st->rf_fec_offset = 0;
	st->rf_fec_indicator = 1;
	st->max_bwidth_fx = (Word16)max_band;
	st->interval_SID_fx = FIXED_SID_RATE;
	st->var_SID_rate_flag_fx = 1;
	st->Opt_HE_SAD_ON_fx = 0;
	st->Opt_SC_VBR_fx = 0;
	st->last_Opt_SC_VBR_fx = 0;
	st->Opt_DTX_ON_fx = 0;
	st->bitstreamformat = MIME;

	if (input_fs == 8000 && st->max_bwidth_fx > NB)
		st->max_bwidth_fx = NB;
	else if (input_fs == 16000 && st->max_bwidth_fx > WB)
		st->max_bwidth_fx = WB;
	else if (input_fs == 32000 && st->max_bwidth_fx > SWB)
		st->max_bwidth_fx = SWB;
	/* encoder.c: at 8 kHz or NB, at most 24.4 kbit/s */
	if ((input_fs == 8000 || st->max_bwidth_fx == NB) && st->total_brate_fx > ACELP_24k40)
		st->total_brate_fx = ACELP_24k40;
	st->codec_mode = codec_mode_for(st->total_brate_fx);
	st->last_codec_mode = st->codec_mode;

	st->input_frame_fx = (Word16)(input_fs / 50);
	st->ind_list_fx = e->indices;

	pthread_mutex_lock(&lock);
	init_encoder_fx(st);
	pthread_mutex_unlock(&lock);
	return e;
}

EVS_API int evs_encode(struct evs_encoder *e, const short *pcm, unsigned char *out)
{
	Encoder_State_fx *st = &e->st;
	Word16 data[L_FRAME48k];
	Word16 bits = 0;

	memcpy(data, pcm, st->input_frame_fx * sizeof(data[0]));
	pthread_mutex_lock(&lock);
	/* encoder.c, without channel-aware mode */
	if (st->total_brate_fx == ACELP_13k20) {
		st->codec_mode = MODE1;
		reset_rf_indices(st);
	}
	st->Opt_RF_ON = 0;
	st->rf_fec_offset = 0;
	if ((st->input_Fs_fx == 8000 || st->max_bwidth_fx == NB) && st->total_brate_fx > ACELP_24k40) {
		st->total_brate_fx = ACELP_24k40;
		st->codec_mode = MODE2;
	}
	evs_enc_fx(st, data, st->input_frame_fx);
	indices_to_serial(st, out, &bits);
	reset_indices_enc_fx(st);
	frame++;
	pthread_mutex_unlock(&lock);
	return bits;
}

EVS_API int evs_encoder_bitrate(const struct evs_encoder *e)
{
	return e->st.total_brate_fx;
}

EVS_API void evs_encoder_free(struct evs_encoder *e)
{
	if (!e)
		return;
	pthread_mutex_lock(&lock);
	destroy_encoder_fx(&e->st);
	pthread_mutex_unlock(&lock);
	free(e);
}

EVS_API struct evs_decoder *evs_decoder_new(int output_fs)
{
	struct evs_decoder *d;
	Decoder_State_fx *st;

	if (!valid_fs(output_fs))
		return NULL;
	d = calloc(1, sizeof(*d));
	if (!d)
		return NULL;
	st = &d->st;

	/* io_ini_dec_fx() for "-VOIP": RTP payloads */
	st->Opt_AMR_WB_fx = 0;
	st->Opt_VOIP_fx = 1;
	st->bitstreamformat = VOIP_RTPDUMP;
	st->amrwb_rfc4867_flag = -1;
	st->sdp_hf_only = 0;
	st->writeFECoffset = 0;
	st->output_Fs_fx = output_fs;
	st->output_frame_fx = (Word16)(output_fs / 50);
	st->bit_stream_fx = d->bit_stream;
	reset_indices_dec_fx(st);
	/* EVS_RX_Open(): no decoding before the first received frame */
	st->codec_mode = 0;
	return d;
}

/* One frame through the decoder, as EVS_RX_GetSamples() does; called locked */
static void decode_frame(struct evs_decoder *d, unsigned char *bits, Word16 nbits, Word16 amrwb_io,
	Word16 frame_type, Word16 q, short *pcm)
{
	Decoder_State_fx *st = &d->st;

	if (bits) {
		if (st->codec_mode != 0) {
			read_indices_from_djb_fx(st, bits, nbits, amrwb_io, frame_type, q, 0, 0);
		} else {
			/* first frame: initialise, then parse it again, since
			 * init_decoder_fx() overwrites total_brate */
			st->ini_frame_fx = 0;
			st->prev_use_partial_copy = 0;
			init_decoder_fx(st);
			d->started = 1;
			read_indices_from_djb_fx(st, bits, nbits, amrwb_io, frame_type, q, 0, 0);
		}
	} else if (st->codec_mode != 0) {
		read_indices_from_djb_fx(st, NULL, 0, 0, 0, 0, 0, 0);
	}

	if (st->codec_mode == MODE1) {
		if (st->Opt_AMR_WB_fx)
			amr_wb_dec_fx(pcm, st);
		else
			evs_dec_fx(st, pcm, FRAMEMODE_NORMAL);
	} else if (st->codec_mode == MODE2) {
		if (st->bfi_fx == 0)
			evs_dec_fx(st, pcm, FRAMEMODE_NORMAL);
		else if (st->bfi_fx == 2)
			evs_dec_fx(st, pcm, FRAMEMODE_FUTURE);
		else
			evs_dec_fx(st, pcm, FRAMEMODE_MISSING);
	} else {
		memset(pcm, 0, st->output_frame_fx * sizeof(pcm[0]));
		return;
	}
	if (st->ini_frame_fx < MAX_FRAME_COUNTER)
		st->ini_frame_fx++;
}

EVS_API int evs_decode(struct evs_decoder *d, const unsigned char *payload, int len, int hf_only,
	short *pcm, int max_frames)
{
	const int samples = d->st.output_frame_fx;
	const unsigned char *end = payload + len;
	int frames = 0, bad = 0;
	uint16_t index = 0;
	bool following = true;

	if (!payload || len <= 0 || len > 0x7fff || max_frames <= 0)
		return -1;

	pthread_mutex_lock(&lock);
	for (; following && frames < max_frames; index++) {
		bool amrwb_io = false, q = true;
		uint16_t frame_type = 0, nbits = 0;
		unsigned char *bits = d->frame_buf;

		if (!evsPayload_unpackFrame(hf_only != 0, (const char *)payload, (uint16_t)len, index,
				&amrwb_io, &following, &frame_type, &q, &bits, &nbits)) {
			bad = index == 0;
			break;
		}
		/* the frame's bits must lie inside the payload (or our buffer) */
		if (nbits > MAX_BITS_PER_FRAME || (bits != d->frame_buf &&
			(bits < payload || bits + (nbits + 7) / 8 > end))) {
			bad = index == 0;
			break;
		}
		/* NO_DATA before the first real frame: nothing to decode yet */
		if (nbits == 0 && d->st.codec_mode == 0)
			continue;
		decode_frame(d, bits, (Word16)nbits, amrwb_io, (Word16)frame_type, q, pcm + frames * samples);
		frames++;
		frame++;
	}
	pthread_mutex_unlock(&lock);
	return bad ? -1 : frames * samples;
}

EVS_API int evs_decode_lost(struct evs_decoder *d, short *pcm)
{
	pthread_mutex_lock(&lock);
	decode_frame(d, NULL, 0, 0, 0, 0, pcm);
	frame++;
	pthread_mutex_unlock(&lock);
	return d->st.output_frame_fx;
}

EVS_API void evs_decoder_free(struct evs_decoder *d)
{
	if (!d)
		return;
	if (d->started) {
		pthread_mutex_lock(&lock);
		destroy_decoder(&d->st);
		pthread_mutex_unlock(&lock);
	}
	free(d);
}
