#!/bin/bash
# SPDX-License-Identifier: GPL-2.0
#
# Verify the p3s rescue build artifacts on the build host.
#
# Usage:
#   p3s-rescue/scripts/verify.sh [OUTDIR]

set -uo pipefail
export PATH="/sbin:/usr/sbin:${PATH}"
export PATH="/usr/sbin:/sbin:${PATH}"

SCRIPT_DIR=$(cd -- "$(dirname -- "$0")" && pwd)
RESCUE_DIR=$(cd -- "${SCRIPT_DIR}/.." && pwd)
REPO_DIR=$(cd -- "${RESCUE_DIR}/.." && pwd)
OUTDIR="${1:-${P3S_OUTDIR:-/tmp/p3s-out}}"
KBUILD="${OUTDIR}/kbuild"
WORK="${OUTDIR}/work"
IMAGE="${KBUILD}/arch/arm64/boot/Image"
DTB="${KBUILD}/arch/arm64/boot/dts/exynos/exynos2100-p3s.dtb"
INITRAMFS="${WORK}/initramfs.cpio.gz"

FAIL=0
PASS=0

ok()   { echo "PASS: $*"; PASS=$((PASS+1)); }
bad()  { echo "FAIL: $*"; FAIL=$((FAIL+1)); }

section() { echo; echo "### $*"; }

# Approved sound/ baseline: full commit 6a6dd00f58fc018bb26d437c7fbfb5b4fb603947
# includes v62 (2f5a02e60) plus merged PR #100/#101 p3s_cs35l40 scaffolding
# (sound/soc/samsung/{Kconfig,Makefile,p3s_cs35l40.c}, tree d3e4d96f3897fd28182a50ca1d57f49455583ebd).
SOUND_REF_COMMIT="6a6dd00f58fc018bb26d437c7fbfb5b4fb603947"
SOUND_REF_TREE="d3e4d96f3897fd28182a50ca1d57f49455583ebd"

p3s_check_sound_tree() {
	local repo_dir="$1"
	local ref_commit="${2:-${SOUND_REF_COMMIT}}"
	local expected_tree="${3:-}"
	local actual_tree untracked rc

	if [ -z "${repo_dir}" ] || [ ! -d "${repo_dir}" ]; then
		echo "missing repo directory: ${repo_dir}" >&2
		return 1
	fi

	if ! git -C "${repo_dir}" rev-parse --verify "${ref_commit}^{commit}" >/dev/null 2>&1; then
		echo "pinned sound reference commit unavailable: ${ref_commit}" >&2
		return 1
	fi

	actual_tree=$(git -C "${repo_dir}" rev-parse --verify "${ref_commit}:sound" 2>/dev/null || true)
	if [ -z "${actual_tree}" ] || [ "$(git -C "${repo_dir}" cat-file -t "${actual_tree}" 2>/dev/null || true)" != "tree" ]; then
		echo "sound subtree missing or non-tree at reference commit: ${ref_commit}" >&2
		return 1
	fi

	if [ -n "${expected_tree}" ] && [ "${actual_tree}" != "${expected_tree}" ]; then
		echo "sound tree mismatch at ${ref_commit}: got ${actual_tree}, expected ${expected_tree}" >&2
		return 1
	fi

	rc=0
	git -C "${repo_dir}" diff --cached --quiet "${ref_commit}" -- sound/ || rc=$?
	if [ "${rc}" -ne 0 ]; then
		echo "staged changes in sound/ differ from ${ref_commit}" >&2
		return 1
	fi

	rc=0
	git -C "${repo_dir}" diff --quiet "${ref_commit}" -- sound/ || rc=$?
	if [ "${rc}" -ne 0 ]; then
		echo "working-tree changes in sound/ differ from ${ref_commit}" >&2
		return 1
	fi

	if ! untracked=$(git -C "${repo_dir}" ls-files --others --exclude-standard -- sound/ 2>/dev/null); then
		echo "git ls-files failed checking untracked files in sound/" >&2
		return 1
	fi
	if [ -n "${untracked}" ]; then
		echo "unexpected untracked file(s) in sound/: ${untracked}" >&2
		return 1
	fi

	return 0
}

if [ "${P3S_VERIFY_SOURCE_ONLY:-0}" = "1" ]; then
	return 0 2>/dev/null || exit 0
fi

section "artifacts exist"
for f in "${IMAGE}" "${DTB}" "${INITRAMFS}" "${OUTDIR}/build-record.txt"; do
	if [ -s "$f" ]; then ok "exists: ${f##*/}"; else bad "missing: $f"; fi
done

IMG_SIZE=$(stat -c %s "${IMAGE}" 2>/dev/null || echo 0)
# sboot loads Image at 0x80008000 and dtb at 0x81f00000 (30.97 MiB window)
if [ "${IMG_SIZE}" -gt 0 ] && [ "${IMG_SIZE}" -lt 29360128 ]; then
	ok "Image size ${IMG_SIZE} bytes fits below 0x81f00000 DTB load address"
else
	bad "Image size ${IMG_SIZE} bytes exceeds safe 28 MiB window"
fi

section "kernel config"
CONFIG="${KBUILD}/.config"
require_cfg() {
	local sym="$1" want="${2:-y}"
	local got
	got=$(grep -E "^CONFIG_${sym}=" "${CONFIG}" 2>/dev/null | head -n1 | cut -d= -f2- | tr -d '"')
	if [ "${got}" = "${want}" ]; then
		ok "CONFIG_${sym}=${want}"
	else
		bad "CONFIG_${sym}: want ${want}, got '${got:-<unset>}'"
	fi
}

for s in ARCH_EXYNOS ARM64_VA_BITS_48 BUILTIN_DTB BUILTIN_DTB_FORCE INITRAMFS_FORCE CMDLINE_FORCE \
         EXYNOS_ACPM_PROTOCOL REGULATOR_S2MPS2X_ACPM EXYNOS_PM_DOMAINS \
         PINCTRL_SAMSUNG PINCTRL_EXYNOS_ARM64 \
         USB_GADGET USB_CONFIGFS USB_CONFIGFS_NCM USB_CONFIGFS_RNDIS \
         USB_CONFIGFS_ACM U_SERIAL_CONSOLE USB_DWC3 USB_DWC3_DUAL_ROLE \
         USB_DWC3_EXYNOS PHY_EXYNOS5_USBDRD USB_ROLE_SWITCH USB_XHCI_HCD \
         TYPEC TYPEC_MAX77705 I2C_EXYNOS5 EXYNOS_USI CHARGER_MAX77705 \
         NET PACKET UNIX INET DEVTMPFS TMPFS BLK_DEV_INITRD RD_GZIP \
         DRM DRM_SIMPLEDRM DRM_FBDEV_EMULATION FB FRAMEBUFFER_CONSOLE \
         FONTS FONT_TER16x32 INPUT_EVDEV KEYBOARD_GPIO \
         PSTORE PSTORE_CONSOLE PSTORE_PMSG PSTORE_CONSOLE_TO_PMSG PSTORE_RAM \
         P3S_DIAG IKCONFIG IKCONFIG_PROC; do
	require_cfg "$s" y
done
require_cfg ARM64_TEXT_OFFSET "0x80000"
require_cfg BUILTIN_DTB_NAME "exynos/exynos2100-p3s"
require_cfg BUILTIN_DTB_COMPAT "samsung,p3s"
require_cfg LOCALVERSION "-p3s-rescue"
if grep -qE "^CONFIG_USB_CDC_COMPOSITE=y" "${CONFIG}" 2>/dev/null; then
	bad "CONFIG_USB_CDC_COMPOSITE=y (conflicts with 18d1:4ee2 ConfigFS NCM+ACM gadget)"
else
	ok "CONFIG_USB_CDC_COMPOSITE is not set (18d1:4ee2 ConfigFS uncontested)"
fi

section "embedded initramfs and DTB"
if cmp -s "${KBUILD}/initramfs.cpio.gz" "${INITRAMFS}" \
   && cmp -s "${KBUILD}/usr/initramfs_inc_data" "${INITRAMFS}"; then
	ok "initramfs archive embedded into Image verbatim"
else
	bad "embedded initramfs differs from ${INITRAMFS}"
fi

aarch64-linux-gnu-nm "${KBUILD}/vmlinux" > "${OUTDIR}/verify-vmlinux.syms" 2>/dev/null || true
if grep -q "__dtb_exynos2100_p3s_begin" "${OUTDIR}/verify-vmlinux.syms"; then
	ok "vmlinux embeds __dtb_exynos2100_p3s_begin"
else
	bad "vmlinux missing __dtb_exynos2100_p3s_begin"
fi

dtc -I dtb -O dts "${DTB}" > "${OUTDIR}/verify-dtb.dts" 2>/dev/null || true
if python3 -c "import struct,sys; d=open(sys.argv[1],'rb').read(64); sys.exit(0 if struct.unpack('<Q', d[8:16])[0]==0x80000 else 1)" "${IMAGE}"; then
	ok "Image header text_offset == 0x80000"
else
	bad "Image header text_offset != 0x80000"
fi
if grep -q 'compatible = "simple-framebuffer"' "${OUTDIR}/verify-dtb.dts" \
   && grep -q 'samsung,decon-trig' "${OUTDIR}/verify-dtb.dts" \
   && grep -q 'no-map;' "${OUTDIR}/verify-dtb.dts" \
   && grep -q 'compatible = "maxim,max77705-typec"' "${OUTDIR}/verify-dtb.dts" \
   && grep -q 'compatible = "maxim,max77705-charger"' "${OUTDIR}/verify-dtb.dts" \
   && grep -q 'compatible = "samsung,exynos850-usi"' "${OUTDIR}/verify-dtb.dts"; then
	ok "DTB has simple-framebuffer, DECON0 trig, no-map ramoops, USI, MAX77705 Type-C, and charger"
else
	bad "DTB missing required nodes (simple-framebuffer/DECON0/USI/MAX77705)"
fi

