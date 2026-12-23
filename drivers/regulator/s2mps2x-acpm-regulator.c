// SPDX-License-Identifier: GPL-2.0-only
/*
 * LDO regulators of the Samsung S2MPS23 (main) and S2MPS24 (sub) PMICs as
 * found on Exynos 2100 boards, accessed through the APM firmware (ACPM).
 *
 * The AP has no direct bus to these PMICs: every register access is an ACPM
 * IPC call on the PMIC channel, addressed by speedy channel (0 = S2MPS23,
 * 1 = S2MPS24), block type (1 = PMIC registers) and register.
 *
 * Every LDOx_CTRL register is laid out as
 *   [7:6] enable opmode (00 = OFF, 01 = SUSPEND/PWREN, 10 = LOWPOWER/MIF, 11 = ON)
 *   [5:0] voltage selector
 *
 * Only on/off is offered for now: the voltage tables of the sub PMIC are not
 * all known, so the selector programmed by the boot firmware / OTP is kept
 * and merely reported where the table is known (S2MPS23).
 *
 * Register map and voltage groups from Samsung's s2mps23/s2mps24 drivers.
 */

#include <linux/bitfield.h>
#include <linux/delay.h>
#include <linux/firmware/samsung/exynos-acpm-protocol.h>
#include <linux/interrupt.h>
#include <linux/irq.h>
#include <linux/irqdomain.h>
#include <linux/mfd/syscon.h>
#include <linux/mod_devicetable.h>
#include <linux/module.h>
#include <linux/mutex.h>
#include <linux/of.h>
#include <linux/of_platform.h>
#include <linux/platform_device.h>
#include <linux/reboot.h>
#include <linux/property.h>
#include <linux/regmap.h>
#include <linux/regulator/driver.h>
#include <linux/regulator/of_regulator.h>

#define S2MPS2X_ACPM_TYPE_COMMON	0
#define S2MPS2X_ACPM_TYPE_PMIC		1
#define S2MPS2X_COMMON_REG_IRQM		0x10
#define S2MPS2X_PMIC_PM_IRQM		BIT(0)
#define S2MPS2X_PMIC_REG_INT1		0x00
#define S2MPS2X_PMIC_REG_INT1M		0x07
#define S2MPS2X_NUM_IRQ_PMIC_REGS	7
#define S2MPS2X_VGPIO_MONITOR_OFF	0x1704
#define S2MPS2X_IBI0_PMIC_M		BIT(4)
#define S2MPS2X_VGPIO_IPRIO_PEND_OFF	0x0290

#define S2MPS2X_ENABLE_MASK		GENMASK(7, 6)
#define S2MPS2X_OPMODE_OFF		0x0
#define S2MPS2X_OPMODE_SUSPEND		0x1
#define S2MPS2X_OPMODE_LOWPOWER		0x2
#define S2MPS2X_OPMODE_ON		0x3
#define S2MPS2X_ENABLE_ON		FIELD_PREP(S2MPS2X_ENABLE_MASK, S2MPS2X_OPMODE_ON)
#define S2MPS2X_VSEL_MASK		GENMASK(5, 0)

/* S2MPS23 common block (type 0) */
#define S2MPS23_COMMON_REG_PMICID	0x0d
#define S2MPS23_PMIC_REV_MASK		GENMASK(3, 0)

/* S2MPS23 PMIC power-on/off reason and sequence registers (type 1) */
#define S2MPS23_PMIC_REG_PWRONSRC	0x10
#define S2MPS23_PMIC_REG_OFFSRC1	0x11
#define S2MPS23_PMIC_REG_OFFSRC2	0x12
#define S2MPS23_PMIC_REG_0X15		0x15
#define S2MPS23_PMIC_REG_0X17		0x17
#define S2MPS23_PMIC_REG_0X1B		0x1b
#define S2MPS23_PMIC_REG_0XBB		0xbb
#define S2MPS23_PMIC_REG_0XBC		0xbc
#define S2MPS23_PMIC_REG_0XBD		0xbd
#define S2MPS23_PMIC_REG_0XBE		0xbe
#define S2MPS23_PMIC_REG_0XD8		0xd8

#define S2MPS23_PMIC_0X15_MASK		GENMASK(4, 0)
#define S2MPS23_PMIC_0X15_VAL		BIT(4)
#define S2MPS23_PMIC_0X17_GUARD		BIT(4)
#define S2MPS23_PMIC_0X17_VAL		BIT(5)
#define S2MPS23_PMIC_INST_ACOK_EN	BIT(2)
#define S2MPS23_PMIC_0XD8_VAL		BIT(2)

/* S2MPS24 sub-PMIC WTSR control register (type 1, speedy 1) */
#define S2MPS24_PMIC_REG_0X18		0x18
#define S2MPS24_PMIC_WTSR_EN		BIT(2)

/* Exynos 2100 PMU registers for power-off handshake and reset reason */
#define EXYNOS2100_PMU_PS_HOLD_CTRL	0x030c
#define EXYNOS2100_PMU_PS_HOLD_EN	BIT(8)
#define EXYNOS2100_PMU_RST_STAT		0x0404
#define EXYNOS2100_PMU_INFORM2		0x0808
#define EXYNOS2100_PMU_INFORM2_MAGIC_MASK	GENMASK(23, 16)
#define EXYNOS2100_PMU_INFORM2_POWEROFF	(0x70U << 16)
#define EXYNOS2100_PMU_INFORM3		0x080c
#define EXYNOS2100_PMU_NPU_PWR_STAT	0x0a10
#define EXYNOS2100_PMU_NPU_STAT_DONE	BIT(22)
#define EXYNOS2100_PMU_NPU_PWR_CTRL	0x3b20
#define EXYNOS2100_PMU_NPU_CTRL_BIT	BIT(13)
#define EXYNOS2100_PMU_NPU_POLL_TRIES	1000

