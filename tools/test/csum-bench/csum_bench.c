// SPDX-License-Identifier: GPL-2.0
/*
 * csum_bench: check and time the MIPS32 csum_partial() variants.
 *
 *   addc         the pre-maddu arch/mips/lib/csum_partial.S (ADDC = addu,
 *                sltu, addu per word; 128/64/32-byte unrolled cascade)
 *   maddu        OpenWrt generic pending-6.18/344 (maddu into HI:LO, one
 *                32-byte loop, pref 256 bytes ahead)
 *   maddu-nopref the same without the prefetch
 *   kernel       the running kernel's csum_partial()
 *
 * The three asm copies are built into this module so that they run from the
 * same (module) address space; "kernel" shows which one the running kernel
 * has and checks it too.
 *
 * Verification: every length 0..verify_max at every source alignment 0..31,
 * plus some large lengths, five data patterns and five seeds, folded result
 * compared against a byte-at-a-time C reference.
 *
 * Timing: hot (same buffer, interrupts off per batch of about 0.3 ms, best of 7) and cold
 * (1460 bytes from each of 2048 separate 2 KiB buffers, 4 MiB in total, so
 * every line comes from DRAM, as after a non-coherent DMA). Reported in ns
 * and in CP0 Count ticks (get_cycles()).
 *
 * As a module it returns -ECANCELED from init, so it never stays loaded:
 * "insmod csum_bench.ko" prints the report to the kernel log and fails with
 * "Operation canceled". That is expected.
 */
#include <linux/kernel.h>
#include <linux/module.h>
#include <linux/moduleparam.h>
#include <linux/slab.h>
#include <linux/random.h>
#include <linux/ktime.h>
#include <linux/timex.h>
#include <linux/sched.h>
#include <linux/irqflags.h>
#include <net/checksum.h>

asmlinkage __wsum csum_partial_addc(const void *buf, int len, __wsum sum);
asmlinkage __wsum csum_partial_maddu(const void *buf, int len, __wsum sum);
asmlinkage __wsum csum_partial_maddu_nopref(const void *buf, int len,
					    __wsum sum);

static int verify_max = 1536;
module_param(verify_max, int, 0444);
MODULE_PARM_DESC(verify_max, "check every length 0..verify_max (0: skip)");
static bool bench = true;
module_param(bench, bool, 0444);
MODULE_PARM_DESC(bench, "run the timing part");

typedef __wsum (*csum_fn)(const void *, int, __wsum);

static __wsum kernel_csum(const void *buf, int len, __wsum sum)
{
	return csum_partial(buf, len, sum);
}

static const struct {
	const char *name;
	csum_fn fn;
} variants[] = {
	{ "addc",         csum_partial_addc },
	{ "maddu",        csum_partial_maddu },
	{ "maddu-nopref", csum_partial_maddu_nopref },
	{ "kernel",       kernel_csum },
};
#define NV ARRAY_SIZE(variants)

static u16 fold32(u32 s)
{
	s = (s & 0xffff) + (s >> 16);
	s = (s & 0xffff) + (s >> 16);
	return s;
}

/* RFC 1071 sum over the buffer as 16-bit words in memory order. */
static u16 ref_csum(const u8 *p, int len, u32 seed)
{
	u64 s = seed;
	int i;

	for (i = 0; i < len; i++)
#ifdef __LITTLE_ENDIAN
		s += (i & 1) ? (u32)p[i] << 8 : p[i];
#else
		s += (i & 1) ? p[i] : (u32)p[i] << 8;
#endif
	while (s >> 16)
		s = (s & 0xffff) + (s >> 16);
	return s;
}

static void fill(u8 *b, int n, int pat)
{
	int i;

	switch (pat) {
	case 0: get_random_bytes(b, n); break;
	case 1: memset(b, 0xff, n); break;
	case 2: memset(b, 0, n); break;
	case 3: for (i = 0; i < n; i++) b[i] = (i & 1) ? 0x00 : 0xff; break;
	default: for (i = 0; i < n; i++) b[i] = i * 7 + (i >> 8); break;
	}
}

#define VBUF 65536
#define ALIGNS 32

static int verify(void)
{
	static const int big[] = { 2047, 2048, 2049, 4095, 4096, 4097, 8191,
				   9000, 9018, 16384, 32767, 32768, 65000 };
	u32 seeds[5] = { 0, 0xffffffff, 0x80000001, 0x0001ffff, 0 };
	unsigned long checked = 0, bad = 0;
	int pat, si, align, len, v, bi;
	u8 *buf;

	buf = kmalloc(VBUF + ALIGNS + 64, GFP_KERNEL);
	if (!buf)
		return -ENOMEM;
	seeds[4] = get_random_u32();

	for (pat = 0; pat < 5; pat++) {
		fill(buf, VBUF + ALIGNS + 64, pat);
		for (len = 0, bi = -1; ; ) {
			if (bi < 0 && len > verify_max)
				bi = 0;
			if (bi >= 0) {
				if (bi >= ARRAY_SIZE(big))
					break;
				len = big[bi++];
			}
			for (align = 0; align < ALIGNS; align++) {
				const u8 *p = buf + align;

				for (si = 0; si < 5; si++) {
					u16 want = ref_csum(p, len, seeds[si]);

					for (v = 0; v < NV; v++) {
						u16 got = fold32((__force u32)
							variants[v].fn(p, len,
							(__force __wsum)seeds[si]));
						checked++;
						if (got != want && bad++ < 20)
							pr_err("csum_bench: MISMATCH %s len %d align %d pat %d seed %08x: got %04x want %04x\n",
							       variants[v].name, len, align, pat,
							       seeds[si], got, want);
					}
				}
			}
			if (bi < 0)
				len++;
			cond_resched();
		}
	}
	kfree(buf);
	pr_info("csum_bench: verify: %lu checks (lengths 0..%d and %zu large, %d alignments, 5 patterns, 5 seeds, %zu variants): %lu mismatches\n",
		checked, verify_max, ARRAY_SIZE(big), ALIGNS, NV, bad);
	return bad ? -EIO : 0;
}

