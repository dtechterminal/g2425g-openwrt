/* SPDX-License-Identifier: GPL-2.0-only */
/*
 * G-2425G GPON ONU: PHY core exports that only this package has (the
 * RX-only phy-airoha-xpon.ko of package g2425g-gpon does not), so they are
 * not in the shared <linux/phy/phy-airoha-xpon.h> and need no rename.
 */
#ifndef G2425G_ONU_PHY_EXTRA_H
#define G2425G_ONU_PHY_EXTRA_H

#include <linux/types.h>

struct phy;

/*
 * Read-only: the GPON psync-to-SOF delay, PHY 0x2d4 bits 15:0 (stock
 * phy.ko phy_round_trip_delay_sof(), get command 0x801e, which xpon.ko
 * gpon_detect_phy_ready() uses for its fine tune).
 */
int g2425g_onu_phy_get_gpon_psync_sof(struct phy *phy, u32 *val);

#endif /* G2425G_ONU_PHY_EXTRA_H */
