// SPDX-License-Identifier: GPL-2.0-only
/*
 * Exynos 2100 Shannon s5123ap CP boot, mailbox, and SBD shared-memory driver.
 *
 * Boot-inert by design: probe() maps registers and looks up reserved memory
 * regions without writing PMU, SMC, AP2CP_CFG, mailbox, or SHMEM. Power-on,
 * SMC firmware verification, handshake, and SBD IPC are opt-in via sysfs.
 */

#include <linux/arm-smccc.h>
#include <linux/atomic.h>
#include <linux/capability.h>
#include <linux/ctype.h>
#include <linux/delay.h>
#include <linux/device.h>
#include <linux/fs.h>
#include <linux/gpio/consumer.h>
#include <linux/if_arp.h>
#include <linux/interrupt.h>
#include <linux/io.h>
#include <linux/jiffies.h>
#include <linux/list.h>
#include <linux/mfd/syscon.h>
#include <linux/miscdevice.h>
#include <linux/mod_devicetable.h>
#include <linux/module.h>
#include <linux/mutex.h>
#include <linux/netdevice.h>
#include <linux/of.h>
#include <linux/of_address.h>
#include <linux/of_irq.h>
#include <linux/overflow.h>
#include <linux/pinctrl/consumer.h>
#include <linux/platform_device.h>
#include <linux/regulator/consumer.h>
#include <linux/poll.h>
#include <linux/regmap.h>
#include <linux/sizes.h>
#include <linux/skbuff.h>
#include <linux/slab.h>
#include <linux/spinlock.h>
#include <linux/timekeeping.h>
#include <linux/uaccess.h>
#include <linux/wait.h>
#include <linux/workqueue.h>

/* Exynos 2100 CP SMC constants (from vendor pmucal_cp.h & modem_v1.h). */
#define CPBOOT_SMC_ID			0x82000700UL
#define CPBOOT_SMC_CLK_ID		0x82001011UL
#define CPBOOT_SSS_CLK_ENABLE		0UL
#define CPBOOT_SSS_CLK_DISABLE		1UL
#define CPBOOT_SMC_READ_CTRL		3UL
#define CPBOOT_SMC_WRITE_CTRL		4UL
#define CPBOOT_CTRL_S			0UL
#define CPBOOT_CTRL_NS			1UL

#define CPBOOT_SEC_MODE_NORMAL		0UL
#define CPBOOT_SEC_MODE_DUMP		1UL
#define CPBOOT_SEC_MODE_RE_INIT		2UL
#define CPBOOT_SEC_MODE_MANUAL		7UL
#define CPBOOT_SEC_MODE_CONTINUE	8UL
#define CPBOOT_SEC_MODE_EXT_BAAW	11UL
#define CPBOOT_SEC_MODE_VSS		12UL
#define CPBOOT_SEC_NOT_FINISH		0x100
#define CPBOOT_SEC_MAX_POLL		4096

/* Firmware TOC & MEM map geometry in cp_rmem0 / cp_rmem1. */
#define CPBOOT_TOC_OFF			0x8000U
#define CPBOOT_TOC_SIZE			512U
#define CPBOOT_TOC_MAX_ENTRIES		16U
#define CPBOOT_TOC_MEM_OFF_MASK		0x3fffffffU
#define CPBOOT_MEM_MAP_OFF		0x00a0U
#define CPBOOT_MEM_MAP_MAGIC		0x4d454d00U
#define CPBOOT_SHMEM_PKTPROC_OFF	0x00800000U
#define CPBOOT_SHMEM_PKTPROC_SIZE	0x01000000U

struct cpboot_toc_entry {
	char name[12];
	__le32 img_offset;
	__le32 mem_offset;
	__le32 size;
	__le32 crc;
	__le32 reserved;
} __packed;

/* Exynos 2100 PMU offsets (pmu_system_controller @0x15860000). */
#define CPBOOT_PMU_VGPIO_TX_MON		0x0a10U
#define CPBOOT_PMU_CP_CONFIG		0x3900U
#define CPBOOT_PMU_CP_STATUS		0x3904U
#define CPBOOT_PMU_CP_OUT		0x3920U
#define CPBOOT_PMU_CP_IN		0x3924U
#define CPBOOT_PMU_CP_INT_EN		0x3944U
#define CPBOOT_PMU_SYSTEM_OUT		0x3c20U

/* Exynos 2100 CP mailbox offsets (cp_mailbox @0x15940000). */
#define CPBOOT_MBOX_INTGR0		0x0008U
#define CPBOOT_MBOX_INTCR0		0x000cU
#define CPBOOT_MBOX_INTMR0		0x0010U
#define CPBOOT_MBOX_INTSR0		0x0014U
#define CPBOOT_MBOX_INTMSR0		0x0018U
#define CPBOOT_MBOX_TX_OFF		0x0014U
#define CPBOOT_MBOX_RX_SHIFT		16
#define CPBOOT_MBOX_RX_MASK		(0xffffU << CPBOOT_MBOX_RX_SHIFT)

/* Mailbox interrupt bits (from stock DTBO cpif). */
#define CPBOOT_INT_AP2CP_MSG		0
#define CPBOOT_INT_AP2CP_WAKEUP		1
#define CPBOOT_INT_AP2CP_STATUS		2
#define CPBOOT_INT_AP2CP_ACTIVE		3
#define CPBOOT_INT_AP2CP_LCD_STATUS	4

#define CPBOOT_IRQ_CP2AP_MSG		0
#define CPBOOT_IRQ_CP2AP_STATUS		2
#define CPBOOT_IRQ_CP2AP_ACTIVE		3
#define CPBOOT_IRQ_CP2AP_WAKELOCK	8
#define CPBOOT_IRQ_CP2AP_RATMODE	9
#define CPBOOT_MBOX_RX_UNMASK \
	(BIT(CPBOOT_MBOX_RX_SHIFT + CPBOOT_IRQ_CP2AP_MSG) | \
	 BIT(CPBOOT_MBOX_RX_SHIFT + CPBOOT_IRQ_CP2AP_STATUS) | \
	 BIT(CPBOOT_MBOX_RX_SHIFT + CPBOOT_IRQ_CP2AP_ACTIVE) | \
	 BIT(CPBOOT_MBOX_RX_SHIFT + CPBOOT_IRQ_CP2AP_WAKELOCK) | \
	 BIT(CPBOOT_MBOX_RX_SHIFT + CPBOOT_IRQ_CP2AP_RATMODE))

/* SHMEM_IPC layout inside cp_rmem1 (+0x000000, 8 MiB). */
#define CPBOOT_SHMEM_CP_SIZE		0x0d000000U
#define CPBOOT_SHMEM_VSS_OFF		0x0d000000U
#define CPBOOT_SHMEM_VSS_SIZE		0x00800000U
#define CPBOOT_SHMEM_IPC_OFF		0x00000000U
#define CPBOOT_SHMEM_IPC_SIZE		0x00800000U

#define CPBOOT_IPC_MAGIC_OFF		0x0000U
#define CPBOOT_IPC_ACCESS_OFF		0x0004U
#define CPBOOT_LEGACY_RING_OFF		0x0010U
#define CPBOOT_LEGACY_RING_SIZE		0x0020U
#define CPBOOT_OFF_CMSG_PTR		0x0060U
#define CPBOOT_OFF_SRINFO_PTR		0x0064U
#define CPBOOT_OFF_CLK_PTR		0x0068U
#define CPBOOT_OFF_DESC_PTR		0x006cU
#define CPBOOT_OFF_CAP_PTR		0x0070U

#define CPBOOT_CAP_BASE			0x00a0U
#define CPBOOT_CAP_AP0_OFF		(CPBOOT_CAP_BASE + 0x00U)
#define CPBOOT_CAP_CP0_OFF		(CPBOOT_CAP_BASE + 0x04U)
#define CPBOOT_CAP_AP1_OFF		(CPBOOT_CAP_BASE + 0x08U)
#define CPBOOT_CAP_CP1_OFF		(CPBOOT_CAP_BASE + 0x0cU)
/* AP capability bits: vendor modem_prj.h AP_CAP_PKTPROC_UL, declared in
 * link_device.c write_ap_capabilities() before the CP compares caps. */
#define CPBOOT_AP_CAP_PKTPROC_UL		0x1U
#define CPBOOT_CMSG_BASE		0x00c0U
#define CPBOOT_CLK_TABLE_BASE		0x0200U
#define CPBOOT_SBD_HDR_OFF		0x0800U
#define CPBOOT_CLK_TABLE_SIZE		(CPBOOT_SBD_HDR_OFF - CPBOOT_CLK_TABLE_BASE)
#define CPBOOT_CLK_TABLE_MAGIC		0x00305443U
#define CPBOOT_CLK_MAX_TABLES		3U
#define CPBOOT_CLK_MAX_LEVELS		16U
#define CPBOOT_ECT_MAGIC		0x41524150U
#define CPBOOT_ECT_MAX_SIZE		(1024U * 1024U)
#define CPBOOT_PKTPROC_HDR_ZERO_SZ	4096U
#define CPBOOT_PKTPROC_CP_BASE		0x50800000U
#define CPBOOT_PKTPROC_INFO_SIZE	0x00000100U
#define CPBOOT_PKTPROC_DESC_OFF		0x00000100U
#define CPBOOT_PKTPROC_BUFF_OFF		0x00100000U
#define CPBOOT_PKTPROC_MAX_PKT		0x00000800U
#define CPBOOT_PKTPROC_NUM_DESC		2048U
#define CPBOOT_PKTPROC_DESC_STRIDE	16U
#define CPBOOT_PKTPROC_BUFF_SIZE	((u64)CPBOOT_PKTPROC_NUM_DESC * \
					 CPBOOT_PKTPROC_MAX_PKT)
#define CPBOOT_PKTPROC_MAP_SIZE		(CPBOOT_PKTPROC_BUFF_OFF + \
					 CPBOOT_PKTPROC_BUFF_SIZE)
/* pktproc_info_v2: num_queues=1, desc_mode=SKTBUF(1), irq_mode=0 (shared). */
#define CPBOOT_PKTPROC_HDR_WORD		(1U | (1U << 4) | (0U << 6) | \
					 (CPBOOT_PKTPROC_MAX_PKT << 8))
#define CPBOOT_PKTPROC_INFO_DESC_PBASE	0x04U
#define CPBOOT_PKTPROC_INFO_NUM_DESC	0x08U
#define CPBOOT_PKTPROC_INFO_BUFF_PBASE	0x0cU
#define CPBOOT_PKTPROC_INFO_FORE_PTR	0x10U
#define CPBOOT_PKTPROC_INFO_REAR_PTR	0x14U
#define CPBOOT_PKTPROC_CTRL_HEAD	0x80U
#define CPBOOT_PKTPROC_CTRL_RINGEND	0x08U
#define CPBOOT_SRINFO_OFF		0xf800U
#define CPBOOT_SRINFO_SIZE		0x0800U
#define CPBOOT_SBD_DATA_OFF		0x10000U

#define CPBOOT_MBOX_AP2CP_MSG		(CPBOOT_CMSG_BASE + 0x00U)
#define CPBOOT_MBOX_CP2AP_MSG		(CPBOOT_CMSG_BASE + 0x04U)
#define CPBOOT_MBOX_AP2CP_STATUS	(CPBOOT_CMSG_BASE + 0x08U)
#define CPBOOT_MBOX_CP2AP_STATUS	(CPBOOT_CMSG_BASE + 0x0cU)
#define CPBOOT_MBOX_AP2CP_KTIME_SEC	(CPBOOT_CMSG_BASE + 0x38U)
#define CPBOOT_MBOX_AP2CP_KTIME_USEC	(CPBOOT_CMSG_BASE + 0x3cU)

/* ap2cp_united_status bitfields. */
#define CPBOOT_SBI_AP_WAKEUP_SHIFT	0
#define CPBOOT_SBI_AP_WAKEUP_MASK	0x1U
#define CPBOOT_SBI_AP_STATUS_SHIFT	1
#define CPBOOT_SBI_AP_STATUS_MASK	0xfU
#define CPBOOT_SBI_PDA_ACTIVE_SHIFT	5
#define CPBOOT_SBI_PDA_ACTIVE_MASK	0x1U
#define CPBOOT_SBI_SYS_REV_SHIFT	6
#define CPBOOT_SBI_SYS_REV_MASK		0xffU
#define CPBOOT_SBI_DS_DET_SHIFT		14
#define CPBOOT_SBI_DS_DET_MASK		0x3U
#define CPBOOT_SBI_EXT_BACKTRACE_SHIFT	17
#define CPBOOT_SBI_EXT_BACKTRACE_MASK	0x1U
#define CPBOOT_SBI_LCD_STATUS_SHIFT	27
#define CPBOOT_SBI_LCD_STATUS_MASK	0x1U

/* cp2ap_united_status bitfields. */
#define CPBOOT_SBI_CP_STATUS_SHIFT	1
#define CPBOOT_SBI_CP_STATUS_MASK	0xfU
#define CPBOOT_SBI_LTE_ACTIVE_SHIFT	5
#define CPBOOT_SBI_LTE_ACTIVE_MASK	0x1U
#define CPBOOT_SBI_CP2AP_WK_SHIFT	6
#define CPBOOT_SBI_CP2AP_WK_MASK	0x1U
#define CPBOOT_SBI_CRASH_TYPE_SHIFT	23
#define CPBOOT_SBI_CRASH_TYPE_MASK	0xfU

/* SIPC5 SHMEM commands & magic values. */
#define CPBOOT_MEM_IPC_MAGIC		0x000000aaU
#define CPBOOT_MEM_BOOT_MAGIC		0x424f4f54U
#define CPBOOT_MASK_INT_VALID		0x0080U
#define CPBOOT_MASK_CMD_VALID		0x0040U
#define CPBOOT_MASK_CMD_FIELD		0x003fU
#define CPBOOT_MASK_SEND_DATA		0x0001U
#define CPBOOT_CMD2INT(c)		((c) | CPBOOT_MASK_INT_VALID | \
					 CPBOOT_MASK_CMD_VALID)

#define CPBOOT_CMD_INIT_START		0x01U
#define CPBOOT_CMD_INIT_END		0x02U
#define CPBOOT_CMD_REQ_ACTIVE		0x03U
#define CPBOOT_CMD_RES_ACTIVE		0x04U
#define CPBOOT_CMD_PHONE_START		0x08U
#define CPBOOT_CMD_CRASH_EXIT		0x09U
#define CPBOOT_CMD_PIF_INIT_DONE	0x0dU

/*
 * CP MAINLOG ring at the top of cp_rmem1.  The CP writes the boot banner
 * at MAINLOG+0x000004 and the main log at MAINLOG+0x000400; both are
 * NUL-terminated strings that the CP truncates on its next boot.  After
 * a CP crash (CP2AP cmd 0x09) the tail of the main log holds the
 * firmware exception text ("szError : DATA ABORT(...)") but it is gone
 * within seconds once the CP reboots, so snapshot it into the kernel
 * log when the crash is announced.
 */
#define CPBOOT_CP_MAINLOG_OFF		0x07ff000U
#define CPBOOT_CP_BOOTLOG_OFF		(CPBOOT_CP_MAINLOG_OFF + 0x000004U)
#define CPBOOT_CP_BOOTLOG_SIZE		0x000400U
#define CPBOOT_CP_MAINLOG_TEXT_OFF	(CPBOOT_CP_MAINLOG_OFF + 0x000400U)
#define CPBOOT_CP_MAINLOG_SIZE		0x000c00U

/* Exynos 2100 SBD descriptor geometry (MAX_SBD_LINK_IDS = 32). */
#define CPBOOT_SBD_MAX_LINK_IDS		32U
#define CPBOOT_SBD_NUM_CH		10U
#define CPBOOT_SBD_NUM_NETDEVS		8U
#define CPBOOT_SBD_RX_QUEUE_MAX		1024U
#define CPBOOT_SBD_QOS_HIPRIO		10U
#define CPBOOT_SBD_QOS_NORMAL		11U
#define CPBOOT_SBD_RPWP_OFF		(CPBOOT_SBD_HDR_OFF + 0x0cU + \
					 CPBOOT_SBD_MAX_LINK_IDS * 2U * 8U + \
					 CPBOOT_SBD_MAX_LINK_IDS * 2U * 20U)

enum cpboot_rmem_id {
	CPBOOT_RMEM_CP = 0,
	CPBOOT_RMEM_IPC,
	CPBOOT_NUM_RMEM,
};

