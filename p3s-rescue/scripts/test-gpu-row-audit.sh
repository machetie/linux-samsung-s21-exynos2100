#!/bin/sh
# SPDX-License-Identifier: GPL-2.0
#
# Host-side regression guard for #234 (p3s GPU row documented remainder).
# Verifies that:
#   1. Documentation/p3s/STATUS.md keeps GPU at 🟡 with the Open cell citing
#      RESCUE_GPU_AUTO=0 in rescue initramfs and #234.
#   2. Documentation/p3s/status-details.md keeps #147 GPU evidence and documents
#      the #234 live default-on audit (p3s-gpu-init.service, renderD128).
#   3. p3s-rescue/initramfs/etc/rescue.conf keeps RESCUE_GPU_AUTO="0" and
#      p3s-rescue/initramfs/init preserves the RESCUE_GPU_AUTO opt-in check.
#   4. drivers/gpu/drm/panfrost/panfrost_drv.c preserves Exynos2100 stage-0
#      inert opt-in before panfrost_device_init().
#   5. p3s-rescue/scripts/build-rootfs.sh preserves default-on
#      p3s-gpu-init.service (--target 4) and multi-user.target.wants link.
#   6. Negative controls on temporary copies reject STATUS.md changes,
#      RESCUE_GPU_AUTO="1", removed stage-0 opt-in, dropped service default-on,
#      and missing #234 evidence in status-details.md.
#
# Usage:
#   p3s-rescue/scripts/test-gpu-row-audit.sh [--repo DIR] [--no-self-test]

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
			echo "test-gpu-row-audit.sh: unknown argument: $1" >&2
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
	rescue_conf="${REPO_DIR}/p3s-rescue/initramfs/etc/rescue.conf"
	init_sh="${REPO_DIR}/p3s-rescue/initramfs/init"
	panfrost_c="${REPO_DIR}/drivers/gpu/drm/panfrost/panfrost_drv.c"
	build_rootfs="${REPO_DIR}/p3s-rescue/scripts/build-rootfs.sh"

	for f in "$status_md" "$details_md" "$rescue_conf" "$init_sh" "$panfrost_c" "$build_rootfs"; do
		if [ ! -f "$f" ]; then
			bad "missing required file: $f"
			return
		fi
	done

	if grep -qE '^\|[[:space:]]*🟡[[:space:]]*\|[[:space:]]*GPU[[:space:]]*\|.*Panfrost.*opt-in service.*\|.*RESCUE_GPU_AUTO=0.*#234' "$status_md"; then
		ok "STATUS.md keeps GPU at 🟡 with RESCUE_GPU_AUTO=0 remainder and #234 link"
	else
		bad "STATUS.md GPU row missing 🟡, opt-in wording, RESCUE_GPU_AUTO=0 remainder, or #234 link"
	fi

	gpu_detail=$(grep -E '^\|[[:space:]]*GPU \(Mali-G78\)[[:space:]]*\|' "$details_md" || true)
	if [ -n "$gpu_detail" ] && \
		printf '%s\n' "$gpu_detail" | grep -q '🟡' && \
		printf '%s\n' "$gpu_detail" | grep -q '#147' && \
		grep -q '#234' "$details_md" && \
		grep -q 'p3s-gpu-init.service' "$details_md" && \
		grep -q 'renderD128' "$details_md" && \
		grep -q 'RESCUE_GPU_AUTO' "$details_md"; then
		ok "status-details.md keeps #147 and documents #234 live GPU default-on audit"
	else
		bad "status-details.md missing #147 or #234 GPU default-on evidence"
	fi

	if grep -qE '^RESCUE_GPU_AUTO="0"$' "$rescue_conf" && \
		grep -qF '[ "${RESCUE_GPU_AUTO:-0}" = "1" ]' "$init_sh"; then
		ok "initramfs keeps RESCUE_GPU_AUTO=\"0\" opt-in gate"
	else
		bad "initramfs changed RESCUE_GPU_AUTO default away from \"0\" (#234)"
	fi

	if grep -q 'if (pfdev->is_exynos2100)' "$panfrost_c" && \
		grep -q 'stage 0: inert, post-SSH opt-in' "$panfrost_c" && \
		grep -q 'exynos2100_gpu_attr_group' "$panfrost_c"; then
		ok "panfrost_drv.c preserves Exynos2100 stage-0 inert opt-in"
	else
		bad "panfrost_drv.c modified Exynos2100 stage-0 opt-in guard (#234)"
	fi

	if grep -q 'ExecStart=/usr/sbin/p3s-gpu-init --target 4' "$build_rootfs" && \
		grep -qE 'ln -sf /etc/systemd/system/p3s-gpu-init\.service "\$\{MNT\}/etc/systemd/system/multi-user\.target\.wants/p3s-gpu-init\.service"' "$build_rootfs"; then
		ok "build-rootfs.sh keeps p3s-gpu-init.service enabled by default (--target 4)"
	else
		bad "build-rootfs.sh changed p3s-gpu-init.service default-on install (#234)"
	fi
}

