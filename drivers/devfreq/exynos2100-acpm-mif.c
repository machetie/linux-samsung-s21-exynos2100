// SPDX-License-Identifier: GPL-2.0-only
/*
 * Memory interface (MIF) frequency scaling for Samsung Exynos 2100 through
 * the ACPM firmware. EXPERIMENTAL: a request the DRAM cannot take hangs the
 * machine at once. Off until the "enable" parameter is set.
 *
 * The APM firmware owns the PLLs, the rails and the DRAM timing; the kernel
 * sends the same frequency request as for the CPU clusters, with clock id 0.
 *
 * There is no load measurement (the vendor driver uses the PPMU counters), so
 * this is not a load governor. The level is
 *
 *	max(target_khz, devfreq min_freq), capped by devfreq max_freq,
 *	then raised to the floor the CPU clusters need
 *
 * and never below 1352000 kHz, the vendor's floor while DisplayPort is on
 * (it needs 2028000 kHz from a 500 MHz pixel clock; set target_khz for that).
 */

#include <linux/cpufreq.h>
#include <linux/delay.h>
#include <linux/devfreq.h>
#include <linux/firmware/samsung/exynos-acpm-protocol.h>
#include <linux/io.h>
#include <linux/module.h>
#include <linux/of.h>
#include <linux/platform_device.h>
#include <linux/pm_opp.h>
#include <linux/pm_qos.h>
#include <linux/reboot.h>
#include <linux/units.h>
#include <linux/workqueue.h>

#define MIF_ACPM_ID		0
#define MIF_BOOT_KHZ		3172000

#define CMU_MIF_BASE		0x1c000000
#define CMU_MIF_SIZE		0x1000
#define PLL_CON3_MIF_MAIN	0x10c
#define PLL_CON3_MIF_SUB	0x14c
#define PLL_CON0_MUX_DDRPHY2X	0x600

/* Vendor DVFS-manager table: mid or prime CPU at or above this needs MIF */
#define CPU_HIGH_KHZ		2080000
#define CPU_HIGH_MIF_KHZ	2288000
#define CPU_RELEASE_MS		500

/* Hz, ascending. The vendor PLL table has lower levels; not offered. */
static unsigned long mif_table[] = {
	1352000000, 1716000000, 2028000000, 2288000000,
	2535000000UL, 2730000000UL, 3172000000UL,
};

/* Vendor pll_mif_{main,sub}_rate_table; MIF is half the PLL rate. */
static const struct {
	u16 m;
	u8 p, s;
	u32 khz;
} mif_pll[] = {
	{ 366, 3, 0, 3172000 }, { 315, 3, 0, 2730000 }, { 390, 4, 0, 2535000 },
	{ 264, 3, 0, 2288000 }, { 234, 3, 0, 2028000 }, { 198, 3, 0, 1716000 },
	{ 592, 5, 1, 1539000 }, { 312, 3, 1, 1352000 }, { 234, 3, 1, 1014000 },
	{ 195, 3, 1,  845000 }, { 156, 3, 1,  676000 }, { 252, 3, 2,  546000 },
	{ 259, 4, 2,  421000 },
};

static unsigned int dvfs_chan;
module_param(dvfs_chan, uint, 0444);
MODULE_PARM_DESC(dvfs_chan, "ACPM channel for DVFS requests (default: 0)");

static bool verify = true;
module_param(verify, bool, 0444);
MODULE_PARM_DESC(verify, "Check each change against the CMU_MIF registers (default: Y)");

static unsigned int target_khz = MIF_BOOT_KHZ;
static bool enable;

static DEFINE_MUTEX(mif_param_lock);
static struct acpm_handle *acpm;
static struct devfreq *mif_df;
static void __iomem *cmu_mif;
static unsigned int sent_khz;	/* last request, 0 before the first one */
static bool failed;		/* a request or check failed: send nothing more */
/* mid, prime; both under devfreq->lock */
static bool cpu_now[2];		/* at or about to reach CPU_HIGH_KHZ */
static bool cpu_high[2];	/* the same, released late */
static const unsigned int cpu_high_cpu[2] = { 4, 7 };

/* MIF rate from the CMU registers in kHz, 0 if it cannot be decoded */
static unsigned int mif_hw_khz(void)
{
	u32 mux, con, m, p, s;
	unsigned int i;

	mux = (readl(cmu_mif + PLL_CON0_MUX_DDRPHY2X) >> 4) & 0x3;
	if (mux != 2 && mux != 3)	/* oscillator or switch clock */
		return 0;

	con = readl(cmu_mif + (mux == 2 ? PLL_CON3_MIF_MAIN :
					  PLL_CON3_MIF_SUB));
	m = (con >> 16) & 0x3ff;
	p = (con >> 8) & 0x3f;
	s = con & 0x7;

	for (i = 0; i < ARRAY_SIZE(mif_pll); i++)
		if (mif_pll[i].m == m && mif_pll[i].p == p && mif_pll[i].s == s)
			return mif_pll[i].khz;

	return 0;
}

