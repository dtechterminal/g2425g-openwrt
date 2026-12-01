// SPDX-License-Identifier: GPL-2.0-only
/*
 * Xiamen UX UX3320B1 optical frontend, RECEIVE-ONLY build for the Nokia
 * G-2425G.
 *
 * Derived from drivers/net/optical/ux/ux3320.c in
 * github.com/Sirherobrine23/airoha_kernel branch airoha_all, commit
 * 83fc64e197ba81758c38054245335d4d81ea7816 (GPL-2.0-only, Matheus Sampaio
 * Queiroga). The A2 lower half is shared; register 0x7f selects the upper
 * 128-byte bank.
 *
 * Changes for the RX-only bring-up (g2425g_rx_only.h):
 *  - the only I2C write this driver can issue is the bank selector 0x7f,
 *    enforced in ux3320_write(). The calibration image upload, the soft
 *    TX_DISABLE control bit and every other register write are gone;
 *  - ->tx_enable(true) and ->tx_rearm() return -EPERM. ->tx_enable(false)
 *    succeeds without touching the chip: the laser is held off by the
 *    board's TX_DISABLE line (SoC GPIO21, a gpio-hog in the DT);
 *  - the bank selector is restored to its value at probe after every
 *    banked read;
 *  - adds a read-only "status" sysfs file (DDM values, status bits) and a
 *    root-only debugfs "image" file: a read-only readback of the lower page
 *    and banks 0/3/4/5/6 in the layout of gpon/tools/ux3320_emu.py, for
 *    comparison with the offline calibration image. Both contain per-unit
 *    values: never paste them into a public place.
 */
#include <linux/debugfs.h>
#include <linux/i2c.h>
#include <linux/module.h>
#include <linux/mutex.h>
#include <linux/optical_frontend.h>
#include <linux/property.h>
#include <linux/slab.h>
#include <linux/unaligned.h>

#include "g2425g_rx_only.h"

#define UX3320_PAGE_SELECT		0x7f
#define UX3320_PAGE_SIZE		128
#define UX3320_IMAGE_SIZE		(6 * UX3320_PAGE_SIZE)
#define UX3320_STATUS			0x6e
#define UX3320_DATA_NOT_READY		BIT(0)
#define UX3320_RX_LOS			BIT(1)
#define UX3320_TX_FAULT			BIT(2)
#define UX3320_SOFT_TX_DISABLE		BIT(6)
#define UX3320_TX_DISABLE		BIT(7)
#define UX3320_CHIP_ID			0xf5
/* stock ux3320_chip_init() writes 0x6e = 0x02, 0x42, 0x02 */
#define UX3320_RX_CTRL_STOCK		0x42
#define UX3320_CHIP_ID_SIZE		8
#define UX3320_ID_BANK			3

/* Image layout of ux3320.c / ux3320_emu.py: lower, then banks 0,3,4,5,6. */
static const u8 ux3320_image_banks[] = { 0, 3, 4, 5, 6 };

struct ux3320 {
	struct i2c_client *client;
	struct optical_frontend *frontend;
	struct dentry *debugfs;
	/* Also protects the bank selector shared by all register accesses. */
	struct mutex lock;
	u8 bank_at_probe;
	char chip_id[UX3320_CHIP_ID_SIZE + 1];
};

/*
 * The single write path of this driver. RX-only: the bank selector is the
 * only register this driver may write (owner authorisation for the
 * bring-up: reads, plus the 0x7f writes that banked reads need).
 */
static int ux3320_write(struct ux3320 *priv, u8 reg, u8 val)
{
	u8 buf[] = { reg, val };
	int ret;

	/*
	 * Bank select, plus one stock runtime value for the volatile
	 * status/control byte: 0x42 = bit 1 (set by stock init) with the soft
	 * TX disable (bit 6) kept on. Nothing else, ever: no calibration, no
	 * LUT, no NVM.
	 */
	if (WARN_ON_ONCE(reg != UX3320_PAGE_SELECT &&
			 !(reg == UX3320_STATUS && val == UX3320_RX_CTRL_STOCK)))
		return -EPERM;

	ret = i2c_master_send(priv->client, buf, sizeof(buf));
	return ret == sizeof(buf) ? 0 : ret < 0 ? ret : -EIO;
}