section "initramfs contents"
CPIO_DIR=$(mktemp -d)
(cd "${CPIO_DIR}" && gzip -dc "${INITRAMFS}" | cpio -idm --no-absolute-filenames >/dev/null 2>&1)
_cpio_entry_exists() {
	local root="$1" cur="${1}/${2}" depth=0 tgt
	while [ -L "${cur}" ]; do
		depth=$((depth + 1))
		[ "${depth}" -le 16 ] || return 1
		tgt=$(readlink "${cur}") || return 1
		case "${tgt}" in
		/*) cur="${root}${tgt}" ;;
		*)  cur="${cur%/*}/${tgt}" ;;
		esac
	done
	[ -e "${cur}" ]
}
for f in init bin/busybox bin/insmod bin/lsmod bin/rmmod bin/modprobe bin/depmod bin/mktemp bin/mkfifo sbin/switch_root \
         sbin/e2fsck sbin/fsck.ext4 usr/sbin/dropbear usr/bin/dropbearkey usr/bin/sudo \
         usr/lib/p3s-gadget.sh usr/lib/p3s-pcie.sh usr/lib/p3s-gpu.sh usr/bin/rescue-menu usr/bin/rescue-menu-keys \
         usr/bin/rescue-telnet usr/sbin/p3s-blockmap usr/sbin/p3s-flash-boot \
         usr/sbin/p3s-ufs-stress usr/sbin/p3s-reboot-recovery usr/sbin/p3s-find-userdata \
         usr/sbin/p3s-gadget-init usr/sbin/p3s-pcie-init usr/sbin/p3s-touch-probe usr/sbin/p3s-touch-selftest usr/sbin/p3s-touch-accept \
         usr/sbin/p3s-gpu-init usr/sbin/p3s-gpu-accept usr/sbin/p3s-wlan-accept usr/sbin/p3s-wlan-try usr/sbin/p3s-go-rootfs usr/sbin/p3s-flash-rootfs \
         usr/sbin/iw usr/lib/libnl-3.so.200.26.0 usr/lib/libnl-3.so.200 \
         usr/lib/libnl-genl-3.so.200.26.0 usr/lib/libnl-genl-3.so.200 \
         etc/rescue.conf etc/e2fsck.conf etc/sudoers etc/systemd/network/10-gadget.link \
         lib/modules/p3s/phy-exynos-ufs.ko lib/modules/p3s/ufshcd-core.ko \
         lib/modules/p3s/ufshcd-pltfrm.ko lib/modules/p3s/ufs-exynos.ko; do
	if _cpio_entry_exists "${CPIO_DIR}" "${f}"; then
		ok "cpio has /${f}"
	else
		bad "cpio missing /${f}"
	fi
done
if grep -q 'RESCUE_NCM_ADDR="172.16.42.2"' "${CPIO_DIR}/etc/rescue.conf" \
   && grep -q "0x18d1" "${CPIO_DIR}/usr/lib/p3s-gadget.sh" \
   && grep -q "0x4ee2" "${CPIO_DIR}/usr/lib/p3s-gadget.sh" \
   && grep -q "02:50:33:50:00:01" "${CPIO_DIR}/usr/lib/p3s-gadget.sh"; then
	ok "gadget configured for 18d1:4ee2, fixed MACs, and NCM 172.16.42.2"
else
	bad "gadget VID:PID, MACs, or NCM IP mismatch"
fi
if grep -q "spawn_acm_shell" "${CPIO_DIR}/init" && grep -q "/dev/ttyGS0" "${CPIO_DIR}/init"; then
	ok "/init supervises an interactive /dev/ttyGS0 ACM shell"
else
	bad "/init missing /dev/ttyGS0 shell supervisor"
fi
if python3 - "${CPIO_DIR}/init" <<'PYEOF'
import sys
s = open(sys.argv[1]).read()
main = s.split('if [ "${P3S_INIT_SOURCE_ONLY:-0}" = "1" ]; then', 1)[1]
i_drop = main.index("start_dropbear")
i_acm = main.index("spawn_acm_shell")
i_ufs = main.index("load_ufs_modules")
i_sw = main.index("try_switch_root")
pre_ufs = main[i_acm:i_ufs]
if 'if [ "${GADGET_STATUS}" = "0" ]; then' in pre_ufs:
    sys.exit(2)
sys.exit(0 if i_drop < i_acm < i_ufs < i_sw else 1)
PYEOF
then
	ok "/init loads UFS modules unconditionally after start_dropbear and spawn_acm_shell"
else
	bad "/init does not load UFS modules unconditionally after dropbear and spawn_acm_shell"
fi
if [ -x "$(command -v qemu-aarch64 || true)" ]; then
	if QEMU_LD_PREFIX="${CPIO_DIR}" qemu-aarch64 "${CPIO_DIR}/sbin/e2fsck" -V >/dev/null 2>&1; then
		ok "cpio /sbin/e2fsck executes under qemu-aarch64 with staged musl libs"
	else
		bad "cpio /sbin/e2fsck failed dynamic execution check under qemu-aarch64"
	fi
	_iw_ver_out=$(QEMU_LD_PREFIX="${CPIO_DIR}" qemu-aarch64 "${CPIO_DIR}/usr/sbin/iw" --version 2>&1 || true)
	if printf '%s\n' "${_iw_ver_out}" | grep -q '^iw version '; then
		ok "cpio /usr/sbin/iw --version succeeds under qemu-aarch64: ${_iw_ver_out}"
	else
		bad "cpio /usr/sbin/iw --version failed under qemu-aarch64: ${_iw_ver_out}"
	fi
	_iw_neg_root=$(mktemp -d)
	cp -a "${CPIO_DIR}/." "${_iw_neg_root}/"
	rm -f "${_iw_neg_root}/usr/lib/libnl-genl-3.so.200" "${_iw_neg_root}/usr/lib/libnl-genl-3.so.200.26.0"
	if QEMU_LD_PREFIX="${_iw_neg_root}" qemu-aarch64 "${_iw_neg_root}/usr/sbin/iw" --version >/dev/null 2>&1; then
		bad "iw negative control failed: iw ran without libnl-genl-3.so.200"
	else
		ok "iw negative control: missing libnl-genl-3.so.200 prevents iw startup"
	fi
	rm -rf "${_iw_neg_root}"
fi

# BCM4389 gitignored firmware gate + negative controls (#52 Stage 7)
_local_fw_dir="${P3S_WLAN_FW_DIR:-${RESCUE_DIR}/firmware/p3s}"
_check_p3s_fw_tree() {
	local tree="$1" allow_missing="${2:-1}" expect_bin="${3:-}" expect_clm="${4:-}" expect_txt="${5:-}"
	local f p actual expect rc=0
	for f in brcmfmac4389-pcie.bin brcmfmac4389-pcie.clm_blob brcmfmac4389-pcie.txt; do
		p="${tree}/lib/firmware/brcm/${f}"
		if [ -s "${p}" ]; then
			actual=$(sha256sum "${p}" | cut -d' ' -f1)
			expect=""
			[ "${f}" = "brcmfmac4389-pcie.bin" ] && expect="${expect_bin}"
			[ "${f}" = "brcmfmac4389-pcie.clm_blob" ] && expect="${expect_clm}"
			[ "${f}" = "brcmfmac4389-pcie.txt" ] && expect="${expect_txt}"
			if [ -n "${expect}" ] && [ "${actual}" != "${expect}" ]; then
				echo "FAIL fw/${f}: sha256 mismatch"
				rc=1
			else
				echo "OK fw/${f}: $(stat -c %s "${p}") bytes sha256=${actual}"
			fi
		elif [ "${allow_missing}" != "1" ]; then
			echo "FAIL fw/${f}: missing or empty"
			rc=1
		else
			echo "INFO fw/${f}: missing (optional non-strict)"
		fi
	done
	return "${rc}"
}
_fw_strict=0
_fw_ebin="" _fw_eclm="" _fw_etxt=""
if [ -s "${_local_fw_dir}/brcmfmac4389-pcie.bin" ] \
   && [ -s "${_local_fw_dir}/brcmfmac4389-pcie.clm_blob" ] \
   && [ -s "${_local_fw_dir}/brcmfmac4389-pcie.txt" ]; then
	_fw_strict=1
	_fw_ebin=$(sha256sum "${_local_fw_dir}/brcmfmac4389-pcie.bin" | cut -d' ' -f1)
	_fw_eclm=$(sha256sum "${_local_fw_dir}/brcmfmac4389-pcie.clm_blob" | cut -d' ' -f1)
	_fw_etxt=$(sha256sum "${_local_fw_dir}/brcmfmac4389-pcie.txt" | cut -d' ' -f1)
elif [ "${P3S_REQUIRE_WLAN_FW:-0}" = "1" ]; then
	_fw_strict=1
fi
if [ "${_fw_strict}" -eq 1 ]; then
	if _fw_chk_out=$(_check_p3s_fw_tree "${CPIO_DIR}" 0 "${_fw_ebin}" "${_fw_eclm}" "${_fw_etxt}"); then
		ok "cpio carries verified BCM4389 firmware/CLM/NVRAM under /lib/firmware/brcm/"
	else
		bad "cpio BCM4389 firmware verification failed: ${_fw_chk_out}"
	fi
	for _alt_req in bcmdhd_sta.bin_c0 bcmdhd_sta.bin_c1 bcmdhd_sta.bin bcmdhd_clm.blob nvram.txt_ES32_semco_c0 nvram.txt_ES40_semco_c1 nvram.txt_1wk_es43_c0 nvram.txt; do
		if [ -s "${CPIO_DIR}/lib/firmware/brcm-p3s/${_alt_req}" ]; then
			ok "cpio carries /lib/firmware/brcm-p3s/${_alt_req}"
		else
			bad "cpio missing /lib/firmware/brcm-p3s/${_alt_req}"
		fi
	done
	if [ -s "${_local_fw_dir}/BCM.samsung,p3s.hcd" ]; then
		_bt_ehcd=$(sha256sum "${_local_fw_dir}/BCM.samsung,p3s.hcd" | cut -d' ' -f1)
		if [ -s "${CPIO_DIR}/lib/firmware/brcm/BCM.samsung,p3s.hcd" ] \
		   && [ "$(sha256sum "${CPIO_DIR}/lib/firmware/brcm/BCM.samsung,p3s.hcd" | cut -d' ' -f1)" = "${_bt_ehcd}" ]; then
			ok "cpio carries verified local BCM.samsung,p3s.hcd under /lib/firmware/brcm/"
		else
			bad "cpio missing or mismatched BCM.samsung,p3s.hcd"
		fi
	fi
else
	_fw_chk_out=$(_check_p3s_fw_tree "${CPIO_DIR}" 1 || true)
	ok "WLAN firmware gate (non-strict, no local inputs): ${_fw_chk_out}"
fi
_neg_fw=$(mktemp -d)
mkdir -p "${_neg_fw}/lib/firmware/brcm"
cp -a "${CPIO_DIR}/lib/firmware/brcm/." "${_neg_fw}/lib/firmware/brcm/" 2>/dev/null || true
rm -f "${_neg_fw}/lib/firmware/brcm/brcmfmac4389-pcie.bin"
if _neg_fw_out=$(_check_p3s_fw_tree "${_neg_fw}" 0) ; then
	bad "WLAN firmware negative control (missing .bin) unexpectedly passed"
elif printf '%s\n' "${_neg_fw_out}" | grep -q "FAIL fw/brcmfmac4389-pcie.bin"; then
	ok "WLAN firmware negative control rejects missing brcmfmac4389-pcie.bin"
else
	bad "WLAN firmware negative control produced unexpected output: ${_neg_fw_out}"
fi
: > "${_neg_fw}/lib/firmware/brcm/brcmfmac4389-pcie.bin"
: > "${_neg_fw}/lib/firmware/brcm/brcmfmac4389-pcie.clm_blob"
: > "${_neg_fw}/lib/firmware/brcm/brcmfmac4389-pcie.txt"
if _neg_zero_out=$(_check_p3s_fw_tree "${_neg_fw}" 0) ; then
	bad "WLAN firmware negative control (zero-byte NVRAM) unexpectedly passed"
elif printf '%s\n' "${_neg_zero_out}" | grep -q "FAIL fw/brcmfmac4389-pcie.txt"; then
	ok "WLAN firmware negative control rejects zero-byte brcmfmac4389-pcie.txt"
else
	bad "WLAN zero-byte NVRAM negative control failed: ${_neg_zero_out}"
fi
rm -rf "${_neg_fw}"
_git_fw_tracked=$(git -C "${REPO_DIR}" ls-files 'p3s-rescue/firmware/' | grep -E '\.(bin|clm_blob|txt|hcd)$' || true)
if [ -z "${_git_fw_tracked}" ]; then
	ok "git tracks zero proprietary firmware/CLM/NVRAM files in p3s-rescue/firmware/"
else
	bad "git unexpectedly tracks firmware/NVRAM file(s): ${_git_fw_tracked}"
fi
rm -rf "${CPIO_DIR}"

section "hardened kernel symbols"
if grep -q "eth_note_gadget" "${OUTDIR}/verify-vmlinux.syms"; then
	ok "vmlinux includes u_ether eth_note_gadget guard"
else
	bad "vmlinux missing u_ether eth_note_gadget guard"
fi
if grep -qE "^CONFIG_MODULES=y" "${CONFIG}" 2>/dev/null; then
	ok "CONFIG_MODULES=y (UFS/PHY loaded as initramfs modules post-dropbear)"
else
	bad "CONFIG_MODULES is not set (expected =y for modular UFS)"
fi
if grep -q "p3s_band_early" "${OUTDIR}/verify-vmlinux.syms" \
   && grep -q "p3s_late_init" "${OUTDIR}/verify-vmlinux.syms" \
   && grep -q "p3s_band" "${OUTDIR}/verify-vmlinux.syms" \
   && ! grep -q "cdc_bind" "${OUTDIR}/verify-vmlinux.syms"; then
	ok "vmlinux includes p3s_diag milestone ladder and leaves UDC uncontested for 18d1:4ee2 ConfigFS"
else
	bad "vmlinux missing p3s_diag milestone symbols or unexpectedly includes legacy cdc_bind"
fi
if grep -q "dma_set_mask_and_coherent" "${REPO_DIR}/drivers/gpu/drm/sysfb/simpledrm.c" \
   && grep -q "simpledrm_unmask_exynos_decon" "${REPO_DIR}/drivers/gpu/drm/sysfb/simpledrm.c"; then
	ok "simpledrm_probe sets 64-bit DMA mask and DECON0 TE trigger unmask"
else
	bad "simpledrm_probe missing 64-bit DMA mask or DECON0 TE trigger unmask"
fi
if [ -x "${SCRIPT_DIR}/test-simpledrm-panel.sh" ] \
   && "${SCRIPT_DIR}/test-simpledrm-panel.sh" --outdir "${OUTDIR}" >/dev/null 2>&1; then
	ok "simple-framebuffer /panel (71x158 mm) and parse_panel fw_devlink regression check passed (#79)"
else
	bad "simple-framebuffer /panel (71x158 mm) or parse_panel fw_devlink regression check failed (#79)"
fi
if [ -x "${SCRIPT_DIR}/test-panel-accept.sh" ] \
   && "${SCRIPT_DIR}/test-panel-accept.sh" >/dev/null 2>&1; then
	ok "test-panel-accept.sh passed (positive + v82 negative acceptance controls, #79)"
else
	bad "test-panel-accept.sh failed (#79)"
fi

section "p3s-gadget.sh host simulation"
SIM_DIR=$(mktemp -d)
mkdir -p "${SIM_DIR}/cfg/usb_gadget" "${SIM_DIR}/udc/10e00000.usb"
cat <<'EOF' > "${SIM_DIR}/run-sim.sh"
#!/bin/sh
set -e
export P3S_CONFIGFS="$1/cfg"
export P3S_UDC_DIR="$1/udc"
export P3S_NET_DIR="$1/net"
export P3S_LOG="$1/gadget.log"
export P3S_BIND_TRIES=1
export P3S_UDC_TRIES=1
. "$2"
p3s_gadget_setup
echo "status=$P3S_GADGET_STATUS stage=$P3S_GADGET_STAGE udc=$P3S_GADGET_UDC linked=$P3S_GADGET_LINKED net=$P3S_NCM_IF"
EOF
echo "configured" > "${SIM_DIR}/udc/10e00000.usb/state"
if sh "${SIM_DIR}/run-sim.sh" "${SIM_DIR}" "${RESCUE_DIR}/initramfs/usr/lib/p3s-gadget.sh" | grep -q "status=0 stage=bound udc=10e00000.usb" \
   && grep -q "branch=configfs" "${SIM_DIR}/gadget.log" \
   && grep -q "state=configured" "${SIM_DIR}/gadget.log" \
   && [ "$(cat "${SIM_DIR}/cfg/usb_gadget/p3s/functions/ncm.usb0/dev_addr" 2>/dev/null)" = "02:50:33:50:00:01" ] \
   && [ "$(cat "${SIM_DIR}/cfg/usb_gadget/p3s/functions/ncm.usb0/host_addr" 2>/dev/null)" = "02:50:33:50:00:02" ]; then
	ok "p3s-gadget.sh binds ACM+NCM+RNDIS with deterministic MACs and logs branch/state"
else
	bad "p3s-gadget.sh simulation failed"
fi
echo "g_cdc" > "${SIM_DIR}/udc/10e00000.usb/function"
mkdir -p "${SIM_DIR}/net/usb0"
if sh "${SIM_DIR}/run-sim.sh" "${SIM_DIR}" "${RESCUE_DIR}/initramfs/usr/lib/p3s-gadget.sh" | grep -q "status=0 stage=kernel-bound udc=10e00000.usb linked=g_cdc net=usb0" \
   && grep -q "branch=kernel-bound .*state=configured" "${SIM_DIR}/gadget.log"; then
	ok "p3s-gadget.sh reuses pre-bound kernel gadget (g_cdc / usb0) cleanly"
else
	bad "p3s-gadget.sh kernel-bound reuse simulation failed"
fi
mkdir -p "${SIM_DIR}/empty/cfg/usb_gadget" "${SIM_DIR}/empty/udc/10e00000.usb/gadget/driver"
: > "${SIM_DIR}/empty/udc/10e00000.usb/function"
echo "not attached" > "${SIM_DIR}/empty/udc/10e00000.usb/state"
if sh "${SIM_DIR}/run-sim.sh" "${SIM_DIR}/empty" "${RESCUE_DIR}/initramfs/usr/lib/p3s-gadget.sh" | grep -q "status=0 stage=bound udc=10e00000.usb" \
   && grep -q "branch=configfs udc=10e00000.usb function=empty state=not attached" "${SIM_DIR}/empty/gadget.log" \
   && [ "$(cat "${SIM_DIR}/empty/cfg/usb_gadget/p3s/UDC" 2>/dev/null)" = "10e00000.usb" ]; then
	ok "p3s-gadget.sh ignores empty function / gadget/driver, logs UDC state, and binds ConfigFS"
else
	bad "p3s-gadget.sh empty-function UDC simulation failed"
fi
rm -rf "${SIM_DIR}"

section "UFS RW storage, clocks, Note 20 / S10 guards (#14, #47, #48)"
for sym in CONFIG_SCSI_UFSHCD CONFIG_SCSI_UFSHCD_PLATFORM CONFIG_SCSI_UFS_EXYNOS \
	   CONFIG_PHY_SAMSUNG_UFS; do
	require_cfg "${sym#CONFIG_}" m
done
for sym in CONFIG_SCSI_UFS_CRYPTO CONFIG_SWIOTLB; do
	require_cfg "${sym#CONFIG_}" y
done
if ! grep '^CONFIG_CMDLINE=' "${CONFIG}" | grep -qE 'clk_ignore_unused|pd_ignore_unused'; then
	ok "CONFIG_CMDLINE retires both clk_ignore_unused and pd_ignore_unused (#54 Stage 2)"
else
	bad "CONFIG_CMDLINE must omit both clk_ignore_unused and pd_ignore_unused"
fi
if grep -E '^\s*bootargs\s*=' "${OUTDIR}/verify-dtb.dts" >/dev/null \
   && ! grep -E '^\s*bootargs\s*=' "${OUTDIR}/verify-dtb.dts" | grep -qE 'clk_ignore_unused|pd_ignore_unused'; then
	ok "DTB bootargs retires both clk_ignore_unused and pd_ignore_unused (#54 Stage 2)"
else
	bad "DTB bootargs must omit both clk_ignore_unused and pd_ignore_unused"
fi
for node in 'clock-controller@1a330000' 'clock-controller@10400000' \
	    'clock-controller@10700000' 'clock-controller@10a00000' \
	    'clock-controller@11000000' 'syscon@11020000' \
	    'pinctrl@10430000' 'pinctrl@10730000' 'pinctrl@11040000' \
	    'phy@13104000' 'ufs@13100000' 'regulator-ufs-vcc' \
	    'samsung,exynos2100-ufs' 'samsung,exynos2100-ufs-phy' \
	    'limit-hs-gear = <0x03>' 'dma-coherent'; do
	if grep -q "${node}" "${OUTDIR}/verify-dtb.dts"; then
		ok "DTB has ${node}"
	else
		bad "DTB missing ${node}"
	fi
done
if grep -q 'samsung,ufs-read-only' "${OUTDIR}/verify-dtb.dts"; then
	bad "DTB unexpectedly retains samsung,ufs-read-only (#48 requires RW on sda)"
else
	ok "DTB enables UFS writes (samsung,ufs-read-only absent for #48)"
fi
for sym in __of_table_exynos2100_cmu_top exynos2100_cmu_probe; do
	if grep -q "${sym}" "${OUTDIR}/verify-vmlinux.syms"; then
		ok "vmlinux has ${sym}"
	else
		bad "vmlinux missing ${sym}"
	fi
done
aarch64-linux-gnu-nm "${KBUILD}/drivers/ufs/host/ufs-exynos.ko" > "${OUTDIR}/verify-ufs-exynos.syms" 2>/dev/null || true
aarch64-linux-gnu-nm "${KBUILD}/drivers/ufs/core/ufshcd-core.ko" > "${OUTDIR}/verify-ufshcd-core.syms" 2>/dev/null || true
for sym in exynos_ufs_set_dma_mask exynos_ufs_async_probe_work exynos2100_ufs_drv_init; do
	if grep -q "${sym}" "${OUTDIR}/verify-ufs-exynos.syms"; then
		ok "ufs-exynos.ko has ${sym}"
	else
		bad "ufs-exynos.ko missing ${sym}"
	fi
done
if grep -q "ufshcd_queuecommand" "${OUTDIR}/verify-ufshcd-core.syms"; then
	ok "ufshcd-core.ko has ufshcd_queuecommand"
else
	bad "ufshcd-core.ko missing ufshcd_queuecommand"
fi
if python3 - "${REPO_DIR}/drivers/ufs/host/ufs-exynos.c" <<'PYEOF'
import re, sys
src = open(sys.argv[1]).read()
m = re.search(r"exynos2100_ufs_drvs\s*=\s*\{.*?\};", src, re.S)
if not m or ".drv_init\t\t= exynos2100_ufs_drv_init" not in m.group(0):
    sys.exit(1)
m2 = re.search(r"exynos2100_ufs_drv_init\(.*?\n\}", src, re.S)
if not m2 or "gs101_ufs_drv_init_common(ufs, false)" not in m2.group(0):
    sys.exit(1)
PYEOF
then
	ok "exynos2100_ufs_drvs disables UFSHCD_CAP_CLK_GATING / HIBERN8_WITH_CLK_GATING (#47)"
else
	bad "exynos2100_ufs_drvs still enables UFS clock gating"
fi
if grep -q "UFS DMA mask 32" "${REPO_DIR}/drivers/ufs/host/ufs-exynos.c" \
   && grep -q "exynos_ufs_set_dma_mask" "${OUTDIR}/verify-ufs-exynos.syms" \
   && grep -q "exynos_ufs_shareability" "${REPO_DIR}/drivers/ufs/host/ufs-exynos.c"; then
	ok "ufs-exynos enforces 32-bit DMA mask and IOCC shareability (#48)"
else
	bad "missing 32-bit DMA mask or IOCC shareability in ufs-exynos"
fi
if "${SCRIPT_DIR}/test-touch-selftest.sh" >/dev/null 2>&1; then
	ok "test-touch-selftest.sh passed (positive + negative non-finger controls)"
else
	bad "test-touch-selftest.sh failed"
fi
if "${SCRIPT_DIR}/test-touch-accept.sh" >/dev/null 2>&1; then
	ok "test-touch-accept.sh passed (positive + negative uinput/libinput controls)"
else
	bad "test-touch-accept.sh failed"
fi
if grep -q '70-p3s-touch-power.rules' "${SCRIPT_DIR}/build-rootfs.sh" \
   && grep -q 'power/control' "${SCRIPT_DIR}/build-rootfs.sh"; then
	ok "build-rootfs.sh keeps s6sy761 power/control=on across DPMS"
else
	bad "build-rootfs.sh missing s6sy761 DPMS power/control=on udev rule"
fi
if python3 - "${REPO_DIR}/drivers/clk/samsung/clk-exynos2100.c" <<'PYEOF'
import re, sys
src = open(sys.argv[1]).read()
for sym in ("CLK_GOUT_CMU_HSI0_DPGTC",
            "CLK_GOUT_CMU_PERIC0_IP0", "CLK_GOUT_CMU_PERIC0_IP1",
            "CLK_GOUT_CMU_HSI1_UFS_EMBD",
            "CLK_GOUT_HSI1_UFS_EMBD_ACLK",
            "CLK_GOUT_HSI1_UFS_EMBD_CLK_UNIPRO",
            "CLK_GOUT_HSI1_UFS_EMBD_FMP_CLK",
            "CLK_GOUT_HSI1_RSTNSYNC_UFS_EMBD",
            "CLK_GOUT_HSI0_CMU_PCLK", "CLK_GOUT_HSI0_D_TZPC_PCLK",
            "CLK_GOUT_HSI0_LHM_AXI_P", "CLK_GOUT_HSI0_LHS_ACEL_D",
            "CLK_GOUT_HSI0_PPMU_BUS1_ACLK", "CLK_GOUT_HSI0_PPMU_BUS1_PCLK",
            "CLK_GOUT_HSI0_RSTNSYNC_BUS", "CLK_GOUT_HSI0_SYSMMU_USB_CLK_S2",
            "CLK_GOUT_HSI0_SYSREG_PCLK", "CLK_GOUT_HSI0_VGEN_LITE_CLK",
            "CLK_GOUT_HSI0_XIU_D1_ACLK",
            "CLK_GOUT_G3D_CMU_PCLK", "CLK_GOUT_G3D_RSTNSYNC_OSCCLK",
            "CLK_GOUT_G3D_D_TZPC_PCLK", "CLK_GOUT_G3D_GRAY2BIN_CLK",
            "CLK_GOUT_G3D_LHM_AXI_P_I_CLK", "CLK_GOUT_G3D_LHM_AXI_P_INT_I_CLK",
            "CLK_GOUT_G3D_LHS_AXI_P_INT_I_CLK", "CLK_GOUT_G3D_RSTNSYNC_BUSD",
            "CLK_GOUT_G3D_RSTNSYNC_BUSP", "CLK_GOUT_G3D_SYSREG_PCLK",
            "CLK_GOUT_G3D_VGEN_LITE_CLK",
            "CLK_GOUT_DPUB_CMU_PCLK", "CLK_GOUT_DPUB_D_TZPC_PCLK",
            "CLK_GOUT_DPUB_LHM_AXI_P_I_CLK", "CLK_GOUT_DPUB_RSTNSYNC_BUSD",
            "CLK_GOUT_DPUB_RSTNSYNC_BUSP", "CLK_GOUT_DPUB_SYSREG_PCLK",
            "CLK_GOUT_DPUF0_CMU_PCLK", "CLK_GOUT_DPUF0_LHM_AXI_D_DPUF1DPUF0",
            "CLK_GOUT_DPUF0_D_TZPC_PCLK", "CLK_GOUT_DPUF0_LHM_AXI_P_I_CLK",
            "CLK_GOUT_DPUF0_LHS_AXI_D0_I_CLK", "CLK_GOUT_DPUF0_LHS_AXI_D1_I_CLK",
            "CLK_GOUT_DPUF0_PPMU_D0_ACLK", "CLK_GOUT_DPUF0_PPMU_D0_PCLK",
            "CLK_GOUT_DPUF0_PPMU_D1_ACLK", "CLK_GOUT_DPUF0_PPMU_D1_PCLK",
            "CLK_GOUT_DPUF0_RSTNSYNC_BUSD", "CLK_GOUT_DPUF0_RSTNSYNC_BUSP",
            "CLK_GOUT_DPUF0_SYSMMU_D0_CLK_S1", "CLK_GOUT_DPUF0_SYSMMU_D0_CLK_S2",
            "CLK_GOUT_DPUF0_SYSMMU_D1_CLK_S1", "CLK_GOUT_DPUF0_SYSMMU_D1_CLK_S2",
            "CLK_GOUT_DPUF0_SYSREG_PCLK",
            "CLK_GOUT_PERIC0_BUSP", "CLK_GOUT_PERIC0_CMU_PCLK",
            "CLK_GOUT_PERIC0_LHM_AXI_P", "CLK_GOUT_PERIC0_SYSREG_PCLK",
            "CLK_GOUT_PERIC1_CMU_PCLK", "CLK_GOUT_PERIC1_D_TZPC_PCLK",
            "CLK_GOUT_PERIC1_LHM_AXI_P_CSISPERIC1", "CLK_GOUT_PERIC1_LHM_AXI_P",
            "CLK_GOUT_PERIC1_RSTNSYNC_BUSP", "CLK_GOUT_PERIC1_RSTNSYNC_OSCCLK",
            "CLK_GOUT_PERIC1_SYSREG_PCLK", "CLK_GOUT_PERIC1_XIU_P_ACLK"):
    m = re.search(rf"GATE\({sym}\b.*?\)\s*,", src, re.S)
    if not m or "CLK_IS_CRITICAL" not in m.group(0):
        sys.exit(1)
for sym in ("CLK_GOUT_CMU_HSI0_BUS", "CLK_GOUT_CMU_HSI0_USB31DRD",
            "CLK_GOUT_CMU_HSI1_BUS", "CLK_GOUT_HSI1_GPIO_PCLK",
            "CLK_GOUT_CMU_PERIC0_BUS", "CLK_GOUT_PERIC0_GPIO_PCLK",
            "CLK_GOUT_CMU_PERIC1_BUS", "CLK_GOUT_PERIC1_GPIO_PCLK",
            "CLK_GOUT_CMU_G3D_BUS", "CLK_GOUT_G3D_GPU_CLK",
            "CLK_GOUT_G3D_GPU_CLK_COREGROUP", "CLK_GOUT_G3D_GPU_CLK_STACKS",
            "CLK_GOUT_CMU_DPUB", "CLK_GOUT_CMU_DPUB_BUS",
            "CLK_GOUT_CMU_DPUF0", "CLK_GOUT_CMU_DPUF0_BUS",
            "CLK_GOUT_DPUB_AD_APB_DECON_MAIN_PCLKM", "CLK_GOUT_DPUB_ACLK_DECON",
            "CLK_GOUT_DPUF0_AD_APB_DMA_PCLKM", "CLK_GOUT_DPUF0_ACLK_DMA",
            "CLK_GOUT_DPUF0_ACLK_DPP", "CLK_GOUT_DPUF0_ACLK_C2SERV"):
    m = re.search(rf"GATE\({sym}\b.*?\)\s*,", src, re.S)
    if not m or "CLK_IS_CRITICAL" in m.group(0):
        sys.exit(1)
for req in ("CLK_CON_DIV_DIV_CLK_HSI0_USB31DRD",
            "CLK_MOUT_HSI0_USB20PHY_USER",
            "CLK_DOUT_HSI0_USB31DRD",
            "CLK_FOUT_G3D_PLL",
            "g3d_cmu_info",
            "samsung,exynos2100-cmu-g3d",
            "dpub_cmu_info",
            "dpuf0_cmu_info",
            "samsung,exynos2100-cmu-dpub",
            "samsung,exynos2100-cmu-dpuf0",
            "peric1_cmu_info",
            "samsung,exynos2100-cmu-peric1"):
    if req not in src:
        sys.exit(1)
for sym in ("CLK_GOUT_PERIC0_RSTNSYNC_USI_I2C", "CLK_GOUT_PERIC0_RSTNSYNC_USI00",
            "CLK_GOUT_PERIC0_RSTNSYNC_USI01", "CLK_GOUT_PERIC0_RSTNSYNC_USI02",
            "CLK_GOUT_PERIC0_RSTNSYNC_USI03", "CLK_GOUT_PERIC0_RSTNSYNC_USI04",
            "CLK_GOUT_PERIC0_RSTNSYNC_USI05",
            "CLK_GOUT_CMU_G3D_SWITCH",
            "CLK_GOUT_CMU_DPUB_BUS",
            "CLK_GOUT_CMU_DPUF0_BUS"):
    m = re.search(rf"GATE\({sym}\b.*?\)\s*,", src, re.S)
    if not m or "CLK_IGNORE_UNUSED" not in m.group(0):
        sys.exit(1)
PYEOF
then
	ok "CMU_TOP/HSI0/G3D/DPUB/DPUF0/PERIC0/PERIC1/HSI1 critical flags and consumer-held gates verified (#56)"
else
	bad "CMU_TOP/HSI0/G3D/DPUB/DPUF0/PERIC0/PERIC1/HSI1 clock guard check failed"
fi
if python3 - "${OUTDIR}/verify-dtb.dts" <<'PYEOF'
import re, sys
dts = open(sys.argv[1]).read()
if "clock-usi-200m" in dts:
    sys.exit(1)
def get_node_props(pat):
    m = re.search(rf"{pat}\s*\{{([^{{}}]*)", dts, re.S)
    return m.group(1) if m else None
def get_ph(props):
    m = re.search(r"phandle\s*=\s*<(0x[0-9a-fA-F]+|[0-9]+)>", props)
    return int(m.group(1), 0) if m else None
def get_prop_vals(props, prop):
    m = re.search(rf"{prop}\s*=\s*<([^>]+)>", props)
    return [int(x, 0) for x in m.group(1).split()] if m else None
osc = get_node_props(r"clock-oscclk")
top = get_node_props(r"clock-controller@1a330000")
peric0 = get_node_props(r"clock-controller@10400000")
peric1 = get_node_props(r"clock-controller@10700000")
hsi1 = get_node_props(r"clock-controller@11000000")
p_peric0 = get_node_props(r"pinctrl@10430000")
p_peric1 = get_node_props(r"pinctrl@10730000")
p_hsi1 = get_node_props(r"pinctrl@11040000")
if not all((osc, top, peric0, peric1, hsi1, p_peric0, p_peric1, p_hsi1)):
    sys.exit(1)
if 'samsung,exynos2100-cmu-peric1' not in peric1:
    sys.exit(1)
osc_ph, top_ph = get_ph(osc), get_ph(top)
peric0_ph, peric1_ph, hsi1_ph = get_ph(peric0), get_ph(peric1), get_ph(hsi1)
if not all((osc_ph, top_ph, peric0_ph, peric1_ph, hsi1_ph)):
    sys.exit(1)
if get_prop_vals(peric1, "clocks") != [top_ph, 42, osc_ph] or 'clock-names = "bus", "oscclk";' not in peric1:
    sys.exit(1)
if get_prop_vals(p_peric0, "clocks") != [peric0_ph, 49] or 'clock-names = "pclk";' not in p_peric0:
    sys.exit(1)
if get_prop_vals(p_peric1, "clocks") != [peric1_ph, 4] or 'clock-names = "pclk";' not in p_peric1:
    sys.exit(1)
if get_prop_vals(p_hsi1, "clocks") != [hsi1_ph, 4] or 'clock-names = "pclk";' not in p_hsi1:
    sys.exit(1)
PYEOF
then
	ok "DTB instantiates cmu_peric1 (0x10700000), drops clock-usi-200m, and wires pinctrl_peric0/peric1/hsi1 (#56 Etappe 4)"
else
	bad "DTB cmu_peric1, clock-usi-200m removal, or pinctrl clock wiring check failed"
fi
if python3 - "${OUTDIR}/verify-dtb.dts" <<'PYEOF'
import re, sys
dts = open(sys.argv[1]).read()
for old in ("clock-hsi0-26m", "clock-hsi0-bus"):
    if old in dts:
        sys.exit(1)
osc = re.search(r"clock-oscclk\s*\{(.*?)\};", dts, re.S)
hsi0 = re.search(r"clock-controller@10a00000\s*\{(.*?)\};", dts, re.S)
if not osc or not hsi0 or 'samsung,exynos2100-cmu-hsi0' not in hsi0.group(1):
    sys.exit(1)
m_osc_ph = re.search(r"phandle\s*=\s*<(0x[0-9a-fA-F]+|[0-9]+)>", osc.group(1))
m_hsi0_ph = re.search(r"phandle\s*=\s*<(0x[0-9a-fA-F]+|[0-9]+)>", hsi0.group(1))
if not m_osc_ph or not m_hsi0_ph:
    sys.exit(1)
osc_ph = m_osc_ph.group(1)
hsi0_ph = m_hsi0_ph.group(1)
phy = re.search(r"phy@10c00000\s*\{(.*?)\n\t+\};", dts, re.S)
usb = re.search(r"usb@10e00000\s*\{(.*?)\n\t+\};", dts, re.S)
if not phy or not usb:
    sys.exit(1)
if f"clocks = <{hsi0_ph} 0x11 {osc_ph} {hsi0_ph} 0x11 {hsi0_ph} 0x15 {hsi0_ph} 0x14>;" not in phy.group(1):
    sys.exit(1)
if f"clocks = <{hsi0_ph} 0x12 {hsi0_ph} 0x13>;" not in usb.group(1):
    sys.exit(1)
PYEOF
then
	ok "DTB instantiates cmu_hsi0 (0x10a00000) and wires USB PHY + DWC3 without fixed-clock placeholders (#56)"
else
	bad "DTB cmu_hsi0 instantiation or USB PHY/DWC3 clock wiring check failed"
fi
if python3 - "${OUTDIR}/verify-dtb.dts" <<'PYEOF'
import re, sys
dts = open(sys.argv[1]).read()
pd = re.search(r"power-domain@15862480\s*\{(.*?)\};", dts, re.S)
if not pd or 'samsung,exynos2100-pd' not in pd.group(1):
    sys.exit(1)
m_ph = re.search(r"phandle\s*=\s*<(0x[0-9a-fA-F]+|[0-9]+)>", pd.group(1))
if not m_ph:
    sys.exit(1)
ph = m_ph.group(1)
for node in (r"phy@10c00000", r"usb@10e00000"):
    m = re.search(rf"{node}\s*\{{(.*?)\n\t+\}};", dts, re.S)
    if not m or f"power-domains = <{ph}>" not in m.group(1):
        sys.exit(1)
PYEOF
then
	ok "DTB wires pd_hsi0 (0x15862480) to USB PHY + DWC3 (#54/#56)"
else
	bad "DTB pd_hsi0 consumer wiring check failed"
fi
if python3 - "${OUTDIR}/verify-dtb.dts" <<'PYEOF'
import re, sys
dts = open(sys.argv[1]).read()
osc = re.search(r"clock-oscclk\s*\{(.*?)\};", dts, re.S)
top = re.search(r"clock-controller@1a330000\s*\{(.*?)\};", dts, re.S)
dpuf0 = re.search(r"clock-controller@19c00000\s*\{(.*?)\};", dts, re.S)
dpub = re.search(r"clock-controller@19e00000\s*\{(.*?)\};", dts, re.S)
pd_hsi0 = re.search(r"power-domain@15862480\s*\{(.*?)\};", dts, re.S)
pd_dpub = re.search(r"power-domain@15862000\s*\{(.*?)\};", dts, re.S)
pd_dpuf0 = re.search(r"power-domain@15862080\s*\{(.*?)\};", dts, re.S)
pd_dpuf1 = re.search(r"power-domain@15862100\s*\{(.*?)\};", dts, re.S)
fb = re.search(r"framebuffer\s*\{(.*?)\};", dts, re.S)
if not all((osc, top, dpuf0, dpub, pd_hsi0, pd_dpub, pd_dpuf0, pd_dpuf1, fb)):
    sys.exit(1)
if 'samsung,exynos2100-cmu-dpuf0' not in dpuf0.group(1) or 'samsung,exynos2100-cmu-dpub' not in dpub.group(1):
    sys.exit(1)
for pd_node in (pd_dpub, pd_dpuf0, pd_dpuf1):
    if 'samsung,exynos2100-pd' not in pd_node.group(1):
        sys.exit(1)
def get_ph(node):
    m = re.search(r"phandle\s*=\s*<(0x[0-9a-fA-F]+|[0-9]+)>", node.group(1))
    return int(m.group(1), 0) if m else None
osc_ph, top_ph = get_ph(osc), get_ph(top)
dpuf0_ph, dpub_ph = get_ph(dpuf0), get_ph(dpub)
hsi0_pd_ph, dpub_pd_ph, dpuf0_pd_ph, dpuf1_pd_ph = get_ph(pd_hsi0), get_ph(pd_dpub), get_ph(pd_dpuf0), get_ph(pd_dpuf1)
if not all((osc_ph, top_ph, dpuf0_ph, dpub_ph, hsi0_pd_ph, dpub_pd_ph, dpuf0_pd_ph, dpuf1_pd_ph)):
    sys.exit(1)
def get_prop_vals(node, prop):
    m = re.search(rf"{prop}\s*=\s*<([^>]+)>", node.group(1))
    return [int(x, 0) for x in m.group(1).split()] if m else None
if get_prop_vals(pd_dpub, "power-domains") != [hsi0_pd_ph]:
    sys.exit(1)
if get_prop_vals(pd_dpuf0, "power-domains") != [dpub_pd_ph]:
    sys.exit(1)
if get_prop_vals(pd_dpuf1, "power-domains") != [dpub_pd_ph]:
    sys.exit(1)
if get_prop_vals(dpuf0, "clocks") != [top_ph, 25, osc_ph] or 'clock-names = "bus", "oscclk";' not in dpuf0.group(1):
    sys.exit(1)
if get_prop_vals(dpub, "clocks") != [top_ph, 22, osc_ph] or 'clock-names = "bus", "oscclk";' not in dpub.group(1):
    sys.exit(1)
if get_prop_vals(fb, "clocks") != [dpub_ph, 5, dpub_ph, 4, dpuf0_ph, 6, dpuf0_ph, 7, dpuf0_ph, 22, dpuf0_ph, 4]:
    sys.exit(1)
if get_prop_vals(fb, "power-domains") != [dpub_pd_ph, dpuf0_pd_ph, dpuf1_pd_ph]:
    sys.exit(1)
PYEOF
then
	ok "DTB instantiates cmu_dpuf0/dpub and pd_dpub/dpuf0/dpuf1 and wires simple-framebuffer (#56 Etappe 3)"
else
	bad "DTB cmu_dpuf0/dpub, DPU PDs, or simple-framebuffer wiring check failed"
fi
if python3 - "${OUTDIR}/verify-dtb.dts" <<'PYEOF'
import re, sys
dts = open(sys.argv[1]).read()
if "clock-g3d" in dts:
    sys.exit(1)
osc = re.search(r"clock-oscclk\s*\{(.*?)\};", dts, re.S)
top = re.search(r"clock-controller@1a330000\s*\{(.*?)\};", dts, re.S)
g3d = re.search(r"clock-controller@18400000\s*\{(.*?)\};", dts, re.S)
pd = re.search(r"power-domain@15862300\s*\{(.*?)\};", dts, re.S)
gpu = re.search(r"gpu@18500000\s*\{(.*?)\n\t+\};", dts, re.S)
if not osc or not top or not g3d or not pd or not gpu:
    sys.exit(1)
if 'samsung,exynos2100-cmu-g3d' not in g3d.group(1) or 'samsung,exynos2100-pd' not in pd.group(1):
    sys.exit(1)
m_osc = re.search(r"phandle\s*=\s*<(0x[0-9a-fA-F]+|[0-9]+)>", osc.group(1))
m_top = re.search(r"phandle\s*=\s*<(0x[0-9a-fA-F]+|[0-9]+)>", top.group(1))
m_g3d = re.search(r"phandle\s*=\s*<(0x[0-9a-fA-F]+|[0-9]+)>", g3d.group(1))
m_pd = re.search(r"phandle\s*=\s*<(0x[0-9a-fA-F]+|[0-9]+)>", pd.group(1))
if not m_osc or not m_top or not m_g3d or not m_pd:
    sys.exit(1)
osc_ph, top_ph, g3d_ph, pd_ph = m_osc.group(1), m_top.group(1), m_g3d.group(1), m_pd.group(1)
if f"clocks = <{top_ph} 0x40 {top_ph} 0x3c {osc_ph}>;" not in g3d.group(1):
    sys.exit(1)
if 'clock-names = "bus", "shader", "oscclk";' not in g3d.group(1):
    sys.exit(1)
if f"clocks = <{g3d_ph} 0x18 {g3d_ph} 0x16 {g3d_ph} 0x17>;" not in gpu.group(1):
    sys.exit(1)
if 'clock-names = "gpu", "bus", "bus_ace";' not in gpu.group(1):
    sys.exit(1)
if f"power-domains = <{pd_ph}>;" not in gpu.group(1):
    sys.exit(1)
PYEOF
then
	ok "DTB instantiates cmu_g3d (0x18400000) + pd_embedded_g3d (0x15862300) and wires gpu@18500000 without clock-g3d (#56 Etappe 2)"
else
	bad "DTB cmu_g3d / pd_embedded_g3d instantiation or gpu@18500000 wiring check failed"
fi
if grep -q "exynos_pd_probe" "${OUTDIR}/verify-vmlinux.syms" \
   && grep -q "exynos5_usbdrd_phy_probe" "${OUTDIR}/verify-vmlinux.syms" \
   && grep -q "exynos5_usbdrd_pm_runtime_allow" "${OUTDIR}/verify-vmlinux.syms" \
   && grep -q "devm_pm_runtime_set_active_enabled" "${REPO_DIR}/drivers/phy/samsung/phy-exynos5-usbdrd.c" \
   && grep -q "pm_runtime_forbid" "${REPO_DIR}/drivers/phy/samsung/phy-exynos5-usbdrd.c"; then
	ok "USB31DRD PHY runtime PM + exynos-pd active in vmlinux for pd_hsi0 hold (#54 Stage 2)"
else
	bad "USB31DRD PHY runtime PM or exynos-pd guard missing"
fi
SH_BIN=$(command -v busybox >/dev/null 2>&1 && echo "busybox sh" || echo "sh")
UFS_SIM=$(mktemp -d)
mkdir -p "${UFS_SIM}/mods" "${UFS_SIM}/root/etc"
for m in phy-exynos-ufs.ko ufshcd-core.ko ufshcd-pltfrm.ko ufs-exynos.ko; do
	: > "${UFS_SIM}/mods/${m}"
done
if ${SH_BIN} -c '
set -e
export P3S_INIT_SOURCE_ONLY=1
export P3S_UFS_MODULES_DIR="'"${UFS_SIM}"'/mods"
export P3S_ROOT="'"${UFS_SIM}"'/root"
export P3S_CMDLINE="'"${UFS_SIM}"'/cmdline"
export P3S_LOG="'"${UFS_SIM}"'/ufs.log"
: > "${P3S_CMDLINE}"
. "'"${RESCUE_DIR}"'/initramfs/init"
insmod() {
    echo "${1##*/}" >> "'"${UFS_SIM}"'/insmod.order"
    [ "${1##*/}" != "ufs-exynos.ko" ]
}
if load_ufs_modules; then exit 1; fi
[ "$(tr "\n" " " < "'"${UFS_SIM}"'/insmod.order")" = "phy-exynos-ufs.ko ufshcd-core.ko ufshcd-pltfrm.ko ufs-exynos.ko " ]
grep -q "UFS insmod ufs-exynos.ko failed (USB/SSH unaffected)" "${P3S_LOG}"
' && ${SH_BIN} -c '
set -e
export P3S_INIT_SOURCE_ONLY=1
export P3S_UFS_MODULES_DIR="'"${UFS_SIM}"'/mods"
export P3S_ROOT="'"${UFS_SIM}"'/root"
export P3S_CMDLINE="'"${UFS_SIM}"'/cmdline"
export P3S_LOG="'"${UFS_SIM}"'/skip.log"
echo "console=ttyGS0 p3s.noufs" > "${P3S_CMDLINE}"
. "'"${RESCUE_DIR}"'/initramfs/init"
insmod() { exit 99; }
load_ufs_modules
grep -q "UFS module load skipped (rescue override)" "${P3S_LOG}"
'; then
	ok "load_ufs_modules loads in dependency order, survives UFS failure, and honors p3s.noufs"
