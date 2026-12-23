// SPDX-License-Identifier: GPL-2.0
// Samsung S6SY761 Touchscreen device driver
//
// Copyright (c) 2017 Samsung Electronics Co., Ltd.
// Copyright (c) 2017 Andi Shyti <andi@etezian.org>

#include <linux/atomic.h>
#include <linux/completion.h>
#include <linux/unaligned.h>
#include <linux/delay.h>
#include <linux/i2c.h>
#include <linux/input/mt.h>
#include <linux/input/touchscreen.h>
#include <linux/interrupt.h>
#include <linux/irq.h>
#include <linux/module.h>
#include <linux/mutex.h>
#include <linux/pm_runtime.h>
#include <linux/regulator/consumer.h>
#include <linux/slab.h>

/* commands */
#define S6SY761_SENSE_ON		0x10
#define S6SY761_SENSE_OFF		0x11
#define S6SY761_SW_RESET		0x12
#define S6SY761_TOUCH_FUNCTION		0x30 /* R/W for get/set */
#define S6SY761_FIRMWARE_INTEGRITY	0x21
#define S6SY761_PANEL_INFO		0x23
#define S6SY761_DEVICE_ID		0x52
#define S6SY761_BOOT_STATUS		0x55
#define S6SY761_READ_ONE_EVENT		0x60
#define S6SY761_READ_ALL_EVENT		0x61
#define S6SY761_CLEAR_EVENT_STACK	0x62
#define S6SY761_CMD_MUTU_RAW_TYPE	0x70
#define S6SY761_CMD_SELF_RAW_TYPE	0x71
#define S6SY761_READ_MUTU_RAWDATA	0x72
#define S6SY761_READ_SELF_RAWDATA	0x73
#define S6SY761_READ_SELFTEST_RESULT	0x80
#define S6SY761_READ_FW_VERSION		0xa3
#define S6SY761_READ_PARA_VERSION	0xa4
#define S6SY761_READ_IMG_VERSION	0xa5
#define S6SY761_CMD_SELFTEST		0xae
#define S6SY761_APPLICATION_MODE	0xe4

/* events */
#define S6SY761_EVENT_INFO		0x02
#define S6SY761_EVENT_VENDOR_INFO	0x07

/* info */
#define S6SY761_INFO_BOOT_COMPLETE	0x00
#define S6SY761_VENDOR_ACK_SELFTEST	0x41

/* rawdata types (matching sec_ts protocol) */
#define S6SY761_RAW_TYPE_AMBIENT	0x03
#define S6SY761_RAW_TYPE_DECODED	0x05
#define S6SY761_RAW_TYPE_INVALID	0xff

#define S6SY761_SELFTEST_HDR_SIZE	80
#define S6SY761_MAX_RAW_NODES		(64 * 64)

/* firmware status */
#define S6SY761_FW_OK			0x80

/*
 * the functionalities are put as a reference
 * as in the device I am using none of them
 * works therefore not used in this driver yet.
 */
/* touchscreen functionalities */
#define S6SY761_MASK_TOUCH		BIT(0)
#define S6SY761_MASK_HOVER		BIT(1)
#define S6SY761_MASK_COVER		BIT(2)
#define S6SY761_MASK_GLOVE		BIT(3)
#define S6SY761_MASK_STYLUS		BIT(4)
#define S6SY761_MASK_PALM		BIT(5)
#define S6SY761_MASK_WET		BIT(6)
#define S6SY761_MASK_PROXIMITY		BIT(7)

/* boot status (BS) */
#define S6SY761_BS_BOOT_LOADER		0x10
#define S6SY761_BS_APPLICATION		0x20

/* event id */
#define S6SY761_EVENT_ID_COORDINATE	0x00
#define S6SY761_EVENT_ID_STATUS		0x01

/* event register masks */
#define S6SY761_MASK_TOUCH_STATE	0xc0 /* byte 0 */
#define S6SY761_MASK_TID		0x3c
#define S6SY761_MASK_EID		0x03
#define S6SY761_MASK_X			0xf0 /* byte 3 */
#define S6SY761_MASK_Y			0x0f
#define S6SY761_MASK_Z			0x3f /* byte 6 */
#define S6SY761_MASK_LEFT_EVENTS	0x3f /* byte 7 */
#define S6SY761_MASK_TOUCH_TYPE		0xc0 /* MSB in byte 6, LSB in byte 7 */

/* event touch state values */
#define S6SY761_TS_NONE			0x00
#define S6SY761_TS_PRESS		0x01
#define S6SY761_TS_MOVE			0x02
#define S6SY761_TS_RELEASE		0x03

/* application modes */
#define S6SY761_APP_NORMAL		0x0
#define S6SY761_APP_LOW_POWER		0x1
#define S6SY761_APP_TEST		0x2
#define S6SY761_APP_FLASH		0x3
#define S6SY761_APP_SLEEP		0x4

#define S6SY761_EVENT_SIZE		8
#define S6SY792_EVENT_SIZE		16
#define S6SY761_EVENT_COUNT		32
#define S6SY761_DEVID_SIZE		3
#define S6SY761_PANEL_ID_SIZE		11
#define S6SY761_TS_STATUS_SIZE		5
#define S6SY761_MAX_FINGERS		10

#define S6SY761_DEV_NAME	"s6sy761"

enum s6sy761_regulators {
	S6SY761_REGULATOR_VDD,
	S6SY761_REGULATOR_AVDD,
};

