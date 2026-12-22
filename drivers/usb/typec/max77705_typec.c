// SPDX-License-Identifier: GPL-2.0
/*
 * Maxim MAX77705 USB Type-C / MUIC / PDIC driver for Exynos platforms.
 *
 * The MAX77705 runs CC/PD autonomously in its internal firmware. This driver
 * handles PMIC USB-C interrupts, configures the MUIC D+/D- path via the
 * opcode mailbox, updates Type-C orientation on the USB PHY, drives the
 * USB dual-role switch, controls the OTG VBUS boost regulator, and exposes
 * /sys/class/typec/port0.
 */

#include <linux/bitfield.h>
#include <linux/debugfs.h>
#include <linux/delay.h>
#include <linux/i2c.h>
#include <linux/interrupt.h>
#include <linux/module.h>
#include <linux/mutex.h>
#include <linux/of.h>
#include <linux/power_supply.h>
#include <linux/regulator/consumer.h>
#include <linux/unaligned.h>
#include <linux/usb.h>
#include <linux/usb/role.h>
#include <linux/usb/typec.h>
#include <linux/usb/typec_mux.h>
#include <linux/workqueue.h>

#define PMIC_REG_INTSRC		0x22
#define PMIC_REG_INTSRC_MASK	0x23
#define  INTSRC_CHG		BIT(0)
#define  INTSRC_TOP		BIT(1)
#define  INTSRC_FG		BIT(2)
#define  INTSRC_USBC		BIT(3)

#define USBC_I2C_ADDR		0x25
#define USBC_REG_UIC_HW_REV	0x00
#define USBC_REG_UIC_FW_REV	0x01
#define USBC_REG_UIC_INT	0x02
#define  UIC_INT_APCMDRESI	BIT(7)
#define  UIC_INT_SYSMSG		BIT(6)
#define USBC_REG_CC_INT		0x03
#define USBC_REG_PD_INT		0x04
#define USBC_REG_VDM_INT	0x05
#define USBC_REG_USBC_STATUS1	0x06
#define USBC_REG_USBC_STATUS2	0x07
#define  SYSMSG_BOOT_WDT	0x03
#define  SYSMSG_BOOT_POR	0x05
#define USBC_REG_BC_STATUS	0x08
#define  BC_VBUSDET		BIT(7)
#define  BC_CHGTYP		GENMASK(1, 0)
#define  STATUS1_VBADC		GENMASK(7, 4)
#define USBC_REG_CC_STATUS0	0x0a
#define  CC_PINSTAT		GENMASK(7, 6)
#define  CC_ISTAT		GENMASK(5, 4)
#define  CC_VCNSTAT		BIT(3)
#define  CC_STAT		GENMASK(2, 0)
#define USBC_REG_CC_STATUS1	0x0b
#define  CC_CONNSTAT		BIT(1)	/* moisture: 0 dry, 1 water */
#define USBC_REG_PD_STATUS0	0x0c
#define USBC_REG_PD_STATUS1	0x0d
#define  PD_DATAROLE_DFP	BIT(7)
#define  PD_PSRDY		BIT(4)
#define USBC_REG_UIC_INT_M	0x0e
#define USBC_REG_CC_INT_M	0x0f
#define USBC_REG_PD_INT_M	0x10
#define USBC_REG_VDM_INT_M	0x11

#define USBC_REG_AP_DATAOUT0	0x21
#define USBC_REG_AP_DATAOUT32	0x41
#define USBC_REG_AP_DATAIN0	0x51

#define OPCODE_CTRL1_W			0x06
#define  CTRL1_COM_USB			0x09
#define  CTRL1_COM_USB_MANUAL		0x89
#define OPCODE_CURRENT_SRCCAP		0x30
#define OPCODE_SRCCAP_REQUEST		0x32
#define OPCODE_VDM_SET_REQ		0x48
#define OPCODE_SAMSUNG_FACTORY_TEST	0x54
#define OPCODE_SET_ALTERNATEMODE	0x55
#define OPCODE_SAMSUNG_FW_AUTOIBUS	0x57

/* USB PD power data objects */
#define PDO_TYPE			GENMASK(31, 30)
#define  PDO_TYPE_FIXED			0
#define  PDO_TYPE_BATTERY		1
#define  PDO_TYPE_VARIABLE		2
#define  PDO_TYPE_APDO			3
#define PDO_FIXED_VOLT			GENMASK(19, 10)		/* 50 mV */
#define PDO_FIXED_CURR			GENMASK(9, 0)		/* 10 mA */
#define PDO_VAR_MAX_VOLT		GENMASK(29, 20)		/* 50 mV */
#define PDO_APDO_MAX_VOLT		GENMASK(24, 17)		/* 100 mV */
#define PDO_APDO_MIN_VOLT		GENMASK(15, 8)		/* 100 mV */
#define PDO_APDO_CURR			GENMASK(6, 0)		/* 50 mA */

#define MAX77705_MAX_PDO		7
#define SRCCAP_LEN			(2 + 4 * MAX77705_MAX_PDO)

/* Limits from Samsung's kernel and the stock p3s battery device tree */
#define PD_MIN_MV			5000	/* DEFAULT_VOLTAGE */
#define PD_MAX_MV			9000	/* AVAILABLE_VOLTAGE, max_input_voltage */
#define PD_MAX_MA			3000	/* max_input_current */
#define PD_MAX_MW			15000	/* pd_charging_charge_power */

#define CHARGER_PSY_NAME		"max77705-charger"

/* Controller reset, as Samsung's max77705_reset_ic() does it */
#define USBC_REG_SW_RESET		0x80
#define USBC_SW_RESET_CMD		0x0f
#define USBC_SW_RESET_MS		100

/* Automatic reset out of the moisture state */
#define WATER_SETTLE_MS			2000
#define WATER_RESET_INTERVAL		(60 * HZ)
#define WATER_RESET_MAX			3	/* per boot */

struct max77705_srccap {
	int num, sel;			/* PDO positions are 1-based */
	u32 pdo[MAX77705_MAX_PDO];
};

enum max77705_ccstat {
	CC_NO_CONNECTION = 0,
	CC_SINK,
	CC_SOURCE,
	CC_AUDIO_ACCESSORY,
	CC_DEBUG_ACCESSORY,
	CC_ERROR,
	CC_DISABLED,
	CC_RFU,
};

static const char * const ccstat_names[] = {
	"none", "sink", "source", "audio-acc", "debug-acc", "error", "disabled", "rfu",
};

struct max77705_typec {
	struct device *dev;
	struct i2c_client *top;
	struct i2c_client *usbc;
	struct usb_role_switch *sw;
	struct typec_switch *orient_sw;
	struct regulator *vbus;
	struct typec_port *port;
	struct typec_partner *partner;
	struct mutex lock;
	struct dentry *dbg;
	bool vbus_on;
	enum usb_role role;
	enum typec_orientation orient;
	bool orient_synced;
	u8 ccstat, cc0, cc1, pd0, pd1, bc;
	unsigned int irqs;
	struct delayed_work altmode_work;
	u8 altmode_state;	/* last step reached, for debugfs */
	u32 dp_mode_vdo;
	bool pd_raised;		/* charger holds a VBUS ceiling */
	/*
	 * Keep new fields here: the out-of-tree p3s_dp module reads this struct
	 * through a copy of its beginning.
	 */
	bool altmode_armed;	/* discovery was started for this attach */
	u8 altmode_tries;	/* automatic retries used up */
	unsigned int altmode_gen;	/* bumped when the attach is over */
	struct delayed_work water_work;
	bool water;		/* controller reports moisture */
	bool water_armed;	/* water_work may be queued */
	bool shut_down;
	unsigned int water_resets;	/* automatic resets so far */
	unsigned long water_next;	/* earliest next automatic reset */
};

