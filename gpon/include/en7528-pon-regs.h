/* SPDX-License-Identifier: GPL-2.0-only */
/*
 * EcoNet EN7528 PON register map (GPON MAC, PON PHY/SerDes, SIF I2C master,
 * related SCU bits) for the Nokia G-2425G OpenWrt port.
 *
 * Clean-room facts only: register OFFSETS and NAMES, recovered from
 *   - the register-dump format strings inside the stock xpon.ko
 *     ("0x40B4: Vendor-specific serial number ..."), and the absolute
 *     addresses its debug printers use ("DBG_TX_GEM_CNT (0xBFB6430C)");
 *   - lui/ori/lw address constants in stock phy.ko, sif.ko, qdma_wan.ko
 *     (gpon/tools/mmio_consts.py);
 *   - the upstream GPL pinctrl-en7528.c (RG_PON_I2C_MODE bit names).
 * No vendor source was copied. Bit-level layouts are NOT known unless a
 * comment says so. Tag legend: [V] seen in a stock binary or in GPL source,
 * [I] inferred.
 *
 * Every block here may be clock-gated or held in reset until the SCU
 * releases it. Reading a gated block can hang the SoC: never peek these from
 * userspace (devmem) on a running box.
 */
#ifndef EN7528_PON_REGS_H
#define EN7528_PON_REGS_H

/* ------------------------------------------------------------------ */
/* Physical bases                                                      */
/* ------------------------------------------------------------------ */
#define EN7528_SCU_BASE			0x1fb00000	/* [V] DTS system-controller */
#define EN7528_CHIP_SCU_BASE		0x1fa20000	/* [V] DTS chip-scu/pinctrl */
#define EN7528_FE_BASE			0x1fb50000	/* [V] DTS ethernet@1fb50000 */
#define EN7528_QDMA0_BASE		0x1fb54000	/* [I] LAN QDMA, econet-eth */
#define EN7528_QDMA1_BASE		0x1fb55000	/* [V] qdma_wan.ko init_module/qdma_reset */
#define EN7528_GPON_MAC_BASE		0x1fb64000	/* [V] xpon.ko debug strings 0xBFB64xxx */
#define EN7528_GPON_MAC_SIZE		0x1000		/* [I] highest offset seen 0x43C8 */
#define EN7528_EPON_MAC_BASE		0x1fb66000	/* [I] not used on GPON boards */
#define EN7528_PON_PHY_BASE		0x1faf0000	/* [V] phy.ko 0xbfaf01xx..05xx */
#define EN7528_PON_PHY_SIZE		0x0600		/* [I] 0x100..0x5ff used; 0x1faf2000 is PCIe PHY0 */
#define EN7528_SIF0_BASE		0x1fbf8000	/* [V] sif.ko sifBusMap[0] = {1, 0xbfbf8000} */
#define EN7528_SIF1_BASE		0x1fbf8100	/* [V] sif.ko sifBusMap[1] = {0, 0xbfbf8100} (unused) */
#define EN7528_SIF_SIZE			0x100

/* GPON MAC block: the GPON MAC registers live at +0x4000 from 0x1fb60000.
 * xpon.ko ioremaps 0x1fb60000 (gpon_init) and prints 0xBFB64xxx. Offsets
 * below are relative to EN7528_GPON_MAC_BASE (0x1fb64000). */

