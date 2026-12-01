// SPDX-License-Identifier: GPL-2.0
/*
 * pmu_probe: does a 1004K performance counter overflow reach the GIC as the
 * local PERFCTR interrupt, on every VPE? Built against the running kernel
 * (which has no CONFIG_PERF_EVENTS), loaded by hand, never stays loaded.
 *
 * On each online CPU in turn, with interrupts off:
 *  - read Config1.PC, Config7, the PerfCtl M chain, GIC VL ctl/mask/pend and
 *    the PERFCTR map register;
 *  - load counter 0 with 0x7fffff00, count cycles (K|EXL, this VPE only,
 *    IE set), spin about 2000 iterations so it overflows;
 *  - read Cause.PCI, the counter, this VPE's GIC VL pend and, through
 *    GIC_VL_OTHER, the VO pend of every VPE;
 *  - stop and clear the counter, read Cause and pend again, put the saved
 *    PerfCtl0/PerfCnt0 and GIC_VL_OTHER back.
 *
 * The GIC is only read, apart from VL_OTHER (restored). The PERFCTR local
 * interrupt stays masked in the GIC (nothing in this kernel unmasks it) and
 * interrupts are off for the whole window, so nothing is delivered.
 * mips_gic_base is not exported, so the GIC is mapped from its DT node.
 *
 * irq_test=1 then checks delivery the way patch 131 sets it up. It maps GIC
 * local PERFCTR through the GIC irq domain and requests it as perf does
 * (IRQF_PERCPU | IRQF_SHARED ...). On this unpatched kernel that request
 * neither maps nor unmasks the line on a single cluster, so the module does
 * what patch 131 does: select the VP(E) with GIC_VL_OTHER, write its VO
 * PERFCTR map (MAP_TO_PIN | pin 0, the EIC pin) and VO smask. Then, for each
 * CPU in turn, it starts a counter 256 cycles before overflow on that CPU
 * and waits up to 100 ms for the handler (which stops the counter) to run
 * there. A controller on another CPU then masks the line again (VO rmask,
 * map 0) whatever happened, so a missing handler cannot storm for long.
 */
#include <linux/module.h>
#include <linux/of.h>
#include <linux/of_address.h>
#include <linux/smp.h>
#include <linux/io.h>
#include <linux/interrupt.h>
#include <linux/irqdomain.h>
#include <linux/workqueue.h>
#include <linux/delay.h>
#include <dt-bindings/interrupt-controller/mips-gic.h>
#include <asm/mipsregs.h>
#include <asm/hazards.h>
#include <asm/cpu-info.h>

#define VL		0x8000
#define VO		0xc000
#define VX_CTL		0x000
#define VX_PEND		0x004
#define VX_MASK		0x008
#define VX_RMASK	0x00c
#define VX_SMASK	0x010
#define VX_OTHER	0x080
#define MAP_TO_PIN	BIT(31)
#define VX_PERFCTR_MAP	0x050
#define PERFCTR_BIT	BIT(3)	/* GIC_LOCAL_INT_PERFCTR */

static void __iomem *gic;
static bool irq_test;
module_param(irq_test, bool, 0);

static atomic_t hits[NR_CPUS];

struct probe {
	u32 conf1, conf7, ctl_m, vlctl, vlmask, map, pend0, cause0;
	u32 cnt, cause1, pend1, vo_pend[4], cause2, pend2, other;
	u32 core, vpe;
};

