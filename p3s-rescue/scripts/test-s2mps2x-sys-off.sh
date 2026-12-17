#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-only
#
# Host C unit tests compiling and exercising the mainline S2MPS23/ACPM
# power-off path in drivers/regulator/s2mps2x-acpm-regulator.c and
# acpm_pm_enter_wfi() in drivers/firmware/samsung/exynos-acpm.c (#244).

set -euo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "$0")" && pwd)
REPO_ROOT=$(cd -- "${SCRIPT_DIR}/../.." && pwd)
REG_C="${REPO_ROOT}/drivers/regulator/s2mps2x-acpm-regulator.c"
ACPM_C="${REPO_ROOT}/drivers/firmware/samsung/exynos-acpm.c"
DTSI="${REPO_ROOT}/arch/arm64/boot/dts/exynos/exynos2100.dtsi"

for f in "${REG_C}" "${ACPM_C}" "${DTSI}"; do
	if [ ! -f "${f}" ]; then
		echo "FAIL: missing ${f}" >&2
		exit 1
	fi
done

TMPDIR_HOST=$(mktemp -d /tmp/p3s-s2mps2x-sys-off-test.XXXXXX)
trap 'rm -rf "${TMPDIR_HOST}"' EXIT
INC_DIR="${TMPDIR_HOST}/include"
mkdir -p "${INC_DIR}/linux/firmware/samsung" \
	 "${INC_DIR}/linux/mailbox" \
	 "${INC_DIR}/linux/regulator" \
	 "${INC_DIR}/linux/mfd" \
	 "${TMPDIR_HOST}/drivers/regulator" \
	 "${TMPDIR_HOST}/drivers/firmware/samsung"

cat > "${INC_DIR}/linux/types.h" <<'EOF'
#pragma once
#include <stdbool.h>
#include <stdint.h>
#include <stddef.h>
typedef uint8_t u8;
typedef uint16_t u16;
typedef uint32_t u32;
typedef uint64_t u64;
typedef int64_t loff_t;
typedef int32_t s32;
typedef int64_t s64;
typedef u64 resource_size_t;
#define __iomem
#define __counted_by_ptr(x)
EOF

cat > "${INC_DIR}/linux/array_size.h" <<'EOF'
#pragma once
#define ARRAY_SIZE(a) (sizeof(a) / sizeof((a)[0]))
EOF

cat > "${INC_DIR}/linux/bitops.h" <<'EOF'
#pragma once
#include <linux/types.h>
#define BIT(nr) (1UL << (nr))
#define BITS_PER_LONG 64
#define BITS_TO_LONGS(nr) (((nr) + BITS_PER_LONG - 1) / BITS_PER_LONG)
#define DECLARE_BITMAP(name, bits) unsigned long name[BITS_TO_LONGS(bits)]
#define GENMASK(h, l) \
	(((~0ULL) - (1ULL << (l)) + 1) & (~0ULL >> (63 - (h))))
EOF

cat > "${INC_DIR}/linux/bitfield.h" <<'EOF'
#pragma once
#include <linux/bitops.h>
#define FIELD_PREP(mask, val) (((val) << __builtin_ctzll(mask)) & (mask))
#define FIELD_GET(mask, reg) (((reg) & (mask)) >> __builtin_ctzll(mask))
EOF

cat > "${INC_DIR}/linux/bitmap.h" <<'EOF'
#pragma once
#include <linux/bitops.h>
static inline unsigned long find_next_zero_bit(const unsigned long *addr,
						 unsigned long size,
						 unsigned long offset)
{
	unsigned long i;
	for (i = offset; i < size; i++)
		if (!(addr[i / BITS_PER_LONG] & (1UL << (i % BITS_PER_LONG))))
			return i;
	return size;
}
static inline unsigned long find_first_zero_bit(const unsigned long *addr,
						  unsigned long size)
{
	return find_next_zero_bit(addr, size, 0);
}
static inline bool test_and_set_bit_lock(long nr, volatile unsigned long *addr)
{
	unsigned long mask = 1UL << (nr % BITS_PER_LONG);
	unsigned long old = addr[nr / BITS_PER_LONG];
	addr[nr / BITS_PER_LONG] = old | mask;
	return (old & mask) != 0;
}
static inline void clear_bit_unlock(long nr, volatile unsigned long *addr)
{
	addr[nr / BITS_PER_LONG] &= ~(1UL << (nr % BITS_PER_LONG));
}
EOF

cat > "${INC_DIR}/linux/find.h" <<'EOF'
#pragma once
#include <linux/bitmap.h>
EOF

cat > "${INC_DIR}/linux/err.h" <<'EOF'
#pragma once
#include <errno.h>
#include <stdbool.h>
#include <stdint.h>
#ifndef EPROBE_DEFER
#define EPROBE_DEFER 517
#endif
#ifndef ENOTSUPP
#define ENOTSUPP 524
#endif
#ifndef ETIME
#define ETIME 62
#endif
#define MAX_ERRNO 4095
#define IS_ERR(ptr) ((uintptr_t)(ptr) >= (uintptr_t)-MAX_ERRNO)
#define IS_ERR_OR_NULL(ptr) (!(ptr) || IS_ERR(ptr))
#define PTR_ERR(ptr) ((long)(intptr_t)(ptr))
#define ERR_PTR(err) ((void *)(intptr_t)(err))
EOF

cat > "${INC_DIR}/linux/delay.h" <<'EOF'
#pragma once
void mock_udelay(unsigned long us);
void mock_mdelay(unsigned long ms);
#define udelay(us) mock_udelay(us)
#define mdelay(ms) mock_mdelay(ms)
EOF

cat > "${INC_DIR}/linux/of.h" <<'EOF'
#pragma once
#include <linux/types.h>
struct device_node {
	const char *name;
	bool has_pmu;
	bool pmu_defer;
	bool has_wfi_chan;
	u32 wfi_chan;
};
struct of_device_id {
	const char *compatible;
	const void *data;
};
#define MODULE_DEVICE_TABLE(type, name)
int mock_of_property_read_u32(const struct device_node *np,
			      const char *propname, u32 *out_value);
#define of_property_read_u32 mock_of_property_read_u32
struct device_node *mock_of_parse_phandle(const struct device_node *np,
					  const char *name, int idx);
#define of_parse_phandle mock_of_parse_phandle
static inline void of_node_put(struct device_node *np) { (void)np; }
EOF

cat > "${INC_DIR}/linux/of_address.h" <<'EOF'
#pragma once
#include <linux/of.h>
struct resource { u64 start; u64 end; };
static inline int of_address_to_resource(struct device_node *np, int idx,
					 struct resource *r)
{
	(void)np; (void)idx;
	r->start = 0x2039000;
	r->end = 0x2039000 + 0x41000 - 1;
	return 0;
}
static inline u64 resource_size(const struct resource *r)
{
	return r->end - r->start + 1;
}
EOF