struct s6sy761_data {
	struct i2c_client *client;
	struct regulator_bulk_data regulators[2];
	struct input_dev *input;
	struct touchscreen_properties prop;

	u8 data[S6SY792_EVENT_SIZE * S6SY761_EVENT_COUNT];
	u8 event_size;		/* 8 (S6SY761) or 16 (S6SY792) bytes */
	u8 left_mask;		/* "events left" field in byte 7 */

	struct mutex lock;
	struct completion cmd_done;

	u16 devid;
	u8 tx_channel;
	u8 rx_channel;
	u8 fw_integrity;
	u8 fw_ver[4];
	u8 para_ver[4];
	u8 img_ver[4];
	unsigned int max_x;
	unsigned int max_y;

	atomic_t irq_count;
	atomic_t event_count;
	atomic_t ack_count;
	atomic_t boot_ack_count;
	atomic_t selftest_ack_count;

	u8 last_status_event[S6SY761_EVENT_SIZE];
	char selftest_result[512];
};

static int s6sy761_i2c_read_reg(struct s6sy761_data *sdata, u8 reg,
				u8 *buf, size_t len)
{
	struct i2c_msg msgs[2] = {
		{
			.addr = sdata->client->addr,
			.flags = 0,
			.len = 1,
			.buf = &reg,
		},
		{
			.addr = sdata->client->addr,
			.flags = I2C_M_RD,
			.len = len,
			.buf = buf,
		},
	};
	int ret;

	ret = i2c_transfer(sdata->client->adapter, msgs, ARRAY_SIZE(msgs));
	if (ret < 0)
		return ret;

	return ret == ARRAY_SIZE(msgs) ? 0 : -EIO;
}

static int s6sy761_i2c_write_reg(struct s6sy761_data *sdata, u8 reg,
				 const u8 *buf, size_t len)
{
	u8 stack_buf[16];
	int ret;

	if (len + 1 > sizeof(stack_buf))
		return -EINVAL;

	stack_buf[0] = reg;
	if (len && buf)
		memcpy(&stack_buf[1], buf, len);

	ret = i2c_master_send(sdata->client, stack_buf, len + 1);
	if (ret < 0)
		return ret;

	return ret == len + 1 ? 0 : -EIO;
}

/*
 * We can't simply use i2c_smbus_read_i2c_block_data because we
 * need to read more than 255 bytes
 */
static int s6sy761_read_events(struct s6sy761_data *sdata, u16 n_events)
{
	u8 cmd = S6SY761_READ_ALL_EVENT;
	struct i2c_msg msgs[2] = {
		{
			.addr	= sdata->client->addr,
			.len	= 1,
			.buf	= &cmd,
		},
		{
			.addr	= sdata->client->addr,
			.flags	= I2C_M_RD,
			.len	= (n_events * sdata->event_size),
			.buf	= sdata->data + sdata->event_size,
		},
	};
	int ret;

	ret = i2c_transfer(sdata->client->adapter, msgs, ARRAY_SIZE(msgs));
	if (ret < 0)
		return ret;

	return ret == ARRAY_SIZE(msgs) ? 0 : -EIO;
}

static void s6sy761_report_coordinates(struct s6sy761_data *sdata,
				       u8 *event, u8 tid)
{
	u8 major = event[4];
	u8 minor = event[5];
	u8 z = event[6] & S6SY761_MASK_Z;
	u16 x = (event[1] << 4) | ((event[3] & S6SY761_MASK_X) >> 4);
	u16 y = (event[2] << 4) | (event[3] & S6SY761_MASK_Y);

	input_mt_slot(sdata->input, tid);

	input_mt_report_slot_state(sdata->input, MT_TOOL_FINGER, true);
	input_report_abs(sdata->input, ABS_MT_POSITION_X, x);
	input_report_abs(sdata->input, ABS_MT_POSITION_Y, y);
	input_report_abs(sdata->input, ABS_MT_TOUCH_MAJOR, major);
	input_report_abs(sdata->input, ABS_MT_TOUCH_MINOR, minor);
	input_report_abs(sdata->input, ABS_MT_PRESSURE, z);

	input_sync(sdata->input);
}

static void s6sy761_report_release(struct s6sy761_data *sdata,
				   u8 *event, u8 tid)
{
	input_mt_slot(sdata->input, tid);
	input_mt_report_slot_state(sdata->input, MT_TOOL_FINGER, false);

	input_sync(sdata->input);
}

static void s6sy761_handle_coordinates(struct s6sy761_data *sdata, u8 *event)
{
	u8 tid;
	u8 touch_state;

	if (unlikely(!(event[0] & S6SY761_MASK_TID)))
		return;

	tid = ((event[0] & S6SY761_MASK_TID) >> 2) - 1;
	touch_state = (event[0] & S6SY761_MASK_TOUCH_STATE) >> 6;

	switch (touch_state) {

	case S6SY761_TS_NONE:
		break;
	case S6SY761_TS_RELEASE:
		s6sy761_report_release(sdata, event, tid);
		break;
	case S6SY761_TS_PRESS:
	case S6SY761_TS_MOVE:
		s6sy761_report_coordinates(sdata, event, tid);
		break;
	}
}