/* Structured VDM header, as the MAX77705 mailbox wants it (little endian). */
#define VDM_HDR(svid, objpos, cmd)	(((u32)(svid) << 16) | BIT(15) | ((objpos) << 8) | (cmd))
#define VDM_CMD_DISCOVER_IDENTITY	1
#define VDM_CMD_DISCOVER_SVIDS		2
#define VDM_CMD_DISCOVER_MODES		3
#define VDM_CMD_ENTER_MODE		4
#define VDM_CMD_DP_STATUS		0x10
#define VDM_CMD_DP_CONFIGURE		0x11
#define VDM_CMDTYPE(hdr)		(((hdr) >> 6) & 3)
#define VDM_CMDTYPE_ACK			1
#define USB_SID_PD			0xff00
#define USB_SID_DP			0xff01
#define DP_PIN_C			BIT(2)
#define DP_PIN_D			BIT(3)

static int rd(struct i2c_client *c, u8 reg)
{
	return i2c_smbus_read_byte_data(c, reg);
}

static int wr(struct i2c_client *c, u8 reg, u8 val)
{
	return i2c_smbus_write_byte_data(c, reg, val);
}

static int max77705_typec_opcode(struct max77705_typec *d, u8 opcode, u8 data)
{
	u8 buf[2] = { opcode, data };
	int ret, i, uic = 0;

	ret = i2c_smbus_write_i2c_block_data(d->usbc, USBC_REG_AP_DATAOUT0, 2, buf);
	if (ret < 0)
		return ret;
	ret = wr(d->usbc, USBC_REG_AP_DATAOUT32, 0x00);
	if (ret < 0)
		return ret;
	for (i = 0; i < 40; i++) {
		usleep_range(2000, 3000);
		uic = rd(d->usbc, USBC_REG_UIC_INT);
		if (uic < 0 || (uic & UIC_INT_APCMDRESI))
			break;
	}
	if (uic < 0)
		return uic;
	if (!(uic & UIC_INT_APCMDRESI))
		return -ETIMEDOUT;

	ret = i2c_smbus_read_i2c_block_data(d->usbc, USBC_REG_AP_DATAIN0, 2, buf);
	if (ret < 0)
		return ret;
	if (buf[0] != opcode)
		return -EIO;
	return buf[1];
}

/*
 * Send one structured VDM to the port partner and fetch the reply.
 * rx gets the reply VDOs (after the VDM header); returns their count or -errno.
 * The firmware answers through the same mailbox once the partner has replied.
 */
static int max77705_typec_vdm(struct max77705_typec *d, u32 hdr, const u32 *vdo,
			      int nvdo, u32 *rx, int rxmax)
{
	u8 tx[2 + 4 * 3] = { OPCODE_VDM_SET_REQ, 0x08 | (1 + nvdo) };
	u8 buf[32];
	int ret, i, try, n;
	u32 rhdr = 0;

	if (nvdo > 2)
		return -EINVAL;
	put_unaligned_le32(hdr, &tx[2]);
	for (i = 0; i < nvdo; i++)
		put_unaligned_le32(vdo[i], &tx[6 + 4 * i]);

	mutex_lock(&d->lock);
	ret = i2c_smbus_write_i2c_block_data(d->usbc, USBC_REG_AP_DATAOUT0,
					     6 + 4 * nvdo, tx);
	if (ret >= 0)
		ret = wr(d->usbc, USBC_REG_AP_DATAOUT32, 0x00);
	for (try = 0; ret >= 0 && try < 5; try++) {
		msleep(200);
		ret = i2c_smbus_read_i2c_block_data(d->usbc, USBC_REG_AP_DATAIN0,
						    sizeof(buf), buf);
		if (ret < 6)
			continue;
		rhdr = get_unaligned_le32(&buf[2]);
		if (buf[0] == OPCODE_VDM_SET_REQ && (rhdr & 0x1f) == (hdr & 0x1f) &&
		    VDM_CMDTYPE(rhdr) != 0)
			break;
		ret = 0;
	}
	mutex_unlock(&d->lock);
	if (ret < 0)
		return ret;
	if (try == 5)
		return -ETIMEDOUT;
	if (VDM_CMDTYPE(rhdr) != VDM_CMDTYPE_ACK)
		return -ECONNREFUSED;
	n = min_t(int, (ret - 6) / 4, rxmax);
	for (i = 0; i < n; i++)
		rx[i] = get_unaligned_le32(&buf[6 + 4 * i]);
	return n;
}

/*
 * Docks such as the Dell WD22TB4 keep their USB hub detached until the host
 * (DFP) has entered an alternate mode. When we are data host but power sink
 * the firmware does not run discovery itself, so do it here: discover, and if
 * the partner offers DisplayPort, enter it and select a pin assignment that
 * keeps USB 3 on two lanes (D), else four-lane DP (C). No DP signal is driven;
 * this only tells the dock which role its lanes have.
 *
 * The same is done as data host + power source (dp_altmode_source), which a
 * replug can end in. Unanswered steps are retried a few times.
 */
static int dp_altmode = 1;
module_param(dp_altmode, int, 0644);
MODULE_PARM_DESC(dp_altmode,
		 "DisplayPort alt mode entry as data host: 0 never, 1 only if no USB device showed up (default), 2 always");

static bool dp_altmode_source = true;
module_param(dp_altmode_source, bool, 0644);
MODULE_PARM_DESC(dp_altmode_source,
		 "Also run DisplayPort alt mode entry as power source (default on)");

static bool water_reset = true;
module_param(water_reset, bool, 0644);
MODULE_PARM_DESC(water_reset,
		 "Reset an idle controller that reports moisture (default on; at most 3 times per boot, 60 s apart)");

static int water_detect = -1;
module_param(water_detect, int, 0644);
MODULE_PARM_DESC(water_detect,
		 "Firmware moisture detection, applied at controller init: -1 leave as is (default), 0 off, 1 on. Off sends the byte Samsung also uses for auto VBUS on");

#define ALTMODE_RETRIES		3
#define ALTMODE_RETRY_MS	1000

/* Data host with a partner attached, whichever way power flows. */
static bool max77705_typec_dp_host(const struct max77705_typec *d,
				   enum usb_role role)
{
	return role == USB_ROLE_HOST &&
	       (d->ccstat == CC_SINK ||
		(d->ccstat == CC_SOURCE && dp_altmode_source));
}

/* Record progress, unless the attach this run belongs to is over. */
static bool max77705_typec_altmode_step(struct max77705_typec *d,
					unsigned int gen, u8 step)
{
	bool current_attach;

	mutex_lock(&d->lock);
	current_attach = gen == d->altmode_gen;
	if (current_attach)
		d->altmode_state = step;
	mutex_unlock(&d->lock);
	return current_attach;
}

