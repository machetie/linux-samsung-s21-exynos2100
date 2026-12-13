// SPDX-License-Identifier: GPL-2.0-only
/*
 * Power key driver for the Samsung S2MPS23 PMIC accessed over Exynos ACPM.
 *
 * Register map, VGPIO IBI monitor/pending-clear registers, and PWRON edge
 * disambiguation follow Samsung's vendor s2mps23_irq.c and s2mps23-key.c
 * for Exynos 2100 (p3s), using the mainline exynos-acpm-protocol and syscon.
 */

#include <linux/bitops.h>
#include <linux/device.h>
#include <linux/err.h>
#include <linux/firmware/samsung/exynos-acpm-protocol.h>
#include <linux/input.h>
#include <linux/interrupt.h>
#include <linux/mfd/syscon.h>
#include <linux/module.h>
#include <linux/of.h>
#include <linux/platform_device.h>
#include <linux/pm.h>
#include <linux/regmap.h>

#define S2MPS23_ACPM_CHAN		2
#define S2MPS23_ACPM_SPEEDY		0
#define S2MPS23_ACPM_TYPE_COMMON	0
#define S2MPS23_ACPM_TYPE_PMIC		1

/* Common / top block registers (type 0) */
#define S2MPS23_COMMON_REG_PMICID	0x0d
#define S2MPS23_COMMON_REG_IRQM		0x10
#define S2MPS23_PMIC_PM_IRQM		BIT(0)

/* PMIC block registers (type 1) */
#define S2MPS23_PMIC_REG_INT1		0x00
#define S2MPS23_PMIC_REG_INT1M		0x07
#define S2MPS23_NUM_IRQ_PMIC_REGS	7
#define S2MPS23_PMIC_REG_STATUS1	0x0e

#define S2MPS23_INT1_PWRONF		BIT(0)
#define S2MPS23_INT1_PWRONR		BIT(1)
#define S2MPS23_STATUS1_PWRON		BIT(0)

/* Exynos 2100 VGPIO_I3C & SYSREG_VGPIO2AP offsets */
#define S2MPS23_VGPIO_MONITOR_OFF	0x1704
#define S2MPS23_IBI0_PMIC_M		BIT(4)
#define S2MPS23_VGPIO_IPRIO_PEND_OFF	0x0290

struct s2mps23_acpm_key {
	struct device *dev;
	struct acpm_handle *acpm;
	struct regmap *vgpio_i3c;
	struct regmap *vgpio_pend;
	struct input_dev *input;
	unsigned int type;
	unsigned int code;
	int irq;
	int irq_fall;
	int irq_rise;
};

static int s2mps23_acpm_read(struct s2mps23_acpm_key *priv, u8 type, u8 reg, u8 *val)
{
	return priv->acpm->ops->pmic.read_reg(priv->acpm, S2MPS23_ACPM_CHAN,
					      type, reg, S2MPS23_ACPM_SPEEDY, val);
}

static int s2mps23_acpm_write(struct s2mps23_acpm_key *priv, u8 type, u8 reg, u8 val)
{
	return priv->acpm->ops->pmic.write_reg(priv->acpm, S2MPS23_ACPM_CHAN,
					       type, reg, S2MPS23_ACPM_SPEEDY, val);
}

static int s2mps23_acpm_bulk_read(struct s2mps23_acpm_key *priv, u8 type, u8 reg,
				  u8 count, u8 *buf)
{
	return priv->acpm->ops->pmic.bulk_read(priv->acpm, S2MPS23_ACPM_CHAN,
					       type, reg, S2MPS23_ACPM_SPEEDY,
					       count, buf);
}

static void s2mps23_vgpio_clear_pending(struct s2mps23_acpm_key *priv)
{
	unsigned int pend = 0;

	if (!regmap_read(priv->vgpio_pend, S2MPS23_VGPIO_IPRIO_PEND_OFF, &pend) && pend)
		regmap_write(priv->vgpio_pend, S2MPS23_VGPIO_IPRIO_PEND_OFF, pend);
}

static void s2mps23_report_pwron(struct s2mps23_acpm_key *priv, int pressed)
{
	input_event(priv->input, priv->type, priv->code, pressed);
	input_sync(priv->input);
}

