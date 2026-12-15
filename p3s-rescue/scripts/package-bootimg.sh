#!/bin/bash
# SPDX-License-Identifier: GPL-2.0
#
# Reproducibly package the p3s rescue build (Image with embedded
# exynos2100-p3s.dtb + initramfs.cpio.gz) into an Android header-v3 boot.img
# matching the header parameters of the stock boot image, and optionally
# write a flash hand-off bundle (boot.img + SHA256SUMS + FLASH-REQUEST.txt).
#
# Usage:
#   p3s-rescue/scripts/package-bootimg.sh [--outdir DIR] [--name NAME]
#                                         [--handoff-dir DIR]

set -euo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "$0")" && pwd)
RESCUE_DIR=$(cd -- "${SCRIPT_DIR}/.." && pwd)
REPO_DIR=$(cd -- "${RESCUE_DIR}/.." && pwd)

# shellcheck source=p3s-data-root.sh
. "${SCRIPT_DIR}/p3s-data-root.sh"

OUTDIR="${P3S_OUTDIR:-/tmp/p3s-out}"
STOCK_BOOT="${P3S_STOCK_BOOT:-$(p3s_mb011_path "parts-twrp-20261205/boot.img")}"
HANDOFF_NAME=""
HANDOFF_ROOT="${P3S_HANDOFF_ROOT:-$(p3s_mb011_path "images")}"
HANDOFF_DIR=""

HEADER_VERSION="${P3S_HEADER_VERSION:-3}"
OS_VERSION="${P3S_OS_VERSION:-11.0.0}"
OS_PATCH_LEVEL="${P3S_OS_PATCH_LEVEL:-2026-01}"
ROLLBACK_INDEX="${P3S_ROLLBACK_INDEX:-0}"
PARTITION_SIZE="${P3S_PARTITION_SIZE:-67108864}"
CMDLINE="${P3S_CMDLINE:-androidboot.selinux=permissive loop.max_part=7}"
if [ -n "${P3S_AVBTOOL:-}" ]; then
	AVBTOOL="${P3S_AVBTOOL}"
elif command -v avbtool >/dev/null 2>&1; then
	AVBTOOL=$(command -v avbtool)
else
	AVBTOOL="${RESCUE_DIR}/tools/avbtool"
fi

while [ $# -gt 0 ]; do
	case "$1" in
	--outdir) OUTDIR="$2"; shift 2 ;;
	--name)   HANDOFF_NAME="$2"; shift 2 ;;
	--handoff-dir) HANDOFF_DIR="$2"; shift 2 ;;
	-h|--help) sed -n '2,12p' "$0"; exit 0 ;;
	*) echo "unknown argument: $1" >&2; exit 2 ;;
	esac
done

KBUILD="${OUTDIR}/kbuild"
IMAGE="${KBUILD}/arch/arm64/boot/Image"
DTB="${KBUILD}/arch/arm64/boot/dts/exynos/exynos2100-p3s.dtb"
RAMDISK="${OUTDIR}/work/initramfs.cpio.gz"
OUT="${OUTDIR}/boot.img"

for f in "${IMAGE}" "${DTB}" "${RAMDISK}"; do
	if [ ! -s "$f" ]; then
		echo "missing build artifact: $f" >&2
		echo "run p3s-rescue/scripts/build.sh --outdir ${OUTDIR} first" >&2
		exit 1
	fi
done
if [ ! -x "${AVBTOOL}" ]; then
	echo "avbtool not found at ${AVBTOOL} (set P3S_AVBTOOL)" >&2
	exit 1
fi

if [ -s "${STOCK_BOOT}" ]; then
	eval "$(python3 - "${STOCK_BOOT}" <<'PYEOF'
import os, shlex, struct, sys

p = sys.argv[1]
data = open(p, "rb").read(4096)
magic, ksz, rsz, os_ver, hdr_sz, r1, r2, r3, r4, hdr_ver = struct.unpack("<8s9I", data[:44])
assert magic == b"ANDROID!", f"bad magic in {p}"
assert hdr_ver == 3, f"expected header_version 3 in {p}, got {hdr_ver}"
a = (os_ver >> 25) & 0x7f
b = (os_ver >> 18) & 0x7f
c = (os_ver >> 11) & 0x7f
ym = os_ver & 0x7ff
y = 2000 + (ym >> 4)
m = ym & 0xf
cmdline = data[44:44 + 1536].split(b"\0", 1)[0].decode("ascii", "strict")
psize = os.path.getsize(p)
print(f"STOCK_HDR_VER={hdr_ver}")
print(f"STOCK_OS_VER={shlex.quote(f'{a}.{b}.{c}')}")
print(f"STOCK_PATCH={shlex.quote(f'{y:04d}-{m:02d}')}")
print(f"STOCK_PSIZE={psize}")
print(f"STOCK_CMDLINE={shlex.quote(cmdline)}")
PYEOF
)"
	HEADER_VERSION="${STOCK_HDR_VER}"
	OS_VERSION="${STOCK_OS_VER}"
	OS_PATCH_LEVEL="${STOCK_PATCH}"
	PARTITION_SIZE="${STOCK_PSIZE}"
	CMDLINE="${STOCK_CMDLINE}"
fi

mkdir -p "${OUTDIR}"
echo "packaging boot.img (header_version=${HEADER_VERSION}, os=${OS_VERSION}/${OS_PATCH_LEVEL}, size=${PARTITION_SIZE})"
echo "  kernel:   ${IMAGE} ($(stat -c %s "${IMAGE}") bytes)"
echo "  ramdisk:  ${RAMDISK} ($(stat -c %s "${RAMDISK}") bytes)"
echo "  dtb:      ${DTB} (embedded via CONFIG_BUILTIN_DTB)"

