#!/bin/bash
# SPDX-License-Identifier: GPL-2.0
#
# p3s-suspend-probe.sh — Non-destructive suspend/idle-sleep readiness audit
# and guarded suspend probe for Samsung Galaxy S21 Ultra (p3s / Exynos 2100, #148).
#
# By default this script is READ-ONLY (report mode) and NEVER writes to
# /sys/power/state. An explicit --try-suspend <freeze|mem> flag is required to
# trigger a suspend transition, and even then it fails closed unless either an
# automated wake/test guard is available (RTC wakealarm or /sys/power/pm_test)
# or the operator explicitly passes --allow-manual-wake.
#
# Usage:
#   p3s-rescue/scripts/p3s-suspend-probe.sh [OPTIONS]
#
# Options:
#   --report                 Read-only audit of kernel config, sysfs, idle, RTC,
#                            wakeup sources, and userspace sleep policy (default)
#   --try-suspend STATE      Attempt suspend transition (freeze or mem) after checks
#   --wake-secs N            RTC wakealarm delay in seconds (1..300, default: 5)
#   --pm-test LEVEL          Set /sys/power/pm_test (freezer|devices|platform|processors|core)
#   --allow-manual-wake      Acknowledge absence of RTC wakealarm / pm_test when an
#                            operator can physically press KEY_POWER to wake the device
#   --sys-root DIR           Sysfs root override (default: /sys)
#   --proc-root DIR          Procfs root override (default: /proc)
#   --etc-root DIR           Etc root override (default: /etc)
#   --dev-root DIR           Dev root override (default: /dev)
#   --config PATH            Kernel config or config.gz override
#   -h, --help               Show this help
#
# Exit codes:
#   0 = Report completed cleanly (or guarded suspend attempt succeeded)
#   1 = Guarded suspend refused (no auto-wake/pm_test guard) or suspend failed
#   2 = Invalid CLI usage

set -euo pipefail

MODE="report"
TARGET_STATE=""
WAKE_SECS=5
PM_TEST_LEVEL=""
ALLOW_MANUAL_WAKE=0

SYS_ROOT="${P3S_SYS_ROOT:-/sys}"
PROC_ROOT="${P3S_PROC_ROOT:-/proc}"
ETC_ROOT="${P3S_ETC_ROOT:-/etc}"
DEV_ROOT="${P3S_DEV_ROOT:-/dev}"
CONFIG_PATH="${P3S_CONFIG_PATH:-}"
DMESG_CMD="${P3S_DMESG_CMD:-dmesg}"

PM_TEST_PATH_ACTIVE=""

usage() {
	sed -n '2,35p' "$0"
}

require_arg() {
	if [ "$1" -lt 2 ]; then
		echo "ERROR: missing value for $2" >&2
		exit 2
	fi
}

cleanup() {
	if [ -n "${PM_TEST_PATH_ACTIVE}" ] && [ -w "${PM_TEST_PATH_ACTIVE}" ]; then
		printf 'none\n' > "${PM_TEST_PATH_ACTIVE}" 2>/dev/null || true
	fi
}
trap cleanup EXIT

while [ $# -gt 0 ]; do
	case "$1" in
	--report)
		MODE="report"
		shift
		;;
	--try-suspend)
		require_arg $# "$1"
		MODE="try-suspend"
		TARGET_STATE="$2"
		shift 2
		;;
	--wake-secs)
		require_arg $# "$1"
		WAKE_SECS="$2"
		shift 2
		;;
	--pm-test)
		require_arg $# "$1"
		PM_TEST_LEVEL="$2"
		shift 2
		;;
	--allow-manual-wake)
		ALLOW_MANUAL_WAKE=1
		shift
		;;
	--sys-root)
		require_arg $# "$1"
		SYS_ROOT="$2"
		shift 2
		;;
	--proc-root)
		require_arg $# "$1"
		PROC_ROOT="$2"
		shift 2
		;;
	--etc-root)
		require_arg $# "$1"
		ETC_ROOT="$2"
		shift 2
		;;
	--dev-root)
		require_arg $# "$1"
		DEV_ROOT="$2"
		shift 2
		;;
	--config)
		require_arg $# "$1"
		CONFIG_PATH="$2"
		shift 2
		;;
	-h|--help)
		usage
		exit 0
		;;
	*)
		echo "ERROR: unknown argument: $1" >&2
		exit 2
		;;
	esac
done

case "${WAKE_SECS}" in
''|*[!0-9]*)
	echo "ERROR: invalid --wake-secs: ${WAKE_SECS}" >&2
	exit 2
	;;
