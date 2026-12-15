#!/bin/sh
# SPDX-License-Identifier: GPL-2.0
#
# Host-side regression guard for #213 (p3s BCM4389 Wi-Fi firmware shipping limit).
# Verifies that:
#   1. Only .gitignore and README.md are tracked in git under p3s-rescue/firmware/.
#   2. No brcmfmac4389*, *.hcd, or nvram* firmware blob is tracked anywhere
#      in the git repository.
#   3. p3s-rescue/firmware/.gitignore ignores * with only !.gitignore and
#      !README.md exceptions.
#   4. build.sh and build-rootfs.sh keep P3S_REQUIRE_WLAN_FW defaulting to 0
#      so CI/unprivileged builds without local proprietary blobs succeed.
#   5. Documentation/p3s/STATUS.md keeps Wi-Fi at ✅ with Firmware not shipped
#      open (#213), and Documentation/p3s/status-details.md records #213 +
#      the verified staged-file sizes and sha256 digests.
#   6. Negative controls on temporary git-backed copies reject tracked blobs
#      under p3s-rescue/firmware/ or elsewhere in-tree, weakened .gitignore,
#      P3S_REQUIRE_WLAN_FW:-1 default, and premature STATUS.md clearing.
#
# Usage:
#   p3s-rescue/scripts/test-wlan-fw-audit.sh [--repo DIR] [--no-self-test]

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
			echo "test-wlan-fw-audit.sh: unknown argument: $1" >&2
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
	fw_ignore="${REPO_DIR}/p3s-rescue/firmware/.gitignore"
	fw_readme="${REPO_DIR}/p3s-rescue/firmware/README.md"
	build_sh="${REPO_DIR}/p3s-rescue/scripts/build.sh"
	build_rootfs_sh="${REPO_DIR}/p3s-rescue/scripts/build-rootfs.sh"
	status_md="${REPO_DIR}/Documentation/p3s/STATUS.md"
	details_md="${REPO_DIR}/Documentation/p3s/status-details.md"

	for f in "$fw_ignore" "$fw_readme" "$build_sh" "$build_rootfs_sh" "$status_md" "$details_md"; do
		if [ ! -f "$f" ]; then
			bad "missing required file: $f"
			return
		fi
	done

	if ! git -C "$REPO_DIR" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
		bad "not a git work tree: $REPO_DIR"
		return
	fi

	tracked_fw=$(git -C "$REPO_DIR" ls-files p3s-rescue/firmware/ | LC_ALL=C sort)
	expected_fw=$(printf 'p3s-rescue/firmware/.gitignore\np3s-rescue/firmware/README.md')
	if [ "$tracked_fw" = "$expected_fw" ]; then
		ok "git tracks only .gitignore and README.md under p3s-rescue/firmware/"
	else
		bad "unexpected git-tracked file(s) under p3s-rescue/firmware/: ${tracked_fw}"
	fi

	tracked_blobs=$(git -C "$REPO_DIR" ls-files | grep -E '(^|/)(brcmfmac4389[^/]*|[^/]*\.hcd|nvram[^/]*)$' | grep -vE '\.(c|h|dtsi?|yaml)$' || true)
	if [ -z "$tracked_blobs" ]; then
		ok "zero brcmfmac4389*/hcd/nvram* firmware blobs tracked anywhere in git"
	else
		bad "git tracks proprietary firmware/nvram blob(s): ${tracked_blobs}"
	fi

	other_exc=$(grep -E '^!' "$fw_ignore" | grep -vxF '!.gitignore' | grep -vxF '!README.md' || true)
	if grep -qx '\*' "$fw_ignore" && \
		grep -qx '!\.gitignore' "$fw_ignore" && \
		grep -qx '!README\.md' "$fw_ignore" && \
		[ -z "$other_exc" ]; then
		ok "p3s-rescue/firmware/.gitignore ignores * with only .gitignore and README.md allowed"
	else
		bad "p3s-rescue/firmware/.gitignore weakened or missing strict ignore rules (#213)"
	fi

	if grep -q 'P3S_REQUIRE_WLAN_FW:-0' "$build_sh" && \
		grep -q 'P3S_REQUIRE_WLAN_FW:-0' "$build_rootfs_sh" && \
		! grep -qE 'P3S_REQUIRE_WLAN_FW(:=|\:-)1|^P3S_REQUIRE_WLAN_FW=1' "$build_sh" "$build_rootfs_sh"; then
		ok "build.sh and build-rootfs.sh keep P3S_REQUIRE_WLAN_FW defaulting to 0"
	else
		bad "build.sh or build-rootfs.sh defaults P3S_REQUIRE_WLAN_FW=1 (breaks CI builds, #213)"
	fi

	if grep -qE '^\|[[:space:]]*✅[[:space:]]*\|[[:space:]]*Wi-Fi[[:space:]]*\|.*BCM4389.*\|.*Firmware not shipped.*#213' "$status_md"; then
		ok "STATUS.md keeps Wi-Fi at ✅ with Firmware not shipped open (#213)"
	else
		bad "STATUS.md Wi-Fi row missing ✅, BCM4389, Firmware not shipped, or #213 link"
	fi

	wifi_detail=$(grep -E '^\|[[:space:]]*Wi-Fi \(BCM4389, PCIe\)[[:space:]]*\|' "$details_md" || true)
	if [ -n "$wifi_detail" ] && \
		printf '%s\n' "$wifi_detail" | grep -q '🟢' && \
		printf '%s\n' "$wifi_detail" | grep -q '#213' && \
		printf '%s\n' "$wifi_detail" | grep -q '1528114' && \
		printf '%s\n' "$wifi_detail" | grep -q '234e3abe763343689ca8026003b87c80565cca7d08be56850d723b34a60f7e71' && \
		printf '%s\n' "$wifi_detail" | grep -q '57440' && \
		printf '%s\n' "$wifi_detail" | grep -q 'd52bc311084ebfbfaf45ee2d483bf9de43438f6ef89e2cb43afa7d9d2300ce4c' && \
		printf '%s\n' "$wifi_detail" | grep -q '18005' && \
		printf '%s\n' "$wifi_detail" | grep -q 'bb111969049ad8a4243cbac88d36748a645d6fea2ce813dd607cfbae1ffde071' && \
		printf '%s\n' "$wifi_detail" | grep -q 'P3S_WLAN_FW_DIR'; then
		ok "status-details.md documents #213 firmware shipping limit and staged sha256 inventory"
	else
		bad "status-details.md Wi-Fi row incomplete for #213"
	fi
}

