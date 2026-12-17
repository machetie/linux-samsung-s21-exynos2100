#!/bin/sh
# SPDX-License-Identifier: GPL-2.0
#
# Host-side regression guard for #221 / #143 / #244 (p3s cold-boot / RTC cold-start).
# Verifies that:
#   1. Documentation/p3s/STATUS.md keeps Boot, storage at ✅ with documented
#      #244 power-cycle evidence on v103 (52bbb5e0, #221, #244) and cleared
#      Open cell, and promotes RTC to ✅ with #244 cold-start evidence while
#      keeping the fix/suspend-148 alarm-wake remainder (#143), without
#      overclaiming multi-cycle cold boots or other units.
#   2. Documentation/p3s/status-details.md documents Boot into Debian (🟢),
#      RTC (🟢), and the top Sources-by-date row with the 84dd0829 -> 52bbb5e0
#      boot chain, s2mps23-acpm-rtc hctosys, reset_reason, and "other units
#      not measured", without fabricated overclaims across docs.
#   3. docs/p3s-acceptance-matrix.md #221 row reflects the #244 power-cycle
#      measurement without the stale owner-gated remainder wording.
#   4. .github/workflows/*.yml contain zero flash or power-cycle commands.
#   5. Negative controls on temporary copies reject overclaims, evidence
#      removal, row demotion, stale Open cell, and CI flash/power-cycle cmds.
#
# Usage:
#   p3s-rescue/scripts/test-cold-boot-audit.sh [--repo DIR] [--no-self-test]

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
			echo "test-cold-boot-audit.sh: unknown argument: $1" >&2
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