else
	bad "load_ufs_modules host simulation failed"
fi
rm -rf "${UFS_SIM}"

section "p3s-reboot-recovery, p3s-flash-boot & p3s-ufs-stress host simulation (#48)"
REBOOT_SIM=$(mktemp -d)
mkdir -p "${REBOOT_SIM}/bin"
cat <<'EOF' > "${REBOOT_SIM}/bin/sync"
#!/bin/sh
echo "sync" >> "${REBOOT_SIM_LOG}"
EOF
cat <<'EOF' > "${REBOOT_SIM}/bin/devmem"
#!/bin/sh
echo "devmem $*" >> "${REBOOT_SIM_LOG}"
[ "${REBOOT_SIM_FAIL_DEVMEM:-0}" = "0" ]
EOF
cat <<'EOF' > "${REBOOT_SIM}/bin/busybox"
#!/bin/sh
echo "busybox $*" >> "${REBOOT_SIM_LOG}"
EOF
chmod 0755 "${REBOOT_SIM}/bin/sync" "${REBOOT_SIM}/bin/devmem" "${REBOOT_SIM}/bin/busybox"
if REBOOT_SIM_LOG="${REBOOT_SIM}/calls.log" PATH="${REBOOT_SIM}/bin:${PATH}" \
   sh "${RESCUE_DIR}/initramfs/usr/sbin/p3s-reboot-recovery" >/dev/null 2>&1 \
   && [ "$(tr '\n' ';' < "${REBOOT_SIM}/calls.log")" = "sync;devmem 0x1586080c 32 0x12345604;busybox reboot -f;" ]; then
	ok "p3s-reboot-recovery runs sync -> devmem 0x1586080c 32 0x12345604 -> busybox reboot -f"
else
	bad "p3s-reboot-recovery command sequence mismatch"
fi
: > "${REBOOT_SIM}/fail.log"
if ! REBOOT_SIM_LOG="${REBOOT_SIM}/fail.log" REBOOT_SIM_FAIL_DEVMEM=1 PATH="${REBOOT_SIM}/bin:${PATH}" \
     sh "${RESCUE_DIR}/initramfs/usr/sbin/p3s-reboot-recovery" >/dev/null 2>&1 \
     && ! grep -q "busybox reboot" "${REBOOT_SIM}/fail.log"; then
	ok "p3s-reboot-recovery aborts before reboot if devmem fails"
else
	bad "p3s-reboot-recovery failed to abort on devmem failure"
fi
mkdir -p "${REBOOT_SIM}/deb_bin"
cat <<'EOF' > "${REBOOT_SIM}/deb_bin/sync"
#!/bin/sh
echo "sync" >> "${REBOOT_SIM_LOG}"
EOF
cat <<'EOF' > "${REBOOT_SIM}/deb_bin/reboot"
#!/bin/sh
echo "reboot $*" >> "${REBOOT_SIM_LOG}"
EOF
chmod 0755 "${REBOOT_SIM}/deb_bin/sync" "${REBOOT_SIM}/deb_bin/reboot"
ln -sf "$(command -v python3)" "${REBOOT_SIM}/deb_bin/python3"
ln -sf "$(command -v sh)" "${REBOOT_SIM}/deb_bin/sh"
truncate -s 361107456 "${REBOOT_SIM}/fakemem"
: > "${REBOOT_SIM}/deb.log"
if REBOOT_SIM_LOG="${REBOOT_SIM}/deb.log" P3S_DEVMEM_PATH="${REBOOT_SIM}/fakemem" \
   PATH="${REBOOT_SIM}/deb_bin" \
   /bin/sh "${RESCUE_DIR}/initramfs/usr/sbin/p3s-reboot-recovery" >/dev/null 2>&1 \
   && [ "$(tr '\n' ';' < "${REBOOT_SIM}/deb.log")" = "sync;reboot -f;" ] \
   && python3 -c "import struct,sys; f=open(sys.argv[1],'rb'); f.seek(0x1586080c); sys.exit(0 if struct.unpack('<I',f.read(4))[0]==0x12345604 else 1)" "${REBOOT_SIM}/fakemem"; then
	ok "p3s-reboot-recovery writes PMU magic via python3 /dev/mem and calls reboot -f in Debian rootfs"
else
	bad "p3s-reboot-recovery Debian python3 fallback failed"
fi
rm -rf "${REBOOT_SIM}"

FLASH_SIM=$(mktemp -d)
mkdir -p "${FLASH_SIM}/dev/block/by-name" "${FLASH_SIM}/sys/class/block/sda13" "${FLASH_SIM}/sys/class/block/sda15" "${FLASH_SIM}/run"
dd if=/dev/zero of="${FLASH_SIM}/dev/sda13" bs=4096 count=1 status=none
dd if=/dev/zero of="${FLASH_SIM}/dev/sda15" bs=4096 count=1 status=none
dd if=/dev/urandom of="${FLASH_SIM}/newboot.img" bs=4096 count=1 status=none
NEW_SHA=$(sha256sum "${FLASH_SIM}/newboot.img" | awk '{print $1}')
echo 8 > "${FLASH_SIM}/sys/class/block/sda13/size"
printf 'DEVNAME=sda13\nPARTN=13\nPARTNAME=boot\n' > "${FLASH_SIM}/sys/class/block/sda13/uevent"
echo 8 > "${FLASH_SIM}/sys/class/block/sda15/size"
printf 'DEVNAME=sda15\nPARTN=15\nPARTNAME=recovery\n' > "${FLASH_SIM}/sys/class/block/sda15/uevent"
ln -sf "${FLASH_SIM}/dev/sda13" "${FLASH_SIM}/dev/block/by-name/boot"
if P3S_TEST_ALLOW_NONROOT=1 P3S_DEV_DIR="${FLASH_SIM}/dev" P3S_SYSFS_DIR="${FLASH_SIM}/sys" \
   P3S_RUN_DIR="${FLASH_SIM}/run" P3S_EXPECTED_BOOT_SIZE=4096 P3S_TEST_AVAIL_BYTES=16777216 \
   P3S_TEST_SKIP_BLOCKDEV=1 \
   sh "${RESCUE_DIR}/initramfs/usr/sbin/p3s-flash-boot" "${FLASH_SIM}/newboot.img" "${NEW_SHA}" >/dev/null 2>&1 \
   && [ "$(sha256sum "${FLASH_SIM}/dev/sda13" | awk '{print $1}')" = "${NEW_SHA}" ]; then
	ok "p3s-flash-boot writes valid PARTNAME=boot (sda13) and verifies readback"
else
	bad "p3s-flash-boot positive test failed"
fi
ln -sf "${FLASH_SIM}/dev/sda15" "${FLASH_SIM}/dev/block/by-name/boot"
if ! P3S_TEST_ALLOW_NONROOT=1 P3S_DEV_DIR="${FLASH_SIM}/dev" P3S_SYSFS_DIR="${FLASH_SIM}/sys" \
     P3S_RUN_DIR="${FLASH_SIM}/run" P3S_EXPECTED_BOOT_SIZE=4096 P3S_TEST_AVAIL_BYTES=16777216 \
     P3S_TEST_SKIP_BLOCKDEV=1 \
     sh "${RESCUE_DIR}/initramfs/usr/sbin/p3s-flash-boot" "${FLASH_SIM}/newboot.img" "${NEW_SHA}" >/dev/null 2>&1; then
	ok "p3s-flash-boot refuses non-sda13 / PARTNAME=recovery target"
else
	bad "p3s-flash-boot failed to block sda15 / PARTNAME=recovery"
fi
ln -sf "${FLASH_SIM}/dev/sda13" "${FLASH_SIM}/dev/block/by-name/boot"
if ! P3S_TEST_ALLOW_NONROOT=1 P3S_DEV_DIR="${FLASH_SIM}/dev" P3S_SYSFS_DIR="${FLASH_SIM}/sys" \
     P3S_RUN_DIR="${FLASH_SIM}/run" P3S_EXPECTED_BOOT_SIZE=4096 P3S_TEST_AVAIL_BYTES=16777216 \
     P3S_TEST_SKIP_BLOCKDEV=1 \
     sh "${RESCUE_DIR}/initramfs/usr/sbin/p3s-flash-boot" "${FLASH_SIM}/newboot.img" \
     "0000000000000000000000000000000000000000000000000000000000000000" >/dev/null 2>&1; then
	ok "p3s-flash-boot refuses mismatched pre-write sha256"
else
	bad "p3s-flash-boot failed to catch bad pre-write sha256"
fi
dd if=/dev/zero of="${FLASH_SIM}/badreadback.img" bs=4096 count=1 status=none
if ! P3S_TEST_ALLOW_NONROOT=1 P3S_DEV_DIR="${FLASH_SIM}/dev" P3S_SYSFS_DIR="${FLASH_SIM}/sys" \
     P3S_RUN_DIR="${FLASH_SIM}/run" P3S_EXPECTED_BOOT_SIZE=4096 P3S_TEST_AVAIL_BYTES=16777216 \
     P3S_TEST_SKIP_BLOCKDEV=1 P3S_TEST_READBACK_DEV="${FLASH_SIM}/badreadback.img" \
     sh "${RESCUE_DIR}/initramfs/usr/sbin/p3s-flash-boot" "${FLASH_SIM}/newboot.img" "${NEW_SHA}" >/dev/null 2>&1; then
	ok "p3s-flash-boot detects readback sha256 mismatch"
else
	bad "p3s-flash-boot failed to detect readback mismatch"
fi
rm -rf "${FLASH_SIM}"

STRESS_SIM=$(mktemp -d)
mkdir -p "${STRESS_SIM}/dev/block/by-name" "${STRESS_SIM}/sys/class/block/sda34" "${STRESS_SIM}/sys/class/block/sda13"
truncate -s 20971520 "${STRESS_SIM}/dev/sda34"
truncate -s 4194304 "${STRESS_SIM}/dev/sda13"
echo 40960 > "${STRESS_SIM}/sys/class/block/sda34/size"
echo 0 > "${STRESS_SIM}/sys/class/block/sda34/ro"
printf 'DEVNAME=sda34\nPARTN=34\nPARTNAME=userdata\n' > "${STRESS_SIM}/sys/class/block/sda34/uevent"
echo 8192 > "${STRESS_SIM}/sys/class/block/sda13/size"
printf 'DEVNAME=sda13\nPARTN=13\nPARTNAME=boot\n' > "${STRESS_SIM}/sys/class/block/sda13/uevent"
ln -sf "${STRESS_SIM}/dev/sda34" "${STRESS_SIM}/dev/block/by-name/userdata"
if P3S_TEST_ALLOW_NONROOT=1 P3S_DEV_DIR="${STRESS_SIM}/dev" P3S_SYSFS_DIR="${STRESS_SIM}/sys" \
   P3S_TEST_SKIP_BLOCKDEV=1 P3S_TEST_SKIP_DMESG=1 P3S_TEST_NO_DIRECT=1 \
   sh "${RESCUE_DIR}/initramfs/usr/sbin/p3s-ufs-stress" --confirm-userdata-wipe \
   --streams 3 --chunk-mib 4 --bs-mib 4 --persist-out "${STRESS_SIM}/persist.txt" >/dev/null 2>&1 \
   && P_OFF=$(awk '{print $1}' "${STRESS_SIM}/persist.txt") \
   && P_SHA=$(awk '{print $2}' "${STRESS_SIM}/persist.txt") \
   && P3S_TEST_ALLOW_NONROOT=1 P3S_DEV_DIR="${STRESS_SIM}/dev" P3S_SYSFS_DIR="${STRESS_SIM}/sys" \
      P3S_TEST_SKIP_BLOCKDEV=1 \
      sh "${RESCUE_DIR}/initramfs/usr/sbin/p3s-ufs-stress" --verify-persist "${P_SHA}" --persist-offset-mib "${P_OFF}" >/dev/null 2>&1; then
	ok "p3s-ufs-stress runs 3x parallel write+readback checksums and verifies persistence on userdata (sda34)"
else
	bad "p3s-ufs-stress positive simulation failed"
fi
if ! P3S_TEST_ALLOW_NONROOT=1 P3S_DEV_DIR="${STRESS_SIM}/dev" P3S_SYSFS_DIR="${STRESS_SIM}/sys" \
     P3S_TEST_SKIP_BLOCKDEV=1 \
     sh "${RESCUE_DIR}/initramfs/usr/sbin/p3s-ufs-stress" --verify-persist "0000000000000000000000000000000000000000000000000000000000000000" --persist-offset-mib "${P_OFF}" >/dev/null 2>&1; then
	ok "p3s-ufs-stress detects persistence checksum mismatch"
else
	bad "p3s-ufs-stress failed to detect persistence mismatch"
fi
ln -sf "${STRESS_SIM}/dev/sda13" "${STRESS_SIM}/dev/block/by-name/userdata"
if ! P3S_TEST_ALLOW_NONROOT=1 P3S_DEV_DIR="${STRESS_SIM}/dev" P3S_SYSFS_DIR="${STRESS_SIM}/sys" \
     P3S_TEST_SKIP_BLOCKDEV=1 P3S_TEST_SKIP_DMESG=1 P3S_TEST_NO_DIRECT=1 \
     sh "${RESCUE_DIR}/initramfs/usr/sbin/p3s-ufs-stress" --confirm-userdata-wipe --streams 1 --chunk-mib 4 --bs-mib 4 >/dev/null 2>&1; then
	ok "p3s-ufs-stress refuses non-sda34 / non-userdata target"
else
	bad "p3s-ufs-stress failed to reject sda13 target"
fi
mkdir -p "${STRESS_SIM}/sys/class/block/sda15"
truncate -s 4194304 "${STRESS_SIM}/dev/sda15"
echo 8192 > "${STRESS_SIM}/sys/class/block/sda15/size"
printf 'DEVNAME=sda15\nPARTN=15\nPARTNAME=recovery\nPARTUUID=00000000-0000-0000-0000-000000000015\n' > "${STRESS_SIM}/sys/class/block/sda15/uevent"
ln -sf "${STRESS_SIM}/dev/sda15" "${STRESS_SIM}/dev/block/by-name/userdata"
if ! P3S_TEST_ALLOW_NONROOT=1 P3S_DEV_DIR="${STRESS_SIM}/dev" P3S_SYSFS_DIR="${STRESS_SIM}/sys" \
     P3S_TEST_SKIP_BLOCKDEV=1 P3S_TEST_SKIP_DMESG=1 P3S_TEST_NO_DIRECT=1 \
     sh "${RESCUE_DIR}/initramfs/usr/sbin/p3s-ufs-stress" --confirm-userdata-wipe --streams 1 --chunk-mib 4 --bs-mib 4 >/dev/null 2>&1; then
	ok "p3s-ufs-stress refuses writable recovery (sda15 / PARTNAME=recovery)"
else
	bad "p3s-ufs-stress failed to reject sda15 recovery target"
fi
ln -sf "${STRESS_SIM}/dev/sda34" "${STRESS_SIM}/dev/block/by-name/userdata"
truncate -s 1048576 "${STRESS_SIM}/short_src"
if ! P3S_TEST_ALLOW_NONROOT=1 P3S_DEV_DIR="${STRESS_SIM}/dev" P3S_SYSFS_DIR="${STRESS_SIM}/sys" \
     P3S_TEST_SKIP_BLOCKDEV=1 P3S_TEST_SKIP_DMESG=1 P3S_TEST_NO_DIRECT=1 \
     P3S_STRESS_SRC="${STRESS_SIM}/short_src" \
     sh "${RESCUE_DIR}/initramfs/usr/sbin/p3s-ufs-stress" --confirm-userdata-wipe --streams 1 --chunk-mib 4 --bs-mib 4 >/dev/null 2>&1; then
	ok "p3s-ufs-stress catches truncated stream / pipeline byte-count mismatch"
else
	bad "p3s-ufs-stress failed to catch short write pipeline"
fi
mkdir -p "${STRESS_SIM}/badbin"
cat <<'EOF' > "${STRESS_SIM}/badbin/sha256sum"
#!/bin/sh
exit 42
EOF
chmod 0755 "${STRESS_SIM}/badbin/sha256sum"
if ! PATH="${STRESS_SIM}/badbin:${PATH}" P3S_TEST_ALLOW_NONROOT=1 P3S_DEV_DIR="${STRESS_SIM}/dev" P3S_SYSFS_DIR="${STRESS_SIM}/sys" \
     P3S_TEST_SKIP_BLOCKDEV=1 P3S_TEST_SKIP_DMESG=1 P3S_TEST_NO_DIRECT=1 \
     sh "${RESCUE_DIR}/initramfs/usr/sbin/p3s-ufs-stress" --confirm-userdata-wipe --streams 1 --chunk-mib 4 --bs-mib 4 >/dev/null 2>&1; then
	ok "p3s-ufs-stress propagates pipeline stage exit failures"
else
	bad "p3s-ufs-stress failed to catch pipeline stage exit failure"
fi
REAL_DD="$(command -v dd)"
rm -f "${STRESS_SIM}/dev/sda34"
truncate -s 20971520 "${STRESS_SIM}/dev/sda34"
mkdir -p "${STRESS_SIM}/baddd_w" "${STRESS_SIM}/baddd_r"
cat <<EOF > "${STRESS_SIM}/baddd_w/dd"
#!/bin/sh
for a in "\$@"; do
    case "\$a" in
        of=*) exit 5 ;;
    esac
done
exec "${REAL_DD}" "\$@"
EOF
cat <<EOF > "${STRESS_SIM}/baddd_r/dd"
#!/bin/sh
for a in "\$@"; do
    case "\$a" in
        skip=*) cat >/dev/null || true; "${REAL_DD}" if=/dev/zero bs=4M count=1 status=none; exit 6 ;;
    esac
done
exec "${REAL_DD}" "\$@"
EOF
chmod 0755 "${STRESS_SIM}/baddd_w/dd" "${STRESS_SIM}/baddd_r/dd"
if ! PATH="${STRESS_SIM}/baddd_w:${PATH}" P3S_TEST_ALLOW_NONROOT=1 P3S_DEV_DIR="${STRESS_SIM}/dev" P3S_SYSFS_DIR="${STRESS_SIM}/sys" \
     P3S_TEST_SKIP_BLOCKDEV=1 P3S_TEST_SKIP_DMESG=1 P3S_TEST_NO_DIRECT=1 P3S_STRESS_SRC=/dev/zero \
     sh "${RESCUE_DIR}/initramfs/usr/sbin/p3s-ufs-stress" --confirm-userdata-wipe --streams 1 --chunk-mib 4 --bs-mib 4 >/dev/null 2>&1 \
   && ! PATH="${STRESS_SIM}/baddd_r:${PATH}" P3S_TEST_ALLOW_NONROOT=1 P3S_DEV_DIR="${STRESS_SIM}/dev" P3S_SYSFS_DIR="${STRESS_SIM}/sys" \
        P3S_TEST_SKIP_BLOCKDEV=1 P3S_TEST_SKIP_DMESG=1 P3S_TEST_NO_DIRECT=1 P3S_STRESS_SRC=/dev/zero \
        sh "${RESCUE_DIR}/initramfs/usr/sbin/p3s-ufs-stress" --confirm-userdata-wipe --streams 1 --chunk-mib 4 --bs-mib 4 >/dev/null 2>&1; then
	ok "p3s-ufs-stress catches dd write/readback failures even on matching zeroed blocks"
