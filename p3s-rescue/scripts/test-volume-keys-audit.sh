#!/bin/sh
# SPDX-License-Identifier: GPL-2.0
#
# Host-side regression guard for #188 (p3s Volume keys pending owner press).
# Verifies that:
#   1. Documentation/p3s/STATUS.md keeps Volume keys at ⚪ with gpio-keys/event2
#      and an Open cell linking #188.
#   2. Documentation/p3s/status-details.md documents #188 (including the
#      2026-12-16T08:46:33Z, 2026-12-16T21:54:36Z, and 2026-12-17T21:30:23Z
#      v103 live checks plus DTBO/pinctrl audit and Sources by date row).
#   3. arch/arm64/boot/dts/exynos/exynos2100-p3s.dts preserves gpio-keys wiring
#      for KEY_VOLUMEDOWN (gpa0-4) and KEY_VOLUMEUP (gpa0-3).
#   4. Negative controls on temporary copies reject missing #188 link in
#      STATUS.md, premature STATUS.md promotion away from ⚪, missing #188
#      evidence in status-details.md, and missing 2026-12-17 v103 recheck
#      markers in status-details.md.
#
# Usage:
#   p3s-rescue/scripts/test-volume-keys-audit.sh [--repo DIR] [--no-self-test]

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
			echo "test-volume-keys-audit.sh: unknown argument: $1" >&2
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
	status_md="${REPO_DIR}/Documentation/p3s/STATUS.md"
	details_md="${REPO_DIR}/Documentation/p3s/status-details.md"
	dts="${REPO_DIR}/arch/arm64/boot/dts/exynos/exynos2100-p3s.dts"

	for f in "$status_md" "$details_md" "$dts"; do
		if [ ! -f "$f" ]; then
			bad "missing required file: $f"
			return
		fi
	done

	if grep -qE '^\|[[:space:]]*⚪[[:space:]]*\|[[:space:]]*Volume keys[[:space:]]*\|.*gpio-keys.*event2.*\|.*pending.*#188' "$status_md"; then
		ok "STATUS.md keeps Volume keys at ⚪ with gpio-keys/event2 and #188 Open link"
	else
		bad "STATUS.md Volume keys row missing ⚪, gpio-keys/event2, pending wording, or #188 link"
	fi

	vol_detail=$(grep -E '^\|[[:space:]]*Volume keys[[:space:]]*\|' "$details_md" || true)
	if [ -n "$vol_detail" ] && \
		printf '%s\n' "$vol_detail" | grep -q '⚪' && \
		printf '%s\n' "$vol_detail" | grep -q '#188' && \
		printf '%s\n' "$vol_detail" | grep -q '2026-12-16T08:46:33Z' && \
		printf '%s\n' "$vol_detail" | grep -q '2026-12-16T21:54:36Z' && \
		printf '%s\n' "$vol_detail" | grep -q 'IRQ 96' && \
		grep -q 'ea3a81918' "$details_md"; then
		ok "status-details.md documents #188 Volume keys checks (08:46Z + 21:54Z recheck)"
	else
		bad "status-details.md Volume keys entry missing #188, 08:46Z, or 21:54Z audit evidence"
	fi

	src_row=$(grep -E '^\|[[:space:]]*2026-12-17[[:space:]]*\|.*v103.*0b1ead97b.*#188' "$details_md" || true)
	if [ -n "$vol_detail" ] && \
		printf '%s\n' "$vol_detail" | grep -q '0b1ead97b' && \
		printf '%s\n' "$vol_detail" | grep -q '2026-12-17T21:30:23Z' && \
		printf '%s\n' "$vol_detail" | grep -q '52bbb5e0-2c43-4fce-a00d-48da5024ff5f' && \
		printf '%s\n' "$vol_detail" | grep -q 'hardware press still required' && \
		[ -n "$src_row" ] && \
		printf '%s\n' "$src_row" | grep -q '2026-12-17T21:30:23Z' && \
		printf '%s\n' "$src_row" | grep -q '52bbb5e0-2c43-4fce-a00d-48da5024ff5f' && \
		printf '%s\n' "$src_row" | grep -q 'hardware press still required'; then
		ok "status-details.md documents #188 v103 live recheck (0b1ead97b, 2026-12-17T21:30:23Z)"
	else
		bad "status-details.md Volume keys row or Sources by date missing #188 v103 recheck marker or timestamp"
	fi

	if grep -q 'compatible = "gpio-keys";' "$dts" && \
		grep -q 'gpios = <&gpa0 4 GPIO_ACTIVE_LOW>;' "$dts" && \
		grep -q 'gpios = <&gpa0 3 GPIO_ACTIVE_LOW>;' "$dts"; then
		ok "exynos2100-p3s.dts preserves gpio-keys gpa0-4/gpa0-3 wiring"
	else
		bad "exynos2100-p3s.dts missing gpio-keys gpa0-4/gpa0-3 wiring"
	fi
}

