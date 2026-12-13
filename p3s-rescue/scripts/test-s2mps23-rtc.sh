#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-only
#
# Host C unit test compiling and exercising drivers/rtc/rtc-s2mps23-acpm.c
# against mocked Exynos ACPM PMIC and Linux RTC core interfaces (#143).

set -euo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "$0")" && pwd)
REPO_ROOT=$(cd -- "${SCRIPT_DIR}/../.." && pwd)
DRIVER_C="${REPO_ROOT}/drivers/rtc/rtc-s2mps23-acpm.c"

if [ ! -f "${DRIVER_C}" ]; then
	echo "FAIL: missing ${DRIVER_C}" >&2
	exit 1
fi

TMPDIR_HOST=$(mktemp -d /tmp/p3s-s2mps23-rtc-test.XXXXXX)
trap 'rm -rf "${TMPDIR_HOST}"' EXIT
INC_DIR="${TMPDIR_HOST}/include"
mkdir -p "${INC_DIR}/linux/firmware/samsung"

cat > "${INC_DIR}/linux/types.h" <<'EOF'
#pragma once
#include <stdbool.h>
#include <stdint.h>
#include <stddef.h>
typedef uint8_t u8;
typedef uint16_t u16;
typedef uint32_t u32;
typedef uint64_t u64;
typedef int64_t time64_t;
typedef uint64_t timeu64_t;
EOF

cat > "${INC_DIR}/linux/bitops.h" <<'EOF'
#pragma once
#include <linux/types.h>
#define BIT(nr) (1UL << (nr))
#define BITS_PER_LONG 64
#define BITS_TO_LONGS(nr) (((nr) + BITS_PER_LONG - 1) / BITS_PER_LONG)
static inline int fls(unsigned int x)
{
	return x ? 32 - __builtin_clz(x) : 0;
}
static inline void set_bit(int nr, unsigned long *addr)
{
	addr[nr / BITS_PER_LONG] |= (1UL << (nr % BITS_PER_LONG));
}
static inline void clear_bit(int nr, unsigned long *addr)
{
	addr[nr / BITS_PER_LONG] &= ~(1UL << (nr % BITS_PER_LONG));
}
static inline bool test_bit(int nr, const unsigned long *addr)
{
	return (addr[nr / BITS_PER_LONG] & (1UL << (nr % BITS_PER_LONG))) != 0;
}
EOF

cat > "${INC_DIR}/linux/delay.h" <<'EOF'
#pragma once
void mock_usleep_range(unsigned long min, unsigned long max);
#define usleep_range(min, max) mock_usleep_range((min), (max))
EOF

cat > "${INC_DIR}/linux/err.h" <<'EOF'
#pragma once
#include <errno.h>
#include <stdbool.h>
#include <stdint.h>
#ifndef EPROBE_DEFER
#define EPROBE_DEFER 517
#endif
#define MAX_ERRNO 4095
#define IS_ERR(ptr) ((uintptr_t)(ptr) >= (uintptr_t)-MAX_ERRNO)
#define PTR_ERR(ptr) ((long)(intptr_t)(ptr))
#define ERR_PTR(err) ((void *)(intptr_t)(err))
EOF

cat > "${INC_DIR}/linux/of.h" <<'EOF'
#pragma once
#include <linux/types.h>
struct device_node {
	const char *name;
	bool has_acpm_chan;
	u32 acpm_chan;
};
struct of_device_id {
	const char *compatible;
};
#define MODULE_DEVICE_TABLE(type, name)
int mock_of_property_read_u32(const struct device_node *np,
			      const char *propname, u32 *out_value);
#define of_property_read_u32 mock_of_property_read_u32
EOF

cat > "${INC_DIR}/linux/interrupt.h" <<'EOF'
#pragma once
#include <linux/device.h>
typedef int irqreturn_t;
#define IRQ_NONE 0
#define IRQ_HANDLED 1
#define IRQF_ONESHOT 0x2000
typedef irqreturn_t (*irq_handler_t)(int, void *);
int mock_devm_request_threaded_irq(struct device *dev, unsigned int irq,
				   irq_handler_t handler,
				   irq_handler_t thread_fn,
				   unsigned long irqflags,
				   const char *devname, void *dev_id);
