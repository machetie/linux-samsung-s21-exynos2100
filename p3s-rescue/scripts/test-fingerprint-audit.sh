#!/bin/sh
# SPDX-License-Identifier: GPL-2.0
#
# Host-side regression guard for #192 (p3s fingerprint reader hardware audit).
# Verifies that:
#   1. Mainline Linux 7.3 still lacks qcom,qbt2000 and samsung,exynos2100-spi
#      bindings, so p3s_rescue_defconfig does not enable an unbacked SPI bus
#      or fingerprint driver, and DTS does not fabricate qbt2000 / spi@10590000.
#   2. Documentation/p3s/STATUS.md keeps Fingerprint reader at ⚪.
#   3. Documentation/p3s/status-details.md records the verified stock wiring
#      (qcom,qbt2000 / QBT2608 on spi@10590000, gpp2, gpa1, LDO24 VDD_BTP_1P8)
#      and the mainline blocker (#192).
#   4. Negative controls on temporary copies reject fabricated config/DT/status
#      entries.
#
# Usage:
#   p3s-rescue/scripts/test-fingerprint-audit.sh [--repo DIR] [--no-self-test]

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
			sed -n '2,20p' "$0"
			exit 0
			;;
		*)
			echo "test-fingerprint-audit.sh: unknown argument: $1" >&2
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
	spi_drv="${REPO_DIR}/drivers/spi/spi-s3c64xx.c"
	status_md="${REPO_DIR}/Documentation/p3s/STATUS.md"
	details_md="${REPO_DIR}/Documentation/p3s/status-details.md"

	for f in "$defconfig" "$dts" "$dtsi" "$spi_drv" "$status_md" "$details_md"; do
		if [ ! -f "$f" ]; then
			bad "missing required file: $f"
			return
		fi
	done

	if grep -qE '^CONFIG_(SPI|SPI_S3C64XX|SPI_SPIDEV)=(y|m)' "$defconfig"; then
		bad "p3s_rescue_defconfig enables CONFIG_SPI without mainline qcom,qbt2000/Exynos2100 SPI support (#192)"
	else
		ok "p3s_rescue_defconfig keeps CONFIG_SPI unset"
	fi

	if grep -qE 'samsung,exynos2100-spi|samsung,exynos-spi' "$spi_drv"; then
		bad "spi-s3c64xx.c unexpectedly claims Exynos 2100 SPI compatible; audit #192"
	else
		ok "spi-s3c64xx.c has no samsung,exynos2100-spi binding (verified limit)"
	fi

	if grep -qE 'qcom,qbt2000|spi@10590000' "$dts" "$dtsi"; then
		bad "DTS fabricates qcom,qbt2000 or spi@10590000 without mainline driver (#192)"
	else
		ok "DTS avoids fabricating unbacked qcom,qbt2000 or spi@10590000 nodes"
	fi

	if grep -qE '^\|[[:space:]]*⚪[[:space:]]*\|[[:space:]]*Fingerprint reader[[:space:]]*\|.*qbt2000' "$status_md"; then
		ok "STATUS.md keeps Fingerprint reader at ⚪ with qbt2000 audit note"
	else
		bad "STATUS.md Fingerprint reader row missing ⚪ or qbt2000 citation"
	fi

	fp_detail=$(grep -E '^\|[[:space:]]*Fingerprint reader[[:space:]]*\|' "$details_md" || true)
	if [ -n "$fp_detail" ] && \
		printf '%s\n' "$fp_detail" | grep -q '⚪' && \
		printf '%s\n' "$fp_detail" | grep -q '#192' && \
		printf '%s\n' "$fp_detail" | grep -q 'qcom,qbt2000' && \
		printf '%s\n' "$fp_detail" | grep -q 'QBT2608' && \
		printf '%s\n' "$fp_detail" | grep -q 'spi@10590000' && \
		printf '%s\n' "$fp_detail" | grep -q 'gpp2' && \
		printf '%s\n' "$fp_detail" | grep -q 'gpa1' && \
		printf '%s\n' "$fp_detail" | grep -q 'VDD_BTP_1P8' && \
		printf '%s\n' "$fp_detail" | grep -q 'CONFIG_SPI'; then
		ok "status-details.md documents #192 stock wiring and mainline limit"
	else
		bad "status-details.md Fingerprint reader row incomplete for #192"
	fi

	if [ -n "$fp_detail" ] && \
		printf '%s\n' "$fp_detail" | grep -q 'v101' && \
		printf '%s\n' "$fp_detail" | grep -q '875b1a36d' && \
		printf '%s\n' "$fp_detail" | grep -q '2026-12-17T06:55:30Z' && \
		printf '%s\n' "$fp_detail" | grep -q 'db0acc01' && \
		printf '%s\n' "$fp_detail" | grep -q 'chip unreachable'; then
		ok "status-details.md documents #192 v101 live recheck (875b1a36d, 2026-12-17T06:55:30Z)"
	else
		bad "status-details.md Fingerprint reader row missing v101 recheck marker or timestamp"
	fi
}