else
	bad "p3s-ufs-stress failed to catch dd write or readback failure on zeroed blocks"
fi
dd if=/dev/zero of="${STRESS_SIM}/unaligned_src" bs=12345 count=1 status=none
STRESS_UNALIGN_OUT=$(P3S_TEST_ALLOW_NONROOT=1 P3S_DEV_DIR="${STRESS_SIM}/dev" P3S_SYSFS_DIR="${STRESS_SIM}/sys" \
                     P3S_TEST_SKIP_BLOCKDEV=1 P3S_TEST_SKIP_DMESG=1 P3S_TEST_NO_DIRECT=1 \
                     P3S_STRESS_SRC="${STRESS_SIM}/unaligned_src" \
                     sh "${RESCUE_DIR}/initramfs/usr/sbin/p3s-ufs-stress" --confirm-userdata-wipe --streams 1 --chunk-mib 4 --bs-mib 4 2>&1 || echo "__EXIT_NONZERO__")
if printf '%s\n' "${STRESS_UNALIGN_OUT}" | grep -q "__EXIT_NONZERO__" \
   && printf '%s\n' "${STRESS_UNALIGN_OUT}" | grep -q "unaligned"; then
	ok "p3s-ufs-stress catches unaligned truncated stream"
else
	bad "p3s-ufs-stress failed to flag unaligned truncated stream"
fi
# >4 GiB (6144 MiB = 6442450944 B) O(1)-RAM simulation for p3s-ufs-stress
echo 134217728 > "${STRESS_SIM}/sys/class/block/sda34/size"
mkdir -p "${STRESS_SIM}/dd6g"
cat <<EOF > "${STRESS_SIM}/dd6g/dd"
#!/bin/sh
out_args=""
is_target_w=0
is_target_r=0
for a in "\$@"; do
    case "\$a" in
        of=${STRESS_SIM}/dev/sda34) is_target_w=1 ;;
        if=${STRESS_SIM}/dev/sda34) is_target_r=1 ;;
    esac
done
if [ "\${is_target_w}" = "1" ]; then
    for a in "\$@"; do
        case "\$a" in
            of=*|seek=*|conv=*) ;;
            *) out_args="\${out_args} \$a" ;;
        esac
    done
    exec "${REAL_DD}" \${out_args} of=/dev/null
fi
if [ "\${is_target_r}" = "1" ]; then
    for a in "\$@"; do
        case "\$a" in
            if=*|skip=*) ;;
            *) out_args="\${out_args} \$a" ;;
        esac
    done
    exec "${REAL_DD}" if=/dev/zero \${out_args}
fi
exec "${REAL_DD}" "\$@"
EOF
chmod 0755 "${STRESS_SIM}/dd6g/dd"
UFS_6G_OUT=$(PATH="${STRESS_SIM}/dd6g:${PATH}" P3S_TEST_ALLOW_NONROOT=1 P3S_DEV_DIR="${STRESS_SIM}/dev" P3S_SYSFS_DIR="${STRESS_SIM}/sys" \
             P3S_TEST_SKIP_BLOCKDEV=1 P3S_TEST_SKIP_DMESG=1 P3S_TEST_NO_DIRECT=1 P3S_STRESS_SRC=/dev/zero \
             sh "${RESCUE_DIR}/initramfs/usr/sbin/p3s-ufs-stress" --confirm-userdata-wipe --streams 1 --chunk-mib 6144 --bs-mib 4 2>&1)
if [ "$?" -eq 0 ] && printf '%s\n' "${UFS_6G_OUT}" | grep -q "PASS: stream 0 (6144 MiB / 6442450944 B at 0 MiB)"; then
	ok "p3s-ufs-stress verifies >4 GiB (6442450944 B) stream without 32-bit overflow or 6 GiB RAM"
else
	bad "p3s-ufs-stress >4 GiB (6442450944 B) simulation failed"
fi
rm -rf "${STRESS_SIM}"

RFS_SIM=$(mktemp -d)
mkdir -p "${RFS_SIM}/dev/block/by-name" "${RFS_SIM}/sys/class/block/sda34" "${RFS_SIM}/sys/class/block/sda15"
truncate -s 16777216 "${RFS_SIM}/dev/sda34"
truncate -s 16777216 "${RFS_SIM}/dev/sda15"
truncate -s 16777216 "${RFS_SIM}/rootfs.img"
mkfs.ext4 -q -F -L p3s-root "${RFS_SIM}/rootfs.img"
RFS_BYTES=$(stat -c %s "${RFS_SIM}/rootfs.img")
RFS_SHA=$(sha256sum "${RFS_SIM}/rootfs.img" | awk '{print $1}')
echo 32768 > "${RFS_SIM}/sys/class/block/sda34/size"
echo 0 > "${RFS_SIM}/sys/class/block/sda34/ro"
printf 'DEVNAME=sda34\nPARTN=34\nPARTNAME=userdata\nPARTUUID=00000000-0000-0000-0000-000000000034\n' > "${RFS_SIM}/sys/class/block/sda34/uevent"
echo 32768 > "${RFS_SIM}/sys/class/block/sda15/size"
echo 0 > "${RFS_SIM}/sys/class/block/sda15/ro"
printf 'DEVNAME=sda15\nPARTN=15\nPARTNAME=recovery\nPARTUUID=00000000-0000-0000-0000-000000000015\n' > "${RFS_SIM}/sys/class/block/sda15/uevent"
ln -sf "${RFS_SIM}/dev/sda34" "${RFS_SIM}/dev/block/by-name/userdata"
if P3S_TEST_ALLOW_NONROOT=1 P3S_DEV_DIR="${RFS_SIM}/dev" P3S_SYSFS_DIR="${RFS_SIM}/sys" \
   P3S_FIND_USERDATA="${RESCUE_DIR}/initramfs/usr/sbin/p3s-find-userdata" P3S_TEST_SKIP_BLOCKDEV=1 \
   sh "${RESCUE_DIR}/initramfs/usr/sbin/p3s-flash-rootfs" - "${RFS_BYTES}" "${RFS_SHA}" < "${RFS_SIM}/rootfs.img" >/dev/null 2>&1 \
   && [ "$(sha256sum "${RFS_SIM}/dev/sda34" | awk '{print $1}')" = "${RFS_SHA}" ]; then
	ok "p3s-flash-rootfs streams ext4 p3s-root to PARTNAME=userdata with byte+sha256 readback"
else
	bad "p3s-flash-rootfs positive stream simulation failed"
fi
ln -sf "${RFS_SIM}/dev/sda15" "${RFS_SIM}/dev/block/by-name/userdata"
if ! P3S_TEST_ALLOW_NONROOT=1 P3S_DEV_DIR="${RFS_SIM}/dev" P3S_SYSFS_DIR="${RFS_SIM}/sys" \
     P3S_FIND_USERDATA="${RESCUE_DIR}/initramfs/usr/sbin/p3s-find-userdata" P3S_TEST_SKIP_BLOCKDEV=1 \
     sh "${RESCUE_DIR}/initramfs/usr/sbin/p3s-flash-rootfs" "${RFS_SIM}/rootfs.img" "${RFS_BYTES}" "${RFS_SHA}" >/dev/null 2>&1; then
	ok "p3s-flash-rootfs refuses writable recovery (sda15 / PARTNAME=recovery)"
else
	bad "p3s-flash-rootfs failed to reject sda15 recovery"
fi
ln -sf "${RFS_SIM}/dev/sda34" "${RFS_SIM}/dev/block/by-name/userdata"
dd if=/dev/zero of="${RFS_SIM}/bad_rb.img" bs=4096 count=4096 status=none
if ! P3S_TEST_ALLOW_NONROOT=1 P3S_DEV_DIR="${RFS_SIM}/dev" P3S_SYSFS_DIR="${RFS_SIM}/sys" \
     P3S_FIND_USERDATA="${RESCUE_DIR}/initramfs/usr/sbin/p3s-find-userdata" P3S_TEST_SKIP_BLOCKDEV=1 \
     P3S_TEST_READBACK_DEV="${RFS_SIM}/bad_rb.img" \
     sh "${RESCUE_DIR}/initramfs/usr/sbin/p3s-flash-rootfs" "${RFS_SIM}/rootfs.img" "${RFS_BYTES}" "${RFS_SHA}" >/dev/null 2>&1; then
	ok "p3s-flash-rootfs catches readback sha256 mismatch"
else
	bad "p3s-flash-rootfs failed to detect readback mismatch"
fi
truncate -s 8388608 "${RFS_SIM}/short_rb.img"
if ! P3S_TEST_ALLOW_NONROOT=1 P3S_DEV_DIR="${RFS_SIM}/dev" P3S_SYSFS_DIR="${RFS_SIM}/sys" \
     P3S_FIND_USERDATA="${RESCUE_DIR}/initramfs/usr/sbin/p3s-find-userdata" P3S_TEST_SKIP_BLOCKDEV=1 \
     P3S_TEST_READBACK_DEV="${RFS_SIM}/short_rb.img" \
     sh "${RESCUE_DIR}/initramfs/usr/sbin/p3s-flash-rootfs" "${RFS_SIM}/rootfs.img" "${RFS_BYTES}" "${RFS_SHA}" >/dev/null 2>&1; then
	ok "p3s-flash-rootfs catches truncated readback image"
else
	bad "p3s-flash-rootfs failed to detect truncated readback"
fi
dd if="${RFS_SIM}/rootfs.img" of="${RFS_SIM}/trunc_stream.img" bs=4096 count=2048 status=none
dd if="${RFS_SIM}/rootfs.img" of="${RFS_SIM}/unaligned_stream.img" bs=12345 count=1 status=none
cat "${RFS_SIM}/rootfs.img" > "${RFS_SIM}/over_stream.img"
dd if=/dev/zero bs=4096 count=1 status=none >> "${RFS_SIM}/over_stream.img"
dd if=/dev/zero of="${RFS_SIM}/badsha_stream.img" bs=4096 count=4096 status=none
: > "${RFS_SIM}/empty_stream.img"
mkdir -p "${RFS_SIM}/baddd"
cat <<EOF > "${RFS_SIM}/baddd/dd"
#!/bin/sh
for a in "\$@"; do
    case "\$a" in
        of=${RFS_SIM}/dev/sda34) exit 5 ;;
    esac
done
exec "${REAL_DD}" "\$@"
EOF
chmod 0755 "${RFS_SIM}/baddd/dd"
UNALIGN_OUT=$(P3S_TEST_ALLOW_NONROOT=1 P3S_DEV_DIR="${RFS_SIM}/dev" P3S_SYSFS_DIR="${RFS_SIM}/sys" \
              P3S_FIND_USERDATA="${RESCUE_DIR}/initramfs/usr/sbin/p3s-find-userdata" P3S_TEST_SKIP_BLOCKDEV=1 \
              sh "${RESCUE_DIR}/initramfs/usr/sbin/p3s-flash-rootfs" - "${RFS_BYTES}" "${RFS_SHA}" < "${RFS_SIM}/unaligned_stream.img" 2>&1 || echo "__EXIT_NONZERO__")
if ! (P3S_TEST_ALLOW_NONROOT=1 P3S_DEV_DIR="${RFS_SIM}/dev" P3S_SYSFS_DIR="${RFS_SIM}/sys" \
      P3S_FIND_USERDATA="${RESCUE_DIR}/initramfs/usr/sbin/p3s-find-userdata" P3S_TEST_SKIP_BLOCKDEV=1 \
      sh "${RESCUE_DIR}/initramfs/usr/sbin/p3s-flash-rootfs" - "${RFS_BYTES}" "${RFS_SHA}" < "${RFS_SIM}/trunc_stream.img" >/dev/null 2>&1) \
   && printf '%s\n' "${UNALIGN_OUT}" | grep -q "__EXIT_NONZERO__" \
   && printf '%s\n' "${UNALIGN_OUT}" | grep -q "unaligned" \
   && ! (P3S_TEST_ALLOW_NONROOT=1 P3S_DEV_DIR="${RFS_SIM}/dev" P3S_SYSFS_DIR="${RFS_SIM}/sys" \
         P3S_FIND_USERDATA="${RESCUE_DIR}/initramfs/usr/sbin/p3s-find-userdata" P3S_TEST_SKIP_BLOCKDEV=1 \
         sh "${RESCUE_DIR}/initramfs/usr/sbin/p3s-flash-rootfs" - "${RFS_BYTES}" "${RFS_SHA}" < "${RFS_SIM}/empty_stream.img" >/dev/null 2>&1) \
   && ! (P3S_TEST_ALLOW_NONROOT=1 P3S_DEV_DIR="${RFS_SIM}/dev" P3S_SYSFS_DIR="${RFS_SIM}/sys" \
         P3S_FIND_USERDATA="${RESCUE_DIR}/initramfs/usr/sbin/p3s-find-userdata" P3S_TEST_SKIP_BLOCKDEV=1 \
         sh "${RESCUE_DIR}/initramfs/usr/sbin/p3s-flash-rootfs" - "${RFS_BYTES}" "${RFS_SHA}" < "${RFS_SIM}/over_stream.img" >/dev/null 2>&1) \
   && ! (P3S_TEST_ALLOW_NONROOT=1 P3S_DEV_DIR="${RFS_SIM}/dev" P3S_SYSFS_DIR="${RFS_SIM}/sys" \
         P3S_FIND_USERDATA="${RESCUE_DIR}/initramfs/usr/sbin/p3s-find-userdata" P3S_TEST_SKIP_BLOCKDEV=1 \
         sh "${RESCUE_DIR}/initramfs/usr/sbin/p3s-flash-rootfs" - "${RFS_BYTES}" "${RFS_SHA}" < "${RFS_SIM}/badsha_stream.img" >/dev/null 2>&1) \
   && ! (PATH="${RFS_SIM}/baddd:${PATH}" P3S_TEST_ALLOW_NONROOT=1 P3S_DEV_DIR="${RFS_SIM}/dev" P3S_SYSFS_DIR="${RFS_SIM}/sys" \
         P3S_FIND_USERDATA="${RESCUE_DIR}/initramfs/usr/sbin/p3s-find-userdata" P3S_TEST_SKIP_BLOCKDEV=1 \
         sh "${RESCUE_DIR}/initramfs/usr/sbin/p3s-flash-rootfs" - "${RFS_BYTES}" "${RFS_SHA}" < "${RFS_SIM}/rootfs.img" >/dev/null 2>&1); then
	ok "p3s-flash-rootfs rejects empty, truncated, unaligned, oversized, bad-sha256, and dd-failing streams"
else
	bad "p3s-flash-rootfs failed to reject one or more malformed/truncated streams"
fi
# >4 GiB (6442450944 B = 6 GiB) O(1)-RAM streaming write+readback test for p3s-flash-rootfs
echo 134217728 > "${RFS_SIM}/sys/class/block/sda34/size"
mkdir -p "${RFS_SIM}/dd6g"
cat <<EOF > "${RFS_SIM}/dd6g/dd"
#!/bin/sh
out_args=""
is_target_w=0
for a in "\$@"; do
    case "\$a" in
        of=${RFS_SIM}/dev/sda34) is_target_w=1 ;;
    esac
done
if [ "\${is_target_w}" = "1" ]; then
    for a in "\$@"; do
        case "\$a" in
            of=*|conv=*) ;;
            *) out_args="\${out_args} \$a" ;;
        esac
    done
    exec "${REAL_DD}" \${out_args} of=/dev/null
fi
exec "${REAL_DD}" "\$@"
EOF
chmod 0755 "${RFS_SIM}/dd6g/dd"
SHA_6G_ZERO="5c32c2b28999325bc5ad39d6530bcb46fbdf1f86375a991b7269764c50b0d109"
RFS_6G_OUT=$(dd if=/dev/zero bs=4M count=1536 status=none \
             | PATH="${RFS_SIM}/dd6g:${PATH}" P3S_TEST_ALLOW_NONROOT=1 P3S_DEV_DIR="${RFS_SIM}/dev" P3S_SYSFS_DIR="${RFS_SIM}/sys" \
               P3S_FIND_USERDATA="${RESCUE_DIR}/initramfs/usr/sbin/p3s-find-userdata" \
               P3S_TEST_SKIP_BLOCKDEV=1 P3S_TEST_SKIP_LABEL=1 P3S_TEST_READBACK_DEV=/dev/zero \
               sh "${RESCUE_DIR}/initramfs/usr/sbin/p3s-flash-rootfs" - 6442450944 "${SHA_6G_ZERO}" 2>&1)
if [ "$?" -eq 0 ] && printf '%s\n' "${RFS_6G_OUT}" | grep -q "OK: flashed .*6442450944 B) sha256=${SHA_6G_ZERO}"; then
	ok "p3s-flash-rootfs streams >4 GiB (6442450944 B) with exact 64-bit write+readback verification"
else
	bad "p3s-flash-rootfs >4 GiB (6442450944 B) simulation failed"
fi
if [ -x "${WORK}/root/bin/busybox" ] && command -v qemu-aarch64 >/dev/null 2>&1; then
	BB_ARM64="${WORK}/root/bin/busybox"
	if python3 - "${RESCUE_DIR}/initramfs/usr/sbin/p3s-flash-rootfs" "${RFS_SIM}/fn.sh" <<'PYEOF'
import sys
s = open(sys.argv[1]).read()
start = s.index("p3s_count_stream_bytes()")
end = s.index("\nWORK=", start)
open(sys.argv[2], "w").write("#!/bin/sh\nset -e\n" + s[start:end] + "\n")
PYEOF
	then
		mkdir -p "${RFS_SIM}/bb_bin"
		for _bb_app in sh dd awk cat; do
			ln -sf "${BB_ARM64}" "${RFS_SIM}/bb_bin/${_bb_app}"
		done
		Q_6G=$(dd if=/dev/zero bs=4M count=1536 status=none \
		       | qemu-aarch64 "${BB_ARM64}" sh -c "export PATH='${RFS_SIM}/bb_bin'; . '${RFS_SIM}/fn.sh'; p3s_count_stream_bytes '${RFS_SIM}/q6g.out' '${RFS_SIM}/q6g.err'; cat '${RFS_SIM}/q6g.out'")
		Q_4G4K=$({ dd if=/dev/zero bs=4M count=1024 status=none; dd if=/dev/zero bs=4096 count=1 status=none; } \
		         | qemu-aarch64 "${BB_ARM64}" sh -c "export PATH='${RFS_SIM}/bb_bin'; . '${RFS_SIM}/fn.sh'; p3s_count_stream_bytes '${RFS_SIM}/q4g.out' '${RFS_SIM}/q4g.err'; cat '${RFS_SIM}/q4g.out'")
		Q_UNALIGN=$(dd if=/dev/zero bs=123 count=1 status=none \
		            | qemu-aarch64 "${BB_ARM64}" sh -c "export PATH='${RFS_SIM}/bb_bin'; . '${RFS_SIM}/fn.sh'; p3s_count_stream_bytes '${RFS_SIM}/qu.out' '${RFS_SIM}/qu.err'; cat '${RFS_SIM}/qu.out'")
		if [ "${Q_6G}" = "6442450944" ] && [ "${Q_4G4K}" = "4294971392" ] && [ "${Q_UNALIGN}" = "unaligned(0*4096+1_partial)" ]; then
			ok "arm64 busybox p3s_count_stream_bytes counts 6 GiB (6442450944 B), 4 GiB+4 KiB (4294971392 B), and unaligned streams under qemu-aarch64"
		else
			bad "arm64 busybox p3s_count_stream_bytes mismatch (6G=${Q_6G}, 4G4K=${Q_4G4K}, unaligned=${Q_UNALIGN})"
		fi
	else
		bad "failed to extract p3s_count_stream_bytes for qemu-aarch64 check"
	fi
fi
if grep -q 'P3S_64BIT_BYTECOUNT' "${RESCUE_DIR}/initramfs/usr/sbin/p3s-flash-rootfs" \
   && grep -q 'P3S_64BIT_BYTECOUNT' "${RESCUE_DIR}/initramfs/usr/sbin/p3s-ufs-stress" \
   && grep -q 'P3S_64BIT_BYTECOUNT' "${RESCUE_DIR}/scripts/deploy-rootfs.sh"; then
	ok "deploy-rootfs.sh requires P3S_64BIT_BYTECOUNT on remote p3s-flash-rootfs (stages fixed helper onto v18/v19)"
else
	bad "P3S_64BIT_BYTECOUNT marker or deploy-rootfs.sh staging guard missing"
fi
rm -rf "${RFS_SIM}"

for sym in CONFIG_EXT4_FS CONFIG_EXT4_FS_POSIX_ACL CONFIG_CGROUPS CONFIG_MEMCG \
	   CONFIG_AUTOFS_FS CONFIG_SECCOMP; do
	require_cfg "${sym#CONFIG_}" y
done

section "switch_root, boot menu & p3s-gadget-init host simulation (#50)"
MENU_BIN="${OUTDIR}/work/rescue-menu-keys"
if [ -x "${MENU_BIN}" ] && command -v qemu-aarch64 >/dev/null 2>&1; then
	MSIM=$(mktemp -d)
	# EV_KEY (type=1), code=114 (VOL_DOWN -> rescue), value=1 -> 24-byte input_event
	python3 -c 'import struct,sys; sys.stdout.buffer.write(struct.pack("<QQHHi", 1, 0, 1, 114, 1))' > "${MSIM}/ev_voldown"
	python3 -c 'import struct,sys; sys.stdout.buffer.write(struct.pack("<QQHHi", 1, 0, 1, 115, 1))' > "${MSIM}/ev_volup"
	python3 -c 'import struct,sys; sys.stdout.buffer.write(struct.pack("<QQHHi", 1, 0, 1, 116, 1))' > "${MSIM}/ev_power"
	printf 'telnet\n' > "${MSIM}/tty_telnet"
	: > "${MSIM}/ev_empty"
	if [ "$(qemu-aarch64 "${MENU_BIN}" --timeout 1 --drain 0 "${MSIM}/ev_voldown" 2>/dev/null)" = "rescue" ] \
	   && [ "$(qemu-aarch64 "${MENU_BIN}" --timeout 1 --drain 0 "${MSIM}/ev_volup" 2>/dev/null)" = "rootfs" ] \
	   && [ "$(qemu-aarch64 "${MENU_BIN}" --timeout 1 --drain 0 "${MSIM}/ev_power" 2>/dev/null)" = "rootfs" ] \
	   && [ "$(qemu-aarch64 "${MENU_BIN}" --timeout 1 --drain 0 --tty "${MSIM}/tty_telnet" 2>/dev/null)" = "telnet" ] \
	   && [ "$(qemu-aarch64 "${MENU_BIN}" --timeout 0.2 --drain 0 "${MSIM}/ev_empty" 2>/dev/null)" = "rootfs" ]; then
		ok "rescue-menu-keys selects rescue (vol-down), rootfs (vol-up/power/timeout), telnet (serial)"
	else
		bad "rescue-menu-keys 3-way selection failed under qemu-aarch64"
	fi
	rm -rf "${MSIM}"
else
	bad "missing rescue-menu-keys or qemu-aarch64 for boot menu verification"
fi

SW_SIM=$(mktemp -d)
mkdir -p "${SW_SIM}/bin" "${SW_SIM}/run" "${SW_SIM}/dev" "${SW_SIM}/proc" "${SW_SIM}/sys/class/block/sda34" "${SW_SIM}/sys/class/graphics/fb0" \
         "${SW_SIM}/newroot/lib/systemd" "${SW_SIM}/newroot/usr/sbin" "${SW_SIM}/newroot/usr/lib" "${SW_SIM}/newroot/etc/systemd/network" \
         "${SW_SIM}/cfg/usb_gadget/p3s/functions/ncm.usb0" "${SW_SIM}/net/ncm0"
printf '1\n' > "${SW_SIM}/sys/class/graphics/fb0/blank"
printf 'ncm0\n' > "${SW_SIM}/cfg/usb_gadget/p3s/functions/ncm.usb0/ifname"
cat <<'EOF' > "${SW_SIM}/bin/ip"
#!/bin/sh
echo "ip $*" >> "${P3S_IP_LOG}"
[ "$1" = "-4" ] && exit 1
exit 0
EOF
chmod 0755 "${SW_SIM}/bin/ip"
if P3S_CONFIGFS="${SW_SIM}/cfg" P3S_SYS_CLASS_NET="${SW_SIM}/net" P3S_IP_CMD="${SW_SIM}/bin/ip" \
   P3S_IP_LOG="${SW_SIM}/ip.log" sh "${RESCUE_DIR}/initramfs/usr/sbin/p3s-gadget-init" >/dev/null 2>&1 \
   && grep -q "ip addr add 172.16.42.2/24 dev ncm0" "${SW_SIM}/ip.log" \
   && grep -q "ip link set ncm0 up" "${SW_SIM}/ip.log"; then
	ok "p3s-gadget-init configures 172.16.42.2/24 and brings up NCM gadget interface"
else
	bad "p3s-gadget-init network setup simulation failed"
fi

if P3S_RUN_DIR="${SW_SIM}/run" sh "${RESCUE_DIR}/initramfs/usr/sbin/p3s-go-rootfs" >/dev/null 2>&1 \
   && [ -f "${SW_SIM}/run/go-rootfs" ]; then
	ok "p3s-go-rootfs creates /run/go-rootfs trigger"
