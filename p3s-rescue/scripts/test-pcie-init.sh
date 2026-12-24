#!/bin/bash
# SPDX-License-Identifier: GPL-2.0
#
# Host-side test and fault-injection harness for p3s-pcie-init and
# /usr/lib/p3s-pcie.sh (post-USB-SSH Exynos2100 PCIe0 stage 1..7 activation).
#
# Exercises the exact shipped script/library (from unpacked initramfs when
# available, otherwise the source tree) against fake sysfs trees:
#   1. Positive (direct sysfs write, writer unset): 0 -> 7 sequential advance
#   2. Positive (stateful kernel-contract writer): strict 1..7 step order
#   3. Positive (partial resume): 3 -> 7 + PCI vendor:device & wlan detection
#   4. Idempotence (already completed): stage=7 -> 0 writes, rc=0
#   5. Negative control: missing PCIe device directory -> rc=2, status=missing
#   6. Negative controls: missing stage file and read-only stage (0444) -> rc=3
#   7. Negative control: stage 4 write failure -> stops at 3, never tries 5..7
#   8. Negative control: stage 4 readback mismatch -> stops at 3, never tries 5..7
#   9. Negative controls: invalid current stage (9) & invalid target (8, 0)
#  10. Timeout bound & /init ordering check (USB/SSH + UFS strictly before PCIe)
#
# Limitations (host-only; cannot be observed without physical p3s hardware):
#   - Does not exercise real Exynos2100 PCIe0 power/clocks/PHY/PERST/DBI/ASPM.
#   - Does not prove BCM4389/BCM4375 link training, endpoint ID, brcmfmac probe,
#     firmware loading, wlan0 creation, or wpa_supplicant association on hardware.
#   - Userspace timeout(1) cannot unblock an uninterruptible D-state kernel hang
#     inside sysfs stage_store().
#
# Usage: p3s-rescue/scripts/test-pcie-init.sh [OUTDIR]

set -uo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "$0")" && pwd)
RESCUE_DIR=$(cd -- "${SCRIPT_DIR}/.." && pwd)
OUTDIR="${1:-${P3S_OUTDIR:-/tmp/p3s-out}}"
UNPACK="${OUTDIR}/verify-pcie-root"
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

if [ -s "${UNPACK}/usr/sbin/p3s-pcie-init" ] && [ -s "${UNPACK}/usr/lib/p3s-pcie.sh" ]; then
    PCIE_INIT_BIN="${UNPACK}/usr/sbin/p3s-pcie-init"
    PCIE_LIB="${UNPACK}/usr/lib/p3s-pcie.sh"
    INIT_SCRIPT="${UNPACK}/init"
    RESCUE_CONF="${UNPACK}/etc/rescue.conf"
    echo "### testing shipped p3s-pcie-init from unpacked initramfs"
else
    PCIE_INIT_BIN="${RESCUE_DIR}/initramfs/usr/sbin/p3s-pcie-init"
    PCIE_LIB="${RESCUE_DIR}/initramfs/usr/lib/p3s-pcie.sh"
    INIT_SCRIPT="${RESCUE_DIR}/initramfs/init"
    RESCUE_CONF="${RESCUE_DIR}/initramfs/etc/rescue.conf"
    echo "### testing source tree p3s-pcie-init"
fi

for req in "${PCIE_INIT_BIN}" "${PCIE_LIB}" "${INIT_SCRIPT}" "${RESCUE_CONF}"; do
    if [ ! -f "${req}" ]; then
        echo "FAIL: missing required file: ${req}" >&2
        [ "${CLEANUP_UNPACK}" -eq 1 ] && rm -rf "${UNPACK}"
        exit 1
    fi
done

TEST_TMP=$(mktemp -d "/tmp/p3s-test-pcie-init.XXXXXX")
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
    [0-7]) ;;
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
printf 'stage=%s vpcie=1 clks=1 irq=1 host_attempted=1 host_init=1 bus_scanned=1 link_up=1 elbi_linkup=0x00000011\n' \
    "${target}" > "${status_file}"
