#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-only
#
# test-exynos-dsim-bl.sh — Host C unit test compiling and exercising the real
# drivers/video/backlight/exynos_dsim_bl.c driver against mocked DSIM0 MMIO (#129).

set -euo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "$0")" && pwd)
REPO_ROOT=$(cd -- "${SCRIPT_DIR}/../.." && pwd)
DRIVER_C="${REPO_ROOT}/drivers/video/backlight/exynos_dsim_bl.c"

if [ ! -f "${DRIVER_C}" ]; then
	echo "FAIL: missing ${DRIVER_C}" >&2
	exit 1
fi

TMPDIR_HOST=$(mktemp -d /tmp/p3s-dsim-bl-test.XXXXXX)
trap 'rm -rf "${TMPDIR_HOST}"' EXIT
INC_DIR="${TMPDIR_HOST}/include"
mkdir -p "${INC_DIR}/linux" "${INC_DIR}/video"

cat > "${INC_DIR}/linux/types.h" <<'EOF'
#pragma once
#include <stdbool.h>
#include <stdint.h>
#include <stddef.h>
typedef uint8_t u8;
typedef uint16_t u16;
typedef uint32_t u32;
typedef uint64_t u64;
typedef int32_t s32;
typedef int64_t s64;
typedef uint64_t phys_addr_t;
typedef long ssize_t;
typedef long long loff_t;
EOF

cat > "${INC_DIR}/linux/kernel.h" <<'EOF'
#pragma once
#include <linux/types.h>
#include <string.h>
#define BIT(nr) (1UL << (nr))
#define GENMASK(h, l) (((~0UL) - (1UL << (l)) + 1) & (~0UL >> (64 - 1 - (h))))
#define ARRAY_SIZE(arr) (sizeof(arr) / sizeof((arr)[0]))
#define clamp_t(type, val, lo, hi) \
	((type)(val) < (type)(lo) ? (type)(lo) : \
	 ((type)(val) > (type)(hi) ? (type)(hi) : (type)(val)))
#define READ_ONCE(x) (x)
#ifndef __iomem
#define __iomem
#endif
#ifndef __init
#define __init
#endif
#ifndef __user
#define __user
#endif
static inline u64 div_u64(u64 dividend, u32 divisor)
{
	return dividend / divisor;
}
static inline unsigned int hweight32(u32 w)
{
	return (unsigned int)__builtin_popcount(w);
}
static inline size_t strscpy(char *dst, const char *src, size_t size)
{
	size_t i;

	if (!size)
		return 0;
	for (i = 0; i + 1 < size && src[i]; i++)
		dst[i] = src[i];
	dst[i] = '\0';
	return i;
}
EOF

cat > "${INC_DIR}/linux/err.h" <<'EOF'
#pragma once
#include <errno.h>
#include <stdbool.h>
#include <stdint.h>
#define MAX_ERRNO 4095
#define IS_ERR(ptr) ((uintptr_t)(ptr) >= (uintptr_t)-MAX_ERRNO)
#define PTR_ERR(ptr) ((long)(intptr_t)(ptr))
#define ERR_PTR(err) ((void *)(intptr_t)(err))
EOF

cat > "${INC_DIR}/linux/errno.h" <<'EOF'
#pragma once
#include_next <linux/errno.h>
EOF

cat > "${INC_DIR}/linux/ktime.h" <<'EOF'
#pragma once
#include <linux/types.h>
typedef s64 ktime_t;
ktime_t mock_ktime_get(void);
#define ktime_get() mock_ktime_get()
static inline s64 ktime_to_ns(ktime_t kt) { return kt; }
static inline ktime_t ktime_add_ms(ktime_t kt, u64 msec) { return kt + (s64)msec * 1000000LL; }
static inline bool ktime_before(ktime_t a, ktime_t b) { return a < b; }
EOF

cat > "${INC_DIR}/linux/delay.h" <<'EOF'
#pragma once
void mock_advance_ns(long ns);
static inline void usleep_range(unsigned long min, unsigned long max)
{
	(void)max;
	mock_advance_ns((long)min * 1000L);
}
static inline void msleep(unsigned int msecs)
{
	mock_advance_ns((long)msecs * 1000000L);
}
EOF

cat > "${INC_DIR}/linux/io.h" <<'EOF'
#pragma once
#include <linux/kernel.h>
u32 mock_readl(const volatile void *addr);
void mock_writel(u32 val, volatile void *addr);
#define readl(addr) mock_readl((const volatile void *)(addr))
#define writel(val, addr) mock_writel((u32)(val), (volatile void *)(addr))
EOF

cat > "${INC_DIR}/linux/iopoll.h" <<'EOF'
#pragma once
#include <linux/io.h>
#include <linux/delay.h>
#include <linux/errno.h>
#define readl_poll_timeout(addr, val, cond, sleep_us, timeout_us) \
({ \
	unsigned long _elapsed = 0; \
	int _rc = 0; \
	for (;;) { \
		(val) = readl(addr); \
		if (cond) \
			break; \
		if (_elapsed >= (unsigned long)(timeout_us)) { \
			_rc = -ETIMEDOUT; \
			break; \
		} \
		usleep_range((sleep_us), (sleep_us)); \
		_elapsed += (sleep_us); \
	} \
	_rc; \
})
EOF

cat > "${INC_DIR}/linux/mutex.h" <<'EOF'
#pragma once
struct mutex { int locked; };
void mock_mutex_lock(struct mutex *m);
void mock_mutex_unlock(struct mutex *m);
static inline void mutex_init(struct mutex *m) { m->locked = 0; }
#define mutex_lock(m) mock_mutex_lock(m)
#define mutex_unlock(m) mock_mutex_unlock(m)
EOF

cat > "${INC_DIR}/linux/module.h" <<'EOF'
#pragma once
#define module_param(name, type, perm)
#define MODULE_PARM_DESC(parm, desc)
#define MODULE_DEVICE_TABLE(type, name)
#define MODULE_DESCRIPTION(d)
#define MODULE_LICENSE(l)
EOF

cat > "${INC_DIR}/linux/of.h" <<'EOF'
#pragma once
#include <linux/types.h>
struct device_node { int dummy; };
struct of_device_id { const char *compatible; };
static inline int of_property_read_u32(const struct device_node *np, const char *p, u32 *out)
{
	(void)np; (void)p; (void)out;
	return -1;
}
static inline int of_property_read_u32_array(const struct device_node *np, const char *p, u32 *out, size_t sz)
{
	(void)np; (void)p; (void)out; (void)sz;
	return -1;
}
static inline struct device_node *of_find_compatible_node(struct device_node *from, const char *type, const char *compat)
{
	(void)from; (void)type; (void)compat;
	return NULL;
}
static inline void of_node_put(struct device_node *np) { (void)np; }
EOF

cat > "${INC_DIR}/linux/of_address.h" <<'EOF'
#pragma once
#include <linux/of.h>
EOF

cat > "${INC_DIR}/linux/kstrtox.h" <<'EOF'
#pragma once
EOF

cat > "${INC_DIR}/linux/seq_file.h" <<'EOF'
#pragma once
#include <linux/types.h>
struct seq_file { void *private; };
struct inode { void *i_private; };
struct file { struct inode f_inode; };
static inline void seq_printf(struct seq_file *m, const char *fmt, ...)
{
	(void)m; (void)fmt;
}
static inline void seq_puts(struct seq_file *m, const char *s)
{
	(void)m; (void)s;
}
static inline void seq_putc(struct seq_file *m, char c)
{
	(void)m; (void)c;
}
static inline struct inode *file_inode(struct file *f) { return &f->f_inode; }
static inline int single_open(struct file *f, int (*show)(struct seq_file *, void *), void *data)
{
	(void)f; (void)show; (void)data;
	return 0;
}
static inline ssize_t seq_read(struct file *f, char *b, size_t c, loff_t *p)
{
	(void)f; (void)b; (void)c; (void)p;
	return 0;
}
static inline loff_t seq_lseek(struct file *f, loff_t o, int w)
{
	(void)f; (void)o; (void)w;
	return 0;
}
static inline int single_release(struct inode *i, struct file *f)
{
	(void)i; (void)f;
	return 0;
}
EOF

cat > "${INC_DIR}/linux/debugfs.h" <<'EOF'
#pragma once
#include <linux/seq_file.h>
struct dentry { int dummy; };
struct file_operations {
	void *owner;
	int (*open)(struct inode *, struct file *);
	ssize_t (*read)(struct file *, char *, size_t, loff_t *);
	ssize_t (*write)(struct file *, const char *, size_t, loff_t *);
	loff_t (*llseek)(struct file *, loff_t, int);
	int (*release)(struct inode *, struct file *);
};
#define THIS_MODULE NULL
#define DEFINE_SHOW_ATTRIBUTE(name) \
	static int name##_open(struct inode *inode, struct file *file) \
	{ \
		return single_open(file, name##_show, inode->i_private); \
	} \
	static const struct file_operations name##_fops = { \
		.open = name##_open, \
		.read = seq_read, \
	}
static inline struct dentry *debugfs_create_dir(const char *name, struct dentry *parent)
{
	(void)name; (void)parent;
	return NULL;
}
static inline struct dentry *debugfs_create_file(const char *name, unsigned short mode,
						 struct dentry *parent, void *data,
						 const struct file_operations *fops)
{
	(void)name; (void)mode; (void)parent; (void)data; (void)fops;
	return NULL;
}
static inline void debugfs_remove_recursive(struct dentry *d) { (void)d; }
EOF

cat > "${INC_DIR}/linux/uaccess.h" <<'EOF'
#pragma once
#include <string.h>
static inline unsigned long copy_from_user(void *to, const void *from, unsigned long n)
{
	memcpy(to, from, n);
	return 0;
}
EOF

cat > "${INC_DIR}/linux/clk.h" <<'EOF'
#pragma once
struct device;
struct clk_bulk_data { int dummy; };
static inline int devm_clk_bulk_get_all_enabled(struct device *dev, struct clk_bulk_data **clks)
{
	(void)dev; (void)clks;
	return 0;
}
EOF

cat > "${INC_DIR}/linux/platform_device.h" <<'EOF'
#pragma once
#include <linux/of.h>
struct device {
	struct device_node *of_node;
	void *drvdata;
};
struct platform_device {
	struct device dev;
};
struct platform_driver {
	struct {
		const char *name;
		const struct of_device_id *of_match_table;
	} driver;
	int (*probe)(struct platform_device *);
	void (*remove)(struct platform_device *);
};
#define module_platform_driver(drv) \
	static const void *const __attribute__((unused)) _used_##drv = &(drv)
static inline void platform_set_drvdata(struct platform_device *pdev, void *data) { pdev->dev.drvdata = data; }
static inline void *platform_get_drvdata(const struct platform_device *pdev) { return pdev->dev.drvdata; }
static inline void *devm_kzalloc(struct device *dev, size_t size, int gfp) { (void)dev; (void)size; (void)gfp; return NULL; }
static inline void *devm_platform_ioremap_resource(struct platform_device *pdev, unsigned int idx) { (void)pdev; (void)idx; return NULL; }
static inline void *devm_ioremap(struct device *dev, phys_addr_t offset, unsigned long size) { (void)dev; (void)offset; (void)size; return NULL; }
static inline int dev_err_probe(struct device *dev, int err, const char *fmt, ...) { (void)dev; (void)fmt; return err; }
#define GFP_KERNEL 0
void mock_dev_warn(struct device *dev, const char *fmt, ...);
#define dev_warn_ratelimited mock_dev_warn
#define dev_info(dev, fmt, ...) ((void)0)
EOF

cat > "${INC_DIR}/linux/pm_runtime.h" <<'EOF'
#pragma once
struct device;
static inline int devm_pm_runtime_enable(struct device *dev) { (void)dev; return 0; }
static inline int pm_runtime_resume_and_get(struct device *dev) { (void)dev; return 0; }
static inline int pm_runtime_put_sync(struct device *dev) { (void)dev; return 0; }
EOF

cat > "${INC_DIR}/linux/backlight.h" <<'EOF'
#pragma once
#include <linux/types.h>
struct device;
struct backlight_device;
enum backlight_type { BACKLIGHT_RAW = 1 };
enum backlight_scale { BACKLIGHT_SCALE_LINEAR = 1 };
#define FB_BLANK_UNBLANK 0
#define FB_BLANK_POWERDOWN 4
#define BL_CORE_SUSPENDED (1U << 0)
struct backlight_properties {
	int brightness;
	int max_brightness;
	int power;
	int fb_blank;
	unsigned int state;
	enum backlight_type type;
	enum backlight_scale scale;
};
struct backlight_ops {
	int (*update_status)(struct backlight_device *);
	int (*get_brightness)(struct backlight_device *);
};
struct backlight_device {
	struct backlight_properties props;
	const struct backlight_ops *ops;
	void *data;
};
static inline void *bl_get_data(struct backlight_device *bd) { return bd->data; }
static inline bool backlight_is_blank(const struct backlight_device *bd)
{
	return bd->props.power != FB_BLANK_UNBLANK ||
	       bd->props.fb_blank != FB_BLANK_UNBLANK ||
	       (bd->props.state & BL_CORE_SUSPENDED);
}
static inline int backlight_get_brightness(const struct backlight_device *bd)
{
	return backlight_is_blank(bd) ? 0 : bd->props.brightness;
}
static inline struct backlight_device *devm_backlight_device_register(
	struct device *dev, const char *name, struct device *parent, void *devdata,
	const struct backlight_ops *ops, const struct backlight_properties *props)
{
	(void)dev; (void)name; (void)parent; (void)devdata; (void)ops; (void)props;
	return NULL;
}
EOF