struct exynos_cpboot;

struct cpboot_rmem_dev {
	struct exynos_cpboot *cp;
	struct miscdevice misc;
	struct resource res;
	bool res_valid;
	void __iomem *base;
	unsigned int open_cnt;
};

struct cpboot_sbd_ch_cfg {
	u16 ch_id;
	u16 ul_slots;
	u16 dl_slots;
	u16 ul_buf_size;
	u16 dl_buf_size;
	bool lnk_hdr;
	const char *dev_name;
};

/* Matches stock DTBO cpif iodevs order for EUR (non-region-gated, SBD IPC). */
static const struct cpboot_sbd_ch_cfg cpboot_sbd_cfgs[CPBOOT_SBD_NUM_CH] = {
	{ .ch_id = 35,  .ul_slots = 16,  .dl_slots = 16,   .ul_buf_size = 2048, .dl_buf_size = 2048, .lnk_hdr = true,  .dev_name = "umts_cass" },
	{ .ch_id = 235, .ul_slots = 16,  .dl_slots = 32,   .ul_buf_size = 4096, .dl_buf_size = 4096, .lnk_hdr = true,  .dev_name = "umts_ipc0" },
	{ .ch_id = 236, .ul_slots = 16,  .dl_slots = 32,   .ul_buf_size = 4096, .dl_buf_size = 4096, .lnk_hdr = true,  .dev_name = "umts_ipc1" },
	{ .ch_id = 245, .ul_slots = 16,  .dl_slots = 512,  .ul_buf_size = 2048, .dl_buf_size = 2048, .lnk_hdr = true,  .dev_name = "umts_rfs0" },
	{ .ch_id = 1,   .ul_slots = 32,  .dl_slots = 64,   .ul_buf_size = 2048, .dl_buf_size = 2048, .lnk_hdr = true,  .dev_name = "umts_csd" },
	{ .ch_id = 25,  .ul_slots = 16,  .dl_slots = 16,   .ul_buf_size = 2048, .dl_buf_size = 2048, .lnk_hdr = true,  .dev_name = "umts_router" },
	{ .ch_id = 28,  .ul_slots = 16,  .dl_slots = 128,  .ul_buf_size = 2048, .dl_buf_size = 2048, .lnk_hdr = true,  .dev_name = "umts_dm0" },
	{ .ch_id = 244, .ul_slots = 16,  .dl_slots = 32,   .ul_buf_size = 2048, .dl_buf_size = 2048, .lnk_hdr = true,  .dev_name = "ipc_loopback0" },
	{ .ch_id = CPBOOT_SBD_QOS_HIPRIO, .ul_slots = 256, .dl_slots = 1024, .ul_buf_size = 2048, .dl_buf_size = 2048, .lnk_hdr = false, .dev_name = "umts_multipdp_hiprio" },
	{ .ch_id = CPBOOT_SBD_QOS_NORMAL, .ul_slots = 512, .dl_slots = 1024, .ul_buf_size = 2048, .dl_buf_size = 2048, .lnk_hdr = false, .dev_name = "umts_multipdp" },
};

struct cpboot_sbd_pkt {
	struct list_head node;
	size_t len;
	u8 data[];
};

struct cpboot_sbd;

struct cpboot_sbd_ch {
	struct cpboot_sbd *sbd;
	const struct cpboot_sbd_ch_cfg *cfg;
	unsigned int idx;
	u32 ul_ch_off;
	u32 dl_ch_off;
	u32 ul_attr_off;
	u32 dl_attr_off;
	u32 ul_buf_off;
	u32 dl_buf_off;
	u32 ul_data_off;
	u32 dl_data_off;
	struct miscdevice misc;
	bool registered;
	spinlock_t q_lock;
	struct list_head rx_list;
	unsigned int rx_qlen;
	wait_queue_head_t rx_wq;
	wait_queue_head_t ul_wq;
	u16 dl_tail_shadow;
	u16 ul_head_shadow;
	u64 rx_frames;
	u64 tx_frames;
	u64 rx_drops;
};

struct cpboot_rmnet_dev {
	struct cpboot_sbd *sbd;
	struct net_device *netdev;
	u16 ch_id;
	char name[16];
};

struct cpboot_rmnet_priv {
	struct cpboot_rmnet_dev *rnet;
};

struct cpboot_sbd {
	struct exynos_cpboot *cp;
	struct mutex enable_lock;
	spinlock_t tx_lock;
	struct mutex rx_lock;
	void __iomem *base;
	resource_size_t size;
	void __iomem *pp_base;
	u64 pp_buff_pbase;
	u32 pp_done_ptr;
	u32 pp_fore_shadow;
	bool pp_active;
	u64 pp_rx_frames;
	u64 pp_rx_drops;
	bool enabled;
	unsigned int open_cnt;
	struct work_struct rx_work;
	struct cpboot_sbd_ch ch[CPBOOT_SBD_NUM_CH];
	struct cpboot_rmnet_dev rmnet[CPBOOT_SBD_NUM_NETDEVS];
};

struct cpboot_clk_table_entry {
	char shm_name[4];
	u32 count;
	u32 freqs_khz[CPBOOT_CLK_MAX_LEVELS];
};

struct cpboot_clk_tables {
	u32 num_tables;
	struct cpboot_clk_table_entry tables[CPBOOT_CLK_MAX_TABLES];
};

struct exynos_cpboot {
	struct device *dev;
	void __iomem *ap2cp_cfg;
	void __iomem *mbox_base;
	struct regmap *pmu;
	struct gpio_desc *tray_detect;
	struct regulator *vddrf;
	bool vddrf_on;

	int mbox_irq;
	int reset_req_irq;
	int cp_active_irq;
	bool irqs_enabled;
	atomic_t reset_req_armed;

	struct mutex lock;
	unsigned int power_state;
	unsigned int ds_det;
	unsigned int sys_rev;
	unsigned int ext_backtrace;
	bool auto_handshake;
	bool init_start_seen;
	bool phone_start_seen;
	bool cap_valid;
	u32 ap_cap[2];
	u32 cp_cap[2];

	atomic64_t mbox_seq;
	atomic_t mbox_irq_cnt;
	atomic_t reset_req_cnt;
	atomic_t cp_active_cnt;
	atomic_t last_cp2ap_cmd;
	wait_queue_head_t mbox_wq;

	struct resource ect_res;
	bool ect_res_valid;
	struct cpboot_clk_tables clk_tables;
	struct cpboot_rmem_dev rmem[CPBOOT_NUM_RMEM];
	struct cpboot_sbd sbd;
};

/* ---------- SMC & PMU sequence helpers ---------- */

static int cpboot_smc_read_ctrl(unsigned long reg, u32 *val_out)
{
	struct arm_smccc_res res;
	u32 low, high;

	arm_smccc_smc(CPBOOT_SMC_ID, CPBOOT_SMC_READ_CTRL, 0, reg,
		      0, 0, 0, 0, &res);
	if (res.a0 & 0xffff)
		return -EIO;
	low = (u32)(res.a0 >> 16) & 0xffffU;

	arm_smccc_smc(CPBOOT_SMC_ID, CPBOOT_SMC_READ_CTRL, 1, reg,
		      0, 0, 0, 0, &res);
	if (res.a0 & 0xffff)
		return -EIO;
	high = (u32)(res.a0 >> 16) & 0xffffU;

	*val_out = (high << 16) | low;
	return 0;
}

static int cpboot_smc_rmw_ctrl(unsigned long reg, u32 mask, u32 val)
{
	struct arm_smccc_res res;
	u32 cur = 0;
	int ret;

	if (mask != U32_MAX) {
		ret = cpboot_smc_read_ctrl(reg, &cur);
		if (ret)
			return ret;
		val = (cur & ~mask) | (val & mask);
	}

	arm_smccc_smc(CPBOOT_SMC_ID, CPBOOT_SMC_WRITE_CTRL, val, reg,
		      0, 0, 0, 0, &res);
	if (res.a0 > 0)
		return -EIO;
	return 0;
}

static void cpboot_mbox_ring(struct exynos_cpboot *cp, u32 int_num);
static bool cpboot_pmu_is_powered(struct exynos_cpboot *cp);
static void cpboot_crash_snapshot(struct exynos_cpboot *cp,
				  void __iomem *ipc_base);

static int cpboot_pmu_wait_bits(struct regmap *pmu, u32 off, u32 mask, u32 want)
{
	u32 val = 0;
	int ret, i;

	for (i = 0; i < 500000; i++) {
		ret = regmap_read(pmu, off, &val);
		if (ret)
			return ret;
		if ((val & mask) == want)
			return 0;
		udelay(1);
	}
	return -ETIMEDOUT;
}

static int cpboot_pmu_cp_init(struct exynos_cpboot *cp)
{
	u32 cfg = 0;
	int ret;

	ret = cpboot_smc_rmw_ctrl(CPBOOT_CTRL_S, BIT(3), BIT(3));
	if (ret)
		return ret;

	ret = regmap_update_bits(cp->pmu, CPBOOT_PMU_SYSTEM_OUT, BIT(9), BIT(9));
	if (ret)
		return ret;

	ret = cpboot_pmu_wait_bits(cp->pmu, CPBOOT_PMU_VGPIO_TX_MON,
				   BIT(29), BIT(29));
	if (ret)
		return ret;

	udelay(0x118);

	ret = cpboot_smc_rmw_ctrl(CPBOOT_CTRL_NS, BIT(5) | BIT(4), BIT(5));
	if (ret)
		return ret;

	ret = regmap_update_bits(cp->pmu, CPBOOT_PMU_CP_OUT,
				 BIT(16) | BIT(22), BIT(22));
	if (ret)
		return ret;

	/* Guarantee a 0->1 edge if CP_CONFIG remained high after a fault. */
	if (!regmap_read(cp->pmu, CPBOOT_PMU_CP_CONFIG, &cfg) &&
	    (cfg & BIT(0))) {
		ret = regmap_update_bits(cp->pmu, CPBOOT_PMU_CP_CONFIG,
					 BIT(0), 0);
		if (ret)
			return ret;
		udelay(10);
	}

	ret = regmap_update_bits(cp->pmu, CPBOOT_PMU_CP_CONFIG, BIT(0), BIT(0));
	if (ret)
		return ret;

	ret = cpboot_pmu_wait_bits(cp->pmu, CPBOOT_PMU_CP_STATUS,
				   BIT(0), BIT(0));
	if (ret)
		return ret;

	ret = cpboot_pmu_wait_bits(cp->pmu, CPBOOT_PMU_CP_IN, BIT(4), BIT(4));
	if (ret)
		return ret;

	return regmap_update_bits(cp->pmu, CPBOOT_PMU_CP_INT_EN, BIT(3), BIT(3));
}

static int cpboot_pmu_cp_reset_assert(struct exynos_cpboot *cp)
{
	int ret;

	if (cp->mbox_base && cpboot_pmu_is_powered(cp)) {
		cpboot_mbox_ring(cp, CPBOOT_INT_AP2CP_WAKEUP);
		msleep(10);
	}

	ret = cpboot_smc_rmw_ctrl(CPBOOT_CTRL_NS, BIT(5) | BIT(4), BIT(5));
	if (ret)
		return ret;

	ret = regmap_update_bits(cp->pmu, CPBOOT_PMU_CP_OUT, BIT(16), 0);
	if (ret)
		return ret;

	ret = regmap_update_bits(cp->pmu, CPBOOT_PMU_CP_CONFIG, BIT(0), 0);
	if (ret)
		return ret;

	return cpboot_pmu_wait_bits(cp->pmu, CPBOOT_PMU_CP_STATUS, BIT(0), 0);
}

static int cpboot_pmu_cp_reset_release(struct exynos_cpboot *cp)
{
	int ret;

	ret = regmap_update_bits(cp->pmu, CPBOOT_PMU_SYSTEM_OUT, BIT(9), BIT(9));
	if (ret)
		return ret;

	ret = cpboot_pmu_wait_bits(cp->pmu, CPBOOT_PMU_VGPIO_TX_MON,
				   BIT(29), BIT(29));
	if (ret)
		return ret;

	udelay(0x118);

	ret = cpboot_smc_rmw_ctrl(CPBOOT_CTRL_NS, BIT(5) | BIT(4), BIT(5));
	if (ret)
		return ret;

	ret = regmap_update_bits(cp->pmu, CPBOOT_PMU_CP_CONFIG, BIT(0), BIT(0));
	if (ret)
		return ret;

	ret = cpboot_pmu_wait_bits(cp->pmu, CPBOOT_PMU_CP_STATUS,
				   BIT(0), BIT(0));
	if (ret)
		return ret;

	ret = cpboot_pmu_wait_bits(cp->pmu, CPBOOT_PMU_CP_IN, BIT(4), BIT(4));
	if (ret)
		return ret;

	return regmap_update_bits(cp->pmu, CPBOOT_PMU_CP_INT_EN, BIT(3), BIT(3));
}

static bool cpboot_pmu_is_powered(struct exynos_cpboot *cp)
{
	u32 val = 0;

	if (!cp->pmu)
		return false;
	if (regmap_read(cp->pmu, CPBOOT_PMU_CP_STATUS, &val))
		return false;
	return !!(val & BIT(0));
}

static bool cpboot_range_in_rmem(const struct cpboot_rmem_dev *rdev,
				 u64 addr, u64 size)
{
	u64 base, rmem_size, off;

	if (!rdev->res_valid || size == 0)
		return false;

	base = (u64)rdev->res.start;
	rmem_size = (u64)resource_size(&rdev->res);
	if (addr < base)
		return false;

	off = addr - base;
	if (off > rmem_size)
		return false;

	return size <= rmem_size - off;
}

static int cpboot_read_toc_entry(struct exynos_cpboot *cp, const char *name,
				 u32 *off_out, u32 *size_out)
{
	struct cpboot_toc_entry toc[CPBOOT_TOC_MAX_ENTRIES];
	void __iomem *io;
	u64 cp_base, entry_addr;
	u32 count, i;
	size_t name_len = strlen(name);

	if (!cp->rmem[CPBOOT_RMEM_CP].res_valid)
		return -ENODEV;

	cp_base = (u64)cp->rmem[CPBOOT_RMEM_CP].res.start;
	if (!cpboot_range_in_rmem(&cp->rmem[CPBOOT_RMEM_CP],
				  cp_base + CPBOOT_TOC_OFF, CPBOOT_TOC_SIZE))
		return -EINVAL;

	io = ioremap_wc(cp->rmem[CPBOOT_RMEM_CP].res.start + CPBOOT_TOC_OFF,
			CPBOOT_TOC_SIZE);
	if (!io)
		return -ENOMEM;

	rmb();
	memcpy_fromio(toc, io, sizeof(toc));
	iounmap(io);

	if (strncmp(toc[0].name, "TOC", 4) != 0) {
		dev_err(cp->dev,
			"SMC auth rejected: missing TOC magic at cp_rmem0+%#x\n",
			CPBOOT_TOC_OFF);
		return -EINVAL;
	}

	count = le32_to_cpu(toc[0].reserved);
	if (count == 0 || count > CPBOOT_TOC_MAX_ENTRIES) {
		dev_err(cp->dev,
			"SMC auth rejected: invalid TOC entry count %u\n",
			count);
		return -EINVAL;
	}

	for (i = 0; i < count; i++) {
		u32 off, sz;

		if (strnlen(toc[i].name, sizeof(toc[i].name)) != name_len)
			continue;
		if (strncmp(toc[i].name, name, sizeof(toc[i].name)) != 0)
			continue;

		off = le32_to_cpu(toc[i].mem_offset) & CPBOOT_TOC_MEM_OFF_MASK;
		sz = le32_to_cpu(toc[i].size);
		if (check_add_overflow(cp_base, (u64)off, &entry_addr) ||
		    !cpboot_range_in_rmem(&cp->rmem[CPBOOT_RMEM_CP],
					  entry_addr, sz)) {
			dev_err(cp->dev,
				"SMC auth rejected: TOC[%s] off=%#x size=%#x outside cp_rmem0\n",
				name, off, sz);
			return -EINVAL;
		}
		*off_out = off;
		*size_out = sz;
		return 0;
	}

	dev_err(cp->dev, "SMC auth rejected: TOC missing %s entry\n", name);
	return -ENOENT;
}