esac
if [ "${WAKE_SECS}" -lt 1 ] || [ "${WAKE_SECS}" -gt 300 ]; then
	echo "ERROR: --wake-secs out of range (1..300): ${WAKE_SECS}" >&2
	exit 2
fi

if [ "${MODE}" = "try-suspend" ]; then
	case "${TARGET_STATE}" in
	freeze|mem) ;;
	*)
		echo "ERROR: --try-suspend state must be 'freeze' or 'mem' (got '${TARGET_STATE}')" >&2
		exit 2
		;;
	esac
fi

if [ -n "${PM_TEST_LEVEL}" ]; then
	case "${PM_TEST_LEVEL}" in
	none|freezer|devices|platform|processors|core) ;;
	*)
		echo "ERROR: invalid --pm-test level '${PM_TEST_LEVEL}'" >&2
		exit 2
		;;
	esac
fi

read_trimmed() {
	local path="$1"
	local fallback="${2:-absent}"
	if [ -r "${path}" ]; then
		tr '\r\n' '  ' < "${path}" | sed 's/[[:space:]]\+/ /g; s/^ //; s/ $//'
	else
		printf '%s' "${fallback}"
	fi
}

read_config_text() {
	local cfg="${CONFIG_PATH}"
	if [ -z "${cfg}" ]; then
		if [ -r "${PROC_ROOT}/config.gz" ]; then
			cfg="${PROC_ROOT}/config.gz"
		elif [ -r "${PROC_ROOT}/config" ]; then
			cfg="${PROC_ROOT}/config"
		fi
	fi
	if [ -z "${cfg}" ] || [ ! -r "${cfg}" ]; then
		return 1
	fi
	case "${cfg}" in
	*.gz) gzip -dc "${cfg}" 2>/dev/null ;;
	*)    cat "${cfg}" 2>/dev/null ;;
	esac
}

cfg_val() {
	local sym="$1"
	local cfg_text="$2"
	local line
	line=$(printf '%s\n' "${cfg_text}" | grep -E "^(CONFIG_${sym}=|# CONFIG_${sym} is not set$)" | head -n1 || true)
	case "${line}" in
	"CONFIG_${sym}="*) printf '%s' "${line#CONFIG_${sym}=}" ;;
	"# CONFIG_${sym} is not set") printf 'n' ;;
	*) printf 'unset' ;;
	esac
}

CFG_TEXT=""
CFG_SOURCE="unavailable"
if CFG_TEXT=$(read_config_text); then
	if [ -n "${CONFIG_PATH}" ]; then
		CFG_SOURCE="${CONFIG_PATH}"
	elif [ -r "${PROC_ROOT}/config.gz" ]; then
		CFG_SOURCE="${PROC_ROOT}/config.gz"
	else
		CFG_SOURCE="${PROC_ROOT}/config"
	fi
fi

CFG_SUSPEND=$(cfg_val SUSPEND "${CFG_TEXT}")
CFG_SUSPEND_FREEZER=$(cfg_val SUSPEND_FREEZER "${CFG_TEXT}")
CFG_PM_SLEEP=$(cfg_val PM_SLEEP "${CFG_TEXT}")
CFG_PM_SLEEP_SMP=$(cfg_val PM_SLEEP_SMP "${CFG_TEXT}")
CFG_PM_GENERIC_DOMAINS=$(cfg_val PM_GENERIC_DOMAINS "${CFG_TEXT}")
CFG_PM_GENERIC_DOMAINS_SLEEP=$(cfg_val PM_GENERIC_DOMAINS_SLEEP "${CFG_TEXT}")
CFG_CPU_IDLE=$(cfg_val CPU_IDLE "${CFG_TEXT}")
CFG_NO_HZ_IDLE=$(cfg_val NO_HZ_IDLE "${CFG_TEXT}")
CFG_PM_DEBUG=$(cfg_val PM_DEBUG "${CFG_TEXT}")
CFG_WATCHDOG=$(cfg_val WATCHDOG "${CFG_TEXT}")
CFG_EXYNOS_PMU=$(cfg_val EXYNOS_PMU "${CFG_TEXT}")
CFG_EXYNOS_PM_DOMAINS=$(cfg_val EXYNOS_PM_DOMAINS "${CFG_TEXT}")
CFG_RTC_S2MPS23=$(cfg_val RTC_DRV_S2MPS23_ACPM "${CFG_TEXT}")
CFG_KEY_S2MPS23=$(cfg_val KEYBOARD_S2MPS23_ACPM "${CFG_TEXT}")
CFG_REG_S2MPS2X=$(cfg_val REGULATOR_S2MPS2X_ACPM "${CFG_TEXT}")

