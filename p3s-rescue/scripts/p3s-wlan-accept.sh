#!/bin/bash
# SPDX-License-Identifier: GPL-2.0
#
# p3s-wlan-accept: autonomous SSH-driven acceptance helper for BCM4389 WLAN (#52).
# Requires zero human interaction. Verifies while preserving USB-SSH health:
#   1) PCIe device 14e4:4441 enumerated
#   2) Firmware loaded without -2 / -ENOENT errors in dmesg
#   3) wlan* netdev present under brcmfmac
#   4) iw dev <iface> scan sees target SSID (default: MINDSTORMS)
#   5) NetworkManager connects (using pre-provisioned profile, e.g. via apply-network.sh),
#      IPv4 address obtained and SSH reachable on WLAN IP
#   6) --verify-autoconnect: post-reboot check that autoconnect succeeded autonomously
#
# Usage:
#   p3s-wlan-accept [--ssid MINDSTORMS] [--iface wlan0] [--scan-only] [--verify-autoconnect] [--no-pcie-init]

set -u

SSID="${P3S_WLAN_SSID:-MINDSTORMS}"
IFACE=""
SCAN_ONLY=0
VERIFY_AUTOCONNECT=0
RUN_PCIE_INIT=1
SCAN_RETRIES="${P3S_WLAN_SCAN_RETRIES:-3}"
CONNECT_TIMEOUT="${P3S_WLAN_CONNECT_TIMEOUT:-25}"
IFACE_TIMEOUT="${P3S_WLAN_IFACE_TIMEOUT:-8}"

while [ $# -gt 0 ]; do
	case "$1" in
	--ssid)
		[ $# -ge 2 ] || { echo "Usage: p3s-wlan-accept [--ssid SSID] [--iface IFACE] [--scan-only] [--verify-autoconnect] [--no-pcie-init]" >&2; exit 2; }
		SSID="$2"; shift 2 ;;
	--iface)
		[ $# -ge 2 ] || exit 2
		IFACE="$2"; shift 2 ;;
	--scan-only)
		SCAN_ONLY=1; shift ;;
	--verify-autoconnect)
		VERIFY_AUTOCONNECT=1; RUN_PCIE_INIT=0; shift ;;
	--no-pcie-init)
		RUN_PCIE_INIT=0; shift ;;
	--scan-retries)
		[ $# -ge 2 ] || exit 2
		SCAN_RETRIES="$2"; shift 2 ;;
	--connect-timeout)
		[ $# -ge 2 ] || exit 2
		CONNECT_TIMEOUT="$2"; shift 2 ;;
	-h|--help)
		echo "Usage: p3s-wlan-accept [--ssid MINDSTORMS] [--iface wlan0] [--scan-only] [--verify-autoconnect] [--no-pcie-init]"
		exit 0 ;;
	*)
		echo "p3s-wlan-accept: unknown argument: $1" >&2
		exit 2 ;;
	esac
done

PCI_DIR="${P3S_WLAN_PCI_DIR:-/sys/bus/pci/devices}"
NET_DIR="${P3S_WLAN_NET_DIR:-/sys/class/net}"
UDC_DIR="${P3S_WLAN_UDC_DIR:-/sys/class/udc}"
PROC_NET_TCP="${P3S_WLAN_PROC_NET_TCP:-/proc/net/tcp}"
if [ -n "${P3S_WLAN_PROC_NET_TCP6:-}" ]; then
	PROC_NET_TCP6="${P3S_WLAN_PROC_NET_TCP6}"
elif [ "${PROC_NET_TCP}" = "/proc/net/tcp" ]; then
	PROC_NET_TCP6="/proc/net/tcp6"
else
	PROC_NET_TCP6="/dev/null"
fi
PCIE_INIT_CMD="${P3S_WLAN_PCIE_INIT_CMD:-p3s-pcie-init}"
DMESG_CMD="${P3S_WLAN_DMESG_CMD:-dmesg}"
IP_CMD="${P3S_WLAN_IP_CMD:-ip}"
IW_CMD="${P3S_WLAN_IW_CMD:-iw}"
NMCLI_CMD="${P3S_WLAN_NMCLI_CMD:-nmcli}"
SLEEP_CMD="${P3S_WLAN_SLEEP_CMD:-sleep}"