static void probe_cpu(void *arg)
{
	struct probe *p = arg;
	u32 sctl, scnt;
	int i;

	p->core = cpu_core(&current_cpu_data);
	p->vpe = cpu_vpe_id(&current_cpu_data);
	p->conf1 = read_c0_config1();
	p->conf7 = read_c0_config7();
	if (!(p->conf1 & MIPS_CONF1_PC))
		return;
	/* Follow the M chain like n_counters(): ctl_m = counters visible here */
	p->ctl_m = 1;
	if (read_c0_perfctrl0() & MIPS_PERFCTRL_M) {
		p->ctl_m = 2;
		if (read_c0_perfctrl1() & MIPS_PERFCTRL_M) {
			p->ctl_m = 3;
			if (read_c0_perfctrl2() & MIPS_PERFCTRL_M)
				p->ctl_m = 4;
		}
	}
	p->vlctl = readl(gic + VL + VX_CTL);
	p->vlmask = readl(gic + VL + VX_MASK);
	p->map = readl(gic + VL + VX_PERFCTR_MAP);
	p->pend0 = readl(gic + VL + VX_PEND);
	p->cause0 = read_c0_cause();
	p->other = readl(gic + VL + VX_OTHER);

	sctl = read_c0_perfctrl0();
	scnt = read_c0_perfcntr0();
	write_c0_perfctrl0(0);
	write_c0_perfcntr0(0x7fffff00);
	write_c0_perfctrl0((0 << 5) | MIPS_PERFCTRL_K | MIPS_PERFCTRL_EXL |
			   MIPS_PERFCTRL_IE | MIPS_PERFCTRL_MT_EN_VPE |
			   (p->vpe << MIPS_PERFCTRL_VPEID_S));
	back_to_back_c0_hazard();
	for (i = 0; i < 2000; i++)
		barrier();

	p->cnt = read_c0_perfcntr0();
	p->cause1 = read_c0_cause();
	p->pend1 = readl(gic + VL + VX_PEND);
	for (i = 0; i < 4; i++) {
		writel(i, gic + VL + VX_OTHER);
		p->vo_pend[i] = readl(gic + VO + VX_PEND);
	}
	writel(p->other, gic + VL + VX_OTHER);

	write_c0_perfctrl0(0);
	write_c0_perfcntr0(0);
	back_to_back_c0_hazard();
	p->cause2 = read_c0_cause();
	p->pend2 = readl(gic + VL + VX_PEND);

	write_c0_perfcntr0(scnt);
	write_c0_perfctrl0(sctl);
	back_to_back_c0_hazard();
}

static irqreturn_t perfctr_irq(int irq, void *dev)
{
	if (!(read_c0_cause() & CAUSEF_PCI))
		return IRQ_NONE;
	write_c0_perfctrl0(0);
	write_c0_perfcntr0(0);
	back_to_back_c0_hazard();
	atomic_inc(&hits[smp_processor_id()]);
	return IRQ_HANDLED;
}

static void start_counter(void *arg)
{
	u32 vpe = cpu_vpe_id(&current_cpu_data);

	write_c0_perfctrl0(0);
	write_c0_perfcntr0(0x7fffff00);
	write_c0_perfctrl0(MIPS_PERFCTRL_K | MIPS_PERFCTRL_EXL |
			   MIPS_PERFCTRL_IE | MIPS_PERFCTRL_MT_EN_VPE |
			   (vpe << MIPS_PERFCTRL_VPEID_S));
	back_to_back_c0_hazard();
}

static void stop_counter(void *arg)
{
	u32 *left = arg;

	*left = read_c0_perfcntr0();
	write_c0_perfctrl0(0);
	write_c0_perfcntr0(0);
	back_to_back_c0_hazard();
}

/* What patch 131 does for one VP(E): GIC_VL_OTHER, then the VO register */
static void vo_write(unsigned int vp, u32 off, u32 val)
{
	unsigned long flags;
	u32 old;

	local_irq_save(flags);
	old = readl(gic + VL + VX_OTHER);
	writel(vp, gic + VL + VX_OTHER);
	writel(val, gic + VO + off);
	writel(old, gic + VL + VX_OTHER);
	local_irq_restore(flags);
}

static unsigned int vp_of(int cpu)
{
	/* mips_cm_vp_id(): core * VPEs per core (2 on the 1004K here) + vpe */
	return cpu_core(&cpu_data[cpu]) * 2 + cpu_vpe_id(&cpu_data[cpu]);
}

struct irq_run {
	int target, own, others, waited_us;
	u32 left;
};

static long run_one(void *arg)
{
	struct irq_run *r = arg;
	unsigned int vp = vp_of(r->target);
	int before[NR_CPUS], cpu, i;

	for_each_online_cpu(cpu)
		before[cpu] = atomic_read(&hits[cpu]);
	vo_write(vp, VX_PERFCTR_MAP, MAP_TO_PIN | 0);
	vo_write(vp, VX_SMASK, PERFCTR_BIT);
	smp_call_function_single(r->target, start_counter, NULL, 1);
	for (i = 0; i < 1000; i++) {
		if (atomic_read(&hits[r->target]) != before[r->target])
			break;
		udelay(100);
	}
	r->waited_us = i * 100;
	vo_write(vp, VX_RMASK, PERFCTR_BIT);
	vo_write(vp, VX_PERFCTR_MAP, 0);
	smp_call_function_single(r->target, stop_counter, &r->left, 1);
	for_each_online_cpu(cpu) {
		int d = atomic_read(&hits[cpu]) - before[cpu];

		if (cpu == r->target)
			r->own = d;
		else
			r->others += d;
	}
	return 0;
}