#define devm_request_threaded_irq mock_devm_request_threaded_irq
int mock_enable_irq_wake(unsigned int irq);
int mock_disable_irq_wake(unsigned int irq);
#define enable_irq_wake mock_enable_irq_wake
#define disable_irq_wake mock_disable_irq_wake
EOF

cat > "${INC_DIR}/linux/pm.h" <<'EOF'
#pragma once
#include <linux/device.h>
struct dev_pm_ops {
	int (*suspend)(struct device *dev);
	int (*resume)(struct device *dev);
};
#define DEFINE_SIMPLE_DEV_PM_OPS(name, suspend_fn, resume_fn) \
	const struct dev_pm_ops name = { \
		.suspend = suspend_fn, \
		.resume = resume_fn, \
	}
#define pm_sleep_ptr(ptr) (ptr)
EOF

cat > "${INC_DIR}/linux/device.h" <<'EOF'
#pragma once
#include <linux/types.h>
#include <linux/of.h>
#define GFP_KERNEL 0
struct dev_pm_ops;
struct device {
	struct device *parent;
	struct device_node *of_node;
	void *drvdata;
	bool can_wakeup;
};
void *mock_devm_kzalloc(struct device *dev, size_t size, int gfp);
#define devm_kzalloc mock_devm_kzalloc
static inline void *dev_get_drvdata(const struct device *dev)
{
	return dev->drvdata;
}
static inline void dev_set_drvdata(struct device *dev, void *data)
{
	dev->drvdata = data;
}
static inline int dev_err_probe(const struct device *dev, int err,
				const char *fmt, ...)
{
	(void)dev;
	(void)fmt;
	return err;
}
static inline int device_init_wakeup(struct device *dev, bool enable)
{
	dev->can_wakeup = enable;
	return 0;
}
static inline bool device_may_wakeup(struct device *dev)
{
	return dev->can_wakeup;
}
void mock_pm_wakeup_event(struct device *dev, unsigned int msec);
#define pm_wakeup_event mock_pm_wakeup_event
EOF

cat > "${INC_DIR}/linux/platform_device.h" <<'EOF'
#pragma once
#include <linux/device.h>
struct platform_device {
	struct device dev;
};
static inline void platform_set_drvdata(struct platform_device *pdev,
					void *data)
{
	dev_set_drvdata(&pdev->dev, data);
}
int mock_platform_get_irq_optional(struct platform_device *pdev, unsigned int num);
#define platform_get_irq_optional mock_platform_get_irq_optional
struct platform_driver {
	int (*probe)(struct platform_device *);
	struct {
		const char *name;
		const struct of_device_id *of_match_table;
		const struct dev_pm_ops *pm;
	} driver;
};
#define module_platform_driver(drv) \
	struct platform_driver *test_exported_driver = &(drv)
EOF

cat > "${INC_DIR}/linux/module.h" <<'EOF'
#pragma once
#define MODULE_DESCRIPTION(d)
#define MODULE_LICENSE(l)
EOF

cat > "${INC_DIR}/linux/rtc.h" <<'EOF'
#pragma once
#include <linux/bitops.h>
#include <linux/device.h>
#include <linux/types.h>

#define RTC_FEATURE_ALARM		0
#define RTC_FEATURE_NEED_WEEK_DAY	2
#define RTC_FEATURE_CNT			8

#define RTC_TIMESTAMP_BEGIN_2000	946684800LL
#define RTC_TIMESTAMP_END_2099		4102444799LL

struct rtc_time {
	int tm_sec;
	int tm_min;
	int tm_hour;
	int tm_mday;
	int tm_mon;
	int tm_year;
	int tm_wday;
	int tm_yday;
	int tm_isdst;
};

#define RTC_IRQF 0x80
#define RTC_AF   0x20

struct rtc_wkalrm {
	unsigned char enabled;
	unsigned char pending;
	struct rtc_time time;
};

struct rtc_class_ops {
	int (*read_time)(struct device *, struct rtc_time *);
	int (*set_time)(struct device *, struct rtc_time *);
	int (*read_alarm)(struct device *, struct rtc_wkalrm *);
	int (*set_alarm)(struct device *, struct rtc_wkalrm *);
	int (*alarm_irq_enable)(struct device *, unsigned int enabled);
};