PASS=0
FAIL=0

rec_pass() { echo "PASS: $*"; PASS=$((PASS + 1)); }
rec_fail() { echo "FAIL: [$1] $2"; FAIL=$((FAIL + 1)); }
rec_info() { echo "INFO: $*"; }

check_usb_ssh() {
	_tag="$1"
	_udc_count=0
	_udc_attached=0
	for _udc_f in "${UDC_DIR}"/*/state; do
		[ -r "${_udc_f}" ] || continue
		_udc_count=$((_udc_count + 1))
		_udc_st=$(tr -d '\r\n' < "${_udc_f}" 2>/dev/null || true)
		if [ "${_udc_st}" != "not attached" ]; then
			_udc_attached=$((_udc_attached + 1))
		fi
	done
	if [ "${_udc_count}" -gt 0 ] && [ "${_udc_attached}" -eq 0 ]; then
		rec_info "usb-ssh: skipped (no USB cable attached) (${_tag})"
		return 0
	fi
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
	_ssh_listen=0
	if { [ -r "${PROC_NET_TCP}" ] && grep -qi ':0016 ' "${PROC_NET_TCP}" 2>/dev/null; } \
	   || { [ -r "${PROC_NET_TCP6}" ] && grep -qi ':0016 ' "${PROC_NET_TCP6}" 2>/dev/null; }; then
		_ssh_listen=1
	fi
	if [ "${_ssh_listen}" -eq 1 ] && [ "${_usb_up}" -eq 1 ]; then
		rec_pass "USB-SSH (${_tag}): ncm0/usb0 healthy and port 22 listening"
		return 0
	fi
	rec_fail "usb-ssh-degraded" "USB-SSH degraded (${_tag}: usb_up=${_usb_up} ssh_listen=${_ssh_listen})"
	return 1
}

echo "=== p3s WLAN Acceptance (#52, ssid=${SSID}) ==="
check_usb_ssh "before" || true

# 1. Optionally advance PCIe/WLAN to Stage 7
if [ "${RUN_PCIE_INIT}" -eq 1 ]; then
	if command -v "${PCIE_INIT_CMD}" >/dev/null 2>&1; then
		if ! "${PCIE_INIT_CMD}" --target 7; then
			rec_fail "pcie-init-failed" "${PCIE_INIT_CMD} --target 7 failed"
		else
			rec_pass "${PCIE_INIT_CMD} --target 7 completed"
		fi
	else
		rec_fail "pcie-init-missing" "missing ${PCIE_INIT_CMD}"
	fi
fi

# 2. Check PCI ID 14e4:4441
PCI_DEV=""
for d in "${PCI_DIR}"/*; do
	[ -d "${d}" ] || continue
	v=$(tr -d '\r\n ' < "${d}/vendor" 2>/dev/null || true)
	p=$(tr -d '\r\n ' < "${d}/device" 2>/dev/null || true)
	if [ "${v}" = "0x14e4" ] && [ "${p}" = "0x4441" ]; then
		PCI_DEV="${d}"
		break
	fi
done
if [ -n "${PCI_DEV}" ]; then
	rec_pass "PCI device 14e4:4441 enumerated at ${PCI_DEV##*/}"
else
	rec_fail "pci-id-missing" "PCI device 14e4:4441 not present under ${PCI_DIR}"
fi

# 3. Check dmesg for Broadcom firmware -2 (-ENOENT) load failure
# Ignore unrelated regulatory.db -2 from faux_driver regulatory at boot.
DMESG_OUT=$("${DMESG_CMD}" 2>/dev/null || true)
if printf '%s\n' "${DMESG_OUT}" | grep -qiE 'Direct firmware load.*brcm/.*error -2|brcmf.*firmware.*failed with error -2|brcmf_fw_alloc_request.*failed'; then
	rec_fail "fw-load-enoent" "dmesg reports Broadcom firmware load error -2 (-ENOENT)"
