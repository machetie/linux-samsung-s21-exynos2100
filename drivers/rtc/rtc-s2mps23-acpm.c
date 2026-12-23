// SPDX-License-Identifier: GPL-2.0-only
/*
 * RTC driver for Samsung S2MPS23 PMIC accessed over Exynos ACPM IPC.
 *
 * Copyright (C) 2026 omnipha
 */

#include <linux/bitops.h>
#include <linux/delay.h>
#include <linux/device.h>
#include <linux/err.h>
#include <linux/firmware/samsung/exynos-acpm-protocol.h>
#include <linux/interrupt.h>
#include <linux/module.h>
#include <linux/of.h>
#include <linux/platform_device.h>
#include <linux/reboot.h>
#include <linux/pm.h>
#include <linux/rtc.h>

#define S2MPS23_ACPM_DEFAULT_CHAN	2
#define S2MPS23_ACPM_RTC_TYPE		2
#define S2MPS23_ACPM_SPEEDY_CHAN	0

#define S2MPS23_RTC_REG_CTRL		0x00
#define S2MPS23_RTC_REG_WTSR_SMPL	0x01
#define S2MPS23_RTC_REG_UPDATE		0x02
#define S2MPS23_RTC_REG_SEC		0x05
#define S2MPS23_RTC_REG_ALARM0_SEC	0x0c

#define S2MPS23_RTC_CNT_REGS		7
#define S2MPS23_RTC_IDX_SEC		0
#define S2MPS23_RTC_IDX_MIN		1
#define S2MPS23_RTC_IDX_HOUR		2
#define S2MPS23_RTC_IDX_WEEK		3
#define S2MPS23_RTC_IDX_DAY		4
#define S2MPS23_RTC_IDX_MON		5
#define S2MPS23_RTC_IDX_YEAR		6

#define S2MPS23_RTC_BCD_EN_MASK		BIT(0)
#define S2MPS23_RTC_MODEL24_MASK	BIT(1)
#define S2MPS23_RTC_WTSR_SMPL_MASK	(BIT(7) | BIT(6))

#define S2MPS23_RTC_RUDR_MASK		BIT(0)
#define S2MPS23_RTC_WUDR_MASK		BIT(1)
#define S2MPS23_RTC_FREEZE_MASK		BIT(2)
#define S2MPS23_RTC_AUDR_MASK		BIT(4)
#define S2MPS23_RTC_UPDATE_MASK		(S2MPS23_RTC_RUDR_MASK | \
					 S2MPS23_RTC_WUDR_MASK | \
					 S2MPS23_RTC_FREEZE_MASK | \
					 S2MPS23_RTC_AUDR_MASK)

#define S2MPS23_RTC_SEC_MASK		0x7f
#define S2MPS23_RTC_MIN_MASK		0x7f
#define S2MPS23_RTC_HOUR_MASK		0x1f
#define S2MPS23_RTC_HOUR_PM_MASK	BIT(6)
#define S2MPS23_RTC_WEEK_MASK		0x7f
#define S2MPS23_RTC_DAY_MASK		0x1f
#define S2MPS23_RTC_MON_MASK		0x0f
#define S2MPS23_RTC_YEAR_MASK		0x7f
#define S2MPS23_RTC_ALARM_EN_MASK	BIT(7)

struct s2mps23_rtc {
	struct device *dev;
	struct rtc_device *rtc;
	struct acpm_handle *acpm;
	unsigned int acpm_chan_id;
	int irq;
	u8 update_reg_keep;
};

static int s2mps23_rtc_read_reg(struct s2mps23_rtc *priv, u8 reg, u8 *val)
{
	return priv->acpm->ops->pmic.read_reg(priv->acpm, priv->acpm_chan_id,
						S2MPS23_ACPM_RTC_TYPE, reg,
						S2MPS23_ACPM_SPEEDY_CHAN, val);
}

static int s2mps23_rtc_write_reg(struct s2mps23_rtc *priv, u8 reg, u8 val)
{
	return priv->acpm->ops->pmic.write_reg(priv->acpm, priv->acpm_chan_id,
						 S2MPS23_ACPM_RTC_TYPE, reg,
						 S2MPS23_ACPM_SPEEDY_CHAN, val);
}

