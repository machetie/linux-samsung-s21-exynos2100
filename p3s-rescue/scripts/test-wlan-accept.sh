#!/bin/bash
# SPDX-License-Identifier: GPL-2.0
#
# Host-side test and fault-injection suite for p3s-wlan-accept.sh (#52).
#
# Usage: p3s-rescue/scripts/test-wlan-accept.sh

set -uo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "$0")" && pwd)
ACCEPT_BIN="${SCRIPT_DIR}/p3s-wlan-accept.sh"

PASS=0
FAIL=0
ok()  { echo "PASS: $*"; PASS=$((PASS + 1)); }
bad() { echo "FAIL: $*"; FAIL=$((FAIL + 1)); }

[ -f "${ACCEPT_BIN}" ] || { echo "FAIL: missing ${ACCEPT_BIN}" >&2; exit 1; }

TEST_TMP=$(mktemp -d "/tmp/p3s-test-wlan-accept.XXXXXX")
trap 'rm -rf "${TEST_TMP}"' EXIT

setup_env() {
	local d="$1"
	rm -rf "${d}"
	mkdir -p "${d}/sys/bus/pci/devices/0000:01:00.0" \
	         "${d}/sys/bus/pci/drivers/brcmfmac" \
	         "${d}/sys/class/net/ncm0" \
	         "${d}/sys/class/net/wlan0/device" \
	         "${d}/sys/class/udc/10e00000.usb" \
	         "${d}/proc" "${d}/bin"

	echo "0x14e4" > "${d}/sys/bus/pci/devices/0000:01:00.0/vendor"
	echo "0x4441" > "${d}/sys/bus/pci/devices/0000:01:00.0/device"
	echo "up" > "${d}/sys/class/net/ncm0/operstate"
	echo "configured" > "${d}/sys/class/udc/10e00000.usb/state"
	echo "down" > "${d}/sys/class/net/wlan0/operstate"
	ln -s ../../../../bus/pci/drivers/brcmfmac "${d}/sys/bus/pci/devices/0000:01:00.0/driver"
	ln -s ../../../../bus/pci/drivers/brcmfmac "${d}/sys/class/net/wlan0/device/driver"

	cat > "${d}/proc/net_tcp" <<'EOF'
  sl  local_address rem_address   st
   0: 00000000:0016 00000000:0000 0A
EOF
	: > "${d}/proc/net_tcp6"
	: > "${d}/dmesg.log"
	echo "[   12.000000] brcmfmac 0000:01:00.0: Direct firmware load succeeded" > "${d}/dmesg.log"
	: > "${d}/wlan_ip"

	cat > "${d}/bin/mock-pcie-init" <<'EOF'
#!/bin/sh
exit 0
EOF
	cat > "${d}/bin/mock-dmesg" <<'EOF'
#!/bin/sh
cat "${MOCK_DMESG_FILE:-/dev/null}"
EOF
	cat > "${d}/bin/mock-iw" <<'EOF'
#!/bin/sh
if [ "${MOCK_HIDE_SSID:-0}" = "1" ]; then
	echo "BSS 00:11:22:33:44:55(on wlan0)"
	echo "	SSID: OTHER_NET"
else
	echo "BSS 00:11:22:33:44:55(on wlan0)"
	echo "	SSID: MINDSTORMS"
fi
EOF
	cat > "${d}/bin/mock-ip" <<'EOF'
#!/bin/sh
if [ "$1" = "link" ]; then exit 0; fi
ip_val=$(cat "${MOCK_WLAN_IP_FILE}" 2>/dev/null || true)
[ -n "${ip_val}" ] && echo "3: wlan0    inet ${ip_val}/24 brd 192.168.1.255 scope global dynamic wlan0"
EOF
	cat > "${d}/bin/mock-nmcli" <<'EOF'
#!/bin/sh
case "$*" in
*"connection show"*)
	if [ "${MOCK_NO_PROFILE:-0}" = "1" ]; then
		exit 0
	fi
	if [ "$*" = "-g connection.autoconnect connection show MINDSTORMS" ]; then
		echo "yes"
	elif [ "$*" = "-g 802-11-wireless.ssid connection show MINDSTORMS" ]; then
		echo "MINDSTORMS"
	else
		echo "MINDSTORMS:802-11-wireless"
	fi
	;;
*"connection up"*)
	echo "192.168.178.42" > "${MOCK_WLAN_IP_FILE}"
	echo "MINDSTORMS" > "${MOCK_ACTIVE_CONN_FILE}"
	;;
*"device status"*)
	ac=$(cat "${MOCK_ACTIVE_CONN_FILE}" 2>/dev/null || true)
	echo "wlan0:${ac:-}"
	;;
esac
EOF
	cat > "${d}/bin/mock-sleep" <<'EOF'
#!/bin/sh
exit 0
EOF
	chmod 0755 "${d}/bin/"*
}