static void max77705_typec_altmode_retry(struct max77705_typec *d,
					 unsigned int gen)
{
	mutex_lock(&d->lock);
	if (gen == d->altmode_gen && d->altmode_tries < ALTMODE_RETRIES) {
		d->altmode_tries++;
		dev_info(d->dev, "altmode: retry %u of %d\n",
			 d->altmode_tries, ALTMODE_RETRIES);
		schedule_delayed_work(&d->altmode_work,
				      msecs_to_jiffies(ALTMODE_RETRY_MS));
	}
	mutex_unlock(&d->lock);
}

static int max77705_typec_usb_dev_seen(struct usb_device *udev, void *data)
{
	if (udev->parent)
		*(bool *)data = true;
	return 0;
}

static void max77705_typec_altmode_work(struct work_struct *work)
{
	struct max77705_typec *d = container_of(work, struct max77705_typec,
						altmode_work.work);
	u32 rx[6], cfg, pins;
	bool dp = false, go;
	unsigned int gen;
	int n, i, try;

	mutex_lock(&d->lock);
	gen = d->altmode_gen;
	go = max77705_typec_dp_host(d, d->role) && d->altmode_state != 7;
	mutex_unlock(&d->lock);
	if (!go)
		return;

	if (!dp_altmode)
		return;
	if (dp_altmode == 1) {
		bool seen = false;

		/*
		 * A plain hub or dock enumerates by itself; entering DisplayPort
		 * there only takes lanes away from USB 3.
		 */
		usb_for_each_dev(&seen, max77705_typec_usb_dev_seen);
		if (seen) {
			dev_info(d->dev, "altmode: USB devices present, DisplayPort entry skipped\n");
			return;
		}
	}

	if (!max77705_typec_altmode_step(d, gen, 1))
		return;
	n = max77705_typec_vdm(d, VDM_HDR(USB_SID_PD, 0, VDM_CMD_DISCOVER_IDENTITY),
			       NULL, 0, rx, ARRAY_SIZE(rx));
	if (n < 0) {
		dev_info(d->dev, "altmode: no Discover Identity reply (%d)\n", n);
		goto retry;
	}
	if (n >= 3)
		dev_info(d->dev, "altmode: partner %04x:%04x\n",
			 rx[0] & 0xffff, rx[2] >> 16);

	if (!max77705_typec_altmode_step(d, gen, 2))
		return;
	n = max77705_typec_vdm(d, VDM_HDR(USB_SID_PD, 0, VDM_CMD_DISCOVER_SVIDS),
			       NULL, 0, rx, ARRAY_SIZE(rx));
	for (i = 0; i < n; i++)
		if ((rx[i] & 0xffff) == USB_SID_DP || (rx[i] >> 16) == USB_SID_DP)
			dp = true;
	if (!dp) {
		dev_info(d->dev, "altmode: partner has no DisplayPort mode (%d)\n", n);
		if (n < 0)
			goto retry;
		return;
	}

	if (!max77705_typec_altmode_step(d, gen, 3))
		return;
	n = max77705_typec_vdm(d, VDM_HDR(USB_SID_DP, 0, VDM_CMD_DISCOVER_MODES),
			       NULL, 0, rx, ARRAY_SIZE(rx));
	if (n < 1) {
		dev_info(d->dev, "altmode: Discover Modes failed (%d)\n", n);
		if (n < 0)
			goto retry;
		return;
	}
	d->dp_mode_vdo = rx[0];

	if (!max77705_typec_altmode_step(d, gen, 4))
		return;
	n = max77705_typec_vdm(d, VDM_HDR(USB_SID_DP, 1, VDM_CMD_ENTER_MODE),
			       NULL, 0, rx, ARRAY_SIZE(rx));
	if (n < 0) {
		dev_info(d->dev, "altmode: Enter Mode failed (%d)\n", n);
		goto retry;
	}

	if (!max77705_typec_altmode_step(d, gen, 5))
		return;
	cfg = 0x1;	/* DFP_D connected */
	max77705_typec_vdm(d, VDM_HDR(USB_SID_DP, 1, VDM_CMD_DP_STATUS), &cfg, 1,
			   rx, ARRAY_SIZE(rx));

	pins = ((d->dp_mode_vdo >> 8) | (d->dp_mode_vdo >> 16)) & 0xff;
	if (pins & DP_PIN_D)
		pins = DP_PIN_D;
	else if (pins & DP_PIN_C)
		pins = DP_PIN_C;
	else
		pins = 0;
	if (pins) {
		cfg = (pins << 8) | 0x06;	/* UFP_U as UFP_D, DP v1.3 signalling */
		/* retried on its own: the mode is already entered */
		for (try = 0; ; try++) {
			if (!max77705_typec_altmode_step(d, gen, 6))
				return;
			n = max77705_typec_vdm(d, VDM_HDR(USB_SID_DP, 1,
							  VDM_CMD_DP_CONFIGURE),
					       &cfg, 1, rx, ARRAY_SIZE(rx));
			if (n >= 0 || try == ALTMODE_RETRIES)
				break;
			msleep(ALTMODE_RETRY_MS);
		}
		if (n < 0)
			dev_info(d->dev, "altmode: DP Configure failed (%d)\n", n);
	}
	if (!max77705_typec_altmode_step(d, gen, 7))
		return;
	dev_info(d->dev, "altmode: DisplayPort mode entered (modes %08x, pin %s)\n",
		 d->dp_mode_vdo, pins == DP_PIN_D ? "D" : pins == DP_PIN_C ? "C" : "-");
	return;
retry:
	max77705_typec_altmode_retry(d, gen);
}

static void max77705_typec_fw_init(struct max77705_typec *d)
{
	static const u8 seq[][2] = {
		{ OPCODE_SAMSUNG_FACTORY_TEST, 0x00 },
		{ OPCODE_SAMSUNG_FW_AUTOIBUS, 0x01 },
		{ OPCODE_SET_ALTERNATEMODE, 0x03 },
		{ OPCODE_CTRL1_W, CTRL1_COM_USB },
	};
	int i, ret;

	wr(d->top, PMIC_REG_INTSRC_MASK, INTSRC_CHG | INTSRC_TOP | INTSRC_FG);
	wr(d->usbc, USBC_REG_UIC_INT_M, 0x04);
	wr(d->usbc, USBC_REG_CC_INT_M, 0x20);
	wr(d->usbc, USBC_REG_PD_INT_M, 0x00);
	wr(d->usbc, USBC_REG_VDM_INT_M, 0xff);

	for (i = 0; i < ARRAY_SIZE(seq); i++) {
		ret = max77705_typec_opcode(d, seq[i][0], seq[i][1]);
		if (ret < 0)
			dev_warn(d->dev, "opcode %02x %02x failed: %d\n",
				 seq[i][0], seq[i][1], ret);
		else
			dev_dbg(d->dev, "opcode %02x %02x -> %02x\n",
				seq[i][0], seq[i][1], ret);
	}

	/*
	 * Samsung sends these only from a sysfs test control, never at init,
	 * so nothing is sent unless asked for. The data byte of 0x54 is shared
	 * with the auto VBUS control.
	 */
	if (water_detect == 0 || water_detect == 1) {
		u8 data = water_detect ? 0x03 : 0x02;

		ret = max77705_typec_opcode(d, OPCODE_SAMSUNG_FACTORY_TEST, data);
		if (ret < 0)
			dev_warn(d->dev, "water detect %s failed: %d\n",
				 water_detect ? "on" : "off", ret);
		else
			dev_info(d->dev, "water detect %s requested\n",
				 water_detect ? "on" : "off");
	}
}

