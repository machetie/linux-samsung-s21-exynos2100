// SPDX-License-Identifier: GPL-2.0-only
/*
 * Samsung Exynos ACPM protocol based clock driver.
 *
 * Copyright 2025 Linaro Ltd.
 */

#include <dt-bindings/clock/samsung,exynos2100-cmu.h>
#include <linux/array_size.h>
#include <linux/clk.h>
#include <linux/clk-provider.h>
#include <linux/container_of.h>
#include <linux/delay.h>
#include <linux/device/devres.h>
#include <linux/device.h>
#include <linux/err.h>
#include <linux/firmware/samsung/exynos-acpm-protocol.h>
#include <linux/iopoll.h>
#include <linux/module.h>
#include <linux/platform_device.h>
#include <linux/types.h>
#include <linux/units.h>

struct acpm_clk {
	u32 id;
	struct clk_hw hw;
	unsigned int mbox_chan_id;
	struct acpm_handle *handle;
};

struct acpm_clk_variant {
	const char *name;
};

struct acpm_clk_driver_data {
	const struct acpm_clk_variant *clks;
	unsigned int nr_clks;
	unsigned int mbox_chan_id;
};

#define to_acpm_clk(clk) container_of(clk, struct acpm_clk, hw)

#define ACPM_CLK(cname)					\
	{						\
		.name		= cname,		\
	}

static const struct acpm_clk_variant gs101_acpm_clks[] = {
	ACPM_CLK("mif"),
	ACPM_CLK("int"),
	ACPM_CLK("cpucl0"),
	ACPM_CLK("cpucl1"),
	ACPM_CLK("cpucl2"),
	ACPM_CLK("g3d"),
	ACPM_CLK("g3dl2"),
	ACPM_CLK("tpu"),
	ACPM_CLK("intcam"),
	ACPM_CLK("tnr"),
	ACPM_CLK("cam"),
	ACPM_CLK("mfc"),
	ACPM_CLK("disp"),
	ACPM_CLK("bo"),
};

static const struct acpm_clk_driver_data acpm_clk_gs101 = {
	.clks = gs101_acpm_clks,
	.nr_clks = ARRAY_SIZE(gs101_acpm_clks),
	.mbox_chan_id = 0,
};

static unsigned long acpm_clk_recalc_rate(struct clk_hw *hw,
					  unsigned long parent_rate)
{
	struct acpm_clk *clk = to_acpm_clk(hw);

	return clk->handle->ops->dvfs.get_rate(clk->handle, clk->mbox_chan_id,
					       clk->id);
}

static int acpm_clk_set_rate(struct clk_hw *hw, unsigned long rate,
			     unsigned long parent_rate)
{
	struct acpm_clk *clk = to_acpm_clk(hw);

	return clk->handle->ops->dvfs.set_rate(clk->handle, clk->mbox_chan_id,
					       clk->id, rate);
}

static const struct clk_ops acpm_clk_ops = {
	.recalc_rate = acpm_clk_recalc_rate,
	.determine_rate = clk_determine_rate_noop,
	.set_rate = acpm_clk_set_rate,
};

static int acpm_clk_register(struct device *dev, struct acpm_clk *aclk,
			     const char *name)
{
	struct clk_init_data init = {};

	init.name = name;
	init.ops = &acpm_clk_ops;
	aclk->hw.init = &init;

	return devm_clk_hw_register(dev, &aclk->hw);
}

/*
 * Exynos 2100 GPU shader clock. The APM firmware sets PLL_G3D and the GPU rail
 * on a DVFS request for domain 11; its "get frequency" request is not used, the
 * rate is read from PLL_G3D. The clock's parent is the shader gate, without
 * CLK_SET_RATE_PARENT, so that Linux never changes a mux or divider for it.
 *
 * The firmware programs the G3D switch divider and waits for it. The divider's
 * input gate belongs to Linux and must stay on, or the firmware hangs and takes
 * all ACPM services with it.
 */
#define EXYNOS2100_G3D_DVFS_ID		11
#define EXYNOS2100_G3D_DVFS_CHAN	0
#define EXYNOS2100_G3D_BOOT_RATE	(130 * HZ_PER_MHZ)
#define EXYNOS2100_G3D_POLL_US		500
#define EXYNOS2100_G3D_TIMEOUT_US	50000

struct exynos2100_g3d_clk {
	struct clk_hw hw;
	struct device *dev;
	struct acpm_handle *handle;
	struct clk *pll;
	struct clk *switch_gate;
	/* A request or its check failed: send nothing more */
	bool failed;
};

#define to_g3d_clk(c) container_of(c, struct exynos2100_g3d_clk, hw)

