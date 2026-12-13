// SPDX-License-Identifier: GPL-2.0-only
/*
 * AMS TSL2510 ambient light sensor driver
 *
 * Exposes gain-normalized illuminance (raw and lux) plus clear and wideband
 * (IR) intensity channels through the Linux IIO sysfs interface.
 */

#include <linux/bits.h>
#include <linux/delay.h>
#include <linux/err.h>
#include <linux/i2c.h>
#include <linux/iio/iio.h>
#include <linux/math64.h>
#include <linux/mod_devicetable.h>
#include <linux/module.h>
#include <linux/mutex.h>
#include <linux/pm.h>
#include <linux/regulator/consumer.h>
#include <linux/types.h>
#include <linux/unaligned.h>

#define TSL2510_DRV_NAME		"tsl2510"
#define TSL2510_CHIP_ID			0x5c

#define TSL2510_REG_ENABLE		0x80
#define TSL2510_ENABLE_PON		BIT(0)
#define TSL2510_ENABLE_AEN		BIT(1)

#define TSL2510_REG_SAMPLE_TIME0	0x83
#define TSL2510_REG_SAMPLE_TIME1	0x84
#define TSL2510_REG_ALS_NR_SAMPLES0	0x85
#define TSL2510_REG_ALS_NR_SAMPLES1	0x86

#define TSL2510_REG_AUXID		0x90
#define TSL2510_REG_REVID		0x91
#define TSL2510_REG_ID			0x92
#define TSL2510_REG_ALS_STATUS		0x94
#define TSL2510_ALS_STATUS_DATA0_SCALED	BIT(2)
#define TSL2510_ALS_STATUS_DATA1_SCALED	BIT(1)

#define TSL2510_REG_ALS_DATAL0		0x95
#define TSL2510_REG_ALS_STATUS2		0x9b
#define TSL2510_REG_STATUS2		0x9d
#define TSL2510_STATUS2_ALS_VALID	BIT(6)

#define TSL2510_REG_CFG8		0xa9
#define TSL2510_CFG8_MAX_GAIN_MASK	GENMASK(7, 4)
#define TSL2510_MAX_GAIN_IDX		12

#define TSL2510_REG_AGC_NR_SAMPLES_LO	0xac
#define TSL2510_REG_AGC_NR_SAMPLES_HI	0xad
#define TSL2510_REG_CONTROL		0xb1
#define TSL2510_CONTROL_SOFT_RESET	BIT(3)

#define TSL2510_REG_STEP0_MOD_GAINX_L	0xd4
#define TSL2510_REG_STEP0_SMUX_L	0xdc
#define TSL2510_REG_STEP0_SMUX_H	0xdd
#define TSL2510_REG_STEP1_SMUX_H	0xdf
#define TSL2510_REG_STEP2_SMUX_H	0xe1
#define TSL2510_REG_MOD_CALIB_CFG0	0xe4
#define TSL2510_REG_MOD_CALIB_CFG2	0xe6
#define TSL2510_MOD_CALIB_AGC_EN	BIT(5)

/* 781 us sample period (~50 ms ALS integration at 63 samples) */
#define TSL2510_SAMPLE_TIME_VAL		0x0232
#define TSL2510_ALS_NR_SAMPLES_VAL	0x003e
#define TSL2510_INIT_GAIN_8X_PAIR	0x44
#define TSL2510_AGC_NR_SAMPLES_VAL	19

/* Lux coefficients from AMS/Samsung TSL2510 reference implementation (x1024) */
#define TSL2510_LUX_COEF_A		61ULL
#define TSL2510_LUX_COEF_B		45ULL
#define TSL2510_CW_RATIO_MAX_Q10	(15ULL << 10)

static const char * const tsl2510_regulators[] = {
	"vdd",
	"vddio",
};

struct tsl2510_data {
	struct i2c_client *client;
	/* Serializes ALS register configuration and readout */
	struct mutex lock;
};

static int tsl2510_update_bits(struct i2c_client *client, u8 reg, u8 mask, u8 val)
{
	int ret;

	ret = i2c_smbus_read_byte_data(client, reg);
	if (ret < 0)
		return ret;

	return i2c_smbus_write_byte_data(client, reg, (ret & ~mask) | (val & mask));
}