/* Caller holds d->lock. */
static bool max77705_typec_sysmsg(struct max77705_typec *d)
{
	int sysmsg = rd(d->usbc, USBC_REG_USBC_STATUS2);

	if (d->shut_down)
		return false;
	if (sysmsg == SYSMSG_BOOT_WDT || sysmsg == SYSMSG_BOOT_POR) {
		dev_warn(d->dev, "USBC reset (sysmsg=%02x); re-initializing\n",
			 sysmsg);
		max77705_typec_fw_init(d);
		return true;
	}
	return false;
}

static void max77705_typec_set_vbus(struct max77705_typec *d, bool on)
{
	int ret;

	if (!d->vbus || d->vbus_on == on)
		return;
	ret = on ? regulator_enable(d->vbus) : regulator_disable(d->vbus);
	if (ret)
		dev_err(d->dev, "VBUS %s failed: %d\n", on ? "on" : "off", ret);
	else
		d->vbus_on = on;
}

static enum typec_orientation max77705_typec_orientation(const struct max77705_typec *d)
{
	switch (FIELD_GET(CC_PINSTAT, d->cc0)) {
	case 1:
		return TYPEC_ORIENTATION_NORMAL;
	case 2:
		return TYPEC_ORIENTATION_REVERSE;
	default:
		if (d->ccstat == CC_SINK || d->ccstat == CC_SOURCE)
			return TYPEC_ORIENTATION_NORMAL;
		return TYPEC_ORIENTATION_NONE;
	}
}

static void max77705_typec_sync_class(struct max77705_typec *d, enum usb_role role,
				      bool source)
{
	bool connected = (d->ccstat == CC_SINK || d->ccstat == CC_SOURCE ||
			  d->ccstat == CC_AUDIO_ACCESSORY || d->ccstat == CC_DEBUG_ACCESSORY);
	enum typec_pwr_opmode opmode = TYPEC_PWR_MODE_USB;

	if (!d->port)
		return;

	typec_set_orientation(d->port, d->orient);
	typec_set_pwr_role(d->port, source ? TYPEC_SOURCE : TYPEC_SINK);
	typec_set_vconn_role(d->port, (d->cc0 & CC_VCNSTAT) ? TYPEC_SOURCE : TYPEC_SINK);
	typec_set_data_role(d->port, role == USB_ROLE_HOST ? TYPEC_HOST : TYPEC_DEVICE);

	if (d->pd1 & PD_PSRDY) {
		opmode = TYPEC_PWR_MODE_PD;
	} else {
		switch (FIELD_GET(CC_ISTAT, d->cc0)) {
		case 2:
			opmode = TYPEC_PWR_MODE_1_5A;
			break;
		case 3:
			opmode = TYPEC_PWR_MODE_3_0A;
			break;
		default:
			opmode = TYPEC_PWR_MODE_USB;
			break;
		}
	}
	typec_set_pwr_opmode(d->port, opmode);

	if (connected && !d->partner) {
		struct typec_partner_desc desc = {
			.usb_pd = !!(d->pd1 & PD_PSRDY),
			.accessory = d->ccstat == CC_AUDIO_ACCESSORY ? TYPEC_ACCESSORY_AUDIO :
				     d->ccstat == CC_DEBUG_ACCESSORY ? TYPEC_ACCESSORY_DEBUG :
				     TYPEC_ACCESSORY_NONE,
		};
		struct typec_partner *p = typec_register_partner(d->port, &desc);

		if (!IS_ERR(p))
			d->partner = p;
	} else if (!connected && d->partner) {
		typec_unregister_partner(d->partner);
		d->partner = NULL;
	}
}

static void max77705_typec_apply(struct max77705_typec *d)
{
	enum usb_role role;
	enum typec_orientation orient;
	bool source = d->ccstat == CC_SOURCE;

	if (d->ccstat == CC_NO_CONNECTION || d->ccstat >= CC_ERROR)
		role = USB_ROLE_NONE;
	else if (d->ccstat == CC_AUDIO_ACCESSORY || d->ccstat == CC_DEBUG_ACCESSORY)
		role = USB_ROLE_NONE;
	else if (d->pd1 & PD_PSRDY)
		role = (d->pd1 & PD_DATAROLE_DFP) ? USB_ROLE_HOST : USB_ROLE_DEVICE;
	else
		role = source ? USB_ROLE_HOST : USB_ROLE_DEVICE;

	orient = max77705_typec_orientation(d);

	if (source)
		max77705_typec_set_vbus(d, true);

	if (!d->orient_synced || orient != d->orient) {
		if (d->orient_sw) {
			int ret = typec_switch_set(d->orient_sw, orient);

			if (ret)
				dev_err(d->dev, "orientation switch -> %d failed: %d\n",
					orient, ret);
		}
		d->orient = orient;
		d->orient_synced = true;
	}

	if (role != d->role) {
		int ret;

		if (role == USB_ROLE_HOST)
			max77705_typec_opcode(d, OPCODE_CTRL1_W, CTRL1_COM_USB_MANUAL);
		ret = usb_role_switch_set_role(d->sw, role);
		if (ret)
			dev_err(d->dev, "role switch -> %d failed: %d\n", role, ret);
		else
			d->role = role;
		if (role != USB_ROLE_HOST)
			max77705_typec_opcode(d, OPCODE_CTRL1_W, CTRL1_COM_USB);
	}

	if (!source)
		max77705_typec_set_vbus(d, false);

	if (max77705_typec_dp_host(d, role)) {
		if (!d->altmode_armed) {
			d->altmode_armed = true;
			d->altmode_tries = 0;
			d->altmode_state = 1;
			mod_delayed_work(system_wq, &d->altmode_work,
					 msecs_to_jiffies(3000));
		}
	} else {
		if (d->altmode_armed) {
			d->altmode_armed = false;
			d->altmode_gen++;
			/* not _sync: the work takes d->lock, which we hold */
			cancel_delayed_work(&d->altmode_work);
		}
		d->altmode_state = 0;
	}

	max77705_typec_sync_class(d, role, source);
}

static int max77705_typec_read_status(struct max77705_typec *d)
{
	int cc0, cc1, pd0, pd1, bc;

	cc0 = rd(d->usbc, USBC_REG_CC_STATUS0);
	cc1 = rd(d->usbc, USBC_REG_CC_STATUS1);
	pd0 = rd(d->usbc, USBC_REG_PD_STATUS0);
	pd1 = rd(d->usbc, USBC_REG_PD_STATUS1);
	bc = rd(d->usbc, USBC_REG_BC_STATUS);
	if (cc0 < 0 || cc1 < 0 || pd0 < 0 || pd1 < 0 || bc < 0)
		return -EIO;
	d->cc0 = cc0;
	d->cc1 = cc1;
	d->pd0 = pd0;
	d->pd1 = pd1;
	d->bc = bc;
	d->ccstat = cc0 & CC_STAT;
	if (!!(cc1 & CC_CONNSTAT) != d->water) {
		d->water = !d->water;
		dev_warn(d->dev, "moisture state %s\n",
			 d->water ? "reported by the controller" : "cleared");
	}
	return 0;
}