struct rtc_device {
	struct device dev;
	const struct rtc_class_ops *ops;
	unsigned long features[BITS_TO_LONGS(RTC_FEATURE_CNT)];
	time64_t range_min;
	timeu64_t range_max;
};

struct rtc_device *devm_rtc_allocate_device(struct device *dev);
int devm_rtc_register_device(struct rtc_device *rtc);
int rtc_valid_tm(struct rtc_time *tm);
void rtc_update_irq(struct rtc_device *rtc, unsigned long num, unsigned long events);
EOF

cp "${REPO_ROOT}/include/linux/firmware/samsung/exynos-acpm-protocol.h" \
   "${INC_DIR}/linux/firmware/samsung/exynos-acpm-protocol.h"

cat > "${TMPDIR_HOST}/test_rtc.c" <<'EOF'
#include <assert.h>
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "rtc-s2mps23-acpm.c"

extern struct platform_driver *test_exported_driver;

/* Mock ACPM PMIC register bank */
static u8 pmic_regs[256];
static bool pmic_write_forbidden[256];
static int write_log_reg[64];
static u8 write_log_val[64];
static int write_log_cnt;
static unsigned long usleep_calls;
static int inject_read_err;
static int inject_write_err;
static int inject_bulk_read_err;
static int inject_bulk_write_err;
static unsigned int last_acpm_chan = 999;
static u8 last_acpm_type = 255;
static u8 last_acpm_speedy = 255;

static struct rtc_device mock_rtc_dev;
static bool rtc_allocated;
static bool rtc_registered;
static bool acpm_return_err;
static int acpm_err_code = -EPROBE_DEFER;
static int mock_irq_num = 105;
static irq_handler_t registered_thread_fn;
static void *registered_irq_dev_id;
static unsigned int registered_irq;
static int wake_enable_count;
static unsigned long rtc_irq_updates;
static unsigned long pm_wakeup_events;

int mock_platform_get_irq_optional(struct platform_device *pdev, unsigned int num)
{
	(void)pdev;
	(void)num;
	return mock_irq_num;
}

int mock_devm_request_threaded_irq(struct device *dev, unsigned int irq,
				   irq_handler_t handler,
				   irq_handler_t thread_fn,
				   unsigned long irqflags,
				   const char *devname, void *dev_id)
{
	(void)dev;
	(void)handler;
	(void)irqflags;
	(void)devname;
	registered_irq = irq;
	registered_thread_fn = thread_fn;
	registered_irq_dev_id = dev_id;
	return 0;
}

int mock_enable_irq_wake(unsigned int irq)
{
	assert(irq == registered_irq);
	wake_enable_count++;
	return 0;
}

int mock_disable_irq_wake(unsigned int irq)
{
	assert(irq == registered_irq);
	wake_enable_count--;
	return 0;
}

void mock_pm_wakeup_event(struct device *dev, unsigned int msec)
{
	(void)dev;
	(void)msec;
	pm_wakeup_events++;
}

void rtc_update_irq(struct rtc_device *rtc, unsigned long num, unsigned long events)
{
	assert(rtc == &mock_rtc_dev);
	assert(num == 1 && (events & (RTC_IRQF | RTC_AF)) == (RTC_IRQF | RTC_AF));
	rtc_irq_updates++;
}

void mock_usleep_range(unsigned long min, unsigned long max)
{
	assert(min >= 1000 && max >= min);
	usleep_calls++;
}

int mock_of_property_read_u32(const struct device_node *np,
			      const char *propname, u32 *out_value)
{
	if (!np || strcmp(propname, "acpm-ipc-channel") != 0 ||
	    !np->has_acpm_chan)
		return -EINVAL;
	*out_value = np->acpm_chan;
	return 0;
}

void *mock_devm_kzalloc(struct device *dev, size_t size, int gfp)
{
	(void)dev;
	(void)gfp;
	return calloc(1, size);
}

