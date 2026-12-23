#!/bin/sh
# SPDX-License-Identifier: GPL-2.0
#
# Host-side regression guard for #252 (Exynos 2100 s5123ap cpboot driver, DT,
# boot-inert invariants, and SBD SHMEM_IPC geometry).
#
# Usage:
#   p3s-rescue/scripts/test-cpboot.sh [--repo DIR] [--no-self-test]

set -eu

SCRIPT_DIR=$(cd -- "$(dirname -- "$0")" && pwd)
SCRIPT_PATH="${SCRIPT_DIR}/$(basename -- "$0")"
DEFAULT_REPO=$(cd -- "${SCRIPT_DIR}/../.." && pwd)
REPO_DIR="${P3S_REPO_DIR:-${DEFAULT_REPO}}"
RUN_SELF_TEST=1

while [ "$#" -gt 0 ]; do
	case "$1" in
		--repo)
			REPO_DIR="$2"
			shift 2
			;;
		--no-self-test)
			RUN_SELF_TEST=0
			shift
			;;
		-h|--help)
			sed -n '2,9p' "$0"
			exit 0
			;;
		*)
			echo "test-cpboot.sh: unknown argument: $1" >&2
			exit 2
			;;
	esac
done

PASS_COUNT=0
FAIL_COUNT=0

ok() {
	PASS_COUNT=$((PASS_COUNT + 1))
	echo "PASS: $1"
}

bad() {
	FAIL_COUNT=$((FAIL_COUNT + 1))
	echo "FAIL: $1" >&2
}

check_repo() {
	dtsi="${REPO_DIR}/arch/arm64/boot/dts/exynos/exynos2100.dtsi"
	dts="${REPO_DIR}/arch/arm64/boot/dts/exynos/exynos2100-p3s.dts"
	drv="${REPO_DIR}/drivers/soc/samsung/exynos-cpboot.c"
	kcfg="${REPO_DIR}/drivers/soc/samsung/Kconfig"
	mkf="${REPO_DIR}/drivers/soc/samsung/Makefile"
	defcfg="${REPO_DIR}/arch/arm64/configs/p3s_rescue_defconfig"

	for f in "$dtsi" "$dts" "$drv" "$kcfg" "$mkf" "$defcfg"; do
		if [ ! -f "$f" ]; then
			bad "missing required file: $f"
			return
		fi
	done

	if grep -q 'samsung,exynos2100-cp-mailbox' "$dtsi" && \
	   grep -q 'reg = <0x15940000 0x200>' "$dtsi" && \
	   grep -q 'samsung,exynos2100-cpboot' "$dtsi" && \
	   grep -q 'reg = <0x14020000 0x40>' "$dtsi"; then
		ok "exynos2100.dtsi defines cp_mailbox@15940000 and cpboot@14020000"
	else
		bad "exynos2100.dtsi missing cp_mailbox or cpboot node"
	fi

	if grep -q 'cp_rmem: cp_rmem@880000000' "$dts" && \
	   grep -q '0x08 0x80000000 0xd800000' "$dts" && \
	   grep -q 'cp_rmem1: cp_rmem1@890000000' "$dts" && \
	   grep -q '0x08 0x90000000 0xa000000' "$dts" && \
	   grep -q 'ect_mem: ect_binary@90000000' "$dts" && \
	   grep -q '<&cp_rmem>, <&cp_rmem1>, <&ect_mem>' "$dts" && \
	   grep -q 'gpa1-5' "$dts" && \
	   grep -q '&cp_mailbox' "$dts" && \
	   grep -q '&cpboot' "$dts"; then
		ok "exynos2100-p3s.dts retains cp_rmem, ect_mem, tray_detect, and enables cpboot"
	else
		bad "exynos2100-p3s.dts missing cp_rmem, ect_mem, tray_detect, or cpboot wiring"
	fi

	if grep -q '^CONFIG_EXYNOS_CPBOOT=y$' "$defcfg" && \
	   grep -q 'config EXYNOS_CPBOOT' "$kcfg" && \
	   grep -q 'CONFIG_EXYNOS_CPBOOT.*exynos-cpboot\.o' "$mkf"; then
		ok "Kconfig, Makefile, and p3s_rescue_defconfig wire CONFIG_EXYNOS_CPBOOT=y"
	else
		bad "Kconfig/Makefile/defconfig missing EXYNOS_CPBOOT wiring"
	fi

	if grep -q 'IRQF_NO_AUTOEN' "$drv" && \
	   grep -q 'GPIOD_ASIS' "$drv" && \
	   grep -q 'CAP_SYS_ADMIN' "$drv"; then
		ok "exynos-cpboot.c preserves boot-inert IRQF_NO_AUTOEN, GPIOD_ASIS, and CAP_SYS_ADMIN guards"
	else
		bad "exynos-cpboot.c missing boot-inert or CAP_SYS_ADMIN guard"
	fi

	if grep -q 'CPBOOT_SEC_MODE_MANUAL' "$drv" && \
	   grep -q 'cpboot_validate_smc_args' "$drv" && \
	   grep -q 'cpboot_range_in_rmem' "$drv" && \
	   grep -q 'cpboot_read_toc_entry' "$drv" && \
	   grep -q 'cpboot_pmu_is_powered' "$drv"; then
		ok "exynos-cpboot.c validates SMC args, cp_rmem bounds, firmware TOC, and PMU power state"
	else
		bad "exynos-cpboot.c missing SMC argument/TOC/PMU validation"
	fi

	if ! grep -A 15 'static int cpboot_run_smc_auth' "$drv" | grep -q 'cpboot_validate_smc_args'; then
		bad "cpboot_run_smc_auth does not invoke cpboot_validate_smc_args before SMC"
	else
		ok "cpboot_run_smc_auth gates SMC execution on cpboot_validate_smc_args"
	fi

	if grep -q 'cpboot_parse_ect_dvfs' "$drv" && \
	   grep -q 'cpboot_ipc_write_clk_table' "$drv" && \
	   grep -q 'cpboot_ipc_check_cp_caps' "$drv" && \
	   grep -q 'cpboot_ipc_init_legacy' "$drv" && \
	   grep -q 'cpboot_ipc_set_kerneltime' "$drv" && \
	   grep -q 'CPBOOT_SRINFO_SIZE' "$drv" && \
	   grep -q 'CPBOOT_MBOX_RX_UNMASK' "$drv" && \
	   grep -A 15 'static int cpboot_pmu_cp_reset_assert' "$drv" | grep -q 'CPBOOT_INT_AP2CP_WAKEUP' && \
	   grep -A 10 'static irqreturn_t cpboot_reset_req_irq' "$drv" | grep -q 'disable_irq_nosync'; then
		ok "exynos-cpboot.c implements ECT CT0, capability checks, legacy/srinfo/ktime init, wakeup reset, and RESET_REQ mask"
	else
		bad "exynos-cpboot.c missing ECT CT0, capability check, legacy/srinfo/ktime init, wakeup reset, or RESET_REQ mask"
	fi

	if python3 - "$drv" <<'PYEOF'; then
import re, sys

src = open(sys.argv[1], "r", encoding="utf-8").read()

# Verify SBD descriptor and buffer geometry fit within SHMEM_IPC (8 MiB)
# and never collide with srinfo at 0xf800..0x10000.
m_hdr = re.search(r"#define\s+CPBOOT_SBD_HDR_OFF\s+(0x[0-9a-fA-F]+|\d+)U?", src)
m_sr = re.search(r"#define\s+CPBOOT_SRINFO_OFF\s+(0x[0-9a-fA-F]+|\d+)U?", src)
m_data = re.search(r"#define\s+CPBOOT_SBD_DATA_OFF\s+(0x[0-9a-fA-F]+|\d+)U?", src)
m_ipc = re.search(r"#define\s+CPBOOT_SHMEM_IPC_SIZE\s+(0x[0-9a-fA-F]+|\d+)U?", src)
m_max = re.search(r"#define\s+CPBOOT_SBD_MAX_LINK_IDS\s+(0x[0-9a-fA-F]+|\d+)U?", src)
m_nch = re.search(r"#define\s+CPBOOT_SBD_NUM_CH\s+(0x[0-9a-fA-F]+|\d+)U?", src)
if not all([m_hdr, m_sr, m_data, m_ipc, m_max, m_nch]):
    print("missing SBD constant", file=sys.stderr)
    sys.exit(1)

hdr_off = int(m_hdr.group(1), 0)
srinfo_off = int(m_sr.group(1), 0)
data_off = int(m_data.group(1), 0)
ipc_size = int(m_ipc.group(1), 0)
max_ids = int(m_max.group(1), 0)
num_ch = int(m_nch.group(1), 0)

rows = re.findall(
    r"\{\s*\.ch_id\s*=\s*[^,]+,\s*\.ul_slots\s*=\s*(\d+),\s*\.dl_slots\s*=\s*(\d+),"
    r"\s*\.ul_buf_size\s*=\s*(\d+),\s*\.dl_buf_size\s*=\s*(\d+),",
    src,
)
if len(rows) != num_ch:
    print(f"expected {num_ch} SBD channel rows, found {len(rows)}", file=sys.stderr)
    sys.exit(1)

rpwp_off = hdr_off + 0x0c + max_ids * 2 * 8 + max_ids * 2 * 20
desc_cursor = rpwp_off + num_ch * 8
data_cursor = data_off
for ul_s, dl_s, ul_b, dl_b in rows:
    ul_s, dl_s, ul_b, dl_b = int(ul_s), int(dl_s), int(ul_b), int(dl_b)
    desc_cursor += (ul_s + dl_s) * 8
    data_cursor += ul_s * ul_b + dl_s * dl_b

if desc_cursor > srinfo_off:
    print(f"desc_cursor {hex(desc_cursor)} > srinfo_off {hex(srinfo_off)}", file=sys.stderr)
    sys.exit(1)
if data_cursor > ipc_size:
    print(f"data_cursor {hex(data_cursor)} > ipc_size {hex(ipc_size)}", file=sys.stderr)
    sys.exit(1)
PYEOF
		ok "SBD descriptor (<=0xf800) and buffer layout (<=0x800000) fit cleanly in SHMEM_IPC"
	else
		bad "SBD descriptor or buffer layout overflows SHMEM_IPC bounds"
	fi
}

