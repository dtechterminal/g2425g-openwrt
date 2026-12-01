// SPDX-License-Identifier: GPL-2.0
/*
 * Test helper: instantiate the EIP-93 platform device from its DT node even
 * though the node has status = "disabled" (no OF_OVERLAY on this kernel).
 * of_device_alloc() parses reg/interrupts regardless of status.
 */
#include <linux/module.h>
#include <linux/of.h>
#include <linux/of_platform.h>
#include <linux/platform_device.h>
#include <linux/dma-mapping.h>

static struct platform_device *pdev;

static int __init eip93bind_init(void)
{
	struct device_node *np;
	int ret;

	np = of_find_compatible_node(NULL, NULL, "inside-secure,safexcel-eip93ies");
	if (!np)
		return -ENODEV;

	pdev = of_device_alloc(np, NULL, NULL);
	of_node_put(np);
	if (!pdev)
		return -ENOMEM;

	pdev->dev.coherent_dma_mask = DMA_BIT_MASK(32);
	if (!pdev->dev.dma_mask)
		pdev->dev.dma_mask = &pdev->dev.coherent_dma_mask;
	pdev->dev.bus = &platform_bus_type;

	/* what of_device_add() does: platform_device_add() would rename it to "" */
	pdev->name = dev_name(&pdev->dev);
	pdev->id = PLATFORM_DEVID_NONE;
	ret = device_add(&pdev->dev);
	if (ret) {
		platform_device_put(pdev);
		pdev = NULL;
		return ret;
	}
	pr_info("eip93bind: created %s (%u resources)\n", dev_name(&pdev->dev),
		pdev->num_resources);
	return 0;
}

static void __exit eip93bind_exit(void)
{
	if (pdev)
		platform_device_unregister(pdev);
}

module_init(eip93bind_init);
module_exit(eip93bind_exit);
MODULE_LICENSE("GPL");
MODULE_DESCRIPTION("Bind the disabled EIP-93 DT node for testing");
