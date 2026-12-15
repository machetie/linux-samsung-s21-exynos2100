// SPDX-License-Identifier: GPL-2.0-only
/*
 * Common Clock Framework support for Samsung Exynos 2100 SoC.
 *
 * Register offsets and Q-channel controls from Samsung cal-if/exynos2100.
 */

#include <linux/clk.h>
#include <linux/clk-provider.h>
#include <linux/io.h>
#include <linux/of.h>
#include <linux/of_address.h>
#include <linux/platform_device.h>
#include <linux/pm_runtime.h>

#include <dt-bindings/clock/samsung,exynos2100-cmu.h>

#include "clk.h"
#include "clk-exynos-arm64.h"

/* ---- CMU_TOP (0x1a330000) ----------------------------------------------- */

#define PLL_LOCKTIME_PLL_G3D					0x0000
#define PLL_LOCKTIME_PLL_SHARED0				0x0008
#define PLL_LOCKTIME_PLL_SHARED1				0x000c
#define PLL_LOCKTIME_PLL_SHARED2				0x0010
#define PLL_LOCKTIME_PLL_SHARED3				0x0014
#define PLL_LOCKTIME_PLL_SHARED4				0x0018
#define PLL_LOCKTIME_PLL_SHARED_MIF				0x001c
#define PLL_CON0_PLL_G3D					0x0100
#define PLL_CON3_PLL_G3D					0x010c
#define PLL_CON3_PLL_SHARED0					0x018c
#define PLL_CON3_PLL_SHARED1					0x01cc
#define PLL_CON3_PLL_SHARED2					0x020c
#define PLL_CON3_PLL_SHARED3					0x024c
#define PLL_CON3_PLL_SHARED4					0x028c
#define PLL_CON3_PLL_SHARED_MIF					0x02cc

#define CLK_CON_MUX_CLKCMU_DPUF0_BUS				0x1000
#define CLK_CON_MUX_MUX_CLKCMU_AUD_CPU				0x1008
#define CLK_CON_MUX_CLKCMU_DPUB_BUS				0x100c
#define CLK_CON_MUX_CLKCMU_G3D_SHADER				0x1044
#define CLK_CON_MUX_MUX_CLKCMU_DPUF0				0x1060
#define CLK_CON_MUX_MUX_CLKCMU_DPUF0_ALT			0x1064
#define CLK_CON_MUX_MUX_CLKCMU_AUD_BUS				0x1070
#define CLK_CON_MUX_MUX_CLKCMU_HSI0_BUS				0x1078
#define CLK_CON_MUX_MUX_CLKCMU_HSI1_BUS				0x1088
#define CLK_CON_MUX_MUX_CLKCMU_HSI1_PCIE			0x1090
#define CLK_CON_MUX_MUX_CLKCMU_DPUB				0x10b4
#define CLK_CON_MUX_MUX_CLKCMU_PERIC0_BUS			0x10cc
#define CLK_CON_MUX_MUX_CLKCMU_PERIC0_IP0			0x10d0
#define CLK_CON_MUX_MUX_CLKCMU_PERIC1_BUS			0x10d4
#define CLK_CON_MUX_MUX_CLKCMU_PERIC1_IP0			0x10d8
#define CLK_CON_MUX_MUX_CLKCMU_DPUB_ALT				0x10ec
#define CLK_CON_MUX_MUX_CLKCMU_HSI0_DPGTC			0x110c
#define CLK_CON_MUX_MUX_CLKCMU_G3D_BUS				0x1104
#define CLK_CON_MUX_MUX_CLKCMU_G3D_SWITCH			0x1108
#define CLK_CON_MUX_MUX_CLKCMU_HSI0_USB31DRD			0x1110
#define CLK_CON_MUX_MUX_CLKCMU_PERIC0_IP1			0x1134
#define CLK_CON_MUX_MUX_CLKCMU_PERIC1_IP1			0x1138
#define CLK_CON_MUX_MUX_CLKCMU_PERIC2_BUS			0x113c
#define CLK_CON_MUX_MUX_CLKCMU_PERIC2_IP0			0x1140
#define CLK_CON_MUX_MUX_CLKCMU_PERIC2_IP1			0x1144
#define CLK_CON_MUX_MUX_CLKCMU_HSI1_UFS_EMBD			0x1160

#define CLK_CON_DIV_CLKCMU_AUD_CPU				0x1804
#define CLK_CON_DIV_CLKCMU_AUD_BUS				0x1808
#define CLK_CON_DIV_CLKCMU_HSI0_BUS				0x1870
#define CLK_CON_DIV_DIV_CLKCMU_G3D_SWITCH			0x1868
#define CLK_CON_DIV_CLKCMU_HSI1_BUS				0x1880
#define CLK_CON_DIV_CLKCMU_G3D_BUS				0x1884
#define CLK_CON_DIV_CLKCMU_HSI1_PCIE				0x1888
#define CLK_CON_DIV_CLKCMU_HSI0_DPGTC				0x188c
#define CLK_CON_DIV_CLKCMU_HSI0_USB31DRD			0x1898
#define CLK_CON_DIV_CLKCMU_PERIC0_BUS				0x18c4
#define CLK_CON_DIV_CLKCMU_PERIC0_IP0				0x18c8
#define CLK_CON_DIV_CLKCMU_PERIC1_BUS				0x18cc
#define CLK_CON_DIV_CLKCMU_PERIC1_IP0				0x18d0
#define CLK_CON_DIV_DIV_CLKCMU_DPUF0				0x18e8
#define CLK_CON_DIV_DIV_CLKCMU_DPUF0_ALT			0x18ec
#define CLK_CON_DIV_CLKCMU_PERIC0_IP1				0x1908
#define CLK_CON_DIV_CLKCMU_PERIC1_IP1				0x190c
#define CLK_CON_DIV_CLKCMU_PERIC2_BUS				0x1910
#define CLK_CON_DIV_CLKCMU_PERIC2_IP0				0x1914
#define CLK_CON_DIV_CLKCMU_PERIC2_IP1				0x1918
#define CLK_CON_DIV_DIV_CLKCMU_DPUB				0x1938
#define CLK_CON_DIV_DIV_CLKCMU_DPUB_ALT				0x193c
#define CLK_CON_DIV_CLKCMU_HSI1_UFS_EMBD			0x194c

#define CLK_CON_GAT_GATE_CLKCMU_AUD_CPU				0x200c
#define CLK_CON_GAT_GATE_CLKCMU_AUD_BUS				0x2044
#define CLK_CON_GAT_GATE_CLKCMU_DPUF0				0x2060
#define CLK_CON_GAT_GATE_CLKCMU_DPUF0_BUS			0x2064
#define CLK_CON_GAT_GATE_CLKCMU_G3D_SWITCH			0x2074
#define CLK_CON_GAT_GATE_CLKCMU_HSI0_BUS			0x207c
#define CLK_CON_GAT_GATE_CLKCMU_HSI1_BUS			0x208c
#define CLK_CON_GAT_GATE_CLKCMU_DPUB				0x2090
#define CLK_CON_GAT_GATE_CLKCMU_HSI1_PCIE			0x2094
#define CLK_CON_GAT_GATE_CLKCMU_DPUB_BUS			0x2098
#define CLK_CON_GAT_GATE_CLKCMU_G3D_BUS				0x20f0
#define CLK_CON_GAT_GATE_CLKCMU_PERIC0_BUS			0x20cc
#define CLK_CON_GAT_GATE_CLKCMU_PERIC0_IP0			0x20d0
#define CLK_CON_GAT_GATE_CLKCMU_PERIC1_BUS			0x20d4
#define CLK_CON_GAT_GATE_CLKCMU_PERIC1_IP0			0x20d8
#define CLK_CON_GAT_GATE_CLKCMU_HSI0_DPGTC_CPY			0x20f4
#define CLK_CON_GAT_GATE_CLKCMU_HSI0_USB31DRD_CPY		0x20f8
#define CLK_CON_GAT_GATE_CLKCMU_HSI1_UFS_EMBD			0x2110
#define CLK_CON_GAT_GATE_CLKCMU_PERIC0_IP1			0x211c
#define CLK_CON_GAT_GATE_CLKCMU_PERIC1_IP1			0x2120
#define CLK_CON_GAT_GATE_CLKCMU_PERIC2_BUS			0x2124
#define CLK_CON_GAT_GATE_CLKCMU_PERIC2_IP0			0x2128
#define CLK_CON_GAT_GATE_CLKCMU_PERIC2_IP1			0x212c

static const unsigned long top_clk_regs[] __initconst = {
	PLL_LOCKTIME_PLL_G3D,
	PLL_LOCKTIME_PLL_SHARED0,
	PLL_LOCKTIME_PLL_SHARED1,
	PLL_LOCKTIME_PLL_SHARED2,
	PLL_LOCKTIME_PLL_SHARED3,
	PLL_LOCKTIME_PLL_SHARED4,
	PLL_LOCKTIME_PLL_SHARED_MIF,
	PLL_CON0_PLL_G3D,
	PLL_CON3_PLL_G3D,
	PLL_CON3_PLL_SHARED0,
	PLL_CON3_PLL_SHARED1,
	PLL_CON3_PLL_SHARED2,
	PLL_CON3_PLL_SHARED3,
	PLL_CON3_PLL_SHARED4,
	PLL_CON3_PLL_SHARED_MIF,
	CLK_CON_MUX_CLKCMU_DPUF0_BUS,
	CLK_CON_MUX_MUX_CLKCMU_AUD_CPU,
	CLK_CON_MUX_CLKCMU_DPUB_BUS,
	CLK_CON_MUX_CLKCMU_G3D_SHADER,
	CLK_CON_MUX_MUX_CLKCMU_DPUF0,
	CLK_CON_MUX_MUX_CLKCMU_DPUF0_ALT,
	CLK_CON_MUX_MUX_CLKCMU_AUD_BUS,
	CLK_CON_MUX_MUX_CLKCMU_HSI0_BUS,
	CLK_CON_MUX_MUX_CLKCMU_HSI1_BUS,
	CLK_CON_MUX_MUX_CLKCMU_HSI1_PCIE,
	CLK_CON_MUX_MUX_CLKCMU_DPUB,
	CLK_CON_MUX_MUX_CLKCMU_PERIC0_BUS,
	CLK_CON_MUX_MUX_CLKCMU_PERIC0_IP0,
	CLK_CON_MUX_MUX_CLKCMU_PERIC1_BUS,
	CLK_CON_MUX_MUX_CLKCMU_PERIC1_IP0,
	CLK_CON_MUX_MUX_CLKCMU_DPUB_ALT,
	CLK_CON_MUX_MUX_CLKCMU_G3D_BUS,
	CLK_CON_MUX_MUX_CLKCMU_G3D_SWITCH,
	CLK_CON_MUX_MUX_CLKCMU_HSI0_DPGTC,
	CLK_CON_MUX_MUX_CLKCMU_HSI0_USB31DRD,
	CLK_CON_MUX_MUX_CLKCMU_PERIC0_IP1,
	CLK_CON_MUX_MUX_CLKCMU_PERIC1_IP1,
	CLK_CON_MUX_MUX_CLKCMU_PERIC2_BUS,
	CLK_CON_MUX_MUX_CLKCMU_PERIC2_IP0,
	CLK_CON_MUX_MUX_CLKCMU_PERIC2_IP1,
	CLK_CON_MUX_MUX_CLKCMU_HSI1_UFS_EMBD,
	CLK_CON_DIV_CLKCMU_AUD_CPU,
	CLK_CON_DIV_CLKCMU_AUD_BUS,
	CLK_CON_DIV_DIV_CLKCMU_G3D_SWITCH,
	CLK_CON_DIV_CLKCMU_HSI0_BUS,
	CLK_CON_DIV_CLKCMU_HSI1_BUS,
	CLK_CON_DIV_CLKCMU_G3D_BUS,
	CLK_CON_DIV_CLKCMU_HSI1_PCIE,
	CLK_CON_DIV_CLKCMU_HSI0_DPGTC,
	CLK_CON_DIV_CLKCMU_HSI0_USB31DRD,
	CLK_CON_DIV_CLKCMU_PERIC0_BUS,
	CLK_CON_DIV_CLKCMU_PERIC0_IP0,
	CLK_CON_DIV_CLKCMU_PERIC1_BUS,
	CLK_CON_DIV_CLKCMU_PERIC1_IP0,
	CLK_CON_DIV_DIV_CLKCMU_DPUF0,
	CLK_CON_DIV_DIV_CLKCMU_DPUF0_ALT,
	CLK_CON_DIV_CLKCMU_PERIC0_IP1,
	CLK_CON_DIV_CLKCMU_PERIC1_IP1,
	CLK_CON_DIV_CLKCMU_PERIC2_BUS,
	CLK_CON_DIV_CLKCMU_PERIC2_IP0,
	CLK_CON_DIV_CLKCMU_PERIC2_IP1,
	CLK_CON_DIV_DIV_CLKCMU_DPUB,
	CLK_CON_DIV_DIV_CLKCMU_DPUB_ALT,
	CLK_CON_DIV_CLKCMU_HSI1_UFS_EMBD,
	CLK_CON_GAT_GATE_CLKCMU_AUD_CPU,
	CLK_CON_GAT_GATE_CLKCMU_AUD_BUS,
	CLK_CON_GAT_GATE_CLKCMU_DPUF0,
	CLK_CON_GAT_GATE_CLKCMU_DPUF0_BUS,
	CLK_CON_GAT_GATE_CLKCMU_G3D_SWITCH,
	CLK_CON_GAT_GATE_CLKCMU_HSI0_BUS,
	CLK_CON_GAT_GATE_CLKCMU_HSI1_BUS,
	CLK_CON_GAT_GATE_CLKCMU_DPUB,
	CLK_CON_GAT_GATE_CLKCMU_HSI1_PCIE,
	CLK_CON_GAT_GATE_CLKCMU_DPUB_BUS,
	CLK_CON_GAT_GATE_CLKCMU_PERIC0_BUS,
	CLK_CON_GAT_GATE_CLKCMU_PERIC0_IP0,
	CLK_CON_GAT_GATE_CLKCMU_PERIC1_BUS,
	CLK_CON_GAT_GATE_CLKCMU_PERIC1_IP0,
	CLK_CON_GAT_GATE_CLKCMU_G3D_BUS,
	CLK_CON_GAT_GATE_CLKCMU_HSI0_DPGTC_CPY,
	CLK_CON_GAT_GATE_CLKCMU_HSI0_USB31DRD_CPY,
	CLK_CON_GAT_GATE_CLKCMU_HSI1_UFS_EMBD,
	CLK_CON_GAT_GATE_CLKCMU_PERIC0_IP1,
	CLK_CON_GAT_GATE_CLKCMU_PERIC1_IP1,
	CLK_CON_GAT_GATE_CLKCMU_PERIC2_BUS,
	CLK_CON_GAT_GATE_CLKCMU_PERIC2_IP0,
	CLK_CON_GAT_GATE_CLKCMU_PERIC2_IP1,
};

static const struct samsung_pll_clock top_pll_clks[] __initconst = {
	PLL(pll_0822x, CLK_FOUT_G3D_PLL, "fout_g3d_pll", "oscclk",
	    PLL_LOCKTIME_PLL_G3D, PLL_CON3_PLL_G3D, NULL),
	PLL(pll_0822x, CLK_FOUT_SHARED0_PLL, "fout_shared0_pll", "oscclk",
	    PLL_LOCKTIME_PLL_SHARED0, PLL_CON3_PLL_SHARED0, NULL),
	PLL(pll_0822x, CLK_FOUT_SHARED1_PLL, "fout_shared1_pll", "oscclk",
	    PLL_LOCKTIME_PLL_SHARED1, PLL_CON3_PLL_SHARED1, NULL),
	PLL(pll_0822x, CLK_FOUT_SHARED2_PLL, "fout_shared2_pll", "oscclk",
	    PLL_LOCKTIME_PLL_SHARED2, PLL_CON3_PLL_SHARED2, NULL),
	PLL(pll_0822x, CLK_FOUT_SHARED3_PLL, "fout_shared3_pll", "oscclk",
	    PLL_LOCKTIME_PLL_SHARED3, PLL_CON3_PLL_SHARED3, NULL),
	PLL(pll_0822x, CLK_FOUT_SHARED4_PLL, "fout_shared4_pll", "oscclk",
	    PLL_LOCKTIME_PLL_SHARED4, PLL_CON3_PLL_SHARED4, NULL),
	PLL(pll_0822x, CLK_FOUT_SHARED_MIF_PLL, "fout_shared_mif_pll", "oscclk",
	    PLL_LOCKTIME_PLL_SHARED_MIF, PLL_CON3_PLL_SHARED_MIF, NULL),
};

static const struct samsung_fixed_factor_clock top_fixed_factor_clks[] __initconst = {
	FFACTOR(CLK_FOUT_SHARED0_DIV2, "fout_shared0_div2",
		"fout_shared0_pll", 1, 2, 0),
	FFACTOR(CLK_FOUT_SHARED1_DIV2, "fout_shared1_div2",
		"fout_shared1_pll", 1, 2, 0),
	FFACTOR(CLK_FOUT_SHARED2_DIV2, "fout_shared2_div2",
		"fout_shared2_pll", 1, 2, 0),
	FFACTOR(CLK_FOUT_SHARED4_DIV2, "fout_shared4_div2",
		"fout_shared4_pll", 1, 2, 0),
	FFACTOR(CLK_FOUT_SHARED_MIF_DIV2, "fout_shared_mif_div2",
		"fout_shared_mif_pll", 1, 2, 0),
	FFACTOR(CLK_DOUT_CMU_HSI1_PCIE, "dout_cmu_hsi1_pcie",
		"gout_cmu_hsi1_pcie", 1, 8, 0),
};

PNAME(mout_cmu_peric0_bus_p) = { "fout_shared0_div2", "fout_shared2_div2" };
PNAME(mout_cmu_peric_ip_p) = {
	"fout_shared0_div2", "fout_shared1_div2",
	"fout_shared2_div2", "fout_shared4_div2",
};
PNAME(mout_cmu_hsi0_bus_p) = { "fout_shared0_div2", "fout_shared2_div2" };
PNAME(mout_cmu_hsi_ip_p) = {
	"oscclk", "fout_shared0_div2",
	"fout_shared2_div2", "fout_shared4_div2",
};
PNAME(mout_cmu_hsi1_pcie_p) = { "oscclk", "fout_shared2_pll" };
PNAME(mout_cmu_dpu_p) = {
	"fout_shared3_pll", "fout_shared4_pll",
	"fout_shared0_div2", "fout_shared1_div2",
};
PNAME(mout_cmu_dpu_alt_p) = {
	"fout_shared4_pll", "fout_shared0_div2",
	"fout_shared1_div2", "fout_shared2_div2",
};
PNAME(mout_cmu_dpub_bus_p) = { "dout_cmu_dpub", "dout_cmu_dpub_alt" };
PNAME(mout_cmu_dpuf0_bus_p) = { "dout_cmu_dpuf0", "dout_cmu_dpuf0_alt" };
PNAME(mout_pll_g3d_p) = { "oscclk", "fout_g3d_pll" };
PNAME(mout_cmu_g3d_p) = {
	"fout_shared0_pll", "fout_shared1_pll",
	"fout_shared2_pll", "fout_shared3_pll",
	"fout_shared4_pll", "fout_shared0_div2",
	"fout_shared1_div2", "fout_shared_mif_div2",
};
PNAME(mout_cmu_g3d_shader_p) = { "mout_pll_g3d", "dout_cmu_g3d_switch" };
PNAME(mout_cmu_aud_cpu_p) = {
	"fout_shared0_pll", "fout_shared1_pll",
	"fout_shared2_pll", "fout_shared3_pll",
	"fout_shared4_pll", "fout_shared0_div2",
	"fout_shared1_div2", "fout_shared2_div2",
};
PNAME(mout_cmu_aud_bus_p) = {
	"fout_shared4_pll", "fout_shared0_div2",
	"fout_shared1_div2", "fout_shared2_div2",
};

static const struct samsung_mux_clock top_mux_clks[] __initconst = {
	MUX(CLK_MOUT_CMU_PERIC0_BUS, "mout_cmu_peric0_bus",
	    mout_cmu_peric0_bus_p, CLK_CON_MUX_MUX_CLKCMU_PERIC0_BUS, 0, 1),
	MUX(CLK_MOUT_CMU_PERIC0_IP0, "mout_cmu_peric0_ip0",
	    mout_cmu_peric_ip_p, CLK_CON_MUX_MUX_CLKCMU_PERIC0_IP0, 0, 2),
	MUX(CLK_MOUT_CMU_PERIC0_IP1, "mout_cmu_peric0_ip1",
	    mout_cmu_peric_ip_p, CLK_CON_MUX_MUX_CLKCMU_PERIC0_IP1, 0, 2),
	MUX(CLK_MOUT_CMU_PERIC1_BUS, "mout_cmu_peric1_bus",
	    mout_cmu_peric0_bus_p, CLK_CON_MUX_MUX_CLKCMU_PERIC1_BUS, 0, 1),
	MUX(CLK_MOUT_CMU_PERIC1_IP0, "mout_cmu_peric1_ip0",
	    mout_cmu_peric_ip_p, CLK_CON_MUX_MUX_CLKCMU_PERIC1_IP0, 0, 2),
	MUX(CLK_MOUT_CMU_PERIC1_IP1, "mout_cmu_peric1_ip1",
	    mout_cmu_peric_ip_p, CLK_CON_MUX_MUX_CLKCMU_PERIC1_IP1, 0, 2),
	MUX(CLK_MOUT_CMU_PERIC2_BUS, "mout_cmu_peric2_bus",
	    mout_cmu_peric0_bus_p, CLK_CON_MUX_MUX_CLKCMU_PERIC2_BUS, 0, 1),
	MUX(CLK_MOUT_CMU_PERIC2_IP0, "mout_cmu_peric2_ip0",
	    mout_cmu_peric_ip_p, CLK_CON_MUX_MUX_CLKCMU_PERIC2_IP0, 0, 2),
	MUX(CLK_MOUT_CMU_PERIC2_IP1, "mout_cmu_peric2_ip1",
	    mout_cmu_peric_ip_p, CLK_CON_MUX_MUX_CLKCMU_PERIC2_IP1, 0, 2),
	MUX(CLK_MOUT_CMU_HSI0_BUS, "mout_cmu_hsi0_bus",
	    mout_cmu_hsi0_bus_p, CLK_CON_MUX_MUX_CLKCMU_HSI0_BUS, 0, 1),
	MUX(CLK_MOUT_CMU_HSI0_USB31DRD, "mout_cmu_hsi0_usb31drd",
	    mout_cmu_hsi_ip_p, CLK_CON_MUX_MUX_CLKCMU_HSI0_USB31DRD, 0, 2),
	MUX(CLK_MOUT_CMU_HSI0_DPGTC, "mout_cmu_hsi0_dpgtc",
	    mout_cmu_hsi_ip_p, CLK_CON_MUX_MUX_CLKCMU_HSI0_DPGTC, 0, 2),
	MUX(CLK_MOUT_CMU_HSI1_BUS, "mout_cmu_hsi1_bus",
	    mout_cmu_peric_ip_p, CLK_CON_MUX_MUX_CLKCMU_HSI1_BUS, 0, 2),
	MUX(CLK_MOUT_CMU_HSI1_UFS_EMBD, "mout_cmu_hsi1_ufs_embd",
	    mout_cmu_hsi_ip_p, CLK_CON_MUX_MUX_CLKCMU_HSI1_UFS_EMBD, 0, 2),
	MUX(CLK_MOUT_CMU_HSI1_PCIE, "mout_cmu_hsi1_pcie",
	    mout_cmu_hsi1_pcie_p, CLK_CON_MUX_MUX_CLKCMU_HSI1_PCIE, 0, 1),
	MUX(CLK_MOUT_CMU_DPUB, "mout_cmu_dpub",
	    mout_cmu_dpu_p, CLK_CON_MUX_MUX_CLKCMU_DPUB, 0, 2),
	MUX(CLK_MOUT_CMU_DPUB_ALT, "mout_cmu_dpub_alt",
	    mout_cmu_dpu_alt_p, CLK_CON_MUX_MUX_CLKCMU_DPUB_ALT, 0, 2),
	MUX(CLK_MOUT_CMU_DPUF0, "mout_cmu_dpuf0",
	    mout_cmu_dpu_p, CLK_CON_MUX_MUX_CLKCMU_DPUF0, 0, 2),
	MUX(CLK_MOUT_CMU_DPUF0_ALT, "mout_cmu_dpuf0_alt",
	    mout_cmu_dpu_alt_p, CLK_CON_MUX_MUX_CLKCMU_DPUF0_ALT, 0, 2),
	MUX(CLK_MOUT_CMU_DPUB_BUS, "mout_cmu_dpub_bus",
	    mout_cmu_dpub_bus_p, CLK_CON_MUX_CLKCMU_DPUB_BUS, 0, 1),
	MUX(CLK_MOUT_CMU_DPUF0_BUS, "mout_cmu_dpuf0_bus",
	    mout_cmu_dpuf0_bus_p, CLK_CON_MUX_CLKCMU_DPUF0_BUS, 0, 1),
	MUX(CLK_MOUT_PLL_G3D, "mout_pll_g3d", mout_pll_g3d_p,
	    PLL_CON0_PLL_G3D, 4, 1),
	MUX(CLK_MOUT_CMU_G3D_BUS, "mout_cmu_g3d_bus", mout_cmu_g3d_p,
	    CLK_CON_MUX_MUX_CLKCMU_G3D_BUS, 0, 3),
	MUX(CLK_MOUT_CMU_G3D_SWITCH, "mout_cmu_g3d_switch", mout_cmu_g3d_p,
	    CLK_CON_MUX_MUX_CLKCMU_G3D_SWITCH, 0, 3),
	nMUX_F(CLK_MOUT_CMU_G3D_SHADER, "mout_cmu_g3d_shader",
	       mout_cmu_g3d_shader_p, CLK_CON_MUX_CLKCMU_G3D_SHADER, 0, 1,
	       CLK_SET_RATE_PARENT, 0),
	MUX(CLK_MOUT_CMU_AUD_CPU, "mout_cmu_aud_cpu", mout_cmu_aud_cpu_p,
	    CLK_CON_MUX_MUX_CLKCMU_AUD_CPU, 0, 3),
	MUX(CLK_MOUT_CMU_AUD_BUS, "mout_cmu_aud_bus", mout_cmu_aud_bus_p,
	    CLK_CON_MUX_MUX_CLKCMU_AUD_BUS, 0, 2),
};