static int s2mps23_rtc_bulk_read(struct s2mps23_rtc *priv, u8 reg, u8 count,
				 u8 *buf)
{
	return priv->acpm->ops->pmic.bulk_read(priv->acpm, priv->acpm_chan_id,
						 S2MPS23_ACPM_RTC_TYPE, reg,
						 S2MPS23_ACPM_SPEEDY_CHAN,
						 count, buf);
}

static int s2mps23_rtc_bulk_write(struct s2mps23_rtc *priv, u8 reg, u8 count,
				  const u8 *buf)
{
	return priv->acpm->ops->pmic.bulk_write(priv->acpm, priv->acpm_chan_id,
						  S2MPS23_ACPM_RTC_TYPE, reg,
						  S2MPS23_ACPM_SPEEDY_CHAN,
						  count, buf);
}

static int s2mps23_rtc_update_wait(struct s2mps23_rtc *priv, u8 update_mask)
{
	int ret;

	ret = s2mps23_rtc_write_reg(priv, S2MPS23_RTC_REG_UPDATE,
				    priv->update_reg_keep | update_mask);
	if (ret)
		return ret;

	usleep_range(1000, 1500);
	return 0;
}

static void s2mps23_rtc_regs_to_tm(const u8 regs[S2MPS23_RTC_CNT_REGS],
				   struct rtc_time *tm)
{
	u8 wday = regs[S2MPS23_RTC_IDX_WEEK] & S2MPS23_RTC_WEEK_MASK;

	tm->tm_sec = regs[S2MPS23_RTC_IDX_SEC] & S2MPS23_RTC_SEC_MASK;
	tm->tm_min = regs[S2MPS23_RTC_IDX_MIN] & S2MPS23_RTC_MIN_MASK;
	tm->tm_hour = regs[S2MPS23_RTC_IDX_HOUR] & S2MPS23_RTC_HOUR_MASK;
	tm->tm_wday = wday ? fls(wday) - 1 : 0;
	tm->tm_mday = regs[S2MPS23_RTC_IDX_DAY] & S2MPS23_RTC_DAY_MASK;
	tm->tm_mon = (regs[S2MPS23_RTC_IDX_MON] & S2MPS23_RTC_MON_MASK) - 1;
	tm->tm_year = (regs[S2MPS23_RTC_IDX_YEAR] & S2MPS23_RTC_YEAR_MASK) + 100;
	tm->tm_yday = 0;
	tm->tm_isdst = 0;
}

static int s2mps23_rtc_tm_to_regs(const struct rtc_time *tm,
				  u8 regs[S2MPS23_RTC_CNT_REGS])
{
	if (tm->tm_year < 100 || tm->tm_year > 199)
		return -EINVAL;
	if (tm->tm_mon < 0 || tm->tm_mon > 11)
		return -EINVAL;
	if (tm->tm_mday < 1 || tm->tm_mday > 31)
		return -EINVAL;
	if (tm->tm_wday < 0 || tm->tm_wday > 6)
		return -EINVAL;
	if (tm->tm_hour < 0 || tm->tm_hour > 23)
		return -EINVAL;
	if (tm->tm_min < 0 || tm->tm_min > 59)
		return -EINVAL;
	if (tm->tm_sec < 0 || tm->tm_sec > 59)
		return -EINVAL;

	regs[S2MPS23_RTC_IDX_SEC] = tm->tm_sec;
	regs[S2MPS23_RTC_IDX_MIN] = tm->tm_min;
	regs[S2MPS23_RTC_IDX_HOUR] = tm->tm_hour;
	if (tm->tm_hour >= 12)
		regs[S2MPS23_RTC_IDX_HOUR] |= S2MPS23_RTC_HOUR_PM_MASK;
	regs[S2MPS23_RTC_IDX_WEEK] = BIT(tm->tm_wday);
	regs[S2MPS23_RTC_IDX_DAY] = tm->tm_mday;
	regs[S2MPS23_RTC_IDX_MON] = tm->tm_mon + 1;
	regs[S2MPS23_RTC_IDX_YEAR] = tm->tm_year - 100;

	return 0;
}

