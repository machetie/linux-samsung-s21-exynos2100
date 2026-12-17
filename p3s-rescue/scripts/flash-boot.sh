#!/bin/bash
# SPDX-License-Identifier: GPL-2.0
#
# Safely flash an Android boot.img (or rollback backup) ONLY to the GPT 'boot'
# partition (/dev/block/by-name/boot -> PARTNAME=boot), saving a verified
# full-partition backup beforehand and automatically rolling back if write or
# post-write SHA-256 verification fails (#244). Never reboots or powers off.
#
# Usage:
#   sudo p3s-rescue/scripts/flash-boot.sh --image PATH [--backup-dir DIR] \
#       [--sha256 HEX] [--confirm] [--dry-run]
#   sudo p3s-rescue/scripts/flash-boot.sh --rollback-from PATH [--confirm]

set -euo pipefail

IMAGE=""
ROLLBACK_FROM=""
BACKUP_DIR="${P3S_BOOT_BACKUP_DIR:-/var/tmp/p3s/boot-backups}"
EXPECT_SHA256=""
CONFIRM=0
DRY_RUN=0

while [ $# -gt 0 ]; do
	case "$1" in
	--image) IMAGE="$2"; shift 2 ;;
	--rollback-from) ROLLBACK_FROM="$2"; shift 2 ;;
	--backup-dir) BACKUP_DIR="$2"; shift 2 ;;
	--sha256) EXPECT_SHA256="$2"; shift 2 ;;
	--confirm) CONFIRM=1; shift ;;
	--dry-run) DRY_RUN=1; shift ;;
	-h|--help) sed -n '2,12p' "$0"; exit 0 ;;
	*) echo "FAIL: unknown argument: $1" >&2; exit 2 ;;
	esac
done

if [ -n "${IMAGE}" ] && [ -n "${ROLLBACK_FROM}" ]; then
	echo "FAIL: pass either --image or --rollback-from, not both" >&2
	exit 2
fi
SRC="${IMAGE:-${ROLLBACK_FROM}}"
if [ -z "${SRC}" ]; then
	echo "FAIL: missing --image or --rollback-from" >&2
	exit 2
fi

if [ "${P3S_TEST_ALLOW_NONROOT:-0}" != "1" ] && [ "${DRY_RUN}" -ne 1 ] && [ "$(id -u)" -ne 0 ]; then
	echo "FAIL: must run as root (or pass --dry-run)" >&2
	exit 1
fi

DEVFS="${P3S_DEV_DIR:-/dev}"
SYSFS="${P3S_SYSFS_DIR:-/sys}"
TARGET="${DEVFS}/block/by-name/boot"

if [ ! -L "${TARGET}" ] || [ ! -e "${TARGET}" ]; then
	echo "FAIL: boot by-name symlink missing: ${TARGET}" >&2
	exit 1
fi

REAL_DEV=$(readlink -f "${TARGET}")
if [ -z "${REAL_DEV}" ] || [ ! -e "${REAL_DEV}" ]; then
	echo "FAIL: cannot resolve boot target: ${TARGET}" >&2
	exit 1
fi

DEVNAME=$(basename "${REAL_DEV}")
case "${DEVNAME}" in
	sda11|sda14|sda15|dtbo|vendor_boot|recovery|vbmeta|userdata)
		echo "FAIL: refusing non-boot critical partition '${DEVNAME}'" >&2
		exit 1
		;;
esac

UEVENT="${SYSFS}/class/block/${DEVNAME}/uevent"
if [ ! -f "${UEVENT}" ]; then
	echo "FAIL: missing sysfs uevent: ${UEVENT}" >&2
	exit 1
fi

PARTNAME=""
PARTUUID=""
while IFS='=' read -r k v || [ -n "${k}" ]; do
	case "${k}" in
	PARTNAME) PARTNAME="${v}" ;;
	PARTUUID) PARTUUID="${v}" ;;
	esac
done < "${UEVENT}"

if [ "${PARTNAME}" != "boot" ]; then
	echo "FAIL: refusing PARTNAME='${PARTNAME}' (must be strictly 'boot')" >&2
	exit 1
