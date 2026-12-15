#!/bin/bash
# SPDX-License-Identifier: GPL-2.0
#
# Host-runnable test and CI verifier for p3s-rescue/scripts/package-bootimg.sh (#177).
#   - Default mode (Class-(a)): stages deterministic stub Image/DTB/initramfs
#     artifacts in a temporary OUTDIR, runs package-bootimg.sh, verifies Android
#     header-v3 fields, 67108864 B size, AVB hash footer, and unpack_bootimg
#     payload round-trip, plus negative controls (wrong header_version, wrong
#     partition_size, corrupted byte). Also checks test-packaged-bootimg-self.sh
#     fails closed when v84b/v83 fixtures are absent.
#   - --verify-outdir DIR: runs strict boot.img verification on a real built
#     OUTDIR (used by kernel-build CI).
#   - --make-ci-initramfs OUT: creates deterministic cpio.gz containing
#     p3s-rescue/initramfs/init with zero external firmware/keys.
#
# Usage:
#   p3s-rescue/scripts/test-package-bootimg.sh [--verify-outdir DIR | --make-ci-initramfs OUT]

set -euo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "$0")" && pwd)
RESCUE_DIR=$(cd -- "${SCRIPT_DIR}/.." && pwd)
PACKAGE_SH="${SCRIPT_DIR}/package-bootimg.sh"
SELF_SH="${SCRIPT_DIR}/test-packaged-bootimg-self.sh"
AVBTOOL="${P3S_AVBTOOL:-${RESCUE_DIR}/tools/avbtool}"

MODE="self"
TARGET_PATH=""

while [ "$#" -gt 0 ]; do
	case "$1" in
	--verify-outdir)
		MODE="verify"
		TARGET_PATH="${2:?missing DIR for --verify-outdir}"
		shift 2
		;;
	--make-ci-initramfs)
		MODE="make-initramfs"
		TARGET_PATH="${2:?missing OUT for --make-ci-initramfs}"
		shift 2
		;;
	-h|--help)
		sed -n '2,18p' "$0"
		exit 0
		;;
	*)
		echo "test-package-bootimg.sh: unknown argument: $1" >&2
		exit 2
		;;
	esac
done

PASS=0
ok()   { PASS=$((PASS + 1)); echo "PASS: $*"; }
fail() { echo "FAIL: $*" >&2; exit 1; }

make_deterministic_initramfs() {
	local out_gz="$1"
	local init_src="${RESCUE_DIR}/initramfs/init"
	[ -s "${init_src}" ] || fail "missing ${init_src}"
	mkdir -p "$(dirname -- "${out_gz}")"
	python3 - "${init_src}" "${out_gz}" <<'PYEOF'
import gzip, os, stat, sys

init_src, out_gz = sys.argv[1:3]
data = open(init_src, "rb").read()


def cpio_entry(ino, mode, nlink, name, payload=b""):
    name_b = name.encode("ascii") + b"\x00"
    hdr = (
        f"070701{ino:08x}{mode:08x}0000000000000000"
        f"{nlink:08x}65000000{len(payload):08x}"
        f"00000000000000000000000000000000{len(name_b):08x}00000000"
    ).encode("ascii")
    rec = hdr + name_b
    pad = (-len(rec)) % 4
    out = rec + (b"\x00" * pad)
    if payload:
        out += payload + (b"\x00" * ((-len(payload)) % 4))
    return out


archive = b"".join([
    cpio_entry(1, stat.S_IFDIR | 0o755, 2, "dev"),
    cpio_entry(2, stat.S_IFDIR | 0o755, 2, "sbin"),
    cpio_entry(3, stat.S_IFREG | 0o755, 1, "init", data),
    cpio_entry(0, 0, 1, "TRAILER!!!"),
])
archive += b"\x00" * ((-len(archive)) % 512)

with open(out_gz, "wb") as raw:
    with gzip.GzipFile(fileobj=raw, mode="wb", mtime=0, compresslevel=9) as gz:
        gz.write(archive)
PYEOF
}