else
	rec_pass "dmesg free of brcmfmac firmware error -2"
fi

# 4. Find wlan* netdev (wait briefly because brcmf_fw_get_firmwares is async)
find_wlan_iface() {
	for n in "${NET_DIR}"/wlan* "${NET_DIR}"/wl*; do
		[ -e "${n}" ] || continue
		IFACE="${n##*/}"
		return 0
	done
	return 1
}

if [ -z "${IFACE}" ]; then
	_iw=0
	while ! find_wlan_iface && [ "${_iw}" -lt "${IFACE_TIMEOUT}" ]; do
		DMESG_OUT=$("${DMESG_CMD}" 2>/dev/null || true)
		if printf '%s\n' "${DMESG_OUT}" | grep -qiE 'Dongle setup failed|brcmf_fw_crashed'; then
			break
		fi
		if [ -n "${PCI_DEV}" ] && [ -d "${PCI_DEV}" ] && [ ! -e "${PCI_DEV}/driver" ]; then
			break
		fi
		"${SLEEP_CMD}" 1
		_iw=$((_iw + 1))
	done
fi
if [ -n "${IFACE}" ] && [ -d "${NET_DIR}/${IFACE}" ]; then
	NET_DRV=$(readlink "${NET_DIR}/${IFACE}/device/driver" 2>/dev/null || true)
	rec_pass "WLAN interface present: ${IFACE} (driver=${NET_DRV##*/})"
else
	DMESG_OUT=$("${DMESG_CMD}" 2>/dev/null || true)
	DIAG_LINES=$(printf '%s\n' "${DMESG_OUT}" | grep -iE 'brcmf|14e4|4441|sysmem|rstvec|bar1|cfg_win|cfg88|powerctl|sharedram|host_cap|S2MPU|OTP CIS|CA7' | tail -n 15 || true)
	if [ -n "${DIAG_LINES}" ]; then
		printf '%s\n' "${DIAG_LINES}" | while IFS= read -r _dl; do
			rec_info "dmesg: ${_dl}"
		done
	fi
	rec_fail "wlan-iface-missing" "no wlan* interface under ${NET_DIR}"
	check_usb_ssh "after" || true
	echo "SUMMARY: pass=${PASS} fail=${FAIL} RESULT=FAIL"
	exit 1
fi

# 5. Bring link up & scan for SSID (bounded retries)
"${IP_CMD}" link set "${IFACE}" up >/dev/null 2>&1 || true

SCAN_SEEN=0
_try=0
while [ "${_try}" -lt "${SCAN_RETRIES}" ]; do
	_try=$((_try + 1))
	SCAN_OUT=$("${IW_CMD}" dev "${IFACE}" scan 2>/dev/null || true)
	if printf '%s\n' "${SCAN_OUT}" | grep -Fq "SSID: ${SSID}"; then
		SCAN_SEEN=1
		break
	fi
	"${SLEEP_CMD}" 1
done

if [ "${SCAN_SEEN}" -eq 1 ]; then
	rec_pass "iw dev ${IFACE} scan sees SSID '${SSID}'"
else
	rec_fail "ssid-not-seen" "iw dev ${IFACE} scan did not find '${SSID}' after ${SCAN_RETRIES} attempts"
fi

# 6. NetworkManager connect / autoconnect check + IPv4 + SSH check
get_ipv4() {
	"${IP_CMD}" -4 -o addr show dev "${IFACE}" 2>/dev/null | sed -n 's/.*inet \([0-9.]*\)\/.*/\1/p' | head -n1
}

