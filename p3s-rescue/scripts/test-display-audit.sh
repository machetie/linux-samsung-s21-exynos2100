#!/bin/sh
# SPDX-License-Identifier: GPL-2.0
#
# Host-side regression guard for #205 (p3s Display / native Exynos DPU audit).
# Verifies that:
#   1. drivers/gpu/drm/exynos/ has no exynos2100 support and
#      Documentation/devicetree/bindings/display/panel/ has no s6e3had binding.
#   2. p3s_rescue_defconfig keeps CONFIG_DRM_EXYNOS (and Exynos DECON/DSI/DSIM)
#      unset while preserving CONFIG_DRM_SIMPLEDRM=y and CONFIG_DRM_PANFROST=y.
#   3. exynos2100.dtsi and exynos2100-p3s.dts keep the verified simple-framebuffer
#      handoff + dsim0_backlight without fabricating decon/dsim/s6e3had nodes.
#   4. Documentation/p3s/STATUS.md keeps Display at ✅ (simpledrm) with the
#      Native DPU DRM limit open (#205), and Documentation/p3s/status-details.md
#      documents #205.
#   5. Negative controls on temporary copies reject CONFIG_DRM_EXYNOS=y,
#      fabricated decon@/samsung,exynos*-decon DT nodes, removed
#      simple-framebuffer, and premature clearing of the Native DPU DRM limit.
#
# Usage:
#   p3s-rescue/scripts/test-display-audit.sh [--repo DIR] [--no-self-test]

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
			echo "test-display-audit.sh: unknown argument: $1" >&2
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
	exynos_drm_dir="${REPO_DIR}/drivers/gpu/drm/exynos"
	panel_bindings_dir="${REPO_DIR}/Documentation/devicetree/bindings/display/panel"
	status_md="${REPO_DIR}/Documentation/p3s/STATUS.md"
	details_md="${REPO_DIR}/Documentation/p3s/status-details.md"

	for f in "$defconfig" "$dts" "$dtsi" "$status_md" "$details_md"; do
		if [ ! -f "$f" ]; then
			bad "missing required file: $f"
			return
		fi
	done
	for d in "$exynos_drm_dir" "$panel_bindings_dir"; do
		if [ ! -d "$d" ]; then
			bad "missing required directory: $d"
			return
		fi
	done

	if grep -rnqi 'exynos2100' "$exynos_drm_dir" || \
		find "$panel_bindings_dir" -iname '*s6e3had*' | grep -q . || \
		grep -rnqi 's6e3had' "$panel_bindings_dir"; then
		bad "exynos DRM gained exynos2100 or panel bindings gained s6e3had; re-audit #205"
	else
		ok "drivers/gpu/drm/exynos/ lacks exynos2100 and display/panel/ lacks s6e3had"
	fi

	if grep -qE '^CONFIG_DRM_(EXYNOS(|_DECON|_DSI)|SAMSUNG_DSIM)=(y|m)' "$defconfig"; then
		bad "p3s_rescue_defconfig enables DRM_EXYNOS/SAMSUNG_DSIM without mainline Exynos 2100 DPU/s6e3had (#205)"
	elif grep -q '^CONFIG_DRM_SIMPLEDRM=y' "$defconfig" && grep -q '^CONFIG_DRM_PANFROST=y' "$defconfig"; then
		ok "p3s_rescue_defconfig keeps CONFIG_DRM_EXYNOS unset with SIMPLEDRM=y and PANFROST=y"
	else
		bad "p3s_rescue_defconfig missing CONFIG_DRM_SIMPLEDRM=y or CONFIG_DRM_PANFROST=y"
	fi

	if grep -qE '(display-controller|decon|dsim)@|compatible[[:space:]]*=[[:space:]]*"[^"]*(samsung,exynos[0-9a-z-]*-(decon|mipi-dsi)|s6e3had)' "$dtsi" "$dts"; then
		bad "DTS fabricates Exynos DPU/DSIM/display-controller/s6e3had node without mainline binding (#205)"
	elif grep -q 'compatible = "simple-framebuffer"' "$dts" && \
		grep -q 'framebuffer@fa000000' "$dts" && \
		grep -q 'samsung,decon-trig' "$dts" && \
		grep -q 'samsung,exynos2100-dsim-backlight' "$dtsi"; then
		ok "DTS keeps simple-framebuffer + samsung,decon-trig + dsim0_backlight without fabricated DPU/DSIM nodes"
	else
		bad "DTS dropped simple-framebuffer, samsung,decon-trig, or dsim0_backlight (#205)"
	fi

	if grep -qE '^\|[[:space:]]*🟡[[:space:]]*\|[[:space:]]*Display[[:space:]]*\|.*simpledrm.*\|.*Native DPU DRM.*#205' "$status_md"; then
		ok "STATUS.md keeps Display at 🟡 (partial pending #225 panel photo) with Native DPU DRM limit open (#205)"
	else
		bad "STATUS.md Display row missing 🟡, simpledrm, Native DPU DRM limit, or #205 citation"
	fi

	if grep -qE '^\|[[:space:]]*🟡[[:space:]]*\|[[:space:]]*Display[[:space:]]*\|.*#225' "$status_md"; then
		ok "STATUS.md Display row cites #225 post-wake RGB static wake-frame fix (pending panel photo)"
	else
		bad "STATUS.md Display row missing #225 post-wake RGB static citation"
	fi

	panel_detail=$(grep -E '^\|[[:space:]]*Panel \(simpledrm\)[[:space:]]*\|' "$details_md" || true)
	if [ -n "$panel_detail" ] && \
		printf '%s\n' "$panel_detail" | grep -q '🟡' && \
		printf '%s\n' "$panel_detail" | grep -q '#205' && \
		printf '%s\n' "$panel_detail" | grep -q '#225' && \
		printf '%s\n' "$panel_detail" | grep -q 'simple-framebuffer' && \
		printf '%s\n' "$panel_detail" | grep -q 's6e3had_ddi' && \
		printf '%s\n' "$panel_detail" | grep -q 'samsung,decon-trig' && \
		printf '%s\n' "$panel_detail" | grep -q 'CONFIG_DRM_EXYNOS' && \
		printf '%s\n' "$panel_detail" | grep -q 'HW_TRIG_EN'; then
		ok "status-details.md documents #205 simple-framebuffer handoff, #225 HW_TRIG_EN+FRAME_DONE fix, and native DPU/s6e3had blockers"
	else
		bad "status-details.md Panel (simpledrm) row incomplete for #205/#225"
	fi
}

