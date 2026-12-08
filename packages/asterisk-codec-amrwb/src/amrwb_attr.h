/*
 * AMR-WB format attributes (RFC 4867), shared by codec_amrwb and
 * res_format_attr_amrwb. Derived from Alexander Traud's AMR modules
 * (Unlicense), adapted for the G-2425G port.
 */
#ifndef _AST_FORMAT_AMRWB_ATTR_H_
#define _AST_FORMAT_AMRWB_ATTR_H_

#include "asterisk/format.h"

/* 20 ms at 16 kHz */
#define AMRWB_SAMPLES 320
/* modes 0-8 (6.60 to 23.85 kbit/s) */
#define AMRWB_MODE_MASK 0x1ff
#define AMRWB_MAX_MODE 8
/* frame types beyond the speech modes (RFC 4867 §3.6, TS 26.201) */
#define AMRWB_FT_SID 9
#define AMRWB_FT_LOST 14
#define AMRWB_FT_NO_DATA 15

struct amrwb_attr {
	unsigned int octet_align;
	unsigned int mode_set;
	unsigned int unsupported;
};

/* A bare allow=amr-wb (no SDP behind it): octet-aligned, every mode. The
 * joint format takes the far end's packing and modes instead (see
 * res_format_attr_amrwb.c), so a bandwidth-efficient offer still matches. */
static const struct amrwb_attr default_amrwb_attr = {
	.octet_align = 1,
	.mode_set = AMRWB_MODE_MASK,
};

static inline const struct amrwb_attr *amrwb_get_attr(const struct ast_format *format)
{
	const struct amrwb_attr *attr = ast_format_get_attribute_data(format);

	return attr ? attr : &default_amrwb_attr;
}

#endif /* _AST_FORMAT_AMRWB_ATTR_H_ */