/* ------------------------------------------------------------------ */
/* GPON MAC  [V] names/offsets from xpon.ko gponDevDumpCsr() strings   */
/* ------------------------------------------------------------------ */
#define GPON_ONU_ID			0x000	/* ONU ID */
#define GPON_ONU_GLB_CFG		0x004	/* ONU global configuration */
#define GPON_INT_STATUS			0x008	/* GPON MAC interrupt status */
#define GPON_INT_ENABLE			0x00c	/* GPON MAC interrupt enable */
#define GPON_TCONT_ALLOC_ID(n)		(0x020 + 4 * ((n) / 2))	/* Alloc-ID of T-CONT n, two per word, 0..15 */
#define GPON_OMCI_GEM_PORT_ID		0x048	/* OMCI GEM port ID */
#define GPON_GEM_TBL_INIT		0x04c	/* GEM table initialisation control */
#define GPON_PLOAMU_FIFO_STS		0x050	/* PLOAMu (upstream) FIFO status */
#define GPON_PLOAMD_FIFO_STS		0x058	/* PLOAMd (downstream) FIFO status */
#define GPON_AES_SF_CNT			0x060	/* superframe counter for AES key change */
#define GPON_AES_ACTIVE_KEY(n)		(0x064 + 4 * (n))	/* n = 0..3 */
#define GPON_AES_SHADOW_KEY(n)		(0x074 + 4 * (n))	/* n = 0..3 */
#define GPON_AES_KEY_SWITCH_SW		0x084	/* AES key switch by software */
#define GPON_PLOH_TIME			0x090	/* physical layer overhead time */
#define GPON_GUARD_BITS			0x094	/* number of guard bits */
#define GPON_PREAMBLE_T12		0x098	/* number of type 1 and type 2 preamble bits */
#define GPON_PREAMBLE_T3		0x09c	/* number of type 3 preamble */
#define GPON_DELIMITER_BITS		0x0a0	/* number of delimiter bits */
#define GPON_PRE_ASSIGNED_DELAY		0x0a4	/* pre-assigned delay */
#define GPON_EQD			0x0a8	/* main path equalisation delay */
#define GPON_ONU_ACT_PARAM		0x0ac	/* ONU activation parameter */
#define GPON_VENDOR_ID			0x0b0	/* Vendor ID (4 ASCII, e.g. "ALCL") */
#define GPON_VSSN			0x0b4	/* vendor-specific serial number (4 bytes) */
#define GPON_SN_ONU_MSG_INFO		0x0b8	/* Serial_Number_ONU message information */
#define GPON_ONU_STATE			0x0bc	/* ONU state in activation (O1..O7) */
#define GPON_TOD_SF_CNT			0x0d0	/* superframe counter for ToD config */
#define GPON_TOD_NEW_SEC		0x0d4
#define GPON_TOD_NEW_NSEC		0x0d8
#define GPON_TOD_CUR_SEC		0x0dc
#define GPON_TOD_CUR_NSEC		0x0e0
#define GPON_TOD_CLK_PERIOD		0x0e4
#define GPON_TX_FCS_TBL_INIT		0x100
#define GPON_MIB_CTRL_STS		0x120
#define GPON_MIB_RD_LO			0x124
#define GPON_MIB_RD_HI			0x128
#define GPON_MIB_WR_LO			0x12c
#define GPON_MIB_WR_HI			0x130
#define GPON_MIB_TBL_INIT		0x134
#define GPON_GEM_IDX_TBL_ACC		0x140	/* GEM port index table access control (MIB) */
#define GPON_GEM_IDX_TBL_STS		0x144
#define GPON_GEM_IDX_TBL_INIT		0x148
#define GPON_MAC_BM_IF_STOP		0x160	/* MAC and buffer-manager interface stop */
#define GPON_FLEX_ONU_CAP		0x200	/* flexible ONU capability setting */
#define GPON_US_PREFETCH_OFS		0x204
#define GPON_INTERNAL_DELAY		0x208
#define GPON_IDLE_GEM_THLD		0x20c
#define GPON_US_NO_MSG(n)		(0x210 + 4 * (n))	/* n = 0..2, "No message" PLOAMu */
#define GPON_US_DYING_GASP_CTRL		0x21c
#define GPON_BWMAP_FILTER_CTRL		0x220
#define GPON_BWMAP_SFIFO_STS		0x224
#define GPON_DBG_GRP0			0x228
#define GPON_DBG_GRP1			0x22c
#define GPON_TXFIFO_MAX_USED		0x230
#define GPON_BWM_GRANT_STS		0x234
#define GPON_BWMAP_BFIFO_STS		0x250
#define GPON_ERR_CTRL			0x260
#define GPON_SW_RDI_CTRL		0x264
#define GPON_RX_GEM_CNT			0x300
#define GPON_RX_ETH_CRC_ERR_CNT		0x304
#define GPON_RX_GTC_CNT			0x308
#define GPON_TX_GEM_CNT			0x30c
#define GPON_TX_BST_CNT			0x310
#define GPON_RX_GEM_HEC_1BIT_CNT	0x330
#define GPON_RX_GEM_HEC_2BIT_CNT	0x334
#define GPON_RX_GEM_HEC_UC_CNT		0x338
#define GPON_DBA_BACKDOOR		0x340
#define GPON_DBA_TOTAL_BUF		0x344
#define GPON_DBA_GREEN			0x348
#define GPON_DBA_YELLOW			0x34c
#define GPON_DBG_SLIGHT_MOD1		0x350
#define GPON_DBG_SLIGHT_MOD2		0x354
#define GPON_DS_SPF_CNT			0x358
#define GPON_TX_SYNC_OFFSET		0x35c
#define GPON_PLOAMD_FILTER_O5		0x360
#define GPON_SW_RESYNC			0x364
#define GPON_GTC_ETH_EXTR		0x368
#define GPON_DS_GTC_EXTR_ETH_HDR	0x36c
#define GPON_US_GTC_EXTR_ETH_HDR	0x370
#define GPON_DS_GTC_EXTR_ETH_CNT	0x374
#define GPON_US_GTC_EXTR_ETH_CNT	0x378
#define GPON_SNIFF_INVLD_GEM_BYTE	0x37c
#define GPON_SNIFF_DBG			0x380
#define GPON_SNIFF_US_INFO_FIFO		0x384
#define GPON_SNIFF_US_STOP_WIN		0x388
#define GPON_SNIFF_TX_DA_SA		0x38c
#define GPON_SNIFF_RX_DA_SA		0x390
#define GPON_SNIFF_TXRX_PID		0x394
#define GPON_SNIFF_GEM_CNT_EN		0x398
#define GPON_SNIFF_TXRX_TPID		0x39c
#define GPON_MAC_SET			0x3a0
#define GPON_PM_SLEEP_CFG		0x3a4	/* power management sleep mode config */
#define GPON_PM_SLEEP_CNT		0x3a8
#define GPON_TX_SYNC_OPT		0x3c0
#define GPON_O3O4_PLOAMU_CTRL		0x3c4	/* O3 and O4 upstream PLOAM control */
#define GPON_TOD_1PPS_WIDTH		0x3c8