make_fixture_repo() {
	dst="$1"
	mkdir -p \
		"${dst}/arch/arm64/configs" \
		"${dst}/arch/arm64/boot/dts/exynos" \
		"${dst}/drivers/gpu/drm" \
		"${dst}/Documentation/devicetree/bindings/display" \
		"${dst}/Documentation/p3s"
	cp "${REPO_DIR}/arch/arm64/configs/p3s_rescue_defconfig" "${dst}/arch/arm64/configs/"
	cp "${REPO_DIR}/arch/arm64/boot/dts/exynos/exynos2100-p3s.dts" "${dst}/arch/arm64/boot/dts/exynos/"
	cp "${REPO_DIR}/arch/arm64/boot/dts/exynos/exynos2100.dtsi" "${dst}/arch/arm64/boot/dts/exynos/"
	cp -a "${REPO_DIR}/drivers/gpu/drm/exynos" "${dst}/drivers/gpu/drm/"
	cp -a "${REPO_DIR}/Documentation/devicetree/bindings/display/panel" "${dst}/Documentation/devicetree/bindings/display/"
	cp "${REPO_DIR}/Documentation/p3s/STATUS.md" "${dst}/Documentation/p3s/"
	cp "${REPO_DIR}/Documentation/p3s/status-details.md" "${dst}/Documentation/p3s/"
}