static int mif_send(struct device *dev, unsigned int khz)
{
	unsigned int hw = 0;
	int ret;

	dev_info(dev, "MIF: requesting %u kHz (previous request %u)\n",
		 khz, sent_khz);

	ret = acpm->ops->dvfs.set_rate(acpm, dvfs_chan, MIF_ACPM_ID,
				       (unsigned long)khz * HZ_PER_KHZ);
	if (ret) {
		failed = true;
		dev_err(dev, "MIF: request failed (%d), giving up\n", ret);
		return ret;
	}
	sent_khz = khz;

	if (!verify)
		return 0;

	/* The reply is not known to mean that the switch has finished. */
	msleep(20);
	hw = mif_hw_khz();
	dev_info(dev, "MIF: hardware reads %u kHz\n", hw);
	if (hw < khz) {
		failed = true;
		dev_err(dev, "MIF: asked %u kHz, hardware %u kHz, asking for %u once, then giving up\n",
			khz, hw, MIF_BOOT_KHZ);
		if (!acpm->ops->dvfs.set_rate(acpm, dvfs_chan, MIF_ACPM_ID,
					      (unsigned long)MIF_BOOT_KHZ *
					      HZ_PER_KHZ))
			sent_khz = MIF_BOOT_KHZ;
		return -EIO;
	}

	return 0;
}

static unsigned int mif_wanted_khz(struct device *dev, unsigned long lower_hz)
{
	s32 qos_max = dev_pm_qos_read_value(dev, DEV_PM_QOS_MAX_FREQUENCY);
	unsigned int khz, i;

	khz = max_t(unsigned int, READ_ONCE(target_khz), lower_hz / HZ_PER_KHZ);
	if (qos_max > 0)
		khz = min_t(unsigned int, khz, qos_max);
	if (cpu_high[0] || cpu_high[1])
		khz = max_t(unsigned int, khz, CPU_HIGH_MIF_KHZ);

	/* Round up to a level; the lowest level is the hard floor. */
	for (i = 0; i < ARRAY_SIZE(mif_table) - 1; i++)
		if (mif_table[i] / HZ_PER_KHZ >= khz)
			break;

	return mif_table[i] / HZ_PER_KHZ;
}

/* Called with devfreq->lock held */
static int mif_target(struct device *dev, unsigned long *freq, u32 flags)
{
	unsigned int khz;
	int ret = 0;

	if (failed)
		return -EIO;

	if (enable)
		khz = mif_wanted_khz(dev, *freq);
	else if (sent_khz)
		khz = MIF_BOOT_KHZ;	/* switched off: back to boot rate */
	else
		khz = 0;		/* never enabled: send nothing */

	if (khz && khz != sent_khz)
		ret = mif_send(dev, khz);

	*freq = (unsigned long)(sent_khz ?: MIF_BOOT_KHZ) * HZ_PER_KHZ;

	return ret;
}

static int mif_get_cur_freq(struct device *dev, unsigned long *freq)
{
	/* What was last asked for; "hw_khz" has the register readout. */
	*freq = (unsigned long)(sent_khz ?: MIF_BOOT_KHZ) * HZ_PER_KHZ;

	return 0;
}

/* No load source: report idle, so devfreq hands mif_target() its lower bound */
static int mif_get_dev_status(struct device *dev,
			      struct devfreq_dev_status *stat)
{
	stat->busy_time = 0;
	stat->total_time = 1;
	mif_get_cur_freq(dev, &stat->current_frequency);

	return 0;
}

static struct devfreq_dev_profile mif_profile = {
	.initial_freq	= (unsigned long)MIF_BOOT_KHZ * HZ_PER_KHZ,
	.target		= mif_target,
	.get_cur_freq	= mif_get_cur_freq,
	.get_dev_status	= mif_get_dev_status,
	.freq_table	= mif_table,
	.max_state	= ARRAY_SIZE(mif_table),
};

static void mif_update(void)
{
	if (!mif_df)
		return;

	mutex_lock(&mif_df->lock);
	update_devfreq(mif_df);
	mutex_unlock(&mif_df->lock);
}