cat > "${INC_DIR}/video/mipi_display.h" <<'EOF'
#pragma once
enum {
	MIPI_DSI_COMPRESSION_MODE = 0x07,
	MIPI_DSI_PICTURE_PARAMETER_SET = 0x0a,
	MIPI_DSI_DCS_SHORT_WRITE = 0x05,
	MIPI_DSI_DCS_READ = 0x06,
	MIPI_DSI_SET_MAXIMUM_RETURN_PACKET_SIZE = 0x37,
	MIPI_DSI_DCS_LONG_WRITE = 0x39,
};
enum {
	MIPI_DSI_RX_ACKNOWLEDGE_AND_ERROR_REPORT = 0x02,
	MIPI_DSI_RX_GENERIC_SHORT_READ_RESPONSE_1BYTE = 0x11,
	MIPI_DSI_RX_GENERIC_SHORT_READ_RESPONSE_2BYTE = 0x12,
	MIPI_DSI_RX_GENERIC_LONG_READ_RESPONSE = 0x1a,
	MIPI_DSI_RX_DCS_LONG_READ_RESPONSE = 0x1c,
	MIPI_DSI_RX_DCS_SHORT_READ_RESPONSE_1BYTE = 0x21,
	MIPI_DSI_RX_DCS_SHORT_READ_RESPONSE_2BYTE = 0x22,
};
enum {
	MIPI_DCS_SOFT_RESET = 0x01,
	MIPI_DCS_GET_DISPLAY_ID = 0x04,
	MIPI_DCS_GET_ERROR_COUNT_ON_DSI = 0x05,
	MIPI_DCS_GET_POWER_MODE = 0x0a,
	MIPI_DCS_GET_DISPLAY_MODE = 0x0d,
	MIPI_DCS_GET_SIGNAL_MODE = 0x0e,
	MIPI_DCS_GET_DIAGNOSTIC_RESULT = 0x0f,
	MIPI_DCS_ENTER_SLEEP_MODE = 0x10,
	MIPI_DCS_EXIT_SLEEP_MODE = 0x11,
	MIPI_DCS_SET_DISPLAY_OFF = 0x28,
	MIPI_DCS_SET_DISPLAY_ON = 0x29,
	MIPI_DCS_SET_COLUMN_ADDRESS = 0x2a,
	MIPI_DCS_SET_PAGE_ADDRESS = 0x2b,
	MIPI_DCS_SET_TEAR_ON = 0x35,
	MIPI_DCS_SET_DISPLAY_BRIGHTNESS = 0x51,
	MIPI_DCS_GET_DISPLAY_BRIGHTNESS = 0x52,
	MIPI_DCS_WRITE_CONTROL_DISPLAY = 0x53,
	MIPI_DCS_GET_CONTROL_DISPLAY = 0x54,
	MIPI_DCS_WRITE_POWER_SAVE = 0x55,
	MIPI_DCS_GET_POWER_SAVE = 0x56,
};
EOF

TEST_C="${TMPDIR_HOST}/test_runner.c"
cat > "${TEST_C}" <<'EOF'
#include <assert.h>
#include <stdarg.h>
#include <stdio.h>
#include <string.h>

#include "drivers/video/backlight/exynos_dsim_bl.c"

enum pkt_kind {
	PKT_DCS_SHORT,
	PKT_DCS_LONG_DBV,
	PKT_OTHER,
};

struct sent_pkt {
	enum pkt_kind kind;
	u8 dtype;
	u8 dcs_cmd;
	u32 hdr;
	u32 payload;
	u16 plen;
	u8 data[256];
	bool wrote_payload;
};

struct mock_panel_slot {
	u8 reg;
	u16 ofs;
	u16 len;
	u8 key_mask;
	bool volatile_in_slp;
	u8 data[200];
};

static struct {
	u8 mmio[0x300];
	s64 now_ns;
	int warn_count;
	int mutex_depth;
	bool cmd_pkt_go;
	bool cur_wrote_payload;
	u32 cur_payload;
	u8 cur_data[256];
	int cur_pay_words;
	struct sent_pkt pkts[1024];
	int num_pkts;
	/* Failure injection */
	int fail_intsrc_on_tx_idx;     /* 1-based tx index */
	int fail_fifo_on_tx_idx;       /* 1-based tx index */
	int drain_after_reads_on_tx_idx; /* 1-based tx index */
	int drain_after_reads_cnt;
	int fail_wait_blank_on_call;   /* 1-based wait_blank call index */
	int tx_attempts;
	int wait_blank_calls;
	int fifo_reads_in_tx;
	bool in_fifo_wait;
	bool saw_decon_masked_on_pkthdr;
	bool allow_sleep_cmds;
	u32 mock_rxfifo[16];
	int mock_rxfifo_len;
	int mock_rxfifo_pos;
	u32 mock_decon_mmio[0x40];
	s64 mock_te_accum_ns;
	bool mock_frame_done;
	bool block_frame_done;
	u32 panel_frames_since_swreset;
	u32 panel_frames_before_29;
	u32 initial_escmode;
	/* Simulated s6e3had panel DDI model */
	bool use_panel_model;
	u8 panel_keys;
	u8 panel_gpara_reg;
	u16 panel_gpara_ofs;
	u8 panel_max_ret;
	bool panel_sleeping;
	bool panel_display_on;
	bool panel_dsc_en;
	bool panel_pps_valid;
	bool panel_gamma_latched;
	bool panel_diag_toggle_on_11;
	bool panel_diag_func_ok;
	u8 panel_diag_at_29;
	bool panel_slpin_alt;
	bool panel_slpin_alt_at_29;
	u16 panel_dbv;
	struct mock_panel_slot bank[64];
	int bank_cnt;
} g_hw;

static void reset_hw(void)
{
	memset(&g_hw, 0, sizeof(g_hw));
	g_hw.initial_escmode = EXYNOS_DSIM_ESCMODE_CMD_LPDT;
	*(u32 *)(g_hw.mmio + EXYNOS_DSIM_VERSION) = EXYNOS_DSIM_VERSION_2100;
	*(u32 *)(g_hw.mmio + EXYNOS_DSIM_CONFIG) = 0x0f; /* command mode, 4 lanes */
	*(u32 *)(g_hw.mmio + EXYNOS_DSIM_CLK_CTRL) =
		EXYNOS_DSIM_CLK_WORDCLK_EN | EXYNOS_DSIM_CLK_ESCCLK_EN | 0x05;
	*(u32 *)(g_hw.mmio + EXYNOS_DSIM_DPHY_STATUS) = EXYNOS_DSIM_DPHY_STOPSTATE_ALL;
	*(u32 *)(g_hw.mmio + EXYNOS_DSIM_FIFOCTRL) =
		EXYNOS_DSIM_FIFO_TX_EMPTY | EXYNOS_DSIM_FIFO_EMPTY_RX;
	*(u32 *)(g_hw.mmio + EXYNOS_DSIM_ESCMODE) = g_hw.initial_escmode;
	g_hw.mock_decon_mmio[0x30 / 4] = 0x00003061;
}

static void panel_model_init(void)
{
	size_t i;
	u16 j;

	g_hw.use_panel_model = true;
	g_hw.panel_keys = 0;
	g_hw.panel_gpara_reg = 0;
	g_hw.panel_gpara_ofs = 0;
	g_hw.panel_max_ret = 1;
	g_hw.panel_sleeping = false;
	g_hw.panel_display_on = true;
	g_hw.panel_dsc_en = true;
	g_hw.panel_pps_valid = true;
	g_hw.panel_gamma_latched = true;
	g_hw.panel_diag_func_ok = true;
	g_hw.panel_diag_at_29 = 0;
	g_hw.panel_slpin_alt = false;
	g_hw.panel_slpin_alt_at_29 = false;
	g_hw.panel_dbv = 466;
	g_hw.bank_cnt = 0;

	for (i = 0; i < ARRAY_SIZE(exynos_dsim_bl_slices); i++) {
		const struct exynos_dsim_bl_slice *s = &exynos_dsim_bl_slices[i];
		struct mock_panel_slot *slot = &g_hw.bank[g_hw.bank_cnt++];

		assert(g_hw.bank_cnt <= (int)ARRAY_SIZE(g_hw.bank));
		slot->reg = s->rd_reg;
		slot->ofs = s->ofs;
		slot->len = s->len;
		slot->key_mask = s->key_mask;
		slot->volatile_in_slp = s->replay;
		for (j = 0; j < s->len; j++)
			slot->data[j] = (u8)(((s->rd_reg * 7U) + s->ofs + j * 13U) | 1U);

		if (s->rd_reg == 0x0a)
			slot->data[0] = 0x9f;
		else if (s->rd_reg == 0x0d)
			slot->data[0] = 0x00;
		else if (s->rd_reg == 0x0e)
			slot->data[0] = 0x80;
		else if (s->rd_reg == 0x0f)
			slot->data[0] = 0xc0;
		else if (s->rd_reg == 0x05)
			slot->data[0] = 0x00;
		else if (s->rd_reg == 0x52) {
			slot->data[0] = 0x01;
			slot->data[1] = 0xd2;
		} else if (s->rd_reg == 0x54)
			slot->data[0] = 0x28;
		else if (s->rd_reg == 0x56)
			slot->data[0] = 0x02;
		else if (s->rd_reg == 0xf4 && s->ofs == 0x000c) {
			slot->data[0] = 0xc0;
			slot->data[1] = 0x56;
		} else if (s->rd_reg == 0xc5 && s->ofs == 0x0012) {
			static const u8 ffc[6] = { 0x11, 0x10, 0x50, 0x05, 0x49, 0x23 };
			memcpy(slot->data, ffc, sizeof(ffc));
		}
	}
}

static struct mock_panel_slot *panel_find_slot(u8 reg, u16 ofs, u16 *in_slot_off)
{
	int i;

	for (i = 0; i < g_hw.bank_cnt; i++) {
		struct mock_panel_slot *slot = &g_hw.bank[i];

		if (slot->reg == reg && ofs >= slot->ofs &&
		    ofs < slot->ofs + slot->len) {
			*in_slot_off = ofs - slot->ofs;
			return slot;
		}
	}
	return NULL;
}

static void panel_model_update_status_regs(void)
{
	u16 off = 0;
	struct mock_panel_slot *s0a = panel_find_slot(0x0a, 0, &off);
	struct mock_panel_slot *s0f = panel_find_slot(0x0f, 0, &off);
	struct mock_panel_slot *s52 = panel_find_slot(0x52, 0, &off);
	struct mock_panel_slot *scp = panel_find_slot(0xf4, 0x000c, &off);
	bool boost_ok = !g_hw.panel_sleeping && g_hw.panel_dsc_en &&
			g_hw.panel_pps_valid && g_hw.panel_gamma_latched &&
			scp && scp->data[0] == 0xc0 && scp->data[1] == 0x56;
	bool diag_ok = boost_ok &&
		       (!g_hw.panel_diag_toggle_on_11 || g_hw.panel_diag_func_ok);

	if (s0a) {
		if (g_hw.panel_sleeping)
			s0a->data[0] = 0x08;
		else
			s0a->data[0] = (u8)(0x98 | (g_hw.panel_display_on ? 0x07 : 0x00));
	}
	if (s0f)
		s0f->data[0] = diag_ok ? 0xc0 : 0x80;
	if (s52) {
		s52->data[0] = (g_hw.panel_dbv >> 8) & 0x07;
		s52->data[1] = g_hw.panel_dbv & 0xff;
	}
}