static int s2mps23_rtc_read_time(struct device *dev, struct rtc_time *tm)
{
	struct s2mps23_rtc *priv = dev_get_drvdata(dev);
	u8 regs[S2MPS23_RTC_CNT_REGS];
	int ret;

	ret = s2mps23_rtc_update_wait(priv, S2MPS23_RTC_RUDR_MASK);
	if (ret)
		return ret;

	ret = s2mps23_rtc_bulk_read(priv, S2MPS23_RTC_REG_SEC,
				    S2MPS23_RTC_CNT_REGS, regs);
	if (ret)
		return ret;

	s2mps23_rtc_regs_to_tm(regs, tm);
	return rtc_valid_tm(tm);
}

static int s2mps23_rtc_set_time(struct device *dev, struct rtc_time *tm)
{
	struct s2mps23_rtc *priv = dev_get_drvdata(dev);
	u8 regs[S2MPS23_RTC_CNT_REGS];
	int ret;

	ret = s2mps23_rtc_tm_to_regs(tm, regs);
	if (ret)
		return ret;

	ret = s2mps23_rtc_bulk_write(priv, S2MPS23_RTC_REG_SEC,
				     S2MPS23_RTC_CNT_REGS, regs);
	if (ret)
		return ret;

	return s2mps23_rtc_update_wait(priv, S2MPS23_RTC_WUDR_MASK);
}

static int s2mps23_rtc_stop_alarm(struct s2mps23_rtc *priv)
{
	u8 regs[S2MPS23_RTC_CNT_REGS];
	int i, ret;

	ret = s2mps23_rtc_bulk_read(priv, S2MPS23_RTC_REG_ALARM0_SEC,
				    S2MPS23_RTC_CNT_REGS, regs);
	if (ret)
		return ret;

	for (i = 0; i < S2MPS23_RTC_CNT_REGS; i++)
		regs[i] &= ~S2MPS23_RTC_ALARM_EN_MASK;

	ret = s2mps23_rtc_bulk_write(priv, S2MPS23_RTC_REG_ALARM0_SEC,
				     S2MPS23_RTC_CNT_REGS, regs);
	if (ret)
		return ret;

	return s2mps23_rtc_update_wait(priv, S2MPS23_RTC_AUDR_MASK);
}

static int s2mps23_rtc_start_alarm(struct s2mps23_rtc *priv)
{
	u8 regs[S2MPS23_RTC_CNT_REGS];
	int ret;

	ret = s2mps23_rtc_bulk_read(priv, S2MPS23_RTC_REG_ALARM0_SEC,
				    S2MPS23_RTC_CNT_REGS, regs);
	if (ret)
		return ret;

	regs[S2MPS23_RTC_IDX_SEC] |= S2MPS23_RTC_ALARM_EN_MASK;
	regs[S2MPS23_RTC_IDX_MIN] |= S2MPS23_RTC_ALARM_EN_MASK;
	regs[S2MPS23_RTC_IDX_HOUR] |= S2MPS23_RTC_ALARM_EN_MASK;
	regs[S2MPS23_RTC_IDX_WEEK] &= ~S2MPS23_RTC_ALARM_EN_MASK;
	if (regs[S2MPS23_RTC_IDX_DAY] & S2MPS23_RTC_DAY_MASK)
		regs[S2MPS23_RTC_IDX_DAY] |= S2MPS23_RTC_ALARM_EN_MASK;
	if (regs[S2MPS23_RTC_IDX_MON] & S2MPS23_RTC_MON_MASK)
		regs[S2MPS23_RTC_IDX_MON] |= S2MPS23_RTC_ALARM_EN_MASK;
	if (regs[S2MPS23_RTC_IDX_YEAR] & S2MPS23_RTC_YEAR_MASK)
		regs[S2MPS23_RTC_IDX_YEAR] |= S2MPS23_RTC_ALARM_EN_MASK;

	ret = s2mps23_rtc_bulk_write(priv, S2MPS23_RTC_REG_ALARM0_SEC,
				     S2MPS23_RTC_CNT_REGS, regs);
	if (ret)
		return ret;

	return s2mps23_rtc_update_wait(priv, S2MPS23_RTC_AUDR_MASK);
}