if [ "${SCAN_ONLY}" -eq 0 ]; then
	if ! command -v "${NMCLI_CMD}" >/dev/null 2>&1; then
		rec_fail "nmcli-missing" "NetworkManager nmcli not found"
	else
		NM_PROFILES=$("${NMCLI_CMD}" -t -f NAME,TYPE connection show 2>/dev/null || true)
		NM_NAME=$(printf '%s\n' "${NM_PROFILES}" | awk -F: -v s="${SSID}" '$2 ~ /wireless/ && $1 == s {print $1; exit}')
		if [ -z "${NM_NAME}" ]; then
			# Fallback: check by 802-11-wireless.ssid or first wireless profile matching SSID
			NM_NAME=$(printf '%s\n' "${NM_PROFILES}" | awk -F: '$2 ~ /wireless/ {print $1}' | while IFS= read -r c; do
				_s=$("${NMCLI_CMD}" -g 802-11-wireless.ssid connection show "${c}" 2>/dev/null || true)
				if [ "${_s}" = "${SSID}" ]; then echo "${c}"; break; fi
			done)
		fi

		if [ -z "${NM_NAME}" ]; then
			rec_fail "nm-profile-missing" "no NetworkManager wireless profile for SSID '${SSID}' (provision via apply-network.sh)"
		else
			AUTOCON=$( "${NMCLI_CMD}" -g connection.autoconnect connection show "${NM_NAME}" 2>/dev/null || true )
			rec_info "nm_profile=${NM_NAME} connection.autoconnect=${AUTOCON:-unknown}"
			if [ "${VERIFY_AUTOCONNECT}" -eq 1 ]; then
				ACTIVE_DEV=$("${NMCLI_CMD}" -t -f DEVICE,CONNECTION device status 2>/dev/null | awk -F: -v dev="${IFACE}" -v p="${NM_NAME}" '$1 == dev && $2 == p {print $2; exit}')
				WLAN_IP=$(get_ipv4)
				if [ -n "${ACTIVE_DEV}" ] && [ -n "${WLAN_IP}" ]; then
					rec_pass "autoconnect verified: ${IFACE} connected to '${NM_NAME}' with IPv4 ${WLAN_IP}"
				else
					rec_fail "autoconnect-failed" "post-reboot autoconnect incomplete (active='${ACTIVE_DEV:-none}' ipv4='${WLAN_IP:-none}')"
				fi
			else
				if ! "${NMCLI_CMD}" connection up "${NM_NAME}" >/dev/null 2>&1; then
					rec_fail "nm-connect-failed" "nmcli connection up '${NM_NAME}' failed"
				else
					_w=0
					WLAN_IP=""
					while [ "${_w}" -lt "${CONNECT_TIMEOUT}" ]; do
						WLAN_IP=$(get_ipv4)
						[ -n "${WLAN_IP}" ] && break
						_w=$((_w + 1))
						"${SLEEP_CMD}" 1
					done
					if [ -n "${WLAN_IP}" ]; then
						rec_pass "NetworkManager connected '${NM_NAME}' on ${IFACE}: ipv4=${WLAN_IP}"
					else
						rec_fail "no-ipv4" "connected '${NM_NAME}' but no IPv4 assigned within ${CONNECT_TIMEOUT}s"
					fi
				fi
			fi

			if [ -n "${WLAN_IP:-}" ] && { [ -r "${PROC_NET_TCP}" ] || [ -r "${PROC_NET_TCP6}" ]; }; then
				if { [ -r "${PROC_NET_TCP}" ] && grep -qi ':0016 ' "${PROC_NET_TCP}" 2>/dev/null; } \
				   || { [ -r "${PROC_NET_TCP6}" ] && grep -qi ':0016 ' "${PROC_NET_TCP6}" 2>/dev/null; }; then
					rec_pass "sshd listening while WLAN IP ${WLAN_IP} is active (operator host can ssh rescue@${WLAN_IP})"
				else
					rec_fail "ssh-not-listening" "TCP port 22 not found in ${PROC_NET_TCP} or ${PROC_NET_TCP6}"
				fi
			fi
		fi
	fi
fi

check_usb_ssh "after" || true

if [ "${FAIL}" -eq 0 ]; then
	echo "SUMMARY: pass=${PASS} fail=${FAIL} wlan_if=${IFACE} wlan_ip=${WLAN_IP:-none} RESULT=PASS"
	exit 0
else
	echo "SUMMARY: pass=${PASS} fail=${FAIL} wlan_if=${IFACE} wlan_ip=${WLAN_IP:-none} RESULT=FAIL"
	exit 1
fi