static const struct samsung_gate_clock top_gate_clks[] __initconst = {
	/*
	 * PERIC0/PERIC1/HSI0/HSI1/G3D/DPUB/DPUF0 BUS and main feeds are held by
	 * their CMU bus clocks and active consumers. Keep unconsumed PERIC0 IP,
	 * HSI0 DPGTC, and modular UFS feeds critical until consumers manage them.
	 */
	GATE(CLK_GOUT_CMU_PERIC0_BUS, "gout_cmu_peric0_bus",
	     "mout_cmu_peric0_bus", CLK_CON_GAT_GATE_CLKCMU_PERIC0_BUS, 21,
	     CLK_SET_RATE_PARENT, 0),
	GATE(CLK_GOUT_CMU_PERIC0_IP0, "gout_cmu_peric0_ip0",
	     "mout_cmu_peric0_ip0", CLK_CON_GAT_GATE_CLKCMU_PERIC0_IP0, 21,
	     CLK_IS_CRITICAL | CLK_SET_RATE_PARENT, 0),
	GATE(CLK_GOUT_CMU_PERIC0_IP1, "gout_cmu_peric0_ip1",
	     "mout_cmu_peric0_ip1", CLK_CON_GAT_GATE_CLKCMU_PERIC0_IP1, 21,
	     CLK_IS_CRITICAL | CLK_SET_RATE_PARENT, 0),
	GATE(CLK_GOUT_CMU_PERIC1_BUS, "gout_cmu_peric1_bus",
	     "mout_cmu_peric1_bus", CLK_CON_GAT_GATE_CLKCMU_PERIC1_BUS, 21,
	     CLK_SET_RATE_PARENT, 0),
	GATE(CLK_GOUT_CMU_PERIC1_IP0, "gout_cmu_peric1_ip0",
	     "mout_cmu_peric1_ip0", CLK_CON_GAT_GATE_CLKCMU_PERIC1_IP0, 21,
	     CLK_SET_RATE_PARENT, 0),
	GATE(CLK_GOUT_CMU_PERIC1_IP1, "gout_cmu_peric1_ip1",
	     "mout_cmu_peric1_ip1", CLK_CON_GAT_GATE_CLKCMU_PERIC1_IP1, 21,
	     CLK_SET_RATE_PARENT, 0),
	GATE(CLK_GOUT_CMU_PERIC2_BUS, "gout_cmu_peric2_bus",
	     "mout_cmu_peric2_bus", CLK_CON_GAT_GATE_CLKCMU_PERIC2_BUS, 21,
	     CLK_SET_RATE_PARENT, 0),
	GATE(CLK_GOUT_CMU_PERIC2_IP0, "gout_cmu_peric2_ip0",
	     "mout_cmu_peric2_ip0", CLK_CON_GAT_GATE_CLKCMU_PERIC2_IP0, 21,
	     CLK_SET_RATE_PARENT, 0),
	GATE(CLK_GOUT_CMU_PERIC2_IP1, "gout_cmu_peric2_ip1",
	     "mout_cmu_peric2_ip1", CLK_CON_GAT_GATE_CLKCMU_PERIC2_IP1, 21,
	     CLK_SET_RATE_PARENT, 0),
	GATE(CLK_GOUT_CMU_HSI0_BUS, "gout_cmu_hsi0_bus",
	     "mout_cmu_hsi0_bus", CLK_CON_GAT_GATE_CLKCMU_HSI0_BUS, 21,
	     CLK_SET_RATE_PARENT, 0),
	GATE(CLK_GOUT_CMU_HSI0_USB31DRD, "gout_cmu_hsi0_usb31drd",
	     "mout_cmu_hsi0_usb31drd", CLK_CON_GAT_GATE_CLKCMU_HSI0_USB31DRD_CPY,
	     21, CLK_SET_RATE_PARENT, 0),
	GATE(CLK_GOUT_CMU_HSI0_DPGTC, "gout_cmu_hsi0_dpgtc",
	     "mout_cmu_hsi0_dpgtc", CLK_CON_GAT_GATE_CLKCMU_HSI0_DPGTC_CPY,
	     21, CLK_IS_CRITICAL | CLK_SET_RATE_PARENT, 0),
	GATE(CLK_GOUT_CMU_HSI1_BUS, "gout_cmu_hsi1_bus",
	     "mout_cmu_hsi1_bus", CLK_CON_GAT_GATE_CLKCMU_HSI1_BUS, 21,
	     CLK_SET_RATE_PARENT, 0),
	GATE(CLK_GOUT_CMU_HSI1_UFS_EMBD, "gout_cmu_hsi1_ufs_embd",
	     "mout_cmu_hsi1_ufs_embd", CLK_CON_GAT_GATE_CLKCMU_HSI1_UFS_EMBD,
	     21, CLK_IS_CRITICAL | CLK_SET_RATE_PARENT, 0),
	GATE(CLK_GOUT_CMU_HSI1_PCIE, "gout_cmu_hsi1_pcie",
	     "mout_cmu_hsi1_pcie", CLK_CON_GAT_GATE_CLKCMU_HSI1_PCIE,
	     21, CLK_SET_RATE_PARENT, 0),
	/* DPU main feeds are held by cmu_dpub/cmu_dpuf0 and simple-framebuffer; keep _ALT intact. */
	GATE(CLK_GOUT_CMU_DPUB, "gout_cmu_dpub",
	     "mout_cmu_dpub", CLK_CON_GAT_GATE_CLKCMU_DPUB, 21,
	     CLK_SET_RATE_PARENT, 0),
	GATE(CLK_GOUT_CMU_DPUB_BUS, "gout_cmu_dpub_bus",
	     "mout_cmu_dpub_alt", CLK_CON_GAT_GATE_CLKCMU_DPUB_BUS, 21,
	     CLK_SET_RATE_PARENT | CLK_IGNORE_UNUSED, 0),
	GATE(CLK_GOUT_CMU_DPUF0, "gout_cmu_dpuf0",
	     "mout_cmu_dpuf0", CLK_CON_GAT_GATE_CLKCMU_DPUF0, 21,
	     CLK_SET_RATE_PARENT, 0),
	GATE(CLK_GOUT_CMU_DPUF0_BUS, "gout_cmu_dpuf0_bus",
	     "mout_cmu_dpuf0_alt", CLK_CON_GAT_GATE_CLKCMU_DPUF0_BUS, 21,
	     CLK_SET_RATE_PARENT | CLK_IGNORE_UNUSED, 0),
	/* G3D BUS is held by cmu_g3d "bus"; SWITCH kept intact when PLL_G3D is active. */
	GATE(CLK_GOUT_CMU_G3D_BUS, "gout_cmu_g3d_bus", "mout_cmu_g3d_bus",
	     CLK_CON_GAT_GATE_CLKCMU_G3D_BUS, 21, CLK_SET_RATE_PARENT, 0),
	GATE(CLK_GOUT_CMU_G3D_SWITCH, "gout_cmu_g3d_switch",
	     "mout_cmu_g3d_switch", CLK_CON_GAT_GATE_CLKCMU_G3D_SWITCH, 21,
	     CLK_SET_RATE_PARENT | CLK_IGNORE_UNUSED, 0),
	GATE(CLK_GOUT_CMU_AUD_CPU, "gout_cmu_aud_cpu", "mout_cmu_aud_cpu",
	     CLK_CON_GAT_GATE_CLKCMU_AUD_CPU, 21,
	     CLK_SET_RATE_PARENT | CLK_IGNORE_UNUSED, 0),
	GATE(CLK_GOUT_CMU_AUD_BUS, "gout_cmu_aud_bus", "mout_cmu_aud_bus",
	     CLK_CON_GAT_GATE_CLKCMU_AUD_BUS, 21,
	     CLK_SET_RATE_PARENT | CLK_IGNORE_UNUSED, 0),
};

static const struct samsung_div_clock top_div_clks[] __initconst = {
	DIV(CLK_DOUT_CMU_PERIC0_BUS, "dout_cmu_peric0_bus",
	    "gout_cmu_peric0_bus", CLK_CON_DIV_CLKCMU_PERIC0_BUS, 0, 4),
	DIV(CLK_DOUT_CMU_PERIC0_IP0, "dout_cmu_peric0_ip0",
	    "gout_cmu_peric0_ip0", CLK_CON_DIV_CLKCMU_PERIC0_IP0, 0, 4),
	DIV(CLK_DOUT_CMU_PERIC0_IP1, "dout_cmu_peric0_ip1",
	    "gout_cmu_peric0_ip1", CLK_CON_DIV_CLKCMU_PERIC0_IP1, 0, 4),
	DIV(CLK_DOUT_CMU_PERIC1_BUS, "dout_cmu_peric1_bus",
	    "gout_cmu_peric1_bus", CLK_CON_DIV_CLKCMU_PERIC1_BUS, 0, 4),
	DIV(CLK_DOUT_CMU_PERIC1_IP0, "dout_cmu_peric1_ip0",
	    "gout_cmu_peric1_ip0", CLK_CON_DIV_CLKCMU_PERIC1_IP0, 0, 4),
	DIV(CLK_DOUT_CMU_PERIC1_IP1, "dout_cmu_peric1_ip1",
	    "gout_cmu_peric1_ip1", CLK_CON_DIV_CLKCMU_PERIC1_IP1, 0, 4),
	DIV(CLK_DOUT_CMU_PERIC2_BUS, "dout_cmu_peric2_bus",
	    "gout_cmu_peric2_bus", CLK_CON_DIV_CLKCMU_PERIC2_BUS, 0, 4),
	DIV(CLK_DOUT_CMU_PERIC2_IP0, "dout_cmu_peric2_ip0",
	    "gout_cmu_peric2_ip0", CLK_CON_DIV_CLKCMU_PERIC2_IP0, 0, 4),
	DIV(CLK_DOUT_CMU_PERIC2_IP1, "dout_cmu_peric2_ip1",
	    "gout_cmu_peric2_ip1", CLK_CON_DIV_CLKCMU_PERIC2_IP1, 0, 4),
	DIV(CLK_DOUT_CMU_HSI0_BUS, "dout_cmu_hsi0_bus",
	    "gout_cmu_hsi0_bus", CLK_CON_DIV_CLKCMU_HSI0_BUS, 0, 4),
	DIV(CLK_DOUT_CMU_HSI0_USB31DRD, "dout_cmu_hsi0_usb31drd",
	    "gout_cmu_hsi0_usb31drd", CLK_CON_DIV_CLKCMU_HSI0_USB31DRD, 0, 5),
	DIV(CLK_DOUT_CMU_HSI0_DPGTC, "dout_cmu_hsi0_dpgtc",
	    "gout_cmu_hsi0_dpgtc", CLK_CON_DIV_CLKCMU_HSI0_DPGTC, 0, 3),
	DIV(CLK_DOUT_CMU_HSI1_BUS, "dout_cmu_hsi1_bus",
	    "gout_cmu_hsi1_bus", CLK_CON_DIV_CLKCMU_HSI1_BUS, 0, 4),
	DIV(CLK_DOUT_CMU_HSI1_UFS_EMBD, "dout_cmu_hsi1_ufs_embd",
	    "gout_cmu_hsi1_ufs_embd", CLK_CON_DIV_CLKCMU_HSI1_UFS_EMBD, 0, 4),
	DIV(CLK_DOUT_CMU_DPUB, "dout_cmu_dpub",
	    "gout_cmu_dpub", CLK_CON_DIV_DIV_CLKCMU_DPUB, 0, 4),
	DIV(CLK_DOUT_CMU_DPUB_ALT, "dout_cmu_dpub_alt",
	    "gout_cmu_dpub_bus", CLK_CON_DIV_DIV_CLKCMU_DPUB_ALT, 0, 4),
	DIV(CLK_DOUT_CMU_DPUF0, "dout_cmu_dpuf0",
	    "gout_cmu_dpuf0", CLK_CON_DIV_DIV_CLKCMU_DPUF0, 0, 4),
	DIV(CLK_DOUT_CMU_DPUF0_ALT, "dout_cmu_dpuf0_alt",
	    "gout_cmu_dpuf0_bus", CLK_CON_DIV_DIV_CLKCMU_DPUF0_ALT, 0, 4),
	DIV(CLK_DOUT_CMU_G3D_SWITCH, "dout_cmu_g3d_switch",
	    "gout_cmu_g3d_switch", CLK_CON_DIV_DIV_CLKCMU_G3D_SWITCH, 0, 3),
	DIV(CLK_DOUT_CMU_G3D_BUS, "dout_cmu_g3d_bus",
	    "gout_cmu_g3d_bus", CLK_CON_DIV_CLKCMU_G3D_BUS, 0, 3),
	DIV(CLK_DOUT_CMU_AUD_CPU, "dout_cmu_aud_cpu",
	    "gout_cmu_aud_cpu", CLK_CON_DIV_CLKCMU_AUD_CPU, 0, 3),
	DIV(CLK_DOUT_CMU_AUD_BUS, "dout_cmu_aud_bus",
	    "gout_cmu_aud_bus", CLK_CON_DIV_CLKCMU_AUD_BUS, 0, 3),
};

#define TOP_NR_CLKS			(CLK_DOUT_CMU_AUD_BUS + 1)

static const struct samsung_cmu_info top_cmu_info __initconst = {
	.pll_clks		= top_pll_clks,
	.nr_pll_clks		= ARRAY_SIZE(top_pll_clks),
	.fixed_factor_clks	= top_fixed_factor_clks,
	.nr_fixed_factor_clks	= ARRAY_SIZE(top_fixed_factor_clks),
	.mux_clks		= top_mux_clks,
	.nr_mux_clks		= ARRAY_SIZE(top_mux_clks),
	.div_clks		= top_div_clks,
	.nr_div_clks		= ARRAY_SIZE(top_div_clks),
	.gate_clks		= top_gate_clks,
	.nr_gate_clks		= ARRAY_SIZE(top_gate_clks),
	.nr_clk_ids		= TOP_NR_CLKS,
	.clk_regs		= top_clk_regs,
	.nr_clk_regs		= ARRAY_SIZE(top_clk_regs),
};

static void __init exynos2100_cmu_top_init(struct device_node *np)
{
	exynos_arm64_register_cmu(NULL, np, &top_cmu_info);
}

CLK_OF_DECLARE(exynos2100_cmu_top, "samsung,exynos2100-cmu-top",
	       exynos2100_cmu_top_init);

/* ---- CMU_HSI0 (0x10a00000) ---------------------------------------------- */

#define PLL_CON0_MUX_CLKCMU_HSI0_BUS_USER			0x0600
#define PLL_CON0_MUX_CLKCMU_HSI0_DPGTC_USER			0x0610
#define PLL_CON0_MUX_CLKCMU_HSI0_USB31DRD_USER			0x0620
#define PLL_CON0_MUX_CLK_USB20PHY_USER				0x0660

#define CLK_CON_MUX_MUX_CLK_HSI0_BUS				0x1000
#define CLK_CON_MUX_MUX_CLK_HSI0_USB31DRD			0x1004

#define CLK_CON_DIV_DIV_CLK_HSI0_USB31DRD			0x1800

#define CLK_CON_GAT_HSI0_CMU_HSI0_PCLK				0x2000
#define CLK_CON_GAT_D_TZPC_HSI0_PCLK				0x200c
#define CLK_CON_GAT_LHM_AXI_P_HSI0_I_CLK			0x2010
#define CLK_CON_GAT_LHS_ACEL_D_HSI0_I_CLK			0x2014
#define CLK_CON_GAT_PPMU_HSI0_BUS1_ACLK				0x2018
#define CLK_CON_GAT_PPMU_HSI0_BUS1_PCLK				0x201c
#define CLK_CON_GAT_RSTNSYNC_CLK_HSI0_BUS_CLK			0x2020
#define CLK_CON_GAT_SYSMMU_USB_CLK_S2				0x2024
#define CLK_CON_GAT_SYSREG_HSI0_PCLK				0x2028
#define CLK_CON_GAT_USB31DRD_ACLK_PHYCTRL			0x202c
#define CLK_CON_GAT_USB31DRD_BUS_CLK_EARLY			0x2030
#define CLK_CON_GAT_USB31DRD_REF_CLK_40				0x2034
#define CLK_CON_GAT_USB31DRD_USBDPPHY_SCL_APB_PCLK		0x203c
#define CLK_CON_GAT_USB31DRD_USBPCS_APB_CLK			0x2040
#define CLK_CON_GAT_VGEN_LITE_HSI0_CLK				0x2044
#define CLK_CON_GAT_XIU_D1_HSI0_ACLK				0x205c

#define QCH_CON_SYSREG_HSI0_QCH					0x3034
#define QCH_CON_USB31DRD_QCH_APB				0x3038
#define QCH_CON_USB31DRD_QCH_PCS				0x303c
#define QCH_CON_USB31DRD_QCH_SLV_CTRL				0x3040
#define QCH_CON_USB31DRD_QCH_SLV_LINK				0x3044

static const unsigned long hsi0_clk_regs[] __initconst = {
	PLL_CON0_MUX_CLKCMU_HSI0_BUS_USER,
	PLL_CON0_MUX_CLKCMU_HSI0_DPGTC_USER,
	PLL_CON0_MUX_CLKCMU_HSI0_USB31DRD_USER,
	PLL_CON0_MUX_CLK_USB20PHY_USER,
	CLK_CON_MUX_MUX_CLK_HSI0_BUS,
	CLK_CON_MUX_MUX_CLK_HSI0_USB31DRD,
	CLK_CON_DIV_DIV_CLK_HSI0_USB31DRD,
	CLK_CON_GAT_HSI0_CMU_HSI0_PCLK,
	CLK_CON_GAT_D_TZPC_HSI0_PCLK,
	CLK_CON_GAT_LHM_AXI_P_HSI0_I_CLK,
	CLK_CON_GAT_LHS_ACEL_D_HSI0_I_CLK,
	CLK_CON_GAT_PPMU_HSI0_BUS1_ACLK,
	CLK_CON_GAT_PPMU_HSI0_BUS1_PCLK,
	CLK_CON_GAT_RSTNSYNC_CLK_HSI0_BUS_CLK,
	CLK_CON_GAT_SYSMMU_USB_CLK_S2,
	CLK_CON_GAT_SYSREG_HSI0_PCLK,
	CLK_CON_GAT_USB31DRD_ACLK_PHYCTRL,
	CLK_CON_GAT_USB31DRD_BUS_CLK_EARLY,
	CLK_CON_GAT_USB31DRD_REF_CLK_40,
	CLK_CON_GAT_USB31DRD_USBDPPHY_SCL_APB_PCLK,
	CLK_CON_GAT_USB31DRD_USBPCS_APB_CLK,
	CLK_CON_GAT_VGEN_LITE_HSI0_CLK,
	CLK_CON_GAT_XIU_D1_HSI0_ACLK,
};

static const unsigned long hsi0_qch_regs[] __initconst = {
	QCH_CON_SYSREG_HSI0_QCH,
	QCH_CON_USB31DRD_QCH_APB,
	QCH_CON_USB31DRD_QCH_PCS,
	QCH_CON_USB31DRD_QCH_SLV_CTRL,
	QCH_CON_USB31DRD_QCH_SLV_LINK,
};

static const struct samsung_fixed_rate_clock hsi0_fixed_clks[] __initconst = {
	FRATE(0, "usb20phy_clk", NULL, 0, 60000000),
};

PNAME(mout_hsi0_bus_user_p) = { "oscclk", "dout_cmu_hsi0_bus" };
PNAME(mout_hsi0_dpgtc_user_p) = { "oscclk", "dout_cmu_hsi0_dpgtc" };
PNAME(mout_hsi0_usb31drd_user_p) = { "oscclk", "dout_cmu_hsi0_usb31drd" };
PNAME(mout_hsi0_usb20phy_user_p) = { "oscclk", "usb20phy_clk" };
PNAME(mout_hsi0_bus_p) = { "mout_hsi0_bus_user", "oscclk" };
PNAME(mout_hsi0_usb31drd_p) = {
	"mout_hsi0_usb31drd_user", "oscclk", "dout_hsi0_usb31drd", "oscclk",
};

static const struct samsung_mux_clock hsi0_mux_clks[] __initconst = {
	MUX(CLK_MOUT_HSI0_BUS_USER, "mout_hsi0_bus_user", mout_hsi0_bus_user_p,
	    PLL_CON0_MUX_CLKCMU_HSI0_BUS_USER, 4, 1),
	MUX(CLK_MOUT_HSI0_DPGTC_USER, "mout_hsi0_dpgtc_user",
	    mout_hsi0_dpgtc_user_p, PLL_CON0_MUX_CLKCMU_HSI0_DPGTC_USER, 4, 1),
	MUX(CLK_MOUT_HSI0_USB31DRD_USER, "mout_hsi0_usb31drd_user",
	    mout_hsi0_usb31drd_user_p,
	    PLL_CON0_MUX_CLKCMU_HSI0_USB31DRD_USER, 4, 1),
	MUX(CLK_MOUT_HSI0_USB20PHY_USER, "mout_hsi0_usb20phy_user",
	    mout_hsi0_usb20phy_user_p, PLL_CON0_MUX_CLK_USB20PHY_USER, 4, 1),
	MUX(CLK_MOUT_HSI0_BUS, "mout_hsi0_bus", mout_hsi0_bus_p,
	    CLK_CON_MUX_MUX_CLK_HSI0_BUS, 0, 1),
	MUX(CLK_MOUT_HSI0_USB31DRD, "mout_hsi0_usb31drd", mout_hsi0_usb31drd_p,
	    CLK_CON_MUX_MUX_CLK_HSI0_USB31DRD, 0, 2),
};

static const struct samsung_fixed_factor_clock hsi0_fixed_factor_clks[] __initconst = {
	/* Vendor cal-if FIXEDFACTOR(DIV_CLK_HSI0_USB31DRD, MUX_CLK_USB20PHY_USER, 2) -> /3 */
	FFACTOR(CLK_DOUT_HSI0_USB31DRD, "dout_hsi0_usb31drd",
		"mout_hsi0_usb20phy_user", 1, 3, 0),
};

static const struct samsung_gate_clock hsi0_gate_clks[] __initconst = {
	GATE(CLK_GOUT_HSI0_CMU_PCLK, "gout_hsi0_cmu_pclk", "mout_hsi0_bus",
	     CLK_CON_GAT_HSI0_CMU_HSI0_PCLK, 21, CLK_IS_CRITICAL, 0),
	GATE(CLK_GOUT_HSI0_D_TZPC_PCLK, "gout_hsi0_d_tzpc_pclk",
	     "mout_hsi0_bus", CLK_CON_GAT_D_TZPC_HSI0_PCLK, 21,
	     CLK_IS_CRITICAL, 0),
	GATE(CLK_GOUT_HSI0_LHM_AXI_P, "gout_hsi0_lhm_axi_p", "mout_hsi0_bus",
	     CLK_CON_GAT_LHM_AXI_P_HSI0_I_CLK, 21, CLK_IS_CRITICAL, 0),
	GATE(CLK_GOUT_HSI0_LHS_ACEL_D, "gout_hsi0_lhs_acel_d", "mout_hsi0_bus",
	     CLK_CON_GAT_LHS_ACEL_D_HSI0_I_CLK, 21, CLK_IS_CRITICAL, 0),
	GATE(CLK_GOUT_HSI0_PPMU_BUS1_ACLK, "gout_hsi0_ppmu_bus1_aclk",
	     "mout_hsi0_bus", CLK_CON_GAT_PPMU_HSI0_BUS1_ACLK, 21,
	     CLK_IS_CRITICAL, 0),
	GATE(CLK_GOUT_HSI0_PPMU_BUS1_PCLK, "gout_hsi0_ppmu_bus1_pclk",
	     "mout_hsi0_bus", CLK_CON_GAT_PPMU_HSI0_BUS1_PCLK, 21,
	     CLK_IS_CRITICAL, 0),
	GATE(CLK_GOUT_HSI0_RSTNSYNC_BUS, "gout_hsi0_rstnsync_bus",
	     "mout_hsi0_bus", CLK_CON_GAT_RSTNSYNC_CLK_HSI0_BUS_CLK, 21,
	     CLK_IS_CRITICAL, 0),
	GATE(CLK_GOUT_HSI0_SYSMMU_USB_CLK_S2, "gout_hsi0_sysmmu_usb_clk_s2",
	     "mout_hsi0_bus", CLK_CON_GAT_SYSMMU_USB_CLK_S2, 21,
	     CLK_IS_CRITICAL, 0),
	GATE(CLK_GOUT_HSI0_SYSREG_PCLK, "gout_hsi0_sysreg_pclk",
	     "mout_hsi0_bus", CLK_CON_GAT_SYSREG_HSI0_PCLK, 21,
	     CLK_IS_CRITICAL, 0),
	GATE(CLK_GOUT_HSI0_VGEN_LITE_CLK, "gout_hsi0_vgen_lite_clk",
	     "mout_hsi0_bus", CLK_CON_GAT_VGEN_LITE_HSI0_CLK, 21,
	     CLK_IS_CRITICAL, 0),
	GATE(CLK_GOUT_HSI0_XIU_D1_ACLK, "gout_hsi0_xiu_d1_aclk",
	     "mout_hsi0_bus", CLK_CON_GAT_XIU_D1_HSI0_ACLK, 21,
	     CLK_IS_CRITICAL, 0),
	GATE(CLK_GOUT_HSI0_USB31DRD_ACLK_PHYCTRL,
	     "gout_hsi0_usb31drd_aclk_phyctrl", "mout_hsi0_bus",
	     CLK_CON_GAT_USB31DRD_ACLK_PHYCTRL, 21, CLK_SET_RATE_PARENT, 0),
	GATE(CLK_GOUT_HSI0_USB31DRD_BUS_CLK_EARLY,
	     "gout_hsi0_usb31drd_bus_clk_early", "mout_hsi0_bus",
	     CLK_CON_GAT_USB31DRD_BUS_CLK_EARLY, 21, CLK_SET_RATE_PARENT, 0),
	GATE(CLK_GOUT_HSI0_USB31DRD_REF_CLK_40,
	     "gout_hsi0_usb31drd_ref_clk_40", "mout_hsi0_usb31drd",
	     CLK_CON_GAT_USB31DRD_REF_CLK_40, 21, CLK_SET_RATE_PARENT, 0),
	GATE(CLK_GOUT_HSI0_USB31DRD_USBDPPHY_SCL_APB,
	     "gout_hsi0_usb31drd_usbdpphy_scl_apb", "mout_hsi0_bus",
	     CLK_CON_GAT_USB31DRD_USBDPPHY_SCL_APB_PCLK, 21,
	     CLK_SET_RATE_PARENT, 0),
	GATE(CLK_GOUT_HSI0_USB31DRD_USBPCS_APB_CLK,
	     "gout_hsi0_usb31drd_usbpcs_apb_clk", "mout_hsi0_bus",
	     CLK_CON_GAT_USB31DRD_USBPCS_APB_CLK, 21, CLK_SET_RATE_PARENT, 0),
};

#define HSI0_NR_CLKS		(CLK_DOUT_HSI0_USB31DRD + 1)

static const struct samsung_cmu_info hsi0_cmu_info __initconst = {
	.mux_clks		= hsi0_mux_clks,
	.nr_mux_clks		= ARRAY_SIZE(hsi0_mux_clks),
	.gate_clks		= hsi0_gate_clks,
	.nr_gate_clks		= ARRAY_SIZE(hsi0_gate_clks),
	.fixed_clks		= hsi0_fixed_clks,
	.nr_fixed_clks		= ARRAY_SIZE(hsi0_fixed_clks),
	.fixed_factor_clks	= hsi0_fixed_factor_clks,
	.nr_fixed_factor_clks	= ARRAY_SIZE(hsi0_fixed_factor_clks),
	.nr_clk_ids		= HSI0_NR_CLKS,
	.clk_regs		= hsi0_clk_regs,
	.nr_clk_regs		= ARRAY_SIZE(hsi0_clk_regs),
	.clk_name		= "bus",
};

