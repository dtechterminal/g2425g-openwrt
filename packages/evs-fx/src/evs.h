/*
 * libevs-fx: frame-at-a-time EVS (3GPP TS 26.441) for RTP, on the 3GPP
 * fixed-point code (TS 26.452). One encoder or decoder per media stream.
 *
 * Audio is 16-bit PCM at 8, 16, 32 or 48 kHz; one frame is 20 ms. Every
 * call takes one library-wide lock: the 3GPP code keeps global state (the
 * Overflow flag of its basic operators), so streams run one at a time.
 *
 * SPDX-License-Identifier: GPL-2.0-only (this wrapper)
 */
#ifndef LIBEVS_FX_H
#define LIBEVS_FX_H

#ifdef __cplusplus
extern "C" {
#endif

/* Largest primary frame (128 kbit/s) in bytes */
#define EVS_MAX_FRAME_BYTES 320

struct evs_encoder;
struct evs_decoder;

/*
 * input_fs: 8000, 16000, 32000 or 48000. bitrate: an EVS primary rate from
 * 7200 to 128000 bit/s (clamped to 24400 for narrowband). max_band: 0 NB,
 * 1 WB, 2 SWB, 3 FB (clamped to what input_fs carries). DTX is off.
 * Returns NULL for bad arguments or no memory.
 */
struct evs_encoder *evs_encoder_new(int input_fs, int bitrate, int max_band);

/*
 * Encodes input_fs / 50 samples into one primary frame, written to out
 * (EVS_MAX_FRAME_BYTES or more) in the compact RTP format (the frame's
 * bits, MSB first, zero-padded to a whole byte). Returns the frame's size
 * in bits.
 */
int evs_encode(struct evs_encoder *e, const short *pcm, unsigned char *out);

/* The bit rate frames are being encoded at */
int evs_encoder_bitrate(const struct evs_encoder *e);

void evs_encoder_free(struct evs_encoder *e);

/* output_fs: 8000, 16000, 32000 or 48000. NULL on bad arguments or no memory. */
struct evs_decoder *evs_decoder_new(int output_fs);

/*
 * Decodes one RTP payload (TS 26.445 Annex A: compact, or header-full when
 * hf_only is set or the size says so) into at most max_frames frames of
 * output_fs / 50 samples. Returns the number of samples written, or -1
 * for a payload that cannot be parsed.
 */
int evs_decode(struct evs_decoder *d, const unsigned char *payload, int len, int hf_only,
	short *pcm, int max_frames);

/*
 * Conceals one lost frame (output_fs / 50 samples). Before the first good
 * frame there is nothing to conceal from, and it writes silence.
 */
int evs_decode_lost(struct evs_decoder *d, short *pcm);

void evs_decoder_free(struct evs_decoder *d);

#ifdef __cplusplus
}
#endif

#endif
