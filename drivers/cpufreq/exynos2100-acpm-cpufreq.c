// SPDX-License-Identifier: GPL-2.0-only
/*
 * CPU frequency scaling for Samsung Exynos 2100 through the ACPM firmware.
 *
 * The APM firmware owns the PLLs and the rails: the kernel asks for a
 * frequency per cluster and the firmware picks the voltage. Measured on an
 * SM-G998B, the firmware programs whatever frequency is requested (timing a
 * fixed loop tracks the request within about 1 % from 400 MHz to 2.2 GHz), so
 * the tables below are plain 100 MHz steps between the vendor limits. Its
 * "get frequency" request keeps returning the boot value, so the current
 * frequency is tracked here instead.
 */

#include <linux/cpu.h>
#include <linux/cpufreq.h>
#include <linux/firmware/samsung/exynos-acpm-protocol.h>
#include <linux/module.h>
#include <linux/of.h>
#include <linux/platform_device.h>
#include <linux/units.h>

#define NR_CLUSTERS		3
#define MAX_FREQS		32

struct e2100_cluster {
	const char *name;
	unsigned int first_cpu;
	unsigned int last_cpu;
	unsigned int acpm_id;
	unsigned int khz[MAX_FREQS];
	unsigned int nr_khz;
	unsigned int cur_khz;
	struct cpufreq_frequency_table table[MAX_FREQS + 1];
};

/*
 * Vendor limits: 400000-2210000 (little), 533000-2808000 (mid),
 * 533000-2912000 (prime). Mid and prime are capped at the vendor's
 * "max-freq-wo-afm" (2080000): above it the vendor kernel relies on an
 * over-current monitor that mainline does not have.
 */
#define MID_KHZ	533000, 600000, 700000, 800000, 900000, 1000000, 1100000, \
		1200000, 1300000, 1400000, 1500000, 1600000, 1700000, \
		1800000, 1900000, 2000000, 2080000

static struct e2100_cluster clusters[NR_CLUSTERS] = {
	{ .name = "cl0", .first_cpu = 0, .last_cpu = 3, .acpm_id = 2,
	  .khz = { 400000, 500000, 600000, 700000, 800000, 900000, 1000000,
		   1100000, 1200000, 1300000, 1400000, 1500000, 1600000,
		   1700000, 1800000, 1900000, 2000000, 2100000, 2210000 },
	  .nr_khz = 19 },
	{ .name = "cl1", .first_cpu = 4, .last_cpu = 6, .acpm_id = 3,
	  .khz = { MID_KHZ }, .nr_khz = 17 },
	{ .name = "cl2", .first_cpu = 7, .last_cpu = 7, .acpm_id = 4,
	  .khz = { MID_KHZ }, .nr_khz = 17 },
};

module_param_array_named(cl0_khz, clusters[0].khz, uint, &clusters[0].nr_khz, 0444);
module_param_array_named(cl1_khz, clusters[1].khz, uint, &clusters[1].nr_khz, 0444);
module_param_array_named(cl2_khz, clusters[2].khz, uint, &clusters[2].nr_khz, 0444);
MODULE_PARM_DESC(cl0_khz, "Little cluster frequencies in kHz, ascending");
MODULE_PARM_DESC(cl1_khz, "Mid cluster frequencies in kHz, ascending");
MODULE_PARM_DESC(cl2_khz, "Prime cluster frequencies in kHz, ascending");

/*
 * The vendor tree's "acpm_dvfs" node names channel 5, but that queue has one
 * slot and never drains; the clock interface (cal_if) uses channel 0, as on
 * gs101.
 */
static unsigned int dvfs_chan;
module_param(dvfs_chan, uint, 0444);
MODULE_PARM_DESC(dvfs_chan, "ACPM channel for DVFS requests (default: 0)");

static struct acpm_handle *acpm;

static struct e2100_cluster *cpu_to_cluster(unsigned int cpu)
{
	unsigned int i;

	for (i = 0; i < NR_CLUSTERS; i++)
		if (cpu >= clusters[i].first_cpu && cpu <= clusters[i].last_cpu)
			return &clusters[i];

	return NULL;
}

static unsigned int e2100_cpufreq_get(unsigned int cpu)
{
	struct e2100_cluster *cl = cpu_to_cluster(cpu);

	if (!cl)
		return 0;

	if (cl->cur_khz)
		return cl->cur_khz;

	return acpm->ops->dvfs.get_rate(acpm, dvfs_chan, cl->acpm_id) /
	       HZ_PER_KHZ;
}

