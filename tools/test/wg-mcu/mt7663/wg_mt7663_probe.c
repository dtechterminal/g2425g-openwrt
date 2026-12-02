// SPDX-License-Identifier: GPL-2.0-only
/*
 * MT7663 PCIe ROM loader experiment. The ring and firmware formats follow
 * mt76 (0936617d), principally mt7615/{dma,mcu,pci_init}.c and dma.c.
 * Use a polled WPDMA transport with no mac80211 registration or RF commands.
 */
#include <linux/bitfield.h>
#include <linux/delay.h>
#include <linux/dma-mapping.h>
#include <linux/firmware.h>
#include <linux/iopoll.h>
#include <linux/ktime.h>
#include <linux/math64.h>
#include <linux/module.h>
#include <linux/pci.h>
#include <linux/unaligned.h>

#include "marker.h"

#define TOP_MISC2		0x01134
#define HIF_INT_STATUS		0x04200
#define HIF_INT_MASK		0x04204
#define WPDMA_CFG		0x04208
#define WPDMA_RESET_IDX		0x0420c
#define WPDMA_DELAY_INT		0x04210
#define WPDMA_TX_ENABLE		BIT(0)
#define WPDMA_RX_ENABLE		BIT(2)
#define WPDMA_BUSY		(BIT(1) | BIT(3))
#define WPDMA_SW_RESET		BIT(24)
#define WPDMA_BYPASS_TX_SCHED	BIT(9)
#define WPDMA_CONFIG		(BIT(28) | BIT(22) | BIT(12) | GENMASK(11, 9) | \
				 BIT(6) | GENMASK(5, 4))
#define WPDMA_ENABLE		(WPDMA_TX_ENABLE | WPDMA_RX_ENABLE)
#define TX_RING(i)		(0x04300 + (i) * 16)
#define RX_RING(i)		(0x04400 + (i) * 16)
#define RING_BASE		0
#define RING_COUNT		4
#define RING_CPU_IDX		8
#define RING_DMA_IDX		12
#define HOST_LP_CTL		0x07000
#define PCIE_REMAP2		0x0700c
#define PCIE_REMAP2_BAR		0x90000
#define RGU_CTL			0xc0010
#define RGU_RESET_N		BIT(1)
#define CONN_ON_MISC		0xc1140
#define HOST_FW_OWN		BIT(0)
#define HOST_DRV_OWN		BIT(1)
#define N9_READY		BIT(2)
#define PCIE_INT_ENABLE		0xf0188
#define PCIE_DOORBELL		0xf1484
#define OWN_TIMEOUT_US		3000000
#define CMD_TIMEOUT_US		2000000
#define READY_TIMEOUT_US	1500000
#define RING_LEN		16
#define RX_LEN			2048
#define TX_LEN			4096
#define DMA_LEN			GENMASK(29, 16)
#define DMA_LAST		BIT(30)
#define DMA_DONE		BIT(31)

#define TARGET_ADDRESS_LEN	0x01
#define FW_START		0x02
#define PATCH_FINISH		0x07
#define PATCH_SEMAPHORE		0x10
#define FW_SCATTER		0xee
#define RESTART_DL		0xef
#define ROM_CMD_RESULT		1
#define ROM_PATCH_SEM		4
#define PATCH_GET		1
#define PATCH_RELEASE		0
#define PATCH_PRESENT		1
#define PATCH_ACQUIRED		2
#define PATCH_RELEASED		3
#define PATCH_HEADER_LEN	30
#define PATCH_ADDR		0xdc000
#define PATCH_NAME		"mediatek/mt7663pr2h_rebb.bin"
#define FW_NAME			"mediatek/mt7663_n9_rebb.bin"
#define FW_HEADER_LEN		36
#define REGION_HEADER_LEN	40
#define FW_ENCRYPT		BIT(0)
#define FW_KEY_IDX		GENMASK(2, 1)
#define FW_RESET_IV		BIT(3)
#define FW_VALID_ENTRY		BIT(5)
#define FW_NEED_REPLY		BIT(31)
#define FW_OVERRIDE_ENTRY	BIT(0)
#define FW_DELAY_CAL		BIT(1)

static unsigned int cycles = 2;
module_param(cycles, uint, 0400);
MODULE_PARM_DESC(cycles, "Stock load and restart cycles, from 1 to 3");