cat > "${INC_DIR}/linux/of_platform.h" <<'EOF'
#pragma once
struct device;
static inline int devm_of_platform_populate(struct device *dev)
{
	(void)dev;
	return 0;
}
EOF

cat > "${INC_DIR}/linux/mod_devicetable.h" <<'EOF'
#pragma once
#include <linux/of.h>
EOF

cat > "${INC_DIR}/linux/module.h" <<'EOF'
#pragma once
#define THIS_MODULE NULL
#define MODULE_AUTHOR(x)
#define MODULE_DESCRIPTION(x)
#define MODULE_LICENSE(x)
#define EXPORT_SYMBOL_GPL(x)
static inline bool try_module_get(void *m) { (void)m; return true; }
static inline void module_put(void *m) { (void)m; }
EOF

cat > "${INC_DIR}/linux/device.h" <<'EOF'
#pragma once
#include <stdio.h>
#include <stdlib.h>
#include <linux/array_size.h>
#include <linux/err.h>
#include <linux/types.h>
#include <linux/of.h>
#include <linux/smp.h>
#define GFP_KERNEL 0
#define DL_FLAG_AUTOREMOVE_SUPPLIER 0
#define PROBE_PREFER_ASYNCHRONOUS 0
struct device_driver { void *owner; };
struct device {
	struct device *parent;
	struct device_node *of_node;
	void *drvdata;
	struct device_driver *driver;
};
struct device_link { int dummy; };
void *mock_devm_kzalloc(struct device *dev, size_t size, int gfp);
#define devm_kzalloc mock_devm_kzalloc
#define devm_kcalloc(dev, n, size, gfp) mock_devm_kzalloc((dev), (n) * (size), (gfp))
static inline void *dev_get_drvdata(const struct device *dev) { return dev->drvdata; }
static inline void dev_set_drvdata(struct device *dev, void *data) { dev->drvdata = data; }
static inline const char *dev_name(const struct device *dev) { (void)dev; return "mock-dev"; }
static inline int dev_err_probe(const struct device *dev, int err, const char *fmt, ...)
{
	(void)dev; (void)fmt;
	return err;
}
static inline struct device_link *device_link_add(struct device *c, struct device *s, u32 f)
{
	static struct device_link l;
	(void)c; (void)s; (void)f;
	return &l;
}
static inline int devm_add_action_or_reset(struct device *d, void (*fn)(void *), void *data)
{
	(void)d; (void)fn; (void)data;
	return 0;
}
static inline void *devres_alloc(void (*rel)(struct device *, void *), size_t sz, int gfp)
{
	(void)rel; (void)gfp;
	return calloc(1, sz);
}
static inline void devres_add(struct device *d, void *res) { (void)d; (void)res; }
static inline void devres_free(void *res) { free(res); }
static inline __attribute__((format(printf, 2, 3))) void
mock_dev_printk(const struct device *dev, const char *fmt, ...)
{
	(void)dev;
	(void)fmt;
}
static inline __attribute__((format(printf, 1, 2))) void
mock_pr_printk(const char *fmt, ...)
{
	(void)fmt;
}
#define dev_err(dev, fmt, ...) mock_dev_printk((dev), (fmt), ##__VA_ARGS__)
#define dev_warn(dev, fmt, ...) mock_dev_printk((dev), (fmt), ##__VA_ARGS__)
#define dev_info(dev, fmt, ...) mock_dev_printk((dev), (fmt), ##__VA_ARGS__)
#define dev_vdbg(dev, fmt, ...) mock_dev_printk((dev), (fmt), ##__VA_ARGS__)
#define dev_err_ratelimited(dev, fmt, ...) mock_dev_printk((dev), (fmt), ##__VA_ARGS__)
#define pr_emerg(fmt, ...) mock_pr_printk((fmt), ##__VA_ARGS__)
#define WARN_ON_ONCE(x) (x)
EOF

cat > "${INC_DIR}/linux/platform_device.h" <<'EOF'
#pragma once
#include <linux/device.h>
#define PLATFORM_DEVID_NONE (-1)
struct platform_device {
	struct device dev;
	const struct of_device_id *match;
};
struct platform_driver {
	struct {
		const char *name;
		const struct of_device_id *of_match_table;
		int probe_type;
	} driver;
	int (*probe)(struct platform_device *);
	void (*shutdown)(struct platform_device *);
};
static inline void *platform_get_drvdata(const struct platform_device *pdev)
{
	return pdev->dev.drvdata;
}
static inline void platform_set_drvdata(struct platform_device *pdev, void *data)
{
	pdev->dev.drvdata = data;
}
static inline const void *of_device_get_match_data(const struct device *dev)
{
	const struct platform_device *pdev = (const struct platform_device *)dev;
	return pdev->match ? pdev->match->data : NULL;
}
static inline struct platform_device *of_find_device_by_node(struct device_node *np)
{
	(void)np;
	return NULL;
}
static inline void platform_device_put(struct platform_device *p) { (void)p; }
static inline void put_device(struct device *d) { (void)d; }
static inline struct platform_device *platform_device_register_data(
	struct device *p, const char *n, int id, const void *d, size_t sz)
{
	(void)p; (void)n; (void)id; (void)d; (void)sz;
	return NULL;
}
static inline void platform_device_unregister(struct platform_device *p) { (void)p; }
extern struct platform_driver *test_registered_drv;
#define module_platform_driver(drv) \
	__attribute__((constructor)) static void _reg_##drv(void) { test_registered_drv = &(drv); }
EOF

cat > "${INC_DIR}/linux/regmap.h" <<'EOF'
#pragma once
#include <linux/types.h>
#include <linux/device.h>
#define REGCACHE_NONE 0
struct regmap_config {
	int reg_bits;
	int val_bits;
	unsigned int max_register;
	int (*reg_read)(void *context, unsigned int reg, unsigned int *val);
	int (*reg_write)(void *context, unsigned int reg, unsigned int val);
	int cache_type;
};
struct regmap {
	bool is_pmu;
	void *ctx;
	const struct regmap_config *cfg;
};
struct regmap *mock_devm_regmap_init(struct device *dev, const void *bus,
				     void *ctx, const struct regmap_config *cfg);
#define devm_regmap_init mock_devm_regmap_init
int mock_regmap_read(struct regmap *map, unsigned int reg, unsigned int *val);
int mock_regmap_write(struct regmap *map, unsigned int reg, unsigned int val);
int mock_regmap_update_bits(struct regmap *map, unsigned int reg,
			    unsigned int mask, unsigned int val);
#define regmap_read mock_regmap_read
#define regmap_write mock_regmap_write
#define regmap_update_bits mock_regmap_update_bits
EOF

