// SPDX-License-Identifier: GPL-2.0-only
/*
 * MIPI-DSI DCS 0x51 (WRDISBV), display-off/on (0x28/0x29), sleep-in/out
 * (0x10/0x11), DCS readback, and TX journal driver for Exynos 2100 DSIM0.
 *
 * Assumes boot firmware and simpledrm have already initialized DSIM0, DECON0,
 * and the panel (Samsung s6e3had on p3s) in Command Mode. Sends DCS packets
 * inside the inter-frame blanking/StopState window with bounded waits and
 * optional DECON0 HW TE trigger masking for safe BTA/readback and sleep-in.
 */

#include <linux/backlight.h>
#include <linux/clk.h>
#include <linux/debugfs.h>
#include <linux/delay.h>
#include <linux/err.h>
#include <linux/io.h>
#include <linux/iopoll.h>
#include <linux/kstrtox.h>
#include <linux/ktime.h>
#include <linux/module.h>
#include <linux/mutex.h>
#include <linux/of.h>
#include <linux/of_address.h>
#include <linux/platform_device.h>
#include <linux/pm_runtime.h>
#include <linux/seq_file.h>
#include <linux/uaccess.h>
#include <video/mipi_display.h>

#define EXYNOS_DSIM_VERSION			0x0000
#define EXYNOS_DSIM_VERSION_2100		0x02060000

#define EXYNOS_DSIM_MIPI_STATUS			0x0018
#define EXYNOS_DSIM_MIPI_FRM_PROCESSING		BIT(29)

#define EXYNOS_DSIM_DPHY_STATUS			0x001c
#define EXYNOS_DSIM_DPHY_STOPSTATE_ALL		(BIT(8) | GENMASK(3, 0))

#define EXYNOS_DSIM_CLK_CTRL			0x0020
#define EXYNOS_DSIM_CLK_WORDCLK_EN		BIT(17)
#define EXYNOS_DSIM_CLK_ESCCLK_EN		BIT(16)
#define EXYNOS_DSIM_ESC_PRESCALER_MASK		GENMASK(7, 0)

#define EXYNOS_DSIM_ESCMODE			0x002c
#define EXYNOS_DSIM_ESCMODE_CMD_LPDT		BIT(7)
#define EXYNOS_DSIM_ESCMODE_TX_LPDT		BIT(6)

#define EXYNOS_DSIM_CONFIG			0x004c
#define EXYNOS_DSIM_CONFIG_VIDEO_MODE		BIT(18)
#define EXYNOS_DSIM_CONFIG_LANES_MASK		GENMASK(4, 0)

#define EXYNOS_DSIM_INTSRC			0x0050
#define EXYNOS_DSIM_INTSRC_PL_EMPTY		BIT(29)
#define EXYNOS_DSIM_INTSRC_PH_EMPTY		BIT(28)
#define EXYNOS_DSIM_INTSRC_BTA			BIT(25)
#define EXYNOS_DSIM_INTSRC_FRAME_DONE		BIT(24)
#define EXYNOS_DSIM_INTSRC_INVALID_SFR		BIT(23)
#define EXYNOS_DSIM_INTSRC_ABNORMAL_CMD		BIT(22)
#define EXYNOS_DSIM_INTSRC_RX_TIMEOUT		BIT(21)
#define EXYNOS_DSIM_INTSRC_BTA_TIMEOUT		BIT(20)
#define EXYNOS_DSIM_INTSRC_RX_DONE		BIT(18)
#define EXYNOS_DSIM_INTSRC_RX_TE		BIT(17)
#define EXYNOS_DSIM_INTSRC_RX_ACK		BIT(16)
#define EXYNOS_DSIM_INTSRC_RX_ECC_ERR		BIT(15)
#define EXYNOS_DSIM_INTSRC_RX_CRC_ERR		BIT(14)
#define EXYNOS_DSIM_INTSRC_CMD_MASK		(EXYNOS_DSIM_INTSRC_PL_EMPTY | \
						 EXYNOS_DSIM_INTSRC_PH_EMPTY | \
						 EXYNOS_DSIM_INTSRC_INVALID_SFR | \
						 EXYNOS_DSIM_INTSRC_ABNORMAL_CMD)
#define EXYNOS_DSIM_INTSRC_ALL_MASK		0x33ff0000U
#define EXYNOS_DSIM_INTSRC_RX_WAIT_MASK		(EXYNOS_DSIM_INTSRC_RX_DONE | \
						 EXYNOS_DSIM_INTSRC_RX_ACK | \
						 EXYNOS_DSIM_INTSRC_BTA_TIMEOUT | \
						 EXYNOS_DSIM_INTSRC_RX_TIMEOUT | \
						 EXYNOS_DSIM_INTSRC_RX_ECC_ERR | \
						 EXYNOS_DSIM_INTSRC_RX_CRC_ERR)

#define EXYNOS_DSIM_PKTHDR			0x0058
#define EXYNOS_DSIM_PKTHDR_BTA			BIT(24)
#define EXYNOS_DSIM_PAYLOAD			0x005c
#define EXYNOS_DSIM_RXFIFO			0x0060
#define EXYNOS_DSIM_RXFIFO_EMPTY_VAL		0x30800002U

#define EXYNOS_DSIM_FIFOCTRL			0x0068
#define EXYNOS_DSIM_FIFO_EMPTY_RX		BIT(12)
#define EXYNOS_DSIM_FIFO_EMPTY_PH_SFR		BIT(10)
#define EXYNOS_DSIM_FIFO_EMPTY_PL_SFR		BIT(8)
#define EXYNOS_DSIM_FIFO_TX_EMPTY		(EXYNOS_DSIM_FIFO_EMPTY_PH_SFR | \
						 EXYNOS_DSIM_FIFO_EMPTY_PL_SFR)

#define EXYNOS_DSIM_CMD_CONFIG			0x0080
#define EXYNOS_DSIM_CMD_PKT_GO_EN		BIT(16)

#define EXYNOS_DECON_GLOBAL_CON_OFF		0x0020
#define EXYNOS_DECON_HW_TRIG_EN			BIT(0)
#define EXYNOS_DECON_TRIG_MASK			BIT(4)
#define EXYNOS_DECON_TRIG_TE_CNT_OFF		0x0038

#define EXYNOS_DSIM_BL_BLANK_TIMEOUT_MS		50
#define EXYNOS_DSIM_BL_WAKE_FRAME_TIMEOUT_MS	50
#define EXYNOS_DSIM_BL_FRAME_PERIOD_US		16667
#define EXYNOS_DSIM_BL_FIFO_TIMEOUT_US		(2 * EXYNOS_DSIM_BL_FRAME_PERIOD_US + 6666)
#define EXYNOS_DSIM_BL_RX_TIMEOUT_US		50000
#define EXYNOS_DSIM_BL_DEFAULT_MIN		8
#define EXYNOS_DSIM_BL_DEFAULT_MAX		2047
#define EXYNOS_DSIM_BL_DEFAULT_LEVEL		1023
#define EXYNOS_DSIM_BL_VAINT_LOW_MAX		124
#define EXYNOS_DSIM_BL_JOURNAL_LEN		128
#define EXYNOS_DSIM_BL_MAX_RX_WORDS		16
#define EXYNOS_DSIM_BL_MAX_TX_BYTES		256
#define EXYNOS_DSIM_BL_SNAP_BUF_LEN		768

#define EXYNOS_DSIM_KEY1			BIT(0)
#define EXYNOS_DSIM_KEY2			BIT(1)
#define EXYNOS_DSIM_KEY3			BIT(2)

enum exynos_dsim_bl_off_mode {
	DSIM_BL_OFF_28_ONLY = 0,
	DSIM_BL_OFF_KEY_28 = 1,
	DSIM_BL_OFF_28_10 = 2,
	DSIM_BL_OFF_KEY_28_10 = 3,
};

static bool enable = true;
module_param(enable, bool, 0644);
MODULE_PARM_DESC(enable, "Enable DSIM0 DCS backlight writes (default true)");

static int off_mode = DSIM_BL_OFF_KEY_28_10;
module_param(off_mode, int, 0644);
MODULE_PARM_DESC(off_mode,
		 "Blank off/on sequence: 0=0x28/0x29, 1=0x9f+0x28/0x29, 2=0x28+0x10/0x11+0x29, 3=0x9f+0x28+0x10/0x11+0x29 (default 3)");

static bool mask_decon;
module_param(mask_decon, bool, 0644);
MODULE_PARM_DESC(mask_decon,
		 "Mask DECON0 HW TE trigger while panel is blanked (default false)");

static bool wake_reinit = true;
module_param(wake_reinit, bool, 0644);
MODULE_PARM_DESC(wake_reinit,
		 "Reinitialize DSC/PPS and fresh-boot calibration slices on wake from 0x10 sleep-in (default true)");

static bool wake_swreset = true;
module_param(wake_swreset, bool, 0644);
MODULE_PARM_DESC(wake_swreset,
		 "Issue DCS 0x01 soft-reset before DSC/PPS and 0x11 on wake from 0x10 sleep-in (default true)");

static bool wake_diag_retry = true;
module_param(wake_diag_retry, bool, 0644);
MODULE_PARM_DESC(wake_diag_retry,
		 "Retry DCS 0x11 sleep-out once if 0x0F self_diag functionality bit 6 clears (default true)");

static bool bl_sync = true;
module_param(bl_sync, bool, 0644);
MODULE_PARM_DESC(bl_sync,
		 "Wrap DCS 0x51 updates with s6e3had KEY1/KEY2, ELVSS/WRCTRLD/VAINT/IRC/ACL, and 0xF7 0x0F latch (default true)");

static bool read_lp = true;
module_param(read_lp, bool, 0644);
MODULE_PARM_DESC(read_lp, "Use LP CMD_LPDT mode for DCS readback (default true)");

static bool read_tx_lp;
module_param(read_tx_lp, bool, 0644);
MODULE_PARM_DESC(read_tx_lp, "Also set TX_LPDT during LP DCS readback (default false)");

static bool read_pkt_go = true;
module_param(read_pkt_go, bool, 0644);
MODULE_PARM_DESC(read_pkt_go, "Use CMD_PKT_GO_EN bracket during DCS readback (default true)");

static unsigned int read_prescaler;
module_param(read_prescaler, uint, 0644);
MODULE_PARM_DESC(read_prescaler,
		 "Temporary DSIM CLK_CTRL[7:0] prescaler during LP readback (0=keep bootloader)");

struct exynos_dsim_bl_tx_entry {
	u32 seq;
	u64 ktime_ms;
	s32 bl_power;
	s32 brightness;
	u8 want_blank;
	u8 mode;
	char cmd[12];
	u32 hdr;
	u32 payload;
	u32 fifo_pre;
	u32 fifo_post;
	u32 isrc;
	s32 ret;
};

struct exynos_dsim_bl_read_res {
	u8 reg;
	u8 max_len;
	u32 isrc;
	u32 fifo;
	u32 clk_ctrl;
	u32 words[EXYNOS_DSIM_BL_MAX_RX_WORDS];
	u8 word_cnt;
	u8 di;
	u8 ecc_pkt;
	u8 ecc_calc;
	bool ecc_ok;
	u16 err_report;
	u8 data[16];
	u8 data_len;
	int ret;
};

