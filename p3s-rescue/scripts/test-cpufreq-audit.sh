#!/bin/sh
# SPDX-License-Identifier: GPL-2.0
#
# Host-side regression guard for #203 (p3s CPUFreq / CPU cooling audit).
# Verifies that:
#   1. drivers/firmware/samsung/exynos-acpm.c acpm_exynos2100 omits
#      acpm_clk_dev_name and drivers/clk/samsung/clk-exynos2100.c lacks
#      cpucl0/1/2 clocks (no proven Exynos 2100 ACPM DVFS IDs in tree).
#   2. p3s_rescue_defconfig keeps CONFIG_CPU_FREQ, CONFIG_CPU_FREQ_DT, and
#      CONFIG_ARM_SCMI_PROTOCOL unset.
#   3. exynos2100.dtsi and exynos2100-p3s.dts keep gpu_opp_table only without
#      fabricating an unbacked CPU operating-points-v2 table.
#   4. Documentation/p3s/STATUS.md keeps Thermal at 🟡 with CPUFreq / CPU
#      cooling open (#203) and Documentation/p3s/status-details.md documents #203.
#   5. Negative controls on temporary copies reject CONFIG_CPU_FREQ=y,
#      fabricated CPU operating-points-v2 in DTS, fabricated acpm_clk_dev_name
#      in acpm_exynos2100, and premature STATUS.md Thermal promotion.
#
# Usage:
#   p3s-rescue/scripts/test-cpufreq-audit.sh [--repo DIR] [--no-self-test]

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
			echo "test-cpufreq-audit.sh: unknown argument: $1" >&2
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
	acpm_c="${REPO_DIR}/drivers/firmware/samsung/exynos-acpm.c"
	clk_c="${REPO_DIR}/drivers/clk/samsung/clk-exynos2100.c"
	status_md="${REPO_DIR}/Documentation/p3s/STATUS.md"
	details_md="${REPO_DIR}/Documentation/p3s/status-details.md"

	for f in "$defconfig" "$dts" "$dtsi" "$acpm_c" "$clk_c" "$status_md" "$details_md"; do
		if [ ! -f "$f" ]; then
			bad "missing required file: $f"
			return
		fi
	done

	if awk '/acpm_exynos2100 = \{/,/\};/' "$acpm_c" | grep -q 'acpm_clk_dev_name' || grep -q 'cpucl' "$clk_c"; then
		bad "acpm_exynos2100 exposes acpm_clk_dev_name or clk-exynos2100.c has cpucl clocks; re-audit #203"
	else
		ok "exynos-acpm.c (acpm_exynos2100) and clk-exynos2100.c lack unbacked CPU cluster DVFS clocks"
	fi

	if grep -qE '^CONFIG_(CPU_FREQ|CPU_FREQ_DT|ARM_SCMI_PROTOCOL)=(y|m)' "$defconfig"; then
		bad "p3s_rescue_defconfig enables CPU_FREQ/SCMI without proven Exynos 2100 OPPs or DVFS IDs (#203)"
	else
		ok "p3s_rescue_defconfig keeps CONFIG_CPU_FREQ, CPU_FREQ_DT, ARM_SCMI_PROTOCOL unset"
	fi

	opp_tables=$(grep -E 'compatible[[:space:]]*=[[:space:]]*"operating-points-v2"' "$dtsi" "$dts" || true)
	if grep -q 'opp-table-gpu' "$dtsi" && \
		[ "$(printf '%s\n' "$opp_tables" | grep -c 'operating-points-v2')" -eq 1 ] && \
		! grep -qE 'opp-table-cpu|cpu[0-9]+_opp' "$dtsi" "$dts"; then
		ok "exynos2100.dtsi keeps gpu_opp_table only without fabricated CPU operating-points-v2"
	else
		bad "DTS adds unbacked CPU operating-points-v2 table or drops gpu_opp_table (#203)"
	fi

	if grep -qE '^\|[[:space:]]*🟡[[:space:]]*\|[[:space:]]*Thermal[[:space:]]*\|.*\|[[:space:]]*CPUFreq / CPU cooling.*#203' "$status_md"; then
		ok "STATUS.md keeps Thermal at 🟡 with CPUFreq / CPU cooling open (#203)"
	else
		bad "STATUS.md Thermal row missing 🟡, CPUFreq / CPU cooling, or #203 citation"
	fi

	therm_detail=$(grep -E '^\|[[:space:]]*Thermal[[:space:]]*\|' "$details_md" || true)
	if [ -n "$therm_detail" ] && \
		printf '%s\n' "$therm_detail" | grep -q '🟡' && \
		printf '%s\n' "$therm_detail" | grep -q '#203' && \
		printf '%s\n' "$therm_detail" | grep -q 'acpm_exynos2100' && \
		printf '%s\n' "$therm_detail" | grep -q 'acpm_clk_dev_name' && \
		printf '%s\n' "$therm_detail" | grep -q 'vdd_cpucl0_lit' && \
		printf '%s\n' "$therm_detail" | grep -q 'operating-points-v2' && \
		printf '%s\n' "$therm_detail" | grep -q 'CONFIG_CPU_FREQ'; then
		ok "status-details.md documents #203 CPUFreq / CPU cooling blockers"
	else
		bad "status-details.md Thermal row incomplete for #203"
	fi
}