POWER_DIR="${SYS_ROOT}/power"
STATS_DIR="${POWER_DIR}/suspend_stats"
POWER_STATE=$(read_trimmed "${POWER_DIR}/state")
MEM_SLEEP=$(read_trimmed "${POWER_DIR}/mem_sleep")
WAKEUP_COUNT=$(read_trimmed "${POWER_DIR}/wakeup_count")
PM_TEST=$(read_trimmed "${POWER_DIR}/pm_test")

CPUIDLE_DIR="${SYS_ROOT}/devices/system/cpu/cpuidle"
if [ -d "${CPUIDLE_DIR}" ]; then
	CPUIDLE_PRESENT="yes"
	CPUIDLE_DRIVER=$(read_trimmed "${CPUIDLE_DIR}/current_driver" "none")
	CPUIDLE_GOVERNOR=$(read_trimmed "${CPUIDLE_DIR}/current_governor" "none")
else
	CPUIDLE_PRESENT="no"
	CPUIDLE_DRIVER="none"
	CPUIDLE_GOVERNOR="none"
fi

RTC0_DIR="${SYS_ROOT}/class/rtc/rtc0"
RTC_NAME=$(read_trimmed "${RTC0_DIR}/name")
if [ -e "${RTC0_DIR}/wakealarm" ]; then
	RTC_WAKEALARM_PRESENT="yes"
else
	RTC_WAKEALARM_PRESENT="no"
fi
RTC_WAKEUP=$(read_trimmed "${RTC0_DIR}/device/power/wakeup")
RTC_ALARMTIMER="no"
for at in "${RTC0_DIR}/device"/alarmtimer.* "${SYS_ROOT}/bus/platform/drivers/alarmtimer"/alarmtimer.*; do
	if [ -e "${at}" ]; then
		RTC_ALARMTIMER="yes"
		break
	fi
done

WATCHDOG_PRESENT="no"
for wd in "${DEV_ROOT}"/watchdog*; do
	if [ -e "${wd}" ]; then
		WATCHDOG_PRESENT="yes"
		break
	fi
done

PMU_DRV_DIR="${SYS_ROOT}/bus/platform/drivers/exynos-pmu"
PMU_BOUND=0
if [ -d "${PMU_DRV_DIR}" ]; then
	for entry in "${PMU_DRV_DIR}"/*; do
		[ -e "${entry}" ] || continue
		case "${entry##*/}" in
		bind|unbind|module|uevent) ;;
		*) PMU_BOUND=$((PMU_BOUND + 1)) ;;
		esac
	done
fi

PSCI_DBG="${SYS_ROOT}/kernel/debug/psci"
PSCI_SYSTEM_SUSPEND="unknown"
if [ -r "${PSCI_DBG}" ]; then
	if grep -q 'SYSTEM_SUSPEND is supported' "${PSCI_DBG}" 2>/dev/null; then
		PSCI_SYSTEM_SUSPEND="yes"
	else
		PSCI_SYSTEM_SUSPEND="no"
	fi
fi

NO_SUSPEND_CONF="${ETC_ROOT}/systemd/sleep.conf.d/10-p3s-no-suspend.conf"
NO_SUSPEND_POLICY="absent"
if [ -r "${NO_SUSPEND_CONF}" ] && grep -q 'AllowSuspend=no' "${NO_SUSPEND_CONF}" 2>/dev/null; then
	NO_SUSPEND_POLICY="AllowSuspend=no"
fi

WAKE_DEV_ENABLED=0
if [ -d "${SYS_ROOT}/devices" ]; then
	while IFS= read -r wfile; do
		if [ "$(cat "${wfile}" 2>/dev/null || true)" = "enabled" ]; then
			WAKE_DEV_ENABLED=$((WAKE_DEV_ENABLED + 1))
		fi
	done < <(find "${SYS_ROOT}/devices" -name wakeup 2>/dev/null || true)
fi

AUTO_WAKE_READY="no"
if { [ "${RTC_WAKEALARM_PRESENT}" = "yes" ] && [ "${RTC_WAKEUP}" = "enabled" ]; } \
   || [ "${PM_TEST}" != "absent" ] \
   || [ "${WATCHDOG_PRESENT}" = "yes" ]; then
	AUTO_WAKE_READY="yes"
fi

