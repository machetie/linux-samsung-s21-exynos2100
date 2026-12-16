#!/bin/sh
# SPDX-License-Identifier: GPL-2.0
#
# Host-side regression guard for #223 (p3s unplugged battery / charging limit).
# Verifies that:
#   1. Documentation/p3s/STATUS.md keeps Battery, charger at ✅ with a non-empty
#      "Unplugged behaviour (battery-only discharge, charger detach/re-attach,
#      PD renegotiation" Open cell citing #223, without fabricated unplugged or
#      discharge PASS claims.
#   2. Documentation/p3s/status-details.md keeps Battery, charger at 🟢 with the
#      attached PD 3.0 sink + max77705-charger state and explicit "Unplugged
#      behaviour not measured" remainder (#223), without fabricated unplugged /
#      discharge PASS claims across docs.
#   3. .github/workflows/*.yml contain zero remote cable-unplug, UDC teardown,
#      or flash instructions.
#   4. Negative controls on temporary copies reject:
#      - fabricated unplugged/discharge PASS claim in docs
#      - cleared Battery, charger Open cell in STATUS.md
#      - Battery, charger row demoted below ✅ in STATUS.md
#      - remote cable-unplug / UDC teardown / flash instruction in CI
#
# Usage:
#   p3s-rescue/scripts/test-unplugged-audit.sh [--repo DIR] [--no-self-test]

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
			echo "test-unplugged-audit.sh: unknown argument: $1" >&2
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

has_bad_unplugged_claim() {
	f="$1"
	if grep -qiE '(unplugged([[:space:]]+(behaviour|behavior|discharge|charging))?|battery-only([[:space:]]+discharge)?|discharge([[:space:]]+rate)?|charger[[:space:]]+detach(/re-attach)?|pd[[:space:]]+renegotiation)[[:space:]]+(is[[:space:]]+|was[[:space:]]+|has[[:space:]]+|on[[:space:]]+v[0-9]+[[:space:]]+)?(passed|verified|measured ok|measured on hardware|succeeded|tested ok)|status=Discharging[^|;()]{0,30}(verified|observed)|Discharging observed' "$f"; then
		return 0
	fi
	return 1
}