struct exynos_dsim_bl {
	struct device *dev;
	void __iomem *regs;
	void __iomem *decon_regs;
	u32 decon_trig_off;
	bool decon_held_masked;
	struct clk_bulk_data *clks;
	int num_clks;
	struct backlight_device *bd;
	struct dentry *dbg_dir;
	struct mutex lock; /* serializes DSIM0 TX/RX and blank/DBV state */
	u32 min_dbv;
	u32 max_dbv;
	u32 current_dbv;
	bool blanked;
	u8 blank_mode;
	u8 probe_reg;
	u8 probe_len;
	u16 probe_ofs;
	u8 probe_key;
	bool boot_snap_taken;
	u8 snap_buf[EXYNOS_DSIM_BL_SNAP_BUF_LEN];
	bool snap_valid[64];
	struct exynos_dsim_bl_tx_entry journal[EXYNOS_DSIM_BL_JOURNAL_LEN];
	u32 journal_seq;
};

struct exynos_dsim_bl_slice {
	const char *name;
	u8 rd_reg;
	u8 wr_reg;
	u16 ofs;
	u16 len;
	u8 key_mask;
	bool replay;
};

/*
 * Exact s6e3had (unbound3_a3_s0 / AMB681XV01) writable configuration slices from
 * the vendor panel init/BL/FPS/mDNIe sequences, plus read-only state & MTP
 * gamma/ELVSS slices for byte-for-byte wake parity checks.
 */
static const struct exynos_dsim_bl_slice exynos_dsim_bl_slices[] = {
	{ "err_fg_f4",  0xf4, 0xf4, 0x002c,   1, EXYNOS_DSIM_KEY2, true },
	{ "err_fg_ed",  0xed, 0xed, 0x0001,   2, EXYNOS_DSIM_KEY2, true },
	{ "chg_pump",   0xf4, 0xf4, 0x000c,   2, EXYNOS_DSIM_KEY2, true },
	{ "wacom_1",    0xb9, 0xb9, 0x000d,   2, EXYNOS_DSIM_KEY2, true },
	{ "wacom_2",    0xb9, 0xb9, 0x0010,   1, EXYNOS_DSIM_KEY2, true },
	{ "smooth_dim", 0xc2, 0xc2, 0x000d,   1, EXYNOS_DSIM_KEY2, true },
	{ "dia_set",    0x91, 0x91, 0x0067,   1, EXYNOS_DSIM_KEY2, true },
	{ "dia_on",     0x91, 0x91, 0x003e,   1, EXYNOS_DSIM_KEY2, true },
	{ "ffc",        0xc5, 0xc5, 0x0012,   6, EXYNOS_DSIM_KEY2 | EXYNOS_DSIM_KEY3, true },
	{ "mca_1",      0x95, 0x95, 0x0002,   1, EXYNOS_DSIM_KEY2, true },
	{ "mca_2",      0x96, 0x96, 0x0005,   1, EXYNOS_DSIM_KEY2, true },
	{ "gamma_sel",  0xc6, 0xc6, 0x03e3,   1, EXYNOS_DSIM_KEY2, true },
	{ "c2_elvss",   0xc2, 0xc2, 0x0011,   1, EXYNOS_DSIM_KEY2, true },
	{ "c2_sync",    0xc2, 0xc2, 0x000c,   1, EXYNOS_DSIM_KEY2, true },
	{ "c2_hbm",     0xc2, 0xc2, 0x0000,   1, EXYNOS_DSIM_KEY2, true },
	{ "gamma_wr0",  0xc6, 0xc6, 0x03e4,  25, EXYNOS_DSIM_KEY2, true },
	{ "gamma_wr1",  0xc7, 0xc7, 0x0000,  45, EXYNOS_DSIM_KEY2, true },
	{ "aor_onoff",  0xc7, 0xc7, 0x0053,   1, EXYNOS_DSIM_KEY2, true },
	{ "aor_val",    0xc7, 0xc7, 0x0054,   2, EXYNOS_DSIM_KEY2, true },
	{ "vaint",      0xf4, 0xf4, 0x0050,   1, EXYNOS_DSIM_KEY2, true },
	{ "irc_mode",   0x91, 0x91, 0x00c3,   4, EXYNOS_DSIM_KEY2, true },
	{ "tset",       0xb1, 0xb1, 0x000d,   1, EXYNOS_DSIM_KEY2, true },
	{ "acl_set1",   0xc7, 0xc7, 0x0291,   6, EXYNOS_DSIM_KEY2, true },
	{ "acl_set2",   0xc7, 0xc7, 0x029f,   4, EXYNOS_DSIM_KEY2, true },
	{ "lfd_on_1",   0xbd, 0xbd, 0x0000,   1, EXYNOS_DSIM_KEY2, true },
	{ "lfd_frm",    0xbd, 0xbd, 0x0006,   5, EXYNOS_DSIM_KEY2, true },
	{ "lfd_on_2",   0xbd, 0xbd, 0x0017,   1, EXYNOS_DSIM_KEY2, true },
	{ "osc_1",      0xf2, 0xf2, 0x0003,   1, EXYNOS_DSIM_KEY2, true },
	{ "osc_2",      0xf2, 0xf2, 0x0044,   1, EXYNOS_DSIM_KEY2, true },
	{ "te_frm",     0xb9, 0xb9, 0x0000,   5, EXYNOS_DSIM_KEY2, true },
	{ "vfp_hs",     0xf2, 0xf2, 0x0006,   2, EXYNOS_DSIM_KEY2, true },
	{ "vfp_ns",     0xf2, 0xf2, 0x000d,   2, EXYNOS_DSIM_KEY2, true },
	{ "fps",        0x60, 0x60, 0x0000,   2, EXYNOS_DSIM_KEY2, true },
	{ "osc_sel",    0x6a, 0x6a, 0x0034,   1, EXYNOS_DSIM_KEY2, true },
	{ "wrctrld",    0x54, 0x53, 0x0000,   1, 0, true },
	{ "acl_ctrl",   0x56, 0x55, 0x0000,   1, 0, true },
	{ "mdnie_0",    0xdf, 0xdf, 0x0000, 124, EXYNOS_DSIM_KEY2, true },
	{ "mdnie_1",    0xde, 0xde, 0x0000, 196, EXYNOS_DSIM_KEY2, true },
	{ "mdnie_2",    0xdd, 0xdd, 0x0000,  19, EXYNOS_DSIM_KEY2, true },
	/* Read-only status, calibration, and MTP gamma verification slices */
	{ "rddpm",      0x0a, 0x0a, 0x0000,   1, 0, false },
	{ "rdddm",      0x0d, 0x0d, 0x0000,   1, 0, false },
	{ "rddsm",      0x0e, 0x0e, 0x0000,   1, 0, false },
	{ "self_diag",  0x0f, 0x0f, 0x0000,   1, 0, false },
	{ "dsi_err",    0x05, 0x05, 0x0000,   1, 0, false },
	{ "dbv",        0x52, 0x52, 0x0000,   2, 0, false },
	{ "vint_rd",    0xf4, 0xf4, 0x0004,   1, EXYNOS_DSIM_KEY2, false },
	{ "elvss_rd",   0xb5, 0xb5, 0x0000,  23, EXYNOS_DSIM_KEY2, false },
	{ "gamma_mtp",  0xb2, 0xb2, 0x0027,  84, EXYNOS_DSIM_KEY2, false },
	{ "irc_rd",     0x92, 0x92, 0x000a,  33, EXYNOS_DSIM_KEY2, false },
	{ "err_fg_rd",  0xee, 0xee, 0x0000,   1, EXYNOS_DSIM_KEY2, false },
};

static const u8 s6e3had_wqhd_pps[128] = {
	0x11, 0x00, 0x00, 0x89, 0x30, 0x80, 0x0c, 0x80,
	0x05, 0xa0, 0x00, 0x28, 0x02, 0xd0, 0x02, 0xd0,
	0x02, 0x00, 0x02, 0x68, 0x00, 0x20, 0x04, 0x6c,
	0x00, 0x0a, 0x00, 0x0c, 0x02, 0x77, 0x01, 0xe9,
	0x18, 0x00, 0x10, 0xf0, 0x03, 0x0c, 0x20, 0x00,
	0x06, 0x0b, 0x0b, 0x33, 0x0e, 0x1c, 0x2a, 0x38,
	0x46, 0x54, 0x62, 0x69, 0x70, 0x77, 0x79, 0x7b,
	0x7d, 0x7e, 0x01, 0x02, 0x01, 0x00, 0x09, 0x40,
	0x09, 0xbe, 0x19, 0xfc, 0x19, 0xfa, 0x19, 0xf8,
	0x1a, 0x38, 0x1a, 0x78, 0x1a, 0xb6, 0x2a, 0xf6,
	0x2b, 0x34, 0x2b, 0x74, 0x3b, 0x74, 0x6b, 0xf4,
};

static u8 exynos_dsim_bl_calc_ecc(u8 d0, u8 d1, u8 d2)
{
	u32 p = (u32)d0 | ((u32)d1 << 8) | ((u32)d2 << 16);
	static const u32 masks[6] = {
		0x00f12cb7U,
		0x00f2555bU,
		0x00749a6dU,
		0x00b8e38eU,
		0x00df03f0U,
		0x00effc00U,
	};
	u8 ecc = 0;
	int i;

	for (i = 0; i < 6; i++) {
		if (hweight32(p & masks[i]) & 1)
			ecc |= BIT(i);
	}

	return ecc;
}

static bool exynos_dsim_bl_hw_ready(struct exynos_dsim_bl *dsim_bl)
{
	u32 ver, cfg, clk;

	ver = readl(dsim_bl->regs + EXYNOS_DSIM_VERSION);
	if (ver != EXYNOS_DSIM_VERSION_2100) {
		dev_warn_ratelimited(dsim_bl->dev,
				     "unexpected DSIM version 0x%08x\n", ver);
		return false;
	}

	cfg = readl(dsim_bl->regs + EXYNOS_DSIM_CONFIG);
	if ((cfg & EXYNOS_DSIM_CONFIG_VIDEO_MODE) ||
	    !(cfg & EXYNOS_DSIM_CONFIG_LANES_MASK)) {
		dev_warn_ratelimited(dsim_bl->dev,
				     "DSIM0 not active in command mode (CONFIG=0x%08x)\n",
				     cfg);
		return false;
	}

	clk = readl(dsim_bl->regs + EXYNOS_DSIM_CLK_CTRL);
	if ((clk & (EXYNOS_DSIM_CLK_WORDCLK_EN | EXYNOS_DSIM_CLK_ESCCLK_EN)) !=
	    (EXYNOS_DSIM_CLK_WORDCLK_EN | EXYNOS_DSIM_CLK_ESCCLK_EN)) {
		dev_warn_ratelimited(dsim_bl->dev,
				     "DSIM0 clocks not enabled (CLK_CTRL=0x%08x)\n",
				     clk);
		return false;
	}

	return true;
}

