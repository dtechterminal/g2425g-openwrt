/*
 * AMR-WB SDP format attributes (RFC 4867 §8.1) for Asterisk 23.2.2.
 *
 * Derived from Alexander Traud's AMR format attributes (Unlicense) through
 * the port's AMR-NB module. Supported: octet-align (0 or 1) and mode-set;
 * crc, robust-sorting and interleaving must be 0. Other parameters
 * (mode-change-capability, max-red, ...) are accepted and ignored.
 *
 * Joint format: a side that carries no SDP parameters (the account's bare
 * allow=amr-wb) takes the other side's packing and modes, so a far end
 * that offers only bandwidth-efficient AMR-WB still matches. When both
 * sides came from SDP the packing must agree and the modes intersect.
 */
#include "asterisk.h"

#include "asterisk/astobj2.h"
#include "asterisk/format.h"
#include "asterisk/logger.h"
#include "asterisk/module.h"
#include "asterisk/strings.h"
#include "asterisk/utils.h"

#include "amrwb_attr.h"

static void amrwb_destroy(struct ast_format *format)
{
	ast_free(ast_format_get_attribute_data(format));
}

static int amrwb_clone(const struct ast_format *src, struct ast_format *dst)
{
	struct amrwb_attr *attr = ast_malloc(sizeof(*attr));

	if (!attr) {
		return -1;
	}
	*attr = *amrwb_get_attr(src);
	ast_format_set_attribute_data(dst, attr);
	return 0;
}

static int parse_mode_set(char *value, unsigned int *modes)
{
	char *mode;

	*modes = 0;
	while ((mode = strsep(&value, ","))) {
		mode = ast_strip(mode);
		if (*mode < '0' || *mode > '0' + AMRWB_MAX_MODE || mode[1] != '\0') {
			return -1;
		}
		*modes |= 1U << (*mode - '0');
	}
	return 0;
}

static struct ast_format *amrwb_parse_sdp_fmtp(const struct ast_format *format, const char *attrib)
{
	struct ast_format *cloned = ast_format_clone(format);
	struct amrwb_attr *attr;
	char *params = ast_strdupa(attrib);
	char *param;

	if (!cloned) {
		return NULL;
	}
	attr = ast_format_get_attribute_data(cloned);
	/* RFC defaults for an SDP with no format parameters */
	*attr = (struct amrwb_attr) { .mode_set = AMRWB_MODE_MASK };
	while ((param = strsep(&params, ";"))) {
		char *key = ast_strip(strsep(&param, "="));
		char *value;

		if (!param) {
			continue;
		}
		value = ast_strip(param);
		if (!strcasecmp(key, "octet-align")) {
			if (!strcmp(value, "1")) {
				attr->octet_align = 1;
			} else if (strcmp(value, "0")) {
				attr->unsupported = 1;
			}
		} else if (!strcasecmp(key, "mode-set")) {
			attr->unsupported |= parse_mode_set(value, &attr->mode_set) != 0;
		} else if ((!strcasecmp(key, "crc") || !strcasecmp(key, "robust-sorting") ||
			!strcasecmp(key, "interleaving")) && strcmp(value, "0")) {
			attr->unsupported = 1;
		}
	}
	if (attr->unsupported) {
		ast_log(LOG_NOTICE, "AMR-WB: the far end's parameters are not supported here: %s\n", attrib);
	}
	return cloned;
}

static void amrwb_generate_sdp_fmtp(const struct ast_format *format, unsigned int payload, struct ast_str **str)
{
	const struct amrwb_attr *attr = amrwb_get_attr(format);
	const char *separator = "";
	unsigned int mode;

	if (!attr->octet_align && attr->mode_set == AMRWB_MODE_MASK) {
		return;
	}
	ast_str_append(str, 0, "a=fmtp:%u ", payload);
	if (attr->octet_align) {
		ast_str_append(str, 0, "octet-align=1");
		separator = ";";
	}
	if (attr->mode_set != AMRWB_MODE_MASK) {
		ast_str_append(str, 0, "%smode-set=", separator);
		separator = "";
		for (mode = 0; mode <= AMRWB_MAX_MODE; mode++) {
			if (attr->mode_set & (1U << mode)) {
				ast_str_append(str, 0, "%s%u", separator, mode);
				separator = ",";
			}
		}
	}
	ast_str_append(str, 0, "\r\n");
}

static struct ast_format *amrwb_getjoint(const struct ast_format *format1, const struct ast_format *format2)
{
	const struct amrwb_attr *sdp1 = ast_format_get_attribute_data(format1);
	const struct amrwb_attr *sdp2 = ast_format_get_attribute_data(format2);
	const struct amrwb_attr *attr1 = amrwb_get_attr(format1);
	const struct amrwb_attr *attr2 = amrwb_get_attr(format2);
	struct ast_format *joint;
	struct amrwb_attr *attr;
	unsigned int modes;

	if (attr1->unsupported || attr2->unsupported) {
		return NULL;
	}
	/* one side is the bare configured format: the other side decides */
	if (!sdp1 || !sdp2) {
		return ast_format_clone(sdp1 ? format1 : format2);
	}
	modes = attr1->mode_set & attr2->mode_set;
	if (!modes || attr1->octet_align != attr2->octet_align) {
		return NULL;
	}
	joint = ast_format_clone(format1);
	if (joint) {
		attr = ast_format_get_attribute_data(joint);
		attr->mode_set = modes;
	}
	return joint;
}

static struct ast_format_interface amrwb_interface = {
	.format_destroy = amrwb_destroy,
	.format_clone = amrwb_clone,
	.format_get_joint = amrwb_getjoint,
	.format_parse_sdp_fmtp = amrwb_parse_sdp_fmtp,
	.format_generate_sdp_fmtp = amrwb_generate_sdp_fmtp,
};

static int load_module(void)
{
	return ast_format_interface_register("amr-wb", &amrwb_interface) ?
		AST_MODULE_LOAD_DECLINE : AST_MODULE_LOAD_SUCCESS;
}

static int unload_module(void)
{
	return 0;
}

AST_MODULE_INFO(ASTERISK_GPL_KEY, AST_MODFLAG_LOAD_ORDER, "AMR-WB Format Attribute Module",
	.load = load_module,
	.unload = unload_module,
	.load_pri = AST_MODPRI_CHANNEL_DEPEND,
);