static void s6sy761_handle_events(struct s6sy761_data *sdata, u8 n_events)
{
	int i;

	for (i = 0; i < n_events; i++) {
		u8 *event = &sdata->data[i * sdata->event_size];
		u8 event_id = event[0] & S6SY761_MASK_EID;

		if (!event[0])
			return;

		switch (event_id) {

		case S6SY761_EVENT_ID_COORDINATE:
			s6sy761_handle_coordinates(sdata, event);
			break;

		case S6SY761_EVENT_ID_STATUS: {
			u8 type = (event[0] >> 2) & 0xf;

			memcpy(sdata->last_status_event, event, S6SY761_EVENT_SIZE);
			atomic_inc(&sdata->ack_count);
			if (type == S6SY761_EVENT_INFO &&
			    event[1] == S6SY761_INFO_BOOT_COMPLETE) {
				atomic_inc(&sdata->boot_ack_count);
				complete(&sdata->cmd_done);
			} else if (type == S6SY761_EVENT_VENDOR_INFO &&
				   event[1] == S6SY761_VENDOR_ACK_SELFTEST) {
				atomic_inc(&sdata->selftest_ack_count);
				complete(&sdata->cmd_done);
			}
			break;
		}

		default:
			break;
		}
	}
}

static irqreturn_t s6sy761_irq_handler(int irq, void *dev)
{
	struct s6sy761_data *sdata = dev;
	int ret;
	u8 n_events;

	atomic_inc(&sdata->irq_count);

	ret = i2c_smbus_read_i2c_block_data(sdata->client,
					    S6SY761_READ_ONE_EVENT,
					    sdata->event_size,
					    sdata->data);
	if (ret < 0) {
		dev_err(&sdata->client->dev, "failed to read events\n");
		return IRQ_HANDLED;
	}

	if (!sdata->data[0])
		return IRQ_HANDLED;

	n_events = sdata->data[7] & sdata->left_mask;
	if (unlikely(n_events > S6SY761_EVENT_COUNT - 1))
		return IRQ_HANDLED;

	if (n_events) {
		ret = s6sy761_read_events(sdata, n_events);
		if (ret < 0) {
			dev_err(&sdata->client->dev, "failed to read events\n");
			return IRQ_HANDLED;
		}
	}

	atomic_add(n_events + 1, &sdata->event_count);
	s6sy761_handle_events(sdata, n_events +  1);

	return IRQ_HANDLED;
}

static int s6sy761_input_open(struct input_dev *dev)
{
	struct s6sy761_data *sdata = input_get_drvdata(dev);

	return i2c_smbus_write_byte(sdata->client, S6SY761_SENSE_ON);
}

static void s6sy761_input_close(struct input_dev *dev)
{
	struct s6sy761_data *sdata = input_get_drvdata(dev);
	int ret;

	ret = i2c_smbus_write_byte(sdata->client, S6SY761_SENSE_OFF);
	if (ret)
		dev_err(&sdata->client->dev, "failed to turn off sensing\n");
}

static ssize_t s6sy761_sysfs_devid(struct device *dev,
				struct device_attribute *attr, char *buf)
{
	struct s6sy761_data *sdata = dev_get_drvdata(dev);

	return sysfs_emit(buf, "%#x\n", sdata->devid);
}

static ssize_t s6sy761_sysfs_irq_count(struct device *dev,
				    struct device_attribute *attr, char *buf)
{
	struct s6sy761_data *sdata = dev_get_drvdata(dev);

	return sysfs_emit(buf, "%d\n", atomic_read(&sdata->irq_count));
}

static ssize_t s6sy761_sysfs_event_count(struct device *dev,
				      struct device_attribute *attr, char *buf)
{
	struct s6sy761_data *sdata = dev_get_drvdata(dev);

	return sysfs_emit(buf, "%d\n", atomic_read(&sdata->event_count));
}

static ssize_t s6sy761_sysfs_ack_count(struct device *dev,
				    struct device_attribute *attr, char *buf)
{
	struct s6sy761_data *sdata = dev_get_drvdata(dev);

	return sysfs_emit(buf, "ack=%d boot_ack=%d selftest_ack=%d last=%02x,%02x,%02x,%02x\n",
			atomic_read(&sdata->ack_count),
			atomic_read(&sdata->boot_ack_count),
			atomic_read(&sdata->selftest_ack_count),
			sdata->last_status_event[0],
			sdata->last_status_event[1],
			sdata->last_status_event[2],
			sdata->last_status_event[3]);
}

static ssize_t s6sy761_sysfs_fw_version(struct device *dev,
				     struct device_attribute *attr, char *buf)
{
	struct s6sy761_data *sdata = dev_get_drvdata(dev);

	return sysfs_emit(buf,
			"devid=0x%04x fw=%02x.%02x.%02x.%02x para=%02x.%02x.%02x.%02x img=%02x.%02x.%02x.%02x integrity=0x%02x\n",
			sdata->devid,
			sdata->fw_ver[0], sdata->fw_ver[1], sdata->fw_ver[2], sdata->fw_ver[3],
			sdata->para_ver[0], sdata->para_ver[1], sdata->para_ver[2], sdata->para_ver[3],
			sdata->img_ver[0], sdata->img_ver[1], sdata->img_ver[2], sdata->img_ver[3],
			sdata->fw_integrity);
}

static ssize_t s6sy761_sysfs_panel_info(struct device *dev,
				     struct device_attribute *attr, char *buf)
{
	struct s6sy761_data *sdata = dev_get_drvdata(dev);

	return sysfs_emit(buf, "max_x=%u max_y=%u tx=%u rx=%u event_size=%u\n",
			sdata->max_x, sdata->max_y,
			sdata->tx_channel, sdata->rx_channel,
			sdata->event_size);
}