static void panel_model_on_tx(u8 dtype, u8 cmd, const u8 *data, u16 dlen)
{
	u16 ofs = (g_hw.panel_gpara_reg == cmd) ? g_hw.panel_gpara_ofs : 0;
	u8 eff_cmd = cmd;
	u16 in_off = 0, n;
	int i;

	if (!g_hw.use_panel_model)
		return;

	if (dtype == MIPI_DSI_COMPRESSION_MODE) {
		g_hw.panel_dsc_en = (cmd == 0x01);
		g_hw.panel_gpara_reg = 0;
		g_hw.panel_gpara_ofs = 0;
		return;
	}
	if (dtype == MIPI_DSI_PICTURE_PARAMETER_SET) {
		g_hw.panel_pps_valid = (dlen == sizeof(s6e3had_wqhd_pps) &&
					memcmp(data, s6e3had_wqhd_pps, sizeof(s6e3had_wqhd_pps)) == 0);
		g_hw.panel_gpara_reg = 0;
		g_hw.panel_gpara_ofs = 0;
		return;
	}

	if (dtype == MIPI_DSI_DCS_LONG_WRITE && cmd == 0xb0 && dlen >= 3) {
		if (g_hw.panel_keys & EXYNOS_DSIM_KEY2) {
			g_hw.panel_gpara_ofs = ((u16)data[0] << 8) | data[1];
			g_hw.panel_gpara_reg = data[2];
		}
		return;
	}

	/* Clear single-shot gpara after consuming it */
	g_hw.panel_gpara_reg = 0;
	g_hw.panel_gpara_ofs = 0;

	if (dtype == MIPI_DSI_DCS_LONG_WRITE && cmd == 0x9f && dlen >= 2) {
		if (data[0] == 0xa5 && data[1] == 0xa5)
			g_hw.panel_keys |= EXYNOS_DSIM_KEY1;
		else if (data[0] == 0x5a && data[1] == 0x5a)
			g_hw.panel_keys &= ~EXYNOS_DSIM_KEY1;
		return;
	}
	if (dtype == MIPI_DSI_DCS_LONG_WRITE && cmd == 0xf0 && dlen >= 2) {
		if (data[0] == 0x5a && data[1] == 0x5a)
			g_hw.panel_keys |= EXYNOS_DSIM_KEY2;
		else if (data[0] == 0xa5 && data[1] == 0xa5)
			g_hw.panel_keys &= ~EXYNOS_DSIM_KEY2;
		return;
	}
	if (dtype == MIPI_DSI_DCS_LONG_WRITE && cmd == 0xfc && dlen >= 2) {
		if (data[0] == 0x5a && data[1] == 0x5a)
			g_hw.panel_keys |= EXYNOS_DSIM_KEY3;
		else if (data[0] == 0xa5 && data[1] == 0xa5)
			g_hw.panel_keys &= ~EXYNOS_DSIM_KEY3;
		return;
	}

	if (dtype == MIPI_DSI_DCS_SHORT_WRITE) {
		if (cmd == MIPI_DCS_SOFT_RESET) {
			if (g_hw.panel_keys & EXYNOS_DSIM_KEY1) {
				g_hw.panel_keys = 0;
				g_hw.panel_dsc_en = false;
				g_hw.panel_pps_valid = false;
				g_hw.panel_gamma_latched = false;
				g_hw.panel_diag_func_ok = true;
				g_hw.panel_slpin_alt = false;
				g_hw.panel_frames_since_swreset = 0;
				g_hw.panel_frames_before_29 = 0;
				for (i = 0; i < g_hw.bank_cnt; i++) {
					if (g_hw.bank[i].volatile_in_slp)
						memset(g_hw.bank[i].data, 0x00,
						       g_hw.bank[i].len);
				}
			}
		} else if (cmd == MIPI_DCS_SET_DISPLAY_OFF) {
			if (g_hw.panel_keys & EXYNOS_DSIM_KEY1)
				g_hw.panel_display_on = false;
		} else if (cmd == MIPI_DCS_SET_DISPLAY_ON) {
			u16 doff = 0;
			struct mock_panel_slot *s0f = panel_find_slot(0x0f, 0, &doff);

			if (g_hw.panel_keys & EXYNOS_DSIM_KEY1)
				g_hw.panel_display_on = true;
			panel_model_update_status_regs();
			g_hw.panel_diag_at_29 = s0f ? s0f->data[0] : 0;
			g_hw.panel_slpin_alt_at_29 = g_hw.panel_slpin_alt;
			g_hw.panel_frames_before_29 = g_hw.panel_frames_since_swreset;
		} else if (cmd == MIPI_DCS_ENTER_SLEEP_MODE) {
			g_hw.panel_sleeping = true;
			g_hw.panel_slpin_alt = !g_hw.panel_slpin_alt;
			g_hw.panel_dsc_en = false;
			g_hw.panel_pps_valid = false;
			g_hw.panel_gamma_latched = false;
			for (i = 0; i < g_hw.bank_cnt; i++) {
				if (g_hw.bank[i].volatile_in_slp)
					memset(g_hw.bank[i].data, 0x00, g_hw.bank[i].len);
			}
		} else if (cmd == MIPI_DCS_EXIT_SLEEP_MODE) {
			g_hw.panel_sleeping = false;
			if (g_hw.panel_diag_toggle_on_11 && !g_hw.panel_diag_func_ok)
				g_hw.panel_diag_func_ok = true;
			else if (g_hw.panel_diag_toggle_on_11)
				g_hw.panel_diag_func_ok = false;
		}
		panel_model_update_status_regs();
		return;
	}

	if (dtype == MIPI_DSI_DCS_LONG_WRITE) {
		if (cmd == MIPI_DCS_SET_DISPLAY_BRIGHTNESS && dlen >= 2) {
			g_hw.panel_dbv = (((u16)data[0] & 0x07U) << 8) | data[1];
			panel_model_update_status_regs();
			return;
		}
		if (cmd == 0xf7 && dlen >= 1 && data[0] == 0x0f &&
		    (g_hw.panel_keys & EXYNOS_DSIM_KEY2)) {
			g_hw.panel_gamma_latched = true;
			panel_model_update_status_regs();
			return;
		}
		if (cmd == MIPI_DCS_WRITE_CONTROL_DISPLAY)
			eff_cmd = 0x54;
		else if (cmd == MIPI_DCS_WRITE_POWER_SAVE)
			eff_cmd = 0x56;

		for (i = 0; i < g_hw.bank_cnt; i++) {
			struct mock_panel_slot *slot = &g_hw.bank[i];

			if (slot->reg == eff_cmd && ofs >= slot->ofs &&
			    ofs < slot->ofs + slot->len) {
				if ((g_hw.panel_keys & slot->key_mask) != slot->key_mask)
					return;
				in_off = ofs - slot->ofs;
				n = dlen;
				if (in_off + n > slot->len)
					n = slot->len - in_off;
				memcpy(slot->data + in_off, data, n);
				panel_model_update_status_regs();
				return;
			}
		}
	}
}

static void panel_model_on_read(u8 reg)
{
	u16 ofs = (g_hw.panel_gpara_reg == reg) ? g_hw.panel_gpara_ofs : 0;
	u16 in_off = 0, avail, len;
	u8 buf[16] = {};
	struct mock_panel_slot *slot;

	g_hw.panel_gpara_reg = 0;
	g_hw.panel_gpara_ofs = 0;
	g_hw.mock_rxfifo_pos = 0;

	if (!g_hw.use_panel_model)
		return;

	slot = panel_find_slot(reg, ofs, &in_off);
	len = g_hw.panel_max_ret ? g_hw.panel_max_ret : 1;
	if (len > 16)
		len = 16;

	if (slot && (g_hw.panel_keys & slot->key_mask) == slot->key_mask) {
		avail = slot->len - in_off;
		if (avail > len)
			avail = len;
		memcpy(buf, slot->data + in_off, avail);
	}

	if (len == 1) {
		u8 ecc = exynos_dsim_bl_calc_ecc(MIPI_DSI_RX_DCS_SHORT_READ_RESPONSE_1BYTE, buf[0], 0);
		g_hw.mock_rxfifo[0] = ((u32)ecc << 24) | ((u32)buf[0] << 8) |
				      MIPI_DSI_RX_DCS_SHORT_READ_RESPONSE_1BYTE;
		g_hw.mock_rxfifo_len = 1;
	} else if (len == 2) {
		u8 ecc = exynos_dsim_bl_calc_ecc(MIPI_DSI_RX_DCS_SHORT_READ_RESPONSE_2BYTE, buf[0], buf[1]);
		g_hw.mock_rxfifo[0] = ((u32)ecc << 24) | ((u32)buf[1] << 16) |
				      ((u32)buf[0] << 8) |
				      MIPI_DSI_RX_DCS_SHORT_READ_RESPONSE_2BYTE;
		g_hw.mock_rxfifo_len = 1;
	} else {
		u8 ecc = exynos_dsim_bl_calc_ecc(MIPI_DSI_RX_DCS_LONG_READ_RESPONSE,
						 len & 0xff, (len >> 8) & 0xff);
		u16 widx = 1, pos = 0;

		memset(g_hw.mock_rxfifo, 0, sizeof(g_hw.mock_rxfifo));
		g_hw.mock_rxfifo[0] = ((u32)ecc << 24) | ((u32)len << 8) |
				      MIPI_DSI_RX_DCS_LONG_READ_RESPONSE;
		while (pos < len) {
			u32 w = 0;
			int b;

			for (b = 0; b < 4 && pos < len; b++)
				w |= (u32)buf[pos++] << (b * 8);
			g_hw.mock_rxfifo[widx++] = w;
		}
		g_hw.mock_rxfifo_len = widx;
	}
}

ktime_t mock_ktime_get(void)
{
	return g_hw.now_ns;
}

void mock_advance_ns(long ns)
{
	u32 trig = g_hw.mock_decon_mmio[0x30 / 4];

	g_hw.now_ns += ns;
	if ((trig & EXYNOS_DECON_TRIG_MASK) == 0 &&
	    (trig & EXYNOS_DECON_HW_TRIG_EN) != 0 &&
	    !g_hw.block_frame_done) {
		g_hw.mock_te_accum_ns += ns;
		while (g_hw.mock_te_accum_ns >= (long)EXYNOS_DSIM_BL_FRAME_PERIOD_US * 1000L) {
			g_hw.mock_te_accum_ns -= (long)EXYNOS_DSIM_BL_FRAME_PERIOD_US * 1000L;
			g_hw.mock_decon_mmio[EXYNOS_DECON_TRIG_TE_CNT_OFF / 4] += 0x00010001U;
			g_hw.mock_frame_done = true;
			if (!g_hw.panel_sleeping)
				g_hw.panel_frames_since_swreset++;
		}
	}
}

void mock_dev_warn(struct device *dev, const char *fmt, ...)
{
	(void)dev;
	(void)fmt;
	g_hw.warn_count++;
}

void mock_mutex_lock(struct mutex *m)
{
	assert(m->locked == 0);
	m->locked = 1;
	g_hw.mutex_depth++;
}

void mock_mutex_unlock(struct mutex *m)
{
	assert(m->locked == 1);
	m->locked = 0;
	g_hw.mutex_depth--;
}

u32 mock_readl(const volatile void *addr)
{
	if ((const u8 *)addr >= (const u8 *)g_hw.mock_decon_mmio &&
	    (const u8 *)addr < (const u8 *)g_hw.mock_decon_mmio + sizeof(g_hw.mock_decon_mmio)) {
		uintptr_t doff = (const u8 *)addr - (const u8 *)g_hw.mock_decon_mmio;
		return g_hw.mock_decon_mmio[doff / 4];
	}

	uintptr_t off = (const u8 *)addr - g_hw.mmio;
	assert(off + 4 <= sizeof(g_hw.mmio));

	if (off == EXYNOS_DSIM_MIPI_STATUS) {
		g_hw.wait_blank_calls++;
		if (g_hw.fail_wait_blank_on_call == g_hw.wait_blank_calls) {
			g_hw.now_ns += 60LL * 1000000LL; /* jump past 50ms window */
			return EXYNOS_DSIM_MIPI_FRM_PROCESSING;
		}
		return 0;
	}

	if (off == EXYNOS_DSIM_FIFOCTRL) {
		u32 rx_empty = (g_hw.mock_rxfifo_pos < g_hw.mock_rxfifo_len) ?
			       0 : EXYNOS_DSIM_FIFO_EMPTY_RX;
		if (g_hw.in_fifo_wait) {
			g_hw.fifo_reads_in_tx++;
			if (g_hw.fail_fifo_on_tx_idx == g_hw.tx_attempts)
				return rx_empty | EXYNOS_DSIM_FIFO_EMPTY_PL_SFR | BIT(16); /* stuck PH_SFR (0x00011107) */
			if (g_hw.drain_after_reads_on_tx_idx == g_hw.tx_attempts &&
			    g_hw.fifo_reads_in_tx <= g_hw.drain_after_reads_cnt)
				return rx_empty | EXYNOS_DSIM_FIFO_EMPTY_PL_SFR | BIT(16);
		}
		return EXYNOS_DSIM_FIFO_TX_EMPTY | rx_empty;
	}

	if (off == EXYNOS_DSIM_RXFIFO) {
		if (g_hw.mock_rxfifo_pos < g_hw.mock_rxfifo_len)
			return g_hw.mock_rxfifo[g_hw.mock_rxfifo_pos++];
		return EXYNOS_DSIM_RXFIFO_EMPTY_VAL;
	}

	if (off == EXYNOS_DSIM_INTSRC) {
		if (g_hw.fail_intsrc_on_tx_idx == g_hw.tx_attempts)
			return EXYNOS_DSIM_INTSRC_ABNORMAL_CMD;
		return EXYNOS_DSIM_INTSRC_PL_EMPTY | EXYNOS_DSIM_INTSRC_PH_EMPTY |
		       (g_hw.mock_rxfifo_len ? EXYNOS_DSIM_INTSRC_RX_DONE : 0) |
		       (g_hw.mock_frame_done ? EXYNOS_DSIM_INTSRC_FRAME_DONE : 0);
	}

	return *(u32 *)(g_hw.mmio + off);
}