else
	bad "p3s-go-rootfs trigger creation failed"
fi

# Bounded rescue fallback when userdata has no p3s-root ext4 label
truncate -s 16777216 "${SW_SIM}/dev/sda34"
printf 'DEVNAME=sda34\nPARTN=34\nPARTNAME=userdata\nPARTUUID=00000000-0000-0000-0000-000000000034\n' > "${SW_SIM}/sys/class/block/sda34/uevent"
if ${SH_BIN} -c '
set -e
export P3S_INIT_SOURCE_ONLY=1 P3S_NEWROOT="'"${SW_SIM}"'/newroot" P3S_RUN_DIR="'"${SW_SIM}"'/run"
export P3S_DEV_DIR="'"${SW_SIM}"'/dev" P3S_PROC_DIR="'"${SW_SIM}"'/proc" P3S_SYSFS_DIR="'"${SW_SIM}"'/sys"
export P3S_FIND_USERDATA="'"${RESCUE_DIR}"'/initramfs/usr/sbin/p3s-find-userdata"
export P3S_SWITCH_ROOT_TIMEOUT=2 P3S_SWITCH_SLEEP=0 P3S_LOG="'"${SW_SIM}"'/fb.log"
. "'"${RESCUE_DIR}"'/initramfs/init"
if try_switch_root; then exit 1; fi
grep -q "falling back to rescue mode" "${P3S_LOG}"
'; then
	ok "try_switch_root falls back cleanly to rescue when p3s-root is absent"
else
	bad "try_switch_root rescue fallback simulation failed"
fi

# Positive switch_root flow with mock mount/e2fsck/switch_root & superblock label check
mkfs.ext4 -q -F -L p3s-root "${SW_SIM}/dev/sda34"
: > "${SW_SIM}/newroot/lib/systemd/systemd"
chmod 0755 "${SW_SIM}/newroot/lib/systemd/systemd"
cat <<'EOF' > "${SW_SIM}/bin/mount"
#!/bin/sh
echo "mount $*" >> "${SW_CALLS}"
exit 0
EOF
cat <<'EOF' > "${SW_SIM}/bin/umount"
#!/bin/sh
echo "umount $*" >> "${SW_CALLS}"
exit 0
EOF
cat <<'EOF' > "${SW_SIM}/bin/e2fsck"
#!/bin/sh
echo "e2fsck $*" >> "${SW_CALLS}"
exit 0
EOF
cat <<'EOF' > "${SW_SIM}/bin/switch_root"
#!/bin/sh
echo "switch_root $*" >> "${SW_CALLS}"
exit 0
EOF
chmod 0755 "${SW_SIM}/bin/mount" "${SW_SIM}/bin/umount" "${SW_SIM}/bin/e2fsck" "${SW_SIM}/bin/switch_root"
mkdir -p "${SW_SIM}/fw/brcm" "${SW_SIM}/fw/alt" "${SW_SIM}/kmods"
printf 'fwbin\n' > "${SW_SIM}/fw/brcm/brcmfmac4389-pcie.bin"
printf 'fwclm\n' > "${SW_SIM}/fw/brcm/brcmfmac4389-pcie.clm_blob"
printf 'fwtxt\n' > "${SW_SIM}/fw/brcm/brcmfmac4389-pcie.txt"
printf 'fwalt\n' > "${SW_SIM}/fw/alt/bcmdhd_sta.bin_c1"
printf 'dummy-dep\n' > "${SW_SIM}/kmods/modules.dep"
if (
	export PATH="${SW_SIM}/bin:${PATH}"
	export SW_CALLS="${SW_SIM}/calls.log"
	export P3S_INIT_SOURCE_ONLY=1 P3S_NEWROOT="${SW_SIM}/newroot" P3S_RUN_DIR="${SW_SIM}/run"
	export P3S_DEV_DIR="${SW_SIM}/dev" P3S_PROC_DIR="${SW_SIM}/proc" P3S_SYSFS_DIR="${SW_SIM}/sys"
	export P3S_FIND_USERDATA="${RESCUE_DIR}/initramfs/usr/sbin/p3s-find-userdata"
	export P3S_E2FSCK="${SW_SIM}/bin/e2fsck"
	export P3S_MOUNT_CMD="${SW_SIM}/bin/mount"
	export P3S_UMOUNT_CMD="${SW_SIM}/bin/umount"
	export P3S_SWITCH_ROOT_CMD="${SW_SIM}/bin/switch_root"
	export P3S_GADGET_INIT_SRC="${RESCUE_DIR}/initramfs/usr/sbin/p3s-gadget-init"
	export P3S_GADGET_LINK_SRC="${RESCUE_DIR}/initramfs/etc/systemd/network/10-gadget.link"
	export P3S_PCIE_INIT_SRC="${RESCUE_DIR}/initramfs/usr/sbin/p3s-pcie-init"
	export P3S_PCIE_LIB_SRC="${RESCUE_DIR}/initramfs/usr/lib/p3s-pcie.sh"
	export P3S_FW_BRCM_SRC="${SW_SIM}/fw/brcm"
	export P3S_FW_ALT_SRC="${SW_SIM}/fw/alt"
	export P3S_TOUCH_PROBE_SRC="${RESCUE_DIR}/initramfs/usr/sbin/p3s-touch-probe"
	export P3S_TOUCH_SELFTEST_SRC="${RESCUE_DIR}/initramfs/usr/sbin/p3s-touch-selftest"
	export P3S_TOUCH_ACCEPT_SRC="${RESCUE_DIR}/scripts/p3s-touch-accept.sh"
	export P3S_WLAN_ACCEPT_SRC="${RESCUE_DIR}/scripts/p3s-wlan-accept.sh"
	export P3S_WLAN_TRY_SRC="${RESCUE_DIR}/scripts/p3s-wlan-try.sh"
	export P3S_KMOD_SRC_DIR="${SW_SIM}/kmods"
	export P3S_GPU_INIT_SRC="${RESCUE_DIR}/initramfs/usr/sbin/p3s-gpu-init"
	export P3S_GPU_LIB_SRC="${RESCUE_DIR}/initramfs/usr/lib/p3s-gpu.sh"
	export P3S_GPU_ACCEPT_SRC="${RESCUE_DIR}/scripts/p3s-gpu-accept.sh"
	export P3S_SWITCH_ROOT_TIMEOUT=2 P3S_SWITCH_SLEEP=0 P3S_LOG="${SW_SIM}/sw.log"
	${SH_BIN} -c '. "'"${RESCUE_DIR}"'/initramfs/init"; try_switch_root'
) && grep -q "e2fsck -p ${SW_SIM}/dev/sda34" "${SW_SIM}/calls.log" \
  && grep -q "mount -o move ${SW_SIM}/dev ${SW_SIM}/newroot/dev" "${SW_SIM}/calls.log" \
  && grep -q "mount -o move ${SW_SIM}/run ${SW_SIM}/newroot/run" "${SW_SIM}/calls.log" \
  && grep -q "switch_root -c /dev/console ${SW_SIM}/newroot /sbin/init" "${SW_SIM}/calls.log" \
  && cmp -s "${RESCUE_DIR}/initramfs/usr/sbin/p3s-gadget-init" "${SW_SIM}/newroot/usr/sbin/p3s-gadget-init" \
  && cmp -s "${RESCUE_DIR}/initramfs/etc/systemd/network/10-gadget.link" "${SW_SIM}/newroot/etc/systemd/network/10-gadget.link" \
  && cmp -s "${RESCUE_DIR}/initramfs/usr/sbin/p3s-pcie-init" "${SW_SIM}/newroot/usr/sbin/p3s-pcie-init" \
  && cmp -s "${RESCUE_DIR}/initramfs/usr/lib/p3s-pcie.sh" "${SW_SIM}/newroot/usr/lib/p3s-pcie.sh" \
  && cmp -s "${RESCUE_DIR}/initramfs/usr/sbin/p3s-touch-probe" "${SW_SIM}/newroot/usr/sbin/p3s-touch-probe" \
  && cmp -s "${RESCUE_DIR}/initramfs/usr/sbin/p3s-touch-selftest" "${SW_SIM}/newroot/usr/sbin/p3s-touch-selftest" \
  && cmp -s "${RESCUE_DIR}/scripts/p3s-touch-accept.sh" "${SW_SIM}/newroot/usr/sbin/p3s-touch-accept" \
  && cmp -s "${RESCUE_DIR}/scripts/p3s-wlan-accept.sh" "${SW_SIM}/newroot/usr/sbin/p3s-wlan-accept" \
  && cmp -s "${RESCUE_DIR}/scripts/p3s-wlan-try.sh" "${SW_SIM}/newroot/usr/sbin/p3s-wlan-try" \
  && cmp -s "${SW_SIM}/kmods/modules.dep" "${SW_SIM}/newroot/lib/modules/kmods/modules.dep" \
  && cmp -s "${SW_SIM}/fw/brcm/brcmfmac4389-pcie.bin" "${SW_SIM}/newroot/lib/firmware/brcm/brcmfmac4389-pcie.bin" \
  && cmp -s "${SW_SIM}/fw/alt/bcmdhd_sta.bin_c1" "${SW_SIM}/newroot/lib/firmware/brcm-p3s/bcmdhd_sta.bin_c1" \
  && cmp -s "${RESCUE_DIR}/initramfs/usr/sbin/p3s-gpu-init" "${SW_SIM}/newroot/usr/sbin/p3s-gpu-init" \
  && cmp -s "${RESCUE_DIR}/initramfs/usr/lib/p3s-gpu.sh" "${SW_SIM}/newroot/usr/lib/p3s-gpu.sh" \
  && cmp -s "${RESCUE_DIR}/scripts/p3s-gpu-accept.sh" "${SW_SIM}/newroot/usr/sbin/p3s-gpu-accept" \
  && [ "$(cat "${SW_SIM}/sys/class/graphics/fb0/blank")" = "0" ]; then
	ok "try_switch_root checks p3s-root, syncs gadget+pcie+fw+touch+gpu helpers, unblanks fb0, moves mounts, and execs switch_root"
else
	bad "try_switch_root positive simulation failed"
fi
rm -rf "${SW_SIM}"

section "Exynos2100 PCIe0 staged bring-up (#52)"
for sym in CONFIG_PCI CONFIG_PCI_MSI CONFIG_PCIEPORTBUS CONFIG_PCI_EXYNOS \
	   CONFIG_CFG80211 CONFIG_BRCMFMAC_PCIE CONFIG_BRCMDBG; do
	require_cfg "${sym#CONFIG_}" y
done
for sym in CONFIG_BRCMUTIL CONFIG_BRCMFMAC; do
	require_cfg "${sym#CONFIG_}" m
done
if grep -q 'BRCM_PCIE_4389_DEVICE_ID.*0x4441' "${REPO_DIR}/drivers/net/wireless/broadcom/brcm80211/include/brcm_hw_ids.h" \
   && grep -q 'BRCM_CC_4389_CHIP_ID.*0x4389' "${REPO_DIR}/drivers/net/wireless/broadcom/brcm80211/include/brcm_hw_ids.h" \
   && grep -q 'BRCMF_FW_CLM_DEF(4389, "brcmfmac4389-pcie")' "${REPO_DIR}/drivers/net/wireless/broadcom/brcm80211/brcmfmac/pcie.c" \
   && grep -q 'BRCM_CC_4389_CHIP_ID' "${REPO_DIR}/drivers/net/wireless/broadcom/brcm80211/brcmfmac/chip.c" \
   && grep -q 'SYSMEM_SRCI_NEW_SRNB_MASK' "${REPO_DIR}/drivers/net/wireless/broadcom/brcm80211/brcmfmac/chip.c" \
   && grep -q 'SYSMEM_SRCI_ROMNB_MASK' "${REPO_DIR}/drivers/net/wireless/broadcom/brcm80211/brcmfmac/chip.c" \
   && grep -q 'SYSMEM_SRCI_SRNB_MASK' "${REPO_DIR}/drivers/net/wireless/broadcom/brcm80211/brcmfmac/chip.c" \
   && grep -q 'BRCMF_PCIE_CFGREG_SUBSYSTEM_CTL' "${REPO_DIR}/drivers/net/wireless/broadcom/brcm80211/brcmfmac/pcie.c" \
   && grep -q 'BRCM_PCIE_4389_DEVICE_ID' "${REPO_DIR}/drivers/net/wireless/broadcom/brcm80211/brcmfmac/pcie.c" \
   && grep -q 'BRCMF_PCIE_BAR1_WINDOW.*0x84' "${REPO_DIR}/drivers/net/wireless/broadcom/brcm80211/brcmfmac/pcie.c" \
   && grep -q 'brcmf_pcie_tcm_win_locked' "${REPO_DIR}/drivers/net/wireless/broadcom/brcm80211/brcmfmac/pcie.c" \
   && grep -q 'bus_if->drvr->bus_reset.func' "${REPO_DIR}/drivers/net/wireless/broadcom/brcm80211/brcmfmac/core.c" \
   && grep -q 'DMA_BIT_MASK(36)' "${REPO_DIR}/drivers/net/wireless/broadcom/brcm80211/brcmfmac/pcie.c" \
   && grep -q 'dma_set_seg_boundary.*DMA_BIT_MASK(36)' "${REPO_DIR}/drivers/net/wireless/broadcom/brcm80211/brcmfmac/pcie.c" \
   && grep -q 'sharedram_addr + 84' "${REPO_DIR}/drivers/net/wireless/broadcom/brcm80211/brcmfmac/pcie.c" \
   && grep -q '0x00000100' "${REPO_DIR}/drivers/net/wireless/broadcom/brcm80211/brcmfmac/pcie.c" \
   && ! grep -q '0x00020000' "${REPO_DIR}/drivers/net/wireless/broadcom/brcm80211/brcmfmac/pcie.c" \
   && grep -q 'devinfo->shared.version < 6' "${REPO_DIR}/drivers/net/wireless/broadcom/brcm80211/brcmfmac/pcie.c" \
   && grep -q 'hostready_sent' "${REPO_DIR}/drivers/net/wireless/broadcom/brcm80211/brcmfmac/pcie.c" \
   && grep -q 'BRCMF_COMMONRING_H2D_PHASE_BIT' "${REPO_DIR}/drivers/net/wireless/broadcom/brcm80211/brcmfmac/commonring.h" \
   && grep -q 'brcmf_msgbuf_set_h2d_cmn_hdr' "${REPO_DIR}/drivers/net/wireless/broadcom/brcm80211/brcmfmac/msgbuf.c" \
   && grep -q 'NR_RX_PKTIDS[[:space:]]*4096' "${REPO_DIR}/drivers/net/wireless/broadcom/brcm80211/brcmfmac/msgbuf.c" \
   && grep -q 'EXYNOS_S2MPU_HIGH_RAM_BASE' "${REPO_DIR}/drivers/net/wireless/broadcom/brcm80211/brcmfmac/s2mpu.c" \
   && grep -q 'exynos2100_pcie_reset_ep' "${REPO_DIR}/drivers/pci/controller/dwc/pci-exynos.c" \
   && grep -q '0xc6000100UL' "${REPO_DIR}/drivers/net/wireless/broadcom/brcm80211/brcmfmac/s2mpu.c" \
   && grep -q 'EXYNOS_S2MPU_PCIE_GEN2_IDX.*7UL' "${REPO_DIR}/drivers/net/wireless/broadcom/brcm80211/brcmfmac/s2mpu.c"; then
	ok "brcmfmac & pci-exynos implement BCM4389 IPC v7 fixes (no ringupd clobber, H2D phase bit, HOSTRDY order, S2MPU idx 7, PERST reset_ep)"
else
	bad "brcmfmac/pci-exynos missing BCM4389 IPC v7 or reset_ep fixes"
fi
if grep -q -- '--status)' "${RESCUE_DIR}/initramfs/usr/sbin/p3s-pcie-init" \
   && grep -q -- '--reset-ep)' "${RESCUE_DIR}/initramfs/usr/sbin/p3s-pcie-init"; then
	ok "p3s-pcie-init supports --status and --reset-ep"
else
	bad "p3s-pcie-init missing --status or --reset-ep"
fi
for node in 'pcie@113b0000' 'samsung,exynos2100-pcie' 'regulator-wlan' \
	    'pcie0-clkreq-pins' 'pcie0-perst-pins' 'cfg-wlanen-pins' \
	    '0x21000000'; do
	if grep -q "${node}" "${OUTDIR}/verify-dtb.dts"; then
		ok "DTB has ${node}"
	else
		bad "DTB missing ${node}"
	fi
done
if grep -A3 'syscon@11020000' "${OUTDIR}/verify-dtb.dts" | grep -q '0x11020000 0x2000'; then
	ok "DTB syscon@11020000 spans 0x2000 (covers PCIe 0x1044/0x1050/0x1064)"
else
	bad "DTB syscon@11020000 does not span 0x2000"
fi
if grep -q 'EXYNOS2100_CLK_GATE_MANUAL' "${REPO_DIR}/drivers/pci/controller/dwc/pci-exynos.c" \
   && grep -q 'EXYNOS2100_PCIE_L12ERR_CTRL' "${REPO_DIR}/drivers/pci/controller/dwc/pci-exynos.c"; then
	ok "pci-exynos clears HWACG/sets GATE_MANUAL and clears PCIE_L12ERR_CTRL NCLK_OFF"
else
	bad "pci-exynos missing GATE_MANUAL or PCIE_L12ERR_CTRL handling"
fi
for sym in exynos_pcie_probe dw_pcie_host_scan_bus dw_pcie_host_finish_probe dw_pcie_host_bind_endpoints; do
	if grep -q "${sym}" "${OUTDIR}/verify-vmlinux.syms"; then
		ok "vmlinux has ${sym}"
	else
		bad "vmlinux missing ${sym}"
	fi
done
KREL=$(cat "${KBUILD}/include/config/kernel.release" 2>/dev/null || true)
BRCM_KO_ROOT="${OUTDIR}/work/root/lib/modules/${KREL}/kernel/drivers/net/wireless/broadcom/brcm80211"
if [ -n "${KREL}" ] && [ -s "${OUTDIR}/work/root/lib/modules/${KREL}/modules.dep" ]; then
	ok "initramfs stages /lib/modules/${KREL}/modules.dep"
else
	bad "initramfs missing /lib/modules/${KREL}/modules.dep"
fi
for ko in "${BRCM_KO_ROOT}/brcmutil/brcmutil.ko" \
	  "${BRCM_KO_ROOT}/brcmfmac/brcmfmac.ko" \
	  "${BRCM_KO_ROOT}/brcmfmac/wcc/brcmfmac-wcc.ko"; do
	if [ -s "${ko}" ] && modinfo -F vermagic "${ko}" 2>/dev/null | grep -q "^${KREL} "; then
		ok "module ${ko##*/} staged with matching vermagic (${KREL})"
	else
		bad "module ${ko##*/} missing or vermagic mismatch (${KREL})"
	fi
done
aarch64-linux-gnu-nm "${BRCM_KO_ROOT}/brcmfmac/brcmfmac.ko" > "${OUTDIR}/verify-brcmfmac.syms" 2>/dev/null || true
for sym in brcmf_pcie_probe brcmf_dma_alloc_coherent brcmf_dma_map_single; do
	if grep -q "${sym}" "${OUTDIR}/verify-brcmfmac.syms"; then
		ok "brcmfmac.ko has ${sym}"
	else
		bad "brcmfmac.ko missing ${sym}"
	fi
done
if "${SCRIPT_DIR}/test-pcie-init.sh" "${OUTDIR}" >/dev/null 2>&1; then
	ok "test-pcie-init.sh passed against built output (${OUTDIR})"
else
	bad "test-pcie-init.sh failed against built output (${OUTDIR})"
fi
if "${SCRIPT_DIR}/test-wlan-accept.sh" >/dev/null 2>&1; then
	ok "test-wlan-accept.sh passed (positive + negative host controls)"
else
	bad "test-wlan-accept.sh failed"
fi
if "${SCRIPT_DIR}/test-wlan-try.sh" >/dev/null 2>&1; then
	ok "test-wlan-try.sh passed (positive + negative host controls)"
else
	bad "test-wlan-try.sh failed"
fi
if [ -x "${SCRIPT_DIR}/test-wlan-regdom.sh" ] && sh -n "${SCRIPT_DIR}/test-wlan-regdom.sh"; then
	if "${SCRIPT_DIR}/test-wlan-regdom.sh" >/dev/null 2>&1; then
		ok "test-wlan-regdom.sh passed (cfg80211 regdb reload + brcmfmac custom 99 limitation #186)"
	else
		bad "test-wlan-regdom.sh failed"
	fi
else
	bad "test-wlan-regdom.sh missing, not executable, or invalid syntax"
fi

section "Vibration motor / haptic audit (#190)"
if [ -x "${SCRIPT_DIR}/test-haptic-audit.sh" ] && sh -n "${SCRIPT_DIR}/test-haptic-audit.sh"; then
	if "${SCRIPT_DIR}/test-haptic-audit.sh" >/dev/null 2>&1; then
		ok "test-haptic-audit.sh passed (cs40l25a hardware wiring documented; no unbacked PWM/GPIO vibrator)"
	else
		bad "test-haptic-audit.sh failed"
	fi
else
	bad "test-haptic-audit.sh missing, not executable, or invalid syntax"
fi

section "Fingerprint reader audit (#192)"
if [ -x "${SCRIPT_DIR}/test-fingerprint-audit.sh" ] && sh -n "${SCRIPT_DIR}/test-fingerprint-audit.sh"; then
	if "${SCRIPT_DIR}/test-fingerprint-audit.sh" >/dev/null 2>&1; then
		ok "test-fingerprint-audit.sh passed (qbt2000/QBT2608 wiring documented; no unbacked CONFIG_SPI or fabricated DTS)"
	else
		bad "test-fingerprint-audit.sh failed"
	fi
else
	bad "test-fingerprint-audit.sh missing, not executable, or invalid syntax"
fi

section "Modem interface audit (#195)"
if [ -x "${SCRIPT_DIR}/test-modem-audit.sh" ] && sh -n "${SCRIPT_DIR}/test-modem-audit.sh"; then
	if "${SCRIPT_DIR}/test-modem-audit.sh" >/dev/null 2>&1; then
		ok "test-modem-audit.sh passed (s5123ap wiring documented; cp_rmem carveouts intact; no unbacked WWAN or fabricated cpif)"
	else
		bad "test-modem-audit.sh failed"
	fi
else
	bad "test-modem-audit.sh missing, not executable, or invalid syntax"
fi

section "GPS and NFC audit (#197)"
if [ -x "${SCRIPT_DIR}/test-gps-nfc-audit.sh" ] && sh -n "${SCRIPT_DIR}/test-gps-nfc-audit.sh"; then
	if "${SCRIPT_DIR}/test-gps-nfc-audit.sh" >/dev/null 2>&1; then
		ok "test-gps-nfc-audit.sh passed (pn547 and BCM4773 wiring documented; no unbacked CONFIG_NFC/GNSS or fabricated DTS)"
	else
		bad "test-gps-nfc-audit.sh failed"
	fi
else
	bad "test-gps-nfc-audit.sh missing, not executable, or invalid syntax"
fi

section "Front camera audit (#199)"
if [ -x "${SCRIPT_DIR}/test-camera-audit.sh" ] && sh -n "${SCRIPT_DIR}/test-camera-audit.sh"; then
	if "${SCRIPT_DIR}/test-camera-audit.sh" >/dev/null 2>&1; then
		ok "test-camera-audit.sh passed (S5KGH1/SAK3J1 wiring documented; carveouts intact; no unbacked MEDIA_SUPPORT or fabricated DTS)"
	else
		bad "test-camera-audit.sh failed"
	fi
else
	bad "test-camera-audit.sh missing, not executable, or invalid syntax"
fi

section "Rear cameras audit (#201)"
if [ -x "${SCRIPT_DIR}/test-camera-audit.sh" ] && sh -n "${SCRIPT_DIR}/test-camera-audit.sh"; then
	if "${SCRIPT_DIR}/test-camera-audit.sh" >/dev/null 2>&1; then
		ok "test-camera-audit.sh passed (S5KHM3/S5KHM1/IMX563/SAK3J1 rear wiring documented; no unbacked MEDIA_SUPPORT or premature promotion)"
	else
		bad "test-camera-audit.sh failed"
	fi
else
	bad "test-camera-audit.sh missing, not executable, or invalid syntax"
fi

section "USB role switch and charging behaviour audit (#217)"
if [ -x "${SCRIPT_DIR}/test-usb-role-audit.sh" ] && sh -n "${SCRIPT_DIR}/test-usb-role-audit.sh"; then
	if "${SCRIPT_DIR}/test-usb-role-audit.sh" >/dev/null 2>&1; then
		ok "test-usb-role-audit.sh passed (dwc3 otg + usb-role-switch + max77705-typec/charger guard)"
	else
		bad "test-usb-role-audit.sh failed"
	fi
else
	bad "test-usb-role-audit.sh missing, not executable, or invalid syntax"
fi

section "BT A2DP and USB audio output-path limit audit (#219)"
if [ -x "${SCRIPT_DIR}/test-audio-sink-audit.sh" ] && sh -n "${SCRIPT_DIR}/test-audio-sink-audit.sh"; then
	if "${SCRIPT_DIR}/test-audio-sink-audit.sh" >/dev/null 2>&1; then
		ok "test-audio-sink-audit.sh passed (SND_USB_AUDIO=y; auto_null dummy-only documented; #219 open cell intact)"
	else
		bad "test-audio-sink-audit.sh failed"
	fi
else
	bad "test-audio-sink-audit.sh missing, not executable, or invalid syntax"
fi

