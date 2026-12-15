#!/bin/bash
# SPDX-License-Identifier: GPL-2.0
#
# test-acceptance.sh — Host-only unit tests for p3s-rescue/scripts/p3s-acceptance.sh (#136).
#
# Exercises all-pass (fixed order + log path), single-suite failure, missing
# suite script, missing result marker, and mid-run boot_id change (INVALID)
# using temporary stubs/fixtures without root or real device access.

set -euo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "$0")" && pwd)
TARGET="${SCRIPT_DIR}/p3s-acceptance.sh"

PASS_COUNT=0
ok() {
	PASS_COUNT=$((PASS_COUNT + 1))
	echo "PASS: $1"
}
fail() {
	echo "FAIL: $1" >&2
	exit 1
}

[ -x "${TARGET}" ] || fail "missing executable ${TARGET}"
bash -n "${TARGET}" || fail "bash -n failed on ${TARGET}"
bash -n "$0" || fail "bash -n failed on $0"
if command -v shellcheck >/dev/null 2>&1; then
	shellcheck "${TARGET}" "$0" || fail "shellcheck failed"
fi

# 1. CLI guards
"${TARGET}" --help >/dev/null || fail "--help should exit 0"
if "${TARGET}" --bogus >/dev/null 2>&1; then
	fail "--bogus should exit non-zero"
fi
set +e
"${TARGET}" --bogus >/dev/null 2>&1
rc_bad=$?
set -e
[ "${rc_bad}" -eq 2 ] || fail "expected exit 2 for --bogus, got ${rc_bad}"
ok "executable, bash -n, and CLI guards pass"

TMPDIR_ROOT=$(mktemp -d /tmp/p3s-test-acceptance.XXXXXX)
trap 'rm -rf "${TMPDIR_ROOT}"' EXIT

SUITES=(
	"test-blank-diag.sh"
	"test-blank-cycles.sh"
	"test-exynos-dsim-bl.sh"
	"test-pwrkey-latency.sh"
	"test-amp-status.sh"
	"test-usb-audio-status.sh"
	"test-bt-audio-status.sh"
	"test-acpm-audio-status.sh"
	"test-abox-probe.sh"
)

make_stub_dir() {
	local dir="$1" order_file="$2"
	mkdir -p "${dir}"
	local i=1
	for s in "${SUITES[@]}"; do
		cat > "${dir}/${s}" <<EOF
#!/bin/bash
echo "${s}" >> "${order_file}"
echo "PASS: stub ${s}"
echo "ALL_TESTS_PASSED (${i})"
EOF
		chmod +x "${dir}/${s}"
		i=$((i + 1))
	done
}

# 2. Case 1: All 9 suites pass in fixed order, log created with UTC timestamp
C1_DIR="${TMPDIR_ROOT}/c1"
C1_SCRIPTS="${C1_DIR}/scripts"
C1_LOGS="${C1_DIR}/logs"
C1_BOOT="${C1_DIR}/boot_id"
C1_ORDER="${C1_DIR}/order.txt"
mkdir -p "${C1_DIR}"
printf '11111111-1111-1111-1111-111111111111\n' > "${C1_BOOT}"
make_stub_dir "${C1_SCRIPTS}" "${C1_ORDER}"

C1_OUT="${C1_DIR}/stdout.txt"
P3S_ACCEPTANCE_SCRIPTS_DIR="${C1_SCRIPTS}" \
P3S_ACCEPTANCE_LOG_DIR="${C1_LOGS}" \
P3S_ACCEPTANCE_BOOT_ID_PATH="${C1_BOOT}" \
"${TARGET}" > "${C1_OUT}" 2>&1 || fail "Case 1 (all pass) should exit 0"

expected_order=$(printf '%s\n' "${SUITES[@]}")
actual_order=$(cat "${C1_ORDER}")
[ "${actual_order}" = "${expected_order}" ] || fail "suites did not run in fixed order"

