#!/bin/sh
# SPDX-License-Identifier: GPL-2.0
#
# Host-side regression guard for #221 (p3s cold-boot / full power cycle limit).
# Verifies that:
#   1. Documentation/p3s/STATUS.md keeps Boot, storage at ✅ with a non-empty
#      "Cold boot (power cycle" Open cell citing #221, without fabricated
#      cold-boot PASS claims.
#   2. Documentation/p3s/status-details.md keeps Boot into Debian at 🟢 with
#      the 2-boot warm journal history, cold-start prerequisites, and explicit
#      "never measured" cold power-off remainder (#221), without fabricated
#      cold-boot PASS claims across docs.
#   3. .github/workflows/*.yml contain zero flash or power-cycle commands.
#   4. Negative controls on temporary copies reject:
#      - fabricated cold-boot PASS claim in docs
#      - cleared Boot, storage Open cell in STATUS.md
#      - Boot, storage row demoted below ✅ in STATUS.md
#      - flash / power-cycle instruction added to CI workflows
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
			sed -n '2,24p' "$0"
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
	if grep -qiE '(cold[ -](boot|start)|cold power-off boot|power[- ]?cycle)[^|;()]{0,40}[[:space:]](passed|verified|measured ok|measured on hardware|succeeded)|3 consecutive cold boots' "$f"; then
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
	if [ -n "$boot_status_row" ] && \
		printf '%s\n' "$boot_status_row" | grep -qE '\|[^|]*Cold boot \(power cycle[^|]*#221[^|]*\|$' && \
		! has_bad_cold_claim "$status_md"; then
		ok "STATUS.md keeps Boot, storage at ✅ with Cold boot (power cycle) Open cell (#221)"
	else
		bad "STATUS.md Boot, storage row demoted, missing #221 Open cell, or has fabricated cold-boot claim (#221)"
	fi

	boot_detail_row=$(grep -E '^\|[[:space:]]*Boot into Debian[[:space:]]*\|' "$details_md" || true)
	matrix_ok=1
	if [ -f "$matrix_md" ] && has_bad_cold_claim "$matrix_md"; then
		matrix_ok=0
	fi
	if [ -n "$boot_detail_row" ] && \
		printf '%s\n' "$boot_detail_row" | grep -q '🟢' && \
		printf '%s\n' "$boot_detail_row" | grep -q 'journalctl --list-boots' && \
		printf '%s\n' "$boot_detail_row" | grep -q 'hctosys' && \
		printf '%s\n' "$boot_detail_row" | grep -q 'Cold power-off boot and other units not measured' && \
		printf '%s\n' "$boot_detail_row" | grep -q '#221' && \
		! has_bad_cold_claim "$details_md" && \
		[ "$matrix_ok" -eq 1 ]; then
		ok "status-details.md documents #221 warm-boot history and unmeasured cold power-off limit"
	else
		bad "status-details.md (or matrix) Boot into Debian documentation incomplete or fabricated (#221)"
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

	# Case 1: fabricated cold-boot PASS claim in docs
	case1="${tmp_base}/case1"
	make_fixture_repo "$case1"
	sed -i 's/Cold power-off boot and other units not measured/Cold boot passed on v99/' "${case1}/Documentation/p3s/status-details.md"
	if "$SCRIPT_PATH" --repo "$case1" --no-self-test >/dev/null 2>&1; then
		bad "negative control 1 failed: fabricated cold-boot PASS claim was accepted"
	else
		ok "negative control 1 rejected fabricated cold-boot PASS claim"
	fi

	# Case 2: Cold boot Open cell cleared prematurely in STATUS.md
	case2="${tmp_base}/case2"
	make_fixture_repo "$case2"
	sed -i -E 's/^(\| ✅ \| Boot, storage \|[^|]*\|).*$/\1 |/' "${case2}/Documentation/p3s/STATUS.md"
	if "$SCRIPT_PATH" --repo "$case2" --no-self-test >/dev/null 2>&1; then
		bad "negative control 2 failed: cleared Boot, storage Open cell was accepted"
	else
		ok "negative control 2 rejected cleared Boot, storage Open cell"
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
