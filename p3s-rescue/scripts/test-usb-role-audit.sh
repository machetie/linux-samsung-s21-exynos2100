#!/bin/sh
# SPDX-License-Identifier: GPL-2.0
#
# Host-side regression guard for #217 (p3s USB role switch and charging audit).
# Verifies that:
#   1. exynos2100-p3s.dts keeps &usb_dwc3 at dr_mode = "otg" with
#      usb-role-switch and keeps typec@66 with maxim,max77705-typec and
#      usb-role-switch = <&usb_dwc3>.
#   2. arch/arm64/configs/p3s_rescue_defconfig preserves CONFIG_USB_DWC3=y,
#      CONFIG_USB_DWC3_DUAL_ROLE=y, CONFIG_USB_DWC3_EXYNOS=y,
#      CONFIG_USB_ROLE_SWITCH=y, CONFIG_TYPEC=y, and CONFIG_TYPEC_MAX77705=y.
#   3. Documentation/p3s/STATUS.md keeps USB, SSH at ✅ with a non-empty
#      Open cell citing #217 (without premature host-enumeration/PD claims).
#   4. Documentation/p3s/status-details.md documents #217 live role-switch
#      cycle, max77705-typec/charger values, and unmeasured remainder.
#   5. Negative controls on temporary copies reject dr_mode leaving "otg",
#      dropped usb-role-switch from usb_dwc3 or typec@66, unset DRD/Type-C
#      defconfig symbols, cleared USB, SSH Open cell, and fabricated
#      host-device enumeration claims in docs.
#
# Usage:
#   p3s-rescue/scripts/test-usb-role-audit.sh [--repo DIR] [--no-self-test]

set -eu

SCRIPT_DIR=$(cd -- "$(dirname -- "$0")" && pwd)
SCRIPT_PATH="${SCRIPT_DIR}/$(basename -- "$0")"
DEFAULT_REPO=$(cd -- "${SCRIPT_DIR}/../.." && pwd)
REPO_DIR="${P3S_REPO_DIR:-${DEFAULT_REPO}}"
RUN_SELF_TEST=1

while [ "$#" -gt 0 ]; do
	case "$1" in
		--repo)
			REPO_DIR="$2"
			shift 2
			;;
		--no-self-test)
			RUN_SELF_TEST=0
			shift
			;;
		-h|--help)
			sed -n '2,25p' "$0"
			exit 0
			;;
		*)
			echo "test-usb-role-audit.sh: unknown argument: $1" >&2
			exit 2
			;;
	esac
done

PASS_COUNT=0
FAIL_COUNT=0

ok() {
	PASS_COUNT=$((PASS_COUNT + 1))
	echo "PASS: $1"
}

bad() {
	FAIL_COUNT=$((FAIL_COUNT + 1))
	echo "FAIL: $1" >&2
}

