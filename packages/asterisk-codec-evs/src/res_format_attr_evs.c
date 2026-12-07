/*
 * EVS format attributes: the SDP fmtp parameters of 3GPP TS 26.445 A.3.
 *
 * Offer (allow=evs): "br=5.9-24.4; bw=nb-swb; max-red=0", as
 * jiofiber-sip-proxy offers it. From the far end it reads br/br-recv,
 * bw/bw-recv (what it accepts, so what this end may send), hf-only and
 * evs-mode-switch; a session that needs AMR-WB IO start (evs-mode-switch=1)
 * or offers nothing from 7.2 kbit/s up is not joined, so another codec is
 * picked. Everything this end receives is decoded, whatever rate or band.
 *
 * SPDX-License-Identifier: GPL-2.0-only
 */
#include "asterisk.h"

#include <ctype.h>

#include "asterisk/astobj2.h"
#include "asterisk/format.h"
#include "asterisk/module.h"
#include "asterisk/strings.h"
#include "asterisk/utils.h"

#include "evs_attr.h"

static const char *const bands[] = { "nb", "wb", "swb", "fb" };

/* all rates the fmtp may name, in bit/s (5.9 is source-controlled VBR) */
static const unsigned int rates[] = {
	5900, 7200, 8000, 9600, 13200, 16400, 24400, 32000, 48000, 64000, 96000, 128000
};

static void evs_destroy(struct ast_format *format)
{
	ast_free(ast_format_get_attribute_data(format));
}

static int evs_clone(const struct ast_format *src, struct ast_format *dst)
{
	struct evs_attr *attr = ast_malloc(sizeof(*attr));

	if (!attr) {
		return -1;
	}
	*attr = *evs_get_attr(src);
	ast_format_set_attribute_data(dst, attr);
	return 0;
}

/* "13.2" -> 13200; 0 when it is not an EVS rate */
static unsigned int parse_rate(const char *text)
{
	unsigned int whole = 0, tenths = 0, i;
	const char *p = text;

	if (!isdigit(*p)) {
		return 0;
	}
	while (isdigit(*p) && whole < 1000) {
		whole = whole * 10 + (*p++ - '0');
	}
	if (*p == '.') {
		p++;
		if (!isdigit(*p)) {
			return 0;
		}
		tenths = *p++ - '0';
	}
	if (*p) {
		return 0;
	}
	for (i = 0; i < ARRAY_LEN(rates); i++) {
		if (rates[i] == whole * 1000 + tenths * 100) {
			return rates[i];
		}
	}
	return 0;
}

static int parse_band(const char *text)
{
	unsigned int i;

	for (i = 0; i < ARRAY_LEN(bands); i++) {
		if (!strcasecmp(text, bands[i])) {
			return i;
		}
	}
	return -1;
}

/* "lo-hi" or "x"; 0 on success */
static int parse_rates(char *value, unsigned int *lo, unsigned int *hi)
{
	char *dash = strchr(value, '-');

	if (dash) {
		*dash++ = '\0';
		*lo = parse_rate(ast_strip(value));
		*hi = parse_rate(ast_strip(dash));
	} else {
		*lo = *hi = parse_rate(ast_strip(value));
	}
	return !*lo || !*hi || *lo > *hi;
}

static int parse_bands(char *value, unsigned int *lo, unsigned int *hi)
{
	char *dash = strchr(value, '-');
	int l, h;

	if (dash) {
		*dash++ = '\0';
		l = parse_band(ast_strip(value));
		h = parse_band(ast_strip(dash));
	} else {
		l = h = parse_band(ast_strip(value));
	}
	if (l < 0 || h < 0 || l > h) {
		return -1;
	}
	*lo = l;
	*hi = h;
	return 0;
}

static struct ast_format *evs_parse_sdp_fmtp(const struct ast_format *format, const char *attrib)
{
	struct ast_format *cloned = ast_format_clone(format);
	struct evs_attr *attr;
	char *params = ast_strdupa(attrib);
	char *param;
	/* the receive-direction values win over the both-ways ones */
	unsigned int br_lo = 0, br_hi = 0, bw_lo = 0, bw_hi = 0;
	int have_br_recv = 0, have_bw_recv = 0;