static ssize_t s6sy761_sysfs_irq_level(struct device *dev,
				    struct device_attribute *attr, char *buf)
{
	struct s6sy761_data *sdata = dev_get_drvdata(dev);
	bool level = false;
	int ret;

	ret = irq_get_irqchip_state(sdata->client->irq,
				    IRQCHIP_STATE_LINE_LEVEL, &level);
	if (ret)
		return sysfs_emit(buf, "err=%d\n", ret);

	return sysfs_emit(buf, "%d\n", level ? 1 : 0);
}

static int s6sy761_read_raw_stats(struct s6sy761_data *sdata, u8 cmd_reg,
				  u8 read_reg, u8 raw_type, unsigned int nodes,
				  s16 *out_min, s16 *out_max, int *out_nonzero,
				  bool *out_plausible)
{
	u8 mode = raw_type;
	u8 off = S6SY761_RAW_TYPE_INVALID;
	size_t len;
	u8 *buf;
	unsigned int i;
	s16 mn = 0, mx = 0;
	int nz = 0;
	bool all_ff = true;
	int ret;

	if (!nodes || nodes > S6SY761_MAX_RAW_NODES)
		return -EINVAL;

	len = nodes * 2;
	buf = kzalloc(len, GFP_KERNEL);
	if (!buf)
		return -ENOMEM;

	ret = s6sy761_i2c_write_reg(sdata, cmd_reg, &mode, 1);
	if (ret)
		goto out_free;

	msleep(50);

	ret = s6sy761_i2c_read_reg(sdata, read_reg, buf, len);
	if (ret)
		goto out_release;

	for (i = 0; i < nodes; i++) {
		s16 val = (s16)get_unaligned_be16(buf + i * 2);

		if (i == 0 || val < mn)
			mn = val;
		if (i == 0 || val > mx)
			mx = val;
		if (val != 0)
			nz++;
		if (val != -1)
			all_ff = false;
	}

	*out_min = mn;
	*out_max = mx;
	*out_nonzero = nz;
	*out_plausible = (nz > 0 && !all_ff && (mn != 0 || mx != 0));

out_release:
	s6sy761_i2c_write_reg(sdata, cmd_reg, &off, 1);
out_free:
	kfree(buf);
	return ret;
}