cat > "${INC_DIR}/linux/mfd/syscon.h" <<'EOF'
#pragma once
#include <linux/regmap.h>
struct regmap *mock_syscon_regmap_lookup_by_phandle(struct device_node *np,
						    const char *prop);
#define syscon_regmap_lookup_by_phandle mock_syscon_regmap_lookup_by_phandle
EOF

cat > "${INC_DIR}/linux/reboot.h" <<'EOF'
#pragma once
#include <linux/device.h>
#define NOTIFY_DONE 0x0000
#define NOTIFY_OK   0x0001
#define SYS_OFF_PRIO_DEFAULT 0
#define SYS_OFF_PRIO_HIGH    192
enum sys_off_mode {
	SYS_OFF_MODE_POWER_OFF_PREPARE,
	SYS_OFF_MODE_POWER_OFF,
	SYS_OFF_MODE_RESTART_PREPARE,
	SYS_OFF_MODE_RESTART,
};
struct sys_off_data {
	void *cb_data;
};
enum system_states {
	SYSTEM_BOOTING,
	SYSTEM_RUNNING,
	SYSTEM_HALT,
	SYSTEM_POWER_OFF,
	SYSTEM_RESTART,
};
extern enum system_states system_state;
int mock_devm_register_sys_off_handler(struct device *dev,
				       enum sys_off_mode mode, int priority,
				       int (*callback)(struct sys_off_data *),
				       void *cb_data);
#define devm_register_sys_off_handler mock_devm_register_sys_off_handler
EOF

cat > "${INC_DIR}/linux/regulator/driver.h" <<'EOF'
#pragma once
#include <linux/device.h>
#include <linux/regmap.h>
#define REGULATOR_MODE_INVALID 0
#define REGULATOR_MODE_NORMAL  1
#define REGULATOR_MODE_IDLE    2
#define REGULATOR_MODE_STANDBY 3
enum regulator_type { REGULATOR_VOLTAGE };
struct regulator_dev {
	struct regmap *regmap;
	const struct regulator_desc *desc;
	void *drvdata;
	int id;
};
struct regulator_ops {
	int (*enable)(struct regulator_dev *);
	int (*disable)(struct regulator_dev *);
	int (*is_enabled)(struct regulator_dev *);
	int (*set_mode)(struct regulator_dev *, unsigned int);
	unsigned int (*get_mode)(struct regulator_dev *);
	int (*list_voltage)(struct regulator_dev *, unsigned);
	int (*get_voltage_sel)(struct regulator_dev *);
};
struct regulator_desc {
	const char *name;
	const char *of_match;
	unsigned int (*of_map_mode)(unsigned int);
	const char *regulators_node;
	int id;
	enum regulator_type type;
	void *owner;
	unsigned int enable_reg;
	unsigned int enable_mask;
	unsigned int enable_val;
	unsigned int disable_val;
	unsigned int enable_time;
	const struct regulator_ops *ops;
	unsigned int min_uV;
	unsigned int uV_step;
	unsigned int n_voltages;
	unsigned int vsel_reg;
	unsigned int vsel_mask;
};
struct regulator_config {
	struct device *dev;
	struct regmap *regmap;
	void *driver_data;
};
static inline void *rdev_get_drvdata(struct regulator_dev *r) { return r->drvdata; }
static inline int rdev_get_id(struct regulator_dev *r) { return r->id; }
static inline int regulator_list_voltage_linear(struct regulator_dev *r, unsigned s)
{
	(void)r; (void)s; return 0;
}
static inline int regulator_get_voltage_sel_regmap(struct regulator_dev *r)
{
	(void)r; return 0;
}
static inline struct regulator_dev *devm_regulator_register(
	struct device *dev, const struct regulator_desc *d,
	const struct regulator_config *cfg)
{
	static struct regulator_dev rdev;
	(void)dev;
	rdev.regmap = cfg->regmap;
	rdev.desc = d;
	rdev.drvdata = cfg->driver_data;
	rdev.id = d->id;
	return &rdev;
}
EOF

cat > "${INC_DIR}/linux/regulator/of_regulator.h" <<'EOF'
#pragma once
EOF

cat > "${INC_DIR}/linux/io.h" <<'EOF'
#pragma once
#include <string.h>
#include <linux/types.h>
#define writel(v, addr) (*(volatile u32 *)(addr) = (u32)(v))
#define readl(addr) (*(const volatile u32 *)(addr))
static inline void __iowrite32_copy(void *to, const void *from, size_t count)
{
	memcpy(to, from, count * sizeof(u32));
}
static inline void __ioread32_copy(void *to, const void *from, size_t count)
{
	memcpy(to, from, count * sizeof(u32));
}
static inline void *devm_ioremap(void *dev, u64 start, u64 size)
{
	(void)dev; (void)start; (void)size;
	return NULL;
}
EOF

cat > "${INC_DIR}/linux/iopoll.h" <<'EOF'
#pragma once
#define readl_poll_timeout(addr, val, cond, sleep_us, timeout_us) \
	({ (void)(sleep_us); (void)(timeout_us); (val) = readl(addr); (cond) ? 0 : -110; })
EOF

cat > "${INC_DIR}/linux/ktime.h" <<'EOF'
#pragma once
#include <linux/types.h>
typedef s64 ktime_t;
#define USEC_PER_MSEC 1000L
static inline ktime_t ktime_get(void) { return 0; }
static inline ktime_t ktime_add_us(ktime_t kt, u64 us) { return kt + (ktime_t)us; }
static inline bool ktime_before(ktime_t a, ktime_t b) { return a < b; }
EOF

cat > "${INC_DIR}/linux/mutex.h" <<'EOF'
#pragma once
struct mutex { int locked; };
static inline void mutex_init(struct mutex *m) { m->locked = 0; }
static inline void mutex_lock(struct mutex *m) { m->locked++; }
static inline void mutex_unlock(struct mutex *m) { m->locked--; }
struct _guard_mutex_s { struct mutex *m; };
static inline void _guard_mutex_cleanup(struct _guard_mutex_s *g)
{
	if (g->m)
		mutex_unlock(g->m);
}
#define _guard_mutex(_m) \
	struct _guard_mutex_s __attribute__((cleanup(_guard_mutex_cleanup))) _gm = { \
		.m = (mutex_lock(_m), (_m)) \
	}; \
	(void)_gm
EOF

cat > "${INC_DIR}/linux/cleanup.h" <<'EOF'
#pragma once
#define guard(_name) _guard_##_name
#define scoped_guard(_name, _lock) \
	for (struct _guard_##_name##_s _sg __attribute__((cleanup(_guard_##_name##_cleanup))) = { .m = (mutex_lock(_lock), (_lock)) }; \
	     _sg.m; _sg.m = NULL)