/* ------------------------------------------------------------------ */
/* PON PHY / SerDes, relative to EN7528_PON_PHY_BASE (0x1faf0000)       */
/* [V] offset is accessed by the named stock phy.ko function(s);       */
/* names in brackets are our descriptive labels, not vendor names       */
/* except PHYSTA1/XPON_STA/PHYRX_STATUS (seen verbatim in phy.ko).      */
/* ------------------------------------------------------------------ */
#define PONPHY_CDR_CTRL			0x100	/* [CDR] en7571_CDR/mt7570_CDR */
#define PONPHY_FW_READY			0x104	/* [fw/mode] phy_fw_ready, phy_mode_config, phy_event_poll */
#define PONPHY_CTRL			0x108	/* [main ctrl] phy_dev_init, phy_freq_meter, ~74 uses */
#define PONPHY_EVT_STS			0x10c	/* [status] phy_isr, phy_los_handler, phy_ready_handler */
#define PONPHY_EYE_0			0x110	/* "eye register 0x110" */
#define PONPHY_EYE_1			0x118	/* "eye register 0x118" */
#define PONPHY_EYE_2			0x11c	/* "eye register 0x11C" */
#define PONPHY_MODE			0x124	/* phy_gpon_mode, phy_los_handler, epon reset */
#define PONPHY_EYE_3			0x12c	/* "eye register 0x12C" */
#define PONPHY_PHYSTA1			0x130	/* PHYSTA1 [V verbatim] */
#define PONPHY_TRANS_MODEL		0x138	/* en7571/mt7570_trans_model_setting */
#define PONPHY_TX_AMP			0x1a0	/* phy_tx_amp_setting */
#define PONPHY_MODE2			0x1f0	/* phy_mode_config(_for_mac), phy_event_poll */
#define PONPHY_START			0x1f8	/* xpon_phy_start, pon_phy_scu_reset_init */
#define PONPHY_ROGUE_PRBS		0x1fc	/* phy_rogue_prbs_config */
#define PONPHY_GPON_PSYNC		0x20c	/* phy_gpon_psync_setting */
#define PONPHY_PHYRX_STATUS		0x21c	/* PHYRX_STATUS [V verbatim], rx FEC status */
#define PONPHY_CNT_EN			0x230
#define PONPHY_CNT_CLR			0x234	/* bip/fec/frame counters clear+select */
#define PONPHY_RX_FEC_CNT(n)		(0x238 + 4 * (n))	/* n = 0..4 */
#define PONPHY_RX_FRAME_CNT(n)		(0x250 + 4 * (n))	/* n = 0..2 */
#define PONPHY_RX_FEC_CFG		0x268
#define PONPHY_BER_0			0x2a0
#define PONPHY_BER_1			0x2a4
#define PONPHY_BER_2			0x2c4
#define PONPHY_RTD_SOF			0x2d4	/* phy_round_trip_delay_sof */
#define PONPHY_GPON_PREAMBLE		0x400	/* phy_gpon_preamble */
#define PONPHY_GPON_DELIM_GUARD		0x404	/* phy_gpon_delimiter_guard */
#define PONPHY_GPON_EXT_PREAMBLE	0x408	/* phy_gpon_extend_preamble */
#define PONPHY_TX_FEC_STS		0x40c
#define PONPHY_TX_CNT_CLR		0x424	/* tx frame/burst counters */
#define PONPHY_TX_TEST_PATTERN		0x42c	/* phy_tx_test_pattern: NEVER use on a live PON */
#define PONPHY_TX_BYTE_DELAY		0x430	/* phy_byte_delay_manual, phy_tx_fec_manual */
#define PONPHY_TX_FRAME_CNT		0x434
#define PONPHY_TX_BURST_CNT		0x438
#define PONPHY_BER_TIMER_0		0x4a0
#define PONPHY_BER_TIMER_1		0x4a4
#define PONPHY_SCU_RESET		0x580	/* phy_dev_init, pon_phy_scu_reset_init */
#define PONPHY_XPON_STA			0x5e0	/* XPON_STA [V verbatim]: LOS status, tx power cfg */
#define PONPHY_INT_EN			0x5f0	/* phy_int_config/enable/disable */
#define PONPHY_INT_STS			0x5f4	/* phy_isr, phy_los_handler */
#define PONPHY_LOF_STS			0x5f8	/* phy_lof_status */