make_fixture_repo() {
	dst="$1"
	mkdir -p \
		"${dst}/arch/arm64/configs" \
		"${dst}/arch/arm64/boot/dts/exynos" \
		"${dst}/drivers/firmware/samsung" \
		"${dst}/drivers/clk/samsung" \
		"${dst}/Documentation/p3s"
	cp "${REPO_DIR}/arch/arm64/configs/p3s_rescue_defconfig" "${dst}/arch/arm64/configs/"
	cp "${REPO_DIR}/arch/arm64/boot/dts/exynos/exynos2100-p3s.dts" "${dst}/arch/arm64/boot/dts/exynos/"
	cp "${REPO_DIR}/arch/arm64/boot/dts/exynos/exynos2100.dtsi" "${dst}/arch/arm64/boot/dts/exynos/"
	cp "${REPO_DIR}/drivers/firmware/samsung/exynos-acpm.c" "${dst}/drivers/firmware/samsung/"
	cp "${REPO_DIR}/drivers/clk/samsung/clk-exynos2100.c" "${dst}/drivers/clk/samsung/"
	cp "${REPO_DIR}/Documentation/p3s/STATUS.md" "${dst}/Documentation/p3s/"
	cp "${REPO_DIR}/Documentation/p3s/status-details.md" "${dst}/Documentation/p3s/"
}

run_negative_controls() {
	tmp_base=$(mktemp -d "${TMPDIR:-/tmp}/p3s-cpufreq-audit.XXXXXX")
	trap 'rm -rf -- "${tmp_base}"' EXIT

	# Case 1: unbacked CONFIG_CPU_FREQ=y enabled in defconfig
	case1="${tmp_base}/case1"
	make_fixture_repo "$case1"
	printf '\nCONFIG_CPU_FREQ=y\n' >> "${case1}/arch/arm64/configs/p3s_rescue_defconfig"
	if "$SCRIPT_PATH" --repo "$case1" --no-self-test >/dev/null 2>&1; then
		bad "negative control 1 failed: CONFIG_CPU_FREQ=y was accepted"
	else
		ok "negative control 1 rejected CONFIG_CPU_FREQ=y"
	fi

	# Case 2: fabricated CPU operating-points-v2 table in exynos2100.dtsi
	case2="${tmp_base}/case2"
	make_fixture_repo "$case2"
	sed -i 's|gpu_opp_table: opp-table-gpu {|opp-table-cpu { compatible = "operating-points-v2"; };\n\tgpu_opp_table: opp-table-gpu {|' "${case2}/arch/arm64/boot/dts/exynos/exynos2100.dtsi"
	if "$SCRIPT_PATH" --repo "$case2" --no-self-test >/dev/null 2>&1; then
		bad "negative control 2 failed: fabricated CPU operating-points-v2 was accepted"
	else
		ok "negative control 2 rejected fabricated CPU operating-points-v2"
	fi

	# Case 3: fabricated acpm_clk_dev_name on acpm_exynos2100
	case3="${tmp_base}/case3"
	make_fixture_repo "$case3"
	sed -i '/acpm_exynos2100 = {/a\	.acpm_clk_dev_name = "gs101-acpm-clk",' "${case3}/drivers/firmware/samsung/exynos-acpm.c"
	if "$SCRIPT_PATH" --repo "$case3" --no-self-test >/dev/null 2>&1; then
		bad "negative control 3 failed: fabricated acpm_clk_dev_name on acpm_exynos2100 was accepted"
	else
		ok "negative control 3 rejected fabricated acpm_clk_dev_name on acpm_exynos2100"
	fi

	# Case 4: STATUS.md marks Thermal green prematurely
	case4="${tmp_base}/case4"
	make_fixture_repo "$case4"
	sed -i 's/^| 🟡 | Thermal |/| ✅ | Thermal |/' "${case4}/Documentation/p3s/STATUS.md"
	if "$SCRIPT_PATH" --repo "$case4" --no-self-test >/dev/null 2>&1; then
		bad "negative control 4 failed: premature ✅ Thermal row was accepted"
	else
		ok "negative control 4 rejected premature ✅ Thermal row"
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