EOF

cat > "${INC_DIR}/linux/container_of.h" <<'EOF'
#pragma once
#include <stddef.h>
#define container_of(ptr, type, member) \
	((type *)((char *)(ptr) - offsetof(type, member)))
EOF

cat > "${INC_DIR}/linux/math.h" <<'EOF'
#pragma once
#define DIV_ROUND_UP_ULL(ll, d) (((ll) + (d) - 1) / (d))
EOF

cat > "${INC_DIR}/linux/slab.h" <<'EOF'
#pragma once
EOF

cat > "${INC_DIR}/linux/smp.h" <<'EOF'
#pragma once
#define smp_store_release(p, v) (*(p) = (v))
#define smp_load_acquire(p) (*(p))
EOF

cat > "${INC_DIR}/linux/mailbox_client.h" <<'EOF'
#pragma once
#include <linux/device.h>
struct mbox_client { struct device *dev; };
struct mbox_chan { int dummy; };
int mock_mbox_send_message(struct mbox_chan *chan, void *mssg);
void mock_mbox_client_txdone(struct mbox_chan *chan, int r);
#define mbox_send_message mock_mbox_send_message
#define mbox_client_txdone mock_mbox_client_txdone
static inline struct mbox_chan *mbox_request_channel(struct mbox_client *cl, int i)
{
	static struct mbox_chan ch;
	(void)cl; (void)i;
	return &ch;
}
static inline void mbox_free_channel(struct mbox_chan *ch) { (void)ch; }
EOF

cat > "${INC_DIR}/linux/mailbox/exynos-message.h" <<'EOF'
#pragma once
#include <linux/types.h>
#define EXYNOS_MBOX_CHAN_TYPE_DOORBELL 0
struct exynos_mbox_msg {
	u32 chan_id;
	u32 chan_type;
};
EOF

cp "${REPO_ROOT}/include/linux/firmware/samsung/exynos-acpm-protocol.h" \
   "${INC_DIR}/linux/firmware/samsung/exynos-acpm-protocol.h"
cp "${REPO_ROOT}/drivers/firmware/samsung/exynos-acpm.h" \
   "${TMPDIR_HOST}/drivers/firmware/samsung/exynos-acpm.h"

cat > "${TMPDIR_HOST}/drivers/firmware/samsung/exynos-acpm-dvfs.h" <<'EOF'
#pragma once
struct acpm_handle;
static inline int acpm_dvfs_set_rate(struct acpm_handle *h, unsigned int c, unsigned int id, unsigned long r) { (void)h; (void)c; (void)id; (void)r; return 0; }
static inline unsigned long acpm_dvfs_get_rate(struct acpm_handle *h, unsigned int c, unsigned int id) { (void)h; (void)c; (void)id; return 0; }
EOF

cat > "${TMPDIR_HOST}/drivers/firmware/samsung/exynos-acpm-pmic.h" <<'EOF'
#pragma once
struct acpm_handle;
static inline int acpm_pmic_read_reg(struct acpm_handle *h, unsigned int c, u8 t, u8 r, u8 ch, u8 *b) { (void)h; (void)c; (void)t; (void)r; (void)ch; (void)b; return 0; }
static inline int acpm_pmic_bulk_read(struct acpm_handle *h, unsigned int c, u8 t, u8 r, u8 ch, u8 cnt, u8 *b) { (void)h; (void)c; (void)t; (void)r; (void)ch; (void)cnt; (void)b; return 0; }
static inline int acpm_pmic_write_reg(struct acpm_handle *h, unsigned int c, u8 t, u8 r, u8 ch, u8 v) { (void)h; (void)c; (void)t; (void)r; (void)ch; (void)v; return 0; }
static inline int acpm_pmic_bulk_write(struct acpm_handle *h, unsigned int c, u8 t, u8 r, u8 ch, u8 cnt, const u8 *b) { (void)h; (void)c; (void)t; (void)r; (void)ch; (void)cnt; (void)b; return 0; }
static inline int acpm_pmic_update_reg(struct acpm_handle *h, unsigned int c, u8 t, u8 r, u8 ch, u8 v, u8 m) { (void)h; (void)c; (void)t; (void)r; (void)ch; (void)v; (void)m; return 0; }
EOF

cat > "${TMPDIR_HOST}/drivers/firmware/samsung/exynos-acpm-tmu.h" <<'EOF'
#pragma once
struct acpm_handle;
static inline int acpm_tmu_init(struct acpm_handle *h, unsigned int c) { (void)h; (void)c; return 0; }
static inline int acpm_tmu_read_temp(struct acpm_handle *h, unsigned int c, u8 t, int *v) { (void)h; (void)c; (void)t; (void)v; return 0; }
static inline int acpm_tmu_set_threshold(struct acpm_handle *h, unsigned int c, u8 t, const u8 tmp[8], size_t l) { (void)h; (void)c; (void)t; (void)tmp; (void)l; return 0; }
static inline int acpm_tmu_set_interrupt_enable(struct acpm_handle *h, unsigned int c, u8 t, u8 e) { (void)h; (void)c; (void)t; (void)e; return 0; }
static inline int acpm_tmu_tz_control(struct acpm_handle *h, unsigned int c, u8 t, bool e) { (void)h; (void)c; (void)t; (void)e; return 0; }
static inline int acpm_tmu_clear_tz_irq(struct acpm_handle *h, unsigned int c, u8 t) { (void)h; (void)c; (void)t; return 0; }
static inline int acpm_tmu_suspend(struct acpm_handle *h, unsigned int c) { (void)h; (void)c; return 0; }
static inline int acpm_tmu_resume(struct acpm_handle *h, unsigned int c) { (void)h; (void)c; return 0; }
EOF

cat > "${TMPDIR_HOST}/test_reg.c" <<'EOF'
#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include <linux/types.h>
#include <linux/array_size.h>
#include <linux/bitfield.h>
#include <linux/err.h>
#include <linux/device.h>
#include <linux/platform_device.h>
#include <linux/regmap.h>
#include <linux/reboot.h>
#include <linux/firmware/samsung/exynos-acpm-protocol.h>

/* Avoid conflicting macro/struct names before including driver */
struct platform_driver *test_registered_drv;
enum system_states system_state = SYSTEM_RUNNING;

/* Mock state */
static u8 pmic_common_regs[256];
static u8 pmic_regs[256];
static u8 sub_pmic_regs[256];
static u32 pmu_regs[0x4000 / 4];

struct reg_event {
	bool is_pmu;
	bool is_write;
	u32 reg;
	u32 val;
};
static struct reg_event events[1024];
static int event_cnt;

