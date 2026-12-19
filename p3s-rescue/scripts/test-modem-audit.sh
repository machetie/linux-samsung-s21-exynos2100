#!/bin/sh
# SPDX-License-Identifier: GPL-2.0
#
# Host-side regression guard for #195 (p3s Shannon s5123ap modem audit).
# Verifies that:
#   1. Mainline Linux 7.3 still lacks samsung,exynos-cp / cp_mailbox / cp_shmem / dit
#      drivers and bindings.
#   2. p3s_rescue_defconfig does not enable unbacked CONFIG_WWAN / MHI_BUS / RMNET.
#   3. exynos2100-p3s.dts retains the verified cp_rmem@880000000 (216 MiB) and
#      cp_rmem1@890000000 (160 MiB) no-map carveouts and avoids fabricating
#      samsung,exynos-cp* / samsung,exynos-dit DT nodes.
#   4. Documentation/p3s/STATUS.md keeps Modem at 🟡 (partial: CP boots via
#      exynos-cpboot, no cell search yet).
#   5. Documentation/p3s/status-details.md records the verified stock wiring
#      (s5123ap, samsung,exynos-cp, cp_mailbox, cp_shmem, dit, gpa1-5) and #195.
#   6. Negative controls on temporary copies reject missing cp_rmem carveouts,
#      fabricated samsung,exynos-cp DT nodes, unbacked CONFIG_WWAN=y, and
#      premature STATUS.md promotion.
#
# Usage:
#   p3s-rescue/scripts/test-modem-audit.sh [--repo DIR] [--no-self-test]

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
			echo "test-modem-audit.sh: unknown argument: $1" >&2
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
	drv_dir="${REPO_DIR}/drivers"
	dt_bind_dir="${REPO_DIR}/Documentation/devicetree/bindings"
	status_md="${REPO_DIR}/Documentation/p3s/STATUS.md"
	details_md="${REPO_DIR}/Documentation/p3s/status-details.md"

	for f in "$defconfig" "$dts" "$dtsi" "$status_md" "$details_md"; do
		if [ ! -f "$f" ]; then
			bad "missing required file: $f"
			return
		fi
	done
	for d in "$drv_dir" "$dt_bind_dir"; do
		if [ ! -d "$d" ]; then
			bad "missing required directory: $d"
			return
		fi
	done

	if grep -rqE 'samsung,exynos-cp|samsung,exynos-cp-mailbox|samsung,exynos-cp-shmem|samsung,exynos-dit' "$drv_dir" "$dt_bind_dir"; then
		bad "mainline tree unexpectedly contains samsung,exynos-cp* or dit driver/binding; re-audit #195"
	else
		ok "mainline drivers/ and bindings/ contain no samsung,exynos-cp* or dit driver"
	fi

	if grep -qE '^CONFIG_(WWAN|MHI_BUS|MHI_BUS_EP|RMNET)=(y|m)' "$defconfig"; then
		bad "p3s_rescue_defconfig enables WWAN/MHI/RMNET without mainline s5123ap cpif support (#195)"
	else
		ok "p3s_rescue_defconfig keeps CONFIG_WWAN, MHI_BUS, RMNET unset"
	fi

	if grep -q 'cp_rmem@880000000' "$dts" && grep -q 'cp_rmem1@890000000' "$dts"; then
		ok "exynos2100-p3s.dts retains cp_rmem@880000000 and cp_rmem1@890000000 carveouts"
	else
		bad "exynos2100-p3s.dts missing verified cp_rmem@880000000 or cp_rmem1@890000000 carveout (#195)"
	fi

	if grep -qE 'samsung,exynos-cp|samsung,exynos-cp-mailbox|samsung,exynos-cp-shmem|samsung,exynos-dit' "$dts" "$dtsi"; then
		bad "DTS fabricates unbacked samsung,exynos-cp* or dit node (#195)"
	else
		ok "DTS avoids fabricating unbacked samsung,exynos-cp* or dit nodes"
	fi

	if grep -qE '^\|[[:space:]]*🟡[[:space:]]*\|[[:space:]]*Modem[[:space:]]*\|.*s5123ap' "$status_md"; then
		ok "STATUS.md keeps Modem at 🟡 with s5123ap audit note"
	else
		bad "STATUS.md Modem row missing 🟡 or s5123ap citation"
	fi

	modem_detail=$(grep -E '^\|[[:space:]]*Modem[[:space:]]*\|' "$details_md" || true)
	if [ -n "$modem_detail" ] && \
		printf '%s\n' "$modem_detail" | grep -q '#195' && \
		printf '%s\n' "$modem_detail" | grep -q 's5123ap' && \
		printf '%s\n' "$modem_detail" | grep -q 'samsung,exynos-cp' && \
		printf '%s\n' "$modem_detail" | grep -q 'cp_mailbox' && \
		printf '%s\n' "$modem_detail" | grep -q 'cp_shmem' && \
		printf '%s\n' "$modem_detail" | grep -q 'samsung,exynos-dit' && \
		printf '%s\n' "$modem_detail" | grep -q 'cp_rmem' && \
		printf '%s\n' "$modem_detail" | grep -q 'gpa1-5' && \
		printf '%s\n' "$modem_detail" | grep -q 'CONFIG_WWAN'; then
		ok "status-details.md documents #195 stock wiring and mainline limit"
	else
		bad "status-details.md Modem row incomplete for #195"
	fi

	if [ -n "$modem_detail" ] && \
		printf '%s\n' "$modem_detail" | grep -q 'v101' && \
		printf '%s\n' "$modem_detail" | grep -q 'fb7c19999' && \
		printf '%s\n' "$modem_detail" | grep -q '2026-12-17T07:30:06Z' && \
		printf '%s\n' "$modem_detail" | grep -q 'db0acc01-6f68-4563-b5da-812b2bca494c' && \
		printf '%s\n' "$modem_detail" | grep -q 'chip unreachable on running kernel' && \
		grep -qE '^\|[[:space:]]*2026-12-17[[:space:]]*\|.*fb7c19999.*#195.*2026-12-17T07:30:06Z.*chip unreachable on running kernel' "$details_md"; then
		ok "status-details.md documents #195 v101 live recheck (fb7c19999, 2026-12-17T07:30:06Z)"
	else
		bad "status-details.md Modem row or Sources by date missing #195 v101 recheck marker or timestamp"
	fi
}

