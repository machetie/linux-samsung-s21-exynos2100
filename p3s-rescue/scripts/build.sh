#!/bin/bash
# SPDX-License-Identifier: GPL-2.0
#
# Build the p3s rescue kernel Image, exynos2100-p3s.dtb, and initramfs.cpio.gz.
# External binaries (dropbear, busybox-static, sudo-rs/musl/pam apks) are
# verified by SHA-256 and staged outside the git repository.
#
# Usage:
#   p3s-rescue/scripts/build.sh [--outdir DIR] [--jobs N] [--defconfig NAME]

set -euo pipefail
export PATH="/sbin:/usr/sbin:${PATH}"

SCRIPT_DIR=$(cd -- "$(dirname -- "$0")" && pwd)
RESCUE_DIR=$(cd -- "${SCRIPT_DIR}/.." && pwd)
REPO_DIR=$(cd -- "${RESCUE_DIR}/.." && pwd)

OUTDIR="${P3S_OUTDIR:-/tmp/p3s-out}"
DEFCONFIG="${P3S_DEFCONFIG:-p3s_rescue_defconfig}"
JOBS="${P3S_JOBS:-4}"
if [ "${JOBS}" -gt 4 ]; then
	JOBS=4
fi

DROPBEAR_TARBALL="${P3S_DROPBEAR_TARBALL:-/home/gregor/sm7635-build/dropbear-2026.94.tar.bz2}"
DROPBEAR_SHA256="e098034a843699200c8c977a991fff73159735bf795d5f72ef672c41a6b1ae81"
BUSYBOX_DEB="${P3S_BUSYBOX_DEB:-/home/gregor/sm7635-build/busybox-static_1.37.0-7ubuntu1_arm64.deb}"
BUSYBOX_SHA256="fcf50794faf920455895d7ef103d1c54b9ebf7f18d2e52982dbf3903b7769592"

APK_CACHE="${P3S_APK_CACHE:-/home/gregor/.local/var/pmbootstrap/cache_apk_aarch64}"
SUDO_APK="${P3S_SUDO_APK:-${APK_CACHE}/sudo-rs-0.2.15-r0.bcafb1b7.apk}"
MUSL_APK="${P3S_MUSL_APK:-${APK_CACHE}/musl-1.2.6-r5.d19d0925.apk}"
PAM_APK="${P3S_PAM_APK:-${APK_CACHE}/linux-pam-1.7.1-r4.bc52af14.apk}"
LIBGCC_APK="${P3S_LIBGCC_APK:-${APK_CACHE}/libgcc-15.2.0-r9.5b41dc3c.apk}"
E2FSPROGS_APK="${P3S_E2FSPROGS_APK:-${APK_CACHE}/e2fsprogs-1.47.4-r0.abc9f07a.apk}"
E2FSPROGS_LIBS_APK="${P3S_E2FSPROGS_LIBS_APK:-${APK_CACHE}/e2fsprogs-libs-1.47.4-r0.130947ad.apk}"
LIBCOM_ERR_APK="${P3S_LIBCOM_ERR_APK:-${APK_CACHE}/libcom_err-1.47.4-r0.7c16c932.apk}"
LIBBLKID_APK="${P3S_LIBBLKID_APK:-${APK_CACHE}/libblkid-2.42.4-r3.4400483b.apk}"
LIBUUID_APK="${P3S_LIBUUID_APK:-${APK_CACHE}/libuuid-2.42.4-r3.4e790bba.apk}"
LIBECONF_APK="${P3S_LIBECONF_APK:-${APK_CACHE}/libeconf-0.8.4-r0.aa5471ad.apk}"
SUDO_APK_SHA256="${P3S_SUDO_APK_SHA256:-2d8dcc3726c5401b6ec28b8632aa038810452c48df9966d067c0fc27e9ff2698}"
MUSL_APK_SHA256="${P3S_MUSL_APK_SHA256:-d59b8eecf8bd212162171bd816861c19319a5616e33380ae68fa9fcb7d2f4d1b}"
PAM_APK_SHA256="${P3S_PAM_APK_SHA256:-ca2f422ac08d0b06496900b93e24d83294fa8ae523abafca7cac24b90e1234b8}"
LIBGCC_APK_SHA256="${P3S_LIBGCC_APK_SHA256:-23653103b2adf85dab73e4e35047f64b8671cd654e2d0291f44bec549084afd1}"
E2FSPROGS_APK_SHA256="${P3S_E2FSPROGS_APK_SHA256:-7071d075262b1fdd3996e86c7955f219e00ce55e0774e54a62566c2bd11c493f}"
E2FSPROGS_LIBS_APK_SHA256="${P3S_E2FSPROGS_LIBS_APK_SHA256:-476555b7a8178a8acf7cd94e0b3d10deb12ac236b9e78e04fc1648f0a29e3ea5}"
LIBCOM_ERR_APK_SHA256="${P3S_LIBCOM_ERR_APK_SHA256:-b8d23585a851bfc732cfb39638b5d92c88a309ba1eb52243796c69c18a978b10}"
LIBBLKID_APK_SHA256="${P3S_LIBBLKID_APK_SHA256:-0a01844c07c3ae1ba0388a83316466ef2b41c6ccd46efff19bbcfdfbcaac78a5}"
LIBUUID_APK_SHA256="${P3S_LIBUUID_APK_SHA256:-61844afc7b573f6b21cb6c644ba485ea1597c9969219b5ad8c8e9f5f0dc2590b}"
LIBECONF_APK_SHA256="${P3S_LIBECONF_APK_SHA256:-dd863710179743e49a6f2d446576aec31dbc5ab61f88da254e054f530b99cdb1}"

# Rescue iw + libnl3 runtime (#52 Stage 7 diagnostics).
IW_APK_CACHE="${P3S_IW_APK_CACHE:-/home/gregor/.local/var/iw-pkgs}"
IW_APK="${P3S_IW_APK:-${IW_APK_CACHE}/iw-6.17-r0.apk}"
LIBNL3_APK="${P3S_LIBNL3_APK:-${IW_APK_CACHE}/libnl3-3.12.0-r0.apk}"
IW_APK_SHA256="${P3S_IW_APK_SHA256:-28b12964ec10553bb853cc93fea0b6add20b29fb11573ee4e44e1392837241ce}"
LIBNL3_APK_SHA256="${P3S_LIBNL3_APK_SHA256:-462da328a92f1f5bd9089b8055e542afba3d91015a820191e36ad3a1fb2011a9}"