for s in "${SUITES[@]}"; do
	grep -q "^PASS suite=${s} rc=0 marker=\"ALL_TESTS_PASSED (" "${C1_OUT}" || fail "missing PASS line for ${s}"
done
grep -q '^ACCEPTANCE_SUMMARY status=PASS passed=9 failed=0 total=9 boot_id=11111111-1111-1111-1111-111111111111$' "${C1_OUT}" || fail "missing PASS summary"
C1_LOG_PATH=$(sed -n 's/^LOG_PATH=//p' "${C1_OUT}")
if [ -z "${C1_LOG_PATH}" ] || [ ! -s "${C1_LOG_PATH}" ]; then
	fail "missing log file at LOG_PATH=${C1_LOG_PATH}"
fi
grep -q '^ACCEPTANCE_SUMMARY status=PASS' "${C1_LOG_PATH}" || fail "log file missing summary"
ok "all 9 suites pass in exact fixed order and write timestamped log"

# 3. Case 2: One suite fails (non-zero exit code)
C2_DIR="${TMPDIR_ROOT}/c2"
C2_SCRIPTS="${C2_DIR}/scripts"
C2_LOGS="${C2_DIR}/logs"
C2_BOOT="${C2_DIR}/boot_id"
mkdir -p "${C2_DIR}"
printf '22222222-2222-2222-2222-222222222222\n' > "${C2_BOOT}"
make_stub_dir "${C2_SCRIPTS}" "${C2_DIR}/order.txt"
cat > "${C2_SCRIPTS}/test-exynos-dsim-bl.sh" <<'EOF'
#!/bin/bash
echo "FAIL: simulated error" >&2
exit 3
EOF
chmod +x "${C2_SCRIPTS}/test-exynos-dsim-bl.sh"

C2_OUT="${C2_DIR}/stdout.txt"
set +e
P3S_ACCEPTANCE_SCRIPTS_DIR="${C2_SCRIPTS}" \
P3S_ACCEPTANCE_LOG_DIR="${C2_LOGS}" \
P3S_ACCEPTANCE_BOOT_ID_PATH="${C2_BOOT}" \
"${TARGET}" > "${C2_OUT}" 2>&1
rc2=$?
set -e
[ "${rc2}" -ne 0 ] || fail "Case 2 should exit non-zero when one suite fails"
grep -q '^FAIL suite=test-exynos-dsim-bl.sh rc=3 marker=NONE reason=suite_error$' "${C2_OUT}" || fail "missing FAIL line for failing suite"
grep -q '^ACCEPTANCE_SUMMARY status=FAIL passed=8 failed=1 total=9 ' "${C2_OUT}" || fail "missing FAIL summary for Case 2"
ok "single suite failure emits FAIL line and exits non-zero"

# 4. Case 3: Missing suite script
C3_DIR="${TMPDIR_ROOT}/c3"
C3_SCRIPTS="${C3_DIR}/scripts"
C3_LOGS="${C3_DIR}/logs"
C3_BOOT="${C3_DIR}/boot_id"
mkdir -p "${C3_DIR}"
printf '33333333-3333-3333-3333-333333333333\n' > "${C3_BOOT}"
make_stub_dir "${C3_SCRIPTS}" "${C3_DIR}/order.txt"
rm -f "${C3_SCRIPTS}/test-bt-audio-status.sh"

C3_OUT="${C3_DIR}/stdout.txt"
set +e
P3S_ACCEPTANCE_SCRIPTS_DIR="${C3_SCRIPTS}" \
P3S_ACCEPTANCE_LOG_DIR="${C3_LOGS}" \
P3S_ACCEPTANCE_BOOT_ID_PATH="${C3_BOOT}" \
"${TARGET}" > "${C3_OUT}" 2>&1
rc3=$?
set -e
[ "${rc3}" -ne 0 ] || fail "Case 3 should exit non-zero when suite script is missing"
grep -q '^FAIL suite=test-bt-audio-status.sh rc=127 marker=NONE reason=missing_script$' "${C3_OUT}" || fail "missing FAIL line for missing script"
grep -q '^ACCEPTANCE_SUMMARY status=FAIL passed=8 failed=1 total=9 ' "${C3_OUT}" || fail "missing FAIL summary for Case 3"
ok "missing suite script fails hard with missing_script"