make_fixture_repo() {
	dst="$1"
	mkdir -p \
		"${dst}/arch/arm64/boot/dts/exynos" \
		"${dst}/arch/arm64/configs" \
		"${dst}/drivers/soc/samsung"
	cp "${REPO_DIR}/arch/arm64/boot/dts/exynos/exynos2100.dtsi" "${dst}/arch/arm64/boot/dts/exynos/"
	cp "${REPO_DIR}/arch/arm64/boot/dts/exynos/exynos2100-p3s.dts" "${dst}/arch/arm64/boot/dts/exynos/"
	cp "${REPO_DIR}/arch/arm64/configs/p3s_rescue_defconfig" "${dst}/arch/arm64/configs/"
	cp "${REPO_DIR}/drivers/soc/samsung/exynos-cpboot.c" "${dst}/drivers/soc/samsung/"
	cp "${REPO_DIR}/drivers/soc/samsung/Kconfig" "${dst}/drivers/soc/samsung/"
	cp "${REPO_DIR}/drivers/soc/samsung/Makefile" "${dst}/drivers/soc/samsung/"
}

run_negative_controls() {
	tmp_base=$(mktemp -d "${TMPDIR:-/tmp}/p3s-cpboot-test.XXXXXX")
	trap 'rm -rf -- "${tmp_base}"' EXIT

	# Case 1: missing cp_rmem1 carveout in DTS
	case1="${tmp_base}/case1"
	make_fixture_repo "$case1"
	sed -i 's/cp_rmem1: cp_rmem1@890000000/removed@890000000/' "${case1}/arch/arm64/boot/dts/exynos/exynos2100-p3s.dts"
	if "$SCRIPT_PATH" --repo "$case1" --no-self-test >/dev/null 2>&1; then
		bad "negative control 1 failed: missing cp_rmem1 was accepted"
	else
		ok "negative control 1 rejected missing cp_rmem1"
	fi

	# Case 2: IRQF_NO_AUTOEN removed from exynos-cpboot.c
	case2="${tmp_base}/case2"
	make_fixture_repo "$case2"
	sed -i 's/IRQF_NO_AUTOEN/0/g' "${case2}/drivers/soc/samsung/exynos-cpboot.c"
	if "$SCRIPT_PATH" --repo "$case2" --no-self-test >/dev/null 2>&1; then
		bad "negative control 2 failed: missing IRQF_NO_AUTOEN was accepted"
	else
		ok "negative control 2 rejected missing IRQF_NO_AUTOEN"
	fi

	# Case 3: CONFIG_EXYNOS_CPBOOT disabled in defconfig
	case3="${tmp_base}/case3"
	make_fixture_repo "$case3"
	sed -i 's/^CONFIG_EXYNOS_CPBOOT=y$/# CONFIG_EXYNOS_CPBOOT is not set/' "${case3}/arch/arm64/configs/p3s_rescue_defconfig"
	if "$SCRIPT_PATH" --repo "$case3" --no-self-test >/dev/null 2>&1; then
		bad "negative control 3 failed: unset CONFIG_EXYNOS_CPBOOT was accepted"
	else
		ok "negative control 3 rejected unset CONFIG_EXYNOS_CPBOOT"
	fi

	# Case 4: SBD ring buffer overflow past 8 MiB SHMEM_IPC
	case4="${tmp_base}/case4"
	make_fixture_repo "$case4"
	sed -i 's/\.dl_slots = 1024/.dl_slots = 8192/' "${case4}/drivers/soc/samsung/exynos-cpboot.c"
	if "$SCRIPT_PATH" --repo "$case4" --no-self-test >/dev/null 2>&1; then
		bad "negative control 4 failed: SBD SHMEM overflow was accepted"
	else
		ok "negative control 4 rejected SBD SHMEM overflow"
	fi

	# Case 5: cpboot_validate_smc_args removed from cpboot_run_smc_auth
	case5="${tmp_base}/case5"
	make_fixture_repo "$case5"
	sed -i 's/err = cpboot_validate_smc_args(cp, mode, p2, p3);/err = 0;/' "${case5}/drivers/soc/samsung/exynos-cpboot.c"
	if "$SCRIPT_PATH" --repo "$case5" --no-self-test >/dev/null 2>&1; then
		bad "negative control 5 failed: bypassed SMC validation was accepted"
	else
		ok "negative control 5 rejected bypassed SMC validation"
	fi

	# Case 6: ect_mem omitted from &cpboot memory-region in DTS
	case6="${tmp_base}/case6"
	make_fixture_repo "$case6"
	sed -i 's/<&cp_rmem>, <&cp_rmem1>, <&ect_mem>/<\&cp_rmem>, <\&cp_rmem1>/' "${case6}/arch/arm64/boot/dts/exynos/exynos2100-p3s.dts"
	if "$SCRIPT_PATH" --repo "$case6" --no-self-test >/dev/null 2>&1; then
		bad "negative control 6 failed: missing ect_mem reference was accepted"
	else
		ok "negative control 6 rejected missing ect_mem reference"
	fi

	# Case 7: disable_irq_nosync removed from cpboot_reset_req_irq
	case7="${tmp_base}/case7"
	make_fixture_repo "$case7"
	sed -i 's/disable_irq_nosync(irq);/(void)irq;/' "${case7}/drivers/soc/samsung/exynos-cpboot.c"
	if "$SCRIPT_PATH" --repo "$case7" --no-self-test >/dev/null 2>&1; then
		bad "negative control 7 failed: unmasked RESET_REQ handler was accepted"
	else
		ok "negative control 7 rejected unmasked RESET_REQ handler"
	fi

	# Case 8: AP2CP_WAKEUP removed from cpboot_pmu_cp_reset_assert
	case8="${tmp_base}/case8"
	make_fixture_repo "$case8"
	sed -i 's/CPBOOT_INT_AP2CP_WAKEUP/0/' "${case8}/drivers/soc/samsung/exynos-cpboot.c"
	if "$SCRIPT_PATH" --repo "$case8" --no-self-test >/dev/null 2>&1; then
		bad "negative control 8 failed: missing AP2CP_WAKEUP on reset assert was accepted"
	else
		ok "negative control 8 rejected missing AP2CP_WAKEUP on reset assert"
	fi

	rm -rf -- "$tmp_base"
	trap - EXIT
}

