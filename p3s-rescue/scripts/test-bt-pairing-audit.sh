#!/bin/sh
# SPDX-License-Identifier: GPL-2.0
#
# Host-side regression guard for #215 (p3s Bluetooth pairing & A2DP limit).
# Verifies that:
#   1. No tracked file under Documentation/p3s/, p3s-rescue/, or #215 matrix row
#      exposes a real BD_ADDR, and no tracked file under Documentation/p3s/,
#      docs/, or p3s-rescue/ exposes BlueZ link-key / LTK / signature material.
#   2. p3s-rescue/scripts/build-rootfs.sh does NOT enable
#      p3s-bt-a2dp-autoconnect.service by default.
#   3. Documentation/p3s/STATUS.md keeps Bluetooth at ✅ with a non-empty
#      Open cell citing #215 (without premature "paired"/"A2DP playback" claim)
#      and keeps Bluetooth and USB audio at 🟡.
#   4. Documentation/p3s/status-details.md documents #215 measured state vs
#      unmeasured remainder cleanly and keeps BT A2DP and USB audio at 🟡.
#   5. Negative controls on temporary git-backed copies reject leaked BD_ADDR
#      or link-key material, cleared Bluetooth Open cell, default-enabled
#      p3s-bt-a2dp-autoconnect.service in build-rootfs.sh, and fabricated
#      "pairing verified" / "A2DP playback verified" doc claims.
#
# Usage:
#   p3s-rescue/scripts/test-bt-pairing-audit.sh [--repo DIR] [--no-self-test]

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
			sed -n '2,26p' "$0"
			exit 0
			;;
		*)
			echo "test-bt-pairing-audit.sh: unknown argument: $1" >&2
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
	build_rootfs_sh="${REPO_DIR}/p3s-rescue/scripts/build-rootfs.sh"
	status_md="${REPO_DIR}/Documentation/p3s/STATUS.md"
	details_md="${REPO_DIR}/Documentation/p3s/status-details.md"
	matrix_md="${REPO_DIR}/docs/p3s-acceptance-matrix.md"

	for f in "$build_rootfs_sh" "$status_md" "$details_md"; do
		if [ ! -f "$f" ]; then
			bad "missing required file: $f"
			return
		fi
	done

	if ! git -C "$REPO_DIR" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
		bad "not a git work tree: $REPO_DIR"
		return
	fi

	bdaddr_hits=$(git -C "$REPO_DIR" grep -nE '([0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}' -- Documentation/p3s/ p3s-rescue/ ':!p3s-rescue/scripts/test-bt-pairing-audit.sh' 2>/dev/null | \
		grep -vE '(02:50:33:50:00:0[1-4]|AA:BB:CC:DD:EE:FF|aa:bb:cc:dd:ee:ff|11:22:33:44:55:66|00:11:22:33:44:55|43:89:00:00:1F:AC|XX:XX:XX:XX:XX:XX)' || true)
	matrix_215_bdaddr=""
	if [ -f "$matrix_md" ]; then
		matrix_215_bdaddr=$(grep -E '^\|[[:space:]]*\*\*#215\*\*' "$matrix_md" | grep -E '([0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}' || true)
	fi
	key_hits=$(git -C "$REPO_DIR" grep -nE '(^[[:space:]]*(Key|Rand|EDiv)=[0-9A-Fa-f]{16,}|[[:space:]]Key=[0-9A-Fa-f]{16,}|^[[:space:]]*\[(LinkKey|PeripheralLongTermKey|SlaveLongTermKey|LocalSignatureKey|RemoteSignatureKey)\][[:space:]]*$)' -- Documentation/p3s/ docs/ p3s-rescue/ ':!p3s-rescue/scripts/test-bt-pairing-audit.sh' 2>/dev/null || true)
	details_key_vals=$(grep -nE '(^[[:space:]]*(Key|Rand|EDiv)=[0-9A-Fa-f]{16,}|[[:space:]]Key=[0-9A-Fa-f]{16,})' "$details_md" || true)
	if [ -z "$bdaddr_hits" ] && [ -z "$matrix_215_bdaddr" ] && [ -z "$key_hits" ] && [ -z "$details_key_vals" ]; then
		ok "zero BD_ADDRs or BlueZ link-key material tracked in guarded paths"
	else
		bad "tracked BD_ADDR or link-key material detected (#215): ${bdaddr_hits}${matrix_215_bdaddr}${key_hits}${details_key_vals}"
	fi

	if grep -qE 'p3s-bt-a2dp-autoconnect\.service' "$build_rootfs_sh" && \
		grep -qE '(systemctl[[:space:]]+enable|systemctl[[:space:]]+--global[[:space:]]+enable|ln[[:space:]]+-sf?).*p3s-bt-a2dp-autoconnect\.service' "$build_rootfs_sh"; then
		bad "build-rootfs.sh enables p3s-bt-a2dp-autoconnect.service by default (#215)"
	else
		ok "build-rootfs.sh keeps p3s-bt-a2dp-autoconnect.service disabled/not enabled by default"
	fi

	bt_status_row=$(grep -E '^\|[[:space:]]*✅[[:space:]]*\|[[:space:]]*Bluetooth[[:space:]]*\|' "$status_md" || true)
	a2dp_status_row=$(grep -E '^\|[[:space:]]*🟡[[:space:]]*\|[[:space:]]*Bluetooth and USB audio[[:space:]]*\|' "$status_md" || true)
	if [ -n "$bt_status_row" ] && \
		printf '%s\n' "$bt_status_row" | grep -qE '\|[^|]*#215[^|]*\|$' && \
		! printf '%s\n' "$bt_status_row" | grep -qiE 'pairing verified|a2dp playback verified|audio sink active' && \
		[ -n "$a2dp_status_row" ]; then
		ok "STATUS.md keeps Bluetooth at ✅ with open remainder (#215) and Bluetooth and USB audio at 🟡"
	else
		bad "STATUS.md Bluetooth or Bluetooth and USB audio row missing/prematurely promoted (#215)"
	fi

	bt_detail=$(grep -E '^\|[[:space:]]*Bluetooth \(BCM4389C1, HCI UART\)[[:space:]]*\|' "$details_md" || true)
	a2dp_detail=$(grep -E '^\|[[:space:]]*BT A2DP and USB audio[[:space:]]*\|' "$details_md" || true)
	if [ -n "$bt_detail" ] && \
		printf '%s\n' "$bt_detail" | grep -q '🟢' && \
		printf '%s\n' "$bt_detail" | grep -q '#215' && \
		printf '%s\n' "$bt_detail" | grep -q 'provenance unproven' && \
		printf '%s\n' "$bt_detail" | grep -q 'Unmeasured remainder' && \
		! printf '%s\n' "$bt_detail" | grep -qiE 'pairing verified|a2dp playback verified' && \
		[ -n "$a2dp_detail" ] && \
		printf '%s\n' "$a2dp_detail" | grep -q '🟡' && \
		printf '%s\n' "$a2dp_detail" | grep -q 'no hardware playback or capture tested'; then
		ok "status-details.md splits #215 measured BT state vs unmeasured remainder and keeps A2DP 🟡"
	else
		bad "status-details.md Bluetooth or BT A2DP rows incomplete/prematurely promoted (#215)"
	fi
}

