// SPDX-License-Identifier: GPL-2.0-only
/*
 * Xiamen UX UX3320 optics controller, Nokia G-2425G GPON ONU variant.
 *
 * Derived from drivers/net/optical/ux/ux3320.c in
 * github.com/Sirherobrine23/airoha_kernel branch airoha_all, commit
 * 83fc64e197ba81758c38054245335d4d81ea7816 (GPL-2.0-only, Matheus Sampaio
 * Queiroga), by way of the RX-only ux3320.c of package g2425g-gpon. The A2
 * lower half is shared; 0x7f selects the upper 128-byte bank.
 *
 * What this variant may write, and nothing else (ux3320_onu_write()):
 *  - the bank selector 0x7f (restored after every banked read);
 *  - A2 0x6e = 0x42 (soft TX disable on) or 0x02 (off): the two values
 *    stock ux3320_chip_init() writes there.
 * It never writes laser calibration: no bank 3 calibration words, no
 * bias/modulation LUT (banks 4/5), no APC/closed-loop registers, no lower
 * page threshold, no NVM. The transmitter setup it runs with is the one
 * stock firmware left in the chip's volatile registers before a warm
 * reboot into OpenWrt; g2425g_ux3320_tx_calibrated() checks, read-only,
 * that it is there.
 *
 * Mutually exclusive with ux3320.ko (both bind "ux,ux3320b1"): the helper
 * unloads one before loading the other. The receive-side init (rx_init)
 * stays in the RX-only driver. No hwmon/optical_frontend registration: the
 * consumer is gpon-onu.ko, through the exported functions below.
 */
#include <linux/i2c.h>
#include <linux/module.h>
#include <linux/mutex.h>
#include <linux/of.h>
#include <linux/slab.h>
#include <linux/unaligned.h>

#include "g2425g_onu.h"
#include "ux3320-onu.h"

#define UX3320_PAGE_SELECT		0x7f
#define UX3320_STATUS			0x6e
#define UX3320_DATA_NOT_READY		BIT(0)
#define UX3320_RX_LOS			BIT(1)
#define UX3320_TX_FAULT			BIT(2)
#define UX3320_SOFT_TX_DISABLE		BIT(6)
#define UX3320_TX_DISABLE		BIT(7)
#define UX3320_CTRL_TX_OFF		0x42	/* stock: soft TX disable on */
#define UX3320_CTRL_TX_ON		0x02	/* stock: soft TX disable off */
#define UX3320_CHIP_ID			0xf5
#define UX3320_CHIP_ID_SIZE		8
#define UX3320_ID_BANK			3
#define UX3320_LUT_LEN			105	/* 0x80..0xe8, banks 4 and 5 */

/* calibrated: at least this many non-zero bytes (blank chip: none) */
#define UX3320_CAL_MIN_LUT		52
#define UX3320_CAL_MIN_BANK0		8
#define UX3320_CAL_MIN_BANK3		4

struct g2425g_ux3320 {
	struct i2c_client *client;
	struct mutex lock;	/* register access and the bank selector */
	u8 bank_at_probe;
	u32 tx_ctrl_writes;
	char chip_id[UX3320_CHIP_ID_SIZE + 1];
};

static struct i2c_driver ux3320_onu_driver;

/* stock per-unit TX calibration registers in bank 3 (gpon.md 12.9.1) */
static bool ux3320_bank3_cal_reg(u8 reg)
{
	switch (reg) {
	case 0x83:
	case 0x95:
	case 0x9d:
	case 0xa8 ... 0xb3:
	case 0xb6 ... 0xb7:
	case 0xbc ... 0xc9:
	case 0xce ... 0xcf:
		return true;
	default:
		return false;
	}
}

/* The single write path: bank select, or 0x6e = 0x42 / 0x02. */
static int ux3320_onu_write(struct g2425g_ux3320 *u, u8 reg, u8 val)
{
	u8 buf[] = { reg, val };
	int ret;

	if (WARN_ON_ONCE(reg != UX3320_PAGE_SELECT &&
			 !(reg == UX3320_STATUS &&
			   (val == UX3320_CTRL_TX_OFF || val == UX3320_CTRL_TX_ON))))
		return -EPERM;
	ret = i2c_master_send(u->client, buf, sizeof(buf));
	return ret == sizeof(buf) ? 0 : ret < 0 ? ret : -EIO;
}