verify_packaged_outdir() {
	local outdir="$1"
	local label="$2"
	local image="${outdir}/kbuild/arch/arm64/boot/Image"
	local dtb="${outdir}/kbuild/arch/arm64/boot/dts/exynos/exynos2100-p3s.dtb"
	local ramdisk="${outdir}/work/initramfs.cpio.gz"
	local bootimg="${outdir}/boot.img"
	local record="${outdir}/bootimg-record.txt"
	local unpack_dir
	unpack_dir=$(mktemp -d /tmp/p3s-pkg-unpack.XXXXXX)
	trap 'rm -rf -- "'"${unpack_dir}"'"; trap - RETURN' RETURN

	for req in "${image}" "${dtb}" "${ramdisk}" "${bootimg}" "${record}"; do
		[ -s "${req}" ] || fail "${label}: missing or empty ${req}"
	done
	for cmd in mkbootimg unpack_bootimg sha256sum python3 stat; do
		command -v "${cmd}" >/dev/null 2>&1 || fail "${label}: missing command ${cmd}"
	done
	[ -x "${AVBTOOL}" ] || fail "${label}: avbtool not executable at ${AVBTOOL}"

	local bsize
	bsize=$(stat -c %s "${bootimg}")
	[ "${bsize}" = "67108864" ] || fail "${label}: boot.img size=${bsize}, expected 67108864"
	ok "${label}: boot.img size is exactly 67108864 bytes"

	python3 - "${bootimg}" "${record}" <<'PYEOF'
import os, re, struct, sys

bootimg, rec_path = sys.argv[1:3]
data = open(bootimg, "rb").read(4096)
magic, ksz, rsz, os_ver, hdr_sz, r1, r2, r3, r4, hdr_ver = struct.unpack("<8s9I", data[:44])
if magic != b"ANDROID!":
    raise SystemExit(f"bad Android boot magic: {magic!r}")
if hdr_ver != 3:
    raise SystemExit(f"expected header_version=3, got {hdr_ver}")
a = (os_ver >> 25) & 0x7F
b = (os_ver >> 18) & 0x7F
c = (os_ver >> 11) & 0x7F
ym = os_ver & 0x7FF
y = 2000 + (ym >> 4)
m = ym & 0xF
os_version = f"{a}.{b}.{c}"
patch = f"{y:04d}-{m:02d}"
cmdline = data[44:44 + 1536].split(b"\x00", 1)[0].decode("ascii", "strict")
if os_version != "11.0.0":
    raise SystemExit(f"expected os_version=11.0.0, got {os_version}")
if patch != "2026-01":
    raise SystemExit(f"expected os_patch_level=2026-01, got {patch}")
if cmdline != "androidboot.selinux=permissive loop.max_part=7":
    raise SystemExit(f"unexpected cmdline: {cmdline!r}")

rec = open(rec_path, "r", encoding="utf-8").read()
for field, exp in [
    ("header_version", "3"),
    ("os_version", "11.0.0"),
    ("os_patch_level", "2026-01"),
    ("cmdline", "androidboot.selinux=permissive loop.max_part=7"),
    ("rollback_index", "0"),
]:
    m_fld = re.search(rf"^\s*{re.escape(field)}:\s+(.+)$", rec, re.MULTILINE)
    if not m_fld or m_fld.group(1).strip() != exp:
        raise SystemExit(f"bootimg-record {field} mismatch: got {m_fld.group(1).strip() if m_fld else None!r}")
PYEOF
	ok "${label}: Android v3 header and bootimg-record.txt fields match"

	"${AVBTOOL}" verify_image --image "${bootimg}" >/dev/null \
		|| fail "${label}: avbtool verify_image failed"
	local avb_info
	avb_info=$("${AVBTOOL}" info_image --image "${bootimg}")
	grep -q 'Rollback Index:[[:space:]]*0$' <<<"${avb_info}" \
		|| fail "${label}: unexpected AVB Rollback Index in avbtool info_image"
	grep -q 'Partition Name:[[:space:]]*boot$' <<<"${avb_info}" \
		|| fail "${label}: unexpected AVB Partition Name in avbtool info_image"
	ok "${label}: AVB footer verified cleanly (rollback_index=0, partition=boot)"

	unpack_bootimg --boot_img "${bootimg}" --out "${unpack_dir}" >"${unpack_dir}/hdr.txt" \
		|| fail "${label}: unpack_bootimg failed"
	grep -q 'boot image header version: 3$' "${unpack_dir}/hdr.txt" \
		|| fail "${label}: unpack_bootimg header version mismatch"
	grep -q 'os version: 11.0.0$' "${unpack_dir}/hdr.txt" \
		|| fail "${label}: unpack_bootimg os version mismatch"
	grep -q 'os patch level: 2026-01$' "${unpack_dir}/hdr.txt" \
		|| fail "${label}: unpack_bootimg os patch level mismatch"
	grep -q 'command line args: androidboot.selinux=permissive loop.max_part=7$' "${unpack_dir}/hdr.txt" \
		|| fail "${label}: unpack_bootimg cmdline mismatch"
	cmp -s "${unpack_dir}/kernel" "${image}" \
		|| fail "${label}: unpacked kernel does not match staged Image"
	cmp -s "${unpack_dir}/ramdisk" "${ramdisk}" \
		|| fail "${label}: unpacked ramdisk does not match staged initramfs.cpio.gz"
	ok "${label}: unpack_bootimg round-trip matches kernel and ramdisk payloads"
}

if [ "${MODE}" = "make-initramfs" ]; then
	make_deterministic_initramfs "${TARGET_PATH}"
	exit 0
fi

[ -x "${PACKAGE_SH}" ] || fail "missing executable ${PACKAGE_SH}"
bash -n "${PACKAGE_SH}"
ok "package-bootimg.sh executable and valid bash syntax"

