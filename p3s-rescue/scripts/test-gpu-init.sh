#!/bin/bash
# SPDX-License-Identifier: GPL-2.0
#
# Host-side test and fault-injection harness for p3s-gpu-init and
# /usr/lib/p3s-gpu.sh (post-USB-SSH Exynos2100 Mali-G78 Panfrost stages 1..4).
#
# Exercises the shipped script/library (from unpacked initramfs when available,
# otherwise the source tree) against fake sysfs trees:
#   1. Positive (direct sysfs write, writer unset): 0 -> 4 sequential advance
#   2. Positive (stateful kernel-contract writer): strict 1..4 step order
#   3. Positive (partial resume): 2 -> 4 + DRM renderD128 detection + --status
#   4. Idempotence (already completed): stage=4 -> 0 writes, rc=0
#   5. Negative control: missing GPU device directory -> rc=2, status=missing
#   6. Negative controls: missing stage file and read-only stage (0444) -> rc=3
#   7. Negative control: stage 2 write failure -> stops at 1, never tries 3..4
#   8. Negative control: stage 2 readback mismatch -> stops at 1, never tries 3..4
#   9. Negative controls: invalid current stage (9) & invalid target (5, 0)
#  10. Timeout bound & /init ordering check (USB/SSH + UFS strictly before GPU, RESCUE_GPU_AUTO=0)
#
# Limitations (host-only; cannot be observed without physical p3s hardware):
#   - Does not exercise real Exynos2100 Mali-G78 (0x18500000) hardware registers,
#     PD_EMBEDDED_G3D, vdd_g3d, clk_g3d, or ACE-Lite coherency.
#   - Does not prove panfrost soft-reset, IRQ delivery, or /dev/dri/renderD128
#     Mesa GLES2 rendering on mb011.
#   - Userspace timeout(1) cannot unblock an uninterruptible D-state kernel hang
#     inside sysfs stage_store().
#
# Usage: p3s-rescue/scripts/test-gpu-init.sh [OUTDIR]

set -uo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "$0")" && pwd)
RESCUE_DIR=$(cd -- "${SCRIPT_DIR}/.." && pwd)
OUTDIR="${1:-${P3S_OUTDIR:-/tmp/p3s-out}}"
UNPACK="${OUTDIR}/verify-gpu-root"
INITRAMFS="${OUTDIR}/work/initramfs.cpio.gz"

PASS=0
FAIL=0
ok()  { echo "PASS: $*"; PASS=$((PASS+1)); }
bad() { echo "FAIL: $*"; FAIL=$((FAIL+1)); }

CLEANUP_UNPACK=0
if [ -s "${INITRAMFS}" ] && [ ! -d "${UNPACK}" ]; then
	mkdir -p "${UNPACK}"
	(cd "${UNPACK}" && gzip -dc "${INITRAMFS}" | cpio -idm --no-absolute-filenames >/dev/null 2>&1)
	CLEANUP_UNPACK=1
fi

if [ -s "${UNPACK}/usr/sbin/p3s-gpu-init" ] && [ -s "${UNPACK}/usr/lib/p3s-gpu.sh" ]; then
	GPU_INIT_BIN="${UNPACK}/usr/sbin/p3s-gpu-init"
	GPU_LIB="${UNPACK}/usr/lib/p3s-gpu.sh"
	INIT_SCRIPT="${UNPACK}/init"
	RESCUE_CONF="${UNPACK}/etc/rescue.conf"
	echo "### testing shipped p3s-gpu-init from unpacked initramfs"
else
	GPU_INIT_BIN="${RESCUE_DIR}/initramfs/usr/sbin/p3s-gpu-init"
	GPU_LIB="${RESCUE_DIR}/initramfs/usr/lib/p3s-gpu.sh"
	INIT_SCRIPT="${RESCUE_DIR}/initramfs/init"
	RESCUE_CONF="${RESCUE_DIR}/initramfs/etc/rescue.conf"
	echo "### testing source tree p3s-gpu-init"
fi

for req in "${GPU_INIT_BIN}" "${GPU_LIB}" "${INIT_SCRIPT}" "${RESCUE_CONF}"; do
	if [ ! -f "${req}" ]; then
		echo "FAIL: missing required file: ${req}" >&2
		[ "${CLEANUP_UNPACK}" -eq 1 ] && rm -rf "${UNPACK}"
		exit 1
	fi