static int tsl2510_configure_als(struct i2c_client *client)
{
	int ret;

	ret = i2c_smbus_write_byte_data(client, TSL2510_REG_ENABLE,
					TSL2510_ENABLE_PON);
	if (ret < 0)
		return ret;

	ret = i2c_smbus_write_byte_data(client, TSL2510_REG_CONTROL,
					TSL2510_CONTROL_SOFT_RESET);
	if (ret < 0)
		return ret;

	usleep_range(1000, 1500);

	/* Route one clear photodiode and one wideband photodiode on step 0 */
	ret = i2c_smbus_write_byte_data(client, TSL2510_REG_STEP0_SMUX_L, 0x06);
	if (ret < 0)
		return ret;
	ret = i2c_smbus_write_byte_data(client, TSL2510_REG_STEP0_SMUX_H, 0x00);
	if (ret < 0)
		return ret;

	ret = i2c_smbus_write_byte_data(client, TSL2510_REG_SAMPLE_TIME0,
					TSL2510_SAMPLE_TIME_VAL & 0xff);
	if (ret < 0)
		return ret;
	ret = i2c_smbus_write_byte_data(client, TSL2510_REG_SAMPLE_TIME1,
					(TSL2510_SAMPLE_TIME_VAL >> 8) & 0x07);
	if (ret < 0)
		return ret;

	ret = i2c_smbus_write_byte_data(client, TSL2510_REG_ALS_NR_SAMPLES0,
					TSL2510_ALS_NR_SAMPLES_VAL & 0xff);
	if (ret < 0)
		return ret;
	ret = i2c_smbus_write_byte_data(client, TSL2510_REG_ALS_NR_SAMPLES1,
					(TSL2510_ALS_NR_SAMPLES_VAL >> 8) & 0xff);
	if (ret < 0)
		return ret;

	ret = i2c_smbus_write_byte_data(client, TSL2510_REG_STEP0_MOD_GAINX_L,
					TSL2510_INIT_GAIN_8X_PAIR);
	if (ret < 0)
		return ret;

	/* Enable ASAT, PREDICT, and per-cycle modulator AGC */
	ret = tsl2510_update_bits(client, TSL2510_REG_STEP1_SMUX_H, 0xf0, 0xf0);
	if (ret < 0)
		return ret;
	ret = tsl2510_update_bits(client, TSL2510_REG_STEP2_SMUX_H, 0xf0, 0xf0);
	if (ret < 0)
		return ret;

	ret = i2c_smbus_write_byte_data(client, TSL2510_REG_MOD_CALIB_CFG0, 0x01);
	if (ret < 0)
		return ret;
	ret = tsl2510_update_bits(client, TSL2510_REG_MOD_CALIB_CFG2,
				  TSL2510_MOD_CALIB_AGC_EN,
				  TSL2510_MOD_CALIB_AGC_EN);
	if (ret < 0)
		return ret;

	ret = tsl2510_update_bits(client, TSL2510_REG_CFG8,
				  TSL2510_CFG8_MAX_GAIN_MASK,
				  TSL2510_MAX_GAIN_IDX << 4);
	if (ret < 0)
		return ret;

	ret = i2c_smbus_write_byte_data(client, TSL2510_REG_AGC_NR_SAMPLES_LO,
					TSL2510_AGC_NR_SAMPLES_VAL);
	if (ret < 0)
		return ret;
	ret = i2c_smbus_write_byte_data(client, TSL2510_REG_AGC_NR_SAMPLES_HI, 0x00);
	if (ret < 0)
		return ret;

	return i2c_smbus_write_byte_data(client, TSL2510_REG_ENABLE,
					 TSL2510_ENABLE_PON | TSL2510_ENABLE_AEN);
}

static u64 tsl2510_normalize_adc(u16 raw, bool scaled, u8 gain_idx)
{
	u64 val = scaled ? raw : ((u64)raw << 4);

	/*
	 * Normalize to Q11 relative to gain index 1 (i.e. << 12 >> gain_idx) so
	 * high-gain dim readings retain full ADC precision before ratio/lux math.
	 */
	return (val << 12) >> gain_idx;
}

