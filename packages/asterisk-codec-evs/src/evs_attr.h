/*
 * EVS format attributes (3GPP TS 26.445 Annex A.3), shared by
 * res_format_attr_evs (SDP) and codec_evs (the transcoder).
 *
 * SPDX-License-Identifier: GPL-2.0-only
 */
#ifndef _AST_FORMAT_EVS_H_
#define _AST_FORMAT_EVS_H_

#include "asterisk/format.h"

enum { EVS_NB, EVS_WB, EVS_SWB, EVS_FB };

/* Highest rate and band this end encodes: its audio is 16 kHz */
#define EVS_SEND_MAX 24400
#define EVS_SEND_BAND EVS_WB

struct evs_attr {
	/* bit rates the far end accepts (br, or br-recv), in bit/s */
	unsigned int br_lo, br_hi;
	/* bandwidths the far end accepts (bw, or bw-recv) */
	unsigned int bw_lo, bw_hi;
	/* hf-only=1: header-full payloads only, both ways */
	unsigned int hf_only;
	/* evs-mode-switch=1 (AMR-WB IO start) or parameters this end cannot meet */
	unsigned int unsupported;
};

/*
 * What this end offers when the endpoint says just allow=evs; the same as
 * jiofiber-sip-proxy, which Jio answers with EVS (HD+).
 */
static const struct evs_attr evs_default_attr = {
	.br_lo = 5900, .br_hi = EVS_SEND_MAX,
	.bw_lo = EVS_NB, .bw_hi = EVS_SWB,
};

static inline const struct evs_attr *evs_get_attr(const struct ast_format *format)
{
	const struct evs_attr *attr = format ? ast_format_get_attribute_data(format) : NULL;

	return attr ? attr : &evs_default_attr;
}

/* EVS primary bit rates by frame type index (TS 26.445 Table A.4) */
static const unsigned int evs_primary_rates[12] = {
	2800, 7200, 8000, 9600, 13200, 16400, 24400, 32000, 48000, 64000, 96000, 128000
};

/*
 * The rate to encode at: the highest primary rate from 7.2 kbit/s up that
 * lies in the far end's range and is no more than EVS_SEND_MAX; 0 if none.
 * The frame type index goes to *index.
 */
static inline unsigned int evs_send_rate(const struct evs_attr *attr, unsigned int *index)
{
	int i;

	for (i = 11; i >= 1; i--) {
		unsigned int r = evs_primary_rates[i];

		if (r <= EVS_SEND_MAX && r >= attr->br_lo && r <= attr->br_hi) {
			if (index) {
				*index = i;
			}
			return r;
		}
	}
	return 0;
}

/* The band to encode: as wide as the far end takes, up to EVS_SEND_BAND */
static inline unsigned int evs_send_band(const struct evs_attr *attr)
{
	return attr->bw_hi < EVS_SEND_BAND ? attr->bw_hi : EVS_SEND_BAND;
}

#endif /* _AST_FORMAT_EVS_H_ */