while [ $# -gt 0 ]; do
	case "$1" in
	--outdir) OUTDIR="$2"; shift 2 ;;
	--jobs)   JOBS="$2";   shift 2 ;;
	--defconfig) DEFCONFIG="$2"; shift 2 ;;
	-h|--help)
		sed -n '2,12p' "$0"; exit 0 ;;
	*) echo "unknown argument: $1" >&2; exit 2 ;;
	esac
done

if [ "${JOBS}" -gt 4 ]; then
	JOBS=4
fi

if [ ! -f "${REPO_DIR}/arch/arm64/configs/${DEFCONFIG}" ]; then
	echo "ERROR: no such defconfig: ${REPO_DIR}/arch/arm64/configs/${DEFCONFIG}" >&2
	exit 2
fi

LOG="${OUTDIR}/build.log"
mkdir -p "${OUTDIR}"
: > "${LOG}"

step() {
	echo "=== $(date -u +%Y-%m-%dT%H:%M:%SZ) :: $*" | tee -a "${LOG}"
}

run() {
	local desc="$1"; shift
	echo "+ $*" | tee -a "${LOG}"
	set +e
	"$@" >> "${LOG}" 2>&1
	local rc=$?
	set -e
	echo "--- exit ${rc}: ${desc}" | tee -a "${LOG}"
	if [ "${rc}" -ne 0 ]; then
		echo "FAILED: ${desc} (see ${LOG})" >&2
		exit "${rc}"
	fi
	return 0
}

sha256_of() {
	sha256sum "$1" | cut -d' ' -f1
}

step "environment"
{
	echo "date:        $(date -u +%Y-%m-%dT%H:%M:%SZ)"
	echo "repo:        ${REPO_DIR}"
	echo "git rev:     $(git -C "${REPO_DIR}" rev-parse HEAD)"
	echo "host:        $(uname -srm)"
	echo "gcc:         $(aarch64-linux-gnu-gcc --version | head -n1)"
	echo "make:        $(make --version | head -n1)"
	echo "dtc:         $(dtc --version)"
	echo "out dir:     ${OUTDIR}"
	echo "defconfig:   ${DEFCONFIG}"
	echo "jobs:        ${JOBS}"
} | tee -a "${LOG}"

step "verifying external dependencies"
for f in "${DROPBEAR_TARBALL}" "${BUSYBOX_DEB}" \
         "${SUDO_APK}" "${MUSL_APK}" "${PAM_APK}" "${LIBGCC_APK}" \
         "${E2FSPROGS_APK}" "${E2FSPROGS_LIBS_APK}" "${LIBCOM_ERR_APK}" \
         "${LIBBLKID_APK}" "${LIBUUID_APK}" "${LIBECONF_APK}" \
         "${IW_APK}" "${LIBNL3_APK}"; do
	if [ ! -f "$f" ]; then
		echo "missing external dependency: $f" >&2
		exit 1
	fi
done
echo "${DROPBEAR_SHA256}  ${DROPBEAR_TARBALL}" | sha256sum -c - | tee -a "${LOG}"
echo "${BUSYBOX_SHA256}  ${BUSYBOX_DEB}" | sha256sum -c - | tee -a "${LOG}"
echo "${SUDO_APK_SHA256}  ${SUDO_APK}" | sha256sum -c - | tee -a "${LOG}"
echo "${MUSL_APK_SHA256}  ${MUSL_APK}" | sha256sum -c - | tee -a "${LOG}"
echo "${PAM_APK_SHA256}  ${PAM_APK}" | sha256sum -c - | tee -a "${LOG}"
echo "${LIBGCC_APK_SHA256}  ${LIBGCC_APK}" | sha256sum -c - | tee -a "${LOG}"
echo "${E2FSPROGS_APK_SHA256}  ${E2FSPROGS_APK}" | sha256sum -c - | tee -a "${LOG}"
echo "${E2FSPROGS_LIBS_APK_SHA256}  ${E2FSPROGS_LIBS_APK}" | sha256sum -c - | tee -a "${LOG}"
echo "${LIBCOM_ERR_APK_SHA256}  ${LIBCOM_ERR_APK}" | sha256sum -c - | tee -a "${LOG}"
echo "${LIBBLKID_APK_SHA256}  ${LIBBLKID_APK}" | sha256sum -c - | tee -a "${LOG}"
echo "${LIBUUID_APK_SHA256}  ${LIBUUID_APK}" | sha256sum -c - | tee -a "${LOG}"
echo "${LIBECONF_APK_SHA256}  ${LIBECONF_APK}" | sha256sum -c - | tee -a "${LOG}"
echo "${IW_APK_SHA256}  ${IW_APK}" | sha256sum -c - | tee -a "${LOG}"
echo "${LIBNL3_APK_SHA256}  ${LIBNL3_APK}" | sha256sum -c - | tee -a "${LOG}"

WORK="${OUTDIR}/work"
rm -rf "${WORK}"
mkdir -p "${WORK}"

step "extracting busybox (arm64, static)"
run "busybox dpkg-deb -x" dpkg-deb -x "${BUSYBOX_DEB}" "${WORK}/busybox"
BUSYBOX_SRC="${WORK}/busybox/usr/bin/busybox"
if [ ! -x "${BUSYBOX_SRC}" ]; then
	echo "busybox not found at ${BUSYBOX_SRC}" >&2
	exit 1
fi
echo "busybox sha256: $(sha256_of "${BUSYBOX_SRC}")" | tee -a "${LOG}"