static bool plaintext;
module_param(plaintext, bool, 0400);
MODULE_PARM_DESC(plaintext, "Try the built-in SRAM marker after two stock loads");

static const u8 marker_image[] = {
#include "marker.inc"
};

struct dma_desc {
	__le32 address;
	__le32 control;
	__le32 address2;
	__le32 info;
};

struct dma_ring {
	struct dma_desc *desc;
	dma_addr_t desc_dma;
	u8 *data;
	dma_addr_t data_dma;
	u32 base;
	u16 stride;
	u8 index;
};

struct mcu_tx_header {
	__le32 txd[8];
	__le16 len;
	__le16 queue;
	u8 cid;
	u8 type;
	u8 query;
	u8 seq;
	u8 reserved[24];
} __packed;

struct rom_event {
	u8 rx_desc[16];
	__le16 len;
	__le16 type;
	u8 eid;
	u8 seq;
	__le16 reserved;
	u8 data[4];
} __packed;

struct probe {
	struct pci_dev *pci;
	void __iomem *bar;
	struct dma_ring fwdl;
	struct dma_ring wm;
	struct dma_ring rx[2];
	u8 seq;
};

static void save_state(struct probe *p, const char *label)
{
	dev_info(&p->pci->dev,
		 "%s: CONN_ON_MISC=%08x TOP_MISC2=%08x RGU=%08x LPCTL=%08x WPDMA=%08x\n",
		 label, readl(p->bar + CONN_ON_MISC), readl(p->bar + TOP_MISC2),
		 readl(p->bar + RGU_CTL), readl(p->bar + HOST_LP_CTL),
		 readl(p->bar + WPDMA_CFG));
}

static int driver_own(struct probe *p)
{
	u32 value;

	writel(HOST_DRV_OWN, p->bar + PCIE_DOORBELL);
	readl_poll_timeout(p->bar + CONN_ON_MISC, value,
			   !(value & HOST_FW_OWN), 100, 3000);
	writel(HOST_DRV_OWN, p->bar + HOST_LP_CTL);
	return readl_poll_timeout(p->bar + HOST_LP_CTL, value,
				  value != ~0U && !(value & HOST_FW_OWN),
				  100, OWN_TIMEOUT_US);
}

static int alloc_ring(struct probe *p, struct dma_ring *ring, u32 base, u16 stride)
{
	struct device *dev = &p->pci->dev;

	ring->base = base;
	ring->stride = stride;
	ring->desc = dmam_alloc_coherent(dev, RING_LEN * sizeof(*ring->desc),
					 &ring->desc_dma, GFP_KERNEL);
	if (!ring->desc)
		return -ENOMEM;
	ring->data = dmam_alloc_coherent(dev, RING_LEN * stride, &ring->data_dma,
					 GFP_KERNEL);
	return ring->data ? 0 : -ENOMEM;
}

static void start_ring(struct probe *p, struct dma_ring *ring, bool rx)
{
	void __iomem *regs = p->bar + ring->base;
	int i;

	for (i = 0; i < RING_LEN; i++) {
		ring->desc[i].address = cpu_to_le32(ring->data_dma + i * ring->stride);
		ring->desc[i].control = cpu_to_le32(rx ?
			FIELD_PREP(DMA_LEN, ring->stride) : DMA_DONE);
		ring->desc[i].address2 = 0;
		ring->desc[i].info = 0;
	}

	ring->index = 0;
	dma_wmb();
	writel(0, regs + RING_CPU_IDX);
	writel(0, regs + RING_DMA_IDX);
	writel(RING_LEN, regs + RING_COUNT);
	writel(ring->desc_dma, regs + RING_BASE);
	if (rx)
		writel(RING_LEN - 1, regs + RING_CPU_IDX);
}

static int stop_dma(struct probe *p)
{
	u32 value = readl(p->bar + WPDMA_CFG);

	if (value == ~0U)
		return -EIO;
	writel(value & ~WPDMA_ENABLE, p->bar + WPDMA_CFG);
	return readl_poll_timeout(p->bar + WPDMA_CFG, value,
				  value != ~0U && !(value & WPDMA_BUSY), 50, 100000);
}

