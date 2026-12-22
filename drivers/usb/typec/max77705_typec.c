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
#define USBC_REG_CC_STATUS0	0x0a
#define  CC_PINSTAT		GENMASK(7, 6)
#define  CC_ISTAT		GENMASK(5, 4)
#define  CC_VCNSTAT		BIT(3)
#define  CC_STAT		GENMASK(2, 0)
#define USBC_REG_CC_STATUS1	0x0b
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
#define OPCODE_VDM_SET_REQ		0x48
#define OPCODE_SAMSUNG_FACTORY_TEST	0x54
#define OPCODE_SET_ALTERNATEMODE	0x55
#define OPCODE_SAMSUNG_FW_AUTOIBUS	0x57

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
 */
static int dp_altmode = 1;
module_param(dp_altmode, int, 0644);
MODULE_PARM_DESC(dp_altmode,
		 "DisplayPort alt mode entry as sink + data host: 0 never, 1 only if no USB device showed up (default), 2 always");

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
	bool dp = false;
	int n, i;

	if (d->role != USB_ROLE_HOST || d->ccstat != CC_SINK ||
	    d->altmode_state == 7)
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

	d->altmode_state = 1;
	n = max77705_typec_vdm(d, VDM_HDR(USB_SID_PD, 0, VDM_CMD_DISCOVER_IDENTITY),
			       NULL, 0, rx, ARRAY_SIZE(rx));
	if (n < 0) {
		dev_info(d->dev, "altmode: no Discover Identity reply (%d)\n", n);
		return;
	}
	if (n >= 3)
		dev_info(d->dev, "altmode: partner %04x:%04x\n",
			 rx[0] & 0xffff, rx[2] >> 16);

	d->altmode_state = 2;
	n = max77705_typec_vdm(d, VDM_HDR(USB_SID_PD, 0, VDM_CMD_DISCOVER_SVIDS),
			       NULL, 0, rx, ARRAY_SIZE(rx));
	for (i = 0; i < n; i++)
		if ((rx[i] & 0xffff) == USB_SID_DP || (rx[i] >> 16) == USB_SID_DP)
			dp = true;
	if (!dp) {
		dev_info(d->dev, "altmode: partner has no DisplayPort mode (%d)\n", n);
		return;
	}

	d->altmode_state = 3;
	n = max77705_typec_vdm(d, VDM_HDR(USB_SID_DP, 0, VDM_CMD_DISCOVER_MODES),
			       NULL, 0, rx, ARRAY_SIZE(rx));
	if (n < 1) {
		dev_info(d->dev, "altmode: Discover Modes failed (%d)\n", n);
		return;
	}
	d->dp_mode_vdo = rx[0];

	d->altmode_state = 4;
	n = max77705_typec_vdm(d, VDM_HDR(USB_SID_DP, 1, VDM_CMD_ENTER_MODE),
			       NULL, 0, rx, ARRAY_SIZE(rx));
	if (n < 0) {
		dev_info(d->dev, "altmode: Enter Mode failed (%d)\n", n);
		return;
	}

	d->altmode_state = 5;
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
		d->altmode_state = 6;
		cfg = (pins << 8) | 0x06;	/* UFP_U as UFP_D, DP v1.3 signalling */
		n = max77705_typec_vdm(d, VDM_HDR(USB_SID_DP, 1, VDM_CMD_DP_CONFIGURE),
				       &cfg, 1, rx, ARRAY_SIZE(rx));
		if (n < 0)
			dev_info(d->dev, "altmode: DP Configure failed (%d)\n", n);
	}
	d->altmode_state = 7;
	dev_info(d->dev, "altmode: DisplayPort mode entered (modes %08x, pin %s)\n",
		 d->dp_mode_vdo, pins == DP_PIN_D ? "D" : pins == DP_PIN_C ? "C" : "-");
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

	if (role == USB_ROLE_HOST && d->ccstat == CC_SINK) {
		if (!d->altmode_state) {
			d->altmode_state = 1;
			schedule_delayed_work(&d->altmode_work, msecs_to_jiffies(3000));
		}
	} else {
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
	return 0;
}

static void max77705_typec_update(struct max77705_typec *d, const char *why)
{
	u8 prev_cc = d->ccstat, prev_pd1 = d->pd1;

	mutex_lock(&d->lock);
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
		int sysmsg = rd(d->usbc, USBC_REG_USBC_STATUS2);

		if (sysmsg == SYSMSG_BOOT_WDT || sysmsg == SYSMSG_BOOT_POR) {
			dev_warn(d->dev, "USBC reset (sysmsg=%02x); re-initializing\n",
				 sysmsg);
			mutex_lock(&d->lock);
			max77705_typec_fw_init(d);
			mutex_unlock(&d->lock);
		}
	}

	max77705_typec_update(d, "irq");
	return IRQ_HANDLED;
}

/*
 * Discovery is otherwise only started on the transition into data host + sink,
 * so a partner attached since boot is never asked again. Writing anything here
 * restarts it; dp_altmode still applies.
 */
static ssize_t max77705_typec_retry_write(struct file *file, const char __user *buf,
					  size_t count, loff_t *ppos)
{
	struct max77705_typec *d = file->private_data;
	ssize_t ret = count;

	mutex_lock(&d->lock);
	if (d->role != USB_ROLE_HOST || d->ccstat != CC_SINK)
		ret = -ENODEV;
	else if (d->altmode_state == 7)
		ret = -EALREADY;
	else
		mod_delayed_work(system_wq, &d->altmode_work, 0);
	mutex_unlock(&d->lock);
	return ret;
}

static const struct file_operations max77705_typec_retry_fops = {
	.owner = THIS_MODULE,
	.open = simple_open,
	.write = max77705_typec_retry_write,
};

static int max77705_typec_state_show(struct seq_file *s, void *unused)
{
	struct max77705_typec *d = s->private;

	mutex_lock(&d->lock);
	seq_printf(s, "ccstat %u (%s)\ncc_status0 %02x\ncc_status1 %02x\npd_status0 %02x\npd_status1 %02x\nbc_status %02x\n",
		   d->ccstat, ccstat_names[d->ccstat], d->cc0, d->cc1, d->pd0, d->pd1, d->bc);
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
	cancel_delayed_work_sync(&d->altmode_work);
	max77705_typec_set_vbus(d, false);
	if (d->partner)
		typec_unregister_partner(d->partner);
	typec_unregister_port(d->port);
	typec_switch_put(d->orient_sw);
	usb_role_switch_put(d->sw);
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
};
module_i2c_driver(max77705_typec_driver);

MODULE_DESCRIPTION("MAX77705 USB Type-C / MUIC / PDIC driver");
MODULE_LICENSE("GPL");