has_bad_cold_claim() {
	f="$1"
	if grep -qiE '3 consecutive cold boots|[2-9][0-9]*[[:space:]]+(consecutive[[:space:]]+)?cold[ -](boot|start)s?|multiple[[:space:]]+cold[ -](boot|start)s?|3x[[:space:]]+cold[ -](boot|start)|(cold[ -](boot|start)|cold power-off boot|power[- ]?cycle)[^|;()]{0,40}[[:space:]](passed|verified|succeeded)[^|;()]{0,30}v([0-9]{1,2}|10[0-2])([^0-9]|$)|other units[^|;()]{0,20}(passed|verified|measured([[:space:]]|[.,;)]|$))' "$f"; then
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

	boot_status_row=$(grep -E '^\|[[:space:]]*✅[[:space:]]*\|[[:space:]]*Boot, storage[[:space:]]*\|' "$status_md" || true)
	boot_state_cell=$(printf '%s\n' "$boot_status_row" | awk -F'|' '{print $4}')
	boot_open_cell=$(printf '%s\n' "$boot_status_row" | awk -F'|' '{print $5}')
	if [ -n "$boot_status_row" ] && \
		printf '%s\n' "$boot_state_cell" | grep -q 'v103' && \
		printf '%s\n' "$boot_state_cell" | grep -q '52bbb5e0' && \
		printf '%s\n' "$boot_state_cell" | grep -q '2026-12-17T19:33Z' && \
		printf '%s\n' "$boot_state_cell" | grep -q '#221' && \
		printf '%s\n' "$boot_state_cell" | grep -q '#244' && \
		printf '%s\n' "$boot_open_cell" | grep -qE '^[[:space:]]*$' && \
		! has_bad_cold_claim "$status_md"; then
		ok "STATUS.md keeps Boot, storage at ✅ with #244/#221 power-cycle evidence and empty Open cell"
	else
		bad "STATUS.md Boot, storage row demoted, missing #244/#221 evidence, non-empty Open cell, or has overclaim"
	fi

	rtc_status_row=$(grep -E '^\|[[:space:]]*✅[[:space:]]*\|[[:space:]]*RTC[[:space:]]*\|' "$status_md" || true)
	rtc_state_cell=$(printf '%s\n' "$rtc_status_row" | awk -F'|' '{print $4}')
	rtc_open_cell=$(printf '%s\n' "$rtc_status_row" | awk -F'|' '{print $5}')
	if [ -n "$rtc_status_row" ] && \
		printf '%s\n' "$rtc_state_cell" | grep -q 'rtc0' && \
		printf '%s\n' "$rtc_state_cell" | grep -q 'hctosys' && \
		printf '%s\n' "$rtc_state_cell" | grep -q '19:34:14Z' && \
		printf '%s\n' "$rtc_state_cell" | grep -q '#143' && \
		printf '%s\n' "$rtc_state_cell" | grep -q '#244' && \
		printf '%s\n' "$rtc_open_cell" | grep -q 'fix/suspend-148' && \
		printf '%s\n' "$rtc_open_cell" | grep -q '#143'; then
		ok "STATUS.md keeps RTC at ✅ with #244 cold-start evidence and fix/suspend-148 Open remainder"
	else
		bad "STATUS.md RTC row demoted, missing cold-start evidence, or missing fix/suspend-148 Open remainder (#143)"
	fi

	boot_detail_row=$(grep -E '^\|[[:space:]]*Boot into Debian[[:space:]]*\|' "$details_md" || true)
	rtc_detail_row=$(grep -E '^\|[[:space:]]*RTC[[:space:]]*\|' "$details_md" || true)
	cold_cycle_row=$(grep -E '^\|[[:space:]]*2026-12-17[[:space:]]*\|.*52bbb5e0.*1797536054' "$details_md" || true)
	matrix_ok=1
	if [ -f "$matrix_md" ]; then
		matrix_221_row=$(grep -E '^\|[[:space:]]*\*\*#221\*\*[[:space:]]*\|' "$matrix_md" || true)
		if has_bad_cold_claim "$matrix_md" || \
			[ -z "$matrix_221_row" ] || \
			printf '%s\n' "$matrix_221_row" | grep -q 'owner-gated power-off cold start remainder' || \
			! printf '%s\n' "$matrix_221_row" | grep -q '#244' || \
			! printf '%s\n' "$matrix_221_row" | grep -q '52bbb5e0'; then
			matrix_ok=0
		fi
	fi
	if [ -n "$boot_detail_row" ] && \
		printf '%s\n' "$boot_detail_row" | grep -q '🟢' && \
		printf '%s\n' "$boot_detail_row" | grep -q 'journalctl --list-boots' && \
		printf '%s\n' "$boot_detail_row" | grep -q 'hctosys' && \
		printf '%s\n' "$boot_detail_row" | grep -q '84dd0829' && \
		printf '%s\n' "$boot_detail_row" | grep -q '52bbb5e0' && \
		printf '%s\n' "$boot_detail_row" | grep -q 'other units not measured' && \
		printf '%s\n' "$boot_detail_row" | grep -q '#221' && \
		printf '%s\n' "$boot_detail_row" | grep -q '#244' && \
		[ -n "$rtc_detail_row" ] && \
		printf '%s\n' "$rtc_detail_row" | grep -q '🟢' && \
		! printf '%s\n' "$rtc_detail_row" | grep -q 'Cold start (power off) persistence not tested' && \
		printf '%s\n' "$rtc_detail_row" | grep -q 's2mps23-acpm-rtc' && \
		printf '%s\n' "$rtc_detail_row" | grep -q '19:34:14 UTC' && \
		printf '%s\n' "$rtc_detail_row" | grep -q 'fix/suspend-148' && \
		[ -n "$cold_cycle_row" ] && \
		printf '%s\n' "$cold_cycle_row" | grep -q 'RST_STAT=0x80010000' && \
		printf '%s\n' "$cold_cycle_row" | grep -q 'INFORM2=0x70000000' && \
		printf '%s\n' "$cold_cycle_row" | grep -q '#244' && \
		printf '%s\n' "$cold_cycle_row" | grep -q '#221' && \
		printf '%s\n' "$cold_cycle_row" | grep -q '#143' && \
		! has_bad_cold_claim "$details_md" && \
		[ "$matrix_ok" -eq 1 ]; then
		ok "status-details.md and matrix document #244/#221/#143 cold power-cycle + RTC without overclaims"
	else
		bad "status-details.md (or matrix) cold-boot / RTC documentation incomplete, stale, or overclaimed"
	fi

	wf_hits=$(grep -rnE '(p3s-flash-boot|p3s-reboot-recovery|fastboot[[:space:]]+flash|systemctl[[:space:]]+(poweroff|reboot|halt)|/sys/power/state|\bpoweroff\b|\bdd[[:space:]]+[^#]*of=/dev/)' "$wf_dir"/*.yml 2>/dev/null || true)
	if [ -z "$wf_hits" ]; then
		ok ".github/workflows/*.yml contain no flash or power-cycle commands"
	else
		bad ".github/workflows/*.yml contain forbidden flash/power-cycle command (#221): ${wf_hits}"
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
	tmp_base=$(mktemp -d "${TMPDIR:-/tmp}/p3s-cold-boot-audit.XXXXXX")
	trap 'rm -rf -- "${tmp_base}"' EXIT

	# Case 1: fabricated multi-cycle overclaim in docs
	case1="${tmp_base}/case1"
	make_fixture_repo "$case1"
	sed -i 's/1 power-cycle cold boot measured on `v103`/3 consecutive cold boots passed on v99/' "${case1}/Documentation/p3s/status-details.md"
	if "$SCRIPT_PATH" --repo "$case1" --no-self-test >/dev/null 2>&1; then
		bad "negative control 1 failed: overclaimed multi-cycle cold-boot claim was accepted"
	else
		ok "negative control 1 rejected overclaimed multi-cycle cold-boot claim"
	fi

	# Case 2: #244 / 52bbb5e0 evidence removed from Boot, storage State cell in STATUS.md
	case2="${tmp_base}/case2"
	make_fixture_repo "$case2"
	sed -i -E 's/^(\| ✅ \| Boot, storage \|)[^|]*\|(.*)$/\1 Boots Debian from `userdata`; 3 warm boots, UFS read\/write stress passed |\2/' "${case2}/Documentation/p3s/STATUS.md"
	if "$SCRIPT_PATH" --repo "$case2" --no-self-test >/dev/null 2>&1; then
		bad "negative control 2 failed: Boot, storage row without #244 evidence was accepted"
	else
		ok "negative control 2 rejected Boot, storage row missing #244 evidence"
	fi

	# Case 3: Boot, storage row demoted below ✅ in STATUS.md
	case3="${tmp_base}/case3"
	make_fixture_repo "$case3"
	sed -i -E 's/^\| ✅ \| Boot, storage \|/| 🟡 | Boot, storage |/' "${case3}/Documentation/p3s/STATUS.md"
	if "$SCRIPT_PATH" --repo "$case3" --no-self-test >/dev/null 2>&1; then
		bad "negative control 3 failed: demoted Boot, storage row was accepted"
	else
		ok "negative control 3 rejected demoted Boot, storage row"
	fi

	# Case 4: flash / power-cycle instruction added to CI workflow
	case4="${tmp_base}/case4"
	make_fixture_repo "$case4"
	printf '\n          p3s-flash-boot /tmp/boot.img && systemctl poweroff\n' >> "${case4}/.github/workflows/host-tests.yml"
	if "$SCRIPT_PATH" --repo "$case4" --no-self-test >/dev/null 2>&1; then
		bad "negative control 4 failed: CI flash/power-cycle command was accepted"
	else
		ok "negative control 4 rejected CI flash/power-cycle command"
	fi

	# Case 5: RTC row demoted below ✅ in STATUS.md
	case5="${tmp_base}/case5"
	make_fixture_repo "$case5"
	sed -i -E 's/^\| ✅ \| RTC \|/| 🟡 | RTC |/' "${case5}/Documentation/p3s/STATUS.md"
	if "$SCRIPT_PATH" --repo "$case5" --no-self-test >/dev/null 2>&1; then
		bad "negative control 5 failed: demoted RTC row was accepted"
	else
		ok "negative control 5 rejected demoted RTC row"
	fi

	# Case 6: stale Cold boot (power cycle) Open cell restored in STATUS.md
	case6="${tmp_base}/case6"
	make_fixture_repo "$case6"
	sed -i -E 's/^(\| ✅ \| Boot, storage \|[^|]*\|)[^|]*\|$/\1 Cold boot (power cycle, #221) |/' "${case6}/Documentation/p3s/STATUS.md"
	if "$SCRIPT_PATH" --repo "$case6" --no-self-test >/dev/null 2>&1; then
		bad "negative control 6 failed: non-empty Boot, storage Open cell was accepted"
	else
		ok "negative control 6 rejected non-empty Boot, storage Open cell"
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