static int inject_pmicid_err;
static int inject_enter_wfi_err;
static int enter_wfi_calls;
static unsigned int enter_wfi_last_chan;
static int enter_wfi_event_idx;
static u32 npu_stat_polls;
static u32 npu_stat_set_after;
static unsigned long total_udelay_us;
static unsigned long total_mdelay_ms;

struct sys_off_entry {
	bool registered;
	int prio;
	int (*cb)(struct sys_off_data *);
	void *cb_data;
};
static struct sys_off_entry sys_off_handlers[4];

static struct regmap mock_pmu_map = { .is_pmu = true };
static struct regmap mock_pmic_map = { .is_pmu = false };

void *mock_devm_kzalloc(struct device *dev, size_t size, int gfp)
{
	(void)dev; (void)gfp;
	return calloc(1, size);
}

void mock_udelay(unsigned long us) { total_udelay_us += us; }
void mock_mdelay(unsigned long ms) { total_mdelay_ms += ms; }

int mock_of_property_read_u32(const struct device_node *np,
			      const char *propname, u32 *out_value)
{
	if (!np || strcmp(propname, "samsung,acpm-wfi-channel") != 0 || !np->has_wfi_chan)
		return -EINVAL;
	*out_value = np->wfi_chan;
	return 0;
}

struct device_node *mock_of_parse_phandle(const struct device_node *np,
					  const char *name, int idx)
{
	(void)np; (void)name; (void)idx;
	return NULL;
}

struct regmap *mock_syscon_regmap_lookup_by_phandle(struct device_node *np,
						    const char *prop)
{
	if (!np || strcmp(prop, "samsung,pmu") != 0)
		return ERR_PTR(-ENODEV);
	if (np->pmu_defer)
		return ERR_PTR(-EPROBE_DEFER);
	if (!np->has_pmu)
		return ERR_PTR(-ENODEV);
	return &mock_pmu_map;
}

struct regmap *mock_devm_regmap_init(struct device *dev, const void *bus,
				     void *ctx, const struct regmap_config *cfg)
{
	(void)dev; (void)bus;
	mock_pmic_map.ctx = ctx;
	mock_pmic_map.cfg = cfg;
	return &mock_pmic_map;
}

static void record_event(bool is_pmu, bool is_write, u32 reg, u32 val)
{
	assert(event_cnt < (int)ARRAY_SIZE(events));
	events[event_cnt++] = (struct reg_event){
		.is_pmu = is_pmu,
		.is_write = is_write,
		.reg = reg,
		.val = val,
	};
}

int mock_regmap_read(struct regmap *map, unsigned int reg, unsigned int *val)
{
	if (map->is_pmu) {
		assert((reg & 3) == 0 && (reg >> 2) < ARRAY_SIZE(pmu_regs));
		if (reg == 0x0a10) {
			npu_stat_polls++;
			if (npu_stat_polls >= npu_stat_set_after && npu_stat_set_after != 0)
				pmu_regs[reg >> 2] |= (1U << 22);
		}
		*val = pmu_regs[reg >> 2];
		record_event(true, false, reg, *val);
		return 0;
	}
	return map->cfg->reg_read(map->ctx, reg, val);
}

int mock_regmap_write(struct regmap *map, unsigned int reg, unsigned int val)
{
	if (map->is_pmu) {
		assert((reg & 3) == 0 && (reg >> 2) < ARRAY_SIZE(pmu_regs));
		pmu_regs[reg >> 2] = val;
		record_event(true, true, reg, val);
		return 0;
	}
	return map->cfg->reg_write(map->ctx, reg, val);
}

int mock_regmap_update_bits(struct regmap *map, unsigned int reg,
			    unsigned int mask, unsigned int val)
{
	unsigned int orig = 0, next;
	int ret = mock_regmap_read(map, reg, &orig);
	if (ret)
		return ret;
	next = (orig & ~mask) | (val & mask);
	return mock_regmap_write(map, reg, next);
}

int mock_devm_register_sys_off_handler(struct device *dev,
				       enum sys_off_mode mode, int priority,
				       int (*callback)(struct sys_off_data *),
				       void *cb_data)
{
	(void)dev;
	assert((unsigned int)mode < ARRAY_SIZE(sys_off_handlers));
	sys_off_handlers[mode] = (struct sys_off_entry){
		.registered = true,
		.prio = priority,
		.cb = callback,
		.cb_data = cb_data,
	};
	return 0;
}

static int mock_pmic_read_reg(struct acpm_handle *h, unsigned int acpm_chan,
			      u8 type, u8 reg, u8 chan, u8 *buf)
{
	(void)h;
	assert(acpm_chan == 2 && chan <= 1);
	if (type == 0) {
		if (inject_pmicid_err)
			return inject_pmicid_err;
		*buf = pmic_common_regs[reg];
		return 0;
	}
	assert(type == 1);
	*buf = (chan == 0) ? pmic_regs[reg] : sub_pmic_regs[reg];
	record_event(false, false, reg, *buf);
	return 0;
}

static int mock_pmic_write_reg(struct acpm_handle *h, unsigned int acpm_chan,
			       u8 type, u8 reg, u8 chan, u8 val)
{
	(void)h;
	assert(acpm_chan == 2 && chan <= 1 && type == 1);
	if (chan == 0)
		pmic_regs[reg] = val;
	else
		sub_pmic_regs[reg] = val;
	record_event(false, true, reg, val);
	return 0;
}

static int mock_enter_wfi(struct acpm_handle *h, unsigned int acpm_chan_id)
{
	(void)h;
	enter_wfi_calls++;
	enter_wfi_last_chan = acpm_chan_id;
	enter_wfi_event_idx = event_cnt;
	return inject_enter_wfi_err;
}

static const struct acpm_ops mock_acpm_ops = {
	.pmic = {
		.read_reg = mock_pmic_read_reg,
		.write_reg = mock_pmic_write_reg,
	},
	.pm = {
		.enter_wfi = mock_enter_wfi,
	},
};

static struct acpm_handle mock_acpm = { .ops = &mock_acpm_ops };

struct acpm_handle *devm_acpm_get_by_node(struct device *dev, struct device_node *np)
{
	(void)dev; (void)np;
	return &mock_acpm;
}

#include "drivers/regulator/s2mps2x-acpm-regulator.c"

static void reset_env(void)
{
	memset(pmic_common_regs, 0, sizeof(pmic_common_regs));
	memset(pmic_regs, 0, sizeof(pmic_regs));
	memset(sub_pmic_regs, 0, sizeof(sub_pmic_regs));
	memset(pmu_regs, 0, sizeof(pmu_regs));
	memset(events, 0, sizeof(events));
	memset(sys_off_handlers, 0, sizeof(sys_off_handlers));
	event_cnt = 0;
	inject_pmicid_err = 0;
	inject_enter_wfi_err = 0;
	enter_wfi_calls = 0;
	enter_wfi_last_chan = 999;
	enter_wfi_event_idx = -1;
	npu_stat_polls = 0;
	npu_stat_set_after = 1;
	total_udelay_us = 0;
	total_mdelay_ms = 0;
	system_state = SYSTEM_RUNNING;
	pmu_regs[EXYNOS2100_PMU_PS_HOLD_CTRL >> 2] = EXYNOS2100_PMU_PS_HOLD_EN;
}