static void start_dma(struct probe *p)
{
	u32 value;
	int i;

	writel(0, p->bar + HIF_INT_MASK);
	writel(0, p->bar + PCIE_INT_ENABLE);
	writel(~0U, p->bar + HIF_INT_STATUS);
	writel(0, p->bar + WPDMA_DELAY_INT);
	writel(WPDMA_CONFIG, p->bar + WPDMA_CFG);
	writel(~0U, p->bar + WPDMA_RESET_IDX);
	/* Clear the data TX queues allocated by mt7622_init_tx_queues_multi(). */
	for (i = 0; i <= 5; i++)
		if (TX_RING(i) != p->fwdl.base)
			writel(0, p->bar + TX_RING(i) + RING_COUNT);
	start_ring(p, &p->fwdl, false);
	start_ring(p, &p->wm, false);
	start_ring(p, &p->rx[0], true);
	start_ring(p, &p->rx[1], true);

	/* MT7663 scheduler groups and queues from mt7663_dma_sched_init(). */
	value = readl(p->bar + 0x601c);
	writel((value & ~0x0fff0fff) | 0x00080001, p->bar + 0x601c);
	writel(0xffc80000, p->bar + 0x6010);
	writel(0x70068037, p->bar + 0x6008);
	for (i = 0; i < 5; i++)
		writel(0x08000040, p->bar + 0x6020 + i * 4);
	writel(0x00400040, p->bar + 0x6034);
	writel(0x00200020, p->bar + 0x605c);
	writel(0x42104210, p->bar + 0x60d0);
	writel(0x42104210, p->bar + 0x60d4);
	writel(0x00050005, p->bar + 0x60d8);
	writel(0, p->bar + 0x60dc);
	writel(0x6012345f, p->bar + 0x60b0);
	writel(0xedcba987, p->bar + 0x60b4);
	writel(WPDMA_CONFIG | WPDMA_ENABLE, p->bar + WPDMA_CFG);
}

static int reset_hif(struct probe *p)
{
	u32 value;
	int ret;

	ret = stop_dma(p);
	if (ret)
		return ret;
	value = readl(p->bar + RGU_CTL);
	writel(value & ~RGU_RESET_N, p->bar + RGU_CTL);
	writel(readl(p->bar + RGU_CTL) | RGU_RESET_N, p->bar + RGU_CTL);
	value = readl(p->bar + WPDMA_CFG);
	writel(value | WPDMA_SW_RESET, p->bar + WPDMA_CFG);
	save_state(p, "after RGU and WPDMA reset");
	return driver_own(p);
}

static int response(struct probe *p, u8 cmd, u8 seq, u8 eid)
{
	unsigned long deadline = jiffies + usecs_to_jiffies(CMD_TIMEOUT_US);
	int i;

	do {
		for (i = 0; i < ARRAY_SIZE(p->rx); i++) {
			struct dma_ring *ring = &p->rx[i];
			struct dma_desc *desc = &ring->desc[ring->index];
			struct rom_event *evt;
			u32 control = le32_to_cpu(READ_ONCE(desc->control));
			int result = -EAGAIN;

			if (!(control & DMA_DONE))
				continue;
			dma_rmb();
			evt = (void *)(ring->data + ring->index * RX_LEN);
			if (FIELD_GET(DMA_LEN, control) >= sizeof(*evt)) {
				dev_info(&p->pci->dev,
					 "cmd=%02x rx=%d event=%02x seq=%u data=%4ph len=%u\n",
					 cmd, i, evt->eid, evt->seq, evt->data,
					 le16_to_cpu(evt->len));
				if (evt->seq == seq && (!eid || evt->eid == eid))
					result = evt->data[0];
			} else {
				dev_warn(&p->pci->dev, "short RX descriptor: ring=%d ctrl=%08x\n",
					 i, control);
			}
			WRITE_ONCE(desc->control, cpu_to_le32(FIELD_PREP(DMA_LEN, RX_LEN)));
			dma_wmb();
			writel(ring->index, p->bar + ring->base + RING_CPU_IDX);
			ring->index = (ring->index + 1) % RING_LEN;
			if (result != -EAGAIN)
				return result;
		}
		usleep_range(50, 100);
	} while (time_before(jiffies, deadline));

	dev_err(&p->pci->dev, "cmd=%02x seq=%u event timeout\n", cmd, seq);
	return -ETIMEDOUT;
}