section "Cold-boot (full power cycle) documented limit audit (#221)"
if [ -x "${SCRIPT_DIR}/test-cold-boot-audit.sh" ] && sh -n "${SCRIPT_DIR}/test-cold-boot-audit.sh"; then
	if "${SCRIPT_DIR}/test-cold-boot-audit.sh" >/dev/null 2>&1; then
		ok "test-cold-boot-audit.sh passed (Boot, storage ✅ + #221 Open cell intact; no CI flash/power-cycle)"
	else
		bad "test-cold-boot-audit.sh failed"
	fi
else
	bad "test-cold-boot-audit.sh missing, not executable, or invalid syntax"
fi

section "Unplugged battery/charging documented limit audit (#223)"
if [ -x "${SCRIPT_DIR}/test-unplugged-audit.sh" ] && sh -n "${SCRIPT_DIR}/test-unplugged-audit.sh"; then
	if "${SCRIPT_DIR}/test-unplugged-audit.sh" >/dev/null 2>&1; then
		ok "test-unplugged-audit.sh passed (Battery, charger ✅ + #223 Open cell intact; no CI unplug/flash)"
	else
		bad "test-unplugged-audit.sh failed"
	fi
else
	bad "test-unplugged-audit.sh missing, not executable, or invalid syntax"
fi

section "Bluetooth pairing and A2DP gap audit (#215)"
if [ -x "${SCRIPT_DIR}/test-bt-pairing-audit.sh" ] && sh -n "${SCRIPT_DIR}/test-bt-pairing-audit.sh"; then
	if "${SCRIPT_DIR}/test-bt-pairing-audit.sh" >/dev/null 2>&1; then
		ok "test-bt-pairing-audit.sh passed (no BD_ADDR/key leaks; no default BT service; #215 remainder kept open)"
	else
		bad "test-bt-pairing-audit.sh failed"
	fi
else
	bad "test-bt-pairing-audit.sh missing, not executable, or invalid syntax"
fi

section "WLAN BCM4389 firmware shipping limit audit (#213)"
if [ -x "${SCRIPT_DIR}/test-wlan-fw-audit.sh" ] && sh -n "${SCRIPT_DIR}/test-wlan-fw-audit.sh"; then
	if "${SCRIPT_DIR}/test-wlan-fw-audit.sh" >/dev/null 2>&1; then
		ok "test-wlan-fw-audit.sh passed (zero tracked BCM4389/HCD/NVRAM blobs; .gitignore and P3S_REQUIRE_WLAN_FW:-0 intact)"
	else
		bad "test-wlan-fw-audit.sh failed"
	fi
else
	bad "test-wlan-fw-audit.sh missing, not executable, or invalid syntax"
fi

section "Light sensor calibration limit audit (#211)"
if [ -x "${SCRIPT_DIR}/test-light-calib-audit.sh" ] && sh -n "${SCRIPT_DIR}/test-light-calib-audit.sh"; then
	if "${SCRIPT_DIR}/test-light-calib-audit.sh" >/dev/null 2>&1; then
		ok "test-light-calib-audit.sh passed (TSL2510 fixed-coefficient lux limit documented; no unbacked calibscale/DT/binding promotion)"
	else
		bad "test-light-calib-audit.sh failed"
	fi
else
	bad "test-light-calib-audit.sh missing, not executable, or invalid syntax"
fi

section "GPU row documented-limit audit (#234)"
if [ -x "${SCRIPT_DIR}/test-gpu-row-audit.sh" ] && sh -n "${SCRIPT_DIR}/test-gpu-row-audit.sh"; then
	if "${SCRIPT_DIR}/test-gpu-row-audit.sh" >/dev/null 2>&1; then
		ok "test-gpu-row-audit.sh passed (RESCUE_GPU_AUTO=0 and stage-0 opt-in preserved; p3s-gpu-init.service default-on documented)"
	else
		bad "test-gpu-row-audit.sh failed"
	fi
else
	bad "test-gpu-row-audit.sh missing, not executable, or invalid syntax"
fi

section "Backlight HBM documented-limit audit (#207)"
if [ -x "${SCRIPT_DIR}/test-backlight-hbm-audit.sh" ] && sh -n "${SCRIPT_DIR}/test-backlight-hbm-audit.sh"; then
	if "${SCRIPT_DIR}/test-backlight-hbm-audit.sh" >/dev/null 2>&1; then
		ok "test-backlight-hbm-audit.sh passed (DBV 8..2047 normal WRCTRLD/ELVSS limit documented; no unbacked HBM write/sysfs/DT promotion)"
	else
		bad "test-backlight-hbm-audit.sh failed"
	fi
else
	bad "test-backlight-hbm-audit.sh missing, not executable, or invalid syntax"
fi

section "Display DPU / s6e3had audit (#205)"
if [ -x "${SCRIPT_DIR}/test-display-audit.sh" ] && sh -n "${SCRIPT_DIR}/test-display-audit.sh"; then
	if "${SCRIPT_DIR}/test-display-audit.sh" >/dev/null 2>&1; then
		ok "test-display-audit.sh passed (simpledrm handoff + s6e3had_ddi limit documented; no unbacked DRM_EXYNOS or fabricated DPU/DSIM nodes)"
	else
		bad "test-display-audit.sh failed"
	fi
else
	bad "test-display-audit.sh missing, not executable, or invalid syntax"
fi

section "CPUFreq / CPU cooling audit (#203)"
if [ -x "${SCRIPT_DIR}/test-cpufreq-audit.sh" ] && sh -n "${SCRIPT_DIR}/test-cpufreq-audit.sh"; then
	if "${SCRIPT_DIR}/test-cpufreq-audit.sh" >/dev/null 2>&1; then
		ok "test-cpufreq-audit.sh passed (CPUFreq/OPP/ACPM DVFS IDs limit documented; no unbacked CONFIG_CPU_FREQ or fabricated OPPs)"
	else
		bad "test-cpufreq-audit.sh failed"
	fi
else
	bad "test-cpufreq-audit.sh missing, not executable, or invalid syntax"
fi

section "S6SY792 touchscreen on hsi2c@105d0000 (#12)"
for sym in CONFIG_INPUT_TOUCHSCREEN CONFIG_TOUCHSCREEN_S6SY761 CONFIG_INPUT_UINPUT CONFIG_I2C_CHARDEV CONFIG_MFD_SEC_I2C CONFIG_REGULATOR_S2DOS05; do
	require_cfg "${sym#CONFIG_}" y
done
for node in 'clock-controller@10400000' 'i2c@10560000' 'i2c@105d0000' \
	    'samsung,s2dos05' 'touchscreen@48' 'slsi,slsi_ts' 'samsung,s6sy792' \
	    'tsp_io' 'tsp_avdd'; do
	if grep -q "${node}" "${OUTDIR}/verify-dtb.dts"; then
		ok "DTB has ${node}"
	else
		bad "DTB missing ${node}"
	fi
done
for sym in s6sy761_probe s6sy761_sysfs_irq_count s6sy761_sysfs_event_count s6sy761_sysfs_selftest_show s6sy761_read_raw_stats s6sy761_sysfs_fw_version s6sy761_sysfs_irq_level exynos_irq_get_irqchip_state s2dos05_pmic_probe sec_pmic_i2c_probe; do
	if grep -q "${sym}" "${OUTDIR}/verify-vmlinux.syms"; then
		ok "vmlinux has ${sym}"
	else
		bad "vmlinux missing ${sym}"
	fi
done
if grep -q 'input_set_abs_params(sdata->input, ABS_X,' "${REPO_DIR}/drivers/input/touchscreen/s6sy761.c" \
   && grep -q 'input_set_abs_params(sdata->input, ABS_Y,' "${REPO_DIR}/drivers/input/touchscreen/s6sy761.c" \
   && grep -q 'touchscreen_parse_properties(sdata->input, false,' "${REPO_DIR}/drivers/input/touchscreen/s6sy761.c" \
   && grep -q 'atomic_inc(&sdata->irq_count)' "${REPO_DIR}/drivers/input/touchscreen/s6sy761.c" \
   && grep -q 'S6SY761_SENSE_ON' "${REPO_DIR}/drivers/input/touchscreen/s6sy761.c"; then
	ok "s6sy761 sets ABS_X/ABS_Y, parses non-MT properties, counts IRQs, and enables sensing at power-on"
else
	bad "s6sy761 missing ABS_X/ABS_Y axis setup, irq_count, or power-on sensing"
fi
TSIM=$(mktemp -d)
mkdir -p "${TSIM}/i2c/2-0048" "${TSIM}/reg/reg0" "${TSIM}/bin"
echo "0x3792" > "${TSIM}/i2c/2-0048/devid"
echo "10" > "${TSIM}/i2c/2-0048/irq_count"
echo "12" > "${TSIM}/i2c/2-0048/event_count"
echo "tsp_io" > "${TSIM}/reg/reg0/name"
echo "enabled" > "${TSIM}/reg/reg0/state"
echo "1800000" > "${TSIM}/reg/reg0/microvolts"
echo " 53:  10   0  0  0  0  0  0  0  gpa1 0 Level s6sy761_irq" > "${TSIM}/interrupts"
echo 'N: Name="s6sy761"' > "${TSIM}/input_devs"
cat <<'EOF' > "${TSIM}/bin/dmesg_ok"
#!/bin/sh
echo "[    1.5] s6sy761 2-0048: axes configured: X 0..4096, Y 0..4096 (MT X 0..4096, MT Y 0..4096)"
echo "[    1.5] s6sy761 2-0048: probed devid=0x3792 max=4096x4096 event_size=16 irq=53"
EOF
cat <<'EOF' > "${TSIM}/bin/dmesg_warn"
#!/bin/sh
echo "[    1.5] s6sy761 2-0048: the axis have not been set"
EOF
chmod 0755 "${TSIM}/bin/dmesg_ok" "${TSIM}/bin/dmesg_warn"
TOUCH_OK_OUT=$(P3S_TOUCH_DMESG_CMD="${TSIM}/bin/dmesg_ok" P3S_TOUCH_PROC_IRQS="${TSIM}/interrupts" \
   P3S_TOUCH_PROC_INPUT="${TSIM}/input_devs" P3S_TOUCH_I2C_DIR="${TSIM}/i2c" P3S_TOUCH_REG_DIR="${TSIM}/reg" \
   ${SH_BIN} "${RESCUE_DIR}/initramfs/usr/sbin/p3s-touch-probe" 2>&1)
TOUCH_OK_RC=$?
if [ "${TOUCH_OK_RC}" -eq 0 ] \
   && printf '%s\n' "${TOUCH_OK_OUT}" | grep -q 'sysfs.irq_count=10' \
   && ! P3S_TOUCH_DMESG_CMD="${TSIM}/bin/dmesg_warn" P3S_TOUCH_PROC_IRQS="${TSIM}/interrupts" \
        P3S_TOUCH_PROC_INPUT="${TSIM}/input_devs" P3S_TOUCH_I2C_DIR="${TSIM}/i2c" P3S_TOUCH_REG_DIR="${TSIM}/reg" \
        ${SH_BIN} "${RESCUE_DIR}/initramfs/usr/sbin/p3s-touch-probe" >/dev/null 2>&1; then
	ok "p3s-touch-probe verifies IRQ counters and rejects axis warning"
else
	bad "p3s-touch-probe host simulation failed"
fi
rm -rf "${TSIM}"
if "${SCRIPT_DIR}/test-touch-selftest.sh" >/dev/null 2>&1; then
	ok "test-touch-selftest.sh passed (positive + negative non-finger controls)"
else
	bad "test-touch-selftest.sh failed"
fi
if "${SCRIPT_DIR}/test-touch-accept.sh" >/dev/null 2>&1; then
	ok "test-touch-accept.sh passed (positive + negative uinput/libinput controls)"
else
	bad "test-touch-accept.sh failed"
fi
if grep -q '70-p3s-touch-power.rules' "${SCRIPT_DIR}/build-rootfs.sh" \
   && grep -q 'power/control' "${SCRIPT_DIR}/build-rootfs.sh"; then
	ok "build-rootfs.sh keeps s6sy761 power/control=on across DPMS"
else
	bad "build-rootfs.sh missing s6sy761 DPMS power/control=on udev rule"
fi
if python3 - "${REPO_DIR}/drivers/clk/samsung/clk-exynos2100.c" <<'PYEOF'
import re, sys
src = open(sys.argv[1]).read()
for sym in ("CLK_GOUT_PERIC0_USI01_PCLK", "CLK_GOUT_PERIC0_USI01_IPCLK"):
    m = re.search(rf"GATE\({sym}\b.*?\)\s*,", src, re.S)
    if not m or "CLK_IS_CRITICAL" not in m.group(0):
        sys.exit(1)
PYEOF
then
	ok "CMU_PERIC0 USI01 (hsi2c_2 Type-C) gates marked CLK_IS_CRITICAL"
else
	bad "CMU_PERIC0 USI01 gates missing CLK_IS_CRITICAL"
fi

section "Mali-G78 Panfrost GPU staged bring-up (#13)"
for sym in CONFIG_DRM_PANFROST CONFIG_DRM_SCHED CONFIG_IOMMU_SUPPORT \
	   CONFIG_IOMMU_IO_PGTABLE_LPAE CONFIG_PM_DEVFREQ \
	   CONFIG_DEVFREQ_GOV_SIMPLE_ONDEMAND; do
	require_cfg "${sym#CONFIG_}" y
done
for pat in 'clock-controller@18400000' 'power-domain@15862300' 'samsung,exynos2100-cmu-g3d' 'regulator-vdd-g3d' 'vdd_g3d' 'gpu@18500000' 'samsung,exynos2100-mali'; do
	if grep -q "${pat}" "${OUTDIR}/verify-dtb.dts"; then
		ok "DTB has ${pat}"
	else
		bad "DTB missing ${pat}"
	fi
done
if sed -n '/gpu@18500000/,/};/p' "${OUTDIR}/verify-dtb.dts" | grep -q 'dma-coherent' \
   && sed -n '/gpu@18500000/,/};/p' "${OUTDIR}/verify-dtb.dts" | grep -q 'mali-supply' \
   && sed -n '/gpu@18500000/,/};/p' "${OUTDIR}/verify-dtb.dts" | grep -q 'status = "okay"'; then
	ok "DTB enables gpu@18500000 with mali-supply and dma-coherent"
else
	bad "DTB gpu@18500000 missing mali-supply, dma-coherent, or status okay"
fi
for sym in panfrost_probe exynos2100_gpu_attr_group panfrost_device_init_resources panfrost_device_init_gpu panfrost_device_init_subsystems panfrost_gpu_init panfrost_mmu_init; do
	if grep -q "${sym}" "${OUTDIR}/verify-vmlinux.syms"; then
		ok "vmlinux has ${sym}"
	else
		bad "vmlinux missing ${sym}"
	fi
done
if grep -q '0x9002' "${REPO_DIR}/drivers/gpu/drm/panfrost/panfrost_gpu.c" \
   && grep -q 'COHERENCY_ACE_LITE' "${REPO_DIR}/drivers/gpu/drm/panfrost/panfrost_gpu.c" \
   && grep -q 'GPU_COHERENCY_ENABLE' "${REPO_DIR}/drivers/gpu/drm/panfrost/panfrost_gpu.c" \
   && grep -q 'pm_runtime_forbid' "${REPO_DIR}/drivers/gpu/drm/panfrost/panfrost_drv.c"; then
	ok "panfrost enables Mali-G78 (0x9002), ACE-Lite GPU_COHERENCY_ENABLE, and pm_runtime_forbid default"
else
	bad "panfrost missing Mali-G78 / ACE-Lite / GPU_COHERENCY_ENABLE / pm_runtime_forbid"
fi
if grep -q '^RESCUE_GPU_AUTO="0"$' "${RESCUE_DIR}/initramfs/etc/rescue.conf" \
   && grep -q -- '--status)' "${RESCUE_DIR}/initramfs/usr/sbin/p3s-gpu-init"; then
	ok "p3s-gpu-init keeps RESCUE_GPU_AUTO=\"0\" opt-in and supports --status"
else
	bad "p3s-gpu-init opt-in default or --status support missing"
fi
if "${SCRIPT_DIR}/test-gpu-init.sh" "${OUTDIR}" >/dev/null 2>&1; then
	ok "test-gpu-init.sh passed against built output (${OUTDIR})"
else
	bad "test-gpu-init.sh failed against built output (${OUTDIR})"
fi
if "${SCRIPT_DIR}/test-gpu-accept.sh" >/dev/null 2>&1; then
	ok "test-gpu-accept.sh passed (positive + negative host controls)"
else
	bad "test-gpu-accept.sh failed"
fi

MESA_DIR="${RESCUE_DIR}/mesa"
MESA_PATCH="${MESA_DIR}/mesa-25.0.7-panfrost-add-Mali-G78.patch"
MESA_BUILDER="${MESA_DIR}/build-mesa-g78-deb.sh"
ROOTFS_BUILDER="${SCRIPT_DIR}/build-rootfs.sh"
if grep -q 'MODEL(0x9202, 0, "G78"' "${MESA_PATCH}" 2>/dev/null; then
	ok "mesa Mali-G78 patch defines 0x9202 G78 TBOx model entry"
else
	bad "mesa Mali-G78 patch missing 0x9202 entry (${MESA_PATCH})"
fi
_neg_mesa_patch=$(mktemp)
grep -v '0x9202' "${MESA_PATCH}" > "${_neg_mesa_patch}"
if ! grep -q 'MODEL(0x9202, 0, "G78"' "${_neg_mesa_patch}"; then
	ok "mesa Mali-G78 patch negative control: omitted 0x9202 detected"
else
	bad "mesa Mali-G78 patch negative control failed"
fi
rm -f "${_neg_mesa_patch}"

if [ -x "${MESA_BUILDER}" ] && bash -n "${MESA_BUILDER}"; then
	ok "build-mesa-g78-deb.sh executable and valid bash syntax"
else
	bad "build-mesa-g78-deb.sh missing, not executable, or invalid syntax"
fi
if bash -n "${ROOTFS_BUILDER}" \
   && bash -n "${SCRIPT_DIR}/verify-rootfs.sh" \
   && [ -x "${SCRIPT_DIR}/p3s-phosh-session" ] \
   && sh -n "${SCRIPT_DIR}/p3s-phosh-session" \
   && grep -q 'p3s-mesa-g78' "${ROOTFS_BUILDER}" \
   && grep -q 'FORCE_PIXMAN="${P3S_FORCE_PIXMAN:-0}"' "${ROOTFS_BUILDER}" \
   && grep -q 'if \[ "${FORCE_PIXMAN}" = "1" \]' "${ROOTFS_BUILDER}" \
   && grep -q 'rm -f "${MNT}/etc/p3s-gpu-force-pixman"' "${ROOTFS_BUILDER}" \
   && grep -q '\[ ! -e "${MNT}/etc/p3s-gpu-force-pixman" \]' "${SCRIPT_DIR}/verify-rootfs.sh" \
   && grep -q '/opt/mesa-g78/lib/aarch64-linux-gnu' "${SCRIPT_DIR}/p3s-phosh-session" \
   && grep -q 'WLR_RENDERER=gles2' "${SCRIPT_DIR}/p3s-phosh-session" \
   && grep -q '/run/p3s-gpu-force-pixman' "${SCRIPT_DIR}/p3s-phosh-session" \
   && grep -q '/etc/p3s-use-omnipha' "${SCRIPT_DIR}/p3s-phosh-session" \
   && grep -q 'P3S_OMNIPHA_TREE' "${ROOTFS_BUILDER}" \
   && grep -q 'glmark2-es2-wayland' "${ROOTFS_BUILDER}" \
   && grep -q 'p3s-gpu.sh' "${ROOTFS_BUILDER}"; then
	ok "build-rootfs.sh + verify-rootfs.sh default to Panfrost gles2 (P3S_FORCE_PIXMAN=1 opt-out only) with /run auto-fallback intact"
else
	bad "build-rootfs.sh, verify-rootfs.sh, or p3s-phosh-session missing Panfrost-default / P3S_FORCE_PIXMAN gate / fallback wiring"
fi
if grep -q 'p3s-pcie-wlan.service' "${ROOTFS_BUILDER}" \
   && grep -q 'ExecStart=/usr/sbin/p3s-pcie-init --target 7' "${ROOTFS_BUILDER}" \
   && grep -q 'Before=NetworkManager.service' "${ROOTFS_BUILDER}" \
   && grep -q 'p3s-pcie.sh' "${ROOTFS_BUILDER}" \
   && grep -q 'dconf-cli' "${ROOTFS_BUILDER}" \
   && grep -q 'brcmfmac4389-pcie.bin' "${ROOTFS_BUILDER}" \
   && grep -q '\.p3s-wlan-placeholder' "${ROOTFS_BUILDER}" \
   && ! grep -qE 'psk=[A-Za-z0-9]{4,}|mindstorms' "${ROOTFS_BUILDER}"; then
	ok "build-rootfs.sh provisions p3s-pcie-wlan.service, BCM4389 FW staging, NM placeholder, dconf-cli, and zero PSKs (#52)"
else
	bad "build-rootfs.sh missing p3s-pcie-wlan.service, BCM4389 FW staging, NM placeholder, dconf-cli, or contains PSK"
fi
_neg_pix_rootfs=$(mktemp)
grep -v 'P3S_FORCE_PIXMAN' "${ROOTFS_BUILDER}" > "${_neg_pix_rootfs}"
if ! grep -q 'P3S_FORCE_PIXMAN' "${_neg_pix_rootfs}"; then
	ok "build-rootfs.sh P3S_FORCE_PIXMAN gate negative control: removed env gate detected"
else
	bad "build-rootfs.sh P3S_FORCE_PIXMAN gate negative control failed"
fi
rm -f "${_neg_pix_rootfs}"
if [ -x "${SCRIPT_DIR}/test-phosh-check.sh" ] && sh -n "${SCRIPT_DIR}/test-phosh-check.sh"; then
	if "${SCRIPT_DIR}/test-phosh-check.sh" >/dev/null 2>&1; then
		ok "test-phosh-check.sh passed (/proc/*/exe keel/deck/rudder probe + static-unit supplementary + negative controls, #160)"
	else
		bad "test-phosh-check.sh failed (#160)"
	fi
else
	bad "test-phosh-check.sh missing, not executable, or invalid POSIX shell syntax"
fi
if [ -x "${SCRIPT_DIR}/test-dropbear-emergency.sh" ] && sh -n "${SCRIPT_DIR}/test-dropbear-emergency.sh"; then
	if "${SCRIPT_DIR}/test-dropbear-emergency.sh" >/dev/null 2>&1; then
		ok "test-dropbear-emergency.sh passed (/etc/dropbear 0700, ExecStartPre, dropbearkey -y, staged negative controls, #162)"
	else
		bad "test-dropbear-emergency.sh failed (#162)"
	fi
else
	bad "test-dropbear-emergency.sh missing, not executable, or invalid POSIX shell syntax"
fi
if [ -x "${SCRIPT_DIR}/test-rootfs-drift.sh" ] && sh -n "${SCRIPT_DIR}/test-rootfs-drift.sh"; then
	if "${SCRIPT_DIR}/test-rootfs-drift.sh" >/dev/null 2>&1; then
		ok "test-rootfs-drift.sh passed (heredoc drift guard, positive + negative controls, skip when no live target, #163)"
	else
		bad "test-rootfs-drift.sh failed (#163)"
	fi
else
	bad "test-rootfs-drift.sh missing, not executable, or invalid POSIX shell syntax"
fi
_ph_sim=$(mktemp -d)
mkdir -p "${_ph_sim}/dri" "${_ph_sim}/bin" "${_ph_sim}/run"
: > "${_ph_sim}/dri/card0"
: > "${_ph_sim}/dri/renderD128"
cat <<'EOF' > "${_ph_sim}/bin/mock-phosh-session"
#!/bin/sh
printf 'WLR_RENDERER=%s\nWLR_RENDER_DRM_DEVICE=%s\nLIBGL_ALWAYS_SOFTWARE=%s\nGSK_RENDERER=%s\n' \
    "${WLR_RENDERER:-}" "${WLR_RENDER_DRM_DEVICE:-}" "${LIBGL_ALWAYS_SOFTWARE:-}" "${GSK_RENDERER:-}" > "${P3S_TEST_ENV_OUT}"
EOF
chmod 0755 "${_ph_sim}/bin/mock-phosh-session"
cat <<'EOF' > "${_ph_sim}/bin/timeout"
#!/bin/sh
echo "Mali-G78 (Panfrost)"
EOF
chmod 0755 "${_ph_sim}/bin/timeout"
if PATH="${_ph_sim}/bin:${PATH}" \
   P3S_DRM_DIR="${_ph_sim}/dri" \
   P3S_PHOSH_SESSION_CMD="${_ph_sim}/bin/mock-phosh-session" \
   P3S_OMNIPHA_FLAG="${_ph_sim}/no-such-flag" \
   P3S_LOGGER_CMD=true P3S_SYSTEMCTL_CMD=true P3S_DBUS_UPDATE_CMD=true P3S_DMESG_CMD=true \
   P3S_FORCE_FLAG="${_ph_sim}/run/p3s-gpu-force-pixman" \
   P3S_PERSIST_FORCE_FLAG="${_ph_sim}/no-persist-flag" \
   P3S_CARD_WAIT_SECS=1 P3S_TEST_ENV_OUT="${_ph_sim}/gles2.out" \
   LIBGL_ALWAYS_SOFTWARE=1 GSK_RENDERER=cairo \
   sh "${SCRIPT_DIR}/p3s-phosh-session" >/dev/null 2>&1 \
   && grep -q '^WLR_RENDERER=gles2$' "${_ph_sim}/gles2.out" \
   && grep -q "^WLR_RENDER_DRM_DEVICE=${_ph_sim}/dri/renderD128$" "${_ph_sim}/gles2.out" \
   && grep -q '^LIBGL_ALWAYS_SOFTWARE=$' "${_ph_sim}/gles2.out" \
   && grep -q '^GSK_RENDERER=$' "${_ph_sim}/gles2.out"; then
	ok "p3s-phosh-session selects Panfrost gles2 on renderD128 when persistent Pixman flag is absent"