static int cpboot_check_boot_mem_map(struct exynos_cpboot *cp, u32 boot_off)
{
	void __iomem *io;
	__le32 raw_magic;
	u32 magic;
	u64 addr;

	if (check_add_overflow((u64)cp->rmem[CPBOOT_RMEM_CP].res.start,
			       (u64)boot_off + CPBOOT_MEM_MAP_OFF, &addr) ||
	    !cpboot_range_in_rmem(&cp->rmem[CPBOOT_RMEM_CP], addr, sizeof(u32)))
		return -EINVAL;

	io = ioremap_wc((phys_addr_t)addr, sizeof(u32));
	if (!io)
		return -ENOMEM;

	rmb();
	memcpy_fromio(&raw_magic, io, sizeof(raw_magic));
	iounmap(io);

	magic = le32_to_cpu(raw_magic);
	if (magic != CPBOOT_MEM_MAP_MAGIC) {
		dev_err(cp->dev,
			"SMC auth rejected: invalid BOOT MEM magic %#010x at %#llx\n",
			magic, addr);
		return -EINVAL;
	}
	return 0;
}

static int cpboot_validate_smc_args(struct exynos_cpboot *cp, unsigned long mode,
				    unsigned long p2, unsigned long p3)
{
	const struct cpboot_rmem_dev *cp_rdev = &cp->rmem[CPBOOT_RMEM_CP];
	const struct cpboot_rmem_dev *ipc_rdev = &cp->rmem[CPBOOT_RMEM_IPC];
	u64 cp_base;
	u32 toc_off = 0, toc_sz = 0;
	u32 boot_off = 0, boot_sz = 0;
	u32 main_off = 0, main_sz = 0;
	u32 vss_off = 0, vss_sz = 0;
	int ret;

	if (!cp_rdev->res_valid)
		return -ENODEV;

	cp_base = (u64)cp_rdev->res.start;
	if (!cp_base || !IS_ALIGNED(cp_base, SZ_64K)) {
		dev_err(cp->dev,
			"SMC auth rejected: unaligned cp_rmem base %#llx\n",
			cp_base);
		return -EINVAL;
	}

	if (!cpboot_pmu_is_powered(cp)) {
		dev_err(cp->dev,
			"SMC auth rejected: CP power domain off (run cp_power=3 first)\n");
		return -ENODEV;
	}

	switch (mode) {
	case CPBOOT_SEC_MODE_RE_INIT:
		if (p2 != 0 || p3 != 0)
			return -EINVAL;
		return 0;

	case CPBOOT_SEC_MODE_MANUAL:
		if (!p3 || p3 > U32_MAX ||
		    !cpboot_range_in_rmem(cp_rdev, p2, p3)) {
			dev_err(cp->dev,
				"SMC auth manual rejected: addr=%#lx size=%#lx outside cp_rmem0\n",
				p2, p3);
			return -EINVAL;
		}
		ret = cpboot_read_toc_entry(cp, "TOC", &toc_off, &toc_sz);
		if (ret)
			return ret;
		if (p2 != cp_base + toc_off || p3 != toc_sz) {
			dev_err(cp->dev,
				"SMC auth manual rejected: addr=%#lx size=%#lx != TOC(%#llx, %#x)\n",
				p2, p3, cp_base + toc_off, toc_sz);
			return -EINVAL;
		}
		return 0;

	case CPBOOT_SEC_MODE_VSS: {
		u32 img_sz = lower_32_bits((u64)p3);
		u32 rgn_sz = upper_32_bits((u64)p3);

		if (!img_sz || rgn_sz < img_sz ||
		    rgn_sz > CPBOOT_SHMEM_VSS_SIZE ||
		    !cpboot_range_in_rmem(cp_rdev, p2, rgn_sz)) {
			dev_err(cp->dev,
				"SMC auth vss rejected: addr=%#lx img=%#x rgn=%#x outside cp_rmem0 VSS\n",
				p2, img_sz, rgn_sz);
			return -EINVAL;
		}
		ret = cpboot_read_toc_entry(cp, "VSS", &vss_off, &vss_sz);
		if (ret)
			return ret;
		if (p2 != cp_base + vss_off || img_sz != vss_sz) {
			dev_err(cp->dev,
				"SMC auth vss rejected: addr=%#lx img=%#x != TOC[VSS](%#llx, %#x)\n",
				p2, img_sz, cp_base + vss_off, vss_sz);
			return -EINVAL;
		}
		return 0;
	}

	case CPBOOT_SEC_MODE_NORMAL:
		if (!p2 || p2 > U32_MAX || !p3 || p3 > U32_MAX) {
			dev_err(cp->dev,
				"SMC auth normal rejected: invalid sizes bl=%#lx main=%#lx\n",
				p2, p3);
			return -EINVAL;
		}
		ret = cpboot_read_toc_entry(cp, "TOC", &toc_off, &toc_sz);
		if (ret)
			return ret;
		ret = cpboot_read_toc_entry(cp, "BOOT", &boot_off, &boot_sz);
		if (ret)
			return ret;
		ret = cpboot_read_toc_entry(cp, "MAIN", &main_off, &main_sz);
		if (ret)
			return ret;

		if (p2 != boot_sz || p3 != main_sz) {
			dev_err(cp->dev,
				"SMC auth normal rejected: sizes (%#lx, %#lx) != TOC (%#x, %#x)\n",
				p2, p3, boot_sz, main_sz);
			return -EINVAL;
		}
		if ((u64)boot_off + boot_sz > CPBOOT_SHMEM_CP_SIZE ||
		    (u64)main_off + main_sz > CPBOOT_SHMEM_CP_SIZE) {
			dev_err(cp->dev,
				"SMC auth normal rejected: BOOT/MAIN exceed SHMEM_CP (%#x)\n",
				CPBOOT_SHMEM_CP_SIZE);
			return -EINVAL;
		}
		return cpboot_check_boot_mem_map(cp, boot_off);

	case CPBOOT_SEC_MODE_EXT_BAAW:
		if (!ipc_rdev->res_valid)
			return -ENODEV;
		if (!p3 || p3 > U32_MAX || !IS_ALIGNED(p2, SZ_64K) ||
		    !cpboot_range_in_rmem(ipc_rdev, p2, p3)) {
			dev_err(cp->dev,
				"SMC auth ext_baaw rejected: addr=%#lx size=%#lx outside cp_rmem1\n",
				p2, p3);
			return -EINVAL;
		}
		return 0;

	default:
		return -EINVAL;
	}
}

static int cpboot_run_smc_auth(struct exynos_cpboot *cp, unsigned long mode,
			       unsigned long p2, unsigned long p3)
{
	struct arm_smccc_res res;
	unsigned long call_mode = mode;
	int err, tries = 0;

	err = cpboot_validate_smc_args(cp, mode, p2, p3);
	if (err)
		return err;

	if (mode == CPBOOT_SEC_MODE_NORMAL)
		call_mode |= (unsigned long)cp->rmem[CPBOOT_RMEM_CP].res.start;

	arm_smccc_smc(CPBOOT_SMC_CLK_ID, CPBOOT_SSS_CLK_ENABLE, 0, 0,
		      0, 0, 0, 0, &res);

	arm_smccc_smc(CPBOOT_SMC_ID, call_mode, p2, p3, 0, 0, 0, 0, &res);
	err = (int)res.a0;

	while (err == CPBOOT_SEC_NOT_FINISH && tries < CPBOOT_SEC_MAX_POLL) {
		tries++;
		arm_smccc_smc(CPBOOT_SMC_ID, CPBOOT_SEC_MODE_CONTINUE, 0, 0,
			      0, 0, 0, 0, &res);
		err = (int)res.a0;
	}

	arm_smccc_smc(CPBOOT_SMC_CLK_ID, CPBOOT_SSS_CLK_DISABLE, 0, 0,
		      0, 0, 0, 0, &res);

	dev_info(cp->dev,
		 "SMC auth mode=%#lx p2=%#lx p3=%#lx -> err=%d (tries=%d)\n",
		 call_mode, p2, p3, err, tries);
	return err ? -EIO : 0;
}

/* ---------- Mailbox & SHMEM_IPC control helpers ---------- */

static void cpboot_mbox_ring(struct exynos_cpboot *cp, u32 int_num)
{
	wmb();
	writel(BIT(int_num), cp->mbox_base + CPBOOT_MBOX_INTGR0 +
			     CPBOOT_MBOX_TX_OFF);
}

static void cpboot_mbox_init_hw(struct exynos_cpboot *cp)
{
	writel(CPBOOT_MBOX_RX_MASK, cp->mbox_base + CPBOOT_MBOX_INTCR0);
	writel(~CPBOOT_MBOX_RX_UNMASK & CPBOOT_MBOX_RX_MASK,
	       cp->mbox_base + CPBOOT_MBOX_INTMR0);
}

static void cpboot_mbox_mask_all(struct exynos_cpboot *cp)
{
	writel(CPBOOT_MBOX_RX_MASK, cp->mbox_base + CPBOOT_MBOX_INTMR0);
	writel(CPBOOT_MBOX_RX_MASK, cp->mbox_base + CPBOOT_MBOX_INTCR0);
}

static void cpboot_enable_irqs(struct exynos_cpboot *cp)
{
	if (cp->irqs_enabled)
		return;
	cpboot_mbox_init_hw(cp);
	if (cp->mbox_irq > 0)
		enable_irq(cp->mbox_irq);
	if (cp->reset_req_irq > 0 &&
	    atomic_cmpxchg(&cp->reset_req_armed, 0, 1) == 0)
		enable_irq(cp->reset_req_irq);
	if (cp->cp_active_irq > 0)
		enable_irq(cp->cp_active_irq);
	cp->irqs_enabled = true;
}

static void cpboot_disable_irqs(struct exynos_cpboot *cp)
{
	if (!cp->irqs_enabled)
		return;
	cpboot_mbox_mask_all(cp);
	if (cp->mbox_irq > 0)
		disable_irq(cp->mbox_irq);
	if (cp->reset_req_irq > 0 &&
	    atomic_cmpxchg(&cp->reset_req_armed, 1, 0) == 1)
		disable_irq(cp->reset_req_irq);
	if (cp->cp_active_irq > 0)
		disable_irq(cp->cp_active_irq);
	cp->irqs_enabled = false;
}

static void cpboot_zero_io(void __iomem *base, size_t off, size_t len)
{
	size_t i;

	for (i = 0; i < len; i += 4)
		writel(0, base + off + i);
}

static inline u32 cpboot_read_le32(const u8 *p)
{
	return (u32)p[0] | ((u32)p[1] << 8) | ((u32)p[2] << 16) |
	       ((u32)p[3] << 24);
}

static int cpboot_ect_read_name(const u8 *buf, size_t len, size_t *off,
				const char **name_out, u32 *val_out)
{
	u32 name_len;
	size_t aligned, total;

	if (len - *off < 8U)
		return -EINVAL;

	name_len = cpboot_read_le32(buf + *off);
	if (name_len > len - *off - 8U)
		return -EINVAL;

	aligned = ((size_t)name_len + 4U) & ~3UL;
	if (aligned > len - *off - 8U)
		return -EINVAL;

	total = 8U + aligned;
	if (buf[*off + 4U + name_len] != '\0')
		return -EINVAL;

	*name_out = (const char *)(buf + *off + 4U);
	*val_out = cpboot_read_le32(buf + *off + 4U + aligned);
	*off += total;
	return 0;
}

static int cpboot_ect_extract_domain(const u8 *dvfs, size_t dvfs_len,
				     u32 parser_ver, u32 dom_off,
				     const char *shm_name,
				     struct cpboot_clk_table_entry *entry)
{
	size_t pos;
	u32 mode = 1;
	u32 num_clk, num_lvl, i;

	if (dom_off >= dvfs_len || dvfs_len - dom_off < 16U)
		return -EINVAL;

	pos = (size_t)dom_off + 8U;
	if (parser_ver > 1U) {
		if (dvfs_len - pos < 8U)
			return -EINVAL;
		pos += 8U;
		if (parser_ver != 2U) {
			if (dvfs_len - pos < 4U)
				return -EINVAL;
			mode = cpboot_read_le32(dvfs + pos);
			pos += 4U;
		}
	}

	if (dvfs_len - pos < 8U)
		return -EINVAL;
	num_clk = cpboot_read_le32(dvfs + pos);
	num_lvl = cpboot_read_le32(dvfs + pos + 4U);
	pos += 8U;

	if (mode == 1U) {
		for (i = 0; i < num_clk; i++) {
			u32 clen;
			size_t caligned;

			if (dvfs_len - pos < 4U)
				return -EINVAL;
			clen = cpboot_read_le32(dvfs + pos);
			if (clen > dvfs_len - pos - 4U)
				return -EINVAL;
			caligned = ((size_t)clen + 4U) & ~3UL;
			if (caligned > dvfs_len - pos - 4U)
				return -EINVAL;
			pos += 4U + caligned;
		}
	} else if (mode == 2U) {
		if (num_clk > (dvfs_len - pos) / 4U)
			return -EINVAL;
		pos += (size_t)num_clk * 4U;
	} else {
		return -EINVAL;
	}

	if (!num_lvl || num_lvl > (dvfs_len - pos) / 8U)
		return -EINVAL;

	memcpy(entry->shm_name, shm_name, 4);
	if (num_lvl <= CPBOOT_CLK_MAX_LEVELS) {
		bool desc = cpboot_read_le32(dvfs + pos) >
			    cpboot_read_le32(dvfs + pos + (size_t)(num_lvl - 1U) * 8U);

		entry->count = num_lvl;
		for (i = 0; i < num_lvl; i++) {
			u32 src = desc ? (num_lvl - 1U - i) : i;

			entry->freqs_khz[i] =
				cpboot_read_le32(dvfs + pos + (size_t)src * 8U);
		}
	} else {
		bool desc = cpboot_read_le32(dvfs + pos) >
			    cpboot_read_le32(dvfs + pos + (size_t)(num_lvl - 1U) * 8U);

		entry->count = CPBOOT_CLK_MAX_LEVELS;
		for (i = 0; i < CPBOOT_CLK_MAX_LEVELS; i++) {
			u32 idx = (u32)(((u64)i * (num_lvl - 1U)) /
					(CPBOOT_CLK_MAX_LEVELS - 1U));
			u32 src = desc ? (num_lvl - 1U - idx) : idx;

			entry->freqs_khz[i] =
				cpboot_read_le32(dvfs + pos + (size_t)src * 8U);
		}
	}
	return 0;
}

static int cpboot_parse_ect_dvfs(const u8 *buf, size_t len,
				 struct cpboot_clk_tables *out)
{
	static const struct {
		const char *ect_name;
		const char shm_name[4];
	} want[CPBOOT_CLK_MAX_TABLES] = {
		{ "MIF",    { 'M', 'I', 'F', '\0' } },
		{ "CP_CPU", { 'C', 'P', '\0', '\0' } },
		{ "CP",     { 'M', 'D', 'M', '\0' } },
	};
	bool found[CPBOOT_CLK_MAX_TABLES] = {};
	struct cpboot_clk_tables parsed = {};
	u32 total_size, num_hdr, num_dom, parser_ver;
	u32 dvfs_off = 0;
	bool dvfs_found = false;
	const u8 *dvfs;
	size_t off, dvfs_len;
	u32 i;

	if (!buf || !out || len < 16U)
		return -EINVAL;

	if (cpboot_read_le32(buf) != CPBOOT_ECT_MAGIC)
		return -EINVAL;

	total_size = cpboot_read_le32(buf + 8U);
	num_hdr = cpboot_read_le32(buf + 12U);
	if (total_size < 16U || total_size > len || !num_hdr)
		return -EINVAL;

	off = 16U;
	for (i = 0; i < num_hdr; i++) {
		const char *name;
		u32 blk_off;

		if (cpboot_ect_read_name(buf, total_size, &off, &name,
					 &blk_off))
			return -EINVAL;
		if (!strcmp(name, "DVFS")) {
			dvfs_off = blk_off;
			dvfs_found = true;
			break;
		}
	}
	if (!dvfs_found || dvfs_off >= total_size ||
	    total_size - dvfs_off < 12U)
		return -ENOENT;

	dvfs = buf + dvfs_off;
	dvfs_len = total_size - dvfs_off;
	parser_ver = cpboot_read_le32(dvfs);
	num_dom = cpboot_read_le32(dvfs + 8U);
	if (!num_dom)
		return -ENOENT;

