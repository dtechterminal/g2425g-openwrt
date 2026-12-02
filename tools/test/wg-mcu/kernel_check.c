/* SPDX-License-Identifier: GPL-2.0-or-later
 * Check the WireGuard-format records in vectors.h with Linux lib/crypto.
 * The generic IETF RFC vector has a 96-bit nonce and uses the userspace test.
 */
#include <crypto/chacha20poly1305.h>
#include <linux/module.h>
#include <linux/unaligned.h>
#include "vectors.h"

static unsigned char output[1500 + CHACHA20POLY1305_AUTHTAG_SIZE];
static unsigned char plain[1500];

static int __init kernel_check_init(void)
{
	size_t i;

	for (i = 1; i < ARRAY_SIZE(vectors); i++) {
		const struct vector *v = &vectors[i];
		const size_t sealed_len = v->len + CHACHA20POLY1305_AUTHTAG_SIZE;
		const u64 counter = get_unaligned_le64(v->nonce + 4);

		if (v->len > sizeof(plain) || v->ad_len || get_unaligned_le32(v->nonce))
			return -EINVAL;
		chacha20poly1305_encrypt(output, v->msg, v->len, NULL, 0, counter, v->key);
		if (memcmp(output, v->sealed, sealed_len) ||
		    !chacha20poly1305_decrypt(plain, output, sealed_len, NULL, 0, counter, v->key) ||
		    memcmp(plain, v->msg, v->len))
			return -EBADMSG;
		output[sealed_len - 1] ^= 1;
		if (chacha20poly1305_decrypt(plain, output, sealed_len, NULL, 0, counter, v->key))
			return -EBADMSG;
	}
	pr_info("wg_mcu_check: %zu WireGuard AEAD vectors passed\n", i - 1);
	return 0;
}

static void __exit kernel_check_exit(void) {}
module_init(kernel_check_init);
module_exit(kernel_check_exit);
MODULE_LICENSE("GPL");
MODULE_DESCRIPTION("One-shot WireGuard transport AEAD reference test");
