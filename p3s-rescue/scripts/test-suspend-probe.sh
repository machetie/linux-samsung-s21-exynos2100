#!/bin/bash
# SPDX-License-Identifier: GPL-2.0
#
# Host-only unit & fault-injection tests for p3s-rescue/scripts/p3s-suspend-probe.sh (#148).

set -euo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "$0")" && pwd)
REPO_DIR=$(cd -- "${SCRIPT_DIR}/../.." && pwd)
TARGET="${SCRIPT_DIR}/p3s-suspend-probe.sh"
DEFCONFIG="${REPO_DIR}/arch/arm64/configs/p3s_rescue_defconfig"
VERIFY_SH="${SCRIPT_DIR}/verify.sh"

TMPDIR_ROOT=$(mktemp -d /tmp/p3s-test-suspend-probe.XXXXXX)
trap 'rm -rf "${TMPDIR_ROOT}"' EXIT

PASS=0
ok()   { PASS=$((PASS + 1)); echo "PASS: $*"; }
fail() { echo "FAIL: $*" >&2; exit 1; }

# 1. Static checks & CLI usage guards
[ -x "${TARGET}" ] || fail "p3s-suspend-probe.sh is not executable"
bash -n "${TARGET}"
if command -v shellcheck >/dev/null 2>&1; then
	shellcheck "${TARGET}" "${SCRIPT_DIR}/test-suspend-probe.sh"
fi
"${TARGET}" --help >/dev/null
if "${TARGET}" --unknown-flag >/dev/null 2>&1; then
	fail "expected unknown flag to exit 2"
fi
if "${TARGET}" --try-suspend bogus >/dev/null 2>&1; then
	fail "expected invalid --try-suspend state to exit 2"
fi
if "${TARGET}" --wake-secs 0 >/dev/null 2>&1; then
	fail "expected --wake-secs 0 to exit 2"
fi
if "${TARGET}" --pm-test invalid >/dev/null 2>&1; then
	fail "expected invalid --pm-test level to exit 2"
fi
ok "executable, syntax, help, and CLI argument guards pass"

build_fixture() {
	local root="$1"
	rm -rf "${root}"
	mkdir -p \
		"${root}/sys/power/suspend_stats" \
		"${root}/sys/class/rtc/rtc0/device/power" \
		"${root}/sys/bus/platform/drivers/exynos-pmu" \
		"${root}/sys/devices/platform/pwrkey/power" \
		"${root}/sys/kernel/debug" \
		"${root}/proc" \
		"${root}/etc/systemd/sleep.conf.d" \
		"${root}/dev"

	printf 'freeze mem\n' > "${root}/sys/power/state"
	printf 's2idle [deep]\n' > "${root}/sys/power/mem_sleep"
	printf '4\n' > "${root}/sys/power/wakeup_count"
	for k in fail failed_freeze failed_prepare failed_resume failed_resume_early \
	         failed_resume_noirq failed_suspend failed_suspend_late \
	         failed_suspend_noirq last_failed_errno success; do
		printf '0\n' > "${root}/sys/power/suspend_stats/${k}"
	done
	: > "${root}/sys/power/suspend_stats/last_failed_dev"
	: > "${root}/sys/power/suspend_stats/last_failed_step"

	printf 's2mps23-acpm-rtc\n' > "${root}/sys/class/rtc/rtc0/name"
	printf 'enabled\n' > "${root}/sys/devices/platform/pwrkey/power/wakeup"
	printf 'PSCIv1.1\nSYSTEM_SUSPEND is supported\n' > "${root}/sys/kernel/debug/psci"
	printf '[Sleep]\nAllowSuspend=no\n' > "${root}/etc/systemd/sleep.conf.d/10-p3s-no-suspend.conf"

	cat > "${root}/proc/config" <<'EOF'
CONFIG_SUSPEND=y
CONFIG_SUSPEND_FREEZER=y
CONFIG_PM_SLEEP=y
CONFIG_PM_SLEEP_SMP=y
CONFIG_PM_GENERIC_DOMAINS=y
CONFIG_PM_GENERIC_DOMAINS_SLEEP=y
# CONFIG_CPU_IDLE is not set
# CONFIG_NO_HZ_IDLE is not set
# CONFIG_PM_DEBUG is not set
# CONFIG_WATCHDOG is not set
CONFIG_EXYNOS_PMU=y
CONFIG_EXYNOS_PM_DOMAINS=y
CONFIG_RTC_DRV_S2MPS23_ACPM=y
CONFIG_KEYBOARD_S2MPS23_ACPM=y
CONFIG_REGULATOR_S2MPS2X_ACPM=y
EOF
}