exit 0
EOF
chmod +x "${MOCK_WRITER}"

setup_case() {
    local d="$1" init_stage="$2"
    rm -rf "${d}"
    mkdir -p "${d}/sys/bus/platform/devices/113b0000.pcie" \
             "${d}/sys/bus/pci/devices" \
             "${d}/sys/class/net" \
             "${d}/run"
    printf '%s\n' "${init_stage}" > "${d}/sys/bus/platform/devices/113b0000.pcie/stage"
    chmod 0600 "${d}/sys/bus/platform/devices/113b0000.pcie/stage"
    printf 'stage=%s vpcie=0 clks=0 irq=0 host_attempted=0 host_init=0 bus_scanned=0 link_up=0 elbi_linkup=n/a\n' \
        "${init_stage}" > "${d}/sys/bus/platform/devices/113b0000.pcie/status"
    : > "${d}/pcie.log"
    : > "${d}/trace.log"
}

run_pcie_init() {
    local d="$1"
    shift
    P3S_PCIE_LIB="${PCIE_LIB}" \
    P3S_PCIE_DEV="${d}/sys/bus/platform/devices/113b0000.pcie" \
    P3S_PCIE_STATE_FILE="${d}/run/p3s-pcie.status" \
    P3S_SYS_CLASS_NET="${d}/sys/class/net" \
    P3S_SYS_BUS_PCI="${d}/sys/bus/pci/devices" \
    P3S_SYS_BUS_PCI_RESCAN="${d}/sys/bus/pci/rescan" \
    P3S_PCIE_SLEEP_CMD="true" \
    P3S_PCIE_MODPROBE_CMD="true" \
    P3S_PCIE_RMMOD_CMD="true" \
    P3S_PCIE_LOG="${d}/pcie.log" \
    "${PCIE_INIT_BIN}" "$@"
}

# Case 1: cold boot 0 -> 7 using direct sysfs write path
c1="${TEST_TMP}/case1"
setup_case "${c1}" 0
run_pcie_init "${c1}"
rc=$?
final_stage=$(tr -d ' \t\r\n' < "${c1}/sys/bus/platform/devices/113b0000.pcie/stage")
if [ "${rc}" -eq 0 ] && [ "${final_stage}" = "7" ] \
   && grep -q "stage 1/7 complete" "${c1}/pcie.log" \
   && grep -q "stage 7/7 complete" "${c1}/pcie.log" \
   && grep -q "^status=ok$" "${c1}/run/p3s-pcie.status" \
   && grep -q "^reason=activated$" "${c1}/run/p3s-pcie.status"; then
    ok "case 1 (positive, direct sysfs write): cold boot 0 -> 7 succeeded"
else
    bad "case 1 failed (rc=${rc}, stage=${final_stage}): $(cat "${c1}/pcie.log")"
fi

# Case 2: stateful kernel-contract writer verifies exact sequential 1..7 order
c2="${TEST_TMP}/case2"
setup_case "${c2}" 0
MOCK_TRACE_FILE="${c2}/trace.log" \
P3S_PCIE_STAGE_WRITER="${MOCK_WRITER}" \
run_pcie_init "${c2}"
rc=$?
trace_seq=$(tr '\n' ' ' < "${c2}/trace.log" | sed 's/ *$//')
if [ "${rc}" -eq 0 ] && [ "${trace_seq}" = "1 2 3 4 5 6 7" ]; then
    ok "case 2 (positive, sequential order): advanced strictly 1 2 3 4 5 6 7 without jumps"
else
    bad "case 2 failed (rc=${rc}, trace='${trace_seq}'): $(cat "${c2}/pcie.log")"
fi