static int s2mps23_rtc_read_alarm(struct device *dev, struct rtc_wkalrm *alrm)
{
	struct s2mps23_rtc *priv = dev_get_drvdata(dev);
	u8 regs[S2MPS23_RTC_CNT_REGS];
	int i, ret;

	ret = s2mps23_rtc_bulk_read(priv, S2MPS23_RTC_REG_ALARM0_SEC,
				    S2MPS23_RTC_CNT_REGS, regs);
	if (ret)
		return ret;

	s2mps23_rtc_regs_to_tm(regs, &alrm->time);
	alrm->enabled = 0;
	for (i = 0; i < S2MPS23_RTC_CNT_REGS; i++) {
		if (regs[i] & S2MPS23_RTC_ALARM_EN_MASK) {
			alrm->enabled = 1;
			break;
		}
	}
	alrm->pending = 0;

	return 0;
}

static int s2mps23_rtc_set_alarm(struct device *dev, struct rtc_wkalrm *alrm)
{
	struct s2mps23_rtc *priv = dev_get_drvdata(dev);
	u8 regs[S2MPS23_RTC_CNT_REGS];
	int ret;

	ret = s2mps23_rtc_tm_to_regs(&alrm->time, regs);
	if (ret)
		return ret;

	ret = s2mps23_rtc_stop_alarm(priv);
	if (ret)
		return ret;

	ret = s2mps23_rtc_bulk_write(priv, S2MPS23_RTC_REG_ALARM0_SEC,
				     S2MPS23_RTC_CNT_REGS, regs);
	if (ret)
		return ret;

	ret = s2mps23_rtc_update_wait(priv, S2MPS23_RTC_AUDR_MASK);
	if (ret)
		return ret;

	if (alrm->enabled)
		return s2mps23_rtc_start_alarm(priv);

	return 0;
}

static int s2mps23_rtc_alarm_irq_enable(struct device *dev,
					unsigned int enabled)
{
	struct s2mps23_rtc *priv = dev_get_drvdata(dev);

	return enabled ? s2mps23_rtc_start_alarm(priv) :
			 s2mps23_rtc_stop_alarm(priv);
}

static irqreturn_t s2mps23_rtc_alarm_irq(int irq, void *data)
{
	struct s2mps23_rtc *priv = data;

	rtc_update_irq(priv->rtc, 1, RTC_IRQF | RTC_AF);
	pm_wakeup_event(priv->dev, 100);

	return IRQ_HANDLED;
}

static const struct rtc_class_ops s2mps23_rtc_ops = {
	.read_time = s2mps23_rtc_read_time,
	.set_time = s2mps23_rtc_set_time,
	.read_alarm = s2mps23_rtc_read_alarm,
	.set_alarm = s2mps23_rtc_set_alarm,
	.alarm_irq_enable = s2mps23_rtc_alarm_irq_enable,
};

