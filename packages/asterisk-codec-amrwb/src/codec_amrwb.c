/*
 * AMR-WB <-> signed linear 16 kHz for Asterisk 23.2.2.
 *
 * Derived from Alexander Traud's AMR translator (Unlicense) through the
 * port's AMR-NB module (asterisk-codec-amr). Decoding: OpenCORE
 * libopencore-amrwb; encoding: VisualOn libvo-amrwbenc. Both take and give
 * octet-aligned MIME storage frames (a ToC byte, then the speech bits);
 * this module adds and strips the RTP payload header (RFC 4867 §4.3/§4.4):
 * a 4-bit CMR and a 6-bit ToC, packed or octet-aligned as the SDP says.
 * One frame per RTP packet (20 ms).
 */
#include "asterisk.h"

#include "asterisk/codec.h"
#include "asterisk/format.h"
#include "asterisk/format_cache.h"
#include "asterisk/frame.h"
#include "asterisk/linkedlists.h"
#include "asterisk/logger.h"
#include "asterisk/module.h"
#include "asterisk/rtp_engine.h"
#include "asterisk/translate.h"

#include <opencore-amrwb/dec_if.h>
#include <vo-amrwbenc/enc_if.h>

#include "asterisk/slin.h"
#include "amrwb_attr.h"

#define BUFFER_SAMPLES 16000
/* CMR + ToC + 60 speech octets (mode 8) + one byte for the bit shift */
#define AMRWB_BUFFER_BYTES 64

/* RFC 4867 §3.6 / TS 26.201: speech bits for modes 0-8, then SID */
static const unsigned int speech_bits[] = { 132, 177, 253, 285, 317, 365, 397, 461, 477, 40 };

/* Mode 2 (12.65 kbit/s) octet-aligned RTP payload of silence, for
 * Asterisk's translation-cost timing: CMR 15, ToC FT 2 Q 1, 32 octets. */
static uint8_t ex_amrwb[2 + (253 + 7) / 8] = { 0xf0, 0x14 };

static struct ast_frame *amrwb_sample(void)
{
	static struct ast_frame f = {
		.frametype = AST_FRAME_VOICE,
		.datalen = sizeof(ex_amrwb),
		.samples = AMRWB_SAMPLES,
		.src = __func__,
		.data.ptr = ex_amrwb,
	};

	f.subclass.format = ast_format_amrwb;
	return &f;
}

struct amrwb_encoder {
	void *state;
	int16_t pcm[BUFFER_SAMPLES];
};

static int lintoamrwb_new(struct ast_trans_pvt *pvt)
{
	struct amrwb_encoder *enc = pvt->pvt;

	enc->state = E_IF_init();
	return enc->state ? 0 : -1;
}

static void lintoamrwb_destroy(struct ast_trans_pvt *pvt)
{
	struct amrwb_encoder *enc = pvt->pvt;

	if (enc->state) {
		E_IF_exit(enc->state);
	}
}

static int lintoamrwb_framein(struct ast_trans_pvt *pvt, struct ast_frame *f)
{
	struct amrwb_encoder *enc = pvt->pvt;

	if (f->samples < 0 || f->samples > BUFFER_SAMPLES - pvt->samples ||
		f->datalen != f->samples * sizeof(enc->pcm[0])) {
		return -1;
	}

	memcpy(enc->pcm + pvt->samples, f->data.ptr, f->datalen);
	pvt->samples += f->samples;
	return 0;
}

static struct ast_frame *lintoamrwb_frameout(struct ast_trans_pvt *pvt)
{
	struct amrwb_encoder *enc = pvt->pvt;
	const struct amrwb_attr *attr = amrwb_get_attr(pvt->f.subclass.format);
	const unsigned int modes = (attr->mode_set & AMRWB_MODE_MASK) ? (attr->mode_set & AMRWB_MODE_MASK) : AMRWB_MODE_MASK;
	/* the highest mode the far end allows */
	const unsigned int mode = 31 - __builtin_clz(modes);
	struct ast_frame *result = NULL;
	struct ast_frame *last = NULL;
	unsigned int samples = 0;