static int s6sy761_run_hw_selftest(struct s6sy761_data *sdata)
{
	u8 sft_para[2] = { 0xa3, 0x40 }; /* non-flash RAM-only selftest */
	u8 normal_mode = S6SY761_APP_NORMAL;
	u8 devid_buf[S6SY761_DEVID_SIZE] = { 0 };
	u8 panel_buf[S6SY761_PANEL_ID_SIZE] = { 0 };
	u8 all_ev[S6SY792_EVENT_SIZE] = { 0 };
	u8 status_ev[S6SY761_EVENT_SIZE] = { 0 };
	u8 *sft_buf;
	int irq0, ev0, ack0, st0, boot0;
	int sense_irq_delta = 0, sense_ev_delta = 0;
	int irq_delta = 0, event_delta = 0, ack_delta = 0, boot_delta = 0, st_delta = 0;
	int sense_off_rc, sense_on_rc, all_ev_rc = -EIO;
	int devid_rc, boot_status = -1, fw_integrity = -1, panel_rc;
	u16 live_devid = 0;
	unsigned int p_max_x = 0, p_max_y = 0;
	u8 p_tx = 0, p_rx = 0;
	int sw_reset_used = 0;
	int sft_rc = -EIO;
	u32 sft_sig = 0, sft_res = 0;
	bool mutu_ok = false, self_ok = false, id_ok = false;
	s16 mutu_min = 0, mutu_max = 0, self_min = 0, self_max = 0;
	int mutu_nz = 0, self_nz = 0;
	int mutu_rc = -EIO, self_rc = -EIO;
	unsigned int mutu_nodes = sdata->tx_channel * sdata->rx_channel;
	unsigned int self_nodes = sdata->tx_channel + sdata->rx_channel;
	int i;

	mutex_lock(&sdata->lock);
	pm_runtime_get_sync(&sdata->client->dev);

	irq0 = atomic_read(&sdata->irq_count);
	ev0 = atomic_read(&sdata->event_count);
	ack0 = atomic_read(&sdata->ack_count);

	/* 1. SENSE_OFF -> SENSE_ON cycle, then READ_ALL_EVENT / status read */
	sense_off_rc = i2c_smbus_write_byte(sdata->client, S6SY761_SENSE_OFF);
	msleep(20);
	i2c_smbus_write_word_data(sdata->client, S6SY761_TOUCH_FUNCTION,
				  S6SY761_MASK_TOUCH);
	sense_on_rc = i2c_smbus_write_byte(sdata->client, S6SY761_SENSE_ON);
	msleep(80);

	sense_irq_delta = atomic_read(&sdata->irq_count) - irq0;
	sense_ev_delta = atomic_read(&sdata->event_count) - ev0;
	all_ev_rc = s6sy761_i2c_read_reg(sdata, S6SY761_READ_ALL_EVENT,
					 all_ev, min_t(size_t, sdata->event_size,
						       sizeof(all_ev)));
	memcpy(status_ev, sdata->last_status_event, sizeof(status_ev));

	/* 2. Live register reads: Device-ID (0x52), Boot-Status (0x55), FW integrity (0x21), Panel-Info (0x23) */
	devid_rc = i2c_smbus_read_i2c_block_data(sdata->client,
						 S6SY761_DEVICE_ID,
						 sizeof(devid_buf), devid_buf);
	if (devid_rc >= 0)
		live_devid = get_unaligned_be16(devid_buf + 1);

	boot_status = i2c_smbus_read_byte_data(sdata->client, S6SY761_BOOT_STATUS);
	fw_integrity = i2c_smbus_read_byte_data(sdata->client,
						S6SY761_FIRMWARE_INTEGRITY);
	panel_rc = i2c_smbus_read_i2c_block_data(sdata->client,
						 S6SY761_PANEL_INFO,
						 sizeof(panel_buf), panel_buf);
	if (panel_rc >= 0) {
		p_max_x = get_unaligned_be16(panel_buf);
		p_max_y = get_unaligned_be16(panel_buf + 2);
		p_tx = panel_buf[8];
		p_rx = panel_buf[9];
	}

	/* 3. Non-flash execute_selftest (0xAE {0xA3, 0x40} -> ACK IRQ + 0x80 report) */
	sft_buf = kzalloc(S6SY761_SELFTEST_HDR_SIZE, GFP_KERNEL);
	if (sft_buf) {
		st0 = atomic_read(&sdata->selftest_ack_count);
		reinit_completion(&sdata->cmd_done);
		i2c_smbus_write_byte(sdata->client, S6SY761_CLEAR_EVENT_STACK);
		sft_rc = s6sy761_i2c_write_reg(sdata, S6SY761_CMD_SELFTEST,
					       sft_para, sizeof(sft_para));
		if (sft_rc == 0) {
			msleep(250);
			wait_for_completion_timeout(&sdata->cmd_done, msecs_to_jiffies(1000));
			st_delta = atomic_read(&sdata->selftest_ack_count) - st0;
			sft_rc = s6sy761_i2c_read_reg(sdata, S6SY761_READ_SELFTEST_RESULT,
						      sft_buf, S6SY761_SELFTEST_HDR_SIZE);
			if (sft_rc == 0) {
				for (i = 0; i < S6SY761_SELFTEST_HDR_SIZE; i += 4) {
					swap(sft_buf[i], sft_buf[i + 3]);
					swap(sft_buf[i + 1], sft_buf[i + 2]);
				}
				sft_sig = get_unaligned_le32(&sft_buf[0]);
				sft_res = get_unaligned_le32(&sft_buf[16]);
			}
		}
		kfree(sft_buf);
	}
	s6sy761_i2c_write_reg(sdata, S6SY761_APPLICATION_MODE, &normal_mode, 1);

	/* Fallback: if neither SENSE_ON nor 0xAE yielded a live IRQ, verify INT+ACK via SW_RESET */
	if (atomic_read(&sdata->irq_count) == irq0) {
		boot0 = atomic_read(&sdata->boot_ack_count);
		reinit_completion(&sdata->cmd_done);
		sw_reset_used = 1;
		if (i2c_smbus_write_byte(sdata->client, S6SY761_SW_RESET) == 0) {
			wait_for_completion_timeout(&sdata->cmd_done, msecs_to_jiffies(600));
			boot_delta = atomic_read(&sdata->boot_ack_count) - boot0;
		}
	}

	/* 4. Optional rawcap read (Cm/Self rawdata plausibility) */
	mutu_rc = s6sy761_read_raw_stats(sdata, S6SY761_CMD_MUTU_RAW_TYPE,
					 S6SY761_READ_MUTU_RAWDATA,
					 S6SY761_RAW_TYPE_AMBIENT, mutu_nodes,
					 &mutu_min, &mutu_max, &mutu_nz, &mutu_ok);
	if (mutu_rc || !mutu_ok) {
		mutu_rc = s6sy761_read_raw_stats(sdata, S6SY761_CMD_MUTU_RAW_TYPE,
						 S6SY761_READ_MUTU_RAWDATA,
						 S6SY761_RAW_TYPE_DECODED, mutu_nodes,
						 &mutu_min, &mutu_max, &mutu_nz, &mutu_ok);
	}

	self_rc = s6sy761_read_raw_stats(sdata, S6SY761_CMD_SELF_RAW_TYPE,
					 S6SY761_READ_SELF_RAWDATA,
					 S6SY761_RAW_TYPE_AMBIENT, self_nodes,
					 &self_min, &self_max, &self_nz, &self_ok);
	if (self_rc || !self_ok) {
		self_rc = s6sy761_read_raw_stats(sdata, S6SY761_CMD_SELF_RAW_TYPE,
						 S6SY761_READ_SELF_RAWDATA,
						 S6SY761_RAW_TYPE_DECODED, self_nodes,
						 &self_min, &self_max, &self_nz, &self_ok);
	}

	/* Ensure sensing remains live after cycle + rawdata read */
	i2c_smbus_write_word_data(sdata->client, S6SY761_TOUCH_FUNCTION,
				  S6SY761_MASK_TOUCH);
	i2c_smbus_write_byte(sdata->client, S6SY761_SENSE_ON);
	msleep(20);

	irq_delta = atomic_read(&sdata->irq_count) - irq0;
	event_delta = atomic_read(&sdata->event_count) - ev0;
	ack_delta = atomic_read(&sdata->ack_count) - ack0;
	id_ok = (devid_rc >= 0 && live_devid != 0 && live_devid != 0xffff &&
		 boot_status == S6SY761_BS_APPLICATION &&
		 fw_integrity == S6SY761_FW_OK && panel_rc >= 0);

	scnprintf(sdata->selftest_result, sizeof(sdata->selftest_result),
		  "status=%s devid=0x%04x boot_status=0x%02x fw_integrity=0x%02x panel=%ux%u tx=%u rx=%u sense_rc=%d/%d sense_irq_delta=%d sense_event_delta=%d irq_delta=%d event_delta=%d ack_delta=%d boot_ack_delta=%d selftest_ack=%d sw_reset_fallback=%d all_ev_rc=%d all_ev=%02x%02x%02x%02x status_ev=%02x%02x%02x%02x sft_rc=%d sft_sig=0x%08x sft_res=0x%08x mutu_min=%d mutu_max=%d mutu_nz=%d mutu_plausible=%d self_min=%d self_max=%d self_nz=%d self_plausible=%d",
		  (id_ok && irq_delta > 0 && event_delta > 0) ? "PASS" : "FAIL",
		  live_devid, boot_status & 0xff, fw_integrity & 0xff,
		  p_max_x, p_max_y, p_tx, p_rx, sense_off_rc, sense_on_rc,
		  sense_irq_delta, sense_ev_delta, irq_delta, event_delta,
		  ack_delta, boot_delta, st_delta, sw_reset_used, all_ev_rc,
		  all_ev[0], all_ev[1], all_ev[2], all_ev[3],
		  status_ev[0], status_ev[1], status_ev[2], status_ev[3],
		  sft_rc, sft_sig, sft_res,
		  mutu_min, mutu_max, mutu_nz, mutu_ok ? 1 : 0,
		  self_min, self_max, self_nz, self_ok ? 1 : 0);

	dev_info(&sdata->client->dev, "selftest: %s\n", sdata->selftest_result);

	pm_runtime_put(&sdata->client->dev);
	mutex_unlock(&sdata->lock);
	return (id_ok && irq_delta > 0 && event_delta > 0) ? 0 : -EIO;
}

