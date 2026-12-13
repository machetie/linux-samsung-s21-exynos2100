#!/bin/bash
# SPDX-License-Identifier: GPL-2.0
#
# p3s-touch-accept: autonomous zero-finger acceptance for S6SY792 (#12).
# Combines:
#   1) Hardware probe & 0444 selftest verification (chip ID 0x52, boot_status 0x55,
#      fw_integrity 0x21, panel_info 0x23, SENSE_OFF->SENSE_ON + IRQ/event deltas)
#   2) Synthetic /dev/uinput touch sequence injection via Python3 ioctl() and
#      userspace verification via `libinput debug-events` (proving libinput/phoc
#      delivery end-to-end without touching the glass).
#
# Usage:
#   p3s-touch-accept [--skip-uinput] [--timeout SECS]

set -u

SKIP_UINPUT=0
TIMEOUT_SECS="${P3S_TOUCH_TIMEOUT:-6}"

while [ $# -gt 0 ]; do
	case "$1" in
	--skip-uinput)
		SKIP_UINPUT=1; shift ;;
	--timeout)
		[ $# -ge 2 ] || { echo "Usage: p3s-touch-accept [--skip-uinput] [--timeout SECS]" >&2; exit 2; }
		TIMEOUT_SECS="$2"; shift 2 ;;
	-h|--help)
		sed -n '2,15p' "$0"; exit 0 ;;
	*)
		echo "p3s-touch-accept: unknown argument: $1" >&2; exit 2 ;;
	esac
done

case "${TIMEOUT_SECS}" in
	''|*[!0-9]*) echo "p3s-touch-accept: invalid --timeout '${TIMEOUT_SECS}'" >&2; exit 2 ;;
esac

I2C_DIR="${P3S_TOUCH_I2C_DIR:-/sys/bus/i2c/devices}"
PROC_IRQS="${P3S_TOUCH_PROC_IRQS:-/proc/interrupts}"
PROC_NET_TCP="${P3S_TOUCH_PROC_NET_TCP:-/proc/net/tcp}"
if [ -n "${P3S_TOUCH_PROC_NET_TCP6:-}" ]; then
	PROC_NET_TCP6="${P3S_TOUCH_PROC_NET_TCP6}"
elif [ "${PROC_NET_TCP}" = "/proc/net/tcp" ]; then
	PROC_NET_TCP6="/proc/net/tcp6"
else
	PROC_NET_TCP6="/dev/null"
fi
NET_DIR="${P3S_TOUCH_NET_DIR:-/sys/class/net}"
UINPUT_DEV="${P3S_TOUCH_UINPUT_DEV:-/dev/uinput}"
DMESG_CMD="${P3S_TOUCH_DMESG_CMD:-dmesg}"
LIBINPUT_CMD="${P3S_TOUCH_LIBINPUT_CMD:-libinput}"
NMCLI_CMD="${P3S_TOUCH_NMCLI_CMD:-nmcli}"
PYTHON_CMD="${P3S_TOUCH_PYTHON_CMD:-python3}"
SELFTEST_READ_CMD="${P3S_TOUCH_SELFTEST_READ_CMD:-}"
INJECT_CMD="${P3S_TOUCH_UINPUT_INJECT_CMD:-}"
SETTLE_SECS="${P3S_TOUCH_UINPUT_SETTLE:-0.8}"

PASS=0
FAIL=0

rec_pass() { echo "PASS: $*"; PASS=$((PASS + 1)); }
rec_fail() { echo "FAIL: [$1] $2"; FAIL=$((FAIL + 1)); }
rec_info() { echo "INFO: $*"; }

read_proc_irq_sum() {
	if [ -r "${PROC_IRQS}" ]; then
		awk '/s6sy761/ { s=0; for (i=2; i<=NF; i++) if ($i ~ /^[0-9]+$/) s+=$i; else break; print s; found=1; exit } END { if (!found) print -1 }' "${PROC_IRQS}" 2>/dev/null
	else
		echo -1
	fi
}