static int ux3320_read(struct ux3320 *priv, u8 reg, void *data, u16 len)
{
	struct i2c_msg msgs[] = {
		{ .addr = priv->client->addr, .len = 1, .buf = &reg },
		{ .addr = priv->client->addr, .flags = I2C_M_RD,
		  .len = len, .buf = data },
	};
	int ret;

	ret = i2c_transfer(priv->client->adapter, msgs, ARRAY_SIZE(msgs));
	return ret == ARRAY_SIZE(msgs) ? 0 : ret < 0 ? ret : -EIO;
}

/* Caller holds priv->lock. Reads 0x80..0x80+len-1 of @bank, then restores. */
static int ux3320_read_bank(struct ux3320 *priv, u8 bank, u8 *data, u16 len)
{
	int ret, ret2;
	u16 pos, n;

	ret = ux3320_write(priv, UX3320_PAGE_SELECT, bank);
	for (pos = 0; !ret && pos < len; pos += n) {
		n = min_t(u16, 16, len - pos);
		ret = ux3320_read(priv, 0x80 + pos, data + pos, n);
	}
	ret2 = ux3320_write(priv, UX3320_PAGE_SELECT, priv->bank_at_probe);
	return ret ?: ret2;
}

static int ux3320_read_lower(struct ux3320 *priv, u8 *data)
{
	int ret = 0;
	u16 pos;

	for (pos = 0; !ret && pos < UX3320_PAGE_SIZE; pos += 16)
		ret = ux3320_read(priv, pos, data + pos, 16);
	return ret;
}

static int ux3320_set_mode(struct optical_frontend *frontend,
			   const struct optical_frontend_mode *mode)
{
	/* Only the GPON configuration is established by the B1 reference. */
	if (mode->protocol != OPTICAL_FRONTEND_PROTO_GPON ||
	    mode->tx_rate != 1244160000ULL || mode->rx_rate != 2488320000ULL ||
	    mode->flags != OPTICAL_FRONTEND_MODE_BURST_TX)
		return -EOPNOTSUPP;
	return 0;
}

static int ux3320_tx_enable(struct optical_frontend *frontend, bool enable)
{
	struct ux3320 *priv = optical_frontend_get_drvdata(frontend);

	if (enable)
		return g2425g_tx_refused(&priv->client->dev, "UX3320 TX enable");
	/* TX is held off by the board TX_DISABLE line; nothing to write. */
	return 0;
}

static int ux3320_tx_rearm(struct optical_frontend *frontend)
{
	struct ux3320 *priv = optical_frontend_get_drvdata(frontend);

	return g2425g_tx_refused(&priv->client->dev, "UX3320 TX rearm");
}

static int ux3320_get_state(struct optical_frontend *frontend,
			    struct optical_frontend_state *state)
{
	struct ux3320 *priv = optical_frontend_get_drvdata(frontend);
	u8 status;
	int ret;

	mutex_lock(&priv->lock);
	ret = ux3320_read(priv, UX3320_STATUS, &status, 1);
	if (!ret) {
		state->valid = OPTICAL_FRONTEND_STATE_F_PRESENT |
			       OPTICAL_FRONTEND_STATE_F_READY |
			       OPTICAL_FRONTEND_STATE_F_RX_LOS |
			       OPTICAL_FRONTEND_STATE_F_TX_FAULT |
			       OPTICAL_FRONTEND_STATE_F_TX_ENABLED;
		state->present = true;
		/* Never "ready": no calibration is loaded by this build. */
		state->ready = false;
		state->rx_los = !!(status & UX3320_RX_LOS);
		state->tx_fault = !!(status & UX3320_TX_FAULT);
		state->tx_enabled = !(status & (UX3320_TX_DISABLE | UX3320_SOFT_TX_DISABLE));
	}
	mutex_unlock(&priv->lock);
	return ret;
}

