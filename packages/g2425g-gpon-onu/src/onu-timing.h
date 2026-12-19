/* SPDX-License-Identifier: GPL-2.0-only */
/*
 * Nokia G-2425G GPON ONU: the upstream timing arithmetic of gpon-onu-hw.c,
 * kept free of hardware access so the host tests in ../test can check it.
 *
 *  - onu_eqd_o5_stock(): how stock ploam_eqd_adjustment() (xpon.ko) turns
 *    a Ranging_Time in O5 into the MAC byte delay (G_EQD) and the PHY bit
 *    delay, given the MAC TX sync offset (MAC 0x35c bits 1:0).
 *  - onu_eqd_split(): how the O4 Ranging_Time is written (byte part to
 *    G_EQD, bit part to the PHY); trial o5_eqd_mode=1 uses it in O5 too.
 *  - onu_psync_fine(): stock gpon_detect_phy_ready(): the internal delay
 *    fine tune follows the PHY psync-to-SOF delay (PHY 0x2d4 bits 15:0),
 *    by half its change since the first O5, when it moved by less than 16.
 *  - onu_int_delay_trial(): the probed internal delay plus a trial offset,
 *    clamped to the 12-bit DBG_DLY field.
 */
#ifndef G2425G_ONU_TIMING_H
#define G2425G_ONU_TIMING_H

#include "onu-compat.h"

#define ONU_INT_DELAY_MAX	0xfffU	/* DBG_DLY[27:16] */
#define ONU_PSYNC_MAX_DIFF	16	/* stock: |diff| < 16 */

static inline void onu_eqd_split(u32 eqd, u32 *byte_delay, u32 *bit_delay)
{
	*byte_delay = eqd & ~7U;
	*bit_delay = eqd & 7U;
}

/* stock ploam_eqd_adjustment(), the same arithmetic */
static inline void onu_eqd_o5_stock(u32 *byte_delay, u32 *bit_delay,
				    u32 sync, int delta)
{
	int K, A, B, a;

	if (!delta)
		return;
	sync &= 3;
	if (delta > 0) {
		K = delta + (int)*bit_delay;
		A = K >> 3;
		B = K & 7;
		a = (((int)sync + (A & 3)) <= 3 ? 0 : 8) + (A - (A & 3)) - (A & 3);
		*byte_delay += (u32)(a << 3);
	} else {
		K = -delta - (int)*bit_delay;
		A = K > 0 ? (K >> 3) + ((K & 7) ? 1 : 0) : 0;
		B = (A << 3) - K;
		a = ((int)sync >= (A & 3) ? 0 : 8) + (A - (A & 3)) - (A & 3);
		*byte_delay -= (u32)(a << 3);
	}
	*bit_delay = (u32)B & 7;
}

/*
 * The fine tune for psync-to-SOF @now against @first (noted at the first
 * O5 with fine tune @fine_first). False, and *fine untouched, when the
 * change is 16 or more, as stock.
 */
static inline bool onu_psync_fine(u32 fine_first, u32 first, u32 now, u32 *fine)
{
	int diff = (int)(now & 0xffff) - (int)(first & 0xffff);
	int v;

	if (diff <= -ONU_PSYNC_MAX_DIFF || diff >= ONU_PSYNC_MAX_DIFF)
		return false;
	v = (int)fine_first + diff / 2;	/* C division: toward zero, as stock */
	*fine = v < 0 ? 0 : v > 0xff ? 0xff : (u32)v;
	return true;
}

static inline u32 onu_int_delay_trial(u32 probed, int adj)
{
	long v = (long)probed + adj;

	return v < 0 ? 0 : v > (long)ONU_INT_DELAY_MAX ? ONU_INT_DELAY_MAX : (u32)v;
}

#endif /* G2425G_ONU_TIMING_H */