make_fixture_repo() {
	dst="$1"
	mkdir -p \
		"${dst}/Documentation/p3s" \
		"${dst}/p3s-rescue/initramfs/etc" \
		"${dst}/p3s-rescue/scripts" \
		"${dst}/drivers/gpu/drm/panfrost"
	cp "${REPO_DIR}/Documentation/p3s/STATUS.md" "${dst}/Documentation/p3s/"
	cp "${REPO_DIR}/Documentation/p3s/status-details.md" "${dst}/Documentation/p3s/"
	cp "${REPO_DIR}/p3s-rescue/initramfs/etc/rescue.conf" "${dst}/p3s-rescue/initramfs/etc/"
	cp "${REPO_DIR}/p3s-rescue/initramfs/init" "${dst}/p3s-rescue/initramfs/"
	cp "${REPO_DIR}/drivers/gpu/drm/panfrost/panfrost_drv.c" "${dst}/drivers/gpu/drm/panfrost/"
	cp "${REPO_DIR}/p3s-rescue/scripts/build-rootfs.sh" "${dst}/p3s-rescue/scripts/"
}

run_negative_controls() {
	tmp_base=$(mktemp -d "${TMPDIR:-/tmp}/p3s-gpu-row-audit.XXXXXX")
	trap 'rm -rf -- "${tmp_base}"' EXIT

	# Case 1: STATUS.md GPU row promoted or missing #234 link
	case1="${tmp_base}/case1"
	make_fixture_repo "$case1"
	sed -i 's/^| 🟡 | GPU |/| ✅ | GPU |/' "${case1}/Documentation/p3s/STATUS.md"
	if "$SCRIPT_PATH" --repo "$case1" --no-self-test >/dev/null 2>&1; then
		bad "negative control 1 failed: promoted STATUS.md GPU row was accepted"
	else
		ok "negative control 1 rejected STATUS.md GPU row promotion"
	fi

	# Case 2: RESCUE_GPU_AUTO enabled by default in rescue.conf
	case2="${tmp_base}/case2"
	make_fixture_repo "$case2"
	sed -i 's/^RESCUE_GPU_AUTO="0"$/RESCUE_GPU_AUTO="1"/' "${case2}/p3s-rescue/initramfs/etc/rescue.conf"
	if "$SCRIPT_PATH" --repo "$case2" --no-self-test >/dev/null 2>&1; then
		bad "negative control 2 failed: RESCUE_GPU_AUTO=\"1\" was accepted"
	else
		ok "negative control 2 rejected RESCUE_GPU_AUTO=\"1\" default"
	fi

	# Case 3: kernel stage-0 inert opt-in removed from panfrost_drv.c
	case3="${tmp_base}/case3"
	make_fixture_repo "$case3"
	sed -i 's/stage 0: inert, post-SSH opt-in/stage 4: auto/' "${case3}/drivers/gpu/drm/panfrost/panfrost_drv.c"
	if "$SCRIPT_PATH" --repo "$case3" --no-self-test >/dev/null 2>&1; then
		bad "negative control 3 failed: removed kernel stage-0 opt-in was accepted"
	else
		ok "negative control 3 rejected removed kernel stage-0 opt-in"
	fi

	# Case 4: p3s-gpu-init.service default-on symlink removed from build-rootfs.sh
	case4="${tmp_base}/case4"
	make_fixture_repo "$case4"
	sed -i '/multi-user\.target\.wants\/p3s-gpu-init\.service/d' "${case4}/p3s-rescue/scripts/build-rootfs.sh"
	if "$SCRIPT_PATH" --repo "$case4" --no-self-test >/dev/null 2>&1; then
		bad "negative control 4 failed: removed p3s-gpu-init.service default-on symlink was accepted"
	else
		ok "negative control 4 rejected removed p3s-gpu-init.service default-on symlink"
	fi

	# Case 5: #234 evidence dropped from status-details.md
	case5="${tmp_base}/case5"
	make_fixture_repo "$case5"
	sed -i 's/#234/#000/g' "${case5}/Documentation/p3s/status-details.md"
	if "$SCRIPT_PATH" --repo "$case5" --no-self-test >/dev/null 2>&1; then
		bad "negative control 5 failed: missing #234 evidence in status-details.md was accepted"
	else
		ok "negative control 5 rejected missing #234 evidence in status-details.md"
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