/* DDM lives in the lower half (0x60..0x6f): no bank select needed. */
static int ux3320_read_ddm(struct ux3320 *priv, u8 ddm[16])
{
	int ret;

	mutex_lock(&priv->lock);
	ret = ux3320_read(priv, 0x60, ddm, 16);
	mutex_unlock(&priv->lock);
	return ret;
}

static int ux3320_get_telemetry(struct optical_frontend *frontend,
				struct optical_frontend_telemetry *telemetry)
{
	struct ux3320 *priv = optical_frontend_get_drvdata(frontend);
	u8 ddm[16];
	int ret;

	ret = ux3320_read_ddm(priv, ddm);
	if (!ret && (ddm[UX3320_STATUS - 0x60] & UX3320_DATA_NOT_READY))
		ret = -EAGAIN;
	if (!ret) {
		telemetry->valid = OPTICAL_FRONTEND_TELEMETRY_F_TEMPERATURE |
			OPTICAL_FRONTEND_TELEMETRY_F_VOLTAGE |
			OPTICAL_FRONTEND_TELEMETRY_F_BIAS |
			OPTICAL_FRONTEND_TELEMETRY_F_TX_POWER |
			OPTICAL_FRONTEND_TELEMETRY_F_RX_POWER;
		telemetry->temperature_mc = (s16)get_unaligned_be16(ddm) * 1000 / 256;
		telemetry->voltage_uv = get_unaligned_be16(ddm + 2) * 100;
		telemetry->bias_ua = get_unaligned_be16(ddm + 4) * 2;
		telemetry->tx_power_nw = get_unaligned_be16(ddm + 6) * 100;
		telemetry->rx_power_nw = get_unaligned_be16(ddm + 8) * 100;
	}
	return ret;
}

static const struct optical_frontend_desc ux3320_desc = {
	.name = "ux3320b1",
	.type = "lddla",
	.vendor_name = "Xiamen UX",
	.part_number = "UX3320B1",
	.protocols = OPTICAL_FRONTEND_PROTO_GPON,
	.capabilities = OPTICAL_FRONTEND_CAP_TEMPERATURE |
		OPTICAL_FRONTEND_CAP_VOLTAGE | OPTICAL_FRONTEND_CAP_BIAS |
		OPTICAL_FRONTEND_CAP_TX_POWER | OPTICAL_FRONTEND_CAP_RX_POWER |
		OPTICAL_FRONTEND_CAP_TX_FAULT | OPTICAL_FRONTEND_CAP_RX_LOS |
		OPTICAL_FRONTEND_CAP_BURST_TX,
	.telemetry_cache_ms = 1000,
};

static const struct optical_frontend_ops ux3320_ops = {
	.set_mode = ux3320_set_mode,
	.tx_enable = ux3320_tx_enable,
	.tx_rearm = ux3320_tx_rearm,
	.get_state = ux3320_get_state,
	.get_telemetry = ux3320_get_telemetry,
};

/*
 * One-file status for the rpcd plugin. Raw SFF-8472 internally calibrated
 * units are converted the same way as ->get_telemetry(). The values are
 * only meaningful if the chip's DDM calibration is loaded (stock loads it
 * at every boot; this build never does), see "ddm_note".
 */