static int ux3320_onu_read(struct g2425g_ux3320 *u, u8 reg, void *data, u16 len)
{
	struct i2c_msg msgs[] = {
		{ .addr = u->client->addr, .len = 1, .buf = &reg },
		{ .addr = u->client->addr, .flags = I2C_M_RD, .len = len, .buf = data },
	};
	int ret = i2c_transfer(u->client->adapter, msgs, ARRAY_SIZE(msgs));

	return ret == ARRAY_SIZE(msgs) ? 0 : ret < 0 ? ret : -EIO;
}

/* Caller holds u->lock. Reads 0x80..0x80+len-1 of @bank, then restores. */
static int ux3320_onu_read_bank(struct g2425g_ux3320 *u, u8 bank, u8 *data, u16 len)
{
	int ret, ret2;
	u16 pos, n;

	ret = ux3320_onu_write(u, UX3320_PAGE_SELECT, bank);
	for (pos = 0; !ret && pos < len; pos += n) {
		n = min_t(u16, 16, len - pos);
		ret = ux3320_onu_read(u, 0x80 + pos, data + pos, n);
	}
	ret2 = ux3320_onu_write(u, UX3320_PAGE_SELECT, u->bank_at_probe);
	return ret ?: ret2;
}

static void ux3320_onu_decode(const u8 ddm[16], struct g2425g_ux3320_ddm *d)
{
	u8 st = ddm[UX3320_STATUS - 0x60];

	d->status = st;
	d->data_not_ready = st & UX3320_DATA_NOT_READY;
	d->rx_los = st & UX3320_RX_LOS;
	d->tx_fault = st & UX3320_TX_FAULT;
	d->soft_tx_disable = st & UX3320_SOFT_TX_DISABLE;
	d->tx_disable_pin = st & UX3320_TX_DISABLE;
	d->temperature_mc = (s16)get_unaligned_be16(ddm) * 1000 / 256;
	d->voltage_uv = get_unaligned_be16(ddm + 2) * 100;
	d->bias_ua = get_unaligned_be16(ddm + 4) * 2;
	d->tx_power_uw = get_unaligned_be16(ddm + 6) / 10;
	d->rx_power_nw = get_unaligned_be16(ddm + 8) * 100;
}

int g2425g_ux3320_read_ddm(struct g2425g_ux3320 *u, struct g2425g_ux3320_ddm *d)
{
	u8 ddm[16];
	int ret;

	mutex_lock(&u->lock);
	ret = ux3320_onu_read(u, 0x60, ddm, sizeof(ddm));
	mutex_unlock(&u->lock);
	if (!ret)
		ux3320_onu_decode(ddm, d);
	return ret;
}
EXPORT_SYMBOL_GPL(g2425g_ux3320_read_ddm);

/*
 * Soft TX disable (A2 0x6e bit 6) with readback. The board TX_DISABLE line
 * (GPIO21) is the primary laser gate and is driven by gpon-onu.ko; this is
 * the second, chip-side gate.
 */
int g2425g_ux3320_soft_tx_disable(struct g2425g_ux3320 *u, bool disable)
{
	u8 st;
	int ret;

	mutex_lock(&u->lock);
	ret = ux3320_onu_write(u, UX3320_STATUS,
			       disable ? UX3320_CTRL_TX_OFF : UX3320_CTRL_TX_ON);
	if (!ret)
		ret = ux3320_onu_read(u, UX3320_STATUS, &st, 1);
	if (!ret && !!(st & UX3320_SOFT_TX_DISABLE) != disable)
		ret = -EIO;
	if (!ret)
		u->tx_ctrl_writes++;
	mutex_unlock(&u->lock);
	return ret;
}
EXPORT_SYMBOL_GPL(g2425g_ux3320_soft_tx_disable);

/*
 * Read-only check that the chip holds a transmitter setup. Stock firmware
 * loads it into volatile registers at every boot (bank 0 user settings,
 * bank 3 calibration words, bank 4 bias LUT, bank 5 modulation LUT); after
 * a power cycle straight into OpenWrt all of these read zero
 * (notes/research/gpon.md 12.9). Only counts are reported.
 */