# 2. Report-only default mode is non-destructive and reports all audit fields
F1="${TMPDIR_ROOT}/f1"
build_fixture "${F1}"
chmod 0444 "${F1}/sys/power/state"
OUT1=$("${TARGET}" \
	--sys-root "${F1}/sys" \
	--proc-root "${F1}/proc" \
	--etc-root "${F1}/etc" \
	--dev-root "${F1}/dev" \
	--config "${F1}/proc/config")
grep -q '^SUSPEND_PROBE_MODE=report$' <<< "${OUT1}" || fail "expected report mode"
grep -q 'SUSPEND=y .*CPU_IDLE=n .*PM_DEBUG=n' <<< "${OUT1}" || fail "missing config fields: ${OUT1}"
grep -q '^CPUIDLE: present=no driver=none governor=none$' <<< "${OUT1}" || fail "missing cpuidle status"
grep -q "^RTC0: name='s2mps23-acpm-rtc' wakealarm=no" <<< "${OUT1}" || fail "missing rtc0 status"
grep -q '^SUMMARY: auto_wake_ready=no blockers=.*no_cpuidle.*no_rtc_wakealarm.*no_pm_test.*no_exynos_pmu_bind.*userspace_no_suspend' <<< "${OUT1}" || fail "unexpected summary: ${OUT1}"
[ "$(cat "${F1}/sys/power/state")" = "freeze mem" ] || fail "report mode modified state file"
ok "default report-only mode works non-destructively and identifies blockers"

# 3. --try-suspend refuses fail-closed when no auto-wake or pm_test guard exists
F2="${TMPDIR_ROOT}/f2"
build_fixture "${F2}"
chmod 0644 "${F2}/sys/power/state"
if OUT2=$("${TARGET}" \
	--try-suspend freeze \
	--sys-root "${F2}/sys" \
	--proc-root "${F2}/proc" \
	--etc-root "${F2}/etc" \
	--dev-root "${F2}/dev" 2>&1); then
	fail "expected --try-suspend freeze without wake guard to refuse"
fi
grep -q 'SUSPEND_TRY_RESULT=REFUSED .*reason=no_auto_wake_guard' <<< "${OUT2}" || fail "missing REFUSED marker: ${OUT2}"
[ "$(cat "${F2}/sys/power/state")" = "freeze mem" ] || fail "refused suspend modified /sys/power/state"
ok "--try-suspend refuses fail-closed when auto-wake/pm_test guard is absent"

# 4. --try-suspend mem with --pm-test devices sets pm_test, writes state, restores pm_test=none
F3="${TMPDIR_ROOT}/f3"
build_fixture "${F3}"
printf '[none] freezer devices platform processors core\n' > "${F3}/sys/power/pm_test"
MOCK_DMESG="${TMPDIR_ROOT}/mock-dmesg-pass"
cat > "${MOCK_DMESG}" <<'EOF'
#!/bin/sh
echo "[  1.000] boot"
EOF
chmod +x "${MOCK_DMESG}"

OUT3=$(P3S_DMESG_CMD="${MOCK_DMESG}" "${TARGET}" \
	--try-suspend mem \
	--pm-test devices \
	--sys-root "${F3}/sys" \
	--proc-root "${F3}/proc" \
	--etc-root "${F3}/etc" \
	--dev-root "${F3}/dev")
grep -q '^SUSPEND_TRY_RESULT=PASS state=mem success_before=0 success_after=0 fail_after=0$' <<< "${OUT3}" || fail "expected PASS result: ${OUT3}"
[ "$(cat "${F3}/sys/power/state")" = "mem" ] || fail "expected 'mem' written to state"
[ "$(cat "${F3}/sys/power/pm_test")" = "none" ] || fail "expected pm_test restored to none"
ok "--try-suspend mem --pm-test devices writes state and restores pm_test=none"

# 5. --try-suspend freeze with RTC wakealarm reports failure details if fail count increments
F4="${TMPDIR_ROOT}/f4"
build_fixture "${F4}"
: > "${F4}/sys/class/rtc/rtc0/wakealarm"
printf 'enabled\n' > "${F4}/sys/class/rtc/rtc0/device/power/wakeup"
WRITER_FAIL="${TMPDIR_ROOT}/mock-writer-fail"
cat > "${WRITER_FAIL}" <<EOF
#!/bin/sh
printf '%s\n' "\$1" > "\$2"
printf '1\n' > "${F4}/sys/power/suspend_stats/fail"
printf '1\n' > "${F4}/sys/power/suspend_stats/failed_suspend"
printf 'suspend\n' > "${F4}/sys/power/suspend_stats/last_failed_step"
printf 'pci:0000:01:00.0\n' > "${F4}/sys/power/suspend_stats/last_failed_dev"
printf -- '-5\n' > "${F4}/sys/power/suspend_stats/last_failed_errno"
exit 1
EOF
chmod +x "${WRITER_FAIL}"
if OUT4=$(P3S_DMESG_CMD="${MOCK_DMESG}" P3S_STATE_WRITER="${WRITER_FAIL}" "${TARGET}" \
	--try-suspend freeze \
	--wake-secs 7 \
	--sys-root "${F4}/sys" \
	--proc-root "${F4}/proc" \
	--etc-root "${F4}/etc" \
	--dev-root "${F4}/dev" 2>&1); then
	fail "expected fail counter increment to return non-zero"