struct rtc_device *devm_rtc_allocate_device(struct device *dev)
{
	memset(&mock_rtc_dev, 0, sizeof(mock_rtc_dev));
	mock_rtc_dev.dev.parent = dev;
	set_bit(RTC_FEATURE_ALARM, mock_rtc_dev.features);
	rtc_allocated = true;
	return &mock_rtc_dev;
}

int devm_rtc_register_device(struct rtc_device *rtc)
{
	assert(rtc == &mock_rtc_dev);
	rtc_registered = true;
	return 0;
}

static bool is_leap(int year)
{
	return (!(year % 4) && (year % 100)) || !(year % 400);
}

static int month_days(int month, int year)
{
	static const int days[12] = { 31, 28, 31, 30, 31, 30,
				      31, 31, 30, 31, 30, 31 };
	if (month == 1 && is_leap(year))
		return 29;
	return days[month];
}

int rtc_valid_tm(struct rtc_time *tm)
{
	if (tm->tm_year < 70 ||
	    (unsigned int)tm->tm_mon >= 12 ||
	    tm->tm_mday < 1 ||
	    tm->tm_mday > month_days(tm->tm_mon, tm->tm_year + 1900) ||
	    (unsigned int)tm->tm_hour >= 24 ||
	    (unsigned int)tm->tm_min >= 60 ||
	    (unsigned int)tm->tm_sec >= 60)
		return -EINVAL;
	return 0;
}

static int mock_read_reg(struct acpm_handle *handle, unsigned int chan_id,
			 u8 type, u8 reg, u8 chan, u8 *buf)
{
	(void)handle;
	last_acpm_chan = chan_id;
	last_acpm_type = type;
	last_acpm_speedy = chan;
	if (inject_read_err)
		return inject_read_err;
	*buf = pmic_regs[reg];
	return 0;
}

static int mock_write_reg(struct acpm_handle *handle, unsigned int chan_id,
			  u8 type, u8 reg, u8 chan, u8 value)
{
	(void)handle;
	last_acpm_chan = chan_id;
	last_acpm_type = type;
	last_acpm_speedy = chan;
	if (inject_write_err)
		return inject_write_err;
	assert(!pmic_write_forbidden[reg]);
	pmic_regs[reg] = value;
	if (write_log_cnt < 64) {
		write_log_reg[write_log_cnt] = reg;
		write_log_val[write_log_cnt] = value;
		write_log_cnt++;
	}
	return 0;
}

static int mock_bulk_read(struct acpm_handle *handle, unsigned int chan_id,
			  u8 type, u8 reg, u8 chan, u8 count, u8 *buf)
{
	u8 i;

	(void)handle;
	last_acpm_chan = chan_id;
	last_acpm_type = type;
	last_acpm_speedy = chan;
	if (inject_bulk_read_err)
		return inject_bulk_read_err;
	for (i = 0; i < count; i++)
		buf[i] = pmic_regs[(u8)(reg + i)];
	return 0;
}

static int mock_bulk_write(struct acpm_handle *handle, unsigned int chan_id,
			   u8 type, u8 reg, u8 chan, u8 count, const u8 *buf)
{
	u8 i;

	(void)handle;
	last_acpm_chan = chan_id;
	last_acpm_type = type;
	last_acpm_speedy = chan;
	if (inject_bulk_write_err)
		return inject_bulk_write_err;
	for (i = 0; i < count; i++) {
		u8 r = reg + i;
		assert(!pmic_write_forbidden[r]);
		pmic_regs[r] = buf[i];
	}
	return 0;
}

static const struct acpm_ops mock_acpm_ops = {
	.pmic = {
		.read_reg = mock_read_reg,
		.bulk_read = mock_bulk_read,
		.write_reg = mock_write_reg,
		.bulk_write = mock_bulk_write,
	},
};

static struct acpm_handle mock_acpm = {
	.ops = &mock_acpm_ops,
};

struct acpm_handle *devm_acpm_get_by_node(struct device *dev,
					  struct device_node *np)
{
	(void)dev;
	(void)np;
	if (acpm_return_err)
		return ERR_PTR(acpm_err_code);
	return &mock_acpm;
}

