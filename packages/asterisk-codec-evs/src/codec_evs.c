/*
 * EVS <-> 16 kHz signed linear, on libevs-fx (3GPP fixed-point EVS).
 *
 * Encoder: one 20 ms primary frame per RTP packet, at the highest rate the
 * far end accepts up to 24.4 kbit/s, wideband (the audio here is 16 kHz),
 * compact format, or header-full with one ToC byte when the session says
 * hf-only=1. No DTX, no channel-aware mode.
 * Decoder: any EVS primary or AMR-WB IO payload, compact or header-full,
 * several frames per packet; empty frames (native PLC) and payloads that
 * do not parse are concealed.
 *
 * SPDX-License-Identifier: GPL-2.0-only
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

#include <evs-fx.h>

#include "evs_attr.h"

#define EVS_FS 16000
#define EVS_SAMPLES 320
/* one second of 16 kHz audio */
#define BUFFER_SAMPLES 16000
/* most frames one payload may carry that are decoded */
#define MAX_FRAMES 8

struct evs_enc_pvt {
	struct evs_encoder *enc;
	unsigned int toc;	/* frame type index, for header-full */
	int hf_only;
	int16_t pcm[BUFFER_SAMPLES];
};

struct evs_dec_pvt {
	struct evs_decoder *dec;
};

static int lin16toevs_new(struct ast_trans_pvt *pvt)
{
	struct evs_enc_pvt *p = pvt->pvt;
	const struct evs_attr *attr = evs_get_attr(pvt->explicit_dst);
	unsigned int rate = evs_send_rate(attr, &p->toc);

	if (!rate) {
		/* the joint format always has one; this is a bare probe */
		rate = 24400;
		p->toc = 6;
	}
	p->hf_only = attr->hf_only;
	p->enc = evs_encoder_new(EVS_FS, rate, evs_send_band(attr));
	if (!p->enc) {
		ast_log(LOG_ERROR, "Cannot create an EVS encoder (%u bit/s)\n", rate);
		return -1;
	}
	ast_debug(3, "EVS encoder %p: %u bit/s, band %u%s\n", p, rate, evs_send_band(attr),
		p->hf_only ? ", header-full" : "");
	return 0;
}

static void lin16toevs_destroy(struct ast_trans_pvt *pvt)
{
	struct evs_enc_pvt *p = pvt->pvt;

	evs_encoder_free(p->enc);
}

static int lin16toevs_framein(struct ast_trans_pvt *pvt, struct ast_frame *f)
{
	struct evs_enc_pvt *p = pvt->pvt;

	if (f->samples < 0 || f->samples > BUFFER_SAMPLES - pvt->samples ||
		f->datalen != f->samples * (int)sizeof(p->pcm[0])) {
		return -1;
	}
	memcpy(p->pcm + pvt->samples, f->data.ptr, f->datalen);
	pvt->samples += f->samples;
	return 0;
}

static struct ast_frame *lin16toevs_frameout(struct ast_trans_pvt *pvt)
{
	struct evs_enc_pvt *p = pvt->pvt;
	struct ast_frame *result = NULL, *last = NULL;
	unsigned int samples = 0;

	while (pvt->samples >= EVS_SAMPLES) {
		unsigned char *out = pvt->outbuf.uc;
		struct ast_frame *current;
		int bits, bytes;

		if (p->hf_only) {
			/* ToC: H=0, F=0, EVS primary, frame type */
			*out++ = p->toc & 0x0f;
		}
		bits = evs_encode(p->enc, p->pcm + samples, out);
		samples += EVS_SAMPLES;
		pvt->samples -= EVS_SAMPLES;
		if (bits <= 0) {
			continue;
		}
		bytes = (bits + 7) / 8 + (p->hf_only ? 1 : 0);
		current = ast_trans_frameout(pvt, bytes, EVS_SAMPLES);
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
		memmove(p->pcm, p->pcm + samples, pvt->samples * sizeof(p->pcm[0]));
	}
	return result;
}