struct s2mps2x_ldo {
	const char *name;
	u8 reg;
	u8 group;		/* index into the variant's voltage groups, 0 = unknown */
};

struct s2mps2x_group {
	unsigned int min_uV;
	unsigned int step_uV;
};

struct s2mps2x_variant {
	u8 speedy;
	unsigned int acpm_chan;
	unsigned int wfi_chan;
	bool has_power_off;
	u8 wtsr_reg;
	u8 wtsr_mask;
	const struct s2mps2x_ldo *ldos;
	unsigned int num_ldos;
	const struct s2mps2x_group *groups;	/* [1..4] */
};

struct s2mps2x_ctx {
	struct device *dev;
	struct acpm_handle *acpm;
	struct regmap *regmap;
	struct regmap *pmu;
	const struct s2mps2x_variant *var;
	u8 *opmode;
	u8 pmic_rev;
	unsigned int wfi_chan;
	struct regmap *vgpio_i3c;
	struct regmap *vgpio_pend;
	struct irq_domain *irq_domain;
	struct mutex irq_lock;
	u8 irq_masks[S2MPS2X_NUM_IRQ_PMIC_REGS];
	u8 irq_masks_cur[S2MPS2X_NUM_IRQ_PMIC_REGS];
	int irq;
};

static int s2mps2x_acpm_write(struct s2mps2x_ctx *ctx, u8 type, u8 reg, u8 val)
{
	return ctx->acpm->ops->pmic.write_reg(ctx->acpm, ctx->var->acpm_chan,
					      type, reg, ctx->var->speedy, val);
}

static void s2mps2x_vgpio_clear_pending(struct s2mps2x_ctx *ctx)
{
	unsigned int pend = 0;

	if (!regmap_read(ctx->vgpio_pend, S2MPS2X_VGPIO_IPRIO_PEND_OFF, &pend) && pend)
		regmap_write(ctx->vgpio_pend, S2MPS2X_VGPIO_IPRIO_PEND_OFF, pend);
}

static void s2mps2x_irq_lock(struct irq_data *data)
{
	struct s2mps2x_ctx *ctx = irq_data_get_irq_chip_data(data);

	mutex_lock(&ctx->irq_lock);
}

static void s2mps2x_irq_sync_unlock(struct irq_data *data)
{
	struct s2mps2x_ctx *ctx = irq_data_get_irq_chip_data(data);
	unsigned int i;
	int ret;

	for (i = 0; i < S2MPS2X_NUM_IRQ_PMIC_REGS; i++) {
		if (ctx->irq_masks[i] != ctx->irq_masks_cur[i]) {
			ret = s2mps2x_acpm_write(ctx, S2MPS2X_ACPM_TYPE_PMIC,
						 S2MPS2X_PMIC_REG_INT1M + i,
						 ctx->irq_masks[i]);
			if (!ret)
				ctx->irq_masks_cur[i] = ctx->irq_masks[i];
			else
				dev_err_ratelimited(ctx->dev,
						    "failed to sync INT%uM: %d\n",
						    i + 1, ret);
		}
	}

	mutex_unlock(&ctx->irq_lock);
}

static void s2mps2x_irq_mask(struct irq_data *data)
{
	struct s2mps2x_ctx *ctx = irq_data_get_irq_chip_data(data);

	ctx->irq_masks[data->hwirq / 8] |= BIT(data->hwirq % 8);
}

static void s2mps2x_irq_unmask(struct irq_data *data)
{
	struct s2mps2x_ctx *ctx = irq_data_get_irq_chip_data(data);

	ctx->irq_masks[data->hwirq / 8] &= ~BIT(data->hwirq % 8);
}

static int s2mps2x_irq_set_wake(struct irq_data *data, unsigned int on)
{
	struct s2mps2x_ctx *ctx = irq_data_get_irq_chip_data(data);

	return irq_set_irq_wake(ctx->irq, on);
}

static struct irq_chip s2mps2x_irq_chip = {
	.name			= "s2mps2x-pmic",
	.irq_bus_lock		= s2mps2x_irq_lock,
	.irq_bus_sync_unlock	= s2mps2x_irq_sync_unlock,
	.irq_mask		= s2mps2x_irq_mask,
	.irq_unmask		= s2mps2x_irq_unmask,
	.irq_set_wake		= s2mps2x_irq_set_wake,
};

static int s2mps2x_irq_map(struct irq_domain *d, unsigned int virq,
			   irq_hw_number_t hwirq)
{
	struct s2mps2x_ctx *ctx = d->host_data;

	irq_set_chip_data(virq, ctx);
	irq_set_chip_and_handler(virq, &s2mps2x_irq_chip, handle_edge_irq);
	irq_set_nested_thread(virq, 1);
	irq_set_noprobe(virq);
	return 0;
}

static const struct irq_domain_ops s2mps2x_irq_domain_ops = {
	.map	= s2mps2x_irq_map,
	.xlate	= irq_domain_xlate_onetwocell,
};