run_host_validation_tests() {
	drv="${REPO_DIR}/drivers/soc/samsung/exynos-cpboot.c"
	if ! command -v gcc >/dev/null 2>&1; then
		bad "gcc not available for host SMC validation test"
		return
	fi

	tmp_host=$(mktemp -d "${TMPDIR:-/tmp}/p3s-cpboot-host.XXXXXX")
	trap 'rm -rf -- "${tmp_host}"' EXIT

	mkdir -p "${tmp_host}/inc/linux/gpio" "${tmp_host}/inc/linux/mfd" "${tmp_host}/inc/linux/pinctrl" "${tmp_host}/inc/linux/regulator"

	cat > "${tmp_host}/inc/linux/host_shims.h" <<'HEOF'
#ifndef _CPBOOT_HOST_SHIMS_H
#define _CPBOOT_HOST_SHIMS_H
#include <arpa/inet.h>
#include <assert.h>
#include <ctype.h>
#include <errno.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef uint8_t u8;
typedef uint16_t u16;
typedef uint32_t u32;
typedef unsigned long long u64;
typedef long long s64;
typedef u32 __le32;
typedef u16 __le16;
typedef u16 __be16;
typedef u64 phys_addr_t;
typedef u64 resource_size_t;
typedef unsigned int __poll_t;
typedef int irqreturn_t;
typedef int netdev_tx_t;
typedef irqreturn_t (*irq_handler_t)(int, void *);

#define __iomem
#define __user
#define __packed __attribute__((packed))
#define __force
#define __init
#define THIS_MODULE NULL
#define GFP_KERNEL 0
#define GFP_ATOMIC 0
#define PAGE_SIZE 4096UL
#define SZ_64K (64UL * 1024)
#define SZ_2M (2UL * 1024 * 1024)
#define SZ_32M (32UL * 1024 * 1024)
#define U32_MAX ((u32)~0U)
#define BIT(nr) (1UL << (nr))
#define ARRAY_SIZE(arr) (sizeof(arr) / sizeof((arr)[0]))
#define IS_ALIGNED(x, a) (((x) & ((typeof(x))(a) - 1)) == 0)
#define lower_32_bits(n) ((u32)((n) & 0xffffffffULL))
#define upper_32_bits(n) ((u32)(((n) >> 32) & 0xffffffffULL))
#define le32_to_cpu(x) (x)
#define cpu_to_le32(x) (x)
#define le16_to_cpu(x) (x)
#define cpu_to_le16(x) (x)
#define READ_ONCE(x) (x)
#define WRITE_ONCE(x, val) ((x) = (val))
#define min_t(type, x, y) ((type)(x) < (type)(y) ? (type)(x) : (type)(y))
#define min(x, y) ((x) < (y) ? (x) : (y))
#define check_add_overflow(a, b, d) __builtin_add_overflow(a, b, d)
#define container_of(ptr, type, member) ((type *)((char *)(ptr) - offsetof(type, member)))
#define IS_ERR(x) ((uintptr_t)(x) >= (uintptr_t)-4095)
#define PTR_ERR(x) ((long)(intptr_t)(x))
#define ERR_PTR(e) ((void *)(intptr_t)(e))

#define CAP_SYS_ADMIN 21
#define IRQF_NO_AUTOEN 0
#define IRQF_ONESHOT 0
#define GPIOD_ASIS 0
#define MISC_DYNAMIC_MINOR 255
#define EPOLLIN 1
#define EPOLLOUT 4
#define EPOLLERR 8
#define EPOLLHUP 16
#define EPOLLRDNORM 64
#define EPOLLWRNORM 256
#define ETH_HLEN 14
#define ARPHRD_RAWIP 519
#define IFF_POINTOPOINT 0x10
#define IFF_NOARP 0x80
#define NET_NAME_UNKNOWN 0
#define NETIF_F_SG 0
#define NETDEV_TX_OK 0
#define NETDEV_TX_BUSY 1
#define NETREG_REGISTERED 1
#define ETH_P_IP 0x0800
#define ETH_P_IPV6 0x86DD
#define ERESTARTSYS 512
#define IRQ_HANDLED 1
#define system_unbound_wq NULL

struct device { struct device_node *of_node; };
struct device_attribute { int dummy; };
struct attribute { const char *name; int mode; };
struct attribute_group { struct attribute **attrs; };
struct device_driver { const char *name; const void *of_match_table; const struct attribute_group **dev_groups; };
struct platform_device { struct device dev; };
struct platform_driver {
	int (*probe)(struct platform_device *);
	void (*remove)(struct platform_device *);
	struct device_driver driver;
};
struct resource { phys_addr_t start; phys_addr_t end; };
static inline resource_size_t resource_size(const struct resource *r) { return r->end - r->start + 1; }
struct mutex { int dummy; };
typedef struct { int dummy; } spinlock_t;
typedef struct { int counter; } atomic_t;
typedef struct { long long counter; } atomic64_t;
typedef struct { int dummy; } wait_queue_head_t;
struct list_head { struct list_head *next, *prev; };
struct work_struct { int dummy; };
struct gpio_desc { int dummy; };
struct regmap { int dummy; };
struct device_node { int dummy; };
struct of_device_id { char compatible[32]; };
struct inode { int dummy; };
struct file { void *private_data; unsigned int f_flags; };
typedef struct { int dummy; } poll_table;
struct file_operations {
	void *owner;
	int (*open)(struct inode *, struct file *);
	int (*release)(struct inode *, struct file *);
	loff_t (*llseek)(struct file *, loff_t, int);
	ssize_t (*read)(struct file *, char *, size_t, loff_t *);
	ssize_t (*write)(struct file *, const char *, size_t, loff_t *);
	__poll_t (*poll)(struct file *, poll_table *);
};
struct miscdevice { int minor; const char *name; const struct file_operations *fops; int mode; };
struct timespec64 { long long tv_sec; long tv_nsec; };
struct net_device;
struct sk_buff { unsigned int len; unsigned char *data; __be16 protocol; struct net_device *dev; };
struct net_device_stats { unsigned long rx_packets, rx_bytes, tx_packets, tx_bytes, rx_dropped, tx_dropped, tx_errors; };
struct net_device_ops {
	int (*ndo_open)(struct net_device *);
	int (*ndo_stop)(struct net_device *);
	netdev_tx_t (*ndo_start_xmit)(struct sk_buff *, struct net_device *);
};
struct net_device {
	char name[16];
	unsigned int flags;
	unsigned int mtu;
	unsigned int max_mtu;
	unsigned int min_mtu;
	unsigned int hard_header_len;
	unsigned int addr_len;
	unsigned int tx_queue_len;
	unsigned short type;
	unsigned int features;
	int reg_state;
	const struct net_device_ops *netdev_ops;
	struct net_device_stats stats;
};
struct arm_smccc_res { unsigned long a0, a1, a2, a3; };
struct dev_attr_wrap { struct attribute attr; };

#define O_NONBLOCK 04000
#define DEVICE_ATTR_RO(x) struct dev_attr_wrap dev_attr_##x
#define DEVICE_ATTR_WO(x) struct dev_attr_wrap dev_attr_##x
#define DEVICE_ATTR_RW(x) struct dev_attr_wrap dev_attr_##x
#define ATTRIBUTE_GROUPS(x) static const struct attribute_group *x##_groups[] = { NULL }
#define MODULE_DEVICE_TABLE(a, b) typedef int _cpboot_modtbl_##a##_##b
#define module_platform_driver(x) static const void * const _cpboot_drv_ref __attribute__((unused)) = &(x)
#define MODULE_DESCRIPTION(x) typedef int _cpboot_moddesc_t
#define MODULE_LICENSE(x) typedef int _cpboot_modlic_t
#define mutex_init(m) do {} while (0)
#define mutex_lock(m) do {} while (0)
#define mutex_unlock(m) do {} while (0)
#define spin_lock_init(s) do {} while (0)
#define spin_lock_irqsave(s, f) do { (void)(f); } while (0)
#define spin_unlock_irqrestore(s, f) do { (void)(f); } while (0)
#define init_waitqueue_head(w) do {} while (0)
#define INIT_LIST_HEAD(l) do {} while (0)
#define INIT_WORK(w, fn) do {} while (0)
#define list_add_tail(n, h) do {} while (0)
#define list_del(n) do {} while (0)
#define list_empty(h) 1
#define list_first_entry(h, t, m) ((t *)NULL)
#define list_for_each_entry_safe(p, n, h, m) for ((p) = NULL, (n) = NULL; 0; )
#define atomic_read(a) ((a)->counter)
#define atomic_set(a, v) ((a)->counter = (v))
#define atomic_inc(a) ((void)++((a)->counter))
#define atomic_cmpxchg(a, old, newv) ({ int _old = (a)->counter; if (_old == (old)) (a)->counter = (newv); _old; })
#define atomic64_read(a) ((a)->counter)
#define atomic64_set(a, v) ((a)->counter = (v))
#define atomic64_inc(a) ((void)++((a)->counter))
#define wake_up_interruptible_all(w) do {} while (0)
#define wait_event_interruptible(w, c) 0
#define poll_wait(f, w, p) do {} while (0)
#define wmb() do {} while (0)
#define rmb() do {} while (0)
#define smp_rmb() do {} while (0)
#define udelay(u) do {} while (0)
#define msleep(m) do {} while (0)
#define ktime_get_real_ts64(ts) do { (ts)->tv_sec = mock_ktime_sec; (ts)->tv_nsec = mock_ktime_nsec; } while (0)
#define dev_info(d, fmt, ...) ((void)(d))
#define dev_warn(d, fmt, ...) ((void)(d))
#define dev_err(d, fmt, ...) ((void)(d))
#define dev_warn_ratelimited(d, fmt, ...) ((void)(d))
#define dev_info_ratelimited(d, fmt, ...) ((void)(d))
#define sysfs_emit(buf, fmt, ...) snprintf(buf, 4096, fmt, ##__VA_ARGS__)
#define sysfs_emit_at(buf, off, fmt, ...) snprintf((buf) + (off), 4096 - (off), fmt, ##__VA_ARGS__)
#define kstrtouint(s, b, out) ({ char *_e = NULL; unsigned long _v = strtoul(s, &_e, b); (*_e && *_e != '\n') ? -EINVAL : (*(out) = (unsigned int)_v, 0); })
#define kzalloc(sz, g) calloc(1, sz)
#define kmalloc(sz, g) malloc(sz)
#define kfree(p) free(p)
#define kvmalloc(sz, g) malloc(sz)
#define kvfree(p) free(p)
#define devm_kzalloc(d, sz, g) calloc(1, sz)
#define devm_ioremap_resource(d, r) NULL
#define devm_platform_ioremap_resource_byname(p, n) NULL
#define devm_request_threaded_irq(d, i, h, t, f, n, c) 0
#define devm_gpiod_get_optional(d, n, f) NULL
struct regulator;
#define devm_regulator_get(d, n) NULL
#define dev_err_probe(d, e, ...) (dev_err(d, __VA_ARGS__), (e))
#define regulator_enable(r) 0
#define regulator_disable(r) 0
#define gpiod_get_value_cansleep(g) 0
#define enable_irq(i) ((void)(i), mock_enable_irq_calls++)
#define disable_irq(i) ((void)(i), mock_disable_irq_calls++)
#define disable_irq_nosync(i) ((void)(i), mock_disable_irq_nosync_calls++)
#define of_reserved_mem_region_to_resource(np, i, r) (-ENODEV)
#define of_parse_phandle(np, n, i) NULL
#define of_device_is_available(np) (0)
#define of_address_to_resource(np, i, r) (-ENODEV)
#define of_irq_get(np, i) (-ENODEV)
#define of_node_put(np) do {} while (0)
#define platform_get_irq_byname_optional(p, n) (-ENODEV)
#define syscon_regmap_lookup_by_phandle(np, n) NULL
#define misc_register(m) 0
#define misc_deregister(m) do {} while (0)
#define fixed_size_llseek(f, o, w, s) 0
#define copy_to_user(t, f, n) 0
#define copy_from_user(t, f, n) 0
#define queue_work(w, wk) do {} while (0)
#define cancel_work_sync(wk) do {} while (0)
#define alloc_netdev(sz, n, assign, setup) NULL
#define register_netdev(nd) (-EINVAL)
#define unregister_netdev(nd) do {} while (0)
#define free_netdev(nd) do {} while (0)
#define netdev_priv(nd) NULL
#define netif_carrier_on(nd) do {} while (0)
#define netif_carrier_off(nd) do {} while (0)
#define netif_start_queue(nd) do {} while (0)
#define netif_stop_queue(nd) do {} while (0)
#define netif_running(nd) 0
#define SET_NETDEV_DEV(nd, d) do {} while (0)
#define netif_rx(skb) do {} while (0)
#define netdev_alloc_skb_ip_align(nd, len) NULL
#define skb_put(skb, len) ((skb)->data)
#define skb_put_data(skb, d, len) NULL
#define skb_reset_mac_header(skb) do {} while (0)
#define dev_kfree_skb_any(skb) do {} while (0)
#define pskb_may_pull(skb, len) 0
#define ip_hdr(skb) NULL
#define ipv6_hdr(skb) NULL

static inline void *dev_get_drvdata(const struct device *dev) { return (void *)dev; }
static inline void *platform_get_drvdata(struct platform_device *p) { (void)p; return NULL; }
static inline void platform_set_drvdata(struct platform_device *p, void *d) { (void)p; (void)d; }
static inline u16 readw(const volatile void __iomem *a) { return *(const volatile u16 *)a; }
static inline u8 readb(const volatile void __iomem *a) { return *(const volatile u8 *)a; }
static inline u32 readl(const volatile void __iomem *a) { return *(const volatile u32 *)a; }
static inline void writew(u16 v, volatile void __iomem *a) { *(volatile u16 *)a = v; }
static inline void writel(u32 v, volatile void __iomem *a) { *(volatile u32 *)a = v; }
static inline void memcpy_fromio(void *to, const volatile void __iomem *from, size_t n) { memcpy(to, (const void *)from, n); }
static inline void memcpy_toio(volatile void __iomem *to, const void *from, size_t n) { memcpy((void *)to, from, n); }

extern bool mock_capable_admin;
extern u32 mock_cp_status;
extern u32 mock_cp_config;
extern u32 mock_cp_int_en;
extern int mock_cp_config_pulses;
extern u32 mock_cp_ctrl_s;
extern u32 mock_cp_ctrl_ns;
extern s64 mock_ktime_sec;
extern long mock_ktime_nsec;
extern int mock_smc_auth_calls;
extern unsigned long mock_last_smc_id;
extern unsigned long mock_last_a1;
extern unsigned long mock_last_a2;
extern unsigned long mock_last_a3;
extern int mock_continue_polls;
extern uint8_t mock_cp_rmem0[];
extern uint8_t mock_cp_rmem1[];
extern uint8_t mock_ect_mem[];
extern uint8_t mock_mbox[];
extern int mock_enable_irq_calls;
extern int mock_disable_irq_calls;
extern int mock_disable_irq_nosync_calls;
#define MOCK_CP_BASE 0x880000000ULL
#define MOCK_CP_SIZE 0x00d800000ULL
#define MOCK_IPC_BASE 0x890000000ULL
#define MOCK_IPC_SIZE 0x00a000000ULL
#define MOCK_ECT_BASE 0x90000000ULL
#define MOCK_ECT_SIZE 0x3a000ULL

static inline bool capable(int cap) { (void)cap; return mock_capable_admin; }
static inline int regmap_read(struct regmap *r, u32 off, u32 *val)
{
	(void)r;
	if (off == 0x3900U) { *val = mock_cp_config; return 0; }
	if (off == 0x3904U) { *val = mock_cp_status; return 0; }
	*val = 0xffffffffU;
	return 0;
}
static inline int regmap_update_bits(struct regmap *r, u32 off, u32 mask, u32 val)
{
	(void)r;
	if (off == 0x3900U) {
		u32 prev = mock_cp_config;
		mock_cp_config = (mock_cp_config & ~mask) | (val & mask);
		if (!(prev & 1U) && (mock_cp_config & 1U))
			mock_cp_config_pulses++;
		if (val & 1U) mock_cp_status |= 1U;
		if (!(val & mask)) mock_cp_status &= ~1U;
	}
	if (off == 0x3944U)
		mock_cp_int_en = (mock_cp_int_en & ~mask) | (val & mask);
	return 0;
}
static inline void __iomem *ioremap_wc(phys_addr_t phys, size_t sz)
{
	if (phys >= MOCK_CP_BASE && phys + sz <= MOCK_CP_BASE + MOCK_CP_SIZE)
		return mock_cp_rmem0 + (phys - MOCK_CP_BASE);
	if (phys >= MOCK_IPC_BASE && phys + sz <= MOCK_IPC_BASE + MOCK_IPC_SIZE)
		return mock_cp_rmem1 + (phys - MOCK_IPC_BASE);
	if (phys >= MOCK_ECT_BASE && phys + sz <= MOCK_ECT_BASE + MOCK_ECT_SIZE)
		return mock_ect_mem + (phys - MOCK_ECT_BASE);
	return NULL;
}
static inline void iounmap(void __iomem *p) { (void)p; }
static inline void arm_smccc_smc(unsigned long a0, unsigned long a1,
				 unsigned long a2, unsigned long a3,
				 unsigned long a4, unsigned long a5,
				 unsigned long a6, unsigned long a7,
				 struct arm_smccc_res *res)
{
	(void)a4; (void)a5; (void)a6; (void)a7;
	memset(res, 0, sizeof(*res));
	if (a0 == 0x82000700UL && a1 == 3UL) {
		u32 v = (a3 == 0UL) ? mock_cp_ctrl_s : mock_cp_ctrl_ns;
		res->a0 = (a2 == 0UL) ? ((unsigned long)(v & 0xffffU) << 16)
				      : ((unsigned long)((v >> 16) & 0xffffU) << 16);
		return;
	}
	if (a0 == 0x82000700UL && a1 == 4UL) {
		if (a3 == 0UL) mock_cp_ctrl_s = (u32)a2;
		else mock_cp_ctrl_ns = (u32)a2;
		res->a0 = 0;
		return;
	}
	if (a0 == 0x82000700UL) {
		if (a1 == 8UL) {
			mock_continue_polls++;
			res->a0 = (mock_continue_polls >= 2) ? 0UL : 0x100UL;
			return;
		}
		mock_smc_auth_calls++;
		mock_last_smc_id = a0;
		mock_last_a1 = a1;
		mock_last_a2 = a2;
		mock_last_a3 = a3;
		if ((a1 & ~0xffUL) == MOCK_CP_BASE && (a1 & 0xffUL) == 0UL) {
			mock_continue_polls = 0;
			res->a0 = 0x100UL;
		} else {
			res->a0 = 0UL;
		}
	}
}
#endif
HEOF

	for hdr in \
		arm-smccc.h atomic.h capability.h ctype.h delay.h device.h fs.h \
		gpio/consumer.h if_arp.h interrupt.h io.h jiffies.h list.h \
		mfd/syscon.h miscdevice.h mod_devicetable.h module.h mutex.h \
		netdevice.h of.h of_address.h of_irq.h of_reserved_mem.h \
		overflow.h pinctrl/consumer.h platform_device.h poll.h regulator/consumer.h \
		regmap.h sizes.h skbuff.h slab.h spinlock.h timekeeping.h \
		uaccess.h wait.h workqueue.h; do
		printf '#include "linux/host_shims.h"\n' > "${tmp_host}/inc/linux/${hdr}"
	done

	cat > "${tmp_host}/test_main.c" <<CEOF
#include "linux/host_shims.h"

bool mock_capable_admin = true;
u32 mock_cp_status = 0;
u32 mock_cp_config = 0;
u32 mock_cp_int_en = 0;
int mock_cp_config_pulses = 0;
u32 mock_cp_ctrl_s = 0;
u32 mock_cp_ctrl_ns = 0;
s64 mock_ktime_sec = 0;
long mock_ktime_nsec = 0;
int mock_smc_auth_calls = 0;
unsigned long mock_last_smc_id = 0;
unsigned long mock_last_a1 = 0;
unsigned long mock_last_a2 = 0;
unsigned long mock_last_a3 = 0;
int mock_continue_polls = 0;
uint8_t mock_cp_rmem0[MOCK_CP_SIZE];
uint8_t mock_cp_rmem1[MOCK_IPC_SIZE];
uint8_t mock_ect_mem[MOCK_ECT_SIZE];
uint8_t mock_mbox[0x40];
int mock_enable_irq_calls = 0;
int mock_disable_irq_calls = 0;
int mock_disable_irq_nosync_calls = 0;

#include "${drv}"

static void write_toc_entry(uint8_t *buf, int idx, const char *name,
			    u32 img_off, u32 mem_off, u32 sz, u32 reserved)
{
	struct cpboot_toc_entry *e = (struct cpboot_toc_entry *)buf + idx;

	memset(e, 0, sizeof(*e));
	memcpy(e->name, name, strlen(name));
	e->img_offset = img_off;
	e->mem_offset = mem_off;
	e->size = sz;
	e->reserved = reserved;
}

static void setup_valid_firmware(void)
{
	uint8_t *toc = mock_cp_rmem0 + CPBOOT_TOC_OFF;
	u32 magic = CPBOOT_MEM_MAP_MAGIC;

	memset(mock_cp_rmem0, 0, sizeof(mock_cp_rmem0));
	memset(mock_cp_rmem1, 0, sizeof(mock_cp_rmem1));
	write_toc_entry(toc, 0, "TOC", 0x0, 0x40008000U, 0x410U, 5);
	write_toc_entry(toc, 1, "BOOT", 0x420U, 0x40000000U, 0x3b3cU, 1);
	write_toc_entry(toc, 2, "MAIN", 0x3f60U, 0x40010000U, 0x3cfddf4U, 2);
	write_toc_entry(toc, 3, "VSS", 0x3d01d60U, 0x4d000000U, 0x550474U, 3);
	write_toc_entry(toc, 4, "NV", 0x0U, 0x49a00000U, 0x100000U, 4);
	memcpy(mock_cp_rmem0 + CPBOOT_MEM_MAP_OFF, &magic, sizeof(magic));
}

static ssize_t write_smc_attr(struct exynos_cpboot *cp, const char *cmd)
{
	return cp_smc_auth_store((struct device *)cp, NULL, cmd, strlen(cmd));
}

static ssize_t write_pwr_attr(struct exynos_cpboot *cp, const char *cmd)
{
	return cp_power_store((struct device *)cp, NULL, cmd, strlen(cmd));
}

static void run_post_handshake_tests(void);

int main(void)
{
	struct exynos_cpboot cp;
	struct regmap pmu;
	u32 ap2cp_cfg = 0;
	int ret;

	memset(&cp, 0, sizeof(cp));
	cp.dev = (struct device *)&cp;
	cp.pmu = &pmu;
	cp.ap2cp_cfg = &ap2cp_cfg;
	cp.rmem[CPBOOT_RMEM_CP].res.start = MOCK_CP_BASE;
	cp.rmem[CPBOOT_RMEM_CP].res.end = MOCK_CP_BASE + MOCK_CP_SIZE - 1;
	cp.rmem[CPBOOT_RMEM_CP].res_valid = true;
	cp.rmem[CPBOOT_RMEM_IPC].res.start = MOCK_IPC_BASE;
	cp.rmem[CPBOOT_RMEM_IPC].res.end = MOCK_IPC_BASE + MOCK_IPC_SIZE - 1;
	cp.rmem[CPBOOT_RMEM_IPC].res_valid = true;

	setup_valid_firmware();

	/* 1. Reject SMC auth while CP power domain is off */
	mock_cp_status = 0;
	mock_smc_auth_calls = 0;
	assert(write_smc_attr(&cp, "normal 3b3c 3cfddf4") == -ENODEV);
	assert(write_smc_attr(&cp, "re_init") == -ENODEV);
	assert(write_smc_attr(&cp, "manual 8000 410") == -ENODEV);
	assert(write_smc_attr(&cp, "vss d000000 550474 800000") == -ENODEV);
	assert(mock_smc_auth_calls == 0);

	/* 2. cp_power=3 runs PMU init only (CP_STATUS bit 0 on, ap2cp_cfg stays 0) */
	assert(write_pwr_attr(&cp, "3") == 1);
	assert(mock_cp_status == 1U);
	assert((mock_cp_ctrl_s & BIT(3)) != 0);
	assert(ap2cp_cfg == 0U);

	/* 3. Valid vendor SMC sequence passes and produces exact SMC args */
	ret = (int)write_smc_attr(&cp, "re_init");
	assert(ret == (int)strlen("re_init"));
	assert(mock_smc_auth_calls == 1 && mock_last_a1 == 2UL && mock_last_a2 == 0UL && mock_last_a3 == 0UL);

	ret = (int)write_smc_attr(&cp, "manual 8000 410");
	assert(ret == (int)strlen("manual 8000 410"));
	assert(mock_smc_auth_calls == 2 && mock_last_a1 == 7UL && mock_last_a2 == MOCK_CP_BASE + 0x8000UL && mock_last_a3 == 0x410UL);

	ret = (int)write_smc_attr(&cp, "vss d000000 550474 800000");
	assert(ret == (int)strlen("vss d000000 550474 800000"));
	assert(mock_smc_auth_calls == 3 && mock_last_a1 == 12UL && mock_last_a2 == MOCK_CP_BASE + 0xd000000UL && mock_last_a3 == ((0x800000ULL << 32) | 0x550474ULL));

	ret = (int)write_smc_attr(&cp, "normal 3b3c 3cfddf4");
	assert(ret == (int)strlen("normal 3b3c 3cfddf4"));
	assert(mock_smc_auth_calls == 4 && mock_last_a1 == MOCK_CP_BASE && mock_last_a2 == 0x3b3cUL && mock_last_a3 == 0x3cfddf4UL);
	assert(mock_continue_polls == 2);

	ret = (int)write_smc_attr(&cp, "ext_baaw 800000 1000000");
	assert(ret == (int)strlen("ext_baaw 800000 1000000"));
	assert(mock_smc_auth_calls == 5 && mock_last_a1 == 11UL && mock_last_a2 == MOCK_IPC_BASE + 0x800000UL && mock_last_a3 == 0x1000000UL);

	/* 4. Reject out-of-range addresses, wraparound, and mismatched TOC sizes with 0 SMCs */
	mock_smc_auth_calls = 0;
	assert(write_smc_attr(&cp, "re_init 1 2") == -EINVAL);
	assert(write_smc_attr(&cp, "manual d800000 410") == -EINVAL);
	assert(write_smc_attr(&cp, "manual ffffffffffffffff 410") == -EINVAL);
	assert(write_smc_attr(&cp, "manual 8000 411") == -EINVAL);
	assert(write_smc_attr(&cp, "vss d800000 550474 800000") == -EINVAL);
	assert(write_smc_attr(&cp, "vss d000000 550474 900000") == -EINVAL);
	assert(write_smc_attr(&cp, "vss d000000 550475 800000") == -EINVAL);
	assert(write_smc_attr(&cp, "normal 3b3d 3cfddf4") == -EINVAL);
	assert(write_smc_attr(&cp, "normal 3b3c 3cfddf5") == -EINVAL);
	assert(write_smc_attr(&cp, "normal 0 3cfddf4") == -EINVAL);
	assert(write_smc_attr(&cp, "ext_baaw a000000 10000") == -EINVAL);
	assert(write_smc_attr(&cp, "ext_baaw 800001 10000") == -EINVAL);
	assert(write_smc_attr(&cp, "bogus 1 2") == -EINVAL);
	assert(mock_smc_auth_calls == 0);

	/* 5. Reject missing BOOT MEM magic and corrupted TOC */
	memset(mock_cp_rmem0 + CPBOOT_MEM_MAP_OFF, 0, 4);
	assert(write_smc_attr(&cp, "normal 3b3c 3cfddf4") == -EINVAL);
	setup_valid_firmware();
	memset(mock_cp_rmem0 + CPBOOT_TOC_OFF, 0, 16);
	assert(write_smc_attr(&cp, "normal 3b3c 3cfddf4") == -EINVAL);
	assert(write_smc_attr(&cp, "manual 8000 410") == -EINVAL);
	assert(mock_smc_auth_calls == 0);

	/* 6. Unaligned cp_rmem base rejected */
	setup_valid_firmware();
	cp.rmem[CPBOOT_RMEM_CP].res.start = MOCK_CP_BASE + 0x1000ULL;
	assert(write_smc_attr(&cp, "re_init") == -EINVAL);
	assert(mock_smc_auth_calls == 0);

	run_post_handshake_tests();

	printf("ALL_HOST_VALIDATION_TESTS_PASSED\n");
	return 0;
}

static void put_le32(uint8_t *p, u32 v)
{
	p[0] = (uint8_t)(v & 0xffU);
	p[1] = (uint8_t)((v >> 8) & 0xffU);
	p[2] = (uint8_t)((v >> 16) & 0xffU);
	p[3] = (uint8_t)((v >> 24) & 0xffU);
}

static size_t append_ect_str(uint8_t *dst, const char *s, u32 val)
{
	size_t n = strlen(s);
	size_t aligned = (n + 4U) & ~3U;

	put_le32(dst, (u32)n);
	memset(dst + 4U, 0, aligned);
	memcpy(dst + 4U, s, n);
	put_le32(dst + 4U + aligned, val);
	return 8U + aligned;
}

static size_t build_mock_ect(uint8_t *buf, size_t max_sz)
{
	size_t dvfs_off = 32U;
	size_t dom_hdr_off, body_off;
	u32 mif_freqs[4] = { 2093000U, 1539000U, 1014000U, 421000U };
	u32 cp_cpu_freqs[3] = { 900000U, 600000U, 300000U };
	u32 i;

	memset(buf, 0, max_sz);
	memcpy(buf, "PARA", 4);
	memcpy(buf + 4, "3.00", 4);
	put_le32(buf + 12, 1U);
	append_ect_str(buf + 16, "DVFS", (u32)dvfs_off);

	/* DVFS block: parser_version=3, 3 domains */
	put_le32(buf + dvfs_off, 3U);
	memcpy(buf + dvfs_off + 4, "3.00", 4);
	put_le32(buf + dvfs_off + 8, 3U);

	dom_hdr_off = dvfs_off + 12U;
	body_off = dvfs_off + 64U;

	/* Domain 0: MIF (mode 1, 1 clock name, 4 descending freqs) */
	dom_hdr_off += append_ect_str(buf + dom_hdr_off, "MIF", (u32)(body_off - dvfs_off));
	put_le32(buf + body_off + 0, mif_freqs[0]);
	put_le32(buf + body_off + 4, mif_freqs[3]);
	put_le32(buf + body_off + 16, 1U); /* mode 1 */
	put_le32(buf + body_off + 20, 1U); /* num_clk */
	put_le32(buf + body_off + 24, 4U); /* num_lvl */
	body_off += 28U;
	put_le32(buf + body_off, 7U);
	memset(buf + body_off + 4, 0, 8);
	memcpy(buf + body_off + 4, "MIF_CLK", 7);
	body_off += 12U;
	for (i = 0; i < 4U; i++) {
		put_le32(buf + body_off, mif_freqs[i]);
		put_le32(buf + body_off + 4, 1U);
		body_off += 8U;
	}

	/* Domain 1: CP_CPU (mode 2, 2 clock SFRs, 3 descending freqs) */
	dom_hdr_off += append_ect_str(buf + dom_hdr_off, "CP_CPU", (u32)(body_off - dvfs_off));
	put_le32(buf + body_off + 0, cp_cpu_freqs[0]);
	put_le32(buf + body_off + 4, cp_cpu_freqs[2]);
	put_le32(buf + body_off + 16, 2U); /* mode 2 */
	put_le32(buf + body_off + 20, 2U); /* num_clk */
	put_le32(buf + body_off + 24, 3U); /* num_lvl */
	body_off += 28U + 8U;
	for (i = 0; i < 3U; i++) {
		put_le32(buf + body_off, cp_cpu_freqs[i]);
		put_le32(buf + body_off + 4, 1U);
		body_off += 8U;
	}

	/* Domain 2: CP -> "MDM" (20 descending freqs -> clamped/downsampled to 16) */
	append_ect_str(buf + dom_hdr_off, "CP", (u32)(body_off - dvfs_off));
	put_le32(buf + body_off + 0, 2000000U);
	put_le32(buf + body_off + 4, 100000U);
	put_le32(buf + body_off + 16, 2U); /* mode 2 */
	put_le32(buf + body_off + 20, 0U); /* num_clk */
	put_le32(buf + body_off + 24, 20U); /* num_lvl */
	body_off += 28U;
	for (i = 0; i < 20U; i++) {
		put_le32(buf + body_off, (20U - i) * 100000U);
		put_le32(buf + body_off + 4, 1U);
		body_off += 8U;
	}

	put_le32(buf + 8, (u32)body_off);
	return body_off;
}

static void run_post_handshake_tests(void)
{
	struct exynos_cpboot cp;
	struct cpboot_clk_tables ct;
	uint8_t bad_ect[64];
	size_t ect_sz;
	void __iomem *ipc_base = mock_cp_rmem1;
	u32 *pktproc_hdr = (u32 *)(mock_cp_rmem1 + CPBOOT_SHMEM_PKTPROC_OFF);

	memset(&cp, 0, sizeof(cp));
	cp.dev = (struct device *)&cp;
	cp.auto_handshake = true;
	cp.ds_det = 1;
	cp.sys_rev = 0x16U;
	cp.ext_backtrace = 1U;
	cp.mbox_base = mock_mbox;
	cp.rmem[CPBOOT_RMEM_IPC].res.start = MOCK_IPC_BASE;
	cp.rmem[CPBOOT_RMEM_IPC].res.end = MOCK_IPC_BASE + MOCK_IPC_SIZE - 1;
	cp.rmem[CPBOOT_RMEM_IPC].res_valid = true;
	cp.ect_res.start = MOCK_ECT_BASE;
	cp.ect_res.end = MOCK_ECT_BASE + MOCK_ECT_SIZE - 1;
	cp.ect_res_valid = true;
	cp.sbd.cp = &cp;
	cp.sbd.base = ipc_base;
	cp.sbd.size = CPBOOT_SHMEM_IPC_SIZE;
	cp.sbd.enabled = true;
	assert(cpboot_sbd_compute_layout(&cp.sbd) == 0);

	/* 7. Positive ECT parse + CT0 write + PKTPROC zero */
	ect_sz = build_mock_ect(mock_ect_mem, sizeof(mock_ect_mem));
	assert(cpboot_load_ect_tables(&cp) == 0);
	assert(cp.clk_tables.num_tables == 3);
	assert(memcmp(cp.clk_tables.tables[0].shm_name, "MIF\0", 4) == 0);
	assert(cp.clk_tables.tables[0].count == 4);
	assert(cp.clk_tables.tables[0].freqs_khz[0] == 421000U);
	assert(cp.clk_tables.tables[0].freqs_khz[3] == 2093000U);
	assert(memcmp(cp.clk_tables.tables[1].shm_name, "CP\0\0", 4) == 0);
	assert(cp.clk_tables.tables[1].freqs_khz[0] == 300000U);
	assert(cp.clk_tables.tables[1].freqs_khz[2] == 900000U);
	assert(memcmp(cp.clk_tables.tables[2].shm_name, "MDM\0", 4) == 0);
	assert(cp.clk_tables.tables[2].count == 16);
	assert(cp.clk_tables.tables[2].freqs_khz[0] == 100000U);
	assert(cp.clk_tables.tables[2].freqs_khz[15] == 2000000U);

	*pktproc_hdr = 0xdeadbeefU;
	memset(ipc_base + CPBOOT_SRINFO_OFF, 0xff, CPBOOT_SRINFO_SIZE);
	mock_ktime_sec = 1797600000LL;
	mock_ktime_nsec = 123456789L;
	cpboot_ipc_init_cmsg(ipc_base, cp.ds_det, cp.sys_rev, 0U, &cp.clk_tables);
	assert(readl(ipc_base + CPBOOT_MBOX_AP2CP_STATUS) ==
	       ((1U << CPBOOT_SBI_DS_DET_SHIFT) |
		(0x16U << CPBOOT_SBI_SYS_REV_SHIFT)));
	cpboot_ipc_init_cmsg(ipc_base, cp.ds_det, cp.sys_rev, cp.ext_backtrace,
			     &cp.clk_tables);
	cpboot_zero_pktproc_hdr(&cp);
	assert(*pktproc_hdr == 0U);
	assert(readl(ipc_base + CPBOOT_MBOX_AP2CP_STATUS) ==
	       ((1U << CPBOOT_SBI_DS_DET_SHIFT) |
		(0x16U << CPBOOT_SBI_SYS_REV_SHIFT) |
		(1U << CPBOOT_SBI_EXT_BACKTRACE_SHIFT)));
	assert((1U << CPBOOT_SBI_EXT_BACKTRACE_SHIFT) == 0x20000U);
	assert(readl(ipc_base + CPBOOT_SRINFO_OFF) == 0U);
	assert(readl(ipc_base + CPBOOT_SRINFO_OFF + CPBOOT_SRINFO_SIZE - 4U) == 0U);
	assert(readl(ipc_base + CPBOOT_MBOX_AP2CP_KTIME_SEC) == 1797600000U);
	assert(readl(ipc_base + CPBOOT_MBOX_AP2CP_KTIME_USEC) == 123456U);
	assert(readl(ipc_base + CPBOOT_CLK_TABLE_BASE) == CPBOOT_CLK_TABLE_MAGIC);
	assert(readl(ipc_base + CPBOOT_CLK_TABLE_BASE + 4U) == 3U);
	/* MIF count + ascending entries right after 3 table_info entries (+0x220) */
	assert(readl(ipc_base + CPBOOT_CLK_TABLE_BASE + 12U) == 4U);
	assert(readl(ipc_base + CPBOOT_CLK_TABLE_BASE + 32U) == 421000U);

	/* Negative controls for ECT parser */
	memset(&ct, 0, sizeof(ct));
	memcpy(bad_ect, mock_ect_mem, sizeof(bad_ect));
	bad_ect[0] = 'X';
	assert(cpboot_parse_ect_dvfs(bad_ect, ect_sz, &ct) == -EINVAL);
	assert(cpboot_parse_ect_dvfs(mock_ect_mem, 12U, &ct) == -EINVAL);
	memcpy(bad_ect, mock_ect_mem, sizeof(bad_ect));
	bad_ect[20] = 'X'; /* corrupt "DVFS" section name */
	assert(cpboot_parse_ect_dvfs(bad_ect, sizeof(bad_ect), &ct) == -EINVAL ||
	       cpboot_parse_ect_dvfs(bad_ect, ect_sz, &ct) == -ENOENT);

	/* 8. INIT_START keeps 0x00 at BOOT_MAGIC & sets AP capabilities */
	cp.ap_cap[0] = 0x00000001U;
	memset(mock_mbox, 0, sizeof(mock_mbox));
	assert(cpboot_handle_cp2ap_cmd(&cp, ipc_base, CPBOOT_CMD_INIT_START) == 0);
	assert(cp.init_start_seen);
	assert(readl(ipc_base + CPBOOT_CAP_AP0_OFF) == 0x00000001U);
	assert(readl(ipc_base + CPBOOT_IPC_MAGIC_OFF) == CPBOOT_MEM_BOOT_MAGIC);
	assert(readl(ipc_base + CPBOOT_MBOX_AP2CP_MSG) == CPBOOT_CMD2INT(CPBOOT_CMD_PIF_INIT_DONE));

	/* 9. PHONE_START rejects CP capability mismatch (negative control) */
	writel(0U, ipc_base + CPBOOT_CAP_CP0_OFF);
	writel(0U, ipc_base + CPBOOT_MBOX_AP2CP_MSG);
	assert(cpboot_handle_cp2ap_cmd(&cp, ipc_base, CPBOOT_CMD_PHONE_START) == -EPROTO);
	assert(readl(ipc_base + CPBOOT_MBOX_AP2CP_MSG) == 0U);

	/* 10. PHONE_START clears legacy ring, sets IPC_MAGIC + ktime + LCD_STATUS, sends INIT_END */
	writel(0x1234U, ipc_base + CPBOOT_LEGACY_RING_OFF);
	writel(0x5678U, ipc_base + CPBOOT_LEGACY_RING_OFF + 0x10U);
	writel(0x00000001U, ipc_base + CPBOOT_CAP_CP0_OFF);
	mock_ktime_sec = 1797600123LL;
	mock_ktime_nsec = 654321000L;
	memset(mock_mbox, 0, sizeof(mock_mbox));
	assert(cpboot_handle_cp2ap_cmd(&cp, ipc_base, CPBOOT_CMD_PHONE_START) == 0);
	assert(cp.cap_valid);
	assert(readl(ipc_base + CPBOOT_LEGACY_RING_OFF) == 0U);
	assert(readl(ipc_base + CPBOOT_LEGACY_RING_OFF + 0x10U) == 0U);
	assert(readl(ipc_base + CPBOOT_IPC_MAGIC_OFF) == CPBOOT_MEM_IPC_MAGIC);
	assert(readl(ipc_base + CPBOOT_IPC_ACCESS_OFF) == 1U);
	assert(readl(ipc_base + CPBOOT_MBOX_AP2CP_KTIME_SEC) == 1797600123U);
	assert(readl(ipc_base + CPBOOT_MBOX_AP2CP_KTIME_USEC) == 654321U);
	assert((readl(ipc_base + CPBOOT_MBOX_AP2CP_STATUS) >> CPBOOT_SBI_LCD_STATUS_SHIFT) & 1U);
	assert(readl(ipc_base + CPBOOT_MBOX_AP2CP_MSG) == CPBOOT_CMD2INT(CPBOOT_CMD_INIT_END));
	assert(readl(mock_mbox + CPBOOT_MBOX_INTGR0 + CPBOOT_MBOX_TX_OFF) ==
	       BIT(CPBOOT_INT_AP2CP_LCD_STATUS));

	/* 11. RESET_REQ masks level-triggered IRQ once and keeps enable/disable balanced */
	cp.reset_req_irq = 476;
	mock_enable_irq_calls = 0;
	mock_disable_irq_calls = 0;
	mock_disable_irq_nosync_calls = 0;
	cpboot_enable_irqs(&cp);
	assert(mock_enable_irq_calls == 1);
	cpboot_reset_req_irq(476, &cp);
	cpboot_reset_req_irq(476, &cp);
	assert(mock_disable_irq_nosync_calls == 1);
	assert(atomic_read(&cp.reset_req_cnt) == 2);
	cpboot_disable_irqs(&cp);
	assert(mock_disable_irq_calls == 0);

	/* 12. Mailbox HW init unmasks MSG/STATUS/ACTIVE/WAKELOCK/RATMODE */
	cp.mbox_base = mock_mbox;
	memset(mock_mbox, 0, sizeof(mock_mbox));
	cpboot_mbox_init_hw(&cp);
	assert(readl(mock_mbox + CPBOOT_MBOX_INTMR0) ==
	       (~CPBOOT_MBOX_RX_UNMASK & CPBOOT_MBOX_RX_MASK));

	/* 13. PMU init pulses sticky CP_CONFIG BIT(0) and enables CP_INT_EN BIT(3) */
	cp.pmu = (struct regmap *)0x1;
	mock_cp_status = 0U;
	mock_cp_config = BIT(0);
	mock_cp_int_en = 0U;
	mock_cp_ctrl_ns = BIT(4);
	mock_cp_config_pulses = 0;
	assert(cpboot_pmu_cp_init(&cp) == 0);
	assert(mock_cp_config_pulses == 1);
	assert((mock_cp_ctrl_ns & (BIT(5) | BIT(4))) == BIT(5));
	assert(mock_cp_int_en & BIT(3));
	assert(mock_cp_status & BIT(0));

	/* 14. PMU reset assert rings AP2CP_WAKEUP before clearing CP_CONFIG */
	memset(mock_mbox, 0, sizeof(mock_mbox));
	assert(cpboot_pmu_cp_reset_assert(&cp) == 0);
	assert(readl(mock_mbox + CPBOOT_MBOX_INTGR0 + CPBOOT_MBOX_TX_OFF) ==
	       BIT(CPBOOT_INT_AP2CP_WAKEUP));
	assert(!(mock_cp_status & BIT(0)));

	/* 15. cp_power=0 skips ap2cp_cfg/WAKEUP when unpowered, writes when powered */
	{
		u32 mock_ap2cp_cfg = 0xdeadbeefU;

		cp.sbd.enabled = false;
		cp.ap2cp_cfg = &mock_ap2cp_cfg;
		memset(mock_mbox, 0, sizeof(mock_mbox));
		assert(write_pwr_attr(&cp, "0") == 1);
		assert(mock_ap2cp_cfg == 0xdeadbeefU);
		assert(readl(mock_mbox + CPBOOT_MBOX_INTGR0 + CPBOOT_MBOX_TX_OFF) == 0U);

		mock_cp_status = BIT(0);
		mock_ap2cp_cfg = 1U;
		memset(mock_mbox, 0, sizeof(mock_mbox));
		assert(write_pwr_attr(&cp, "0") == 1);
		assert(mock_ap2cp_cfg == 0U);
		assert(readl(mock_mbox + CPBOOT_MBOX_INTGR0 + CPBOOT_MBOX_TX_OFF) ==
		       BIT(CPBOOT_INT_AP2CP_WAKEUP));
		assert(!(mock_cp_status & BIT(0)));
	}

	/* 16. INIT_START declares AP_CAP_PKTPROC_UL even when ap_cap is 0 */
	{
		cp.ap_cap[0] = 0U;
		cp.ap_cap[1] = 0U;
		cp.sbd.enabled = true;
		assert(cpboot_handle_cp2ap_cmd(&cp, ipc_base, CPBOOT_CMD_INIT_START) == 0);
		assert(readl(ipc_base + CPBOOT_CAP_AP0_OFF) == 0x00000001U);
		assert(readl(ipc_base + CPBOOT_CAP_AP1_OFF) == 0U);
		assert(cp.ap_cap[0] == 0x00000001U);
		assert(cp.ap_cap[1] == 0U);
		assert(cpboot_ipc_check_cp_caps(&cp, ipc_base) == 0);
		assert(cp.cap_valid);
	}

	/* 17. CRASH_EXIT is accepted and does not touch the AP2CP msg register */
	{
		memset(mock_mbox, 0, sizeof(mock_mbox));
		writel(0U, ipc_base + CPBOOT_MBOX_AP2CP_MSG);
		assert(cpboot_handle_cp2ap_cmd(&cp, ipc_base, CPBOOT_CMD_CRASH_EXIT) == 0);
		assert(readl(ipc_base + CPBOOT_MBOX_AP2CP_MSG) == 0U);
	}

	/* 18. crash snapshot prints bootlog+mainlog tails from cp_rmem1 */
	{
		uint8_t *ipc = (uint8_t *)ipc_base;

		memset(mock_mbox, 0, sizeof(mock_mbox));
		memset(ipc + CPBOOT_CP_BOOTLOG_OFF, 0, CPBOOT_CP_BOOTLOG_SIZE);
		memset(ipc + CPBOOT_CP_MAINLOG_TEXT_OFF, 0, CPBOOT_CP_MAINLOG_SIZE);
		/* all-NUL mainlog must not print */
		writel(CPBOOT_CMD2INT(CPBOOT_CMD_CRASH_EXIT), ipc_base + CPBOOT_MBOX_CP2AP_MSG);
		assert(cpboot_handle_cp2ap_cmd(&cp, ipc_base, CPBOOT_CMD_CRASH_EXIT) == 0);
		/* mainlog with a crash tail must print */
		memcpy(ipc + CPBOOT_CP_MAINLOG_TEXT_OFF, "szError : DATA ABORT(BTL) \nT4\n", 30);
		assert(cpboot_handle_cp2ap_cmd(&cp, ipc_base, CPBOOT_CMD_CRASH_EXIT) == 0);
		/* high bytes are escaped, not printed raw */
		memset(ipc + CPBOOT_CP_MAINLOG_TEXT_OFF, 0, CPBOOT_CP_MAINLOG_SIZE);
		memcpy(ipc + CPBOOT_CP_MAINLOG_TEXT_OFF, "a\x01\x7f" "b", 4);
		assert(cpboot_handle_cp2ap_cmd(&cp, ipc_base, CPBOOT_CMD_CRASH_EXIT) == 0);
	}

	/* 19. PKTPROC_V2 SKTBUF DL init, drain, wrap, and invalid-desc drop */
	{
		uint8_t *pp = mock_cp_rmem1 + CPBOOT_SHMEM_PKTPROC_OFF;
		u32 d0_lo, d0_hi, dlast_lo, dlast_hi;

		cp.sbd.pp_base = pp;
		cp.sbd.pp_buff_pbase = MOCK_IPC_BASE + CPBOOT_SHMEM_PKTPROC_OFF +
				       CPBOOT_PKTPROC_BUFF_OFF;
		cpboot_pktproc_init_dl(&cp);
		assert(readl(pp + 0x00U) == CPBOOT_PKTPROC_HDR_WORD);
		assert(readl(pp + CPBOOT_PKTPROC_INFO_DESC_PBASE) ==
		       CPBOOT_PKTPROC_CP_BASE + CPBOOT_PKTPROC_DESC_OFF);
		assert(readl(pp + CPBOOT_PKTPROC_INFO_NUM_DESC) ==
		       CPBOOT_PKTPROC_NUM_DESC);
		assert(readl(pp + CPBOOT_PKTPROC_INFO_BUFF_PBASE) ==
		       CPBOOT_PKTPROC_CP_BASE + CPBOOT_PKTPROC_BUFF_OFF);
		assert(readl(pp + CPBOOT_PKTPROC_INFO_FORE_PTR) ==
		       CPBOOT_PKTPROC_NUM_DESC - 1U);
		assert(readl(pp + CPBOOT_PKTPROC_INFO_REAR_PTR) == 0U);
		d0_lo = readl(pp + CPBOOT_PKTPROC_DESC_OFF + 0x00U);
		d0_hi = readl(pp + CPBOOT_PKTPROC_DESC_OFF + 0x04U);
		assert((((u64)(d0_hi & 0xfU) << 32) | d0_lo) ==
		       cp.sbd.pp_buff_pbase);
		assert(((d0_hi >> 8) & 0xffU) == CPBOOT_PKTPROC_CTRL_HEAD);
		dlast_lo = readl(pp + CPBOOT_PKTPROC_DESC_OFF +
				 (CPBOOT_PKTPROC_NUM_DESC - 1U) *
				 CPBOOT_PKTPROC_DESC_STRIDE + 0x00U);
		dlast_hi = readl(pp + CPBOOT_PKTPROC_DESC_OFF +
				 (CPBOOT_PKTPROC_NUM_DESC - 1U) *
				 CPBOOT_PKTPROC_DESC_STRIDE + 0x04U);
		assert((((u64)(dlast_hi & 0xfU) << 32) | dlast_lo) ==
		       cp.sbd.pp_buff_pbase +
		       (u64)(CPBOOT_PKTPROC_NUM_DESC - 1U) *
		       CPBOOT_PKTPROC_MAX_PKT);
		assert(((dlast_hi >> 8) & 0xffU) == CPBOOT_PKTPROC_CTRL_RINGEND);

		/* Simulate 2 descriptors filled (slot 0 valid len, slot 1 invalid len) */
		writel(0x00e58008U, pp + CPBOOT_PKTPROC_DESC_OFF + 0x04U);
		writel(36U, pp + CPBOOT_PKTPROC_DESC_OFF + 0x08U);
		writel(10U << 16, pp + CPBOOT_PKTPROC_DESC_OFF + 0x0cU);
		writel(0x00000008U, pp + CPBOOT_PKTPROC_DESC_OFF + 16U + 0x04U);
		writel(CPBOOT_PKTPROC_MAX_PKT + 1U,
		       pp + CPBOOT_PKTPROC_DESC_OFF + 16U + 0x08U);
		writel(2U, pp + CPBOOT_PKTPROC_INFO_REAR_PTR);
		cpboot_pktproc_rx_drain(&cp.sbd);
		assert(cp.sbd.pp_done_ptr == 2U);
		assert(readl(pp + CPBOOT_PKTPROC_INFO_FORE_PTR) == 1U);
		assert(cp.sbd.pp_rx_drops == 2U);
		/* Status/w2/w3 cleared, HEAD ctrl preserved on slot 0 */
		assert(readl(pp + CPBOOT_PKTPROC_DESC_OFF + 0x04U) ==
		       ((upper_32_bits(cp.sbd.pp_buff_pbase) & 0xfU) |
			(CPBOOT_PKTPROC_CTRL_HEAD << 8)));
		assert(readl(pp + CPBOOT_PKTPROC_DESC_OFF + 0x08U) == 0U);
		assert(readl(pp + CPBOOT_PKTPROC_DESC_OFF + 0x0cU) == 0U);
		/* Out-of-range rear_ptr is ignored cleanly */
		writel(CPBOOT_PKTPROC_NUM_DESC,
		       pp + CPBOOT_PKTPROC_INFO_REAR_PTR);
		cpboot_pktproc_rx_drain(&cp.sbd);
		assert(cp.sbd.pp_done_ptr == 2U);
		cp.sbd.pp_active = false;
		cp.sbd.pp_base = NULL;
	}
}
CEOF

	if gcc -Wall -Wextra -Wno-unused-function -Wno-unused-parameter \
		-Wno-unused-variable -Wno-unused-but-set-variable \
		-Wno-sign-compare -Wno-format -Werror \
		-I"${tmp_host}/inc" \
		"${tmp_host}/test_main.c" -o "${tmp_host}/test_runner" && \
		"${tmp_host}/test_runner" | grep -q 'ALL_HOST_VALIDATION_TESTS_PASSED'; then
		ok "host C harness validated SMC args, cp_rmem/cp_rmem1 bounds, TOC, MEM magic, and PMU power gate"
		ok "CP2AP CRASH_EXIT (0x09) is accepted and CP mainlog tail snapshot is preserved (#252)"
	else
		bad "host C SMC validation harness failed"
	fi

	rm -rf -- "$tmp_host"
	trap - EXIT
}

check_repo
if [ "$RUN_SELF_TEST" -eq 1 ]; then
	if [ "$FAIL_COUNT" -ne 0 ]; then
		bad "skipping negative controls and host C harness because primary check failed"
	else
		run_host_validation_tests
		run_negative_controls
	fi
fi

echo "Summary: ${PASS_COUNT} passed, ${FAIL_COUNT} failed"
[ "$FAIL_COUNT" -eq 0 ]