done

TEST_TMP=$(mktemp -d "/tmp/p3s-test-gpu-init.XXXXXX")
cleanup() {
	rm -rf "${TEST_TMP}"
	[ "${CLEANUP_UNPACK}" -eq 1 ] && rm -rf "${UNPACK}"
}
trap cleanup EXIT

MOCK_WRITER="${TEST_TMP}/mock-stage-writer"
cat > "${MOCK_WRITER}" <<'EOF'
#!/bin/sh
set -u
target="$1"
stage_file="$2"
dev_dir="${stage_file%/*}"
status_file="${dev_dir}/status"

[ -n "${MOCK_TRACE_FILE:-}" ] && echo "${target}" >> "${MOCK_TRACE_FILE}"

if [ "${MOCK_SLEEP_STAGE:-}" = "${target}" ]; then
	sleep "${MOCK_SLEEP_SECS:-3}"
fi

cur=$(tr -d ' \t\r\n' < "${stage_file}" 2>/dev/null || true)
case "${cur}" in
	[0-4]) ;;
	*) exit 1 ;;
esac

if [ "${target}" = "${cur}" ]; then
	exit 0
fi

expected=$((cur + 1))
if [ "${target}" != "${expected}" ]; then
	echo "mock-kernel: stage jump ${cur} -> ${target} rejected (-EINVAL)" >&2
	exit 1
fi

if [ "${MOCK_FAIL_WRITE_STAGE:-}" = "${target}" ]; then
	echo "mock-kernel: stage ${target} failed (-EIO)" >&2
	exit 1
fi

if [ "${MOCK_FAIL_READBACK_STAGE:-}" = "${target}" ]; then
	exit 0
fi

printf '%s\n' "${target}" > "${stage_file}"
if [ "${target}" -ge 2 ]; then
	drm_reg=0
	[ "${target}" -ge 4 ] && drm_reg=1
	printf 'stage=%s iomem=1 gpu_id=0x9202 rev=0x10 shader=0x7777 l2=0x11 coherency=0 drm=%s\n' \
		"${target}" "${drm_reg}" > "${status_file}"
else
	printf 'stage=%s iomem=1 gpu_id=n/a rev=n/a shader=n/a l2=n/a coherency=n/a drm=0\n' \
		"${target}" > "${status_file}"
fi
EOF
chmod 0755 "${MOCK_WRITER}"

setup_env() {
	local d="$1" stage_val="${2:-0}"
	rm -rf "${d}"
	mkdir -p "${d}/sys/gpu" "${d}/dev/dri" "${d}/run"
	printf '%s\n' "${stage_val}" > "${d}/sys/gpu/stage"
	printf 'stage=%s iomem=0 gpu_id=n/a rev=n/a shader=n/a l2=n/a coherency=n/a drm=0\n' "${stage_val}" > "${d}/sys/gpu/status"
	: > "${d}/dev/dri/card0"
}

run_init() {
	local d="$1"
	shift
	P3S_GPU_LIB="${GPU_LIB}" \
	P3S_GPU_DEV="${d}/sys/gpu" \
	P3S_GPU_STATE_FILE="${d}/run/p3s-gpu.status" \
	P3S_DRM_DIR="${d}/dev/dri" \
	P3S_GPU_LOG="${d}/gpu.log" \
	sh "${GPU_INIT_BIN}" "$@"
}

# 1. Direct sysfs write (P3S_GPU_STAGE_WRITER unset)
c1="${TEST_TMP}/c1"
setup_env "${c1}" 0
run_init "${c1}" --target 4
rc=$?
if [ "${rc}" -eq 0 ] \
   && [ "$(tr -d '\r\n' < "${c1}/sys/gpu/stage")" = "4" ] \
   && grep -q '^status=ok$' "${c1}/run/p3s-gpu.status" \
   && grep -q '^stage=4$' "${c1}/run/p3s-gpu.status" \
   && grep -q '^reason=activated$' "${c1}/run/p3s-gpu.status"; then
	ok "case 1 (positive): direct sysfs write 0 -> 4 succeeds and writes status=ok"
else
	bad "case 1 failed (rc=${rc})"
fi