static int e2100_cpufreq_target_index(struct cpufreq_policy *policy,
				      unsigned int index)
{
	struct e2100_cluster *cl = policy->driver_data;
	unsigned int khz = cl->table[index].frequency;
	int ret;

	ret = acpm->ops->dvfs.set_rate(acpm, dvfs_chan, cl->acpm_id,
				       (unsigned long)khz * HZ_PER_KHZ);
	if (!ret)
		cl->cur_khz = khz;

	return ret;
}

static int e2100_cpufreq_init(struct cpufreq_policy *policy)
{
	struct e2100_cluster *cl = cpu_to_cluster(policy->cpu);
	unsigned int cpu;

	if (!cl)
		return -ENODEV;

	for (cpu = cl->first_cpu; cpu <= cl->last_cpu; cpu++)
		if (cpu_possible(cpu))
			cpumask_set_cpu(cpu, policy->cpus);

	policy->driver_data = cl;
	policy->freq_table = cl->table;
	policy->cpuinfo.transition_latency = 500 * NSEC_PER_USEC;

	return 0;
}

static struct cpufreq_driver e2100_cpufreq_driver = {
	.name		= "exynos2100-acpm",
	.flags		= CPUFREQ_IS_COOLING_DEV |
			  CPUFREQ_NEED_INITIAL_FREQ_CHECK,
	.verify		= cpufreq_generic_frequency_table_verify,
	.target_index	= e2100_cpufreq_target_index,
	.get		= e2100_cpufreq_get,
	.init		= e2100_cpufreq_init,
};

static int e2100_cpufreq_probe(struct platform_device *pdev)
{
	struct device *dev = &pdev->dev;
	struct device_node *np;
	unsigned int i, j;

	np = of_find_compatible_node(NULL, NULL, "samsung,exynos2100-acpm-ipc");
	if (!np)
		return -ENODEV;

	acpm = devm_acpm_get_by_node(dev, np);
	of_node_put(np);
	if (IS_ERR(acpm))
		return dev_err_probe(dev, PTR_ERR(acpm),
				     "failed to get ACPM handle\n");

	for (i = 0; i < NR_CLUSTERS; i++) {
		struct e2100_cluster *cl = &clusters[i];

		if (!cl->nr_khz || cl->nr_khz > MAX_FREQS)
			return -EINVAL;

		for (j = 0; j < cl->nr_khz; j++) {
			if (j && cl->khz[j] <= cl->khz[j - 1])
				return dev_err_probe(dev, -EINVAL,
						     "%s: table not ascending\n",
						     cl->name);
			cl->table[j].driver_data = j;
			cl->table[j].frequency = cl->khz[j];
		}
		cl->table[j].frequency = CPUFREQ_TABLE_END;

		dev_info(dev, "%s: firmware reports %lu kHz, %u steps %u-%u kHz\n",
			 cl->name,
			 acpm->ops->dvfs.get_rate(acpm, dvfs_chan,
						  cl->acpm_id) / HZ_PER_KHZ,
			 cl->nr_khz, cl->khz[0], cl->khz[cl->nr_khz - 1]);
	}

	return cpufreq_register_driver(&e2100_cpufreq_driver);
}

static void e2100_cpufreq_remove(struct platform_device *pdev)
{
	cpufreq_unregister_driver(&e2100_cpufreq_driver);
}

static struct platform_driver e2100_cpufreq_platdrv = {
	.probe	= e2100_cpufreq_probe,
	.remove	= e2100_cpufreq_remove,
	.driver	= {
		.name = "exynos2100-acpm-cpufreq",
	},
};

static struct platform_device *e2100_pdev;

static int __init e2100_cpufreq_module_init(void)
{
	int ret;

	if (!of_machine_is_compatible("samsung,exynos2100"))
		return -ENODEV;

	ret = platform_driver_register(&e2100_cpufreq_platdrv);
	if (ret)
		return ret;

	e2100_pdev = platform_device_register_simple("exynos2100-acpm-cpufreq",
						     PLATFORM_DEVID_NONE, NULL, 0);
	if (IS_ERR(e2100_pdev)) {
		platform_driver_unregister(&e2100_cpufreq_platdrv);
		return PTR_ERR(e2100_pdev);
	}

	return 0;
}
module_init(e2100_cpufreq_module_init);

static void __exit e2100_cpufreq_module_exit(void)
{
	platform_device_unregister(e2100_pdev);
	platform_driver_unregister(&e2100_cpufreq_platdrv);
}
module_exit(e2100_cpufreq_module_exit);

MODULE_DESCRIPTION("Samsung Exynos 2100 ACPM CPU frequency driver");
MODULE_LICENSE("GPL");