static irqreturn_t s2mps2x_irq_thread(int irq, void *data)
{
	struct s2mps2x_ctx *ctx = data;
	u8 irq_regs[S2MPS2X_NUM_IRQ_PMIC_REGS] = {};
	unsigned int ibi = 0, i, bit, loop;
	int ret;

	for (loop = 0; loop < 4; loop++) {
		s2mps2x_vgpio_clear_pending(ctx);

		ret = regmap_read(ctx->vgpio_i3c, S2MPS2X_VGPIO_MONITOR_OFF, &ibi);
		if (ret || !(ibi & S2MPS2X_IBI0_PMIC_M))
			break;

		ret = ctx->acpm->ops->pmic.bulk_read(ctx->acpm,
						     ctx->var->acpm_chan,
						     S2MPS2X_ACPM_TYPE_PMIC,
						     S2MPS2X_PMIC_REG_INT1,
						     ctx->var->speedy,
						     S2MPS2X_NUM_IRQ_PMIC_REGS,
						     irq_regs);
		if (ret) {
			dev_err_ratelimited(ctx->dev, "failed to read PMIC INT regs: %d\n", ret);
			break;
		}

		for (i = 0; i < S2MPS2X_NUM_IRQ_PMIC_REGS; i++) {
			u8 pending = irq_regs[i] & ~READ_ONCE(ctx->irq_masks[i]);

			while (pending) {
				unsigned int child_irq;

				bit = __ffs(pending);
				pending &= ~BIT(bit);
				child_irq = irq_find_mapping(ctx->irq_domain,
							     i * 8 + bit);
				if (child_irq)
					handle_nested_irq(child_irq);
			}
		}
	}

	s2mps2x_vgpio_clear_pending(ctx);
	return IRQ_HANDLED;
}

static void s2mps2x_irq_domain_cleanup(void *data)
{
	struct irq_domain *domain = data;

	irq_domain_remove(domain);
}

static int s2mps2x_init_irq(struct platform_device *pdev, struct s2mps2x_ctx *ctx)
{
	struct device *dev = &pdev->dev;
	u8 dummy[S2MPS2X_NUM_IRQ_PMIC_REGS] = {};
	unsigned int i;
	int ret;

	if (!device_property_read_bool(dev, "interrupt-controller"))
		return 0;

	ctx->vgpio_i3c = syscon_regmap_lookup_by_phandle(dev->of_node, "samsung,vgpio-i3c");
	if (IS_ERR(ctx->vgpio_i3c))
		return dev_err_probe(dev, PTR_ERR(ctx->vgpio_i3c),
				     "missing vgpio-i3c syscon\n");

	ctx->vgpio_pend = syscon_regmap_lookup_by_phandle(dev->of_node, "samsung,sysreg-vgpio2ap");
	if (IS_ERR(ctx->vgpio_pend))
		return dev_err_probe(dev, PTR_ERR(ctx->vgpio_pend),
				     "missing sysreg-vgpio2ap syscon\n");

	ctx->irq = platform_get_irq(pdev, 0);
	if (ctx->irq < 0)
		return ctx->irq;

	mutex_init(&ctx->irq_lock);
	for (i = 0; i < S2MPS2X_NUM_IRQ_PMIC_REGS; i++) {
		ctx->irq_masks[i] = 0xff;
		ctx->irq_masks_cur[i] = 0xff;
		ret = s2mps2x_acpm_write(ctx, S2MPS2X_ACPM_TYPE_PMIC,
					 S2MPS2X_PMIC_REG_INT1M + i, 0xff);
		if (ret)
			return ret;
	}

	ret = s2mps2x_acpm_write(ctx, S2MPS2X_ACPM_TYPE_COMMON,
				 S2MPS2X_COMMON_REG_IRQM,
				 (u8)(0xff & ~S2MPS2X_PMIC_PM_IRQM));
	if (ret)
		return ret;

	ret = ctx->acpm->ops->pmic.bulk_read(ctx->acpm, ctx->var->acpm_chan,
					     S2MPS2X_ACPM_TYPE_PMIC,
					     S2MPS2X_PMIC_REG_INT1,
					     ctx->var->speedy,
					     S2MPS2X_NUM_IRQ_PMIC_REGS, dummy);
	if (ret)
		return ret;

	s2mps2x_vgpio_clear_pending(ctx);

	ctx->irq_domain = irq_domain_create_linear(dev_fwnode(dev),
						   S2MPS2X_NUM_IRQ_PMIC_REGS * 8,
						   &s2mps2x_irq_domain_ops, ctx);
	if (!ctx->irq_domain)
		return -ENOMEM;

	ret = devm_add_action_or_reset(dev, s2mps2x_irq_domain_cleanup,
				       ctx->irq_domain);
	if (ret)
		return ret;

	return devm_request_threaded_irq(dev, ctx->irq, NULL, s2mps2x_irq_thread,
					 IRQF_ONESHOT, "s2mps23-pmic", ctx);
}

static int s2mps2x_reg_read(void *context, unsigned int reg, unsigned int *val)
{
	struct s2mps2x_ctx *ctx = context;
	u8 v;
	int ret;

	ret = ctx->acpm->ops->pmic.read_reg(ctx->acpm, ctx->var->acpm_chan,
					    S2MPS2X_ACPM_TYPE_PMIC, reg,
					    ctx->var->speedy, &v);
	if (!ret)
		*val = v;
	return ret;
}

static int s2mps2x_reg_write(void *context, unsigned int reg, unsigned int val)
{
	struct s2mps2x_ctx *ctx = context;

	return ctx->acpm->ops->pmic.write_reg(ctx->acpm, ctx->var->acpm_chan,
					      S2MPS2X_ACPM_TYPE_PMIC, reg,
					      ctx->var->speedy, val);
}