/* Called with devfreq->lock held */
static void mif_read_cpus(void)
{
	unsigned int i;

	for (i = 0; i < ARRAY_SIZE(cpu_high); i++) {
		/* or-ed: a transition between PRE and POSTCHANGE still counts */
		cpu_now[i] |= cpufreq_quick_get(cpu_high_cpu[i]) >=
			      CPU_HIGH_KHZ;
		cpu_high[i] = cpu_now[i];
	}
}

static void mif_release_work_fn(struct work_struct *work)
{
	unsigned int i;

	mutex_lock(&mif_df->lock);
	for (i = 0; i < ARRAY_SIZE(cpu_high); i++)
		cpu_high[i] = cpu_now[i];
	update_devfreq(mif_df);
	mutex_unlock(&mif_df->lock);
}

static DECLARE_DELAYED_WORK(mif_release_work, mif_release_work_fn);

/* Raise MIF before a mid or prime cluster speeds up, lower it a while after */
static int mif_cpufreq_notify(struct notifier_block *nb, unsigned long event,
			      void *data)
{
	struct cpufreq_freqs *freqs = data;
	unsigned int i;

	for (i = 0; i < ARRAY_SIZE(cpu_high); i++) {
		if (!cpumask_test_cpu(cpu_high_cpu[i],
				      freqs->policy->related_cpus))
			continue;

		mutex_lock(&mif_df->lock);
		if (event == CPUFREQ_PRECHANGE && freqs->new >= CPU_HIGH_KHZ) {
			cpu_now[i] = true;
			if (!cpu_high[i]) {
				cpu_high[i] = true;
				update_devfreq(mif_df);
			}
		} else if (event == CPUFREQ_POSTCHANGE &&
			   freqs->new < CPU_HIGH_KHZ && cpu_now[i]) {
			cpu_now[i] = false;
			mod_delayed_work(system_wq, &mif_release_work,
					 msecs_to_jiffies(CPU_RELEASE_MS));
		}
		mutex_unlock(&mif_df->lock);
	}

	return NOTIFY_OK;
}

static struct notifier_block mif_cpufreq_nb = {
	.notifier_call = mif_cpufreq_notify,
};

/* Before reboot or unload: back to the boot rate, for good */
static void mif_restore(struct devfreq *df)
{
	mutex_lock(&df->lock);
	enable = false;
	update_devfreq(df);
	mutex_unlock(&df->lock);
}

static int mif_reboot_notify(struct notifier_block *nb, unsigned long event,
			     void *data)
{
	mif_restore(mif_df);

	return NOTIFY_OK;
}

static struct notifier_block mif_reboot_nb = {
	.notifier_call = mif_reboot_notify,
};

static int mif_enable_set(const char *val, const struct kernel_param *kp)
{
	bool on;
	int ret;

	ret = kstrtobool(val, &on);
	if (ret)
		return ret;

	guard(mutex)(&mif_param_lock);

	if (!mif_df) {		/* on the insmod command line */
		enable = on;
		return 0;
	}

	mutex_lock(&mif_df->lock);
	if (on && failed) {
		ret = -EIO;
	} else if (on && (!cpufreq_quick_get(cpu_high_cpu[0]) ||
			  !cpufreq_quick_get(cpu_high_cpu[1]))) {
		/* Their rate, and so the floor they need, would be unknown. */
		dev_err(mif_df->dev.parent,
			"MIF: CPU frequency driver not loaded: not enabling\n");
		ret = -ENODEV;
	} else if (on && verify && !sent_khz && mif_hw_khz() != MIF_BOOT_KHZ) {
		/* Either the decode or the assumption about boot is wrong. */
		dev_err(mif_df->dev.parent,
			"MIF: hardware reads %u kHz, not %u: not enabling\n",
			mif_hw_khz(), MIF_BOOT_KHZ);
		ret = -ENODEV;
	} else {
		enable = on;
		if (on)
			mif_read_cpus();
		ret = update_devfreq(mif_df);
	}
	mutex_unlock(&mif_df->lock);

	return ret;
}

static const struct kernel_param_ops mif_enable_ops = {
	.set = mif_enable_set,
	.get = param_get_bool,
};
module_param_cb(enable, &mif_enable_ops, &enable, 0644);
MODULE_PARM_DESC(enable, "Scale MIF (default: N; N again restores the boot rate)");

static int mif_target_set(const char *val, const struct kernel_param *kp)
{
	int ret;

	guard(mutex)(&mif_param_lock);

	ret = param_set_uint(val, kp);
	if (!ret)
		mif_update();

	return ret;
}

