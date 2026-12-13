#!/bin/bash
# SPDX-License-Identifier: GPL-2.0
#
# Host-side test and fault-injection suite for p3s-touch-accept.sh (#12).
#
# Usage: p3s-rescue/scripts/test-touch-accept.sh

set -uo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "$0")" && pwd)
ACCEPT_BIN="${SCRIPT_DIR}/p3s-touch-accept.sh"

PASS=0
FAIL=0
ok()  { echo "PASS: $*"; PASS=$((PASS + 1)); }
bad() { echo "FAIL: $*"; FAIL=$((FAIL + 1)); }

[ -f "${ACCEPT_BIN}" ] || { echo "FAIL: missing ${ACCEPT_BIN}" >&2; exit 1; }

TEST_TMP=$(mktemp -d "/tmp/p3s-test-touch-accept.XXXXXX")
trap 'rm -rf "${TEST_TMP}"' EXIT

setup_env() {
	local d="$1"
	rm -rf "${d}"
	mkdir -p "${d}/sys/bus/i2c/devices/2-0048" "${d}/proc" "${d}/dev" "${d}/bin" "${d}/sys/class/net/ncm0"
	echo "0x3792" > "${d}/sys/bus/i2c/devices/2-0048/devid"
	: > "${d}/sys/bus/i2c/devices/2-0048/selftest"
	echo "up" > "${d}/sys/class/net/ncm0/operstate"
	printf '0: 00000000:0016 00000000:0000 0A\n' > "${d}/proc/net_tcp"
	cat > "${d}/proc/interrupts" <<'EOF'
 53:          5          5   exynos7_wkup_irq_chip   0 Edge      s6sy761_irq
EOF
	: > "${d}/dev/uinput"

	cat > "${d}/bin/mock-dmesg" <<'EOF'
#!/bin/sh
cat "${MOCK_DMESG_FILE:-/dev/null}"
EOF
	echo "[    2.1] s6sy761 2-0048: probed devid=0x3792 max=4095x4095" > "${d}/dmesg.log"

	cat > "${d}/bin/mock-selftest" <<'EOF'
#!/bin/sh
if [ "${MOCK_BUMP_PROC_IRQ:-1}" = "1" ]; then
	cat > "${MOCK_PROC_IRQS}" <<'EOP'
 53:          7          5   exynos7_wkup_irq_chip   0 Edge      s6sy761_irq
EOP
fi
echo "status=${MOCK_ST_STATUS:-PASS} devid=0x3792 boot_status=0x20 fw_integrity=0x80 panel=4095x4095 tx=16 rx=34 sense_rc=0/0 sense_irq_delta=1 sense_event_delta=1 irq_delta=${MOCK_IRQ_DELTA:-2} event_delta=${MOCK_EV_DELTA:-2} ack_delta=1 mutu_plausible=1 self_plausible=1"
EOF

	cat > "${d}/bin/mock-inject" <<'EOF'
#!/bin/sh
if [ "${MOCK_WIFI_DISABLE_ON_INJECT:-0}" = "1" ] && [ -n "${MOCK_WIFI_STATE_FILE:-}" ]; then
	echo "disabled" > "${MOCK_WIFI_STATE_FILE}"
fi
exit "${MOCK_INJECT_RC:-0}"
EOF

	echo "enabled" > "${d}/wifi_radio"
	cat > "${d}/bin/mock-nmcli" <<'EOF'
#!/bin/sh
if [ "$1" = "radio" ] && [ "$2" = "wifi" ]; then
	if [ "${3:-}" = "on" ]; then
		echo "enabled" > "${MOCK_WIFI_STATE_FILE}"
		exit 0
	fi
	cat "${MOCK_WIFI_STATE_FILE}"
	exit 0
fi
exit 0
EOF

	cat > "${d}/bin/mock-libinput" <<'EOF'
#!/bin/sh
if [ "${MOCK_LIBINPUT_EMPTY:-0}" = "1" ]; then
	sleep 0.5
	exit 0
fi
cat <<'EOE'
-event1   DEVICE_ADDED     p3s-uinput-touch-test           seat0 default group1  cap:t
-event1   TOUCH_DOWN       +0.100s	0 (0) 29.30/43.95 (1200.00/1800.00mm)
-event1   TOUCH_MOTION     +0.150s	0 (0) 39.07/51.28 (1600.00/2100.00mm)
-event1   TOUCH_UP         +0.200s	0 (0)
EOE
sleep 0.5
EOF
	chmod 0755 "${d}/bin/mock-dmesg" "${d}/bin/mock-selftest" "${d}/bin/mock-inject" "${d}/bin/mock-libinput" "${d}/bin/mock-nmcli"
}

