#!/bin/sh
# SPDX-License-Identifier: GPL-2.0
#
# Host-side regression guard for #219 (p3s BT A2DP + USB audio output-path limit).
# Verifies that:
#   1. arch/arm64/configs/p3s_rescue_defconfig preserves CONFIG_SOUND=y,
#      CONFIG_SND=y, and CONFIG_SND_USB_AUDIO=y.
#   2. Documentation/p3s/STATUS.md keeps Bluetooth and USB audio at 🟡 with a
#      non-empty hardware-gated Open cell citing #219, without claiming
#      auto_null / Dummy Output as a hardware sink or fabricating hw_ptr_delta /
#      hardware playback results.
#   3. Documentation/p3s/status-details.md keeps BT A2DP and USB audio at 🟡
#      with the measured dummy-only stack state (/dev/snd timer-only, gadget
#      UAC unset, "no hardware playback or capture tested", #219), and docs
#      reject fabricated hw_ptr_delta / playback claims or hardware-sink claims
#      for auto_null / Dummy Output.
#   4. Negative controls on temporary copies reject:
#      - auto_null / Dummy Output claimed as a hardware sink
#      - fabricated hw_ptr_delta / hardware playback claim in docs
#      - Bluetooth and USB audio Open cell cleared prematurely in STATUS.md
#      - #219 link dropped from the Bluetooth and USB audio Open cell
#      - CONFIG_SND_USB_AUDIO dropped from p3s_rescue_defconfig
#
# Usage:
#   p3s-rescue/scripts/test-audio-sink-audit.sh [--repo DIR] [--no-self-test]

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
			sed -n '2,28p' "$0"
			exit 0
			;;
		*)
			echo "test-audio-sink-audit.sh: unknown argument: $1" >&2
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

has_bad_doc_claim() {
	f="$1"
	if grep -i 'hw_ptr_delta' "$f" | grep -qv '#209'; then
		return 0
	fi
	if grep -qiE '(auto_null|Dummy Output)[^|]{0,80}(is a hardware sink|hardware sink|real sink|hardware playback|playback verified|audio sink active)|hardware sink[^|]{0,80}(auto_null|Dummy Output)|hw_ptr_delta[^|]{0,40}#219|#219[^|]{0,120}hw_ptr_delta|(hardware playback|usb playback|a2dp playback|dac playback|sink playback)[[:space:]]+(verified|active|passed)' "$f"; then
		return 0
	fi
	return 1
}

check_repo() {
	defconfig="${REPO_DIR}/arch/arm64/configs/p3s_rescue_defconfig"
	status_md="${REPO_DIR}/Documentation/p3s/STATUS.md"
	details_md="${REPO_DIR}/Documentation/p3s/status-details.md"
	matrix_md="${REPO_DIR}/docs/p3s-acceptance-matrix.md"

	for f in "$defconfig" "$status_md" "$details_md"; do
		if [ ! -f "$f" ]; then
			bad "missing required file: $f"
			return
		fi
	done

	if grep -q '^CONFIG_SOUND=y$' "$defconfig" && \
		grep -q '^CONFIG_SND=y$' "$defconfig" && \
		grep -q '^CONFIG_SND_USB_AUDIO=y$' "$defconfig"; then
		ok "p3s_rescue_defconfig preserves CONFIG_SOUND=y, CONFIG_SND=y, and CONFIG_SND_USB_AUDIO=y"
	else
		bad "p3s_rescue_defconfig missing CONFIG_SOUND=y, CONFIG_SND=y, or CONFIG_SND_USB_AUDIO=y (#219)"
	fi

	audio_status_row=$(grep -E '^\|[[:space:]]*🟡[[:space:]]*\|[[:space:]]*Bluetooth and USB audio[[:space:]]*\|' "$status_md" || true)
	if [ -n "$audio_status_row" ] && \
		printf '%s\n' "$audio_status_row" | grep -qE '\|[^|]*#219[^|]*\|$' && \
		printf '%s\n' "$audio_status_row" | grep -qiE '\|[^|]*(sink|DAC)[^|]*#219[^|]*\|$' && \
		! has_bad_doc_claim "$status_md"; then
		ok "STATUS.md keeps Bluetooth and USB audio at 🟡 with open remainder (#219)"
	else
		bad "STATUS.md Bluetooth and USB audio row missing 🟡, #219 Open link, or has unmeasured audio claim (#219)"
	fi

	audio_detail_row=$(grep -E '^\|[[:space:]]*BT A2DP and USB audio[[:space:]]*\|' "$details_md" || true)
	matrix_ok=1
	if [ -f "$matrix_md" ] && has_bad_doc_claim "$matrix_md"; then
		matrix_ok=0
	fi
	if [ -n "$audio_detail_row" ] && \
		printf '%s\n' "$audio_detail_row" | grep -q '🟡' && \
		printf '%s\n' "$audio_detail_row" | grep -q 'auto_null' && \
		printf '%s\n' "$audio_detail_row" | grep -q '/dev/snd' && \
		printf '%s\n' "$audio_detail_row" | grep -q 'CONFIG_SND_USB_AUDIO=y' && \
		printf '%s\n' "$audio_detail_row" | grep -q 'no hardware playback or capture tested' && \
		printf '%s\n' "$audio_detail_row" | grep -q '#219' && \
		! has_bad_doc_claim "$details_md" && \
		[ "$matrix_ok" -eq 1 ]; then
		ok "status-details.md documents #219 dummy-only stack state without fabricated playback claims"
	else
		bad "status-details.md (or matrix) BT A2DP and USB audio documentation incomplete or fabricated (#219)"
	fi
}