mkbootimg \
	--kernel "${IMAGE}" \
	--ramdisk "${RAMDISK}" \
	--cmdline "${CMDLINE}" \
	--os_version "${OS_VERSION}" \
	--os_patch_level "${OS_PATCH_LEVEL}" \
	--header_version "${HEADER_VERSION}" \
	-o "${OUTDIR}/boot-unsigned.img"

# Deterministic salt keeps boot.img byte-identical across repeated builds.
SALT=$(sha256sum "${OUTDIR}/boot-unsigned.img" | cut -d' ' -f1)
if [ -n "${P3S_AVB_KEY:-}" ] && [ -f "${P3S_AVB_KEY}" ]; then
	"${AVBTOOL}" add_hash_footer \
		--image "${OUTDIR}/boot-unsigned.img" \
		--partition_size "${PARTITION_SIZE}" \
		--partition_name boot \
		--algorithm SHA256_RSA4096 \
		--key "${P3S_AVB_KEY}" \
		--salt "${SALT}" \
		--rollback_index "${ROLLBACK_INDEX}"
else
	"${AVBTOOL}" add_hash_footer \
		--image "${OUTDIR}/boot-unsigned.img" \
		--partition_size "${PARTITION_SIZE}" \
		--partition_name boot \
		--algorithm NONE \
		--salt "${SALT}" \
		--rollback_index "${ROLLBACK_INDEX}"
fi

mv -f "${OUTDIR}/boot-unsigned.img" "${OUT}"

"${AVBTOOL}" verify_image --image "${OUT}"
"${AVBTOOL}" info_image --image "${OUT}" > "${OUTDIR}/bootimg-avb-info.txt"

BOOT_SHA256=$(sha256sum "${OUT}" | cut -d' ' -f1)
IMG_SHA256=$(sha256sum "${IMAGE}" | cut -d' ' -f1)
DTB_SHA256=$(sha256sum "${DTB}" | cut -d' ' -f1)
RAMDISK_SHA256=$(sha256sum "${RAMDISK}" | cut -d' ' -f1)

{
	echo "boot.img: ${OUT}"
	echo "  size:           $(stat -c %s "${OUT}") bytes"
	echo "  sha256:         ${BOOT_SHA256}"
	echo "  header_version: ${HEADER_VERSION}"
	echo "  os_version:     ${OS_VERSION}"
	echo "  os_patch_level: ${OS_PATCH_LEVEL}"
	echo "  cmdline:        ${CMDLINE}"
	echo "  rollback_index: ${ROLLBACK_INDEX}"
	echo "  kernel_sha256:  ${IMG_SHA256}"
	echo "  dtb_sha256:     ${DTB_SHA256}"
	echo "  ramdisk_sha256: ${RAMDISK_SHA256}"
} | tee "${OUTDIR}/bootimg-record.txt"

if [ -n "${HANDOFF_NAME}" ] && [ -z "${HANDOFF_DIR}" ]; then
	HANDOFF_DIR="${HANDOFF_ROOT}/${HANDOFF_NAME}"
fi

if [ -n "${HANDOFF_DIR}" ]; then
	mkdir -p "${HANDOFF_DIR}"
	cp -f "${OUT}" "${HANDOFF_DIR}/boot.img"
	(cd "${HANDOFF_DIR}" && sha256sum boot.img > SHA256SUMS)
	GIT_REV=$(git -C "${REPO_DIR}" rev-parse --short HEAD 2>/dev/null || echo unknown)
	cat > "${HANDOFF_DIR}/FLASH-REQUEST.txt" <<EOF
FLASH REQUEST — mb011 (Samsung Galaxy S21 Ultra 5G, SM-G998B, p3s)
Image:      ${HANDOFF_NAME:-$(basename "${HANDOFF_DIR}")}
Git commit: ${GIT_REV}
Partition:  boot ONLY (never touch recovery, vbmeta, dtbo, or vendor_boot)
boot.img:   $(stat -c %s "${HANDOFF_DIR}/boot.img") bytes
SHA-256:    ${BOOT_SHA256}

What is new:
- Minimal Linux 7.3 mainline kernel for Exynos 2100 / p3s (p3s_rescue_defconfig)
- Exynos 2100 pinctrl, ACPM IPC, S2MPS23/S2MPS24 ACPM regulators, pd_hsi0 domain
- exynos2100-p3s.dts (12 GiB memory map, static reserved-memory + ramoops@8f000000,
  simple-framebuffer at 0xfa000000 1440x3200, gpio-keys) embedded via BUILTIN_DTB
  fallback for Android header-v3 boot images
- USB-C DWC3 peripheral + Exynos 2100 USBDRD PHY (0x72c/0x730, ldo10/ldo12/ldo6s)
- Busybox + pubkey-only Dropbear SSH + optional opt-in telnet + sudo-rs initramfs
- Android header-v3 boot.img matching stock boot.img header parameters

What to expect on screen / USB after flashing boot and booting normally:
1. Screen: simpledrm framebuffer console (TER16x32 font) showing kernel boot log
   and p3s-rescue banner + menu.
2. USB: enumerates as 18d1:4ee2 (manufacturer="omnipha", product="p3s rescue"):
   - CDC ACM serial console (/dev/ttyACM0 -> phone /dev/ttyGS0) with kernel + init logs
   - CDC NCM network: host udev assigns 172.16.42.1/24, phone is 172.16.42.2/24
   - SSH access: ssh rescue@172.16.42.2 (or root@172.16.42.2), then sudo -n id
   - Fallback debug: reboot back to TWRP and inspect /sys/fs/pstore/pmsg-ramoops-0
EOF
	echo "hand-off written to ${HANDOFF_DIR}"
fi