static int tsl2510_read_als(struct tsl2510_data *data, u16 *raw_clear, u16 *raw_wb,
			    u32 *norm_clear_256, u64 *ulux)
{
	struct i2c_client *client = data->client;
	u8 buf[4];
	u8 als_status, als_status2, gain0, gain1;
	u64 norm0_q11, norm1_q11, cw_q10, coeff_q10, scaled_lux;
	int status2, ret, tries;

	for (tries = 0; tries < 15; tries++) {
		status2 = i2c_smbus_read_byte_data(client, TSL2510_REG_STATUS2);
		if (status2 < 0)
			return status2;
		if (status2 & TSL2510_STATUS2_ALS_VALID)
			break;
		usleep_range(10000, 12000);
	}
	if (!(status2 & TSL2510_STATUS2_ALS_VALID))
		return -ETIMEDOUT;

	ret = i2c_smbus_read_byte_data(client, TSL2510_REG_ALS_STATUS);
	if (ret < 0)
		return ret;
	als_status = ret;

	ret = i2c_smbus_read_byte_data(client, TSL2510_REG_ALS_STATUS2);
	if (ret < 0)
		return ret;
	als_status2 = ret;

	ret = i2c_smbus_read_i2c_block_data(client, TSL2510_REG_ALS_DATAL0,
					    sizeof(buf), buf);
	if (ret < 0)
		return ret;
	if (ret != sizeof(buf))
		return -EIO;

	*raw_clear = get_unaligned_le16(&buf[0]);
	*raw_wb = get_unaligned_le16(&buf[2]);

	gain0 = min_t(u8, als_status2 & 0x0f, TSL2510_MAX_GAIN_IDX);
	gain1 = min_t(u8, (als_status2 >> 4) & 0x0f, TSL2510_MAX_GAIN_IDX);

	norm0_q11 = tsl2510_normalize_adc(*raw_clear,
					  als_status & TSL2510_ALS_STATUS_DATA0_SCALED,
					  gain0);
	norm1_q11 = tsl2510_normalize_adc(*raw_wb,
					  als_status & TSL2510_ALS_STATUS_DATA1_SCALED,
					  gain1);

	/* Expose 8 fractional bits relative to gain index 0 (Q7 at gain index 1) */
	*norm_clear_256 = (u32)(norm0_q11 >> 4);

	if (norm0_q11 == 0) {
		*ulux = 0;
		return 0;
	}

	/* Preserve Q10 C/W ratio continuously across D1 >= D0 without truncating */
	if (norm1_q11 == 0)
		cw_q10 = TSL2510_CW_RATIO_MAX_Q10;
	else
		cw_q10 = min_t(u64, div64_u64(norm0_q11 << 10, norm1_q11),
			       TSL2510_CW_RATIO_MAX_Q10);

	coeff_q10 = TSL2510_LUX_COEF_A * cw_q10 + (TSL2510_LUX_COEF_B << 10);
	/*
	 * norm0_q11 * coeff_q10 has scale 2^(11 + 10 + 10) = 2^31 per lux.
	 * Convert to micro-lux using 1000000 / 2^31 = 15625 / 2^25 in two steps
	 * to stay well below U64_MAX at full scale.
	 */
	scaled_lux = (norm0_q11 * coeff_q10) >> 8;
	*ulux = (scaled_lux * 15625ULL) >> 17;
	return 0;
}

static int tsl2510_read_raw(struct iio_dev *indio_dev,
			    struct iio_chan_spec const *chan,
			    int *val, int *val2, long mask)
{
	struct tsl2510_data *data = iio_priv(indio_dev);
	u16 raw_clear, raw_wb;
	u32 norm_clear_256, rem;
	u64 ulux;
	int ret;

	mutex_lock(&data->lock);
	ret = tsl2510_read_als(data, &raw_clear, &raw_wb, &norm_clear_256, &ulux);
	mutex_unlock(&data->lock);
	if (ret < 0)
		return ret;

	switch (mask) {
	case IIO_CHAN_INFO_RAW:
		if (chan->type == IIO_LIGHT) {
			*val = (int)norm_clear_256;
			return IIO_VAL_INT;
		}
		if (chan->type == IIO_INTENSITY) {
			if (chan->channel2 == IIO_MOD_LIGHT_CLEAR)
				*val = raw_clear;
			else if (chan->channel2 == IIO_MOD_LIGHT_IR)
				*val = raw_wb;
			else
				return -EINVAL;
			return IIO_VAL_INT;
		}
		return -EINVAL;
	case IIO_CHAN_INFO_PROCESSED:
		if (chan->type != IIO_LIGHT)
			return -EINVAL;
		*val = (int)div_u64_rem(ulux, 1000000U, &rem);
		*val2 = (int)rem;
		return IIO_VAL_INT_PLUS_MICRO;
	default:
		return -EINVAL;
	}
}