make_fixture_repo() {
	dst="$1"
	mkdir -p \
		"${dst}/p3s-rescue/scripts" \
		"${dst}/Documentation/p3s" \
		"${dst}/docs"
	cp "${REPO_DIR}/p3s-rescue/scripts/build-rootfs.sh" "${dst}/p3s-rescue/scripts/"
	cp "${REPO_DIR}/Documentation/p3s/STATUS.md" "${dst}/Documentation/p3s/"
	cp "${REPO_DIR}/Documentation/p3s/status-details.md" "${dst}/Documentation/p3s/"
	if [ -f "${REPO_DIR}/docs/p3s-acceptance-matrix.md" ]; then
		cp "${REPO_DIR}/docs/p3s-acceptance-matrix.md" "${dst}/docs/"
	fi
	git -C "$dst" init -q
	git -C "$dst" add -A
}

run_negative_controls() {
	tmp_base=$(mktemp -d "${TMPDIR:-/tmp}/p3s-bt-pairing-audit.XXXXXX")
	trap 'rm -rf -- "${tmp_base}"' EXIT

	# Case 1: tracked BD_ADDR or LinkKey leaked in Documentation/p3s/
	case1="${tmp_base}/case1"
	make_fixture_repo "$case1"
	printf '\nPeer DE:AD:BE:EF:12:34 Key=00112233445566778899AABBCCDDEEFF\n' >> "${case1}/Documentation/p3s/STATUS.md"
	if "$SCRIPT_PATH" --repo "$case1" --no-self-test >/dev/null 2>&1; then
		bad "negative control 1 failed: leaked BD_ADDR/key material was accepted"
	else
		ok "negative control 1 rejected leaked BD_ADDR/key material"
	fi

	# Case 2: Bluetooth Open cell cleared prematurely in STATUS.md
	case2="${tmp_base}/case2"
	make_fixture_repo "$case2"
	sed -i -E 's/^(\| ✅ \| Bluetooth \|[^|]*\|).*$/\1 |/' "${case2}/Documentation/p3s/STATUS.md"
	if "$SCRIPT_PATH" --repo "$case2" --no-self-test >/dev/null 2>&1; then
		bad "negative control 2 failed: cleared Bluetooth Open cell was accepted"
	else
		ok "negative control 2 rejected cleared Bluetooth Open cell"
	fi

	# Case 3: p3s-bt-a2dp-autoconnect.service enabled by default in build-rootfs.sh
	case3="${tmp_base}/case3"
	make_fixture_repo "$case3"
	printf '\nsystemctl enable p3s-bt-a2dp-autoconnect.service\n' >> "${case3}/p3s-rescue/scripts/build-rootfs.sh"
	if "$SCRIPT_PATH" --repo "$case3" --no-self-test >/dev/null 2>&1; then
		bad "negative control 3 failed: default-enabled p3s-bt-a2dp-autoconnect.service was accepted"
	else
		ok "negative control 3 rejected default-enabled p3s-bt-a2dp-autoconnect.service"
	fi

	# Case 4: fabricated "pairing verified" / "A2DP playback verified" claim in docs
	case4="${tmp_base}/case4"
	make_fixture_repo "$case4"
	sed -i 's/scan finds 46 devices/scan finds 46 devices; pairing verified and A2DP playback verified/' "${case4}/Documentation/p3s/status-details.md"
	if "$SCRIPT_PATH" --repo "$case4" --no-self-test >/dev/null 2>&1; then
		bad "negative control 4 failed: fabricated pairing/A2DP playback claim was accepted"
	else
		ok "negative control 4 rejected fabricated pairing/A2DP playback claim"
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