	if (!cloned) {
		return NULL;
	}
	attr = ast_format_get_attribute_data(cloned);
	/* A.3.2: without br and bw, every rate and band is allowed */
	*attr = (struct evs_attr) { .br_lo = 5900, .br_hi = 128000, .bw_lo = EVS_NB, .bw_hi = EVS_FB };
	while ((param = strsep(&params, ";"))) {
		char *key = ast_strip(strsep(&param, "="));
		char *value;

		if (!param) {
			continue;
		}
		value = ast_strip(param);
		if (!strcasecmp(key, "br") && !have_br_recv) {
			attr->unsupported |= parse_rates(value, &attr->br_lo, &attr->br_hi);
		} else if (!strcasecmp(key, "br-recv")) {
			attr->unsupported |= parse_rates(value, &br_lo, &br_hi);
			have_br_recv = 1;
		} else if (!strcasecmp(key, "bw") && !have_bw_recv) {
			attr->unsupported |= parse_bands(value, &attr->bw_lo, &attr->bw_hi) != 0;
		} else if (!strcasecmp(key, "bw-recv")) {
			attr->unsupported |= parse_bands(value, &bw_lo, &bw_hi) != 0;
			have_bw_recv = 1;
		} else if (!strcasecmp(key, "hf-only")) {
			attr->hf_only = !strcmp(value, "1");
		} else if (!strcasecmp(key, "evs-mode-switch")) {
			attr->unsupported |= !strcmp(value, "1");
		}
	}
	if (have_br_recv) {
		attr->br_lo = br_lo;
		attr->br_hi = br_hi;
	}
	if (have_bw_recv) {
		attr->bw_lo = bw_lo;
		attr->bw_hi = bw_hi;
	}
	return cloned;
}

static void append_rate(struct ast_str **str, unsigned int rate)
{
	if (rate % 1000) {
		ast_str_append(str, 0, "%u.%u", rate / 1000, rate % 1000 / 100);
	} else {
		ast_str_append(str, 0, "%u", rate / 1000);
	}
}

static void evs_generate_sdp_fmtp(const struct ast_format *format, unsigned int payload, struct ast_str **str)
{
	const struct evs_attr *attr = evs_get_attr(format);

	ast_str_append(str, 0, "a=fmtp:%u br=", payload);
	append_rate(str, attr->br_lo);
	if (attr->br_hi != attr->br_lo) {
		ast_str_append(str, 0, "-");
		append_rate(str, attr->br_hi);
	}
	ast_str_append(str, 0, "; bw=%s", bands[attr->bw_lo]);
	if (attr->bw_hi != attr->bw_lo) {
		ast_str_append(str, 0, "-%s", bands[attr->bw_hi]);
	}
	ast_str_append(str, 0, "; max-red=0");
	if (attr->hf_only) {
		ast_str_append(str, 0, "; hf-only=1");
	}
	ast_str_append(str, 0, "\r\n");
}

static struct ast_format *evs_getjoint(const struct ast_format *format1, const struct ast_format *format2)
{
	const struct evs_attr *a = evs_get_attr(format1);
	const struct evs_attr *b = evs_get_attr(format2);
	struct evs_attr joint = {
		.br_lo = MAX(a->br_lo, b->br_lo), .br_hi = MIN(a->br_hi, b->br_hi),
		.bw_lo = MAX(a->bw_lo, b->bw_lo), .bw_hi = MIN(a->bw_hi, b->bw_hi),
		.hf_only = a->hf_only || b->hf_only,
	};
	struct ast_format *cloned;
	struct evs_attr *attr;

	if (a->unsupported || b->unsupported || joint.br_lo > joint.br_hi ||
		joint.bw_lo > joint.bw_hi || !evs_send_rate(&joint, NULL)) {
		return NULL;
	}
	cloned = ast_format_clone(format1);
	if (cloned) {
		attr = ast_format_get_attribute_data(cloned);
		*attr = joint;
	}
	return cloned;
}

static struct ast_format_interface evs_interface = {
	.format_destroy = evs_destroy,
	.format_clone = evs_clone,
	.format_get_joint = evs_getjoint,
	.format_parse_sdp_fmtp = evs_parse_sdp_fmtp,
	.format_generate_sdp_fmtp = evs_generate_sdp_fmtp,
};

static int load_module(void)
{
	return ast_format_interface_register("evs", &evs_interface) ?
		AST_MODULE_LOAD_DECLINE : AST_MODULE_LOAD_SUCCESS;
}

static int unload_module(void)
{
	return 0;
}

AST_MODULE_INFO(ASTERISK_GPL_KEY, AST_MODFLAG_LOAD_ORDER, "EVS Format Attribute Module",
	.load = load_module,
	.unload = unload_module,
	.load_pri = AST_MODPRI_CHANNEL_DEPEND,
);