run_wlan() {
	local d="$1"; shift
	MOCK_DMESG_FILE="${d}/dmesg.log" \
	MOCK_WLAN_IP_FILE="${d}/wlan_ip" \
	MOCK_ACTIVE_CONN_FILE="${d}/active_conn" \
	P3S_WLAN_PCI_DIR="${d}/sys/bus/pci/devices" \
	P3S_WLAN_NET_DIR="${d}/sys/class/net" \
	P3S_WLAN_UDC_DIR="${d}/sys/class/udc" \
	P3S_WLAN_PROC_NET_TCP="${d}/proc/net_tcp" \
	P3S_WLAN_PROC_NET_TCP6="${d}/proc/net_tcp6" \
	P3S_WLAN_IFACE_TIMEOUT="${P3S_WLAN_IFACE_TIMEOUT:-0}" \
	P3S_WLAN_PCIE_INIT_CMD="${d}/bin/mock-pcie-init" \
	P3S_WLAN_DMESG_CMD="${d}/bin/mock-dmesg" \
	P3S_WLAN_IW_CMD="${d}/bin/mock-iw" \
	P3S_WLAN_IP_CMD="${d}/bin/mock-ip" \
	P3S_WLAN_NMCLI_CMD="${d}/bin/mock-nmcli" \
	P3S_WLAN_SLEEP_CMD="${d}/bin/mock-sleep" \
	bash "${ACCEPT_BIN}" --connect-timeout 2 "$@"
}

# Case 1a: Positive full accept
c1="${TEST_TMP}/c1"
setup_env "${c1}"
out=$(run_wlan "${c1}" 2>&1)
rc=$?
if [ "${rc}" -eq 0 ] && printf '%s\n' "${out}" | grep -q 'wlan_ip=192.168.178.42' && printf '%s\n' "${out}" | grep -q 'RESULT=PASS'; then
	ok "case 1a (positive): 14e4:4441 + fw OK + scan MINDSTORMS + NM connect + SSH + USB-SSH -> PASS"
else
	bad "case 1a failed (rc=${rc}): ${out}"
fi

# Case 1b: Positive post-reboot autoconnect verification
c1b="${TEST_TMP}/c1b"
setup_env "${c1b}"
echo "192.168.178.42" > "${c1b}/wlan_ip"
echo "MINDSTORMS" > "${c1b}/active_conn"
out=$(run_wlan "${c1b}" --verify-autoconnect 2>&1)
rc=$?
if [ "${rc}" -eq 0 ] && printf '%s\n' "${out}" | grep -q 'autoconnect verified' && printf '%s\n' "${out}" | grep -q 'RESULT=PASS'; then
	ok "case 1b (positive): post-reboot --verify-autoconnect passes cleanly"
else
	bad "case 1b failed (rc=${rc}): ${out}"
fi

# Case 2: Negative control - PCI 14e4:4441 missing
c2="${TEST_TMP}/c2"
setup_env "${c2}"
rm -rf "${c2}/sys/bus/pci/devices/0000:01:00.0"
out=$(run_wlan "${c2}" 2>&1)
rc=$?
if [ "${rc}" -ne 0 ] && printf '%s\n' "${out}" | grep -q 'pci-id-missing'; then
	ok "case 2 (negative): missing 14e4:4441 detected"
else
	bad "case 2 failed (rc=${rc}): ${out}"
fi

# Case 3: Negative control - firmware error -2 (-ENOENT)
c3="${TEST_TMP}/c3"
setup_env "${c3}"
echo "[   12.100000] brcmfmac 0000:01:00.0: Direct firmware load for brcm/brcmfmac4389-pcie.bin failed with error -2" >> "${c3}/dmesg.log"
out=$(run_wlan "${c3}" 2>&1)
rc=$?
if [ "${rc}" -ne 0 ] && printf '%s\n' "${out}" | grep -q 'fw-load-enoent'; then
	ok "case 3 (negative): firmware -2 (-ENOENT) detected"
else
	bad "case 3 failed (rc=${rc}): ${out}"
fi

# Case 3b: Positive - non-fatal regulatory.db -2 does not trigger fw-load-enoent
c3b="${TEST_TMP}/c3b"
setup_env "${c3b}"
echo "[    1.500000] regulatory: Direct firmware load for regulatory.db failed with error -2" >> "${c3b}/dmesg.log"
out=$(run_wlan "${c3b}" 2>&1)
rc=$?
if [ "${rc}" -eq 0 ] && printf '%s\n' "${out}" | grep -q 'RESULT=PASS'; then
	ok "case 3b (positive): non-fatal regulatory.db -2 ignored"
else
	bad "case 3b failed (rc=${rc}): ${out}"
fi

# Case 4: Negative control - MINDSTORMS absent from iw scan
c4="${TEST_TMP}/c4"
setup_env "${c4}"
out=$(MOCK_HIDE_SSID=1 run_wlan "${c4}" 2>&1)
rc=$?
if [ "${rc}" -ne 0 ] && printf '%s\n' "${out}" | grep -q 'ssid-not-seen'; then
	ok "case 4 (negative): absent MINDSTORMS scan detected"