static ssize_t s6sy761_sysfs_selftest_show(struct device *dev,
					   struct device_attribute *attr, char *buf)
{
	struct s6sy761_data *sdata = dev_get_drvdata(dev);

	s6sy761_run_hw_selftest(sdata);
	return sysfs_emit(buf, "%s\n", sdata->selftest_result);
}

static DEVICE_ATTR(devid, 0444, s6sy761_sysfs_devid, NULL);
static DEVICE_ATTR(fw_version, 0444, s6sy761_sysfs_fw_version, NULL);
static DEVICE_ATTR(panel_info, 0444, s6sy761_sysfs_panel_info, NULL);
static DEVICE_ATTR(irq_count, 0444, s6sy761_sysfs_irq_count, NULL);
static DEVICE_ATTR(event_count, 0444, s6sy761_sysfs_event_count, NULL);
static DEVICE_ATTR(ack_count, 0444, s6sy761_sysfs_ack_count, NULL);
static DEVICE_ATTR(irq_level, 0444, s6sy761_sysfs_irq_level, NULL);
static DEVICE_ATTR(selftest, 0444, s6sy761_sysfs_selftest_show, NULL);

static struct attribute *s6sy761_sysfs_attrs[] = {
	&dev_attr_devid.attr,
	&dev_attr_fw_version.attr,
	&dev_attr_panel_info.attr,
	&dev_attr_irq_count.attr,
	&dev_attr_event_count.attr,
	&dev_attr_ack_count.attr,
	&dev_attr_irq_level.attr,
	&dev_attr_selftest.attr,
	NULL
};
ATTRIBUTE_GROUPS(s6sy761_sysfs);

static int s6sy761_power_on(struct s6sy761_data *sdata)
{
	u8 buffer[S6SY761_EVENT_SIZE];
	u8 event;
	int ret;

	ret = regulator_bulk_enable(ARRAY_SIZE(sdata->regulators),
				    sdata->regulators);
	if (ret)
		return ret;

	msleep(140);

	/* double check whether the touch is functional */
	ret = i2c_smbus_read_i2c_block_data(sdata->client,
					    S6SY761_READ_ONE_EVENT,
					    S6SY761_EVENT_SIZE,
					    buffer);
	if (ret < 0)
		return ret;

	event = (buffer[0] >> 2) & 0xf;

	if ((event != S6SY761_EVENT_INFO &&
	     event != S6SY761_EVENT_VENDOR_INFO) ||
	    buffer[1] != S6SY761_INFO_BOOT_COMPLETE) {
		return -ENODEV;
	}

	ret = i2c_smbus_read_byte_data(sdata->client, S6SY761_BOOT_STATUS);
	if (ret < 0)
		return ret;

	/* for some reasons the device might be stuck in the bootloader */
	if (ret != S6SY761_BS_APPLICATION)
		return -ENODEV;

	/* enable touch functionality */
	ret = i2c_smbus_write_word_data(sdata->client,
					S6SY761_TOUCH_FUNCTION,
					S6SY761_MASK_TOUCH);
	if (ret)
		return ret;

	/* enable sensing at power-on so touch IRQs are live immediately */
	ret = i2c_smbus_write_byte(sdata->client, S6SY761_SENSE_ON);
	if (ret)
		dev_warn(&sdata->client->dev, "failed to enable sensing at boot: %d\n", ret);

	return 0;
}