else
	bad "p3s-phosh-session Panfrost gles2 simulation failed"
fi
: > "${_ph_sim}/run/p3s-gpu-force-pixman"
if PATH="${_ph_sim}/bin:${PATH}" \
   P3S_DRM_DIR="${_ph_sim}/dri" \
   P3S_PHOSH_SESSION_CMD="${_ph_sim}/bin/mock-phosh-session" \
   P3S_OMNIPHA_FLAG="${_ph_sim}/no-such-flag" \
   P3S_LOGGER_CMD=true P3S_SYSTEMCTL_CMD=true P3S_DBUS_UPDATE_CMD=true P3S_DMESG_CMD=true \
   P3S_FORCE_FLAG="${_ph_sim}/run/p3s-gpu-force-pixman" \
   P3S_PERSIST_FORCE_FLAG="${_ph_sim}/no-persist-flag" \
   P3S_CARD_WAIT_SECS=1 P3S_TEST_ENV_OUT="${_ph_sim}/fallback.out" \
   sh "${SCRIPT_DIR}/p3s-phosh-session" >/dev/null 2>&1 \
   && grep -q '^WLR_RENDERER=pixman$' "${_ph_sim}/fallback.out" \
   && grep -q '^LIBGL_ALWAYS_SOFTWARE=1$' "${_ph_sim}/fallback.out"; then
	ok "p3s-phosh-session preserves /run/p3s-gpu-force-pixman safety fallback when renderD128 is present"
else
	bad "p3s-phosh-session /run/p3s-gpu-force-pixman safety fallback simulation failed"
fi
rm -rf "${_ph_sim}"

section "Omnipha /usr deb deployment, minimal GTK4 apps, and fresh rootfs defaults (#70)"
for helper in p3s-apps-setup.sh deploy-omnipha-debs.sh test-apps-setup.sh test-deploy-omnipha-debs.sh; do
	if [ -x "${SCRIPT_DIR}/${helper}" ] && bash -n "${SCRIPT_DIR}/${helper}"; then
		ok "${helper} executable and valid bash syntax"
	else
		bad "${helper} missing, not executable, or invalid syntax"
	fi
done
if grep -q 'P3S_DEFAULT_OMNIPHA' "${ROOTFS_BUILDER}" \
   && grep -q 'P3S_OMNIPHA_DEBS_DIR' "${ROOTFS_BUILDER}" \
   && grep -q 'gnome-console' "${ROOTFS_BUILDER}" \
   && grep -q 'epiphany-browser' "${ROOTFS_BUILDER}" \
   && grep -q 'phosh-mobile-settings' "${ROOTFS_BUILDER}" \
   && grep -q 'gnome-control-center' "${ROOTFS_BUILDER}" \
   && grep -q '/usr/bin/deck-session' "${SCRIPT_DIR}/p3s-phosh-session"; then
	ok "build-rootfs.sh defaults to Omnipha /usr debs + minimal GTK4 apps without /etc/p3s-use-omnipha"
else
	bad "build-rootfs.sh or p3s-phosh-session missing default Omnipha /usr deb or minimal app wiring"
fi
if "${SCRIPT_DIR}/test-apps-setup.sh" >/dev/null 2>&1 \
   && "${SCRIPT_DIR}/test-deploy-omnipha-debs.sh" >/dev/null 2>&1; then
	ok "test-apps-setup.sh and test-deploy-omnipha-debs.sh host regression tests pass"
else
	bad "test-apps-setup.sh or test-deploy-omnipha-debs.sh failed"
fi
AUTH_SIM=$(mktemp -d)
mkdir -p "${AUTH_SIM}/op/.ssh" "${AUTH_SIM}/bin"
printf 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAITestOperatorKey test@host\n' > "${AUTH_SIM}/op/.ssh/authorized_keys"
cat <<'EOF' > "${AUTH_SIM}/bin/id"
#!/bin/sh
echo 1000
EOF
cat <<'EOF' > "${AUTH_SIM}/bin/stat"
#!/bin/sh
echo 1000
EOF
chmod +x "${AUTH_SIM}/bin/id" "${AUTH_SIM}/bin/stat"
if PATH="${AUTH_SIM}/bin:${PATH}" HOME="${AUTH_SIM}/op" SUDO_USER="" P3S_AUTHORIZED_KEYS="" \
   sh -c '. "'"${SCRIPT_DIR}"'/p3s-resolve-authkeys.sh"; p3s_resolve_authkeys && [ "${AUTHKEYS}" = "'"${AUTH_SIM}"'/op/.ssh/authorized_keys" ]' >/dev/null 2>&1; then
	ok "p3s-resolve-authkeys selects unprivileged operator key when non-root"
else
	bad "p3s-resolve-authkeys failed valid unprivileged operator lookup"
fi
if ! PATH="${AUTH_SIM}/bin:${PATH}" HOME="${AUTH_SIM}/op" SUDO_USER="gregor" P3S_AUTHORIZED_KEYS="" \
   sh -c '. "'"${SCRIPT_DIR}"'/p3s-resolve-authkeys.sh"; p3s_resolve_authkeys' >/dev/null 2>&1; then
	ok "p3s-resolve-authkeys rejects SUDO_USER without explicit P3S_AUTHORIZED_KEYS"
else
	bad "p3s-resolve-authkeys failed to reject SUDO_USER"
fi
cat <<'EOF' > "${AUTH_SIM}/bin/stat"
#!/bin/sh
echo 0
EOF
if ! PATH="${AUTH_SIM}/bin:${PATH}" HOME="${AUTH_SIM}/op" SUDO_USER="" P3S_AUTHORIZED_KEYS="" \
   sh -c '. "'"${SCRIPT_DIR}"'/p3s-resolve-authkeys.sh"; p3s_resolve_authkeys' >/dev/null 2>&1; then
	ok "p3s-resolve-authkeys rejects root-owned key without explicit P3S_AUTHORIZED_KEYS"
else
	bad "p3s-resolve-authkeys failed to reject root-owned key"
fi
if PATH="${AUTH_SIM}/bin:${PATH}" HOME="/root" SUDO_USER="gregor" P3S_AUTHORIZED_KEYS="${AUTH_SIM}/op/.ssh/authorized_keys" \
   sh -c '. "'"${SCRIPT_DIR}"'/p3s-resolve-authkeys.sh"; p3s_resolve_authkeys && [ "${AUTHKEYS}" = "'"${AUTH_SIM}"'/op/.ssh/authorized_keys" ]' >/dev/null 2>&1; then
	ok "p3s-resolve-authkeys accepts explicit P3S_AUTHORIZED_KEYS"
else
	bad "p3s-resolve-authkeys rejected explicit P3S_AUTHORIZED_KEYS"
fi
rm -rf "${AUTH_SIM}"

section "measure-clk-pd.sh --report/--compare and v54 reference (#54)"
MEASURE_CLK="${SCRIPT_DIR}/measure-clk-pd.sh"
CLK_REF="${SCRIPT_DIR}/reference/measure-clk-pd-v54.txt"
if [ -x "${MEASURE_CLK}" ] && bash -n "${MEASURE_CLK}" \
   && "${MEASURE_CLK}" --help | grep -q -- '--report' \
   && "${MEASURE_CLK}" --help | grep -q -- '--compare'; then
	ok "measure-clk-pd.sh is executable, valid bash, and documents --report/--compare"
else
	bad "measure-clk-pd.sh syntax or --report/--compare help check failed"
fi
if [ -s "${CLK_REF}" ] \
   && grep -q '^boot_id: 3a0583a0-a19d-4c1c-8a4d-1c68f45cbed6$' "${CLK_REF}" \
   && ! grep -qiE '(wpa_passphrase|psk=|passphrase=|BEGIN .*PRIVATE KEY)' "${CLK_REF}"; then
	ok "v54 reference report exists, matches boot_id 3a0583a0, and contains no WLAN-PSK/keys"
else
	bad "v54 reference report missing, mismatched, or failed secret scan"
fi
if grep -q 'printf .kernel: ' "${MEASURE_CLK}" \
   && grep -q 'printf .timestamp_utc: ' "${MEASURE_CLK}" \
   && grep -q 'printf .hostname: ' "${MEASURE_CLK}" \
   && grep -q 'printf .boot_id: ' "${MEASURE_CLK}" \
   && grep -q 'printf .proc_cmdline: ' "${MEASURE_CLK}" \
   && grep -q 'printf .dt_bootargs: ' "${MEASURE_CLK}"; then
	ok "measure-clk-pd.sh remote collector emits all required header fields"
else
	bad "measure-clk-pd.sh missing one or more required header fields"
fi
CLK_SIM=$(mktemp -d)
mkdir -p "${CLK_SIM}/bin"
CLK_REF_SHA=$(sha256sum "${CLK_REF}" | cut -d' ' -f1)
cat <<EOF > "${CLK_SIM}/bin/ssh"
#!/bin/sh
cat "${CLK_REF}"
EOF
chmod 0755 "${CLK_SIM}/bin/ssh"
CLK_POS_OUT=$(PATH="${CLK_SIM}/bin:${PATH}" "${MEASURE_CLK}" --report "${CLK_SIM}/cold-report.txt" --compare "${CLK_REF}" 2>&1)
CLK_POS_RC=$?
if [ "${CLK_POS_RC}" -eq 0 ] \
   && printf '%s\n' "${CLK_POS_OUT}" | grep -q '^RESULT: PASS ' \
   && [ -s "${CLK_SIM}/cold-report.txt" ] \
   && [ "$(stat -c %a "${CLK_SIM}/cold-report.txt")" = "600" ] \
   && [ "$(sha256sum "${CLK_REF}" | cut -d' ' -f1)" = "${CLK_REF_SHA}" ]; then
	ok "measure-clk-pd.sh --report creates chmod 600 file and --compare passes read-only against v54 reference"
else
	bad "measure-clk-pd.sh --report/--compare positive simulation failed (rc=${CLK_POS_RC})"
fi
if python3 - "${CLK_REF}" "${CLK_SIM}" <<'PYEOF'
import os, sys
ref = open(sys.argv[1]).read()
d = sys.argv[2]

cases = {
    "neg_cmdline.txt": ref.replace("proc_cmdline: ", "proc_cmdline: clk_ignore_unused "),
    "neg_bootargs.txt": ref.replace("dt_bootargs: ", "dt_bootargs: pd_ignore_unused "),
    "neg_orphan.txt": ref.replace(
        "### debugfs /sys/kernel/debug/clk/clk_orphan_summary\n"
        "                                 enable  prepare  protect                                duty  hardware                            connection\n"
        "   clock                          count    count    count        rate   accuracy phase  cycle    enable   consumer                         id\n"
        "---------------------------------------------------------------------------------------------------------------------------------------------\n",
        "### debugfs /sys/kernel/debug/clk/clk_orphan_summary\n"
        "                                 enable  prepare  protect                                duty  hardware                            connection\n"
        "   clock                          count    count    count        rate   accuracy phase  cycle    enable   consumer                         id\n"
        "---------------------------------------------------------------------------------------------------------------------------------------------\n"
        " orphan_test_clk                     0        0        0    26000000          0     0  50000      N   deviceless                      no_connection_id\n",
    ),
    "neg_cmu.txt": ref.replace("10700000.clock-controller: drv=exynos2100-cmu", "10700000.clock-controller: drv=<unbound>"),
    "neg_pd.txt": ref.replace("power-domain@15862300           on", "power-domain@15862300           off-0"),
    "neg_pinctrl.txt": ref.replace("10730000.pinctrl: drv=samsung-pinctrl rpm_status=unsupported rpm_ctrl=auto rpm_usage=n/a dt_clks=yes",
                                   "10730000.pinctrl: drv=samsung-pinctrl rpm_status=unsupported rpm_ctrl=auto rpm_usage=n/a dt_clks=no"),
    "neg_gate.txt": ref.replace("gout_peric1_cmu_pclk 1       1        0        66666667    0          0     50000      Y",
                                "gout_peric1_cmu_pclk 1       1        0        66666667    0          0     50000      N"),
    "pos_bt_gpu_extra.txt": ref.replace(
        "gout_peric1_cmu_pclk 1       1        0        66666667    0          0     50000      Y",
        "gout_peric1_cmu_pclk 1       1        0        66666667    0          0     50000      Y\n"
        "         gout_cmu_peric1_ip0 1       1        0        200000000   0          0     50000      Y\n"
        "         gout_g3d_gpu_clk 1       1        0        130000000   0          0     50000      Y\n"
        "         gout_g3d_gpu_clk_coregroup 1       1        0        130000000   0          0     50000      Y\n"
        "         gout_g3d_gpu_clk_stacks 1       1        0        130000000   0          0     50000      Y\n"
        "         gout_peric1_rstnsync_uart_bt 1       1        0        200000000   0          0     50000      Y\n"
        "         gout_peric1_uart_bt_ipclk 1       1        0        200000000   0          0     50000      Y\n"
        "         gout_peric1_uart_bt_pclk 1       1        0        66666667    0          0     50000      Y",
    ),
    "neg_extra_gate.txt": ref.replace(
        "gout_peric1_cmu_pclk 1       1        0        66666667    0          0     50000      Y",
        "gout_peric1_cmu_pclk 1       1        0        66666667    0          0     50000      Y\n         gout_peric1_bogus_gate 1       1        0        66666667    0          0     50000      Y",
    ),
}
for name, content in cases.items():
    assert content != ref, f"mutation had no effect for {name}"
    open(os.path.join(d, name), "w").write(content)
PYEOF
then
	_clk_neg_ok=1
	for _neg_spec in \
		"neg_cmdline.txt:FAIL: proc_cmdline_no_ignore_unused" \
		"neg_bootargs.txt:FAIL: dt_bootargs_no_ignore_unused" \
		"neg_orphan.txt:FAIL: clk_orphan_summary_empty" \
		"neg_cmu.txt:FAIL: cmus_bound" \
		"neg_pd.txt:FAIL: pm_domains_on" \
		"neg_pinctrl.txt:FAIL: pinctrl_clks" \
		"neg_gate.txt:FAIL: cmu_hw_y_gates_peric1" \
		"neg_extra_gate.txt:FAIL: cmu_hw_y_gates_peric1"; do
		_neg_file="${CLK_SIM}/${_neg_spec%%:*}"
		_neg_pat="${_neg_spec#*:}"
		_neg_out=$("${MEASURE_CLK}" --input "${_neg_file}" --compare "${CLK_REF}" 2>&1)
		_neg_rc=$?
		if [ "${_neg_rc}" -ne 1 ] || ! printf '%s\n' "${_neg_out}" | grep -q "${_neg_pat}" \
		   || ! printf '%s\n' "${_neg_out}" | grep -q '^RESULT: FAIL '; then
			_clk_neg_ok=0
			bad "measure-clk-pd.sh negative control failed for ${_neg_spec} (rc=${_neg_rc})"
		fi
	done
	_pos_out=$("${MEASURE_CLK}" --input "${CLK_SIM}/pos_bt_gpu_extra.txt" --compare "${CLK_REF}" 2>&1)
	_pos_rc=$?
	if [ "${_pos_rc}" -ne 0 ] || ! printf '%s\n' "${_pos_out}" | grep -q '^RESULT: PASS '; then
		_clk_neg_ok=0
		bad "measure-clk-pd.sh positive allowlist control failed (rc=${_pos_rc})"
	fi
	if [ "${_clk_neg_ok}" -eq 1 ]; then
		ok "measure-clk-pd.sh --compare negative controls reject cmdline/bootargs/orphan/CMU/PD/pinctrl/gate regressions (rc=1)"
	fi
else
	bad "failed to generate measure-clk-pd.sh negative control fixtures"
fi
rm -rf "${CLK_SIM}"

section "#47 soak acceptance & brcmfmac P2P skip-p2pdev patch (v55)"
ACCEPT_DOC="${REPO_DIR}/docs/p3s-acceptance-matrix.md"
P2P_DOC="${REPO_DIR}/docs/p3s-brcmfmac-p2p-analysis.md"
P2P_PATCH="${REPO_DIR}/docs/brcmfmac-bcm4389-skip-p2pdev.patch"
BRCM_FEAT_C="${REPO_DIR}/drivers/net/wireless/broadcom/brcm80211/brcmfmac/feature.c"
BRCM_P2P_C="${REPO_DIR}/drivers/net/wireless/broadcom/brcm80211/brcmfmac/p2p.c"
if [ -s "${ACCEPT_DOC}" ] \
   && grep -q '3a0583a0-a19d-4c1c-8a4d-1c68f45cbed6' "${ACCEPT_DOC}" \
   && grep -q 'stalls=0' "${ACCEPT_DOC}" \
   && grep -q 'pstore.*leer' "${ACCEPT_DOC}" \
   && grep -q 'v55-brcmfmac-skip-p2pdev' "${ACCEPT_DOC}" \
   && ! grep -qiE '(wpa_passphrase|psk=|passphrase=|BEGIN .*PRIVATE KEY)' "${ACCEPT_DOC}"; then
	ok "p3s-acceptance-matrix.md records #47 v54 soak (3a0583a0) and v55-brcmfmac-skip-p2pdev without secrets"
else
	bad "p3s-acceptance-matrix.md missing #47 v54 soak / v55 record or failed secret scan"
fi
if [ -s "${P2P_DOC}" ] && [ -s "${P2P_PATCH}" ] \
   && grep -q 'brcmf_p2p_create_p2pdev' "${P2P_DOC}" \
   && grep -q 'brcmf_cfg80211_add_iface' "${P2P_DOC}" \
   && git -C "${REPO_DIR}" apply --reverse --check "${P2P_PATCH}" >/dev/null 2>&1; then
	ok "brcmfmac P2P analysis doc exists and skip-p2pdev patch is cleanly applied (reverse check ok)"
else
	bad "brcmfmac P2P analysis doc missing or skip-p2pdev patch not cleanly applied"
fi
if python3 - "${BRCM_FEAT_C}" "${BRCM_P2P_C}" <<'PYEOF'
import re, sys
feat = open(sys.argv[1]).read()
p2p = open(sys.argv[2]).read()
m_feat = re.search(
    r"if\s*\(drvr->bus_if->chip\s*!=\s*BRCM_CC_4389_CHIP_ID\).*?else\s+ifp->drvr->feat_flags\s*&=\s*~BIT\(BRCMF_FEAT_P2P\);",
    feat,
    re.S,
)
if not m_feat:
    sys.exit(1)
for pat in (
    r'ret\s*=\s*brcmf_fil_iovar_int_set\(ifp,\s*"apsta",\s*1\)',
    r'err\s*=\s*brcmf_p2p_set_firmware\(pri_ifp,\s*p2p->dev_addr\)',
    r'brcmf_fil_iovar_int_set\(pri_ifp,\s*"p2p_disc",\s*0\)',
    r'if\s*\(!brcmf_feat_is_enabled\(ifp,\s*BRCMF_FEAT_P2P\)\)\s*return\s+ERR_PTR\(-EOPNOTSUPP\)',
    r'if\s*\(p2pdev_forced\s*&&\s*brcmf_feat_is_enabled\(pri_ifp,\s*BRCMF_FEAT_P2P\)\)',
):
    if not re.search(pat, p2p):
        sys.exit(1)
PYEOF
then
	ok "brcmfmac feature.c clears BRCMF_FEAT_P2P on BCM4389 and p2p.c checks apsta/p2p_set_firmware/BRCMF_FEAT_P2P"
else
	bad "brcmfmac feature.c or p2p.c missing BCM4389 BRCMF_FEAT_P2P / error handling guards"
fi
if grep -q "brcmf_feat_attach" "${OUTDIR}/verify-brcmfmac.syms" \
   && grep -q "brcmf_p2p_add_vif" "${OUTDIR}/verify-brcmfmac.syms" \
   && grep -q "brcmf_p2p_create_p2pdev" "${OUTDIR}/verify-brcmfmac.syms" \
   && grep -q "brcmf_p2p_attach" "${OUTDIR}/verify-brcmfmac.syms"; then
	ok "brcmfmac.ko contains brcmf_feat_attach and guarded P2P symbols"
else
	bad "brcmfmac.ko missing expected feat/p2p symbols"
fi

section "MAX77705 fuel gauge & charger (#59)"
for sym in CONFIG_BATTERY_MAX17042 CONFIG_CHARGER_MAX77705 CONFIG_SENSORS_MAX77705 CONFIG_MFD_SIMPLE_MFD_I2C; do
	require_cfg "${sym#CONFIG_}" y
done
if grep -q 'compatible = "maxim,max77705-battery"' "${OUTDIR}/verify-dtb.dts" \
   && grep -q 'shunt-resistor-micro-ohms = <0x1388>' "${OUTDIR}/verify-dtb.dts"; then
	ok "DTB wires maxim,max77705-battery (0x36) with 5 mOhm shunt resistor"
else
	bad "DTB missing maxim,max77705-battery or shunt-resistor-micro-ohms"
fi
if grep -q "max17042_platform_probe" "${OUTDIR}/verify-vmlinux.syms" \
   && grep -q "max77705_hwmon_probe" "${OUTDIR}/verify-vmlinux.syms"; then
	ok "vmlinux includes max17042_platform_probe and max77705_hwmon_probe"
else
	bad "vmlinux missing max17042_platform_probe or max77705_hwmon_probe"
fi

section "BCM4389 Bluetooth (uart@10840000 + pinctrl_cmgp) (#61)"
for sym in CONFIG_SERIAL_SAMSUNG CONFIG_SERIAL_DEV_BUS CONFIG_RFKILL CONFIG_BT CONFIG_BT_HCIUART CONFIG_BT_HCIUART_BCM; do
	require_cfg "${sym#CONFIG_}" y
done
if grep -q 'pinctrl@14e30000' "${OUTDIR}/verify-dtb.dts" \
   && grep -q 'syscon@10721000' "${OUTDIR}/verify-dtb.dts" \
   && grep -q 'usi@108400c0' "${OUTDIR}/verify-dtb.dts" \
   && grep -q 'serial@10840000' "${OUTDIR}/verify-dtb.dts" \
   && grep -q 'compatible = "brcm,bcm4349-bt"' "${OUTDIR}/verify-dtb.dts" \
   && grep -q 'uart-has-rtscts' "${OUTDIR}/verify-dtb.dts"; then
	ok "DTB wires pinctrl_cmgp (14e30000), sysreg_peric1, usi_uart_bt, serial_1, and brcm,bcm4349-bt"
else
	bad "DTB missing Bluetooth pinctrl_cmgp, USI/UART1, or brcm,bcm4349-bt nodes"
fi
if python3 - "${REPO_DIR}/drivers/clk/samsung/clk-exynos2100.c" <<'PYEOF'
import re, sys
src = open(sys.argv[1]).read()
for sym in ("CLK_GOUT_CMU_PERIC1_IP0", "CLK_GOUT_CMU_PERIC1_IP1",
            "CLK_GOUT_PERIC1_RSTNSYNC_UART_BT",
            "CLK_GOUT_PERIC1_UART_BT_IPCLK", "CLK_GOUT_PERIC1_UART_BT_PCLK"):
    m = re.search(rf"GATE\({sym}\b.*?\)\s*,", src, re.S)
    if not m or "CLK_IS_CRITICAL" in m.group(0):
        sys.exit(1)
PYEOF
then
	ok "CMU_PERIC1 UART_BT clocks use dynamic consumer gating (no CLK_IS_CRITICAL)"
else
	bad "CMU_PERIC1 UART_BT clocks missing or marked CLK_IS_CRITICAL"
fi
if grep -q "s3c24xx_serial_probe" "${OUTDIR}/verify-vmlinux.syms" \
   && grep -q "exynos_usi_probe" "${OUTDIR}/verify-vmlinux.syms" \
   && grep -q "bcm_serdev_probe" "${OUTDIR}/verify-vmlinux.syms" \
   && grep -q "btbcm_initialize" "${OUTDIR}/verify-vmlinux.syms"; then
	ok "vmlinux includes samsung-uart, exynos-usi, bcm_serdev_probe, and btbcm_initialize"
else
	bad "vmlinux missing UART/USI/BCM Bluetooth driver symbols"
fi

section "DSIM0 DCS 0x51 backlight (#58)"
for sym in CONFIG_BACKLIGHT_CLASS_DEVICE CONFIG_BACKLIGHT_EXYNOS_DSIM; do
	require_cfg "${sym#CONFIG_}" y
done
if grep -q 'backlight@19ec0000' "${OUTDIR}/verify-dtb.dts" \
   && grep -q 'compatible = "samsung,exynos2100-dsim-backlight"' "${OUTDIR}/verify-dtb.dts" \
   && grep -q 'min-brightness = <0x0*8>' "${OUTDIR}/verify-dtb.dts" \
   && grep -q 'max-brightness = <0x0*7ff>' "${OUTDIR}/verify-dtb.dts" \
   && grep -q 'default-brightness-level = <0x0*3ff>' "${OUTDIR}/verify-dtb.dts"; then
	ok "DTB instantiates dsim0_backlight@19ec0000 (11-bit DBV 8..2047, default 1023)"
else
	bad "DTB missing dsim0_backlight@19ec0000 or invalid DBV properties"
fi
if grep -q "exynos_dsim_bl_probe" "${OUTDIR}/verify-vmlinux.syms" \
   && grep -q "exynos_dsim_bl_update_status" "${OUTDIR}/verify-vmlinux.syms"; then
	ok "vmlinux includes exynos_dsim_bl_probe and exynos_dsim_bl_update_status"
else
	bad "vmlinux missing exynos_dsim_bl driver symbols"
fi
if [ -x "${SCRIPT_DIR}/test-exynos-dsim-bl.sh" ] \
   && "${SCRIPT_DIR}/test-exynos-dsim-bl.sh" >/dev/null 2>&1; then
	ok "test-exynos-dsim-bl.sh passed (26/26 incl. #151 DSIM0 FIFO drain & DECON0 mask controls)"
