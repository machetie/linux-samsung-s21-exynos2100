#!/bin/sh
# SPDX-License-Identifier: GPL-2.0
#
# Host-side regression guard for #197 (p3s GPS / NFC hardware audit).
# Verifies that:
#   1. Mainline Linux 7.3 still lacks oscclk_nfc clock binding for pn547 on
#      exynos2100 and lacks any ssp,BCM4773 / Broadcom SSP GNSS driver.
#   2. p3s_rescue_defconfig does not enable unbacked CONFIG_NFC* or CONFIG_GNSS.
#   3. exynos2100-p3s.dts and exynos2100.dtsi avoid fabricating pn547/nxp,nci,
#      oscclk_nfc, ssp,BCM4773, or gnss DT nodes.
#   4. Documentation/p3s/STATUS.md keeps GPS, NFC at ⚪.
#   5. Documentation/p3s/status-details.md records the verified stock wiring
#      (pn547@2B on hsi2c_6, gpa1-2/gpg0-1/gpp13-1/gpa4-1, oscclk_nfc,
#      BCM4773 ssp-gps-pwr-en gpp12-1) and #197.
#   6. Negative controls on temporary copies reject CONFIG_NFC=y, CONFIG_GNSS=y,
#      fabricated DT nodes, and premature STATUS.md promotion.
#
# Usage:
#   p3s-rescue/scripts/test-gps-nfc-audit.sh [--repo DIR] [--no-self-test]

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
			sed -n '2,23p' "$0"
			exit 0
			;;
		*)
			echo "test-gps-nfc-audit.sh: unknown argument: $1" >&2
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
	cmu_h="${REPO_DIR}/include/dt-bindings/clock/samsung,exynos2100-cmu.h"
	gnss_dir="${REPO_DIR}/drivers/gnss"
	status_md="${REPO_DIR}/Documentation/p3s/STATUS.md"
	details_md="${REPO_DIR}/Documentation/p3s/status-details.md"

	for f in "$defconfig" "$dts" "$dtsi" "$cmu_h" "$status_md" "$details_md"; do
		if [ ! -f "$f" ]; then
			bad "missing required file: $f"
			return
		fi
	done
	if [ ! -d "$gnss_dir" ]; then
		bad "missing required directory: $gnss_dir"
		return
	fi

	if grep -qi 'oscclk_nfc' "$cmu_h"; then
		bad "samsung,exynos2100-cmu.h unexpectedly defines oscclk_nfc; re-audit #197"
	else
		ok "samsung,exynos2100-cmu.h lacks oscclk_nfc binding (verified limit)"
	fi

	if grep -rqE 'ssp,BCM4773|BCM4773' "$gnss_dir"; then
		bad "drivers/gnss/ unexpectedly contains BCM4773 SSP driver; re-audit #197"
	else
		ok "drivers/gnss/ contains no BCM4773 SSP driver (verified limit)"
	fi

	if grep -qE '^CONFIG_(NFC|NFC_NCI|NFC_NXP_NCI|NFC_NXP_NCI_I2C|GNSS)=(y|m)' "$defconfig"; then
		bad "p3s_rescue_defconfig enables NFC/GNSS without proven clock/SSP support (#197)"
	else
		ok "p3s_rescue_defconfig keeps CONFIG_NFC* and CONFIG_GNSS unset"
	fi

	if grep -qE 'nxp,nxp-nci-i2c|nxp,pn547|pn547@|oscclk_nfc|ssp,BCM4773|ssp-gps-pwr-en|gnss@' "$dts" "$dtsi"; then
		bad "DTS fabricates unbacked NFC or GNSS node (#197)"
	else
		ok "DTS avoids fabricating unbacked pn547, nxp-nci, oscclk_nfc, BCM4773, or gnss nodes"
	fi

	if grep -qE '^\|[[:space:]]*⚪[[:space:]]*\|[[:space:]]*GPS,[[:space:]]*NFC[[:space:]]*\|.*pn547.*BCM4773' "$status_md"; then
		ok "STATUS.md keeps GPS, NFC at ⚪ with pn547 and BCM4773 audit note"
	else
		bad "STATUS.md GPS, NFC row missing ⚪, pn547, or BCM4773 citation"
	fi

	gn_detail=$(grep -E '^\|[[:space:]]*GPS,[[:space:]]*NFC[[:space:]]*\|' "$details_md" || true)
	if [ -n "$gn_detail" ] && \
		printf '%s\n' "$gn_detail" | grep -q '⚪' && \
		printf '%s\n' "$gn_detail" | grep -q '#197' && \
		printf '%s\n' "$gn_detail" | grep -q 'pn547@2B' && \
		printf '%s\n' "$gn_detail" | grep -q 'hsi2c_6' && \
		printf '%s\n' "$gn_detail" | grep -q 'gpa1-2' && \
		printf '%s\n' "$gn_detail" | grep -q 'gpg0-1' && \
		printf '%s\n' "$gn_detail" | grep -q 'gpp13-1' && \
		printf '%s\n' "$gn_detail" | grep -q 'gpa4-1' && \
		printf '%s\n' "$gn_detail" | grep -q 'oscclk_nfc' && \
		printf '%s\n' "$gn_detail" | grep -q 'BCM4773' && \
		printf '%s\n' "$gn_detail" | grep -q 'gpp12-1' && \
		printf '%s\n' "$gn_detail" | grep -q 'CONFIG_NFC' && \
		printf '%s\n' "$gn_detail" | grep -q 'CONFIG_GNSS'; then
		ok "status-details.md documents #197 NFC/GNSS wiring and mainline blockers"
	else
		bad "status-details.md GPS, NFC row incomplete for #197"
	fi

	if [ -n "$gn_detail" ] && \
		printf '%s\n' "$gn_detail" | grep -q 'v101' && \
		printf '%s\n' "$gn_detail" | grep -q 'c11676021' && \
		printf '%s\n' "$gn_detail" | grep -q '2026-12-17T08:17:02Z' && \
		printf '%s\n' "$gn_detail" | grep -q 'db0acc01-6f68-4563-b5da-812b2bca494c' && \
		printf '%s\n' "$gn_detail" | grep -q 'chips unreachable on running kernel' && \
		grep -qE '^\|[[:space:]]*2026-12-17[[:space:]]*\|.*c11676021.*#197.*2026-12-17T08:17:02Z.*chips unreachable on running kernel' "$details_md"; then
		ok "status-details.md documents #197 v101 live recheck (c11676021, 2026-12-17T08:17:02Z)"
	else
		bad "status-details.md GPS, NFC row or Sources by date missing #197 v101 recheck marker or timestamp"
	fi
}