	off = 12U;
	for (i = 0; i < num_dom; i++) {
		const char *dname;
		u32 dom_off, t;

		if (cpboot_ect_read_name(dvfs, dvfs_len, &off, &dname,
					 &dom_off))
			return -EINVAL;
		for (t = 0; t < CPBOOT_CLK_MAX_TABLES; t++) {
			if (!found[t] && !strcmp(dname, want[t].ect_name)) {
				int ret = cpboot_ect_extract_domain(
					dvfs, dvfs_len, parser_ver, dom_off,
					want[t].shm_name, &parsed.tables[t]);
				if (ret)
					return ret;
				found[t] = true;
			}
		}
	}

	for (i = 0; i < CPBOOT_CLK_MAX_TABLES; i++) {
		if (!found[i])
			return -ENOENT;
	}
	parsed.num_tables = CPBOOT_CLK_MAX_TABLES;
	*out = parsed;
	return 0;
}

static int cpboot_load_ect_tables(struct exynos_cpboot *cp)
{
	size_t size;
	void __iomem *io;
	u8 *buf;
	int ret;

	if (!cp->ect_res_valid)
		return -ENODEV;

	size = min_t(size_t, resource_size(&cp->ect_res), CPBOOT_ECT_MAX_SIZE);
	if (size < 16U)
		return -EINVAL;

	buf = kvmalloc(size, GFP_KERNEL);
	if (!buf)
		return -ENOMEM;

	io = ioremap_wc(cp->ect_res.start, size);
	if (!io) {
		kvfree(buf);
		return -ENOMEM;
	}
	memcpy_fromio(buf, io, size);
	iounmap(io);

	ret = cpboot_parse_ect_dvfs(buf, size, &cp->clk_tables);
	kvfree(buf);
	if (ret) {
		dev_warn(cp->dev, "ECT DVFS parse failed (%d)\n", ret);
		return ret;
	}

	dev_info(cp->dev,
		 "ECT CT0 loaded: MIF=%u (%u..%u kHz) CP=%u (%u..%u kHz) MDM=%u (%u..%u kHz)\n",
		 cp->clk_tables.tables[0].count,
		 cp->clk_tables.tables[0].freqs_khz[0],
		 cp->clk_tables.tables[0].freqs_khz[cp->clk_tables.tables[0].count - 1],
		 cp->clk_tables.tables[1].count,
		 cp->clk_tables.tables[1].freqs_khz[0],
		 cp->clk_tables.tables[1].freqs_khz[cp->clk_tables.tables[1].count - 1],
		 cp->clk_tables.tables[2].count,
		 cp->clk_tables.tables[2].freqs_khz[0],
		 cp->clk_tables.tables[2].freqs_khz[cp->clk_tables.tables[2].count - 1]);
	return 0;
}

static int cpboot_ipc_write_clk_table(void __iomem *base,
				      const struct cpboot_clk_tables *ct)
{
	u32 data_off, t, j, n;

	cpboot_zero_io(base, CPBOOT_CLK_TABLE_BASE, CPBOOT_CLK_TABLE_SIZE);
	writel(CPBOOT_CLK_TABLE_MAGIC, base + CPBOOT_CLK_TABLE_BASE);

	if (!ct || !ct->num_tables) {
		writel(0, base + CPBOOT_CLK_TABLE_BASE + 4U);
		wmb();
		return -ENOENT;
	}

	n = min_t(u32, ct->num_tables, CPBOOT_CLK_MAX_TABLES);
	data_off = CPBOOT_CLK_TABLE_BASE + 8U + n * 8U;
	for (t = 0; t < n; t++) {
		u32 cnt = min_t(u32, ct->tables[t].count, CPBOOT_CLK_MAX_LEVELS);
		u32 name_le = cpboot_read_le32((const u8 *)ct->tables[t].shm_name);

		if (data_off + cnt * 4U > CPBOOT_SBD_HDR_OFF)
			return -ENOSPC;

		writel(name_le, base + CPBOOT_CLK_TABLE_BASE + 8U + t * 8U);
		writel(cnt, base + CPBOOT_CLK_TABLE_BASE + 8U + t * 8U + 4U);
		for (j = 0; j < cnt; j++) {
			writel(ct->tables[t].freqs_khz[j], base + data_off);
			data_off += 4U;
		}
	}
	writel(n, base + CPBOOT_CLK_TABLE_BASE + 4U);
	wmb();
	return 0;
}

static void cpboot_ipc_write_ap_caps(void __iomem *base, u32 cap0, u32 cap1)
{
	writel(cap0, base + CPBOOT_CAP_AP0_OFF);
	writel(cap1, base + CPBOOT_CAP_AP1_OFF);
	wmb();
}

static int cpboot_ipc_check_cp_caps(struct exynos_cpboot *cp,
				    void __iomem *base)
{
	u32 cp0, cp1;

	rmb();
	cp0 = readl(base + CPBOOT_CAP_CP0_OFF);
	cp1 = readl(base + CPBOOT_CAP_CP1_OFF);
	cp->cp_cap[0] = cp0;
	cp->cp_cap[1] = cp1;

	dev_info(cp->dev, "AP capabilities: [%#x, %#x]\n",
		 cp->ap_cap[0], cp->ap_cap[1]);
	if (!cp->ap_cap[0] && !cp->ap_cap[1])
		dev_err(cp->dev, "AP capability words are both 0; CP handshake will stall\n");

	if ((cp->ap_cap[0] & cp0) != cp->ap_cap[0] ||
	    (cp->ap_cap[1] & cp1) != cp->ap_cap[1]) {
		cp->cap_valid = false;
		dev_err(cp->dev,
			"CP capability mismatch: ap=[%#x,%#x] cp=[%#x,%#x]\n",
			cp->ap_cap[0], cp->ap_cap[1], cp0, cp1);
		return -EPROTO;
	}

	cp->cap_valid = true;
	dev_info(cp->dev, "CP capabilities: [%#x, %#x]\n", cp0, cp1);
	return 0;
}

static void cpboot_ipc_init_legacy(void __iomem *base)
{
	cpboot_zero_io(base, CPBOOT_LEGACY_RING_OFF, CPBOOT_LEGACY_RING_SIZE);
	writel(CPBOOT_MEM_IPC_MAGIC, base + CPBOOT_IPC_MAGIC_OFF);
	writel(1, base + CPBOOT_IPC_ACCESS_OFF);
	wmb();
}

static void cpboot_zero_pktproc_hdr(struct exynos_cpboot *cp)
{
	struct cpboot_rmem_dev *ipc_rmem = &cp->rmem[CPBOOT_RMEM_IPC];
	void __iomem *io;

	if (!ipc_rmem->res_valid ||
	    resource_size(&ipc_rmem->res) <
	    CPBOOT_SHMEM_PKTPROC_OFF + CPBOOT_PKTPROC_HDR_ZERO_SZ)
		return;

	io = ioremap_wc(ipc_rmem->res.start + CPBOOT_SHMEM_PKTPROC_OFF,
			CPBOOT_PKTPROC_HDR_ZERO_SZ);
	if (!io)
		return;
	cpboot_zero_io(io, 0, CPBOOT_PKTPROC_HDR_ZERO_SZ);
	wmb();
	iounmap(io);
}

static void cpboot_ipc_set_kerneltime(void __iomem *base)
{
	struct timespec64 ts;

	ktime_get_real_ts64(&ts);
	writel(lower_32_bits((u64)ts.tv_sec),
	       base + CPBOOT_MBOX_AP2CP_KTIME_SEC);
	writel((u32)(ts.tv_nsec / 1000L),
	       base + CPBOOT_MBOX_AP2CP_KTIME_USEC);
	wmb();
}

static void cpboot_ipc_init_cmsg(void __iomem *base, unsigned int ds_det,
				 unsigned int sys_rev,
				 unsigned int ext_backtrace,
				 const struct cpboot_clk_tables *ct)
{
	u32 ap_status = 0;

	cpboot_zero_io(base, 0, CPBOOT_CLK_TABLE_BASE);
	cpboot_zero_io(base, CPBOOT_SRINFO_OFF, CPBOOT_SRINFO_SIZE);
	writel(CPBOOT_MEM_BOOT_MAGIC, base + CPBOOT_IPC_MAGIC_OFF);
	writel(1, base + CPBOOT_IPC_ACCESS_OFF);

	writel(CPBOOT_CMSG_BASE, base + CPBOOT_OFF_CMSG_PTR);
	writel(CPBOOT_SRINFO_OFF, base + CPBOOT_OFF_SRINFO_PTR);
	writel(CPBOOT_CLK_TABLE_BASE, base + CPBOOT_OFF_CLK_PTR);
	writel(CPBOOT_SBD_HDR_OFF, base + CPBOOT_OFF_DESC_PTR);
	writel(CPBOOT_CAP_BASE, base + CPBOOT_OFF_CAP_PTR);

	cpboot_ipc_write_clk_table(base, ct);
	cpboot_ipc_set_kerneltime(base);

	ap_status = ((ds_det & CPBOOT_SBI_DS_DET_MASK) <<
		     CPBOOT_SBI_DS_DET_SHIFT) |
		    ((sys_rev & CPBOOT_SBI_SYS_REV_MASK) <<
		     CPBOOT_SBI_SYS_REV_SHIFT) |
		    ((ext_backtrace & CPBOOT_SBI_EXT_BACKTRACE_MASK) <<
		     CPBOOT_SBI_EXT_BACKTRACE_SHIFT);
	writel(ap_status, base + CPBOOT_MBOX_AP2CP_STATUS);
	wmb();
}

static void cpboot_ipc_rmw_status(void __iomem *base, u32 shift, u32 mask,
				  u32 val)
{
	u32 cur;

	rmb();
	cur = readl(base + CPBOOT_MBOX_AP2CP_STATUS);
	cur = (cur & ~(mask << shift)) | ((val & mask) << shift);
	writel(cur, base + CPBOOT_MBOX_AP2CP_STATUS);
	wmb();
}

static void cpboot_ipc_send_cmd(struct exynos_cpboot *cp, void __iomem *base,
				u16 cmd)
{
	writel(CPBOOT_CMD2INT(cmd), base + CPBOOT_MBOX_AP2CP_MSG);
	cpboot_mbox_ring(cp, CPBOOT_INT_AP2CP_MSG);
}

/* ---------- SBD shared-memory ring setup & I/O ---------- */

static inline u32 cpboot_sbd_rp_off(unsigned int array_idx, unsigned int ch_idx)
{
	return CPBOOT_SBD_RPWP_OFF +
	       (array_idx * CPBOOT_SBD_NUM_CH + ch_idx) * 2U;
}

static void cpboot_sbd_flush_rx(struct cpboot_sbd_ch *ch)
{
	struct cpboot_sbd_pkt *pkt, *tmp;
	unsigned long flags;

	spin_lock_irqsave(&ch->q_lock, flags);
	list_for_each_entry_safe(pkt, tmp, &ch->rx_list, node) {
		list_del(&pkt->node);
		kfree(pkt);
	}
	ch->rx_qlen = 0;
	spin_unlock_irqrestore(&ch->q_lock, flags);
}

static void cpboot_sbd_init_dir(void __iomem *base, u16 id, u16 ch_id,
				u16 dir, u16 slots, u16 buf_size,
				u32 ch_off, u32 attr_off, u32 buf_off,
				u32 data_off)
{
	unsigned int j;

	writel(attr_off, base + ch_off + 0x00);
	writel(buf_off, base + ch_off + 0x04);

	cpboot_zero_io(base, attr_off, 20);
	writew(ch_id, base + attr_off + 0x00);
	writew(0, base + attr_off + 0x02);
	writew(dir, base + attr_off + 0x04);
	writew(1, base + attr_off + 0x06);
	writel(CPBOOT_MASK_INT_VALID | CPBOOT_MASK_SEND_DATA,
	       base + attr_off + 0x08);
	writew(slots, base + attr_off + 0x0c);
	writew(id, base + attr_off + 0x0e);
	writew(buf_size, base + attr_off + 0x10);
	writew(0, base + attr_off + 0x12);

	for (j = 0; j < slots; j++) {
		writel(data_off + j * buf_size, base + buf_off + j * 4U);
		writel(0, base + buf_off + slots * 4U + j * 4U);
	}
}

static int cpboot_sbd_compute_layout(struct cpboot_sbd *sbd)
{
	u32 desc_cursor = CPBOOT_SBD_RPWP_OFF + CPBOOT_SBD_NUM_CH * 8U;
	u32 data_cursor = CPBOOT_SBD_DATA_OFF;
	unsigned int i;

	for (i = 0; i < CPBOOT_SBD_NUM_CH; i++) {
		struct cpboot_sbd_ch *ch = &sbd->ch[i];
		const struct cpboot_sbd_ch_cfg *cfg = &cpboot_sbd_cfgs[i];
		u32 ch_base = CPBOOT_SBD_HDR_OFF + 0x0cU + i * 16U;
		u32 desc_base = CPBOOT_SBD_HDR_OFF + 0x0cU +
				CPBOOT_SBD_MAX_LINK_IDS * 16U + i * 40U;

		ch->sbd = sbd;
		ch->cfg = cfg;
		ch->idx = i;
		ch->ul_ch_off = ch_base;
		ch->dl_ch_off = ch_base + 8U;
		ch->ul_attr_off = desc_base;
		ch->dl_attr_off = desc_base + 20U;

		ch->ul_buf_off = desc_cursor;
		desc_cursor += cfg->ul_slots * 8U;
		ch->dl_buf_off = desc_cursor;
		desc_cursor += cfg->dl_slots * 8U;

		ch->ul_data_off = data_cursor;
		data_cursor += (u32)cfg->ul_slots * cfg->ul_buf_size;
		ch->dl_data_off = data_cursor;
		data_cursor += (u32)cfg->dl_slots * cfg->dl_buf_size;
	}

	if (desc_cursor > CPBOOT_SRINFO_OFF || data_cursor > sbd->size)
		return -ENOSPC;
	return 0;
}

static void cpboot_sbd_write_tables(struct cpboot_sbd *sbd)
{
	unsigned int i;

	cpboot_zero_io(sbd->base, CPBOOT_SBD_HDR_OFF,
		       CPBOOT_SRINFO_OFF - CPBOOT_SBD_HDR_OFF);

	writel(1, sbd->base + CPBOOT_SBD_HDR_OFF + 0x00);
	writel(CPBOOT_SBD_NUM_CH, sbd->base + CPBOOT_SBD_HDR_OFF + 0x04);
	writel(CPBOOT_SBD_RPWP_OFF, sbd->base + CPBOOT_SBD_HDR_OFF + 0x08);

	for (i = 0; i < CPBOOT_SBD_NUM_CH; i++) {
		struct cpboot_sbd_ch *ch = &sbd->ch[i];
		const struct cpboot_sbd_ch_cfg *cfg = ch->cfg;

		cpboot_sbd_init_dir(sbd->base, i, cfg->ch_id, 0,
				    cfg->ul_slots, cfg->ul_buf_size,
				    ch->ul_ch_off, ch->ul_attr_off,
				    ch->ul_buf_off, ch->ul_data_off);
		cpboot_sbd_init_dir(sbd->base, i, cfg->ch_id, 1,
				    cfg->dl_slots, cfg->dl_buf_size,
				    ch->dl_ch_off, ch->dl_attr_off,
				    ch->dl_buf_off, ch->dl_data_off);

		cpboot_zero_io(sbd->base, ch->ul_data_off,
			       (size_t)cfg->ul_slots * cfg->ul_buf_size);
		ch->dl_tail_shadow = 0;
		ch->ul_head_shadow = 0;
		ch->rx_frames = 0;
		ch->tx_frames = 0;
		ch->rx_drops = 0;
	}
	wmb();
}

static struct cpboot_rmnet_dev *cpboot_find_rmnet(struct cpboot_sbd *sbd,
						  u16 ch_id)
{
	unsigned int i;

	for (i = 0; i < CPBOOT_SBD_NUM_NETDEVS; i++) {
		if (sbd->rmnet[i].ch_id == ch_id)
			return &sbd->rmnet[i];
	}
	return NULL;
}

static void cpboot_pktproc_write_desc(struct cpboot_sbd *sbd, u32 idx)
{
	u32 desc_off = CPBOOT_PKTPROC_DESC_OFF +
		       idx * CPBOOT_PKTPROC_DESC_STRIDE;
	u64 paddr = sbd->pp_buff_pbase + (u64)idx * CPBOOT_PKTPROC_MAX_PKT;
	u32 ctrl = 0;

	if (idx == 0U)
		ctrl |= CPBOOT_PKTPROC_CTRL_HEAD;
	if (idx == CPBOOT_PKTPROC_NUM_DESC - 1U)
		ctrl |= CPBOOT_PKTPROC_CTRL_RINGEND;

	writel(lower_32_bits(paddr), sbd->pp_base + desc_off + 0x00U);
	writel((upper_32_bits(paddr) & 0xfU) | (ctrl << 8),
	       sbd->pp_base + desc_off + 0x04U);
	writel(0, sbd->pp_base + desc_off + 0x08U);
	writel(0, sbd->pp_base + desc_off + 0x0cU);
}