static bool exynos_dsim_bl_is_idle(struct exynos_dsim_bl *dsim_bl)
{
	u32 mipi_st = readl(dsim_bl->regs + EXYNOS_DSIM_MIPI_STATUS);
	u32 dphy_st = readl(dsim_bl->regs + EXYNOS_DSIM_DPHY_STATUS);
	u32 fifo_st = readl(dsim_bl->regs + EXYNOS_DSIM_FIFOCTRL);

	return !(mipi_st & EXYNOS_DSIM_MIPI_FRM_PROCESSING) &&
	       (dphy_st & EXYNOS_DSIM_DPHY_STOPSTATE_ALL) == EXYNOS_DSIM_DPHY_STOPSTATE_ALL &&
	       (fifo_st & EXYNOS_DSIM_FIFO_TX_EMPTY) == EXYNOS_DSIM_FIFO_TX_EMPTY;
}

static int exynos_dsim_bl_wait_blanking(struct exynos_dsim_bl *dsim_bl)
{
	ktime_t deadline = ktime_add_ms(ktime_get(), EXYNOS_DSIM_BL_BLANK_TIMEOUT_MS);

	while (ktime_before(ktime_get(), deadline)) {
		if (exynos_dsim_bl_is_idle(dsim_bl))
			return 0;
		usleep_range(50, 150);
	}

	return -ETIMEDOUT;
}

static void exynos_dsim_bl_decon_set_mask(struct exynos_dsim_bl *dsim_bl, bool mask)
{
	u32 trig;

	if (!dsim_bl->decon_regs)
		return;

	trig = readl(dsim_bl->decon_regs + dsim_bl->decon_trig_off);
	if (mask) {
		trig |= EXYNOS_DECON_TRIG_MASK;
	} else {
		if (!(trig & EXYNOS_DECON_HW_TRIG_EN))
			dev_warn_ratelimited(dsim_bl->dev,
					     "DECON0 HW_TRIG_EN cleared (TRIG=0x%08x); restoring BIT(0)\n",
					     trig);
		trig = (trig & ~EXYNOS_DECON_TRIG_MASK) | EXYNOS_DECON_HW_TRIG_EN;
	}
	writel(trig, dsim_bl->decon_regs + dsim_bl->decon_trig_off);
}

static bool exynos_dsim_bl_wait_first_frame(struct exynos_dsim_bl *dsim_bl)
{
	ktime_t deadline;
	u32 te_before, te_now, isrc;

	if (!dsim_bl->decon_regs)
		return false;

	/*
	 * After 0x01 SWRESET + 0x11 sleep-out, let DECON0 transmit at least one
	 * frame into panel GRAM before 0x29 (DISPLAY_ON) so emission never
	 * lights uninitialized post-SWRESET GRAM.
	 */
	writel(EXYNOS_DSIM_INTSRC_FRAME_DONE,
	       dsim_bl->regs + EXYNOS_DSIM_INTSRC);
	te_before = readl(dsim_bl->decon_regs + EXYNOS_DECON_TRIG_TE_CNT_OFF);

	exynos_dsim_bl_decon_set_mask(dsim_bl, false);
	dsim_bl->decon_held_masked = false;

	deadline = ktime_add_ms(ktime_get(),
				EXYNOS_DSIM_BL_WAKE_FRAME_TIMEOUT_MS);
	while (ktime_before(ktime_get(), deadline)) {
		isrc = readl(dsim_bl->regs + EXYNOS_DSIM_INTSRC);
		if (isrc & EXYNOS_DSIM_INTSRC_FRAME_DONE)
			return true;
		usleep_range(500, 1000);
	}

	isrc = readl(dsim_bl->regs + EXYNOS_DSIM_INTSRC);
	if (isrc & EXYNOS_DSIM_INTSRC_FRAME_DONE)
		return true;

	te_now = readl(dsim_bl->decon_regs + EXYNOS_DECON_TRIG_TE_CNT_OFF);
	dev_warn_ratelimited(dsim_bl->dev,
			     "DSIM0 no FRAME_DONE within %u ms after TRIG unmask (TRIG=0x%08x TE=0x%08x->0x%08x MIPI=0x%08x DPHY=0x%08x INTSRC=0x%08x)\n",
			     EXYNOS_DSIM_BL_WAKE_FRAME_TIMEOUT_MS,
			     readl(dsim_bl->decon_regs + dsim_bl->decon_trig_off),
			     te_before, te_now,
			     readl(dsim_bl->regs + EXYNOS_DSIM_MIPI_STATUS),
			     readl(dsim_bl->regs + EXYNOS_DSIM_DPHY_STATUS),
			     isrc);
	return false;
}

static void exynos_dsim_bl_record_tx(struct exynos_dsim_bl *dsim_bl,
				     const char *cmd_name, u32 hdr, u32 payload,
				     u32 fifo_pre, u32 fifo_post, u32 isrc, int ret)
{
	struct exynos_dsim_bl_tx_entry *ent;
	u32 idx = dsim_bl->journal_seq % EXYNOS_DSIM_BL_JOURNAL_LEN;

	ent = &dsim_bl->journal[idx];
	ent->seq = dsim_bl->journal_seq++;
	ent->ktime_ms = div_u64(ktime_to_ns(ktime_get()), 1000000ULL);
	if (dsim_bl->bd) {
		ent->bl_power = dsim_bl->bd->props.power;
		ent->brightness = dsim_bl->bd->props.brightness;
		ent->want_blank = backlight_is_blank(dsim_bl->bd) ||
				  dsim_bl->bd->props.brightness <= 0;
	} else {
		ent->bl_power = -1;
		ent->brightness = -1;
		ent->want_blank = 0;
	}
	ent->mode = (u8)clamp_t(int, READ_ONCE(off_mode), 0, 3);
	strscpy(ent->cmd, cmd_name, sizeof(ent->cmd));
	ent->hdr = hdr;
	ent->payload = payload;
	ent->fifo_pre = fifo_pre;
	ent->fifo_post = fifo_post;
	ent->isrc = isrc;
	ent->ret = ret;
}

static int exynos_dsim_bl_wait_tx_empty(struct exynos_dsim_bl *dsim_bl,
				       u32 *fifo_out)
{
	u32 fifo;
	int ret;

	ret = readl_poll_timeout(dsim_bl->regs + EXYNOS_DSIM_FIFOCTRL, fifo,
				 (fifo & EXYNOS_DSIM_FIFO_TX_EMPTY) ==
				 EXYNOS_DSIM_FIFO_TX_EMPTY,
				 10, EXYNOS_DSIM_BL_FIFO_TIMEOUT_US);
	if (ret) {
		/*
		 * Re-sample once after poll expiry so a drain finishing on the
		 * deadline boundary under active composition is treated as success.
		 */
		fifo = readl(dsim_bl->regs + EXYNOS_DSIM_FIFOCTRL);
		if ((fifo & EXYNOS_DSIM_FIFO_TX_EMPTY) ==
		    EXYNOS_DSIM_FIFO_TX_EMPTY)
			ret = 0;
	}
	if (fifo_out)
		*fifo_out = fifo;

	return ret;
}

static int exynos_dsim_bl_send_raw(struct exynos_dsim_bl *dsim_bl, u32 hdr,
				   const u8 *buf, size_t len,
				   const char *cmd_name)
{
	u32 esc, orig_esc, fifo_pre, fifo, isrc, jpay = 0;
	bool we_masked = false;
	size_t i, w;
	int ret;

	for (i = 0; i < len && i < 4; i++)
		jpay |= (u32)buf[i] << (i * 8);

	if (!exynos_dsim_bl_hw_ready(dsim_bl)) {
		exynos_dsim_bl_record_tx(dsim_bl, cmd_name, hdr, jpay,
					 0, 0, 0, -ENODEV);
		return -ENODEV;
	}

	if (!dsim_bl->decon_held_masked && dsim_bl->decon_regs) {
		exynos_dsim_bl_decon_set_mask(dsim_bl, true);
		dsim_bl->decon_held_masked = true;
		we_masked = true;
	}

	ret = exynos_dsim_bl_wait_blanking(dsim_bl);
	if (ret) {
		dev_warn_ratelimited(dsim_bl->dev,
				     "timed out waiting for DSIM0 blanking window (%s)\n",
				     cmd_name);
		exynos_dsim_bl_record_tx(dsim_bl, cmd_name, hdr, jpay,
					 readl(dsim_bl->regs + EXYNOS_DSIM_FIFOCTRL),
					 0, readl(dsim_bl->regs + EXYNOS_DSIM_INTSRC),
					 ret);
		goto out_unmask;
	}

	fifo_pre = readl(dsim_bl->regs + EXYNOS_DSIM_FIFOCTRL);
	orig_esc = readl(dsim_bl->regs + EXYNOS_DSIM_ESCMODE);
	esc = orig_esc & ~EXYNOS_DSIM_ESCMODE_CMD_LPDT;
	if (esc != orig_esc)
		writel(esc, dsim_bl->regs + EXYNOS_DSIM_ESCMODE);

	writel(EXYNOS_DSIM_INTSRC_CMD_MASK, dsim_bl->regs + EXYNOS_DSIM_INTSRC);

	writel(EXYNOS_DSIM_CMD_PKT_GO_EN, dsim_bl->regs + EXYNOS_DSIM_CMD_CONFIG);
	for (i = 0; i < len; i += 4) {
		w = 0;
		for (fifo = 0; fifo < 4 && i + fifo < len; fifo++)
			w |= (size_t)buf[i + fifo] << (fifo * 8);
		writel((u32)w, dsim_bl->regs + EXYNOS_DSIM_PAYLOAD);
	}
	writel(hdr, dsim_bl->regs + EXYNOS_DSIM_PKTHDR);
	writel(0, dsim_bl->regs + EXYNOS_DSIM_CMD_CONFIG);

	ret = exynos_dsim_bl_wait_tx_empty(dsim_bl, &fifo);
	isrc = readl(dsim_bl->regs + EXYNOS_DSIM_INTSRC);

	if (esc != orig_esc)
		writel(orig_esc, dsim_bl->regs + EXYNOS_DSIM_ESCMODE);

	if (ret) {
		dev_warn_ratelimited(dsim_bl->dev,
				     "DSIM0 FIFO drain timeout (%s, FIFOCTRL=0x%08x INTSRC=0x%08x)\n",
				     cmd_name, fifo, isrc);
		exynos_dsim_bl_record_tx(dsim_bl, cmd_name, hdr, jpay,
					 fifo_pre, fifo, isrc, ret);
		goto out_unmask;
	}

	if (isrc & (EXYNOS_DSIM_INTSRC_ABNORMAL_CMD | EXYNOS_DSIM_INTSRC_INVALID_SFR)) {
		dev_warn_ratelimited(dsim_bl->dev,
				     "DSIM0 %s error (INTSRC=0x%08x)\n",
				     cmd_name, isrc);
		exynos_dsim_bl_record_tx(dsim_bl, cmd_name, hdr, jpay,
					 fifo_pre, fifo, isrc, -EIO);
		ret = -EIO;
		goto out_unmask;
	}

	exynos_dsim_bl_record_tx(dsim_bl, cmd_name, hdr, jpay,
				 fifo_pre, fifo, isrc, 0);
out_unmask:
	if (we_masked) {
		exynos_dsim_bl_decon_set_mask(dsim_bl, false);
		dsim_bl->decon_held_masked = false;
	}
	return ret;
}