/* Ascending. 130 MHz is the boot rate, 221 and 312 MHz were tried by hand. */
static const unsigned long exynos2100_g3d_rates[] = {
	EXYNOS2100_G3D_BOOT_RATE, 221 * HZ_PER_MHZ, 312 * HZ_PER_MHZ,
};

static unsigned long exynos2100_g3d_recalc_rate(struct clk_hw *hw,
						unsigned long parent_rate)
{
	/*
	 * The cached PLL rate: this clock is a descendant of PLL_G3D, and
	 * clk_get_rate() on the PLL recalculates its descendants, so calling it
	 * here would recurse. Whoever needs a fresh reading calls it first.
	 */
	return clk_hw_get_rate(__clk_get_hw(to_g3d_clk(hw)->pll));
}

static int exynos2100_g3d_determine_rate(struct clk_hw *hw,
					 struct clk_rate_request *req)
{
	struct exynos2100_g3d_clk *g3d = to_g3d_clk(hw);
	unsigned long rate = exynos2100_g3d_rates[0];
	unsigned long now;
	unsigned int i;

	/* Reads the hardware and refreshes the rate that recalc_rate returns */
	now = clk_get_rate(g3d->pll);

	/*
	 * After a failure every request resolves to the current rate, which
	 * makes clk_set_rate() a successful no-op: no retry, no error loop.
	 */
	if (g3d->failed) {
		req->rate = now;
		return 0;
	}

	for (i = 1; i < ARRAY_SIZE(exynos2100_g3d_rates); i++)
		if (exynos2100_g3d_rates[i] <= req->rate)
			rate = exynos2100_g3d_rates[i];
	req->rate = rate;

	return 0;
}

/* Send one request and wait until PLL_G3D reads the new rate */
static int exynos2100_g3d_request(struct exynos2100_g3d_clk *g3d,
				  unsigned long rate)
{
	unsigned long now;
	int ret;

	ret = g3d->handle->ops->dvfs.set_rate(g3d->handle,
					      EXYNOS2100_G3D_DVFS_CHAN,
					      EXYNOS2100_G3D_DVFS_ID, rate);
	if (ret)
		return ret;

	ret = read_poll_timeout(clk_get_rate, now, now == rate,
				EXYNOS2100_G3D_POLL_US,
				EXYNOS2100_G3D_TIMEOUT_US, true, g3d->pll);
	/* Matching dividers do not prove lock and mux switch: give them time */
	if (!ret)
		usleep_range(1000, 2000);

	return ret ? -ERANGE : 0;
}

static int exynos2100_g3d_set_rate(struct clk_hw *hw, unsigned long rate,
				   unsigned long parent_rate)
{
	struct exynos2100_g3d_clk *g3d = to_g3d_clk(hw);
	int ret;

	/* CCF ignores this return value: the latch and the log are what count */
	if (g3d->failed)
		return -EIO;

	ret = exynos2100_g3d_request(g3d, rate);
	if (!ret)
		return 0;

	g3d->failed = true;
	if (ret != -ERANGE) {
		/* No answer: the firmware is probably gone, send nothing */
		dev_err(g3d->dev,
			"G3D: request for %lu Hz failed (%d), GPU DVFS disabled until reboot\n",
			rate, ret);
		return ret;
	}

	dev_err(g3d->dev,
		"G3D: PLL reads %lu Hz after asking for %lu Hz, GPU DVFS disabled until reboot\n",
		clk_get_rate(g3d->pll), rate);
	if (rate != EXYNOS2100_G3D_BOOT_RATE &&
	    exynos2100_g3d_request(g3d, EXYNOS2100_G3D_BOOT_RATE))
		dev_err(g3d->dev, "G3D: return to the boot rate failed\n");

	return ret;
}

static const struct clk_ops exynos2100_g3d_clk_ops = {
	.recalc_rate = exynos2100_g3d_recalc_rate,
	.determine_rate = exynos2100_g3d_determine_rate,
	.set_rate = exynos2100_g3d_set_rate,
};

static void exynos2100_g3d_release_gate(void *data)
{
	struct exynos2100_g3d_clk *g3d = data;

	/* A firmware that stopped half way must not lose its clock */
	if (!g3d->failed)
		clk_disable_unprepare(g3d->switch_gate);
}

