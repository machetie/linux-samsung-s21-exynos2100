#!/bin/bash
# SPDX-License-Identifier: GPL-2.0
#
# Host-only packaged boot.img verifier and reference comparator (#60).
# Verifies a packaged boot.img directory strictly from the packaged artifacts
# (never trusting any live build directory): SHA256SUMS, avbtool verify_image,
# size and SHA-256 consistency against build-record.txt and bootimg-record.txt,
# unpack_bootimg kernel/ramdisk extraction, embedded DTB discovery via FDT
# magic (0xd00dfeed) + recorded size + dtb_sha256, panel & audio DT properties,
# unpacked ramdisk /lib/firmware/brcm/ hashes + cirrus/cs35 blob scan, and
# optional ramdisk file-list + .ko module diff against a reference package.
#
# Usage:
#   p3s-rescue/scripts/test-packaged-bootimg.sh [OPTIONS] [PKG_DIR] [REF_DIR]
#
# Options:
#   --pkg-dir DIR               Packaged boot.img directory (e.g. v84b-audio-scaffold-fw)
#   --ref-dir DIR               Optional reference package dir (e.g. v83-panel-mm-fwdevlink)
#   --dtb-profile PROFILE       audio-scaffold (default, strict #98/#99 checks) or panel-only
#   --expected-dtb-offset HEX   Optional sanity check on embedded DTB offset (e.g. 0xd2a300)
#   --strict-ref-diff           Fail if ramdisk file list or .ko module hashes differ from REF_DIR
#   --avbtool PATH              Override avbtool executable
#   -h, --help                  Show this help
#
# Exit codes:
#   0 = All checks passed; emits exactly one line matching ^PKG_RESULT=PASS
#   1 = Any check or stage failed; emits exactly one line matching ^PKG_RESULT=FAIL

set -euo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "$0")" && pwd)
RESCUE_DIR=$(cd -- "${SCRIPT_DIR}/.." && pwd)
if [ -n "${P3S_AVBTOOL:-}" ]; then
	AVBTOOL="${P3S_AVBTOOL}"
elif command -v avbtool >/dev/null 2>&1; then
	AVBTOOL=$(command -v avbtool)
else
	AVBTOOL="${RESCUE_DIR}/tools/avbtool"
fi
PKG_DIR=""
REF_DIR=""
DTB_PROFILE="audio-scaffold"
EXPECTED_DTB_OFFSET=""
STRICT_REF_DIFF=0

HELP_MODE=0
VERDICT_EMITTED=0
ALL_STAGES_DONE=0
CURRENT_STAGE="cli"
FAIL_STAGE=""
FAIL_REASON=""
PASS_SUMMARY=""
TMPDIR_ROOT=""

emit_verdict() {
	local rc=$?
	if [ -n "${TMPDIR_ROOT}" ] && [ -d "${TMPDIR_ROOT}" ]; then
		rm -rf "${TMPDIR_ROOT}"
	fi
	if [ "${HELP_MODE}" -eq 1 ]; then
		exit "${rc}"
	fi
	if [ "${VERDICT_EMITTED}" -ne 0 ]; then
		exit "${rc}"
	fi
	VERDICT_EMITTED=1
	if [ "${rc}" -eq 0 ] && [ "${ALL_STAGES_DONE}" -eq 1 ]; then
		printf 'PKG_RESULT=PASS %s\n' "${PASS_SUMMARY}"
		exit 0
	fi
	local st="${FAIL_STAGE:-${CURRENT_STAGE}}"
	local rs="${FAIL_REASON:-unexpected_error}"
	printf 'PKG_RESULT=FAIL stage=%s reason=%s\n' "${st}" "${rs}"
	if [ "${rc}" -eq 0 ]; then
		exit 1
	fi
	exit "${rc}"
}
trap emit_verdict EXIT

fail_stage() {
	FAIL_STAGE="$1"
	shift
	FAIL_REASON="$*"
	echo "ERROR [${FAIL_STAGE}]: ${FAIL_REASON}" >&2
	exit 1
}

require_arg() {
	if [ "$1" -lt 2 ]; then
		fail_stage "cli" "missing value for $2"
	fi
}

usage() {
	sed -n '2,25p' "$0"
}

