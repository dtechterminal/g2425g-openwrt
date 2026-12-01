// SPDX-License-Identifier: GPL-2.0
/*
 * Run the kernel's own crypto self-tests (crypto/testmgr.c, compiled here with
 * CONFIG_CRYPTO_SELFTESTS_FULL forced on) against named drivers, on a kernel
 * built with the self-tests off. insmod eip93tm.ko tests="alg=driver;..." 
 * [fuzz_iterations=N] [seed=N]; prints one RESULT line per test and fails the
 * load with -EAGAIN so it never stays resident.
 */
#include <linux/kernel.h>
#include <linux/module.h>
#include <linux/random.h>
#include <linux/prandom.h>
#include <linux/percpu.h>
#include <linux/string.h>
#include <linux/slab.h>
#include <linux/crypto.h>

static unsigned long long seed;
module_param(seed, ullong, 0444);
static u64 eip93tm_seed(void)
{
	return seed ? seed : get_random_u64();
}

#undef CONFIG_CRYPTO_SELFTESTS
#define CONFIG_CRYPTO_SELFTESTS 1
#undef CONFIG_CRYPTO_SELFTESTS_FULL
#define CONFIG_CRYPTO_SELFTESTS_FULL 1
#define alg_test eip93tm_alg_test
#define crypto_simd_disabled_for_test eip93tm_simd_disabled_for_test
#define get_random_u64() eip93tm_seed()

DEFINE_PER_CPU(bool, eip93tm_simd_disabled_for_test);

#include "testmgr.c"

#undef get_random_u64

static char *tests;
module_param(tests, charp, 0444);
static int expect_type;

static int __init eip93tm_init(void)
{
	char *buf, *p, *ent;
	int pass = 0, fail = 0;

	if (!tests)
		return -EINVAL;
	buf = kstrdup(tests, GFP_KERNEL);
	if (!buf)
		return -ENOMEM;
	p = buf;
	while ((ent = strsep(&p, ";")) != NULL) {
		char *alg = ent, *drv = strchr(ent, '=');
		struct crypto_alg *a;
		u32 type = 0;
		int rc;

		if (!*ent)
			continue;
		char name[CRYPTO_MAX_ALG_NAME];

		if (drv)
			*drv++ = 0;
		else {
			drv = alg;
			alg = NULL;
		}
		/* type: look up the registered alg so testmgr gets the right flags */
		a = crypto_alg_mod_lookup(drv, 0, 0);
		if (IS_ERR(a)) {
			pr_info("eip93tm: RESULT %s (%s) MISSING %ld\n", alg ?: drv, drv, PTR_ERR(a));
			fail++;
			continue;
		}
		type = a->cra_flags & CRYPTO_ALG_TYPE_MASK;
		if (!alg) {
			strscpy(name, a->cra_name, sizeof(name));
			alg = name;
		}
		pr_info("eip93tm: testing %s (%s, resolved %s)\n", alg, drv, a->cra_driver_name);
		crypto_mod_put(a);
		rc = eip93tm_alg_test(drv, alg, type, CRYPTO_ALG_TYPE_MASK);
		pr_info("eip93tm: RESULT %s (%s) %s %d\n", alg, drv, rc ? "FAIL" : "PASS", rc);
		if (rc)
			fail++;
		else
			pass++;
	}
	kfree(buf);
	pr_info("eip93tm: SUMMARY pass=%d fail=%d\n", pass, fail);
	(void)expect_type;
	return -EAGAIN;
}

module_init(eip93tm_init);
MODULE_LICENSE("GPL");
MODULE_DESCRIPTION("crypto testmgr as a module, for drivers on a self-test-less kernel");