/* Queue a reset if the controller sits in the moisture state. Holds d->lock. */
static void max77705_typec_water_check(struct max77705_typec *d)
{
	unsigned long delay = msecs_to_jiffies(WATER_SETTLE_MS);

	if (!water_reset || !d->water_armed || !d->water ||
	    d->ccstat != CC_NO_CONNECTION || d->water_resets >= WATER_RESET_MAX)
		return;
	if (d->water_resets && time_before(jiffies + delay, d->water_next))
		delay = d->water_next - jiffies;
	schedule_delayed_work(&d->water_work, delay);
}

/*
 * Tell the charger driver the highest voltage VBUS may now have, so it can
 * keep the input current within PD_MAX_MW.
 */
static int max77705_typec_charger_vbus(struct max77705_typec *d, int mv)
{
	union power_supply_propval val = { .intval = mv * 1000 };
	struct power_supply *psy = power_supply_get_by_name(CHARGER_PSY_NAME);
	int ret;

	if (!psy)
		return -ENODEV;
	ret = power_supply_set_property(psy, POWER_SUPPLY_PROP_VOLTAGE_MAX, &val);
	power_supply_put(psy);
	if (ret)
		dev_err(d->dev, "charger VBUS ceiling %d mV failed: %d\n", mv, ret);
	return ret;
}

static void max77705_typec_update(struct max77705_typec *d, const char *why)
{
	u8 prev_cc = d->ccstat, prev_pd1 = d->pd1;

	mutex_lock(&d->lock);
	if (d->shut_down)
		goto out;
	if (max77705_typec_read_status(d)) {
		dev_err(d->dev, "status read failed\n");
		goto out;
	}
	if (d->ccstat != prev_cc || ((d->pd1 ^ prev_pd1) & PD_DATAROLE_DFP))
		dev_info(d->dev,
			 "%s: cc=%s pin=%lu rp=%lu vconn=%d dfp=%d psrdy=%d vbus=%d chgtyp=%lu\n",
			 why, ccstat_names[d->ccstat],
			 FIELD_GET(CC_PINSTAT, d->cc0), FIELD_GET(CC_ISTAT, d->cc0),
			 !!(d->cc0 & CC_VCNSTAT), !!(d->pd1 & PD_DATAROLE_DFP),
			 !!(d->pd1 & PD_PSRDY), !!(d->bc & BC_VBUSDET),
			 FIELD_GET(BC_CHGTYP, d->bc));
	max77705_typec_apply(d);
	if (d->pd_raised && d->ccstat != CC_SINK &&
	    !max77705_typec_charger_vbus(d, PD_MIN_MV))
		d->pd_raised = false;
	max77705_typec_water_check(d);
out:
	mutex_unlock(&d->lock);
}

static irqreturn_t max77705_typec_irq(int irq, void *data)
{
	struct max77705_typec *d = data;
	int src, uic, cc, pd, vdm;

	d->irqs++;
	src = rd(d->top, PMIC_REG_INTSRC);
	uic = rd(d->usbc, USBC_REG_UIC_INT);
	cc = rd(d->usbc, USBC_REG_CC_INT);
	pd = rd(d->usbc, USBC_REG_PD_INT);
	vdm = rd(d->usbc, USBC_REG_VDM_INT);
	dev_dbg(d->dev, "irq: src=%02x uic=%02x cc=%02x pd=%02x vdm=%02x\n",
		src, uic, cc, pd, vdm);
	if (src < 0)
		return IRQ_NONE;

	if (uic >= 0 && (uic & UIC_INT_SYSMSG)) {
		mutex_lock(&d->lock);
		max77705_typec_sysmsg(d);
		mutex_unlock(&d->lock);
	}

	max77705_typec_update(d, "irq");
	return IRQ_HANDLED;
}

/*
 * Discovery is otherwise only started on the transition into data host,
 * so a partner attached since boot is never asked again. Writing anything here
 * restarts it; dp_altmode still applies.
 */
static ssize_t max77705_typec_retry_write(struct file *file, const char __user *buf,
					  size_t count, loff_t *ppos)
{
	struct max77705_typec *d = file->private_data;
	ssize_t ret = count;

	mutex_lock(&d->lock);
	if (!max77705_typec_dp_host(d, d->role)) {
		ret = -ENODEV;
	} else if (d->altmode_state == 7) {
		ret = -EALREADY;
	} else {
		d->altmode_armed = true;
		d->altmode_tries = 0;
		mod_delayed_work(system_wq, &d->altmode_work, 0);
	}
	mutex_unlock(&d->lock);
	return ret;
}

static const struct file_operations max77705_typec_retry_fops = {
	.owner = THIS_MODULE,
	.open = simple_open,
	.write = max77705_typec_retry_write,
};

/*
 * The IRQ thread reads the clear-on-read UIC_INT, so keep it out while waiting
 * for a command response. disable_irq() must come before d->lock, which the
 * thread also takes.
 */
static void max77705_typec_pd_begin(struct max77705_typec *d)
{
	if (d->top->irq > 0)
		disable_irq(d->top->irq);
	mutex_lock(&d->lock);
}

static void max77705_typec_pd_end(struct max77705_typec *d)
{
	mutex_unlock(&d->lock);
	if (d->top->irq > 0)
		enable_irq(d->top->irq);
	/* whatever changed meanwhile may have had its interrupt consumed */
	max77705_typec_update(d, "pd");
}

/* One mailbox command and its response. Between pd_begin() and pd_end(). */
static int max77705_typec_mbox(struct max77705_typec *d, const u8 *tx,
			       int txlen, u8 *rx, int rxlen)
{
	int ret, uic, i;

	ret = rd(d->usbc, USBC_REG_UIC_INT);	/* clear a stale response flag */
	if (ret < 0)
		return ret;
	if (ret & UIC_INT_SYSMSG)
		max77705_typec_sysmsg(d);
	ret = i2c_smbus_write_i2c_block_data(d->usbc, USBC_REG_AP_DATAOUT0,
					     txlen, tx);
	if (ret >= 0)
		ret = wr(d->usbc, USBC_REG_AP_DATAOUT32, 0x00);
	if (ret < 0)
		return ret;

	for (i = 0; i < 100; i++) {
		usleep_range(10000, 11000);
		uic = rd(d->usbc, USBC_REG_UIC_INT);
		if (uic < 0)
			return uic;
		if (uic & UIC_INT_SYSMSG)
			max77705_typec_sysmsg(d);
		if (!(uic & UIC_INT_APCMDRESI))
			continue;
		ret = i2c_smbus_read_i2c_block_data(d->usbc, USBC_REG_AP_DATAIN0,
						    rxlen, rx);
		if (ret < 0)
			return ret;
		if (ret == rxlen && rx[0] == tx[0])
			return 0;
	}
	return -ETIMEDOUT;
}

static int max77705_typec_read_srccap(struct max77705_typec *d,
				      struct max77705_srccap *cap)
{
	static const u8 tx[] = { OPCODE_CURRENT_SRCCAP };
	u8 rx[SRCCAP_LEN];
	int ret, i;

	ret = max77705_typec_mbox(d, tx, sizeof(tx), rx, sizeof(rx));
	if (ret)
		return ret;
	cap->num = rx[1] & 0x7;
	cap->sel = (rx[1] >> 3) & 0x7;
	for (i = 0; i < cap->num; i++)
		cap->pdo[i] = get_unaligned_le32(&rx[2 + 4 * i]);
	return 0;
}

