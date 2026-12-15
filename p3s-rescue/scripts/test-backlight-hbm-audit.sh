#!/bin/sh
# SPDX-License-Identifier: GPL-2.0
#
# Host-side regression guard for #207 (p3s Backlight HBM documented-limit audit).
# Verifies that:
#   1. drivers/video/backlight/exynos_dsim_bl.c keeps EXYNOS_DSIM_BL_DEFAULT_MAX
#      at 2047, exposes no hbm sysfs attribute, and in exynos_dsim_bl_send_bl_seq()
#      masks WRCTRLD (& ~0xc0) and sends c2_elvss without any HBM write path.
#   2. exynos2100.dtsi and exynos2100-p3s.dts keep dsim0_backlight without
#      fabricating any HBM DT node or property.
#   3. Documentation/p3s/STATUS.md keeps Backlight at ✅ (8..2047) with HBM
#      open (#207), and Documentation/p3s/status-details.md documents #207.
#   4. Negative controls on temporary copies reject added hbm sysfs attrs,
#      HBM write paths in send_bl_seq(), fabricated HBM DT nodes/properties,
#      and premature clearing of the HBM Open entry in STATUS.md.
#
# Usage:
#   p3s-rescue/scripts/test-backlight-hbm-audit.sh [--repo DIR] [--no-self-test]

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
			echo "test-backlight-hbm-audit.sh: unknown argument: $1" >&2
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
	drv_c="${REPO_DIR}/drivers/video/backlight/exynos_dsim_bl.c"
	dts="${REPO_DIR}/arch/arm64/boot/dts/exynos/exynos2100-p3s.dts"
	dtsi="${REPO_DIR}/arch/arm64/boot/dts/exynos/exynos2100.dtsi"
	status_md="${REPO_DIR}/Documentation/p3s/STATUS.md"
	details_md="${REPO_DIR}/Documentation/p3s/status-details.md"

	for f in "$drv_c" "$dts" "$dtsi" "$status_md" "$details_md"; do
		if [ ! -f "$f" ]; then
			bad "missing required file: $f"
			return
		fi
	done

	send_bl_body=$(awk '/exynos_dsim_bl_send_bl_seq\(struct/,/^}$/' "$drv_c")
	if ! grep -q '^#define EXYNOS_DSIM_BL_DEFAULT_MAX[[:space:]]*2047$' "$drv_c"; then
		bad "exynos_dsim_bl.c changed EXYNOS_DSIM_BL_DEFAULT_MAX from 2047"
	elif grep -qE 'DEVICE_ATTR.*hbm|ATTR.*hbm|sysfs.*hbm' "$drv_c"; then
		bad "exynos_dsim_bl.c adds hbm sysfs attribute without measured vendor HBM gamma/ELVSS data (#207)"
	elif printf '%s\n' "$send_bl_body" | grep -q 'wrctrld = snap\[0\] & ~0xc0;' && \
		printf '%s\n' "$send_bl_body" | grep -q '"c2_elvss"' && \
		! printf '%s\n' "$send_bl_body" | grep -qE '"c2_hbm"|wrctrld[[:space:]]*\|=|[Hh][Bb][Mm].*=.*1|set_hbm|hbm_en'; then
		ok "exynos_dsim_bl.c masks WRCTRLD (& ~0xc0), writes c2_elvss, and has no HBM sysfs/write path"
	else
		bad "exynos_dsim_bl_send_bl_seq() modified HBM/WRCTRLD/ELVSS behavior; re-audit #207"
	fi

	if grep -qi 'hbm' "$dtsi" "$dts"; then
		bad "DTS promotes HBM node or property without vendor HBM data (#207)"
	elif grep -q 'samsung,exynos2100-dsim-backlight' "$dtsi"; then
		ok "DTS keeps dsim0_backlight without HBM nodes or properties"
	else
		bad "DTS missing samsung,exynos2100-dsim-backlight"
	fi

	if grep -qE '^\|[[:space:]]*✅[[:space:]]*\|[[:space:]]*Backlight[[:space:]]*\|.*2047.*\|.*HBM.*#207' "$status_md"; then
		ok "STATUS.md keeps Backlight at ✅ (8..2047) with HBM limit open (#207)"
	else
		bad "STATUS.md Backlight row missing ✅, 2047, HBM, or #207 citation"
	fi

	bl_detail=$(grep -E '^\|[[:space:]]*(Backlight|Brightness at high levels)[[:space:]]*\|' "$details_md" || true)
	if [ -n "$bl_detail" ] && \
		printf '%s\n' "$bl_detail" | grep -q '#207' && \
		printf '%s\n' "$bl_detail" | grep -q 's6e3had-backlight' && \
		printf '%s\n' "$bl_detail" | grep -q 'WRCTRLD' && \
		printf '%s\n' "$bl_detail" | grep -q 'c2_elvss' && \
		printf '%s\n' "$bl_detail" | grep -q 'c2_hbm'; then
		ok "status-details.md documents #207 HBM/ELVSS/WRCTRLD limit"
	else
		bad "status-details.md Backlight/Brightness rows incomplete for #207"
	fi
}