/* ------------------------------------------------------------------ */
/* SIF I2C master, relative to EN7528_SIF0_BASE (0x1fbf8000)            */
/* [V] offsets from sif.ko doSirmDumpReg (0xbfbf8040..0x8064) and its   */
/* "ctrl0/ctrl1/data0/data1/int enable/int status/int clear" labels.    */
/* Identical to MT7621/MT7628 SM0 layout used by i2c-mt7621.c, so the   */
/* upstream driver is the first thing to try (compatible             */
/* "mediatek,mt7621-i2c").                                              */
/* ------------------------------------------------------------------ */
#define SIF_SM0CFG2			0x28	/* [I] from i2c-mt7621; not in sif.ko dump */
#define SIF_SM0CTL0			0x40
#define SIF_SM0CTL1			0x44
#define SIF_SM0D0			0x50
#define SIF_SM0D1			0x54
#define SIF_PINTEN			0x5c
#define SIF_PINTST			0x60
#define SIF_PINTCL			0x64

/* ------------------------------------------------------------------ */
/* SCU / chip-SCU bits touched by the stock PON stack                   */
/* ------------------------------------------------------------------ */
#define SCU_CHIP_ID			0x064	/* [V] read by sif/phy/xpon/qdma; upper half 0x000a tested by sif.ko */
#define SCU_WAN_CONF			0x070	/* [V] select_xpon_wan(): low 3 bits = WAN mode (GPON/EPON) */
#define SCU_DYING_GASP			0x084	/* [V] xpon_dying_gasp_action/interrupt */
#define SCU_STRAP_284			0x284	/* [V] sif.ko tests bit 9; phy/xpon read it too */
#define SCU_RST_CTRL2			0x830	/* [V] xPON_Phy_Reset, pon_phy_scu_reset_init (TOP_RST_CTRL_SW2 [I]) */
#define SCU_RST_CTRL_834		0x834	/* [V] gpon_dev_init_reset, gponDevResetCtrl */
#define SCU_GPIO_SHARE			0x860	/* [V] phy_dev_init */
#define SCU_PBUS_CTRL			0x92c	/* [V] phy_dev_init */

/* chip-SCU (0x1fa20000) */
#define CHIP_SCU_PON_I2C_MODE		0x15c	/* [V] phy_dev_init ORs in 0x00200001 */
#define   PON_I2C_MODE_GPIO_PON		(1u << 21)	/* [V] pinctrl-en7528.c GPIO_PON_MODE_MASK, pads 17..20 */
#define   PON_I2C_MODE_BIT0		(1u << 0)	/* [I] set by phy_dev_init, not named in pinctrl-en7528.c */

/* ------------------------------------------------------------------ */
/* Board GPIOs (G-2425G), SoC numbering                                 */
/* ------------------------------------------------------------------ */
#define G2425G_GPIO_LED_PON		6	/* [V] led_drv table id 51 */
#define G2425G_GPIO_LED_LOS		7	/* [V] led_drv table id 54 (stock: optical alarm + auth blink) */
#define G2425G_GPIO_BOSA_IN		18	/* [V] bosa_ux3320 reads logical pin 10; input in stock snapshot */
#define G2425G_GPIO_OPT_TXDIS		21	/* [V] logical 73 = "OPT_TXDIS_GPIO" (down_bosa_tx.sh: write 1 = TX off);
						 * [I] SoC GPIO 21 via gpio_mgr; output-low in stock snapshot */
#define G2425G_UX3320_I2C_ADDR		0x51	/* [V] bosa_ux3320 i2c_init(0x51) */

#endif /* EN7528_PON_REGS_H */