make_fixture_repo() {
	dst="$1"
	mkdir -p \
		"${dst}/Documentation/p3s" \
		"${dst}/arch/arm64/boot/dts/exynos"
	cp "${REPO_DIR}/Documentation/p3s/STATUS.md" "${dst}/Documentation/p3s/"
	cp "${REPO_DIR}/Documentation/p3s/status-details.md" "${dst}/Documentation/p3s/"
	cp "${REPO_DIR}/arch/arm64/boot/dts/exynos/exynos2100-p3s.dts" "${dst}/arch/arm64/boot/dts/exynos/"
}

run_negative_controls() {
	tmp_base=$(mktemp -d "${TMPDIR:-/tmp}/p3s-volume-keys-audit.XXXXXX")
	trap 'rm -rf -- "${tmp_base}"' EXIT

	# Case 1: remove #188 link from STATUS.md Volume keys Open cell
	case1="${tmp_base}/case1"
	make_fixture_repo "$case1"
	sed -i -E 's/^(\| ⚪ \| Volume keys \|[^|]*\|).*$/\1 |/' "${case1}/Documentation/p3s/STATUS.md"
	if "$SCRIPT_PATH" --repo "$case1" --no-self-test >/dev/null 2>&1; then
		bad "negative control 1 failed: Volume keys row without #188 link was accepted"
	else
		ok "negative control 1 rejected missing #188 link in STATUS.md Volume keys row"
	fi

	# Case 2: promote STATUS.md Volume keys row away from ⚪
	case2="${tmp_base}/case2"
	make_fixture_repo "$case2"
	sed -i 's/^| ⚪ | Volume keys |/| ✅ | Volume keys |/' "${case2}/Documentation/p3s/STATUS.md"
	if "$SCRIPT_PATH" --repo "$case2" --no-self-test >/dev/null 2>&1; then
		bad "negative control 2 failed: promoted Volume keys row was accepted"
	else
		ok "negative control 2 rejected premature Volume keys promotion"
	fi

	# Case 3: drop #188 evidence from status-details.md
	case3="${tmp_base}/case3"
	make_fixture_repo "$case3"
	sed -i 's/#188/#000/g' "${case3}/Documentation/p3s/status-details.md"
	if "$SCRIPT_PATH" --repo "$case3" --no-self-test >/dev/null 2>&1; then
		bad "negative control 3 failed: missing #188 evidence in status-details.md was accepted"
	else
		ok "negative control 3 rejected missing #188 evidence in status-details.md"
	fi

	# Case 4: drop v103 live recheck marker / timestamp from status-details.md
	case4="${tmp_base}/case4"
	make_fixture_repo "$case4"
	sed -i 's/2026-12-17T21:30:23Z/0000-00-00T00:00:00Z/g; s/hardware press still required/removed/g' "${case4}/Documentation/p3s/status-details.md"
	if "$SCRIPT_PATH" --repo "$case4" --no-self-test >/dev/null 2>&1; then
		bad "negative control 4 failed: missing v103 recheck marker was accepted"
	else
		ok "negative control 4 rejected missing v103 recheck marker"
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
