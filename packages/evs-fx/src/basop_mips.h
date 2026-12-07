/*
 * Inline ITU-T/3GPP basic operators for MIPS32r2 + DSP ASE revision 1
 * (EN7528, 1004Kc), for the 3GPP EVS fixed-point code (TS 26.452).
 *
 * Bit-exact replacements of basop32.c: same results, and Overflow is set in
 * exactly the same cases (the codec reads it). The saturating 32-bit add,
 * subtract, Q15 multiply and variable left shift are single DSP ASE
 * instructions; norm_l/norm_s use the CPU's clz. Overflow is recovered by
 * comparing with the wrapped result, not from the sticky DSPControl bits.
 *
 * Included at the end of basop32.h; basop32.c defines BASOP32_IMPL to keep
 * its reference definitions.
 */
#ifndef BASOP_MIPS_H
#define BASOP_MIPS_H

#if defined(__mips_dsp) && !defined(BASOP32_IMPL)

typedef short basop_v2q15 __attribute__((vector_size(4)));

static inline Word32 mips_L_add(Word32 a, Word32 b)
{
	Word32 r = __builtin_mips_addq_s_w(a, b);

	if (r != (Word32)((UWord32)a + (UWord32)b))
		Overflow = 1;
	return r;
}

static inline Word32 mips_L_sub(Word32 a, Word32 b)
{
	Word32 r = __builtin_mips_subq_s_w(a, b);

	if (r != (Word32)((UWord32)a - (UWord32)b))
		Overflow = 1;
	return r;
}

static inline Word32 mips_L_mult(Word16 a, Word16 b)
{
	if (a == MIN_16 && b == MIN_16)
		Overflow = 1;
	return __builtin_mips_muleq_s_w_phr((basop_v2q15)(Word32)a, (basop_v2q15)(Word32)b);
}

static inline Word32 mips_L_mac(Word32 c, Word16 a, Word16 b)
{
	return mips_L_add(c, mips_L_mult(a, b));
}

static inline Word32 mips_L_msu(Word32 c, Word16 a, Word16 b)
{
	return mips_L_sub(c, mips_L_mult(a, b));
}

static inline Word32 mips_L_mac0(Word32 c, Word16 a, Word16 b)
{
	return mips_L_add(c, (Word32)a * (Word32)b);
}

static inline Word32 mips_L_msu0(Word32 c, Word16 a, Word16 b)
{
	return mips_L_sub(c, (Word32)a * (Word32)b);
}

/* saturate a 32-bit value to 16 bits, setting Overflow like saturate() */
static inline Word16 mips_sat16(Word32 s)
{
	Word32 r = __builtin_mips_shll_s_w(s, 16) >> 16;

	if (r != s)
		Overflow = 1;
	return (Word16)r;
}

static inline Word16 mips_add(Word16 a, Word16 b) { return mips_sat16((Word32)a + b); }
static inline Word16 mips_sub(Word16 a, Word16 b) { return mips_sat16((Word32)a - b); }

static inline Word16 mips_mult(Word16 a, Word16 b)
{
	return mips_sat16(((Word32)a * (Word32)b) >> 15);
}

static inline Word16 mips_mult_r(Word16 a, Word16 b)
{
	return mips_sat16(((Word32)a * (Word32)b + 0x4000) >> 15);
}

static inline Word16 mips_round_fx(Word32 x)
{
	return (Word16)(mips_L_add(x, 0x8000) >> 16);
}

static inline Word32 mips_L_shl(Word32 x, Word16 n);

static inline Word32 mips_L_shr(Word32 x, Word16 n)
{
	if (n < 0)
		return mips_L_shl(x, (Word16)(n < -32 ? 32 : -n));
	return n >= 31 ? (x < 0 ? -1 : 0) : x >> n;
}

static inline Word32 mips_L_shl(Word32 x, Word16 n)
{
	if (n <= 0)
		return n < -32 ? (x < 0 ? -1 : 0) : (-n >= 31 ? (x < 0 ? -1 : 0) : x >> -n);
	if (n < 31) {
		Word32 r = __builtin_mips_shll_s_w(x, n);

		if ((r >> n) != x)
			Overflow = 1;
		return r;
	}
	/* rare: the reference loop's exact edge cases */
	return L_shl(x, n);
}

static inline Word16 mips_shl(Word16 x, Word16 n);

static inline Word16 mips_shr(Word16 x, Word16 n)
{
	if (n < 0)
		return mips_shl(x, (Word16)(n < -16 ? 16 : -n));
	return n >= 15 ? (x < 0 ? -1 : 0) : (Word16)(x >> n);
}

static inline Word16 mips_shl(Word16 x, Word16 n)
{
	if (n < 0) {
		n = n < -16 ? 16 : -n;
		return n >= 15 ? (x < 0 ? -1 : 0) : (Word16)(x >> n);
	}
	if (n > 15) {
		if (x == 0)
			return 0;
		Overflow = 1;
		return x > 0 ? MAX_16 : MIN_16;
	}
	return mips_sat16((Word32)x * ((Word32)1 << n));
}

static inline Word16 mips_norm_l(Word32 x)
{
	UWord32 u = (UWord32)(x ^ (x >> 31));

	if (x == 0)
		return 0;
	if (u == 0)
		return 31;
	return (Word16)(__builtin_clz(u) - 1);
}

static inline Word16 mips_norm_s(Word16 x)
{
	UWord32 u = (UWord32)((Word32)x ^ ((Word32)x >> 31));

	if (x == 0)
		return 0;
	if (u == 0)
		return 15;
	return (Word16)(__builtin_clz(u) - 17);
}

#define L_add(a, b)      mips_L_add(a, b)
#define L_sub(a, b)      mips_L_sub(a, b)
#define L_mult(a, b)     mips_L_mult(a, b)
#define L_mac(c, a, b)   mips_L_mac(c, a, b)
#define L_msu(c, a, b)   mips_L_msu(c, a, b)
#define L_mac0(c, a, b)  mips_L_mac0(c, a, b)
#define L_msu0(c, a, b)  mips_L_msu0(c, a, b)
#define add(a, b)        mips_add(a, b)
#define sub(a, b)        mips_sub(a, b)
#define mult(a, b)       mips_mult(a, b)
#define mult_r(a, b)     mips_mult_r(a, b)
#define round_fx(x)      mips_round_fx(x)
#define L_shl(x, n)      mips_L_shl(x, n)
#define L_shr(x, n)      mips_L_shr(x, n)
#define shl(x, n)        mips_shl(x, n)
#define shr(x, n)        mips_shr(x, n)
#define norm_l(x)        mips_norm_l(x)
#define norm_s(x)        mips_norm_s(x)

#endif
#endif
