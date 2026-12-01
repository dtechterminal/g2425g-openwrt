// SPDX-License-Identifier: GPL-2.0
/* setkey once, then decrypt, then encrypt on the same tfm; compare with generic */
#include <linux/module.h>
#include <linux/slab.h>
#include <linux/scatterlist.h>
#include <linux/random.h>
#include <crypto/skcipher.h>

static int op(struct crypto_skcipher *tfm, u8 *buf, unsigned int len, u8 *iv, bool enc)
{
	struct skcipher_request *req = skcipher_request_alloc(tfm, GFP_KERNEL);
	struct scatterlist sg;
	DECLARE_CRYPTO_WAIT(wait);
	int err;

	if (!req)
		return -ENOMEM;
	sg_init_one(&sg, buf, len);
	skcipher_request_set_callback(req, CRYPTO_TFM_REQ_MAY_SLEEP, crypto_req_done, &wait);
	skcipher_request_set_crypt(req, &sg, &sg, len, iv);
	err = crypto_wait_req(enc ? crypto_skcipher_encrypt(req) : crypto_skcipher_decrypt(req), &wait);
	skcipher_request_free(req);
	return err;
}

static int one(const char *hwn, const char *swn, unsigned int klen, unsigned int len)
{
	struct crypto_skcipher *hw = crypto_alloc_skcipher(hwn, 0, 0);
	struct crypto_skcipher *sw = crypto_alloc_skcipher(swn, 0, 0);
	u8 key[32], iv[16], ivh[16], ivs[16], *a, *b;
	int ok = -1;

	if (IS_ERR(hw) || IS_ERR(sw)) {
		pr_info("eip93dir: %s: alloc failed\n", hwn);
		return -1;
	}
	a = kmalloc(len, GFP_KERNEL);
	b = kmalloc(len, GFP_KERNEL);
	get_random_bytes(key, sizeof(key));
	get_random_bytes(iv, sizeof(iv));
	if (crypto_skcipher_setkey(hw, key, klen) || crypto_skcipher_setkey(sw, key, klen))
		goto out;
	/* 1: a decrypt on the hardware tfm */
	get_random_bytes(a, len);
	memcpy(ivh, iv, 16);
	op(hw, a, len, ivh, false);
	/* 2: an encrypt on the same tfm, no setkey in between */
	get_random_bytes(a, len);
	memcpy(b, a, len);
	memcpy(ivh, iv, 16);
	memcpy(ivs, iv, 16);
	op(hw, a, len, ivh, true);
	op(sw, b, len, ivs, true);
	ok = !memcmp(a, b, len);
	pr_info("eip93dir: %s klen=%u len=%u encrypt-after-decrypt %s\n", hwn, klen, len,
		ok ? "OK" : "WRONG");
out:
	kfree(a);
	kfree(b);
	crypto_free_skcipher(hw);
	crypto_free_skcipher(sw);
	return ok;
}

static int __init eip93dir_init(void)
{
	one("cbc(aes-eip93)", "cbc(aes-generic)", 16, 1024);
	one("cbc(aes-eip93)", "cbc(aes-generic)", 32, 1024);
	one("ecb(aes-eip93)", "ecb(aes-generic)", 32, 1024);
	one("cbc(des3_ede-eip93)", "cbc(des3_ede-generic)", 24, 1024);
	one("ctr(aes-eip93)", "ctr(aes-generic)", 32, 1024);
	return -EAGAIN;
}
module_init(eip93dir_init);
MODULE_LICENSE("GPL");