make_fixture_repo() {
	dst="$1"
	mkdir -p \
		"${dst}/arch/arm64/configs" \
		"${dst}/arch/arm64/boot/dts/exynos" \
		"${dst}/include/dt-bindings/clock" \
		"${dst}/drivers/gnss" \
		"${dst}/Documentation/p3s"
	cp "${REPO_DIR}/arch/arm64/configs/p3s_rescue_defconfig" "${dst}/arch/arm64/configs/"
	cp "${REPO_DIR}/arch/arm64/boot/dts/exynos/exynos2100-p3s.dts" "${dst}/arch/arm64/boot/dts/exynos/"
	cp "${REPO_DIR}/arch/arm64/boot/dts/exynos/exynos2100.dtsi" "${dst}/arch/arm64/boot/dts/exynos/"
	cp "${REPO_DIR}/include/dt-bindings/clock/samsung,exynos2100-cmu.h" "${dst}/include/dt-bindings/clock/"
	cp "${REPO_DIR}/Documentation/p3s/STATUS.md" "${dst}/Documentation/p3s/"
	cp "${REPO_DIR}/Documentation/p3s/status-details.md" "${dst}/Documentation/p3s/"
}

run_negative_controls() {
	tmp_base=$(mktemp -d "${TMPDIR:-/tmp}/p3s-gps-nfc-audit.XXXXXX")
	trap 'rm -rf -- "${tmp_base}"' EXIT

	# Case 1: unbacked CONFIG_NFC=y enabled in defconfig
	case1="${tmp_base}/case1"
	make_fixture_repo "$case1"
	printf '\nCONFIG_NFC=y\n' >> "${case1}/arch/arm64/configs/p3s_rescue_defconfig"
	if "$SCRIPT_PATH" --repo "$case1" --no-self-test >/dev/null 2>&1; then
		bad "negative control 1 failed: CONFIG_NFC=y was accepted"
	else
		ok "negative control 1 rejected CONFIG_NFC=y"
	fi

	# Case 2: unbacked CONFIG_GNSS=y enabled in defconfig
	case2="${tmp_base}/case2"
	make_fixture_repo "$case2"
	printf '\nCONFIG_GNSS=y\n' >> "${case2}/arch/arm64/configs/p3s_rescue_defconfig"
	if "$SCRIPT_PATH" --repo "$case2" --no-self-test >/dev/null 2>&1; then
		bad "negative control 2 failed: CONFIG_GNSS=y was accepted"
	else
		ok "negative control 2 rejected CONFIG_GNSS=y"
	fi

	# Case 3: fabricated nxp,pn547 / nxp,nxp-nci-i2c compatible in DTS
	case3="${tmp_base}/case3"
	make_fixture_repo "$case3"
	printf '\n/* nxp,nxp-nci-i2c */\n' >> "${case3}/arch/arm64/boot/dts/exynos/exynos2100-p3s.dts"
	if "$SCRIPT_PATH" --repo "$case3" --no-self-test >/dev/null 2>&1; then
		bad "negative control 3 failed: fabricated nxp,nxp-nci-i2c DTS was accepted"
	else
		ok "negative control 3 rejected fabricated nxp,nxp-nci-i2c in DTS"
	fi

	# Case 4: STATUS.md marks GPS, NFC green without measurement
	case4="${tmp_base}/case4"
	make_fixture_repo "$case4"
	sed -i 's/^| ⚪ | GPS, NFC |/| ✅ | GPS, NFC |/' "${case4}/Documentation/p3s/STATUS.md"
	if "$SCRIPT_PATH" --repo "$case4" --no-self-test >/dev/null 2>&1; then
		bad "negative control 4 failed: unmeasured ✅ GPS, NFC row was accepted"
	else
		ok "negative control 4 rejected unmeasured ✅ GPS, NFC row"
	fi

	# Case 5: status-details.md drops v101 live recheck marker / timestamp
	case5="${tmp_base}/case5"
	make_fixture_repo "$case5"
	sed -i 's/2026-12-17T08:17:02Z/0000-00-00T00:00:00Z/g; s/chips unreachable on running kernel/removed/g' "${case5}/Documentation/p3s/status-details.md"
	if "$SCRIPT_PATH" --repo "$case5" --no-self-test >/dev/null 2>&1; then
		bad "negative control 5 failed: missing v101 recheck marker was accepted"
	else
		ok "negative control 5 rejected missing v101 recheck marker"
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