step "extracting sudo-rs, e2fsck, and runtime libraries"
APKROOT="${WORK}/apkroot"
mkdir -p "${APKROOT}"
for apk in "${SUDO_APK}" "${MUSL_APK}" "${PAM_APK}" "${LIBGCC_APK}" \
           "${E2FSPROGS_APK}" "${E2FSPROGS_LIBS_APK}" "${LIBCOM_ERR_APK}" \
           "${LIBBLKID_APK}" "${LIBUUID_APK}" "${LIBECONF_APK}" \
           "${IW_APK}" "${LIBNL3_APK}"; do
	run "extract ${apk##*/}" tar -xzf "${apk}" -C "${APKROOT}"
done
SUDO_BIN="${APKROOT}/usr/bin/sudo"
MUSL_LOADER="${APKROOT}/lib/ld-musl-aarch64.so.1"
PAM_LIB="${APKROOT}/usr/lib/libpam.so.0.85.1"
PAM_PERMIT="${APKROOT}/usr/lib/security/pam_permit.so"
LIBGCC_S="${APKROOT}/usr/lib/libgcc_s.so.1"
E2FSCK_BIN="${APKROOT}/sbin/e2fsck"
LIBEXT2FS_LIB="${APKROOT}/usr/lib/libext2fs.so.2.4"
LIBE2P_LIB="${APKROOT}/usr/lib/libe2p.so.2.3"
LIBCOM_ERR_LIB="${APKROOT}/usr/lib/libcom_err.so.2.1"
LIBBLKID_LIB="${APKROOT}/usr/lib/libblkid.so.1.1.0"
LIBUUID_LIB="${APKROOT}/usr/lib/libuuid.so.1.3.0"
LIBECONF_LIB="${APKROOT}/usr/lib/libeconf.so.0.8.4"
IW_BIN="${APKROOT}/usr/sbin/iw"
LIBNL3_LIB="${APKROOT}/usr/lib/libnl-3.so.200.26.0"
LIBNL_GENL3_LIB="${APKROOT}/usr/lib/libnl-genl-3.so.200.26.0"
for f in "${SUDO_BIN}" "${MUSL_LOADER}" "${PAM_LIB}" "${PAM_PERMIT}" "${LIBGCC_S}" \
         "${E2FSCK_BIN}" "${LIBEXT2FS_LIB}" "${LIBE2P_LIB}" "${LIBCOM_ERR_LIB}" \
         "${LIBBLKID_LIB}" "${LIBUUID_LIB}" "${LIBECONF_LIB}" \
         "${IW_BIN}" "${LIBNL3_LIB}" "${LIBNL_GENL3_LIB}"; do
	if [ ! -e "$f" ]; then
		echo "apk payload missing: $f" >&2
		exit 1
	fi
done

step "building dropbear (aarch64, static, pubkey-only)"
mkdir -p "${WORK}/dropbear-src"
run "dropbear untar" tar -xf "${DROPBEAR_TARBALL}" -C "${WORK}/dropbear-src" --strip-components=1
cp "${RESCUE_DIR}/dropbear/localoptions.h" "${WORK}/dropbear-src/localoptions.h"
(
	cd "${WORK}/dropbear-src"
	./configure \
		--host=aarch64-linux-gnu \
		--prefix=/usr \
		--enable-static \
		--disable-zlib \
		--disable-utmp
	make -j"${JOBS}" PROGRAMS="dropbear dropbearkey"
) >> "${LOG}" 2>&1 || { echo "FAILED: dropbear build" >&2; exit 1; }
DROPBEAR_BIN="${WORK}/dropbear-src/dropbear"
DROPBEARKEY_BIN="${WORK}/dropbear-src/dropbearkey"
echo "dropbear sha256: $(sha256_of "${DROPBEAR_BIN}")" | tee -a "${LOG}"

step "building rescue-menu-keys (aarch64, static)"
KEYS_SRC="${RESCUE_DIR}/src/rescue-menu-keys.c"
run "rescue-menu-keys compile" aarch64-linux-gnu-gcc \
	-O2 -Wall -Wextra -static -s \
	-o "${WORK}/rescue-menu-keys" "${KEYS_SRC}"

ROOT="${WORK}/root"
mkdir -p "${ROOT}/bin" "${ROOT}/sbin" "${ROOT}/usr/bin" "${ROOT}/usr/sbin" \
         "${ROOT}/usr/lib/security" "${ROOT}/lib" \
         "${ROOT}/etc/sudoers.d" "${ROOT}/etc/pam.d" "${ROOT}/etc/systemd/network" \
         "${ROOT}/root/.ssh" "${ROOT}/home/rescue/.ssh" \
         "${ROOT}/dev" "${ROOT}/proc" "${ROOT}/sys/kernel/config" \
         "${ROOT}/tmp" "${ROOT}/run"

cp "${BUSYBOX_SRC}" "${ROOT}/bin/busybox"
chmod 0755 "${ROOT}/bin/busybox"
APPLETS="sh ash mount umount mkdir rmdir mknod ln ls cat cp mv rm dmesg sleep \
hostname ip ifconfig route grep sed awk vi less more head tail cut tr sort \
kill killall pidof ps top setsid cttyhack telnet telnetd udhcpc udhcpd nc \
netstat sysctl login passwd printf test chmod chown stat dd tar gzip gunzip \
uname env date echo expr find xargs tee touch which timeout od nproc \
id whoami groups sha256sum readlink basename sync blockdev df wc reboot devmem \
insmod lsmod rmmod modprobe depmod switch_root findfs mktemp mkfifo seq cmp"
for a in ${APPLETS}; do
	ln -sf /bin/busybox "${ROOT}/bin/${a}"
done

cp "${DROPBEAR_BIN}" "${ROOT}/usr/sbin/dropbear"
cp "${DROPBEARKEY_BIN}" "${ROOT}/usr/bin/dropbearkey"
chmod 0755 "${ROOT}/usr/sbin/dropbear" "${ROOT}/usr/bin/dropbearkey"

