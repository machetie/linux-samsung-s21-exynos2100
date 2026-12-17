#!/bin/sh
# SPDX-License-Identifier: GPL-2.0
#
# Host-side regression guard for #211 (p3s TSL2510 light sensor calibration limit).
# Verifies that:
#   1. drivers/iio/light/tsl2510.c preserves fixed TSL2510_LUX_COEF_A=61ULL,
#      TSL2510_LUX_COEF_B=45ULL, and TSL2510_CW_RATIO_MAX_Q10=(15ULL << 10)
#      without .write_raw, CALIBSCALE/CALIBBIAS, or device_property_read_*.
#   2. Documentation/devicetree/bindings/iio/light/ has no ams,tsl2510 binding.
#   3. arch/arm64/boot/dts/exynos/exynos2100-p3s.dts light-sensor@29 keeps only
#      ams,tsl2510 / reg / vdd-supply / vddio-supply without fabricated
#      calibration properties.
#   4. Documentation/p3s/STATUS.md keeps Light sensor at ✅ with Calibration
#      reference open (#211), and Documentation/p3s/status-details.md
#      documents #211.
#   5. Negative controls on temporary copies reject CALIBSCALE/.write_raw,
#      modified fixed lux coefficients, fabricated calibration DT properties,
#      unbacked ams,tsl2510 DT binding files, and premature STATUS.md clearing.
#
# Usage:
#   p3s-rescue/scripts/test-light-calib-audit.sh [--repo DIR] [--no-self-test]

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
			echo "test-light-calib-audit.sh: unknown argument: $1" >&2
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
	tsl_c="${REPO_DIR}/drivers/iio/light/tsl2510.c"
	dts="${REPO_DIR}/arch/arm64/boot/dts/exynos/exynos2100-p3s.dts"
	bindings_dir="${REPO_DIR}/Documentation/devicetree/bindings/iio/light"
	status_md="${REPO_DIR}/Documentation/p3s/STATUS.md"
	details_md="${REPO_DIR}/Documentation/p3s/status-details.md"

	for f in "$tsl_c" "$dts" "$status_md" "$details_md"; do
		if [ ! -f "$f" ]; then
			bad "missing required file: $f"
			return
		fi
	done
	if [ ! -d "$bindings_dir" ]; then
		bad "missing required directory: $bindings_dir"
		return
	fi

	if grep -qE 'IIO_CHAN_INFO_CALIB(SCALE|BIAS)|\.write_raw\b|device_property_read_' "$tsl_c"; then
		bad "tsl2510.c adds calibration sysfs/DT channel without external calibration reference (#211)"
	elif grep -q '^#define TSL2510_LUX_COEF_A[[:space:]]*61ULL$' "$tsl_c" && \
		grep -q '^#define TSL2510_LUX_COEF_B[[:space:]]*45ULL$' "$tsl_c" && \
		grep -q '^#define TSL2510_CW_RATIO_MAX_Q10[[:space:]]*(15ULL << 10)$' "$tsl_c"; then
		ok "tsl2510.c preserves fixed lux math without calibration channels or DT property parsing"
	else
		bad "tsl2510.c changed fixed TSL2510_LUX_COEF_A/B or TSL2510_CW_RATIO_MAX_Q10 without reference (#211)"
	fi

	if find "$bindings_dir" -iname '*tsl2510*' | grep -q . || \
		grep -rnqi 'ams,tsl2510' "$bindings_dir"; then
		bad "Documentation/devicetree/bindings/iio/light/ added unbacked ams,tsl2510 binding (#211)"
	else
		ok "Documentation/devicetree/bindings/iio/light/ lacks ams,tsl2510 binding"
	fi

	als_block=$(awk '/als_rear:[[:space:]]*light-sensor@29[[:space:]]*\{/,/\};/' "$dts")
	if [ -z "$als_block" ]; then
		bad "exynos2100-p3s.dts missing light-sensor@29 node"
	elif printf '%s\n' "$als_block" | grep -qE 'als_rear,(calib|gain_max|ir_spec|clear_spec|icratio_spec)|calib(scale|bias)|calibration'; then
		bad "light-sensor@29 adds unbacked calibration DT property (#211)"
	elif printf '%s\n' "$als_block" | grep -q 'compatible = "ams,tsl2510";' && \
		printf '%s\n' "$als_block" | grep -q 'reg = <0x29>;'; then
		ok "exynos2100-p3s.dts keeps minimal light-sensor@29 node without calibration properties"
	else
		bad "light-sensor@29 missing compatible = \"ams,tsl2510\" or reg = <0x29>"
	fi

	if grep -qE '^\|[[:space:]]*✅[[:space:]]*\|[[:space:]]*Light sensor[[:space:]]*\|.*TSL2510.*\|.*Calibration reference.*#211' "$status_md"; then
		ok "STATUS.md keeps Light sensor at ✅ with Calibration reference open (#211)"
	else
		bad "STATUS.md Light sensor row missing ✅, TSL2510, Calibration reference, or #211 link"
	fi

	light_detail=$(grep -E '^\|[[:space:]]*Light sensor \(rear\)[[:space:]]*\|' "$details_md" || true)
	if [ -n "$light_detail" ] && \
		printf '%s\n' "$light_detail" | grep -q '🟢' && \
		printf '%s\n' "$light_detail" | grep -q '#211' && \
		printf '%s\n' "$light_detail" | grep -q 'TSL2510_LUX_COEF_A' && \
		printf '%s\n' "$light_detail" | grep -q 'gain_max' && \
		printf '%s\n' "$light_detail" | grep -q 'in_illuminance_input' && \
		printf '%s\n' "$light_detail" | grep -q 'ams,tsl2510'; then
		ok "status-details.md documents #211 fixed-coefficient lux and missing reference limit"
	else
		bad "status-details.md Light sensor (rear) row incomplete for #211"
	fi

	if [ -n "$light_detail" ] && \
		printf '%s\n' "$light_detail" | grep -q 'v101' && \
		printf '%s\n' "$light_detail" | grep -q '6c6005fe6' && \
		printf '%s\n' "$light_detail" | grep -q '2026-12-17T10:28:06Z' && \
		printf '%s\n' "$light_detail" | grep -q 'db0acc01-6f68-4563-b5da-812b2bca494c' && \
		printf '%s\n' "$light_detail" | grep -q 'sensor working, fixed-coefficient lux math and calibration limit unchanged' && \
		grep -qE '^\|[[:space:]]*2026-12-17[[:space:]]*\|.*6c6005fe6.*#211.*2026-12-17T10:28:06Z.*sensor working, fixed-coefficient lux math and calibration limit unchanged' "$details_md"; then
		ok "status-details.md documents #211 v101 live recheck (6c6005fe6, 2026-12-17T10:28:06Z)"
	else
		bad "status-details.md Light sensor row or Sources by date missing #211 v101 recheck marker or timestamp"
	fi
}

