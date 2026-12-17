#!/bin/bash
# SPDX-License-Identifier: GPL-2.0
#
# Host unit tests for p3s-rescue/scripts/flash-boot.sh:
# verifies partition safety guards, Android header validation, pre-flash backup,
# readback verification, dry-run/confirm gates, and automatic rollback on write
# or readback corruption using isolated temporary sysfs/dev fixtures (#244).

set -euo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "$0")" && pwd)
FLASH_SH="${SCRIPT_DIR}/flash-boot.sh"

if [ ! -x "${FLASH_SH}" ]; then
	echo "FAIL: missing executable ${FLASH_SH}" >&2
	exit 1
fi

TMP_ROOT=$(mktemp -d /tmp/p3s-flash-boot-test.XXXXXX)
trap 'rm -rf "${TMP_ROOT}"' EXIT

make_android_img() {
	local path="$1"
	local fill="$2"
	local bytes="$3"
	python3 - "${path}" "${fill}" "${bytes}" <<'PYEOF'
import sys
p, ch, sz = sys.argv[1], sys.argv[2].encode("ascii")[:1], int(sys.argv[3])
buf = b"ANDROID!" + ch * (sz - 8)
with open(p, "wb") as f:
    f.write(buf)
PYEOF
}

setup_fixture() {
	local name="$1"
	local partname="$2"
	local devname="$3"
	local dir="${TMP_ROOT}/${name}"
	mkdir -p "${dir}/dev/block/by-name" "${dir}/sys/class/block/${devname}" "${dir}/backups"
	make_android_img "${dir}/dev/${devname}" "O" 65536
	ln -sfn "../../${devname}" "${dir}/dev/block/by-name/boot"
	cat > "${dir}/sys/class/block/${devname}/uevent" <<EOF
PARTNAME=${partname}
PARTUUID=52444e41-494f-2044-626f-6f7400000000
EOF
	printf '128\n' > "${dir}/sys/class/block/${devname}/size"
	printf '0\n' > "${dir}/sys/class/block/${devname}/ro"
	make_android_img "${dir}/new-boot.img" "N" 32768
	printf '%s\n' "${dir}"
}

# 1. Dry-run succeeds without touching partition or backup dir
F1=$(setup_fixture "f1" "boot" "sda13")
ORIG_SHA=$(sha256sum "${F1}/dev/sda13" | awk '{print $1}')
DRY_OUT=$(P3S_TEST_ALLOW_NONROOT=1 P3S_DEV_DIR="${F1}/dev" P3S_SYSFS_DIR="${F1}/sys" \
	P3S_BOOT_BACKUP_DIR="${F1}/backups" \
	bash "${FLASH_SH}" --image "${F1}/new-boot.img" --dry-run)
printf '%s\n' "${DRY_OUT}" | grep -q 'DRY_RUN_OK:'
if [ "$(sha256sum "${F1}/dev/sda13" | awk '{print $1}')" != "${ORIG_SHA}" ]; then
	echo "FAIL: --dry-run modified boot partition" >&2
	exit 1
fi
if [ -n "$(ls -A "${F1}/backups")" ]; then
	echo "FAIL: --dry-run created backup files" >&2
	exit 1
fi

# 2. Missing --confirm refuses to write
if P3S_TEST_ALLOW_NONROOT=1 P3S_DEV_DIR="${F1}/dev" P3S_SYSFS_DIR="${F1}/sys" \
	P3S_BOOT_BACKUP_DIR="${F1}/backups" \
	bash "${FLASH_SH}" --image "${F1}/new-boot.img" >/dev/null 2>&1; then
	echo "FAIL: missing --confirm should have failed" >&2
	exit 1
fi

# 3. Normal flash backs up full old partition, flashes new image, and verifies readback
NEW_SHA=$(sha256sum "${F1}/new-boot.img" | awk '{print $1}')
FLASH_OUT=$(P3S_TEST_ALLOW_NONROOT=1 P3S_DEV_DIR="${F1}/dev" P3S_SYSFS_DIR="${F1}/sys" \
	P3S_BOOT_BACKUP_DIR="${F1}/backups" \
	bash "${FLASH_SH}" --image "${F1}/new-boot.img" --confirm)
printf '%s\n' "${FLASH_OUT}" | grep -q "FLASH_OK:.*sha256=${NEW_SHA}"
BAK_LINK="${F1}/backups/boot-latest-rollback.img"
if [ ! -L "${BAK_LINK}" ] || [ "$(sha256sum "${BAK_LINK}" | awk '{print $1}')" != "${ORIG_SHA}" ]; then
	echo "FAIL: backup sha256 mismatch" >&2
	exit 1
fi
GOT_HEAD_SHA=$(head -c 32768 "${F1}/dev/sda13" | sha256sum | awk '{print $1}')
if [ "${GOT_HEAD_SHA}" != "${NEW_SHA}" ]; then
	echo "FAIL: flashed image sha256 mismatch" >&2
	exit 1