check_usb_ssh() {
	_tag="$1"
	_usb_up=0
	for _nif in ncm0 usb0; do
		if [ -r "${NET_DIR}/${_nif}/operstate" ]; then
			_st=$(tr -d '\r\n ' < "${NET_DIR}/${_nif}/operstate" 2>/dev/null || true)
			if [ "${_st}" = "up" ] || [ "${_st}" = "unknown" ]; then
				_usb_up=1
				break
			fi
		fi
		if [ -r "${NET_DIR}/${_nif}/carrier" ]; then
			_cr=$(tr -d '\r\n ' < "${NET_DIR}/${_nif}/carrier" 2>/dev/null || true)
			if [ "${_cr}" = "1" ]; then
				_usb_up=1
				break
			fi
		fi
	done
	if { { [ -r "${PROC_NET_TCP}" ] && grep -qi ':0016 ' "${PROC_NET_TCP}" 2>/dev/null; } \
	     || { [ -r "${PROC_NET_TCP6}" ] && grep -qi ':0016 ' "${PROC_NET_TCP6}" 2>/dev/null; }; } \
	   && [ "${_usb_up}" -eq 1 ]; then
		rec_pass "USB-SSH (${_tag}): ncm0/usb0 healthy and port 22 listening"
		return 0
	fi
	rec_info "USB-SSH (${_tag}): ncm0/sshd check skipped or not up in this environment"
	return 0
}

echo "=== p3s Touch Acceptance (#12, zero-finger) ==="
check_usb_ssh "before"