fi
if [ -z "${PARTUUID}" ]; then
	echo "FAIL: refusing '${DEVNAME}' with empty GPT PARTUUID" >&2
	exit 1
fi

RO_FILE="${SYSFS}/class/block/${DEVNAME}/ro"
if [ -f "${RO_FILE}" ] && [ "$(cat "${RO_FILE}")" != "0" ]; then
	echo "FAIL: target partition '${DEVNAME}' is read-only" >&2
	exit 1
fi

SIZE_FILE="${SYSFS}/class/block/${DEVNAME}/size"
if [ -f "${SIZE_FILE}" ]; then
	PART_SECTORS=$(cat "${SIZE_FILE}")
	PART_BYTES=$((PART_SECTORS * 512))
elif command -v blockdev >/dev/null 2>&1 && blockdev --getsize64 "${REAL_DEV}" >/dev/null 2>&1; then
	PART_BYTES=$(blockdev --getsize64 "${REAL_DEV}")
else
	PART_BYTES=$(stat -L -c %s "${REAL_DEV}")
fi

if [ "${PART_BYTES}" -le 0 ] || [ $((PART_BYTES % 4096)) -ne 0 ]; then
	echo "FAIL: invalid boot partition size ${PART_BYTES} B" >&2
	exit 1
fi

if [ ! -f "${SRC}" ] || [ ! -r "${SRC}" ]; then
	echo "FAIL: image not found or unreadable: ${SRC}" >&2
	exit 1
fi

IMG_BYTES=$(stat -c %s "${SRC}")
if [ "${IMG_BYTES}" -le 0 ] || [ $((IMG_BYTES % 4096)) -ne 0 ]; then
	echo "FAIL: image size (${IMG_BYTES} B) must be >0 and 4096-byte aligned" >&2
	exit 1
fi
if [ "${IMG_BYTES}" -gt "${PART_BYTES}" ]; then
	echo "FAIL: image (${IMG_BYTES} B) exceeds boot partition (${PART_BYTES} B)" >&2
	exit 1
fi

# Verify Android boot image magic ("ANDROID!" = 414e44524f494421)
MAGIC_HEX=$(dd if="${SRC}" bs=8 count=1 status=none | od -An -tx1 | tr -d ' \n')
if [ "${MAGIC_HEX}" != "414e44524f494421" ]; then
	echo "FAIL: ${SRC} is missing Android boot header magic (got 0x${MAGIC_HEX})" >&2
	exit 1
fi

IMG_SHA=$(sha256sum "${SRC}" | awk '{print $1}' | tr '[:upper:]' '[:lower:]')
if [ -n "${EXPECT_SHA256}" ]; then
	EXPECT_SHA256=$(printf '%s' "${EXPECT_SHA256}" | tr '[:upper:]' '[:lower:]')
	if [ "${IMG_SHA}" != "${EXPECT_SHA256}" ]; then
		echo "FAIL: image sha256 ${IMG_SHA} != expected ${EXPECT_SHA256}" >&2
		exit 1
	fi
elif [ -f "${SRC}.sha256" ]; then
	FILE_SHA=$(awk '{print $1}' "${SRC}.sha256" | tr '[:upper:]' '[:lower:]')
	if [ "${IMG_SHA}" != "${FILE_SHA}" ]; then
		echo "FAIL: image sha256 ${IMG_SHA} != ${SRC}.sha256 (${FILE_SHA})" >&2
		exit 1
	fi
fi

TS=$(date -u +%Y%m%dT%H%M%SZ)
BACKUP_FILE="${BACKUP_DIR}/boot-pre-${TS}.img"
if [ -e "${BACKUP_FILE}" ]; then
	n=1
	while [ -e "${BACKUP_DIR}/boot-pre-${TS}.${n}.img" ]; do
		n=$((n + 1))
	done
	BACKUP_FILE="${BACKUP_DIR}/boot-pre-${TS}.${n}.img"
fi