static int s2mps23_rtc_init_hw(struct s2mps23_rtc *priv)
{
	u8 upd, ctrl, ctrl_want;
	int ret;

	ret = s2mps23_rtc_read_reg(priv, S2MPS23_RTC_REG_UPDATE, &upd);
	if (ret)
		return ret;

	/*
	 * Preserve non-update bits in S2MPS23_RTC_REG_UPDATE (power/SMPL status
	 * bits owned by firmware) and clear any stale RUDR/WUDR/FREEZE/AUDR bits.
	 */
	priv->update_reg_keep = upd & ~S2MPS23_RTC_UPDATE_MASK;
	if (upd & S2MPS23_RTC_UPDATE_MASK) {
		ret = s2mps23_rtc_write_reg(priv, S2MPS23_RTC_REG_UPDATE,
					    priv->update_reg_keep);
		if (ret)
			return ret;
		usleep_range(1000, 1500);
	}

	/* Ensure binary + 24-hour mode without altering WTSR/SMPL/CAPSEL. */
	ret = s2mps23_rtc_read_reg(priv, S2MPS23_RTC_REG_CTRL, &ctrl);
	if (ret)
		return ret;

	ctrl_want = (ctrl & ~S2MPS23_RTC_BCD_EN_MASK) |
		    S2MPS23_RTC_MODEL24_MASK;
	u8 wtsr_smpl = 0;

	if (ctrl != ctrl_want) {
		ret = s2mps23_rtc_write_reg(priv, S2MPS23_RTC_REG_CTRL,
					    ctrl_want);
		if (ret)
			return ret;

		ret = s2mps23_rtc_update_wait(priv, S2MPS23_RTC_AUDR_MASK);
		if (ret)
			return ret;
	}

	ret = s2mps23_rtc_read_reg(priv, S2MPS23_RTC_REG_WTSR_SMPL, &wtsr_smpl);
	if (ret)
		dev_warn(priv->dev, "failed to read RTC WTSR_SMPL (0x01): %d\n",
			 ret);
	else
		dev_info(priv->dev,
			 "RTC WTSR_SMPL (0x01)=0x%02x (en_bits=0x%02x)\n",
			 wtsr_smpl,
			 (u8)(wtsr_smpl & S2MPS23_RTC_WTSR_SMPL_MASK));
	/* Clear any stale bootloader ALARM0 enable bits before registering RTC. */
	{
		u8 alarm[S2MPS23_RTC_CNT_REGS];
		bool alarm_armed = false;
		int i;

		ret = s2mps23_rtc_bulk_read(priv, S2MPS23_RTC_REG_ALARM0_SEC,
					    S2MPS23_RTC_CNT_REGS, alarm);
		if (ret)
			return ret;

		for (i = 0; i < S2MPS23_RTC_CNT_REGS; i++) {
			if (alarm[i] & S2MPS23_RTC_ALARM_EN_MASK) {
				alarm[i] &= ~S2MPS23_RTC_ALARM_EN_MASK;
				alarm_armed = true;
			}
		}

		if (alarm_armed) {
			ret = s2mps23_rtc_bulk_write(priv,
						     S2MPS23_RTC_REG_ALARM0_SEC,
						     S2MPS23_RTC_CNT_REGS,
						     alarm);
			if (ret)
				return ret;

			ret = s2mps23_rtc_update_wait(priv,
						      S2MPS23_RTC_AUDR_MASK);
			if (ret)
				return ret;
		}
	}

	return 0;
}

static int s2mps23_rtc_probe(struct platform_device *pdev)
{
	struct device *dev = &pdev->dev;
	struct s2mps23_rtc *priv;
	u32 acpm_chan = S2MPS23_ACPM_DEFAULT_CHAN;
	int alarm_irq, ret;

	if (!dev->parent || !dev->parent->parent ||
	    !dev->parent->parent->of_node)
		return -ENODEV;

	priv = devm_kzalloc(dev, sizeof(*priv), GFP_KERNEL);
	if (!priv)
		return -ENOMEM;

	priv->dev = dev;
	if (dev->parent->of_node)
		of_property_read_u32(dev->parent->of_node,
				     "acpm-ipc-channel", &acpm_chan);
	priv->acpm_chan_id = acpm_chan;

	priv->acpm = devm_acpm_get_by_node(dev, dev->parent->parent->of_node);
	if (IS_ERR(priv->acpm))
		return dev_err_probe(dev, PTR_ERR(priv->acpm),
				     "failed to acquire ACPM handle\n");

	if (!priv->acpm->ops || !priv->acpm->ops->pmic.read_reg ||
	    !priv->acpm->ops->pmic.write_reg ||
	    !priv->acpm->ops->pmic.bulk_read ||
	    !priv->acpm->ops->pmic.bulk_write)
		return -EINVAL;

	alarm_irq = platform_get_irq_optional(pdev, 0);
	if (alarm_irq > 0)
		priv->irq = alarm_irq;
	else if (alarm_irq == -ENXIO)
		priv->irq = 0;
	else
		return dev_err_probe(dev, alarm_irq ? : -EINVAL,
				     "failed to get RTC alarm IRQ\n");

	ret = s2mps23_rtc_init_hw(priv);
	if (ret)
		return dev_err_probe(dev, ret,
				     "failed to initialize S2MPS23 RTC\n");

	platform_set_drvdata(pdev, priv);

	priv->rtc = devm_rtc_allocate_device(dev);
	if (IS_ERR(priv->rtc))
		return PTR_ERR(priv->rtc);

	priv->rtc->ops = &s2mps23_rtc_ops;
	priv->rtc->range_min = RTC_TIMESTAMP_BEGIN_2000;
	priv->rtc->range_max = RTC_TIMESTAMP_END_2099;
	set_bit(RTC_FEATURE_NEED_WEEK_DAY, priv->rtc->features);

	if (priv->irq > 0) {
		ret = devm_request_threaded_irq(dev, priv->irq, NULL,
						s2mps23_rtc_alarm_irq,
						IRQF_ONESHOT, "s2mps23-rtc",
						priv);
		if (ret)
			return dev_err_probe(dev, ret,
					     "failed to request alarm IRQ %d\n",
					     priv->irq);

		device_init_wakeup(dev, true);
	} else {
		clear_bit(RTC_FEATURE_ALARM, priv->rtc->features);
	}

	return devm_rtc_register_device(priv->rtc);
}