static volatile u32 sink;

static void bench_hot(u8 *buf, int len, int align)
{
	int iters = max(1, (1 << 18) / (len + 64));
	char line[256];
	int v, r, n;

	n = scnprintf(line, sizeof(line), "csum_bench: hot  len %5d align %d:", len, align);
	for (v = 0; v < NV; v++) {
		u64 best_ns = U64_MAX;
		u32 best_cyc = U32_MAX, ns10, cyc10;

		for (r = 0; r < 7; r++) {
			unsigned long flags;
			__wsum s = 0;
			cycles_t c0, c1;
			u64 t0, t1;
			int i;

			local_irq_save(flags);
			t0 = ktime_get_ns();
			c0 = get_cycles();
			for (i = 0; i < iters; i++)
				s = variants[v].fn(buf + align, len, s);
			c1 = get_cycles();
			t1 = ktime_get_ns();
			local_irq_restore(flags);
			sink += (__force u32)s;
			best_ns = min(best_ns, t1 - t0);
			best_cyc = min_t(u32, best_cyc, (u32)(c1 - c0));
			cond_resched();
		}
		/* per call, in 1/10 ns and 1/10 Count ticks */
		ns10 = (u32)div_u64(best_ns * 10, iters);
		cyc10 = (u32)div_u64((u64)best_cyc * 10, iters);
		n += scnprintf(line + n, sizeof(line) - n, " %s %u.%u ns/%u.%u t",
			       variants[v].name, ns10 / 10, ns10 % 10,
			       cyc10 / 10, cyc10 % 10);
	}
	pr_info("%s\n", line);
}

#define NCOLD 2048
#define COLDSZ 2048

static void bench_cold(u8 **bufs, int len, int align)
{
	char line[256];
	int v, r, n;

	n = scnprintf(line, sizeof(line), "csum_bench: cold len %5d align %d:", len, align);
	for (v = 0; v < NV; v++) {
		u64 best_ns = U64_MAX;
		u32 best_cyc = U32_MAX;

		for (r = 0; r < 5; r++) {
			__wsum s = 0;
			cycles_t c0, c1;
			u64 t0, t1;
			int i;

			t0 = ktime_get_ns();
			c0 = get_cycles();
			for (i = 0; i < NCOLD; i++)
				s = variants[v].fn(bufs[i] + align, len, s);
			c1 = get_cycles();
			t1 = ktime_get_ns();
			sink += (__force u32)s;
			best_ns = min(best_ns, t1 - t0);
			best_cyc = min_t(u32, best_cyc, (u32)(c1 - c0));
			cond_resched();
		}
		n += scnprintf(line + n, sizeof(line) - n, " %s %u ns/%u t",
			       variants[v].name, (u32)div_u64(best_ns, NCOLD),
			       best_cyc / NCOLD);
	}
	pr_info("%s\n", line);
}

static void run_bench(void)
{
	static const int lens[] = { 20, 40, 64, 128, 256, 576, 1460, 1500, 4096, 16384 };
	u8 *hot, **cold;
	int i;

	hot = kmalloc(16384 + 64, GFP_KERNEL);
	cold = kcalloc(NCOLD, sizeof(*cold), GFP_KERNEL);
	if (!hot || !cold)
		goto out;
	get_random_bytes(hot, 16384 + 64);
	for (i = 0; i < ARRAY_SIZE(lens); i++) {
		bench_hot(hot, lens[i], 0);
		if (lens[i] >= 576)
			bench_hot(hot, lens[i], 2);
	}

	for (i = 0; i < NCOLD; i++) {
		cold[i] = kmalloc(COLDSZ, GFP_KERNEL);
		if (!cold[i])
			goto out;
		get_random_bytes(cold[i], COLDSZ);
	}
	bench_cold(cold, 1460, 0);
	bench_cold(cold, 1460, 2);
	bench_cold(cold, 576, 0);
	bench_cold(cold, 64, 0);
out:
	if (cold)
		for (i = 0; i < NCOLD; i++)
			kfree(cold[i]);
	kfree(cold);
	kfree(hot);
}

/* Report whether the running kernel's csum_partial() is the maddu one. */
static void inspect_kernel(void)
{
	const u32 *insn = (const u32 *)csum_partial;
	int i, maddu = 0, pref = 0;

	for (i = 0; i < 128; i++) {
		if ((insn[i] & 0xfc00ffff) == 0x70000001)
			maddu++;
		if ((insn[i] >> 26) == 0x33)
			pref++;
	}
	pr_info("csum_bench: kernel csum_partial at %px: %d maddu, %d pref in its first 512 bytes\n",
		insn, maddu, pref);
}

static int __init csum_bench_init(void)
{
	int ret = 0;

	pr_info("csum_bench: start\n");
	inspect_kernel();
	if (verify_max > 0)
		ret = verify();
	if (bench)
		run_bench();
	pr_info("csum_bench: done (%d)\n", ret);
#ifdef MODULE
	return -ECANCELED;	/* never stay loaded */
#else
	return 0;
#endif
}
module_init(csum_bench_init);

MODULE_DESCRIPTION("MIPS csum_partial() check and benchmark");
MODULE_LICENSE("GPL");