run_negative_controls() {
	tmp_base=$(mktemp -d "${TMPDIR:-/tmp}/p3s-display-audit.XXXXXX")
	trap 'rm -rf -- "${tmp_base}"' EXIT

	# Case 1: unbacked CONFIG_DRM_EXYNOS=y enabled in defconfig
	case1="${tmp_base}/case1"
	make_fixture_repo "$case1"
	printf '\nCONFIG_DRM_EXYNOS=y\n' >> "${case1}/arch/arm64/configs/p3s_rescue_defconfig"
	if "$SCRIPT_PATH" --repo "$case1" --no-self-test >/dev/null 2>&1; then
		bad "negative control 1 failed: CONFIG_DRM_EXYNOS=y was accepted"
	else
		ok "negative control 1 rejected CONFIG_DRM_EXYNOS=y"
	fi

	# Case 2: fabricated decon@ DT node in exynos2100.dtsi
	case2="${tmp_base}/case2"
	make_fixture_repo "$case2"
	sed -i 's|dsim0_backlight: backlight@19ec0000 {|decon0: decon@19f00000 { compatible = "samsung,exynos7-decon"; };\n\t\tdsim0_backlight: backlight@19ec0000 {|' "${case2}/arch/arm64/boot/dts/exynos/exynos2100.dtsi"
	if "$SCRIPT_PATH" --repo "$case2" --no-self-test >/dev/null 2>&1; then
		bad "negative control 2 failed: fabricated decon@ DT node was accepted"
	else
		ok "negative control 2 rejected fabricated decon@ DT node"
	fi

	# Case 3: removed simple-framebuffer in exynos2100-p3s.dts
	case3="${tmp_base}/case3"
	make_fixture_repo "$case3"
	sed -i 's/simple-framebuffer/samsung,exynos5433-decon/' "${case3}/arch/arm64/boot/dts/exynos/exynos2100-p3s.dts"
	if "$SCRIPT_PATH" --repo "$case3" --no-self-test >/dev/null 2>&1; then
		bad "negative control 3 failed: removed simple-framebuffer was accepted"
	else
		ok "negative control 3 rejected removed simple-framebuffer"
	fi

	# Case 4: STATUS.md clears Native DPU DRM limit prematurely
	case4="${tmp_base}/case4"
	make_fixture_repo "$case4"
	sed -i -E 's/^(\| 🟡 \| Display \|[^|]*\|).*$/\1 — |/' "${case4}/Documentation/p3s/STATUS.md"
	if "$SCRIPT_PATH" --repo "$case4" --no-self-test >/dev/null 2>&1; then
		bad "negative control 4 failed: cleared Native DPU DRM limit in STATUS.md was accepted"
	else
		ok "negative control 4 rejected premature clearing of Native DPU DRM limit"
	fi

	# Case 5: STATUS.md drops #225 post-wake RGB static citation
	case5="${tmp_base}/case5"
	make_fixture_repo "$case5"
	sed -i 's/#225/#000/g' "${case5}/Documentation/p3s/STATUS.md"
	if "$SCRIPT_PATH" --repo "$case5" --no-self-test >/dev/null 2>&1; then
		bad "negative control 5 failed: dropped #225 Display citation was accepted"
	else
		ok "negative control 5 rejected dropped #225 Display citation"
	fi

	# Case 6: STATUS.md promotes Display prematurely to ✅ without panel-photo confirmation
	case6="${tmp_base}/case6"
	make_fixture_repo "$case6"
	sed -i -E 's/^\| 🟡 \| Display \|/| ✅ | Display |/' "${case6}/Documentation/p3s/STATUS.md"
	if "$SCRIPT_PATH" --repo "$case6" --no-self-test >/dev/null 2>&1; then
		bad "negative control 6 failed: premature Display ✅ promotion was accepted"
	else
		ok "negative control 6 rejected premature Display ✅ promotion before panel verification"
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