static int s6sy761_hw_init(struct s6sy761_data *sdata,
			   unsigned int *max_x, unsigned int *max_y)
{
	u8 buffer[S6SY761_PANEL_ID_SIZE]; /* larger read size */
	int ret;

	ret = s6sy761_power_on(sdata);
	if (ret)
		return ret;

	ret = i2c_smbus_read_i2c_block_data(sdata->client,
					    S6SY761_DEVICE_ID,
					    S6SY761_DEVID_SIZE,
					    buffer);
	if (ret < 0)
		return ret;

	sdata->devid = get_unaligned_be16(buffer + 1);

	ret = i2c_smbus_read_i2c_block_data(sdata->client,
					    S6SY761_PANEL_INFO,
					    S6SY761_PANEL_ID_SIZE,
					    buffer);
	if (ret < 0)
		return ret;

	*max_x = get_unaligned_be16(buffer);
	*max_y = get_unaligned_be16(buffer + 2);
	sdata->max_x = *max_x;
	sdata->max_y = *max_y;

	/* if no tx/rx channels defined, at least keep one */
	sdata->tx_channel = max_t(u8, buffer[8], 1);
	sdata->rx_channel = max_t(u8, buffer[9], 1);

	ret = i2c_smbus_read_byte_data(sdata->client,
				       S6SY761_FIRMWARE_INTEGRITY);
	if (ret < 0)
		return ret;
	else if (ret != S6SY761_FW_OK)
		return -ENODEV;
	sdata->fw_integrity = ret;

	if (s6sy761_i2c_read_reg(sdata, S6SY761_READ_FW_VERSION,
				 sdata->fw_ver, sizeof(sdata->fw_ver)) < 0)
		dev_warn(&sdata->client->dev, "failed to read fw_ver register\n");
	if (s6sy761_i2c_read_reg(sdata, S6SY761_READ_PARA_VERSION,
				 sdata->para_ver, sizeof(sdata->para_ver)) < 0)
		dev_warn(&sdata->client->dev, "failed to read para_ver register\n");
	if (s6sy761_i2c_read_reg(sdata, S6SY761_READ_IMG_VERSION,
				 sdata->img_ver, sizeof(sdata->img_ver)) < 0)
		dev_warn(&sdata->client->dev, "failed to read img_ver register\n");

	dev_info(&sdata->client->dev,
		 "fw=%02x.%02x.%02x.%02x para=%02x.%02x.%02x.%02x img=%02x.%02x.%02x.%02x tx=%u rx=%u\n",
		 sdata->fw_ver[0], sdata->fw_ver[1], sdata->fw_ver[2], sdata->fw_ver[3],
		 sdata->para_ver[0], sdata->para_ver[1], sdata->para_ver[2], sdata->para_ver[3],
		 sdata->img_ver[0], sdata->img_ver[1], sdata->img_ver[2], sdata->img_ver[3],
		 sdata->tx_channel, sdata->rx_channel);

	return 0;
}

static void s6sy761_power_off(void *data)
{
	struct s6sy761_data *sdata = data;

	disable_irq(sdata->client->irq);
	regulator_bulk_disable(ARRAY_SIZE(sdata->regulators),
						sdata->regulators);
}

static int s6sy761_probe(struct i2c_client *client)
{
	struct s6sy761_data *sdata;
	unsigned int max_x, max_y;
	int err;

	if (!i2c_check_functionality(client->adapter, I2C_FUNC_I2C |
						I2C_FUNC_SMBUS_BYTE_DATA |
						I2C_FUNC_SMBUS_I2C_BLOCK))
		return -ENODEV;

	sdata = devm_kzalloc(&client->dev, sizeof(*sdata), GFP_KERNEL);
	if (!sdata)
		return -ENOMEM;

	i2c_set_clientdata(client, sdata);
	sdata->client = client;
	mutex_init(&sdata->lock);
	init_completion(&sdata->cmd_done);

	/* S6SY792 (Galaxy S21 / p3s) uses 16-byte events with a 5-bit "left" count */
	if (device_is_compatible(&client->dev, "samsung,s6sy792") ||
	    device_is_compatible(&client->dev, "slsi,slsi_ts")) {
		sdata->event_size = S6SY792_EVENT_SIZE;
		sdata->left_mask = 0x1f;
	} else {
		sdata->event_size = S6SY761_EVENT_SIZE;
		sdata->left_mask = S6SY761_MASK_LEFT_EVENTS;
	}

	sdata->regulators[S6SY761_REGULATOR_VDD].supply = "vdd";
	sdata->regulators[S6SY761_REGULATOR_AVDD].supply = "avdd";
	err = devm_regulator_bulk_get(&client->dev,
				      ARRAY_SIZE(sdata->regulators),
				      sdata->regulators);
	if (err)
		return err;

	err = devm_add_action_or_reset(&client->dev, s6sy761_power_off, sdata);
	if (err)
		return err;

	err = s6sy761_hw_init(sdata, &max_x, &max_y);
	if (err)
		return err;

	sdata->input = devm_input_allocate_device(&client->dev);
	if (!sdata->input)
		return -ENOMEM;

	sdata->input->name = S6SY761_DEV_NAME;
	sdata->input->id.bustype = BUS_I2C;
	sdata->input->open = s6sy761_input_open;
	sdata->input->close = s6sy761_input_close;

	input_set_abs_params(sdata->input, ABS_X, 0, max_x, 0, 0);
	input_set_abs_params(sdata->input, ABS_Y, 0, max_y, 0, 0);
	input_set_abs_params(sdata->input, ABS_MT_POSITION_X, 0, max_x, 0, 0);
	input_set_abs_params(sdata->input, ABS_MT_POSITION_Y, 0, max_y, 0, 0);
	input_set_abs_params(sdata->input, ABS_MT_TOUCH_MAJOR, 0, 255, 0, 0);
	input_set_abs_params(sdata->input, ABS_MT_TOUCH_MINOR, 0, 255, 0, 0);
	input_set_abs_params(sdata->input, ABS_MT_PRESSURE, 0, 255, 0, 0);

	touchscreen_parse_properties(sdata->input, true, &sdata->prop);
	touchscreen_parse_properties(sdata->input, false, &sdata->prop);

	if (!input_abs_get_max(sdata->input, ABS_X) ||
	    !input_abs_get_max(sdata->input, ABS_Y)) {
		dev_warn(&client->dev, "the axis have not been set\n");
	} else {
		dev_info(&client->dev,
			 "axes configured: X 0..%d, Y 0..%d (MT X 0..%d, MT Y 0..%d)\n",
			 input_abs_get_max(sdata->input, ABS_X),
			 input_abs_get_max(sdata->input, ABS_Y),
			 input_abs_get_max(sdata->input, ABS_MT_POSITION_X),
			 input_abs_get_max(sdata->input, ABS_MT_POSITION_Y));
	}

	err = input_mt_init_slots(sdata->input, sdata->tx_channel,
				  INPUT_MT_DIRECT);
	if (err)
		return err;

	input_set_drvdata(sdata->input, sdata);

	err = input_register_device(sdata->input);
	if (err)
		return err;

	err = devm_request_threaded_irq(&client->dev, client->irq, NULL,
					s6sy761_irq_handler,
					IRQF_TRIGGER_LOW | IRQF_ONESHOT,
					"s6sy761_irq", sdata);
	if (err)
		return err;

	pm_runtime_enable(&client->dev);
	/* Keep touch sensing powered on across DPMS/idle even without rootfs udev rules. */
	pm_runtime_forbid(&client->dev);

	dev_info(&client->dev, "probed devid=0x%04x max=%ux%u event_size=%u irq=%d\n",
		 sdata->devid, max_x, max_y, sdata->event_size, client->irq);

	return 0;
}

