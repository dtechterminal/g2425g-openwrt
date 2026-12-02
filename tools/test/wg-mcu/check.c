/* SPDX-License-Identifier: GPL-2.0-or-later
 * Test one independent IETF AEAD context per packet, as used by WireGuard.
 */
#include "monocypher.h"
#include "vectors.h"

static uint8_t out[1500], plain[1500];

static int different(const uint8_t *a, const uint8_t *b, size_t len)
{
	for (size_t i = 0; i < len; i++)
		if (a[i] != b[i])
			return 1;
	return 0;
}

static int check_primitives(void)
{
	/* Public examples in RFC 8439 sections 2.3.2 and 2.5.2. */
	static const uint8_t block[64] = {
		0x10, 0xf1, 0xe7, 0xe4, 0xd1, 0x3b, 0x59, 0x15,
		0x50, 0x0f, 0xdd, 0x1f, 0xa3, 0x20, 0x71, 0xc4,
		0xc7, 0xd1, 0xf4, 0xc7, 0x33, 0xc0, 0x68, 0x03,
		0x04, 0x22, 0xaa, 0x9a, 0xc3, 0xd4, 0x6c, 0x4e,
		0xd2, 0x82, 0x64, 0x46, 0x07, 0x9f, 0xaa, 0x09,
		0x14, 0xc2, 0xd7, 0x05, 0xd9, 0x8b, 0x02, 0xa2,
		0xb5, 0x12, 0x9c, 0xd1, 0xde, 0x16, 0x4e, 0xb9,
		0xcb, 0xd0, 0x83, 0xe8, 0xa2, 0x50, 0x3c, 0x4e,
	};
	static const uint8_t nonce[12] = { [3] = 9, [7] = 0x4a };
	static const uint8_t poly_key[32] = {
		0x85, 0xd6, 0xbe, 0x78, 0x57, 0x55, 0x6d, 0x33,
		0x7f, 0x44, 0x52, 0xfe, 0x42, 0xd5, 0x06, 0xa8,
		0x01, 0x03, 0x80, 0x8a, 0xfb, 0x0d, 0xb2, 0xfd,
		0x4a, 0xbf, 0xf6, 0xaf, 0x41, 0x49, 0xf5, 0x1b,
	};
	static const uint8_t msg[] = "Cryptographic Forum Research Group";
	static const uint8_t tag[16] = {
		0xa8, 0x06, 0x1d, 0xc1, 0x30, 0x51, 0x36, 0xc6,
		0xc2, 0x2b, 0x8b, 0xaf, 0x0c, 0x01, 0x27, 0xa9,
	};
	uint8_t key[32];

	for (size_t i = 0; i < sizeof(key); i++)
		key[i] = i;
	crypto_chacha20_ietf(out, NULL, sizeof(block), key, nonce, 1);
	if (different(out, block, sizeof(block)))
		return 1;
	crypto_poly1305(out, msg, sizeof(msg) - 1, poly_key);
	return different(out, tag, sizeof(tag)) ? 2 : 0;
}

int main(void)
{
	crypto_aead_ctx ctx;
	uint8_t tag[16];
	int rc = check_primitives();

	if (rc)
		return rc;
	for (size_t i = 0; i < sizeof(vectors) / sizeof(vectors[0]); i++) {
		const struct vector *v = &vectors[i];
		crypto_aead_init_ietf(&ctx, v->key, v->nonce);
		crypto_aead_write(&ctx, out, tag, v->ad, v->ad_len, v->msg, v->len);
		if (different(out, v->sealed, v->len) ||
		    different(tag, v->sealed + v->len, sizeof(tag)))
			return 3;
		crypto_aead_init_ietf(&ctx, v->key, v->nonce);
		if (crypto_aead_read(&ctx, plain, tag, v->ad, v->ad_len, out, v->len) ||
		    different(plain, v->msg, v->len))
			return 4;
		tag[0] ^= 1;
		crypto_aead_init_ietf(&ctx, v->key, v->nonce);
		if (!crypto_aead_read(&ctx, plain, tag, v->ad, v->ad_len, out, v->len))
			return 5;
	}
	return 0;
}