static const struct kernel_param_ops mif_target_ops = {
	.set = mif_target_set,
	.get = param_get_uint,
};
module_param_cb(target_khz, &mif_target_ops, &target_khz, 0644);
MODULE_PARM_DESC(target_khz, "MIF level wanted when enabled, kHz (default: 3172000)");

static int mif_hw_get(char *buf, const struct kernel_param *kp)
{
	guard(mutex)(&mif_param_lock);

	if (!mif_df)
		return -ENODEV;

	return sysfs_emit(buf, "%u\n", mif_hw_khz());
}

static const struct kernel_param_ops mif_hw_ops = {
	.get = mif_hw_get,
};
module_param_cb(hw_khz, &mif_hw_ops, NULL, 0444);
MODULE_PARM_DESC(hw_khz, "MIF rate decoded from the CMU registers, 0 if unknown");

static void mif_remove_opps(void *dev)
{
	dev_pm_opp_remove_all_dynamic(dev);
}

static int mif_probe(struct platform_device *pdev)
{
	struct device *dev = &pdev->dev;
	struct device_node *np;
	struct devfreq *df;
	unsigned int i;
	int ret;

	np = of_find_compatible_node(NULL, NULL, "samsung,exynos2100-acpm-ipc");
	if (!np)
		return -ENODEV;

	acpm = devm_acpm_get_by_node(dev, np);
	of_node_put(np);
	if (IS_ERR(acpm))
		return dev_err_probe(dev, PTR_ERR(acpm),
				     "failed to get ACPM handle\n");

	cmu_mif = devm_ioremap(dev, CMU_MIF_BASE, CMU_MIF_SIZE);
	if (!cmu_mif)
		return -ENOMEM;

	/* The devfreq core takes its frequency limits from the OPPs. */
	ret = devm_add_action_or_reset(dev, mif_remove_opps, dev);
	if (ret)
		return ret;
	for (i = 0; i < ARRAY_SIZE(mif_table); i++) {
		ret = dev_pm_opp_add(dev, mif_table[i], 0);
		if (ret)
			return ret;
	}

	df = devm_devfreq_add_device(dev, &mif_profile,
				     DEVFREQ_GOV_SIMPLE_ONDEMAND, NULL);
	if (IS_ERR(df))
		return PTR_ERR(df);

	scoped_guard(mutex, &mif_param_lock)
		mif_df = df;

	ret = cpufreq_register_notifier(&mif_cpufreq_nb,
					CPUFREQ_TRANSITION_NOTIFIER);
	if (ret)
		goto err_df;

	ret = register_reboot_notifier(&mif_reboot_nb);
	if (ret) {
		cpufreq_unregister_notifier(&mif_cpufreq_nb,
					    CPUFREQ_TRANSITION_NOTIFIER);
		goto err_df;
	}

	if (enable) {
		enable = false;
		mif_enable_set("1", NULL);
	}

	dev_info(dev, "loaded, %s\n", enable ? "enabled" : "disabled");

	return 0;

err_df:
	scoped_guard(mutex, &mif_param_lock)
		mif_df = NULL;

	return ret;
}

static void mif_remove(struct platform_device *pdev)
{
	struct devfreq *df = mif_df;

	unregister_reboot_notifier(&mif_reboot_nb);
	cpufreq_unregister_notifier(&mif_cpufreq_nb,
				    CPUFREQ_TRANSITION_NOTIFIER);
	cancel_delayed_work_sync(&mif_release_work);
	scoped_guard(mutex, &mif_param_lock) {
		mif_df = NULL;
	}
	/* The parameters can no longer reach the device. */
	mif_restore(df);
}

static struct platform_driver mif_platdrv = {
	.probe	= mif_probe,
	.remove	= mif_remove,
	.driver	= {
		.name = "exynos2100-acpm-mif",
	},
};

static struct platform_device *mif_pdev;

static int __init mif_module_init(void)
{
	int ret;

	if (!of_machine_is_compatible("samsung,exynos2100"))
		return -ENODEV;

	ret = platform_driver_register(&mif_platdrv);
	if (ret)
		return ret;

	mif_pdev = platform_device_register_simple("exynos2100-acpm-mif",
						   PLATFORM_DEVID_NONE, NULL, 0);
	if (IS_ERR(mif_pdev)) {
		platform_driver_unregister(&mif_platdrv);
		return PTR_ERR(mif_pdev);
	}

	return 0;
}
module_init(mif_module_init);

static void __exit mif_module_exit(void)
{
	platform_device_unregister(mif_pdev);
	platform_driver_unregister(&mif_platdrv);
}
module_exit(mif_module_exit);

MODULE_DESCRIPTION("Samsung Exynos 2100 ACPM memory interface frequency driver");
MODULE_LICENSE("GPL");