make_fixture_repo() {
	dst="$1"
	mkdir -p \
		"${dst}/arch/arm64/configs" \
		"${dst}/arch/arm64/boot/dts/exynos" \
		"${dst}/drivers/spi" \
		"${dst}/Documentation/p3s"
	cp "${REPO_DIR}/arch/arm64/configs/p3s_rescue_defconfig" "${dst}/arch/arm64/configs/"
	cp "${REPO_DIR}/arch/arm64/boot/dts/exynos/exynos2100-p3s.dts" "${dst}/arch/arm64/boot/dts/exynos/"
	cp "${REPO_DIR}/arch/arm64/boot/dts/exynos/exynos2100.dtsi" "${dst}/arch/arm64/boot/dts/exynos/"
	cp "${REPO_DIR}/drivers/spi/spi-s3c64xx.c" "${dst}/drivers/spi/"
	cp "${REPO_DIR}/Documentation/p3s/STATUS.md" "${dst}/Documentation/p3s/"
	cp "${REPO_DIR}/Documentation/p3s/status-details.md" "${dst}/Documentation/p3s/"
}

run_negative_controls() {
	tmp_base=$(mktemp -d "${TMPDIR:-/tmp}/p3s-fp-audit.XXXXXX")
	trap 'rm -rf -- "${tmp_base}"' EXIT

	# Case 1: unbacked CONFIG_SPI=y enabled in defconfig
	case1="${tmp_base}/case1"
	make_fixture_repo "$case1"
	printf '\nCONFIG_SPI=y\n' >> "${case1}/arch/arm64/configs/p3s_rescue_defconfig"
	if "$SCRIPT_PATH" --repo "$case1" --no-self-test >/dev/null 2>&1; then
		bad "negative control 1 failed: CONFIG_SPI=y was accepted"
	else
		ok "negative control 1 rejected CONFIG_SPI=y"
	fi

	# Case 2: fabricated qcom,qbt2000 compatible in DTS
	case2="${tmp_base}/case2"
	make_fixture_repo "$case2"
	printf '\n/* qcom,qbt2000 */\n' >> "${case2}/arch/arm64/boot/dts/exynos/exynos2100-p3s.dts"
	if "$SCRIPT_PATH" --repo "$case2" --no-self-test >/dev/null 2>&1; then
		bad "negative control 2 failed: fabricated qcom,qbt2000 DTS was accepted"
	else
		ok "negative control 2 rejected fabricated qcom,qbt2000 in DTS"
	fi

	# Case 3: STATUS.md marks Fingerprint reader green without measurement
	case3="${tmp_base}/case3"
	make_fixture_repo "$case3"
	sed -i 's/^| ⚪ | Fingerprint reader |/| ✅ | Fingerprint reader |/' "${case3}/Documentation/p3s/STATUS.md"
	if "$SCRIPT_PATH" --repo "$case3" --no-self-test >/dev/null 2>&1; then
		bad "negative control 3 failed: unmeasured ✅ Fingerprint reader row was accepted"
	else
		ok "negative control 3 rejected unmeasured ✅ Fingerprint reader row"
	fi

	# Case 4: remove v101 recheck marker and timestamp from status-details.md
	case4="${tmp_base}/case4"
	make_fixture_repo "$case4"
	sed -i 's/2026-12-17T06:55:30Z/0000-00-00T00:00:00Z/g; s/chip unreachable/removed/g' "${case4}/Documentation/p3s/status-details.md"
	if "$SCRIPT_PATH" --repo "$case4" --no-self-test >/dev/null 2>&1; then
		bad "negative control 4 failed: missing v101 recheck marker was accepted"
	else
		ok "negative control 4 rejected missing v101 recheck marker"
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