static void s6sy761_remove(struct i2c_client *client)
{
	pm_runtime_disable(&client->dev);
}

static int s6sy761_runtime_suspend(struct device *dev)
{
	struct s6sy761_data *sdata = dev_get_drvdata(dev);

	return i2c_smbus_write_byte_data(sdata->client,
				S6SY761_APPLICATION_MODE, S6SY761_APP_SLEEP);
}

static int s6sy761_runtime_resume(struct device *dev)
{
	struct s6sy761_data *sdata = dev_get_drvdata(dev);

	return i2c_smbus_write_byte_data(sdata->client,
				S6SY761_APPLICATION_MODE, S6SY761_APP_NORMAL);
}

static int s6sy761_suspend(struct device *dev)
{
	struct s6sy761_data *sdata = dev_get_drvdata(dev);

	s6sy761_power_off(sdata);

	return 0;
}

static int s6sy761_resume(struct device *dev)
{
	struct s6sy761_data *sdata = dev_get_drvdata(dev);
	int err;

	err = s6sy761_power_on(sdata);
	/*
	 * If the rails stayed up (always-on supplies, or an aborted suspend),
	 * the chip did not reboot and sends no boot-complete event. Accept it
	 * if its application is running.
	 */
	if (err == -ENODEV &&
	    i2c_smbus_read_byte_data(sdata->client, S6SY761_BOOT_STATUS) ==
	    S6SY761_BS_APPLICATION)
		err = i2c_smbus_write_word_data(sdata->client,
						S6SY761_TOUCH_FUNCTION,
						S6SY761_MASK_TOUCH);

	/* balance the disable_irq() in suspend even on failure */
	enable_irq(sdata->client->irq);
	if (err)
		return err;

	guard(mutex)(&sdata->input->mutex);

	if (!input_device_enabled(sdata->input))
		return 0;

	err = i2c_smbus_write_byte(sdata->client, S6SY761_SENSE_ON);

	return err;
}

static const struct dev_pm_ops s6sy761_pm_ops = {
	SYSTEM_SLEEP_PM_OPS(s6sy761_suspend, s6sy761_resume)
	RUNTIME_PM_OPS(s6sy761_runtime_suspend, s6sy761_runtime_resume, NULL)
};

#ifdef CONFIG_OF
static const struct of_device_id s6sy761_of_match[] = {
	{ .compatible = "samsung,s6sy761", },
	{ .compatible = "samsung,s6sy792", },
	{ .compatible = "slsi,slsi_ts", },
	{ },
};
MODULE_DEVICE_TABLE(of, s6sy761_of_match);
#endif

static const struct i2c_device_id s6sy761_id[] = {
	{ .name = "s6sy761" },
	{ }
};
MODULE_DEVICE_TABLE(i2c, s6sy761_id);

static struct i2c_driver s6sy761_driver = {
	.driver = {
		.name = S6SY761_DEV_NAME,
		.dev_groups = s6sy761_sysfs_groups,
		.of_match_table = of_match_ptr(s6sy761_of_match),
		.pm = pm_ptr(&s6sy761_pm_ops),
	},
	.probe = s6sy761_probe,
	.remove = s6sy761_remove,
	.id_table = s6sy761_id,
};

module_i2c_driver(s6sy761_driver);

MODULE_AUTHOR("Andi Shyti <andi.shyti@samsung.com>");
MODULE_DESCRIPTION("Samsung S6SY761 Touch Screen");
MODULE_LICENSE("GPL v2");