static const struct regmap_config s2mps2x_regmap_config = {
	.reg_bits = 8,
	.val_bits = 8,
	.max_register = 0xff,
	.reg_read = s2mps2x_reg_read,
	.reg_write = s2mps2x_reg_write,
	.cache_type = REGCACHE_NONE,
};

static const struct {
	u8 hw_opmode;
	unsigned int mode;
} s2mps2x_mode_map[] = {
	{ S2MPS2X_OPMODE_ON, REGULATOR_MODE_NORMAL },
	{ S2MPS2X_OPMODE_LOWPOWER, REGULATOR_MODE_IDLE },
	{ S2MPS2X_OPMODE_SUSPEND, REGULATOR_MODE_STANDBY },
};

static unsigned int s2mps2x_of_map_mode(unsigned int val)
{
	unsigned int i;

	for (i = 0; i < ARRAY_SIZE(s2mps2x_mode_map); i++) {
		if (s2mps2x_mode_map[i].hw_opmode == val)
			return s2mps2x_mode_map[i].mode;
	}

	return REGULATOR_MODE_INVALID;
}

static int s2mps2x_mode_to_hw(unsigned int mode, u8 *hw_val)
{
	unsigned int i;

	for (i = 0; i < ARRAY_SIZE(s2mps2x_mode_map); i++) {
		if (s2mps2x_mode_map[i].mode == mode) {
			*hw_val = FIELD_PREP(S2MPS2X_ENABLE_MASK,
					     s2mps2x_mode_map[i].hw_opmode);
			return 0;
		}
	}

	return -EINVAL;
}

static int s2mps2x_enable(struct regulator_dev *rdev)
{
	struct s2mps2x_ctx *ctx = rdev_get_drvdata(rdev);
	unsigned int id = rdev_get_id(rdev);

	return regmap_update_bits(rdev->regmap, rdev->desc->enable_reg,
				  rdev->desc->enable_mask, ctx->opmode[id]);
}

static int s2mps2x_disable(struct regulator_dev *rdev)
{
	return regmap_update_bits(rdev->regmap, rdev->desc->enable_reg,
				  rdev->desc->enable_mask,
				  FIELD_PREP(S2MPS2X_ENABLE_MASK, S2MPS2X_OPMODE_OFF));
}

static int s2mps2x_is_enabled(struct regulator_dev *rdev)
{
	unsigned int val;
	int ret;

	ret = regmap_read(rdev->regmap, rdev->desc->enable_reg, &val);
	if (ret)
		return ret;

	/* Any non-zero 2-bit opmode (SUSPEND/LOWPOWER/ON) keeps the rail enabled. */
	return (val & rdev->desc->enable_mask) != 0;
}

static int s2mps2x_set_mode(struct regulator_dev *rdev, unsigned int mode)
{
	struct s2mps2x_ctx *ctx = rdev_get_drvdata(rdev);
	unsigned int id = rdev_get_id(rdev);
	unsigned int cur;
	u8 hw_val;
	int ret;

	ret = s2mps2x_mode_to_hw(mode, &hw_val);
	if (ret)
		return ret;

	ctx->opmode[id] = hw_val;

	ret = regmap_read(rdev->regmap, rdev->desc->enable_reg, &cur);
	if (ret)
		return ret;

	if ((cur & rdev->desc->enable_mask) == 0)
		return 0;

	return regmap_update_bits(rdev->regmap, rdev->desc->enable_reg,
				  rdev->desc->enable_mask, hw_val);
}

static unsigned int s2mps2x_get_mode(struct regulator_dev *rdev)
{
	unsigned int val;
	int ret;

	ret = regmap_read(rdev->regmap, rdev->desc->enable_reg, &val);
	if (ret)
		return REGULATOR_MODE_INVALID;

	return s2mps2x_of_map_mode(FIELD_GET(S2MPS2X_ENABLE_MASK, val));
}

static const struct regulator_ops s2mps2x_ldo_ops = {
	.enable = s2mps2x_enable,
	.disable = s2mps2x_disable,
	.is_enabled = s2mps2x_is_enabled,
	.set_mode = s2mps2x_set_mode,
	.get_mode = s2mps2x_get_mode,
	.list_voltage = regulator_list_voltage_linear,
	.get_voltage_sel = regulator_get_voltage_sel_regmap,
};

static const struct regulator_ops s2mps2x_ldo_switch_ops = {
	.enable = s2mps2x_enable,
	.disable = s2mps2x_disable,
	.is_enabled = s2mps2x_is_enabled,
	.set_mode = s2mps2x_set_mode,
	.get_mode = s2mps2x_get_mode,
};

/* S2MPS23 */
static const struct s2mps2x_group s2mps23_groups[] = {
	[1] = { 725000, 12500 },
	[2] = { 425000, 12500 },
	[3] = { 300000, 25000 },
	[4] = { 700000, 25000 },
};

