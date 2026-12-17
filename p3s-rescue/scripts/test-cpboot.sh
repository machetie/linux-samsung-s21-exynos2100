#!/bin/sh
# SPDX-License-Identifier: GPL-2.0
#
# Host-side regression guard for #252 (Exynos 2100 s5123ap cpboot driver, DT,
# boot-inert invariants, and SBD SHMEM_IPC geometry).
#
# Usage:
#   p3s-rescue/scripts/test-cpboot.sh [--repo DIR] [--no-self-test]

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
			sed -n '2,9p' "$0"
			exit 0
			;;
		*)
			echo "test-cpboot.sh: unknown argument: $1" >&2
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
	dtsi="${REPO_DIR}/arch/arm64/boot/dts/exynos/exynos2100.dtsi"
	dts="${REPO_DIR}/arch/arm64/boot/dts/exynos/exynos2100-p3s.dts"
	drv="${REPO_DIR}/drivers/soc/samsung/exynos-cpboot.c"
	kcfg="${REPO_DIR}/drivers/soc/samsung/Kconfig"
	mkf="${REPO_DIR}/drivers/soc/samsung/Makefile"
	defcfg="${REPO_DIR}/arch/arm64/configs/p3s_rescue_defconfig"

	for f in "$dtsi" "$dts" "$drv" "$kcfg" "$mkf" "$defcfg"; do
		if [ ! -f "$f" ]; then
			bad "missing required file: $f"
			return
		fi
	done

	if grep -q 'samsung,exynos2100-cp-mailbox' "$dtsi" && \
	   grep -q 'reg = <0x15940000 0x200>' "$dtsi" && \
	   grep -q 'samsung,exynos2100-cpboot' "$dtsi" && \
	   grep -q 'reg = <0x14020000 0x40>' "$dtsi"; then
		ok "exynos2100.dtsi defines cp_mailbox@15940000 and cpboot@14020000"
	else
		bad "exynos2100.dtsi missing cp_mailbox or cpboot node"
	fi

	if grep -q 'cp_rmem: cp_rmem@880000000' "$dts" && \
	   grep -q '0x08 0x80000000 0xd800000' "$dts" && \
	   grep -q 'cp_rmem1: cp_rmem1@890000000' "$dts" && \
	   grep -q '0x08 0x90000000 0xa000000' "$dts" && \
	   grep -q 'gpa1-5' "$dts" && \
	   grep -q '&cp_mailbox' "$dts" && \
	   grep -q '&cpboot' "$dts"; then
		ok "exynos2100-p3s.dts retains cp_rmem carveouts, tray_detect, and enables cpboot"
	else
		bad "exynos2100-p3s.dts missing cp_rmem, tray_detect, or cpboot wiring"
	fi

	if grep -q '^CONFIG_EXYNOS_CPBOOT=y$' "$defcfg" && \
	   grep -q 'config EXYNOS_CPBOOT' "$kcfg" && \
	   grep -q 'CONFIG_EXYNOS_CPBOOT.*exynos-cpboot\.o' "$mkf"; then
		ok "Kconfig, Makefile, and p3s_rescue_defconfig wire CONFIG_EXYNOS_CPBOOT=y"
	else
		bad "Kconfig/Makefile/defconfig missing EXYNOS_CPBOOT wiring"
	fi

	if grep -q 'IRQF_NO_AUTOEN' "$drv" && \
	   grep -q 'GPIOD_ASIS' "$drv" && \
	   grep -q 'CAP_SYS_ADMIN' "$drv"; then
		ok "exynos-cpboot.c preserves boot-inert IRQF_NO_AUTOEN, GPIOD_ASIS, and CAP_SYS_ADMIN guards"
	else
		bad "exynos-cpboot.c missing boot-inert or CAP_SYS_ADMIN guard"
	fi

	if python3 - "$drv" <<'PYEOF'; then
import re, sys

src = open(sys.argv[1], "r", encoding="utf-8").read()

# Verify SBD descriptor and buffer geometry fit within SHMEM_IPC (8 MiB)
# and never collide with srinfo at 0xf800..0x10000.
m_hdr = re.search(r"#define\s+CPBOOT_SBD_HDR_OFF\s+(0x[0-9a-fA-F]+|\d+)U?", src)
m_sr = re.search(r"#define\s+CPBOOT_SRINFO_OFF\s+(0x[0-9a-fA-F]+|\d+)U?", src)
m_data = re.search(r"#define\s+CPBOOT_SBD_DATA_OFF\s+(0x[0-9a-fA-F]+|\d+)U?", src)
m_ipc = re.search(r"#define\s+CPBOOT_SHMEM_IPC_SIZE\s+(0x[0-9a-fA-F]+|\d+)U?", src)
m_max = re.search(r"#define\s+CPBOOT_SBD_MAX_LINK_IDS\s+(0x[0-9a-fA-F]+|\d+)U?", src)
m_nch = re.search(r"#define\s+CPBOOT_SBD_NUM_CH\s+(0x[0-9a-fA-F]+|\d+)U?", src)
if not all([m_hdr, m_sr, m_data, m_ipc, m_max, m_nch]):
    print("missing SBD constant", file=sys.stderr)
    sys.exit(1)

hdr_off = int(m_hdr.group(1), 0)
srinfo_off = int(m_sr.group(1), 0)
data_off = int(m_data.group(1), 0)
ipc_size = int(m_ipc.group(1), 0)
max_ids = int(m_max.group(1), 0)
num_ch = int(m_nch.group(1), 0)

