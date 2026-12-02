/* SPDX-License-Identifier: Unlicense */
/* Test-only Asterisk module. Run in a temporary Asterisk instance. */
#include "asterisk.h"
#include "asterisk/astobj2.h"
#include "asterisk/cli.h"
#include "asterisk/format.h"
#include "asterisk/format_cache.h"
#include "asterisk/frame.h"
#include "asterisk/module.h"
#include "asterisk/translate.h"

static double thread_cpu(void)
{
	struct timespec ts;

	clock_gettime(CLOCK_THREAD_CPUTIME_ID, &ts);
	return ts.tv_sec + ts.tv_nsec / 1e9;
}

static char *amr_check(struct ast_cli_entry *e, int cmd, struct ast_cli_args *a)
{
	struct ast_format *amr = NULL;
	struct ast_trans_pvt *encode = NULL, *decode = NULL;
	struct ast_frame *encoded = NULL, *decoded = NULL;
	FILE *input = NULL, *output = NULL;
	short pcm[160];
	struct ast_frame frame = {
		.frametype = AST_FRAME_VOICE,
		.datalen = sizeof(pcm),
		.samples = ARRAY_LEN(pcm),
		.data.ptr = pcm,
	};
	unsigned int mode, alignment, frames = 0;
	char params[40];
	double enc_cpu = 0, dec_cpu = 0;
	char *result = CLI_FAILURE;

	switch (cmd) {
	case CLI_INIT:
		e->command = "amr check";
		e->usage = "Usage: amr check <mode 0-7> <alignment 0-1> <PCM input> <output>\n";
		return NULL;
	case CLI_GENERATE:
		return NULL;
	}
	if (a->argc != 6 || strlen(a->argv[2]) != 1 || strlen(a->argv[3]) != 1 ||
		(mode = a->argv[2][0] - '0') > 7 || (alignment = a->argv[3][0] - '0') > 1) {
		return CLI_SHOWUSAGE;
	}
	snprintf(params, sizeof(params), "octet-align=%u;mode-set=%u", alignment, mode);
	amr = ast_format_parse_sdp_fmtp(ast_format_amr, params);
	if (!amr) {
		goto done;
	}
	encode = ast_translator_build_path(amr, ast_format_slin);
	decode = ast_translator_build_path(ast_format_slin, amr);
	input = fopen(a->argv[4], "rb");
	output = fopen(a->argv[5], "wb");
	if (!encode || !decode || !input || !output) {
		goto done;
	}

	frame.subclass.format = ast_format_slin;
	for (;;) {
		double start;
		size_t bytes = fread(pcm, 1, sizeof(pcm), input);

		if (!bytes && feof(input) && frames) {
			break;
		}
		if (bytes != sizeof(pcm)) {
			goto done;
		}
		start = thread_cpu();
		encoded = ast_translate(encode, &frame, 0);
		enc_cpu += thread_cpu() - start;
		if (!encoded || encoded->samples != ARRAY_LEN(pcm) || !encoded->datalen) {
			goto done;
		}
		start = thread_cpu();
		decoded = ast_translate(decode, encoded, 0);
		dec_cpu += thread_cpu() - start;
		if (!decoded || decoded->samples != ARRAY_LEN(pcm) || decoded->datalen != sizeof(pcm) ||
			fwrite(encoded->data.ptr, 1, encoded->datalen, output) != encoded->datalen ||
			fwrite(decoded->data.ptr, 1, sizeof(pcm), output) != sizeof(pcm)) {
			goto done;
		}
		ast_frfree(encoded);
		ast_frfree(decoded);
		encoded = decoded = NULL;
		frames++;
	}
	if (!fflush(output)) {
		ast_cli(a->fd, "AMR mode=%u aligned=%u frames=%u encode=%.1f us/frame decode=%.1f us/frame CPU=%.3f%% of one VPE\n",
			mode, alignment, frames, enc_cpu * 1e6 / frames, dec_cpu * 1e6 / frames,
			(enc_cpu + dec_cpu) * 100 / (frames * 0.02));
		result = CLI_SUCCESS;
	}

done:
	if (input) {
		fclose(input);
	}
	if (output) {
		fclose(output);
	}
	if (encoded) {
		ast_frfree(encoded);
	}
	if (decoded) {
		ast_frfree(decoded);
	}
	ast_translator_free_path(encode);
	ast_translator_free_path(decode);
	ao2_cleanup(amr);
	return result;
}

static struct ast_cli_entry commands[] = {
	AST_CLI_DEFINE(amr_check, "Run AMR-NB translator round trip and timing"),
};

static int load_module(void)
{
	return ast_cli_register_multiple(commands, ARRAY_LEN(commands));
}

static int unload_module(void)
{
	return ast_cli_unregister_multiple(commands, ARRAY_LEN(commands));
}

AST_MODULE_INFO(ASTERISK_GPL_KEY, AST_MODFLAG_DEFAULT, "AMR-NB Qualification",
	.load = load_module,
	.unload = unload_module,
	.requires = "codec_amr",
);