int g2425g_ux3320_tx_calibrated(struct g2425g_ux3320 *u, struct g2425g_ux3320_cal *cal)
{
	u8 *buf, st;
	int ret, i;

	memset(cal, 0, sizeof(*cal));
	buf = kzalloc(128, GFP_KERNEL);
	if (!buf)
		return -ENOMEM;

	mutex_lock(&u->lock);
	ret = ux3320_onu_read(u, UX3320_STATUS, &st, 1);
	if (!ret)
		ret = ux3320_onu_read_bank(u, 0, buf, 128);
	for (i = 0; !ret && i < 128; i++)
		cal->bank0_nz += !!buf[i];
	if (!ret)
		ret = ux3320_onu_read_bank(u, 3, buf, 128);
	for (i = 0; !ret && i < 128; i++)
		if (ux3320_bank3_cal_reg(0x80 + i))
			cal->bank3_cal_nz += !!buf[i];
	if (!ret)
		ret = ux3320_onu_read_bank(u, 4, buf, UX3320_LUT_LEN);
	for (i = 0; !ret && i < UX3320_LUT_LEN; i++)
		cal->bank4_nz += !!buf[i];
	if (!ret)
		ret = ux3320_onu_read_bank(u, 5, buf, UX3320_LUT_LEN);
	for (i = 0; !ret && i < UX3320_LUT_LEN; i++)
		cal->bank5_nz += !!buf[i];
	mutex_unlock(&u->lock);
	kfree_sensitive(buf);
	if (ret)
		return ret;

	cal->ok = !(st & (UX3320_DATA_NOT_READY | UX3320_TX_FAULT)) &&
		  cal->bank0_nz >= UX3320_CAL_MIN_BANK0 &&
		  cal->bank3_cal_nz >= UX3320_CAL_MIN_BANK3 &&
		  cal->bank4_nz >= UX3320_CAL_MIN_LUT &&
		  cal->bank5_nz >= UX3320_CAL_MIN_LUT;
	return cal->ok ? 0 : -ENODEV;
}
EXPORT_SYMBOL_GPL(g2425g_ux3320_tx_calibrated);

struct g2425g_ux3320 *g2425g_ux3320_get(struct device_node *np, struct device **devp)
{
	struct i2c_client *client = of_find_i2c_device_by_node(np);
	struct g2425g_ux3320 *u;

	if (!client)
		return ERR_PTR(-EPROBE_DEFER);
	device_lock(&client->dev);
	if (client->dev.driver != &ux3320_onu_driver.driver) {
		device_unlock(&client->dev);
		put_device(&client->dev);
		return ERR_PTR(-EPROBE_DEFER);
	}
	u = i2c_get_clientdata(client);
	device_unlock(&client->dev);
	*devp = &client->dev;
	return u;
}
EXPORT_SYMBOL_GPL(g2425g_ux3320_get);

void g2425g_ux3320_put(struct g2425g_ux3320 *u)
{
	put_device(&u->client->dev);
}
EXPORT_SYMBOL_GPL(g2425g_ux3320_put);

static ssize_t status_show(struct device *dev, struct device_attribute *attr,
			   char *buf)
{
	struct g2425g_ux3320 *u = i2c_get_clientdata(to_i2c_client(dev));
	struct g2425g_ux3320_ddm d;
	int ret = g2425g_ux3320_read_ddm(u, &d);

	if (ret)
		return ret;
	return sysfs_emit(buf,
		"driver=ux3320-onu " G2425G_ONU_VERSION "\n"
		"build=" G2425G_ONU_BUILD "\n"
		"chip_id=%s\n"
		"temperature_mc=%d\n"
		"voltage_uv=%u\n"
		"bias_ua=%u\n"
		"tx_power_uw=%u\n"
		"rx_power_nw=%u\n"
		"status=0x%02x\n"
		"data_not_ready=%u\n"
		"tx_fault=%u\n"
		"soft_tx_disable=%u\n"
		"tx_disable_pin=%u\n"
		"tx_enabled=%u\n"
		"tx_ctrl_writes=%u\n",
		u->chip_id, d.temperature_mc, d.voltage_uv, d.bias_ua,
		d.tx_power_uw, d.rx_power_nw, d.status, d.data_not_ready,
		d.tx_fault, d.soft_tx_disable, d.tx_disable_pin,
		!(d.soft_tx_disable || d.tx_disable_pin), u->tx_ctrl_writes);
}
static DEVICE_ATTR_RO(status);

/* read-only calibration presence check (counts only) */
static ssize_t tx_calibration_show(struct device *dev,
				   struct device_attribute *attr, char *buf)
{
	struct g2425g_ux3320 *u = i2c_get_clientdata(to_i2c_client(dev));
	struct g2425g_ux3320_cal cal;
	int ret = g2425g_ux3320_tx_calibrated(u, &cal);