static irqreturn_t s2mps23_acpm_key_irq_thread(int irq, void *data)
{
	struct s2mps23_acpm_key *priv = data;
	u8 irq_regs[S2MPS23_NUM_IRQ_PMIC_REGS] = {};
	unsigned int ibi = 0;
	u8 int1, status1 = 0;
	int ret;

	if (priv->irq_fall > 0 && priv->irq_rise > 0) {
		ret = s2mps23_acpm_read(priv, S2MPS23_ACPM_TYPE_PMIC,
					S2MPS23_PMIC_REG_STATUS1, &status1);
		if (ret) {
			dev_err_ratelimited(priv->dev, "failed to read STATUS1: %d\n", ret);
			return IRQ_HANDLED;
		}
		if (irq == priv->irq_rise) {
			s2mps23_report_pwron(priv, 1);
			if (!(status1 & S2MPS23_STATUS1_PWRON))
				s2mps23_report_pwron(priv, 0);
		} else {
			s2mps23_report_pwron(priv, 0);
			if (status1 & S2MPS23_STATUS1_PWRON)
				s2mps23_report_pwron(priv, 1);
		}
		pm_wakeup_event(priv->dev, 100);
		return IRQ_HANDLED;
	}

	s2mps23_vgpio_clear_pending(priv);

	ret = regmap_read(priv->vgpio_i3c, S2MPS23_VGPIO_MONITOR_OFF, &ibi);
	if (ret || !(ibi & S2MPS23_IBI0_PMIC_M))
		return IRQ_HANDLED;

	ret = s2mps23_acpm_bulk_read(priv, S2MPS23_ACPM_TYPE_PMIC,
				     S2MPS23_PMIC_REG_INT1,
				     S2MPS23_NUM_IRQ_PMIC_REGS, irq_regs);
	if (ret) {
		dev_err_ratelimited(priv->dev, "failed to read PMIC INT regs: %d\n", ret);
		return IRQ_HANDLED;
	}

	int1 = irq_regs[0];
	if ((int1 & (S2MPS23_INT1_PWRONF | S2MPS23_INT1_PWRONR)) ==
	    (S2MPS23_INT1_PWRONF | S2MPS23_INT1_PWRONR)) {
		/* Both edges arrived between polls: resolve order from live level. */
		ret = s2mps23_acpm_read(priv, S2MPS23_ACPM_TYPE_PMIC,
					S2MPS23_PMIC_REG_STATUS1, &status1);
		if (ret) {
			dev_err_ratelimited(priv->dev, "failed to read STATUS1: %d\n", ret);
			return IRQ_HANDLED;
		}
		if (status1 & S2MPS23_STATUS1_PWRON) {
			s2mps23_report_pwron(priv, 0);
			s2mps23_report_pwron(priv, 1);
		} else {
			s2mps23_report_pwron(priv, 1);
			s2mps23_report_pwron(priv, 0);
		}
		pm_wakeup_event(priv->dev, 100);
		return IRQ_HANDLED;
	}

	if (int1 & S2MPS23_INT1_PWRONR) {
		s2mps23_report_pwron(priv, 1);
		pm_wakeup_event(priv->dev, 100);
	} else if (int1 & S2MPS23_INT1_PWRONF) {
		s2mps23_report_pwron(priv, 0);
		pm_wakeup_event(priv->dev, 100);
	}

	return IRQ_HANDLED;
}

static int s2mps23_acpm_key_init_hw(struct s2mps23_acpm_key *priv)
{
	u8 dummy[S2MPS23_NUM_IRQ_PMIC_REGS] = {};
	u8 pmic_id = 0, status1 = 0;
	int i, ret;

	/* Mask all PMIC IRQ sources before unmasking TOP Master PMIC IRQ. */
	for (i = 0; i < S2MPS23_NUM_IRQ_PMIC_REGS; i++) {
		ret = s2mps23_acpm_write(priv, S2MPS23_ACPM_TYPE_PMIC,
					 S2MPS23_PMIC_REG_INT1M + i, 0xff);
		if (ret)
			return ret;
	}

	ret = s2mps23_acpm_read(priv, S2MPS23_ACPM_TYPE_COMMON,
				S2MPS23_COMMON_REG_PMICID, &pmic_id);
	if (ret)
		return ret;

	ret = s2mps23_acpm_write(priv, S2MPS23_ACPM_TYPE_COMMON,
				 S2MPS23_COMMON_REG_IRQM,
				 (u8)(0xff & ~S2MPS23_PMIC_PM_IRQM));
	if (ret)
		return ret;

	/* Drain any stale latched interrupts from bootloader before arming IRQ. */
	ret = s2mps23_acpm_bulk_read(priv, S2MPS23_ACPM_TYPE_PMIC,
				     S2MPS23_PMIC_REG_INT1,
				     S2MPS23_NUM_IRQ_PMIC_REGS, dummy);
	if (ret)
		return ret;

	s2mps23_vgpio_clear_pending(priv);

	ret = s2mps23_acpm_write(priv, S2MPS23_ACPM_TYPE_PMIC,
				 S2MPS23_PMIC_REG_INT1M,
				 (u8)(0xff & ~(S2MPS23_INT1_PWRONF | S2MPS23_INT1_PWRONR)));
	if (ret)
		return ret;

	ret = s2mps23_acpm_read(priv, S2MPS23_ACPM_TYPE_PMIC,
				S2MPS23_PMIC_REG_STATUS1, &status1);
	if (ret)
		return ret;

	s2mps23_report_pwron(priv, !!(status1 & S2MPS23_STATUS1_PWRON));
	dev_info(priv->dev, "S2MPS23 power key ready (pmic_id=0x%02x, code=%u)\n",
		 pmic_id, priv->code);

	return 0;
}