rows = re.findall(
    r"\{\s*\.ch_id\s*=\s*[^,]+,\s*\.ul_slots\s*=\s*(\d+),\s*\.dl_slots\s*=\s*(\d+),"
    r"\s*\.ul_buf_size\s*=\s*(\d+),\s*\.dl_buf_size\s*=\s*(\d+),",
    src,
)
if len(rows) != num_ch:
    print(f"expected {num_ch} SBD channel rows, found {len(rows)}", file=sys.stderr)
    sys.exit(1)

rpwp_off = hdr_off + 0x0c + max_ids * 2 * 8 + max_ids * 2 * 20
desc_cursor = rpwp_off + num_ch * 8
data_cursor = data_off
for ul_s, dl_s, ul_b, dl_b in rows:
    ul_s, dl_s, ul_b, dl_b = int(ul_s), int(dl_s), int(ul_b), int(dl_b)
    desc_cursor += (ul_s + dl_s) * 8
    data_cursor += ul_s * ul_b + dl_s * dl_b

if desc_cursor > srinfo_off:
    print(f"desc_cursor {hex(desc_cursor)} > srinfo_off {hex(srinfo_off)}", file=sys.stderr)
    sys.exit(1)
if data_cursor > ipc_size:
    print(f"data_cursor {hex(data_cursor)} > ipc_size {hex(ipc_size)}", file=sys.stderr)
    sys.exit(1)
PYEOF
		ok "SBD descriptor (<=0xf800) and buffer layout (<=0x800000) fit cleanly in SHMEM_IPC"
	else
		bad "SBD descriptor or buffer layout overflows SHMEM_IPC bounds"
	fi
}

make_fixture_repo() {
	dst="$1"
	mkdir -p \
		"${dst}/arch/arm64/boot/dts/exynos" \
		"${dst}/arch/arm64/configs" \
		"${dst}/drivers/soc/samsung"
	cp "${REPO_DIR}/arch/arm64/boot/dts/exynos/exynos2100.dtsi" "${dst}/arch/arm64/boot/dts/exynos/"
	cp "${REPO_DIR}/arch/arm64/boot/dts/exynos/exynos2100-p3s.dts" "${dst}/arch/arm64/boot/dts/exynos/"
	cp "${REPO_DIR}/arch/arm64/configs/p3s_rescue_defconfig" "${dst}/arch/arm64/configs/"
	cp "${REPO_DIR}/drivers/soc/samsung/exynos-cpboot.c" "${dst}/drivers/soc/samsung/"
	cp "${REPO_DIR}/drivers/soc/samsung/Kconfig" "${dst}/drivers/soc/samsung/"
	cp "${REPO_DIR}/drivers/soc/samsung/Makefile" "${dst}/drivers/soc/samsung/"
}

run_negative_controls() {
	tmp_base=$(mktemp -d "${TMPDIR:-/tmp}/p3s-cpboot-test.XXXXXX")
	trap 'rm -rf -- "${tmp_base}"' EXIT

	# Case 1: missing cp_rmem1 carveout in DTS
	case1="${tmp_base}/case1"
	make_fixture_repo "$case1"
	sed -i 's/cp_rmem1: cp_rmem1@890000000/removed@890000000/' "${case1}/arch/arm64/boot/dts/exynos/exynos2100-p3s.dts"
	if "$SCRIPT_PATH" --repo "$case1" --no-self-test >/dev/null 2>&1; then
		bad "negative control 1 failed: missing cp_rmem1 was accepted"
	else
		ok "negative control 1 rejected missing cp_rmem1"
	fi

	# Case 2: IRQF_NO_AUTOEN removed from exynos-cpboot.c
	case2="${tmp_base}/case2"
	make_fixture_repo "$case2"
	sed -i 's/IRQF_NO_AUTOEN/0/g' "${case2}/drivers/soc/samsung/exynos-cpboot.c"
	if "$SCRIPT_PATH" --repo "$case2" --no-self-test >/dev/null 2>&1; then
		bad "negative control 2 failed: missing IRQF_NO_AUTOEN was accepted"
	else
		ok "negative control 2 rejected missing IRQF_NO_AUTOEN"
	fi

	# Case 3: CONFIG_EXYNOS_CPBOOT disabled in defconfig
	case3="${tmp_base}/case3"
	make_fixture_repo "$case3"
	sed -i 's/^CONFIG_EXYNOS_CPBOOT=y$/# CONFIG_EXYNOS_CPBOOT is not set/' "${case3}/arch/arm64/configs/p3s_rescue_defconfig"
	if "$SCRIPT_PATH" --repo "$case3" --no-self-test >/dev/null 2>&1; then
		bad "negative control 3 failed: unset CONFIG_EXYNOS_CPBOOT was accepted"
	else
		ok "negative control 3 rejected unset CONFIG_EXYNOS_CPBOOT"
	fi

	# Case 4: SBD ring buffer overflow past 8 MiB SHMEM_IPC
	case4="${tmp_base}/case4"
	make_fixture_repo "$case4"
	sed -i 's/\.dl_slots = 1024/.dl_slots = 8192/' "${case4}/drivers/soc/samsung/exynos-cpboot.c"
	if "$SCRIPT_PATH" --repo "$case4" --no-self-test >/dev/null 2>&1; then
		bad "negative control 4 failed: SBD SHMEM overflow was accepted"
	else
		ok "negative control 4 rejected SBD SHMEM overflow"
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
