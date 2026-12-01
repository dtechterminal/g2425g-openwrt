// SPDX-License-Identifier: GPL-2.0
/* Deterministic ctr(aes) probe: hardware driver vs generic, chosen IVs/lengths. */
#include <linux/module.h>
#include <linux/slab.h>
#include <linux/scatterlist.h>
#include <linux/random.h>
#include <crypto/skcipher.h>

static char *drv = "ctr(aes-eip93)";
module_param(drv, charp, 0444);
static char *ref = "ctr(aes-generic)";
module_param(ref, charp, 0444);
static int sweep_base;
module_param(sweep_base, int, 0444);
static int verbose;
module_param(verbose, int, 0444);

static int run(struct crypto_skcipher *tfm, const u8 *key, unsigned int klen,
	       u8 *iv, u8 *buf, unsigned int off, unsigned int len)
{
	struct skcipher_request *req;
	struct scatterlist sg;
	DECLARE_CRYPTO_WAIT(wait);
	int err;

	err = crypto_skcipher_setkey(tfm, key, klen);
	if (err)
		return err;
	req = skcipher_request_alloc(tfm, GFP_KERNEL);
	if (!req)
		return -ENOMEM;
	sg_init_one(&sg, buf + off, len);
	skcipher_request_set_callback(req, CRYPTO_TFM_REQ_MAY_SLEEP, crypto_req_done, &wait);
	skcipher_request_set_crypt(req, &sg, &sg, len, iv);
	err = crypto_wait_req(crypto_skcipher_encrypt(req), &wait);
	skcipher_request_free(req);
	return err;
}

static int __init eip93ctr_init(void)
{
	static const u32 lows[] = { 0x00000000, 0x12345678, 0xffffffff, 0xfffffffe,
		0xffffff00, 0xfffffe40, 0x0000ffff, 0x0001ffff, 0x1234ffff, 0x123456ff,
		0xfffffff0, 0xfffff000 };
	static const u32 mids[] = { 0x00000000, 0xffffffff, 0x01020304 };
	static const unsigned int lens[] = { 528, 4096, 513, 514, 515, 516, 517, 518, 519, 520, 524, 526, 1001, 1002, 1003, 3082, 7178, 7179, 7180 };
	static const unsigned int offs[] = { 0, 3 };
	struct crypto_skcipher *hw, *sw;
	u8 key[32], ivb[16], iv1[16], iv2[16];
	u8 *a, *b;
	int i, j, l, o, bad = 0, n = 0;

	hw = crypto_alloc_skcipher(drv, 0, 0);
	if (IS_ERR(hw))
		return PTR_ERR(hw);
	sw = crypto_alloc_skcipher(ref, 0, 0);
	if (IS_ERR(sw)) {
		crypto_free_skcipher(hw);
		return PTR_ERR(sw);
	}
	a = kmalloc(16384, GFP_KERNEL);
	b = kmalloc(16384, GFP_KERNEL);
	get_random_bytes(key, sizeof(key));
	pr_info("eip93ctr: %s vs %s\n", crypto_skcipher_driver_name(hw),
		crypto_skcipher_driver_name(sw));

	if (sweep_base) {
		unsigned int r, len, k, first;
		__be32 *w = (__be32 *)ivb;
		char line[160];
		int pos = 0;

		for (r = 0; r < 128; r++) {
			len = sweep_base + r;
			memset(ivb, 0, 16);
			w[3] = cpu_to_be32(0x12345678);
			memcpy(iv1, ivb, 16);
			memcpy(iv2, ivb, 16);
			get_random_bytes(a, 16384);
			memcpy(b, a, 16384);
			if (run(hw, key, 32, iv1, a, 0, len) || run(sw, key, 32, iv2, b, 0, len))
				continue;
			n++;
			first = ~0u;
			for (k = 0; k < 16384; k++)
				if (a[k] != b[k]) { first = k; break; }
			if (first != ~0u) {
				bad++;
				pos += scnprintf(line + pos, sizeof(line) - pos, " %u:%d", r, (int)(len - first));
				if (pos > 120) { pr_info("eip93ctr: base=%d bad r:tailbytes%s\n", sweep_base, line); pos = 0; }
				if (verbose)
					pr_info("eip93ctr: len=%u hw %*ph sw %*ph\n", len, (int)min(8u, len - first), a + first, (int)min(8u, len - first), b + first);
			}
		}
		if (pos)
			pr_info("eip93ctr: base=%d bad r:tailbytes%s\n", sweep_base, line);
		goto out;
	}
	for (j = 0; j < ARRAY_SIZE(mids); j++)
	for (i = 0; i < ARRAY_SIZE(lows); i++)
	for (l = 0; l < ARRAY_SIZE(lens); l++)
	for (o = 0; o < ARRAY_SIZE(offs); o++) {
		unsigned int len = lens[l], off = offs[o], k, first = ~0u;
		__be32 *w = (__be32 *)ivb;

		w[0] = cpu_to_be32(mids[j]);
		w[1] = cpu_to_be32(mids[j]);
		w[2] = cpu_to_be32(mids[j]);
		w[3] = cpu_to_be32(lows[i]);
		memcpy(iv1, ivb, 16);
		memcpy(iv2, ivb, 16);
		get_random_bytes(a, 16384);
		memcpy(b, a, 16384);
		if (run(hw, key, 32, iv1, a, off, len) || run(sw, key, 32, iv2, b, off, len)) {
			pr_info("eip93ctr: error\n");
			bad++;
			continue;
		}
		n++;
		for (k = 0; k < 16384; k++)
			if (a[k] != b[k]) { first = k; break; }
		if (first != ~0u || memcmp(iv1, iv2, 16)) {
			bad++;
			pr_info("eip93ctr: MISMATCH iv=%08x.%08x len=%u off=%u first_bad=%d (block %d) ivout_ok=%d\n",
				mids[j], lows[i], len, off, first == ~0u ? -1 : (int)(first - off),
				first == ~0u ? -1 : (int)(first - off) / 16, !memcmp(iv1, iv2, 16));
			if (verbose)
				print_hex_dump(KERN_INFO, "ivout hw ", DUMP_PREFIX_NONE, 16, 1, iv1, 16, false);
			if (verbose)
				print_hex_dump(KERN_INFO, "ivout sw ", DUMP_PREFIX_NONE, 16, 1, iv2, 16, false);
		}
	}
out:
	pr_info("eip93ctr: done %d cases, %d bad\n", n, bad);
	kfree(a);
	kfree(b);
	crypto_free_skcipher(sw);
	crypto_free_skcipher(hw);
	return -EAGAIN;
}
module_init(eip93ctr_init);
MODULE_LICENSE("GPL");