static int s2mps23_acpm_key_parse_dt(struct device *dev, struct s2mps23_acpm_key *priv,
				     const char **label, bool *wakeup)
{
	struct device_node *child;
	u32 code, type, wk = 0;

	child = of_get_next_available_child(dev->of_node, NULL);
	if (!child)
		return -ENODEV;

	if (of_property_read_u32(child, "linux,code", &code)) {
		of_node_put(child);
		return -EINVAL;
	}

	if (of_property_read_u32(child, "linux,input-type", &type))
		type = EV_KEY;

	of_property_read_string(child, "label", label);
	if (!of_property_read_u32(child, "wakeup", &wk) && wk)
		*wakeup = true;
	if (of_property_read_bool(child, "wakeup-source"))
		*wakeup = true;

	of_node_put(child);
	priv->code = code;
	priv->type = type;

	return 0;
}

static int s2mps23_acpm_key_probe(struct platform_device *pdev)
{
	struct device *dev = &pdev->dev;
	struct device *acpm_dev;
	struct s2mps23_acpm_key *priv;
	const char *label = "sec-pmic-key";
	bool wakeup = device_property_read_bool(dev, "wakeup-source");
	int ret;

	if (!dev->parent || !dev->parent->parent)
		return -ENODEV;
	acpm_dev = dev->parent->parent;

	priv = devm_kzalloc(dev, sizeof(*priv), GFP_KERNEL);
	if (!priv)
		return -ENOMEM;

	priv->dev = dev;
	priv->acpm = devm_acpm_get_by_node(dev, acpm_dev->of_node);
	if (IS_ERR(priv->acpm))
		return dev_err_probe(dev, PTR_ERR(priv->acpm), "failed to get ACPM\n");

	priv->irq_fall = platform_get_irq_byname_optional(pdev, "pwronf");
	if (priv->irq_fall < 0 && priv->irq_fall != -ENXIO)
		return priv->irq_fall;
	priv->irq_rise = platform_get_irq_byname_optional(pdev, "pwronr");
	if (priv->irq_rise < 0 && priv->irq_rise != -ENXIO)
		return priv->irq_rise;

	if (priv->irq_fall <= 0 || priv->irq_rise <= 0) {
		priv->irq_fall = 0;
		priv->irq_rise = 0;

		priv->vgpio_i3c = syscon_regmap_lookup_by_phandle(dev->of_node, "samsung,vgpio-i3c");
		if (IS_ERR(priv->vgpio_i3c))
			return dev_err_probe(dev, PTR_ERR(priv->vgpio_i3c), "missing vgpio-i3c syscon\n");

		priv->vgpio_pend = syscon_regmap_lookup_by_phandle(dev->of_node, "samsung,sysreg-vgpio2ap");
		if (IS_ERR(priv->vgpio_pend))
			return dev_err_probe(dev, PTR_ERR(priv->vgpio_pend), "missing sysreg-vgpio2ap syscon\n");

		priv->irq = platform_get_irq(pdev, 0);
		if (priv->irq < 0)
			return priv->irq;
	}

	ret = s2mps23_acpm_key_parse_dt(dev, priv, &label, &wakeup);
	if (ret)
		return dev_err_probe(dev, ret, "invalid s2mps23-keys DT button node\n");

	priv->input = devm_input_allocate_device(dev);
	if (!priv->input)
		return -ENOMEM;

	priv->input->name = label;
	priv->input->phys = "s2mps23-keys/input0";
	priv->input->id.bustype = BUS_HOST;
	priv->input->id.vendor = 0x0001;
	priv->input->id.product = 0x0001;
	priv->input->id.version = 0x0100;
	input_set_capability(priv->input, priv->type, priv->code);

	platform_set_drvdata(pdev, priv);

	ret = input_register_device(priv->input);
	if (ret)
		return dev_err_probe(dev, ret, "failed to register input device\n");

	if (priv->irq_fall > 0 && priv->irq_rise > 0) {
		u8 pmic_id = 0, status1 = 0;

		ret = s2mps23_acpm_read(priv, S2MPS23_ACPM_TYPE_COMMON,
					S2MPS23_COMMON_REG_PMICID, &pmic_id);
		if (ret)
			return dev_err_probe(dev, ret, "failed to read PMIC ID\n");

		ret = s2mps23_acpm_read(priv, S2MPS23_ACPM_TYPE_PMIC,
					S2MPS23_PMIC_REG_STATUS1, &status1);
		if (ret)
			return dev_err_probe(dev, ret, "failed to read STATUS1\n");

		s2mps23_report_pwron(priv, !!(status1 & S2MPS23_STATUS1_PWRON));
		dev_info(priv->dev, "S2MPS23 power key ready (pmic_id=0x%02x, code=%u)\n",
			 pmic_id, priv->code);

		device_init_wakeup(dev, wakeup);

		ret = devm_request_threaded_irq(dev, priv->irq_fall, NULL,
						s2mps23_acpm_key_irq_thread,
						IRQF_ONESHOT, "s2mps23-pwrkey", priv);
		if (ret)
			return dev_err_probe(dev, ret, "failed to request fall IRQ %d\n",
					     priv->irq_fall);

		ret = devm_request_threaded_irq(dev, priv->irq_rise, NULL,
						s2mps23_acpm_key_irq_thread,
						IRQF_ONESHOT, "s2mps23-pwrkey", priv);
		if (ret)
			return dev_err_probe(dev, ret, "failed to request rise IRQ %d\n",
					     priv->irq_rise);

		return 0;
	}

	ret = s2mps23_acpm_key_init_hw(priv);
	if (ret)
		return dev_err_probe(dev, ret, "failed to initialize S2MPS23 IRQ/key\n");

	device_init_wakeup(dev, wakeup);

	ret = devm_request_threaded_irq(dev, priv->irq, NULL,
					s2mps23_acpm_key_irq_thread,
					IRQF_ONESHOT, "s2mps23-pwrkey", priv);
	if (ret)
		return dev_err_probe(dev, ret, "failed to request IRQ %d\n", priv->irq);

	return 0;
}