make_fixture_repo() {
	dst="$1"
	mkdir -p \
		"${dst}/arch/arm64/configs" \
		"${dst}/arch/arm64/boot/dts/exynos" \
		"${dst}/drivers" \
		"${dst}/Documentation/devicetree/bindings" \
		"${dst}/Documentation/p3s"
	cp "${REPO_DIR}/arch/arm64/configs/p3s_rescue_defconfig" "${dst}/arch/arm64/configs/"
	cp "${REPO_DIR}/arch/arm64/boot/dts/exynos/exynos2100-p3s.dts" "${dst}/arch/arm64/boot/dts/exynos/"
	cp "${REPO_DIR}/arch/arm64/boot/dts/exynos/exynos2100.dtsi" "${dst}/arch/arm64/boot/dts/exynos/"
	cp "${REPO_DIR}/Documentation/p3s/STATUS.md" "${dst}/Documentation/p3s/"
	cp "${REPO_DIR}/Documentation/p3s/status-details.md" "${dst}/Documentation/p3s/"
}

run_negative_controls() {
	tmp_base=$(mktemp -d "${TMPDIR:-/tmp}/p3s-modem-audit.XXXXXX")
	trap 'rm -rf -- "${tmp_base}"' EXIT

	# Case 1: unbacked CONFIG_WWAN=y enabled in defconfig
	case1="${tmp_base}/case1"
	make_fixture_repo "$case1"
	printf '\nCONFIG_WWAN=y\n' >> "${case1}/arch/arm64/configs/p3s_rescue_defconfig"
	if "$SCRIPT_PATH" --repo "$case1" --no-self-test >/dev/null 2>&1; then
		bad "negative control 1 failed: CONFIG_WWAN=y was accepted"
	else
		ok "negative control 1 rejected CONFIG_WWAN=y"
	fi

	# Case 2: missing verified cp_rmem carveout in DTS
	case2="${tmp_base}/case2"
	make_fixture_repo "$case2"
	sed -i 's/cp_rmem@880000000/removed_modem_region@880000000/' "${case2}/arch/arm64/boot/dts/exynos/exynos2100-p3s.dts"
	if "$SCRIPT_PATH" --repo "$case2" --no-self-test >/dev/null 2>&1; then
		bad "negative control 2 failed: missing cp_rmem carveout was accepted"
	else
		ok "negative control 2 rejected missing cp_rmem carveout"
	fi

	# Case 3: fabricated samsung,exynos-cp compatible in DTS
	case3="${tmp_base}/case3"
	make_fixture_repo "$case3"
	printf '\n/* samsung,exynos-cp */\n' >> "${case3}/arch/arm64/boot/dts/exynos/exynos2100-p3s.dts"
	if "$SCRIPT_PATH" --repo "$case3" --no-self-test >/dev/null 2>&1; then
		bad "negative control 3 failed: fabricated samsung,exynos-cp DTS was accepted"
	else
		ok "negative control 3 rejected fabricated samsung,exynos-cp in DTS"
	fi

	# Case 4: STATUS.md marks Modem green prematurely
	case4="${tmp_base}/case4"
	make_fixture_repo "$case4"
	sed -i 's/^| 🟡 | Modem |/| ✅ | Modem |/' "${case4}/Documentation/p3s/STATUS.md"
	if "$SCRIPT_PATH" --repo "$case4" --no-self-test >/dev/null 2>&1; then
		bad "negative control 4 failed: unmeasured ✅ Modem row was accepted"
	else
		ok "negative control 4 rejected unmeasured ✅ Modem row"
	fi

	# Case 5: status-details.md drops v101 live recheck marker / timestamp
	case5="${tmp_base}/case5"
	make_fixture_repo "$case5"
	sed -i 's/2026-12-17T07:30:06Z/0000-00-00T00:00:00Z/g; s/chip unreachable on running kernel/removed/g' "${case5}/Documentation/p3s/status-details.md"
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