void mock_writel(u32 val, volatile void *addr)
{
	if ((u8 *)addr >= (u8 *)g_hw.mock_decon_mmio &&
	    (u8 *)addr < (u8 *)g_hw.mock_decon_mmio + sizeof(g_hw.mock_decon_mmio)) {
		uintptr_t doff = (u8 *)addr - (u8 *)g_hw.mock_decon_mmio;
		g_hw.mock_decon_mmio[doff / 4] = val;
		return;
	}

	uintptr_t off = (const u8 *)addr - g_hw.mmio;
	assert(off + 4 <= sizeof(g_hw.mmio));
	if (off == EXYNOS_DSIM_INTSRC) {
		if (val & EXYNOS_DSIM_INTSRC_FRAME_DONE)
			g_hw.mock_frame_done = false;
		return;
	}
	*(u32 *)(g_hw.mmio + off) = val;

	if (off == EXYNOS_DSIM_CMD_CONFIG) {
		if (val & EXYNOS_DSIM_CMD_PKT_GO_EN) {
			g_hw.cmd_pkt_go = true;
			g_hw.cur_wrote_payload = false;
			g_hw.cur_payload = 0;
			g_hw.cur_pay_words = 0;
		} else {
			g_hw.cmd_pkt_go = false;
			g_hw.in_fifo_wait = true;
			g_hw.fifo_reads_in_tx = 0;
		}
		return;
	}

	if (off == EXYNOS_DSIM_PAYLOAD) {
		int b, base = g_hw.cur_pay_words * 4;

		assert(g_hw.cmd_pkt_go);
		if (!g_hw.cur_wrote_payload)
			g_hw.cur_payload = val;
		g_hw.cur_wrote_payload = true;
		for (b = 0; b < 4 && base + b < (int)sizeof(g_hw.cur_data); b++)
			g_hw.cur_data[base + b] = (val >> (b * 8)) & 0xff;
		g_hw.cur_pay_words++;
		return;
	}

	if (off == EXYNOS_DSIM_PKTHDR) {
		struct sent_pkt p = {};
		assert(g_hw.cmd_pkt_go);
		if ((g_hw.mock_decon_mmio[0x30 / 4] & EXYNOS_DECON_TRIG_MASK) != 0)
			g_hw.saw_decon_masked_on_pkthdr = true;
		g_hw.tx_attempts++;
		p.dtype = val & 0xff;
		p.hdr = val;
		p.wrote_payload = g_hw.cur_wrote_payload;
		p.payload = g_hw.cur_payload;
		if (p.dtype == MIPI_DSI_DCS_SHORT_WRITE ||
		    p.dtype == MIPI_DSI_COMPRESSION_MODE) {
			assert(!p.wrote_payload);
			p.kind = PKT_DCS_SHORT;
			p.dcs_cmd = (val >> 8) & 0xff;
			panel_model_on_tx(p.dtype, p.dcs_cmd, NULL, 0);
		} else if (p.dtype == MIPI_DSI_DCS_LONG_WRITE ||
			   p.dtype == MIPI_DSI_PICTURE_PARAMETER_SET) {
			u16 wlen = (val >> 8) & 0xffff;

			assert(p.wrote_payload);
			assert(wlen <= sizeof(p.data));
			p.kind = PKT_DCS_LONG_DBV;
			p.plen = wlen;
			memcpy(p.data, g_hw.cur_data, wlen);
			p.dcs_cmd = p.data[0];
			if (p.dtype == MIPI_DSI_PICTURE_PARAMETER_SET)
				panel_model_on_tx(p.dtype, 0, p.data, wlen);
			else
				panel_model_on_tx(p.dtype, p.data[0],
						  &p.data[1],
						  wlen > 0 ? wlen - 1 : 0);
		} else if (p.dtype == MIPI_DSI_SET_MAXIMUM_RETURN_PACKET_SIZE) {
			p.kind = PKT_OTHER;
			g_hw.panel_max_ret = (val >> 8) & 0xff;
		} else if (p.dtype == MIPI_DSI_DCS_READ) {
			p.kind = PKT_OTHER;
			p.dcs_cmd = (val >> 8) & 0xff;
			panel_model_on_read(p.dcs_cmd);
		} else {
			p.kind = PKT_OTHER;
		}
		assert(g_hw.allow_sleep_cmds ||
		       (p.dcs_cmd != MIPI_DCS_ENTER_SLEEP_MODE &&
			p.dcs_cmd != MIPI_DCS_EXIT_SLEEP_MODE));
		assert(g_hw.num_pkts < (int)(sizeof(g_hw.pkts) / sizeof(g_hw.pkts[0])));
		g_hw.pkts[g_hw.num_pkts++] = p;
		return;
	}

	if (off == EXYNOS_DSIM_ESCMODE && val == g_hw.initial_escmode)
		g_hw.in_fifo_wait = false;
}

static void init_bl_dev(struct exynos_dsim_bl *priv, struct backlight_device *bd,
			struct device *dev)
{
	memset(priv, 0, sizeof(*priv));
	memset(bd, 0, sizeof(*bd));
	memset(dev, 0, sizeof(*dev));
	priv->dev = dev;
	priv->regs = g_hw.mmio;
	mutex_init(&priv->lock);
	priv->min_dbv = EXYNOS_DSIM_BL_DEFAULT_MIN;
	priv->max_dbv = EXYNOS_DSIM_BL_DEFAULT_MAX;
	priv->current_dbv = EXYNOS_DSIM_BL_DEFAULT_LEVEL;
	priv->blanked = false;
	priv->blank_mode = DSIM_BL_OFF_28_ONLY;
	off_mode = DSIM_BL_OFF_28_ONLY;
	mask_decon = false;
	wake_reinit = true;
	wake_swreset = true;
	wake_diag_retry = true;
	bl_sync = false;
	bd->ops = &exynos_dsim_bl_ops;
	bd->data = priv;
	bd->props.brightness = 466;
	bd->props.max_brightness = priv->max_dbv;
	bd->props.power = FB_BLANK_UNBLANK;
	bd->props.fb_blank = FB_BLANK_UNBLANK;
}

static u32 expected_dbv_payload(u32 dbv)
{
	u8 msb = (dbv >> 8) & 0x07;
	u8 lsb = dbv & 0xff;
	return MIPI_DCS_SET_DISPLAY_BRIGHTNESS | ((u32)msb << 8) | ((u32)lsb << 16);
}