check_repo() {
	defconfig="${REPO_DIR}/arch/arm64/configs/p3s_rescue_defconfig"
	dts="${REPO_DIR}/arch/arm64/boot/dts/exynos/exynos2100-p3s.dts"
	dtsi="${REPO_DIR}/arch/arm64/boot/dts/exynos/exynos2100.dtsi"
	status_md="${REPO_DIR}/Documentation/p3s/STATUS.md"
	details_md="${REPO_DIR}/Documentation/p3s/status-details.md"

	for f in "$defconfig" "$dts" "$dtsi" "$status_md" "$details_md"; do
		if [ ! -f "$f" ]; then
			bad "missing required file: $f"
			return
		fi
	done

	dwc_block=$(awk '/^&usb_dwc3[[:space:]]*\{/,/^\};/' "$dts")
	typec_block=$(awk '/typec@66[[:space:]]*\{/,/\};/' "$dts")
	if [ -n "$dwc_block" ] && \
		printf '%s\n' "$dwc_block" | grep -q 'dr_mode[[:space:]]*=[[:space:]]*"otg";' && \
		printf '%s\n' "$dwc_block" | grep -q 'usb-role-switch;' && \
		printf '%s\n' "$dwc_block" | grep -q 'status[[:space:]]*=[[:space:]]*"okay";'; then
		ok "exynos2100-p3s.dts keeps &usb_dwc3 dr_mode = \"otg\" and usb-role-switch"
	else
		bad "exynos2100-p3s.dts &usb_dwc3 lost dr_mode = \"otg\" or usb-role-switch (#217)"
	fi

	if [ -n "$typec_block" ] && \
		printf '%s\n' "$typec_block" | grep -q 'maxim,max77705-typec' && \
		printf '%s\n' "$typec_block" | grep -q 'usb-role-switch[[:space:]]*=[[:space:]]*<&usb_dwc3>;' && \
		printf '%s\n' "$typec_block" | grep -q 'orientation-switch[[:space:]]*=[[:space:]]*<&usbdrd_phy>;' && \
		printf '%s\n' "$typec_block" | grep -q 'vbus-supply[[:space:]]*=[[:space:]]*<&otg_vbus>;'; then
		ok "exynos2100-p3s.dts keeps typec@66 role-switch, orientation-switch, and vbus-supply"
	else
		bad "exynos2100-p3s.dts typec@66 lost usb-role-switch or max77705 wiring (#217)"
	fi

	if grep -q '^CONFIG_USB_DWC3=y$' "$defconfig" && \
		grep -q '^CONFIG_USB_DWC3_DUAL_ROLE=y$' "$defconfig" && \
		grep -q '^CONFIG_USB_DWC3_EXYNOS=y$' "$defconfig" && \
		grep -q '^CONFIG_USB_ROLE_SWITCH=y$' "$defconfig" && \
		grep -q '^CONFIG_TYPEC=y$' "$defconfig" && \
		grep -q '^CONFIG_TYPEC_MAX77705=y$' "$defconfig"; then
		ok "p3s_rescue_defconfig preserves DWC3 DRD, USB_ROLE_SWITCH, and TYPEC_MAX77705"
	else
		bad "p3s_rescue_defconfig missing USB_ROLE_SWITCH, TYPEC_MAX77705, or USB_DWC3_DUAL_ROLE (#217)"
	fi

	usb_status_row=$(grep -E '^\|[[:space:]]*✅[[:space:]]*\|[[:space:]]*USB, SSH[[:space:]]*\|' "$status_md" || true)
	if [ -n "$usb_status_row" ] && \
		printf '%s\n' "$usb_status_row" | grep -qE '\|[^|]*#217[^|]*\|$' && \
		! printf '%s\n' "$usb_status_row" | grep -qiE 'host-mode device enumeration verified|host enumeration verified|pd renegotiation verified'; then
		ok "STATUS.md keeps USB, SSH at ✅ with open remainder (#217)"
	else
		bad "STATUS.md USB, SSH row missing ✅, #217 open remainder, or has unmeasured claim (#217)"
	fi

	usb_detail=$(grep -E '^\|[[:space:]]*USB-C rescue and SSH[[:space:]]*\|' "$details_md" || true)
	if [ -n "$usb_detail" ] && \
		printf '%s\n' "$usb_detail" | grep -q '🟢' && \
		printf '%s\n' "$usb_detail" | grep -q '#217' && \
		printf '%s\n' "$usb_detail" | grep -q 'xhci-hcd' && \
		printf '%s\n' "$usb_detail" | grep -q 'max77705-charger' && \
		printf '%s\n' "$usb_detail" | grep -q 'not measured' && \
		! printf '%s\n' "$usb_detail" | grep -qiE 'host-mode device enumeration verified|usb storage enumerated|pd renegotiation verified'; then
		ok "status-details.md documents #217 role switch, Type-C/charger state, and unmeasured remainder"
	else
		bad "status-details.md USB-C rescue and SSH row incomplete or prematurely promoted (#217)"
	fi
}

make_fixture_repo() {
	dst="$1"
	mkdir -p \
		"${dst}/arch/arm64/configs" \
		"${dst}/arch/arm64/boot/dts/exynos" \
		"${dst}/Documentation/p3s"
	cp "${REPO_DIR}/arch/arm64/configs/p3s_rescue_defconfig" "${dst}/arch/arm64/configs/"
	cp "${REPO_DIR}/arch/arm64/boot/dts/exynos/exynos2100-p3s.dts" "${dst}/arch/arm64/boot/dts/exynos/"
	cp "${REPO_DIR}/arch/arm64/boot/dts/exynos/exynos2100.dtsi" "${dst}/arch/arm64/boot/dts/exynos/"
	cp "${REPO_DIR}/Documentation/p3s/STATUS.md" "${dst}/Documentation/p3s/"
	cp "${REPO_DIR}/Documentation/p3s/status-details.md" "${dst}/Documentation/p3s/"
}