static void reset_hw(void)
{
	int i;

	memset(pmic_regs, 0, sizeof(pmic_regs));
	memset(pmic_write_forbidden, 0, sizeof(pmic_write_forbidden));
	/* Protect WTSR_SMPL (0x01), CAPSEL (0x03), MSEC (0x04), and >= 0x13 */
	pmic_write_forbidden[0x01] = true;
	pmic_write_forbidden[0x03] = true;
	pmic_write_forbidden[0x04] = true;
	for (i = 0x13; i < 256; i++)
		pmic_write_forbidden[i] = true;
	write_log_cnt = 0;
	usleep_calls = 0;
	inject_read_err = 0;
	inject_write_err = 0;
	inject_bulk_read_err = 0;
	inject_bulk_write_err = 0;
	rtc_allocated = false;
	rtc_registered = false;
	acpm_return_err = false;
	mock_irq_num = 105;
	registered_thread_fn = NULL;
	registered_irq_dev_id = NULL;
	registered_irq = 0;
	wake_enable_count = 0;
	rtc_irq_updates = 0;
	pm_wakeup_events = 0;
	last_acpm_chan = 999;
	last_acpm_type = 255;
	last_acpm_speedy = 255;
}

static void init_pdev_hierarchy(struct platform_device *pdev,
				  struct device *pmic_dev,
				  struct device *acpm_dev,
				  struct device_node *pmic_np,
				  struct device_node *acpm_np)
{
	memset(pdev, 0, sizeof(*pdev));
	memset(pmic_dev, 0, sizeof(*pmic_dev));
	memset(acpm_dev, 0, sizeof(*acpm_dev));
	memset(pmic_np, 0, sizeof(*pmic_np));
	memset(acpm_np, 0, sizeof(*acpm_np));

	acpm_np->name = "power-management";
	pmic_np->name = "pmic-main";
	pmic_np->has_acpm_chan = true;
	pmic_np->acpm_chan = 2;

	acpm_dev->of_node = acpm_np;
	pmic_dev->of_node = pmic_np;
	pmic_dev->parent = acpm_dev;
	pdev->dev.parent = pmic_dev;
}

static void test_codec_roundtrips(void)
{
	struct rtc_time in, out;
	u8 regs[S2MPS23_RTC_CNT_REGS];
	int ret;

	/* 2026-12-11 23:44:04 Friday (PM bit must be set) */
	memset(&in, 0, sizeof(in));
	in.tm_year = 126;
	in.tm_mon = 11;
	in.tm_mday = 11;
	in.tm_wday = 5;
	in.tm_hour = 23;
	in.tm_min = 44;
	in.tm_sec = 4;
	assert(s2mps23_rtc_tm_to_regs(&in, regs) == 0);
	assert(regs[S2MPS23_RTC_IDX_SEC] == 4);
	assert(regs[S2MPS23_RTC_IDX_MIN] == 44);
	assert(regs[S2MPS23_RTC_IDX_HOUR] == (23 | S2MPS23_RTC_HOUR_PM_MASK));
	assert(regs[S2MPS23_RTC_IDX_WEEK] == BIT(5));
	assert(regs[S2MPS23_RTC_IDX_DAY] == 11);
	assert(regs[S2MPS23_RTC_IDX_MON] == 12);
	assert(regs[S2MPS23_RTC_IDX_YEAR] == 26);

	s2mps23_rtc_regs_to_tm(regs, &out);
	assert(out.tm_year == 126 && out.tm_mon == 11 && out.tm_mday == 11);
	assert(out.tm_wday == 5 && out.tm_hour == 23 && out.tm_min == 44 &&
	       out.tm_sec == 4);

	/* 2000-01-01 00:00:00 Saturday (lower bound, AM => no PM bit) */
	memset(&in, 0, sizeof(in));
	in.tm_year = 100;
	in.tm_mon = 0;
	in.tm_mday = 1;
	in.tm_wday = 6;
	in.tm_hour = 0;
	assert(s2mps23_rtc_tm_to_regs(&in, regs) == 0);
	assert(regs[S2MPS23_RTC_IDX_HOUR] == 0);
	assert((regs[S2MPS23_RTC_IDX_HOUR] & S2MPS23_RTC_HOUR_PM_MASK) == 0);
	assert(regs[S2MPS23_RTC_IDX_WEEK] == BIT(6));
	assert(regs[S2MPS23_RTC_IDX_YEAR] == 0);
	s2mps23_rtc_regs_to_tm(regs, &out);
	assert(rtc_valid_tm(&out) == 0);
	assert(out.tm_year == 100 && out.tm_wday == 6 && out.tm_hour == 0);

	/* 2099-12-31 12:00:00 Thursday (noon >= 12 sets PM bit) */
	memset(&in, 0, sizeof(in));
	in.tm_year = 199;
	in.tm_mon = 11;
	in.tm_mday = 31;
	in.tm_wday = 4;
	in.tm_hour = 12;
	assert(s2mps23_rtc_tm_to_regs(&in, regs) == 0);
	assert(regs[S2MPS23_RTC_IDX_HOUR] == (12 | S2MPS23_RTC_HOUR_PM_MASK));
	assert(regs[S2MPS23_RTC_IDX_YEAR] == 99);
	s2mps23_rtc_regs_to_tm(regs, &out);
	assert(out.tm_year == 199 && out.tm_hour == 12 && out.tm_wday == 4);

	/* Out of range / invalid inputs rejected */
	in.tm_year = 99; /* 1999 */
	ret = s2mps23_rtc_tm_to_regs(&in, regs);
	assert(ret == -EINVAL);
	in.tm_year = 200; /* 2100 */
	assert(s2mps23_rtc_tm_to_regs(&in, regs) == -EINVAL);
	in.tm_year = 126;
	in.tm_wday = 7;
	assert(s2mps23_rtc_tm_to_regs(&in, regs) == -EINVAL);
	in.tm_wday = 0;
	in.tm_mon = 12;
	assert(s2mps23_rtc_tm_to_regs(&in, regs) == -EINVAL);
}