static unsigned int max77705_typec_vbadc(struct max77705_typec *d)
{
	int status = rd(d->usbc, USBC_REG_USBC_STATUS1);

	return status < 0 ? 0 : FIELD_GET(STATUS1_VBADC, status);
}

/* VBADC is a range code, not a measurement in volts. */
static const char *max77705_vbadc_name(unsigned int code)
{
	static const char * const names[] = {
		"<3.8V", "3.8-4.5V", "4.5-5.5V", "5.5-6.5V", "6.5-7.5V",
		"7.5-8.5V", "8.5-9.5V", "9.5-10.5V", "10.5-11.5V",
		"11.5-12.5V", ">12.5V",
	};

	return code < ARRAY_SIZE(names) ? names[code] : "unknown";
}

static int max77705_typec_input_limit(void)
{
	union power_supply_propval val;
	struct power_supply *psy = power_supply_get_by_name(CHARGER_PSY_NAME);
	int ret;

	if (!psy)
		return -ENODEV;
	ret = power_supply_get_property(psy, POWER_SUPPLY_PROP_INPUT_CURRENT_LIMIT,
					&val);
	power_supply_put(psy);
	return ret ? ret : val.intval;
}

static void max77705_typec_show_pdo(struct seq_file *s, int pos, u32 pdo)
{
	switch (FIELD_GET(PDO_TYPE, pdo)) {
	case PDO_TYPE_FIXED:
		seq_printf(s, "pdo %d: fixed %lu mV %lu mA", pos,
			   FIELD_GET(PDO_FIXED_VOLT, pdo) * 50,
			   FIELD_GET(PDO_FIXED_CURR, pdo) * 10);
		break;
	case PDO_TYPE_VARIABLE:
		seq_printf(s, "pdo %d: variable %lu-%lu mV %lu mA", pos,
			   FIELD_GET(PDO_FIXED_VOLT, pdo) * 50,
			   FIELD_GET(PDO_VAR_MAX_VOLT, pdo) * 50,
			   FIELD_GET(PDO_FIXED_CURR, pdo) * 10);
		break;
	case PDO_TYPE_BATTERY:
		seq_printf(s, "pdo %d: battery", pos);
		break;
	default:
		seq_printf(s, "pdo %d: apdo %lu-%lu mV %lu mA", pos,
			   FIELD_GET(PDO_APDO_MIN_VOLT, pdo) * 100,
			   FIELD_GET(PDO_APDO_MAX_VOLT, pdo) * 100,
			   FIELD_GET(PDO_APDO_CURR, pdo) * 50);
		break;
	}
	seq_printf(s, " (raw %08x)\n", pdo);
}

static int max77705_typec_srccap_show(struct seq_file *s, void *unused)
{
	struct max77705_typec *d = s->private;
	struct max77705_srccap cap;
	unsigned int vbadc = 0;
	int ret, i;

	max77705_typec_pd_begin(d);
	ret = max77705_typec_read_status(d);
	if (!ret && (d->ccstat != CC_SINK || !(d->pd1 & PD_PSRDY)))
		ret = -ENODATA;
	if (!ret)
		ret = max77705_typec_read_srccap(d, &cap);
	if (!ret)
		vbadc = max77705_typec_vbadc(d);
	max77705_typec_pd_end(d);
	if (ret)
		return ret;

	for (i = 0; i < cap.num; i++)
		max77705_typec_show_pdo(s, i + 1, cap.pdo[i]);
	seq_printf(s, "pdos %d\nselected %d\nvbus_adc %u (%s)\ninput_current_limit_ua %d\n",
		   cap.num, cap.sel, vbadc, max77705_vbadc_name(vbadc),
		   max77705_typec_input_limit());
	return 0;
}
DEFINE_SHOW_ATTRIBUTE(max77705_typec_srccap);

/*
 * Vet the PDO against a fresh capability list, lower the input current limit
 * as the vendor driver does before a change, and ask the firmware for it.
 * Between pd_begin() and pd_end().
 */
static int max77705_typec_request_pdo(struct max77705_typec *d, int pos)
{
	u8 tx[] = { OPCODE_SRCCAP_REQUEST, pos };
	union power_supply_propval val;
	struct max77705_srccap cap;
	struct power_supply *psy;
	int ret, i, mv, ma, old_mv, limit;
	unsigned int vbadc;
	u8 rx[2];

	ret = max77705_typec_read_status(d);
	if (ret)
		return ret;
	if (d->ccstat != CC_SINK || !(d->pd1 & PD_PSRDY))
		return -ENODEV;
	ret = max77705_typec_read_srccap(d, &cap);
	if (ret)
		return ret;
	if (!cap.sel || cap.sel > cap.num)
		return -ENODEV;
	if (pos < 1 || pos > cap.num)
		return -EINVAL;
	/* the vendor driver skips battery PDOs when numbering */
	for (i = 0; i < pos; i++)
		if (FIELD_GET(PDO_TYPE, cap.pdo[i]) == PDO_TYPE_BATTERY)
			return -EOPNOTSUPP;
	if (FIELD_GET(PDO_TYPE, cap.pdo[pos - 1]) != PDO_TYPE_FIXED ||
	    FIELD_GET(PDO_TYPE, cap.pdo[cap.sel - 1]) != PDO_TYPE_FIXED)
		return -EOPNOTSUPP;
	mv = FIELD_GET(PDO_FIXED_VOLT, cap.pdo[pos - 1]) * 50;
	ma = FIELD_GET(PDO_FIXED_CURR, cap.pdo[pos - 1]) * 10;
	old_mv = FIELD_GET(PDO_FIXED_VOLT, cap.pdo[cap.sel - 1]) * 50;
	if (mv < PD_MIN_MV || mv > PD_MAX_MV)
		return -ERANGE;
	ma = min3(ma, PD_MAX_MA, PD_MAX_MW * 1000 / mv);
	if (ma < 500)
		return -ERANGE;
	if (pos == cap.sel)
		return 0;

	psy = power_supply_get_by_name(CHARGER_PSY_NAME);
	if (!psy)
		return -ENODEV;
	ret = max77705_typec_charger_vbus(d, max(mv, old_mv));
	if (ret)
		goto put;
	d->pd_raised = true;
	ret = power_supply_get_property(psy, POWER_SUPPLY_PROP_INPUT_CURRENT_LIMIT,
					&val);
	if (ret)
		goto put;
	limit = val.intval;
	if (limit > ma * 1000) {
		val.intval = ma * 1000;
		ret = power_supply_set_property(psy,
				POWER_SUPPLY_PROP_INPUT_CURRENT_LIMIT, &val);
		if (ret)
			goto put;
	}
	ret = power_supply_get_property(psy, POWER_SUPPLY_PROP_INPUT_CURRENT_LIMIT,
					&val);
	if (ret)
		goto put;
	if (val.intval > ma * 1000) {
		ret = -EIO;
		goto put;
	}

	dev_info(d->dev,
		 "pd: requesting PDO %d (%d mV), was %d (%d mV); input limit %d uA (was %d), VBUS %s\n",
		 pos, mv, cap.sel, old_mv, val.intval, limit,
		 max77705_vbadc_name(max77705_typec_vbadc(d)));
	ret = max77705_typec_mbox(d, tx, sizeof(tx), rx, sizeof(rx));
	if (ret) {
		dev_err(d->dev, "pd: request not acknowledged: %d\n", ret);
		goto put;
	}
	if (rx[1]) {
		dev_warn(d->dev, "pd: request rejected by firmware: %02x\n", rx[1]);
		ret = (rx[1] == 0xfe || rx[1] == 0xff) ? -EAGAIN : -EIO;
		goto put;
	}

	for (i = 0; i < 10; i++) {
		msleep(200);
		ret = max77705_typec_read_status(d);
		if (ret)
			goto put;
		if (d->ccstat != CC_SINK) {
			ret = -ENODEV;
			goto put;
		}
		ret = max77705_typec_read_srccap(d, &cap);
		if (ret)
			goto put;
		if (cap.sel == pos && (d->pd1 & PD_PSRDY))
			break;
	}
	/* let VBUS settle before sampling it */
	msleep(300);
	vbadc = max77705_typec_vbadc(d);
	dev_info(d->dev, "pd: selected PDO %d, VBUS %s, input limit %d uA\n",
		 cap.sel, max77705_vbadc_name(vbadc),
		 max77705_typec_input_limit());
	if (i == 10)
		ret = -ETIMEDOUT;
	else if (mv <= PD_MIN_MV)
		ret = max77705_typec_charger_vbus(d, mv);
put:
	power_supply_put(psy);
	return ret;
}