run_negative_controls() {
	tmp_base=$(mktemp -d "${TMPDIR:-/tmp}/p3s-usb-role-audit.XXXXXX")
	trap 'rm -rf -- "${tmp_base}"' EXIT

	# Case 1: dr_mode changed from "otg" to "peripheral" on &usb_dwc3
	case1="${tmp_base}/case1"
	make_fixture_repo "$case1"
	sed -i 's/dr_mode = "otg";/dr_mode = "peripheral";/' "${case1}/arch/arm64/boot/dts/exynos/exynos2100-p3s.dts"
	if "$SCRIPT_PATH" --repo "$case1" --no-self-test >/dev/null 2>&1; then
		bad "negative control 1 failed: dr_mode = \"peripheral\" was accepted"
	else
		ok "negative control 1 rejected dr_mode leaving \"otg\""
	fi

	# Case 2: usb-role-switch dropped from typec@66
	case2="${tmp_base}/case2"
	make_fixture_repo "$case2"
	sed -i '/usb-role-switch = <&usb_dwc3>;/d' "${case2}/arch/arm64/boot/dts/exynos/exynos2100-p3s.dts"
	if "$SCRIPT_PATH" --repo "$case2" --no-self-test >/dev/null 2>&1; then
		bad "negative control 2 failed: missing usb-role-switch on typec@66 was accepted"
	else
		ok "negative control 2 rejected dropped usb-role-switch"
	fi

	# Case 3: CONFIG_TYPEC_MAX77705 unset in p3s_rescue_defconfig
	case3="${tmp_base}/case3"
	make_fixture_repo "$case3"
	sed -i '/^CONFIG_TYPEC_MAX77705=y$/d' "${case3}/arch/arm64/configs/p3s_rescue_defconfig"
	if "$SCRIPT_PATH" --repo "$case3" --no-self-test >/dev/null 2>&1; then
		bad "negative control 3 failed: unset CONFIG_TYPEC_MAX77705 was accepted"
	else
		ok "negative control 3 rejected unset CONFIG_TYPEC_MAX77705"
	fi

	# Case 4: USB, SSH Open cell cleared prematurely in STATUS.md
	case4="${tmp_base}/case4"
	make_fixture_repo "$case4"
	sed -i -E 's/^(\| ✅ \| USB, SSH \|[^|]*\|).*$/\1 |/' "${case4}/Documentation/p3s/STATUS.md"
	if "$SCRIPT_PATH" --repo "$case4" --no-self-test >/dev/null 2>&1; then
		bad "negative control 4 failed: cleared USB, SSH Open cell was accepted"
	else
		ok "negative control 4 rejected cleared USB, SSH Open cell"
	fi

	# Case 5: fabricated host-mode device enumeration claim in docs
	case5="${tmp_base}/case5"
	make_fixture_repo "$case5"
	sed -i 's/not measured/host-mode device enumeration verified/' "${case5}/Documentation/p3s/status-details.md"
	if "$SCRIPT_PATH" --repo "$case5" --no-self-test >/dev/null 2>&1; then
		bad "negative control 5 failed: fabricated host-mode enumeration claim was accepted"
	else
		ok "negative control 5 rejected fabricated host-mode enumeration claim"
	fi

	rm -rf -- "$tmp_base"
	trap - EXIT
}

check_repo
if [ "$RUN_SELF_TEST" -eq 1 ]; then
	if [ "$FAIL_COUNT" -ne 0 ]; then
		bad "skipping negative controls because primary check failed"
	else
		run_negative_controls
	fi
fi

echo "Summary: ${PASS_COUNT} passed, ${FAIL_COUNT} failed"
[ "$FAIL_COUNT" -eq 0 ]