int main(void)
{
	struct exynos_dsim_bl priv;
	struct backlight_device bd;
	struct device dev;
	int compiled_off_mode = off_mode;
	bool compiled_mask_decon = mask_decon;
	bool compiled_wake_reinit = wake_reinit;
	bool compiled_wake_swreset = wake_swreset;
	bool compiled_wake_diag_retry = wake_diag_retry;
	bool compiled_bl_sync = bl_sync;
	int i, rc;

	/* 0. Verify compiled-in production defaults */
	assert(off_mode == DSIM_BL_OFF_KEY_28_10);
	assert(mask_decon == false);
	assert(wake_reinit == true);
	assert(wake_swreset == true);
	assert(wake_diag_retry == true);
	assert(bl_sync == true);
	printf("PASS: compiled-in defaults off_mode=3 (KEY1+0x28+0x10) mask_decon=false wake_reinit=true wake_swreset=true wake_diag_retry=true bl_sync=true\n");

	/* 1. Blank transition: exactly one 0x28 then DBV 0 */
	reset_hw();
	init_bl_dev(&priv, &bd, &dev);
	bd.props.power = FB_BLANK_POWERDOWN;
	rc = exynos_dsim_bl_update_status(&bd);
	assert(rc == 0);
	assert(g_hw.mutex_depth == 0);
	assert(priv.blanked == true);
	assert(exynos_dsim_bl_get_brightness(&bd) == 0);
	assert(g_hw.num_pkts == 2);
	assert(g_hw.pkts[0].dtype == MIPI_DSI_DCS_SHORT_WRITE &&
	       g_hw.pkts[0].dcs_cmd == MIPI_DCS_SET_DISPLAY_OFF &&
	       !g_hw.pkts[0].wrote_payload);
	assert(g_hw.pkts[1].dtype == MIPI_DSI_DCS_LONG_WRITE &&
	       g_hw.pkts[1].payload == expected_dbv_payload(0));
	assert(*(u32 *)(g_hw.mmio + EXYNOS_DSIM_ESCMODE) == g_hw.initial_escmode);
	printf("PASS: blank transition emits 0x28 (no payload) then DBV 0\n");

	/* 2. Repeated updates while staying blanked do NOT resend 0x28 */
	g_hw.num_pkts = 0;
	bd.props.brightness = 200;
	assert(exynos_dsim_bl_update_status(&bd) == 0);
	bd.props.brightness = 0;
	assert(exynos_dsim_bl_update_status(&bd) == 0);
	bd.props.brightness = 1500;
	assert(exynos_dsim_bl_update_status(&bd) == 0);
	assert(g_hw.num_pkts == 3);
	for (i = 0; i < 3; i++) {
		assert(g_hw.pkts[i].dtype == MIPI_DSI_DCS_LONG_WRITE);
		assert(g_hw.pkts[i].payload == expected_dbv_payload(0));
	}
	assert(g_hw.mutex_depth == 0);
	printf("PASS: repeated updates while blanked never resend 0x28 and keep DBV 0\n");

	/* 3. Unblank transition: exactly one 0x29 then requested DBV */
	g_hw.num_pkts = 0;
	bd.props.power = FB_BLANK_UNBLANK;
	bd.props.brightness = 466;
	assert(exynos_dsim_bl_update_status(&bd) == 0);
	assert(priv.blanked == false);
	assert(exynos_dsim_bl_get_brightness(&bd) == 466);
	assert(g_hw.num_pkts == 2);
	assert(g_hw.pkts[0].dtype == MIPI_DSI_DCS_SHORT_WRITE &&
	       g_hw.pkts[0].dcs_cmd == MIPI_DCS_SET_DISPLAY_ON &&
	       !g_hw.pkts[0].wrote_payload);
	assert(g_hw.pkts[1].dtype == MIPI_DSI_DCS_LONG_WRITE &&
	       g_hw.pkts[1].payload == expected_dbv_payload(466));
	printf("PASS: unblank transition emits 0x29 (no payload) then requested DBV 466\n");

	/* 4. Brightness change while awake does NOT emit 0x29 or 0x28 */
	g_hw.num_pkts = 0;
	bd.props.brightness = 1200;
	assert(exynos_dsim_bl_update_status(&bd) == 0);
	assert(g_hw.num_pkts == 1);
	assert(g_hw.pkts[0].dtype == MIPI_DSI_DCS_LONG_WRITE &&
	       g_hw.pkts[0].payload == expected_dbv_payload(1200));
	printf("PASS: brightness change while awake emits only 0x51 DBV\n");

	/* 5. Zero brightness with bl_power=0 also sends 0x28->DBV 0, restore sends 0x29->min_dbv clamped */
	g_hw.num_pkts = 0;
	bd.props.brightness = 0;
	assert(exynos_dsim_bl_update_status(&bd) == 0);
	assert(priv.blanked == true);
	assert(g_hw.num_pkts == 2 && g_hw.pkts[0].dcs_cmd == MIPI_DCS_SET_DISPLAY_OFF &&
	       g_hw.pkts[1].payload == expected_dbv_payload(0));
	g_hw.num_pkts = 0;
	bd.props.brightness = 1; /* clamped to min_dbv=8 */
	assert(exynos_dsim_bl_update_status(&bd) == 0);
	assert(priv.blanked == false);
	assert(g_hw.num_pkts == 2 && g_hw.pkts[0].dcs_cmd == MIPI_DCS_SET_DISPLAY_ON &&
	       g_hw.pkts[1].payload == expected_dbv_payload(8));
	printf("PASS: brightness=0 -> 1 path transitions 0x28/0 and 0x29/min_dbv cleanly\n");

	/* 6. 20 blank/wake cycles stay exact and lock-balanced */
	for (i = 0; i < 20; i++) {
		g_hw.num_pkts = 0;
		bd.props.power = FB_BLANK_POWERDOWN;
		assert(exynos_dsim_bl_update_status(&bd) == 0);
		assert(g_hw.num_pkts == 2 && g_hw.pkts[0].dcs_cmd == MIPI_DCS_SET_DISPLAY_OFF &&
		       g_hw.pkts[1].payload == expected_dbv_payload(0));

		g_hw.num_pkts = 0;
		bd.props.power = FB_BLANK_UNBLANK;
		bd.props.brightness = 466;
		assert(exynos_dsim_bl_update_status(&bd) == 0);
		assert(g_hw.num_pkts == 2 && g_hw.pkts[0].dcs_cmd == MIPI_DCS_SET_DISPLAY_ON &&
		       g_hw.pkts[1].payload == expected_dbv_payload(466));
	}
	assert(g_hw.mutex_depth == 0);
	printf("PASS: 20 consecutive blank/wake cycles emit exact [0x28,0] and [0x29,466]\n");

	/* 7a. TX INTSRC error on 0x28 logs warning, still runs DBV 0 write, unlocks mutex */
	reset_hw();
	init_bl_dev(&priv, &bd, &dev);
	g_hw.fail_intsrc_on_tx_idx = 1;
	bd.props.power = FB_BLANK_POWERDOWN;
	rc = exynos_dsim_bl_update_status(&bd);
	assert(rc == -EIO);
	assert(g_hw.warn_count >= 1);
	assert(g_hw.mutex_depth == 0);
	assert(g_hw.num_pkts == 2);
	assert(g_hw.pkts[0].dcs_cmd == MIPI_DCS_SET_DISPLAY_OFF);
	assert(g_hw.pkts[1].dtype == MIPI_DSI_DCS_LONG_WRITE &&
	       g_hw.pkts[1].payload == expected_dbv_payload(0));
	assert(priv.current_dbv == 0);
	printf("PASS: 0x28 INTSRC error logs warning, still writes DBV 0, and releases mutex\n");

	/* 7b. FIFO drain timeout on 0x28 still executes DBV 0 without hang */
	reset_hw();
	init_bl_dev(&priv, &bd, &dev);
	g_hw.fail_fifo_on_tx_idx = 1;
	bd.props.power = FB_BLANK_POWERDOWN;
	rc = exynos_dsim_bl_update_status(&bd);
	assert(rc == -ETIMEDOUT);
	assert(g_hw.warn_count >= 1);
	assert(g_hw.mutex_depth == 0);
	assert(g_hw.num_pkts == 2);
	assert(g_hw.pkts[0].dcs_cmd == MIPI_DCS_SET_DISPLAY_OFF);
	assert(g_hw.pkts[1].payload == expected_dbv_payload(0));
	assert(*(u32 *)(g_hw.mmio + EXYNOS_DSIM_ESCMODE) == g_hw.initial_escmode);
	printf("PASS: 0x28 FIFO timeout still writes DBV 0 without hang and restores ESCMODE\n");

	/* 7c. Wait-blanking timeout on 0x29 during wake still executes requested DBV without hang */
	reset_hw();
	init_bl_dev(&priv, &bd, &dev);
	priv.blanked = true;
	priv.current_dbv = 0;
	g_hw.fail_wait_blank_on_call = 1; /* first call (0x29) times out, second (0x51) succeeds */
	bd.props.power = FB_BLANK_UNBLANK;
	bd.props.brightness = 466;
	rc = exynos_dsim_bl_update_status(&bd);
	assert(rc == -ETIMEDOUT);
	assert(g_hw.warn_count >= 1);
	assert(g_hw.mutex_depth == 0);
	assert(g_hw.num_pkts == 1); /* 0x29 timed out in wait_blanking, 0x51 still sent cleanly */
	assert(g_hw.pkts[0].dtype == MIPI_DSI_DCS_LONG_WRITE &&
	       g_hw.pkts[0].payload == expected_dbv_payload(466));
	assert(priv.current_dbv == 466);
	printf("PASS: 0x29 blanking-wait timeout still writes requested DBV 466 without wedging\n");

	/* 7d. If 0x28 and 0x51 both fail, mutex is still released and current_dbv preserved */
	reset_hw();
	init_bl_dev(&priv, &bd, &dev);
	g_hw.fail_intsrc_on_tx_idx = 1;
	g_hw.fail_fifo_on_tx_idx = 2;
	bd.props.power = FB_BLANK_POWERDOWN;
	rc = exynos_dsim_bl_update_status(&bd);
	assert(rc == -ETIMEDOUT);
	assert(g_hw.mutex_depth == 0);
	assert(priv.current_dbv == EXYNOS_DSIM_BL_DEFAULT_LEVEL);
	printf("PASS: double TX failure releases mutex cleanly and preserves current_dbv\n");

	/* 8. enable=0 skips hardware writes cleanly and keeps mutex unlocked */
	reset_hw();
	init_bl_dev(&priv, &bd, &dev);
	enable = false;
	bd.props.power = FB_BLANK_POWERDOWN;
	assert(exynos_dsim_bl_update_status(&bd) == 0);
	assert(g_hw.num_pkts == 0);
	assert(g_hw.mutex_depth == 0);
	printf("PASS: module enable=0 skips DSIM0 writes cleanly\n");

	/* 9. off_mode=3 sleep-in/wake + DSC/PPS + snapshot replay restores full register parity */
	{
		size_t si, off = 0;
		u8 live_buf[EXYNOS_DSIM_BL_MAX_TX_BYTES];
		bool saw_dsc = false, saw_pps = false, saw_11 = false;
		bool saw_f7 = false, saw_29 = false, saw_10 = false;

		reset_hw();
		init_bl_dev(&priv, &bd, &dev);
		panel_model_init();
		priv.decon_regs = g_hw.mock_decon_mmio;
		priv.decon_trig_off = 0x30;
		enable = true;
		off_mode = DSIM_BL_OFF_KEY_28_10;
		mask_decon = true;
		wake_reinit = true;
		g_hw.allow_sleep_cmds = true;

		bd.props.power = FB_BLANK_POWERDOWN;
		assert(exynos_dsim_bl_update_status(&bd) == 0);
		assert(priv.blanked == true);
		assert(priv.boot_snap_taken == true);
		assert(priv.decon_held_masked == true);
		assert((g_hw.mock_decon_mmio[0x30 / 4] & EXYNOS_DECON_TRIG_MASK) != 0);
		for (i = 0; i < g_hw.num_pkts; i++) {
			if (g_hw.pkts[i].dtype == MIPI_DSI_DCS_SHORT_WRITE &&
			    g_hw.pkts[i].dcs_cmd == MIPI_DCS_ENTER_SLEEP_MODE)
				saw_10 = true;
		}
		assert(saw_10);
		assert(g_hw.panel_sleeping == true);
		assert(priv.current_dbv == 0);

		g_hw.num_pkts = 0;
		bd.props.power = FB_BLANK_UNBLANK;
		bd.props.brightness = 466;
		assert(exynos_dsim_bl_update_status(&bd) == 0);
		assert(priv.blanked == false);
		assert(priv.decon_held_masked == false);
		assert((g_hw.mock_decon_mmio[0x30 / 4] & EXYNOS_DECON_TRIG_MASK) == 0);
		assert(g_hw.panel_sleeping == false);
		assert(g_hw.panel_keys == 0);
		assert(g_hw.panel_dsc_en && g_hw.panel_pps_valid && g_hw.panel_gamma_latched);
		for (i = 0; i < g_hw.num_pkts; i++) {
			if (g_hw.pkts[i].dtype == MIPI_DSI_COMPRESSION_MODE)
				saw_dsc = true;
			else if (g_hw.pkts[i].dtype == MIPI_DSI_PICTURE_PARAMETER_SET)
				saw_pps = true;
			else if (g_hw.pkts[i].dtype == MIPI_DSI_DCS_SHORT_WRITE &&
				 g_hw.pkts[i].dcs_cmd == MIPI_DCS_EXIT_SLEEP_MODE)
				saw_11 = true;
			else if (g_hw.pkts[i].dtype == MIPI_DSI_DCS_LONG_WRITE &&
				 g_hw.pkts[i].dcs_cmd == 0xf7 && g_hw.pkts[i].data[1] == 0x0f)
				saw_f7 = true;
			else if (g_hw.pkts[i].dtype == MIPI_DSI_DCS_SHORT_WRITE &&
				 g_hw.pkts[i].dcs_cmd == MIPI_DCS_SET_DISPLAY_ON)
				saw_29 = true;
		}
		assert(saw_dsc && saw_pps && saw_11 && saw_f7 && saw_29);
		assert(g_hw.pkts[g_hw.num_pkts - 1].payload == expected_dbv_payload(466));

		/* Verify byte-for-byte parity across EVERY panel slice vs fresh boot */
		assert(exynos_dsim_bl_set_keys(&priv, EXYNOS_DSIM_KEY1 | EXYNOS_DSIM_KEY2 | EXYNOS_DSIM_KEY3, true) == 0);
		for (si = 0; si < ARRAY_SIZE(exynos_dsim_bl_slices); si++) {
			const struct exynos_dsim_bl_slice *s = &exynos_dsim_bl_slices[si];

			assert(priv.snap_valid[si]);
			assert(exynos_dsim_bl_read_span_locked(&priv, s->rd_reg, s->ofs, s->len, live_buf));
			assert(memcmp(&priv.snap_buf[off], live_buf, s->len) == 0);
			off += s->len;
		}
		assert(exynos_dsim_bl_set_keys(&priv, EXYNOS_DSIM_KEY1 | EXYNOS_DSIM_KEY2 | EXYNOS_DSIM_KEY3, false) == 0);
		assert(g_hw.mutex_depth == 0);
		printf("PASS: off_mode=3 sleep-in/wake reinit achieves 100%% byte-for-byte panel register parity\n");
	}

	/* 10. LP DCS readback sets 0x37 + 0x06 BTA, parses 1-byte/2-byte/long/error, verifies ECC, restores CLK_CTRL/DECON */
	{
		struct exynos_dsim_bl_read_res res;

		reset_hw();
		init_bl_dev(&priv, &bd, &dev);
		priv.decon_regs = g_hw.mock_decon_mmio;
		priv.decon_trig_off = 0x30;
		off_mode = DSIM_BL_OFF_28_ONLY;
		mask_decon = false;
		read_prescaler = 0x20;
		g_hw.mock_rxfifo[0] = 0x02009121U; /* DI=0x21, D0=0x91, ECC=0x02 */
		g_hw.mock_rxfifo_len = 1;
		exynos_dsim_bl_read_dcs_locked(&priv, MIPI_DCS_GET_POWER_MODE, 1, &res);
		assert(res.ret == 0);
		assert(res.ecc_ok == true);
		assert(res.data_len == 1 && res.data[0] == 0x91);
		assert((*(u32 *)(g_hw.mmio + EXYNOS_DSIM_CLK_CTRL) & 0xff) == 0x05);
		assert((g_hw.mock_decon_mmio[0x30 / 4] & EXYNOS_DECON_TRIG_MASK) == 0);
		assert(g_hw.num_pkts == 2);
		assert(g_hw.pkts[0].hdr == ((1U << 8) | MIPI_DSI_SET_MAXIMUM_RETURN_PACKET_SIZE));
		assert(g_hw.pkts[1].hdr == (EXYNOS_DSIM_PKTHDR_BTA | ((u32)MIPI_DCS_GET_POWER_MODE << 8) | MIPI_DSI_DCS_READ));

		/* Long read 3 bytes (e.g. 0x04 RDDID): DI=0x1c, len=3, payload=0x112233 */
		g_hw.num_pkts = 0;
		g_hw.mock_rxfifo_pos = 0;
		g_hw.mock_rxfifo_len = 2;
		g_hw.mock_rxfifo[0] = ((u32)exynos_dsim_bl_calc_ecc(0x1c, 3, 0) << 24) | (3U << 8) | 0x1cU;
		g_hw.mock_rxfifo[1] = 0x00332211U;
		exynos_dsim_bl_read_dcs_locked(&priv, MIPI_DCS_GET_DISPLAY_ID, 3, &res);
		assert(res.ret == 0 && res.ecc_ok == true);
		assert(res.data_len == 3 && res.data[0] == 0x11 && res.data[1] == 0x22 && res.data[2] == 0x33);
		read_prescaler = 0;
		printf("PASS: LP DCS readback 0x37 + 0x06 BTA, ECC, short/long framing, CLK/DECON restore\n");
	}

	/* 11. Changing off_mode while blanked still wakes using blank_mode */
	reset_hw();
	init_bl_dev(&priv, &bd, &dev);
	off_mode = DSIM_BL_OFF_KEY_28_10;
	mask_decon = true;
	wake_reinit = false;
	g_hw.allow_sleep_cmds = true;
	bd.props.power = FB_BLANK_POWERDOWN;
	assert(exynos_dsim_bl_update_status(&bd) == 0);
	assert(priv.blanked == true && priv.blank_mode == DSIM_BL_OFF_KEY_28_10);
	off_mode = DSIM_BL_OFF_28_ONLY;
	g_hw.num_pkts = 0;
	bd.props.power = FB_BLANK_UNBLANK;
	bd.props.brightness = 466;
	assert(exynos_dsim_bl_update_status(&bd) == 0);
	assert(priv.blanked == false);
	assert(g_hw.num_pkts == 5);
	assert(g_hw.pkts[1].dcs_cmd == MIPI_DCS_EXIT_SLEEP_MODE);
	assert(g_hw.pkts[2].dcs_cmd == MIPI_DCS_SET_DISPLAY_ON);
	wake_reinit = true;
	printf("PASS: wake preserves blank_mode even when off_mode changes mid-blank\n");

	/* 12. wake_reinit=0 reproduces 0x0F boosting error + slice mismatch; wake_reinit=1 heals it */
	{
		struct exynos_dsim_bl_read_res res;
		size_t si, off = 0;
		u8 live_buf[EXYNOS_DSIM_BL_MAX_TX_BYTES];
		int diffs = 0;

		reset_hw();
		init_bl_dev(&priv, &bd, &dev);
		panel_model_init();
		off_mode = DSIM_BL_OFF_KEY_28_10;
		wake_reinit = false;
		g_hw.allow_sleep_cmds = true;
		bd.props.power = FB_BLANK_POWERDOWN;
		assert(exynos_dsim_bl_update_status(&bd) == 0);
		bd.props.power = FB_BLANK_UNBLANK;
		bd.props.brightness = 466;
		assert(exynos_dsim_bl_update_status(&bd) == 0);

		exynos_dsim_bl_read_dcs_locked(&priv, 0x0f, 1, &res);
		assert(res.ret == 0 && res.data[0] == 0x80); /* Panel Boosting Error */
		assert(exynos_dsim_bl_set_keys(&priv, EXYNOS_DSIM_KEY1 | EXYNOS_DSIM_KEY2 | EXYNOS_DSIM_KEY3, true) == 0);
		for (si = 0; si < ARRAY_SIZE(exynos_dsim_bl_slices); si++) {
			const struct exynos_dsim_bl_slice *s = &exynos_dsim_bl_slices[si];

			assert(exynos_dsim_bl_read_span_locked(&priv, s->rd_reg, s->ofs, s->len, live_buf));
			if (memcmp(&priv.snap_buf[off], live_buf, s->len) != 0)
				diffs++;
			off += s->len;
		}
		assert(exynos_dsim_bl_set_keys(&priv, EXYNOS_DSIM_KEY1 | EXYNOS_DSIM_KEY2 | EXYNOS_DSIM_KEY3, false) == 0);
		assert(diffs >= 10);

		/* Now wake_reinit=1 recovers 100% parity using captured boot_snap */
		g_hw.num_pkts = 0;
		wake_reinit = true;
		bd.props.power = FB_BLANK_POWERDOWN;
		assert(exynos_dsim_bl_update_status(&bd) == 0);
		bd.props.power = FB_BLANK_UNBLANK;
		bd.props.brightness = 466;
		assert(exynos_dsim_bl_update_status(&bd) == 0);

		exynos_dsim_bl_read_dcs_locked(&priv, 0x0f, 1, &res);
		assert(res.ret == 0 && res.data[0] == 0xc0);
		off = 0;
		assert(exynos_dsim_bl_set_keys(&priv, EXYNOS_DSIM_KEY1 | EXYNOS_DSIM_KEY2 | EXYNOS_DSIM_KEY3, true) == 0);
		for (si = 0; si < ARRAY_SIZE(exynos_dsim_bl_slices); si++) {
			const struct exynos_dsim_bl_slice *s = &exynos_dsim_bl_slices[si];

			assert(exynos_dsim_bl_read_span_locked(&priv, s->rd_reg, s->ofs, s->len, live_buf));
			assert(memcmp(&priv.snap_buf[off], live_buf, s->len) == 0);
			off += s->len;
		}
		assert(exynos_dsim_bl_set_keys(&priv, EXYNOS_DSIM_KEY1 | EXYNOS_DSIM_KEY2 | EXYNOS_DSIM_KEY3, false) == 0);
		printf("PASS: wake_reinit=0 shows 0x0F=0x80 (%d diffs); wake_reinit=1 heals to 0x0F=0xC0 + 0 diffs\n", diffs);
	}

	/* 13. 5 consecutive sleep-in/wake cycles retain byte-for-byte parity & lock balance */
	{
		size_t si, off;
		u8 live_buf[EXYNOS_DSIM_BL_MAX_TX_BYTES];

		reset_hw();
		init_bl_dev(&priv, &bd, &dev);
		panel_model_init();
		priv.decon_regs = g_hw.mock_decon_mmio;
		priv.decon_trig_off = 0x30;
		off_mode = DSIM_BL_OFF_KEY_28_10;
		mask_decon = true;
		wake_reinit = true;
		g_hw.allow_sleep_cmds = true;

		for (i = 0; i < 5; i++) {
			g_hw.num_pkts = 0;
			bd.props.power = FB_BLANK_POWERDOWN;
			assert(exynos_dsim_bl_update_status(&bd) == 0);
			assert(g_hw.panel_sleeping == true);

			g_hw.num_pkts = 0;
			bd.props.power = FB_BLANK_UNBLANK;
			bd.props.brightness = 466;
			assert(exynos_dsim_bl_update_status(&bd) == 0);
			assert(g_hw.panel_sleeping == false);
			assert(g_hw.panel_keys == 0);
			assert((g_hw.mock_decon_mmio[0x30 / 4] & EXYNOS_DECON_TRIG_MASK) == 0);
		}
		off = 0;
		assert(exynos_dsim_bl_set_keys(&priv, EXYNOS_DSIM_KEY1 | EXYNOS_DSIM_KEY2 | EXYNOS_DSIM_KEY3, true) == 0);
		for (si = 0; si < ARRAY_SIZE(exynos_dsim_bl_slices); si++) {
			const struct exynos_dsim_bl_slice *s = &exynos_dsim_bl_slices[si];

			assert(exynos_dsim_bl_read_span_locked(&priv, s->rd_reg, s->ofs, s->len, live_buf));
			assert(memcmp(&priv.snap_buf[off], live_buf, s->len) == 0);
			off += s->len;
		}
		assert(exynos_dsim_bl_set_keys(&priv, EXYNOS_DSIM_KEY1 | EXYNOS_DSIM_KEY2 | EXYNOS_DSIM_KEY3, false) == 0);
		assert(g_hw.mutex_depth == 0);
		printf("PASS: 5 consecutive sleep-in/wake cycles retain full panel register parity\n");
	}

	/* 14. dcs_reg 4-arg offset+key parsing reads KEY2 gpara slice cleanly and relocks keys */
	{
		struct file f = {};
		struct seq_file m = { .private = &priv };
		const char *cmd = "f4 2 c 2";

		reset_hw();
		init_bl_dev(&priv, &bd, &dev);
		panel_model_init();
		f.f_inode.i_private = &priv;
		assert(dcs_reg_write(&f, cmd, strlen(cmd), NULL) == (ssize_t)strlen(cmd));
		assert(priv.probe_reg == 0xf4 && priv.probe_len == 2 &&
		       priv.probe_ofs == 0x0c && priv.probe_key == 2);
		assert(dcs_reg_show(&m, NULL) == 0);
		assert(g_hw.panel_keys == 0);
		assert(g_hw.mutex_depth == 0);
		printf("PASS: dcs_reg 4-arg gpara+key probe unlocks/reads/relocks cleanly\n");
	}

	/* 15. Compiled-in defaults reach sleep-in (0x10) on idle blank and restore 100% parity on wake */
	{
		struct exynos_dsim_bl_read_res res;
		size_t si, off = 0;
		u8 live_buf[EXYNOS_DSIM_BL_MAX_TX_BYTES];
		bool saw_10 = false, saw_dsc = false, saw_pps = false, saw_11 = false, saw_29 = false;
		int idx_51 = -1, idx_f7 = -1, idx_29 = -1;

		reset_hw();
		init_bl_dev(&priv, &bd, &dev);
		panel_model_init();
		priv.decon_regs = g_hw.mock_decon_mmio;
		priv.decon_trig_off = 0x30;
		enable = true;
		off_mode = compiled_off_mode;
		mask_decon = compiled_mask_decon;
		wake_reinit = compiled_wake_reinit;
		wake_swreset = compiled_wake_swreset;
		wake_diag_retry = compiled_wake_diag_retry;
		bl_sync = compiled_bl_sync;
		priv.blank_mode = (u8)off_mode;
		g_hw.allow_sleep_cmds = true;

		bd.props.power = FB_BLANK_POWERDOWN;
		assert(exynos_dsim_bl_update_status(&bd) == 0);
		assert(priv.blanked == true);
		assert(priv.blank_mode == DSIM_BL_OFF_KEY_28_10);
		assert(priv.decon_held_masked == false);
		assert((g_hw.mock_decon_mmio[0x30 / 4] & EXYNOS_DECON_TRIG_MASK) == 0);
		assert(priv.boot_snap_taken == true);
		assert(priv.current_dbv == 0);
		assert(g_hw.panel_sleeping == true);
		assert(g_hw.panel_display_on == false);
		assert(g_hw.panel_keys == 0);
		for (i = 0; i < g_hw.num_pkts; i++) {
			if (g_hw.pkts[i].dtype == MIPI_DSI_DCS_SHORT_WRITE &&
			    g_hw.pkts[i].dcs_cmd == MIPI_DCS_ENTER_SLEEP_MODE)
				saw_10 = true;
		}
		assert(saw_10);

		g_hw.num_pkts = 0;
		bd.props.power = FB_BLANK_UNBLANK;
		bd.props.brightness = 466;
		assert(exynos_dsim_bl_update_status(&bd) == 0);
		assert(priv.blanked == false);
		assert(g_hw.panel_sleeping == false);
		assert(g_hw.panel_display_on == true);
		assert(g_hw.panel_keys == 0);
		for (i = 0; i < g_hw.num_pkts; i++) {
			if (g_hw.pkts[i].dtype == MIPI_DSI_COMPRESSION_MODE)
				saw_dsc = true;
			else if (g_hw.pkts[i].dtype == MIPI_DSI_PICTURE_PARAMETER_SET)
				saw_pps = true;
			else if (g_hw.pkts[i].dtype == MIPI_DSI_DCS_SHORT_WRITE &&
				 g_hw.pkts[i].dcs_cmd == MIPI_DCS_EXIT_SLEEP_MODE)
				saw_11 = true;
			else if (g_hw.pkts[i].dtype == MIPI_DSI_DCS_SHORT_WRITE &&
				 g_hw.pkts[i].dcs_cmd == MIPI_DCS_SET_DISPLAY_ON) {
				saw_29 = true;
				idx_29 = i;
			} else if (g_hw.pkts[i].dtype == MIPI_DSI_DCS_LONG_WRITE &&
				   g_hw.pkts[i].payload == expected_dbv_payload(466)) {
				idx_51 = i;
			} else if (g_hw.pkts[i].dtype == MIPI_DSI_DCS_LONG_WRITE &&
				   (g_hw.pkts[i].payload & 0xffffU) == 0x0ff7U) {
				idx_f7 = i;
			}
		}
		assert(saw_dsc && saw_pps && saw_11 && saw_29);
		assert(idx_51 >= 0 && idx_f7 > idx_51 && idx_29 > idx_f7);
		assert(priv.current_dbv == 466);

		exynos_dsim_bl_read_dcs_locked(&priv, 0x0f, 1, &res);
		assert(res.ret == 0 && res.data[0] == 0xc0);
		assert(exynos_dsim_bl_set_keys(&priv, EXYNOS_DSIM_KEY1 | EXYNOS_DSIM_KEY2 | EXYNOS_DSIM_KEY3, true) == 0);
		for (si = 0; si < ARRAY_SIZE(exynos_dsim_bl_slices); si++) {
			const struct exynos_dsim_bl_slice *s = &exynos_dsim_bl_slices[si];

			assert(priv.snap_valid[si]);
			assert(exynos_dsim_bl_read_span_locked(&priv, s->rd_reg, s->ofs, s->len, live_buf));
			assert(memcmp(&priv.snap_buf[off], live_buf, s->len) == 0);
			off += s->len;
		}
		assert(exynos_dsim_bl_set_keys(&priv, EXYNOS_DSIM_KEY1 | EXYNOS_DSIM_KEY2 | EXYNOS_DSIM_KEY3, false) == 0);
		assert(g_hw.mutex_depth == 0);
		printf("PASS: compiled-in defaults blank to 0x10 sleep-in (mask_decon=false) and wake with 100%% parity\n");
	}

	/* 16. s6e3had 0x11 bit-6 alternation reproduces with wake_diag_retry=0 and is healed before 0x29 by wake_diag_retry=1 */
	{
		struct exynos_dsim_bl_read_res res;
		size_t si, off;
		u8 live_buf[EXYNOS_DSIM_BL_MAX_TX_BYTES];
		u8 seen[4];

		reset_hw();
		init_bl_dev(&priv, &bd, &dev);
		panel_model_init();
		priv.decon_regs = g_hw.mock_decon_mmio;
		priv.decon_trig_off = 0x30;
		off_mode = DSIM_BL_OFF_KEY_28_10;
		wake_reinit = true;
		wake_swreset = false;
		wake_diag_retry = false;
		g_hw.allow_sleep_cmds = true;
		g_hw.panel_diag_toggle_on_11 = true;

		for (i = 0; i < 4; i++) {
			bd.props.power = FB_BLANK_POWERDOWN;
			assert(exynos_dsim_bl_update_status(&bd) == 0);
			bd.props.power = FB_BLANK_UNBLANK;
			bd.props.brightness = 466;
			assert(exynos_dsim_bl_update_status(&bd) == 0);
			exynos_dsim_bl_read_dcs_locked(&priv, 0x0f, 1, &res);
			assert(res.ret == 0);
			seen[i] = res.data[0];
		}
		assert(seen[0] == 0x80 && seen[1] == 0xc0 && seen[2] == 0x80 && seen[3] == 0xc0);

		/* With wake_swreset=0 + wake_diag_retry=1 (v91), 0x0F heals to 0xC0 via 2x 0x11,
		 * while the 0x10-toggled internal state still alternates on odd/even cycles. */
		wake_diag_retry = true;
		for (i = 0; i < 10; i++) {
			int cnt_11 = 0, k;

			bd.props.power = FB_BLANK_POWERDOWN;
			assert(exynos_dsim_bl_update_status(&bd) == 0);

			g_hw.num_pkts = 0;
			g_hw.panel_diag_at_29 = 0;
			bd.props.power = FB_BLANK_UNBLANK;
			bd.props.brightness = 466;
			assert(exynos_dsim_bl_update_status(&bd) == 0);
			assert(priv.decon_held_masked == false);
			assert(g_hw.panel_keys == 0);
			assert(g_hw.panel_diag_at_29 == 0xc0);
			assert(g_hw.panel_slpin_alt_at_29 == ((i % 2) == 0));

			for (k = 0; k < g_hw.num_pkts; k++) {
				if (g_hw.pkts[k].dtype == MIPI_DSI_DCS_SHORT_WRITE &&
				    g_hw.pkts[k].dcs_cmd == MIPI_DCS_EXIT_SLEEP_MODE)
					cnt_11++;
			}
			assert(cnt_11 == 2);

			exynos_dsim_bl_read_dcs_locked(&priv, 0x0f, 1, &res);
			assert(res.ret == 0 && res.data[0] == 0xc0);

			off = 0;
			assert(exynos_dsim_bl_set_keys(&priv, EXYNOS_DSIM_KEY1 | EXYNOS_DSIM_KEY2 | EXYNOS_DSIM_KEY3, true) == 0);
			for (si = 0; si < ARRAY_SIZE(exynos_dsim_bl_slices); si++) {
				const struct exynos_dsim_bl_slice *s = &exynos_dsim_bl_slices[si];

				assert(exynos_dsim_bl_read_span_locked(&priv, s->rd_reg, s->ofs, s->len, live_buf));
				assert(memcmp(&priv.snap_buf[off], live_buf, s->len) == 0);
				off += s->len;
			}
			assert(exynos_dsim_bl_set_keys(&priv, EXYNOS_DSIM_KEY1 | EXYNOS_DSIM_KEY2 | EXYNOS_DSIM_KEY3, false) == 0);
		}
		assert(g_hw.mutex_depth == 0);
		printf("PASS: wake_diag_retry=1 heals 0x0F=0x80->0xC0 before 0x29 across 10 odd/even cycles\n");
	}

	/* 17. wake_diag_retry=1 adds zero 0x11 retries when 0x0F already reads 0xC0 */
	{
		int cnt_11 = 0, k;

		reset_hw();
		init_bl_dev(&priv, &bd, &dev);
		panel_model_init();
		off_mode = DSIM_BL_OFF_KEY_28_10;
		wake_reinit = true;
		wake_swreset = true;
		wake_diag_retry = true;
		g_hw.allow_sleep_cmds = true;
		g_hw.panel_diag_toggle_on_11 = false;

		bd.props.power = FB_BLANK_POWERDOWN;
		assert(exynos_dsim_bl_update_status(&bd) == 0);
		g_hw.num_pkts = 0;
		bd.props.power = FB_BLANK_UNBLANK;
		bd.props.brightness = 466;
		assert(exynos_dsim_bl_update_status(&bd) == 0);
		for (k = 0; k < g_hw.num_pkts; k++) {
			if (g_hw.pkts[k].dtype == MIPI_DSI_DCS_SHORT_WRITE &&
			    g_hw.pkts[k].dcs_cmd == MIPI_DCS_EXIT_SLEEP_MODE)
				cnt_11++;
		}
		assert(cnt_11 == 1);
		printf("PASS: wake_diag_retry=1 sends single 0x11 when 0x0F already equals 0xC0\n");
	}

	/* 18. wake_swreset=1 (v92 default) clears 0x10-toggled state before DSC/PPS/0x11/0x29 across 10 odd/even cycles */
	{
		struct exynos_dsim_bl_read_res res;
		size_t si, off;
		u8 live_buf[EXYNOS_DSIM_BL_MAX_TX_BYTES];

		reset_hw();
		init_bl_dev(&priv, &bd, &dev);
		panel_model_init();
		priv.decon_regs = g_hw.mock_decon_mmio;
		priv.decon_trig_off = 0x30;
		off_mode = DSIM_BL_OFF_KEY_28_10;
		wake_reinit = true;
		wake_swreset = true;
		wake_diag_retry = true;
		g_hw.allow_sleep_cmds = true;
		/* Pre-seed panel in alternating yellow state to verify causal healing on cycle 1 */
		g_hw.panel_slpin_alt = true;

		for (i = 0; i < 10; i++) {
			int idx_01 = -1, idx_dsc = -1, idx_pps = -1, idx_11 = -1, idx_29 = -1;
			int cnt_01 = 0, cnt_11 = 0, k;

			bd.props.power = FB_BLANK_POWERDOWN;
			assert(exynos_dsim_bl_update_status(&bd) == 0);

			g_hw.num_pkts = 0;
			g_hw.panel_slpin_alt_at_29 = true;
			g_hw.panel_diag_at_29 = 0;
			bd.props.power = FB_BLANK_UNBLANK;
			bd.props.brightness = 466;
			assert(exynos_dsim_bl_update_status(&bd) == 0);

			for (k = 0; k < g_hw.num_pkts; k++) {
				if (g_hw.pkts[k].dtype == MIPI_DSI_DCS_SHORT_WRITE &&
				    g_hw.pkts[k].dcs_cmd == MIPI_DCS_SOFT_RESET) {
					if (idx_01 < 0)
						idx_01 = k;
					cnt_01++;
				} else if (g_hw.pkts[k].dtype == MIPI_DSI_COMPRESSION_MODE) {
					if (idx_dsc < 0)
						idx_dsc = k;
				} else if (g_hw.pkts[k].dtype == MIPI_DSI_PICTURE_PARAMETER_SET) {
					if (idx_pps < 0)
						idx_pps = k;
				} else if (g_hw.pkts[k].dtype == MIPI_DSI_DCS_SHORT_WRITE &&
					   g_hw.pkts[k].dcs_cmd == MIPI_DCS_EXIT_SLEEP_MODE) {
					if (idx_11 < 0)
						idx_11 = k;
					cnt_11++;
				} else if (g_hw.pkts[k].dtype == MIPI_DSI_DCS_SHORT_WRITE &&
					   g_hw.pkts[k].dcs_cmd == MIPI_DCS_SET_DISPLAY_ON) {
					idx_29 = k;
				}
			}

			assert(cnt_01 == 1 && cnt_11 == 1);
			assert(idx_01 >= 0 && idx_01 < idx_dsc && idx_dsc < idx_pps &&
			       idx_pps < idx_11 && idx_11 < idx_29);
			assert(g_hw.panel_slpin_alt_at_29 == false);
			assert(g_hw.panel_diag_at_29 == 0xc0);
			assert(g_hw.panel_keys == 0);
			assert(priv.decon_held_masked == false);
			assert(g_hw.num_pkts < EXYNOS_DSIM_BL_JOURNAL_LEN);

			exynos_dsim_bl_read_dcs_locked(&priv, 0x0f, 1, &res);
			assert(res.ret == 0 && res.data[0] == 0xc0);

			off = 0;
			assert(exynos_dsim_bl_set_keys(&priv, EXYNOS_DSIM_KEY1 | EXYNOS_DSIM_KEY2 | EXYNOS_DSIM_KEY3, true) == 0);
			for (si = 0; si < ARRAY_SIZE(exynos_dsim_bl_slices); si++) {
				const struct exynos_dsim_bl_slice *s = &exynos_dsim_bl_slices[si];

				assert(exynos_dsim_bl_read_span_locked(&priv, s->rd_reg, s->ofs, s->len, live_buf));
				assert(memcmp(&priv.snap_buf[off], live_buf, s->len) == 0);
				off += s->len;
			}
			assert(exynos_dsim_bl_set_keys(&priv, EXYNOS_DSIM_KEY1 | EXYNOS_DSIM_KEY2 | EXYNOS_DSIM_KEY3, false) == 0);
		}
		assert(g_hw.mutex_depth == 0);
		printf("PASS: wake_swreset=1 sends 0x01 before DSC/PPS/0x11, clears 0x10-toggled state and keeps 0x0F=0xC0 across 10 cycles\n");
	}

	/* 19. bl_sync=1 (#142) wraps every brightness level with KEY1/KEY2, ELVSS, Normal WRCTRLD, DBV-dependent VAINT, IRC, ACL, and 0xF7 0x0F latch */
	{
		static const u32 levels[] = { 100, 124, 129, 300, 500, 700, 1000, 1400, 1700, 1960, 2047 };
		u8 boot_vaint = 0, boot_elvss = 0, boot_wrctrld = 0, boot_acl = 0;
		u8 vaint_live = 0xff, wrctrld_live = 0, elvss_live = 0, acl_live = 0;
		size_t li;

		reset_hw();
		init_bl_dev(&priv, &bd, &dev);
		panel_model_init();
		off_mode = DSIM_BL_OFF_KEY_28_10;
		wake_reinit = true;
		wake_swreset = true;
		bl_sync = true;
		g_hw.allow_sleep_cmds = true;

		/* Capture fresh boot snapshot and record its baseline register values */
		assert(exynos_dsim_bl_set_keys(&priv, EXYNOS_DSIM_KEY1 | EXYNOS_DSIM_KEY2, true) == 0);
		assert(exynos_dsim_bl_read_span_locked(&priv, 0xf4, 0x0050, 1, &boot_vaint));
		assert(exynos_dsim_bl_read_span_locked(&priv, 0xc2, 0x0011, 1, &boot_elvss));
		assert(exynos_dsim_bl_read_span_locked(&priv, 0x54, 0x0000, 1, &boot_wrctrld));
		assert(exynos_dsim_bl_read_span_locked(&priv, 0x56, 0x0000, 1, &boot_acl));
		assert(exynos_dsim_bl_set_keys(&priv, EXYNOS_DSIM_KEY1 | EXYNOS_DSIM_KEY2, false) == 0);
		assert(boot_vaint != 0x00);

		bd.props.power = FB_BLANK_POWERDOWN;
		assert(exynos_dsim_bl_update_status(&bd) == 0);
		bd.props.power = FB_BLANK_UNBLANK;
		bd.props.brightness = 466;
		assert(exynos_dsim_bl_update_status(&bd) == 0);

		for (li = 0; li < ARRAY_SIZE(levels); li++) {
			u32 lvl = levels[li];
			int k, idx_51 = -1, idx_53 = -1, idx_f7 = -1;
			bool saw_k1_on = false, saw_k2_on = false, saw_k1_off = false, saw_k2_off = false;

			g_hw.num_pkts = 0;
			bd.props.brightness = (int)lvl;
			assert(exynos_dsim_bl_update_status(&bd) == 0);
			assert(priv.current_dbv == lvl);
			assert(g_hw.panel_keys == 0);

			for (k = 0; k < g_hw.num_pkts; k++) {
				u32 p = g_hw.pkts[k].payload;

				if (g_hw.pkts[k].dtype != MIPI_DSI_DCS_LONG_WRITE)
					continue;
				if (p == 0x00a5a59fU)
					saw_k1_on = true;
				else if (p == 0x005a5af0U)
					saw_k2_on = true;
				else if (p == 0x005a5a9fU)
					saw_k1_off = true;
				else if (p == 0x00a5a5f0U)
					saw_k2_off = true;
				else if (p == expected_dbv_payload(lvl))
					idx_51 = k;
				else if ((p & 0xffU) == MIPI_DCS_WRITE_CONTROL_DISPLAY)
					idx_53 = k;
				else if ((p & 0xffffU) == 0x0ff7U)
					idx_f7 = k;
			}
			assert(saw_k1_on && saw_k2_on && saw_k1_off && saw_k2_off);
			assert(idx_51 > 0 && idx_53 > idx_51 && idx_f7 > idx_53);

			/* Verify panel register model state after each brightness level */
			assert(exynos_dsim_bl_set_keys(&priv, EXYNOS_DSIM_KEY1 | EXYNOS_DSIM_KEY2, true) == 0);
			assert(exynos_dsim_bl_read_span_locked(&priv, 0xf4, 0x0050, 1, &vaint_live));
			assert(exynos_dsim_bl_read_span_locked(&priv, 0xc2, 0x0011, 1, &elvss_live));
			assert(exynos_dsim_bl_read_span_locked(&priv, 0x54, 0x0000, 1, &wrctrld_live));
			assert(exynos_dsim_bl_read_span_locked(&priv, 0x56, 0x0000, 1, &acl_live));
			assert(exynos_dsim_bl_set_keys(&priv, EXYNOS_DSIM_KEY1 | EXYNOS_DSIM_KEY2, false) == 0);

			assert(vaint_live == (lvl <= EXYNOS_DSIM_BL_VAINT_LOW_MAX ? 0x00 : boot_vaint));
			assert(elvss_live == boot_elvss);
			assert((wrctrld_live & 0xc0) == 0);
			assert(wrctrld_live == (boot_wrctrld & ~0xc0));
			assert(acl_live == boot_acl);
		}
		assert(g_hw.mutex_depth == 0);
		printf("PASS: bl_sync=1 sends full s6e3had set_bl sequence (0x51/ELVSS/WRCTRLD/VAINT/IRC/ACL/0xF7) across 100..2047\n");
	}

	/* 24. #151: slow >16.7ms PH_SFR drain (0x00011107 for 1800 reads = 18ms) succeeds */
	assert(EXYNOS_DSIM_BL_FIFO_TIMEOUT_US > 2 * EXYNOS_DSIM_BL_FRAME_PERIOD_US);
	reset_hw();
	init_bl_dev(&priv, &bd, &dev);
	priv.decon_regs = g_hw.mock_decon_mmio;
	priv.decon_trig_off = 0x30;
	bl_sync = true;
	g_hw.drain_after_reads_on_tx_idx = 1; /* KEY1 ON */
	g_hw.drain_after_reads_cnt = 1800;    /* 18 ms (> old 10 ms timeout & > 16.7 ms frame) */
	bd.props.brightness = 900;
	assert(exynos_dsim_bl_update_status(&bd) == 0);
	assert(g_hw.warn_count == 0);
	assert(priv.current_dbv == 900);
	assert(priv.journal[0].ret == 0);
	assert(g_hw.saw_decon_masked_on_pkthdr == true);
	assert((g_hw.mock_decon_mmio[0x30 / 4] & EXYNOS_DECON_TRIG_MASK) == 0);
	assert(g_hw.mutex_depth == 0);
	printf("PASS: #151 18ms PH_SFR drain (>10ms, >16.7ms frame) succeeds with DECON0 TE masked across PKTHDR\n");

	/* 25. #151: late-but-clean drain on deadline boundary is treated as success */
	reset_hw();
	init_bl_dev(&priv, &bd, &dev);
	priv.decon_regs = g_hw.mock_decon_mmio;
	priv.decon_trig_off = 0x30;
	g_hw.drain_after_reads_on_tx_idx = 1;
	g_hw.drain_after_reads_cnt = (EXYNOS_DSIM_BL_FIFO_TIMEOUT_US / 10) + 1;
	bd.props.brightness = 1111;
	assert(exynos_dsim_bl_update_status(&bd) == 0);
	assert(g_hw.warn_count == 0);
	assert(priv.current_dbv == 1111);
	assert((g_hw.mock_decon_mmio[0x30 / 4] & EXYNOS_DECON_TRIG_MASK) == 0);
	assert(g_hw.mutex_depth == 0);
	printf("PASS: #151 late-but-clean deadline boundary drain succeeds without warning\n");

	/* 26. #151: genuinely stuck PH_SFR still fails -ETIMEDOUT + diagnostics; LP readback also handles 18ms drain */
	reset_hw();
	init_bl_dev(&priv, &bd, &dev);
	priv.decon_regs = g_hw.mock_decon_mmio;
	priv.decon_trig_off = 0x30;
	g_hw.fail_fifo_on_tx_idx = 1;
	bd.props.brightness = 777;
	assert(exynos_dsim_bl_update_status(&bd) == -ETIMEDOUT);
	assert(g_hw.warn_count == 1);
	assert(priv.journal[0].ret == -ETIMEDOUT);
	assert((priv.journal[0].fifo_post & EXYNOS_DSIM_FIFO_TX_EMPTY) == EXYNOS_DSIM_FIFO_EMPTY_PL_SFR);
	assert((g_hw.mock_decon_mmio[0x30 / 4] & EXYNOS_DECON_TRIG_MASK) == 0);
	assert(*(u32 *)(g_hw.mmio + EXYNOS_DSIM_ESCMODE) == g_hw.initial_escmode);
	assert(g_hw.mutex_depth == 0);

	reset_hw();
	init_bl_dev(&priv, &bd, &dev);
	panel_model_init();
	priv.decon_regs = g_hw.mock_decon_mmio;
	priv.decon_trig_off = 0x30;
	g_hw.drain_after_reads_on_tx_idx = 1; /* 0x37 max return packet size */
	g_hw.drain_after_reads_cnt = 1800;    /* 18 ms drain */
	{
		struct exynos_dsim_bl_read_res res;
		exynos_dsim_bl_read_dcs_locked(&priv, MIPI_DCS_GET_POWER_MODE, 1, &res);
		assert(res.ret == 0);
		assert(res.ecc_ok && res.data_len == 1 && res.data[0] == 0x9f);
	}
	assert(g_hw.mutex_depth == 0);
	printf("PASS: #151 stuck PH_SFR still returns -ETIMEDOUT with tx_journal record and LP readback handles 18ms drain\n");

	/* 27. #225: cleared DECON0 HW_TRIG_EN (0x3060) is restored to 0x3061 on wake and sends >=1 frame before 0x29 */
	reset_hw();
	init_bl_dev(&priv, &bd, &dev);
	panel_model_init();
	priv.decon_regs = g_hw.mock_decon_mmio;
	priv.decon_trig_off = 0x30;
	enable = true;
	off_mode = DSIM_BL_OFF_KEY_28_10;
	mask_decon = false;
	wake_reinit = true;
	wake_swreset = true;
	wake_diag_retry = true;
	bl_sync = true;
	g_hw.allow_sleep_cmds = true;

	bd.props.power = FB_BLANK_POWERDOWN;
	assert(exynos_dsim_bl_update_status(&bd) == 0);
	/* Simulate DECON0 dropping HW_TRIG_EN (0x3061 -> 0x3060) while blanked */
	g_hw.mock_decon_mmio[0x30 / 4] = 0x00003060U;
	g_hw.warn_count = 0;

	bd.props.power = FB_BLANK_UNBLANK;
	bd.props.brightness = 2047;
	assert(exynos_dsim_bl_update_status(&bd) == 0);
	assert(g_hw.mock_decon_mmio[0x30 / 4] == 0x00003061U);
	assert(g_hw.warn_count >= 1);
	assert(g_hw.panel_frames_before_29 >= 1);
	assert(g_hw.panel_display_on == true);
	assert(g_hw.panel_keys == 0);
	assert(g_hw.mutex_depth == 0);
	printf("PASS: #225 cleared DECON0 HW_TRIG_EN (0x3060->0x3061) restored and >=1 frame scanned before 0x29\n");

	/* 28. #225 negative control: stalled DECON0 (no FRAME_DONE) warns cleanly at 50ms timeout and still unlocks */
	reset_hw();
	init_bl_dev(&priv, &bd, &dev);
	panel_model_init();
	priv.decon_regs = g_hw.mock_decon_mmio;
	priv.decon_trig_off = 0x30;
	enable = true;
	off_mode = DSIM_BL_OFF_KEY_28_10;
	mask_decon = false;
	wake_reinit = true;
	wake_swreset = true;
	wake_diag_retry = true;
	bl_sync = true;
	g_hw.block_frame_done = true;
	g_hw.allow_sleep_cmds = true;

	bd.props.power = FB_BLANK_POWERDOWN;
	assert(exynos_dsim_bl_update_status(&bd) == 0);
	g_hw.warn_count = 0;
	bd.props.power = FB_BLANK_UNBLANK;
	bd.props.brightness = 1023;
	assert(exynos_dsim_bl_update_status(&bd) == 0);
	assert(g_hw.panel_frames_before_29 == 0);
	assert(g_hw.warn_count == 1);
	assert(g_hw.mock_decon_mmio[0x30 / 4] == 0x00003061U);
	assert(g_hw.panel_display_on == true);
	assert(g_hw.mutex_depth == 0);
	printf("PASS: #225 stalled DECON0 FRAME_DONE bounded at 50ms with diagnostic warning and clean wake unlock\n");

	/* 29. #225: KEY1 stays unlocked across FRAME_DONE wait and 0x29, locked only AFTER 0x29; modes 0/1/2/3 intact */
	{
		struct exynos_dsim_bl_read_res res;
		int idx_11 = -1, idx_29 = -1, idx_k1_off = -1, idx_k2_off = -1, idx_k3_off = -1;
		int k;
		bool k1_off_between_11_and_29 = false;

		reset_hw();
		init_bl_dev(&priv, &bd, &dev);
		panel_model_init();
		priv.decon_regs = g_hw.mock_decon_mmio;
		priv.decon_trig_off = 0x30;
		enable = true;
		off_mode = DSIM_BL_OFF_KEY_28_10;
		mask_decon = false;
		wake_reinit = true;
		wake_swreset = true;
		wake_diag_retry = true;
		bl_sync = true;
		g_hw.allow_sleep_cmds = true;

		bd.props.power = FB_BLANK_POWERDOWN;
		assert(exynos_dsim_bl_update_status(&bd) == 0);
		assert(g_hw.panel_sleeping == true && g_hw.panel_display_on == false);
		assert(g_hw.panel_keys == 0);

		g_hw.num_pkts = 0;
		bd.props.power = FB_BLANK_UNBLANK;
		bd.props.brightness = 2047;
		assert(exynos_dsim_bl_update_status(&bd) == 0);

		for (k = 0; k < g_hw.num_pkts; k++) {
			if (g_hw.pkts[k].dtype == MIPI_DSI_DCS_SHORT_WRITE &&
			    g_hw.pkts[k].dcs_cmd == MIPI_DCS_EXIT_SLEEP_MODE) {
				idx_11 = k;
			} else if (g_hw.pkts[k].dtype == MIPI_DSI_DCS_SHORT_WRITE &&
				   g_hw.pkts[k].dcs_cmd == MIPI_DCS_SET_DISPLAY_ON) {
				idx_29 = k;
			} else if (g_hw.pkts[k].dtype == MIPI_DSI_DCS_LONG_WRITE &&
				   g_hw.pkts[k].payload == 0x005a5a9fU) {
				if (idx_11 >= 0 && idx_29 < 0)
					k1_off_between_11_and_29 = true;
				if (idx_29 >= 0 && idx_k1_off < 0)
					idx_k1_off = k;
			} else if (g_hw.pkts[k].dtype == MIPI_DSI_DCS_LONG_WRITE &&
				   g_hw.pkts[k].payload == 0x00a5a5f0U &&
				   idx_11 >= 0 && idx_29 < 0) {
				idx_k2_off = k;
			} else if (g_hw.pkts[k].dtype == MIPI_DSI_DCS_LONG_WRITE &&
				   g_hw.pkts[k].payload == 0x00a5a5fcU &&
				   idx_11 >= 0 && idx_29 < 0) {
				idx_k3_off = k;
			}
		}

		assert(idx_11 >= 0 && idx_29 > idx_11);
		assert(idx_k2_off > idx_11 && idx_k2_off < idx_29);
		assert(idx_k3_off > idx_11 && idx_k3_off < idx_29);
		assert(!k1_off_between_11_and_29);
		assert(idx_k1_off > idx_29);
		assert(g_hw.panel_frames_before_29 >= 1);
		assert(g_hw.mock_decon_mmio[0x30 / 4] == 0x00003061U);
		assert(g_hw.panel_display_on == true);
		assert(g_hw.panel_keys == 0);
		assert(g_hw.mutex_depth == 0);

		exynos_dsim_bl_read_dcs_locked(&priv, MIPI_DCS_GET_POWER_MODE, 1, &res);
		assert(res.ret == 0 && res.ecc_ok && res.data_len == 1 && res.data[0] == 0x9f);

		/* Verify off_mode=0/1/2 ordering semantics remain intact */
		for (k = 0; k <= 2; k++) {
			bool saw_k1_on = false, saw_k1_off = false, saw_10 = false, saw_11 = false;
			int p;

			reset_hw();
			init_bl_dev(&priv, &bd, &dev);
			priv.decon_regs = g_hw.mock_decon_mmio;
			priv.decon_trig_off = 0x30;
			off_mode = k;
			g_hw.allow_sleep_cmds = true;

			bd.props.power = FB_BLANK_POWERDOWN;
			assert(exynos_dsim_bl_update_status(&bd) == 0);
			for (p = 0; p < g_hw.num_pkts; p++) {
				if (g_hw.pkts[p].dtype == MIPI_DSI_DCS_SHORT_WRITE &&
				    g_hw.pkts[p].dcs_cmd == MIPI_DCS_ENTER_SLEEP_MODE)
					saw_10 = true;
			}
			assert(saw_10 == (k == DSIM_BL_OFF_28_10));

			g_hw.num_pkts = 0;
			bd.props.power = FB_BLANK_UNBLANK;
			bd.props.brightness = 500;
			assert(exynos_dsim_bl_update_status(&bd) == 0);
			for (p = 0; p < g_hw.num_pkts; p++) {
				if (g_hw.pkts[p].dtype == MIPI_DSI_DCS_SHORT_WRITE &&
				    g_hw.pkts[p].dcs_cmd == MIPI_DCS_EXIT_SLEEP_MODE)
					saw_11 = true;
				else if (g_hw.pkts[p].dtype == MIPI_DSI_DCS_LONG_WRITE &&
					 g_hw.pkts[p].payload == 0x00a5a59fU)
					saw_k1_on = true;
				else if (g_hw.pkts[p].dtype == MIPI_DSI_DCS_LONG_WRITE &&
					 g_hw.pkts[p].payload == 0x005a5a9fU)
					saw_k1_off = true;
			}
			assert(saw_11 == (k == DSIM_BL_OFF_28_10));
			assert(saw_k1_on == (k == DSIM_BL_OFF_KEY_28 || bl_sync));
			assert(saw_k1_off == (k == DSIM_BL_OFF_KEY_28 || bl_sync));
			assert(g_hw.mutex_depth == 0);
		}
		printf("PASS: #225 KEY1 stays unlocked through FRAME_DONE and 0x29, locked after 0x29 (0x0A=0x9f, modes 0/1/2/3 intact)\n");
	}

	printf("ALL_TESTS_PASSED (29)\n");
	return 0;
}
EOF

