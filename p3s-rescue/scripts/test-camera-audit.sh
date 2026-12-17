#!/bin/sh
# SPDX-License-Identifier: GPL-2.0
#
# Host-side regression guard for #199 (p3s front camera hardware audit).
# Verifies that:
#   1. Mainline Linux 7.3 still lacks Exynos 2100 CSI/ISP drivers and
#      samsung,exynos-is-* / front-eeprom-i2c bindings.
#   2. p3s_rescue_defconfig does not enable unbacked CONFIG_MEDIA_SUPPORT.
#   3. exynos2100-p3s.dts retains secure_camera@96000000 and camera_rmem@ed210000
#      carveouts and avoids fabricating CSI/ISP/CIS/sensor DT nodes.
#   4. Documentation/p3s/STATUS.md keeps Front camera at ⚪.
#   5. Documentation/p3s/status-details.md records the verified stock wiring
#      (S5KGH1 / SAK3J1 / samsung,exynos-is-cis-3j1 / front_eeprom@51 / ak737x)
#      and mainline blocker (#199).
#   6. Negative controls on temporary copies reject CONFIG_MEDIA_SUPPORT=y,
#      removed camera_rmem carveouts, fabricated samsung,exynos-is-* DT nodes,
#      and premature STATUS.md promotion.
#
# Usage:
#   p3s-rescue/scripts/test-camera-audit.sh [--repo DIR] [--no-self-test]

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
			echo "test-camera-audit.sh: unknown argument: $1" >&2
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
	media_dir="${REPO_DIR}/drivers/media"
	dt_bind_dir="${REPO_DIR}/Documentation/devicetree/bindings/media"
	status_md="${REPO_DIR}/Documentation/p3s/STATUS.md"
	details_md="${REPO_DIR}/Documentation/p3s/status-details.md"

	for f in "$defconfig" "$dts" "$dtsi" "$status_md" "$details_md"; do
		if [ ! -f "$f" ]; then
			bad "missing required file: $f"
			return
		fi
	done
	for d in "$media_dir" "$dt_bind_dir"; do
		if [ ! -d "$d" ]; then
			bad "missing required directory: $d"
			return
		fi
	done

	if grep -rqE 'samsung,exynos-is-|samsung,sensor-module|samsung,front-eeprom-i2c|samsung,exynos2100-csis' "$media_dir" "$dt_bind_dir"; then
		bad "mainline media tree unexpectedly contains exynos-is or Exynos 2100 CSI binding; re-audit #199"
	else
		ok "mainline media drivers/ and bindings/ lack Exynos 2100 CSI/ISP bindings"
	fi

	if grep -qE '^CONFIG_(MEDIA_SUPPORT|VIDEO_V4L2|V4L_PLATFORM_DRIVERS)=(y|m)' "$defconfig"; then
		bad "p3s_rescue_defconfig enables MEDIA_SUPPORT/V4L2 without Exynos 2100 camera binding (#199)"
	else
		ok "p3s_rescue_defconfig keeps CONFIG_MEDIA_SUPPORT unset"
	fi

	if grep -q 'secure_camera@96000000' "$dts" && grep -q 'camera_rmem@ed210000' "$dts"; then
		ok "exynos2100-p3s.dts retains secure_camera@96000000 and camera_rmem@ed210000 carveouts"
	else
		bad "exynos2100-p3s.dts missing verified secure_camera or camera_rmem carveout (#199)"
	fi

	if grep -qE 'samsung,exynos-is-|samsung,sensor-module|samsung,front-eeprom-i2c|is_sensor_|mipi-csis|fimc-is' "$dts" "$dtsi"; then
		bad "DTS fabricates unbacked Exynos camera/CSI/ISP node (#199)"
	else
		ok "DTS avoids fabricating unbacked camera/CSI/ISP nodes"
	fi

	if grep -qE '^\|[[:space:]]*⚪[[:space:]]*\|[[:space:]]*Front camera[[:space:]]*\|.*#199' "$status_md"; then
		ok "STATUS.md keeps Front camera at ⚪ with #199 audit note"
	else
		bad "STATUS.md Front camera row missing ⚪ or #199 citation"
	fi

	if grep -qE '^\|[[:space:]]*⚪[[:space:]]*\|[[:space:]]*Rear cameras[[:space:]]*\|.*#201' "$status_md"; then
		ok "STATUS.md keeps Rear cameras at ⚪ with #201 audit note"
	else
		bad "STATUS.md Rear cameras row missing ⚪ or #201 citation"
	fi

	cam_detail=$(grep -E '^\|[[:space:]]*Front camera[[:space:]]*\|' "$details_md" || true)
	if [ -n "$cam_detail" ] && \
		printf '%s\n' "$cam_detail" | grep -q '⚪' && \
		printf '%s\n' "$cam_detail" | grep -q '#199' && \
		printf '%s\n' "$cam_detail" | grep -q 'S5KGH1' && \
		printf '%s\n' "$cam_detail" | grep -q 'samsung,exynos-is-cis-3j1' && \
		printf '%s\n' "$cam_detail" | grep -q 'front_eeprom@51' && \
		printf '%s\n' "$cam_detail" | grep -q 'is-actuator@0C' && \
		printf '%s\n' "$cam_detail" | grep -q 'camera_rmem@ed210000' && \
		printf '%s\n' "$cam_detail" | grep -q 'CONFIG_MEDIA_SUPPORT'; then
		ok "status-details.md documents #199 camera wiring and mainline blockers"
	else
		bad "status-details.md Front camera row incomplete for #199"
	fi

	rcam_detail=$(grep -E '^\|[[:space:]]*Rear cameras[[:space:]]*\|' "$details_md" || true)
	if [ -n "$rcam_detail" ] && \
		printf '%s\n' "$rcam_detail" | grep -q '⚪' && \
		printf '%s\n' "$rcam_detail" | grep -q '#201' && \
		printf '%s\n' "$rcam_detail" | grep -q 'S5KHM3' && \
		printf '%s\n' "$rcam_detail" | grep -q 'S5KHM1' && \
		printf '%s\n' "$rcam_detail" | grep -q 'IMX563' && \
		printf '%s\n' "$rcam_detail" | grep -q 'SAK3J1' && \
		printf '%s\n' "$rcam_detail" | grep -q 'samsung,exynos-is-cis-hm3' && \
		printf '%s\n' "$rcam_detail" | grep -q 'rear_eeprom@50' && \
		printf '%s\n' "$rcam_detail" | grep -q 'CONFIG_MEDIA_SUPPORT'; then
		ok "status-details.md documents #201 rear cameras wiring and mainline blockers"
	else
		bad "status-details.md Rear cameras row incomplete for #201"
	fi

	if [ -n "$cam_detail" ] && [ -n "$rcam_detail" ] && \
		printf '%s\n' "$cam_detail" | grep -q 'v101' && \
		printf '%s\n' "$cam_detail" | grep -q '280b8acc1' && \
		printf '%s\n' "$cam_detail" | grep -q '2026-12-17T08:59:19Z' && \
		printf '%s\n' "$cam_detail" | grep -q 'db0acc01-6f68-4563-b5da-812b2bca494c' && \
		printf '%s\n' "$cam_detail" | grep -q 'sensors unreachable on running kernel' && \
		printf '%s\n' "$rcam_detail" | grep -q 'v101' && \
		printf '%s\n' "$rcam_detail" | grep -q '280b8acc1' && \
		printf '%s\n' "$rcam_detail" | grep -q '2026-12-17T08:59:19Z' && \
		printf '%s\n' "$rcam_detail" | grep -q 'db0acc01-6f68-4563-b5da-812b2bca494c' && \
		printf '%s\n' "$rcam_detail" | grep -q 'sensors unreachable on running kernel' && \
		grep -qE '^\|[[:space:]]*2026-12-17[[:space:]]*\|.*280b8acc1.*#199.*#201.*2026-12-17T08:59:19Z.*sensors unreachable on running kernel' "$details_md"; then
		ok "status-details.md documents #199/#201 v101 live recheck (280b8acc1, 2026-12-17T08:59:19Z)"
	else
		bad "status-details.md camera rows or Sources by date missing #199/#201 v101 recheck marker or timestamp"
	fi
}