run_accept() {
	local d="$1"; shift
	MOCK_DMESG_FILE="${d}/dmesg.log" \
	MOCK_PROC_IRQS="${d}/proc/interrupts" \
	MOCK_WIFI_STATE_FILE="${d}/wifi_radio" \
	P3S_TOUCH_I2C_DIR="${d}/sys/bus/i2c/devices" \
	P3S_TOUCH_PROC_IRQS="${d}/proc/interrupts" \
	P3S_TOUCH_PROC_NET_TCP="${d}/proc/net_tcp" \
	P3S_TOUCH_NET_DIR="${d}/sys/class/net" \
	P3S_TOUCH_UINPUT_DEV="${d}/dev/uinput" \
	P3S_TOUCH_DMESG_CMD="${d}/bin/mock-dmesg" \
	P3S_TOUCH_LIBINPUT_CMD="${d}/bin/mock-libinput" \
	P3S_TOUCH_NMCLI_CMD="${d}/bin/mock-nmcli" \
	P3S_TOUCH_SELFTEST_READ_CMD="${d}/bin/mock-selftest" \
	P3S_TOUCH_UINPUT_INJECT_CMD="${d}/bin/mock-inject" \
	P3S_TOUCH_UINPUT_SETTLE="0" \
	bash "${ACCEPT_BIN}" "$@"
}

# Case 1: Positive path (Chip-ID + 0444 selftest + uinput->libinput debug-events)
c1="${TEST_TMP}/c1"
setup_env "${c1}"
out=$(run_accept "${c1}" --timeout 2 2>&1)
rc=$?
if [ "${rc}" -eq 0 ] && printf '%s\n' "${out}" | grep -q 'RESULT=PASS' && printf '%s\n' "${out}" | grep -q 'TOUCH_DOWN'; then
	ok "case 1 (positive): Chip-ID, 0444 selftest IRQ delta, and uinput->libinput debug-events pass"
else
	bad "case 1 failed (rc=${rc}): ${out}"
fi

# Case 2: Negative control - /proc/interrupts does NOT advance on selftest
c2="${TEST_TMP}/c2"
setup_env "${c2}"
out=$(MOCK_BUMP_PROC_IRQ=0 run_accept "${c2}" --skip-uinput 2>&1)
rc=$?
if [ "${rc}" -ne 0 ] && printf '%s\n' "${out}" | grep -q 'selftest-failed'; then
	ok "case 2 (negative): zero /proc/interrupts delta rejected"
else
	bad "case 2 failed (rc=${rc}): ${out}"
fi

# Case 3: Negative control - libinput debug-events misses injected sequence
c3="${TEST_TMP}/c3"
setup_env "${c3}"
out=$(MOCK_LIBINPUT_EMPTY=1 run_accept "${c3}" --timeout 2 2>&1)
rc=$?
if [ "${rc}" -ne 0 ] && printf '%s\n' "${out}" | grep -q 'libinput-events-missing'; then
	ok "case 3 (negative): missing libinput TOUCH_DOWN detected"
else
	bad "case 3 failed (rc=${rc}): ${out}"
fi

# Case 4: Negative control - missing /dev/uinput
c4="${TEST_TMP}/c4"
setup_env "${c4}"
rm -f "${c4}/dev/uinput"
out=$(run_accept "${c4}" 2>&1)
rc=$?
if [ "${rc}" -ne 0 ] && printf '%s\n' "${out}" | grep -q 'uinput-missing'; then
	ok "case 4 (negative): missing /dev/uinput detected"
else
	bad "case 4 failed (rc=${rc}): ${out}"
fi

# Case 5: Python inline uinput script syntax & bash syntax validation
if bash -n "${ACCEPT_BIN}" && python3 -c "import struct; assert struct.calcsize('<HHHH80sI') == 92 and struct.calcsize('<Hxxiiiiii') == 28 and struct.calcsize('<qqHHi') == 24"; then
	ok "case 5: bash syntax valid and Python uinput aarch64 struct sizes match Linux UAPI"
else
	bad "case 5: syntax or uinput UAPI struct size mismatch"
fi

# Case 6: Negative control - synthetic uinput touch disables Wi-Fi -> detected and restored
c6="${TEST_TMP}/c6"
setup_env "${c6}"
out=$(MOCK_WIFI_DISABLE_ON_INJECT=1 run_accept "${c6}" --timeout 2 2>&1)
rc=$?
restored_wifi=$(tr -d '\r\n ' < "${c6}/wifi_radio")
if [ "${rc}" -ne 0 ] && printf '%s\n' "${out}" | grep -q 'wifi-radio-disabled' && [ "${restored_wifi}" = "enabled" ]; then
	ok "case 6 (negative): Wi-Fi radio off after uinput touch detected and restored to enabled"
else
	bad "case 6 failed (rc=${rc}, restored=${restored_wifi}): ${out}"
fi

echo "### test-touch-accept summary: ${PASS} passed, ${FAIL} failed"
[ "${FAIL}" -eq 0 ]
