/* SPDX-License-Identifier: GPL-2.0-or-later
 * Measure dynamic instruction counts per 1424-byte packet in the simulator.
 */
#include "monocypher.h"

static uint8_t msg[1424], sealed[1424], tag[16], key[32], nonce[12];

static uint32_t instructions(void)
{
	uint32_t result;
	__asm__ volatile ("mfsr %0, $pfmc0" : "=r" (result) : : "memory");
	return result;
}

/* Libgloss write(1, buf, len) in Andes' instruction simulator. */
static void write_counts(const uint32_t counts[2])
{
	register unsigned int fd __asm__("$r0") = 1;
	register const void *buf __asm__("$r1") = counts;
	register unsigned int len __asm__("$r2") = 2 * sizeof(*counts);
	__asm__ volatile ("syscall 5" : "+r" (fd) : "r" (buf), "r" (len) : "memory");
}

int main(void)
{
	crypto_aead_ctx ctx;
	uint32_t counts[2], start;
	/* Counter 0 enable, event 1 (retired instruction). */
	__asm__ volatile ("mtsr %0, $pfm_ctl" : : "r" (1u | (1u << 15)) : "memory");
	start = instructions();
	crypto_aead_init_ietf(&ctx, key, nonce);
	crypto_aead_write(&ctx, sealed, tag, NULL, 0, msg, sizeof(msg));
	counts[0] = instructions() - start;
	start = instructions();
	crypto_aead_init_ietf(&ctx, key, nonce);
	int result = crypto_aead_read(&ctx, msg, tag, NULL, 0, sealed, sizeof(msg));
	counts[1] = instructions() - start;
	if (!result)
		write_counts(counts);
	return result != 0;
}