if [ "${MODE}" = "verify" ]; then
	verify_packaged_outdir "${TARGET_PATH}" "verify-outdir"
	echo "### test-package-bootimg summary: ${PASS} passed, 0 failed"
	exit 0
fi

TMP_ROOT=$(mktemp -d /tmp/p3s-test-package-bootimg.XXXXXX)
trap 'rm -rf "${TMP_ROOT}"' EXIT

stage_stub_outdir() {
	local outdir="$1"
	mkdir -p "${outdir}/kbuild/arch/arm64/boot/dts/exynos" "${outdir}/work"
	python3 - "${outdir}/kbuild/arch/arm64/boot/Image" "${outdir}/kbuild/arch/arm64/boot/dts/exynos/exynos2100-p3s.dtb" <<'PYEOF'
import struct, sys
img_p, dtb_p = sys.argv[1:3]
img = bytearray(4096)
img[0x38:0x3c] = b"ARM\x64"
img[0x100:0x110] = b"P3S-CI-STUB-IMG!"
open(img_p, "wb").write(img)
dtb = struct.pack(">7I", 0xD00DFEED, 28, 28, 28, 28, 17, 16)
open(dtb_p, "wb").write(dtb)
PYEOF
	make_deterministic_initramfs "${outdir}/work/initramfs.cpio.gz"
}

# 1. Positive round-trip with stub Image + DTB + deterministic initramfs
OUT_OK="${TMP_ROOT}/ok"
stage_stub_outdir "${OUT_OK}"
env P3S_OUTDIR="${OUT_OK}" P3S_STOCK_BOOT=/nonexistent P3S_AVBTOOL="${AVBTOOL}" \
	bash "${PACKAGE_SH}" --outdir "${OUT_OK}" >/dev/null
verify_packaged_outdir "${OUT_OK}" "stub_roundtrip"

# 2. Negative control: wrong header_version=2 must fail verification
OUT_V2="${TMP_ROOT}/bad_v2"
stage_stub_outdir "${OUT_V2}"
env P3S_OUTDIR="${OUT_V2}" P3S_STOCK_BOOT=/nonexistent P3S_AVBTOOL="${AVBTOOL}" P3S_HEADER_VERSION=2 \
	bash "${PACKAGE_SH}" --outdir "${OUT_V2}" >/dev/null 2>&1 || true
if [ -s "${OUT_V2}/boot.img" ]; then
	if (verify_packaged_outdir "${OUT_V2}" "neg_v2" >/dev/null 2>&1); then
		fail "negative control expected verify_packaged_outdir to reject header_version=2"
	fi
fi
ok "negative control rejects wrong header_version=2"

# 3. Negative control: wrong partition_size must fail verification
OUT_SZ="${TMP_ROOT}/bad_size"
stage_stub_outdir "${OUT_SZ}"
env P3S_OUTDIR="${OUT_SZ}" P3S_STOCK_BOOT=/nonexistent P3S_AVBTOOL="${AVBTOOL}" P3S_PARTITION_SIZE=33554432 \
	bash "${PACKAGE_SH}" --outdir "${OUT_SZ}" >/dev/null
if (verify_packaged_outdir "${OUT_SZ}" "neg_size" >/dev/null 2>&1); then
	fail "negative control expected verify_packaged_outdir to reject 33554432-byte partition_size"
fi
ok "negative control rejects wrong partition_size=33554432"

# 4. Negative control: tampered payload byte must fail AVB verification
OUT_TAMPER="${TMP_ROOT}/bad_tamper"
cp -a "${OUT_OK}" "${OUT_TAMPER}"
python3 - "${OUT_TAMPER}/boot.img" <<'PYEOF'
import sys
with open(sys.argv[1], "r+b") as fh:
    fh.seek(4096)
    b = fh.read(1)
    fh.seek(4096)
    fh.write(bytes([b[0] ^ 0xFF]))
PYEOF
if (verify_packaged_outdir "${OUT_TAMPER}" "neg_tamper" >/dev/null 2>&1); then
	fail "negative control expected verify_packaged_outdir to reject tampered boot.img"
fi
ok "negative control rejects tampered boot.img via AVB verification"

# 5. Honest self-test guard: test-packaged-bootimg-self.sh must NOT exit 0 without fixtures
if [ -x "${SELF_SH}" ]; then
	if (P3S_DATA_ROOT=/nonexistent P3S_V84B_PKG_DIR=/nonexistent P3S_V83_PKG_DIR=/nonexistent \
		bash "${SELF_SH}" >/dev/null 2>&1); then
		fail "test-packaged-bootimg-self.sh exited 0 without fixtures (dishonest skip)"
	fi
	ok "test-packaged-bootimg-self.sh fails closed when fixtures are absent"
fi

echo "### test-package-bootimg summary: ${PASS} passed, 0 failed"