# 5. Case 4: Suite exits 0 without emitting a result marker
C4_DIR="${TMPDIR_ROOT}/c4"
C4_SCRIPTS="${C4_DIR}/scripts"
C4_LOGS="${C4_DIR}/logs"
C4_BOOT="${C4_DIR}/boot_id"
mkdir -p "${C4_DIR}"
printf '44444444-4444-4444-4444-444444444444\n' > "${C4_BOOT}"
make_stub_dir "${C4_SCRIPTS}" "${C4_DIR}/order.txt"
cat > "${C4_SCRIPTS}/test-amp-status.sh" <<'EOF'
#!/bin/bash
echo "PASS: ran without marker"
exit 0
EOF
chmod +x "${C4_SCRIPTS}/test-amp-status.sh"

C4_OUT="${C4_DIR}/stdout.txt"
set +e
P3S_ACCEPTANCE_SCRIPTS_DIR="${C4_SCRIPTS}" \
P3S_ACCEPTANCE_LOG_DIR="${C4_LOGS}" \
P3S_ACCEPTANCE_BOOT_ID_PATH="${C4_BOOT}" \
"${TARGET}" > "${C4_OUT}" 2>&1
rc4=$?
set -e
[ "${rc4}" -ne 0 ] || fail "Case 4 should exit non-zero when suite emits no marker"
grep -q '^FAIL suite=test-amp-status.sh rc=0 marker=NONE reason=missing_result_marker$' "${C4_OUT}" || fail "missing FAIL line for missing marker"
grep -q '^ACCEPTANCE_SUMMARY status=FAIL passed=8 failed=1 total=9 ' "${C4_OUT}" || fail "missing FAIL summary for Case 4"
ok "suite without result marker fails hard with missing_result_marker"

# 6. Case 5: boot_id changes mid-run -> INVALID and non-zero exit
C5_DIR="${TMPDIR_ROOT}/c5"
C5_SCRIPTS="${C5_DIR}/scripts"
C5_LOGS="${C5_DIR}/logs"
C5_BOOT="${C5_DIR}/boot_id"
mkdir -p "${C5_DIR}"
printf '55555555-aaaa-aaaa-aaaa-555555555555\n' > "${C5_BOOT}"
make_stub_dir "${C5_SCRIPTS}" "${C5_DIR}/order.txt"
cat > "${C5_SCRIPTS}/test-pwrkey-latency.sh" <<EOF
#!/bin/bash
printf '55555555-bbbb-bbbb-bbbb-555555555555\n' > "${C5_BOOT}"
echo "ALL_TESTS_PASSED (12)"
EOF
chmod +x "${C5_SCRIPTS}/test-pwrkey-latency.sh"

C5_OUT="${C5_DIR}/stdout.txt"
set +e
P3S_ACCEPTANCE_SCRIPTS_DIR="${C5_SCRIPTS}" \
P3S_ACCEPTANCE_LOG_DIR="${C5_LOGS}" \
P3S_ACCEPTANCE_BOOT_ID_PATH="${C5_BOOT}" \
"${TARGET}" > "${C5_OUT}" 2>&1
rc5=$?
set -e
[ "${rc5}" -ne 0 ] || fail "Case 5 should exit non-zero on boot_id change"
grep -q '^ACCEPTANCE_SUMMARY status=INVALID reason=boot_id_changed boot_before=55555555-aaaa-aaaa-aaaa-555555555555 boot_after=55555555-bbbb-bbbb-bbbb-555555555555 ' "${C5_OUT}" || fail "missing INVALID summary for Case 5"
ok "mid-run boot_id change prints INVALID and exits non-zero"

echo "ALL_TESTS_PASSED (${PASS_COUNT})"