static void s2mps23_rtc_shutdown(struct platform_device *pdev)
{
	struct s2mps23_rtc *priv = platform_get_drvdata(pdev);
	u8 val = 0;
	u8 new_val;
	u8 rb = 0;
	int rb_ret;
	int ret;

	pr_emerg("s2mps23-rtc: shutdown enter (system_state=%d priv=%d)\n",
		 system_state, priv != NULL);

	if (!priv || system_state != SYSTEM_POWER_OFF)
		return;

	ret = s2mps23_rtc_read_reg(priv, S2MPS23_RTC_REG_WTSR_SMPL, &val);
	pr_emerg("s2mps23-rtc: read WTSR_SMPL (0x%02x)=0x%02x ret=%d\n",
		 S2MPS23_RTC_REG_WTSR_SMPL, val, ret);
	if (ret) {
		dev_err(priv->dev, "failed to read WTSR_SMPL (0x%02x): %d\n",
			S2MPS23_RTC_REG_WTSR_SMPL, ret);
		return;
	}

	new_val = val & ~S2MPS23_RTC_WTSR_SMPL_MASK;
	if (new_val == val)
		return;

	ret = s2mps23_rtc_write_reg(priv, S2MPS23_RTC_REG_WTSR_SMPL, new_val);
	rb_ret = s2mps23_rtc_read_reg(priv, S2MPS23_RTC_REG_WTSR_SMPL, &rb);
	pr_emerg("s2mps23-rtc: clear WTSR_SMPL (0x%02x) 0x%02x->0x%02x ret=%d (readback=0x%02x ret=%d)\n",
		 S2MPS23_RTC_REG_WTSR_SMPL, val, new_val, ret, rb, rb_ret);
	if (ret)
		dev_err(priv->dev, "failed to clear WTSR_SMPL (0x%02x): %d\n",
			S2MPS23_RTC_REG_WTSR_SMPL, ret);
}

static int s2mps23_rtc_suspend(struct device *dev)
{
	struct s2mps23_rtc *priv = dev_get_drvdata(dev);

	if (priv->irq > 0 && device_may_wakeup(dev))
		return enable_irq_wake(priv->irq);

	return 0;
}

static int s2mps23_rtc_resume(struct device *dev)
{
	struct s2mps23_rtc *priv = dev_get_drvdata(dev);

	if (priv->irq > 0 && device_may_wakeup(dev))
		return disable_irq_wake(priv->irq);

	return 0;
}

static DEFINE_SIMPLE_DEV_PM_OPS(s2mps23_rtc_pm_ops,
				s2mps23_rtc_suspend,
				s2mps23_rtc_resume);

static const struct of_device_id s2mps23_rtc_of_match[] = {
	{ .compatible = "samsung,s2mps23-acpm-rtc" },
	{ }
};
MODULE_DEVICE_TABLE(of, s2mps23_rtc_of_match);

static struct platform_driver s2mps23_rtc_driver = {
	.probe = s2mps23_rtc_probe,
	.shutdown = s2mps23_rtc_shutdown,
	.driver = {
		.name = "s2mps23-acpm-rtc",
		.of_match_table = s2mps23_rtc_of_match,
		.pm = pm_sleep_ptr(&s2mps23_rtc_pm_ops),
	},
};
module_platform_driver(s2mps23_rtc_driver);

MODULE_DESCRIPTION("Samsung S2MPS23 ACPM RTC driver");
MODULE_LICENSE("GPL");