#define LDO(_n, _reg, _g) { .name = "ldo" #_n, .reg = _reg, .group = _g }
static const struct s2mps2x_ldo s2mps23_ldos[] = {
	LDO(1, 0x43, 1),  LDO(2, 0x44, 4),  LDO(3, 0x45, 2),  LDO(4, 0x46, 3),
	LDO(5, 0x47, 3),  LDO(6, 0x49, 3),  LDO(7, 0x4a, 1),  LDO(8, 0x4b, 1),
	LDO(9, 0x4c, 1),  LDO(10, 0x4d, 1), LDO(11, 0x4e, 4), LDO(12, 0x4f, 4),
	LDO(13, 0x50, 1), LDO(14, 0x51, 1), LDO(15, 0x52, 4), LDO(16, 0x53, 4),
	LDO(17, 0x54, 3), LDO(18, 0x55, 3), LDO(19, 0x57, 4), LDO(20, 0x58, 4),
	LDO(21, 0x59, 4), LDO(22, 0x5a, 4), LDO(23, 0x5b, 4), LDO(24, 0x5c, 4),
	LDO(25, 0x5d, 4), LDO(26, 0x5e, 4), LDO(27, 0x5f, 4), LDO(28, 0x60, 4),
	LDO(29, 0x61, 4), LDO(30, 0x62, 4), LDO(31, 0x63, 4), LDO(32, 0x64, 4),
	LDO(33, 0x65, 3),
};

/*
 * S2MPS24: LDO1S..LDO23S at 0x40..0x56, voltage groups not mapped yet.
 * BUCK7S (vdd_lldo1s, CTRL 0x2d, OUT1 0x2e) is exposed switch-only so board
 * DT can keep it always-on without altering its OTP/bootloader voltage.
 */
#define LDOS(_n) { .name = "ldo" #_n "s", .reg = 0x3f + (_n), .group = 0 }
static const struct s2mps2x_ldo s2mps24_ldos[] = {
	LDOS(1),  LDOS(2),  LDOS(3),  LDOS(4),  LDOS(5),  LDOS(6),
	LDOS(7),  LDOS(8),  LDOS(9),  LDOS(10), LDOS(11), LDOS(12),
	LDOS(13), LDOS(14), LDOS(15), LDOS(16), LDOS(17), LDOS(18),
	LDOS(19), LDOS(20), LDOS(21), LDOS(22), LDOS(23),
	{ .name = "buck7s", .reg = 0x2d, .group = 0 },
};

static const struct s2mps2x_variant s2mps23_variant = {
	.speedy = 0,
	.acpm_chan = 2,
	.wfi_chan = 4,
	.has_power_off = true,
	.ldos = s2mps23_ldos,
	.num_ldos = ARRAY_SIZE(s2mps23_ldos),
	.groups = s2mps23_groups,
};

static const struct s2mps2x_variant s2mps24_variant = {
	.speedy = 1,
	.acpm_chan = 2,
	.has_power_off = false,
	.wtsr_reg = S2MPS24_PMIC_REG_0X18,
	.wtsr_mask = S2MPS24_PMIC_WTSR_EN,
	.ldos = s2mps24_ldos,
	.num_ldos = ARRAY_SIZE(s2mps24_ldos),
};

static int s2mps23_power_off_seq_wa(struct s2mps2x_ctx *ctx)
{
	static const struct {
		u8 reg;
		u8 val;
	} seq_writes[] = {
		{ S2MPS23_PMIC_REG_0XBB, 0x81 },
		{ S2MPS23_PMIC_REG_0XBC, 0x00 },
		{ S2MPS23_PMIC_REG_0XBD, 0xa0 },
		{ S2MPS23_PMIC_REG_0XBE, 0x50 },
	};
	unsigned int val = 0;
	unsigned int i;
	int ret;

	pr_emerg("s2mps2x: seq_wa enter (pmic_rev=%u)\n", ctx->pmic_rev);

	if (!ctx->pmic_rev)
		return 0;

	ret = regmap_read(ctx->regmap, S2MPS23_PMIC_REG_0X17, &val);
	pr_emerg("s2mps2x: seq_wa read 0x%02x=0x%02x ret=%d\n",
		 S2MPS23_PMIC_REG_0X17, val, ret);
	if (ret) {
		dev_err(ctx->dev, "failed to read PMIC reg 0x17: %d\n", ret);
		return ret;
	}

	if (!(val & S2MPS23_PMIC_0X17_GUARD)) {
		ret = regmap_update_bits(ctx->regmap, S2MPS23_PMIC_REG_0X15,
					 S2MPS23_PMIC_0X15_MASK,
					 S2MPS23_PMIC_0X15_VAL);
		pr_emerg("s2mps2x: seq_wa update 0x%02x -> %d\n",
			 S2MPS23_PMIC_REG_0X15, ret);
		if (ret)
			return ret;

		ret = regmap_update_bits(ctx->regmap, S2MPS23_PMIC_REG_0X17,
					 S2MPS23_PMIC_0X17_VAL,
					 S2MPS23_PMIC_0X17_VAL);
		pr_emerg("s2mps2x: seq_wa update 0x%02x -> %d\n",
			 S2MPS23_PMIC_REG_0X17, ret);
		if (ret)
			return ret;

		ret = regmap_update_bits(ctx->regmap, S2MPS23_PMIC_REG_0XD8,
					 S2MPS23_PMIC_0XD8_VAL,
					 S2MPS23_PMIC_0XD8_VAL);
		pr_emerg("s2mps2x: seq_wa update 0x%02x -> %d\n",
			 S2MPS23_PMIC_REG_0XD8, ret);
		if (ret)
			return ret;
	}

	for (i = 0; i < ARRAY_SIZE(seq_writes); i++) {
		ret = regmap_write(ctx->regmap, seq_writes[i].reg,
				   seq_writes[i].val);
		pr_emerg("s2mps2x: seq_wa write 0x%02x=0x%02x -> %d\n",
			 seq_writes[i].reg, seq_writes[i].val, ret);
		if (ret)
			return ret;
	}

	mdelay(50);
	pr_emerg("s2mps2x: seq_wa complete\n");
	return 0;
}