static int s2mps23_acpm_key_suspend(struct device *dev)
{
	struct s2mps23_acpm_key *priv = dev_get_drvdata(dev);

	if (device_may_wakeup(dev)) {
		if (priv->irq_fall > 0 && priv->irq_rise > 0) {
			enable_irq_wake(priv->irq_fall);
			enable_irq_wake(priv->irq_rise);
		} else {
			enable_irq_wake(priv->irq);
		}
	}

	return 0;
}

static int s2mps23_acpm_key_resume(struct device *dev)
{
	struct s2mps23_acpm_key *priv = dev_get_drvdata(dev);

	if (device_may_wakeup(dev)) {
		if (priv->irq_fall > 0 && priv->irq_rise > 0) {
			disable_irq_wake(priv->irq_fall);
			disable_irq_wake(priv->irq_rise);
		} else {
			disable_irq_wake(priv->irq);
		}
	}

	return 0;
}

static DEFINE_SIMPLE_DEV_PM_OPS(s2mps23_acpm_key_pm_ops,
				s2mps23_acpm_key_suspend,
				s2mps23_acpm_key_resume);

static const struct of_device_id s2mps23_acpm_key_of_match[] = {
	{ .compatible = "samsung,s2mps23-acpm-keys" },
	{ }
};
MODULE_DEVICE_TABLE(of, s2mps23_acpm_key_of_match);

static struct platform_driver s2mps23_acpm_key_driver = {
	.driver = {
		.name = "s2mps23-acpm-keys",
		.of_match_table = s2mps23_acpm_key_of_match,
		.pm = pm_sleep_ptr(&s2mps23_acpm_key_pm_ops),
	},
	.probe = s2mps23_acpm_key_probe,
};
module_platform_driver(s2mps23_acpm_key_driver);

MODULE_AUTHOR("Omnipha p3s bring-up");
MODULE_DESCRIPTION("Samsung S2MPS23 ACPM PMIC power key driver");
MODULE_LICENSE("GPL");