make_fixture_repo() {
	dst="$1"
	mkdir -p \
		"${dst}/drivers/video/backlight" \
		"${dst}/arch/arm64/boot/dts/exynos" \
		"${dst}/Documentation/p3s"
	cp "${REPO_DIR}/drivers/video/backlight/exynos_dsim_bl.c" "${dst}/drivers/video/backlight/"
	cp "${REPO_DIR}/arch/arm64/boot/dts/exynos/exynos2100-p3s.dts" "${dst}/arch/arm64/boot/dts/exynos/"
	cp "${REPO_DIR}/arch/arm64/boot/dts/exynos/exynos2100.dtsi" "${dst}/arch/arm64/boot/dts/exynos/"
	cp "${REPO_DIR}/Documentation/p3s/STATUS.md" "${dst}/Documentation/p3s/"
	cp "${REPO_DIR}/Documentation/p3s/status-details.md" "${dst}/Documentation/p3s/"
}

run_negative_controls() {
	tmp_base=$(mktemp -d "${TMPDIR:-/tmp}/p3s-backlight-hbm-audit.XXXXXX")
	trap 'rm -rf -- "${tmp_base}"' EXIT

	# Case 1: hbm sysfs attribute added to exynos_dsim_bl.c
	case1="${tmp_base}/case1"
	make_fixture_repo "$case1"
	printf '\nstatic DEVICE_ATTR_RW(hbm);\n' >> "${case1}/drivers/video/backlight/exynos_dsim_bl.c"
	if "$SCRIPT_PATH" --repo "$case1" --no-self-test >/dev/null 2>&1; then
		bad "negative control 1 failed: hbm sysfs attribute was accepted"
	else
		ok "negative control 1 rejected added hbm sysfs attribute"
	fi

	# Case 2: send_bl_seq sets HBM WRCTRLD bits instead of masking & ~0xc0
	case2="${tmp_base}/case2"
	make_fixture_repo "$case2"
	sed -i 's/wrctrld = snap\[0\] & ~0xc0;/wrctrld |= 0xc0;/' "${case2}/drivers/video/backlight/exynos_dsim_bl.c"
	if "$SCRIPT_PATH" --repo "$case2" --no-self-test >/dev/null 2>&1; then
		bad "negative control 2 failed: HBM write path in send_bl_seq was accepted"
	else
		ok "negative control 2 rejected HBM write path in send_bl_seq"
	fi

	# Case 3: fabricated HBM DT property in exynos2100-p3s.dts
	case3="${tmp_base}/case3"
	make_fixture_repo "$case3"
	printf '\n/* hbm-max-brightness test */\n' >> "${case3}/arch/arm64/boot/dts/exynos/exynos2100-p3s.dts"
	if "$SCRIPT_PATH" --repo "$case3" --no-self-test >/dev/null 2>&1; then
		bad "negative control 3 failed: HBM DT promotion was accepted"
	else
		ok "negative control 3 rejected HBM DT promotion"
	fi

	# Case 4: STATUS.md clears HBM limit prematurely
	case4="${tmp_base}/case4"
	make_fixture_repo "$case4"
	sed -i -E 's/^(\| ✅ \| Backlight \|[^|]*\|).*$/\1 — |/' "${case4}/Documentation/p3s/STATUS.md"
	if "$SCRIPT_PATH" --repo "$case4" --no-self-test >/dev/null 2>&1; then
		bad "negative control 4 failed: cleared HBM limit in STATUS.md was accepted"
	else
		ok "negative control 4 rejected premature clearing of HBM limit"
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