/* ---- CMU_HSI1 (0x11000000) ---------------------------------------------- */

#define PLL_CON0_MUX_CLKCMU_HSI1_BUS_USER			0x0600
#define PLL_CON0_MUX_CLKCMU_HSI1_UFS_EMBD_USER			0x0640

#define CLK_CON_GAT_D_TZPC_HSI1_PCLK				0x2008
#define CLK_CON_GAT_GPIO_HSI1_PCLK				0x200c
#define CLK_CON_GAT_LHM_AXI_P_HSI1_I_CLK			0x2014
#define CLK_CON_GAT_LHS_ACEL_D_HSI1_I_CLK			0x2018
#define CLK_CON_GAT_PPMU_HSI1_ACLK				0x205c
#define CLK_CON_GAT_PPMU_HSI1_PCLK				0x2060
#define CLK_CON_GAT_RSTNSYNC_CLK_HSI1_BUS_CLK			0x2064
#define CLK_CON_GAT_SYSREG_HSI1_PCLK				0x2070
#define CLK_CON_GAT_RSTNSYNC_CLK_HSI1_OSCCLK_CLK		0x2074
#define CLK_CON_GAT_RSTNSYNC_CLK_HSI1_UFS_EMBD_CLK		0x2080
#define CLK_CON_GAT_UFS_EMBD_I_ACLK				0x2084
#define CLK_CON_GAT_UFS_EMBD_I_CLK_UNIPRO			0x2088
#define CLK_CON_GAT_VGEN_LITE_HSI1_CLK				0x208c
#define CLK_CON_GAT_XIU_D_HSI1_ACLK				0x2090
#define CLK_CON_GAT_XIU_P_HSI1_ACLK				0x2094
#define CLK_CON_GAT_UFS_EMBD_I_FMP_CLK				0x2098

#define QCH_CON_GPIO_HSI1_QCH					0x3028
#define QCH_CON_SYSREG_HSI1_QCH					0x3074
#define QCH_CON_UFS_EMBD_QCH_FMP				0x3098
#define QCH_CON_UFS_EMBD_QCH					0x309c

static const unsigned long hsi1_clk_regs[] __initconst = {
	PLL_CON0_MUX_CLKCMU_HSI1_BUS_USER,
	PLL_CON0_MUX_CLKCMU_HSI1_UFS_EMBD_USER,
	CLK_CON_GAT_D_TZPC_HSI1_PCLK,
	CLK_CON_GAT_GPIO_HSI1_PCLK,
	CLK_CON_GAT_LHM_AXI_P_HSI1_I_CLK,
	CLK_CON_GAT_LHS_ACEL_D_HSI1_I_CLK,
	CLK_CON_GAT_PPMU_HSI1_ACLK,
	CLK_CON_GAT_PPMU_HSI1_PCLK,
	CLK_CON_GAT_RSTNSYNC_CLK_HSI1_BUS_CLK,
	CLK_CON_GAT_SYSREG_HSI1_PCLK,
	CLK_CON_GAT_RSTNSYNC_CLK_HSI1_OSCCLK_CLK,
	CLK_CON_GAT_RSTNSYNC_CLK_HSI1_UFS_EMBD_CLK,
	CLK_CON_GAT_UFS_EMBD_I_ACLK,
	CLK_CON_GAT_UFS_EMBD_I_CLK_UNIPRO,
	CLK_CON_GAT_VGEN_LITE_HSI1_CLK,
	CLK_CON_GAT_XIU_D_HSI1_ACLK,
	CLK_CON_GAT_XIU_P_HSI1_ACLK,
	CLK_CON_GAT_UFS_EMBD_I_FMP_CLK,
};

static const unsigned long hsi1_qch_regs[] __initconst = {
	QCH_CON_GPIO_HSI1_QCH,
	QCH_CON_SYSREG_HSI1_QCH,
	QCH_CON_UFS_EMBD_QCH_FMP,
	QCH_CON_UFS_EMBD_QCH,
};

PNAME(mout_hsi1_bus_user_p) = { "oscclk", "dout_cmu_hsi1_bus" };
PNAME(mout_hsi1_ufs_embd_user_p) = { "oscclk", "dout_cmu_hsi1_ufs_embd" };

static const struct samsung_mux_clock hsi1_mux_clks[] __initconst = {
	MUX(CLK_MOUT_HSI1_BUS_USER, "mout_hsi1_bus_user", mout_hsi1_bus_user_p,
	    PLL_CON0_MUX_CLKCMU_HSI1_BUS_USER, 4, 1),
	MUX(CLK_MOUT_HSI1_UFS_EMBD_USER, "mout_hsi1_ufs_embd_user",
	    mout_hsi1_ufs_embd_user_p, PLL_CON0_MUX_CLKCMU_HSI1_UFS_EMBD_USER,
	    4, 1),
};

static const struct samsung_gate_clock hsi1_gate_clks[] __initconst = {
	GATE(CLK_GOUT_HSI1_D_TZPC_PCLK, "gout_hsi1_d_tzpc_pclk",
	     "mout_hsi1_bus_user", CLK_CON_GAT_D_TZPC_HSI1_PCLK, 21,
	     CLK_IS_CRITICAL, 0),
	GATE(CLK_GOUT_HSI1_GPIO_PCLK, "gout_hsi1_gpio_pclk",
	     "mout_hsi1_bus_user", CLK_CON_GAT_GPIO_HSI1_PCLK, 21, 0, 0),
	GATE(CLK_GOUT_HSI1_LHM_AXI_P, "gout_hsi1_lhm_axi_p",
	     "mout_hsi1_bus_user", CLK_CON_GAT_LHM_AXI_P_HSI1_I_CLK, 21,
	     CLK_IS_CRITICAL, 0),
	GATE(CLK_GOUT_HSI1_LHS_ACEL_D, "gout_hsi1_lhs_acel_d",
	     "mout_hsi1_bus_user", CLK_CON_GAT_LHS_ACEL_D_HSI1_I_CLK, 21,
	     CLK_IS_CRITICAL, 0),
	GATE(CLK_GOUT_HSI1_PPMU_ACLK, "gout_hsi1_ppmu_aclk",
	     "mout_hsi1_bus_user", CLK_CON_GAT_PPMU_HSI1_ACLK, 21,
	     CLK_IS_CRITICAL, 0),
	GATE(CLK_GOUT_HSI1_PPMU_PCLK, "gout_hsi1_ppmu_pclk",
	     "mout_hsi1_bus_user", CLK_CON_GAT_PPMU_HSI1_PCLK, 21,
	     CLK_IS_CRITICAL, 0),
	GATE(CLK_GOUT_HSI1_RSTNSYNC_BUS, "gout_hsi1_rstnsync_bus",
	     "mout_hsi1_bus_user", CLK_CON_GAT_RSTNSYNC_CLK_HSI1_BUS_CLK, 21,
	     CLK_IS_CRITICAL, 0),
	GATE(CLK_GOUT_HSI1_SYSREG_PCLK, "gout_hsi1_sysreg_pclk",
	     "mout_hsi1_bus_user", CLK_CON_GAT_SYSREG_HSI1_PCLK, 21,
	     CLK_IS_CRITICAL, 0),
	GATE(CLK_GOUT_HSI1_RSTNSYNC_OSCCLK, "gout_hsi1_rstnsync_oscclk",
	     "oscclk", CLK_CON_GAT_RSTNSYNC_CLK_HSI1_OSCCLK_CLK, 21,
	     CLK_IS_CRITICAL, 0),
	GATE(CLK_GOUT_HSI1_RSTNSYNC_UFS_EMBD, "gout_hsi1_rstnsync_ufs_embd",
	     "mout_hsi1_ufs_embd_user",
	     CLK_CON_GAT_RSTNSYNC_CLK_HSI1_UFS_EMBD_CLK, 21,
	     CLK_IS_CRITICAL | CLK_SET_RATE_PARENT, 0),
	GATE(CLK_GOUT_HSI1_UFS_EMBD_ACLK, "gout_hsi1_ufs_embd_aclk",
	     "mout_hsi1_bus_user", CLK_CON_GAT_UFS_EMBD_I_ACLK, 21,
	     CLK_IS_CRITICAL | CLK_SET_RATE_PARENT, 0),
	GATE(CLK_GOUT_HSI1_UFS_EMBD_CLK_UNIPRO, "gout_hsi1_ufs_embd_clk_unipro",
	     "mout_hsi1_ufs_embd_user", CLK_CON_GAT_UFS_EMBD_I_CLK_UNIPRO, 21,
	     CLK_IS_CRITICAL | CLK_SET_RATE_PARENT, 0),
	GATE(CLK_GOUT_HSI1_UFS_EMBD_FMP_CLK, "gout_hsi1_ufs_embd_fmp_clk",
	     "mout_hsi1_bus_user", CLK_CON_GAT_UFS_EMBD_I_FMP_CLK, 21,
	     CLK_IS_CRITICAL | CLK_SET_RATE_PARENT, 0),
	GATE(CLK_GOUT_HSI1_VGEN_LITE_CLK, "gout_hsi1_vgen_lite_clk",
	     "mout_hsi1_bus_user", CLK_CON_GAT_VGEN_LITE_HSI1_CLK, 21,
	     CLK_IS_CRITICAL, 0),
	GATE(CLK_GOUT_HSI1_XIU_D_ACLK, "gout_hsi1_xiu_d_aclk",
	     "mout_hsi1_bus_user", CLK_CON_GAT_XIU_D_HSI1_ACLK, 21,
	     CLK_IS_CRITICAL, 0),
	GATE(CLK_GOUT_HSI1_XIU_P_ACLK, "gout_hsi1_xiu_p_aclk",
	     "mout_hsi1_bus_user", CLK_CON_GAT_XIU_P_HSI1_ACLK, 21,
	     CLK_IS_CRITICAL, 0),
};

#define HSI1_NR_CLKS		(CLK_GOUT_HSI1_XIU_P_ACLK + 1)

static const struct samsung_cmu_info hsi1_cmu_info __initconst = {
	.mux_clks		= hsi1_mux_clks,
	.nr_mux_clks		= ARRAY_SIZE(hsi1_mux_clks),
	.gate_clks		= hsi1_gate_clks,
	.nr_gate_clks		= ARRAY_SIZE(hsi1_gate_clks),
	.nr_clk_ids		= HSI1_NR_CLKS,
	.clk_regs		= hsi1_clk_regs,
	.nr_clk_regs		= ARRAY_SIZE(hsi1_clk_regs),
	.clk_name		= "bus",
};

/* ---- CMU_PERIC0 (0x10400000) -------------------------------------------- */

#define PLL_CON0_MUX_CLKCMU_PERIC0_BUS_USER			0x0600
#define PLL_CON1_MUX_CLKCMU_PERIC0_BUS_USER			0x0604
#define PLL_CON0_MUX_CLKCMU_PERIC0_IP1_USER			0x0610
#define PLL_CON1_MUX_CLKCMU_PERIC0_IP1_USER			0x0614
#define PLL_CON0_MUX_CLKCMU_PERIC0_IP0_USER			0x0620
#define PLL_CON1_MUX_CLKCMU_PERIC0_IP0_USER			0x0624

#define CLK_CON_MUX_MUX_CLK_PERIC0_USI00_USI			0x1004
#define CLK_CON_MUX_MUX_CLK_PERIC0_USI01_USI			0x1008
#define CLK_CON_MUX_MUX_CLK_PERIC0_USI02_USI			0x100c
#define CLK_CON_MUX_MUX_CLK_PERIC0_USI03_USI			0x1010
#define CLK_CON_MUX_MUX_CLK_PERIC0_USI04_USI			0x1014
#define CLK_CON_MUX_MUX_CLK_PERIC0_USI05_USI			0x1018
#define CLK_CON_MUX_MUX_CLK_PERIC0_USI_I2C			0x1028

#define CLK_CON_DIV_DIV_CLK_PERIC0_USI00_USI			0x1804
#define CLK_CON_DIV_DIV_CLK_PERIC0_USI01_USI			0x1808
#define CLK_CON_DIV_DIV_CLK_PERIC0_USI02_USI			0x180c
#define CLK_CON_DIV_DIV_CLK_PERIC0_USI03_USI			0x1810
#define CLK_CON_DIV_DIV_CLK_PERIC0_USI04_USI			0x1814
#define CLK_CON_DIV_DIV_CLK_PERIC0_USI05_USI			0x1818
#define CLK_CON_DIV_DIV_CLK_PERIC0_USI_I2C			0x1828

#define CLK_CON_GAT_PERIC0_CMU_PERIC0_PCLK			0x2004
#define CLK_CON_GAT_PERIC0_GPIO_PCLK				0x2010
#define CLK_CON_GAT_PERIC0_LHM_AXI_P_I_CLK			0x2014
#define CLK_CON_GAT_PERIC0_TOP0_IPCLK_10			0x2018
#define CLK_CON_GAT_PERIC0_TOP0_IPCLK_11			0x201c
#define CLK_CON_GAT_PERIC0_TOP0_IPCLK_12			0x2020
#define CLK_CON_GAT_PERIC0_TOP0_IPCLK_13			0x2024
#define CLK_CON_GAT_PERIC0_TOP0_IPCLK_14			0x2028
#define CLK_CON_GAT_PERIC0_TOP0_IPCLK_15			0x202c
#define CLK_CON_GAT_PERIC0_TOP0_IPCLK_5				0x2034
#define CLK_CON_GAT_PERIC0_TOP0_IPCLK_6				0x2038
#define CLK_CON_GAT_PERIC0_TOP0_IPCLK_7				0x203c
#define CLK_CON_GAT_PERIC0_TOP0_IPCLK_8				0x2040
#define CLK_CON_GAT_PERIC0_TOP0_IPCLK_9				0x2044
#define CLK_CON_GAT_PERIC0_TOP0_PCLK_10				0x2048
#define CLK_CON_GAT_PERIC0_TOP0_PCLK_11				0x204c
#define CLK_CON_GAT_PERIC0_TOP0_PCLK_12				0x2050
#define CLK_CON_GAT_PERIC0_TOP0_PCLK_13				0x2054
#define CLK_CON_GAT_PERIC0_TOP0_PCLK_14				0x2058
#define CLK_CON_GAT_PERIC0_TOP0_PCLK_15				0x205c
#define CLK_CON_GAT_PERIC0_TOP0_PCLK_5				0x2064
#define CLK_CON_GAT_PERIC0_TOP0_PCLK_6				0x2068
#define CLK_CON_GAT_PERIC0_TOP0_PCLK_7				0x206c
#define CLK_CON_GAT_PERIC0_TOP0_PCLK_8				0x2070
#define CLK_CON_GAT_PERIC0_TOP0_PCLK_9				0x2074
#define CLK_CON_GAT_RSTNSYNC_PERIC0_BUSP			0x20b4
#define CLK_CON_GAT_RSTNSYNC_PERIC0_USI00_USI			0x20bc
#define CLK_CON_GAT_RSTNSYNC_PERIC0_USI01_USI			0x20c0
#define CLK_CON_GAT_RSTNSYNC_PERIC0_USI02_USI			0x20c4
#define CLK_CON_GAT_RSTNSYNC_PERIC0_USI03_USI			0x20c8
#define CLK_CON_GAT_RSTNSYNC_PERIC0_USI04_USI			0x20cc
#define CLK_CON_GAT_RSTNSYNC_PERIC0_USI05_USI			0x20d0
#define CLK_CON_GAT_RSTNSYNC_PERIC0_USI_I2C			0x20e0
#define CLK_CON_GAT_SYSREG_PERIC0_PCLK				0x20e4

#define QCH_CON_GPIO_PERIC0_QCH				0x3008
#define QCH_CON_PERIC0_TOP0_QCH_USI00_I2C			0x3018
#define QCH_CON_PERIC0_TOP0_QCH_USI00_USI			0x301c
#define QCH_CON_PERIC0_TOP0_QCH_USI01_I2C			0x3020
#define QCH_CON_PERIC0_TOP0_QCH_USI01_USI			0x3024
#define QCH_CON_PERIC0_TOP0_QCH_USI02_I2C			0x3028
#define QCH_CON_PERIC0_TOP0_QCH_USI02_USI			0x302c
#define QCH_CON_PERIC0_TOP0_QCH_USI03_I2C			0x3030
#define QCH_CON_PERIC0_TOP0_QCH_USI03_USI			0x3034
#define QCH_CON_PERIC0_TOP0_QCH_USI04_I2C			0x3038
#define QCH_CON_PERIC0_TOP0_QCH_USI04_USI			0x303c
#define QCH_CON_PERIC0_TOP0_QCH_USI05_USI			0x3040

#define QCH_ENABLE						BIT(0)
#define QCH_CLOCK_REQ						BIT(1)

static const unsigned long peric0_clk_regs[] __initconst = {
	PLL_CON0_MUX_CLKCMU_PERIC0_BUS_USER,
	PLL_CON1_MUX_CLKCMU_PERIC0_BUS_USER,
	PLL_CON0_MUX_CLKCMU_PERIC0_IP1_USER,
	PLL_CON1_MUX_CLKCMU_PERIC0_IP1_USER,
	PLL_CON0_MUX_CLKCMU_PERIC0_IP0_USER,
	PLL_CON1_MUX_CLKCMU_PERIC0_IP0_USER,
	CLK_CON_MUX_MUX_CLK_PERIC0_USI00_USI,
	CLK_CON_MUX_MUX_CLK_PERIC0_USI01_USI,
	CLK_CON_MUX_MUX_CLK_PERIC0_USI02_USI,
	CLK_CON_MUX_MUX_CLK_PERIC0_USI03_USI,
	CLK_CON_MUX_MUX_CLK_PERIC0_USI04_USI,
	CLK_CON_MUX_MUX_CLK_PERIC0_USI05_USI,
	CLK_CON_MUX_MUX_CLK_PERIC0_USI_I2C,
	CLK_CON_DIV_DIV_CLK_PERIC0_USI00_USI,
	CLK_CON_DIV_DIV_CLK_PERIC0_USI01_USI,
	CLK_CON_DIV_DIV_CLK_PERIC0_USI02_USI,
	CLK_CON_DIV_DIV_CLK_PERIC0_USI03_USI,
	CLK_CON_DIV_DIV_CLK_PERIC0_USI04_USI,
	CLK_CON_DIV_DIV_CLK_PERIC0_USI05_USI,
	CLK_CON_DIV_DIV_CLK_PERIC0_USI_I2C,
	CLK_CON_GAT_PERIC0_CMU_PERIC0_PCLK,
	CLK_CON_GAT_PERIC0_GPIO_PCLK,
	CLK_CON_GAT_PERIC0_LHM_AXI_P_I_CLK,
	CLK_CON_GAT_PERIC0_TOP0_IPCLK_10,
	CLK_CON_GAT_PERIC0_TOP0_IPCLK_11,
	CLK_CON_GAT_PERIC0_TOP0_IPCLK_12,
	CLK_CON_GAT_PERIC0_TOP0_IPCLK_13,
	CLK_CON_GAT_PERIC0_TOP0_IPCLK_14,
	CLK_CON_GAT_PERIC0_TOP0_IPCLK_15,
	CLK_CON_GAT_PERIC0_TOP0_IPCLK_5,
	CLK_CON_GAT_PERIC0_TOP0_IPCLK_6,
	CLK_CON_GAT_PERIC0_TOP0_IPCLK_7,
	CLK_CON_GAT_PERIC0_TOP0_IPCLK_8,
	CLK_CON_GAT_PERIC0_TOP0_IPCLK_9,
	CLK_CON_GAT_PERIC0_TOP0_PCLK_10,
	CLK_CON_GAT_PERIC0_TOP0_PCLK_11,
	CLK_CON_GAT_PERIC0_TOP0_PCLK_12,
	CLK_CON_GAT_PERIC0_TOP0_PCLK_13,
	CLK_CON_GAT_PERIC0_TOP0_PCLK_14,
	CLK_CON_GAT_PERIC0_TOP0_PCLK_15,
	CLK_CON_GAT_PERIC0_TOP0_PCLK_5,
	CLK_CON_GAT_PERIC0_TOP0_PCLK_6,
	CLK_CON_GAT_PERIC0_TOP0_PCLK_7,
	CLK_CON_GAT_PERIC0_TOP0_PCLK_8,
	CLK_CON_GAT_PERIC0_TOP0_PCLK_9,
	CLK_CON_GAT_RSTNSYNC_PERIC0_BUSP,
	CLK_CON_GAT_RSTNSYNC_PERIC0_USI00_USI,
	CLK_CON_GAT_RSTNSYNC_PERIC0_USI01_USI,
	CLK_CON_GAT_RSTNSYNC_PERIC0_USI02_USI,
	CLK_CON_GAT_RSTNSYNC_PERIC0_USI03_USI,
	CLK_CON_GAT_RSTNSYNC_PERIC0_USI04_USI,
	CLK_CON_GAT_RSTNSYNC_PERIC0_USI05_USI,
	CLK_CON_GAT_RSTNSYNC_PERIC0_USI_I2C,
	CLK_CON_GAT_SYSREG_PERIC0_PCLK,
};

static const unsigned long peric0_qch_regs[] __initconst = {
	QCH_CON_GPIO_PERIC0_QCH,
	QCH_CON_PERIC0_TOP0_QCH_USI00_I2C,
	QCH_CON_PERIC0_TOP0_QCH_USI00_USI,
	QCH_CON_PERIC0_TOP0_QCH_USI01_I2C,
	QCH_CON_PERIC0_TOP0_QCH_USI01_USI,
	QCH_CON_PERIC0_TOP0_QCH_USI02_I2C,
	QCH_CON_PERIC0_TOP0_QCH_USI02_USI,
	QCH_CON_PERIC0_TOP0_QCH_USI03_I2C,
	QCH_CON_PERIC0_TOP0_QCH_USI03_USI,
	QCH_CON_PERIC0_TOP0_QCH_USI04_I2C,
	QCH_CON_PERIC0_TOP0_QCH_USI04_USI,
	QCH_CON_PERIC0_TOP0_QCH_USI05_USI,
};

PNAME(mout_peric0_bus_user_p) = { "oscclk", "dout_cmu_peric0_bus" };
PNAME(mout_peric0_ip0_user_p) = { "oscclk", "dout_cmu_peric0_ip0" };
PNAME(mout_peric0_ip1_user_p) = { "oscclk", "dout_cmu_peric0_ip1" };
PNAME(mout_peric0_usi_p) = {
	"oscclk",
	"mout_peric0_ip0_user",
	"mout_peric0_ip1_user",
	"oscclk",
};

static const struct samsung_mux_clock peric0_mux_clks[] __initconst = {
	MUX(CLK_MOUT_PERIC0_BUS_USER, "mout_peric0_bus_user",
	    mout_peric0_bus_user_p, PLL_CON0_MUX_CLKCMU_PERIC0_BUS_USER, 4, 1),
	MUX(CLK_MOUT_PERIC0_IP0_USER, "mout_peric0_ip0_user",
	    mout_peric0_ip0_user_p, PLL_CON0_MUX_CLKCMU_PERIC0_IP0_USER, 4, 1),
	MUX(CLK_MOUT_PERIC0_IP1_USER, "mout_peric0_ip1_user",
	    mout_peric0_ip1_user_p, PLL_CON0_MUX_CLKCMU_PERIC0_IP1_USER, 4, 1),
	MUX(CLK_MOUT_PERIC0_USI_I2C, "mout_peric0_usi_i2c", mout_peric0_usi_p,
	    CLK_CON_MUX_MUX_CLK_PERIC0_USI_I2C, 0, 2),
	MUX(CLK_MOUT_PERIC0_USI00, "mout_peric0_usi00", mout_peric0_usi_p,
	    CLK_CON_MUX_MUX_CLK_PERIC0_USI00_USI, 0, 2),
	MUX(CLK_MOUT_PERIC0_USI01, "mout_peric0_usi01", mout_peric0_usi_p,
	    CLK_CON_MUX_MUX_CLK_PERIC0_USI01_USI, 0, 2),
	MUX(CLK_MOUT_PERIC0_USI02, "mout_peric0_usi02", mout_peric0_usi_p,
	    CLK_CON_MUX_MUX_CLK_PERIC0_USI02_USI, 0, 2),
	MUX(CLK_MOUT_PERIC0_USI03, "mout_peric0_usi03", mout_peric0_usi_p,
	    CLK_CON_MUX_MUX_CLK_PERIC0_USI03_USI, 0, 2),
	MUX(CLK_MOUT_PERIC0_USI04, "mout_peric0_usi04", mout_peric0_usi_p,
	    CLK_CON_MUX_MUX_CLK_PERIC0_USI04_USI, 0, 2),
	MUX(CLK_MOUT_PERIC0_USI05, "mout_peric0_usi05", mout_peric0_usi_p,
	    CLK_CON_MUX_MUX_CLK_PERIC0_USI05_USI, 0, 2),
};

static const struct samsung_div_clock peric0_div_clks[] __initconst = {
	DIV(CLK_DOUT_PERIC0_USI_I2C, "dout_peric0_usi_i2c",
	    "mout_peric0_usi_i2c", CLK_CON_DIV_DIV_CLK_PERIC0_USI_I2C, 0, 4),
	DIV(CLK_DOUT_PERIC0_USI00, "dout_peric0_usi00", "mout_peric0_usi00",
	    CLK_CON_DIV_DIV_CLK_PERIC0_USI00_USI, 0, 7),
	DIV(CLK_DOUT_PERIC0_USI01, "dout_peric0_usi01", "mout_peric0_usi01",
	    CLK_CON_DIV_DIV_CLK_PERIC0_USI01_USI, 0, 7),
	DIV(CLK_DOUT_PERIC0_USI02, "dout_peric0_usi02", "mout_peric0_usi02",
	    CLK_CON_DIV_DIV_CLK_PERIC0_USI02_USI, 0, 7),
	DIV(CLK_DOUT_PERIC0_USI03, "dout_peric0_usi03", "mout_peric0_usi03",
	    CLK_CON_DIV_DIV_CLK_PERIC0_USI03_USI, 0, 7),
	DIV(CLK_DOUT_PERIC0_USI04, "dout_peric0_usi04", "mout_peric0_usi04",
	    CLK_CON_DIV_DIV_CLK_PERIC0_USI04_USI, 0, 7),
	DIV(CLK_DOUT_PERIC0_USI05, "dout_peric0_usi05", "mout_peric0_usi05",
	    CLK_CON_DIV_DIV_CLK_PERIC0_USI05_USI, 0, 7),
};