static int send(struct probe *p, struct dma_ring *ring, u8 cmd,
		const void *data, size_t len, bool ack, u8 eid)
{
	struct mcu_tx_header *h = (void *)(ring->data + ring->index * TX_LEN);
	struct dma_desc *desc = &ring->desc[ring->index];
	void __iomem *regs = p->bar + ring->base;
	size_t total = sizeof(*h) + len;
	u32 queue = cmd == FW_SCATTER ? 0x1e : 0;
	u32 format = cmd == FW_SCATTER ? 3 : 2;
	u32 index;
	int ret;

	memset(h, 0, sizeof(*h));
	h->txd[0] = cpu_to_le32(BIT(31) | (queue << 26) | total);
	h->txd[1] = cpu_to_le32((format << 24) | BIT(15) | BIT(13));
	h->len = cpu_to_le16(total - sizeof(h->txd));
	h->queue = cpu_to_le16(BIT(15) | (queue << 10));
	h->cid = cmd;
	h->type = 0xa0;
	h->query = 3;
	p->seq = p->seq % 15 + 1;
	h->seq = p->seq;
	if (len)
		memcpy(h + 1, data, len);
	WRITE_ONCE(desc->control, cpu_to_le32(FIELD_PREP(DMA_LEN, total) | DMA_LAST));
	ring->index = (ring->index + 1) % RING_LEN;
	dma_wmb();
	writel(ring->index, regs + RING_CPU_IDX);

	ret = readl_poll_timeout(regs + RING_DMA_IDX, index, index == ring->index,
				 25, 250000);
	if (ret) {
		dev_err(&p->pci->dev, "cmd=%02x TX ring=%x cidx=%u didx=%u timeout\n",
			cmd, ring->base, ring->index, index);
		return ret;
	}
	return ack ? response(p, cmd, p->seq, eid) : 0;
}

static int rom_command(struct probe *p, u8 command, const void *data, size_t len)
{
	int ret = send(p, &p->fwdl, command, data, len, true, ROM_CMD_RESULT);

	return ret > 0 ? -EREMOTEIO : ret;
}

static int download(struct probe *p, u32 address, const u8 *data, u32 len, u32 mode)
{
	__le32 request[] = {
		cpu_to_le32(address), cpu_to_le32(len), cpu_to_le32(mode),
	};
	u32 chunk;
	int ret;

	dev_info(&p->pci->dev, "download addr=%08x len=%u mode=%08x\n",
		 address, len, mode);
	ret = rom_command(p, TARGET_ADDRESS_LEN, request, sizeof(request));
	if (ret)
		return ret;

	while (len) {
		chunk = min_t(u32, len, TX_LEN - sizeof(struct mcu_tx_header));
		ret = send(p, &p->fwdl, FW_SCATTER, data, chunk, false, 0);
		if (ret)
			return ret;
		data += chunk;
		len -= chunk;
	}
	return 0;
}

static int load_patch(struct probe *p, const struct firmware *patch)
{
	__le32 request = cpu_to_le32(PATCH_GET);
	int ret, release;

	if (patch->size <= PATCH_HEADER_LEN)
		return -EINVAL;
	ret = send(p, &p->fwdl, PATCH_SEMAPHORE, &request, sizeof(request),
		   true, ROM_PATCH_SEM);
	if (ret == PATCH_PRESENT)
		return 0;
	if (ret != PATCH_ACQUIRED)
		return ret < 0 ? ret : -EBUSY;
	ret = download(p, PATCH_ADDR, patch->data + PATCH_HEADER_LEN,
		       patch->size - PATCH_HEADER_LEN, FW_NEED_REPLY);
	request = 0;
	if (!ret)
		ret = rom_command(p, PATCH_FINISH, &request, sizeof(request));

	request = cpu_to_le32(PATCH_RELEASE);
	release = send(p, &p->fwdl, PATCH_SEMAPHORE, &request, sizeof(request),
		       true, ROM_PATCH_SEM);
	if (ret)
		return ret;
	return release == PATCH_RELEASED ? 0 : -EIO;
}

static int start_firmware(struct probe *p, u32 entry)
{
	__le32 request[] = {
		cpu_to_le32(FW_DELAY_CAL | (entry ? FW_OVERRIDE_ENTRY : 0)),
		cpu_to_le32(entry),
	};

	return rom_command(p, FW_START, request, sizeof(request));
}

