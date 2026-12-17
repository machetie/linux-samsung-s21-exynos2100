#!/bin/sh
# SPDX-License-Identifier: GPL-2.0
#
# Host-side regression guard for the v101 30-min wake regression soak (#225).
# Verifies that:
#   1. Documentation/p3s/STATUS.md line 16 pins main f44cd7583 (not stale
#      e2fb266fb / fff81b31e) and keeps Display at 🟡 citing #225 and pending
#      owner panel verification.
#   2. Documentation/p3s/status-details.md records the 2026-12-17 v101 wake soak
#      row (WAKE_SOAK_V101_225, main f44cd7583, #225, wake_max_ms=314.9,
#      decon_trig=0x00003061) while keeping #225 pending same-wake owner panel
#      photo (never claiming owner/panel verification).
#   3. Negative controls reject removing the soak row, dropping #225, claiming
#      owner/panel verification, and regressing the STATUS.md pinned SHA.
#
# Usage:
#   p3s-rescue/scripts/test-wake-soak-v101-audit.sh [--repo DIR] [--no-self-test]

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
			echo "test-wake-soak-v101-audit.sh: unknown argument: $1" >&2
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

	for f in "$status_md" "$details_md"; do
		if [ ! -f "$f" ]; then
			bad "missing required file: $f"
			return
		fi
	done

	pin_sha=$(sed -n 's/.*docs re-measured on `main` at `\([0-9a-f]\{9\}\)`.*/\1/p' "$status_md" | head -n 1)
	if [ -n "$pin_sha" ] && [ "$pin_sha" != "e2fb266fb" ] && [ "$pin_sha" != "fff81b31e" ]; then
		ok "STATUS.md pins re-measured main SHA ${pin_sha} (not stale pre-v101 pin)"
	else
		bad "STATUS.md missing valid re-measured main SHA pin (got '${pin_sha}')"
	fi

	if grep -qE '^\|[[:space:]]*🟡[[:space:]]*\|[[:space:]]*Display[[:space:]]*\|.*pending owner panel verification.*\|.*pending same-wake panel photo.*#225' "$status_md"; then
		ok "STATUS.md keeps Display at 🟡 pending owner panel verification (#225)"
	else
		bad "STATUS.md Display row altered away from 🟡 or dropped #225 pending owner panel wording"
	fi

	soak_row=$(grep -E '^\|[[:space:]]*2026-12-17[[:space:]]*\|.*WAKE_SOAK_V101_225' "$details_md" || true)
	if [ -z "$soak_row" ]; then
		bad "status-details.md missing 2026-12-17 WAKE_SOAK_V101_225 row"
		return
	fi

	if printf '%s\n' "$soak_row" | grep -q '#225' && \
		printf '%s\n' "$soak_row" | grep -q 'f44cd7583' && \
		printf '%s\n' "$soak_row" | grep -q 'wake_max_ms=314.9' && \
		printf '%s\n' "$soak_row" | grep -q 'decon_trig=0x00003061' && \
		printf '%s\n' "$soak_row" | grep -q 'pending same-wake owner panel photo'; then
		ok "status-details.md documents 2026-12-17 v101 wake soak (#225) with pending owner panel photo"
	else
		bad "status-details.md 2026-12-17 WAKE_SOAK_V101_225 row missing #225, f44cd7583, or soak metrics"
	fi

	if printf '%s\n' "$soak_row" | grep -qiE 'owner[[:space:]]+(panel[[:space:]]+)?(verified|confirmed)|panel[[:space:]]+(verified|confirmed)[[:space:]]+by[[:space:]]+owner|#225[[:space:]]+closed'; then
		bad "status-details.md WAKE_SOAK_V101_225 row falsely claims owner panel verification or closed #225"
	else
		ok "status-details.md WAKE_SOAK_V101_225 row does not claim owner panel verification"
	fi
}

make_fixture_repo() {
	dst="$1"
	mkdir -p "${dst}/Documentation/p3s"
	cp "${REPO_DIR}/Documentation/p3s/STATUS.md" "${dst}/Documentation/p3s/"
	cp "${REPO_DIR}/Documentation/p3s/status-details.md" "${dst}/Documentation/p3s/"
}

run_negative_controls() {
	tmp_base=$(mktemp -d "${TMPDIR:-/tmp}/p3s-wake-soak-v101-audit.XXXXXX")
	trap 'rm -rf -- "${tmp_base}"' EXIT

	# Case 1: remove WAKE_SOAK_V101_225 row from status-details.md
	case1="${tmp_base}/case1"
	make_fixture_repo "$case1"
	sed -i '/WAKE_SOAK_V101_225/d' "${case1}/Documentation/p3s/status-details.md"
	if "$SCRIPT_PATH" --repo "$case1" --no-self-test >/dev/null 2>&1; then
		bad "negative control 1 failed: removed WAKE_SOAK_V101_225 row was accepted"
	else
		ok "negative control 1 rejected missing WAKE_SOAK_V101_225 row"
	fi

	# Case 2: drop #225 from WAKE_SOAK_V101_225 row
	case2="${tmp_base}/case2"
	make_fixture_repo "$case2"
	sed -i '/WAKE_SOAK_V101_225/s/#225/#000/g' "${case2}/Documentation/p3s/status-details.md"
	if "$SCRIPT_PATH" --repo "$case2" --no-self-test >/dev/null 2>&1; then
		bad "negative control 2 failed: soak row without #225 was accepted"
	else
		ok "negative control 2 rejected soak row missing #225"
	fi

	# Case 3: claim owner panel verification in soak row / STATUS.md Display row
	case3="${tmp_base}/case3"
	make_fixture_repo "$case3"
	sed -i '/WAKE_SOAK_V101_225/s/pending same-wake owner panel photo/owner panel verified/' "${case3}/Documentation/p3s/status-details.md"
	if "$SCRIPT_PATH" --repo "$case3" --no-self-test >/dev/null 2>&1; then
		bad "negative control 3 failed: premature owner panel verification claim was accepted"
	else
		ok "negative control 3 rejected premature owner panel verification claim"
	fi

	# Case 4: regress STATUS.md re-measured pin to e2fb266fb
	case4="${tmp_base}/case4"
	make_fixture_repo "$case4"
	sed -i 's/docs re-measured on `main` at `[0-9a-f]\{9\}`/docs re-measured on `main` at `e2fb266fb`/g' "${case4}/Documentation/p3s/STATUS.md"
	if "$SCRIPT_PATH" --repo "$case4" --no-self-test >/dev/null 2>&1; then
		bad "negative control 4 failed: regressed STATUS.md pin e2fb266fb was accepted"
	else
		ok "negative control 4 rejected regressed STATUS.md pin"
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