	if (ret && ret != -ENODEV)
		return ret;
	return sysfs_emit(buf,
		"calibrated=%u\nbank0_nonzero=%u\nbank3_cal_nonzero=%u/33\n"
		"bank4_bias_lut_nonzero=%u/%u\nbank5_mod_lut_nonzero=%u/%u\n",
		cal.ok, cal.bank0_nz, cal.bank3_cal_nz, cal.bank4_nz,
		UX3320_LUT_LEN, cal.bank5_nz, UX3320_LUT_LEN);
}
static DEVICE_ATTR_RO(tx_calibration);

static struct attribute *ux3320_onu_attrs[] = {
	&dev_attr_status.attr,
	&dev_attr_tx_calibration.attr,
	NULL,
};
ATTRIBUTE_GROUPS(ux3320_onu);

static int ux3320_onu_probe(struct i2c_client *client)
{
	struct device *dev = &client->dev;
	struct g2425g_ux3320 *u;
	u8 id[UX3320_CHIP_ID_SIZE];
	int i, ret;

	if (!i2c_check_functionality(client->adapter, I2C_FUNC_I2C))
		return -EOPNOTSUPP;
	u = devm_kzalloc(dev, sizeof(*u), GFP_KERNEL);
	if (!u)
		return -ENOMEM;
	u->client = client;
	mutex_init(&u->lock);
	i2c_set_clientdata(client, u);

	ret = ux3320_onu_read(u, UX3320_PAGE_SELECT, &u->bank_at_probe, 1);
	if (ret)
		return dev_err_probe(dev, ret, "no answer at 0x%02x\n", client->addr);

	mutex_lock(&u->lock);
	ret = ux3320_onu_write(u, UX3320_PAGE_SELECT, UX3320_ID_BANK);
	if (!ret)
		ret = ux3320_onu_read(u, UX3320_CHIP_ID, id, sizeof(id));
	if (ux3320_onu_write(u, UX3320_PAGE_SELECT, u->bank_at_probe) && !ret)
		ret = -EIO;
	mutex_unlock(&u->lock);
	if (ret)
		return dev_err_probe(dev, ret, "chip ID read failed\n");
	for (i = 0; i < UX3320_CHIP_ID_SIZE; i++)
		u->chip_id[i] = (id[i] >= 0x20 && id[i] < 0x7f) ? id[i] : '.';
	if (memcmp(id, "UX3320", 6))
		return dev_err_probe(dev, -ENODEV, "unexpected chip ID \"%s\"\n", u->chip_id);

	/* laser-off at bind: soft TX disable on (GPIO21 is the hog/gpon-onu) */
	ret = g2425g_ux3320_soft_tx_disable(u, true);
	if (ret)
		return dev_err_probe(dev, ret, "cannot set the soft TX disable\n");

	dev_info(dev, "%s, " G2425G_ONU_BUILD " build: writes only 0x7f and 0x6e=0x42/0x02; soft TX disable on\n",
		 u->chip_id);
	return 0;
}

static void ux3320_onu_remove(struct i2c_client *client)
{
	struct g2425g_ux3320 *u = i2c_get_clientdata(client);

	/* leave the chip-side gate closed */
	if (g2425g_ux3320_soft_tx_disable(u, true))
		dev_crit(&client->dev, "could not set the soft TX disable at unbind\n");
}

static const struct of_device_id ux3320_onu_of_match[] = {
	{ .compatible = "ux,ux3320b1" },
	{ }
};
MODULE_DEVICE_TABLE(of, ux3320_onu_of_match);

static struct i2c_driver ux3320_onu_driver = {
	.driver = {
		.name = "ux3320-onu",
		.of_match_table = ux3320_onu_of_match,
		.dev_groups = ux3320_onu_groups,
		/* unbinding under gpon-onu would pull the optics away mid-burst */
		.suppress_bind_attrs = true,
	},
	.probe = ux3320_onu_probe,
	.remove = ux3320_onu_remove,
};
module_i2c_driver(ux3320_onu_driver);

MODULE_DESCRIPTION("Xiamen UX UX3320 optics, G-2425G GPON ONU variant (no calibration writes)");
MODULE_VERSION(G2425G_ONU_VERSION);
MODULE_LICENSE("GPL");