static const struct samsung_gate_clock peric0_gate_clks[] __initconst = {
	GATE(CLK_GOUT_PERIC0_BUSP, "gout_peric0_busp", "mout_peric0_bus_user",
	     CLK_CON_GAT_RSTNSYNC_PERIC0_BUSP, 21, CLK_IS_CRITICAL, 0),
	GATE(CLK_GOUT_PERIC0_RSTNSYNC_USI_I2C, "gout_peric0_rstnsync_usi_i2c",
	     "dout_peric0_usi_i2c", CLK_CON_GAT_RSTNSYNC_PERIC0_USI_I2C, 21,
	     CLK_SET_RATE_PARENT | CLK_IGNORE_UNUSED, 0),
	GATE(CLK_GOUT_PERIC0_RSTNSYNC_USI00, "gout_peric0_rstnsync_usi00",
	     "dout_peric0_usi00", CLK_CON_GAT_RSTNSYNC_PERIC0_USI00_USI, 21,
	     CLK_SET_RATE_PARENT | CLK_IGNORE_UNUSED, 0),
	GATE(CLK_GOUT_PERIC0_RSTNSYNC_USI01, "gout_peric0_rstnsync_usi01",
	     "dout_peric0_usi01", CLK_CON_GAT_RSTNSYNC_PERIC0_USI01_USI, 21,
	     CLK_SET_RATE_PARENT | CLK_IGNORE_UNUSED, 0),
	GATE(CLK_GOUT_PERIC0_RSTNSYNC_USI02, "gout_peric0_rstnsync_usi02",
	     "dout_peric0_usi02", CLK_CON_GAT_RSTNSYNC_PERIC0_USI02_USI, 21,
	     CLK_SET_RATE_PARENT | CLK_IGNORE_UNUSED, 0),
	GATE(CLK_GOUT_PERIC0_RSTNSYNC_USI03, "gout_peric0_rstnsync_usi03",
	     "dout_peric0_usi03", CLK_CON_GAT_RSTNSYNC_PERIC0_USI03_USI, 21,
	     CLK_SET_RATE_PARENT | CLK_IGNORE_UNUSED, 0),
	GATE(CLK_GOUT_PERIC0_RSTNSYNC_USI04, "gout_peric0_rstnsync_usi04",
	     "dout_peric0_usi04", CLK_CON_GAT_RSTNSYNC_PERIC0_USI04_USI, 21,
	     CLK_SET_RATE_PARENT | CLK_IGNORE_UNUSED, 0),
	GATE(CLK_GOUT_PERIC0_RSTNSYNC_USI05, "gout_peric0_rstnsync_usi05",
	     "dout_peric0_usi05", CLK_CON_GAT_RSTNSYNC_PERIC0_USI05_USI, 21,
	     CLK_SET_RATE_PARENT | CLK_IGNORE_UNUSED, 0),

	GATE(CLK_GOUT_PERIC0_USI00_PCLK, "gout_peric0_usi00_pclk",
	     "mout_peric0_bus_user", CLK_CON_GAT_PERIC0_TOP0_PCLK_5, 21, 0, 0),
	GATE(CLK_GOUT_PERIC0_USI00_IPCLK, "gout_peric0_usi00_ipclk",
	     "gout_peric0_rstnsync_usi00", CLK_CON_GAT_PERIC0_TOP0_IPCLK_5, 21,
	     CLK_SET_RATE_PARENT, 0),
	GATE(CLK_GOUT_PERIC0_USI00_I2C_PCLK, "gout_peric0_usi00_i2c_pclk",
	     "mout_peric0_bus_user", CLK_CON_GAT_PERIC0_TOP0_PCLK_6, 21, 0, 0),
	GATE(CLK_GOUT_PERIC0_USI00_I2C_IPCLK, "gout_peric0_usi00_i2c_ipclk",
	     "gout_peric0_rstnsync_usi_i2c", CLK_CON_GAT_PERIC0_TOP0_IPCLK_6,
	     21, CLK_SET_RATE_PARENT, 0),

	GATE(CLK_GOUT_PERIC0_USI01_PCLK, "gout_peric0_usi01_pclk",
	     "mout_peric0_bus_user", CLK_CON_GAT_PERIC0_TOP0_PCLK_7, 21,
	     CLK_IS_CRITICAL, 0),
	GATE(CLK_GOUT_PERIC0_USI01_IPCLK, "gout_peric0_usi01_ipclk",
	     "gout_peric0_rstnsync_usi01", CLK_CON_GAT_PERIC0_TOP0_IPCLK_7, 21,
	     CLK_IS_CRITICAL | CLK_SET_RATE_PARENT, 0),
	GATE(CLK_GOUT_PERIC0_USI01_I2C_PCLK, "gout_peric0_usi01_i2c_pclk",
	     "mout_peric0_bus_user", CLK_CON_GAT_PERIC0_TOP0_PCLK_8, 21, 0, 0),
	GATE(CLK_GOUT_PERIC0_USI01_I2C_IPCLK, "gout_peric0_usi01_i2c_ipclk",
	     "gout_peric0_rstnsync_usi_i2c", CLK_CON_GAT_PERIC0_TOP0_IPCLK_8,
	     21, CLK_SET_RATE_PARENT, 0),

	GATE(CLK_GOUT_PERIC0_USI02_PCLK, "gout_peric0_usi02_pclk",
	     "mout_peric0_bus_user", CLK_CON_GAT_PERIC0_TOP0_PCLK_9, 21, 0, 0),
	GATE(CLK_GOUT_PERIC0_USI02_IPCLK, "gout_peric0_usi02_ipclk",
	     "gout_peric0_rstnsync_usi02", CLK_CON_GAT_PERIC0_TOP0_IPCLK_9, 21,
	     CLK_SET_RATE_PARENT, 0),
	GATE(CLK_GOUT_PERIC0_USI02_I2C_PCLK, "gout_peric0_usi02_i2c_pclk",
	     "mout_peric0_bus_user", CLK_CON_GAT_PERIC0_TOP0_PCLK_10, 21, 0, 0),
	GATE(CLK_GOUT_PERIC0_USI02_I2C_IPCLK, "gout_peric0_usi02_i2c_ipclk",
	     "gout_peric0_rstnsync_usi_i2c", CLK_CON_GAT_PERIC0_TOP0_IPCLK_10,
	     21, CLK_SET_RATE_PARENT, 0),

	GATE(CLK_GOUT_PERIC0_USI03_PCLK, "gout_peric0_usi03_pclk",
	     "mout_peric0_bus_user", CLK_CON_GAT_PERIC0_TOP0_PCLK_11, 21, 0, 0),
	GATE(CLK_GOUT_PERIC0_USI03_IPCLK, "gout_peric0_usi03_ipclk",
	     "gout_peric0_rstnsync_usi03", CLK_CON_GAT_PERIC0_TOP0_IPCLK_11,
	     21, CLK_SET_RATE_PARENT, 0),
	GATE(CLK_GOUT_PERIC0_USI03_I2C_PCLK, "gout_peric0_usi03_i2c_pclk",
	     "mout_peric0_bus_user", CLK_CON_GAT_PERIC0_TOP0_PCLK_12, 21, 0, 0),
	GATE(CLK_GOUT_PERIC0_USI03_I2C_IPCLK, "gout_peric0_usi03_i2c_ipclk",
	     "gout_peric0_rstnsync_usi_i2c", CLK_CON_GAT_PERIC0_TOP0_IPCLK_12,
	     21, CLK_SET_RATE_PARENT, 0),

	GATE(CLK_GOUT_PERIC0_USI04_PCLK, "gout_peric0_usi04_pclk",
	     "mout_peric0_bus_user", CLK_CON_GAT_PERIC0_TOP0_PCLK_13, 21, 0, 0),
	GATE(CLK_GOUT_PERIC0_USI04_IPCLK, "gout_peric0_usi04_ipclk",
	     "gout_peric0_rstnsync_usi04", CLK_CON_GAT_PERIC0_TOP0_IPCLK_13,
	     21, CLK_SET_RATE_PARENT, 0),
	GATE(CLK_GOUT_PERIC0_USI04_I2C_PCLK, "gout_peric0_usi04_i2c_pclk",
	     "mout_peric0_bus_user", CLK_CON_GAT_PERIC0_TOP0_PCLK_14, 21, 0, 0),
	GATE(CLK_GOUT_PERIC0_USI04_I2C_IPCLK, "gout_peric0_usi04_i2c_ipclk",
	     "gout_peric0_rstnsync_usi_i2c", CLK_CON_GAT_PERIC0_TOP0_IPCLK_14,
	     21, CLK_SET_RATE_PARENT, 0),

	GATE(CLK_GOUT_PERIC0_USI05_PCLK, "gout_peric0_usi05_pclk",
	     "mout_peric0_bus_user", CLK_CON_GAT_PERIC0_TOP0_PCLK_15, 21, 0, 0),
	GATE(CLK_GOUT_PERIC0_USI05_IPCLK, "gout_peric0_usi05_ipclk",
	     "gout_peric0_rstnsync_usi05", CLK_CON_GAT_PERIC0_TOP0_IPCLK_15,
	     21, CLK_SET_RATE_PARENT, 0),
	GATE(CLK_GOUT_PERIC0_CMU_PCLK, "gout_peric0_cmu_pclk",
	     "mout_peric0_bus_user", CLK_CON_GAT_PERIC0_CMU_PERIC0_PCLK, 21,
	     CLK_IS_CRITICAL, 0),
	GATE(CLK_GOUT_PERIC0_GPIO_PCLK, "gout_peric0_gpio_pclk",
	     "mout_peric0_bus_user", CLK_CON_GAT_PERIC0_GPIO_PCLK, 21, 0, 0),
	GATE(CLK_GOUT_PERIC0_LHM_AXI_P, "gout_peric0_lhm_axi_p",
	     "mout_peric0_bus_user", CLK_CON_GAT_PERIC0_LHM_AXI_P_I_CLK, 21,
	     CLK_IS_CRITICAL, 0),
	GATE(CLK_GOUT_PERIC0_SYSREG_PCLK, "gout_peric0_sysreg_pclk",
	     "mout_peric0_bus_user", CLK_CON_GAT_SYSREG_PERIC0_PCLK, 21,
	     CLK_IS_CRITICAL, 0),
};

#define PERIC0_NR_CLKS		(CLK_GOUT_PERIC0_SYSREG_PCLK + 1)

static const struct samsung_cmu_info peric0_cmu_info __initconst = {
	.mux_clks		= peric0_mux_clks,
	.nr_mux_clks		= ARRAY_SIZE(peric0_mux_clks),
	.div_clks		= peric0_div_clks,
	.nr_div_clks		= ARRAY_SIZE(peric0_div_clks),
	.gate_clks		= peric0_gate_clks,
	.nr_gate_clks		= ARRAY_SIZE(peric0_gate_clks),
	.nr_clk_ids		= PERIC0_NR_CLKS,
	.clk_regs		= peric0_clk_regs,
	.nr_clk_regs		= ARRAY_SIZE(peric0_clk_regs),
	.clk_name		= "bus",
};

/* ---- CMU_G3D (0x18400000) ----------------------------------------------- */

#define PLL_CON0_MUX_CLKCMU_EMBEDDED_G3D_SHADER_USER		0x0600
#define PLL_CON0_MUX_CLKCMU_G3D_SHADER_USER			0x0610
#define PLL_CON0_MUX_CLKCMU_G3D_BUS_USER			0x0620
#define PLL_CON0_MUX_CLKCMU_EMBEDDED_G3D_BUSD_USER		0x0630

#define CLK_CON_MUX_MUX_CLK_G3D_BUS				0x1000
#define CLK_CON_MUX_MUX_CLK_G3D_SHADER_STR			0x1004

#define CLK_CON_DIV_CLK_G3D_ADD_CH_CLK				0x1800
#define CLK_CON_DIV_DIV_CLK_G3D_SHADER				0x1804
#define CLK_CON_DIV_DIV_CLK_G3D_BUSP				0x1808
#define CLK_CON_DIV_DIV_CLK_G3D_BUSD				0x180c

#define CLK_CON_GAT_CLK_BLK_G3D_UID_GPU_IPCLKPORT_CLK		0x2008
#define CLK_CON_GAT_CLK_BLK_G3D_UID_G3D_CMU_G3D_IPCLKPORT_PCLK	0x200c
#define CLK_CON_GAT_CLK_BLK_G3D_UID_GPU_IPCLKPORT_CLK_COREGROUP	0x2010
#define CLK_CON_GAT_CLK_BLK_G3D_UID_GPU_IPCLKPORT_CLK_STACKS	0x2018
#define CLK_CON_GAT_CLK_BLK_G3D_UID_RSTNSYNC_CLK_G3D_OSCCLK	0x201c
#define CLK_CON_GAT_GOUT_BLK_G3D_UID_D_TZPC_G3D_PCLK		0x202c
#define CLK_CON_GAT_GOUT_BLK_G3D_UID_GRAY2BIN_G3D_CLK		0x2030
#define CLK_CON_GAT_GOUT_BLK_G3D_UID_LHM_AXI_P_G3D_I_CLK	0x2034
#define CLK_CON_GAT_GOUT_BLK_G3D_UID_LHM_AXI_P_INT_G3D_I_CLK	0x2038
#define CLK_CON_GAT_GOUT_BLK_G3D_UID_LHS_AXI_P_INT_G3D_I_CLK	0x203c
#define CLK_CON_GAT_GOUT_BLK_G3D_UID_RSTNSYNC_CLK_G3D_BUSD	0x2044
#define CLK_CON_GAT_GOUT_BLK_G3D_UID_RSTNSYNC_CLK_G3D_BUSP	0x2048
#define CLK_CON_GAT_GOUT_BLK_G3D_UID_SYSREG_G3D_PCLK		0x204c
#define CLK_CON_GAT_GOUT_BLK_G3D_UID_VGEN_LITE_G3D_CLK		0x2050

#define QCH_CON_ASB_G3D_QCH_LH_D0_G3D				0x3024
#define QCH_CON_ASB_G3D_QCH_LH_D1_G3D				0x3028
#define QCH_CON_ASB_G3D_QCH_LH_D2_G3D				0x302c
#define QCH_CON_ASB_G3D_QCH_LH_D3_G3D				0x3030
#define QCH_CON_D_TZPC_G3D_QCH					0x3038
#define QCH_CON_G3D_CMU_G3D_QCH					0x303c
#define QCH_CON_GPU_QCH						0x3040
#define QCH_CON_LHM_AXI_P_G3D_QCH				0x3044
#define QCH_CON_LHM_AXI_P_INT_G3D_QCH				0x3048
#define QCH_CON_LHS_AXI_P_INT_G3D_QCH				0x304c
#define QCH_CON_SYSREG_G3D_QCH					0x3058
#define QCH_CON_VGEN_LITE_G3D_QCH				0x305c

static const unsigned long g3d_clk_regs[] __initconst = {
	PLL_CON0_MUX_CLKCMU_EMBEDDED_G3D_SHADER_USER,
	PLL_CON0_MUX_CLKCMU_G3D_SHADER_USER,
	PLL_CON0_MUX_CLKCMU_G3D_BUS_USER,
	PLL_CON0_MUX_CLKCMU_EMBEDDED_G3D_BUSD_USER,
	CLK_CON_MUX_MUX_CLK_G3D_BUS,
	CLK_CON_MUX_MUX_CLK_G3D_SHADER_STR,
	CLK_CON_DIV_CLK_G3D_ADD_CH_CLK,
	CLK_CON_DIV_DIV_CLK_G3D_SHADER,
	CLK_CON_DIV_DIV_CLK_G3D_BUSP,
	CLK_CON_DIV_DIV_CLK_G3D_BUSD,
	CLK_CON_GAT_CLK_BLK_G3D_UID_GPU_IPCLKPORT_CLK,
	CLK_CON_GAT_CLK_BLK_G3D_UID_G3D_CMU_G3D_IPCLKPORT_PCLK,
	CLK_CON_GAT_CLK_BLK_G3D_UID_GPU_IPCLKPORT_CLK_COREGROUP,
	CLK_CON_GAT_CLK_BLK_G3D_UID_GPU_IPCLKPORT_CLK_STACKS,
	CLK_CON_GAT_CLK_BLK_G3D_UID_RSTNSYNC_CLK_G3D_OSCCLK,
	CLK_CON_GAT_GOUT_BLK_G3D_UID_D_TZPC_G3D_PCLK,
	CLK_CON_GAT_GOUT_BLK_G3D_UID_GRAY2BIN_G3D_CLK,
	CLK_CON_GAT_GOUT_BLK_G3D_UID_LHM_AXI_P_G3D_I_CLK,
	CLK_CON_GAT_GOUT_BLK_G3D_UID_LHM_AXI_P_INT_G3D_I_CLK,
	CLK_CON_GAT_GOUT_BLK_G3D_UID_LHS_AXI_P_INT_G3D_I_CLK,
	CLK_CON_GAT_GOUT_BLK_G3D_UID_RSTNSYNC_CLK_G3D_BUSD,
	CLK_CON_GAT_GOUT_BLK_G3D_UID_RSTNSYNC_CLK_G3D_BUSP,
	CLK_CON_GAT_GOUT_BLK_G3D_UID_SYSREG_G3D_PCLK,
	CLK_CON_GAT_GOUT_BLK_G3D_UID_VGEN_LITE_G3D_CLK,
};

static const unsigned long g3d_qch_regs[] __initconst = {
	QCH_CON_ASB_G3D_QCH_LH_D0_G3D,
	QCH_CON_ASB_G3D_QCH_LH_D1_G3D,
	QCH_CON_ASB_G3D_QCH_LH_D2_G3D,
	QCH_CON_ASB_G3D_QCH_LH_D3_G3D,
	QCH_CON_D_TZPC_G3D_QCH,
	QCH_CON_G3D_CMU_G3D_QCH,
	QCH_CON_GPU_QCH,
	QCH_CON_LHM_AXI_P_G3D_QCH,
	QCH_CON_LHM_AXI_P_INT_G3D_QCH,
	QCH_CON_LHS_AXI_P_INT_G3D_QCH,
	QCH_CON_SYSREG_G3D_QCH,
	QCH_CON_VGEN_LITE_G3D_QCH,
};

PNAME(mout_g3d_embedded_shader_user_p) = { "oscclk", "dout_g3d_shader" };
PNAME(mout_g3d_shader_user_p) = { "oscclk", "mout_cmu_g3d_shader" };
PNAME(mout_g3d_bus_user_p) = { "oscclk", "dout_cmu_g3d_bus" };
PNAME(mout_g3d_embedded_busd_user_p) = { "oscclk", "dout_g3d_busd" };
PNAME(mout_g3d_bus_p) = { "mout_g3d_shader_str", "mout_g3d_bus_user" };

static const struct samsung_mux_clock g3d_mux_clks[] __initconst = {
	MUX_F(CLK_MOUT_G3D_EMBEDDED_SHADER_USER, "mout_embedded_g3d_shader_user",
	      mout_g3d_embedded_shader_user_p,
	      PLL_CON0_MUX_CLKCMU_EMBEDDED_G3D_SHADER_USER, 4, 1,
	      CLK_SET_RATE_PARENT, 0),
	MUX_F(CLK_MOUT_G3D_SHADER_USER, "mout_g3d_shader_user",
	      mout_g3d_shader_user_p, PLL_CON0_MUX_CLKCMU_G3D_SHADER_USER,
	      4, 1, CLK_SET_RATE_PARENT, 0),
	MUX(CLK_MOUT_G3D_BUS_USER, "mout_g3d_bus_user",
	    mout_g3d_bus_user_p, PLL_CON0_MUX_CLKCMU_G3D_BUS_USER, 4, 1),
	MUX(CLK_MOUT_G3D_EMBEDDED_BUSD_USER, "mout_embedded_g3d_busd_user",
	    mout_g3d_embedded_busd_user_p,
	    PLL_CON0_MUX_CLKCMU_EMBEDDED_G3D_BUSD_USER, 4, 1),
	MUX(CLK_MOUT_G3D_BUS, "mout_g3d_bus", mout_g3d_bus_p,
	    CLK_CON_MUX_MUX_CLK_G3D_BUS, 0, 1),
};

/* Stretcher/CLKDIVSTEP hardware ratios are fixed 1:1 in software; ADD_CH is /12. */
static const struct samsung_fixed_factor_clock g3d_fixed_factor_clks[] __initconst = {
	FFACTOR(CLK_MOUT_G3D_SHADER_STR, "mout_g3d_shader_str",
		"mout_g3d_shader_user", 1, 1, CLK_SET_RATE_PARENT),
	FFACTOR(CLK_DOUT_G3D_SHADER, "dout_g3d_shader",
		"mout_g3d_shader_str", 1, 1, CLK_SET_RATE_PARENT),
	FFACTOR(CLK_DOUT_G3D_BUSD, "dout_g3d_busd",
		"mout_g3d_bus", 1, 1, 0),
	FFACTOR(CLK_DOUT_G3D_ADD_CH_CLK, "dout_g3d_add_ch_clk",
		"oscclk", 1, 12, 0),
};

static const struct samsung_div_clock g3d_div_clks[] __initconst = {
	DIV(CLK_DOUT_G3D_BUSP, "dout_g3d_busp", "mout_g3d_bus",
	    CLK_CON_DIV_DIV_CLK_G3D_BUSP, 0, 3),
};

static const struct samsung_gate_clock g3d_gate_clks[] __initconst = {
	GATE(CLK_GOUT_G3D_CMU_PCLK, "gout_g3d_cmu_pclk", "dout_g3d_busp",
	     CLK_CON_GAT_CLK_BLK_G3D_UID_G3D_CMU_G3D_IPCLKPORT_PCLK, 21,
	     CLK_IS_CRITICAL, 0),
	GATE(CLK_GOUT_G3D_RSTNSYNC_OSCCLK, "gout_g3d_rstnsync_oscclk",
	     "oscclk", CLK_CON_GAT_CLK_BLK_G3D_UID_RSTNSYNC_CLK_G3D_OSCCLK, 21,
	     CLK_IS_CRITICAL, 0),
	GATE(CLK_GOUT_G3D_D_TZPC_PCLK, "gout_g3d_d_tzpc_pclk", "dout_g3d_busp",
	     CLK_CON_GAT_GOUT_BLK_G3D_UID_D_TZPC_G3D_PCLK, 21,
	     CLK_IS_CRITICAL, 0),
	GATE(CLK_GOUT_G3D_GRAY2BIN_CLK, "gout_g3d_gray2bin_clk",
	     "mout_embedded_g3d_busd_user",
	     CLK_CON_GAT_GOUT_BLK_G3D_UID_GRAY2BIN_G3D_CLK, 21,
	     CLK_IS_CRITICAL, 0),
	GATE(CLK_GOUT_G3D_LHM_AXI_P_I_CLK, "gout_g3d_lhm_axi_p_i_clk",
	     "dout_g3d_busp", CLK_CON_GAT_GOUT_BLK_G3D_UID_LHM_AXI_P_G3D_I_CLK,
	     21, CLK_IS_CRITICAL, 0),
	GATE(CLK_GOUT_G3D_LHM_AXI_P_INT_I_CLK, "gout_g3d_lhm_axi_p_int_i_clk",
	     "mout_embedded_g3d_busd_user",
	     CLK_CON_GAT_GOUT_BLK_G3D_UID_LHM_AXI_P_INT_G3D_I_CLK, 21,
	     CLK_IS_CRITICAL, 0),
	GATE(CLK_GOUT_G3D_LHS_AXI_P_INT_I_CLK, "gout_g3d_lhs_axi_p_int_i_clk",
	     "dout_g3d_busp",
	     CLK_CON_GAT_GOUT_BLK_G3D_UID_LHS_AXI_P_INT_G3D_I_CLK, 21,
	     CLK_IS_CRITICAL, 0),
	GATE(CLK_GOUT_G3D_RSTNSYNC_BUSD, "gout_g3d_rstnsync_busd",
	     "mout_embedded_g3d_busd_user",
	     CLK_CON_GAT_GOUT_BLK_G3D_UID_RSTNSYNC_CLK_G3D_BUSD, 21,
	     CLK_IS_CRITICAL, 0),
	GATE(CLK_GOUT_G3D_RSTNSYNC_BUSP, "gout_g3d_rstnsync_busp",
	     "dout_g3d_busp",
	     CLK_CON_GAT_GOUT_BLK_G3D_UID_RSTNSYNC_CLK_G3D_BUSP, 21,
	     CLK_IS_CRITICAL, 0),
	GATE(CLK_GOUT_G3D_SYSREG_PCLK, "gout_g3d_sysreg_pclk", "dout_g3d_busp",
	     CLK_CON_GAT_GOUT_BLK_G3D_UID_SYSREG_G3D_PCLK, 21,
	     CLK_IS_CRITICAL, 0),
	GATE(CLK_GOUT_G3D_VGEN_LITE_CLK, "gout_g3d_vgen_lite_clk",
	     "dout_g3d_busp", CLK_CON_GAT_GOUT_BLK_G3D_UID_VGEN_LITE_G3D_CLK,
	     21, CLK_IS_CRITICAL, 0),
	/* GPU IP gates are held by gpu@18500000 (panfrost) from stage 1 onwards. */
	GATE(CLK_GOUT_G3D_GPU_CLK, "gout_g3d_gpu_clk",
	     "mout_embedded_g3d_busd_user",
	     CLK_CON_GAT_CLK_BLK_G3D_UID_GPU_IPCLKPORT_CLK, 21,
	     CLK_SET_RATE_PARENT, 0),
	GATE(CLK_GOUT_G3D_GPU_CLK_COREGROUP, "gout_g3d_gpu_clk_coregroup",
	     "mout_embedded_g3d_busd_user",
	     CLK_CON_GAT_CLK_BLK_G3D_UID_GPU_IPCLKPORT_CLK_COREGROUP, 21,
	     CLK_SET_RATE_PARENT, 0),
	GATE(CLK_GOUT_G3D_GPU_CLK_STACKS, "gout_g3d_gpu_clk_stacks",
	     "mout_embedded_g3d_shader_user",
	     CLK_CON_GAT_CLK_BLK_G3D_UID_GPU_IPCLKPORT_CLK_STACKS, 21,
	     CLK_SET_RATE_PARENT, 0),
};

#define G3D_NR_CLKS		(CLK_GOUT_G3D_GPU_CLK_STACKS + 1)

static const struct samsung_cmu_info g3d_cmu_info __initconst = {
	.mux_clks		= g3d_mux_clks,
	.nr_mux_clks		= ARRAY_SIZE(g3d_mux_clks),
	.div_clks		= g3d_div_clks,
	.nr_div_clks		= ARRAY_SIZE(g3d_div_clks),
	.fixed_factor_clks	= g3d_fixed_factor_clks,
	.nr_fixed_factor_clks	= ARRAY_SIZE(g3d_fixed_factor_clks),
	.gate_clks		= g3d_gate_clks,
	.nr_gate_clks		= ARRAY_SIZE(g3d_gate_clks),
	.nr_clk_ids		= G3D_NR_CLKS,
	.clk_regs		= g3d_clk_regs,
	.nr_clk_regs		= ARRAY_SIZE(g3d_clk_regs),
	.clk_name		= "bus",
};

/* ---- CMU_DPUB (0x19e00000) ---------------------------------------------- */