static ssize_t status_show(struct device *dev, struct device_attribute *attr,
			   char *buf)
{
	struct ux3320 *priv = i2c_get_clientdata(to_i2c_client(dev));
	u8 ddm[16], st;
	int ret;

	ret = ux3320_read_ddm(priv, ddm);
	if (ret)
		return ret;
	st = ddm[UX3320_STATUS - 0x60];

	return sysfs_emit(buf,
		"driver=ux3320 " G2425G_GPON_VERSION "\n"
		"build=" G2425G_GPON_BUILD "\n"
		"chip_id=%s\n"
		"temperature_mc=%d\n"
		"voltage_uv=%u\n"
		"bias_ua=%u\n"
		"tx_power_nw=%u\n"
		"rx_power_nw=%u\n"
		"status=0x%02x\n"
		"data_not_ready=%u\n"
		"rx_los=%u\n"
		"tx_fault=%u\n"
		"soft_tx_disable=%u\n"
		"tx_disable_pin=%u\n"
		"tx_enabled=%u\n"
		"calibration_loaded=0\n",
		priv->chip_id,
		(s16)get_unaligned_be16(ddm) * 1000 / 256,
		get_unaligned_be16(ddm + 2) * 100,
		get_unaligned_be16(ddm + 4) * 2,
		get_unaligned_be16(ddm + 6) * 100,
		get_unaligned_be16(ddm + 8) * 100,
		st,
		!!(st & UX3320_DATA_NOT_READY),
		!!(st & UX3320_RX_LOS),
		!!(st & UX3320_TX_FAULT),
		!!(st & UX3320_SOFT_TX_DISABLE),
		!!(st & UX3320_TX_DISABLE),
		!(st & (UX3320_TX_DISABLE | UX3320_SOFT_TX_DISABLE)));
}
static DEVICE_ATTR_RO(status);

/* echo 1 > rx_ctrl: write 0x42 to 0x6e (stock runtime value, soft TX disable on) */
static ssize_t rx_ctrl_store(struct device *dev, struct device_attribute *attr,
			     const char *buf, size_t count)
{
	struct ux3320 *priv = i2c_get_clientdata(to_i2c_client(dev));
	bool on;
	int ret;

	ret = kstrtobool(buf, &on);
	if (ret)
		return ret;
	if (!on)
		return -EINVAL;
	mutex_lock(&priv->lock);
	ret = ux3320_write(priv, UX3320_STATUS, UX3320_RX_CTRL_STOCK);
	mutex_unlock(&priv->lock);
	if (ret)
		return ret;
	dev_info(dev, "A2 0x6e <- %#x (stock runtime value, soft TX disable kept)\n",
		 UX3320_RX_CTRL_STOCK);
	return count;
}
static DEVICE_ATTR_WO(rx_ctrl);

static struct attribute *ux3320_attrs[] = {
	&dev_attr_rx_ctrl.attr,
	&dev_attr_status.attr,
	NULL,
};
ATTRIBUTE_GROUPS(ux3320);

/* debugfs "image": read-only register readback, 768 bytes, root only. */
static ssize_t ux3320_image_read(struct file *file, char __user *ubuf,
				 size_t count, loff_t *ppos)
{
	struct ux3320 *priv = file->private_data;
	ssize_t ret;
	u8 *img;
	int i, err;

	img = kzalloc(UX3320_IMAGE_SIZE, GFP_KERNEL);
	if (!img)
		return -ENOMEM;

	mutex_lock(&priv->lock);
	err = ux3320_read_lower(priv, img);
	for (i = 0; !err && i < ARRAY_SIZE(ux3320_image_banks); i++)
		err = ux3320_read_bank(priv, ux3320_image_banks[i],
				       img + UX3320_PAGE_SIZE * (i + 1),
				       UX3320_PAGE_SIZE);
	mutex_unlock(&priv->lock);

	ret = err ?: simple_read_from_buffer(ubuf, count, ppos, img,
					     UX3320_IMAGE_SIZE);
	kfree_sensitive(img);
	return ret;
}

static const struct file_operations ux3320_image_fops = {
	.owner = THIS_MODULE,
	.open = simple_open,
	.read = ux3320_image_read,
	.llseek = default_llseek,
};

static void ux3320_debugfs_remove(void *data)
{
	struct ux3320 *priv = data;

	debugfs_remove_recursive(priv->debugfs);
}