# Case 3: partial resume 3 -> 7 + PCI endpoint vendor:device & wlan0 logging
c3="${TEST_TMP}/case3"
setup_case "${c3}" 3
mkdir -p "${c3}/sys/bus/pci/devices/0000:01:00.0" "${c3}/sys/class/net/wlan0"
printf '0x14e4\n' > "${c3}/sys/bus/pci/devices/0000:01:00.0/vendor"
printf '0x4441\n' > "${c3}/sys/bus/pci/devices/0000:01:00.0/device"
MOCK_TRACE_FILE="${c3}/trace.log" \
P3S_PCIE_STAGE_WRITER="${MOCK_WRITER}" \
run_pcie_init "${c3}"
rc=$?
trace_seq=$(tr '\n' ' ' < "${c3}/trace.log" | sed 's/ *$//')
if [ "${rc}" -eq 0 ] && [ "${trace_seq}" = "4 5 6 7" ] \
   && grep -q 'pci=\[0000:01:00.0(0x14e4:0x4441)\]' "${c3}/pcie.log" \
   && grep -q 'net=\[wlan0\]' "${c3}/pcie.log"; then
    ok "case 3 (positive, partial resume): resumed 3 -> 7 (trace '4 5 6 7') and logged PCI ID + wlan0"
else
    bad "case 3 failed (rc=${rc}, trace='${trace_seq}'): $(cat "${c3}/pcie.log")"
fi

# Case 4: idempotence at stage=7
c4="${TEST_TMP}/case4"
setup_case "${c4}" 7
MOCK_TRACE_FILE="${c4}/trace.log" \
P3S_PCIE_STAGE_WRITER="${MOCK_WRITER}" \
run_pcie_init "${c4}"
rc=$?
if [ "${rc}" -eq 0 ] && [ ! -s "${c4}/trace.log" ] \
   && grep -q "already at stage 7" "${c4}/pcie.log" \
   && grep -q "^reason=already-active$" "${c4}/run/p3s-pcie.status"; then
    ok "case 4 (idempotence): stage=7 already complete -> 0 writes, rc=0, reason=already-active"
else
    bad "case 4 failed (rc=${rc}, trace='$(cat "${c4}/trace.log")'): $(cat "${c4}/pcie.log")"
fi

# Case 5: missing device directory
c5="${TEST_TMP}/case5"
setup_case "${c5}" 0
rm -rf "${c5}/sys/bus/platform/devices/113b0000.pcie"
run_pcie_init "${c5}"
rc=$?
if [ "${rc}" -eq 2 ] \
   && grep -q "missing; skipping activation" "${c5}/pcie.log" \
   && grep -q "^status=missing$" "${c5}/run/p3s-pcie.status" \
   && grep -q "^reason=device-missing$" "${c5}/run/p3s-pcie.status"; then
    ok "case 5 (negative control, missing device): exited rc=2 with visible status=missing"
else
    bad "case 5 failed (rc=${rc}): $(cat "${c5}/pcie.log")"
fi

# Case 6: missing stage file & unwritable 0444 stage
c6a="${TEST_TMP}/case6a"
setup_case "${c6a}" 0
rm -f "${c6a}/sys/bus/platform/devices/113b0000.pcie/stage"
run_pcie_init "${c6a}"
rc=$?
if [ "${rc}" -eq 3 ] && grep -q "^reason=stage-unavailable$" "${c6a}/run/p3s-pcie.status"; then
    ok "case 6a (negative control, missing stage file): exited rc=3, reason=stage-unavailable"
else
    bad "case 6a failed (rc=${rc}): $(cat "${c6a}/pcie.log")"
fi

c6b="${TEST_TMP}/case6b"
setup_case "${c6b}" 3
chmod 0444 "${c6b}/sys/bus/platform/devices/113b0000.pcie/stage"
run_pcie_init "${c6b}"
rc=$?
if [ "${rc}" -eq 3 ] && grep -q "^reason=stage-unavailable$" "${c6b}/run/p3s-pcie.status"; then
    ok "case 6b (negative control, unwritable 0444 stage): exited rc=3, reason=stage-unavailable"
else
    bad "case 6b failed (rc=${rc}): $(cat "${c6b}/pcie.log")"
fi