static void irq_delivery_test(struct device_node *np)
{
	struct irq_fwspec fs = {
		.fwnode = of_fwnode_handle(np),
		.param_count = 3,
		.param = { GIC_LOCAL, 3 /* PERFCTR */, IRQ_TYPE_NONE },
	};
	unsigned int virq;
	int cpu, err;

	virq = irq_create_fwspec_mapping(&fs);
	if (!virq) {
		pr_info("pmu_probe: irq_test: no mapping for GIC local PERFCTR\n");
		return;
	}
	err = request_irq(virq, perfctr_irq, IRQF_PERCPU | IRQF_NOBALANCING |
			  IRQF_NO_THREAD | IRQF_SHARED, "pmu_probe", &irq_test);
	if (err) {
		pr_info("pmu_probe: irq_test: request_irq(%u) = %d\n", virq, err);
		irq_dispose_mapping(virq);
		return;
	}
	pr_info("pmu_probe: irq_test: virq %u, VL mask after request_irq on this CPU: %08x (an unpatched single-cluster kernel leaves PERFCTR masked)\n",
		virq, readl(gic + VL + VX_MASK));

	for_each_online_cpu(cpu) {
		struct irq_run r = { .target = cpu };
		int ctl = cpu ? 0 : 1;

		work_on_cpu(ctl, run_one, &r);
		pr_info("pmu_probe: irq_test: cpu%d (vp %u, controller cpu%d): handler ran %d time(s) on cpu%d, %d elsewhere, waited %d us, counter after %08x\n",
			cpu, vp_of(cpu), ctl, r.own, cpu, r.others, r.waited_us, r.left);
		pr_info("pmu_probe: cpu%d RESULT PERFCTR delivered: %s\n", cpu,
			(r.own >= 1 && !r.others) ? "yes" : "no");
	}
	free_irq(virq, &irq_test);
	irq_dispose_mapping(virq);
}

static int __init pmu_probe_init(void)
{
	struct device_node *np;
	struct probe p;
	int cpu;

	np = of_find_compatible_node(NULL, NULL, "mti,gic");
	if (!np)
		return -ENODEV;
	gic = of_iomap(np, 0);
	if (!gic) {
		of_node_put(np);
		return -ENOMEM;
	}

	for_each_online_cpu(cpu) {
		memset(&p, 0, sizeof(p));
		smp_call_function_single(cpu, probe_cpu, &p, 1);
		pr_info("pmu_probe: cpu%d core%u vpe%u conf1.PC=%u conf7=%08x counters=%u vlctl=%08x vlmask=%08x perfctr_map=%08x other=%08x\n",
			cpu, p.core, p.vpe, !!(p.conf1 & MIPS_CONF1_PC), p.conf7,
			p.ctl_m, p.vlctl, p.vlmask, p.map, p.other);
		pr_info("pmu_probe: cpu%d before: pend=%08x PCI=%u | overflowed: cnt=%08x PCI=%u pend=%08x vo_pend=%08x/%08x/%08x/%08x | cleared: PCI=%u pend=%08x\n",
			cpu, p.pend0, !!(p.cause0 & CAUSEF_PCI), p.cnt,
			!!(p.cause1 & CAUSEF_PCI), p.pend1, p.vo_pend[0],
			p.vo_pend[1], p.vo_pend[2], p.vo_pend[3],
			!!(p.cause2 & CAUSEF_PCI), p.pend2);
		pr_info("pmu_probe: cpu%d RESULT PERFCTR pending on overflow: %s, cleared after: %s\n",
			cpu, (p.pend1 & PERFCTR_BIT) ? "yes" : "no",
			(p.pend2 & PERFCTR_BIT) ? "no" : "yes");
	}
	if (irq_test)
		irq_delivery_test(np);
	of_node_put(np);
	iounmap(gic);
	return -ECANCELED;
}
module_init(pmu_probe_init);
MODULE_DESCRIPTION("1004K PMU overflow -> GIC local PERFCTR probe");
MODULE_LICENSE("GPL");