static void init_pdev(struct platform_device *pdev, struct device *parent,
		      struct device_node *np, struct device_node *parent_np,
		      const struct of_device_id *match)
{
	memset(pdev, 0, sizeof(*pdev));
	memset(parent, 0, sizeof(*parent));
	parent->of_node = parent_np;
	pdev->dev.parent = parent;
	pdev->dev.of_node = np;
	pdev->match = match;
}

static int find_write_val(bool is_pmu, u32 reg, u32 *out)
{
	for (int i = 0; i < event_cnt; i++) {
		if (events[i].is_pmu == is_pmu && events[i].is_write && events[i].reg == reg) {
			*out = events[i].val;
			return i;
		}
	}
	return -1;
}

static void test_evt1_poweroff_full_seq(void)
{
	struct platform_device pdev;
	struct device parent;
	struct device_node parent_np = { .name = "acpm" };
	struct device_node pmic_np = { .name = "pmic-main", .has_pmu = true,
				      .has_wfi_chan = true, .wfi_chan = 4 };
	struct sys_off_data off_data;
	u32 val = 0;
	int idx_bb, idx_bc, idx_bd, idx_be;

	reset_env();
	pmic_common_regs[S2MPS23_COMMON_REG_PMICID] = 0x19; /* EVT1+ */
	pmic_regs[S2MPS23_PMIC_REG_0X15] = 0x05;
	pmic_regs[S2MPS23_PMIC_REG_0X17] = 0x00; /* bit 4 clear */
	pmic_regs[S2MPS23_PMIC_REG_0X1B] = 0x01;
	pmic_regs[S2MPS23_PMIC_REG_0XD8] = 0x00;
	pmic_regs[S2MPS23_PMIC_REG_OFFSRC1] = 0x20;
	pmic_regs[S2MPS23_PMIC_REG_OFFSRC2] = 0x04;
	npu_stat_set_after = 4; /* clear for 3 polls, set on 4th */

	init_pdev(&pdev, &parent, &pmic_np, &parent_np, &s2mps2x_of_match[0]);
	assert(test_registered_drv->probe(&pdev) == 0);
	assert(pmic_regs[S2MPS23_PMIC_REG_OFFSRC1] == 0);
	assert(pmic_regs[S2MPS23_PMIC_REG_OFFSRC2] == 0);

	assert(sys_off_handlers[SYS_OFF_MODE_POWER_OFF_PREPARE].registered);
	assert(sys_off_handlers[SYS_OFF_MODE_POWER_OFF_PREPARE].prio == SYS_OFF_PRIO_DEFAULT);
	assert(sys_off_handlers[SYS_OFF_MODE_POWER_OFF].registered);
	assert(sys_off_handlers[SYS_OFF_MODE_POWER_OFF].prio == SYS_OFF_PRIO_HIGH);

	/* Shutdown during SYSTEM_POWER_OFF sets INST_ACOK_EN (0x1b |= 0x04) */
	system_state = SYSTEM_POWER_OFF;
	test_registered_drv->shutdown(&pdev);
	assert(pmic_regs[S2MPS23_PMIC_REG_0X1B] == 0x05);

	/* POWER_OFF_PREPARE executes s2mps23_power_off_seq_wa + ACPM enter_wfi(4) */
	event_cnt = 0;
	off_data.cb_data = sys_off_handlers[SYS_OFF_MODE_POWER_OFF_PREPARE].cb_data;
	assert(sys_off_handlers[SYS_OFF_MODE_POWER_OFF_PREPARE].cb(&off_data) == NOTIFY_OK);

	assert(pmic_regs[S2MPS23_PMIC_REG_0X15] == 0x10);
	assert(pmic_regs[S2MPS23_PMIC_REG_0X17] == 0x20);
	assert(pmic_regs[S2MPS23_PMIC_REG_0XD8] == 0x04);
	idx_bb = find_write_val(false, 0xbb, &val); assert(idx_bb >= 0 && val == 0x81);
	idx_bc = find_write_val(false, 0xbc, &val); assert(idx_bc > idx_bb && val == 0x00);
	idx_bd = find_write_val(false, 0xbd, &val); assert(idx_bd > idx_bc && val == 0xa0);
	idx_be = find_write_val(false, 0xbe, &val); assert(idx_be > idx_bd && val == 0x50);
	assert(total_mdelay_ms == 50);
	assert(enter_wfi_calls == 1 && enter_wfi_last_chan == 4);
	assert(enter_wfi_event_idx > idx_be);

	/* POWER_OFF sets PMU 0x3b20 BIT(13), polls 0x0a10 BIT(22), tags INFORM2 'p', clears PS_HOLD */
	event_cnt = 0;
	total_udelay_us = 0;
	total_mdelay_ms = 0;
	pmu_regs[EXYNOS2100_PMU_INFORM2 >> 2] = 0x12345678U;
	off_data.cb_data = sys_off_handlers[SYS_OFF_MODE_POWER_OFF].cb_data;
	assert(sys_off_handlers[SYS_OFF_MODE_POWER_OFF].cb(&off_data) == NOTIFY_DONE);
	assert(pmu_regs[EXYNOS2100_PMU_NPU_PWR_CTRL >> 2] & EXYNOS2100_PMU_NPU_CTRL_BIT);
	assert(npu_stat_polls == 4);
	assert(total_udelay_us == (3 * 50 + 200));
	assert(pmu_regs[EXYNOS2100_PMU_INFORM2 >> 2] == 0x12705678U);
	{
		u32 tmp = 0;
		int idx_inf2 = find_write_val(true, EXYNOS2100_PMU_INFORM2, &tmp);
		int idx_psh = find_write_val(true, EXYNOS2100_PMU_PS_HOLD_CTRL, &tmp);

		assert(idx_inf2 >= 0 && idx_psh > idx_inf2);
	}
	assert((pmu_regs[EXYNOS2100_PMU_PS_HOLD_CTRL >> 2] & EXYNOS2100_PMU_PS_HOLD_EN) == 0);
}