static int exynos_dsim_bl_send_dcs_buf(struct exynos_dsim_bl *dsim_bl,
				       const u8 *buf, size_t len,
				       const char *cmd_name)
{
	u32 hdr;

	if (!len || !buf)
		return -EINVAL;

	if (len == 1) {
		hdr = ((u32)buf[0] << 8) | MIPI_DSI_DCS_SHORT_WRITE;
		return exynos_dsim_bl_send_raw(dsim_bl, hdr, NULL, 0, cmd_name);
	}

	hdr = (((u32)len & 0xffffU) << 8) | MIPI_DSI_DCS_LONG_WRITE;
	return exynos_dsim_bl_send_raw(dsim_bl, hdr, buf, len, cmd_name);
}

static int exynos_dsim_bl_send_gpara(struct exynos_dsim_bl *dsim_bl,
				     u8 reg, u16 ofs)
{
	u8 gpara[4];

	if (!ofs)
		return 0;

	gpara[0] = 0xb0;
	gpara[1] = (ofs >> 8) & 0xff;
	gpara[2] = ofs & 0xff;
	gpara[3] = reg;
	return exynos_dsim_bl_send_dcs_buf(dsim_bl, gpara, sizeof(gpara),
					   "DCS 0xB0");
}

static int exynos_dsim_bl_send_reg_ofs(struct exynos_dsim_bl *dsim_bl,
				       u8 reg, u16 ofs,
				       const u8 *data, size_t len,
				       const char *cmd_name)
{
	u8 pkt[EXYNOS_DSIM_BL_MAX_TX_BYTES];
	int ret;

	if (!len || len + 1 > sizeof(pkt))
		return -EINVAL;

	if (ofs) {
		ret = exynos_dsim_bl_send_gpara(dsim_bl, reg, ofs);
		if (ret)
			return ret;
	}

	pkt[0] = reg;
	memcpy(&pkt[1], data, len);
	return exynos_dsim_bl_send_dcs_buf(dsim_bl, pkt, len + 1, cmd_name);
}

static int exynos_dsim_bl_send_dbv(struct exynos_dsim_bl *dsim_bl, u32 dbv)
{
	u8 buf[3] = {
		MIPI_DCS_SET_DISPLAY_BRIGHTNESS,
		(dbv >> 8) & 0x07,
		dbv & 0xff,
	};

	return exynos_dsim_bl_send_dcs_buf(dsim_bl, buf, sizeof(buf), "DCS 0x51");
}

static int exynos_dsim_bl_send_dcs(struct exynos_dsim_bl *dsim_bl, u8 cmd)
{
	const char *cmd_name;

	switch (cmd) {
	case MIPI_DCS_SOFT_RESET:
		cmd_name = "DCS 0x01";
		break;
	case MIPI_DCS_SET_DISPLAY_OFF:
		cmd_name = "DCS 0x28";
		break;
	case MIPI_DCS_SET_DISPLAY_ON:
		cmd_name = "DCS 0x29";
		break;
	case MIPI_DCS_ENTER_SLEEP_MODE:
		cmd_name = "DCS 0x10";
		break;
	case MIPI_DCS_EXIT_SLEEP_MODE:
		cmd_name = "DCS 0x11";
		break;
	default:
		cmd_name = "DCS short";
		break;
	}

	return exynos_dsim_bl_send_dcs_buf(dsim_bl, &cmd, 1, cmd_name);
}

static int exynos_dsim_bl_send_key_one(struct exynos_dsim_bl *dsim_bl,
				       u8 reg, u8 v, const char *cmd_name)
{
	u8 buf[3] = { reg, v, v };

	return exynos_dsim_bl_send_dcs_buf(dsim_bl, buf, sizeof(buf), cmd_name);
}

static int exynos_dsim_bl_set_keys(struct exynos_dsim_bl *dsim_bl,
				   u8 key_mask, bool unlock)
{
	int ret = 0, r;

	if (unlock) {
		if (key_mask & EXYNOS_DSIM_KEY1) {
			r = exynos_dsim_bl_send_key_one(dsim_bl, 0x9f, 0xa5, "KEY1 ON");
			if (r)
				ret = r;
		}
		if (key_mask & EXYNOS_DSIM_KEY2) {
			r = exynos_dsim_bl_send_key_one(dsim_bl, 0xf0, 0x5a, "KEY2 ON");
			if (r)
				ret = r;
		}
		if (key_mask & EXYNOS_DSIM_KEY3) {
			r = exynos_dsim_bl_send_key_one(dsim_bl, 0xfc, 0x5a, "KEY3 ON");
			if (r)
				ret = r;
		}
	} else {
		if (key_mask & EXYNOS_DSIM_KEY3) {
			r = exynos_dsim_bl_send_key_one(dsim_bl, 0xfc, 0xa5, "KEY3 OFF");
			if (r)
				ret = r;
		}
		if (key_mask & EXYNOS_DSIM_KEY2) {
			r = exynos_dsim_bl_send_key_one(dsim_bl, 0xf0, 0xa5, "KEY2 OFF");
			if (r)
				ret = r;
		}
		if (key_mask & EXYNOS_DSIM_KEY1) {
			r = exynos_dsim_bl_send_key_one(dsim_bl, 0x9f, 0x5a, "KEY1 OFF");
			if (r)
				ret = r;
		}
	}

	return ret;
}

static void exynos_dsim_bl_drain_rxfifo(struct exynos_dsim_bl *dsim_bl)
{
	int i;

	for (i = 0; i < 64; i++) {
		if (readl(dsim_bl->regs + EXYNOS_DSIM_FIFOCTRL) & EXYNOS_DSIM_FIFO_EMPTY_RX)
			break;
		if (readl(dsim_bl->regs + EXYNOS_DSIM_RXFIFO) == EXYNOS_DSIM_RXFIFO_EMPTY_VAL)
			break;
	}
}

static void exynos_dsim_bl_parse_rx(struct exynos_dsim_bl_read_res *res)
{
	u32 hdr;
	u16 len, idx, pos;

	if (!res->word_cnt)
		return;

	hdr = res->words[0];
	res->di = hdr & 0x3f;
	res->ecc_pkt = (hdr >> 24) & 0x3f;
	res->ecc_calc = exynos_dsim_bl_calc_ecc(hdr & 0xff, (hdr >> 8) & 0xff,
						(hdr >> 16) & 0xff);
	res->ecc_ok = (res->ecc_pkt == res->ecc_calc);

	switch (res->di) {
	case MIPI_DSI_RX_GENERIC_SHORT_READ_RESPONSE_1BYTE:
	case MIPI_DSI_RX_DCS_SHORT_READ_RESPONSE_1BYTE:
		res->data[0] = (hdr >> 8) & 0xff;
		res->data_len = 1;
		break;
	case MIPI_DSI_RX_GENERIC_SHORT_READ_RESPONSE_2BYTE:
	case MIPI_DSI_RX_DCS_SHORT_READ_RESPONSE_2BYTE:
		res->data[0] = (hdr >> 8) & 0xff;
		res->data[1] = (hdr >> 16) & 0xff;
		res->data_len = 2;
		break;
	case MIPI_DSI_RX_GENERIC_LONG_READ_RESPONSE:
	case MIPI_DSI_RX_DCS_LONG_READ_RESPONSE:
		len = (hdr >> 8) & 0xffff;
		if (len > sizeof(res->data))
			len = sizeof(res->data);
		pos = 0;
		for (idx = 1; idx < res->word_cnt && pos < len; idx++) {
			u32 w = res->words[idx];
			int b;

			for (b = 0; b < 4 && pos < len; b++)
				res->data[pos++] = (w >> (b * 8)) & 0xff;
		}
		res->data_len = pos;
		break;
	case MIPI_DSI_RX_ACKNOWLEDGE_AND_ERROR_REPORT:
		res->err_report = (hdr >> 8) & 0xffff;
		break;
	default:
		break;
	}
}

static void exynos_dsim_bl_read_dcs_ofs_locked(struct exynos_dsim_bl *dsim_bl,
					       u8 reg, u16 ofs, u8 max_len,
					       struct exynos_dsim_bl_read_res *res)
{
	u32 orig_clk, orig_esc, esc, fifo, isrc, hdr;
	bool use_lp = READ_ONCE(read_lp);
	bool use_tx_lp = READ_ONCE(read_tx_lp);
	bool use_pkt_go = READ_ONCE(read_pkt_go);
	unsigned int presc = READ_ONCE(read_prescaler);
	bool we_masked = false;
	int ret;

	memset(res, 0, sizeof(*res));
	res->reg = reg;
	res->max_len = max_len ? max_len : 1;

	if (!exynos_dsim_bl_hw_ready(dsim_bl)) {
		res->ret = -ENODEV;
		return;
	}

	if (!dsim_bl->decon_held_masked) {
		exynos_dsim_bl_decon_set_mask(dsim_bl, true);
		dsim_bl->decon_held_masked = true;
		we_masked = true;
	}

	if (ofs) {
		ret = exynos_dsim_bl_send_gpara(dsim_bl, reg, ofs);
		if (ret) {
			res->ret = ret;
			goto out_unmask;
		}
	}

	ret = exynos_dsim_bl_wait_blanking(dsim_bl);
	if (ret) {
		res->ret = ret;
		goto out_unmask;
	}

	exynos_dsim_bl_drain_rxfifo(dsim_bl);

	orig_clk = readl(dsim_bl->regs + EXYNOS_DSIM_CLK_CTRL);
	orig_esc = readl(dsim_bl->regs + EXYNOS_DSIM_ESCMODE);

	if (presc > 0 && presc <= 255) {
		writel((orig_clk & ~EXYNOS_DSIM_ESC_PRESCALER_MASK) | presc,
		       dsim_bl->regs + EXYNOS_DSIM_CLK_CTRL);
	}
	res->clk_ctrl = readl(dsim_bl->regs + EXYNOS_DSIM_CLK_CTRL);

	esc = orig_esc & ~(EXYNOS_DSIM_ESCMODE_CMD_LPDT | EXYNOS_DSIM_ESCMODE_TX_LPDT);
	if (use_lp)
		esc |= EXYNOS_DSIM_ESCMODE_CMD_LPDT;
	if (use_lp && use_tx_lp)
		esc |= EXYNOS_DSIM_ESCMODE_TX_LPDT;
	if (esc != orig_esc)
		writel(esc, dsim_bl->regs + EXYNOS_DSIM_ESCMODE);

	/* Set Maximum Return Packet Size (0x37) */
	writel(EXYNOS_DSIM_INTSRC_ALL_MASK, dsim_bl->regs + EXYNOS_DSIM_INTSRC);
	hdr = ((u32)res->max_len << 8) | MIPI_DSI_SET_MAXIMUM_RETURN_PACKET_SIZE;
	if (use_pkt_go)
		writel(EXYNOS_DSIM_CMD_PKT_GO_EN, dsim_bl->regs + EXYNOS_DSIM_CMD_CONFIG);
	writel(hdr, dsim_bl->regs + EXYNOS_DSIM_PKTHDR);
	if (use_pkt_go)
		writel(0, dsim_bl->regs + EXYNOS_DSIM_CMD_CONFIG);

	ret = exynos_dsim_bl_wait_tx_empty(dsim_bl, &fifo);
	if (ret) {
		res->fifo = fifo;
		res->isrc = readl(dsim_bl->regs + EXYNOS_DSIM_INTSRC);
		res->ret = ret;
		goto out_restore;
	}

	usleep_range(50, 100);