fi
grep -qE '^[0-9]+$' "${F4}/sys/class/rtc/rtc0/wakealarm" || fail "expected epoch written to wakealarm"
grep -q "SUSPEND_TRY_RESULT=FAIL state=freeze write_rc=1 .*fail_before=0 fail_after=1 step='suspend' dev='pci:0000:01:00.0' errno=-5" <<< "${OUT4}" || fail "expected failure metadata: ${OUT4}"
ok "--try-suspend freeze programs wakealarm and surfaces failed_step/dev/errno on error"

# 6. Defconfig and verify.sh suspend + PM_DEBUG assertions stay intact
grep -q '^CONFIG_SUSPEND=y$' "${DEFCONFIG}" || fail "p3s_rescue_defconfig missing CONFIG_SUSPEND=y"
grep -q '^CONFIG_PM_DEBUG=y$' "${DEFCONFIG}" || fail "p3s_rescue_defconfig missing CONFIG_PM_DEBUG=y"
grep -q '^CONFIG_PM_GENERIC_DOMAINS=y$' "${DEFCONFIG}" || fail "p3s_rescue_defconfig missing CONFIG_PM_GENERIC_DOMAINS=y"
for sym in SUSPEND SUSPEND_FREEZER PM_SLEEP PM_DEBUG PM_GENERIC_DOMAINS PM_GENERIC_DOMAINS_SLEEP; do
	grep -q "${sym}" "${VERIFY_SH}" || fail "verify.sh missing suspend check for ${sym}"
done
ok "p3s_rescue_defconfig and verify.sh assert suspend + PM_DEBUG config"

# 7. Real wakealarm + PM_DEBUG report + successful freeze cycle increments suspend_stats/success
F5="${TMPDIR_ROOT}/f5"
build_fixture "${F5}"
: > "${F5}/sys/class/rtc/rtc0/wakealarm"
printf 'enabled\n' > "${F5}/sys/class/rtc/rtc0/device/power/wakeup"
mkdir -p "${F5}/sys/bus/platform/drivers/alarmtimer/alarmtimer.0.auto"
printf '[none] freezer devices platform processors core\n' > "${F5}/sys/power/pm_test"
sed -i 's/^# CONFIG_PM_DEBUG is not set$/CONFIG_PM_DEBUG=y/' "${F5}/proc/config"
OUT5_RPT=$("${TARGET}" \
	--sys-root "${F5}/sys" \
	--proc-root "${F5}/proc" \
	--etc-root "${F5}/etc" \
	--dev-root "${F5}/dev" \
	--config "${F5}/proc/config")
grep -q "RTC0: name='s2mps23-acpm-rtc' wakealarm=yes wakeup_attr='enabled' alarmtimer=yes" <<< "${OUT5_RPT}" || fail "unexpected wake-ready RTC0 line: ${OUT5_RPT}"
grep -q 'SUMMARY: auto_wake_ready=yes ' <<< "${OUT5_RPT}" || fail "expected auto_wake_ready=yes: ${OUT5_RPT}"
! grep -qE 'no_rtc_wakealarm|no_pm_test|rtc_wakeup_disabled' <<< "${OUT5_RPT}" || fail "unexpected wake blocker in ${OUT5_RPT}"

WRITER_PASS="${TMPDIR_ROOT}/mock-writer-pass"
cat > "${WRITER_PASS}" <<EOF
#!/bin/sh
printf '%s\n' "\$1" > "\$2"
printf '1\n' > "${F5}/sys/power/suspend_stats/success"
EOF
chmod +x "${WRITER_PASS}"
OUT5=$(P3S_DMESG_CMD="${MOCK_DMESG}" P3S_STATE_WRITER="${WRITER_PASS}" "${TARGET}" \
	--try-suspend freeze \
	--wake-secs 10 \
	--sys-root "${F5}/sys" \
	--proc-root "${F5}/proc" \
	--etc-root "${F5}/etc" \
	--dev-root "${F5}/dev")
grep -q '^SUSPEND_TRY_RESULT=PASS state=freeze success_before=0 success_after=1 fail_after=0$' <<< "${OUT5}" || fail "expected PASS result: ${OUT5}"
ok "wakealarm + PM_DEBUG report and freeze success path verified"

echo "Summary: ${PASS} passed, 0 failed"