static int evstolin16_new(struct ast_trans_pvt *pvt)
{
	struct evs_dec_pvt *p = pvt->pvt;

	p->dec = evs_decoder_new(EVS_FS);
	if (!p->dec) {
		ast_log(LOG_ERROR, "Cannot create an EVS decoder\n");
		return -1;
	}
	return 0;
}

static void evstolin16_destroy(struct ast_trans_pvt *pvt)
{
	struct evs_dec_pvt *p = pvt->pvt;

	evs_decoder_free(p->dec);
}

static int evstolin16_framein(struct ast_trans_pvt *pvt, struct ast_frame *f)
{
	struct evs_dec_pvt *p = pvt->pvt;
	int16_t *out = pvt->outbuf.i16 + pvt->samples;
	int room = (BUFFER_SAMPLES - pvt->samples) / EVS_SAMPLES;
	int got = -1;

	if (room <= 0) {
		return -1;
	}
	if (f->datalen > 0 && f->data.ptr) {
		got = evs_decode(p->dec, f->data.ptr, f->datalen, evs_get_attr(f->subclass.format)->hf_only,
			out, MIN(room, MAX_FRAMES));
	}
	if (got < 0) {
		/* a lost frame (native PLC) or one that does not parse */
		got = evs_decode_lost(p->dec, out);
	}
	pvt->samples += got;
	pvt->datalen += got * sizeof(int16_t);
	return 0;
}

static struct ast_translator evstolin16 = {
	.name = "evstolin16",
	.src_codec = { .name = "evs", .type = AST_MEDIA_TYPE_AUDIO, .sample_rate = 16000 },
	.dst_codec = { .name = "slin", .type = AST_MEDIA_TYPE_AUDIO, .sample_rate = 16000 },
	.format = "slin16",
	.newpvt = evstolin16_new,
	.framein = evstolin16_framein,
	.destroy = evstolin16_destroy,
	.native_plc = 1,
	.desc_size = sizeof(struct evs_dec_pvt),
	.buffer_samples = BUFFER_SAMPLES,
	.buf_size = BUFFER_SAMPLES * sizeof(int16_t),
};

static struct ast_translator lin16toevs = {
	.name = "lin16toevs",
	.src_codec = { .name = "slin", .type = AST_MEDIA_TYPE_AUDIO, .sample_rate = 16000 },
	.dst_codec = { .name = "evs", .type = AST_MEDIA_TYPE_AUDIO, .sample_rate = 16000 },
	.format = "evs",
	.newpvt = lin16toevs_new,
	.framein = lin16toevs_framein,
	.frameout = lin16toevs_frameout,
	.destroy = lin16toevs_destroy,
	.desc_size = sizeof(struct evs_enc_pvt),
	.buffer_samples = BUFFER_SAMPLES,
	/* ToC + the largest frame */
	.buf_size = 1 + EVS_MAX_FRAME_BYTES,
};

static int unload_module(void)
{
	ast_rtp_engine_unload_format(ast_format_evs);
	ast_unregister_translator(&lin16toevs);
	ast_unregister_translator(&evstolin16);
	return 0;
}

static int load_module(void)
{
	if (ast_register_translator(&evstolin16)) {
		return AST_MODULE_LOAD_DECLINE;
	}
	if (ast_register_translator(&lin16toevs)) {
		ast_unregister_translator(&evstolin16);
		return AST_MODULE_LOAD_DECLINE;
	}
	/* RTP "EVS/16000" exists only while the transcoder does */
	ast_rtp_engine_load_format(ast_format_evs);
	return AST_MODULE_LOAD_SUCCESS;
}

AST_MODULE_INFO(ASTERISK_GPL_KEY, AST_MODFLAG_LOAD_ORDER, "EVS Coder/Decoder",
	.load = load_module,
	.unload = unload_module,
	.load_pri = AST_MODPRI_CHANNEL_DEPEND,
	.requires = "res_format_attr_evs",
);