	/* Issue DCS Read (0x06) with BTA */
	writel(EXYNOS_DSIM_INTSRC_ALL_MASK, dsim_bl->regs + EXYNOS_DSIM_INTSRC);
	hdr = EXYNOS_DSIM_PKTHDR_BTA | ((u32)reg << 8) | MIPI_DSI_DCS_READ;
	if (use_pkt_go)
		writel(EXYNOS_DSIM_CMD_PKT_GO_EN, dsim_bl->regs + EXYNOS_DSIM_CMD_CONFIG);
	writel(hdr, dsim_bl->regs + EXYNOS_DSIM_PKTHDR);
	if (use_pkt_go)
		writel(0, dsim_bl->regs + EXYNOS_DSIM_CMD_CONFIG);

	ret = readl_poll_timeout(dsim_bl->regs + EXYNOS_DSIM_INTSRC, isrc,
				 (isrc & EXYNOS_DSIM_INTSRC_RX_WAIT_MASK) != 0,
				 50, EXYNOS_DSIM_BL_RX_TIMEOUT_US);
	usleep_range(200, 400);

	res->isrc = readl(dsim_bl->regs + EXYNOS_DSIM_INTSRC);
	res->fifo = readl(dsim_bl->regs + EXYNOS_DSIM_FIFOCTRL);

	while (res->word_cnt < EXYNOS_DSIM_BL_MAX_RX_WORDS) {
		u32 f = readl(dsim_bl->regs + EXYNOS_DSIM_FIFOCTRL);
		u32 w;

		if (f & EXYNOS_DSIM_FIFO_EMPTY_RX)
			break;
		w = readl(dsim_bl->regs + EXYNOS_DSIM_RXFIFO);
		if (w == EXYNOS_DSIM_RXFIFO_EMPTY_VAL)
			break;
		res->words[res->word_cnt++] = w;
	}

	if (!res->word_cnt && (res->isrc & EXYNOS_DSIM_INTSRC_RX_DONE)) {
		u32 w = readl(dsim_bl->regs + EXYNOS_DSIM_RXFIFO);

		if (w != EXYNOS_DSIM_RXFIFO_EMPTY_VAL)
			res->words[res->word_cnt++] = w;
	}

	exynos_dsim_bl_parse_rx(res);
	res->ret = ret;

out_restore:
	if (esc != orig_esc)
		writel(orig_esc, dsim_bl->regs + EXYNOS_DSIM_ESCMODE);
	if (presc > 0 && presc <= 255)
		writel(orig_clk, dsim_bl->regs + EXYNOS_DSIM_CLK_CTRL);
out_unmask:
	if (we_masked) {
		exynos_dsim_bl_decon_set_mask(dsim_bl, false);
		dsim_bl->decon_held_masked = false;
	}
}

static void exynos_dsim_bl_read_dcs_locked(struct exynos_dsim_bl *dsim_bl,
					   u8 reg, u8 max_len,
					   struct exynos_dsim_bl_read_res *res)
{
	exynos_dsim_bl_read_dcs_ofs_locked(dsim_bl, reg, 0, max_len, res);
}

static bool exynos_dsim_bl_read_span_locked(struct exynos_dsim_bl *dsim_bl,
					    u8 reg, u16 ofs, u16 len,
					    u8 *out_buf)
{
	struct exynos_dsim_bl_read_res res;
	u16 pos = 0;

	while (pos < len) {
		u8 chunk = (len - pos) > 16 ? 16 : (u8)(len - pos);

		exynos_dsim_bl_read_dcs_ofs_locked(dsim_bl, reg,
						   (u16)(ofs + pos), chunk,
						   &res);
		if (res.ret || !res.ecc_ok || res.err_report ||
		    res.data_len != chunk)
			return false;
		memcpy(out_buf + pos, res.data, chunk);
		pos += chunk;
	}

	return true;
}

static void exynos_dsim_bl_capture_boot_snap_locked(struct exynos_dsim_bl *dsim_bl)
{
	bool we_masked = false;
	size_t i, off = 0;

	if (dsim_bl->boot_snap_taken || dsim_bl->blanked)
		return;
	if (ARRAY_SIZE(exynos_dsim_bl_slices) > ARRAY_SIZE(dsim_bl->snap_valid))
		return;

	if (!dsim_bl->decon_held_masked) {
		exynos_dsim_bl_decon_set_mask(dsim_bl, true);
		dsim_bl->decon_held_masked = true;
		we_masked = true;
	}

	exynos_dsim_bl_set_keys(dsim_bl,
				EXYNOS_DSIM_KEY1 | EXYNOS_DSIM_KEY2 | EXYNOS_DSIM_KEY3,
				true);

	for (i = 0; i < ARRAY_SIZE(exynos_dsim_bl_slices); i++) {
		const struct exynos_dsim_bl_slice *s = &exynos_dsim_bl_slices[i];

		if (off + s->len > sizeof(dsim_bl->snap_buf)) {
			dsim_bl->snap_valid[i] = false;
			continue;
		}
		dsim_bl->snap_valid[i] = exynos_dsim_bl_read_span_locked(
			dsim_bl, s->rd_reg, s->ofs, s->len,
			&dsim_bl->snap_buf[off]);
		off += s->len;
	}

	exynos_dsim_bl_set_keys(dsim_bl,
				EXYNOS_DSIM_KEY1 | EXYNOS_DSIM_KEY2 | EXYNOS_DSIM_KEY3,
				false);

	if (we_masked) {
		exynos_dsim_bl_decon_set_mask(dsim_bl, false);
		dsim_bl->decon_held_masked = false;
	}

	dsim_bl->boot_snap_taken = true;
}

static int exynos_dsim_bl_blank_off(struct exynos_dsim_bl *dsim_bl, int mode)
{
	bool sleep_mode = (mode == DSIM_BL_OFF_28_10 || mode == DSIM_BL_OFF_KEY_28_10);
	bool use_key1 = (mode == DSIM_BL_OFF_KEY_28 || mode == DSIM_BL_OFF_KEY_28_10);
	int ret = 0;
	int r;

	if (use_key1) {
		r = exynos_dsim_bl_set_keys(dsim_bl, EXYNOS_DSIM_KEY1, true);
		if (r)
			ret = r;
	}

	r = exynos_dsim_bl_send_dcs(dsim_bl, MIPI_DCS_SET_DISPLAY_OFF);
	if (r)
		ret = r;

	if (sleep_mode) {
		msleep(20);
		r = exynos_dsim_bl_set_keys(dsim_bl, EXYNOS_DSIM_KEY2, true);
		if (r)
			ret = r;
		r = exynos_dsim_bl_send_dcs(dsim_bl, MIPI_DCS_ENTER_SLEEP_MODE);
		if (r)
			ret = r;
		usleep_range(10000, 12000);
		r = exynos_dsim_bl_set_keys(dsim_bl, EXYNOS_DSIM_KEY2, false);
		if (r)
			ret = r;
	}

	if (use_key1) {
		r = exynos_dsim_bl_set_keys(dsim_bl, EXYNOS_DSIM_KEY1, false);
		if (r)
			ret = r;
	}

	if (sleep_mode)
		msleep(120);

	return ret;
}

static const u8 *exynos_dsim_bl_snap_slice(const struct exynos_dsim_bl *dsim_bl,
					   u8 wr_reg, u16 ofs, u16 len)
{
	size_t i, off = 0;

	if (!dsim_bl->boot_snap_taken)
		return NULL;

	for (i = 0; i < ARRAY_SIZE(exynos_dsim_bl_slices); i++) {
		const struct exynos_dsim_bl_slice *s = &exynos_dsim_bl_slices[i];

		if (s->wr_reg == wr_reg && s->ofs == ofs && s->len == len) {
			if (i < ARRAY_SIZE(dsim_bl->snap_valid) &&
			    dsim_bl->snap_valid[i] &&
			    off + len <= sizeof(dsim_bl->snap_buf))
				return &dsim_bl->snap_buf[off];
			return NULL;
		}
		off += s->len;
	}

	return NULL;
}

/*
 * Match S-Boot (o3_had_default) and vendor s6e3had (unbound3_a3_s0) Normal-mode
 * set_bl sequence: unlock KEY1/KEY2, keep 60NS gamma_sel=0, write 11-bit DBV
 * (0x51), ELVSS (0xC2@0x11), Normal WRCTRLD (0x53, never HBM), DBV-dependent
 * VAINT (0xF4@0x50: 0x00 for DBV<=124 else MTP), IRC (0x91@0xC3), ACL (0x55),
 * and latch with GAMMA_UPDATE_ENABLE (0xF7 0x0F) before relocking keys.
 */
static int exynos_dsim_bl_send_bl_seq(struct exynos_dsim_bl *dsim_bl, u32 dbv)
{
	static const u8 gamma_sel_off[1] = { 0x00 };
	static const u8 irc_def[4] = { 0x61, 0xff, 0x31, 0x00 };
	static const u8 gamma_latch[2] = { 0xf7, 0x0f };
	const u8 *snap;
	u8 elvss = 0x16;
	u8 wrctrld = 0x28;
	u8 vaint_mtp = 0x21;
	u8 vaint;
	u8 acl = 0x02;
	const u8 *irc = irc_def;
	int ret = 0, r;

	if (!READ_ONCE(bl_sync) || !dbv)
		return exynos_dsim_bl_send_dbv(dsim_bl, dbv);

	snap = exynos_dsim_bl_snap_slice(dsim_bl, 0xc2, 0x0011, 1);
	if (snap)
		elvss = snap[0];
	snap = exynos_dsim_bl_snap_slice(dsim_bl, MIPI_DCS_WRITE_CONTROL_DISPLAY,
					 0x0000, 1);
	if (snap)
		wrctrld = snap[0] & ~0xc0;
	snap = exynos_dsim_bl_snap_slice(dsim_bl, 0xf4, 0x0050, 1);
	if (snap)
		vaint_mtp = snap[0];
	snap = exynos_dsim_bl_snap_slice(dsim_bl, 0x91, 0x00c3, 4);
	if (snap)
		irc = snap;
	snap = exynos_dsim_bl_snap_slice(dsim_bl, 0x55, 0x0000, 1);
	if (snap)
		acl = snap[0];

	vaint = dbv <= EXYNOS_DSIM_BL_VAINT_LOW_MAX ? 0x00 : vaint_mtp;

	r = exynos_dsim_bl_set_keys(dsim_bl,
				    EXYNOS_DSIM_KEY1 | EXYNOS_DSIM_KEY2, true);
	if (r)
		ret = r;
	r = exynos_dsim_bl_send_reg_ofs(dsim_bl, 0xc6, 0x03e3,
					gamma_sel_off, sizeof(gamma_sel_off),
					"gamma_sel");
	if (r)
		ret = r;
	r = exynos_dsim_bl_send_dbv(dsim_bl, dbv);
	if (r)
		ret = r;
	r = exynos_dsim_bl_send_reg_ofs(dsim_bl, 0xc2, 0x0011, &elvss, 1,
					"c2_elvss");
	if (r)
		ret = r;
	r = exynos_dsim_bl_send_reg_ofs(dsim_bl, MIPI_DCS_WRITE_CONTROL_DISPLAY,
					0x0000, &wrctrld, 1, "wrctrld");
	if (r)
		ret = r;
	r = exynos_dsim_bl_send_reg_ofs(dsim_bl, 0xf4, 0x0050, &vaint, 1,
					"vaint");
	if (r)
		ret = r;
	r = exynos_dsim_bl_send_reg_ofs(dsim_bl, 0x91, 0x00c3, irc, 4,
					"irc_mode");
	if (r)
		ret = r;
	r = exynos_dsim_bl_send_reg_ofs(dsim_bl, 0x55, 0x0000, &acl, 1,
					"acl_ctrl");
	if (r)
		ret = r;
	r = exynos_dsim_bl_send_dcs_buf(dsim_bl, gamma_latch,
					sizeof(gamma_latch), "DCS 0xF7");
	if (r)
		ret = r;
	r = exynos_dsim_bl_set_keys(dsim_bl,
				    EXYNOS_DSIM_KEY1 | EXYNOS_DSIM_KEY2, false);
	if (r)
		ret = r;

	return ret;
}