echo "target=${REAL_DEV} devname=${DEVNAME} partname=${PARTNAME} partuuid=${PARTUUID} part_bytes=${PART_BYTES}"
echo "source=${SRC} img_bytes=${IMG_BYTES} img_sha256=${IMG_SHA}"
echo "backup=${BACKUP_FILE}"

if [ "${DRY_RUN}" -eq 1 ]; then
	echo "DRY_RUN_OK: validated boot partition and image; nothing written"
	exit 0
fi

if [ "${CONFIRM}" -ne 1 ]; then
	echo "FAIL: pass --confirm to back up and write boot partition '${REAL_DEV}'" >&2
	exit 2
fi

mkdir -p "${BACKUP_DIR}"
PART_4K=$((PART_BYTES / 4096))
IMG_4K=$((IMG_BYTES / 4096))

echo "Backing up current boot partition (${PART_BYTES} B) to ${BACKUP_FILE}..."
dd if="${REAL_DEV}" of="${BACKUP_FILE}" bs=4096 count="${PART_4K}" iflag=fullblock status=none
sync "${BACKUP_FILE}" 2>/dev/null || sync
BACKUP_SIZE=$(stat -c %s "${BACKUP_FILE}")
if [ "${BACKUP_SIZE}" -ne "${PART_BYTES}" ]; then
	echo "FAIL: backup size ${BACKUP_SIZE} != expected ${PART_BYTES}" >&2
	exit 1
fi
BACKUP_SHA=$(sha256sum "${BACKUP_FILE}" | awk '{print $1}' | tr '[:upper:]' '[:lower:]')
printf '%s  %s\n' "${BACKUP_SHA}" "$(basename "${BACKUP_FILE}")" > "${BACKUP_FILE}.sha256"
ln -sfn "$(basename "${BACKUP_FILE}")" "${BACKUP_DIR}/boot-latest-rollback.img"
echo "BACKUP_OK: sha256=${BACKUP_SHA}"

rollback_boot() {
	local reason="$1"
	echo "ERROR: ${reason}; initiating automatic rollback from ${BACKUP_FILE}..." >&2
	if ! dd if="${BACKUP_FILE}" of="${REAL_DEV}" bs=4M conv=fsync,notrunc status=none; then
		echo "CRITICAL: automatic rollback write failed! Re-run manually: $0 --rollback-from ${BACKUP_FILE} --confirm" >&2
		return 1
	fi
	sync
	local rb_sha
	rb_sha=$(dd if="${REAL_DEV}" bs=4096 count="${PART_4K}" iflag=fullblock status=none | sha256sum | awk '{print $1}' | tr '[:upper:]' '[:lower:]')
	if [ "${rb_sha}" != "${BACKUP_SHA}" ]; then
		echo "CRITICAL: rollback readback mismatch (${rb_sha} != ${BACKUP_SHA})" >&2
		return 1
	fi
	echo "ROLLBACK_OK: restored ${REAL_DEV} to pre-flash backup (sha256=${BACKUP_SHA})" >&2
	return 0
}

echo "Writing ${SRC} (${IMG_BYTES} B) to ${REAL_DEV} ONLY..."
if ! dd if="${SRC}" of="${REAL_DEV}" bs=4M conv=fsync,notrunc status=none; then
	rollback_boot "dd write to ${REAL_DEV} failed" || true
	exit 1
fi
sync

READBACK_SHA=$(dd if="${REAL_DEV}" bs=4096 count="${IMG_4K}" iflag=fullblock status=none | sha256sum | awk '{print $1}' | tr '[:upper:]' '[:lower:]')
if [ "${READBACK_SHA}" != "${IMG_SHA}" ]; then
	rollback_boot "post-write readback sha256 mismatch (${READBACK_SHA} != ${IMG_SHA})" || true
	exit 1
fi

echo "FLASH_OK: device=${REAL_DEV} sha256=${READBACK_SHA} backup=${BACKUP_FILE}"
echo "MANUAL_ROLLBACK: sudo $0 --rollback-from ${BACKUP_FILE} --confirm"
echo "NO_REBOOT: partition updated only; reboot/poweroff not executed"