static void test_evt1_0x17_bit4_set_skips_pre_writes(void)
{
	struct platform_device pdev;
	struct device parent;
	struct device_node parent_np = { .name = "acpm" };
	struct device_node pmic_np = { .name = "pmic-main", .has_pmu = true };
	struct sys_off_data off_data;
	u32 val = 0;

	reset_env();
	pmic_common_regs[S2MPS23_COMMON_REG_PMICID] = 0x19;
	pmic_regs[S2MPS23_PMIC_REG_0X17] = 0x10; /* bit 4 already set */
	pmic_regs[S2MPS23_PMIC_REG_0X15] = 0x03;
	pmic_regs[S2MPS23_PMIC_REG_0XD8] = 0x00;

	init_pdev(&pdev, &parent, &pmic_np, &parent_np, &s2mps2x_of_match[0]);
	assert(test_registered_drv->probe(&pdev) == 0);

	off_data.cb_data = sys_off_handlers[SYS_OFF_MODE_POWER_OFF_PREPARE].cb_data;
	assert(sys_off_handlers[SYS_OFF_MODE_POWER_OFF_PREPARE].cb(&off_data) == NOTIFY_OK);

	assert(find_write_val(false, 0x15, &val) < 0);
	assert(find_write_val(false, 0x17, &val) < 0);
	assert(find_write_val(false, 0xd8, &val) < 0);
	assert(pmic_regs[0xbb] == 0x81 && pmic_regs[0xbc] == 0x00 &&
	       pmic_regs[0xbd] == 0xa0 && pmic_regs[0xbe] == 0x50);
	assert(enter_wfi_calls == 1 && enter_wfi_last_chan == 4);
}

static void test_negative_controls(void)
{
	struct platform_device pdev;
	struct device parent;
	struct device_node parent_np = { .name = "acpm" };
	struct device_node pmic_np;
	struct sys_off_data off_data;
	u32 val = 0;

	/* 1. Reboot (SYSTEM_RESTART) must NOT touch INST_ACOK_EN (0x1b) */
	reset_env();
	pmic_common_regs[S2MPS23_COMMON_REG_PMICID] = 0x19;
	pmic_np = (struct device_node){ .name = "pmic-main", .has_pmu = true };
	init_pdev(&pdev, &parent, &pmic_np, &parent_np, &s2mps2x_of_match[0]);
	assert(test_registered_drv->probe(&pdev) == 0);
	system_state = SYSTEM_RESTART;
	test_registered_drv->shutdown(&pdev);
	assert(find_write_val(false, 0x1b, &val) < 0);

	/* 2. EVT0 (pmic_rev == 0) skips PMIC seq WA and INST_ACOK_EN, still calls enter_wfi */
	reset_env();
	pmic_common_regs[S2MPS23_COMMON_REG_PMICID] = 0x10;
	pmic_np = (struct device_node){ .name = "pmic-main", .has_pmu = true };
	init_pdev(&pdev, &parent, &pmic_np, &parent_np, &s2mps2x_of_match[0]);
	assert(test_registered_drv->probe(&pdev) == 0);
	system_state = SYSTEM_POWER_OFF;
	test_registered_drv->shutdown(&pdev);
	assert(find_write_val(false, 0x1b, &val) < 0);
	off_data.cb_data = sys_off_handlers[SYS_OFF_MODE_POWER_OFF_PREPARE].cb_data;
	assert(sys_off_handlers[SYS_OFF_MODE_POWER_OFF_PREPARE].cb(&off_data) == NOTIFY_OK);
	assert(find_write_val(false, 0xbb, &val) < 0);
	assert(enter_wfi_calls == 1);

	/* 3. S2MPS24 sub-PMIC does not register power-off handlers or touch 0x1b, clears WTSR 0x18 BIT(2) only on POWER_OFF */
	reset_env();
	sub_pmic_regs[S2MPS24_PMIC_REG_0X18] = 0x3d;
	pmic_np = (struct device_node){ .name = "pmic-sub", .has_pmu = true };
	init_pdev(&pdev, &parent, &pmic_np, &parent_np, &s2mps2x_of_match[1]);
	assert(test_registered_drv->probe(&pdev) == 0);
	assert(!sys_off_handlers[SYS_OFF_MODE_POWER_OFF_PREPARE].registered);
	assert(!sys_off_handlers[SYS_OFF_MODE_POWER_OFF].registered);
	event_cnt = 0;
	system_state = SYSTEM_RESTART;
	test_registered_drv->shutdown(&pdev);
	assert(sub_pmic_regs[S2MPS24_PMIC_REG_0X18] == 0x3d);
	assert(event_cnt == 0);
	system_state = SYSTEM_POWER_OFF;
	test_registered_drv->shutdown(&pdev);
	assert(sub_pmic_regs[S2MPS24_PMIC_REG_0X18] == 0x39);
	assert(find_write_val(false, S2MPS23_PMIC_REG_0X1B, &val) < 0);

	/* 4. Missing samsung,pmu property keeps regulator probe functional without poweroff */
	reset_env();
	pmic_np = (struct device_node){ .name = "pmic-main", .has_pmu = false };
	init_pdev(&pdev, &parent, &pmic_np, &parent_np, &s2mps2x_of_match[0]);
	assert(test_registered_drv->probe(&pdev) == 0);
	assert(!sys_off_handlers[SYS_OFF_MODE_POWER_OFF].registered);

	/* 5. PMU 0x0a10 poll timeout still proceeds to clear PS_HOLD_CONTROL */
	reset_env();
	pmic_common_regs[S2MPS23_COMMON_REG_PMICID] = 0x19;
	npu_stat_set_after = 0; /* never sets BIT(22) */
	pmic_np = (struct device_node){ .name = "pmic-main", .has_pmu = true };
	init_pdev(&pdev, &parent, &pmic_np, &parent_np, &s2mps2x_of_match[0]);
	assert(test_registered_drv->probe(&pdev) == 0);
	off_data.cb_data = sys_off_handlers[SYS_OFF_MODE_POWER_OFF].cb_data;
	assert(sys_off_handlers[SYS_OFF_MODE_POWER_OFF].cb(&off_data) == NOTIFY_DONE);
	assert(npu_stat_polls == EXYNOS2100_PMU_NPU_POLL_TRIES);
	assert(total_udelay_us == (EXYNOS2100_PMU_NPU_POLL_TRIES * 50 + 200));
	assert((pmu_regs[EXYNOS2100_PMU_PS_HOLD_CTRL >> 2] & EXYNOS2100_PMU_PS_HOLD_EN) == 0);

	/* 6. ACPM enter_wfi error is tolerated without aborting prepare */
	reset_env();
	pmic_common_regs[S2MPS23_COMMON_REG_PMICID] = 0x19;
	inject_enter_wfi_err = -ETIME;
	pmic_np = (struct device_node){ .name = "pmic-main", .has_pmu = true };
	init_pdev(&pdev, &parent, &pmic_np, &parent_np, &s2mps2x_of_match[0]);
	assert(test_registered_drv->probe(&pdev) == 0);
	off_data.cb_data = sys_off_handlers[SYS_OFF_MODE_POWER_OFF_PREPARE].cb_data;
	assert(sys_off_handlers[SYS_OFF_MODE_POWER_OFF_PREPARE].cb(&off_data) == NOTIFY_OK);
	assert(enter_wfi_calls == 1);
}