# Case 7: stage 4 write failure -> stops immediately at stage 3
c7="${TEST_TMP}/case7"
setup_case "${c7}" 0
MOCK_TRACE_FILE="${c7}/trace.log" \
MOCK_FAIL_WRITE_STAGE=4 \
P3S_PCIE_STAGE_WRITER="${MOCK_WRITER}" \
run_pcie_init "${c7}"
rc=$?
trace_seq=$(tr '\n' ' ' < "${c7}/trace.log" | sed 's/ *$//')
final_stage=$(tr -d ' \t\r\n' < "${c7}/sys/bus/platform/devices/113b0000.pcie/stage")
if [ "${rc}" -eq 5 ] && [ "${final_stage}" = "3" ] \
   && [ "${trace_seq}" = "1 2 3 4" ] \
   && grep -q "stage 4/7 FAILED on write" "${c7}/pcie.log" \
   && grep -q "^status=failed$" "${c7}/run/p3s-pcie.status" \
   && grep -q "^failed_stage=4$" "${c7}/run/p3s-pcie.status" \
   && grep -q "^reason=write-failed$" "${c7}/run/p3s-pcie.status"; then
    ok "case 7 (negative control, stage 4 write failure): stopped visibly at stage 3 (trace '1 2 3 4')"
else
    bad "case 7 failed (rc=${rc}, stage=${final_stage}, trace='${trace_seq}'): $(cat "${c7}/pcie.log")"
fi

# Case 8: stage 4 readback mismatch -> stops immediately at stage 3
c8="${TEST_TMP}/case8"
setup_case "${c8}" 0
MOCK_TRACE_FILE="${c8}/trace.log" \
MOCK_FAIL_READBACK_STAGE=4 \
P3S_PCIE_STAGE_WRITER="${MOCK_WRITER}" \
run_pcie_init "${c8}"
rc=$?
trace_seq=$(tr '\n' ' ' < "${c8}/trace.log" | sed 's/ *$//')
final_stage=$(tr -d ' \t\r\n' < "${c8}/sys/bus/platform/devices/113b0000.pcie/stage")
if [ "${rc}" -eq 6 ] && [ "${final_stage}" = "3" ] \
   && [ "${trace_seq}" = "1 2 3 4" ] \
   && grep -q "stage 4/7 FAILED readback (expected=4, got=3" "${c8}/pcie.log" \
   && grep -q "^failed_stage=4$" "${c8}/run/p3s-pcie.status" \
   && grep -q "^reason=readback-mismatch$" "${c8}/run/p3s-pcie.status"; then
    ok "case 8 (negative control, stage 4 readback mismatch): stopped visibly at stage 3 (trace '1 2 3 4')"
else
    bad "case 8 failed (rc=${rc}, stage=${final_stage}, trace='${trace_seq}'): $(cat "${c8}/pcie.log")"
fi

# Case 9: invalid current stage (9) and invalid target (--target 8)
c9a="${TEST_TMP}/case9a"
setup_case "${c9a}" 9
MOCK_TRACE_FILE="${c9a}/trace.log" \
P3S_PCIE_STAGE_WRITER="${MOCK_WRITER}" \
run_pcie_init "${c9a}"
rc=$?
if [ "${rc}" -eq 4 ] && [ ! -s "${c9a}/trace.log" ] \
   && grep -q "^reason=invalid-current-stage$" "${c9a}/run/p3s-pcie.status"; then
    ok "case 9a (negative control, invalid current stage=9): rejected with rc=4, 0 writes"
else
    bad "case 9a failed (rc=${rc}): $(cat "${c9a}/pcie.log")"
fi

c9b="${TEST_TMP}/case9b"
setup_case "${c9b}" 0
MOCK_TRACE_FILE="${c9b}/trace.log" \
P3S_PCIE_STAGE_WRITER="${MOCK_WRITER}" \
run_pcie_init "${c9b}" --target 8
rc=$?
if [ "${rc}" -eq 1 ] && [ ! -s "${c9b}/trace.log" ] \
   && grep -q "^reason=invalid-target$" "${c9b}/run/p3s-pcie.status"; then
    ok "case 9b (negative control, invalid target=8): rejected with rc=1, 0 writes"