static void cpboot_pktproc_init_dl(struct exynos_cpboot *cp)
{
	struct cpboot_sbd *sbd = &cp->sbd;
	u32 i;

	if (!sbd->pp_base)
		return;

	cpboot_zero_io(sbd->pp_base, 0,
		       CPBOOT_PKTPROC_DESC_OFF +
		       CPBOOT_PKTPROC_NUM_DESC * CPBOOT_PKTPROC_DESC_STRIDE);

	for (i = 0; i < CPBOOT_PKTPROC_NUM_DESC; i++)
		cpboot_pktproc_write_desc(sbd, i);

	writel(CPBOOT_PKTPROC_CP_BASE + CPBOOT_PKTPROC_DESC_OFF,
	       sbd->pp_base + CPBOOT_PKTPROC_INFO_DESC_PBASE);
	writel(CPBOOT_PKTPROC_NUM_DESC,
	       sbd->pp_base + CPBOOT_PKTPROC_INFO_NUM_DESC);
	writel(CPBOOT_PKTPROC_CP_BASE + CPBOOT_PKTPROC_BUFF_OFF,
	       sbd->pp_base + CPBOOT_PKTPROC_INFO_BUFF_PBASE);
	writel(CPBOOT_PKTPROC_NUM_DESC - 1U,
	       sbd->pp_base + CPBOOT_PKTPROC_INFO_FORE_PTR);
	writel(0, sbd->pp_base + CPBOOT_PKTPROC_INFO_REAR_PTR);
	wmb();
	writel(CPBOOT_PKTPROC_HDR_WORD, sbd->pp_base + 0x00U);
	wmb();

	sbd->pp_done_ptr = 0;
	sbd->pp_fore_shadow = CPBOOT_PKTPROC_NUM_DESC - 1U;
	sbd->pp_rx_frames = 0;
	sbd->pp_rx_drops = 0;
	WRITE_ONCE(sbd->pp_active, true);
}

static void cpboot_rmnet_deliver(struct cpboot_sbd *sbd, u16 dst_ch,
				 void __iomem *src, u16 pkt_len,
				 u64 *rx_frames, u64 *rx_drops)
{
	struct cpboot_rmnet_dev *rnet = cpboot_find_rmnet(sbd, dst_ch);
	struct net_device *ndev = rnet ? READ_ONCE(rnet->netdev) : NULL;
	struct sk_buff *skb;
	__be16 proto;
	u8 ver;

	if (!ndev || ndev->reg_state != NETREG_REGISTERED ||
	    !netif_running(ndev)) {
		(*rx_drops)++;
		return;
	}

	skb = netdev_alloc_skb_ip_align(ndev, pkt_len);
	if (!skb) {
		ndev->stats.rx_dropped++;
		(*rx_drops)++;
		return;
	}

	rmb();
	memcpy_fromio(skb_put(skb, pkt_len), src, pkt_len);

	ver = skb->data[0] >> 4;
	if (ver == 4) {
		proto = htons(ETH_P_IP);
	} else if (ver == 6) {
		proto = htons(ETH_P_IPV6);
	} else {
		dev_kfree_skb_any(skb);
		ndev->stats.rx_dropped++;
		(*rx_drops)++;
		return;
	}

	skb->protocol = proto;
	skb->dev = ndev;
	skb_reset_mac_header(skb);
	netif_rx(skb);

	ndev->stats.rx_packets++;
	ndev->stats.rx_bytes += pkt_len;
	(*rx_frames)++;
}

static void cpboot_sbd_rx_multipdp(struct cpboot_sbd_ch *ch, u16 cur,
				   u32 raw_len)
{
	struct cpboot_sbd *sbd = ch->sbd;
	const struct cpboot_sbd_ch_cfg *cfg = ch->cfg;
	u16 pkt_len = raw_len & 0xffffU;
	u16 dst_ch = (raw_len >> 16) & 0xffffU;

	cpboot_rmnet_deliver(sbd, dst_ch,
			     sbd->base + ch->dl_data_off +
			     cur * cfg->dl_buf_size,
			     pkt_len, &ch->rx_frames, &ch->rx_drops);
}

static void cpboot_pktproc_rx_drain(struct cpboot_sbd *sbd)
{
	u32 done, rear, drained = 0;

	if (!READ_ONCE(sbd->pp_active) || !sbd->pp_base)
		return;

	if (readl(sbd->pp_base + 0x00U) != CPBOOT_PKTPROC_HDR_WORD)
		return;

	rear = readl(sbd->pp_base + CPBOOT_PKTPROC_INFO_REAR_PTR);
	if (rear >= CPBOOT_PKTPROC_NUM_DESC) {
		dev_warn_ratelimited(sbd->cp->dev,
				     "PKTPROC DL invalid rear=%u\n", rear);
		return;
	}

	done = sbd->pp_done_ptr;
	while (done != rear && drained < CPBOOT_PKTPROC_NUM_DESC) {
		u32 desc_off = CPBOOT_PKTPROC_DESC_OFF +
			       done * CPBOOT_PKTPROC_DESC_STRIDE;
		u32 lo, hi, w2, w3;
		u64 paddr, off;
		u16 pkt_len, ch_id;

		rmb();
		lo = readl(sbd->pp_base + desc_off + 0x00U);
		hi = readl(sbd->pp_base + desc_off + 0x04U);
		w2 = readl(sbd->pp_base + desc_off + 0x08U);
		w3 = readl(sbd->pp_base + desc_off + 0x0cU);
		paddr = ((u64)(hi & 0xfU) << 32) | lo;
		pkt_len = w2 & 0xffffU;
		ch_id = (w3 >> 16) & 0xffU;

		if (pkt_len > 0 && pkt_len <= CPBOOT_PKTPROC_MAX_PKT &&
		    paddr >= sbd->pp_buff_pbase &&
		    (paddr - sbd->pp_buff_pbase) <=
		    CPBOOT_PKTPROC_BUFF_SIZE - pkt_len) {
			off = paddr - sbd->pp_buff_pbase;
			cpboot_rmnet_deliver(sbd, ch_id,
					     sbd->pp_base +
					     CPBOOT_PKTPROC_BUFF_OFF + off,
					     pkt_len, &sbd->pp_rx_frames,
					     &sbd->pp_rx_drops);
		} else {
			sbd->pp_rx_drops++;
		}

		cpboot_pktproc_write_desc(sbd, done);
		done = (done + 1U) % CPBOOT_PKTPROC_NUM_DESC;
		drained++;
	}

	if (drained > 0) {
		sbd->pp_done_ptr = done;
		sbd->pp_fore_shadow = (sbd->pp_fore_shadow + drained) %
				      CPBOOT_PKTPROC_NUM_DESC;
		wmb();
		writel(sbd->pp_fore_shadow,
		       sbd->pp_base + CPBOOT_PKTPROC_INFO_FORE_PTR);
		wmb();
	}
}

static void cpboot_sbd_rx_char(struct cpboot_sbd_ch *ch, u16 cur, u16 pkt_len)
{
	struct cpboot_sbd *sbd = ch->sbd;
	const struct cpboot_sbd_ch_cfg *cfg = ch->cfg;
	struct cpboot_sbd_pkt *pkt;
	unsigned long flags;
	bool dropped = false;

	pkt = kmalloc(sizeof(*pkt) + pkt_len, GFP_KERNEL);
	if (!pkt) {
		ch->rx_drops++;
		return;
	}

	pkt->len = pkt_len;
	rmb();
	memcpy_fromio(pkt->data,
		      sbd->base + ch->dl_data_off + cur * cfg->dl_buf_size,
		      pkt_len);

	spin_lock_irqsave(&ch->q_lock, flags);
	if (ch->rx_qlen >= CPBOOT_SBD_RX_QUEUE_MAX) {
		dropped = true;
		ch->rx_drops++;
	} else {
		list_add_tail(&pkt->node, &ch->rx_list);
		ch->rx_qlen++;
		ch->rx_frames++;
	}
	spin_unlock_irqrestore(&ch->q_lock, flags);

	if (dropped)
		kfree(pkt);
}

static void cpboot_sbd_rx_work(struct work_struct *work)
{
	struct cpboot_sbd *sbd = container_of(work, struct cpboot_sbd, rx_work);
	unsigned int i;

	mutex_lock(&sbd->rx_lock);
	if (!READ_ONCE(sbd->enabled) || !sbd->base) {
		mutex_unlock(&sbd->rx_lock);
		return;
	}

	rmb();
	if (readl(sbd->base + CPBOOT_IPC_MAGIC_OFF) != CPBOOT_MEM_IPC_MAGIC ||
	    readl(sbd->base + CPBOOT_SBD_HDR_OFF) != 1) {
		mutex_unlock(&sbd->rx_lock);
		return;
	}

	for (i = 0; i < CPBOOT_SBD_NUM_CH; i++) {
		struct cpboot_sbd_ch *ch = &sbd->ch[i];
		const struct cpboot_sbd_ch_cfg *cfg = ch->cfg;
		u16 cur = ch->dl_tail_shadow;
		u16 dl_head = readw(sbd->base + cpboot_sbd_rp_off(3, i));
		u16 ul_tail = readw(sbd->base + cpboot_sbd_rp_off(0, i));
		u16 ul_head = readw(sbd->base + cpboot_sbd_rp_off(1, i));
		unsigned int drained = 0;

		if (dl_head >= cfg->dl_slots) {
			dev_warn_ratelimited(sbd->cp->dev,
					     "SBD ch=%u invalid dl_head=%u\n",
					     cfg->ch_id, dl_head);
			continue;
		}

		while (cur != dl_head && drained < cfg->dl_slots) {
			u32 len_off = ch->dl_buf_off + cfg->dl_slots * 4U +
				      cur * 4U;
			u32 raw_len = readl(sbd->base + len_off);
			u16 pkt_len = raw_len & 0xffffU;

			if (pkt_len > 0 && pkt_len <= cfg->dl_buf_size) {
				if (cfg->ch_id == CPBOOT_SBD_QOS_HIPRIO ||
				    cfg->ch_id == CPBOOT_SBD_QOS_NORMAL)
					cpboot_sbd_rx_multipdp(ch, cur, raw_len);
				else
					cpboot_sbd_rx_char(ch, cur, pkt_len);
			} else {
				ch->rx_drops++;
			}

			cur = (cur + 1) % cfg->dl_slots;
			drained++;
		}

		if (cur != ch->dl_tail_shadow) {
			ch->dl_tail_shadow = cur;
			wmb();
			writew(cur, sbd->base + cpboot_sbd_rp_off(2, i));
			wmb();
			if (cfg->ch_id != CPBOOT_SBD_QOS_HIPRIO &&
			    cfg->ch_id != CPBOOT_SBD_QOS_NORMAL)
				wake_up_interruptible_all(&ch->rx_wq);
		}

		if (((ul_head + 1) % cfg->ul_slots) != ul_tail)
			wake_up_interruptible_all(&ch->ul_wq);
	}

	cpboot_pktproc_rx_drain(sbd);

	mutex_unlock(&sbd->rx_lock);
}

static int cpboot_sbd_tx_slot(struct cpboot_sbd_ch *ch, const void *buf,
			      size_t len, u16 meta_ch)
{
	struct cpboot_sbd *sbd = ch->sbd;
	const struct cpboot_sbd_ch_cfg *cfg = ch->cfg;
	unsigned long flags;
	u16 head, tail, next;

	if (!len || len > cfg->ul_buf_size)
		return -EMSGSIZE;

	spin_lock_irqsave(&sbd->tx_lock, flags);
	if (!READ_ONCE(sbd->enabled) || !sbd->base) {
		spin_unlock_irqrestore(&sbd->tx_lock, flags);
		return -ENODEV;
	}

	rmb();
	tail = readw(sbd->base + cpboot_sbd_rp_off(0, ch->idx));
	head = readw(sbd->base + cpboot_sbd_rp_off(1, ch->idx));
	if (tail >= cfg->ul_slots || head >= cfg->ul_slots) {
		spin_unlock_irqrestore(&sbd->tx_lock, flags);
		return -EIO;
	}

	next = (head + 1) % cfg->ul_slots;
	if (next == tail) {
		spin_unlock_irqrestore(&sbd->tx_lock, flags);
		return -EAGAIN;
	}

	memcpy_toio(sbd->base + ch->ul_data_off + head * cfg->ul_buf_size,
		    buf, len);
	writel((u32)len | ((u32)meta_ch << 16),
	       sbd->base + ch->ul_buf_off + cfg->ul_slots * 4U + head * 4U);
	wmb();
	writew(next, sbd->base + cpboot_sbd_rp_off(1, ch->idx));
	ch->ul_head_shadow = next;
	ch->tx_frames++;
	spin_unlock_irqrestore(&sbd->tx_lock, flags);

	cpboot_ipc_rmw_status(sbd->base, CPBOOT_SBI_AP_WAKEUP_SHIFT,
			      CPBOOT_SBI_AP_WAKEUP_MASK, 1);
	writel(CPBOOT_MASK_INT_VALID | CPBOOT_MASK_SEND_DATA,
	       sbd->base + CPBOOT_MBOX_AP2CP_MSG);
	cpboot_mbox_ring(sbd->cp, CPBOOT_INT_AP2CP_WAKEUP);
	cpboot_mbox_ring(sbd->cp, CPBOOT_INT_AP2CP_MSG);
	return 0;
}

/* ---------- SBD char devices & rmnet netdevs ---------- */

static int cpboot_sbd_open(struct inode *inode, struct file *filp)
{
	struct cpboot_sbd_ch *ch = container_of(filp->private_data,
						struct cpboot_sbd_ch, misc);
	struct cpboot_sbd *sbd = ch->sbd;

	if (!capable(CAP_SYS_ADMIN))
		return -EPERM;

	mutex_lock(&sbd->enable_lock);
	if (!READ_ONCE(sbd->enabled)) {
		mutex_unlock(&sbd->enable_lock);
		return -ENODEV;
	}
	sbd->open_cnt++;
	mutex_unlock(&sbd->enable_lock);

	filp->private_data = ch;
	return 0;
}

static int cpboot_sbd_release(struct inode *inode, struct file *filp)
{
	struct cpboot_sbd_ch *ch = filp->private_data;
	struct cpboot_sbd *sbd = ch->sbd;

	mutex_lock(&sbd->enable_lock);
	if (sbd->open_cnt > 0)
		sbd->open_cnt--;
	mutex_unlock(&sbd->enable_lock);
	return 0;
}

static ssize_t cpboot_sbd_read(struct file *filp, char __user *ubuf,
			       size_t count, loff_t *ppos)
{
	struct cpboot_sbd_ch *ch = filp->private_data;
	struct cpboot_sbd *sbd = ch->sbd;
	struct cpboot_sbd_pkt *pkt = NULL;
	unsigned long flags;
	size_t n;

	if (!capable(CAP_SYS_ADMIN))
		return -EPERM;

	for (;;) {
		if (!READ_ONCE(sbd->enabled))
			return -ENODEV;

		spin_lock_irqsave(&ch->q_lock, flags);
		if (!list_empty(&ch->rx_list)) {
			pkt = list_first_entry(&ch->rx_list,
					       struct cpboot_sbd_pkt, node);
			list_del(&pkt->node);
			ch->rx_qlen--;
		}
		spin_unlock_irqrestore(&ch->q_lock, flags);

		if (pkt)
			break;
		if (filp->f_flags & O_NONBLOCK)
			return -EAGAIN;
		if (wait_event_interruptible(ch->rx_wq,
					     !list_empty(&ch->rx_list) ||
					     !READ_ONCE(sbd->enabled)))
			return -ERESTARTSYS;
	}

	n = min(count, pkt->len);
	if (copy_to_user(ubuf, pkt->data, n)) {
		kfree(pkt);
		return -EFAULT;
	}
	kfree(pkt);
	return n;
}