check_repo() {
	status_md="${REPO_DIR}/Documentation/p3s/STATUS.md"
	details_md="${REPO_DIR}/Documentation/p3s/status-details.md"
	matrix_md="${REPO_DIR}/docs/p3s-acceptance-matrix.md"
	wf_dir="${REPO_DIR}/.github/workflows"

	for f in "$status_md" "$details_md"; do
		if [ ! -f "$f" ]; then
			bad "missing required file: $f"
			return
		fi
	done

	if [ ! -d "$wf_dir" ]; then
		bad "missing workflows directory: $wf_dir"
		return
	fi

	batt_status_row=$(grep -E '^\|[[:space:]]*✅[[:space:]]*\|[[:space:]]*Battery, charger[[:space:]]*\|' "$status_md" || true)
	if [ -n "$batt_status_row" ] && \
		printf '%s\n' "$batt_status_row" | grep -qE '\|[^|]*Unplugged behaviour \(battery-only discharge, charger detach/re-attach, PD renegotiation[^|]*#223[^|]*\|$' && \
		! has_bad_unplugged_claim "$status_md"; then
		ok "STATUS.md keeps Battery, charger at ✅ with Unplugged behaviour Open cell (#223)"
	else
		bad "STATUS.md Battery, charger row demoted, missing #223 Open cell, or has fabricated unplugged claim (#223)"
	fi

	batt_detail_row=$(grep -E '^\|[[:space:]]*Battery, charger[[:space:]]*\|' "$details_md" || true)
	matrix_ok=1
	if [ -f "$matrix_md" ] && has_bad_unplugged_claim "$matrix_md"; then
		matrix_ok=0
	fi
	if [ -n "$batt_detail_row" ] && \
		printf '%s\n' "$batt_detail_row" | grep -q '🟢' && \
		printf '%s\n' "$batt_detail_row" | grep -q 'usb_power_delivery' && \
		printf '%s\n' "$batt_detail_row" | grep -q 'chgtyp=3' && \
		printf '%s\n' "$batt_detail_row" | grep -q 'Unplugged behaviour not measured' && \
		printf '%s\n' "$batt_detail_row" | grep -q '#223' && \
		! has_bad_unplugged_claim "$details_md" && \
		[ "$matrix_ok" -eq 1 ]; then
		ok "status-details.md documents #223 attached PD3.0/charger state and unmeasured unplugged limit"
	else
		bad "status-details.md (or matrix) Battery, charger documentation incomplete or fabricated (#223)"
	fi

	wf_hits=$(grep -rnE '(p3s-flash-boot|p3s-reboot-recovery|fastboot[[:space:]]+flash|usb_role/[^/]+/role|/sys/class/udc/[^/]+/soft_connect|>[^#]*/sys/class/udc/|/sys/power/state|systemctl[[:space:]]+(poweroff|reboot|halt))' "$wf_dir"/*.yml 2>/dev/null || true)
	if [ -z "$wf_hits" ]; then
		ok ".github/workflows/*.yml contain no remote unplug or flash commands"
	else
		bad ".github/workflows/*.yml contain forbidden remote unplug/flash command (#223): ${wf_hits}"
	fi
}

make_fixture_repo() {
	dst="$1"
	mkdir -p \
		"${dst}/Documentation/p3s" \
		"${dst}/docs" \
		"${dst}/.github/workflows"
	cp "${REPO_DIR}/Documentation/p3s/STATUS.md" "${dst}/Documentation/p3s/"
	cp "${REPO_DIR}/Documentation/p3s/status-details.md" "${dst}/Documentation/p3s/"
	if [ -f "${REPO_DIR}/docs/p3s-acceptance-matrix.md" ]; then
		cp "${REPO_DIR}/docs/p3s-acceptance-matrix.md" "${dst}/docs/"
	fi
	cp "${REPO_DIR}"/.github/workflows/*.yml "${dst}/.github/workflows/"
}

run_negative_controls() {
	tmp_base=$(mktemp -d "${TMPDIR:-/tmp}/p3s-unplugged-audit.XXXXXX")
	trap 'rm -rf -- "${tmp_base}"' EXIT

	# Case 1: fabricated unplugged/discharge PASS claim in docs
	case1="${tmp_base}/case1"
	make_fixture_repo "$case1"
	sed -i 's/Unplugged behaviour not measured/Unplugged discharge passed on v99/' "${case1}/Documentation/p3s/status-details.md"
	if "$SCRIPT_PATH" --repo "$case1" --no-self-test >/dev/null 2>&1; then
		bad "negative control 1 failed: fabricated unplugged/discharge PASS claim was accepted"
	else
		ok "negative control 1 rejected fabricated unplugged/discharge PASS claim"
	fi

	# Case 2: Battery, charger Open cell cleared prematurely in STATUS.md
	case2="${tmp_base}/case2"
	make_fixture_repo "$case2"
	sed -i -E 's/^(\| ✅ \| Battery, charger \|[^|]*\|).*$/\1 |/' "${case2}/Documentation/p3s/STATUS.md"
	if "$SCRIPT_PATH" --repo "$case2" --no-self-test >/dev/null 2>&1; then
		bad "negative control 2 failed: cleared Battery, charger Open cell was accepted"
	else
		ok "negative control 2 rejected cleared Battery, charger Open cell"
	fi

	# Case 3: Battery, charger row demoted below ✅ in STATUS.md
	case3="${tmp_base}/case3"
	make_fixture_repo "$case3"
	sed -i -E 's/^\| ✅ \| Battery, charger \|/| 🟡 | Battery, charger |/' "${case3}/Documentation/p3s/STATUS.md"
	if "$SCRIPT_PATH" --repo "$case3" --no-self-test >/dev/null 2>&1; then
		bad "negative control 3 failed: demoted Battery, charger row was accepted"
	else
		ok "negative control 3 rejected demoted Battery, charger row"
	fi

	# Case 4: remote unplug / flash instruction added to CI workflow
	case4="${tmp_base}/case4"
	make_fixture_repo "$case4"
	printf '\n          echo host > /sys/class/usb_role/10e00000.usb-role-switch/role && p3s-flash-boot /tmp/boot.img\n' >> "${case4}/.github/workflows/host-tests.yml"
	if "$SCRIPT_PATH" --repo "$case4" --no-self-test >/dev/null 2>&1; then
		bad "negative control 4 failed: CI remote unplug/flash command was accepted"
	else
		ok "negative control 4 rejected CI remote unplug/flash command"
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