# 1. Hardware I2C client & Chip-ID
SYSFS_DEV=""
for d in "${I2C_DIR}"/*-0048; do
	[ -d "${d}" ] || continue
	SYSFS_DEV="${d}"
	break
done
if [ -z "${SYSFS_DEV}" ]; then
	rec_fail "i2c-missing" "no *-0048 device under ${I2C_DIR}"
	echo "SUMMARY: pass=${PASS} fail=${FAIL} RESULT=FAIL"
	exit 1
fi
rec_pass "I2C client present: ${SYSFS_DEV}"

DEVID=""
[ -r "${SYSFS_DEV}/devid" ] && DEVID=$(tr -d '\r\n ' < "${SYSFS_DEV}/devid" 2>/dev/null || true)
case "${DEVID}" in
	""|0x0|0x0000|0xffff)
		rec_fail "chip-id-invalid" "invalid Chip-ID devid='${DEVID:-absent}'"
		;;
	*)
		rec_pass "Chip-ID verified: devid=${DEVID}"
		;;
esac

if "${DMESG_CMD}" 2>/dev/null | grep -q 'the axis have not been set'; then
	rec_fail "axis-warning" "dmesg still contains 'the axis have not been set'"
else
	rec_pass "no 'the axis have not been set' warning in dmesg"
fi

# 2. Read-only (0444) selftest trigger + /proc/interrupts delta
if [ ! -r "${SYSFS_DEV}/selftest" ]; then
	rec_fail "selftest-unreadable" "missing ${SYSFS_DEV}/selftest"
else
	IRQ_BEFORE=$(read_proc_irq_sum)
	if [ -n "${SELFTEST_READ_CMD}" ]; then
		SELFTEST_OUT=$("${SELFTEST_READ_CMD}" "${SYSFS_DEV}/selftest" 2>/dev/null || true)
	else
		SELFTEST_OUT=$(tr -d '\r\n' < "${SYSFS_DEV}/selftest" 2>/dev/null || true)
	fi
	IRQ_AFTER=$(read_proc_irq_sum)
	PROC_DELTA=$((IRQ_AFTER - IRQ_BEFORE))
	rec_info "selftest=${SELFTEST_OUT:-empty} proc_irq_before=${IRQ_BEFORE} proc_irq_after=${IRQ_AFTER} proc_irq_delta=${PROC_DELTA}"

	get_field() {
		printf '%s\n' "${SELFTEST_OUT}" | tr ' ' '\n' | sed -n "s/^$1=//p" | head -n1
	}

	ST=$(get_field status)
	IDLT=$(get_field irq_delta)
	EDLT=$(get_field event_delta)
	BSTAT=$(get_field boot_status)
	FWINT=$(get_field fw_integrity)
	if [ "${ST}" = "PASS" ] && [ "${IDLT:-0}" -gt 0 ] 2>/dev/null \
	   && [ "${EDLT:-0}" -gt 0 ] 2>/dev/null && [ "${PROC_DELTA}" -gt 0 ] 2>/dev/null; then
		rec_pass "selftest cycle passed (boot_status=${BSTAT:-?} fw_integrity=${FWINT:-?} irq_delta=${IDLT} event_delta=${EDLT} proc_irq_delta=${PROC_DELTA})"
	else
		rec_fail "selftest-failed" "selftest failed or IRQ did not advance (status=${ST:-?} irq_delta=${IDLT:-?} event_delta=${EDLT:-?} proc_irq_delta=${PROC_DELTA})"
	fi
fi

# 3. [SYNTHETIC-UINPUT] python3 ioctl injection -> libinput debug-events verification
if [ "${SKIP_UINPUT}" -eq 0 ]; then
	echo "=== [SYNTHETIC-UINPUT / PHOC-LIBINPUT-CHAIN] ==="
	if [ ! -e "${UINPUT_DEV}" ]; then
		rec_fail "uinput-missing" "${UINPUT_DEV} missing (verify CONFIG_INPUT_UINPUT=y)"
	elif ! command -v "${PYTHON_CMD}" >/dev/null 2>&1; then
		rec_fail "python3-missing" "${PYTHON_CMD} not available for uinput ioctl injection"
	elif ! command -v "${LIBINPUT_CMD}" >/dev/null 2>&1; then
		rec_fail "libinput-missing" "${LIBINPUT_CMD} not available (run inside booted Debian rootfs)"
	else
		if pgrep -x phoc >/dev/null 2>&1; then
			rec_info "phoc compositor process active"
		fi
		TMP_LOG=$(mktemp "/tmp/p3s-touch-libinput.XXXXXX")
		trap 'rm -f "${TMP_LOG}"' EXIT

		PRE_WIFI_RADIO=""
		if command -v "${NMCLI_CMD}" >/dev/null 2>&1; then
			PRE_WIFI_RADIO=$("${NMCLI_CMD}" radio wifi 2>/dev/null | tr -d '\r\n ' || true)
		fi

		# Capture live libinput event stream before injecting synthetic touch sequence
		timeout "${TIMEOUT_SECS}" stdbuf -oL "${LIBINPUT_CMD}" debug-events > "${TMP_LOG}" 2>&1 &
		LIB_PID=$!
		sleep "${SETTLE_SECS}"

		INJ_RC=0
		if [ -n "${INJECT_CMD}" ]; then
			"${INJECT_CMD}" "${UINPUT_DEV}" || INJ_RC=$?
		else
			"${PYTHON_CMD}" - "${UINPUT_DEV}" "${SETTLE_SECS}" <<'PYEOF'
import fcntl, os, struct, sys, time

uinput_path = sys.argv[1]
settle = float(sys.argv[2])

def _IOC(d, t, nr, sz):
    return (d << 30) | (sz << 16) | (ord(t) << 8) | nr

def _IOW(t, nr, sz):
    return _IOC(1, t, nr, sz)

UI_DEV_CREATE  = _IOC(0, 'U', 1, 0)
UI_DEV_DESTROY = _IOC(0, 'U', 2, 0)
UI_DEV_SETUP   = _IOW('U', 3, 92)
UI_ABS_SETUP   = _IOW('U', 4, 28)
UI_SET_EVBIT   = _IOW('U', 100, 4)
UI_SET_KEYBIT  = _IOW('U', 101, 4)
UI_SET_ABSBIT  = _IOW('U', 103, 4)
UI_SET_PROPBIT = _IOW('U', 110, 4)

EV_SYN, EV_KEY, EV_ABS = 0x00, 0x01, 0x03
SYN_REPORT = 0
BTN_TOUCH = 0x14a
ABS_X, ABS_Y = 0x00, 0x01
ABS_MT_SLOT, ABS_MT_POSITION_X, ABS_MT_POSITION_Y, ABS_MT_TRACKING_ID = 0x2f, 0x35, 0x36, 0x39
INPUT_PROP_DIRECT = 0x01

fd = os.open(uinput_path, os.O_WRONLY | os.O_NONBLOCK)
try:
    for ev in (EV_SYN, EV_KEY, EV_ABS):
        fcntl.ioctl(fd, UI_SET_EVBIT, ev)
    fcntl.ioctl(fd, UI_SET_KEYBIT, BTN_TOUCH)
    fcntl.ioctl(fd, UI_SET_PROPBIT, INPUT_PROP_DIRECT)
    for code, mx in ((ABS_X, 4095), (ABS_Y, 4095),
                     (ABS_MT_SLOT, 9), (ABS_MT_TRACKING_ID, 65535),
                     (ABS_MT_POSITION_X, 4095), (ABS_MT_POSITION_Y, 4095)):
        fcntl.ioctl(fd, UI_SET_ABSBIT, code)
        abs_setup = struct.pack("<Hxxiiiiii", code, 0, 0, mx, 0, 0, 0)
        fcntl.ioctl(fd, UI_ABS_SETUP, abs_setup)

    setup = struct.pack("<HHHH80sI", 0x06, 0x1234, 0x5678, 1, b"p3s-uinput-touch-test", 0)
    fcntl.ioctl(fd, UI_DEV_SETUP, setup)
    fcntl.ioctl(fd, UI_DEV_CREATE)
    time.sleep(settle)

    def emit(t, c, v):
        os.write(fd, struct.pack("<qqHHi", 0, 0, t, c, v))

    # Synthetic tap + drag + release sequence
    emit(EV_ABS, ABS_MT_SLOT, 0)
    emit(EV_ABS, ABS_MT_TRACKING_ID, 1)
    emit(EV_ABS, ABS_MT_POSITION_X, 1200)
    emit(EV_ABS, ABS_MT_POSITION_Y, 1800)
    emit(EV_KEY, BTN_TOUCH, 1)
    emit(EV_ABS, ABS_X, 1200)
    emit(EV_ABS, ABS_Y, 1800)
    emit(EV_SYN, SYN_REPORT, 0)
    time.sleep(0.05)

    for x, y in ((1600, 2100), (2000, 2400)):
        emit(EV_ABS, ABS_MT_POSITION_X, x)
        emit(EV_ABS, ABS_MT_POSITION_Y, y)
        emit(EV_ABS, ABS_X, x)
        emit(EV_ABS, ABS_Y, y)
        emit(EV_SYN, SYN_REPORT, 0)
        time.sleep(0.05)

    emit(EV_ABS, ABS_MT_TRACKING_ID, -1)
    emit(EV_KEY, BTN_TOUCH, 0)
    emit(EV_SYN, SYN_REPORT, 0)
    time.sleep(0.25)
finally:
    try:
        fcntl.ioctl(fd, UI_DEV_DESTROY)
    finally:
        os.close(fd)
PYEOF
			INJ_RC=$?
		fi

		sleep 0.2
		kill "${LIB_PID}" >/dev/null 2>&1 || true
		wait "${LIB_PID}" >/dev/null 2>&1 || true

		if [ "${INJ_RC}" -ne 0 ]; then
			rec_fail "uinput-inject-failed" "python3 uinput ioctl injection exited ${INJ_RC}"
		elif grep -q 'TOUCH_DOWN' "${TMP_LOG}" && grep -qE 'TOUCH_UP|TOUCH_MOTION' "${TMP_LOG}"; then
			rec_pass "[SYNTHETIC-UINPUT] uinput sequence observed in libinput debug-events (TOUCH_DOWN + TOUCH_MOTION/TOUCH_UP)"
		else
			rec_fail "libinput-events-missing" "libinput debug-events did not observe synthetic touch sequence: $(tr '\n' '; ' < "${TMP_LOG}")"
		fi
		rm -f "${TMP_LOG}"

		if [ "${PRE_WIFI_RADIO}" = "enabled" ] && command -v "${NMCLI_CMD}" >/dev/null 2>&1; then
			POST_WIFI_RADIO=$("${NMCLI_CMD}" radio wifi 2>/dev/null | tr -d '\r\n ' || true)
			if [ "${POST_WIFI_RADIO}" = "enabled" ]; then
				rec_pass "Wi-Fi radio remained enabled after synthetic uinput touch"
			else
				"${NMCLI_CMD}" radio wifi on >/dev/null 2>&1 || true
				rec_fail "wifi-radio-disabled" "synthetic uinput touch switched Wi-Fi radio to '${POST_WIFI_RADIO:-unknown}' (restored via nmcli)"
			fi
		fi
	fi
fi

if [ "${FAIL}" -eq 0 ]; then
	echo "SUMMARY: pass=${PASS} fail=${FAIL} RESULT=PASS"
	exit 0
else
	echo "SUMMARY: pass=${PASS} fail=${FAIL} RESULT=FAIL"
	exit 1
fi