# 2. Strict sequential 1..4 order via stateful mock writer
c2="${TEST_TMP}/c2"
setup_env "${c2}" 0
MOCK_TRACE_FILE="${c2}/trace.log" P3S_GPU_STAGE_WRITER="${MOCK_WRITER}" run_init "${c2}" --target 4
rc=$?
if [ "${rc}" -eq 0 ] \
   && [ "$(tr '\n' ',' < "${c2}/trace.log")" = "1,2,3,4," ] \
   && [ "$(tr -d '\r\n' < "${c2}/sys/gpu/stage")" = "4" ]; then
	ok "case 2 (positive): strict sequential 1,2,3,4 order enforced"
else
	bad "case 2 failed (rc=${rc}, trace=$(cat "${c2}/trace.log" 2>/dev/null || true))"
fi

# 3. Partial resume 2 -> 4 + renderD128 detection + --status
c3="${TEST_TMP}/c3"
setup_env "${c3}" 2
: > "${c3}/dev/dri/renderD128"
MOCK_TRACE_FILE="${c3}/trace.log" P3S_GPU_STAGE_WRITER="${MOCK_WRITER}" run_init "${c3}" --target 4
rc=$?
st_out=$(run_init "${c3}" --status 2>&1)
st_rc=$?
if [ "${rc}" -eq 0 ] \
   && [ "${st_rc}" -eq 0 ] \
   && [ "$(tr '\n' ',' < "${c3}/trace.log")" = "3,4," ] \
   && printf '%s\n' "${st_out}" | grep -q 'stage=4' \
   && printf '%s\n' "${st_out}" | grep -q 'gpu_id=0x9202' \
   && printf '%s\n' "${st_out}" | grep -q 'renderD128=present'; then
	ok "case 3 (positive): partial resume 2 -> 4 and --status report gpu_id=0x9202 + renderD128=present"
else
	bad "case 3 failed (rc=${rc}, st_rc=${st_rc}): ${st_out}"
fi

# 4. Idempotence when already at stage 4
c4="${TEST_TMP}/c4"
setup_env "${c4}" 4
MOCK_TRACE_FILE="${c4}/trace.log" P3S_GPU_STAGE_WRITER="${MOCK_WRITER}" run_init "${c4}" --target 4
rc=$?
if [ "${rc}" -eq 0 ] \
   && [ ! -s "${c4}/trace.log" ] \
   && grep -q '^reason=already-active$' "${c4}/run/p3s-gpu.status"; then
	ok "case 4 (idempotence): stage=4 performs 0 writes and returns 0"
else
	bad "case 4 failed (rc=${rc})"
fi

# 5. Missing device dir
c5="${TEST_TMP}/c5"
setup_env "${c5}" 0
rm -rf "${c5}/sys/gpu"
run_init "${c5}" --target 4
rc=$?
if [ "${rc}" -eq 2 ] && grep -q '^status=missing$' "${c5}/run/p3s-gpu.status"; then
	ok "case 5 (negative control): missing GPU device returns rc=2 and status=missing"
else
	bad "case 5 failed (rc=${rc})"
fi

# 6. Missing / read-only stage file
c6a="${TEST_TMP}/c6a"
setup_env "${c6a}" 0
rm -f "${c6a}/sys/gpu/stage"
run_init "${c6a}" --target 4
rc6a=$?
c6b="${TEST_TMP}/c6b"
setup_env "${c6b}" 0
chmod 0444 "${c6b}/sys/gpu/stage"
run_init "${c6b}" --target 4
rc6b=$?
if [ "${rc6a}" -eq 3 ] && [ "${rc6b}" -eq 3 ]; then
	ok "case 6 (negative control): missing and 0444 stage files return rc=3"
else
	bad "case 6 failed (rc6a=${rc6a}, rc6b=${rc6b})"
fi

# 7. Stage 2 write failure stops at 1
c7="${TEST_TMP}/c7"
setup_env "${c7}" 0
MOCK_FAIL_WRITE_STAGE=2 MOCK_TRACE_FILE="${c7}/trace.log" P3S_GPU_STAGE_WRITER="${MOCK_WRITER}" run_init "${c7}" --target 4
rc=$?
if [ "${rc}" -eq 5 ] \
   && [ "$(tr -d '\r\n' < "${c7}/sys/gpu/stage")" = "1" ] \
   && [ "$(tr '\n' ',' < "${c7}/trace.log")" = "1,2," ] \
   && grep -q '^failed_stage=2$' "${c7}/run/p3s-gpu.status"; then
	ok "case 7 (negative control): stage 2 write failure stops at stage 1 (never tries 3..4)"