int main(void)
{
	test_evt1_poweroff_full_seq();
	test_evt1_0x17_bit4_set_skips_pre_writes();
	test_negative_controls();
	printf("PASS: s2mps2x power-off unit tests (EVT1 seq, INST_ACOK_EN, ACPM WFI, PMU handshake, 6 negative controls)\n");
	return 0;
}
EOF

cat > "${TMPDIR_HOST}/test_acpm.c" <<'EOF'
#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include <linux/types.h>
#include <linux/device.h>
#include <linux/platform_device.h>
#include <linux/mailbox_client.h>
#include <linux/mailbox/exynos-message.h>

struct platform_driver *test_registered_drv;

static int mbox_send_cnt;
static u32 mbox_last_chan;
static int inject_mbox_err;

void mock_udelay(unsigned long us) { (void)us; }

void *mock_devm_kzalloc(struct device *dev, size_t size, int gfp)
{
	(void)dev; (void)gfp;
	return calloc(1, size);
}

int mock_of_property_read_u32(const struct device_node *np,
			      const char *propname, u32 *out_value)
{
	(void)np; (void)propname; (void)out_value;
	return -EINVAL;
}

struct device_node *mock_of_parse_phandle(const struct device_node *np,
					  const char *name, int idx)
{
	(void)np; (void)name; (void)idx;
	return NULL;
}

int mock_mbox_send_message(struct mbox_chan *chan, void *mssg)
{
	struct exynos_mbox_msg *m = mssg;
	(void)chan;
	if (inject_mbox_err)
		return inject_mbox_err;
	mbox_send_cnt++;
	mbox_last_chan = m->chan_id;
	return 0;
}

void mock_mbox_client_txdone(struct mbox_chan *chan, int r)
{
	(void)chan; (void)r;
}

#include "drivers/firmware/samsung/exynos-acpm.c"

static void test_enter_wfi_oneway(void)
{
	struct acpm_info acpm;
	struct device dev = { 0 };
	struct mbox_chan mbox = { 0 };
	u32 tx_ring[4 * 4] = { 0 };
	u32 tx_front = 0, tx_rear = 0;
	u32 rx_front = 0, rx_rear = 0;
	struct acpm_chan chans[5];
	u32 wfi_cmd;

	memset(&acpm, 0, sizeof(acpm));
	memset(chans, 0, sizeof(chans));
	acpm.dev = &dev;
	acpm.num_chans = 5;
	acpm.chans = chans;
	acpm.handle.ops = &exynos_acpm_driver_ops;

	chans[4].acpm = &acpm;
	chans[4].id = 4;
	chans[4].qlen = 4;
	chans[4].mlen = 16;
	chans[4].poll_completion = true;
	chans[4].chan = &mbox;
	chans[4].tx.base = tx_ring;
	chans[4].tx.front = &tx_front;
	chans[4].tx.rear = &tx_rear;
	chans[4].rx.front = &rx_front;
	chans[4].rx.rear = &rx_rear;
	mutex_init(&chans[4].tx_lock);
	mutex_init(&chans[4].rx_lock);

	/* Positive: sends BIT(22) on ch4, advances tx_front, clears seqnum slot without RX wait */
	assert(acpm.handle.ops->pm.enter_wfi(&acpm.handle, 4) == 0);
	assert(mbox_send_cnt == 1 && mbox_last_chan == 4);
	assert(tx_front == 1);
	wfi_cmd = tx_ring[0];
	assert((wfi_cmd & ACPM_PM_CMD_ENTER_WFI) == ACPM_PM_CMD_ENTER_WFI);
	assert(FIELD_GET(ACPM_PROTOCOL_SEQNUM, wfi_cmd) == 1);
	assert(tx_ring[1] == 0 && tx_ring[2] == 0 && tx_ring[3] == 0);
	assert(chans[4].bitmap_seqnum[0] == 0);

	/* Negative control: out-of-range channel -> -EINVAL */
	assert(acpm.handle.ops->pm.enter_wfi(&acpm.handle, 5) == -EINVAL);

	/* Negative control: non-polling channel -> -EOPNOTSUPP */
	chans[4].poll_completion = false;
	assert(acpm.handle.ops->pm.enter_wfi(&acpm.handle, 4) == -EOPNOTSUPP);
	chans[4].poll_completion = true;

	/* Negative control: mailbox error releases seqnum slot */
	inject_mbox_err = -EIO;
	assert(acpm.handle.ops->pm.enter_wfi(&acpm.handle, 4) == -EIO);
	assert(chans[4].bitmap_seqnum[0] == 0);
}

int main(void)
{
	test_enter_wfi_oneway();
	printf("PASS: exynos-acpm enter_wfi unit tests (ch4 BIT(22) TX, no-RX-wait, negative controls)\n");
	return 0;
}
EOF

ln -s "${REG_C}" "${TMPDIR_HOST}/drivers/regulator/s2mps2x-acpm-regulator.c"
ln -s "${ACPM_C}" "${TMPDIR_HOST}/drivers/firmware/samsung/exynos-acpm.c"

gcc -std=gnu11 -Wall -Wextra -Werror \
	-I"${INC_DIR}" -I"${TMPDIR_HOST}" \
	"${TMPDIR_HOST}/test_reg.c" -o "${TMPDIR_HOST}/test_reg"
"${TMPDIR_HOST}/test_reg"

gcc -std=gnu11 -Wall -Wextra -Werror -Wno-sign-compare -Wno-unused-parameter \
	-I"${INC_DIR}" -I"${TMPDIR_HOST}" \
	"${TMPDIR_HOST}/test_acpm.c" -o "${TMPDIR_HOST}/test_acpm"
"${TMPDIR_HOST}/test_acpm"

# Verify DT wiring in exynos2100.dtsi
python3 - "${DTSI}" <<'PYEOF'
import re, sys
dtsi = open(sys.argv[1]).read()
m = re.search(r"main_pmic:\s*pmic-main\s*\{(.*?)\n\t\t\t\};", dtsi, re.S)
assert m, "missing main_pmic node in exynos2100.dtsi"
node = m.group(1)
assert 'compatible = "samsung,s2mps23-acpm-regulator"' in node
assert 'samsung,pmu = <&pmu_system_controller>;' in node
assert 'samsung,acpm-wfi-channel = <4>;' in node
print("PASS: exynos2100.dtsi main_pmic power-off DT wiring verified")
PYEOF