else
    bad "case 9b failed (rc=${rc}): $(cat "${c9b}/pcie.log")"
fi

# Case 10: timeout bound, /init ordering (post-USB/SSH & post-UFS, opt-in safe) & syntax
c10="${TEST_TMP}/case10"
setup_case "${c10}" 0
MOCK_TRACE_FILE="${c10}/trace.log" \
MOCK_SLEEP_STAGE=2 \
MOCK_SLEEP_SECS=3 \
P3S_PCIE_STAGE_WRITER="${MOCK_WRITER}" \
P3S_PCIE_LIB="${PCIE_LIB}" \
P3S_PCIE_DEV="${c10}/sys/bus/platform/devices/113b0000.pcie" \
P3S_PCIE_STATE_FILE="${c10}/run/p3s-pcie.status" \
P3S_SYS_CLASS_NET="${c10}/sys/class/net" \
P3S_SYS_BUS_PCI="${c10}/sys/bus/pci/devices" \
P3S_PCIE_LOG="${c10}/pcie.log" \
timeout 1 "${PCIE_INIT_BIN}"
rc=$?
if [ "${rc}" -eq 124 ]; then
    ok "case 10a (bounded timeout): timeout(1) terminated stalled stage cleanly (rc=124)"
else
    bad "case 10a failed: expected timeout rc=124, got rc=${rc}"
fi

if python3 - "${INIT_SCRIPT}" "${RESCUE_CONF}" <<'PYEOF'
import sys
s = open(sys.argv[1]).read()
conf = open(sys.argv[2]).read()
main = s.split('if [ "${P3S_INIT_SOURCE_ONLY:-0}" = "1" ]; then', 1)[1]
i_drop = main.index("start_dropbear")
i_acm = main.index("spawn_acm_shell")
i_ufs = main.index("load_ufs_modules")
i_menu = main.index("\nboot_menu\n")
i_pcie = main.index("/usr/sbin/p3s-pcie-init")
i_sw = main.index("try_switch_root")
assert i_drop < i_ufs < i_menu < i_acm < i_pcie < i_sw, (i_drop, i_ufs, i_menu, i_acm, i_pcie, i_sw)
assert 'timeout "${RESCUE_PCIE_TIMEOUT:-15}" /usr/sbin/p3s-pcie-init' in main
assert 'rescue USB/SSH unaffected' in main
assert 'RESCUE_PCIE_AUTO="0"' in conf
PYEOF
then
    ok "case 10b (/init ordering & opt-in safety): p3s-pcie-init runs post-USB/SSH/UFS, bounded, RESCUE_PCIE_AUTO=0"
else
    bad "case 10b failed: /init ordering or RESCUE_PCIE_AUTO=0 guard missing"
fi

SH_BIN=$(command -v dash 2>/dev/null || command -v sh)
if "${SH_BIN}" -n "${PCIE_LIB}" && "${SH_BIN}" -n "${PCIE_INIT_BIN}" && "${SH_BIN}" -n "${INIT_SCRIPT}"; then
    ok "case 10c (POSIX sh syntax): ${SH_BIN##*/} -n passed on p3s-pcie.sh, p3s-pcie-init, and /init"
else
    bad "case 10c failed: ${SH_BIN##*/} -n syntax error"
fi

# Case 11: --status (positive read-only report + negative missing-device control)
c11="${TEST_TMP}/case11"
setup_case "${c11}" 6
mkdir -p "${c11}/sys/bus/pci/devices/0000:01:00.0" "${c11}/sys/class/net/wlan0"
printf '0x14e4\n' > "${c11}/sys/bus/pci/devices/0000:01:00.0/vendor"
printf '0x4441\n' > "${c11}/sys/bus/pci/devices/0000:01:00.0/device"
out11=$(run_pcie_init "${c11}" --status 2>&1)
rc=$?
if [ "${rc}" -eq 0 ] \
   && printf '%s\n' "${out11}" | grep -q '^stage=6$' \
   && printf '%s\n' "${out11}" | grep -q '^pci=0000:01:00.0(0x14e4:0x4441)$' \
   && printf '%s\n' "${out11}" | grep -q '^net=wlan0$'; then
    ok "case 11a (positive, --status): prints stage, PCI ID, and wlan0 non-destructively"