BLOCKERS=""
add_blocker() {
	if [ -z "${BLOCKERS}" ]; then
		BLOCKERS="$1"
	else
		BLOCKERS="${BLOCKERS},$1"
	fi
}
[ "${CPUIDLE_PRESENT}" = "no" ] && add_blocker "no_cpuidle"
[ "${RTC_WAKEALARM_PRESENT}" = "no" ] && add_blocker "no_rtc_wakealarm"
if [ "${RTC_WAKEALARM_PRESENT}" = "yes" ] && [ "${RTC_WAKEUP}" != "enabled" ]; then
	add_blocker "rtc_wakeup_disabled"
fi
[ "${PM_TEST}" = "absent" ] && add_blocker "no_pm_test"
[ "${WATCHDOG_PRESENT}" = "no" ] && add_blocker "no_watchdog"
[ "${PMU_BOUND}" -eq 0 ] && add_blocker "no_exynos_pmu_bind"
[ "${NO_SUSPEND_POLICY}" = "AllowSuspend=no" ] && add_blocker "userspace_no_suspend"
[ -z "${BLOCKERS}" ] && BLOCKERS="none"

read_stats_line() {
	local out="" key val
	for key in success fail failed_freeze failed_prepare failed_suspend \
	           failed_suspend_late failed_suspend_noirq failed_resume \
	           failed_resume_early failed_resume_noirq \
	           last_failed_step last_failed_dev last_failed_errno; do
		val=$(read_trimmed "${STATS_DIR}/${key}" "")
		[ -z "${val}" ] && val="<empty>"
		out="${out} ${key}=${val}"
	done
	printf '%s' "${out# }"
}

STATS_LINE=$(read_stats_line)

print_report() {
	echo "SUSPEND_PROBE_MODE=${MODE}"
	echo "CONFIG_SOURCE=${CFG_SOURCE}"
	echo "KERNEL_CONFIG: SUSPEND=${CFG_SUSPEND} SUSPEND_FREEZER=${CFG_SUSPEND_FREEZER} PM_SLEEP=${CFG_PM_SLEEP} PM_SLEEP_SMP=${CFG_PM_SLEEP_SMP} PM_GENERIC_DOMAINS=${CFG_PM_GENERIC_DOMAINS} PM_GENERIC_DOMAINS_SLEEP=${CFG_PM_GENERIC_DOMAINS_SLEEP} CPU_IDLE=${CFG_CPU_IDLE} NO_HZ_IDLE=${CFG_NO_HZ_IDLE} PM_DEBUG=${CFG_PM_DEBUG} WATCHDOG=${CFG_WATCHDOG} EXYNOS_PMU=${CFG_EXYNOS_PMU} EXYNOS_PM_DOMAINS=${CFG_EXYNOS_PM_DOMAINS} RTC_DRV_S2MPS23_ACPM=${CFG_RTC_S2MPS23} KEYBOARD_S2MPS23_ACPM=${CFG_KEY_S2MPS23} REGULATOR_S2MPS2X_ACPM=${CFG_REG_S2MPS2X}"
	echo "SYS_POWER: state='${POWER_STATE}' mem_sleep='${MEM_SLEEP}' wakeup_count='${WAKEUP_COUNT}' pm_test='${PM_TEST}'"
	echo "SUSPEND_STATS: ${STATS_LINE}"
	echo "CPUIDLE: present=${CPUIDLE_PRESENT} driver=${CPUIDLE_DRIVER} governor=${CPUIDLE_GOVERNOR}"
	echo "RTC0: name='${RTC_NAME}' wakealarm=${RTC_WAKEALARM_PRESENT} wakeup_attr='${RTC_WAKEUP}' alarmtimer=${RTC_ALARMTIMER}"
	echo "PLATFORM: exynos_pmu_bound=${PMU_BOUND} psci_system_suspend=${PSCI_SYSTEM_SUSPEND} watchdog=${WATCHDOG_PRESENT} wakeup_enabled_devs=${WAKE_DEV_ENABLED} policy=${NO_SUSPEND_POLICY}"
	echo "SUMMARY: auto_wake_ready=${AUTO_WAKE_READY} blockers=${BLOCKERS}"
}

print_report

if [ "${MODE}" = "report" ]; then
	exit 0
fi

# Guarded --try-suspend path
STATE_FILE="${POWER_DIR}/state"
if [ ! -w "${STATE_FILE}" ]; then
	echo "SUSPEND_TRY_RESULT=FAIL state=${TARGET_STATE} reason=state_not_writable path=${STATE_FILE}" >&2
	exit 1