cp "${RESCUE_DIR}/initramfs/init" "${ROOT}/init"
chmod 0755 "${ROOT}/init"
cp "${RESCUE_DIR}/initramfs/etc/passwd" "${ROOT}/etc/passwd"
cp "${RESCUE_DIR}/initramfs/etc/group" "${ROOT}/etc/group"
cp "${RESCUE_DIR}/initramfs/etc/shells" "${ROOT}/etc/shells"
cp "${RESCUE_DIR}/initramfs/etc/issue" "${ROOT}/etc/issue"
cp "${RESCUE_DIR}/initramfs/etc/rescue.conf" "${ROOT}/etc/rescue.conf"
cp "${RESCUE_DIR}/initramfs/etc/e2fsck.conf" "${ROOT}/etc/e2fsck.conf"
cp "${RESCUE_DIR}/initramfs/etc/systemd/network/10-gadget.link" "${ROOT}/etc/systemd/network/10-gadget.link"
cp "${RESCUE_DIR}/initramfs/usr/lib/p3s-gadget.sh" "${ROOT}/usr/lib/p3s-gadget.sh"
cp "${RESCUE_DIR}/initramfs/usr/lib/p3s-pcie.sh" "${ROOT}/usr/lib/p3s-pcie.sh"
cp "${RESCUE_DIR}/initramfs/usr/lib/p3s-gpu.sh" "${ROOT}/usr/lib/p3s-gpu.sh"
cp "${RESCUE_DIR}/initramfs/usr/bin/rescue-telnet" "${ROOT}/usr/bin/rescue-telnet"
cp "${RESCUE_DIR}/initramfs/usr/bin/rescue-menu" "${ROOT}/usr/bin/rescue-menu"
cp "${WORK}/rescue-menu-keys" "${ROOT}/usr/bin/rescue-menu-keys"
cp "${RESCUE_DIR}/initramfs/usr/sbin/p3s-blockmap" "${ROOT}/usr/sbin/p3s-blockmap"
cp "${RESCUE_DIR}/initramfs/usr/sbin/p3s-flash-boot" "${ROOT}/usr/sbin/p3s-flash-boot"
cp "${RESCUE_DIR}/initramfs/usr/sbin/p3s-ufs-stress" "${ROOT}/usr/sbin/p3s-ufs-stress"
cp "${RESCUE_DIR}/initramfs/usr/sbin/p3s-reboot-recovery" "${ROOT}/usr/sbin/p3s-reboot-recovery"
cp "${RESCUE_DIR}/initramfs/usr/sbin/p3s-find-userdata" "${ROOT}/usr/sbin/p3s-find-userdata"
cp "${RESCUE_DIR}/initramfs/usr/sbin/p3s-gadget-init" "${ROOT}/usr/sbin/p3s-gadget-init"
cp "${RESCUE_DIR}/initramfs/usr/sbin/p3s-go-rootfs" "${ROOT}/usr/sbin/p3s-go-rootfs"
cp "${RESCUE_DIR}/initramfs/usr/sbin/p3s-flash-rootfs" "${ROOT}/usr/sbin/p3s-flash-rootfs"
cp "${RESCUE_DIR}/initramfs/usr/sbin/p3s-pcie-init" "${ROOT}/usr/sbin/p3s-pcie-init"
cp "${RESCUE_DIR}/initramfs/usr/sbin/p3s-touch-probe" "${ROOT}/usr/sbin/p3s-touch-probe"
cp "${RESCUE_DIR}/initramfs/usr/sbin/p3s-touch-selftest" "${ROOT}/usr/sbin/p3s-touch-selftest"
cp "${RESCUE_DIR}/scripts/p3s-touch-accept.sh" "${ROOT}/usr/sbin/p3s-touch-accept"
cp "${RESCUE_DIR}/initramfs/usr/sbin/p3s-gpu-init" "${ROOT}/usr/sbin/p3s-gpu-init"
cp "${RESCUE_DIR}/scripts/p3s-gpu-accept.sh" "${ROOT}/usr/sbin/p3s-gpu-accept"
cp "${RESCUE_DIR}/scripts/p3s-wlan-accept.sh" "${ROOT}/usr/sbin/p3s-wlan-accept"
cp "${RESCUE_DIR}/scripts/p3s-wlan-try.sh" "${ROOT}/usr/sbin/p3s-wlan-try"
chmod 0755 "${ROOT}/usr/sbin/p3s-wlan-try"

cp "${SUDO_BIN}" "${ROOT}/usr/bin/sudo"
cp "${MUSL_LOADER}" "${ROOT}/lib/ld-musl-aarch64.so.1"
cp "${PAM_LIB}" "${ROOT}/usr/lib/libpam.so.0.85.1"
cp "${PAM_PERMIT}" "${ROOT}/usr/lib/security/pam_permit.so"
cp "${LIBGCC_S}" "${ROOT}/usr/lib/libgcc_s.so.1"
cp "${E2FSCK_BIN}" "${ROOT}/sbin/e2fsck"
chmod 0755 "${ROOT}/sbin/e2fsck"
ln -sf e2fsck "${ROOT}/sbin/fsck.ext4"
cp "${LIBEXT2FS_LIB}" "${ROOT}/usr/lib/libext2fs.so.2.4"
cp "${LIBE2P_LIB}" "${ROOT}/usr/lib/libe2p.so.2.3"
cp "${LIBCOM_ERR_LIB}" "${ROOT}/usr/lib/libcom_err.so.2.1"
cp "${LIBBLKID_LIB}" "${ROOT}/usr/lib/libblkid.so.1.1.0"
cp "${LIBUUID_LIB}" "${ROOT}/usr/lib/libuuid.so.1.3.0"
cp "${LIBECONF_LIB}" "${ROOT}/usr/lib/libeconf.so.0.8.4"
ln -sf libext2fs.so.2.4 "${ROOT}/usr/lib/libext2fs.so.2"
ln -sf libe2p.so.2.3 "${ROOT}/usr/lib/libe2p.so.2"
ln -sf libcom_err.so.2.1 "${ROOT}/usr/lib/libcom_err.so.2"
ln -sf libblkid.so.1.1.0 "${ROOT}/usr/lib/libblkid.so.1"
ln -sf libuuid.so.1.3.0 "${ROOT}/usr/lib/libuuid.so.1"
ln -sf libeconf.so.0.8.4 "${ROOT}/usr/lib/libeconf.so.0"
cp "${IW_BIN}" "${ROOT}/usr/sbin/iw"
chmod 0755 "${ROOT}/usr/sbin/iw"
cp "${LIBNL3_LIB}" "${ROOT}/usr/lib/libnl-3.so.200.26.0"
chmod 0755 "${ROOT}/usr/lib/libnl-3.so.200.26.0"
ln -sf libnl-3.so.200.26.0 "${ROOT}/usr/lib/libnl-3.so.200"
cp "${LIBNL_GENL3_LIB}" "${ROOT}/usr/lib/libnl-genl-3.so.200.26.0"
chmod 0755 "${ROOT}/usr/lib/libnl-genl-3.so.200.26.0"
ln -sf libnl-genl-3.so.200.26.0 "${ROOT}/usr/lib/libnl-genl-3.so.200"
cp "${RESCUE_DIR}/initramfs/etc/sudoers" "${ROOT}/etc/sudoers"
cp "${RESCUE_DIR}/initramfs/etc/sudoers.d/90-rescue" "${ROOT}/etc/sudoers.d/90-rescue"
cp "${RESCUE_DIR}/initramfs/etc/pam.d/sudo" "${ROOT}/etc/pam.d/sudo"