static const struct iio_chan_spec tsl2510_channels[] = {
	{
		.type = IIO_LIGHT,
		.info_mask_separate = BIT(IIO_CHAN_INFO_RAW) |
				      BIT(IIO_CHAN_INFO_PROCESSED),
	},
	{
		.type = IIO_INTENSITY,
		.modified = 1,
		.channel2 = IIO_MOD_LIGHT_CLEAR,
		.info_mask_separate = BIT(IIO_CHAN_INFO_RAW),
	},
	{
		.type = IIO_INTENSITY,
		.modified = 1,
		.channel2 = IIO_MOD_LIGHT_IR,
		.info_mask_separate = BIT(IIO_CHAN_INFO_RAW),
	},
};

static const struct iio_info tsl2510_info = {
	.read_raw = tsl2510_read_raw,
};

static void tsl2510_powerdown_action(void *arg)
{
	struct i2c_client *client = arg;

	i2c_smbus_write_byte_data(client, TSL2510_REG_ENABLE, 0x00);
}

static int tsl2510_probe(struct i2c_client *client)
{
	struct device *dev = &client->dev;
	struct tsl2510_data *data;
	struct iio_dev *indio_dev;
	int id, rev, aux, ret;

	if (!i2c_check_functionality(client->adapter,
				     I2C_FUNC_SMBUS_BYTE_DATA |
				     I2C_FUNC_SMBUS_I2C_BLOCK))
		return -EOPNOTSUPP;

	ret = devm_regulator_bulk_get_enable(dev, ARRAY_SIZE(tsl2510_regulators),
					     tsl2510_regulators);
	if (ret)
		return dev_err_probe(dev, ret, "failed to enable regulators\n");

	usleep_range(2000, 3000);

	id = i2c_smbus_read_byte_data(client, TSL2510_REG_ID);
	if (id < 0)
		return dev_err_probe(dev, id, "failed to read chip ID\n");

	if (id != TSL2510_CHIP_ID)
		return dev_err_probe(dev, -ENODEV,
				     "unexpected chip ID 0x%02x\n", id);

	rev = i2c_smbus_read_byte_data(client, TSL2510_REG_REVID);
	aux = i2c_smbus_read_byte_data(client, TSL2510_REG_AUXID);

	indio_dev = devm_iio_device_alloc(dev, sizeof(*data));
	if (!indio_dev)
		return -ENOMEM;

	data = iio_priv(indio_dev);
	data->client = client;
	mutex_init(&data->lock);

	ret = tsl2510_configure_als(client);
	if (ret < 0)
		return dev_err_probe(dev, ret, "failed to configure TSL2510 ALS\n");

	ret = devm_add_action_or_reset(dev, tsl2510_powerdown_action, client);
	if (ret)
		return ret;

	indio_dev->info = &tsl2510_info;
	indio_dev->channels = tsl2510_channels;
	indio_dev->num_channels = ARRAY_SIZE(tsl2510_channels);
	indio_dev->name = TSL2510_DRV_NAME;
	indio_dev->modes = INDIO_DIRECT_MODE;

	dev_info(dev, "AMS TSL2510 ALS detected (id=0x%02x rev=0x%02x aux=0x%02x)\n",
		 id, rev >= 0 ? rev : 0, aux >= 0 ? aux : 0);

	return devm_iio_device_register(dev, indio_dev);
}

static int tsl2510_suspend(struct device *dev)
{
	return i2c_smbus_write_byte_data(to_i2c_client(dev),
					 TSL2510_REG_ENABLE, 0x00);
}

static int tsl2510_resume(struct device *dev)
{
	return tsl2510_configure_als(to_i2c_client(dev));
}

static DEFINE_SIMPLE_DEV_PM_OPS(tsl2510_pm_ops, tsl2510_suspend, tsl2510_resume);

static const struct i2c_device_id tsl2510_id[] = {
	{ "tsl2510" },
	{ }
};
MODULE_DEVICE_TABLE(i2c, tsl2510_id);

static const struct of_device_id tsl2510_of_match[] = {
	{ .compatible = "ams,tsl2510" },
	{ }
};
MODULE_DEVICE_TABLE(of, tsl2510_of_match);

static struct i2c_driver tsl2510_driver = {
	.driver = {
		.name = TSL2510_DRV_NAME,
		.of_match_table = tsl2510_of_match,
		.pm = pm_sleep_ptr(&tsl2510_pm_ops),
	},
	.probe = tsl2510_probe,
	.id_table = tsl2510_id,
};
module_i2c_driver(tsl2510_driver);

MODULE_AUTHOR("Gregor Sprint <gregor@sprintcx.de>");
MODULE_DESCRIPTION("AMS TSL2510 ambient light sensor driver");
MODULE_LICENSE("GPL");