while [ $# -gt 0 ]; do
	case "$1" in
	--pkg-dir)             require_arg $# "$1"; PKG_DIR="$2"; shift 2 ;;
	--ref-dir)             require_arg $# "$1"; REF_DIR="$2"; shift 2 ;;
	--dtb-profile)         require_arg $# "$1"; DTB_PROFILE="$2"; shift 2 ;;
	--expected-dtb-offset) require_arg $# "$1"; EXPECTED_DTB_OFFSET="$2"; shift 2 ;;
	--strict-ref-diff)     STRICT_REF_DIFF=1; shift ;;
	--avbtool)             require_arg $# "$1"; AVBTOOL="$2"; shift 2 ;;
	-h|--help)             HELP_MODE=1; usage; exit 0 ;;
	--)                    shift; break ;;
	-*)                    fail_stage "cli" "unknown argument: $1" ;;
	*)
		if [ -z "${PKG_DIR}" ]; then
			PKG_DIR="$1"
		elif [ -z "${REF_DIR}" ]; then
			REF_DIR="$1"
		else
			fail_stage "cli" "unexpected extra positional argument: $1"
		fi
		shift
		;;
	esac
done

while [ $# -gt 0 ]; do
	if [ -z "${PKG_DIR}" ]; then
		PKG_DIR="$1"
	elif [ -z "${REF_DIR}" ]; then
		REF_DIR="$1"
	else
		fail_stage "cli" "unexpected extra positional argument: $1"
	fi
	shift
done

CURRENT_STAGE="preflight"
if [ -z "${PKG_DIR}" ]; then
	fail_stage "preflight" "PKG_DIR is required"
fi
if [ "${DTB_PROFILE}" != "audio-scaffold" ] && [ "${DTB_PROFILE}" != "panel-only" ]; then
	fail_stage "preflight" "invalid --dtb-profile '${DTB_PROFILE}' (expected audio-scaffold or panel-only)"
fi
if [ -n "${EXPECTED_DTB_OFFSET}" ]; then
	if ! printf '%s' "${EXPECTED_DTB_OFFSET}" | grep -qE '^0[xX][0-9a-fA-F]+$'; then
		fail_stage "preflight" "invalid --expected-dtb-offset '${EXPECTED_DTB_OFFSET}' (expected hex 0x...)"
	fi
fi
if [ ! -d "${PKG_DIR}" ]; then
	fail_stage "preflight" "package directory not found: ${PKG_DIR}"
fi
for req in boot.img SHA256SUMS build-record.txt bootimg-record.txt; do
	if [ ! -s "${PKG_DIR}/${req}" ]; then
		fail_stage "preflight" "missing or empty ${req} in ${PKG_DIR}"
	fi
done
if [ -n "${REF_DIR}" ]; then
	if [ ! -d "${REF_DIR}" ] || [ ! -s "${REF_DIR}/boot.img" ]; then
		fail_stage "preflight" "reference boot.img not found in ${REF_DIR}"
	fi
fi

if [ ! -x "${AVBTOOL}" ]; then
	if command -v avbtool >/dev/null 2>&1; then
		AVBTOOL=$(command -v avbtool)
	else
		fail_stage "preflight" "avbtool not executable at ${AVBTOOL}"
	fi
fi
for cmd in unpack_bootimg sha256sum python3 fdtget stat; do
	command -v "${cmd}" >/dev/null 2>&1 || fail_stage "preflight" "missing host tool: ${cmd}"
done

TMPDIR_ROOT=$(mktemp -d /tmp/p3s-pkg-verify.XXXXXX)

# 1. Verify SHA256SUMS covers boot.img and passes sha256sum -c.
CURRENT_STAGE="sha256sums"
if ! grep -qE '^[0-9a-f]{64} [ *]boot\.img$' "${PKG_DIR}/SHA256SUMS"; then
	fail_stage "sha256sums" "SHA256SUMS does not list boot.img"
fi
if ! (cd "${PKG_DIR}" && sha256sum -c SHA256SUMS); then
	fail_stage "sha256sums" "sha256sum -c failed in ${PKG_DIR}"
fi

# 2. Verify AVB hash footer integrity.
CURRENT_STAGE="avb_verify"
if ! "${AVBTOOL}" verify_image --image "${PKG_DIR}/boot.img"; then
	fail_stage "avb_verify" "avbtool verify_image failed for ${PKG_DIR}/boot.img"
fi

# 3. Parse and cross-check build-record.txt, bootimg-record.txt, and boot.img file metrics.
CURRENT_STAGE="records_and_sizes"
RECORDS_ENV="${TMPDIR_ROOT}/records.env"
FW_EXPECT_TSV="${TMPDIR_ROOT}/expected_fw.tsv"
if ! python3 - "${PKG_DIR}/boot.img" "${PKG_DIR}/build-record.txt" "${PKG_DIR}/bootimg-record.txt" \
	"${RECORDS_ENV}" "${FW_EXPECT_TSV}" <<'PYEOF'
import hashlib, os, re, shlex, sys

boot_path, build_rec_path, boot_rec_path, env_out, fw_out = sys.argv[1:6]
build_text = open(build_rec_path, "r", encoding="utf-8").read()
boot_text = open(boot_rec_path, "r", encoding="utf-8").read()

def parse_build_section(label):
    pat = rf"^{re.escape(label)}:\s+\S+\n(?:\s+size:\s+(\d+)\s+bytes\n)\s+sha256:\s+([0-9a-f]{{64}})\b"
    m = re.search(pat, build_text, re.MULTILINE)
    if not m:
        raise ValueError(f"missing {label} size/sha256 in build-record.txt")
    return int(m.group(1)), m.group(2)

img_size, img_sha = parse_build_section("Image")
dtb_size, dtb_sha = parse_build_section("DTB")
rd_size, rd_sha = parse_build_section("initramfs")

fw_entries = []
for m in re.finditer(r"^\s+fw/([^\s:]+):\s+([0-9a-f]{64})\s+\((\d+)\s+bytes\)", build_text, re.MULTILINE):
    fw_entries.append((m.group(1), m.group(2), int(m.group(3))))

def get_boot_field(key, regex):
    m = re.search(rf"^\s*{re.escape(key)}:\s+({regex})\b", boot_text, re.MULTILINE)
    if not m:
        raise ValueError(f"missing {key} in bootimg-record.txt")
    return m.group(1)

boot_rec_size = int(re.search(r"^\s*size:\s+(\d+)\s+bytes\b", boot_text, re.MULTILINE).group(1))
boot_rec_sha = get_boot_field("sha256", r"[0-9a-f]{64}")
rec_k_sha = get_boot_field("kernel_sha256", r"[0-9a-f]{64}")
rec_d_sha = get_boot_field("dtb_sha256", r"[0-9a-f]{64}")
rec_r_sha = get_boot_field("ramdisk_sha256", r"[0-9a-f]{64}")

actual_boot_size = os.path.getsize(boot_path)
actual_boot_sha = hashlib.sha256(open(boot_path, "rb").read()).hexdigest()

if actual_boot_size != boot_rec_size:
    raise ValueError(f"boot.img size mismatch: actual={actual_boot_size} record={boot_rec_size}")
if actual_boot_sha != boot_rec_sha:
    raise ValueError(f"boot.img sha256 mismatch: actual={actual_boot_sha} record={boot_rec_sha}")
if rec_k_sha != img_sha:
    raise ValueError(f"kernel_sha256 mismatch between bootimg-record ({rec_k_sha}) and build-record ({img_sha})")
if rec_d_sha != dtb_sha:
    raise ValueError(f"dtb_sha256 mismatch between bootimg-record ({rec_d_sha}) and build-record ({dtb_sha})")
if rec_r_sha != rd_sha:
    raise ValueError(f"ramdisk_sha256 mismatch between bootimg-record ({rec_r_sha}) and build-record ({rd_sha})")

with open(env_out, "w", encoding="utf-8") as f:
    for k, v in [
        ("BOOT_SIZE", actual_boot_size),
        ("BOOT_SHA256", actual_boot_sha),
        ("REC_KERNEL_SIZE", img_size),
        ("REC_KERNEL_SHA256", rec_k_sha),
        ("REC_DTB_SIZE", dtb_size),
        ("REC_DTB_SHA256", rec_d_sha),
        ("REC_RAMDISK_SIZE", rd_size),
        ("REC_RAMDISK_SHA256", rec_r_sha),
    ]:
        f.write(f"{k}={shlex.quote(str(v))}\n")

with open(fw_out, "w", encoding="utf-8") as f:
    for name, sha, sz in fw_entries:
        f.write(f"{name}\t{sha}\t{sz}\n")
PYEOF
then
	fail_stage "records_and_sizes" "record parsing or boot.img/record consistency mismatch"
fi
# shellcheck source=/dev/null
source "${RECORDS_ENV}"
echo "boot.img verified: size=${BOOT_SIZE} sha256=${BOOT_SHA256}"

# 4. Unpack boot.img strictly from packaged boot.img and verify extracted kernel & ramdisk.
CURRENT_STAGE="unpack_bootimg"
PKG_UNPACK="${TMPDIR_ROOT}/pkg_unpack"
mkdir -p "${PKG_UNPACK}"
if ! unpack_bootimg --boot_img "${PKG_DIR}/boot.img" --out "${PKG_UNPACK}" >/dev/null; then
	fail_stage "unpack_bootimg" "unpack_bootimg failed"
fi
[ -s "${PKG_UNPACK}/kernel" ] || fail_stage "unpack_bootimg" "unpacked kernel missing or empty"
[ -s "${PKG_UNPACK}/ramdisk" ] || fail_stage "unpack_bootimg" "unpacked ramdisk missing or empty"

ACTUAL_K_SIZE=$(stat -c %s "${PKG_UNPACK}/kernel")
ACTUAL_K_SHA=$(sha256sum "${PKG_UNPACK}/kernel" | cut -d' ' -f1)
if [ "${ACTUAL_K_SIZE}" != "${REC_KERNEL_SIZE}" ] || [ "${ACTUAL_K_SHA}" != "${REC_KERNEL_SHA256}" ]; then
	fail_stage "unpack_kernel" "unpacked kernel mismatch (size=${ACTUAL_K_SIZE}/${REC_KERNEL_SIZE} sha=${ACTUAL_K_SHA}/${REC_KERNEL_SHA256})"
fi

ACTUAL_R_SIZE=$(stat -c %s "${PKG_UNPACK}/ramdisk")
ACTUAL_R_SHA=$(sha256sum "${PKG_UNPACK}/ramdisk" | cut -d' ' -f1)
if [ "${ACTUAL_R_SIZE}" != "${REC_RAMDISK_SIZE}" ] || [ "${ACTUAL_R_SHA}" != "${REC_RAMDISK_SHA256}" ]; then
	fail_stage "unpack_ramdisk" "unpacked ramdisk mismatch (size=${ACTUAL_R_SIZE}/${REC_RAMDISK_SIZE} sha=${ACTUAL_R_SHA}/${REC_RAMDISK_SHA256})"
fi
echo "unpacked kernel: size=${ACTUAL_K_SIZE} sha256=${ACTUAL_K_SHA}"
echo "unpacked ramdisk: size=${ACTUAL_R_SIZE} sha256=${ACTUAL_R_SHA}"

# 5. Locate embedded DTB inside unpacked kernel via FDT magic + size + dtb_sha256.
CURRENT_STAGE="locate_embedded_dtb"
EMBEDDED_DTB="${TMPDIR_ROOT}/embedded.dtb"
FOUND_DTB_OFFSET=$(python3 - "${PKG_UNPACK}/kernel" "${REC_DTB_SIZE}" "${REC_DTB_SHA256}" "${EMBEDDED_DTB}" <<'PYEOF'
import hashlib, struct, sys

kernel_path, dtb_size_s, want_sha, out_path = sys.argv[1:5]
dtb_size = int(dtb_size_s)
k = open(kernel_path, "rb").read()
magic = b"\xd0\x0d\xfe\xed"

matches = []
pos = 0
while True:
    off = k.find(magic, pos)
    if off < 0:
        break
    if off + 8 <= len(k):
        _, fdt_totsize = struct.unpack(">II", k[off:off + 8])
        if fdt_totsize == dtb_size and off + dtb_size <= len(k):
            blob = k[off:off + dtb_size]
            if hashlib.sha256(blob).hexdigest() == want_sha:
                matches.append(off)
    pos = off + 4

if len(matches) != 1:
    sys.stderr.write(f"expected 1 matching embedded DTB (size={dtb_size}, sha256={want_sha}), found {len(matches)}: {[hex(x) for x in matches]}\n")
    sys.exit(1)

match_off = matches[0]
with open(out_path, "wb") as f:
    f.write(k[match_off:match_off + dtb_size])
print(f"0x{match_off:x}")
PYEOF
) || fail_stage "locate_embedded_dtb" "embedded DTB not found or sha256/size mismatch against bootimg-record.txt"

EMBED_DTB_SHA=$(sha256sum "${EMBEDDED_DTB}" | cut -d' ' -f1)
EMBED_DTB_SIZE=$(stat -c %s "${EMBEDDED_DTB}")
if [ "${EMBED_DTB_SIZE}" != "${REC_DTB_SIZE}" ] || [ "${EMBED_DTB_SHA}" != "${REC_DTB_SHA256}" ]; then
	fail_stage "locate_embedded_dtb" "extracted embedded DTB verification failed"
fi

if [ -n "${EXPECTED_DTB_OFFSET}" ]; then
	if ! python3 -c "import sys; sys.exit(0 if int(sys.argv[1], 16) == int(sys.argv[2], 16) else 1)" \
		"${FOUND_DTB_OFFSET}" "${EXPECTED_DTB_OFFSET}"; then
		fail_stage "dtb_offset" "embedded DTB offset ${FOUND_DTB_OFFSET} != expected ${EXPECTED_DTB_OFFSET}"
	fi
fi
echo "embedded DTB: offset=${FOUND_DTB_OFFSET} size=${EMBED_DTB_SIZE} sha256=${EMBED_DTB_SHA}"

# 6. Verify panel geometry and (under audio-scaffold profile) audio DT nodes in unpacked DTB.
CURRENT_STAGE="dtb_panel"
FB_PANEL_PHANDLE=$(fdtget "${EMBEDDED_DTB}" /chosen/framebuffer panel 2>/dev/null || true)
PANEL_PHANDLE=$(fdtget "${EMBEDDED_DTB}" /panel phandle 2>/dev/null || true)
PANEL_WIDTH_MM=$(fdtget "${EMBEDDED_DTB}" /panel width-mm 2>/dev/null || true)
PANEL_HEIGHT_MM=$(fdtget "${EMBEDDED_DTB}" /panel height-mm 2>/dev/null || true)

if [ -z "${FB_PANEL_PHANDLE}" ] || [ "${FB_PANEL_PHANDLE}" != "${PANEL_PHANDLE}" ]; then
	fail_stage "dtb_panel" "/chosen/framebuffer panel phandle (${FB_PANEL_PHANDLE}) != /panel (${PANEL_PHANDLE})"
fi
if [ "${PANEL_WIDTH_MM}" != "71" ] || [ "${PANEL_HEIGHT_MM}" != "158" ]; then
	fail_stage "dtb_panel" "panel geometry ${PANEL_WIDTH_MM}x${PANEL_HEIGHT_MM} mm != 71x158 mm"
fi
echo "dtb panel: phandle=${PANEL_PHANDLE} width-mm=${PANEL_WIDTH_MM} height-mm=${PANEL_HEIGHT_MM}"

CURRENT_STAGE="dtb_audio_nodes"
AUDIO_DTB_STATE="skipped_panel_only"
if [ "${DTB_PROFILE}" = "audio-scaffold" ]; then
	UAIF_COMPAT=$(fdtget "${EMBEDDED_DTB}" /soc@0/audio-controller@18c50c20 compatible 2>/dev/null || true)
	UAIF_STATUS=$(fdtget "${EMBEDDED_DTB}" /soc@0/audio-controller@18c50c20 status 2>/dev/null || true)
	if [ "${UAIF_COMPAT}" != "samsung,exynos2100-abox-uaif" ] || [ "${UAIF_STATUS}" != "disabled" ]; then
		fail_stage "dtb_audio_nodes" "abox_uaif2 invalid (compat='${UAIF_COMPAT}' status='${UAIF_STATUS}')"
	fi

	SOUND_COMPAT=$(fdtget "${EMBEDDED_DTB}" /sound compatible 2>/dev/null || true)
	SOUND_STATUS=$(fdtget "${EMBEDDED_DTB}" /sound status 2>/dev/null || true)
	if [ "${SOUND_COMPAT}" != "samsung,exynos2100-p3s-audio" ] || [ "${SOUND_STATUS}" != "disabled" ]; then
		fail_stage "dtb_audio_nodes" "/sound invalid (compat='${SOUND_COMPAT}' status='${SOUND_STATUS}')"
	fi

	AMP40_PATH="/soc@0/usi@11f100c0/i2c@11f10000/cs35l40@40"
	AMP41_PATH="/soc@0/usi@11f100c0/i2c@11f10000/cs35l40@41"
	AMP40_COMPAT=$(fdtget "${EMBEDDED_DTB}" "${AMP40_PATH}" compatible 2>/dev/null || true)
	AMP41_COMPAT=$(fdtget "${EMBEDDED_DTB}" "${AMP41_PATH}" compatible 2>/dev/null || true)
	AMP40_SUBSYS=$(fdtget "${EMBEDDED_DTB}" "${AMP40_PATH}" cirrus,subsystem-id 2>/dev/null || true)
	AMP41_SUBSYS=$(fdtget "${EMBEDDED_DTB}" "${AMP41_PATH}" cirrus,subsystem-id 2>/dev/null || true)
	if [ "${AMP40_COMPAT}" != "cirrus,cs35l40" ] || [ "${AMP41_COMPAT}" != "cirrus,cs35l40" ]; then
		fail_stage "dtb_audio_nodes" "cs35l40 compatible invalid (40='${AMP40_COMPAT}' 41='${AMP41_COMPAT}')"
	fi
	if [ -z "${AMP40_SUBSYS}" ] || [ -z "${AMP41_SUBSYS}" ]; then
		fail_stage "dtb_audio_nodes" "missing cirrus,subsystem-id (40='${AMP40_SUBSYS}' 41='${AMP41_SUBSYS}')"
	fi
	AUDIO_DTB_STATE="uaif2=disabled,sound=disabled,subsys=${AMP40_SUBSYS}/${AMP41_SUBSYS}"
	echo "dtb audio nodes: abox_uaif2=${UAIF_STATUS} /sound=${SOUND_STATUS} cs35l40@40=${AMP40_SUBSYS} cs35l40@41=${AMP41_SUBSYS}"
else
	echo "dtb audio nodes: profile=${DTB_PROFILE} (pre-#98/#99 legacy check)"
fi

# 7. Unpack ramdisk safely (pure Python gzip+cpio reader) & check firmware + .ko modules.
unpack_and_scan_ramdisk() {
	local ramdisk_gz="$1"
	local out_root="$2"
	local list_out="$3"
	local ko_out="$4"
	local fw_out="$5"
	local cirrus_out="$6"

	python3 - "${ramdisk_gz}" "${out_root}" "${list_out}" "${ko_out}" "${fw_out}" "${cirrus_out}" <<'PYEOF'
import gzip, hashlib, os, stat, sys

rd_path, out_root, list_out, ko_out, fw_out, cirrus_out = sys.argv[1:7]
os.makedirs(out_root, exist_ok=True)
data = gzip.decompress(open(rd_path, "rb").read())

pos = 0
entries = []
ko_hashes = {}
brcm_files = []
cirrus_blobs = []
saw_trailer = False

def align4(n):
    return (n + 3) & ~3

while pos + 110 <= len(data):
    hdr = data[pos:pos + 110]
    magic = hdr[:6]
    if magic not in (b"070701", b"070702"):
        raise ValueError(f"unsupported cpio magic {magic!r} at {pos}")
    vals = [int(hdr[6 + i*8:6 + (i+1)*8], 16) for i in range(13)]
    mode = vals[1]
    filesize = vals[6]
    namesize = vals[11]
    name_start = pos + 110
    name_end = name_start + namesize
    if name_end > len(data):
        raise ValueError("truncated cpio name")
    raw_name = data[name_start:name_end].rstrip(b"\x00").decode("utf-8", "strict")
    data_start = pos + align4(110 + namesize)
    data_end = data_start + filesize
    if data_end > len(data):
        raise ValueError(f"truncated cpio payload for {raw_name}")
    payload = data[data_start:data_end]
    pos = data_start + align4(filesize)

    if raw_name == "TRAILER!!!":
        saw_trailer = True
        break

    norm = raw_name.lstrip("./")
    if not norm or norm == ".":
        continue
    if ".." in norm.split("/"):
        raise ValueError(f"unsafe path in cpio: {raw_name}")

    entries.append(norm)
    target = os.path.join(out_root, norm)
    ftype = stat.S_IFMT(mode)

    if ftype == stat.S_IFDIR:
        os.makedirs(target, exist_ok=True)
    elif ftype == stat.S_IFLNK:
        os.makedirs(os.path.dirname(target), exist_ok=True)
        if os.path.lexists(target):
            os.unlink(target)
        os.symlink(payload.rstrip(b"\x00").decode("utf-8", "strict"), target)
    elif ftype == stat.S_IFREG:
        os.makedirs(os.path.dirname(target), exist_ok=True)
        with open(target, "wb") as wf:
            wf.write(payload)
        sha = hashlib.sha256(payload).hexdigest()
        if norm.endswith(".ko"):
            ko_hashes[norm] = sha
        if norm.startswith("lib/firmware/brcm/"):
            brcm_files.append((norm, len(payload), sha))
        low = norm.lower()
        if "cirrus" in low or "cs35" in low:
            cirrus_blobs.append(norm)
    else:
        # Skip device/fifo node creation on unprivileged host, path is still listed.
        low = norm.lower()
        if "cirrus" in low or "cs35" in low:
            cirrus_blobs.append(norm)

if not saw_trailer:
    raise ValueError("cpio archive missing TRAILER!!!")
if not entries:
    raise ValueError("ramdisk cpio archive has 0 entries")

with open(list_out, "w", encoding="utf-8") as f:
    for e in sorted(entries):
        f.write(e + "\n")
with open(ko_out, "w", encoding="utf-8") as f:
    for p in sorted(ko_hashes):
        f.write(f"{p}\t{ko_hashes[p]}\n")
with open(fw_out, "w", encoding="utf-8") as f:
    for p, sz, sha in sorted(brcm_files):
        f.write(f"{p}\t{sz}\t{sha}\n")
with open(cirrus_out, "w", encoding="utf-8") as f:
    for p in sorted(cirrus_blobs):
        f.write(p + "\n")
PYEOF
}

CURRENT_STAGE="ramdisk_firmware"
PKG_RD="${TMPDIR_ROOT}/pkg_rd"
PKG_LIST="${TMPDIR_ROOT}/pkg_files.txt"
PKG_KO="${TMPDIR_ROOT}/pkg_ko.tsv"
PKG_FW="${TMPDIR_ROOT}/pkg_brcm_fw.tsv"
PKG_CIRRUS="${TMPDIR_ROOT}/pkg_cirrus.txt"

if ! unpack_and_scan_ramdisk "${PKG_UNPACK}/ramdisk" "${PKG_RD}" "${PKG_LIST}" "${PKG_KO}" "${PKG_FW}" "${PKG_CIRRUS}"; then
	fail_stage "ramdisk_firmware" "failed to unpack or parse ramdisk cpio"
fi

PKG_TOTAL_FILES=$(wc -l < "${PKG_LIST}")
PKG_TOTAL_KO=$(wc -l < "${PKG_KO}")
if [ "${PKG_TOTAL_FILES}" -eq 0 ] || [ "${PKG_TOTAL_KO}" -eq 0 ]; then
	fail_stage "ramdisk_firmware" "empty ramdisk file list (${PKG_TOTAL_FILES}) or .ko set (${PKG_TOTAL_KO})"
fi

for req_fw in brcmfmac4389-pcie.bin brcmfmac4389-pcie.clm_blob brcmfmac4389-pcie.txt; do
	if [ ! -s "${PKG_RD}/lib/firmware/brcm/${req_fw}" ]; then
		fail_stage "ramdisk_firmware" "missing required ramdisk firmware lib/firmware/brcm/${req_fw}"
	fi
done

if ! python3 - "${PKG_FW}" "${FW_EXPECT_TSV}" "${PKG_RD}" <<'PYEOF'
import hashlib, os, sys

pkg_fw_tsv, expect_fw_tsv, pkg_rd = sys.argv[1:4]
actual = {}
for line in open(pkg_fw_tsv, "r", encoding="utf-8"):
    p, sz, sha = line.rstrip("\n").split("\t")
    actual[p] = (int(sz), sha)
    print(f"ramdisk firmware: {p} size={sz} sha256={sha}")

if os.path.getsize(expect_fw_tsv) > 0:
    for line in open(expect_fw_tsv, "r", encoding="utf-8"):
        name, exp_sha, exp_sz_s = line.rstrip("\n").split("\t")
        key = f"lib/firmware/brcm/{name}"
        if key not in actual:
            sys.stderr.write(f"missing recorded firmware {key} in unpacked ramdisk\n")
            sys.exit(1)
        act_sz, act_sha = actual[key]
        if act_sz != int(exp_sz_s) or act_sha != exp_sha:
            sys.stderr.write(f"firmware mismatch for {key}: actual=({act_sz},{act_sha}) expected=({exp_sz_s},{exp_sha})\n")
            sys.exit(1)
PYEOF
then
	fail_stage "ramdisk_firmware" "ramdisk /lib/firmware/brcm verification failed"
fi

if [ -s "${PKG_CIRRUS}" ]; then
	CIRRUS_LIST=$(tr '\n' ',' < "${PKG_CIRRUS}" | sed 's/,$//')
	echo "ramdisk cirrus_cs35_blobs=${CIRRUS_LIST}"
else
	CIRRUS_LIST="NONE"
	echo "ramdisk cirrus_cs35_blobs=NONE"
fi

# 8. Optional reference boot.img unpack & ramdisk/ko diff.
CURRENT_STAGE="reference_diff"
DIFF_SUMMARY="ref=none"
if [ -n "${REF_DIR}" ]; then
	REF_UNPACK="${TMPDIR_ROOT}/ref_unpack"
	REF_RD="${TMPDIR_ROOT}/ref_rd"
	REF_LIST="${TMPDIR_ROOT}/ref_files.txt"
	REF_KO="${TMPDIR_ROOT}/ref_ko.tsv"
	REF_FW="${TMPDIR_ROOT}/ref_brcm_fw.tsv"
	REF_CIRRUS="${TMPDIR_ROOT}/ref_cirrus.txt"

	mkdir -p "${REF_UNPACK}"
	if ! unpack_bootimg --boot_img "${REF_DIR}/boot.img" --out "${REF_UNPACK}" >/dev/null; then
		fail_stage "reference_diff" "unpack_bootimg failed for reference ${REF_DIR}/boot.img"
	fi
	[ -s "${REF_UNPACK}/ramdisk" ] || fail_stage "reference_diff" "reference unpacked ramdisk missing"

	if ! unpack_and_scan_ramdisk "${REF_UNPACK}/ramdisk" "${REF_RD}" "${REF_LIST}" "${REF_KO}" "${REF_FW}" "${REF_CIRRUS}"; then
		fail_stage "reference_diff" "failed to unpack reference ramdisk"
	fi

	DIFF_SUMMARY_FILE="${TMPDIR_ROOT}/diff_summary.txt"
	if ! python3 - "${PKG_LIST}" "${REF_LIST}" "${PKG_KO}" "${REF_KO}" "${STRICT_REF_DIFF}" "${DIFF_SUMMARY_FILE}" <<'PYEOF'
import sys

pkg_list_p, ref_list_p, pkg_ko_p, ref_ko_p, strict_s, summary_out = sys.argv[1:7]
strict = int(strict_s)

pkg_files = {l.rstrip("\n") for l in open(pkg_list_p, encoding="utf-8") if l.strip()}
ref_files = {l.rstrip("\n") for l in open(ref_list_p, encoding="utf-8") if l.strip()}
only_pkg = sorted(pkg_files - ref_files)
only_ref = sorted(ref_files - pkg_files)

def load_ko(p):
    d = {}
    for l in open(p, encoding="utf-8"):
        k, h = l.rstrip("\n").split("\t")
        d[k] = h
    return d

pkg_ko = load_ko(pkg_ko_p)
ref_ko = load_ko(ref_ko_p)
ko_only_pkg = sorted(set(pkg_ko) - set(ref_ko))
ko_only_ref = sorted(set(ref_ko) - set(pkg_ko))
ko_changed = sorted(k for k in set(pkg_ko) & set(ref_ko) if pkg_ko[k] != ref_ko[k])

files_ident = (not only_pkg and not only_ref)
ko_same_set = (not ko_only_pkg and not ko_only_ref)

print(
    f"ramdisk_file_list_diff: total_pkg={len(pkg_files)} total_ref={len(ref_files)} "
    f"only_in_pkg={len(only_pkg)} only_in_ref={len(only_ref)} status={'IDENTICAL' if files_ident else 'DIFF'}"
)
for x in only_pkg:
    print(f"  +pkg_only: {x}")
for x in only_ref:
    print(f"  -ref_only: {x}")

print(
    f"kernel_modules_diff: total_pkg={len(pkg_ko)} total_ref={len(ref_ko)} "
    f"same_set={ko_same_set} only_in_pkg={len(ko_only_pkg)} only_in_ref={len(ko_only_ref)} "
    f"changed_sha256={len(ko_changed)}"
)
for x in ko_only_pkg:
    print(f"  +ko_pkg_only: {x} ({pkg_ko[x][:12]})")
for x in ko_only_ref:
    print(f"  -ko_ref_only: {x} ({ref_ko[x][:12]})")
for x in ko_changed:
    print(f"  ~ko_changed: {x} pkg={pkg_ko[x][:12]} ref={ref_ko[x][:12]}")

with open(summary_out, "w", encoding="utf-8") as sf:
    sf.write(
        f"rd_diff={len(only_pkg)}/{len(only_ref)} "
        f"ko_diff={len(ko_only_pkg)}/{len(ko_only_ref)}/chg{len(ko_changed)}"
    )

if strict and (not files_ident or not ko_same_set or ko_changed):
    sys.exit(1)
PYEOF
	then
		fail_stage "reference_diff" "strict reference diff check failed"
	fi
	DIFF_SUMMARY=$(cat "${DIFF_SUMMARY_FILE}")
fi

PASS_SUMMARY="pkg=$(basename "${PKG_DIR}") dtb_offset=${FOUND_DTB_OFFSET} profile=${DTB_PROFILE} ${AUDIO_DTB_STATE} panel=${PANEL_WIDTH_MM}x${PANEL_HEIGHT_MM} rd_files=${PKG_TOTAL_FILES} ko=${PKG_TOTAL_KO} cirrus=${CIRRUS_LIST} ${DIFF_SUMMARY}"
ALL_STAGES_DONE=1
