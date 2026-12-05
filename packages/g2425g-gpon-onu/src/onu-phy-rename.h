/* SPDX-License-Identifier: GPL-2.0-only */
/*
 * G-2425G GPON ONU variant: the PHY core of this package exports the same
 * functions as the RX-only phy-airoha-xpon.ko of package g2425g-gpon. They
 * are renamed here (force-included by Kbuild into every object of this
 * package) so that:
 *  - the two packages never export the same symbol (modpost would warn,
 *    and only one copy could be loaded);
 *  - gpon-onu.ko can only link against the ONU PHY, never against the
 *    RX-only PHY, which refuses every upstream path.
 */
#ifndef G2425G_ONU_PHY_RENAME_H
#define G2425G_ONU_PHY_RENAME_H

#define airoha_xpon_phy_read			g2425g_onu_phy_read
#define airoha_xpon_phy_write			g2425g_onu_phy_write
#define airoha_xpon_phy_rmw			g2425g_onu_phy_rmw
#define airoha_xpon_phy_set_xgspon_profile	g2425g_onu_phy_set_xgspon_profile
#define airoha_xpon_phy_run			g2425g_onu_phy_run
#define airoha_xpon_phy_get_link_state		g2425g_onu_phy_get_link_state
#define airoha_xpon_phy_take_gpon_bip		g2425g_onu_phy_take_gpon_bip
#define airoha_xpon_phy_get_gpon_rx_counters	g2425g_onu_phy_get_gpon_rx_counters
#define airoha_xpon_phy_get_gpon_tx_counters	g2425g_onu_phy_get_gpon_tx_counters
#define airoha_xpon_phy_set_tx_calibration_mode	g2425g_onu_phy_set_tx_calibration_mode
#define airoha_xpon_phy_get_gpon_fec_status	g2425g_onu_phy_get_gpon_fec_status
#define airoha_xpon_phy_set_gpon_overhead	g2425g_onu_phy_set_gpon_overhead
#define airoha_xpon_phy_set_gpon_extended_preamble g2425g_onu_phy_set_gpon_extended_preamble
#define airoha_xpon_phy_set_gpon_bit_delay	g2425g_onu_phy_set_gpon_bit_delay
#define airoha_xpon_phy_set_gpon_oper_state	g2425g_onu_phy_set_gpon_oper_state
#define airoha_xpon_phy_set_tx_gpio		g2425g_onu_phy_set_tx_gpio
#define airoha_xpon_phy_set_tx_enable		g2425g_onu_phy_set_tx_enable
#define airoha_xpon_phy_set_vcc_enabled		g2425g_onu_phy_set_vcc_enabled
#define econet_xpon_phy_counter_clear		g2425g_onu_phy_counter_clear
#define econet_xpon_phy_counter_init		g2425g_onu_phy_counter_init
#define airoha_xpon_phy_probe			g2425g_onu_phy_probe
#define airoha_xpon_phy_shutdown		g2425g_onu_phy_shutdown

/* driver name of phy-xpon-en7528-onu.c, checked by gpon-onu.ko */
#define G2425G_ONU_PHY_DRIVER			"airoha-en7528-xpon-phy-onu"

#endif /* G2425G_ONU_PHY_RENAME_H */