fi

HAVE_GUARD=0
if [ -n "${PM_TEST_LEVEL}" ]; then
	if [ ! -w "${POWER_DIR}/pm_test" ]; then
		echo "SUSPEND_TRY_RESULT=FAIL state=${TARGET_STATE} reason=pm_test_unavailable" >&2
		exit 1
	fi
	PM_TEST_PATH_ACTIVE="${POWER_DIR}/pm_test"
	printf '%s\n' "${PM_TEST_LEVEL}" > "${PM_TEST_PATH_ACTIVE}"
	HAVE_GUARD=1
elif [ "${RTC_WAKEALARM_PRESENT}" = "yes" ] && [ "${RTC_WAKEUP}" = "enabled" ] && [ -w "${RTC0_DIR}/wakealarm" ]; then
	NOW_EPOCH=$(date +%s)
	printf '0\n' > "${RTC0_DIR}/wakealarm"
	printf '%s\n' "$((NOW_EPOCH + WAKE_SECS))" > "${RTC0_DIR}/wakealarm"
	HAVE_GUARD=1
elif [ "${ALLOW_MANUAL_WAKE}" -eq 1 ]; then
	HAVE_GUARD=1
fi

if [ "${HAVE_GUARD}" -ne 1 ]; then
	echo "SUSPEND_TRY_RESULT=REFUSED state=${TARGET_STATE} reason=no_auto_wake_guard wakealarm=${RTC_WAKEALARM_PRESENT} pm_test=${PM_TEST} hint='add --pm-test LEVEL or --allow-manual-wake at physical console'" >&2
	exit 1
fi

DMESG_BEFORE=0
if DMESG_OUT_PRE=$("${DMESG_CMD}" 2>/dev/null || true); then
	DMESG_BEFORE=$(printf '%s\n' "${DMESG_OUT_PRE}" | wc -l | tr -d ' ')
fi

SUCCESS_BEFORE=$(read_trimmed "${STATS_DIR}/success" "0")
FAIL_BEFORE=$(read_trimmed "${STATS_DIR}/fail" "0")

WRITE_RC=0
if [ -n "${P3S_STATE_WRITER:-}" ]; then
	"${P3S_STATE_WRITER}" "${TARGET_STATE}" "${STATE_FILE}" || WRITE_RC=$?
else
	printf '%s\n' "${TARGET_STATE}" > "${STATE_FILE}" || WRITE_RC=$?
fi

STATS_AFTER=$(read_stats_line)
SUCCESS_AFTER=$(read_trimmed "${STATS_DIR}/success" "0")
FAIL_AFTER=$(read_trimmed "${STATS_DIR}/fail" "0")
LAST_STEP=$(read_trimmed "${STATS_DIR}/last_failed_step" "")
LAST_DEV=$(read_trimmed "${STATS_DIR}/last_failed_dev" "")
LAST_ERRNO=$(read_trimmed "${STATS_DIR}/last_failed_errno" "0")

echo "SUSPEND_STATS_AFTER: ${STATS_AFTER}"
if DMESG_OUT_POST=$("${DMESG_CMD}" 2>/dev/null || true); then
	echo "DMESG_TAIL:"
	printf '%s\n' "${DMESG_OUT_POST}" | tail -n +$((DMESG_BEFORE + 1)) | head -n 40
fi

if [ "${WRITE_RC}" -ne 0 ] || [ "${FAIL_AFTER}" != "${FAIL_BEFORE}" ]; then
	echo "SUSPEND_TRY_RESULT=FAIL state=${TARGET_STATE} write_rc=${WRITE_RC} success_before=${SUCCESS_BEFORE} success_after=${SUCCESS_AFTER} fail_before=${FAIL_BEFORE} fail_after=${FAIL_AFTER} step='${LAST_STEP}' dev='${LAST_DEV}' errno=${LAST_ERRNO}" >&2
	exit 1
fi

if [ -z "${PM_TEST_LEVEL}" ] && [ "${SUCCESS_AFTER}" -le "${SUCCESS_BEFORE}" ]; then
	echo "SUSPEND_TRY_RESULT=FAIL state=${TARGET_STATE} reason=success_count_did_not_increment success_before=${SUCCESS_BEFORE} success_after=${SUCCESS_AFTER}" >&2
	exit 1
fi

echo "SUSPEND_TRY_RESULT=PASS state=${TARGET_STATE} success_before=${SUCCESS_BEFORE} success_after=${SUCCESS_AFTER} fail_after=${FAIL_AFTER}"
exit 0