#define PLL_CON0_MUX_CLKCMU_DPUB_BUS_USER			0x0600

#define CLK_CON_DIV_DIV_CLK_DPUB_BUSP				0x1800

#define CLK_CON_GAT_CLK_BLK_DPUB_UID_DPUB_CMU_DPUB_PCLK		0x2000
#define CLK_CON_GAT_GOUT_BLK_DPUB_UID_AD_APB_DECON_MAIN_PCLKM	0x2008
#define CLK_CON_GAT_GOUT_BLK_DPUB_UID_DPUB_ACLK_DECON		0x200c
#define CLK_CON_GAT_GOUT_BLK_DPUB_UID_D_TZPC_DPUB_PCLK		0x2010
#define CLK_CON_GAT_GOUT_BLK_DPUB_UID_LHM_AXI_P_DPUB_I_CLK	0x2018
#define CLK_CON_GAT_GOUT_BLK_DPUB_UID_RSTNSYNC_DPUB_BUSD	0x201c
#define CLK_CON_GAT_GOUT_BLK_DPUB_UID_RSTNSYNC_DPUB_BUSP	0x2020
#define CLK_CON_GAT_GOUT_BLK_DPUB_UID_SYSREG_DPUB_PCLK		0x2024

#define QCH_CON_DPUB_CMU_DPUB_QCH				0x3014
#define QCH_CON_DPUB_QCH					0x3018
#define QCH_CON_D_TZPC_DPUB_QCH					0x301c
#define QCH_CON_LHM_AXI_P_DPUB_QCH				0x3020
#define QCH_CON_SYSREG_DPUB_QCH					0x3024

static const unsigned long dpub_clk_regs[] __initconst = {
	PLL_CON0_MUX_CLKCMU_DPUB_BUS_USER,
	CLK_CON_DIV_DIV_CLK_DPUB_BUSP,
	CLK_CON_GAT_CLK_BLK_DPUB_UID_DPUB_CMU_DPUB_PCLK,
	CLK_CON_GAT_GOUT_BLK_DPUB_UID_AD_APB_DECON_MAIN_PCLKM,
	CLK_CON_GAT_GOUT_BLK_DPUB_UID_DPUB_ACLK_DECON,
	CLK_CON_GAT_GOUT_BLK_DPUB_UID_D_TZPC_DPUB_PCLK,
	CLK_CON_GAT_GOUT_BLK_DPUB_UID_LHM_AXI_P_DPUB_I_CLK,
	CLK_CON_GAT_GOUT_BLK_DPUB_UID_RSTNSYNC_DPUB_BUSD,
	CLK_CON_GAT_GOUT_BLK_DPUB_UID_RSTNSYNC_DPUB_BUSP,
	CLK_CON_GAT_GOUT_BLK_DPUB_UID_SYSREG_DPUB_PCLK,
};

static const unsigned long dpub_qch_regs[] __initconst = {
	QCH_CON_DPUB_CMU_DPUB_QCH,
	QCH_CON_DPUB_QCH,
	QCH_CON_D_TZPC_DPUB_QCH,
	QCH_CON_LHM_AXI_P_DPUB_QCH,
	QCH_CON_SYSREG_DPUB_QCH,
};

PNAME(mout_dpub_bus_user_p) = { "oscclk", "mout_cmu_dpub_bus" };

static const struct samsung_mux_clock dpub_mux_clks[] __initconst = {
	MUX(CLK_MOUT_DPUB_BUS_USER, "mout_dpub_bus_user", mout_dpub_bus_user_p,
	    PLL_CON0_MUX_CLKCMU_DPUB_BUS_USER, 4, 1),
};

static const struct samsung_div_clock dpub_div_clks[] __initconst = {
	DIV(CLK_DOUT_DPUB_BUSP, "dout_dpub_busp", "mout_dpub_bus_user",
	    CLK_CON_DIV_DIV_CLK_DPUB_BUSP, 0, 3),
};

static const struct samsung_gate_clock dpub_gate_clks[] __initconst = {
	GATE(CLK_GOUT_DPUB_CMU_PCLK, "gout_dpub_cmu_pclk", "dout_dpub_busp",
	     CLK_CON_GAT_CLK_BLK_DPUB_UID_DPUB_CMU_DPUB_PCLK, 21,
	     CLK_IS_CRITICAL, 0),
	GATE(CLK_GOUT_DPUB_D_TZPC_PCLK, "gout_dpub_d_tzpc_pclk",
	     "dout_dpub_busp", CLK_CON_GAT_GOUT_BLK_DPUB_UID_D_TZPC_DPUB_PCLK,
	     21, CLK_IS_CRITICAL, 0),
	GATE(CLK_GOUT_DPUB_LHM_AXI_P_I_CLK, "gout_dpub_lhm_axi_p_i_clk",
	     "dout_dpub_busp",
	     CLK_CON_GAT_GOUT_BLK_DPUB_UID_LHM_AXI_P_DPUB_I_CLK, 21,
	     CLK_IS_CRITICAL, 0),
	GATE(CLK_GOUT_DPUB_RSTNSYNC_BUSD, "gout_dpub_rstnsync_busd",
	     "mout_dpub_bus_user",
	     CLK_CON_GAT_GOUT_BLK_DPUB_UID_RSTNSYNC_DPUB_BUSD, 21,
	     CLK_IS_CRITICAL, 0),
	GATE(CLK_GOUT_DPUB_RSTNSYNC_BUSP, "gout_dpub_rstnsync_busp",
	     "dout_dpub_busp",
	     CLK_CON_GAT_GOUT_BLK_DPUB_UID_RSTNSYNC_DPUB_BUSP, 21,
	     CLK_IS_CRITICAL, 0),
	GATE(CLK_GOUT_DPUB_SYSREG_PCLK, "gout_dpub_sysreg_pclk",
	     "dout_dpub_busp", CLK_CON_GAT_GOUT_BLK_DPUB_UID_SYSREG_DPUB_PCLK,
	     21, CLK_IS_CRITICAL, 0),
	/* Held by chosen/framebuffer (simple-framebuffer / DECON0). */
	GATE(CLK_GOUT_DPUB_AD_APB_DECON_MAIN_PCLKM,
	     "gout_dpub_ad_apb_decon_main_pclkm", "mout_dpub_bus_user",
	     CLK_CON_GAT_GOUT_BLK_DPUB_UID_AD_APB_DECON_MAIN_PCLKM, 21,
	     CLK_SET_RATE_PARENT, 0),
	GATE(CLK_GOUT_DPUB_ACLK_DECON, "gout_dpub_aclk_decon",
	     "mout_dpub_bus_user",
	     CLK_CON_GAT_GOUT_BLK_DPUB_UID_DPUB_ACLK_DECON, 21,
	     CLK_SET_RATE_PARENT, 0),
};

#define DPUB_NR_CLKS		(CLK_GOUT_DPUB_SYSREG_PCLK + 1)

static const struct samsung_cmu_info dpub_cmu_info __initconst = {
	.mux_clks		= dpub_mux_clks,
	.nr_mux_clks		= ARRAY_SIZE(dpub_mux_clks),
	.div_clks		= dpub_div_clks,
	.nr_div_clks		= ARRAY_SIZE(dpub_div_clks),
	.gate_clks		= dpub_gate_clks,
	.nr_gate_clks		= ARRAY_SIZE(dpub_gate_clks),
	.nr_clk_ids		= DPUB_NR_CLKS,
	.clk_regs		= dpub_clk_regs,
	.nr_clk_regs		= ARRAY_SIZE(dpub_clk_regs),
	.clk_name		= "bus",
};

/* ---- CMU_DPUF0 (0x19c00000) --------------------------------------------- */

#define PLL_CON0_MUX_CLKCMU_DPUF0_BUS_USER			0x0600

#define CLK_CON_DIV_DIV_CLK_DPUF0_BUSP				0x1800

#define CLK_CON_GAT_CLK_BLK_DPUF0_UID_DPUF0_CMU_DPUF0_PCLK	0x2000
#define CLK_CON_GAT_GOUT_BLK_DPUF0_UID_AD_APB_DMA_PCLKM		0x2008
#define CLK_CON_GAT_GOUT_BLK_DPUF0_UID_LHM_AXI_D_DPUF1DPUF0	0x200c
#define CLK_CON_GAT_GOUT_BLK_DPUF0_UID_DPUF0_ACLK_DMA		0x2010
#define CLK_CON_GAT_GOUT_BLK_DPUF0_UID_DPUF0_ACLK_DPP		0x2014
#define CLK_CON_GAT_GOUT_BLK_DPUF0_UID_D_TZPC_DPUF0_PCLK	0x201c
#define CLK_CON_GAT_GOUT_BLK_DPUF0_UID_LHM_AXI_P_DPUF0_I_CLK	0x2020
#define CLK_CON_GAT_GOUT_BLK_DPUF0_UID_LHS_AXI_D0_DPUF0_I_CLK	0x2024
#define CLK_CON_GAT_GOUT_BLK_DPUF0_UID_LHS_AXI_D1_DPUF0_I_CLK	0x2028
#define CLK_CON_GAT_GOUT_BLK_DPUF0_UID_PPMU_DPUF0D0_ACLK	0x2030
#define CLK_CON_GAT_GOUT_BLK_DPUF0_UID_PPMU_DPUF0D0_PCLK	0x2034
#define CLK_CON_GAT_GOUT_BLK_DPUF0_UID_PPMU_DPUF0D1_ACLK	0x2038
#define CLK_CON_GAT_GOUT_BLK_DPUF0_UID_PPMU_DPUF0D1_PCLK	0x203c
#define CLK_CON_GAT_GOUT_BLK_DPUF0_UID_RSTNSYNC_DPUF0_BUSD	0x2048
#define CLK_CON_GAT_GOUT_BLK_DPUF0_UID_RSTNSYNC_DPUF0_BUSP	0x204c
#define CLK_CON_GAT_GOUT_BLK_DPUF0_UID_SYSMMU_DPUF0D0_CLK_S1	0x2050
#define CLK_CON_GAT_GOUT_BLK_DPUF0_UID_SYSMMU_DPUF0D0_CLK_S2	0x2054
#define CLK_CON_GAT_GOUT_BLK_DPUF0_UID_SYSMMU_DPUF0D1_CLK_S1	0x2058
#define CLK_CON_GAT_GOUT_BLK_DPUF0_UID_SYSMMU_DPUF0D1_CLK_S2	0x205c
#define CLK_CON_GAT_GOUT_BLK_DPUF0_UID_DPUF0_ACLK_C2SERV	0x2064
#define CLK_CON_GAT_GOUT_BLK_DPUF0_UID_SYSREG_DPUF0_PCLK	0x2068

#define QCH_CON_LHM_AXI_D_DPUF1DPUF0_QCH			0x3020
#define QCH_CON_DPUF0_CMU_DPUF0_QCH				0x3038
#define QCH_CON_DPUF0_QCH_DMA					0x3040
#define QCH_CON_DPUF0_QCH_DPP					0x3044
#define QCH_CON_D_TZPC_DPUF0_QCH				0x304c
#define QCH_CON_LHM_AXI_P_DPUF0_QCH				0x3050
#define QCH_CON_LHS_AXI_D0_DPUF0_QCH				0x3054
#define QCH_CON_LHS_AXI_D1_DPUF0_QCH				0x3058
#define QCH_CON_PPMU_DPUF0D0_QCH				0x3060
#define QCH_CON_PPMU_DPUF0D1_QCH				0x3064
#define QCH_CON_SYSMMU_DPUF0D0_QCH_S1				0x306c
#define QCH_CON_SYSMMU_DPUF0D0_QCH_S2				0x3070
#define QCH_CON_SYSMMU_DPUF0D1_QCH_S1				0x3074
#define QCH_CON_SYSMMU_DPUF0D1_QCH_S2				0x3078
#define QCH_CON_SYSREG_DPUF0_QCH				0x3084
#define QCH_CON_DPUF0_QCH_C2SERV				0x30a0

static const unsigned long dpuf0_clk_regs[] __initconst = {
	PLL_CON0_MUX_CLKCMU_DPUF0_BUS_USER,
	CLK_CON_DIV_DIV_CLK_DPUF0_BUSP,
	CLK_CON_GAT_CLK_BLK_DPUF0_UID_DPUF0_CMU_DPUF0_PCLK,
	CLK_CON_GAT_GOUT_BLK_DPUF0_UID_AD_APB_DMA_PCLKM,
	CLK_CON_GAT_GOUT_BLK_DPUF0_UID_LHM_AXI_D_DPUF1DPUF0,
	CLK_CON_GAT_GOUT_BLK_DPUF0_UID_DPUF0_ACLK_DMA,
	CLK_CON_GAT_GOUT_BLK_DPUF0_UID_DPUF0_ACLK_DPP,
	CLK_CON_GAT_GOUT_BLK_DPUF0_UID_D_TZPC_DPUF0_PCLK,
	CLK_CON_GAT_GOUT_BLK_DPUF0_UID_LHM_AXI_P_DPUF0_I_CLK,
	CLK_CON_GAT_GOUT_BLK_DPUF0_UID_LHS_AXI_D0_DPUF0_I_CLK,
	CLK_CON_GAT_GOUT_BLK_DPUF0_UID_LHS_AXI_D1_DPUF0_I_CLK,
	CLK_CON_GAT_GOUT_BLK_DPUF0_UID_PPMU_DPUF0D0_ACLK,
	CLK_CON_GAT_GOUT_BLK_DPUF0_UID_PPMU_DPUF0D0_PCLK,
	CLK_CON_GAT_GOUT_BLK_DPUF0_UID_PPMU_DPUF0D1_ACLK,
	CLK_CON_GAT_GOUT_BLK_DPUF0_UID_PPMU_DPUF0D1_PCLK,
	CLK_CON_GAT_GOUT_BLK_DPUF0_UID_RSTNSYNC_DPUF0_BUSD,
	CLK_CON_GAT_GOUT_BLK_DPUF0_UID_RSTNSYNC_DPUF0_BUSP,
	CLK_CON_GAT_GOUT_BLK_DPUF0_UID_SYSMMU_DPUF0D0_CLK_S1,
	CLK_CON_GAT_GOUT_BLK_DPUF0_UID_SYSMMU_DPUF0D0_CLK_S2,
	CLK_CON_GAT_GOUT_BLK_DPUF0_UID_SYSMMU_DPUF0D1_CLK_S1,
	CLK_CON_GAT_GOUT_BLK_DPUF0_UID_SYSMMU_DPUF0D1_CLK_S2,
	CLK_CON_GAT_GOUT_BLK_DPUF0_UID_DPUF0_ACLK_C2SERV,
	CLK_CON_GAT_GOUT_BLK_DPUF0_UID_SYSREG_DPUF0_PCLK,
};

static const unsigned long dpuf0_qch_regs[] __initconst = {
	QCH_CON_LHM_AXI_D_DPUF1DPUF0_QCH,
	QCH_CON_DPUF0_CMU_DPUF0_QCH,
	QCH_CON_DPUF0_QCH_DMA,
	QCH_CON_DPUF0_QCH_DPP,
	QCH_CON_D_TZPC_DPUF0_QCH,
	QCH_CON_LHM_AXI_P_DPUF0_QCH,
	QCH_CON_LHS_AXI_D0_DPUF0_QCH,
	QCH_CON_LHS_AXI_D1_DPUF0_QCH,
	QCH_CON_PPMU_DPUF0D0_QCH,
	QCH_CON_PPMU_DPUF0D1_QCH,
	QCH_CON_SYSMMU_DPUF0D0_QCH_S1,
	QCH_CON_SYSMMU_DPUF0D0_QCH_S2,
	QCH_CON_SYSMMU_DPUF0D1_QCH_S1,
	QCH_CON_SYSMMU_DPUF0D1_QCH_S2,
	QCH_CON_SYSREG_DPUF0_QCH,
	QCH_CON_DPUF0_QCH_C2SERV,
};

PNAME(mout_dpuf0_bus_user_p) = { "oscclk", "mout_cmu_dpuf0_bus" };

static const struct samsung_mux_clock dpuf0_mux_clks[] __initconst = {
	MUX(CLK_MOUT_DPUF0_BUS_USER, "mout_dpuf0_bus_user",
	    mout_dpuf0_bus_user_p, PLL_CON0_MUX_CLKCMU_DPUF0_BUS_USER, 4, 1),
};

static const struct samsung_div_clock dpuf0_div_clks[] __initconst = {
	DIV(CLK_DOUT_DPUF0_BUSP, "dout_dpuf0_busp", "mout_dpuf0_bus_user",
	    CLK_CON_DIV_DIV_CLK_DPUF0_BUSP, 0, 3),
};

static const struct samsung_gate_clock dpuf0_gate_clks[] __initconst = {
	GATE(CLK_GOUT_DPUF0_CMU_PCLK, "gout_dpuf0_cmu_pclk", "dout_dpuf0_busp",
	     CLK_CON_GAT_CLK_BLK_DPUF0_UID_DPUF0_CMU_DPUF0_PCLK, 21,
	     CLK_IS_CRITICAL, 0),
	GATE(CLK_GOUT_DPUF0_LHM_AXI_D_DPUF1DPUF0,
	     "gout_dpuf0_lhm_axi_d_dpuf1dpuf0", "mout_dpuf0_bus_user",
	     CLK_CON_GAT_GOUT_BLK_DPUF0_UID_LHM_AXI_D_DPUF1DPUF0, 21,
	     CLK_IS_CRITICAL, 0),
	GATE(CLK_GOUT_DPUF0_D_TZPC_PCLK, "gout_dpuf0_d_tzpc_pclk",
	     "dout_dpuf0_busp",
	     CLK_CON_GAT_GOUT_BLK_DPUF0_UID_D_TZPC_DPUF0_PCLK, 21,
	     CLK_IS_CRITICAL, 0),
	GATE(CLK_GOUT_DPUF0_LHM_AXI_P_I_CLK, "gout_dpuf0_lhm_axi_p_i_clk",
	     "dout_dpuf0_busp",
	     CLK_CON_GAT_GOUT_BLK_DPUF0_UID_LHM_AXI_P_DPUF0_I_CLK, 21,
	     CLK_IS_CRITICAL, 0),
	GATE(CLK_GOUT_DPUF0_LHS_AXI_D0_I_CLK, "gout_dpuf0_lhs_axi_d0_i_clk",
	     "mout_dpuf0_bus_user",
	     CLK_CON_GAT_GOUT_BLK_DPUF0_UID_LHS_AXI_D0_DPUF0_I_CLK, 21,
	     CLK_IS_CRITICAL, 0),
	GATE(CLK_GOUT_DPUF0_LHS_AXI_D1_I_CLK, "gout_dpuf0_lhs_axi_d1_i_clk",
	     "mout_dpuf0_bus_user",
	     CLK_CON_GAT_GOUT_BLK_DPUF0_UID_LHS_AXI_D1_DPUF0_I_CLK, 21,
	     CLK_IS_CRITICAL, 0),
	GATE(CLK_GOUT_DPUF0_PPMU_D0_ACLK, "gout_dpuf0_ppmu_d0_aclk",
	     "mout_dpuf0_bus_user",
	     CLK_CON_GAT_GOUT_BLK_DPUF0_UID_PPMU_DPUF0D0_ACLK, 21,
	     CLK_IS_CRITICAL, 0),
	GATE(CLK_GOUT_DPUF0_PPMU_D0_PCLK, "gout_dpuf0_ppmu_d0_pclk",
	     "dout_dpuf0_busp",
	     CLK_CON_GAT_GOUT_BLK_DPUF0_UID_PPMU_DPUF0D0_PCLK, 21,
	     CLK_IS_CRITICAL, 0),
	GATE(CLK_GOUT_DPUF0_PPMU_D1_ACLK, "gout_dpuf0_ppmu_d1_aclk",
	     "mout_dpuf0_bus_user",
	     CLK_CON_GAT_GOUT_BLK_DPUF0_UID_PPMU_DPUF0D1_ACLK, 21,
	     CLK_IS_CRITICAL, 0),
	GATE(CLK_GOUT_DPUF0_PPMU_D1_PCLK, "gout_dpuf0_ppmu_d1_pclk",
	     "dout_dpuf0_busp",
	     CLK_CON_GAT_GOUT_BLK_DPUF0_UID_PPMU_DPUF0D1_PCLK, 21,
	     CLK_IS_CRITICAL, 0),
	GATE(CLK_GOUT_DPUF0_RSTNSYNC_BUSD, "gout_dpuf0_rstnsync_busd",
	     "mout_dpuf0_bus_user",
	     CLK_CON_GAT_GOUT_BLK_DPUF0_UID_RSTNSYNC_DPUF0_BUSD, 21,
	     CLK_IS_CRITICAL, 0),
	GATE(CLK_GOUT_DPUF0_RSTNSYNC_BUSP, "gout_dpuf0_rstnsync_busp",
	     "dout_dpuf0_busp",
	     CLK_CON_GAT_GOUT_BLK_DPUF0_UID_RSTNSYNC_DPUF0_BUSP, 21,
	     CLK_IS_CRITICAL, 0),
	GATE(CLK_GOUT_DPUF0_SYSMMU_D0_CLK_S1, "gout_dpuf0_sysmmu_d0_clk_s1",
	     "mout_dpuf0_bus_user",
	     CLK_CON_GAT_GOUT_BLK_DPUF0_UID_SYSMMU_DPUF0D0_CLK_S1, 21,
	     CLK_IS_CRITICAL, 0),
	GATE(CLK_GOUT_DPUF0_SYSMMU_D0_CLK_S2, "gout_dpuf0_sysmmu_d0_clk_s2",
	     "mout_dpuf0_bus_user",
	     CLK_CON_GAT_GOUT_BLK_DPUF0_UID_SYSMMU_DPUF0D0_CLK_S2, 21,
	     CLK_IS_CRITICAL, 0),
	GATE(CLK_GOUT_DPUF0_SYSMMU_D1_CLK_S1, "gout_dpuf0_sysmmu_d1_clk_s1",
	     "mout_dpuf0_bus_user",
	     CLK_CON_GAT_GOUT_BLK_DPUF0_UID_SYSMMU_DPUF0D1_CLK_S1, 21,
	     CLK_IS_CRITICAL, 0),
	GATE(CLK_GOUT_DPUF0_SYSMMU_D1_CLK_S2, "gout_dpuf0_sysmmu_d1_clk_s2",
	     "mout_dpuf0_bus_user",
	     CLK_CON_GAT_GOUT_BLK_DPUF0_UID_SYSMMU_DPUF0D1_CLK_S2, 21,
	     CLK_IS_CRITICAL, 0),
	GATE(CLK_GOUT_DPUF0_SYSREG_PCLK, "gout_dpuf0_sysreg_pclk",
	     "dout_dpuf0_busp",
	     CLK_CON_GAT_GOUT_BLK_DPUF0_UID_SYSREG_DPUF0_PCLK, 21,
	     CLK_IS_CRITICAL, 0),
	/* Held by chosen/framebuffer (simple-framebuffer / DECON0 scanout). */
	GATE(CLK_GOUT_DPUF0_AD_APB_DMA_PCLKM, "gout_dpuf0_ad_apb_dma_pclkm",
	     "mout_dpuf0_bus_user",
	     CLK_CON_GAT_GOUT_BLK_DPUF0_UID_AD_APB_DMA_PCLKM, 21,
	     CLK_SET_RATE_PARENT, 0),
	GATE(CLK_GOUT_DPUF0_ACLK_DMA, "gout_dpuf0_aclk_dma",
	     "mout_dpuf0_bus_user",
	     CLK_CON_GAT_GOUT_BLK_DPUF0_UID_DPUF0_ACLK_DMA, 21,
	     CLK_SET_RATE_PARENT, 0),
	GATE(CLK_GOUT_DPUF0_ACLK_DPP, "gout_dpuf0_aclk_dpp",
	     "mout_dpuf0_bus_user",
	     CLK_CON_GAT_GOUT_BLK_DPUF0_UID_DPUF0_ACLK_DPP, 21,
	     CLK_SET_RATE_PARENT, 0),
	GATE(CLK_GOUT_DPUF0_ACLK_C2SERV, "gout_dpuf0_aclk_c2serv",
	     "mout_dpuf0_bus_user",
	     CLK_CON_GAT_GOUT_BLK_DPUF0_UID_DPUF0_ACLK_C2SERV, 21,
	     CLK_SET_RATE_PARENT, 0),
};

#define DPUF0_NR_CLKS		(CLK_GOUT_DPUF0_SYSREG_PCLK + 1)

static const struct samsung_cmu_info dpuf0_cmu_info __initconst = {
	.mux_clks		= dpuf0_mux_clks,
	.nr_mux_clks		= ARRAY_SIZE(dpuf0_mux_clks),
	.div_clks		= dpuf0_div_clks,
	.nr_div_clks		= ARRAY_SIZE(dpuf0_div_clks),
	.gate_clks		= dpuf0_gate_clks,
	.nr_gate_clks		= ARRAY_SIZE(dpuf0_gate_clks),
	.nr_clk_ids		= DPUF0_NR_CLKS,
	.clk_regs		= dpuf0_clk_regs,
	.nr_clk_regs		= ARRAY_SIZE(dpuf0_clk_regs),
	.clk_name		= "bus",
};

/* ---- CMU_PERIC1 (0x10700000) -------------------------------------------- */

#define PLL_CON0_MUX_CLKCMU_PERIC1_BUS_USER			0x0600
#define PLL_CON0_MUX_CLKCMU_PERIC1_IP0_USER			0x0610
#define PLL_CON0_MUX_CLKCMU_PERIC1_IP1_USER			0x0620

#define CLK_CON_MUX_MUX_CLK_PERIC1_UART_BT			0x1000
#define CLK_CON_DIV_DIV_CLK_PERIC1_UART_BT			0x1800

#define CLK_CON_GAT_PERIC1_CMU_PERIC1_PCLK			0x2004
#define CLK_CON_GAT_RSTNSYNC_CLK_PERIC1_UART_BT			0x2008
#define CLK_CON_GAT_D_TZPC_PERIC1_PCLK				0x2014
#define CLK_CON_GAT_GPIO_PERIC1_PCLK				0x2018
#define CLK_CON_GAT_LHM_AXI_P_CSISPERIC1_I_CLK			0x201c
#define CLK_CON_GAT_LHM_AXI_P_PERIC1_I_CLK			0x2020
#define CLK_CON_GAT_PERIC1_TOP0_IPCLK_4				0x203c
#define CLK_CON_GAT_PERIC1_TOP0_PCLK_4				0x2058
#define CLK_CON_GAT_RSTNSYNC_CLK_PERIC1_BUSP			0x20dc
#define CLK_CON_GAT_RSTNSYNC_CLK_PERIC1_OSCCLK			0x20e0
#define CLK_CON_GAT_SYSREG_PERIC1_PCLK				0x2108
#define CLK_CON_GAT_XIU_P_PERIC1_ACLK				0x211c