# Optional gitignored local stock p3s BCM4389 firmware/NVRAM/CLM (#52 Stage 7).
# Proprietary blobs are never committed; stage into /lib/firmware/brcm (default)
# and /lib/firmware/brcm-p3s (stock C0/C1/B0 + SEMCO/1WK fallback variants).
# Never print firmware bytes or NVRAM contents.
WLAN_FW_DIR="${P3S_WLAN_FW_DIR:-${RESCUE_DIR}/firmware/p3s}"
WLAN_FW_FILES=(
	"brcmfmac4389-pcie.bin"
	"brcmfmac4389-pcie.clm_blob"
	"brcmfmac4389-pcie.txt"
)
mkdir -p "${ROOT}/lib/firmware/brcm" "${ROOT}/lib/firmware/brcm-p3s"
WLAN_FW_STAGED=()
WLAN_FW_ALT_STAGED=()
WLAN_FW_MISSING=0
for fw_name in "${WLAN_FW_FILES[@]}"; do
	fw_src="${WLAN_FW_DIR}/${fw_name}"
	if [ -s "${fw_src}" ]; then
		cp "${fw_src}" "${ROOT}/lib/firmware/brcm/${fw_name}"
		chmod 0644 "${ROOT}/lib/firmware/brcm/${fw_name}"
		WLAN_FW_STAGED+=("${fw_name}")
		echo "wlan firmware staged: /lib/firmware/brcm/${fw_name} size=$(stat -c %s "${fw_src}") sha256=$(sha256_of "${ROOT}/lib/firmware/brcm/${fw_name}")" | tee -a "${LOG}"
	else
		WLAN_FW_MISSING=1
		echo "wlan firmware missing: ${fw_name} (not at ${fw_src})" | tee -a "${LOG}"
	fi
done
if [ -d "${WLAN_FW_DIR}/alt" ]; then
	for fw_src in "${WLAN_FW_DIR}/alt/"*; do
		[ -s "${fw_src}" ] || continue
		fw_name="${fw_src##*/}"
		cp "${fw_src}" "${ROOT}/lib/firmware/brcm-p3s/${fw_name}"
		chmod 0644 "${ROOT}/lib/firmware/brcm-p3s/${fw_name}"
		WLAN_FW_ALT_STAGED+=("${fw_name}")
		echo "wlan alt staged: /lib/firmware/brcm-p3s/${fw_name} size=$(stat -c %s "${fw_src}") sha256=$(sha256_of "${ROOT}/lib/firmware/brcm-p3s/${fw_name}")" | tee -a "${LOG}"
	done
fi
if [ "${P3S_REQUIRE_WLAN_FW:-0}" = "1" ] && [ "${WLAN_FW_MISSING}" -ne 0 ]; then
	echo "ERROR: P3S_REQUIRE_WLAN_FW=1 and required WLAN firmware input(s) missing in ${WLAN_FW_DIR}" >&2
	exit 1
fi
if [ -s "${WLAN_FW_DIR}/BCM.samsung,p3s.hcd" ]; then
	cp "${WLAN_FW_DIR}/BCM.samsung,p3s.hcd" "${ROOT}/lib/firmware/brcm/BCM.samsung,p3s.hcd"
	chmod 0644 "${ROOT}/lib/firmware/brcm/BCM.samsung,p3s.hcd"
	WLAN_FW_STAGED+=("BCM.samsung,p3s.hcd")
	echo "bt firmware staged: /lib/firmware/brcm/BCM.samsung,p3s.hcd size=$(stat -c %s "${WLAN_FW_DIR}/BCM.samsung,p3s.hcd") sha256=$(sha256_of "${ROOT}/lib/firmware/brcm/BCM.samsung,p3s.hcd")" | tee -a "${LOG}"
fi

AUTHKEYS="${P3S_AUTHORIZED_KEYS:-}"
if [ -n "${AUTHKEYS}" ] && [ -f "${AUTHKEYS}" ]; then
	cp "${AUTHKEYS}" "${ROOT}/root/.ssh/authorized_keys"
	cp "${AUTHKEYS}" "${ROOT}/home/rescue/.ssh/authorized_keys"
	echo "authorized_keys installed from ${AUTHKEYS} (root + rescue)" | tee -a "${LOG}"
else
	echo "NOTE: no P3S_AUTHORIZED_KEYS given; dropbear will not start until authorized_keys is supplied" | tee -a "${LOG}"
fi

SOURCE_DATE_EPOCH="${SOURCE_DATE_EPOCH:-$(git -C "${REPO_DIR}" log -1 --format=%ct 2>/dev/null || echo 1796494800)}"
echo "SOURCE_DATE_EPOCH=${SOURCE_DATE_EPOCH}" | tee -a "${LOG}"

export KBUILD_BUILD_VERSION=1
KBUILD_BUILD_TIMESTAMP="$(LC_ALL=C date -u -d "@${SOURCE_DATE_EPOCH}")"
export KBUILD_BUILD_TIMESTAMP
export KBUILD_BUILD_USER="p3s-rescue"
export KBUILD_BUILD_HOST="p3s-rescue"
export LOCALVERSION=""