static int exynos2100_acpm_clk_probe(struct platform_device *pdev)
{
	static const char * const parent = "gout_g3d_gpu_clk_stacks";
	struct device *dev = &pdev->dev;
	struct device_node *np = dev->parent->of_node;
	struct clk_hw_onecell_data *clk_data;
	struct exynos2100_g3d_clk *g3d;
	struct clk_init_data init = {};
	int ret;

	g3d = devm_kzalloc(dev, sizeof(*g3d), GFP_KERNEL);
	clk_data = devm_kzalloc(dev, struct_size(clk_data, hws, 1), GFP_KERNEL);
	if (!g3d || !clk_data)
		return -ENOMEM;

	g3d->dev = dev;
	g3d->handle = devm_acpm_get_by_node(dev, np);
	if (IS_ERR(g3d->handle))
		return dev_err_probe(dev, PTR_ERR(g3d->handle),
				     "Failed to get acpm handle\n");

	g3d->pll = devm_get_clk_from_child(dev, np, "g3d_pll");
	if (IS_ERR(g3d->pll))
		return dev_err_probe(dev, PTR_ERR(g3d->pll),
				     "Failed to get PLL_G3D\n");

	g3d->switch_gate = devm_get_clk_from_child(dev, np, "g3d_switch");
	if (IS_ERR(g3d->switch_gate))
		return dev_err_probe(dev, PTR_ERR(g3d->switch_gate),
				     "Failed to get the G3D switch gate\n");

	ret = clk_prepare_enable(g3d->switch_gate);
	if (ret)
		return dev_err_probe(dev, ret,
				     "Failed to enable the G3D switch gate\n");
	ret = devm_add_action_or_reset(dev, exynos2100_g3d_release_gate, g3d);
	if (ret)
		return ret;

	clk_get_rate(g3d->pll);

	init.name = "acpm_g3d_shader";
	init.ops = &exynos2100_g3d_clk_ops;
	init.parent_names = &parent;
	init.num_parents = 1;
	init.flags = CLK_GET_RATE_NOCACHE;
	g3d->hw.init = &init;

	ret = devm_clk_hw_register(dev, &g3d->hw);
	if (ret)
		return dev_err_probe(dev, ret, "Failed to register clock\n");

	clk_data->num = 1;
	clk_data->hws[CLK_ACPM_G3D_SHADER] = &g3d->hw;

	return devm_of_clk_add_hw_provider(dev, of_clk_hw_onecell_get,
					   clk_data);
}

static int acpm_clk_probe(struct platform_device *pdev)
{
	struct acpm_handle *acpm_handle;
	struct clk_hw_onecell_data *clk_data;
	struct clk_hw **hws;
	struct device *dev = &pdev->dev;
	struct acpm_clk *aclks;
	unsigned int mbox_chan_id;
	int i, err, count;

	if (platform_get_device_id(pdev)->driver_data)
		return exynos2100_acpm_clk_probe(pdev);

	acpm_handle = devm_acpm_get_by_node(dev, dev->parent->of_node);
	if (IS_ERR(acpm_handle))
		return dev_err_probe(dev, PTR_ERR(acpm_handle),
				     "Failed to get acpm handle\n");

	count = acpm_clk_gs101.nr_clks;
	mbox_chan_id = acpm_clk_gs101.mbox_chan_id;

	clk_data = devm_kzalloc(dev, struct_size(clk_data, hws, count),
				GFP_KERNEL);
	if (!clk_data)
		return -ENOMEM;

	clk_data->num = count;
	hws = clk_data->hws;

	aclks = devm_kcalloc(dev, count, sizeof(*aclks), GFP_KERNEL);
	if (!aclks)
		return -ENOMEM;

	for (i = 0; i < count; i++) {
		struct acpm_clk *aclk = &aclks[i];

		/*
		 * The code assumes the clock IDs start from zero,
		 * are sequential and do not have gaps.
		 */
		aclk->id = i;
		aclk->handle = acpm_handle;
		aclk->mbox_chan_id = mbox_chan_id;

		hws[i] = &aclk->hw;

		err = acpm_clk_register(dev, aclk,
					acpm_clk_gs101.clks[i].name);
		if (err)
			return dev_err_probe(dev, err,
					     "Failed to register clock\n");
	}

	return devm_of_clk_add_hw_provider(dev, of_clk_hw_onecell_get,
					   clk_data);
}

static const struct platform_device_id acpm_clk_id[] = {
	{ .name = "gs101-acpm-clk" },
	{ .name = "exynos2100-acpm-clk", .driver_data = 1 },
	{ }
};
MODULE_DEVICE_TABLE(platform, acpm_clk_id);

static struct platform_driver acpm_clk_driver = {
	.driver	= {
		.name = "acpm-clocks",
	},
	.probe = acpm_clk_probe,
	.id_table = acpm_clk_id,
};
module_platform_driver(acpm_clk_driver);

MODULE_AUTHOR("Tudor Ambarus <tudor.ambarus@linaro.org>");
MODULE_DESCRIPTION("Samsung Exynos ACPM clock driver");
MODULE_LICENSE("GPL");