static int load_ram(struct probe *p, const struct firmware *fw)
{
	const u8 *header, *region;
	u32 address, length, offset = 0, mode, entry = 0, n;
	int ret, i;

	if (fw->size < FW_HEADER_LEN)
		return -EINVAL;
	header = fw->data + fw->size - FW_HEADER_LEN;
	n = header[2];
	if (n != 3 || fw->size < FW_HEADER_LEN + n * REGION_HEADER_LEN)
		return -EINVAL;
	region = header - n * REGION_HEADER_LEN;

	for (i = 0; i < n; i++, region += REGION_HEADER_LEN) {
		address = get_unaligned_le32(region + 16);
		length = get_unaligned_le32(region + 20);
		if (!length || length > fw->size - FW_HEADER_LEN -
					n * REGION_HEADER_LEN - offset)
			return -EINVAL;

		mode = FW_NEED_REPLY | (region[24] & FW_KEY_IDX);
		if (region[24] & FW_ENCRYPT)
			mode |= FW_ENCRYPT | FW_RESET_IV;
		if (region[24] & FW_VALID_ENTRY)
			entry = address;
		ret = download(p, address, fw->data + offset, length, mode);
		if (ret)
			return ret;
		offset += length;
	}

	return start_firmware(p, entry);
}

static int run_marker(struct probe *p)
{
	u32 saved_remap, marker, first, second;
	void __iomem *entry, *mailbox;
	u64 start, end, hz;
	int ret, start_ret;

	ret = download(p, MARKER_ENTRY, marker_image, sizeof(marker_image), FW_NEED_REPLY);
	if (ret)
		return ret;

	/* Same 64 KiB BAR window as mt7615_reg_map() on MT7663. */
	saved_remap = readl(p->bar + PCIE_REMAP2);
	writel(MARKER_ENTRY & GENMASK(31, 16), p->bar + PCIE_REMAP2);
	entry = p->bar + PCIE_REMAP2_BAR + (MARKER_ENTRY & GENMASK(15, 0));
	mailbox = entry + MARKER_OFFSET;
	dev_info(&p->pci->dev, "plaintext before start: first=%08x expected=%08x marker=%08x expected=%08x\n",
		 readl(entry), get_unaligned_le32(marker_image), readl(mailbox), MARKER_INITIAL);

	start_ret = start_firmware(p, MARKER_ENTRY);
	ret = readl_poll_timeout(mailbox, marker, marker == MARKER_RUNNING, 100,
				 READY_TIMEOUT_US);
	dev_info(&p->pci->dev, "plaintext after start: marker=%08x expected=%08x start_status=%d marker_status=%d\n",
		 marker, MARKER_RUNNING, start_ret, ret);
	if (ret) {
		if (start_ret)
			ret = start_ret;
		goto out;
	}

	first = readl(mailbox + sizeof(u32));
	start = ktime_get_ns();
	usleep_range(20000, 21000);
	second = readl(mailbox + sizeof(u32));
	end = ktime_get_ns();
	hz = div64_u64((u64)(second - first) * NSEC_PER_SEC, end - start);
	dev_info(&p->pci->dev, "plaintext counter=%u->%u elapsed_ns=%llu estimated_hz=%llu\n",
		 first, second, end - start, hz);
out:
	writel(saved_remap, p->bar + PCIE_REMAP2);
	save_state(p, "after plaintext test");
	return ret;
}

static int restart_download(struct probe *p)
{
	u32 value;
	int ret;

	if (!(readl(p->bar + CONN_ON_MISC) & N9_READY))
		return 0;

	/* RESTART_DL is issued to running firmware on the WM ring. */
	writel((WPDMA_CONFIG & ~WPDMA_BYPASS_TX_SCHED) | WPDMA_ENABLE,
	       p->bar + WPDMA_CFG);
	ret = send(p, &p->wm, RESTART_DL, NULL, 0, true, 0);
	if (ret < 0)
		return ret;
	ret = readl_poll_timeout(p->bar + CONN_ON_MISC, value,
				 value != ~0U && !(value & N9_READY), 100, 500000);
	save_state(p, "after restart download");
	return ret;
}