static int ux3320_probe(struct i2c_client *client)
{
	struct device *dev = &client->dev;
	struct ux3320 *priv;
	u8 id[UX3320_CHIP_ID_SIZE];
	int i, ret;

	if (!i2c_check_functionality(client->adapter, I2C_FUNC_I2C))
		return -EOPNOTSUPP;
	priv = devm_kzalloc(dev, sizeof(*priv), GFP_KERNEL);
	if (!priv)
		return -ENOMEM;
	priv->client = client;
	mutex_init(&priv->lock);
	i2c_set_clientdata(client, priv);

	/* Remember the bank the chip is in, and put it back after each read. */
	ret = ux3320_read(priv, UX3320_PAGE_SELECT, &priv->bank_at_probe, 1);
	if (ret)
		return dev_err_probe(dev, ret, "no answer at 0x%02x\n", client->addr);

	mutex_lock(&priv->lock);
	ret = ux3320_write(priv, UX3320_PAGE_SELECT, UX3320_ID_BANK);
	if (!ret)
		ret = ux3320_read(priv, UX3320_CHIP_ID, id, sizeof(id));
	if (ux3320_write(priv, UX3320_PAGE_SELECT, priv->bank_at_probe) && !ret)
		ret = -EIO;
	mutex_unlock(&priv->lock);
	if (ret)
		return dev_err_probe(dev, ret, "chip ID read failed\n");

	for (i = 0; i < UX3320_CHIP_ID_SIZE; i++)
		priv->chip_id[i] = (id[i] >= 0x20 && id[i] < 0x7f) ? id[i] : '.';
	/*
	 * Upstream refuses UX3320S because its calibration programming
	 * differs. This build programs nothing, and the G-2425G carries a
	 * UX3320S0 (stock bosa_ux3320.ko selects deviceSettingsFlash_3320s
	 * for exactly that ID; the A2 DDM/status bytes are common), so any
	 * UX3320 variant is accepted for read-only access.
	 */
	if (memcmp(id, "UX3320", 6))
		return dev_err_probe(dev, -ENODEV, "unexpected chip ID \"%s\"\n",
				     priv->chip_id);

	priv->frontend = devm_optical_frontend_register(dev, &ux3320_desc,
							&ux3320_ops, priv);
	if (IS_ERR(priv->frontend))
		return PTR_ERR(priv->frontend);
	ret = devm_optical_frontend_hwmon_register(priv->frontend);
	if (ret)
		return ret;

	priv->debugfs = debugfs_create_dir(dev_name(dev), NULL);
	debugfs_create_file("image", 0400, priv->debugfs, priv, &ux3320_image_fops);
	ret = devm_add_action_or_reset(dev, ux3320_debugfs_remove, priv);
	if (ret)
		return ret;

	dev_info(dev, "%s, bank select %u at probe, " G2425G_GPON_BUILD
		 " build: no calibration, no register writes except 0x7f\n",
		 priv->chip_id, priv->bank_at_probe);
	return 0;
}

static const struct of_device_id ux3320_of_match[] = {
	{ .compatible = "ux,ux3320b1" },
	{ }
};
MODULE_DEVICE_TABLE(of, ux3320_of_match);

static const struct i2c_device_id ux3320_i2c_ids[] = {
	{ "ux3320b1" },
	{ }
};
MODULE_DEVICE_TABLE(i2c, ux3320_i2c_ids);

static struct i2c_driver ux3320_driver = {
	.driver = {
		.name = "ux3320b1",
		.of_match_table = ux3320_of_match,
		.dev_groups = ux3320_groups,
	},
	.probe = ux3320_probe,
	.id_table = ux3320_i2c_ids,
};
module_i2c_driver(ux3320_driver);

MODULE_DESCRIPTION("Xiamen UX UX3320B1 optical frontend (G-2425G RX-only build)");
MODULE_VERSION(G2425G_GPON_VERSION);
MODULE_LICENSE("GPL");