else
	bad "case 4 failed (rc=${rc}): ${out}"
fi

# Case 5: Negative control - missing NetworkManager profile
c5="${TEST_TMP}/c5"
setup_env "${c5}"
out=$(MOCK_NO_PROFILE=1 run_wlan "${c5}" 2>&1)
rc=$?
if [ "${rc}" -ne 0 ] && printf '%s\n' "${out}" | grep -q 'nm-profile-missing'; then
	ok "case 5 (negative): missing NetworkManager profile detected"
else
	bad "case 5 failed (rc=${rc}): ${out}"
fi

# Case 6: Negative control - autoconnect failed after reboot
c6="${TEST_TMP}/c6"
setup_env "${c6}"
out=$(run_wlan "${c6}" --verify-autoconnect 2>&1)
rc=$?
if [ "${rc}" -ne 0 ] && printf '%s\n' "${out}" | grep -q 'autoconnect-failed'; then
	ok "case 6 (negative): missing post-reboot autoconnect detected"
else
	bad "case 6 failed (rc=${rc}): ${out}"
fi

# Case 7: Negative control - USB-SSH dropped
c7="${TEST_TMP}/c7"
setup_env "${c7}"
echo "down" > "${c7}/sys/class/net/ncm0/operstate"
out=$(run_wlan "${c7}" 2>&1)
rc=$?
if [ "${rc}" -ne 0 ] && printf '%s\n' "${out}" | grep -q 'usb-ssh-degraded'; then
	ok "case 7 (negative): dropped USB-SSH detected"
else
	bad "case 7 failed (rc=${rc}): ${out}"
fi

# Case 7b: No USB cable attached (UDC state "not attached") skips USB-SSH cleanly (#159)
c7b="${TEST_TMP}/c7b"
setup_env "${c7b}"
echo "not attached" > "${c7b}/sys/class/udc/10e00000.usb/state"
echo "down" > "${c7b}/sys/class/net/ncm0/operstate"
out=$(run_wlan "${c7b}" 2>&1)
rc=$?
if [ "${rc}" -eq 0 ] \
   && printf '%s\n' "${out}" | grep -q 'usb-ssh: skipped (no USB cable attached) (before)' \
   && printf '%s\n' "${out}" | grep -q 'usb-ssh: skipped (no USB cable attached) (after)' \
   && ! printf '%s\n' "${out}" | grep -q 'usb-ssh-degraded'; then
	ok "case 7b (positive, no USB cable): UDC not attached skips USB-SSH cleanly"
else
	bad "case 7b failed (rc=${rc}): ${out}"
fi

# Case 8: Delayed wlan0 creation during async firmware load
c8d="${TEST_TMP}/case8d"
setup_env "${c8d}"
rm -rf "${c8d}/sys/class/net/wlan0"
cat > "${c8d}/bin/mock-sleep" <<EOF
#!/bin/sh
mkdir -p "${c8d}/sys/class/net/wlan0/device"
echo "down" > "${c8d}/sys/class/net/wlan0/operstate"
ln -s ../../../../bus/pci/drivers/brcmfmac "${c8d}/sys/class/net/wlan0/device/driver"
exit 0
EOF
chmod 0755 "${c8d}/bin/mock-sleep"
out=$(P3S_WLAN_IFACE_TIMEOUT=3 run_wlan "${c8d}" 2>&1)
rc=$?
if [ "${rc}" -eq 0 ] && printf '%s\n' "${out}" | grep -q 'RESULT=PASS'; then
	ok "case 8d (async firmware load): delayed wlan0 creation detected within timeout"
else
	bad "case 8d failed (rc=${rc}): ${out}"
fi

# Case 8e: IPv6-only sshd listener in /proc/net/tcp6
c8e="${TEST_TMP}/case8e"
setup_env "${c8e}"
: > "${c8e}/proc/net_tcp"
cat > "${c8e}/proc/net_tcp6" <<'EOF'
  sl  local_address                         remote_address                        st
   0: 00000000000000000000000000000000:0016 00000000000000000000000000000000:0000 0A
EOF
out=$(run_wlan "${c8e}" 2>&1)
rc=$?
if [ "${rc}" -eq 0 ] && printf '%s\n' "${out}" | grep -q 'RESULT=PASS'; then
	ok "case 8e (IPv6 sshd socket): proc/net/tcp6 dual-stack listener accepted"
else
	bad "case 8e failed (rc=${rc}): ${out}"
fi

# Case 9: Syntax check
if bash -n "${ACCEPT_BIN}"; then
	ok "case 9: bash -n passed on p3s-wlan-accept.sh"
else
	bad "case 9: syntax error in p3s-wlan-accept.sh"
fi

echo "### test-wlan-accept summary: ${PASS} passed, ${FAIL} failed"
[ "${FAIL}" -eq 0 ]