static ssize_t cpboot_sbd_write(struct file *filp, const char __user *ubuf,
				size_t count, loff_t *ppos)
{
	struct cpboot_sbd_ch *ch = filp->private_data;
	void *kbuf;
	int ret;

	if (!capable(CAP_SYS_ADMIN))
		return -EPERM;
	if (!count || count > ch->cfg->ul_buf_size)
		return -EMSGSIZE;

	kbuf = kmalloc(count, GFP_KERNEL);
	if (!kbuf)
		return -ENOMEM;

	if (copy_from_user(kbuf, ubuf, count)) {
		kfree(kbuf);
		return -EFAULT;
	}

	for (;;) {
		ret = cpboot_sbd_tx_slot(ch, kbuf, count, 0);
		if (ret != -EAGAIN || (filp->f_flags & O_NONBLOCK))
			break;
		if (wait_event_interruptible(ch->ul_wq,
					     !READ_ONCE(ch->sbd->enabled))) {
			ret = -ERESTARTSYS;
			break;
		}
	}

	kfree(kbuf);
	return ret ? ret : count;
}

static __poll_t cpboot_sbd_poll(struct file *filp, poll_table *wait)
{
	struct cpboot_sbd_ch *ch = filp->private_data;
	struct cpboot_sbd *sbd = ch->sbd;
	unsigned long flags;
	__poll_t mask = 0;

	poll_wait(filp, &ch->rx_wq, wait);
	poll_wait(filp, &ch->ul_wq, wait);

	if (!READ_ONCE(sbd->enabled))
		return EPOLLERR | EPOLLHUP;

	spin_lock_irqsave(&ch->q_lock, flags);
	if (!list_empty(&ch->rx_list))
		mask |= EPOLLIN | EPOLLRDNORM;
	spin_unlock_irqrestore(&ch->q_lock, flags);

	mask |= EPOLLOUT | EPOLLWRNORM;
	return mask;
}

static const struct file_operations cpboot_sbd_fops = {
	.owner = THIS_MODULE,
	.open = cpboot_sbd_open,
	.release = cpboot_sbd_release,
	.read = cpboot_sbd_read,
	.write = cpboot_sbd_write,
	.poll = cpboot_sbd_poll,
};

static int cpboot_rmnet_open(struct net_device *ndev)
{
	netif_start_queue(ndev);
	return 0;
}

static int cpboot_rmnet_stop(struct net_device *ndev)
{
	netif_stop_queue(ndev);
	return 0;
}

static netdev_tx_t cpboot_rmnet_xmit(struct sk_buff *skb,
				     struct net_device *ndev)
{
	struct cpboot_rmnet_priv *priv = netdev_priv(ndev);
	struct cpboot_rmnet_dev *rnet = priv->rnet;
	struct cpboot_sbd *sbd = rnet->sbd;
	/* Route normal PS traffic through multipdp (idx 9, QOS_NORMAL). */
	struct cpboot_sbd_ch *tx_ch = &sbd->ch[CPBOOT_SBD_NUM_CH - 1];
	int ret;

	if (!READ_ONCE(sbd->enabled) || skb->len > tx_ch->cfg->ul_buf_size) {
		ndev->stats.tx_dropped++;
		dev_kfree_skb_any(skb);
		return NETDEV_TX_OK;
	}

	ret = cpboot_sbd_tx_slot(tx_ch, skb->data, skb->len, rnet->ch_id);
	if (ret == -EAGAIN)
		return NETDEV_TX_BUSY;
	if (ret) {
		ndev->stats.tx_dropped++;
		dev_kfree_skb_any(skb);
		return NETDEV_TX_OK;
	}

	ndev->stats.tx_packets++;
	ndev->stats.tx_bytes += skb->len;
	dev_kfree_skb_any(skb);
	return NETDEV_TX_OK;
}

static const struct net_device_ops cpboot_rmnet_ops = {
	.ndo_open = cpboot_rmnet_open,
	.ndo_stop = cpboot_rmnet_stop,
	.ndo_start_xmit = cpboot_rmnet_xmit,
};

static void cpboot_rmnet_setup(struct net_device *ndev)
{
	ndev->netdev_ops = &cpboot_rmnet_ops;
	ndev->type = ARPHRD_RAWIP;
	ndev->flags = IFF_POINTOPOINT | IFF_NOARP;
	ndev->mtu = 1500;
	ndev->max_mtu = 2048;
	ndev->min_mtu = 68;
	ndev->hard_header_len = 0;
	ndev->addr_len = 0;
	ndev->tx_queue_len = 1000;
}

static void cpboot_sbd_unregister_devs(struct cpboot_sbd *sbd)
{
	unsigned int i;

	for (i = 0; i < CPBOOT_SBD_NUM_NETDEVS; i++) {
		struct cpboot_rmnet_dev *rnet = &sbd->rmnet[i];

		if (rnet->netdev) {
			unregister_netdev(rnet->netdev);
			free_netdev(rnet->netdev);
			rnet->netdev = NULL;
		}
	}

	for (i = 0; i < CPBOOT_SBD_NUM_CH; i++) {
		struct cpboot_sbd_ch *ch = &sbd->ch[i];

		if (ch->registered) {
			misc_deregister(&ch->misc);
			ch->registered = false;
		}
		cpboot_sbd_flush_rx(ch);
	}
}

static int cpboot_sbd_register_devs(struct cpboot_sbd *sbd)
{
	unsigned int i;
	int ret;

	for (i = 0; i < CPBOOT_SBD_NUM_CH; i++) {
		struct cpboot_sbd_ch *ch = &sbd->ch[i];

		if (ch->cfg->ch_id == CPBOOT_SBD_QOS_HIPRIO)
			continue;

		ch->misc.minor = MISC_DYNAMIC_MINOR;
		ch->misc.name = ch->cfg->dev_name;
		ch->misc.fops = &cpboot_sbd_fops;
		ch->misc.mode = 0600;
		ret = misc_register(&ch->misc);
		if (ret)
			goto err_unreg;
		ch->registered = true;
	}

	for (i = 0; i < CPBOOT_SBD_NUM_NETDEVS; i++) {
		struct cpboot_rmnet_dev *rnet = &sbd->rmnet[i];
		struct cpboot_rmnet_priv *priv;
		struct net_device *ndev;

		rnet->sbd = sbd;
		rnet->ch_id = 10U + i;
		snprintf(rnet->name, sizeof(rnet->name), "rmnet%u", i);

		ndev = alloc_netdev(sizeof(*priv), rnet->name, NET_NAME_ENUM,
				    cpboot_rmnet_setup);
		if (!ndev) {
			ret = -ENOMEM;
			goto err_unreg;
		}
		priv = netdev_priv(ndev);
		priv->rnet = rnet;
		SET_NETDEV_DEV(ndev, sbd->cp->dev);

		ret = register_netdev(ndev);
		if (ret) {
			free_netdev(ndev);
			goto err_unreg;
		}
		rnet->netdev = ndev;
	}

	return 0;

err_unreg:
	cpboot_sbd_unregister_devs(sbd);
	return ret;
}

static int cpboot_sbd_enable(struct exynos_cpboot *cp)
{
	struct cpboot_sbd *sbd = &cp->sbd;
	struct cpboot_rmem_dev *ipc_rmem = &cp->rmem[CPBOOT_RMEM_IPC];
	int ret;

	mutex_lock(&sbd->enable_lock);
	if (sbd->enabled) {
		mutex_unlock(&sbd->enable_lock);
		return 0;
	}

	if (!ipc_rmem->res_valid ||
	    resource_size(&ipc_rmem->res) < CPBOOT_SHMEM_IPC_SIZE) {
		mutex_unlock(&sbd->enable_lock);
		return -ENODEV;
	}

	sbd->size = CPBOOT_SHMEM_IPC_SIZE;
	sbd->base = ioremap_wc(ipc_rmem->res.start, sbd->size);
	if (!sbd->base) {
		mutex_unlock(&sbd->enable_lock);
		return -ENOMEM;
	}

	ret = cpboot_sbd_compute_layout(sbd);
	if (ret)
		goto err_unmap;

	cpboot_sbd_write_tables(sbd);

	if (resource_size(&ipc_rmem->res) >=
	    CPBOOT_SHMEM_PKTPROC_OFF + CPBOOT_PKTPROC_MAP_SIZE) {
		sbd->pp_buff_pbase = ipc_rmem->res.start +
				     CPBOOT_SHMEM_PKTPROC_OFF +
				     CPBOOT_PKTPROC_BUFF_OFF;
		sbd->pp_base = ioremap_wc(ipc_rmem->res.start +
					  CPBOOT_SHMEM_PKTPROC_OFF,
					  CPBOOT_PKTPROC_MAP_SIZE);
		if (!sbd->pp_base)
			dev_warn(cp->dev,
				 "PKTPROC DL ioremap failed; SBD-only DL\n");
	}

	ret = cpboot_sbd_register_devs(sbd);
	if (ret)
		goto err_unmap;

	WRITE_ONCE(sbd->enabled, true);
	mutex_unlock(&sbd->enable_lock);
	dev_info(cp->dev, "SBD IPC enabled (%u ch, %u netdevs, pktproc_dl=%u)\n",
		 CPBOOT_SBD_NUM_CH, CPBOOT_SBD_NUM_NETDEVS, !!sbd->pp_base);
	return 0;

err_unmap:
	if (sbd->pp_base) {
		iounmap(sbd->pp_base);
		sbd->pp_base = NULL;
	}
	iounmap(sbd->base);
	sbd->base = NULL;
	mutex_unlock(&sbd->enable_lock);
	return ret;
}

static void cpboot_sbd_disable(struct exynos_cpboot *cp)
{
	struct cpboot_sbd *sbd = &cp->sbd;

	mutex_lock(&sbd->enable_lock);
	if (!sbd->enabled) {
		mutex_unlock(&sbd->enable_lock);
		return;
	}
	WRITE_ONCE(sbd->pp_active, false);
	WRITE_ONCE(sbd->enabled, false);
	mutex_unlock(&sbd->enable_lock);

	cancel_work_sync(&sbd->rx_work);
	cpboot_sbd_unregister_devs(sbd);

	mutex_lock(&sbd->enable_lock);
	if (sbd->pp_base) {
		cpboot_zero_io(sbd->pp_base, 0, CPBOOT_PKTPROC_INFO_SIZE);
		wmb();
		iounmap(sbd->pp_base);
		sbd->pp_base = NULL;
	}
	if (sbd->base) {
		iounmap(sbd->base);
		sbd->base = NULL;
	}
	mutex_unlock(&sbd->enable_lock);
}

/* ---------- Reserved-memory miscdev (/dev/cp_rmem0..1) ---------- */

struct cpboot_rmem_fh {
	struct cpboot_rmem_dev *rdev;
	atomic64_t seen_seq;
};

static int cpboot_rmem_open(struct inode *inode, struct file *filp)
{
	struct cpboot_rmem_dev *rdev = container_of(filp->private_data,
						    struct cpboot_rmem_dev,
						    misc);
	struct exynos_cpboot *cp = rdev->cp;
	struct cpboot_rmem_fh *fh;

	if (!capable(CAP_SYS_ADMIN))
		return -EPERM;

	fh = kzalloc(sizeof(*fh), GFP_KERNEL);
	if (!fh)
		return -ENOMEM;

	mutex_lock(&cp->lock);
	if (!rdev->res_valid) {
		mutex_unlock(&cp->lock);
		kfree(fh);
		return -ENODEV;
	}
	if (!rdev->base) {
		rdev->base = ioremap_wc(rdev->res.start,
					resource_size(&rdev->res));
		if (!rdev->base) {
			mutex_unlock(&cp->lock);
			kfree(fh);
			return -ENOMEM;
		}
	}
	rdev->open_cnt++;
	fh->rdev = rdev;
	atomic64_set(&fh->seen_seq, atomic64_read(&cp->mbox_seq));
	filp->private_data = fh;
	mutex_unlock(&cp->lock);
	return 0;
}

static int cpboot_rmem_release(struct inode *inode, struct file *filp)
{
	struct cpboot_rmem_fh *fh = filp->private_data;
	struct cpboot_rmem_dev *rdev = fh->rdev;
	struct exynos_cpboot *cp = rdev->cp;

	mutex_lock(&cp->lock);
	if (rdev->open_cnt > 0)
		rdev->open_cnt--;
	if (!rdev->open_cnt && rdev->base) {
		iounmap(rdev->base);
		rdev->base = NULL;
	}
	mutex_unlock(&cp->lock);
	kfree(fh);
	return 0;
}

static loff_t cpboot_rmem_llseek(struct file *filp, loff_t offset, int whence)
{
	struct cpboot_rmem_fh *fh = filp->private_data;
	struct cpboot_rmem_dev *rdev = fh->rdev;

	if (!rdev->res_valid)
		return -ENODEV;
	return fixed_size_llseek(filp, offset, whence,
				 resource_size(&rdev->res));
}

static int cpboot_rmem_prep(struct file *filp, size_t count, loff_t pos,
			    bool is_write, struct cpboot_rmem_dev **rdev_out,
			    size_t *len_out)
{
	struct cpboot_rmem_fh *fh = filp->private_data;
	struct cpboot_rmem_dev *rdev = fh->rdev;
	resource_size_t size;

	if (!capable(CAP_SYS_ADMIN))
		return -EPERM;
	if (!rdev->res_valid)
		return -ENODEV;
	if (pos < 0)
		return -EINVAL;

	size = resource_size(&rdev->res);
	if (pos >= size)
		return is_write ? -ENOSPC : 0;

	*rdev_out = rdev;
	*len_out = min_t(size_t, count, min_t(u64, size - pos, SZ_2M));
	return 1;
}

static ssize_t cpboot_rmem_read(struct file *filp, char __user *ubuf,
				size_t count, loff_t *ppos)
{
	struct cpboot_rmem_fh *fh = filp->private_data;
	struct cpboot_rmem_dev *rdev;
	size_t len;
	void *kbuf;
	s64 seq;
	int ret;

	ret = cpboot_rmem_prep(filp, count, *ppos, false, &rdev, &len);
	if (ret <= 0)
		return ret;

	kbuf = kvmalloc(len, GFP_KERNEL);
	if (!kbuf)
		return -ENOMEM;

	seq = atomic64_read(&rdev->cp->mbox_seq);
	smp_rmb();

	mutex_lock(&rdev->cp->lock);
	if (!rdev->base) {
		mutex_unlock(&rdev->cp->lock);
		kvfree(kbuf);
		return -ENODEV;
	}
	rmb();
	memcpy_fromio(kbuf, rdev->base + *ppos, len);
	mutex_unlock(&rdev->cp->lock);

	atomic64_set(&fh->seen_seq, seq);
	if (copy_to_user(ubuf, kbuf, len)) {
		kvfree(kbuf);
		return -EFAULT;
	}
	kvfree(kbuf);
	*ppos += len;
	return len;
}

static ssize_t cpboot_rmem_write(struct file *filp, const char __user *ubuf,
				 size_t count, loff_t *ppos)
{
	struct cpboot_rmem_dev *rdev;
	size_t len;
	void *kbuf;
	int ret;

	ret = cpboot_rmem_prep(filp, count, *ppos, true, &rdev, &len);
	if (ret <= 0)
		return ret;

	kbuf = kvmalloc(len, GFP_KERNEL);
	if (!kbuf)
		return -ENOMEM;

	if (copy_from_user(kbuf, ubuf, len)) {
		kvfree(kbuf);
		return -EFAULT;
	}

	mutex_lock(&rdev->cp->lock);
	if (!rdev->base) {
		mutex_unlock(&rdev->cp->lock);
		kvfree(kbuf);
		return -ENODEV;
	}
	memcpy_toio(rdev->base + *ppos, kbuf, len);
	wmb();
	mutex_unlock(&rdev->cp->lock);

	kvfree(kbuf);
	*ppos += len;
	return len;
}

static __poll_t cpboot_rmem_poll(struct file *filp, poll_table *wait)
{
	struct cpboot_rmem_fh *fh = filp->private_data;
	struct cpboot_rmem_dev *rdev = fh->rdev;
	struct exynos_cpboot *cp = rdev->cp;
	__poll_t mask = EPOLLOUT | EPOLLWRNORM;

	if (!capable(CAP_SYS_ADMIN))
		return EPOLLERR;
	if (!rdev->res_valid)
		return EPOLLERR | EPOLLHUP;

	poll_wait(filp, &cp->mbox_wq, wait);
	if (atomic64_read(&cp->mbox_seq) != atomic64_read(&fh->seen_seq))
		mask |= EPOLLIN | EPOLLRDNORM;
	return mask;
}

static const struct file_operations cpboot_rmem_fops = {
	.owner = THIS_MODULE,
	.open = cpboot_rmem_open,
	.release = cpboot_rmem_release,
	.llseek = cpboot_rmem_llseek,
	.read = cpboot_rmem_read,
	.write = cpboot_rmem_write,
	.poll = cpboot_rmem_poll,
};