static ssize_t max77705_typec_pd_request_write(struct file *file,
					       const char __user *buf,
					       size_t count, loff_t *ppos)
{
	struct max77705_typec *d = file->private_data;
	u8 pos;
	int ret;

	ret = kstrtou8_from_user(buf, count, 10, &pos);
	if (ret)
		return ret;
	max77705_typec_pd_begin(d);
	ret = max77705_typec_request_pdo(d, pos);
	max77705_typec_pd_end(d);
	return ret ? ret : count;
}

static const struct file_operations max77705_typec_pd_request_fops = {
	.owner = THIS_MODULE,
	.open = simple_open,
	.write = max77705_typec_pd_request_write,
};

/*
 * Reset the USB-C controller and re-initialize it. Between pd_begin() and
 * pd_end(); the latter reads the state the restarted firmware reports.
 */
static int max77705_typec_reset_ic(struct max77705_typec *d)
{
	int ret, uic;

	if (d->shut_down)
		return -ESHUTDOWN;

	/* the restart forgets the partner, so drop ours first */
	d->ccstat = CC_NO_CONNECTION;
	d->cc0 = 0;
	d->pd1 = 0;
	max77705_typec_apply(d);

	ret = wr(d->usbc, USBC_REG_SW_RESET, USBC_SW_RESET_CMD);
	if (ret < 0) {
		dev_err(d->dev, "USBC reset write failed: %d\n", ret);
		return ret;
	}
	msleep(USBC_SW_RESET_MS);

	/*
	 * Re-initialize here: the mailbox commands that follow would consume
	 * the clear-on-read SYSMSG flag before the IRQ thread sees it.
	 */
	uic = rd(d->usbc, USBC_REG_UIC_INT);
	if (uic < 0)
		dev_warn(d->dev, "no answer after reset: %d\n", uic);
	if (!max77705_typec_sysmsg(d))
		max77705_typec_fw_init(d);
	return 0;
}

static void max77705_typec_water_work(struct work_struct *work)
{
	struct max77705_typec *d = container_of(work, struct max77705_typec,
						water_work.work);

	max77705_typec_pd_begin(d);
	if (water_reset && d->water_armed && !max77705_typec_read_status(d) &&
	    d->water && d->ccstat == CC_NO_CONNECTION &&
	    d->water_resets < WATER_RESET_MAX &&
	    (!d->water_resets || time_after_eq(jiffies, d->water_next))) {
		d->water_resets++;
		d->water_next = jiffies + WATER_RESET_INTERVAL;
		dev_warn(d->dev, "moisture state on an idle port: resetting controller (%u of %d)\n",
			 d->water_resets, WATER_RESET_MAX);
		max77705_typec_reset_ic(d);
	}
	/* queues the next attempt if the state persists */
	max77705_typec_pd_end(d);
}

/* One reset by hand, whatever the state and without counting it. */
static ssize_t max77705_typec_reset_write(struct file *file,
					  const char __user *buf,
					  size_t count, loff_t *ppos)
{
	struct max77705_typec *d = file->private_data;
	int ret;

	max77705_typec_pd_begin(d);
	dev_info(d->dev, "manual controller reset\n");
	ret = max77705_typec_reset_ic(d);
	max77705_typec_pd_end(d);
	return ret ? ret : count;
}

static const struct file_operations max77705_typec_reset_fops = {
	.owner = THIS_MODULE,
	.open = simple_open,
	.write = max77705_typec_reset_write,
};

/* Stop water_work from being queued again, then wait for it. */
static void max77705_typec_water_stop(struct max77705_typec *d)
{
	mutex_lock(&d->lock);
	d->water_armed = false;
	mutex_unlock(&d->lock);
	cancel_delayed_work_sync(&d->water_work);
}

static int max77705_typec_state_show(struct seq_file *s, void *unused)
{
	struct max77705_typec *d = s->private;

	mutex_lock(&d->lock);
	seq_printf(s, "ccstat %u (%s)\ncc_status0 %02x\ncc_status1 %02x\npd_status0 %02x\npd_status1 %02x\nbc_status %02x\n",
		   d->ccstat, ccstat_names[d->ccstat], d->cc0, d->cc1, d->pd0, d->pd1, d->bc);
	seq_printf(s, "water %d\nwater_resets %u\n", d->water, d->water_resets);
	seq_printf(s, "altmode %u dp_modes %08x\n", d->altmode_state, d->dp_mode_vdo);
	seq_printf(s, "role %d\norient %d\nvbus %d\nirqs %u\nintsrc %02x mask %02x\nint_m %02x %02x %02x %02x\n",
		   d->role, d->orient, d->vbus_on, d->irqs,
		   rd(d->top, PMIC_REG_INTSRC), rd(d->top, PMIC_REG_INTSRC_MASK),
		   rd(d->usbc, USBC_REG_UIC_INT_M), rd(d->usbc, USBC_REG_CC_INT_M),
		   rd(d->usbc, USBC_REG_PD_INT_M), rd(d->usbc, USBC_REG_VDM_INT_M));
	mutex_unlock(&d->lock);
	return 0;
}
DEFINE_SHOW_ATTRIBUTE(max77705_typec_state);