#define QCH_CON_D_TZPC_PERIC1_QCH				0x3018
#define QCH_CON_GPIO_PERIC1_QCH					0x301c
#define QCH_CON_LHM_AXI_P_CSISPERIC1_QCH			0x3020
#define QCH_CON_LHM_AXI_P_PERIC1_QCH				0x3024
#define QCH_CON_PERIC1_CMU_PERIC1_QCH				0x3028
#define QCH_CON_PERIC1_TOP0_QCH_UART_BT				0x302c
#define QCH_CON_SYSREG_PERIC1_QCH				0x3088

static const unsigned long peric1_clk_regs[] __initconst = {
	PLL_CON0_MUX_CLKCMU_PERIC1_BUS_USER,
	PLL_CON0_MUX_CLKCMU_PERIC1_IP0_USER,
	PLL_CON0_MUX_CLKCMU_PERIC1_IP1_USER,
	CLK_CON_MUX_MUX_CLK_PERIC1_UART_BT,
	CLK_CON_DIV_DIV_CLK_PERIC1_UART_BT,
	CLK_CON_GAT_PERIC1_CMU_PERIC1_PCLK,
	CLK_CON_GAT_RSTNSYNC_CLK_PERIC1_UART_BT,
	CLK_CON_GAT_D_TZPC_PERIC1_PCLK,
	CLK_CON_GAT_GPIO_PERIC1_PCLK,
	CLK_CON_GAT_LHM_AXI_P_CSISPERIC1_I_CLK,
	CLK_CON_GAT_LHM_AXI_P_PERIC1_I_CLK,
	CLK_CON_GAT_PERIC1_TOP0_IPCLK_4,
	CLK_CON_GAT_PERIC1_TOP0_PCLK_4,
	CLK_CON_GAT_RSTNSYNC_CLK_PERIC1_BUSP,
	CLK_CON_GAT_RSTNSYNC_CLK_PERIC1_OSCCLK,
	CLK_CON_GAT_SYSREG_PERIC1_PCLK,
	CLK_CON_GAT_XIU_P_PERIC1_ACLK,
};

static const unsigned long peric1_qch_regs[] __initconst = {
	QCH_CON_D_TZPC_PERIC1_QCH,
	QCH_CON_GPIO_PERIC1_QCH,
	QCH_CON_LHM_AXI_P_CSISPERIC1_QCH,
	QCH_CON_LHM_AXI_P_PERIC1_QCH,
	QCH_CON_PERIC1_CMU_PERIC1_QCH,
	QCH_CON_PERIC1_TOP0_QCH_UART_BT,
	QCH_CON_SYSREG_PERIC1_QCH,
};

PNAME(mout_peric1_bus_user_p) = { "oscclk", "dout_cmu_peric1_bus" };
PNAME(mout_peric1_ip0_user_p) = { "oscclk", "dout_cmu_peric1_ip0" };
PNAME(mout_peric1_ip1_user_p) = { "oscclk", "dout_cmu_peric1_ip1" };
PNAME(mout_peric1_uart_bt_p) = {
	"oscclk",
	"mout_peric1_ip0_user",
	"mout_peric1_ip1_user",
	"oscclk",
};

static const struct samsung_mux_clock peric1_mux_clks[] __initconst = {
	MUX(CLK_MOUT_PERIC1_BUS_USER, "mout_peric1_bus_user",
	    mout_peric1_bus_user_p, PLL_CON0_MUX_CLKCMU_PERIC1_BUS_USER, 4, 1),
	MUX(CLK_MOUT_PERIC1_IP0_USER, "mout_peric1_ip0_user",
	    mout_peric1_ip0_user_p, PLL_CON0_MUX_CLKCMU_PERIC1_IP0_USER, 4, 1),
	MUX(CLK_MOUT_PERIC1_IP1_USER, "mout_peric1_ip1_user",
	    mout_peric1_ip1_user_p, PLL_CON0_MUX_CLKCMU_PERIC1_IP1_USER, 4, 1),
	MUX(CLK_MOUT_PERIC1_UART_BT, "mout_peric1_uart_bt",
	    mout_peric1_uart_bt_p, CLK_CON_MUX_MUX_CLK_PERIC1_UART_BT, 0, 2),
};

static const struct samsung_div_clock peric1_div_clks[] __initconst = {
	DIV(CLK_DOUT_PERIC1_UART_BT, "dout_peric1_uart_bt",
	    "mout_peric1_uart_bt", CLK_CON_DIV_DIV_CLK_PERIC1_UART_BT, 0, 4),
};

static const struct samsung_gate_clock peric1_gate_clks[] __initconst = {
	GATE(CLK_GOUT_PERIC1_CMU_PCLK, "gout_peric1_cmu_pclk",
	     "mout_peric1_bus_user", CLK_CON_GAT_PERIC1_CMU_PERIC1_PCLK, 21,
	     CLK_IS_CRITICAL, 0),
	GATE(CLK_GOUT_PERIC1_D_TZPC_PCLK, "gout_peric1_d_tzpc_pclk",
	     "mout_peric1_bus_user", CLK_CON_GAT_D_TZPC_PERIC1_PCLK, 21,
	     CLK_IS_CRITICAL, 0),
	GATE(CLK_GOUT_PERIC1_GPIO_PCLK, "gout_peric1_gpio_pclk",
	     "mout_peric1_bus_user", CLK_CON_GAT_GPIO_PERIC1_PCLK, 21, 0, 0),
	GATE(CLK_GOUT_PERIC1_LHM_AXI_P_CSISPERIC1,
	     "gout_peric1_lhm_axi_p_csisperic1", "mout_peric1_bus_user",
	     CLK_CON_GAT_LHM_AXI_P_CSISPERIC1_I_CLK, 21, CLK_IS_CRITICAL, 0),
	GATE(CLK_GOUT_PERIC1_LHM_AXI_P, "gout_peric1_lhm_axi_p",
	     "mout_peric1_bus_user", CLK_CON_GAT_LHM_AXI_P_PERIC1_I_CLK, 21,
	     CLK_IS_CRITICAL, 0),
	GATE(CLK_GOUT_PERIC1_RSTNSYNC_BUSP, "gout_peric1_rstnsync_busp",
	     "mout_peric1_bus_user", CLK_CON_GAT_RSTNSYNC_CLK_PERIC1_BUSP, 21,
	     CLK_IS_CRITICAL, 0),
	GATE(CLK_GOUT_PERIC1_RSTNSYNC_OSCCLK, "gout_peric1_rstnsync_oscclk",
	     "oscclk", CLK_CON_GAT_RSTNSYNC_CLK_PERIC1_OSCCLK, 21,
	     CLK_IS_CRITICAL, 0),
	GATE(CLK_GOUT_PERIC1_SYSREG_PCLK, "gout_peric1_sysreg_pclk",
	     "mout_peric1_bus_user", CLK_CON_GAT_SYSREG_PERIC1_PCLK, 21,
	     CLK_IS_CRITICAL, 0),
	GATE(CLK_GOUT_PERIC1_XIU_P_ACLK, "gout_peric1_xiu_p_aclk",
	     "mout_peric1_bus_user", CLK_CON_GAT_XIU_P_PERIC1_ACLK, 21,
	     CLK_IS_CRITICAL, 0),
	GATE(CLK_GOUT_PERIC1_RSTNSYNC_UART_BT, "gout_peric1_rstnsync_uart_bt",
	     "dout_peric1_uart_bt", CLK_CON_GAT_RSTNSYNC_CLK_PERIC1_UART_BT, 21,
	     CLK_SET_RATE_PARENT, 0),
	GATE(CLK_GOUT_PERIC1_UART_BT_IPCLK, "gout_peric1_uart_bt_ipclk",
	     "gout_peric1_rstnsync_uart_bt", CLK_CON_GAT_PERIC1_TOP0_IPCLK_4,
	     21, CLK_SET_RATE_PARENT, 0),
	GATE(CLK_GOUT_PERIC1_UART_BT_PCLK, "gout_peric1_uart_bt_pclk",
	     "mout_peric1_bus_user", CLK_CON_GAT_PERIC1_TOP0_PCLK_4, 21, 0, 0),
};

#define PERIC1_NR_CLKS		(CLK_GOUT_PERIC1_UART_BT_PCLK + 1)

static const struct samsung_cmu_info peric1_cmu_info __initconst = {
	.mux_clks		= peric1_mux_clks,
	.nr_mux_clks		= ARRAY_SIZE(peric1_mux_clks),
	.div_clks		= peric1_div_clks,
	.nr_div_clks		= ARRAY_SIZE(peric1_div_clks),
	.gate_clks		= peric1_gate_clks,
	.nr_gate_clks		= ARRAY_SIZE(peric1_gate_clks),
	.nr_clk_ids		= PERIC1_NR_CLKS,
	.clk_regs		= peric1_clk_regs,
	.nr_clk_regs		= ARRAY_SIZE(peric1_clk_regs),
	.clk_name		= "bus",
};

/* ---- CMU_PERIC2 (0x11d00000) -------------------------------------------- */

#define PLL_CON0_MUX_CLKCMU_PERIC2_BUS_USER			0x0600
#define PLL_CON0_MUX_CLKCMU_PERIC2_IP0_USER			0x0610
#define PLL_CON0_MUX_CLKCMU_PERIC2_IP1_USER			0x0620

#define CLK_CON_MUX_MUX_CLK_PERIC2_USI_I2C			0x1018
#define CLK_CON_DIV_DIV_CLK_PERIC2_USI_I2C			0x181c

#define CLK_CON_GAT_PERIC2_CMU_PERIC2_PCLK			0x2000
#define CLK_CON_GAT_RSTNSYNC_CLK_PERIC2_OSCCLK			0x2004
#define CLK_CON_GAT_D_TZPC_PERIC2_PCLK				0x2008
#define CLK_CON_GAT_GPIO_PERIC2_PCLK				0x200c
#define CLK_CON_GAT_LHM_AXI_P_PERIC2_I_CLK			0x2010
#define CLK_CON_GAT_RSTNSYNC_CLK_PERIC2_BUSP			0x2044
#define CLK_CON_GAT_RSTNSYNC_CLK_PERIC2_USI_I2C			0x2054
#define CLK_CON_GAT_SYSREG_PERIC2_PCLK				0x2058
#define CLK_CON_GAT_PERIC2_TOP1_IPCLK_1				0x206c
#define CLK_CON_GAT_PERIC2_TOP1_PCLK_1				0x2094

#define QCH_CON_D_TZPC_PERIC2_QCH				0x3004
#define QCH_CON_GPIO_PERIC2_QCH					0x3008
#define QCH_CON_LHM_AXI_P_PERIC2_QCH				0x300c
#define QCH_CON_PERIC2_CMU_PERIC2_QCH				0x3010
#define QCH_CON_SYSREG_PERIC2_QCH				0x302c
#define QCH_CON_PERIC2_TOP1_QCH_USI09_I2C			0x303c

static const unsigned long peric2_clk_regs[] __initconst = {
	PLL_CON0_MUX_CLKCMU_PERIC2_BUS_USER,
	PLL_CON0_MUX_CLKCMU_PERIC2_IP0_USER,
	PLL_CON0_MUX_CLKCMU_PERIC2_IP1_USER,
	CLK_CON_MUX_MUX_CLK_PERIC2_USI_I2C,
	CLK_CON_DIV_DIV_CLK_PERIC2_USI_I2C,
	CLK_CON_GAT_PERIC2_CMU_PERIC2_PCLK,
	CLK_CON_GAT_RSTNSYNC_CLK_PERIC2_OSCCLK,
	CLK_CON_GAT_D_TZPC_PERIC2_PCLK,
	CLK_CON_GAT_GPIO_PERIC2_PCLK,
	CLK_CON_GAT_LHM_AXI_P_PERIC2_I_CLK,
	CLK_CON_GAT_RSTNSYNC_CLK_PERIC2_BUSP,
	CLK_CON_GAT_RSTNSYNC_CLK_PERIC2_USI_I2C,
	CLK_CON_GAT_SYSREG_PERIC2_PCLK,
	CLK_CON_GAT_PERIC2_TOP1_IPCLK_1,
	CLK_CON_GAT_PERIC2_TOP1_PCLK_1,
};

static const unsigned long peric2_qch_regs[] __initconst = {
	QCH_CON_D_TZPC_PERIC2_QCH,
	QCH_CON_GPIO_PERIC2_QCH,
	QCH_CON_LHM_AXI_P_PERIC2_QCH,
	QCH_CON_PERIC2_CMU_PERIC2_QCH,
	QCH_CON_SYSREG_PERIC2_QCH,
	QCH_CON_PERIC2_TOP1_QCH_USI09_I2C,
};

PNAME(mout_peric2_bus_user_p) = { "oscclk", "dout_cmu_peric2_bus" };
PNAME(mout_peric2_ip0_user_p) = { "oscclk", "dout_cmu_peric2_ip0" };
PNAME(mout_peric2_ip1_user_p) = { "oscclk", "dout_cmu_peric2_ip1" };
PNAME(mout_peric2_usi_p) = {
	"oscclk",
	"mout_peric2_ip0_user",
	"mout_peric2_ip1_user",
	"oscclk",
};

static const struct samsung_mux_clock peric2_mux_clks[] __initconst = {
	MUX(CLK_MOUT_PERIC2_BUS_USER, "mout_peric2_bus_user",
	    mout_peric2_bus_user_p, PLL_CON0_MUX_CLKCMU_PERIC2_BUS_USER, 4, 1),
	MUX(CLK_MOUT_PERIC2_IP0_USER, "mout_peric2_ip0_user",
	    mout_peric2_ip0_user_p, PLL_CON0_MUX_CLKCMU_PERIC2_IP0_USER, 4, 1),
	MUX(CLK_MOUT_PERIC2_IP1_USER, "mout_peric2_ip1_user",
	    mout_peric2_ip1_user_p, PLL_CON0_MUX_CLKCMU_PERIC2_IP1_USER, 4, 1),
	MUX(CLK_MOUT_PERIC2_USI_I2C, "mout_peric2_usi_i2c", mout_peric2_usi_p,
	    CLK_CON_MUX_MUX_CLK_PERIC2_USI_I2C, 0, 2),
};

static const struct samsung_div_clock peric2_div_clks[] __initconst = {
	DIV(CLK_DOUT_PERIC2_USI_I2C, "dout_peric2_usi_i2c",
	    "mout_peric2_usi_i2c", CLK_CON_DIV_DIV_CLK_PERIC2_USI_I2C, 0, 4),
};

static const struct samsung_gate_clock peric2_gate_clks[] __initconst = {
	GATE(CLK_GOUT_PERIC2_CMU_PCLK, "gout_peric2_cmu_pclk",
	     "mout_peric2_bus_user", CLK_CON_GAT_PERIC2_CMU_PERIC2_PCLK, 21,
	     CLK_IS_CRITICAL, 0),
	GATE(CLK_GOUT_PERIC2_RSTNSYNC_OSCCLK, "gout_peric2_rstnsync_oscclk",
	     "oscclk", CLK_CON_GAT_RSTNSYNC_CLK_PERIC2_OSCCLK, 21,
	     CLK_IS_CRITICAL, 0),
	GATE(CLK_GOUT_PERIC2_D_TZPC_PCLK, "gout_peric2_d_tzpc_pclk",
	     "mout_peric2_bus_user", CLK_CON_GAT_D_TZPC_PERIC2_PCLK, 21,
	     CLK_IS_CRITICAL, 0),
	GATE(CLK_GOUT_PERIC2_GPIO_PCLK, "gout_peric2_gpio_pclk",
	     "mout_peric2_bus_user", CLK_CON_GAT_GPIO_PERIC2_PCLK, 21, 0, 0),
	GATE(CLK_GOUT_PERIC2_LHM_AXI_P, "gout_peric2_lhm_axi_p",
	     "mout_peric2_bus_user", CLK_CON_GAT_LHM_AXI_P_PERIC2_I_CLK, 21,
	     CLK_IS_CRITICAL, 0),
	GATE(CLK_GOUT_PERIC2_RSTNSYNC_BUSP, "gout_peric2_rstnsync_busp",
	     "mout_peric2_bus_user", CLK_CON_GAT_RSTNSYNC_CLK_PERIC2_BUSP, 21,
	     CLK_IS_CRITICAL, 0),
	GATE(CLK_GOUT_PERIC2_RSTNSYNC_USI_I2C, "gout_peric2_rstnsync_usi_i2c",
	     "dout_peric2_usi_i2c", CLK_CON_GAT_RSTNSYNC_CLK_PERIC2_USI_I2C, 21,
	     CLK_SET_RATE_PARENT, 0),
	GATE(CLK_GOUT_PERIC2_SYSREG_PCLK, "gout_peric2_sysreg_pclk",
	     "mout_peric2_bus_user", CLK_CON_GAT_SYSREG_PERIC2_PCLK, 21,
	     CLK_IS_CRITICAL, 0),
	GATE(CLK_GOUT_PERIC2_USI09_I2C_IPCLK, "gout_peric2_usi09_i2c_ipclk",
	     "gout_peric2_rstnsync_usi_i2c", CLK_CON_GAT_PERIC2_TOP1_IPCLK_1,
	     21, CLK_SET_RATE_PARENT, 0),
	GATE(CLK_GOUT_PERIC2_USI09_I2C_PCLK, "gout_peric2_usi09_i2c_pclk",
	     "mout_peric2_bus_user", CLK_CON_GAT_PERIC2_TOP1_PCLK_1, 21, 0, 0),
};

#define PERIC2_NR_CLKS		(CLK_GOUT_PERIC2_USI09_I2C_PCLK + 1)

static const struct samsung_cmu_info peric2_cmu_info __initconst = {
	.mux_clks		= peric2_mux_clks,
	.nr_mux_clks		= ARRAY_SIZE(peric2_mux_clks),
	.div_clks		= peric2_div_clks,
	.nr_div_clks		= ARRAY_SIZE(peric2_div_clks),
	.gate_clks		= peric2_gate_clks,
	.nr_gate_clks		= ARRAY_SIZE(peric2_gate_clks),
	.nr_clk_ids		= PERIC2_NR_CLKS,
	.clk_regs		= peric2_clk_regs,
	.nr_clk_regs		= ARRAY_SIZE(peric2_clk_regs),
	.clk_name		= "bus",
};

/* ---- CMU_AUD (0x18c00000) ----------------------------------------------- */

#define PLL_LOCKTIME_PLL_AUD0					0x0000
#define PLL_LOCKTIME_PLL_AUD1					0x0004
#define PLL_CON0_PLL_AUD0					0x0100
#define PLL_CON3_PLL_AUD0					0x010c
#define PLL_CON0_PLL_AUD1					0x0140
#define PLL_CON3_PLL_AUD1					0x014c

#define PLL_CON0_MUX_CLKCMU_AUD_CPU_USER			0x0600
#define PLL_CON0_MUX_CLKCMU_AUD_BUS_USER			0x0610
#define PLL_CON0_MUX_CP_PCMC_CLK_USER				0x0620

#define CLK_CON_MUX_MUX_CLK_AUD_CNT				0x1000
#define CLK_CON_MUX_MUX_CLK_AUD_CPU				0x1004
#define CLK_CON_MUX_MUX_CLK_AUD_DSIF				0x1008
#define CLK_CON_MUX_MUX_CLK_AUD_UAIF0				0x100c
#define CLK_CON_MUX_MUX_CLK_AUD_UAIF1				0x1010
#define CLK_CON_MUX_MUX_CLK_AUD_UAIF2				0x1014
#define CLK_CON_MUX_MUX_CLK_AUD_UAIF3				0x1018
#define CLK_CON_MUX_MUX_CLK_AUD_UAIF4				0x101c
#define CLK_CON_MUX_MUX_CLK_AUD_UAIF5				0x1020
#define CLK_CON_MUX_MUX_CLK_AUD_UAIF6				0x1024
#define CLK_CON_MUX_MUX_CLK_AUD_BUS				0x102c
#define CLK_CON_MUX_MUX_CLK_AUD_PCMC				0x1030

#define CLK_CON_DIV_DIV_CLK_AUD_AUDIF				0x1800
#define CLK_CON_DIV_DIV_CLK_AUD_BUS				0x1804
#define CLK_CON_DIV_DIV_CLK_AUD_BUSP				0x1808
#define CLK_CON_DIV_DIV_CLK_AUD_CNT				0x180c
#define CLK_CON_DIV_DIV_CLK_AUD_CPU_ACLK			0x1810
#define CLK_CON_DIV_DIV_CLK_AUD_CPU_PCLKDBG			0x1814
#define CLK_CON_DIV_CLKAUD_VTS_DMIC0				0x1818
#define CLK_CON_DIV_DIV_CLK_AUD_DMIC1				0x181c
#define CLK_CON_DIV_DIV_CLK_AUD_DSIF				0x1820
#define CLK_CON_DIV_DIV_CLK_AUD_CPU				0x1824
#define CLK_CON_DIV_DIV_CLK_AUD_SCLK				0x1828
#define CLK_CON_DIV_DIV_CLK_AUD_UAIF0				0x182c
#define CLK_CON_DIV_DIV_CLK_AUD_UAIF1				0x1830
#define CLK_CON_DIV_DIV_CLK_AUD_UAIF2				0x1834
#define CLK_CON_DIV_DIV_CLK_AUD_UAIF3				0x1838
#define CLK_CON_DIV_DIV_CLK_AUD_UAIF4				0x183c
#define CLK_CON_DIV_DIV_CLK_AUD_UAIF5				0x1840
#define CLK_CON_DIV_DIV_CLK_AUD_UAIF6				0x1844
#define CLK_CON_DIV_CLKAUD_HSI0_BUS				0x1848
#define CLK_CON_DIV_CLKAUD_HSI0_USB31DRD			0x184c
#define CLK_CON_DIV_DIV_CLK_AUD_PCMC				0x1850

#define CLK_CON_GAT_GATE_CLKAUD_VTS_DMIC0			0x2000
#define CLK_CON_GAT_CLKAUD_VTS_DMIC1				0x2004
#define CLK_CON_GAT_AUD_CMU_AUD_PCLK				0x2008
#define CLK_CON_GAT_RSTNSYNC_CLK_AUD_OSCCLK			0x200c
#define CLK_CON_GAT_ABOX_ACLK					0x2010
#define CLK_CON_GAT_ABOX_ACLK_IRQ				0x2014
#define CLK_CON_GAT_ABOX_BCLK_CNT				0x2018
#define CLK_CON_GAT_ABOX_BCLK_DSIF				0x201c
#define CLK_CON_GAT_ABOX_BCLK_UAIF0				0x2020
#define CLK_CON_GAT_ABOX_BCLK_UAIF1				0x2024
#define CLK_CON_GAT_ABOX_BCLK_UAIF2				0x2028
#define CLK_CON_GAT_ABOX_BCLK_UAIF3				0x202c
#define CLK_CON_GAT_ABOX_BCLK_UAIF4				0x2030
#define CLK_CON_GAT_ABOX_BCLK_UAIF5				0x2034
#define CLK_CON_GAT_ABOX_BCLK_UAIF6				0x2038
#define CLK_CON_GAT_ABOX_CCLK_ASB				0x203c
#define CLK_CON_GAT_ABOX_CCLK_CA32				0x2040
#define CLK_CON_GAT_ABOX_CCLK_DAP				0x2044
#define CLK_CON_GAT_ABOX_SCLK					0x2048
#define CLK_CON_GAT_AD_APB_SMMU_AUD_PCLKM			0x204c
#define CLK_CON_GAT_AD_APB_SMMU_AUD_NS1_PCLKM			0x2050
#define CLK_CON_GAT_AD_APB_SMMU_AUD_S_PCLKM			0x2054
#define CLK_CON_GAT_LHM_AXI_P_AUD_I_CLK				0x2058
#define CLK_CON_GAT_LHS_AXI_D_AUD_I_CLK				0x205c
#define CLK_CON_GAT_PERI_AXI_ASB_ACLKM				0x2060
#define CLK_CON_GAT_PERI_AXI_ASB_PCLK				0x2064
#define CLK_CON_GAT_PPMU_AUD_ACLK				0x2068
#define CLK_CON_GAT_PPMU_AUD_PCLK				0x206c
#define CLK_CON_GAT_RSTNSYNC_CLK_AUD_BUSP			0x2070
#define CLK_CON_GAT_RSTNSYNC_CLK_AUD_BUSD			0x2074
#define CLK_CON_GAT_RSTNSYNC_CLK_AUD_CNT			0x2078
#define CLK_CON_GAT_RSTNSYNC_CLK_AUD_CPU0_SW_RESET		0x207c
#define CLK_CON_GAT_RSTNSYNC_CLK_AUD_CPU1_SW_RESET		0x2080
#define CLK_CON_GAT_RSTNSYNC_CLK_AUD_CPU_ACLK			0x2084
#define CLK_CON_GAT_RSTNSYNC_CLK_AUD_CPU_CLKIN			0x2088
#define CLK_CON_GAT_RSTNSYNC_CLK_AUD_CPU_PCLKDBG		0x208c
#define CLK_CON_GAT_RSTNSYNC_CLK_AUD_DSIF			0x2090
#define CLK_CON_GAT_RSTNSYNC_CLK_AUD_SCLK			0x2094
#define CLK_CON_GAT_RSTNSYNC_CLK_AUD_UAIF0			0x2098
#define CLK_CON_GAT_RSTNSYNC_CLK_AUD_UAIF1			0x209c
#define CLK_CON_GAT_RSTNSYNC_CLK_AUD_UAIF2			0x20a0
#define CLK_CON_GAT_RSTNSYNC_CLK_AUD_UAIF3			0x20a4
#define CLK_CON_GAT_RSTNSYNC_CLK_AUD_UAIF4			0x20a8
#define CLK_CON_GAT_RSTNSYNC_CLK_AUD_UAIF5			0x20ac
#define CLK_CON_GAT_RSTNSYNC_CLK_AUD_UAIF6			0x20b0
#define CLK_CON_GAT_SMMU_AUD_CLK_S1				0x20b4
#define CLK_CON_GAT_SMMU_AUD_CLK_S2				0x20b8
#define CLK_CON_GAT_SYSREG_AUD_PCLK				0x20bc
#define CLK_CON_GAT_VGEN_LITE_AUD_CLK				0x20c0
#define CLK_CON_GAT_WDT_AUD_PCLK				0x20c4
#define CLK_CON_GAT_GATE_CLKAUD_HSI0_BUS			0x20c8
#define CLK_CON_GAT_GATE_CLKAUD_HSI0_USB31DRD			0x20cc
#define CLK_CON_GAT_ABOX_PCMC_CLK				0x20d0
#define CLK_CON_GAT_ABOX_XCLK					0x20d4
#define CLK_CON_GAT_AXI_US_32TO128_ACLK				0x20d8
#define CLK_CON_GAT_BAAW_D_AUDVTS_I_PCLK			0x20dc
#define CLK_CON_GAT_D_TZPC_AUD_PCLK				0x20e0
#define CLK_CON_GAT_ABOX_C2A1_CLK				0x20e4
#define CLK_CON_GAT_ABOX_C2A0_CLK				0x20e8
#define CLK_CON_GAT_LHM_AXI_D_HSI0AUD_I_CLK			0x20ec
#define CLK_CON_GAT_LHS_AXI_D_AUDHSI0_I_CLK			0x20f8
#define CLK_CON_GAT_LHS_AXI_D_AUDVTS_I_CLK			0x20fc
#define CLK_CON_GAT_MAILBOX_AUD0_PCLK				0x2100
#define CLK_CON_GAT_MAILBOX_AUD1_PCLK				0x2104
#define CLK_CON_GAT_MAILBOX_AUD2_PCLK				0x2108
#define CLK_CON_GAT_MAILBOX_AUD3_PCLK				0x210c
#define CLK_CON_GAT_RSTNSYNC_CLK_AUD_PCMC			0x2110
#define CLK_CON_GAT_TREX_AUD_CLK				0x2114
#define CLK_CON_GAT_TREX_AUD_PCLK				0x2118