/* ---------- Interrupt handlers ---------- */

static int cpboot_handle_cp2ap_cmd(struct exynos_cpboot *cp,
				   void __iomem *ipc_base, u16 cmd)
{
	int ret;

	atomic_set(&cp->last_cp2ap_cmd, cmd);
	if (cmd == CPBOOT_CMD_INIT_START) {
		cp->init_start_seen = true;
		if (cp->auto_handshake && READ_ONCE(cp->sbd.enabled)) {
			/* The AP must declare UL capability before the CP
			 * compares the words; an all-zero AP word passes
			 * the check silently and stalls the CP. */
			cp->ap_cap[0] |= CPBOOT_AP_CAP_PKTPROC_UL;
			cpboot_ipc_write_ap_caps(ipc_base, cp->ap_cap[0],
						 cp->ap_cap[1]);
			cpboot_sbd_write_tables(&cp->sbd);
			cpboot_ipc_send_cmd(cp, ipc_base,
					    CPBOOT_CMD_PIF_INIT_DONE);
		}
		return 0;
	}

	if (cmd == CPBOOT_CMD_PHONE_START) {
		cp->phone_start_seen = true;
		if (cp->auto_handshake) {
			ret = cpboot_ipc_check_cp_caps(cp, ipc_base);
			if (ret)
				return ret;

			if (cp->clk_tables.num_tables > 0)
				cpboot_ipc_write_clk_table(ipc_base,
							   &cp->clk_tables);
			cpboot_ipc_init_legacy(ipc_base);
			cpboot_ipc_rmw_status(ipc_base,
					      CPBOOT_SBI_AP_WAKEUP_SHIFT,
					      CPBOOT_SBI_AP_WAKEUP_MASK, 1);
			cpboot_ipc_rmw_status(ipc_base,
					      CPBOOT_SBI_AP_STATUS_SHIFT,
					      CPBOOT_SBI_AP_STATUS_MASK, 1);
			cpboot_ipc_rmw_status(ipc_base,
					      CPBOOT_SBI_PDA_ACTIVE_SHIFT,
					      CPBOOT_SBI_PDA_ACTIVE_MASK, 1);
			cpboot_ipc_set_kerneltime(ipc_base);
			cpboot_ipc_rmw_status(ipc_base,
					      CPBOOT_SBI_LCD_STATUS_SHIFT,
					      CPBOOT_SBI_LCD_STATUS_MASK, 1);
			cpboot_ipc_send_cmd(cp, ipc_base, CPBOOT_CMD_INIT_END);
			cpboot_mbox_ring(cp, CPBOOT_INT_AP2CP_ACTIVE);
			cpboot_mbox_ring(cp, CPBOOT_INT_AP2CP_WAKEUP);
			cpboot_mbox_ring(cp, CPBOOT_INT_AP2CP_LCD_STATUS);
		}
		return 0;
	}

	if (cmd == CPBOOT_CMD_CRASH_EXIT) {
		cpboot_crash_snapshot(cp, ipc_base);
		return 0;
	}

	return 0;
}

/*
 * Log a NUL-terminated ASCII string from cp_rmem1 into the kernel log.
 * Used to preserve CP firmware exception output that the CP overwrites
 * on its next boot (issue #252).
 */
static void cpboot_cp_log_dump(struct exynos_cpboot *cp, const char *label,
			       void __iomem *ipc_base, u32 off, u32 len)
{
	char buf[129];
	u32 i, j, start;

	if (!ipc_base || !READ_ONCE(cp->sbd.enabled) ||
	    (u64)off + len > READ_ONCE(cp->sbd.size))
		return;

	/* Skip leading NULs so an empty ring prints nothing. */
	start = off;
	for (i = 0; i < len; i++) {
		if (readb(ipc_base + off + i) != '\0')
			break;
		start = off + i + 1;
	}
	if (i == len)
		return;

	while (start < off + len) {
		for (j = 0; j < sizeof(buf) - 1 && start < off + len; j++, start++) {
			char c = readb(ipc_base + start);

			buf[j] = isprint(c) ? c : (c == '\n' || c == '\r' ||
						   c == '\t') ? c : '.';
		}
		buf[j] = '\0';
		dev_info(cp->dev, "CP %s: %s\n", label, buf);
	}
}

/* Called from the mailbox thread when the CP announces CRASH_EXIT (0x09). */
static void cpboot_crash_snapshot(struct exynos_cpboot *cp,
				  void __iomem *ipc_base)
{
	dev_warn(cp->dev, "CP CRASH_EXIT: snapshotting CP logs\n");
	cpboot_cp_log_dump(cp, "bootlog", ipc_base, CPBOOT_CP_BOOTLOG_OFF,
			   CPBOOT_CP_BOOTLOG_SIZE);
	cpboot_cp_log_dump(cp, "mainlog", ipc_base,
			   CPBOOT_CP_MAINLOG_TEXT_OFF, CPBOOT_CP_MAINLOG_SIZE);
}

static irqreturn_t cpboot_mbox_irq_thread(int irq, void *data)
{
	struct exynos_cpboot *cp = data;
	u32 sr, mr, stat, bits;
	void __iomem *ipc_base = READ_ONCE(cp->sbd.base);

	sr = readl(cp->mbox_base + CPBOOT_MBOX_INTSR0) & CPBOOT_MBOX_RX_MASK;
	mr = readl(cp->mbox_base + CPBOOT_MBOX_INTMR0);
	stat = sr & ~mr;
	if (stat)
		writel(stat, cp->mbox_base + CPBOOT_MBOX_INTCR0);

	bits = stat >> CPBOOT_MBOX_RX_SHIFT;
	atomic_inc(&cp->mbox_irq_cnt);

	if ((bits & BIT(CPBOOT_IRQ_CP2AP_MSG)) && ipc_base) {
		u32 msg = readl(ipc_base + CPBOOT_MBOX_CP2AP_MSG);

		if (msg & CPBOOT_MASK_CMD_VALID) {
			u16 cmd = msg & CPBOOT_MASK_CMD_FIELD;

			dev_info(cp->dev, "CP2AP cmd=%#x (raw=%#x)\n",
				 cmd, msg);
			cpboot_handle_cp2ap_cmd(cp, ipc_base, cmd);
		}
		if (READ_ONCE(cp->sbd.enabled))
			queue_work(system_unbound_wq, &cp->sbd.rx_work);
	}

	if ((bits & (BIT(CPBOOT_IRQ_CP2AP_STATUS) |
		     BIT(CPBOOT_IRQ_CP2AP_ACTIVE) |
		     BIT(CPBOOT_IRQ_CP2AP_WAKELOCK) |
		     BIT(CPBOOT_IRQ_CP2AP_RATMODE))) && ipc_base) {
		rmb();
		dev_info_ratelimited(cp->dev, "CP2AP mbox bits=%#x status=%#x\n",
				     bits, readl(ipc_base + CPBOOT_MBOX_CP2AP_STATUS));
	}

	atomic64_inc(&cp->mbox_seq);
	wake_up_interruptible_all(&cp->mbox_wq);
	return IRQ_HANDLED;
}

static irqreturn_t cpboot_reset_req_irq(int irq, void *data)
{
	struct exynos_cpboot *cp = data;

	if (atomic_cmpxchg(&cp->reset_req_armed, 1, 0) == 1)
		disable_irq_nosync(irq);
	atomic_inc(&cp->reset_req_cnt);
	dev_warn_ratelimited(cp->dev, "CP RESET_REQ IRQ (%d), masked\n",
			     atomic_read(&cp->reset_req_cnt));
	wake_up_interruptible_all(&cp->mbox_wq);
	return IRQ_HANDLED;
}

static irqreturn_t cpboot_active_irq(int irq, void *data)
{
	struct exynos_cpboot *cp = data;

	atomic_inc(&cp->cp_active_cnt);
	dev_info_ratelimited(cp->dev, "CP_ACTIVE IRQ (%d)\n",
			     atomic_read(&cp->cp_active_cnt));
	wake_up_interruptible_all(&cp->mbox_wq);
	return IRQ_HANDLED;
}

/* ---------- Sysfs interface ---------- */

static ssize_t status_show(struct device *dev, struct device_attribute *attr,
			   char *buf)
{
	struct exynos_cpboot *cp = dev_get_drvdata(dev);
	int tray = cp->tray_detect ?
		   gpiod_get_value_cansleep(cp->tray_detect) : -1;

	return sysfs_emit(buf,
			 "power_state=%u sbd_enabled=%u auto_hs=%u init_start=%u phone_start=%u mbox_irqs=%d reset_req=%d cp_active=%d last_cmd=%#x tray_detect=%d cp_rmem=%pa:%zx cp_rmem1=%pa:%zx ct_tables=%u cp_cap=%#x:%#x\n",
			 cp->power_state,
			 READ_ONCE(cp->sbd.enabled),
			 cp->auto_handshake,
			 cp->init_start_seen,
			 cp->phone_start_seen,
			 atomic_read(&cp->mbox_irq_cnt),
			 atomic_read(&cp->reset_req_cnt),
			 atomic_read(&cp->cp_active_cnt),
			 atomic_read(&cp->last_cp2ap_cmd),
			 tray,
			 &cp->rmem[CPBOOT_RMEM_CP].res.start,
			 (size_t)resource_size(&cp->rmem[CPBOOT_RMEM_CP].res),
			 &cp->rmem[CPBOOT_RMEM_IPC].res.start,
			 (size_t)resource_size(&cp->rmem[CPBOOT_RMEM_IPC].res),
			 cp->clk_tables.num_tables,
			 cp->cp_cap[0], cp->cp_cap[1]);
}
static DEVICE_ATTR_RO(status);

static ssize_t cp_mbox_show(struct device *dev, struct device_attribute *attr,
			    char *buf)
{
	struct exynos_cpboot *cp = dev_get_drvdata(dev);
	void __iomem *ipc_base;
	u32 intsr, intmsr;
	u32 ap_msg = 0, cp_msg = 0, ap_st = 0, cp_st = 0;

	if (!capable(CAP_SYS_ADMIN))
		return -EPERM;

	intsr = readl(cp->mbox_base + CPBOOT_MBOX_INTSR0);
	intmsr = readl(cp->mbox_base + CPBOOT_MBOX_INTMSR0);

	ipc_base = ioremap_wc(cp->rmem[CPBOOT_RMEM_IPC].res.start,
			      CPBOOT_CLK_TABLE_BASE);
	if (ipc_base) {
		rmb();
		ap_msg = readl(ipc_base + CPBOOT_MBOX_AP2CP_MSG);
		cp_msg = readl(ipc_base + CPBOOT_MBOX_CP2AP_MSG);
		ap_st = readl(ipc_base + CPBOOT_MBOX_AP2CP_STATUS);
		cp_st = readl(ipc_base + CPBOOT_MBOX_CP2AP_STATUS);
		iounmap(ipc_base);
	}

	return sysfs_emit(buf,
			 "intsr=%#010x intmsr=%#010x ap2cp_msg=%#010x cp2ap_msg=%#010x ap2cp_status=%#010x cp2ap_status=%#010x\n",
			 intsr, intmsr, ap_msg, cp_msg, ap_st, cp_st);
}
static DEVICE_ATTR_RO(cp_mbox);

static ssize_t cp_smc_auth_store(struct device *dev,
				 struct device_attribute *attr,
				 const char *buf, size_t count)
{
	struct exynos_cpboot *cp = dev_get_drvdata(dev);
	char mode_str[16];
	char trailing;
	unsigned long p2 = 0, p3 = 0, p4 = 0;
	u64 addr = 0;
	int n, ret;

	if (!capable(CAP_SYS_ADMIN))
		return -EPERM;

	n = sscanf(buf, "%15s %lx %lx %lx %c", mode_str, &p2, &p3, &p4, &trailing);
	if (n < 1 || n > 4)
		return -EINVAL;

	mutex_lock(&cp->lock);
	if (!strcmp(mode_str, "re_init") && n == 1) {
		ret = cpboot_run_smc_auth(cp, CPBOOT_SEC_MODE_RE_INIT, 0, 0);
	} else if (!strcmp(mode_str, "normal") && n == 3) {
		ret = cpboot_run_smc_auth(cp, CPBOOT_SEC_MODE_NORMAL, p2, p3);
	} else if ((!strcmp(mode_str, "manual") || !strcmp(mode_str, "toc")) &&
		   n == 3) {
		if (!cp->rmem[CPBOOT_RMEM_CP].res_valid) {
			ret = -ENODEV;
		} else if (check_add_overflow((u64)cp->rmem[CPBOOT_RMEM_CP].res.start,
					      (u64)p2, &addr)) {
			ret = -EINVAL;
		} else {
			ret = cpboot_run_smc_auth(cp, CPBOOT_SEC_MODE_MANUAL,
						  (unsigned long)addr, p3);
		}
	} else if (!strcmp(mode_str, "vss") && n == 4) {
		if (!cp->rmem[CPBOOT_RMEM_CP].res_valid) {
			ret = -ENODEV;
		} else if (check_add_overflow((u64)cp->rmem[CPBOOT_RMEM_CP].res.start,
					      (u64)p2, &addr) ||
			   p3 > U32_MAX || p4 > U32_MAX) {
			ret = -EINVAL;
		} else {
			unsigned long sz = ((unsigned long)p4 << 32) | p3;

			ret = cpboot_run_smc_auth(cp, CPBOOT_SEC_MODE_VSS,
						  (unsigned long)addr, sz);
		}
	} else if (!strcmp(mode_str, "ext_baaw") && n == 3) {
		if (!cp->rmem[CPBOOT_RMEM_IPC].res_valid) {
			ret = -ENODEV;
		} else if (check_add_overflow((u64)cp->rmem[CPBOOT_RMEM_IPC].res.start,
					      (u64)p2, &addr)) {
			ret = -EINVAL;
		} else {
			ret = cpboot_run_smc_auth(cp, CPBOOT_SEC_MODE_EXT_BAAW,
						  (unsigned long)addr, p3);
		}
	} else {
		ret = -EINVAL;
	}
	mutex_unlock(&cp->lock);

	return ret ? ret : count;
}
static DEVICE_ATTR_WO(cp_smc_auth);

/* RF rail: on only while the CP is in use. Caller holds cp->lock. */
static int cpboot_vddrf_set(struct exynos_cpboot *cp, bool on)
{
	int ret;

	if (cp->vddrf_on == on)
		return 0;

	ret = on ? regulator_enable(cp->vddrf) : regulator_disable(cp->vddrf);
	if (ret)
		dev_err(cp->dev, "vddrf %s failed: %d\n",
			on ? "enable" : "disable", ret);
	else
		cp->vddrf_on = on;

	return ret;
}

static ssize_t cp_power_show(struct device *dev, struct device_attribute *attr,
			     char *buf)
{
	struct exynos_cpboot *cp = dev_get_drvdata(dev);

	return sysfs_emit(buf, "%u\n", cp->power_state);
}