else
	bad "case 7 failed (rc=${rc})"
fi

# 8. Stage 2 readback mismatch stops at 1
c8="${TEST_TMP}/c8"
setup_env "${c8}" 0
MOCK_FAIL_READBACK_STAGE=2 MOCK_TRACE_FILE="${c8}/trace.log" P3S_GPU_STAGE_WRITER="${MOCK_WRITER}" run_init "${c8}" --target 4
rc=$?
if [ "${rc}" -eq 6 ] \
   && [ "$(tr -d '\r\n' < "${c8}/sys/gpu/stage")" = "1" ] \
   && grep -q '^reason=readback-mismatch$' "${c8}/run/p3s-gpu.status"; then
	ok "case 8 (negative control): stage 2 readback mismatch stops at stage 1"
else
	bad "case 8 failed (rc=${rc})"
fi

# 9. Invalid current stage & invalid target
c9="${TEST_TMP}/c9"
setup_env "${c9}" 9
run_init "${c9}" --target 4
rc9a=$?
setup_env "${c9}" 0
run_init "${c9}" --target 5
rc9b=$?
run_init "${c9}" --target 0
rc9c=$?
if [ "${rc9a}" -eq 4 ] && [ "${rc9b}" -eq 1 ] && [ "${rc9c}" -eq 1 ]; then
	ok "case 9 (negative control): invalid stage=9 (rc=4) and invalid targets 5/0 (rc=1) rejected"
else
	bad "case 9 failed (rc9a=${rc9a}, rc9b=${rc9b}, rc9c=${rc9c})"
fi

# 10. Timeout bound & /init ordering + RESCUE_GPU_AUTO=0 default
c10="${TEST_TMP}/c10"
setup_env "${c10}" 0
timeout 1 env MOCK_SLEEP_STAGE=2 MOCK_SLEEP_SECS=5 P3S_GPU_STAGE_WRITER="${MOCK_WRITER}" \
	P3S_GPU_LIB="${GPU_LIB}" P3S_GPU_DEV="${c10}/sys/gpu" P3S_GPU_STATE_FILE="${c10}/run/p3s-gpu.status" \
	P3S_DRM_DIR="${c10}/dev/dri" P3S_GPU_LOG="${c10}/gpu.log" sh "${GPU_INIT_BIN}" --target 4 >/dev/null 2>&1
rc10=$?
if [ "${rc10}" -eq 124 ] || [ "${rc10}" -eq 137 ]; then
	ok "case 10a: timeout(1) bounds hung stage write cleanly (rc=${rc10})"
else
	bad "case 10a failed: expected timeout 124/137, got ${rc10}"
fi

if grep -q '^RESCUE_GPU_AUTO="0"$' "${RESCUE_CONF}" \
   && python3 - "${INIT_SCRIPT}" <<'PYEOF'
import sys
s = open(sys.argv[1]).read()
main = s.split('if [ "${P3S_INIT_SOURCE_ONLY:-0}" = "1" ]; then', 1)[1]
i_drop = main.index("start_dropbear")
i_acm = main.index("spawn_acm_shell")
i_ufs = main.index("load_ufs_modules")
i_menu = main.index("\nboot_menu\n")
i_gpu = main.index("p3s-gpu-init")
sys.exit(0 if i_drop < i_ufs < i_menu < i_acm < i_gpu else 1)
PYEOF
then
	ok "case 10b: RESCUE_GPU_AUTO=\"0\" default and /init orders USB/SSH + UFS strictly before p3s-gpu-init"
else
	bad "case 10b failed: RESCUE_GPU_AUTO or /init ordering mismatch"
fi

echo
echo "### host test limitations (cannot be observed without physical p3s hardware):"
echo "###   - does not touch 0x18500000 MMIO, PD_EMBEDDED_G3D, vdd_g3d, or clk_g3d on Exynos2100"
echo "###   - does not prove GPU_ID 0x9202 / ACE-Lite coherency / renderD128 on mb011"
echo "### test-gpu-init summary: ${PASS} passed, ${FAIL} failed"
[ "${FAIL}" -eq 0 ]