fi

# 4. Rollback command restores original full partition cleanly
RB_OUT=$(P3S_TEST_ALLOW_NONROOT=1 P3S_DEV_DIR="${F1}/dev" P3S_SYSFS_DIR="${F1}/sys" \
	P3S_BOOT_BACKUP_DIR="${F1}/backups" \
	bash "${FLASH_SH}" --rollback-from "$(readlink -f "${BAK_LINK}")" --confirm)
printf '%s\n' "${RB_OUT}" | grep -q "FLASH_OK:.*sha256=${ORIG_SHA}"
if [ "$(sha256sum "${F1}/dev/sda13" | awk '{print $1}')" != "${ORIG_SHA}" ]; then
	echo "FAIL: manual rollback did not restore original partition" >&2
	exit 1
fi

# 5. Negative controls: refuse non-boot devname (sda15), wrong PARTNAME, non-Android magic, bad sha256
F5=$(setup_fixture "f5" "boot" "sda15")
if P3S_TEST_ALLOW_NONROOT=1 P3S_DEV_DIR="${F5}/dev" P3S_SYSFS_DIR="${F5}/sys" \
	bash "${FLASH_SH}" --image "${F5}/new-boot.img" --dry-run >/dev/null 2>&1; then
	echo "FAIL: accepted sda15 critical partition" >&2
	exit 1
fi

F6=$(setup_fixture "f6" "recovery" "sda13")
if P3S_TEST_ALLOW_NONROOT=1 P3S_DEV_DIR="${F6}/dev" P3S_SYSFS_DIR="${F6}/sys" \
	bash "${FLASH_SH}" --image "${F6}/new-boot.img" --dry-run >/dev/null 2>&1; then
	echo "FAIL: accepted PARTNAME=recovery" >&2
	exit 1
fi

dd if=/dev/zero of="${F1}/bad.img" bs=4096 count=8 status=none
if P3S_TEST_ALLOW_NONROOT=1 P3S_DEV_DIR="${F1}/dev" P3S_SYSFS_DIR="${F1}/sys" \
	bash "${FLASH_SH}" --image "${F1}/bad.img" --dry-run >/dev/null 2>&1; then
	echo "FAIL: accepted non-Android image" >&2
	exit 1
fi

if P3S_TEST_ALLOW_NONROOT=1 P3S_DEV_DIR="${F1}/dev" P3S_SYSFS_DIR="${F1}/sys" \
	bash "${FLASH_SH}" --image "${F1}/new-boot.img" --sha256 "$(printf '0%.0s' {1..64})" --dry-run >/dev/null 2>&1; then
	echo "FAIL: accepted wrong --sha256" >&2
	exit 1
fi

# 6. Automatic rollback triggers and restores original bytes when write fails
F7=$(setup_fixture "f7" "boot" "sda13")
F7_ORIG_SHA=$(sha256sum "${F7}/dev/sda13" | awk '{print $1}')
mkdir -p "${F7}/bin"
REAL_DD=$(command -v dd)
cat > "${F7}/bin/dd" <<EOF
#!/bin/bash
has_in=0
has_out=0
for a in "\$@"; do
	[ "\$a" = "if=${F7}/new-boot.img" ] && has_in=1
	[ "\$a" = "of=${F7}/dev/sda13" ] && has_out=1
done
if [ "\${has_in}" -eq 1 ] && [ "\${has_out}" -eq 1 ]; then
	# Partially corrupt target then fail write to verify automatic rollback
	printf 'CORRUPT!' | "${REAL_DD}" of="${F7}/dev/sda13" bs=8 count=1 conv=notrunc status=none
	exit 5
fi
exec "${REAL_DD}" "\$@"
EOF
chmod +x "${F7}/bin/dd"

set +e
RB_ERR=$(PATH="${F7}/bin:${PATH}" P3S_TEST_ALLOW_NONROOT=1 \
	P3S_DEV_DIR="${F7}/dev" P3S_SYSFS_DIR="${F7}/sys" \
	P3S_BOOT_BACKUP_DIR="${F7}/backups" \
	bash "${FLASH_SH}" --image "${F7}/new-boot.img" --confirm 2>&1)
RB_RC=$?
set -e
if [ "${RB_RC}" -eq 0 ]; then
	echo "FAIL: simulated failed write unexpectedly exited 0" >&2
	exit 1
fi
printf '%s\n' "${RB_ERR}" | grep -q 'ROLLBACK_OK:'
if [ "$(sha256sum "${F7}/dev/sda13" | awk '{print $1}')" != "${F7_ORIG_SHA}" ]; then
	echo "FAIL: automatic rollback did not restore pre-flash partition contents" >&2
	exit 1
fi

echo "PASS: flash-boot.sh unit tests (dry-run, confirm gate, flash+verify, rollback, 4 safety guards, auto-rollback on error)"