static int exynos_dsim_bl_replay_slices(struct exynos_dsim_bl *dsim_bl,
					u32 wake_dbv)
{
	static const u8 err_fg_1_def[1] = { 0x18 };
	static const u8 err_fg_2_def[2] = { 0x40, 0x20 };
	static const u8 chg_pump_def[2] = { 0xc0, 0x56 };
	static const u8 ffc_def[6] = { 0x11, 0x10, 0x50, 0x05, 0x49, 0x23 };
	static const u8 wrctrld_def[1] = { 0x20 };
	static const u8 vaint_low[1] = { 0x00 };
	static const u8 te_on[2] = { MIPI_DCS_SET_TEAR_ON, 0x00 };
	static const u8 caset[5] = { MIPI_DCS_SET_COLUMN_ADDRESS, 0x00, 0x00, 0x05, 0x9f };
	static const u8 paset[5] = { MIPI_DCS_SET_PAGE_ADDRESS, 0x00, 0x00, 0x0c, 0x7f };
	static const u8 scaler[2] = { 0xba, 0x01 };
	static const u8 gamma_latch[2] = { 0xf7, 0x0f };
	size_t i, off = 0;
	int ret = 0, r;

	r = exynos_dsim_bl_send_dcs_buf(dsim_bl, caset, sizeof(caset), "DCS 0x2A");
	if (r)
		ret = r;
	r = exynos_dsim_bl_send_dcs_buf(dsim_bl, paset, sizeof(paset), "DCS 0x2B");
	if (r)
		ret = r;
	r = exynos_dsim_bl_send_dcs_buf(dsim_bl, scaler, sizeof(scaler), "DCS 0xBA");
	if (r)
		ret = r;

	for (i = 0; i < ARRAY_SIZE(exynos_dsim_bl_slices); i++) {
		const struct exynos_dsim_bl_slice *s = &exynos_dsim_bl_slices[i];

		if (s->replay) {
			const u8 *src = NULL;
			u16 len = s->len;

			if (wake_dbv > 0 && wake_dbv <= EXYNOS_DSIM_BL_VAINT_LOW_MAX &&
			    s->wr_reg == 0xf4 && s->ofs == 0x0050 && len == 1) {
				src = vaint_low;
			} else if (dsim_bl->boot_snap_taken &&
				   i < ARRAY_SIZE(dsim_bl->snap_valid) &&
				   dsim_bl->snap_valid[i] &&
				   off + len <= sizeof(dsim_bl->snap_buf)) {
				src = &dsim_bl->snap_buf[off];
			} else if (s->wr_reg == 0xf4 && s->ofs == 0x002c) {
				src = err_fg_1_def;
			} else if (s->wr_reg == 0xed && s->ofs == 0x0001) {
				src = err_fg_2_def;
			} else if (s->wr_reg == 0xf4 && s->ofs == 0x000c) {
				src = chg_pump_def;
			} else if (s->wr_reg == 0xc5 && s->ofs == 0x0012) {
				src = ffc_def;
			} else if (s->wr_reg == MIPI_DCS_WRITE_CONTROL_DISPLAY) {
				src = wrctrld_def;
			}

			if (src) {
				r = exynos_dsim_bl_send_reg_ofs(dsim_bl, s->wr_reg,
								s->ofs, src, len,
								s->name);
				if (r)
					ret = r;
			}
		}
		off += s->len;
	}

	if (wake_dbv > 0) {
		r = exynos_dsim_bl_send_dbv(dsim_bl, wake_dbv);
		if (r)
			ret = r;
	}

	r = exynos_dsim_bl_send_dcs_buf(dsim_bl, gamma_latch, sizeof(gamma_latch),
					"DCS 0xF7");
	if (r)
		ret = r;
	r = exynos_dsim_bl_send_dcs_buf(dsim_bl, te_on, sizeof(te_on),
					"DCS 0x35");
	if (r)
		ret = r;

	return ret;
}

static int exynos_dsim_bl_verify_wake_diag(struct exynos_dsim_bl *dsim_bl,
					   u32 wake_dbv)
{
	struct exynos_dsim_bl_read_res diag;
	int ret = 0, r;

	exynos_dsim_bl_read_dcs_locked(dsim_bl, MIPI_DCS_GET_DIAGNOSTIC_RESULT,
				       1, &diag);
	if (diag.ret || !diag.ecc_ok || diag.err_report || diag.data_len < 1)
		return 0;
	if ((diag.data[0] & 0xc0) == 0xc0)
		return 0;

	/*
	 * s6e3had flips 0x0F bit 6 (0x80 <-> 0xC0) across repeated 0x10->0x11
	 * transitions without a hardware reset; re-issuing 0x11 + slice replay
	 * while DECON0 is masked and before 0x29 restores 0x0F=0xC0 on every wake.
	 */
	r = exynos_dsim_bl_send_dcs(dsim_bl, MIPI_DCS_EXIT_SLEEP_MODE);
	if (r)
		ret = r;
	msleep(120);
	r = exynos_dsim_bl_replay_slices(dsim_bl, wake_dbv);
	if (r)
		ret = r;

	exynos_dsim_bl_read_dcs_locked(dsim_bl, MIPI_DCS_GET_DIAGNOSTIC_RESULT,
				       1, &diag);
	if (!diag.ret && diag.ecc_ok && !diag.err_report &&
	    diag.data_len >= 1 && (diag.data[0] & 0xc0) != 0xc0)
		dev_warn_ratelimited(dsim_bl->dev,
				     "DSIM0 self_diag 0x0F remained 0x%02x after 0x11 re-sync\n",
				     diag.data[0]);

	return ret;
}

static int exynos_dsim_bl_wake_on(struct exynos_dsim_bl *dsim_bl, int mode,
				  u32 wake_dbv)
{
	bool sleep_mode = (mode == DSIM_BL_OFF_28_10 || mode == DSIM_BL_OFF_KEY_28_10);
	bool use_key1 = (mode == DSIM_BL_OFF_KEY_28 || mode == DSIM_BL_OFF_KEY_28_10);
	bool do_reinit = sleep_mode && READ_ONCE(wake_reinit);
	bool we_masked = false;
	u32 pps_hdr;
	int ret = 0;
	int r;

	if (do_reinit && !dsim_bl->decon_held_masked) {
		exynos_dsim_bl_decon_set_mask(dsim_bl, true);
		dsim_bl->decon_held_masked = true;
		we_masked = true;
	}

	/*
	 * Without a hardware LCD_RESET toggle, s6e3had toggles an internal
	 * non-DCS-readable analog/gamma state (+100..130 mA yellow-white tint)
	 * on every 0x10 sleep-in cycle, independent of 0x0F bit 6. Issuing
	 * DCS 0x01 (SWRESET) while still in sleep-in resets the DDIC state
	 * machine before re-unlocking keys, DSC/PPS, 0x11, and slice replay.
	 */
	if (do_reinit && READ_ONCE(wake_swreset)) {
		if (use_key1) {
			r = exynos_dsim_bl_set_keys(dsim_bl, EXYNOS_DSIM_KEY1,
						    true);
			if (r)
				ret = r;
		}
		r = exynos_dsim_bl_send_dcs(dsim_bl, MIPI_DCS_SOFT_RESET);
		if (r)
			ret = r;
		if (use_key1) {
			r = exynos_dsim_bl_set_keys(dsim_bl, EXYNOS_DSIM_KEY1,
						    false);
			if (r)
				ret = r;
		}
		msleep(20);
	}

	if (use_key1) {
		r = exynos_dsim_bl_set_keys(dsim_bl, EXYNOS_DSIM_KEY1, true);
		if (r)
			ret = r;
	}

	if (do_reinit) {
		r = exynos_dsim_bl_set_keys(dsim_bl, EXYNOS_DSIM_KEY2, true);
		if (r)
			ret = r;
		r = exynos_dsim_bl_send_raw(dsim_bl,
					    (0x01U << 8) | MIPI_DSI_COMPRESSION_MODE,
					    NULL, 0, "DSC 0x07");
		if (r)
			ret = r;
		pps_hdr = ((u32)sizeof(s6e3had_wqhd_pps) << 8) |
			  MIPI_DSI_PICTURE_PARAMETER_SET;
		r = exynos_dsim_bl_send_raw(dsim_bl, pps_hdr,
					    s6e3had_wqhd_pps,
					    sizeof(s6e3had_wqhd_pps),
					    "PPS 0x0A");
		if (r)
			ret = r;
		r = exynos_dsim_bl_set_keys(dsim_bl, EXYNOS_DSIM_KEY3, true);
		if (r)
			ret = r;
	}

	if (sleep_mode) {
		r = exynos_dsim_bl_send_dcs(dsim_bl, MIPI_DCS_EXIT_SLEEP_MODE);
		if (r)
			ret = r;
		msleep(120);
	}

	if (do_reinit) {
		r = exynos_dsim_bl_replay_slices(dsim_bl, wake_dbv);
		if (r)
			ret = r;
		if (READ_ONCE(wake_diag_retry)) {
			r = exynos_dsim_bl_verify_wake_diag(dsim_bl, wake_dbv);
			if (r)
				ret = r;
		}
		r = exynos_dsim_bl_set_keys(dsim_bl,
					    EXYNOS_DSIM_KEY2 | EXYNOS_DSIM_KEY3,
					    false);
		if (r)
			ret = r;
	}

	/*
	 * s6e3had gates MIPI_DCS_SET_DISPLAY_ON (0x29) behind KEY1 (0x9F);
	 * keep KEY1 unlocked across wait_first_frame() and 0x29, then lock
	 * it immediately after 0x29 completes.
	 */
	if (do_reinit && we_masked && dsim_bl->decon_regs) {
		exynos_dsim_bl_wait_first_frame(dsim_bl);
		we_masked = false;
	}

	r = exynos_dsim_bl_send_dcs(dsim_bl, MIPI_DCS_SET_DISPLAY_ON);
	if (r)
		ret = r;

	if (use_key1) {
		r = exynos_dsim_bl_set_keys(dsim_bl, EXYNOS_DSIM_KEY1, false);
		if (r)
			ret = r;
	}

	if (we_masked) {
		exynos_dsim_bl_decon_set_mask(dsim_bl, false);
		dsim_bl->decon_held_masked = false;
	}

	return ret;
}