static void test_probe_and_ops(void)
{
	struct platform_device pdev;
	struct device pmic_dev, acpm_dev;
	struct device_node pmic_np, acpm_np;
	struct rtc_time tm;
	int ret;

	/* Test 1: BCD + 12h ctrl + upper UPDATE bits preserved + stale update cleared */
	reset_hw();
	init_pdev_hierarchy(&pdev, &pmic_dev, &acpm_dev, &pmic_np, &acpm_np);
	pmic_regs[S2MPS23_RTC_REG_UPDATE] = 0xA5; /* bits 7,5 kept; bits 2,0 cleared */
	pmic_regs[S2MPS23_RTC_REG_CTRL] = 0xC1;   /* upper 0xC0 kept, BCD=1, 12h=0 */
	ret = test_exported_driver->probe(&pdev);
	assert(ret == 0);
	assert(rtc_allocated && rtc_registered);
	assert(last_acpm_chan == 2);
	assert(last_acpm_type == 2);
	assert(last_acpm_speedy == 0);
	assert(pmic_regs[S2MPS23_RTC_REG_CTRL] == 0xC2);
	/* Last update write triggered AUDR while keeping 0xA0 */
	assert((pmic_regs[S2MPS23_RTC_REG_UPDATE] & 0xE8) == 0xA0);
	assert(pmic_regs[S2MPS23_RTC_REG_UPDATE] == (0xA0 | S2MPS23_RTC_AUDR_MASK));
	assert(test_bit(RTC_FEATURE_ALARM, mock_rtc_dev.features));
	assert(test_bit(RTC_FEATURE_NEED_WEEK_DAY, mock_rtc_dev.features));
	assert(pdev.dev.can_wakeup);
	assert(registered_irq == 105 && registered_thread_fn != NULL);
	assert(mock_rtc_dev.range_min == RTC_TIMESTAMP_BEGIN_2000);
	assert(mock_rtc_dev.range_max == RTC_TIMESTAMP_END_2099);

	/* Zeroed time registers on read_time must return -EINVAL */
	assert(mock_rtc_dev.ops->read_time(&pdev.dev, &tm) == -EINVAL);
	assert(pmic_regs[S2MPS23_RTC_REG_UPDATE] == (0xA0 | S2MPS23_RTC_RUDR_MASK));

	/* set_time followed by read_time round-trips cleanly */
	memset(&tm, 0, sizeof(tm));
	tm.tm_year = 126;
	tm.tm_mon = 11;
	tm.tm_mday = 11;
	tm.tm_wday = 5;
	tm.tm_hour = 18;
	tm.tm_min = 30;
	tm.tm_sec = 45;
	assert(mock_rtc_dev.ops->set_time(&pdev.dev, &tm) == 0);
	assert(pmic_regs[S2MPS23_RTC_REG_UPDATE] == (0xA0 | S2MPS23_RTC_WUDR_MASK));

	memset(&tm, 0, sizeof(tm));
	assert(mock_rtc_dev.ops->read_time(&pdev.dev, &tm) == 0);
	assert(pmic_regs[S2MPS23_RTC_REG_UPDATE] == (0xA0 | S2MPS23_RTC_RUDR_MASK));
	assert(tm.tm_year == 126 && tm.tm_mon == 11 && tm.tm_mday == 11);
	assert(tm.tm_wday == 5 && tm.tm_hour == 18 && tm.tm_min == 30 &&
	       tm.tm_sec == 45);

	/* Invalid calendar date (Feb 30) returned from regs fails rtc_valid_tm */
	pmic_regs[S2MPS23_RTC_REG_SEC + S2MPS23_RTC_IDX_MON] = 2;
	pmic_regs[S2MPS23_RTC_REG_SEC + S2MPS23_RTC_IDX_DAY] = 30;
	assert(mock_rtc_dev.ops->read_time(&pdev.dev, &tm) == -EINVAL);

	/* Test 2: Already binary+24h and clean UPDATE reg -> minimal writes */
	reset_hw();
	init_pdev_hierarchy(&pdev, &pmic_dev, &acpm_dev, &pmic_np, &acpm_np);
	pmic_regs[S2MPS23_RTC_REG_UPDATE] = 0x20;
	pmic_regs[S2MPS23_RTC_REG_CTRL] = S2MPS23_RTC_MODEL24_MASK;
	assert(test_exported_driver->probe(&pdev) == 0);
	assert(write_log_cnt == 0);

	/* Test 3: Probe defers if ACPM unavailable, fails if bad hierarchy */
	reset_hw();
	init_pdev_hierarchy(&pdev, &pmic_dev, &acpm_dev, &pmic_np, &acpm_np);
	acpm_return_err = true;
	acpm_err_code = -EPROBE_DEFER;
	assert(test_exported_driver->probe(&pdev) == -EPROBE_DEFER);
	pdev.dev.parent = NULL;
	assert(test_exported_driver->probe(&pdev) == -ENODEV);

	/* Test 4: IPC errors propagate on read_time / set_time */
	reset_hw();
	init_pdev_hierarchy(&pdev, &pmic_dev, &acpm_dev, &pmic_np, &acpm_np);
	pmic_regs[S2MPS23_RTC_REG_CTRL] = S2MPS23_RTC_MODEL24_MASK;
	assert(test_exported_driver->probe(&pdev) == 0);
	inject_bulk_read_err = -ETIMEDOUT;
	assert(mock_rtc_dev.ops->read_time(&pdev.dev, &tm) == -ETIMEDOUT);
	inject_bulk_read_err = 0;
	inject_write_err = -EIO;
	assert(mock_rtc_dev.ops->set_time(&pdev.dev, &tm) == -EIO);

	/* Test 5: Stale bootloader ALARM0 enable cleared at probe, set/read/enable/IRQ/PM ops */
	reset_hw();
	init_pdev_hierarchy(&pdev, &pmic_dev, &acpm_dev, &pmic_np, &acpm_np);
	pmic_regs[S2MPS23_RTC_REG_CTRL] = S2MPS23_RTC_MODEL24_MASK;
	pmic_regs[S2MPS23_RTC_REG_ALARM0_SEC] = 0x85;
	pmic_regs[S2MPS23_RTC_REG_ALARM0_SEC + S2MPS23_RTC_IDX_MON] = 0x8c;
	pmic_regs[S2MPS23_RTC_REG_ALARM0_SEC + S2MPS23_RTC_IDX_DAY] = 0x8d;
	pmic_regs[S2MPS23_RTC_REG_ALARM0_SEC + S2MPS23_RTC_IDX_YEAR] = 0x9a;
	assert(test_exported_driver->probe(&pdev) == 0);
	{
		struct rtc_wkalrm alrm;
		memset(&alrm, 0, sizeof(alrm));
		assert(mock_rtc_dev.ops->read_alarm(&pdev.dev, &alrm) == 0);
		assert(alrm.enabled == 0);

		alrm.enabled = 1;
		alrm.time.tm_year = 126;
		alrm.time.tm_mon = 11;
		alrm.time.tm_mday = 13;
		alrm.time.tm_wday = 0;
		alrm.time.tm_hour = 16;
		alrm.time.tm_min = 35;
		alrm.time.tm_sec = 42;
		assert(mock_rtc_dev.ops->set_alarm(&pdev.dev, &alrm) == 0);
		assert(pmic_regs[S2MPS23_RTC_REG_UPDATE] == S2MPS23_RTC_AUDR_MASK);
		assert(pmic_regs[S2MPS23_RTC_REG_ALARM0_SEC] == (42 | S2MPS23_RTC_ALARM_EN_MASK));
		assert((pmic_regs[S2MPS23_RTC_REG_ALARM0_SEC + S2MPS23_RTC_IDX_WEEK] & S2MPS23_RTC_ALARM_EN_MASK) == 0);
		assert(pmic_regs[S2MPS23_RTC_REG_ALARM0_SEC + S2MPS23_RTC_IDX_HOUR] == (16 | S2MPS23_RTC_HOUR_PM_MASK | S2MPS23_RTC_ALARM_EN_MASK));

		memset(&alrm, 0, sizeof(alrm));
		assert(mock_rtc_dev.ops->read_alarm(&pdev.dev, &alrm) == 0);
		assert(alrm.enabled == 1);
		assert(alrm.time.tm_hour == 16 && alrm.time.tm_min == 35 && alrm.time.tm_sec == 42);

		assert(mock_rtc_dev.ops->alarm_irq_enable(&pdev.dev, 0) == 0);
		assert(mock_rtc_dev.ops->read_alarm(&pdev.dev, &alrm) == 0);
		assert(alrm.enabled == 0);
		assert(mock_rtc_dev.ops->alarm_irq_enable(&pdev.dev, 1) == 0);
		assert(mock_rtc_dev.ops->read_alarm(&pdev.dev, &alrm) == 0);
		assert(alrm.enabled == 1);

		assert(registered_thread_fn(registered_irq, registered_irq_dev_id) == IRQ_HANDLED);
		assert(rtc_irq_updates == 1 && pm_wakeup_events == 1);

		assert(test_exported_driver->driver.pm->suspend(&pdev.dev) == 0);
		assert(wake_enable_count == 1);
		assert(test_exported_driver->driver.pm->resume(&pdev.dev) == 0);
		assert(wake_enable_count == 0);
	}

	/* Test 6: Missing IRQ (-ENXIO) disables RTC_FEATURE_ALARM */
	reset_hw();
	init_pdev_hierarchy(&pdev, &pmic_dev, &acpm_dev, &pmic_np, &acpm_np);
	pmic_regs[S2MPS23_RTC_REG_CTRL] = S2MPS23_RTC_MODEL24_MASK;
	mock_irq_num = -ENXIO;
	assert(test_exported_driver->probe(&pdev) == 0);
	assert(!test_bit(RTC_FEATURE_ALARM, mock_rtc_dev.features));
	assert(!pdev.dev.can_wakeup);
}

int main(void)
{
	test_codec_roundtrips();
	test_probe_and_ops();
	printf("PASS: s2mps23-acpm-rtc host unit tests (codec, probe, RUDR/WUDR/AUDR, bounds, errors)\n");
	return 0;
}
EOF

gcc -std=gnu11 -Wall -Wextra -Wno-unused-parameter -Werror \
	-I"${INC_DIR}" -I"${REPO_ROOT}/drivers/rtc" \
	"${TMPDIR_HOST}/test_rtc.c" -o "${TMPDIR_HOST}/test_rtc"
"${TMPDIR_HOST}/test_rtc"