make_fixture_repo() {
	dst="$1"
	mkdir -p \
		"${dst}/arch/arm64/configs" \
		"${dst}/arch/arm64/boot/dts/exynos" \
		"${dst}/drivers/media" \
		"${dst}/Documentation/devicetree/bindings/media" \
		"${dst}/Documentation/p3s"
	cp "${REPO_DIR}/arch/arm64/configs/p3s_rescue_defconfig" "${dst}/arch/arm64/configs/"
	cp "${REPO_DIR}/arch/arm64/boot/dts/exynos/exynos2100-p3s.dts" "${dst}/arch/arm64/boot/dts/exynos/"
	cp "${REPO_DIR}/arch/arm64/boot/dts/exynos/exynos2100.dtsi" "${dst}/arch/arm64/boot/dts/exynos/"
	cp "${REPO_DIR}/Documentation/p3s/STATUS.md" "${dst}/Documentation/p3s/"
	cp "${REPO_DIR}/Documentation/p3s/status-details.md" "${dst}/Documentation/p3s/"
}

run_negative_controls() {
	tmp_base=$(mktemp -d "${TMPDIR:-/tmp}/p3s-camera-audit.XXXXXX")
	trap 'rm -rf -- "${tmp_base}"' EXIT

	# Case 1: unbacked CONFIG_MEDIA_SUPPORT=y enabled in defconfig
	case1="${tmp_base}/case1"
	make_fixture_repo "$case1"
	printf '\nCONFIG_MEDIA_SUPPORT=y\n' >> "${case1}/arch/arm64/configs/p3s_rescue_defconfig"
	if "$SCRIPT_PATH" --repo "$case1" --no-self-test >/dev/null 2>&1; then
		bad "negative control 1 failed: CONFIG_MEDIA_SUPPORT=y was accepted"
	else
		ok "negative control 1 rejected CONFIG_MEDIA_SUPPORT=y"
	fi

	# Case 2: missing verified camera_rmem carveout in DTS
	case2="${tmp_base}/case2"
	make_fixture_repo "$case2"
	sed -i 's/camera_rmem@ed210000/removed_cam_region@ed210000/' "${case2}/arch/arm64/boot/dts/exynos/exynos2100-p3s.dts"
	if "$SCRIPT_PATH" --repo "$case2" --no-self-test >/dev/null 2>&1; then
		bad "negative control 2 failed: missing camera_rmem carveout was accepted"
	else
		ok "negative control 2 rejected missing camera_rmem carveout"
	fi

	# Case 3: fabricated samsung,exynos-is-cis-3j1 compatible in DTS
	case3="${tmp_base}/case3"
	make_fixture_repo "$case3"
	printf '\n/* samsung,exynos-is-cis-3j1 */\n' >> "${case3}/arch/arm64/boot/dts/exynos/exynos2100-p3s.dts"
	if "$SCRIPT_PATH" --repo "$case3" --no-self-test >/dev/null 2>&1; then
		bad "negative control 3 failed: fabricated samsung,exynos-is-cis-3j1 DTS was accepted"
	else
		ok "negative control 3 rejected fabricated samsung,exynos-is-cis-3j1 in DTS"
	fi

	# Case 4: STATUS.md marks Front camera green without measurement
	case4="${tmp_base}/case4"
	make_fixture_repo "$case4"
	sed -i 's/^| ⚪ | Front camera |/| ✅ | Front camera |/' "${case4}/Documentation/p3s/STATUS.md"
	if "$SCRIPT_PATH" --repo "$case4" --no-self-test >/dev/null 2>&1; then
		bad "negative control 4 failed: unmeasured ✅ Front camera row was accepted"
	else
		ok "negative control 4 rejected unmeasured ✅ Front camera row"
	fi

	# Case 5: STATUS.md marks Rear cameras green without measurement
	case5="${tmp_base}/case5"
	make_fixture_repo "$case5"
	sed -i 's/^| ⚪ | Rear cameras |/| ✅ | Rear cameras |/' "${case5}/Documentation/p3s/STATUS.md"
	if "$SCRIPT_PATH" --repo "$case5" --no-self-test >/dev/null 2>&1; then
		bad "negative control 5 failed: unmeasured ✅ Rear cameras row was accepted"
	else
		ok "negative control 5 rejected unmeasured ✅ Rear cameras row"
	fi

	# Case 6: status-details.md drops v101 live recheck marker / timestamp
	case6="${tmp_base}/case6"
	make_fixture_repo "$case6"
	sed -i 's/2026-12-17T08:59:19Z/0000-00-00T00:00:00Z/g; s/sensors unreachable on running kernel/removed/g' "${case6}/Documentation/p3s/status-details.md"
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