make_fixture_repo() {
	dst="$1"
	mkdir -p \
		"${dst}/arch/arm64/configs" \
		"${dst}/Documentation/p3s" \
		"${dst}/docs"
	cp "${REPO_DIR}/arch/arm64/configs/p3s_rescue_defconfig" "${dst}/arch/arm64/configs/"
	cp "${REPO_DIR}/Documentation/p3s/STATUS.md" "${dst}/Documentation/p3s/"
	cp "${REPO_DIR}/Documentation/p3s/status-details.md" "${dst}/Documentation/p3s/"
	if [ -f "${REPO_DIR}/docs/p3s-acceptance-matrix.md" ]; then
		cp "${REPO_DIR}/docs/p3s-acceptance-matrix.md" "${dst}/docs/"
	fi
}

run_negative_controls() {
	tmp_base=$(mktemp -d "${TMPDIR:-/tmp}/p3s-audio-sink-audit.XXXXXX")
	trap 'rm -rf -- "${tmp_base}"' EXIT

	# Case 1: auto_null / Dummy Output claimed as a hardware sink in docs
	case1="${tmp_base}/case1"
	make_fixture_repo "$case1"
	sed -i 's/`auto_null` dummy sink only/auto_null Dummy Output is a hardware sink/' "${case1}/Documentation/p3s/STATUS.md"
	if "$SCRIPT_PATH" --repo "$case1" --no-self-test >/dev/null 2>&1; then
		bad "negative control 1 failed: auto_null/Dummy Output claimed as hardware sink was accepted"
	else
		ok "negative control 1 rejected auto_null/Dummy Output claimed as hardware sink"
	fi

	# Case 2: fabricated hw_ptr_delta / hardware playback claim in status-details.md
	case2="${tmp_base}/case2"
	make_fixture_repo "$case2"
	sed -i 's/\*\*no hardware playback or capture tested\*\*/USB DAC playback verified hw_ptr_delta=24000/' "${case2}/Documentation/p3s/status-details.md"
	if "$SCRIPT_PATH" --repo "$case2" --no-self-test >/dev/null 2>&1; then
		bad "negative control 2 failed: fabricated hw_ptr_delta/playback claim was accepted"
	else
		ok "negative control 2 rejected fabricated hw_ptr_delta/playback claim"
	fi

	# Case 3: Bluetooth and USB audio Open cell cleared prematurely in STATUS.md
	case3="${tmp_base}/case3"
	make_fixture_repo "$case3"
	sed -i -E 's/^(\| 🟡 \| Bluetooth and USB audio \|[^|]*\|).*$/\1 |/' "${case3}/Documentation/p3s/STATUS.md"
	if "$SCRIPT_PATH" --repo "$case3" --no-self-test >/dev/null 2>&1; then
		bad "negative control 3 failed: cleared Bluetooth and USB audio Open cell was accepted"
	else
		ok "negative control 3 rejected cleared Bluetooth and USB audio Open cell"
	fi

	# Case 4: #219 link dropped from Bluetooth and USB audio Open cell
	case4="${tmp_base}/case4"
	make_fixture_repo "$case4"
	sed -i -E 's/^(\| 🟡 \| Bluetooth and USB audio \|[^|]*\|).*$/\1 No sink or DAC tested |/' "${case4}/Documentation/p3s/STATUS.md"
	if "$SCRIPT_PATH" --repo "$case4" --no-self-test >/dev/null 2>&1; then
		bad "negative control 4 failed: dropped #219 link in Open cell was accepted"
	else
		ok "negative control 4 rejected dropped #219 link in Open cell"
	fi

	# Case 5: CONFIG_SND_USB_AUDIO dropped from p3s_rescue_defconfig
	case5="${tmp_base}/case5"
	make_fixture_repo "$case5"
	sed -i 's/^CONFIG_SND_USB_AUDIO=y$/# CONFIG_SND_USB_AUDIO is not set/' "${case5}/arch/arm64/configs/p3s_rescue_defconfig"
	if "$SCRIPT_PATH" --repo "$case5" --no-self-test >/dev/null 2>&1; then
		bad "negative control 5 failed: unset CONFIG_SND_USB_AUDIO was accepted"
	else
		ok "negative control 5 rejected unset CONFIG_SND_USB_AUDIO"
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