else
	bad "test-exynos-dsim-bl.sh failed"
fi

# Baseline after v73 gpb1 PASS (#65 Schritt 4): dual cs35l40@40/@41 on hsi2c_19 with vdd_ldo2 (0x03) + vbat
section "PERIC2 HSI2C19 + SND + USB Audio + vdd_ldo2 + cs35l40@40/@41 (#60/#65 v74)"
for sym in CONFIG_SOUND CONFIG_SND CONFIG_SND_SOC CONFIG_SND_SOC_CS35L41_I2C CONFIG_SND_USB CONFIG_SND_USB_AUDIO CONFIG_SND_HWDEP CONFIG_SND_RAWMIDI; do
	require_cfg "${sym#CONFIG_}" y
done
if grep -q 'pinctrl6 = "/soc@0/pinctrl@11d30000"' "${OUTDIR}/verify-dtb.dts" \
   && grep -q 'clock-controller@11d00000' "${OUTDIR}/verify-dtb.dts" \
   && grep -q 'syscon@11d21000' "${OUTDIR}/verify-dtb.dts" \
   && grep -q 'pinctrl@11d30000' "${OUTDIR}/verify-dtb.dts" \
   && grep -q 'usi@11f100c0' "${OUTDIR}/verify-dtb.dts" \
   && grep -q 'i2c@11f10000' "${OUTDIR}/verify-dtb.dts" \
   && grep -q 'spk-amp-int-pins' "${OUTDIR}/verify-dtb.dts" \
   && grep -q 'regulator-vbat' "${OUTDIR}/verify-dtb.dts" \
   && ! grep -q 'regulator-amp-r-reset' "${OUTDIR}/verify-dtb.dts" \
   && ! grep -q 'regulator-amp-l-reset' "${OUTDIR}/verify-dtb.dts" \
   && python3 - "${OUTDIR}/verify-dtb.dts" <<'PYEOF'
import re, sys
src = open(sys.argv[1]).read()
m = re.search(r'ldo2\s*\{([^}]*regulator-name = "vdd_ldo2";[^}]*)\}', src)
assert m, "missing vdd_ldo2 node"
blk = m.group(1)
assert re.search(r"regulator-initial-mode = <0x0*3>;", blk)
assert "regulator-always-on;" in blk
for addr, prefix in (("40", "cs35l40-bot"), ("41", "cs35l40-rcv")):
    am = re.search(rf'cs35l40@{addr}\s*\{{([^}}]*)\}}', src)
    assert am, f"missing cs35l40@{addr}"
    ablk = am.group(1)
    assert 'compatible = "cirrus,cs35l40";' in ablk
    assert f'sound-name-prefix = "{prefix}";' in ablk
    assert "reset-gpios =" in ablk
    assert "VA-supply =" in ablk
    assert "VP-supply =" in ablk
    assert "cirrus,gpio2-output-enable;" in ablk
PYEOF
then
	ok "DTB wires CMU_PERIC2, pinctrl6 (11d30000), usi_19/hsi2c_19 (11f10000), vdd_ldo2 (0x03), vbat, and cs35l40@40/@41"
else
	bad "DTB v74 cs35l40@40/@41 or vdd_ldo2 wiring invalid"
fi
if _snd_err=$(p3s_check_sound_tree "${REPO_DIR}" "${SOUND_REF_COMMIT}" "${SOUND_REF_TREE}" 2>&1); then
	ok "sound/ subtree matches approved #100/#101 baseline (${SOUND_REF_COMMIT:0:9}, tree ${SOUND_REF_TREE:0:12})"
else
	bad "sound/ subtree check failed against approved baseline (${SOUND_REF_COMMIT}): ${_snd_err}"
fi
if [ -x "${SCRIPT_DIR}/test-verify-sound-guard.sh" ] \
   && "${SCRIPT_DIR}/test-verify-sound-guard.sh" >/dev/null 2>&1; then
	ok "test-verify-sound-guard.sh passed (staged/unstaged/untracked/unavailable-ref controls)"
else
	bad "test-verify-sound-guard.sh failed"
fi
if grep -q "snd_usb_rediscover_devices" "${OUTDIR}/verify-vmlinux.syms"; then
	ok "vmlinux includes snd-usb-audio driver (snd_usb_rediscover_devices)"
else
	bad "vmlinux missing snd-usb-audio driver symbols"
fi
if python3 - "${REPO_DIR}/drivers/clk/samsung/clk-exynos2100.c" <<'PYEOF'
import re, sys
src = open(sys.argv[1]).read()
for sym in ("CLK_GOUT_CMU_PERIC2_IP0", "CLK_GOUT_CMU_PERIC2_IP1",
            "CLK_GOUT_PERIC2_RSTNSYNC_USI_I2C",
            "CLK_GOUT_PERIC2_USI09_I2C_IPCLK", "CLK_GOUT_PERIC2_USI09_I2C_PCLK"):
    m = re.search(rf"GATE\({sym}\b.*?\)\s*,", src, re.S)
    if not m or "CLK_IS_CRITICAL" in m.group(0):
        sys.exit(1)
PYEOF
then
	ok "CMU_PERIC2 HSI2C19 clocks use dynamic consumer gating (no CLK_IS_CRITICAL)"
else
	bad "CMU_PERIC2 HSI2C19 clocks missing or marked CLK_IS_CRITICAL"
fi
if grep -q "cs35l41_i2c_probe" "${OUTDIR}/verify-vmlinux.syms" \
   && grep -q "cs35l41_probe" "${OUTDIR}/verify-vmlinux.syms"; then
	ok "vmlinux includes cs35l41_i2c_probe and cs35l41_probe"
else
	bad "vmlinux missing cs35l41 I2C codec driver symbols"
fi
if python3 - "${REPO_DIR}/drivers/regulator/s2mps2x-acpm-regulator.c" <<'PYEOF'
import re, sys
src = open(sys.argv[1]).read()
assert re.search(r"#define\s+S2MPS2X_OPMODE_OFF\s+0x0\b", src)
assert re.search(r"#define\s+S2MPS2X_OPMODE_SUSPEND\s+0x1\b", src)
assert re.search(r"#define\s+S2MPS2X_OPMODE_LOWPOWER\s+0x2\b", src)
assert re.search(r"#define\s+S2MPS2X_OPMODE_ON\s+0x3\b", src)
assert re.search(r"#define\s+S2MPS2X_ENABLE_ON\s+FIELD_PREP\(S2MPS2X_ENABLE_MASK,\s*S2MPS2X_OPMODE_ON\)", src)
assert "BIT(6)" not in src
PYEOF
then
	ok "s2mps2x-acpm-regulator enforces 2-bit opmode 0x03 (0xC0) for enable/is_enabled"
else
	bad "s2mps2x-acpm-regulator opmode 0x03 check failed"
fi

section "CMU_AUD protected activation + pd_aud (#66 v79)"
if python3 - "${OUTDIR}/verify-dtb.dts" <<'PYEOF'
import re, sys
dts = open(sys.argv[1]).read()
mpd = re.search(r"power-domain@15861880\s*\{(.*?)\n\t\t\};", dts, re.S)
assert mpd, "missing power-domain@15861880 node"
pd_node = mpd.group(1)
assert 'compatible = "samsung,exynos2100-pd"' in pd_node
assert 'reg-names = "pmu", "cmu", "sysreg"' in pd_node
assert 'samsung,tzpc-addr = <0x18d10204>' in pd_node
assert 'samsung,always-on;' in pd_node
assert 'status = "disabled"' not in pd_node

mcmu = re.search(r"clock-controller@18c00000\s*\{(.*?)\n\t\t\};", dts, re.S)
assert mcmu, "missing clock-controller@18c00000 node"
cmu_node = mcmu.group(1)
assert 'compatible = "samsung,exynos2100-cmu-aud"' in cmu_node
assert 'clock-names = "bus", "cpu", "oscclk"' in cmu_node
assert 'power-domains = <' in cmu_node
assert 'status = "disabled"' not in cmu_node
PYEOF
then
	ok "DTB enables pd_aud@15861880 and cmu_aud@18c00000 (power-domains = <&pd_aud>)"
else
	bad "DTB pd_aud/cmu_aud v79 wiring check failed"
fi
if python3 - "${REPO_DIR}/drivers/clk/samsung/clk-exynos2100.c" "${REPO_DIR}/drivers/pmdomain/samsung/exynos-pm-domains.c" <<'PYEOF'
import re, sys
clk_src = open(sys.argv[1]).read()
pd_src = open(sys.argv[2]).read()

m = re.search(r"/\* ---- CMU_AUD \(0x18c00000\).*?aud_cmu_info\b", clk_src, re.S)
assert m, "missing CMU_AUD block"
aud_src = m.group(0)
assert "CLK_IS_CRITICAL" not in aud_src, "CLK_IS_CRITICAL forbidden in CMU_AUD"

gm = re.search(r"aud_gate_clks\[\].*?=\s*\{(.*?)\n\};", aud_src, re.S)
assert gm, "missing aud_gate_clks"
gates = re.findall(r"GATE\((CLK_GOUT_AUD_\w+),.*?\)\s*,", gm.group(1), re.S)
assert len(gates) == 69, f"expected 69 aud_gate_clks, got {len(gates)}"
for g in re.finditer(r"GATE\((CLK_GOUT_AUD_\w+),.*?\)\s*,", gm.group(1), re.S):
    assert "CLK_IGNORE_UNUSED" in g.group(0), f"{g.group(1)} missing CLK_IGNORE_UNUSED"

for sym in ("CLK_GOUT_CMU_AUD_CPU", "CLK_GOUT_CMU_AUD_BUS"):
    tm = re.search(rf"GATE\({sym}\b.*?\)\s*,", clk_src, re.S)
    assert tm and "CLK_IS_CRITICAL" not in tm.group(0), f"bad {sym}"
    assert "CLK_IGNORE_UNUSED" in tm.group(0), f"{sym} must keep CLK_IGNORE_UNUSED"

pm = re.search(r"exynos2100_cmu_probe\(.*?\n\}", clk_src, re.S)
assert pm, "missing exynos2100_cmu_probe"
pbody = pm.group(0)
assert pbody.index("info == &aud_cmu_info") < pbody.index("exynos_arm64_register_cmu")
assert "dev->pm_domain" in pbody
assert "pm_runtime_resume_and_get" in pbody
assert 'devm_clk_get_enabled(dev, "cpu")' in pbody
assert "aud_cmu_info" in clk_src and "samsung,exynos2100-cmu-aud" in clk_src

assert "GENPD_FLAG_ALWAYS_ON" in pd_src
assert "cmu_saved" in pd_src
pd_probe = re.search(r"exynos_pd_probe\(.*?\n\}", pd_src, re.S)
assert pd_probe and "exynos_pd_cycle" not in pd_probe.group(0), "no auto power-cycle in exynos_pd_probe"
PYEOF
then
	ok "CMU_AUD + pd_aud drivers enforce pre-MMIO power-on and CLK_IGNORE_UNUSED protection (no CLK_IS_CRITICAL)"
else
	bad "CMU_AUD / pd_aud driver protection check failed"
fi
if grep -q "exynos_pd_probe" "${OUTDIR}/verify-vmlinux.syms" \
   && grep -q "exynos2100_cmu_probe" "${OUTDIR}/verify-vmlinux.syms"; then
	ok "vmlinux includes exynos_pd_probe and exynos2100_cmu_probe"
else
	bad "vmlinux missing exynos_pd_probe or exynos2100_cmu_probe"
fi

section "sysmmu_aud (disabled) & aud-i2s0/2 pinctrl groups (#66 v80)"
if python3 - "${OUTDIR}/verify-dtb.dts" "${REPO_DIR}/drivers/pmdomain/samsung/exynos-pm-domains.c" <<'PYEOF'
import re, sys
src = open(sys.argv[1]).read()
m = re.search(r"sysmmu@18d50000\s*\{([^}]*)\}", src)
assert m, "missing sysmmu@18d50000"
sblk = m.group(1)
assert 'compatible = "samsung,sysmmu-v8";' in sblk
assert "0x18d50000 0x9000" in sblk
assert "sysmmu,secure-irq;" in sblk
assert re.search(r"sysmmu,secure_base = <0x0*18d60000>;", sblk)
assert 'clock-names = "aclk", "pclk";' in sblk
assert re.search(r"#iommu-cells = <0x0*0>;", sblk)
assert 'status = "disabled";' in sblk

pm = re.search(r"pinctrl@10730000\s*\{(.*?)\n\t\t\};", src, re.S)
assert pm, "missing pinctrl@10730000"
pblk = pm.group(1)
for idx, bank in ((0, "gpb0"), (2, "gpb2")):
    bm = re.search(rf"aud-i2s{idx}-bus-pins\s*\{{([^}}]*)\}}", pblk)
    im = re.search(rf"aud-i2s{idx}-idle-pins\s*\{{([^}}]*)\}}", pblk)
    assert bm and im, f"missing aud-i2s{idx} pinctrl groups"
    assert f'"{bank}-0", "{bank}-1", "{bank}-2", "{bank}-3"' in bm.group(1)
    assert re.search(r"samsung,pin-function = <0x0*2>;", bm.group(1))
    assert re.search(r"samsung,pin-pud = <0x0*0>;", bm.group(1))
    assert f'"{bank}-0", "{bank}-1", "{bank}-2", "{bank}-3"' in im.group(1)
    assert re.search(r"samsung,pin-function = <0x0*0>;", im.group(1))
    assert re.search(r"samsung,pin-pud = <0x0*1>;", im.group(1))
    assert "gpb1-" not in bm.group(1) and "gpb1-" not in im.group(1)

assert not re.search(r"abox@18c50000", src, re.I), "unexpected abox DT node"
pddrv = open(sys.argv[2]).read()
assert "0xc6000108" not in pddrv.lower(), "unexpected blind HVC 0xC6000108 in exynos-pm-domains.c"
PYEOF
then
	ok "DTB has disabled sysmmu@18d50000 (v8/0x18d60000) and inert aud-i2s0/2 (gpb0/gpb2) without touching gpb1, CMU_AUD, or pd_aud"
else
	bad "DTB v80 sysmmu_aud/aud-i2s0/2 or isolation check failed"
fi

section "S2MPS23 PMIC power key via ACPM + VGPIO (#62)"
require_cfg KEYBOARD_S2MPS23_ACPM y
if grep -q 'syscon@15960000' "${OUTDIR}/verify-dtb.dts" \
   && grep -q 'syscon@15980000' "${OUTDIR}/verify-dtb.dts" \
   && grep -q 's2mps23-keys' "${OUTDIR}/verify-dtb.dts" \
   && grep -q 'compatible = "samsung,s2mps23-acpm-keys"' "${OUTDIR}/verify-dtb.dts" \
   && grep -q 'label = "pmic-keys: KEY_POWER"' "${OUTDIR}/verify-dtb.dts" \
   && grep -q 'linux,code = <0x74>' "${OUTDIR}/verify-dtb.dts"; then
	ok "DTB wires syscon VGPIO (15960000/15980000) and &main_pmic/s2mps23-keys (KEY_POWER 0x74)"
else
	bad "DTB S2MPS23 power key node mismatch"
fi
if grep -q "s2mps23_acpm_key_probe" "${OUTDIR}/verify-vmlinux.syms" \
   && grep -q "s2mps23_acpm_key_irq_thread" "${OUTDIR}/verify-vmlinux.syms"; then
	ok "vmlinux includes s2mps23_acpm_key_probe and s2mps23_acpm_key_irq_thread"
else
	bad "vmlinux missing s2mps23_acpm_key driver symbols"
fi

section "S2MPS23 PMIC RTC via ACPM (#143)"
require_cfg RTC_CLASS y
require_cfg RTC_HCTOSYS y
require_cfg RTC_SYSTOHC y
require_cfg RTC_INTF_SYSFS y
require_cfg RTC_INTF_PROC y
require_cfg RTC_INTF_DEV y
require_cfg RTC_DRV_S2MPS23_ACPM y
if grep -q 's2mps23-rtc' "${OUTDIR}/verify-dtb.dts" \
   && grep -q 'compatible = "samsung,s2mps23-acpm-rtc"' "${OUTDIR}/verify-dtb.dts"; then
	ok "DTB wires &main_pmic/s2mps23-rtc (samsung,s2mps23-acpm-rtc)"
else
	bad "DTB S2MPS23 RTC node mismatch"
fi
if grep -q "s2mps23_rtc_probe" "${OUTDIR}/verify-vmlinux.syms" \
   && grep -q "s2mps23_rtc_read_time" "${OUTDIR}/verify-vmlinux.syms" \
   && grep -q "s2mps23_rtc_set_time" "${OUTDIR}/verify-vmlinux.syms"; then
	ok "vmlinux includes s2mps23_rtc probe/read_time/set_time symbols"
else
	bad "vmlinux missing s2mps23_rtc driver symbols"
fi

section "Exynos ACPM TMU thermal (#141)"
require_cfg THERMAL y
require_cfg THERMAL_HWMON y
require_cfg THERMAL_OF y
require_cfg EXYNOS_ACPM_THERMAL y
if grep -q 'thermal-sensor' "${OUTDIR}/verify-dtb.dts" \
   && grep -q 'compatible = "samsung,exynos2100-acpm-tmu"' "${OUTDIR}/verify-dtb.dts" \
   && grep -q 'big-thermal' "${OUTDIR}/verify-dtb.dts" \
   && grep -q 'mid-thermal' "${OUTDIR}/verify-dtb.dts" \
   && grep -q 'little-thermal' "${OUTDIR}/verify-dtb.dts" \
   && grep -q 'gpu-thermal' "${OUTDIR}/verify-dtb.dts"; then
	ok "DTB wires &acpm_ipc/thermal-sensor and thermal-zones (big/mid/little/gpu)"
else
	bad "DTB Exynos ACPM TMU or thermal-zones node mismatch"
fi
if grep -q "exynos_acpm_tmu_probe" "${OUTDIR}/verify-vmlinux.syms" \
   && grep -q "exynos_acpm_tmu_get_temp" "${OUTDIR}/verify-vmlinux.syms"; then
	ok "vmlinux includes exynos_acpm_tmu probe/get_temp symbols"
else
	bad "vmlinux missing exynos_acpm_tmu driver symbols"
fi
require_cfg DEVFREQ_THERMAL y
if [ -x "${SCRIPT_DIR}/test-thermal-cooling.sh" ] && sh -n "${SCRIPT_DIR}/test-thermal-cooling.sh"; then
	if "${SCRIPT_DIR}/test-thermal-cooling.sh" >/dev/null 2>&1; then
		ok "test-thermal-cooling.sh passed (G3D devfreq cooling + bounded passive trips #180)"
	else
		bad "test-thermal-cooling.sh failed"
	fi
else
	bad "test-thermal-cooling.sh missing, not executable, or invalid syntax"
fi

section "IIO ambient light sensor (#140)"
require_cfg IIO y
require_cfg TSL2510 y
if grep -q 'usi@105b00c0' "${OUTDIR}/verify-dtb.dts" \
   && grep -q 'i2c@105b0000' "${OUTDIR}/verify-dtb.dts" \
   && grep -q 'light-sensor@29' "${OUTDIR}/verify-dtb.dts" \
   && grep -q 'compatible = "ams,tsl2510"' "${OUTDIR}/verify-dtb.dts"; then
	ok "DTB exposes usi_6/hsi2c_6 and ams,tsl2510 light-sensor@29"
else
	bad "DTB missing usi_6/hsi2c_6 or ams,tsl2510 node"
fi
if grep -q "tsl2510_probe" "${OUTDIR}/verify-vmlinux.syms" \
   && grep -q "tsl2510_read_raw" "${OUTDIR}/verify-vmlinux.syms"; then
	ok "vmlinux includes tsl2510 probe/read_raw symbols"
else
	bad "vmlinux missing tsl2510 driver symbols"
fi

section "OOT module & PATH-level make guard (#137/#149)"
for helper in p3s-oot-module-build.sh p3s-make-guard test-oot-module-build.sh test-make-guard.sh; do
	if [ -x "${SCRIPT_DIR}/${helper}" ] && bash -n "${SCRIPT_DIR}/${helper}"; then
		ok "${helper} executable and valid bash syntax"
	else
		bad "${helper} missing, not executable, or invalid syntax"
	fi
done
if [ -L "${SCRIPT_DIR}/make-guard-bin/make" ] \
   && [ "$(realpath -e "${SCRIPT_DIR}/make-guard-bin/make" 2>/dev/null || true)" = "$(realpath -e "${SCRIPT_DIR}/p3s-make-guard" 2>/dev/null || true)" ]; then
	ok "make-guard-bin/make symlink resolves to p3s-make-guard"
else
	bad "make-guard-bin/make symlink missing or broken"
fi
if "${SCRIPT_DIR}/test-oot-module-build.sh" >/dev/null 2>&1; then
	ok "test-oot-module-build.sh passed (M==O, source self-link, repo-tree, dry-run, staging)"
else
	bad "test-oot-module-build.sh failed"
fi
if "${SCRIPT_DIR}/test-make-guard.sh" >/dev/null 2>&1; then
	ok "test-make-guard.sh passed (#149 repro, M==O, KBUILD_EXTMOD_OUTPUT, safe OOT & normal make)"
else
	bad "test-make-guard.sh failed"
fi

section "p3s documentation consistency"
if [ -x "${SCRIPT_DIR}/test-docs-consistency.sh" ] && sh -n "${SCRIPT_DIR}/test-docs-consistency.sh"; then
	ok "test-docs-consistency.sh executable and valid POSIX shell syntax"
else
	bad "test-docs-consistency.sh missing, not executable, or invalid syntax"
fi
if [ -r "${P3S_RESULT_FILE:-/var/tmp/p3s/RESULT.txt}" ]; then
	if "${SCRIPT_DIR}/test-docs-consistency.sh" >/dev/null 2>&1; then
		ok "test-docs-consistency.sh passed (pinned main SHAs, RESULT.txt counts, acceptance issue refs)"
	else
		bad "test-docs-consistency.sh failed"
	fi
fi
if [ -x "${SCRIPT_DIR}/test-ci-coverage.sh" ] && sh -n "${SCRIPT_DIR}/test-ci-coverage.sh"; then
	ok "test-ci-coverage.sh executable and valid POSIX shell syntax"
	if "${SCRIPT_DIR}/test-ci-coverage.sh" >/dev/null 2>&1; then
		ok "test-ci-coverage.sh passed (every p3s-rescue/scripts/test-*.sh classified in CI)"
	else
		bad "test-ci-coverage.sh failed"
	fi
else
	bad "test-ci-coverage.sh missing, not executable, or invalid syntax"
fi

section "packaged boot.img (if present)"
BOOTIMG="${OUTDIR}/boot.img"
if [ -n "${P3S_AVBTOOL:-}" ]; then
	AVBTOOL="${P3S_AVBTOOL}"
elif command -v avbtool >/dev/null 2>&1; then
	AVBTOOL=$(command -v avbtool)
else
	AVBTOOL="${RESCUE_DIR}/tools/avbtool"
fi
if [ -s "${BOOTIMG}" ]; then
	if [ "$(stat -c %s "${BOOTIMG}")" = "67108864" ]; then
		ok "boot.img size is 67108864 bytes"
	else
		bad "boot.img size is $(stat -c %s "${BOOTIMG}"), expected 67108864"
	fi
	if [ -x "${AVBTOOL}" ] && "${AVBTOOL}" verify_image --image "${BOOTIMG}" >/dev/null 2>&1; then
		ok "avbtool verify_image passed"
	else
		bad "avbtool verify_image failed"
	fi
	UNPACK_DIR=$(mktemp -d)
	if unpack_bootimg --boot_img "${BOOTIMG}" --out "${UNPACK_DIR}" > "${UNPACK_DIR}/hdr.txt" 2>&1; then
		if grep -q "boot image header version: 3" "${UNPACK_DIR}/hdr.txt" \
		   && cmp -s "${UNPACK_DIR}/kernel" "${IMAGE}" \
		   && cmp -s "${UNPACK_DIR}/ramdisk" "${INITRAMFS}"; then
			ok "boot.img header v3 matches built Image and initramfs"
		else
			bad "boot.img header or payloads differ from built artifacts"
		fi
		PKG_CPIO=$(mktemp -d)
		(cd "${PKG_CPIO}" && gzip -dc "${UNPACK_DIR}/ramdisk" | cpio -idm --no-absolute-filenames >/dev/null 2>&1)
		if [ "${_fw_strict}" -eq 1 ]; then
			if _pkg_fw_out=$(_check_p3s_fw_tree "${PKG_CPIO}" 0 "${_fw_ebin}" "${_fw_eclm}" "${_fw_etxt}"); then
				ok "packaged boot.img ramdisk carries verified BCM4389 firmware/CLM/NVRAM"
			else
				bad "packaged boot.img ramdisk firmware check failed: ${_pkg_fw_out}"
			fi
		fi
		if [ -s "${PKG_CPIO}/lib/modules/${KREL}/modules.dep" ] \
		   && [ -s "${PKG_CPIO}/lib/modules/${KREL}/kernel/drivers/net/wireless/broadcom/brcm80211/brcmfmac/brcmfmac.ko" ] \
		   && [ -x "${PKG_CPIO}/usr/sbin/p3s-wlan-try" ]; then
			ok "packaged boot.img ramdisk carries /lib/modules/${KREL} brcmfmac modules and p3s-wlan-try"
		else
			bad "packaged boot.img ramdisk missing modular brcmfmac or p3s-wlan-try"
		fi
		rm -rf "${PKG_CPIO}"
	else
		bad "unpack_bootimg failed on ${BOOTIMG}"
	fi
	rm -rf "${UNPACK_DIR}"
fi

echo
echo "Summary: ${PASS} passed, ${FAIL} failed"
[ "${FAIL}" -eq 0 ]