#define DMYQCH_CON_ABOX_QCH_CPU					0x3000
#define QCH_CON_ABOX_QCH_ACLK					0x301c
#define QCH_CON_ABOX_QCH_BCLK0					0x3020
#define QCH_CON_ABOX_QCH_BCLK1					0x3024
#define QCH_CON_ABOX_QCH_BCLK2					0x3028
#define QCH_CON_ABOX_QCH_BCLK3					0x302c
#define QCH_CON_ABOX_QCH_BCLK4					0x3030
#define QCH_CON_ABOX_QCH_BCLK5					0x3034
#define QCH_CON_ABOX_QCH_BCLK6					0x3038
#define QCH_CON_ABOX_QCH_BCLK_DSIF				0x303c
#define QCH_CON_ABOX_QCH_CCLK_ASB				0x3040
#define QCH_CON_ABOX_QCH_CNT					0x3044
#define QCH_CON_ABOX_QCH_SCLK					0x3048
#define QCH_CON_AUD_CMU_AUD_QCH					0x304c
#define QCH_CON_LHM_AXI_P_AUD_QCH				0x3050
#define QCH_CON_LHS_AXI_D_AUD_QCH				0x3054
#define QCH_CON_PPMU_AUD_QCH					0x3058
#define QCH_CON_RSTNSYNC_CLK_AUD_CPU0_SW_RESET_QCH		0x305c
#define QCH_CON_RSTNSYNC_CLK_AUD_CPU1_SW_RESET_QCH		0x3060
#define QCH_CON_RSTNSYNC_CLK_AUD_CPU_PCLKDBG_QCH		0x3064
#define QCH_CON_SMMU_AUD_QCH_S1					0x3068
#define QCH_CON_SMMU_AUD_QCH_S2					0x306c
#define QCH_CON_SYSREG_AUD_QCH					0x3070
#define QCH_CON_VGEN_LITE_AUD_QCH				0x3074
#define QCH_CON_WDT_AUD_QCH					0x3078
#define QCH_CON_ABOX_QCH_C2A0					0x30ac
#define QCH_CON_ABOX_QCH_C2A1					0x30b0
#define QCH_CON_ABOX_QCH_PCMC_CLK				0x30bc
#define QCH_CON_ABOX_QCH_XCLK					0x30c0
#define QCH_CON_BAAW_D_AUDVTS_QCH				0x30c4
#define QCH_CON_D_TZPC_AUD_QCH					0x30c8
#define QCH_CON_LHM_AXI_D_HSI0AUD_QCH				0x30d4
#define QCH_CON_LHS_AXI_D_AUDHSI0_QCH				0x30e0
#define QCH_CON_LHS_AXI_D_AUDVTS_QCH				0x30e4
#define QCH_CON_MAILBOX_AUD0_QCH				0x30e8
#define QCH_CON_MAILBOX_AUD1_QCH				0x30ec
#define QCH_CON_MAILBOX_AUD2_QCH				0x30f0
#define QCH_CON_MAILBOX_AUD3_QCH				0x30f4
#define QCH_CON_TREX_AUD_QCH					0x30f8

static const unsigned long aud_clk_regs[] __initconst = {
	PLL_LOCKTIME_PLL_AUD0,
	PLL_LOCKTIME_PLL_AUD1,
	PLL_CON0_PLL_AUD0,
	PLL_CON3_PLL_AUD0,
	PLL_CON0_PLL_AUD1,
	PLL_CON3_PLL_AUD1,
	PLL_CON0_MUX_CLKCMU_AUD_CPU_USER,
	PLL_CON0_MUX_CLKCMU_AUD_BUS_USER,
	PLL_CON0_MUX_CP_PCMC_CLK_USER,
	CLK_CON_MUX_MUX_CLK_AUD_CNT,
	CLK_CON_MUX_MUX_CLK_AUD_CPU,
	CLK_CON_MUX_MUX_CLK_AUD_DSIF,
	CLK_CON_MUX_MUX_CLK_AUD_UAIF0,
	CLK_CON_MUX_MUX_CLK_AUD_UAIF1,
	CLK_CON_MUX_MUX_CLK_AUD_UAIF2,
	CLK_CON_MUX_MUX_CLK_AUD_UAIF3,
	CLK_CON_MUX_MUX_CLK_AUD_UAIF4,
	CLK_CON_MUX_MUX_CLK_AUD_UAIF5,
	CLK_CON_MUX_MUX_CLK_AUD_UAIF6,
	CLK_CON_MUX_MUX_CLK_AUD_BUS,
	CLK_CON_MUX_MUX_CLK_AUD_PCMC,
	CLK_CON_DIV_DIV_CLK_AUD_AUDIF,
	CLK_CON_DIV_DIV_CLK_AUD_BUS,
	CLK_CON_DIV_DIV_CLK_AUD_BUSP,
	CLK_CON_DIV_DIV_CLK_AUD_CNT,
	CLK_CON_DIV_DIV_CLK_AUD_CPU_ACLK,
	CLK_CON_DIV_DIV_CLK_AUD_CPU_PCLKDBG,
	CLK_CON_DIV_CLKAUD_VTS_DMIC0,
	CLK_CON_DIV_DIV_CLK_AUD_DMIC1,
	CLK_CON_DIV_DIV_CLK_AUD_DSIF,
	CLK_CON_DIV_DIV_CLK_AUD_CPU,
	CLK_CON_DIV_DIV_CLK_AUD_SCLK,
	CLK_CON_DIV_DIV_CLK_AUD_UAIF0,
	CLK_CON_DIV_DIV_CLK_AUD_UAIF1,
	CLK_CON_DIV_DIV_CLK_AUD_UAIF2,
	CLK_CON_DIV_DIV_CLK_AUD_UAIF3,
	CLK_CON_DIV_DIV_CLK_AUD_UAIF4,
	CLK_CON_DIV_DIV_CLK_AUD_UAIF5,
	CLK_CON_DIV_DIV_CLK_AUD_UAIF6,
	CLK_CON_DIV_CLKAUD_HSI0_BUS,
	CLK_CON_DIV_CLKAUD_HSI0_USB31DRD,
	CLK_CON_DIV_DIV_CLK_AUD_PCMC,
	CLK_CON_GAT_GATE_CLKAUD_VTS_DMIC0,
	CLK_CON_GAT_CLKAUD_VTS_DMIC1,
	CLK_CON_GAT_AUD_CMU_AUD_PCLK,
	CLK_CON_GAT_RSTNSYNC_CLK_AUD_OSCCLK,
	CLK_CON_GAT_ABOX_ACLK,
	CLK_CON_GAT_ABOX_ACLK_IRQ,
	CLK_CON_GAT_ABOX_BCLK_CNT,
	CLK_CON_GAT_ABOX_BCLK_DSIF,
	CLK_CON_GAT_ABOX_BCLK_UAIF0,
	CLK_CON_GAT_ABOX_BCLK_UAIF1,
	CLK_CON_GAT_ABOX_BCLK_UAIF2,
	CLK_CON_GAT_ABOX_BCLK_UAIF3,
	CLK_CON_GAT_ABOX_BCLK_UAIF4,
	CLK_CON_GAT_ABOX_BCLK_UAIF5,
	CLK_CON_GAT_ABOX_BCLK_UAIF6,
	CLK_CON_GAT_ABOX_CCLK_ASB,
	CLK_CON_GAT_ABOX_CCLK_CA32,
	CLK_CON_GAT_ABOX_CCLK_DAP,
	CLK_CON_GAT_ABOX_SCLK,
	CLK_CON_GAT_AD_APB_SMMU_AUD_PCLKM,
	CLK_CON_GAT_AD_APB_SMMU_AUD_NS1_PCLKM,
	CLK_CON_GAT_AD_APB_SMMU_AUD_S_PCLKM,
	CLK_CON_GAT_LHM_AXI_P_AUD_I_CLK,
	CLK_CON_GAT_LHS_AXI_D_AUD_I_CLK,
	CLK_CON_GAT_PERI_AXI_ASB_ACLKM,
	CLK_CON_GAT_PERI_AXI_ASB_PCLK,
	CLK_CON_GAT_PPMU_AUD_ACLK,
	CLK_CON_GAT_PPMU_AUD_PCLK,
	CLK_CON_GAT_RSTNSYNC_CLK_AUD_BUSP,
	CLK_CON_GAT_RSTNSYNC_CLK_AUD_BUSD,
	CLK_CON_GAT_RSTNSYNC_CLK_AUD_CNT,
	CLK_CON_GAT_RSTNSYNC_CLK_AUD_CPU0_SW_RESET,
	CLK_CON_GAT_RSTNSYNC_CLK_AUD_CPU1_SW_RESET,
	CLK_CON_GAT_RSTNSYNC_CLK_AUD_CPU_ACLK,
	CLK_CON_GAT_RSTNSYNC_CLK_AUD_CPU_CLKIN,
	CLK_CON_GAT_RSTNSYNC_CLK_AUD_CPU_PCLKDBG,
	CLK_CON_GAT_RSTNSYNC_CLK_AUD_DSIF,
	CLK_CON_GAT_RSTNSYNC_CLK_AUD_SCLK,
	CLK_CON_GAT_RSTNSYNC_CLK_AUD_UAIF0,
	CLK_CON_GAT_RSTNSYNC_CLK_AUD_UAIF1,
	CLK_CON_GAT_RSTNSYNC_CLK_AUD_UAIF2,
	CLK_CON_GAT_RSTNSYNC_CLK_AUD_UAIF3,
	CLK_CON_GAT_RSTNSYNC_CLK_AUD_UAIF4,
	CLK_CON_GAT_RSTNSYNC_CLK_AUD_UAIF5,
	CLK_CON_GAT_RSTNSYNC_CLK_AUD_UAIF6,
	CLK_CON_GAT_SMMU_AUD_CLK_S1,
	CLK_CON_GAT_SMMU_AUD_CLK_S2,
	CLK_CON_GAT_SYSREG_AUD_PCLK,
	CLK_CON_GAT_VGEN_LITE_AUD_CLK,
	CLK_CON_GAT_WDT_AUD_PCLK,
	CLK_CON_GAT_GATE_CLKAUD_HSI0_BUS,
	CLK_CON_GAT_GATE_CLKAUD_HSI0_USB31DRD,
	CLK_CON_GAT_ABOX_PCMC_CLK,
	CLK_CON_GAT_ABOX_XCLK,
	CLK_CON_GAT_AXI_US_32TO128_ACLK,
	CLK_CON_GAT_BAAW_D_AUDVTS_I_PCLK,
	CLK_CON_GAT_D_TZPC_AUD_PCLK,
	CLK_CON_GAT_ABOX_C2A1_CLK,
	CLK_CON_GAT_ABOX_C2A0_CLK,
	CLK_CON_GAT_LHM_AXI_D_HSI0AUD_I_CLK,
	CLK_CON_GAT_LHS_AXI_D_AUDHSI0_I_CLK,
	CLK_CON_GAT_LHS_AXI_D_AUDVTS_I_CLK,
	CLK_CON_GAT_MAILBOX_AUD0_PCLK,
	CLK_CON_GAT_MAILBOX_AUD1_PCLK,
	CLK_CON_GAT_MAILBOX_AUD2_PCLK,
	CLK_CON_GAT_MAILBOX_AUD3_PCLK,
	CLK_CON_GAT_RSTNSYNC_CLK_AUD_PCMC,
	CLK_CON_GAT_TREX_AUD_CLK,
	CLK_CON_GAT_TREX_AUD_PCLK,
};

static const unsigned long aud_qch_regs[] __initconst = {
	DMYQCH_CON_ABOX_QCH_CPU,
	QCH_CON_ABOX_QCH_ACLK,
	QCH_CON_ABOX_QCH_BCLK0,
	QCH_CON_ABOX_QCH_BCLK1,
	QCH_CON_ABOX_QCH_BCLK2,
	QCH_CON_ABOX_QCH_BCLK3,
	QCH_CON_ABOX_QCH_BCLK4,
	QCH_CON_ABOX_QCH_BCLK5,
	QCH_CON_ABOX_QCH_BCLK6,
	QCH_CON_ABOX_QCH_BCLK_DSIF,
	QCH_CON_ABOX_QCH_CCLK_ASB,
	QCH_CON_ABOX_QCH_CNT,
	QCH_CON_ABOX_QCH_SCLK,
	QCH_CON_AUD_CMU_AUD_QCH,
	QCH_CON_LHM_AXI_P_AUD_QCH,
	QCH_CON_LHS_AXI_D_AUD_QCH,
	QCH_CON_PPMU_AUD_QCH,
	QCH_CON_RSTNSYNC_CLK_AUD_CPU0_SW_RESET_QCH,
	QCH_CON_RSTNSYNC_CLK_AUD_CPU1_SW_RESET_QCH,
	QCH_CON_RSTNSYNC_CLK_AUD_CPU_PCLKDBG_QCH,
	QCH_CON_SMMU_AUD_QCH_S1,
	QCH_CON_SMMU_AUD_QCH_S2,
	QCH_CON_SYSREG_AUD_QCH,
	QCH_CON_VGEN_LITE_AUD_QCH,
	QCH_CON_WDT_AUD_QCH,
	QCH_CON_ABOX_QCH_C2A0,
	QCH_CON_ABOX_QCH_C2A1,
	QCH_CON_ABOX_QCH_PCMC_CLK,
	QCH_CON_ABOX_QCH_XCLK,
	QCH_CON_BAAW_D_AUDVTS_QCH,
	QCH_CON_D_TZPC_AUD_QCH,
	QCH_CON_LHM_AXI_D_HSI0AUD_QCH,
	QCH_CON_LHS_AXI_D_AUDHSI0_QCH,
	QCH_CON_LHS_AXI_D_AUDVTS_QCH,
	QCH_CON_MAILBOX_AUD0_QCH,
	QCH_CON_MAILBOX_AUD1_QCH,
	QCH_CON_MAILBOX_AUD2_QCH,
	QCH_CON_MAILBOX_AUD3_QCH,
	QCH_CON_TREX_AUD_QCH,
};

/*
 * PLL_AUD0/1 use boot-programmed fractional settings in CON8 (1179.648 / 67.7376 MHz);
 * register without rate tables (read-only integer min_ops) until manual rate switching is needed.
 */
static const struct samsung_pll_clock aud_pll_clks[] __initconst = {
	PLL(pll_0822x, CLK_FOUT_AUD0_PLL, "fout_aud0_pll", "oscclk",
	    PLL_LOCKTIME_PLL_AUD0, PLL_CON3_PLL_AUD0, NULL),
	PLL(pll_0822x, CLK_FOUT_AUD1_PLL, "fout_aud1_pll", "oscclk",
	    PLL_LOCKTIME_PLL_AUD1, PLL_CON3_PLL_AUD1, NULL),
};

static const struct samsung_fixed_rate_clock aud_fixed_clks[] __initconst = {
	FRATE(0, "ioclk_audiocdclk0", NULL, 0, 10000000),
	FRATE(0, "ioclk_audiocdclk1", NULL, 0, 10000000),
	FRATE(0, "ioclk_audiocdclk2", NULL, 0, 10000000),
	FRATE(0, "ioclk_audiocdclk3", NULL, 0, 10000000),
	FRATE(0, "ioclk_audiocdclk4", NULL, 0, 10000000),
	FRATE(0, "ioclk_audiocdclk5", NULL, 0, 10000000),
	FRATE(0, "audio_lif_bclki", NULL, 0, 100000000),
	FRATE(0, "clkio_aud_dsif", NULL, 0, 100000000),
	FRATE(0, "cp_pcmc_clk", NULL, 0, 49152000),
};

PNAME(mout_aud0_pll_p) = { "oscclk", "fout_aud0_pll" };
PNAME(mout_aud1_pll_p) = { "oscclk", "fout_aud1_pll" };
PNAME(mout_aud_cpu_user_p) = { "oscclk", "dout_cmu_aud_cpu" };
PNAME(mout_aud_bus_user_p) = { "oscclk", "dout_cmu_aud_bus" };
PNAME(mout_aud_cp_pcmc_user_p) = { "oscclk", "cp_pcmc_clk" };
PNAME(mout_aud_cnt_p) = { "dout_aud_audif", "mout_aud1_pll" };
PNAME(mout_aud_cpu_p) = { "dout_aud_cpu", "mout_aud_cpu_user" };
PNAME(mout_aud_dsif_p) = { "dout_aud_dsif", "clkio_aud_dsif" };
PNAME(mout_aud_uaif0_p) = {
	"dout_aud_audif", "mout_aud1_pll", "ioclk_audiocdclk0", "oscclk",
};
PNAME(mout_aud_uaif1_p) = {
	"dout_aud_audif", "mout_aud1_pll", "ioclk_audiocdclk1", "oscclk",
};
PNAME(mout_aud_uaif2_p) = {
	"dout_aud_audif", "mout_aud1_pll", "ioclk_audiocdclk2", "oscclk",
};
PNAME(mout_aud_uaif3_p) = {
	"dout_aud_audif", "mout_aud1_pll", "ioclk_audiocdclk3", "oscclk",
};
PNAME(mout_aud_uaif4_p) = {
	"dout_aud_audif", "mout_aud1_pll", "ioclk_audiocdclk4", "oscclk",
};
PNAME(mout_aud_uaif5_p) = {
	"dout_aud_audif", "mout_aud1_pll", "ioclk_audiocdclk5", "oscclk",
};
PNAME(mout_aud_uaif6_p) = {
	"dout_aud_audif", "mout_aud1_pll", "audio_lif_bclki", "oscclk",
};
PNAME(mout_aud_bus_p) = { "dout_aud_bus", "mout_aud_bus_user" };
PNAME(mout_aud_pcmc_p) = { "mout_aud_cp_pcmc_user", "dout_aud_pcmc" };

static const struct samsung_mux_clock aud_mux_clks[] __initconst = {
	MUX(CLK_MOUT_AUD0_PLL, "mout_aud0_pll", mout_aud0_pll_p,
	    PLL_CON0_PLL_AUD0, 4, 1),
	MUX(CLK_MOUT_AUD1_PLL, "mout_aud1_pll", mout_aud1_pll_p,
	    PLL_CON0_PLL_AUD1, 4, 1),
	MUX(CLK_MOUT_AUD_CPU_USER, "mout_aud_cpu_user", mout_aud_cpu_user_p,
	    PLL_CON0_MUX_CLKCMU_AUD_CPU_USER, 4, 1),
	MUX(CLK_MOUT_AUD_BUS_USER, "mout_aud_bus_user", mout_aud_bus_user_p,
	    PLL_CON0_MUX_CLKCMU_AUD_BUS_USER, 4, 1),
	MUX(CLK_MOUT_AUD_CP_PCMC_USER, "mout_aud_cp_pcmc_user",
	    mout_aud_cp_pcmc_user_p, PLL_CON0_MUX_CP_PCMC_CLK_USER, 4, 1),
	MUX(CLK_MOUT_AUD_CNT, "mout_aud_cnt", mout_aud_cnt_p,
	    CLK_CON_MUX_MUX_CLK_AUD_CNT, 0, 1),
	MUX(CLK_MOUT_AUD_CPU, "mout_aud_cpu", mout_aud_cpu_p,
	    CLK_CON_MUX_MUX_CLK_AUD_CPU, 0, 1),
	MUX(CLK_MOUT_AUD_DSIF, "mout_aud_dsif", mout_aud_dsif_p,
	    CLK_CON_MUX_MUX_CLK_AUD_DSIF, 0, 1),
	MUX(CLK_MOUT_AUD_UAIF0, "mout_aud_uaif0", mout_aud_uaif0_p,
	    CLK_CON_MUX_MUX_CLK_AUD_UAIF0, 0, 2),
	MUX(CLK_MOUT_AUD_UAIF1, "mout_aud_uaif1", mout_aud_uaif1_p,
	    CLK_CON_MUX_MUX_CLK_AUD_UAIF1, 0, 2),
	MUX(CLK_MOUT_AUD_UAIF2, "mout_aud_uaif2", mout_aud_uaif2_p,
	    CLK_CON_MUX_MUX_CLK_AUD_UAIF2, 0, 2),
	MUX(CLK_MOUT_AUD_UAIF3, "mout_aud_uaif3", mout_aud_uaif3_p,
	    CLK_CON_MUX_MUX_CLK_AUD_UAIF3, 0, 2),
	MUX(CLK_MOUT_AUD_UAIF4, "mout_aud_uaif4", mout_aud_uaif4_p,
	    CLK_CON_MUX_MUX_CLK_AUD_UAIF4, 0, 2),
	MUX(CLK_MOUT_AUD_UAIF5, "mout_aud_uaif5", mout_aud_uaif5_p,
	    CLK_CON_MUX_MUX_CLK_AUD_UAIF5, 0, 2),
	MUX(CLK_MOUT_AUD_UAIF6, "mout_aud_uaif6", mout_aud_uaif6_p,
	    CLK_CON_MUX_MUX_CLK_AUD_UAIF6, 0, 2),
	MUX(CLK_MOUT_AUD_BUS, "mout_aud_bus", mout_aud_bus_p,
	    CLK_CON_MUX_MUX_CLK_AUD_BUS, 0, 1),
	MUX(CLK_MOUT_AUD_PCMC, "mout_aud_pcmc", mout_aud_pcmc_p,
	    CLK_CON_MUX_MUX_CLK_AUD_PCMC, 0, 1),
};

static const struct samsung_div_clock aud_div_clks[] __initconst = {
	DIV(CLK_DOUT_AUD_AUDIF, "dout_aud_audif", "mout_aud0_pll",
	    CLK_CON_DIV_DIV_CLK_AUD_AUDIF, 0, 9),
	DIV(CLK_DOUT_AUD_BUS, "dout_aud_bus", "mout_aud0_pll",
	    CLK_CON_DIV_DIV_CLK_AUD_BUS, 0, 3),
	DIV(CLK_DOUT_AUD_BUSP, "dout_aud_busp", "mout_aud_bus",
	    CLK_CON_DIV_DIV_CLK_AUD_BUSP, 0, 2),
	DIV(CLK_DOUT_AUD_CNT, "dout_aud_cnt", "mout_aud_cnt",
	    CLK_CON_DIV_DIV_CLK_AUD_CNT, 0, 9),
	DIV(CLK_DOUT_AUD_CPU_ACLK, "dout_aud_cpu_aclk", "mout_aud_cpu",
	    CLK_CON_DIV_DIV_CLK_AUD_CPU_ACLK, 0, 3),
	DIV(CLK_DOUT_AUD_CPU_PCLKDBG, "dout_aud_cpu_pclkdbg", "mout_aud_cpu",
	    CLK_CON_DIV_DIV_CLK_AUD_CPU_PCLKDBG, 0, 3),
	DIV(CLK_DOUT_AUD_VTS_DMIC0, "dout_aud_vts_dmic0", "gout_aud_vts_dmic0",
	    CLK_CON_DIV_CLKAUD_VTS_DMIC0, 0, 5),
	DIV(CLK_DOUT_AUD_DMIC1, "dout_aud_dmic1", "mout_aud1_pll",
	    CLK_CON_DIV_DIV_CLK_AUD_DMIC1, 0, 2),
	DIV(CLK_DOUT_AUD_DSIF, "dout_aud_dsif", "mout_aud1_pll",
	    CLK_CON_DIV_DIV_CLK_AUD_DSIF, 0, 9),
	DIV(CLK_DOUT_AUD_CPU, "dout_aud_cpu", "mout_aud0_pll",
	    CLK_CON_DIV_DIV_CLK_AUD_CPU, 0, 4),
	DIV(CLK_DOUT_AUD_SCLK, "dout_aud_sclk", "dout_aud_audif",
	    CLK_CON_DIV_DIV_CLK_AUD_SCLK, 0, 9),
	DIV(CLK_DOUT_AUD_UAIF0, "dout_aud_uaif0", "mout_aud_uaif0",
	    CLK_CON_DIV_DIV_CLK_AUD_UAIF0, 0, 9),
	DIV(CLK_DOUT_AUD_UAIF1, "dout_aud_uaif1", "mout_aud_uaif1",
	    CLK_CON_DIV_DIV_CLK_AUD_UAIF1, 0, 9),
	DIV(CLK_DOUT_AUD_UAIF2, "dout_aud_uaif2", "mout_aud_uaif2",
	    CLK_CON_DIV_DIV_CLK_AUD_UAIF2, 0, 9),
	DIV(CLK_DOUT_AUD_UAIF3, "dout_aud_uaif3", "mout_aud_uaif3",
	    CLK_CON_DIV_DIV_CLK_AUD_UAIF3, 0, 9),
	DIV(CLK_DOUT_AUD_UAIF4, "dout_aud_uaif4", "mout_aud_uaif4",
	    CLK_CON_DIV_DIV_CLK_AUD_UAIF4, 0, 9),
	DIV(CLK_DOUT_AUD_UAIF5, "dout_aud_uaif5", "mout_aud_uaif5",
	    CLK_CON_DIV_DIV_CLK_AUD_UAIF5, 0, 9),
	DIV(CLK_DOUT_AUD_UAIF6, "dout_aud_uaif6", "mout_aud_uaif6",
	    CLK_CON_DIV_DIV_CLK_AUD_UAIF6, 0, 9),
	DIV(CLK_DOUT_AUD_HSI0_BUS, "dout_aud_hsi0_bus", "gout_aud_hsi0_bus",
	    CLK_CON_DIV_CLKAUD_HSI0_BUS, 0, 4),
	DIV(CLK_DOUT_AUD_HSI0_USB31DRD, "dout_aud_hsi0_usb31drd",
	    "gout_aud_hsi0_usb31drd", CLK_CON_DIV_CLKAUD_HSI0_USB31DRD, 0, 6),
	DIV(CLK_DOUT_AUD_PCMC, "dout_aud_pcmc", "mout_aud0_pll",
	    CLK_CON_DIV_DIV_CLK_AUD_PCMC, 0, 9),
};