	while (pvt->samples >= AMRWB_SAMPLES) {
		struct ast_frame *current;
		unsigned char *out = pvt->outbuf.uc + 1;
		int bytes = E_IF_encode(enc->state, mode, enc->pcm + samples, out, 0);

		samples += AMRWB_SAMPLES;
		pvt->samples -= AMRWB_SAMPLES;
		if (bytes <= 0 || bytes > AMRWB_BUFFER_BYTES - 2) {
			continue;
		}

		pvt->outbuf.uc[0] = 0xf0; /* CMR 15: no mode change requested */
		if (attr->octet_align) {
			bytes++;
		} else {
			/* pack the six-bit ToC directly after the four-bit CMR */
			unsigned int i;

			out[0] = 0;
			out[bytes] = 0;
			for (i = 0; i < bytes; i++) {
				out[i] = (out[i] << 6) | (out[i + 1] >> 2);
			}
			pvt->outbuf.uc[0] |= mode >> 1;
			out[0] |= (mode << 7) | 0x40;
			bytes = (10 + speech_bits[mode] + 7) / 8;
		}

		current = ast_trans_frameout(pvt, bytes, AMRWB_SAMPLES);
		if (!current) {
			continue;
		}
		if (last) {
			AST_LIST_NEXT(last, frame_list) = current;
		} else {
			result = current;
		}
		last = current;
	}

	if (samples) {
		memmove(enc->pcm, enc->pcm + samples, pvt->samples * sizeof(enc->pcm[0]));
	}
	return result;
}

struct amrwb_decoder {
	void *state;
	/* malformed payloads seen; logged once per call, then every 500th */
	unsigned int bad;
};

static int amrwbtolin_new(struct ast_trans_pvt *pvt)
{
	struct amrwb_decoder *dec = pvt->pvt;

	dec->state = D_IF_init();
	return dec->state ? 0 : -1;
}

static void amrwbtolin_destroy(struct ast_trans_pvt *pvt)
{
	struct amrwb_decoder *dec = pvt->pvt;

	if (dec->bad) {
		ast_log(LOG_NOTICE, "AMR-WB: %u malformed RTP payloads dropped in this call\n", dec->bad);
	}
	if (dec->state) {
		D_IF_exit(dec->state);
	}
}

static int amrwb_bad(struct amrwb_decoder *dec, const struct ast_frame *f, const char *why)
{
	if (dec->bad++ % 500 == 0) {
		const unsigned char *p = f->data.ptr;

		ast_log(LOG_WARNING, "AMR-WB: dropped an RTP payload (%s; %d bytes, first %02x %02x)\n",
			why, f->datalen, f->datalen > 0 ? p[0] : 0, f->datalen > 1 ? p[1] : 0);
	}
	return -1;
}

static int amrwbtolin_framein(struct ast_trans_pvt *pvt, struct ast_frame *f)
{
	struct amrwb_decoder *dec = pvt->pvt;
	const struct amrwb_attr *attr = amrwb_get_attr(f->subclass.format);
	const unsigned char *rtp = f->data.ptr;
	unsigned char storage[AMRWB_BUFFER_BYTES] = { 0 };
	unsigned int type, quality, bits, header_bits, i;

	if (!rtp || f->datalen < 2) {
		return amrwb_bad(dec, f, "too short");
	}
	if (attr->unsupported) {
		return amrwb_bad(dec, f, "unsupported SDP parameters");
	}
	if (pvt->samples > BUFFER_SAMPLES - AMRWB_SAMPLES) {
		return -1;
	}

	/* one frame per RTP packet, as configured by the 20 ms maximum */
	if (attr->octet_align) {
		if (rtp[1] & 0x80) {
			return amrwb_bad(dec, f, "more than one frame");
		}
		type = (rtp[1] >> 3) & 0xf;
		quality = (rtp[1] >> 2) & 1;
		header_bits = 16;
	} else {
		if (rtp[0] & 8) {
			return amrwb_bad(dec, f, "more than one frame");
		}
		type = ((rtp[0] << 1) | (rtp[1] >> 7)) & 0xf;
		quality = (rtp[1] >> 6) & 1;
		header_bits = 10;
	}

	if (type < ARRAY_LEN(speech_bits)) {
		bits = speech_bits[type];
	} else if (type == AMRWB_FT_LOST || type == AMRWB_FT_NO_DATA) {
		bits = 0;
	} else {
		return amrwb_bad(dec, f, "unknown frame type");
	}
	if (f->datalen != (header_bits + bits + 7) / 8) {
		return amrwb_bad(dec, f, attr->octet_align ? "length (octet-aligned)" : "length (bandwidth-efficient)");
	}

	/* the decoder takes an octet-aligned MIME storage frame, with no CMR */
	storage[0] = (type << 3) | (quality << 2);
	if (attr->octet_align) {
		memcpy(storage + 1, rtp + 2, f->datalen - 2);
	} else {
		for (i = 1; i < f->datalen; i++) {
			storage[i] = rtp[i] << 2;
			if (i + 1 < f->datalen) {
				storage[i] |= rtp[i + 1] >> 6;
			}
		}
	}

	D_IF_decode(dec->state, storage, pvt->outbuf.i16 + pvt->samples, quality ? _good_frame : 1);
	pvt->samples += AMRWB_SAMPLES;
	pvt->datalen += AMRWB_SAMPLES * sizeof(int16_t);
	return 0;
}