static ssize_t cp_power_store(struct device *dev, struct device_attribute *attr,
			      const char *buf, size_t count)
{
	struct exynos_cpboot *cp = dev_get_drvdata(dev);
	unsigned int cmd;
	void __iomem *ipc_base;
	int ret, i;

	if (!capable(CAP_SYS_ADMIN))
		return -EPERM;

	ret = kstrtouint(buf, 10, &cmd);
	if (ret)
		return ret;

	if (cmd == 0)
		cpboot_sbd_disable(cp);

	mutex_lock(&cp->lock);
	if (cmd >= 1 && cmd <= 3) {
		ret = cpboot_vddrf_set(cp, true);
		if (ret)
			goto out_unlock;
	}
	if (cmd == 0) {
		cpboot_disable_irqs(cp);
		if (cpboot_pmu_is_powered(cp))
			writel(0, cp->ap2cp_cfg);
		ret = cpboot_pmu_cp_reset_assert(cp);
		/* Keep the rail if the CP did not confirm reset. */
		if (!ret)
			ret = cpboot_vddrf_set(cp, false);
		cp->power_state = 0;
		cp->init_start_seen = false;
		cp->phone_start_seen = false;
		cp->cap_valid = false;
		cp->cp_cap[0] = 0;
		cp->cp_cap[1] = 0;
	} else if (cmd == 1) {
		if (!READ_ONCE(cp->sbd.enabled)) {
			mutex_unlock(&cp->lock);
			ret = cpboot_sbd_enable(cp);
			if (ret)
				return ret;
			mutex_lock(&cp->lock);
		}
		if (!cp->clk_tables.num_tables && cp->ect_res_valid)
			cpboot_load_ect_tables(cp);
		ipc_base = cp->sbd.base;
		cpboot_ipc_init_cmsg(ipc_base, cp->ds_det, cp->sys_rev,
				     cp->ext_backtrace, &cp->clk_tables);
		cpboot_zero_pktproc_hdr(cp);
		cpboot_pktproc_init_dl(cp);
		cp->init_start_seen = false;
		cp->phone_start_seen = false;
		cp->cap_valid = false;
		cp->cp_cap[0] = 0;
		cp->cp_cap[1] = 0;
		cpboot_enable_irqs(cp);

		if (!cpboot_pmu_is_powered(cp)) {
			ret = cpboot_pmu_cp_init(cp);
			if (ret) {
				cpboot_disable_irqs(cp);
				goto out_unlock;
			}
		}

		writel(1, cp->ap2cp_cfg);
		if (readl(cp->ap2cp_cfg) != 1) {
			ret = -EIO;
			cpboot_disable_irqs(cp);
			goto out_unlock;
		}

		for (i = 0; i < 200; i++) {
			u32 cp_st;

			rmb();
			cp_st = (readl(ipc_base + CPBOOT_MBOX_CP2AP_STATUS) >>
				 CPBOOT_SBI_CP_STATUS_SHIFT) &
				CPBOOT_SBI_CP_STATUS_MASK;
			if (cp_st)
				break;
			msleep(10);
		}
		if (i == 200) {
			dev_err(cp->dev,
				"CP bootloader timeout (cp2ap_status=%#x)\n",
				readl(ipc_base + CPBOOT_MBOX_CP2AP_STATUS));
			ret = -ETIMEDOUT;
			goto out_unlock;
		}

		cpboot_ipc_rmw_status(ipc_base, CPBOOT_SBI_AP_STATUS_SHIFT,
				      CPBOOT_SBI_AP_STATUS_MASK, 1);
		cpboot_ipc_rmw_status(ipc_base, CPBOOT_SBI_PDA_ACTIVE_SHIFT,
				      CPBOOT_SBI_PDA_ACTIVE_MASK, 1);
		cp->power_state = 1;
	} else if (cmd == 2) {
		ret = cpboot_pmu_cp_reset_release(cp);
	} else if (cmd == 3) {
		ret = cpboot_pmu_is_powered(cp) ? 0 : cpboot_pmu_cp_init(cp);
	} else {
		ret = -EINVAL;
	}

out_unlock:
	mutex_unlock(&cp->lock);
	return ret ? ret : count;
}
static DEVICE_ATTR_RW(cp_power);

static ssize_t sbd_enable_show(struct device *dev,
			       struct device_attribute *attr, char *buf)
{
	struct exynos_cpboot *cp = dev_get_drvdata(dev);

	return sysfs_emit(buf, "%u\n", READ_ONCE(cp->sbd.enabled));
}

static ssize_t sbd_enable_store(struct device *dev,
				struct device_attribute *attr,
				const char *buf, size_t count)
{
	struct exynos_cpboot *cp = dev_get_drvdata(dev);
	unsigned int val;
	int ret;

	if (!capable(CAP_SYS_ADMIN))
		return -EPERM;

	ret = kstrtouint(buf, 10, &val);
	if (ret)
		return ret;

	if (val == 1)
		ret = cpboot_sbd_enable(cp);
	else if (val == 0)
		cpboot_sbd_disable(cp);
	else
		ret = -EINVAL;

	return ret ? ret : count;
}
static DEVICE_ATTR_RW(sbd_enable);

static ssize_t ds_det_show(struct device *dev, struct device_attribute *attr,
			   char *buf)
{
	struct exynos_cpboot *cp = dev_get_drvdata(dev);

	return sysfs_emit(buf, "%u\n", cp->ds_det);
}

static ssize_t ds_det_store(struct device *dev, struct device_attribute *attr,
			    const char *buf, size_t count)
{
	struct exynos_cpboot *cp = dev_get_drvdata(dev);
	unsigned int val;
	int ret;

	if (!capable(CAP_SYS_ADMIN))
		return -EPERM;

	ret = kstrtouint(buf, 10, &val);
	if (ret || val > CPBOOT_SBI_DS_DET_MASK)
		return ret ? ret : -EINVAL;

	mutex_lock(&cp->lock);
	cp->ds_det = val;
	mutex_unlock(&cp->lock);
	return count;
}
static DEVICE_ATTR_RW(ds_det);

static ssize_t sys_rev_show(struct device *dev, struct device_attribute *attr,
			    char *buf)
{
	struct exynos_cpboot *cp = dev_get_drvdata(dev);

	return sysfs_emit(buf, "%u\n", cp->sys_rev);
}

static ssize_t sys_rev_store(struct device *dev, struct device_attribute *attr,
			     const char *buf, size_t count)
{
	struct exynos_cpboot *cp = dev_get_drvdata(dev);
	unsigned int val;
	int ret;

	if (!capable(CAP_SYS_ADMIN))
		return -EPERM;

	ret = kstrtouint(buf, 0, &val);
	if (ret || val > CPBOOT_SBI_SYS_REV_MASK)
		return ret ? ret : -EINVAL;

	mutex_lock(&cp->lock);
	cp->sys_rev = val;
	mutex_unlock(&cp->lock);
	return count;
}
static DEVICE_ATTR_RW(sys_rev);

static ssize_t ext_backtrace_show(struct device *dev,
				  struct device_attribute *attr, char *buf)
{
	struct exynos_cpboot *cp = dev_get_drvdata(dev);

	return sysfs_emit(buf, "%u\n", cp->ext_backtrace);
}

static ssize_t ext_backtrace_store(struct device *dev,
				   struct device_attribute *attr,
				   const char *buf, size_t count)
{
	struct exynos_cpboot *cp = dev_get_drvdata(dev);
	unsigned int val;
	int ret;

	if (!capable(CAP_SYS_ADMIN))
		return -EPERM;

	ret = kstrtouint(buf, 0, &val);
	if (ret || val > CPBOOT_SBI_EXT_BACKTRACE_MASK)
		return ret ? ret : -EINVAL;

	mutex_lock(&cp->lock);
	cp->ext_backtrace = val;
	mutex_unlock(&cp->lock);
	return count;
}
static DEVICE_ATTR_RW(ext_backtrace);

static ssize_t sbd_stats_show(struct device *dev, struct device_attribute *attr,
			      char *buf)
{
	struct exynos_cpboot *cp = dev_get_drvdata(dev);
	struct cpboot_sbd *sbd = &cp->sbd;
	ssize_t len = 0;
	unsigned int i;

	if (!READ_ONCE(sbd->enabled) || !sbd->base)
		return sysfs_emit(buf, "disabled\n");

	for (i = 0; i < CPBOOT_SBD_NUM_CH; i++) {
		struct cpboot_sbd_ch *ch = &sbd->ch[i];
		u16 ur = readw(sbd->base + cpboot_sbd_rp_off(0, i));
		u16 uw = readw(sbd->base + cpboot_sbd_rp_off(1, i));
		u16 dr = readw(sbd->base + cpboot_sbd_rp_off(2, i));
		u16 dw = readw(sbd->base + cpboot_sbd_rp_off(3, i));

		len += sysfs_emit_at(buf, len,
				     "%s ch=%u rp=(%u,%u,%u,%u) rx=%llu tx=%llu drops=%llu\n",
				     ch->cfg->dev_name, ch->cfg->ch_id,
				     ur, uw, dr, dw,
				     ch->rx_frames, ch->tx_frames, ch->rx_drops);
	}
	if (READ_ONCE(sbd->pp_active) && sbd->pp_base) {
		u32 fp = readl(sbd->pp_base + CPBOOT_PKTPROC_INFO_FORE_PTR);
		u32 rp = readl(sbd->pp_base + CPBOOT_PKTPROC_INFO_REAR_PTR);

		len += sysfs_emit_at(buf, len,
				     "pktproc_dl fore=%u rear=%u done=%u rx=%llu drops=%llu\n",
				     fp, rp, sbd->pp_done_ptr,
				     sbd->pp_rx_frames, sbd->pp_rx_drops);
	}
	return len;
}
static DEVICE_ATTR_RO(sbd_stats);

static struct attribute *cpboot_attrs[] = {
	&dev_attr_status.attr,
	&dev_attr_cp_mbox.attr,
	&dev_attr_cp_smc_auth.attr,
	&dev_attr_cp_power.attr,
	&dev_attr_sbd_enable.attr,
	&dev_attr_ds_det.attr,
	&dev_attr_sys_rev.attr,
	&dev_attr_ext_backtrace.attr,
	&dev_attr_sbd_stats.attr,
	NULL,
};
ATTRIBUTE_GROUPS(cpboot);

/* ---------- Platform probe / remove ---------- */

/*
 * Read the region from the node's "reg" rather than through
 * of_reserved_mem_region_to_resource(): on kernels without the reserved_mem
 * name fix, that lookup oopses once init memory is freed.
 */
static int cpboot_rmem_to_resource(struct device_node *np, unsigned int idx,
				   struct resource *res)
{
	struct device_node *target;
	int ret = -ENODEV;

	target = of_parse_phandle(np, "memory-region", idx);
	if (!target)
		return ret;

	if (of_device_is_available(target))
		ret = of_address_to_resource(target, 0, res);
	of_node_put(target);

	return ret;
}

static int cpboot_init_rmem(struct exynos_cpboot *cp)
{
	static const char * const names[CPBOOT_NUM_RMEM] = {
		"cp_rmem0", "cp_rmem1",
	};
	unsigned int i;
	int ret;

	for (i = 0; i < CPBOOT_NUM_RMEM; i++) {
		struct cpboot_rmem_dev *rdev = &cp->rmem[i];

		rdev->cp = cp;
		ret = cpboot_rmem_to_resource(cp->dev->of_node, i, &rdev->res);
		if (ret) {
			dev_err(cp->dev, "memory-region[%u] missing: %d\n",
				i, ret);
			return ret;
		}
		rdev->res_valid = true;

		rdev->misc.minor = MISC_DYNAMIC_MINOR;
		rdev->misc.name = names[i];
		rdev->misc.fops = &cpboot_rmem_fops;
		rdev->misc.mode = 0600;
		ret = misc_register(&rdev->misc);
		if (ret) {
			while (i-- > 0)
				misc_deregister(&cp->rmem[i].misc);
			return ret;
		}
	}

	ret = cpboot_rmem_to_resource(cp->dev->of_node, CPBOOT_NUM_RMEM,
				      &cp->ect_res);
	if (!ret)
		cp->ect_res_valid = true;

	return 0;
}

static int cpboot_request_noautoen_irq(struct exynos_cpboot *cp, int irq,
				       irq_handler_t handler,
				       irq_handler_t thread_fn,
				       const char *name)
{
	if (irq <= 0)
		return 0;

	return devm_request_threaded_irq(cp->dev, irq, handler, thread_fn,
					 IRQF_NO_AUTOEN | IRQF_ONESHOT,
					 name, cp);
}

static int exynos_cpboot_probe(struct platform_device *pdev)
{
	struct device *dev = &pdev->dev;
	struct device_node *mbox_np;
	struct resource mbox_res;
	struct exynos_cpboot *cp;
	int ret;

	cp = devm_kzalloc(dev, sizeof(*cp), GFP_KERNEL);
	if (!cp)
		return -ENOMEM;

	cp->dev = dev;
	cp->ds_det = 1; /* Dual SIM mode by default (matches stock s5123ap) */
	cp->auto_handshake = true;
	/* AP must declare its capabilities; 0 would pass the CP check
	 * silently while the CP stalls waiting for the UL capability. */
	cp->ap_cap[0] = CPBOOT_AP_CAP_PKTPROC_UL;
	mutex_init(&cp->lock);
	init_waitqueue_head(&cp->mbox_wq);

	cp->sbd.cp = cp;
	mutex_init(&cp->sbd.enable_lock);
	spin_lock_init(&cp->sbd.tx_lock);
	mutex_init(&cp->sbd.rx_lock);
	INIT_WORK(&cp->sbd.rx_work, cpboot_sbd_rx_work);
	for (ret = 0; ret < CPBOOT_SBD_NUM_CH; ret++) {
		spin_lock_init(&cp->sbd.ch[ret].q_lock);
		INIT_LIST_HEAD(&cp->sbd.ch[ret].rx_list);
		init_waitqueue_head(&cp->sbd.ch[ret].rx_wq);
		init_waitqueue_head(&cp->sbd.ch[ret].ul_wq);
	}

	cp->ap2cp_cfg = devm_platform_ioremap_resource_byname(pdev, "ap2cp-cfg");
	if (IS_ERR(cp->ap2cp_cfg))
		return PTR_ERR(cp->ap2cp_cfg);

	cp->pmu = syscon_regmap_lookup_by_phandle(dev->of_node,
						  "samsung,pmu-syscon");
	if (IS_ERR(cp->pmu))
		return PTR_ERR(cp->pmu);

	mbox_np = of_parse_phandle(dev->of_node, "samsung,cp-mailbox", 0);
	if (!mbox_np)
		return -ENODEV;

	ret = of_address_to_resource(mbox_np, 0, &mbox_res);
	if (ret) {
		of_node_put(mbox_np);
		return ret;
	}
	cp->mbox_base = devm_ioremap_resource(dev, &mbox_res);
	if (IS_ERR(cp->mbox_base)) {
		of_node_put(mbox_np);
		return PTR_ERR(cp->mbox_base);
	}

	cp->mbox_irq = of_irq_get(mbox_np, 0);
	of_node_put(mbox_np);
	if (cp->mbox_irq < 0)
		return cp->mbox_irq;

	cp->reset_req_irq = platform_get_irq_byname_optional(pdev, "reset-req");
	cp->cp_active_irq = platform_get_irq_byname_optional(pdev, "cp-active");

	cp->tray_detect = devm_gpiod_get_optional(dev, "tray-detect",
						  GPIOD_ASIS);
	if (IS_ERR(cp->tray_detect))
		return PTR_ERR(cp->tray_detect);

	cp->vddrf = devm_regulator_get(dev, "vddrf");
	if (IS_ERR(cp->vddrf))
		return dev_err_probe(dev, PTR_ERR(cp->vddrf),
				     "failed to get vddrf\n");

	ret = cpboot_request_noautoen_irq(cp, cp->mbox_irq, NULL,
					  cpboot_mbox_irq_thread,
					  "cp_mbox_irq_0");
	if (ret)
		return ret;

	ret = cpboot_request_noautoen_irq(cp, cp->reset_req_irq, NULL,
					  cpboot_reset_req_irq,
					  "cp_reset_req");
	if (ret)
		return ret;

	ret = cpboot_request_noautoen_irq(cp, cp->cp_active_irq, NULL,
					  cpboot_active_irq,
					  "cp_active");
	if (ret)
		return ret;

	ret = cpboot_init_rmem(cp);
	if (ret)
		return ret;

	platform_set_drvdata(pdev, cp);
	dev_info(dev, "Exynos 2100 s5123ap cpboot registered (boot-inert)\n");
	return 0;
}

static void exynos_cpboot_remove(struct platform_device *pdev)
{
	struct exynos_cpboot *cp = platform_get_drvdata(pdev);
	unsigned int i;

	cpboot_sbd_disable(cp);
	mutex_lock(&cp->lock);
	cpboot_disable_irqs(cp);
	cpboot_vddrf_set(cp, false);
	mutex_unlock(&cp->lock);

	for (i = 0; i < CPBOOT_NUM_RMEM; i++)
		misc_deregister(&cp->rmem[i].misc);
}

static const struct of_device_id exynos_cpboot_of_match[] = {
	{ .compatible = "samsung,exynos2100-cpboot" },
	{ /* sentinel */ }
};
MODULE_DEVICE_TABLE(of, exynos_cpboot_of_match);

static struct platform_driver exynos_cpboot_driver = {
	.probe = exynos_cpboot_probe,
	.remove = exynos_cpboot_remove,
	.driver = {
		.name = "exynos-cpboot",
		.of_match_table = exynos_cpboot_of_match,
		.dev_groups = cpboot_groups,
	},
};
module_platform_driver(exynos_cpboot_driver);

MODULE_DESCRIPTION("Exynos 2100 Shannon s5123ap CP boot and IPC driver");
MODULE_LICENSE("GPL");