step "configuring kernel and building UFS/PHY modules"
KBUILD="${OUTDIR}/kbuild"
mkdir -p "${KBUILD}"
run "make ${DEFCONFIG}" make -C "${REPO_DIR}" O="${KBUILD}" \
	ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- "${DEFCONFIG}"
run "scripts/config --set-str INITRAMFS_SOURCE (empty for modules pass)" \
	"${REPO_DIR}/scripts/config" --file "${KBUILD}/.config" \
	--set-str INITRAMFS_SOURCE ""
run "make olddefconfig (modules pass)" make -C "${REPO_DIR}" O="${KBUILD}" \
	ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- olddefconfig
run "make vmlinux modules" make -C "${REPO_DIR}" O="${KBUILD}" \
	ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- -j"${JOBS}" vmlinux modules

mkdir -p "${ROOT}/lib/modules/p3s"
UFS_MOD_PATHS="
drivers/phy/samsung/phy-exynos-ufs.ko
drivers/ufs/core/ufshcd-core.ko
drivers/ufs/host/ufshcd-pltfrm.ko
drivers/ufs/host/ufs-exynos.ko
"
for rel in ${UFS_MOD_PATHS}; do
	src="${KBUILD}/${rel}"
	dst="${ROOT}/lib/modules/p3s/$(basename "${rel}")"
	if [ ! -f "${src}" ]; then
		echo "missing built module: ${src}" >&2
		exit 1
	fi
	cp "${src}" "${dst}"
	aarch64-linux-gnu-strip --strip-debug "${dst}"
	echo "staged module: ${dst} ($(stat -c %s "${dst}") B)" | tee -a "${LOG}"
done

KREL=$(cat "${KBUILD}/include/config/kernel.release")
MODSTAGE="${WORK}/modstage"
rm -rf "${MODSTAGE}"
mkdir -p "${MODSTAGE}"
run "make modules_install" make -C "${REPO_DIR}" O="${KBUILD}" \
	ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- \
	INSTALL_MOD_PATH="${MODSTAGE}" INSTALL_MOD_STRIP=1 modules_install
rm -f "${MODSTAGE}/lib/modules/${KREL}/build" "${MODSTAGE}/lib/modules/${KREL}/source"
run "depmod ${KREL}" depmod -b "${MODSTAGE}" -a "${KREL}"

for modreq in brcmutil.ko brcmfmac.ko brcmfmac-wcc.ko; do
	modhit=$(find "${MODSTAGE}/lib/modules/${KREL}" -name "${modreq}" -type f | head -n 1 || true)
	if [ -z "${modhit}" ]; then
		echo "missing installed module: ${modreq}" >&2
		exit 1
	fi
	vermagic=$(modinfo -F vermagic "${modhit}" 2>/dev/null || true)
	case "${vermagic}" in
	"${KREL} "*)
		echo "module ${modreq}: vermagic='${vermagic}' size=$(stat -c %s "${modhit}")" | tee -a "${LOG}"
		;;
	*)
		echo "module ${modreq} vermagic mismatch: got '${vermagic}', expected '${KREL} ...'" >&2
		exit 1
		;;
	esac
done

rm -rf "${ROOT}/lib/modules/${KREL}"
mkdir -p "${ROOT}/lib/modules"
cp -a "${MODSTAGE}/lib/modules/${KREL}" "${ROOT}/lib/modules/${KREL}"