static int max77705_typec_probe(struct i2c_client *client)
{
	struct device *dev = &client->dev;
	struct typec_capability cap = {
		.type = TYPEC_PORT_DRP,
		.data = TYPEC_PORT_DRD,
		.revision = 0x0130,
		.pd_revision = 0x0300,
		.prefer_role = TYPEC_NO_PREFERRED_ROLE,
		.accessory = { TYPEC_ACCESSORY_AUDIO, TYPEC_ACCESSORY_DEBUG },
		.orientation_aware = true,
		.fwnode = dev_fwnode(dev),
	};
	struct max77705_typec *d;
	int ret, hw, fw;

	if (!i2c_check_functionality(client->adapter, I2C_FUNC_SMBUS_BYTE_DATA))
		return dev_err_probe(dev, -EOPNOTSUPP, "SMBus byte data required\n");

	d = devm_kzalloc(dev, sizeof(*d), GFP_KERNEL);
	if (!d)
		return -ENOMEM;
	d->dev = dev;
	d->top = client;
	d->role = USB_ROLE_NONE;
	d->orient = TYPEC_ORIENTATION_NONE;
	mutex_init(&d->lock);
	INIT_DELAYED_WORK(&d->altmode_work, max77705_typec_altmode_work);
	INIT_DELAYED_WORK(&d->water_work, max77705_typec_water_work);
	i2c_set_clientdata(client, d);

	d->usbc = devm_i2c_new_dummy_device(dev, client->adapter, USBC_I2C_ADDR);
	if (IS_ERR(d->usbc))
		return dev_err_probe(dev, PTR_ERR(d->usbc), "no USB-C dummy client\n");

	d->sw = usb_role_switch_get(dev);
	if (IS_ERR(d->sw))
		return dev_err_probe(dev, PTR_ERR(d->sw), "no USB role switch\n");

	d->orient_sw = typec_switch_get(dev);
	if (IS_ERR(d->orient_sw)) {
		ret = dev_err_probe(dev, PTR_ERR(d->orient_sw),
				    "failed to get orientation switch\n");
		goto put_sw;
	}

	d->vbus = devm_regulator_get_optional(dev, "vbus");
	if (IS_ERR(d->vbus)) {
		if (PTR_ERR(d->vbus) == -ENODEV) {
			d->vbus = NULL;
			dev_warn(dev, "no vbus-supply: host mode without VBUS\n");
		} else {
			ret = dev_err_probe(dev, PTR_ERR(d->vbus),
					    "failed to get vbus regulator\n");
			goto put_orient_sw;
		}
	}

	hw = rd(d->usbc, USBC_REG_UIC_HW_REV);
	fw = rd(d->usbc, USBC_REG_UIC_FW_REV);
	if (hw < 0 || fw < 0) {
		ret = dev_err_probe(dev, -EIO, "USB-C block not responding\n");
		goto put_orient_sw;
	}

	cap.driver_data = d;
	d->port = typec_register_port(dev, &cap);
	if (IS_ERR(d->port)) {
		ret = PTR_ERR(d->port);
		d->port = NULL;
		goto put_orient_sw;
	}

	max77705_typec_fw_init(d);
	rd(d->usbc, USBC_REG_UIC_INT);
	rd(d->usbc, USBC_REG_CC_INT);
	rd(d->usbc, USBC_REG_PD_INT);
	rd(d->usbc, USBC_REG_VDM_INT);
	d->ccstat = 0xff;
	max77705_typec_update(d, "probe");

	if (client->irq > 0) {
		ret = devm_request_threaded_irq(dev, client->irq, NULL,
						max77705_typec_irq,
						IRQF_ONESHOT, "max77705-typec", d);
		if (ret) {
			dev_err_probe(dev, ret, "irq request failed\n");
			goto unreg_port;
		}
		device_init_wakeup(dev, true);
		if (enable_irq_wake(client->irq))
			dev_warn(dev, "could not mark irq %d as wake source\n",
				 client->irq);
	} else {
		dev_warn(dev, "no interrupt: attach state read once at probe only\n");
	}

	d->dbg = debugfs_create_dir("max77705-typec", NULL);
	debugfs_create_file("state", 0444, d->dbg, d, &max77705_typec_state_fops);
	debugfs_create_file("retry", 0200, d->dbg, d, &max77705_typec_retry_fops);
	debugfs_create_file("srccap", 0400, d->dbg, d, &max77705_typec_srccap_fops);
	debugfs_create_file("pd_request", 0200, d->dbg, d,
			    &max77705_typec_pd_request_fops);
	debugfs_create_file("reset", 0200, d->dbg, d, &max77705_typec_reset_fops);

	/*
	 * Only now that the IRQ is requested may water_work disable it. The
	 * moisture state survives a reboot and may raise no interrupt.
	 */
	mutex_lock(&d->lock);
	d->water_armed = true;
	max77705_typec_water_check(d);
	mutex_unlock(&d->lock);
	dev_info(dev, "MAX77705 USB-C hw %02x fw %02x, irq %d, vbus %s, orient_sw %s\n",
		 hw, fw, client->irq, d->vbus ? "regulator" : "none",
		 d->orient_sw ? "yes" : "none");
	return 0;

unreg_port:
	cancel_delayed_work_sync(&d->altmode_work);
	if (d->partner)
		typec_unregister_partner(d->partner);
	typec_unregister_port(d->port);
put_orient_sw:
	typec_switch_put(d->orient_sw);
put_sw:
	usb_role_switch_put(d->sw);
	return ret;
}

static void max77705_typec_remove(struct i2c_client *client)
{
	struct max77705_typec *d = i2c_get_clientdata(client);

	debugfs_remove_recursive(d->dbg);
	max77705_typec_water_stop(d);
	cancel_delayed_work_sync(&d->altmode_work);
	max77705_typec_set_vbus(d, false);
	if (d->partner)
		typec_unregister_partner(d->partner);
	typec_unregister_port(d->port);
	typec_switch_put(d->orient_sw);
	usb_role_switch_put(d->sw);
}

/*
 * Loosely Samsung's shutdown: a port in DP alt mode or host role gets a reset
 * controller. In the moisture state it is reset only without VBUS.
 */
static void max77705_typec_shutdown(struct i2c_client *client)
{
	struct max77705_typec *d = i2c_get_clientdata(client);
	bool reset;

	max77705_typec_water_stop(d);
	if (client->irq > 0)
		disable_irq(client->irq);
	mutex_lock(&d->lock);
	d->shut_down = true;	/* no more status handling or re-init */
	mutex_unlock(&d->lock);
	cancel_delayed_work_sync(&d->altmode_work);

	mutex_lock(&d->lock);
	if (max77705_typec_read_status(d))
		goto out;
	if (d->water)
		reset = water_reset && !max77705_typec_vbadc(d);
	else
		reset = d->altmode_state || d->role == USB_ROLE_HOST;
	if (!reset)
		goto out;

	max77705_typec_set_vbus(d, false);
	wr(d->usbc, USBC_REG_SW_RESET, USBC_SW_RESET_CMD);
	msleep(USBC_SW_RESET_MS);
	wr(d->usbc, USBC_REG_PD_INT_M, 0xff);
	wr(d->usbc, USBC_REG_CC_INT_M, 0xff);
	wr(d->usbc, USBC_REG_UIC_INT_M, 0xff);
	wr(d->usbc, USBC_REG_VDM_INT_M, 0xff);
	rd(d->usbc, USBC_REG_UIC_INT);
out:
	mutex_unlock(&d->lock);
}

static const struct of_device_id max77705_typec_of_match[] = {
	{ .compatible = "maxim,max77705-typec" },
	{ .compatible = "maxim,max77705_pdic" },
	{ }
};
MODULE_DEVICE_TABLE(of, max77705_typec_of_match);

static struct i2c_driver max77705_typec_driver = {
	.driver = {
		.name = "max77705-typec",
		.of_match_table = max77705_typec_of_match,
	},
	.probe = max77705_typec_probe,
	.remove = max77705_typec_remove,
	.shutdown = max77705_typec_shutdown,
};
module_i2c_driver(max77705_typec_driver);

MODULE_DESCRIPTION("MAX77705 USB Type-C / MUIC / PDIC driver");
MODULE_LICENSE("GPL");