cc -Wall -Wextra -Wno-unused-parameter -Werror -O2 -I"${INC_DIR}" -I"${REPO_ROOT}" "${TEST_C}" -o "${TMPDIR_HOST}/test_runner"
"${TMPDIR_HOST}/test_runner"

# Negative control (#225): locking KEY1 before wait_first_frame()/0x29 must fail
NEG_REPO="${TMPDIR_HOST}/neg_repo"
mkdir -p "${NEG_REPO}/drivers/video/backlight"
python3 - "${DRIVER_C}" "${NEG_REPO}/drivers/video/backlight/exynos_dsim_bl.c" <<'PYEOF'
import sys

src = open(sys.argv[1], "r", encoding="utf-8").read()
needle = "\texynos_dsim_bl_wait_first_frame(dsim_bl);"
inject = (
    "\tif (use_key1) {\n"
    "\t\tr = exynos_dsim_bl_set_keys(dsim_bl, EXYNOS_DSIM_KEY1, false);\n"
    "\t\tif (r)\n"
    "\t\t\tret = r;\n"
    "\t\tuse_key1 = false;\n"
    "\t}\n"
    "\texynos_dsim_bl_wait_first_frame(dsim_bl);"
)
assert src.count(needle) == 1, f"expected 1 wait_first_frame call, got {src.count(needle)}"
open(sys.argv[2], "w", encoding="utf-8").write(src.replace(needle, inject, 1))
PYEOF
cc -Wall -Wextra -Wno-unused-parameter -Werror -O2 -I"${INC_DIR}" -I"${NEG_REPO}" "${TEST_C}" -o "${TMPDIR_HOST}/test_runner_neg"
if ( "${TMPDIR_HOST}/test_runner_neg" ) >/dev/null 2>&1; then
	echo "FAIL: negative control passed when KEY1 was locked before 0x29" >&2
	exit 1
fi
echo "PASS: #225 negative control rejected premature KEY1 lock before 0x29"