step "generating initramfs cpio list"
LIST="${WORK}/cpio.list"
{
	echo "# p3s rescue initramfs"
	echo "dir /bin 0755 0 0"
	echo "dir /sbin 0755 0 0"
	echo "dir /usr 0755 0 0"
	echo "dir /usr/bin 0755 0 0"
	echo "dir /usr/lib 0755 0 0"
	echo "dir /usr/lib/security 0755 0 0"
	echo "dir /usr/sbin 0755 0 0"
	echo "dir /lib 0755 0 0"
	echo "dir /lib/modules 0755 0 0"
	echo "dir /lib/modules/p3s 0755 0 0"
	echo "dir /lib/firmware 0755 0 0"
	echo "dir /lib/firmware/brcm 0755 0 0"
	echo "dir /lib/firmware/brcm-p3s 0755 0 0"
	echo "dir /etc 0755 0 0"
	echo "dir /etc/sudoers.d 0755 0 0"
	echo "dir /etc/pam.d 0755 0 0"
	echo "dir /etc/systemd 0755 0 0"
	echo "dir /etc/systemd/network 0755 0 0"
	echo "dir /root 0700 0 0"
	echo "dir /root/.ssh 0700 0 0"
	echo "dir /home 0755 0 0"
	echo "dir /home/rescue 0700 1000 1000"
	echo "dir /home/rescue/.ssh 0700 1000 1000"
	echo "dir /dev 0755 0 0"
	echo "dir /proc 0755 0 0"
	echo "dir /sys 0755 0 0"
	echo "dir /tmp 1777 0 0"
	echo "dir /run 0755 0 0"
	echo "file /init ${ROOT}/init 0755 0 0"
	echo "file /bin/busybox ${ROOT}/bin/busybox 0755 0 0"
	echo "file /usr/sbin/dropbear ${ROOT}/usr/sbin/dropbear 0755 0 0"
	echo "file /usr/bin/dropbearkey ${ROOT}/usr/bin/dropbearkey 0755 0 0"
	echo "file /etc/passwd ${ROOT}/etc/passwd 0600 0 0"
	echo "file /etc/group ${ROOT}/etc/group 0600 0 0"
	echo "file /etc/shells ${ROOT}/etc/shells 0644 0 0"
	echo "file /etc/issue ${ROOT}/etc/issue 0644 0 0"
	echo "file /etc/rescue.conf ${ROOT}/etc/rescue.conf 0644 0 0"
	echo "file /etc/e2fsck.conf ${ROOT}/etc/e2fsck.conf 0644 0 0"
	echo "file /etc/systemd/network/10-gadget.link ${ROOT}/etc/systemd/network/10-gadget.link 0644 0 0"
	echo "file /usr/lib/p3s-gadget.sh ${ROOT}/usr/lib/p3s-gadget.sh 0644 0 0"
	echo "file /usr/lib/p3s-pcie.sh ${ROOT}/usr/lib/p3s-pcie.sh 0644 0 0"
	echo "file /usr/lib/p3s-gpu.sh ${ROOT}/usr/lib/p3s-gpu.sh 0644 0 0"
	echo "file /usr/bin/rescue-telnet ${ROOT}/usr/bin/rescue-telnet 0755 0 0"
	echo "file /usr/bin/rescue-menu ${ROOT}/usr/bin/rescue-menu 0755 0 0"
	echo "file /usr/bin/rescue-menu-keys ${ROOT}/usr/bin/rescue-menu-keys 0755 0 0"
	echo "file /usr/sbin/p3s-blockmap ${ROOT}/usr/sbin/p3s-blockmap 0755 0 0"
	echo "file /usr/sbin/p3s-flash-boot ${ROOT}/usr/sbin/p3s-flash-boot 0755 0 0"
	echo "file /usr/sbin/p3s-ufs-stress ${ROOT}/usr/sbin/p3s-ufs-stress 0755 0 0"
	echo "file /usr/sbin/p3s-reboot-recovery ${ROOT}/usr/sbin/p3s-reboot-recovery 0755 0 0"
	echo "file /usr/sbin/p3s-find-userdata ${ROOT}/usr/sbin/p3s-find-userdata 0755 0 0"
	echo "file /usr/sbin/p3s-gadget-init ${ROOT}/usr/sbin/p3s-gadget-init 0755 0 0"
	echo "file /usr/sbin/p3s-go-rootfs ${ROOT}/usr/sbin/p3s-go-rootfs 0755 0 0"
	echo "file /usr/sbin/p3s-flash-rootfs ${ROOT}/usr/sbin/p3s-flash-rootfs 0755 0 0"
	echo "file /usr/sbin/p3s-pcie-init ${ROOT}/usr/sbin/p3s-pcie-init 0755 0 0"
	echo "file /usr/sbin/p3s-touch-probe ${ROOT}/usr/sbin/p3s-touch-probe 0755 0 0"
	echo "file /usr/sbin/p3s-touch-selftest ${ROOT}/usr/sbin/p3s-touch-selftest 0755 0 0"
	echo "file /usr/sbin/p3s-touch-accept ${ROOT}/usr/sbin/p3s-touch-accept 0755 0 0"
	echo "file /usr/sbin/p3s-gpu-init ${ROOT}/usr/sbin/p3s-gpu-init 0755 0 0"
	echo "file /usr/sbin/p3s-gpu-accept ${ROOT}/usr/sbin/p3s-gpu-accept 0755 0 0"
	echo "file /usr/sbin/p3s-wlan-accept ${ROOT}/usr/sbin/p3s-wlan-accept 0755 0 0"
	echo "file /usr/sbin/p3s-wlan-try ${ROOT}/usr/sbin/p3s-wlan-try 0755 0 0"
	echo "file /usr/bin/sudo ${ROOT}/usr/bin/sudo 04755 0 0"
	echo "file /lib/ld-musl-aarch64.so.1 ${ROOT}/lib/ld-musl-aarch64.so.1 0755 0 0"
	echo "slink /lib/libc.musl-aarch64.so.1 /lib/ld-musl-aarch64.so.1 0755 0 0"
	echo "slink /usr/lib/libc.musl-aarch64.so.1 /lib/ld-musl-aarch64.so.1 0755 0 0"
	echo "file /usr/lib/libpam.so.0.85.1 ${ROOT}/usr/lib/libpam.so.0.85.1 0755 0 0"
	echo "slink /usr/lib/libpam.so.0 libpam.so.0.85.1 0755 0 0"
	echo "file /usr/lib/security/pam_permit.so ${ROOT}/usr/lib/security/pam_permit.so 0755 0 0"
	echo "file /usr/lib/libgcc_s.so.1 ${ROOT}/usr/lib/libgcc_s.so.1 0755 0 0"
	echo "file /sbin/e2fsck ${ROOT}/sbin/e2fsck 0755 0 0"
	echo "slink /sbin/fsck.ext4 e2fsck 0755 0 0"
	echo "file /usr/lib/libext2fs.so.2.4 ${ROOT}/usr/lib/libext2fs.so.2.4 0755 0 0"
	echo "slink /usr/lib/libext2fs.so.2 libext2fs.so.2.4 0755 0 0"
	echo "file /usr/lib/libe2p.so.2.3 ${ROOT}/usr/lib/libe2p.so.2.3 0755 0 0"
	echo "slink /usr/lib/libe2p.so.2 libe2p.so.2.3 0755 0 0"
	echo "file /usr/lib/libcom_err.so.2.1 ${ROOT}/usr/lib/libcom_err.so.2.1 0755 0 0"
	echo "slink /usr/lib/libcom_err.so.2 libcom_err.so.2.1 0755 0 0"
	echo "file /usr/lib/libblkid.so.1.1.0 ${ROOT}/usr/lib/libblkid.so.1.1.0 0755 0 0"
	echo "slink /usr/lib/libblkid.so.1 libblkid.so.1.1.0 0755 0 0"
	echo "file /usr/lib/libuuid.so.1.3.0 ${ROOT}/usr/lib/libuuid.so.1.3.0 0755 0 0"
	echo "slink /usr/lib/libuuid.so.1 libuuid.so.1.3.0 0755 0 0"
	echo "file /usr/lib/libeconf.so.0.8.4 ${ROOT}/usr/lib/libeconf.so.0.8.4 0755 0 0"
	echo "slink /usr/lib/libeconf.so.0 libeconf.so.0.8.4 0755 0 0"
	echo "file /usr/sbin/iw ${ROOT}/usr/sbin/iw 0755 0 0"
	echo "file /usr/lib/libnl-3.so.200.26.0 ${ROOT}/usr/lib/libnl-3.so.200.26.0 0755 0 0"
	echo "slink /usr/lib/libnl-3.so.200 libnl-3.so.200.26.0 0755 0 0"
	echo "file /usr/lib/libnl-genl-3.so.200.26.0 ${ROOT}/usr/lib/libnl-genl-3.so.200.26.0 0755 0 0"
	echo "slink /usr/lib/libnl-genl-3.so.200 libnl-genl-3.so.200.26.0 0755 0 0"
	echo "file /etc/sudoers ${ROOT}/etc/sudoers 0440 0 0"
	echo "file /etc/sudoers.d/90-rescue ${ROOT}/etc/sudoers.d/90-rescue 0440 0 0"
	echo "file /etc/pam.d/sudo ${ROOT}/etc/pam.d/sudo 0644 0 0"
	for a in ${APPLETS}; do
		echo "slink /bin/${a} /bin/busybox 0755 0 0"
	done
	echo "slink /sbin/init /init 0755 0 0"
	echo "slink /sbin/switch_root /bin/busybox 0755 0 0"
	echo "nod /dev/console 0600 0 0 c 5 1"
	for mod in phy-exynos-ufs.ko ufshcd-core.ko ufshcd-pltfrm.ko ufs-exynos.ko; do
		echo "file /lib/modules/p3s/${mod} ${ROOT}/lib/modules/p3s/${mod} 0644 0 0"
	done
	(
		cd "${ROOT}"
		find "lib/modules/${KREL}" -type d | LC_ALL=C sort | while IFS= read -r d; do
			echo "dir /${d} 0755 0 0"
		done
		find "lib/modules/${KREL}" -type f | LC_ALL=C sort | while IFS= read -r f; do
			echo "file /${f} ${ROOT}/${f} 0644 0 0"
		done
		find "lib/modules/${KREL}" -type l | LC_ALL=C sort | while IFS= read -r l; do
			tgt=$(readlink "${l}")
			echo "slink /${l} ${tgt} 0777 0 0"
		done
	)
	for fw_name in ${WLAN_FW_STAGED[@]+"${WLAN_FW_STAGED[@]}"}; do
		echo "file /lib/firmware/brcm/${fw_name} ${ROOT}/lib/firmware/brcm/${fw_name} 0644 0 0"
	done
	for fw_name in ${WLAN_FW_ALT_STAGED[@]+"${WLAN_FW_ALT_STAGED[@]}"}; do
		echo "file /lib/firmware/brcm-p3s/${fw_name} ${ROOT}/lib/firmware/brcm-p3s/${fw_name} 0644 0 0"
	done
	if [ -f "${ROOT}/root/.ssh/authorized_keys" ]; then
		echo "file /root/.ssh/authorized_keys ${ROOT}/root/.ssh/authorized_keys 0600 0 0"
	fi
	if [ -f "${ROOT}/home/rescue/.ssh/authorized_keys" ]; then
		echo "file /home/rescue/.ssh/authorized_keys ${ROOT}/home/rescue/.ssh/authorized_keys 0600 1000 1000"
	fi
} > "${LIST}"

