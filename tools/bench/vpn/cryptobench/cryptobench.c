// SPDX-License-Identifier: GPL-2.0
/*
 * cryptobench: VPN crypto ceiling on N CPUs at once, without a tunnel.
 *
 * One kthread per CPU in cpus= encrypts size= byte packets in place for
 * secs= seconds, depth= requests in flight per thread, and the module
 * prints the aggregate rate. It never stays loaded (init returns
 * -ECANCELED after printing), so insmod "fails" by design.
 *
 *   alg=wg      ChaCha20-Poly1305 through the library call WireGuard uses
 *               (chacha20poly1305_encrypt_sg_inplace), 16 B tag, no AD.
 *   alg=<name>  any AEAD, by algorithm or driver name, ESP-shaped:
 *               8 B assoc (SPI + seq), 16 B IV, authsize= tag (12 for
 *               hmac(sha1)-96, 16 for hmac(sha256)-128). For example
 *               "authenc(hmac(sha1),cbc(aes))" picks the highest priority
 *               driver: aes-generic/sha1-lib on the CPU, or the EIP-93
 *               (priority 1500) once kmod-crypto-hw-eip93 is loaded.
 *
 * Output: "cryptobench: RESULT alg=.. drv=.. size=.. cpus=.. MBps=.. Mbps=.."
 * plus one "cryptobench: cpu N MBps=.." line per thread.
 */
#include <linux/module.h>
#include <linux/kthread.h>
#include <linux/delay.h>
#include <linux/slab.h>
#include <linux/scatterlist.h>
#include <linux/completion.h>
#include <linux/cpumask.h>
#include <crypto/aead.h>
#include <crypto/authenc.h>
#include <crypto/chacha20poly1305.h>
#include <linux/rtnetlink.h>

static char *alg = "wg";
module_param(alg, charp, 0);
/* 1424: a 1400 B inner packet as ESP encrypts it (+2 B trailer, padded to
 * the AES block) and as WireGuard does (padded to 16) */
static unsigned int size = 1424;
module_param(size, uint, 0);
static unsigned int secs = 4;
module_param(secs, uint, 0);
static unsigned int depth = 8;
module_param(depth, uint, 0);
static unsigned int authsize = 12;
module_param(authsize, uint, 0);
static unsigned int enckeylen = 16;
module_param(enckeylen, uint, 0);
static unsigned int authkeylen = 20;
module_param(authkeylen, uint, 0);
static char *cpus = "0-3";
module_param(cpus, charp, 0);

#define ASSOC 8
#define IVLEN 16
#define MAXDEPTH 64

struct bench_req {
	struct aead_request *req;
	u8 *buf;
	struct scatterlist sg;
	u8 iv[IVLEN];
};

struct bench_thread {
	int cpu;
	struct task_struct *task;
	struct completion done;
	u64 bytes;
	u64 ns;
	int err;
	char drv[CRYPTO_MAX_ALG_NAME];
	/* async completion of one batch */
	atomic_t pending;
	struct completion batch;
	int cb_err;
};

static void bench_cb(void *data, int err)
{
	struct bench_thread *t = data;

	if (err == -EINPROGRESS)
		return;
	if (err)
		t->cb_err = err;
	if (atomic_dec_and_test(&t->pending))
		complete(&t->batch);
}

static int set_authenc_key(struct crypto_aead *tfm)
{
	unsigned int len = RTA_SPACE(sizeof(struct crypto_authenc_key_param)) +
			   authkeylen + enckeylen;
	struct crypto_authenc_key_param *param;
	struct rtattr *rta;
	u8 *key;
	int ret;

	key = kzalloc(len, GFP_KERNEL);
	if (!key)
		return -ENOMEM;
	rta = (void *)key;
	rta->rta_type = CRYPTO_AUTHENC_KEYA_PARAM;
	rta->rta_len = RTA_LENGTH(sizeof(*param));
	param = RTA_DATA(rta);
	param->enckeylen = cpu_to_be32(enckeylen);
	memset(key + RTA_SPACE(sizeof(*param)), 0x5a, authkeylen + enckeylen);
	ret = crypto_aead_setkey(tfm, key, len);
	kfree(key);
	return ret;
}

static int run_aead(struct bench_thread *t, u64 end)
{
	struct bench_req *r;
	struct crypto_aead *tfm;
	unsigned int i, n = clamp(depth, 1U, (unsigned int)MAXDEPTH);
	unsigned int buflen = ASSOC + size + authsize;
	int ret;

	tfm = crypto_alloc_aead(alg, 0, 0);
	if (IS_ERR(tfm))
		return PTR_ERR(tfm);
	strscpy(t->drv, crypto_tfm_alg_driver_name(crypto_aead_tfm(tfm)));

	ret = crypto_aead_setauthsize(tfm, authsize);
	if (!ret) {
		/* plain AEADs (gcm, rfc7539) take a raw key */
		if (!strncmp(alg, "authenc", 7) || strstr(t->drv, "authenc"))
			ret = set_authenc_key(tfm);
		else
			ret = crypto_aead_setkey(tfm, (u8[32]){ 0x5a }, enckeylen);
	}
	if (ret)
		goto out_tfm;

	r = kcalloc(n, sizeof(*r), GFP_KERNEL);
	if (!r) {
		ret = -ENOMEM;
		goto out_tfm;
	}
	for (i = 0; i < n; i++) {
		r[i].buf = kmalloc(buflen, GFP_KERNEL);
		r[i].req = aead_request_alloc(tfm, GFP_KERNEL);
		if (!r[i].buf || !r[i].req) {
			ret = -ENOMEM;
			goto out_reqs;
		}
		memset(r[i].buf, i, buflen);
		sg_init_one(&r[i].sg, r[i].buf, buflen);
		aead_request_set_callback(r[i].req, CRYPTO_TFM_REQ_MAY_BACKLOG,
					  bench_cb, t);
		aead_request_set_ad(r[i].req, ASSOC);
	}

	while (ktime_get_ns() < end) {
		atomic_set(&t->pending, n + 1);
		reinit_completion(&t->batch);
		for (i = 0; i < n; i++) {
			memset(r[i].iv, i, IVLEN);
			aead_request_set_crypt(r[i].req, &r[i].sg, &r[i].sg,
					       size, r[i].iv);
			ret = crypto_aead_encrypt(r[i].req);
			if (ret == -EINPROGRESS || ret == -EBUSY)
				continue;
			if (ret)
				t->cb_err = ret;
			atomic_dec(&t->pending);	/* finished synchronously */
		}
		if (!atomic_dec_and_test(&t->pending))
			wait_for_completion(&t->batch);
		if (t->cb_err) {
			ret = t->cb_err;
			goto out_reqs;
		}
		t->bytes += (u64)n * size;
		cond_resched();
	}
	ret = 0;
out_reqs:
	for (i = 0; i < n; i++) {
		aead_request_free(r[i].req);
		kfree(r[i].buf);
	}
	kfree(r);
out_tfm:
	crypto_free_aead(tfm);
	return ret;
}