static int s2mps2x_power_off_prepare(struct sys_off_data *off_data)
{
	struct s2mps2x_ctx *ctx = off_data->cb_data;
	int ret;

	pr_emerg("s2mps2x: power_off_prepare enter (wfi_chan=%u, pmic_rev=%u)\n",
		 ctx->wfi_chan, ctx->pmic_rev);

	ret = s2mps23_power_off_seq_wa(ctx);
	if (ret)
		dev_err(ctx->dev, "power-off seq WA failed: %d\n", ret);

	if (ctx->acpm->ops->pm.enter_wfi) {
		ret = ctx->acpm->ops->pm.enter_wfi(ctx->acpm, ctx->wfi_chan);
		pr_emerg("s2mps2x: enter_wfi chan=%u -> %d\n",
			 ctx->wfi_chan, ret);
		if (ret)
			dev_err(ctx->dev, "ACPM enter_wfi failed: %d\n", ret);
	}

	return NOTIFY_OK;
}

static int s2mps2x_power_off(struct sys_off_data *off_data)
{
	struct s2mps2x_ctx *ctx = off_data->cb_data;
	unsigned int val = 0;
	unsigned int i;
	int ret;

	pr_emerg("s2mps2x: power_off enter\n");

	ret = regmap_update_bits(ctx->pmu, EXYNOS2100_PMU_NPU_PWR_CTRL,
				 EXYNOS2100_PMU_NPU_CTRL_BIT,
				 EXYNOS2100_PMU_NPU_CTRL_BIT);
	pr_emerg("s2mps2x: PMU NPU_PWR_CTRL (0x%04x) -> %d\n",
		 EXYNOS2100_PMU_NPU_PWR_CTRL, ret);

	for (i = 0; i < EXYNOS2100_PMU_NPU_POLL_TRIES; i++) {
		ret = regmap_read(ctx->pmu, EXYNOS2100_PMU_NPU_PWR_STAT, &val);
		if (!ret && (val & EXYNOS2100_PMU_NPU_STAT_DONE))
			break;
		udelay(50);
	}
	pr_emerg("s2mps2x: PMU NPU_PWR_STAT (0x%04x) tries=%u val=0x%08x ret=%d\n",
		 EXYNOS2100_PMU_NPU_PWR_STAT, i, val, ret);

	udelay(200);

	/*
	 * Stock sec_reboot.ko (sec_power_off, DT magic-inform=<0x808>) writes
	 * ASCII 'p' (0x70) into bits [23:16] of PMU_INFORM2 (0x0808) while
	 * preserving bits [31:24] and [15:0] (sec_reboot writes 'N' 0x4e for
	 * warm reboot). INFORM2 survives PS_HOLD deassertion and tells S-Boot
	 * that power-off was kernel-requested rather than a reset or fault.
	 */
	val = 0;
	ret = regmap_read(ctx->pmu, EXYNOS2100_PMU_INFORM2, &val);
	if (!ret) {
		unsigned int next = (val & ~EXYNOS2100_PMU_INFORM2_MAGIC_MASK) |
				    EXYNOS2100_PMU_INFORM2_POWEROFF;
		int wret = regmap_write(ctx->pmu, EXYNOS2100_PMU_INFORM2, next);

		pr_emerg("s2mps2x: PMU INFORM2 (0x%04x) 0x%08x->0x%08x ret=%d\n",
			 EXYNOS2100_PMU_INFORM2, val, next, wret);
	} else {
		pr_emerg("s2mps2x: PMU INFORM2 (0x%04x) read failed: %d\n",
			 EXYNOS2100_PMU_INFORM2, ret);
	}

	val = 0;
	ret = regmap_read(ctx->pmu, EXYNOS2100_PMU_PS_HOLD_CTRL, &val);
	pr_emerg("s2mps2x: clearing PS_HOLD (0x%04x=0x%08x, ret=%d)\n",
		 EXYNOS2100_PMU_PS_HOLD_CTRL, val, ret);

	ret = regmap_update_bits(ctx->pmu, EXYNOS2100_PMU_PS_HOLD_CTRL,
				 EXYNOS2100_PMU_PS_HOLD_EN, 0);
	pr_emerg("s2mps2x: PS_HOLD cleared -> %d\n", ret);

	mdelay(1000);
	pr_emerg("s2mps2x: unable to power off system\n");

	return NOTIFY_DONE;
}