static const struct samsung_gate_clock aud_gate_clks[] __initconst = {
	/*
	 * All 69 CMU_AUD gates are left enabled by sboot (0x00200000) under active
	 * BLK_AUD; protect them from clk_disable_unused() with CLK_IGNORE_UNUSED
	 * so dynamic consumer gating remains intact.
	 */
	GATE(CLK_GOUT_AUD_CMU_PCLK, "gout_aud_cmu_pclk", "mout_aud_bus",
	     CLK_CON_GAT_AUD_CMU_AUD_PCLK, 21, CLK_IGNORE_UNUSED, 0),
	GATE(CLK_GOUT_AUD_RSTNSYNC_OSCCLK, "gout_aud_rstnsync_oscclk",
	     "oscclk", CLK_CON_GAT_RSTNSYNC_CLK_AUD_OSCCLK, 21,
	     CLK_IGNORE_UNUSED, 0),
	GATE(CLK_GOUT_AUD_LHM_AXI_P, "gout_aud_lhm_axi_p", "dout_aud_busp",
	     CLK_CON_GAT_LHM_AXI_P_AUD_I_CLK, 21, CLK_IGNORE_UNUSED, 0),
	GATE(CLK_GOUT_AUD_RSTNSYNC_BUSP, "gout_aud_rstnsync_busp",
	     "dout_aud_busp", CLK_CON_GAT_RSTNSYNC_CLK_AUD_BUSP, 21,
	     CLK_IGNORE_UNUSED, 0),
	GATE(CLK_GOUT_AUD_RSTNSYNC_BUSD, "gout_aud_rstnsync_busd",
	     "mout_aud_bus", CLK_CON_GAT_RSTNSYNC_CLK_AUD_BUSD, 21,
	     CLK_IGNORE_UNUSED, 0),

	GATE(CLK_GOUT_AUD_VTS_DMIC0, "gout_aud_vts_dmic0", "mout_aud0_pll",
	     CLK_CON_GAT_GATE_CLKAUD_VTS_DMIC0, 21, CLK_IGNORE_UNUSED, 0),
	GATE(CLK_GOUT_AUD_VTS_DMIC1, "gout_aud_vts_dmic1", "dout_aud_dmic1",
	     CLK_CON_GAT_CLKAUD_VTS_DMIC1, 21,
	     CLK_SET_RATE_PARENT | CLK_IGNORE_UNUSED, 0),
	GATE(CLK_GOUT_AUD_ABOX_ACLK, "gout_aud_abox_aclk", "mout_aud_bus",
	     CLK_CON_GAT_ABOX_ACLK, 21, CLK_IGNORE_UNUSED, 0),
	GATE(CLK_GOUT_AUD_ABOX_ACLK_IRQ, "gout_aud_abox_aclk_irq",
	     "mout_aud_bus", CLK_CON_GAT_ABOX_ACLK_IRQ, 21,
	     CLK_IGNORE_UNUSED, 0),
	GATE(CLK_GOUT_AUD_ABOX_BCLK_CNT, "gout_aud_abox_bclk_cnt",
	     "dout_aud_cnt", CLK_CON_GAT_ABOX_BCLK_CNT, 21,
	     CLK_SET_RATE_PARENT | CLK_IGNORE_UNUSED, 0),
	GATE(CLK_GOUT_AUD_ABOX_BCLK_DSIF, "gout_aud_abox_bclk_dsif",
	     "mout_aud_dsif", CLK_CON_GAT_ABOX_BCLK_DSIF, 21,
	     CLK_SET_RATE_PARENT | CLK_IGNORE_UNUSED, 0),
	GATE(CLK_GOUT_AUD_ABOX_BCLK_UAIF0, "gout_aud_abox_bclk_uaif0",
	     "dout_aud_uaif0", CLK_CON_GAT_ABOX_BCLK_UAIF0, 21,
	     CLK_SET_RATE_PARENT | CLK_IGNORE_UNUSED, 0),
	GATE(CLK_GOUT_AUD_ABOX_BCLK_UAIF1, "gout_aud_abox_bclk_uaif1",
	     "dout_aud_uaif1", CLK_CON_GAT_ABOX_BCLK_UAIF1, 21,
	     CLK_SET_RATE_PARENT | CLK_IGNORE_UNUSED, 0),
	GATE(CLK_GOUT_AUD_ABOX_BCLK_UAIF2, "gout_aud_abox_bclk_uaif2",
	     "dout_aud_uaif2", CLK_CON_GAT_ABOX_BCLK_UAIF2, 21,
	     CLK_SET_RATE_PARENT | CLK_IGNORE_UNUSED, 0),
	GATE(CLK_GOUT_AUD_ABOX_BCLK_UAIF3, "gout_aud_abox_bclk_uaif3",
	     "dout_aud_uaif3", CLK_CON_GAT_ABOX_BCLK_UAIF3, 21,
	     CLK_SET_RATE_PARENT | CLK_IGNORE_UNUSED, 0),
	GATE(CLK_GOUT_AUD_ABOX_BCLK_UAIF4, "gout_aud_abox_bclk_uaif4",
	     "dout_aud_uaif4", CLK_CON_GAT_ABOX_BCLK_UAIF4, 21,
	     CLK_SET_RATE_PARENT | CLK_IGNORE_UNUSED, 0),
	GATE(CLK_GOUT_AUD_ABOX_BCLK_UAIF5, "gout_aud_abox_bclk_uaif5",
	     "dout_aud_uaif5", CLK_CON_GAT_ABOX_BCLK_UAIF5, 21,
	     CLK_SET_RATE_PARENT | CLK_IGNORE_UNUSED, 0),
	GATE(CLK_GOUT_AUD_ABOX_BCLK_UAIF6, "gout_aud_abox_bclk_uaif6",
	     "dout_aud_uaif6", CLK_CON_GAT_ABOX_BCLK_UAIF6, 21,
	     CLK_SET_RATE_PARENT | CLK_IGNORE_UNUSED, 0),
	GATE(CLK_GOUT_AUD_ABOX_CCLK_ASB, "gout_aud_abox_cclk_asb",
	     "dout_aud_cpu_aclk", CLK_CON_GAT_ABOX_CCLK_ASB, 21,
	     CLK_SET_RATE_PARENT | CLK_IGNORE_UNUSED, 0),
	GATE(CLK_GOUT_AUD_ABOX_CCLK_CA32, "gout_aud_abox_cclk_ca32",
	     "mout_aud_cpu", CLK_CON_GAT_ABOX_CCLK_CA32, 21,
	     CLK_SET_RATE_PARENT | CLK_IGNORE_UNUSED, 0),
	GATE(CLK_GOUT_AUD_ABOX_CCLK_DAP, "gout_aud_abox_cclk_dap",
	     "dout_aud_cpu_pclkdbg", CLK_CON_GAT_ABOX_CCLK_DAP, 21,
	     CLK_SET_RATE_PARENT | CLK_IGNORE_UNUSED, 0),
	GATE(CLK_GOUT_AUD_ABOX_SCLK, "gout_aud_abox_sclk", "dout_aud_sclk",
	     CLK_CON_GAT_ABOX_SCLK, 21,
	     CLK_SET_RATE_PARENT | CLK_IGNORE_UNUSED, 0),
	GATE(CLK_GOUT_AUD_AD_APB_SMMU_PCLKM, "gout_aud_ad_apb_smmu_pclkm",
	     "mout_aud_bus", CLK_CON_GAT_AD_APB_SMMU_AUD_PCLKM, 21,
	     CLK_IGNORE_UNUSED, 0),
	GATE(CLK_GOUT_AUD_AD_APB_SMMU_NS1_PCLKM,
	     "gout_aud_ad_apb_smmu_ns1_pclkm", "mout_aud_bus",
	     CLK_CON_GAT_AD_APB_SMMU_AUD_NS1_PCLKM, 21, CLK_IGNORE_UNUSED, 0),
	GATE(CLK_GOUT_AUD_AD_APB_SMMU_S_PCLKM, "gout_aud_ad_apb_smmu_s_pclkm",
	     "mout_aud_bus", CLK_CON_GAT_AD_APB_SMMU_AUD_S_PCLKM, 21,
	     CLK_IGNORE_UNUSED, 0),
	GATE(CLK_GOUT_AUD_LHS_AXI_D, "gout_aud_lhs_axi_d", "mout_aud_bus",
	     CLK_CON_GAT_LHS_AXI_D_AUD_I_CLK, 21, CLK_IGNORE_UNUSED, 0),
	GATE(CLK_GOUT_AUD_PERI_AXI_ASB_ACLKM, "gout_aud_peri_axi_asb_aclkm",
	     "mout_aud_bus", CLK_CON_GAT_PERI_AXI_ASB_ACLKM, 21,
	     CLK_IGNORE_UNUSED, 0),
	GATE(CLK_GOUT_AUD_PERI_AXI_ASB_PCLK, "gout_aud_peri_axi_asb_pclk",
	     "mout_aud_bus", CLK_CON_GAT_PERI_AXI_ASB_PCLK, 21,
	     CLK_IGNORE_UNUSED, 0),
	GATE(CLK_GOUT_AUD_PPMU_ACLK, "gout_aud_ppmu_aclk", "mout_aud_bus",
	     CLK_CON_GAT_PPMU_AUD_ACLK, 21, CLK_IGNORE_UNUSED, 0),
	GATE(CLK_GOUT_AUD_PPMU_PCLK, "gout_aud_ppmu_pclk", "mout_aud_bus",
	     CLK_CON_GAT_PPMU_AUD_PCLK, 21, CLK_IGNORE_UNUSED, 0),
	GATE(CLK_GOUT_AUD_RSTNSYNC_CNT, "gout_aud_rstnsync_cnt",
	     "dout_aud_cnt", CLK_CON_GAT_RSTNSYNC_CLK_AUD_CNT, 21,
	     CLK_SET_RATE_PARENT | CLK_IGNORE_UNUSED, 0),
	GATE(CLK_GOUT_AUD_RSTNSYNC_CPU0_SW_RESET,
	     "gout_aud_rstnsync_cpu0_sw_reset", "mout_aud_cpu",
	     CLK_CON_GAT_RSTNSYNC_CLK_AUD_CPU0_SW_RESET, 21,
	     CLK_IGNORE_UNUSED, 0),
	GATE(CLK_GOUT_AUD_RSTNSYNC_CPU1_SW_RESET,
	     "gout_aud_rstnsync_cpu1_sw_reset", "mout_aud_cpu",
	     CLK_CON_GAT_RSTNSYNC_CLK_AUD_CPU1_SW_RESET, 21,
	     CLK_IGNORE_UNUSED, 0),
	GATE(CLK_GOUT_AUD_RSTNSYNC_CPU_ACLK, "gout_aud_rstnsync_cpu_aclk",
	     "dout_aud_cpu_aclk", CLK_CON_GAT_RSTNSYNC_CLK_AUD_CPU_ACLK, 21,
	     CLK_SET_RATE_PARENT | CLK_IGNORE_UNUSED, 0),
	GATE(CLK_GOUT_AUD_RSTNSYNC_CPU_CLKIN, "gout_aud_rstnsync_cpu_clkin",
	     "mout_aud_cpu", CLK_CON_GAT_RSTNSYNC_CLK_AUD_CPU_CLKIN, 21,
	     CLK_IGNORE_UNUSED, 0),
	GATE(CLK_GOUT_AUD_RSTNSYNC_CPU_PCLKDBG, "gout_aud_rstnsync_cpu_pclkdbg",
	     "dout_aud_cpu_pclkdbg", CLK_CON_GAT_RSTNSYNC_CLK_AUD_CPU_PCLKDBG,
	     21, CLK_SET_RATE_PARENT | CLK_IGNORE_UNUSED, 0),
	GATE(CLK_GOUT_AUD_RSTNSYNC_DSIF, "gout_aud_rstnsync_dsif",
	     "mout_aud_dsif", CLK_CON_GAT_RSTNSYNC_CLK_AUD_DSIF, 21,
	     CLK_SET_RATE_PARENT | CLK_IGNORE_UNUSED, 0),
	GATE(CLK_GOUT_AUD_RSTNSYNC_SCLK, "gout_aud_rstnsync_sclk",
	     "dout_aud_sclk", CLK_CON_GAT_RSTNSYNC_CLK_AUD_SCLK, 21,
	     CLK_SET_RATE_PARENT | CLK_IGNORE_UNUSED, 0),
	GATE(CLK_GOUT_AUD_RSTNSYNC_UAIF0, "gout_aud_rstnsync_uaif0",
	     "dout_aud_uaif0", CLK_CON_GAT_RSTNSYNC_CLK_AUD_UAIF0, 21,
	     CLK_SET_RATE_PARENT | CLK_IGNORE_UNUSED, 0),
	GATE(CLK_GOUT_AUD_RSTNSYNC_UAIF1, "gout_aud_rstnsync_uaif1",
	     "dout_aud_uaif1", CLK_CON_GAT_RSTNSYNC_CLK_AUD_UAIF1, 21,
	     CLK_SET_RATE_PARENT | CLK_IGNORE_UNUSED, 0),
	GATE(CLK_GOUT_AUD_RSTNSYNC_UAIF2, "gout_aud_rstnsync_uaif2",
	     "dout_aud_uaif2", CLK_CON_GAT_RSTNSYNC_CLK_AUD_UAIF2, 21,
	     CLK_SET_RATE_PARENT | CLK_IGNORE_UNUSED, 0),
	GATE(CLK_GOUT_AUD_RSTNSYNC_UAIF3, "gout_aud_rstnsync_uaif3",
	     "dout_aud_uaif3", CLK_CON_GAT_RSTNSYNC_CLK_AUD_UAIF3, 21,
	     CLK_SET_RATE_PARENT | CLK_IGNORE_UNUSED, 0),
	GATE(CLK_GOUT_AUD_RSTNSYNC_UAIF4, "gout_aud_rstnsync_uaif4",
	     "dout_aud_uaif4", CLK_CON_GAT_RSTNSYNC_CLK_AUD_UAIF4, 21,
	     CLK_SET_RATE_PARENT | CLK_IGNORE_UNUSED, 0),
	GATE(CLK_GOUT_AUD_RSTNSYNC_UAIF5, "gout_aud_rstnsync_uaif5",
	     "dout_aud_uaif5", CLK_CON_GAT_RSTNSYNC_CLK_AUD_UAIF5, 21,
	     CLK_SET_RATE_PARENT | CLK_IGNORE_UNUSED, 0),
	GATE(CLK_GOUT_AUD_RSTNSYNC_UAIF6, "gout_aud_rstnsync_uaif6",
	     "dout_aud_uaif6", CLK_CON_GAT_RSTNSYNC_CLK_AUD_UAIF6, 21,
	     CLK_SET_RATE_PARENT | CLK_IGNORE_UNUSED, 0),
	GATE(CLK_GOUT_AUD_SMMU_CLK_S1, "gout_aud_sysmmu_clk_s1", "mout_aud_bus",
	     CLK_CON_GAT_SMMU_AUD_CLK_S1, 21, CLK_IGNORE_UNUSED, 0),
	GATE(CLK_GOUT_AUD_SMMU_CLK_S2, "gout_aud_sysmmu_clk_s2", "mout_aud_bus",
	     CLK_CON_GAT_SMMU_AUD_CLK_S2, 21, CLK_IGNORE_UNUSED, 0),
	GATE(CLK_GOUT_AUD_SYSREG_PCLK, "gout_aud_sysreg_pclk", "mout_aud_bus",
	     CLK_CON_GAT_SYSREG_AUD_PCLK, 21, CLK_IGNORE_UNUSED, 0),
	GATE(CLK_GOUT_AUD_VGEN_LITE_CLK, "gout_aud_vgen_lite_clk",
	     "dout_aud_busp", CLK_CON_GAT_VGEN_LITE_AUD_CLK, 21,
	     CLK_IGNORE_UNUSED, 0),
	GATE(CLK_GOUT_AUD_WDT_PCLK, "gout_aud_wdt_pclk", "mout_aud_bus",
	     CLK_CON_GAT_WDT_AUD_PCLK, 21, CLK_IGNORE_UNUSED, 0),
	GATE(CLK_GOUT_AUD_HSI0_BUS, "gout_aud_hsi0_bus", "mout_aud0_pll",
	     CLK_CON_GAT_GATE_CLKAUD_HSI0_BUS, 21, CLK_IGNORE_UNUSED, 0),
	GATE(CLK_GOUT_AUD_HSI0_USB31DRD, "gout_aud_hsi0_usb31drd",
	     "mout_aud0_pll", CLK_CON_GAT_GATE_CLKAUD_HSI0_USB31DRD, 21,
	     CLK_IGNORE_UNUSED, 0),
	GATE(CLK_GOUT_AUD_ABOX_PCMC_CLK, "gout_aud_abox_pcmc_clk",
	     "mout_aud_pcmc", CLK_CON_GAT_ABOX_PCMC_CLK, 21,
	     CLK_SET_RATE_PARENT | CLK_IGNORE_UNUSED, 0),
	GATE(CLK_GOUT_AUD_ABOX_XCLK, "gout_aud_abox_xclk", "mout_aud_bus",
	     CLK_CON_GAT_ABOX_XCLK, 21, CLK_IGNORE_UNUSED, 0),
	GATE(CLK_GOUT_AUD_AXI_US_32TO128_ACLK, "gout_aud_axi_us_32to128_aclk",
	     "mout_aud_bus", CLK_CON_GAT_AXI_US_32TO128_ACLK, 21,
	     CLK_IGNORE_UNUSED, 0),
	GATE(CLK_GOUT_AUD_BAAW_D_AUDVTS_PCLK, "gout_aud_baaw_d_audvts_pclk",
	     "dout_aud_busp", CLK_CON_GAT_BAAW_D_AUDVTS_I_PCLK, 21,
	     CLK_IGNORE_UNUSED, 0),
	GATE(CLK_GOUT_AUD_D_TZPC_PCLK, "gout_aud_d_tzpc_pclk", "dout_aud_busp",
	     CLK_CON_GAT_D_TZPC_AUD_PCLK, 21, CLK_IGNORE_UNUSED, 0),
	GATE(CLK_GOUT_AUD_ABOX_C2A1_CLK, "gout_aud_abox_c2a1_clk",
	     "mout_aud_bus", CLK_CON_GAT_ABOX_C2A1_CLK, 21,
	     CLK_IGNORE_UNUSED, 0),
	GATE(CLK_GOUT_AUD_ABOX_C2A0_CLK, "gout_aud_abox_c2a0_clk",
	     "mout_aud_bus", CLK_CON_GAT_ABOX_C2A0_CLK, 21,
	     CLK_IGNORE_UNUSED, 0),
	GATE(CLK_GOUT_AUD_LHM_AXI_D_HSI0AUD, "gout_aud_lhm_axi_d_hsi0aud",
	     "mout_aud_bus", CLK_CON_GAT_LHM_AXI_D_HSI0AUD_I_CLK, 21,
	     CLK_IGNORE_UNUSED, 0),
	GATE(CLK_GOUT_AUD_LHS_AXI_D_AUDHSI0, "gout_aud_lhs_axi_d_audhsi0",
	     "mout_aud_bus", CLK_CON_GAT_LHS_AXI_D_AUDHSI0_I_CLK, 21,
	     CLK_IGNORE_UNUSED, 0),
	GATE(CLK_GOUT_AUD_LHS_AXI_D_AUDVTS, "gout_aud_lhs_axi_d_audvts",
	     "mout_aud_bus", CLK_CON_GAT_LHS_AXI_D_AUDVTS_I_CLK, 21,
	     CLK_IGNORE_UNUSED, 0),
	GATE(CLK_GOUT_AUD_MAILBOX0_PCLK, "gout_aud_mailbox0_pclk",
	     "mout_aud_bus", CLK_CON_GAT_MAILBOX_AUD0_PCLK, 21,
	     CLK_IGNORE_UNUSED, 0),
	GATE(CLK_GOUT_AUD_MAILBOX1_PCLK, "gout_aud_mailbox1_pclk",
	     "mout_aud_bus", CLK_CON_GAT_MAILBOX_AUD1_PCLK, 21,
	     CLK_IGNORE_UNUSED, 0),
	GATE(CLK_GOUT_AUD_MAILBOX2_PCLK, "gout_aud_mailbox2_pclk",
	     "mout_aud_bus", CLK_CON_GAT_MAILBOX_AUD2_PCLK, 21,
	     CLK_IGNORE_UNUSED, 0),
	GATE(CLK_GOUT_AUD_MAILBOX3_PCLK, "gout_aud_mailbox3_pclk",
	     "mout_aud_bus", CLK_CON_GAT_MAILBOX_AUD3_PCLK, 21,
	     CLK_IGNORE_UNUSED, 0),
	GATE(CLK_GOUT_AUD_RSTNSYNC_PCMC, "gout_aud_rstnsync_pcmc",
	     "mout_aud_pcmc", CLK_CON_GAT_RSTNSYNC_CLK_AUD_PCMC, 21,
	     CLK_SET_RATE_PARENT | CLK_IGNORE_UNUSED, 0),
	GATE(CLK_GOUT_AUD_TREX_CLK, "gout_aud_trex_clk", "mout_aud_bus",
	     CLK_CON_GAT_TREX_AUD_CLK, 21, CLK_IGNORE_UNUSED, 0),
	GATE(CLK_GOUT_AUD_TREX_PCLK, "gout_aud_trex_pclk", "dout_aud_busp",
	     CLK_CON_GAT_TREX_AUD_PCLK, 21, CLK_IGNORE_UNUSED, 0),
};

#define AUD_NR_CLKS		(CLK_GOUT_AUD_TREX_PCLK + 1)

static const struct samsung_cmu_info aud_cmu_info __initconst = {
	.pll_clks		= aud_pll_clks,
	.nr_pll_clks		= ARRAY_SIZE(aud_pll_clks),
	.fixed_clks		= aud_fixed_clks,
	.nr_fixed_clks		= ARRAY_SIZE(aud_fixed_clks),
	.mux_clks		= aud_mux_clks,
	.nr_mux_clks		= ARRAY_SIZE(aud_mux_clks),
	.div_clks		= aud_div_clks,
	.nr_div_clks		= ARRAY_SIZE(aud_div_clks),
	.gate_clks		= aud_gate_clks,
	.nr_gate_clks		= ARRAY_SIZE(aud_gate_clks),
	.nr_clk_ids		= AUD_NR_CLKS,
	.clk_regs		= aud_clk_regs,
	.nr_clk_regs		= ARRAY_SIZE(aud_clk_regs),
	.clk_name		= "bus",
};

static void __init exynos2100_enable_qch(struct device_node *np,
					 const unsigned long *offs, size_t cnt)
{
	void __iomem *base;
	size_t i;

	base = of_iomap(np, 0);
	if (!base)
		return;

	for (i = 0; i < cnt; i++) {
		u32 val = readl(base + offs[i]);

		val &= ~QCH_ENABLE;
		val |= QCH_CLOCK_REQ;
		writel(val, base + offs[i]);
	}

	iounmap(base);
}

static int __init exynos2100_cmu_probe(struct platform_device *pdev)
{
	const struct samsung_cmu_info *info;
	struct device *dev = &pdev->dev;

	info = of_device_get_match_data(dev);
	if (info == &aud_cmu_info) {
		struct clk *cpu_clk;
		int ret;

		/*
		 * Ensure pd_aud is attached and powered on, and keep the CMU_TOP
		 * CPU feed active before any MMIO access to CMU_AUD (0x18c00000).
		 */
		if (!dev->pm_domain)
			return dev_err_probe(dev, -ENODEV,
					     "pd_aud power-domain required before CMU_AUD MMIO\n");

		pm_runtime_enable(dev);
		ret = pm_runtime_resume_and_get(dev);
		if (ret < 0) {
			pm_runtime_disable(dev);
			return dev_err_probe(dev, ret,
					     "failed to power on pd_aud for CMU_AUD\n");
		}

		cpu_clk = devm_clk_get_enabled(dev, "cpu");
		if (IS_ERR(cpu_clk)) {
			pm_runtime_put_sync(dev);
			pm_runtime_disable(dev);
			return dev_err_probe(dev, PTR_ERR(cpu_clk),
					     "failed to enable CMU_AUD cpu clock\n");
		}
	}

	exynos_arm64_register_cmu(dev, dev->of_node, info);

	if (info == &peric0_cmu_info)
		exynos2100_enable_qch(dev->of_node, peric0_qch_regs,
				      ARRAY_SIZE(peric0_qch_regs));
	else if (info == &hsi0_cmu_info)
		exynos2100_enable_qch(dev->of_node, hsi0_qch_regs,
				      ARRAY_SIZE(hsi0_qch_regs));
	else if (info == &hsi1_cmu_info)
		exynos2100_enable_qch(dev->of_node, hsi1_qch_regs,
				      ARRAY_SIZE(hsi1_qch_regs));
	else if (info == &g3d_cmu_info)
		exynos2100_enable_qch(dev->of_node, g3d_qch_regs,
				      ARRAY_SIZE(g3d_qch_regs));
	else if (info == &dpub_cmu_info)
		exynos2100_enable_qch(dev->of_node, dpub_qch_regs,
				      ARRAY_SIZE(dpub_qch_regs));
	else if (info == &dpuf0_cmu_info)
		exynos2100_enable_qch(dev->of_node, dpuf0_qch_regs,
				      ARRAY_SIZE(dpuf0_qch_regs));
	else if (info == &peric1_cmu_info)
		exynos2100_enable_qch(dev->of_node, peric1_qch_regs,
				      ARRAY_SIZE(peric1_qch_regs));
	else if (info == &peric2_cmu_info)
		exynos2100_enable_qch(dev->of_node, peric2_qch_regs,
				      ARRAY_SIZE(peric2_qch_regs));
	else if (info == &aud_cmu_info)
		exynos2100_enable_qch(dev->of_node, aud_qch_regs,
				      ARRAY_SIZE(aud_qch_regs));

	return 0;
}

static const struct of_device_id exynos2100_cmu_of_match[] = {
	{
		.compatible = "samsung,exynos2100-cmu-peric0",
		.data = &peric0_cmu_info,
	},
	{
		.compatible = "samsung,exynos2100-cmu-peric1",
		.data = &peric1_cmu_info,
	},
	{
		.compatible = "samsung,exynos2100-cmu-peric2",
		.data = &peric2_cmu_info,
	},
	{
		.compatible = "samsung,exynos2100-cmu-hsi0",
		.data = &hsi0_cmu_info,
	},
	{
		.compatible = "samsung,exynos2100-cmu-hsi1",
		.data = &hsi1_cmu_info,
	},
	{
		.compatible = "samsung,exynos2100-cmu-g3d",
		.data = &g3d_cmu_info,
	},
	{
		.compatible = "samsung,exynos2100-cmu-dpub",
		.data = &dpub_cmu_info,
	},
	{
		.compatible = "samsung,exynos2100-cmu-dpuf0",
		.data = &dpuf0_cmu_info,
	},
	{
		.compatible = "samsung,exynos2100-cmu-aud",
		.data = &aud_cmu_info,
	},
	{ }
};

static struct platform_driver exynos2100_cmu_driver __refdata = {
	.driver = {
		.name = "exynos2100-cmu",
		.of_match_table = exynos2100_cmu_of_match,
		.suppress_bind_attrs = true,
	},
	.probe = exynos2100_cmu_probe,
};

static int __init exynos2100_cmu_init(void)
{
	return platform_driver_register(&exynos2100_cmu_driver);
}
core_initcall(exynos2100_cmu_init);