make_fixture_repo() {
	dst="$1"
	mkdir -p \
		"${dst}/drivers/iio/light" \
		"${dst}/arch/arm64/boot/dts/exynos" \
		"${dst}/Documentation/devicetree/bindings/iio" \
		"${dst}/Documentation/p3s"
	cp "${REPO_DIR}/drivers/iio/light/tsl2510.c" "${dst}/drivers/iio/light/"
	cp "${REPO_DIR}/arch/arm64/boot/dts/exynos/exynos2100-p3s.dts" "${dst}/arch/arm64/boot/dts/exynos/"
	cp -a "${REPO_DIR}/Documentation/devicetree/bindings/iio/light" "${dst}/Documentation/devicetree/bindings/iio/"
	cp "${REPO_DIR}/Documentation/p3s/STATUS.md" "${dst}/Documentation/p3s/"
	cp "${REPO_DIR}/Documentation/p3s/status-details.md" "${dst}/Documentation/p3s/"
}

run_negative_controls() {
	tmp_base=$(mktemp -d "${TMPDIR:-/tmp}/p3s-light-calib-audit.XXXXXX")
	trap 'rm -rf -- "${tmp_base}"' EXIT

	# Case 1: unbacked IIO_CHAN_INFO_CALIBSCALE in tsl2510.c
	case1="${tmp_base}/case1"
	make_fixture_repo "$case1"
	printf '\n/* IIO_CHAN_INFO_CALIBSCALE */\n' >> "${case1}/drivers/iio/light/tsl2510.c"
	if "$SCRIPT_PATH" --repo "$case1" --no-self-test >/dev/null 2>&1; then
		bad "negative control 1 failed: CALIBSCALE in tsl2510.c was accepted"
	else
		ok "negative control 1 rejected CALIBSCALE in tsl2510.c"
	fi

	# Case 2: modified TSL2510_LUX_COEF_A without calibration reference
	case2="${tmp_base}/case2"
	make_fixture_repo "$case2"
	sed -i 's/TSL2510_LUX_COEF_A[[:space:]]*61ULL/TSL2510_LUX_COEF_A\t\t62ULL/' "${case2}/drivers/iio/light/tsl2510.c"
	if "$SCRIPT_PATH" --repo "$case2" --no-self-test >/dev/null 2>&1; then
		bad "negative control 2 failed: modified TSL2510_LUX_COEF_A was accepted"
	else
		ok "negative control 2 rejected modified TSL2510_LUX_COEF_A"
	fi

	# Case 3: fabricated calibration DT property in light-sensor@29
	case3="${tmp_base}/case3"
	make_fixture_repo "$case3"
	sed -i '/compatible = "ams,tsl2510";/a\		als_rear,calib = <1>;' "${case3}/arch/arm64/boot/dts/exynos/exynos2100-p3s.dts"
	if "$SCRIPT_PATH" --repo "$case3" --no-self-test >/dev/null 2>&1; then
		bad "negative control 3 failed: fabricated als_rear,calib DT property was accepted"
	else
		ok "negative control 3 rejected fabricated als_rear,calib DT property"
	fi

	# Case 4: unbacked ams,tsl2510 binding file added
	case4="${tmp_base}/case4"
	make_fixture_repo "$case4"
	printf 'compatible: ams,tsl2510\n' > "${case4}/Documentation/devicetree/bindings/iio/light/ams,tsl2510.yaml"
	if "$SCRIPT_PATH" --repo "$case4" --no-self-test >/dev/null 2>&1; then
		bad "negative control 4 failed: ams,tsl2510 binding was accepted"
	else
		ok "negative control 4 rejected added ams,tsl2510 binding"
	fi

	# Case 5: STATUS.md clears Calibration reference Open cell prematurely
	case5="${tmp_base}/case5"
	make_fixture_repo "$case5"
	sed -i -E 's/^(\| ✅ \| Light sensor \|[^|]*\|).*$/\1 — |/' "${case5}/Documentation/p3s/STATUS.md"
	if "$SCRIPT_PATH" --repo "$case5" --no-self-test >/dev/null 2>&1; then
		bad "negative control 5 failed: cleared Calibration reference Open cell in STATUS.md was accepted"
	else
		ok "negative control 5 rejected premature clearing of Calibration reference Open cell"
	fi

	# Case 6: status-details.md drops v101 live recheck marker / timestamp
	case6="${tmp_base}/case6"
	make_fixture_repo "$case6"
	sed -i 's/2026-12-17T10:28:06Z/0000-00-00T00:00:00Z/g; s/sensor working, fixed-coefficient lux math and calibration limit unchanged/removed/g' "${case6}/Documentation/p3s/status-details.md"
	if "$SCRIPT_PATH" --repo "$case6" --no-self-test >/dev/null 2>&1; then
		bad "negative control 6 failed: missing v101 recheck marker was accepted"
	else
		ok "negative control 6 rejected missing v101 recheck marker"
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