static void s2mps2x_log_reset_reason(struct s2mps2x_ctx *ctx)
{
	unsigned int rst_stat = 0, inform2 = 0, inform3 = 0;
	unsigned int pwronsrc = 0, offsrc1 = 0, offsrc2 = 0, reg_1b = 0;
	int r_rst, r_inf2, r_inf3, r_pon, r_off1, r_off2, r_1b, c1, c2;

	r_rst = regmap_read(ctx->pmu, EXYNOS2100_PMU_RST_STAT, &rst_stat);
	r_inf2 = regmap_read(ctx->pmu, EXYNOS2100_PMU_INFORM2, &inform2);
	r_inf3 = regmap_read(ctx->pmu, EXYNOS2100_PMU_INFORM3, &inform3);

	r_pon = regmap_read(ctx->regmap, S2MPS23_PMIC_REG_PWRONSRC, &pwronsrc);
	r_off1 = regmap_read(ctx->regmap, S2MPS23_PMIC_REG_OFFSRC1, &offsrc1);
	r_off2 = regmap_read(ctx->regmap, S2MPS23_PMIC_REG_OFFSRC2, &offsrc2);
	r_1b = regmap_read(ctx->regmap, S2MPS23_PMIC_REG_0X1B, &reg_1b);

	c1 = regmap_write(ctx->regmap, S2MPS23_PMIC_REG_OFFSRC1, 0);
	c2 = regmap_write(ctx->regmap, S2MPS23_PMIC_REG_OFFSRC2, 0);

	dev_info(ctx->dev,
		 "reset_reason: PMU RST_STAT=0x%08x(%d) INFORM2=0x%08x(%d) INFORM3=0x%08x(%d) PMIC PWRONSRC=0x%02x(%d) OFFSRC1=0x%02x(%d/clr:%d) OFFSRC2=0x%02x(%d/clr:%d) 0x1B=0x%02x(%d)\n",
		 rst_stat, r_rst, inform2, r_inf2, inform3, r_inf3,
		 pwronsrc, r_pon, offsrc1, r_off1, c1, offsrc2, r_off2, c2,
		 reg_1b, r_1b);
}

static int s2mps2x_init_poweroff(struct platform_device *pdev,
				 struct s2mps2x_ctx *ctx)
{
	struct device *dev = &pdev->dev;
	struct regmap *pmu;
	u32 wfi_chan;
	u8 pmic_id = 0;
	int ret;

	if (ctx->var->wtsr_mask) {
		unsigned int wtsr = 0;
		int wret = regmap_read(ctx->regmap, ctx->var->wtsr_reg, &wtsr);

		dev_info(dev, "sub PMIC WTSR (0x%02x)=0x%02x ret=%d\n",
			 ctx->var->wtsr_reg, wtsr, wret);
	}

	if (!ctx->var->has_power_off)
		return 0;

	pmu = syscon_regmap_lookup_by_phandle(dev->of_node, "samsung,pmu");
	if (IS_ERR(pmu)) {
		ret = PTR_ERR(pmu);
		if (ret == -ENODEV)
			return 0;
		return dev_err_probe(dev, ret, "failed to get PMU syscon\n");
	}
	ctx->pmu = pmu;

	wfi_chan = ctx->var->wfi_chan;
	of_property_read_u32(dev->of_node, "samsung,acpm-wfi-channel", &wfi_chan);
	ctx->wfi_chan = wfi_chan;

	ret = ctx->acpm->ops->pmic.read_reg(ctx->acpm, ctx->var->acpm_chan,
					    S2MPS2X_ACPM_TYPE_COMMON,
					    S2MPS23_COMMON_REG_PMICID,
					    ctx->var->speedy, &pmic_id);
	if (ret)
		dev_warn(dev, "failed to read PMIC ID (%d); power-off WA skipped\n",
			 ret);
	else
		ctx->pmic_rev = pmic_id & S2MPS23_PMIC_REV_MASK;

	s2mps2x_log_reset_reason(ctx);

	ret = devm_register_sys_off_handler(dev, SYS_OFF_MODE_POWER_OFF_PREPARE,
					    SYS_OFF_PRIO_DEFAULT,
					    s2mps2x_power_off_prepare, ctx);
	if (ret)
		return dev_err_probe(dev, ret,
				     "failed to register power-off prepare handler\n");

	ret = devm_register_sys_off_handler(dev, SYS_OFF_MODE_POWER_OFF,
					    SYS_OFF_PRIO_HIGH,
					    s2mps2x_power_off, ctx);
	if (ret)
		return dev_err_probe(dev, ret,
				     "failed to register power-off handler\n");

	dev_info(dev,
		 "registered sys-off handlers: prepare prio=%d power_off prio=%d (pmic_id=0x%02x rev=%u wfi_chan=%u)\n",
		 SYS_OFF_PRIO_DEFAULT, SYS_OFF_PRIO_HIGH,
		 pmic_id, ctx->pmic_rev, ctx->wfi_chan);

	return 0;
}

static void s2mps2x_shutdown(struct platform_device *pdev)
{
	struct s2mps2x_ctx *ctx = platform_get_drvdata(pdev);
	unsigned int val = 0;
	int rb_ret;
	int ret;

	pr_emerg("s2mps2x: shutdown enter (system_state=%d has_power_off=%d pmic_rev=%u wtsr_mask=0x%02x)\n",
		 system_state, ctx ? ctx->var->has_power_off : -1,
		 ctx ? ctx->pmic_rev : 0, ctx ? ctx->var->wtsr_mask : 0);

	/*
	 * Let a running PMIC IRQ thread finish its ACPM transfers before the
	 * other CPUs are stopped and power-off talks to ACPM.
	 */
	if (ctx && ctx->irq > 0)
		disable_irq(ctx->irq);

	if (!ctx || system_state != SYSTEM_POWER_OFF)
		return;

	if (ctx->var->has_power_off && ctx->pmic_rev) {
		ret = regmap_update_bits(ctx->regmap, S2MPS23_PMIC_REG_0X1B,
					 S2MPS23_PMIC_INST_ACOK_EN,
					 S2MPS23_PMIC_INST_ACOK_EN);
		rb_ret = regmap_read(ctx->regmap, S2MPS23_PMIC_REG_0X1B, &val);
		pr_emerg("s2mps2x: shutdown set INST_ACOK_EN (0x%02x) -> %d (readback=0x%02x ret=%d)\n",
			 S2MPS23_PMIC_REG_0X1B, ret, val, rb_ret);
		if (ret)
			dev_err(ctx->dev, "failed to set INST_ACOK_EN: %d\n",
				ret);
	}

	if (ctx->var->wtsr_mask) {
		val = 0;
		ret = regmap_update_bits(ctx->regmap, ctx->var->wtsr_reg,
					 ctx->var->wtsr_mask, 0);
		rb_ret = regmap_read(ctx->regmap, ctx->var->wtsr_reg, &val);
		pr_emerg("s2mps2x: shutdown clear WTSR (0x%02x mask=0x%02x) -> %d (readback=0x%02x ret=%d)\n",
			 ctx->var->wtsr_reg, ctx->var->wtsr_mask, ret,
			 val, rb_ret);
		if (ret)
			dev_err(ctx->dev, "failed to clear WTSR (0x%02x): %d\n",
				ctx->var->wtsr_reg, ret);
	}
}