static int run_wg(struct bench_thread *t, u64 end)
{
	u8 key[CHACHA20POLY1305_KEY_SIZE];
	struct scatterlist sg;
	u64 nonce = 0;
	u8 *buf;

	strscpy(t->drv, "chacha20poly1305-lib");
	buf = kmalloc(size + CHACHA20POLY1305_AUTHTAG_SIZE, GFP_KERNEL);
	if (!buf)
		return -ENOMEM;
	memset(buf, 0xa5, size + CHACHA20POLY1305_AUTHTAG_SIZE);
	memset(key, 0x5a, sizeof(key));
	sg_init_one(&sg, buf, size + CHACHA20POLY1305_AUTHTAG_SIZE);
	while (ktime_get_ns() < end) {
		unsigned int i;

		for (i = 0; i < 16; i++)
			chacha20poly1305_encrypt_sg_inplace(&sg, size, NULL, 0,
							    nonce++, key);
		t->bytes += 16ULL * size;
		cond_resched();
	}
	kfree(buf);
	return 0;
}

static int bench_fn(void *data)
{
	struct bench_thread *t = data;
	u64 start = ktime_get_ns(), end = start + (u64)secs * NSEC_PER_SEC;

	if (!strcmp(alg, "wg"))
		t->err = run_wg(t, end);
	else
		t->err = run_aead(t, end);
	t->ns = ktime_get_ns() - start;
	complete(&t->done);
	return 0;
}

static int __init cryptobench_init(void)
{
	struct bench_thread *th;
	cpumask_var_t mask;
	u64 total_mbps = 0, bytes = 0, ns = 0;
	int cpu, n = 0, i, err = 0;
	u32 rem;

	if (!alloc_cpumask_var(&mask, GFP_KERNEL))
		return -ENOMEM;
	if (cpulist_parse(cpus, mask) || !cpumask_subset(mask, cpu_online_mask) ||
	    cpumask_empty(mask)) {
		pr_err("cryptobench: bad cpus=%s\n", cpus);
		free_cpumask_var(mask);
		return -EINVAL;
	}
	th = kcalloc(cpumask_weight(mask), sizeof(*th), GFP_KERNEL);
	if (!th) {
		free_cpumask_var(mask);
		return -ENOMEM;
	}
	for_each_cpu(cpu, mask) {
		struct bench_thread *t = &th[n];

		t->cpu = cpu;
		init_completion(&t->done);
		init_completion(&t->batch);
		t->task = kthread_create(bench_fn, t, "cryptobench/%d", cpu);
		if (IS_ERR(t->task)) {
			err = PTR_ERR(t->task);
			break;
		}
		kthread_bind(t->task, cpu);
		n++;
	}
	for (i = 0; i < n; i++)
		wake_up_process(th[i].task);
	for (i = 0; i < n; i++)
		wait_for_completion(&th[i].done);

	for (i = 0; i < n; i++) {
		struct bench_thread *t = &th[i];
		u64 mbps = t->ns ? div64_u64(t->bytes * 1000000, t->ns) : 0;	/* MB/s ×1000 */

		if (t->err) {
			pr_info("cryptobench: cpu %d error %d (%s)\n", t->cpu, t->err, alg);
			err = t->err;
			continue;
		}
		pr_info("cryptobench: cpu %d MBps=%llu.%02u\n", t->cpu,
			div_u64_rem(mbps, 1000, &rem), rem / 10);
		total_mbps += mbps;
		bytes += t->bytes;
		ns = max(ns, t->ns);
	}
	if (!err && n) {
		u64 whole = div_u64_rem(total_mbps, 1000, &rem);

		pr_info("cryptobench: RESULT alg=%s drv=%s size=%u depth=%u cpus=%s threads=%d MBps=%llu.%02u Mbps=%llu\n",
			alg, th[0].drv, size, depth, cpus, n,
			whole, rem / 10, div_u64(total_mbps * 8, 1000));
	}
	kfree(th);
	free_cpumask_var(mask);
	return err ?: -ECANCELED;
}

module_init(cryptobench_init);
MODULE_DESCRIPTION("VPN crypto ceiling benchmark (never stays loaded)");
MODULE_LICENSE("GPL");