SCRATCH="${WORK}/scratch"
mkdir -p "${SCRATCH}/usr"
cp "${REPO_DIR}/usr/gen_initramfs.sh" "${SCRATCH}/usr/"
cp "${REPO_DIR}/usr/gen_init_cpio.c" "${SCRATCH}/usr/"
(
	cd "${SCRATCH}/usr"
	cc -O2 -o gen_init_cpio gen_init_cpio.c
)

run "generate initramfs" env -C "${SCRATCH}" \
	"${REPO_DIR}/usr/gen_initramfs.sh" -o "${WORK}/initramfs.cpio" \
	-d "@${SOURCE_DATE_EPOCH}" -u squash -g squash "${LIST}"
gzip -9 -n -c "${WORK}/initramfs.cpio" > "${WORK}/initramfs.cpio.gz"
echo "initramfs.cpio.gz sha256: $(sha256_of "${WORK}/initramfs.cpio.gz")" | tee -a "${LOG}"

step "embedding initramfs and building dtbs/Image"
cp "${WORK}/initramfs.cpio.gz" "${KBUILD}/initramfs.cpio.gz"
run "scripts/config --set-str INITRAMFS_SOURCE" \
	"${REPO_DIR}/scripts/config" --file "${KBUILD}/.config" \
	--set-str INITRAMFS_SOURCE "initramfs.cpio.gz"
run "make olddefconfig" make -C "${REPO_DIR}" O="${KBUILD}" \
	ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- olddefconfig

run "make dtbs" make -C "${REPO_DIR}" O="${KBUILD}" \
	ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- -j"${JOBS}" dtbs
run "make Image" make -C "${REPO_DIR}" O="${KBUILD}" \
	ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- -j"${JOBS}" Image

IMAGE="${KBUILD}/arch/arm64/boot/Image"
DTB="${KBUILD}/arch/arm64/boot/dts/exynos/exynos2100-p3s.dtb"

step "build results"
{
	echo "Image:      ${IMAGE}"
	echo "  size:     $(stat -c %s "${IMAGE}") bytes"
	echo "  sha256:   $(sha256_of "${IMAGE}")"
	echo "DTB:        ${DTB}"
	echo "  size:     $(stat -c %s "${DTB}") bytes"
	echo "  sha256:   $(sha256_of "${DTB}")"
	echo "initramfs:  ${WORK}/initramfs.cpio.gz"
	echo "  size:     $(stat -c %s "${WORK}/initramfs.cpio.gz") bytes"
	echo "  sha256:   $(sha256_of "${WORK}/initramfs.cpio.gz")"
	echo "  cpio:     $(sha256_of "${WORK}/initramfs.cpio")"
	echo "  iw:       $(sha256_of "${ROOT}/usr/sbin/iw") ($(stat -c %s "${ROOT}/usr/sbin/iw") bytes)"
	for fw_name in "${WLAN_FW_FILES[@]}"; do
		fw_dst="${ROOT}/lib/firmware/brcm/${fw_name}"
		if [ -s "${fw_dst}" ]; then
			echo "  fw/${fw_name}: $(sha256_of "${fw_dst}") ($(stat -c %s "${fw_dst}") bytes)"
		else
			echo "  fw/${fw_name}: missing"
		fi
	done
	echo "log:        ${LOG}"
} | tee "${OUTDIR}/build-record.txt" | tee -a "${LOG}"

step "done"