static int s2mps2x_probe(struct platform_device *pdev)
{
	struct device *dev = &pdev->dev;
	const struct s2mps2x_variant *var = of_device_get_match_data(dev);
	struct regulator_config cfg = { .dev = dev };
	struct regulator_desc *descs;
	struct s2mps2x_ctx *ctx;
	struct regmap *regmap;
	unsigned int i;
	int ret;

	ctx = devm_kzalloc(dev, sizeof(*ctx), GFP_KERNEL);
	if (!ctx)
		return -ENOMEM;
	ctx->dev = dev;
	ctx->var = var;
	ctx->opmode = devm_kcalloc(dev, var->num_ldos, sizeof(*ctx->opmode),
				   GFP_KERNEL);
	if (!ctx->opmode)
		return -ENOMEM;

	ctx->acpm = devm_acpm_get_by_node(dev, dev->parent->of_node);
	if (IS_ERR(ctx->acpm))
		return dev_err_probe(dev, PTR_ERR(ctx->acpm), "failed to get ACPM\n");

	regmap = devm_regmap_init(dev, NULL, ctx, &s2mps2x_regmap_config);
	if (IS_ERR(regmap))
		return dev_err_probe(dev, PTR_ERR(regmap), "regmap init failed\n");
	ctx->regmap = regmap;
	platform_set_drvdata(pdev, ctx);
	cfg.regmap = regmap;
	cfg.driver_data = ctx;

	descs = devm_kcalloc(dev, var->num_ldos, sizeof(*descs), GFP_KERNEL);
	if (!descs)
		return -ENOMEM;

	for (i = 0; i < var->num_ldos; i++) {
		const struct s2mps2x_ldo *ldo = &var->ldos[i];
		struct regulator_desc *d = &descs[i];
		struct regulator_dev *rdev;

		ctx->opmode[i] = S2MPS2X_ENABLE_ON;

		d->name = ldo->name;
		d->of_match = ldo->name;
		d->of_map_mode = s2mps2x_of_map_mode;
		d->regulators_node = "regulators";
		d->id = i;
		d->type = REGULATOR_VOLTAGE;
		d->owner = THIS_MODULE;
		d->enable_reg = ldo->reg;
		d->enable_mask = S2MPS2X_ENABLE_MASK;
		d->enable_val = S2MPS2X_ENABLE_ON;
		d->disable_val = 0;
		d->enable_time = 200;
		if (ldo->group && var->groups) {
			d->ops = &s2mps2x_ldo_ops;
			d->min_uV = var->groups[ldo->group].min_uV;
			d->uV_step = var->groups[ldo->group].step_uV;
			d->n_voltages = S2MPS2X_VSEL_MASK + 1;
			d->vsel_reg = ldo->reg;
			d->vsel_mask = S2MPS2X_VSEL_MASK;
		} else {
			d->ops = &s2mps2x_ldo_switch_ops;
		}

		rdev = devm_regulator_register(dev, d, &cfg);
		if (IS_ERR(rdev))
			return dev_err_probe(dev, PTR_ERR(rdev),
					     "failed to register %s\n", d->name);
	}

	ret = s2mps2x_init_poweroff(pdev, ctx);
	if (ret)
		return ret;
	/*
	 * Not fatal (except for deferral): failing the probe would also remove
	 * the power-off handlers registered above.
	 */
	ret = s2mps2x_init_irq(pdev, ctx);
	if (ret == -EPROBE_DEFER)
		return ret;
	if (ret) {
		dev_err(dev, "failed to initialize PMIC IRQ: %d\n", ret);
		ctx->irq = 0;
	}

	return devm_of_platform_populate(dev);
}

static const struct of_device_id s2mps2x_of_match[] = {
	{ .compatible = "samsung,s2mps23-acpm-regulator", .data = &s2mps23_variant },
	{ .compatible = "samsung,s2mps24-acpm-regulator", .data = &s2mps24_variant },
	{ }
};
MODULE_DEVICE_TABLE(of, s2mps2x_of_match);

static struct platform_driver s2mps2x_driver = {
	.driver = {
		.name = "s2mps2x-acpm-regulator",
		.of_match_table = s2mps2x_of_match,
		.probe_type = PROBE_PREFER_ASYNCHRONOUS,
	},
	.probe = s2mps2x_probe,
	.shutdown = s2mps2x_shutdown,
};
module_platform_driver(s2mps2x_driver);

MODULE_DESCRIPTION("Samsung S2MPS23/S2MPS24 LDO regulators via Exynos ACPM");
MODULE_LICENSE("GPL");