static int exynos_dsim_bl_update_status(struct backlight_device *bd)
{
	struct exynos_dsim_bl *dsim_bl = bl_get_data(bd);
	int brightness = backlight_get_brightness(bd);
	bool want_blank = backlight_is_blank(bd) || brightness <= 0;
	int mode = clamp_t(int, READ_ONCE(off_mode), 0, 3);
	bool hold_decon = READ_ONCE(mask_decon);
	bool skip_dbv = false;
	u32 dbv;
	int disp_ret = 0;
	int dbv_ret = 0;

	mutex_lock(&dsim_bl->lock);

	if (!READ_ONCE(enable))
		goto out_unlock;

	if (want_blank && !dsim_bl->blanked) {
		bool sleep_mode = (mode == DSIM_BL_OFF_28_10 ||
				   mode == DSIM_BL_OFF_KEY_28_10);

		if (sleep_mode) {
			exynos_dsim_bl_capture_boot_snap_locked(dsim_bl);
			dbv_ret = exynos_dsim_bl_send_dbv(dsim_bl, 0);
			if (!dbv_ret)
				dsim_bl->current_dbv = 0;
			skip_dbv = true;
		}
		disp_ret = exynos_dsim_bl_blank_off(dsim_bl, mode);
		dsim_bl->blanked = true;
		dsim_bl->blank_mode = mode;
		if (hold_decon && !dsim_bl->decon_held_masked) {
			exynos_dsim_bl_decon_set_mask(dsim_bl, true);
			dsim_bl->decon_held_masked = true;
		}
	} else if (!want_blank && dsim_bl->blanked) {
		u32 target_dbv = clamp_t(u32, brightness, dsim_bl->min_dbv,
					 dsim_bl->max_dbv);
		bool wake_sleep = (dsim_bl->blank_mode == DSIM_BL_OFF_28_10 ||
				   dsim_bl->blank_mode == DSIM_BL_OFF_KEY_28_10);
		bool latch_in_wake = wake_sleep && READ_ONCE(wake_reinit) &&
				     READ_ONCE(bl_sync);

		disp_ret = exynos_dsim_bl_wake_on(dsim_bl, dsim_bl->blank_mode,
						  latch_in_wake ? target_dbv : 0);
		if (dsim_bl->decon_held_masked) {
			exynos_dsim_bl_decon_set_mask(dsim_bl, false);
			dsim_bl->decon_held_masked = false;
		}
		dsim_bl->blanked = false;
		if (latch_in_wake) {
			if (!disp_ret)
				dsim_bl->current_dbv = target_dbv;
			skip_dbv = true;
		}
	} else if (want_blank && dsim_bl->blanked &&
		   (dsim_bl->blank_mode == DSIM_BL_OFF_28_10 ||
		    dsim_bl->blank_mode == DSIM_BL_OFF_KEY_28_10)) {
		skip_dbv = true;
	}

	if (!skip_dbv) {
		if (want_blank)
			dbv = 0;
		else
			dbv = clamp_t(u32, brightness, dsim_bl->min_dbv,
				      dsim_bl->max_dbv);

		dbv_ret = exynos_dsim_bl_send_bl_seq(dsim_bl, dbv);
		if (!dbv_ret)
			dsim_bl->current_dbv = dbv;
	}

	mutex_unlock(&dsim_bl->lock);
	return dbv_ret ? dbv_ret : disp_ret;

out_unlock:
	mutex_unlock(&dsim_bl->lock);
	return 0;
}

static int exynos_dsim_bl_get_brightness(struct backlight_device *bd)
{
	struct exynos_dsim_bl *dsim_bl = bl_get_data(bd);
	u32 dbv;

	mutex_lock(&dsim_bl->lock);
	dbv = dsim_bl->current_dbv;
	mutex_unlock(&dsim_bl->lock);

	return dbv;
}

static const struct backlight_ops exynos_dsim_bl_ops = {
	.update_status = exynos_dsim_bl_update_status,
	.get_brightness = exynos_dsim_bl_get_brightness,
};

static void exynos_dsim_bl_fmt_res(struct seq_file *m,
				   const struct exynos_dsim_bl_read_res *res)
{
	int i;

	seq_printf(m,
		   "reg=0x%02x ret=%d isrc=0x%08x fifo=0x%08x clk=0x%08x words=%u di=0x%02x ecc=0x%02x/0x%02x(%s) err=0x%04x len=%u data=",
		   res->reg, res->ret, res->isrc, res->fifo, res->clk_ctrl,
		   res->word_cnt, res->di, res->ecc_pkt, res->ecc_calc,
		   res->ecc_ok ? "OK" : "BAD", res->err_report, res->data_len);
	if (!res->data_len) {
		seq_puts(m, "none");
	} else {
		for (i = 0; i < res->data_len; i++)
			seq_printf(m, "%02x", res->data[i]);
	}
	seq_puts(m, " raw=");
	if (!res->word_cnt) {
		seq_puts(m, "none");
	} else {
		for (i = 0; i < res->word_cnt; i++)
			seq_printf(m, "%s0x%08x", i ? "," : "", res->words[i]);
	}
	seq_putc(m, '\n');
}

static int dcs_state_show(struct seq_file *m, void *v)
{
	static const struct {
		u8 reg;
		u8 len;
	} probes[] = {
		{ MIPI_DCS_GET_POWER_MODE, 1 },
		{ MIPI_DCS_GET_DISPLAY_MODE, 1 },
		{ MIPI_DCS_GET_SIGNAL_MODE, 1 },
		{ MIPI_DCS_GET_ERROR_COUNT_ON_DSI, 1 },
		{ MIPI_DCS_GET_DISPLAY_BRIGHTNESS, 2 },
		{ MIPI_DCS_GET_CONTROL_DISPLAY, 1 },
		{ MIPI_DCS_GET_DISPLAY_ID, 3 },
	};
	struct exynos_dsim_bl *dsim_bl = m->private;
	struct exynos_dsim_bl_read_res res;
	u32 global = 0, trig = 0, te_cnt = 0;
	u32 mipi_st, dphy_st, isrc;
	size_t i;

	mutex_lock(&dsim_bl->lock);
	if (dsim_bl->decon_regs) {
		global = readl(dsim_bl->decon_regs + EXYNOS_DECON_GLOBAL_CON_OFF);
		trig = readl(dsim_bl->decon_regs + dsim_bl->decon_trig_off);
		te_cnt = readl(dsim_bl->decon_regs + EXYNOS_DECON_TRIG_TE_CNT_OFF);
	}
	mipi_st = readl(dsim_bl->regs + EXYNOS_DSIM_MIPI_STATUS);
	dphy_st = readl(dsim_bl->regs + EXYNOS_DSIM_DPHY_STATUS);
	isrc = readl(dsim_bl->regs + EXYNOS_DSIM_INTSRC);
	seq_printf(m,
		   "blanked=%u dbv=%u off_mode=%d mask_decon=%u decon_held=%u decon_global=0x%08x decon_trig=0x%08x decon_te=0x%08x dsim_mipi=0x%08x dsim_dphy=0x%08x dsim_isrc=0x%08x lp=%u tx_lp=%u pkt_go=%u presc=%u\n",
		   dsim_bl->blanked, dsim_bl->current_dbv,
		   READ_ONCE(off_mode), READ_ONCE(mask_decon),
		   dsim_bl->decon_held_masked, global, trig, te_cnt,
		   mipi_st, dphy_st, isrc,
		   READ_ONCE(read_lp), READ_ONCE(read_tx_lp),
		   READ_ONCE(read_pkt_go), READ_ONCE(read_prescaler));

	for (i = 0; i < ARRAY_SIZE(probes); i++) {
		exynos_dsim_bl_read_dcs_locked(dsim_bl, probes[i].reg,
					       probes[i].len, &res);
		exynos_dsim_bl_fmt_res(m, &res);
	}
	mutex_unlock(&dsim_bl->lock);

	return 0;
}
DEFINE_SHOW_ATTRIBUTE(dcs_state);

static int dcs_reg_show(struct seq_file *m, void *v)
{
	struct exynos_dsim_bl *dsim_bl = m->private;
	struct exynos_dsim_bl_read_res res;
	bool we_masked = false;

	mutex_lock(&dsim_bl->lock);
	if (dsim_bl->probe_key && !dsim_bl->decon_held_masked) {
		exynos_dsim_bl_decon_set_mask(dsim_bl, true);
		dsim_bl->decon_held_masked = true;
		we_masked = true;
	}
	if (dsim_bl->probe_key)
		exynos_dsim_bl_set_keys(dsim_bl, dsim_bl->probe_key, true);
	exynos_dsim_bl_read_dcs_ofs_locked(dsim_bl, dsim_bl->probe_reg,
					   dsim_bl->probe_ofs,
					   dsim_bl->probe_len, &res);
	if (dsim_bl->probe_key)
		exynos_dsim_bl_set_keys(dsim_bl, dsim_bl->probe_key, false);
	if (we_masked) {
		exynos_dsim_bl_decon_set_mask(dsim_bl, false);
		dsim_bl->decon_held_masked = false;
	}
	exynos_dsim_bl_fmt_res(m, &res);
	mutex_unlock(&dsim_bl->lock);

	return 0;
}

static int dcs_reg_open(struct inode *inode, struct file *file)
{
	return single_open(file, dcs_reg_show, inode->i_private);
}

static ssize_t dcs_reg_write(struct file *file, const char __user *buf,
			     size_t count, loff_t *ppos)
{
	struct exynos_dsim_bl *dsim_bl = file_inode(file)->i_private;
	char kbuf[48];
	unsigned int reg = 0, len = 4, ofs = 0, key = 0;
	int n;

	if (count >= sizeof(kbuf))
		return -EINVAL;
	if (copy_from_user(kbuf, buf, count))
		return -EFAULT;
	kbuf[count] = '\0';

	n = sscanf(kbuf, "%x %u %x %x", &reg, &len, &ofs, &key);
	if (n < 1 || reg > 0xff || len == 0 || len > 16 ||
	    ofs > 0xffff || key > 0x7)
		return -EINVAL;

	mutex_lock(&dsim_bl->lock);
	dsim_bl->probe_reg = (u8)reg;
	dsim_bl->probe_len = (u8)len;
	dsim_bl->probe_ofs = (u16)ofs;
	dsim_bl->probe_key = (u8)key;
	mutex_unlock(&dsim_bl->lock);

	return count;
}

static const struct file_operations dcs_reg_fops = {
	.owner = THIS_MODULE,
	.open = dcs_reg_open,
	.read = seq_read,
	.write = dcs_reg_write,
	.llseek = seq_lseek,
	.release = single_release,
};

static void exynos_dsim_bl_fmt_hex(struct seq_file *m, const u8 *buf, u16 len)
{
	u16 i;

	for (i = 0; i < len; i++)
		seq_printf(m, "%02x", buf[i]);
}