static int run_control(struct probe *p, const struct firmware *patch,
		       const struct firmware *fw)
{
	u32 value;
	int ret, i;

	ret = reset_hif(p);
	if (ret)
		return ret;
	pci_set_master(p->pci);
	start_dma(p);
	for (i = 0; i < cycles; i++) {
		ret = restart_download(p);
		if (ret)
			return ret;
		writel(WPDMA_CONFIG | WPDMA_ENABLE, p->bar + WPDMA_CFG);
		ret = load_patch(p, patch);
		if (!ret)
			ret = load_ram(p, fw);
		if (!ret)
			ret = readl_poll_timeout(p->bar + CONN_ON_MISC, value,
						 value != ~0U && (value & N9_READY),
						 100, READY_TIMEOUT_US);
		save_state(p, "after stock load");
		dev_info(&p->pci->dev, "stock cycle=%d status=%d\n", i + 1, ret);
		if (ret)
			return ret;
	}
	ret = restart_download(p);
	if (!ret && plaintext) {
		writel(WPDMA_CONFIG | WPDMA_ENABLE, p->bar + WPDMA_CFG);
		ret = load_patch(p, patch);
		if (!ret)
			ret = run_marker(p);
		dev_info(&p->pci->dev, "plaintext result=%d\n", ret);
	}
	return ret;
}

static int probe_mt7663(struct pci_dev *pci, const struct pci_device_id *id)
{
	const struct firmware *patch, *fw;
	struct device *dev = &pci->dev;
	struct probe *p;
	int ret;

	if (pci_domain_nr(pci->bus) != 1 || pci->bus->number != 1 ||
	    pci->devfn || !cycles || cycles > 3 || (plaintext && cycles < 2))
		return -ENODEV;

	ret = request_firmware_direct(&patch, PATCH_NAME, dev);
	if (ret)
		return ret;
	ret = request_firmware_direct(&fw, FW_NAME, dev);
	if (ret)
		goto out_patch;

	p = devm_kzalloc(dev, sizeof(*p), GFP_KERNEL);
	if (!p) {
		ret = -ENOMEM;
		goto out_fw;
	}
	p->pci = pci;
	ret = pcim_enable_device(pci);
	if (ret)
		goto out_fw;
	if (pci_resource_len(pci, 0) < PCIE_DOORBELL + sizeof(u32)) {
		ret = -ENXIO;
		goto out_fw;
	}
	p->bar = pcim_iomap_region(pci, 0, KBUILD_MODNAME);
	if (IS_ERR(p->bar)) {
		ret = PTR_ERR(p->bar);
		goto out_fw;
	}
	ret = dma_set_mask_and_coherent(dev, DMA_BIT_MASK(32));
	if (ret)
		goto out_fw;

	ret = alloc_ring(p, &p->fwdl, TX_RING(3), TX_LEN);
	if (!ret)
		ret = alloc_ring(p, &p->wm, TX_RING(15), TX_LEN);
	if (!ret)
		ret = alloc_ring(p, &p->rx[0], RX_RING(0), RX_LEN);
	if (!ret)
		ret = alloc_ring(p, &p->rx[1], RX_RING(1), RX_LEN);
	if (ret)
		goto out_fw;

	pci_clear_master(pci);
	save_state(p, "before reset");
	ret = driver_own(p);
	if (ret)
		goto out_fw;
	ret = stop_dma(p);
	if (ret)
		goto out_fw;
	ret = run_control(p, patch, fw);
	pci_clear_master(pci);
	if (stop_dma(p))
		dev_warn(dev, "WPDMA did not stop after disabling bus master\n");
	save_state(p, "before return");
	dev_info(dev, "stock control result=%d\n", ret);

out_fw:
	release_firmware(fw);
out_patch:
	release_firmware(patch);
	return ret;
}

static const struct pci_device_id mt7663_ids[] = {
	{ PCI_DEVICE(PCI_VENDOR_ID_MEDIATEK, 0x7663) },
	{ }
};

/* Deliberately omit MODULE_DEVICE_TABLE: load by hand only. */
static struct pci_driver mt7663_probe_driver = {
	.name = KBUILD_MODNAME,
	.id_table = mt7663_ids,
	.probe = probe_mt7663,
};

module_pci_driver(mt7663_probe_driver);
MODULE_DESCRIPTION("Manual, radio-free MT7663 RAM download experiment");
MODULE_LICENSE("GPL");