else
    bad "case 11a failed (rc=${rc}): ${out11}"
fi

rm -rf "${c11}/sys/bus/platform/devices/113b0000.pcie"
out11b=$(run_pcie_init "${c11}" --status 2>&1)
rc=$?
if [ "${rc}" -eq 2 ] && printf '%s\n' "${out11b}" | grep -q '^present=0$'; then
    ok "case 11b (negative control, --status missing device): exited rc=2 with present=0"
else
    bad "case 11b failed (rc=${rc}): ${out11b}"
fi

# Case 12: --select-fw (positive stock variant swap + stage-7 lock + bad-variant controls)
c12="${TEST_TMP}/case12"
setup_case "${c12}" 6
mkdir -p "${c12}/fw/brcm" "${c12}/fw/alt"
printf 'bin-c1\n' > "${c12}/fw/alt/bcmdhd_sta.bin_c1"
printf 'clm-blob\n' > "${c12}/fw/alt/bcmdhd_clm.blob"
printf 'nv-c1-semco\n' > "${c12}/fw/alt/nvram.txt_ES40_semco_c1"
out12=$(P3S_FW_BRCM_DIR="${c12}/fw/brcm" P3S_FW_ALT_DIR="${c12}/fw/alt" \
        run_pcie_init "${c12}" --select-fw c1-semco 2>&1)
rc=$?
if [ "${rc}" -eq 0 ] \
   && cmp -s "${c12}/fw/alt/bcmdhd_sta.bin_c1" "${c12}/fw/brcm/brcmfmac4389-pcie.bin" \
   && cmp -s "${c12}/fw/alt/bcmdhd_clm.blob" "${c12}/fw/brcm/brcmfmac4389-pcie.clm_blob" \
   && cmp -s "${c12}/fw/alt/nvram.txt_ES40_semco_c1" "${c12}/fw/brcm/brcmfmac4389-pcie.txt"; then
    ok "case 12a (positive, --select-fw c1-semco): staged C1 firmware, CLM, and SEMCO NVRAM"
else
    bad "case 12a failed (rc=${rc}): ${out12}"
fi

out12b=$(P3S_FW_BRCM_DIR="${c12}/fw/brcm" P3S_FW_ALT_DIR="${c12}/fw/alt" \
         run_pcie_init "${c12}" --select-fw bogus 2>&1)
rc=$?
if [ "${rc}" -eq 2 ] && grep -q 'unknown firmware variant' "${c12}/pcie.log"; then
    ok "case 12b (negative control, --select-fw bogus): exited rc=2"
else
    bad "case 12b failed (rc=${rc}): $(cat "${c12}/pcie.log" 2>/dev/null || true) ${out12b}"
fi

printf '7\n' > "${c12}/sys/bus/platform/devices/113b0000.pcie/stage"
out12d=$(P3S_FW_BRCM_DIR="${c12}/fw/brcm" P3S_FW_ALT_DIR="${c12}/fw/alt" \
         run_pcie_init "${c12}" --select-fw c1-semco 2>&1)
rc=$?
if [ "${rc}" -eq 0 ] && cmp -s "${c12}/fw/alt/bcmdhd_sta.bin_c1" "${c12}/fw/brcm/brcmfmac4389-pcie.bin"; then
    ok "case 12c (positive, --select-fw at stage 7 unbound): staged firmware without lock"
else
    bad "case 12c failed (rc=${rc}): $(cat "${c12}/pcie.log" 2>/dev/null || true) ${out12d}"
fi