static int dcs_dump_show(struct seq_file *m, void *v)
{
	struct exynos_dsim_bl *dsim_bl = m->private;
	u8 cur_buf[EXYNOS_DSIM_BL_MAX_TX_BYTES];
	unsigned int compared = 0, mismatches = 0;
	bool we_masked = false;
	size_t i, off = 0;

	mutex_lock(&dsim_bl->lock);
	if (!dsim_bl->boot_snap_taken && !dsim_bl->blanked)
		exynos_dsim_bl_capture_boot_snap_locked(dsim_bl);

	if (!dsim_bl->decon_held_masked) {
		exynos_dsim_bl_decon_set_mask(dsim_bl, true);
		dsim_bl->decon_held_masked = true;
		we_masked = true;
	}

	exynos_dsim_bl_set_keys(dsim_bl,
				EXYNOS_DSIM_KEY1 | EXYNOS_DSIM_KEY2 | EXYNOS_DSIM_KEY3,
				true);

	seq_printf(m, "snap_taken=%u wake_reinit=%u blanked=%u dbv=%u slices=%zu\n",
		   dsim_bl->boot_snap_taken, READ_ONCE(wake_reinit),
		   dsim_bl->blanked, dsim_bl->current_dbv,
		   ARRAY_SIZE(exynos_dsim_bl_slices));

	for (i = 0; i < ARRAY_SIZE(exynos_dsim_bl_slices); i++) {
		const struct exynos_dsim_bl_slice *s = &exynos_dsim_bl_slices[i];
		const u8 *boot_ptr = NULL;
		bool cur_ok = false;
		u16 j, diff_idx = 0;
		bool has_diff = false;

		if (dsim_bl->boot_snap_taken &&
		    i < ARRAY_SIZE(dsim_bl->snap_valid) &&
		    dsim_bl->snap_valid[i] &&
		    off + s->len <= sizeof(dsim_bl->snap_buf))
			boot_ptr = &dsim_bl->snap_buf[off];

		if (s->len <= sizeof(cur_buf))
			cur_ok = exynos_dsim_bl_read_span_locked(
				dsim_bl, s->rd_reg, s->ofs, s->len, cur_buf);

		if (boot_ptr && cur_ok) {
			compared++;
			for (j = 0; j < s->len; j++) {
				if (boot_ptr[j] != cur_buf[j]) {
					has_diff = true;
					diff_idx = j;
					mismatches++;
					break;
				}
			}
		}

		seq_printf(m, "%-10s reg=0x%02x ofs=0x%04x len=%3u key=0x%x replay=%u status=",
			   s->name, s->rd_reg, s->ofs, s->len, s->key_mask,
			   s->replay);
		if (!boot_ptr && !cur_ok)
			seq_puts(m, "ERR_BOTH");
		else if (!boot_ptr)
			seq_puts(m, "NO_BOOT");
		else if (!cur_ok)
			seq_puts(m, "CUR_ERR");
		else if (has_diff)
			seq_printf(m, "DIFF@0x%02x(%02x!=%02x)", diff_idx,
				   boot_ptr[diff_idx], cur_buf[diff_idx]);
		else
			seq_puts(m, "MATCH");

		seq_puts(m, " boot=");
		if (boot_ptr)
			exynos_dsim_bl_fmt_hex(m, boot_ptr, s->len);
		else
			seq_puts(m, "none");

		seq_puts(m, " cur=");
		if (cur_ok)
			exynos_dsim_bl_fmt_hex(m, cur_buf, s->len);
		else
			seq_puts(m, "none");
		seq_putc(m, '\n');

		off += s->len;
	}

	seq_printf(m, "summary compared=%u mismatches=%u\n",
		   compared, mismatches);

	exynos_dsim_bl_set_keys(dsim_bl,
				EXYNOS_DSIM_KEY1 | EXYNOS_DSIM_KEY2 | EXYNOS_DSIM_KEY3,
				false);
	if (we_masked) {
		exynos_dsim_bl_decon_set_mask(dsim_bl, false);
		dsim_bl->decon_held_masked = false;
	}
	mutex_unlock(&dsim_bl->lock);

	return 0;
}
DEFINE_SHOW_ATTRIBUTE(dcs_dump);

static int tx_journal_show(struct seq_file *m, void *v)
{
	struct exynos_dsim_bl *dsim_bl = m->private;
	u32 total, start, i;

	mutex_lock(&dsim_bl->lock);
	total = dsim_bl->journal_seq;
	start = total > EXYNOS_DSIM_BL_JOURNAL_LEN ?
		total - EXYNOS_DSIM_BL_JOURNAL_LEN : 0;

	seq_printf(m, "total=%u\n", total);
	for (i = start; i < total; i++) {
		const struct exynos_dsim_bl_tx_entry *ent =
			&dsim_bl->journal[i % EXYNOS_DSIM_BL_JOURNAL_LEN];

		seq_printf(m,
			   "seq=%u t_ms=%llu bl_power=%d br=%d blank=%u mode=%u cmd=%s hdr=0x%08x payload=0x%08x fifo_pre=0x%08x fifo_post=0x%08x isrc=0x%08x ret=%d\n",
			   ent->seq, ent->ktime_ms, ent->bl_power, ent->brightness,
			   ent->want_blank, ent->mode, ent->cmd, ent->hdr,
			   ent->payload, ent->fifo_pre, ent->fifo_post,
			   ent->isrc, ent->ret);
	}
	mutex_unlock(&dsim_bl->lock);

	return 0;
}
DEFINE_SHOW_ATTRIBUTE(tx_journal);

static void exynos_dsim_bl_map_decon(struct exynos_dsim_bl *dsim_bl)
{
	struct device_node *fb_np;
	u32 vals[3];
	phys_addr_t phys;

	fb_np = of_find_compatible_node(NULL, NULL, "simple-framebuffer");
	if (!fb_np)
		return;

	if (!of_property_read_u32_array(fb_np, "samsung,decon-trig", vals, 3) &&
	    vals[2] < 0x100) {
		phys = ((phys_addr_t)vals[0] << 32) | vals[1];
		dsim_bl->decon_regs = devm_ioremap(dsim_bl->dev, phys, 0x100);
		if (dsim_bl->decon_regs)
			dsim_bl->decon_trig_off = vals[2];
	}

	of_node_put(fb_np);
}

static int exynos_dsim_bl_probe(struct platform_device *pdev)
{
	struct device *dev = &pdev->dev;
	struct backlight_properties props = {};
	struct exynos_dsim_bl *dsim_bl;
	u32 def_level = EXYNOS_DSIM_BL_DEFAULT_LEVEL;
	int ret;

	dsim_bl = devm_kzalloc(dev, sizeof(*dsim_bl), GFP_KERNEL);
	if (!dsim_bl)
		return -ENOMEM;

	dsim_bl->dev = dev;
	dsim_bl->probe_reg = MIPI_DCS_GET_POWER_MODE;
	dsim_bl->probe_len = 4;
	mutex_init(&dsim_bl->lock);
	platform_set_drvdata(pdev, dsim_bl);

	dsim_bl->regs = devm_platform_ioremap_resource(pdev, 0);
	if (IS_ERR(dsim_bl->regs))
		return PTR_ERR(dsim_bl->regs);

	exynos_dsim_bl_map_decon(dsim_bl);

	dsim_bl->num_clks = devm_clk_bulk_get_all_enabled(dev, &dsim_bl->clks);
	if (dsim_bl->num_clks < 0)
		return dev_err_probe(dev, dsim_bl->num_clks,
				     "failed to enable DSIM0 clocks\n");

	ret = devm_pm_runtime_enable(dev);
	if (ret)
		return ret;

	ret = pm_runtime_resume_and_get(dev);
	if (ret < 0)
		return dev_err_probe(dev, ret, "failed to get DSIM0 runtime PM\n");

	if (!exynos_dsim_bl_hw_ready(dsim_bl)) {
		ret = -ENODEV;
		goto err_pm;
	}

	dsim_bl->min_dbv = EXYNOS_DSIM_BL_DEFAULT_MIN;
	dsim_bl->max_dbv = EXYNOS_DSIM_BL_DEFAULT_MAX;
	of_property_read_u32(dev->of_node, "min-brightness", &dsim_bl->min_dbv);
	of_property_read_u32(dev->of_node, "max-brightness", &dsim_bl->max_dbv);
	of_property_read_u32(dev->of_node, "default-brightness-level", &def_level);

	if (dsim_bl->min_dbv > dsim_bl->max_dbv || dsim_bl->max_dbv > 0x07ff) {
		ret = -EINVAL;
		goto err_pm;
	}

	def_level = clamp_t(u32, def_level, dsim_bl->min_dbv, dsim_bl->max_dbv);
	dsim_bl->current_dbv = def_level;
	dsim_bl->blank_mode = (u8)clamp_t(int, READ_ONCE(off_mode), 0, 3);

	props.type = BACKLIGHT_RAW;
	props.max_brightness = dsim_bl->max_dbv;
	props.brightness = def_level;
	props.scale = BACKLIGHT_SCALE_LINEAR;

	dsim_bl->bd = devm_backlight_device_register(dev, "s6e3had-backlight",
						     dev, dsim_bl,
						     &exynos_dsim_bl_ops, &props);
	if (IS_ERR(dsim_bl->bd)) {
		ret = PTR_ERR(dsim_bl->bd);
		goto err_pm;
	}

	dsim_bl->dbg_dir = debugfs_create_dir("exynos-dsim-backlight", NULL);
	debugfs_create_file("dcs_state", 0444, dsim_bl->dbg_dir, dsim_bl,
			    &dcs_state_fops);
	debugfs_create_file("dcs_reg", 0644, dsim_bl->dbg_dir, dsim_bl,
			    &dcs_reg_fops);
	debugfs_create_file("dcs_dump", 0444, dsim_bl->dbg_dir, dsim_bl,
			    &dcs_dump_fops);
	debugfs_create_file("tx_journal", 0444, dsim_bl->dbg_dir, dsim_bl,
			    &tx_journal_fops);

	dev_info(dev, "Exynos DSIM0 DCS 0x51 + 0x28/0x29 backlight ready (dbv %u..%u, default %u, enable=%u, off_mode=%d, wake_swreset=%u, wake_diag_retry=%u, bl_sync=%u)\n",
		 dsim_bl->min_dbv, dsim_bl->max_dbv, def_level, enable, off_mode,
		 READ_ONCE(wake_swreset), READ_ONCE(wake_diag_retry),
		 READ_ONCE(bl_sync));
	return 0;

err_pm:
	pm_runtime_put_sync(dev);
	return ret;
}

static void exynos_dsim_bl_remove(struct platform_device *pdev)
{
	struct exynos_dsim_bl *dsim_bl = platform_get_drvdata(pdev);

	if (dsim_bl->decon_held_masked) {
		exynos_dsim_bl_decon_set_mask(dsim_bl, false);
		dsim_bl->decon_held_masked = false;
	}
	debugfs_remove_recursive(dsim_bl->dbg_dir);
	pm_runtime_put_sync(&pdev->dev);
}

static const struct of_device_id exynos_dsim_bl_of_match[] = {
	{ .compatible = "samsung,exynos2100-dsim-backlight" },
	{ }
};
MODULE_DEVICE_TABLE(of, exynos_dsim_bl_of_match);

static struct platform_driver exynos_dsim_bl_driver = {
	.driver = {
		.name = "exynos-dsim-backlight",
		.of_match_table = exynos_dsim_bl_of_match,
	},
	.probe = exynos_dsim_bl_probe,
	.remove = exynos_dsim_bl_remove,
};
module_platform_driver(exynos_dsim_bl_driver);

MODULE_DESCRIPTION("Exynos 2100 DSIM0 DCS backlight, sleep/off, and readback driver");
MODULE_LICENSE("GPL");