static struct ast_translator amrwbtolin = {
	.name = "amrwbtolin",
	.src_codec = { .name = "amr-wb", .type = AST_MEDIA_TYPE_AUDIO, .sample_rate = 16000 },
	.dst_codec = { .name = "slin", .type = AST_MEDIA_TYPE_AUDIO, .sample_rate = 16000 },
	.format = "slin16",
	.newpvt = amrwbtolin_new,
	.framein = amrwbtolin_framein,
	.destroy = amrwbtolin_destroy,
	.sample = amrwb_sample,
	.desc_size = sizeof(struct amrwb_decoder),
	.buffer_samples = BUFFER_SAMPLES,
	.buf_size = BUFFER_SAMPLES * sizeof(int16_t),
};

static struct ast_translator lintoamrwb = {
	.name = "lin16toamrwb",
	.src_codec = { .name = "slin", .type = AST_MEDIA_TYPE_AUDIO, .sample_rate = 16000 },
	.dst_codec = { .name = "amr-wb", .type = AST_MEDIA_TYPE_AUDIO, .sample_rate = 16000 },
	.format = "amr-wb",
	.newpvt = lintoamrwb_new,
	.framein = lintoamrwb_framein,
	.frameout = lintoamrwb_frameout,
	.destroy = lintoamrwb_destroy,
	.sample = slin16_sample,
	.desc_size = sizeof(struct amrwb_encoder),
	.buffer_samples = BUFFER_SAMPLES,
	.buf_size = AMRWB_BUFFER_BYTES,
};

static int unload_module(void)
{
	ast_rtp_engine_unload_format(ast_format_amrwb);
	ast_unregister_translator(&lintoamrwb);
	ast_unregister_translator(&amrwbtolin);
	return 0;
}

static int load_module(void)
{
	if (!ast_format_amrwb) {
		ast_log(LOG_ERROR, "AMR-WB: this Asterisk has no amr-wb format (240-codec-amr-wb.patch missing)\n");
		return AST_MODULE_LOAD_DECLINE;
	}
	if (ast_register_translator(&amrwbtolin)) {
		return AST_MODULE_LOAD_DECLINE;
	}
	if (ast_register_translator(&lintoamrwb)) {
		ast_unregister_translator(&amrwbtolin);
		return AST_MODULE_LOAD_DECLINE;
	}
	ast_rtp_engine_load_format(ast_format_amrwb);
	return AST_MODULE_LOAD_SUCCESS;
}

AST_MODULE_INFO(ASTERISK_GPL_KEY, AST_MODFLAG_LOAD_ORDER, "AMR-WB Coder/Decoder",
	.load = load_module,
	.unload = unload_module,
	.load_pri = AST_MODPRI_CHANNEL_DEPEND,
	.requires = "res_format_attr_amrwb",
);