mkdir -p "${c12}/sys/bus/pci/devices/0000:01:00.0/driver"
out12e=$(P3S_FW_BRCM_DIR="${c12}/fw/brcm" P3S_FW_ALT_DIR="${c12}/fw/alt" \
         run_pcie_init "${c12}" --select-fw c1-semco 2>&1)
rc=$?
if [ "${rc}" -eq 6 ] && grep -q 'while driver bound' "${c12}/pcie.log"; then
    ok "case 12d (negative, --select-fw while driver bound): refused rc=6"
else
    bad "case 12d failed (rc=${rc}): $(cat "${c12}/pcie.log" 2>/dev/null || true) ${out12e}"
fi

# Case 13: --reset-ep removes & rescans 14e4:4441
c13="${TEST_TMP}/case13"
setup_case "${c13}" 7
mkdir -p "${c13}/sys/bus/pci/devices/0000:01:00.0"
printf '0x14e4\n' > "${c13}/sys/bus/pci/devices/0000:01:00.0/vendor"
printf '0x4441\n' > "${c13}/sys/bus/pci/devices/0000:01:00.0/device"
: > "${c13}/sys/bus/pci/devices/0000:01:00.0/remove"
: > "${c13}/sys/bus/pci/rescan"
out13=$(run_pcie_init "${c13}" --reset-ep 2>&1)
rc=$?
if [ "${rc}" -eq 0 ] \
   && [ "$(tr -d '\n' < "${c13}/sys/bus/pci/devices/0000:01:00.0/remove")" = "1" ] \
   && [ "$(tr -d '\n' < "${c13}/sys/bus/pci/rescan")" = "1" ]; then
    ok "case 13a (positive, --reset-ep): triggers remove + rescan for 14e4:4441"
else
    bad "case 13a failed (rc=${rc}): $(cat "${c13}/pcie.log" 2>/dev/null || true) ${out13}"
fi

rm -rf "${c13}/sys/bus/pci/devices/0000:01:00.0"
out13b=$(run_pcie_init "${c13}" --reset-ep 2>&1)
rc=$?
if [ "${rc}" -eq 2 ] && grep -q -- '--reset-ep failed' "${c13}/pcie.log"; then
    ok "case 13b (negative, --reset-ep missing 14e4:4441): exited rc=2"
else
    bad "case 13b failed (rc=${rc}): $(cat "${c13}/pcie.log" 2>/dev/null || true) ${out13b}"
fi

c13c="${TEST_TMP}/case13c"
setup_case "${c13c}" 7
mkdir -p "${c13c}/sys/bus/pci/devices/0000:01:00.0"
printf '0x14e4\n' > "${c13c}/sys/bus/pci/devices/0000:01:00.0/vendor"
printf '0x4441\n' > "${c13c}/sys/bus/pci/devices/0000:01:00.0/device"
: > "${c13c}/sys/bus/platform/devices/113b0000.pcie/reset_ep"
out13c=$(run_pcie_init "${c13c}" --reset-ep 2>&1)
rc=$?
if [ "${rc}" -eq 0 ] \
   && [ "$(tr -d '\n' < "${c13c}/sys/bus/platform/devices/113b0000.pcie/reset_ep")" = "1" ]; then
    ok "case 13c (positive, --reset-ep with kernel reset_ep sysfs): prefers PERST/vpcie reset_ep"
else
    bad "case 13c failed (rc=${rc}): $(cat "${c13c}/pcie.log" 2>/dev/null || true) ${out13c}"
fi

echo ""
echo "### host test limitations (cannot be observed without p3s hardware):"
echo "###   - real Exynos2100 PCIe0 power/clocks/PHY/PERST/DBI/ASPM hardware transitions"
echo "###   - real endpoint link training, PCI vendor:device ID, brcmfmac probe, or wlan0"
echo "###   - userspace timeout(1) cannot interrupt an uninterruptible D-state kernel write"
echo "### test-pcie-init summary: ${PASS} passed, ${FAIL} failed"
[ "${FAIL}" -eq 0 ]