make_fixture_repo() {
	dst="$1"
	mkdir -p \
		"${dst}/p3s-rescue/firmware" \
		"${dst}/p3s-rescue/scripts" \
		"${dst}/Documentation/p3s"
	cp "${REPO_DIR}/p3s-rescue/firmware/.gitignore" "${dst}/p3s-rescue/firmware/"
	cp "${REPO_DIR}/p3s-rescue/firmware/README.md" "${dst}/p3s-rescue/firmware/"
	cp "${REPO_DIR}/p3s-rescue/scripts/build.sh" "${dst}/p3s-rescue/scripts/"
	cp "${REPO_DIR}/p3s-rescue/scripts/build-rootfs.sh" "${dst}/p3s-rescue/scripts/"
	cp "${REPO_DIR}/Documentation/p3s/STATUS.md" "${dst}/Documentation/p3s/"
	cp "${REPO_DIR}/Documentation/p3s/status-details.md" "${dst}/Documentation/p3s/"
	git -C "$dst" init -q
	git -C "$dst" add -A
}

run_negative_controls() {
	tmp_base=$(mktemp -d "${TMPDIR:-/tmp}/p3s-wlan-fw-audit.XXXXXX")
	trap 'rm -rf -- "${tmp_base}"' EXIT

	# Case 1: tracked file under p3s-rescue/firmware/ besides .gitignore/README.md
	case1="${tmp_base}/case1"
	make_fixture_repo "$case1"
	mkdir -p "${case1}/p3s-rescue/firmware/p3s"
	printf 'dummy\n' > "${case1}/p3s-rescue/firmware/p3s/brcmfmac4389-pcie.bin"
	git -C "$case1" add -f p3s-rescue/firmware/p3s/brcmfmac4389-pcie.bin
	if "$SCRIPT_PATH" --repo "$case1" --no-self-test >/dev/null 2>&1; then
		bad "negative control 1 failed: tracked file under p3s-rescue/firmware/ was accepted"
	else
		ok "negative control 1 rejected tracked file under p3s-rescue/firmware/"
	fi

	# Case 2: tracked firmware/nvram blob elsewhere in the git tree
	case2="${tmp_base}/case2"
	make_fixture_repo "$case2"
	mkdir -p "${case2}/drivers/net/wireless"
	printf 'dummy\n' > "${case2}/drivers/net/wireless/BCM.samsung,p3s.hcd"
	git -C "$case2" add drivers/net/wireless/BCM.samsung,p3s.hcd
	if "$SCRIPT_PATH" --repo "$case2" --no-self-test >/dev/null 2>&1; then
		bad "negative control 2 failed: tracked *.hcd blob in tree was accepted"
	else
		ok "negative control 2 rejected tracked *.hcd blob in tree"
	fi

	# Case 3: weakened p3s-rescue/firmware/.gitignore allowing *.bin
	case3="${tmp_base}/case3"
	make_fixture_repo "$case3"
	printf '!*.bin\n' >> "${case3}/p3s-rescue/firmware/.gitignore"
	if "$SCRIPT_PATH" --repo "$case3" --no-self-test >/dev/null 2>&1; then
		bad "negative control 3 failed: weakened .gitignore rule was accepted"
	else
		ok "negative control 3 rejected weakened .gitignore rule"
	fi

	# Case 4: P3S_REQUIRE_WLAN_FW default flipped to 1 in build.sh
	case4="${tmp_base}/case4"
	make_fixture_repo "$case4"
	sed -i 's/P3S_REQUIRE_WLAN_FW:-0/P3S_REQUIRE_WLAN_FW:-1/' "${case4}/p3s-rescue/scripts/build.sh"
	if "$SCRIPT_PATH" --repo "$case4" --no-self-test >/dev/null 2>&1; then
		bad "negative control 4 failed: P3S_REQUIRE_WLAN_FW:-1 default was accepted"
	else
		ok "negative control 4 rejected P3S_REQUIRE_WLAN_FW:-1 default"
	fi

	# Case 5: STATUS.md clears Firmware not shipped Open cell prematurely
	case5="${tmp_base}/case5"
	make_fixture_repo "$case5"
	sed -i -E 's/^(\| ✅ \| Wi-Fi \|[^|]*\|).*$/\1 — |/' "${case5}/Documentation/p3s/STATUS.md"
	if "$SCRIPT_PATH" --repo "$case5" --no-self-test >/dev/null 2>&1; then
		bad "negative control 5 failed: cleared Firmware not shipped Open cell in STATUS.md was accepted"
	else
		ok "negative control 5 rejected premature clearing of Firmware not shipped Open cell"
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
