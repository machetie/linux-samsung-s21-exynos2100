#!/bin/bash
# SPDX-License-Identifier: GPL-2.0
#
# Companion self-test for p3s-rescue/scripts/test-packaged-bootimg.sh (#60).
# Runs against the already-packaged v84b-audio-scaffold-fw and
# v83-panel-mm-fwdevlink directories (read-only) plus corrupted /tmp fixtures,
# asserting exit status and that every invocation emits strictly one
# PKG_RESULT=PASS or PKG_RESULT=FAIL stage=... line.
#
# Usage:
#   p3s-rescue/scripts/test-packaged-bootimg-self.sh [--allow-missing-fixtures]

set -euo pipefail

ALLOW_MISSING=0
while [ "$#" -gt 0 ]; do
	case "$1" in
	--allow-missing-fixtures) ALLOW_MISSING=1; shift ;;
	-h|--help) sed -n '2,12p' "$0"; exit 0 ;;
	*) echo "unknown argument: $1" >&2; exit 2 ;;
	esac
done

SCRIPT_DIR=$(cd -- "$(dirname -- "$0")" && pwd)
# shellcheck source=p3s-data-root.sh
. "${SCRIPT_DIR}/p3s-data-root.sh"
VERIFY_PKG="${SCRIPT_DIR}/test-packaged-bootimg.sh"
V84B_DIR="${P3S_V84B_PKG_DIR:-$(p3s_mb011_path "images/v84b-audio-scaffold-fw")}"
V83_DIR="${P3S_V83_PKG_DIR:-$(p3s_mb011_path "images/v83-panel-mm-fwdevlink")}"

TMPDIR_ROOT=$(mktemp -d /tmp/p3s-test-pkg-self.XXXXXX)
trap 'rm -rf "${TMPDIR_ROOT}"' EXIT

PASS=0
ok()   { PASS=$((PASS + 1)); echo "PASS: $*"; }
fail() { echo "FAIL: $*" >&2; exit 1; }

[ -x "${VERIFY_PKG}" ] || fail "missing executable ${VERIFY_PKG}"
bash -n "${VERIFY_PKG}"
for d in "${V84B_DIR}" "${V83_DIR}"; do
	if [ ! -s "${d}/boot.img" ]; then
		if [ "${ALLOW_MISSING}" -eq 1 ]; then
			echo "SKIP: missing packaged boot.img fixture (${d}/boot.img)"
			exit 0
		fi
		fail "missing packaged boot.img fixture (${d}/boot.img); refusing zero-assertion pass (pass --allow-missing-fixtures only for manual Class-(c) runs)"
	fi
done

assert_single_verdict() {
	local outfile="$1"
	local expected_prefix="$2"
	local count
	count=$(grep -c '^PKG_RESULT=' "${outfile}" || true)
	[ "${count}" -eq 1 ] || fail "expected exactly 1 PKG_RESULT= line in ${outfile}, got ${count}: $(cat "${outfile}")"
	grep -qE "^${expected_prefix}" "${outfile}" || fail "verdict mismatch in ${outfile}; expected ^${expected_prefix}, got: $(grep '^PKG_RESULT=' "${outfile}")"
}

run_expect_pass() {
	local name="$1"
	shift
	local out="${TMPDIR_ROOT}/${name}.out"
	local rc=0
	"${VERIFY_PKG}" "$@" >"${out}" 2>&1 || rc=$?
	[ "${rc}" -eq 0 ] || fail "${name}: expected exit 0, got ${rc}: $(tail -n 20 "${out}")"
	assert_single_verdict "${out}" 'PKG_RESULT=PASS '
	echo "  [${name}] $(grep '^PKG_RESULT=' "${out}")"
}

run_expect_fail() {
	local name="$1"
	local expected_stage="$2"
	shift 2
	local out="${TMPDIR_ROOT}/${name}.out"
	local rc=0
	"${VERIFY_PKG}" "$@" >"${out}" 2>&1 || rc=$?
	[ "${rc}" -ne 0 ] || fail "${name}: expected non-zero exit, got 0"
	assert_single_verdict "${out}" "PKG_RESULT=FAIL stage=${expected_stage} "
	echo "  [${name}] $(grep '^PKG_RESULT=' "${out}")"
}

# 1. Existing v84b package against v83 reference (strict audio-scaffold + exact offset + strict ref diff).
run_expect_pass "v84b_vs_v83_strict" \
	--pkg-dir "${V84B_DIR}" \
	--ref-dir "${V83_DIR}" \
	--expected-dtb-offset 0xd2a300 \
	--strict-ref-diff
grep -q 'uaif2=disabled,sound=disabled,subsys=samsung-p3s/samsung-p3s' "${TMPDIR_ROOT}/v84b_vs_v83_strict.out" \
	|| fail "v84b verdict missing disabled audio + subsystem-id details"
grep -q 'rd_diff=0/0 ko_diff=0/0/chg0' "${TMPDIR_ROOT}/v84b_vs_v83_strict.out" \
	|| fail "v84b vs v83 expected 0/0 ramdisk and .ko diff"
ok "v84b against v83 passes all strict unpacked boot.img, DTB, firmware, and diff checks"

# 2. Existing v84b package without explicit offset hint (pure FDT magic + dtb_sha256 search).
run_expect_pass "v84b_auto_dtb_search" \
	--pkg-dir "${V84B_DIR}" \
	--ref-dir "${V83_DIR}"
grep -q 'dtb_offset=0xd2a300' "${TMPDIR_ROOT}/v84b_auto_dtb_search.out" \
	|| fail "v84b auto search did not discover 0xd2a300"
ok "v84b auto FDT magic search locates embedded DTB at 0xd2a300 without offset hint"

# 3. Existing v83 package passes with explicit pre-audio panel-only DTB profile.
run_expect_pass "v83_panel_only" \
	--pkg-dir "${V83_DIR}" \
	--ref-dir "${V84B_DIR}" \
	--dtb-profile panel-only \
	--strict-ref-diff
ok "v83 passes with explicit --dtb-profile panel-only and matches v84b ramdisk/ko sets"

# 4. Existing v83 package fails closed under strict default audio-scaffold profile.
run_expect_fail "v83_default_strict_fails" "dtb_audio_nodes" \
	--pkg-dir "${V83_DIR}"
ok "v83 fails closed at dtb_audio_nodes when --dtb-profile audio-scaffold (default) is enforced"

# 5. Negative fixture A: wrong expected DTB offset on untouched /tmp copy of v84b.
FIX_OFF="${TMPDIR_ROOT}/fix_wrong_offset"
mkdir -p "${FIX_OFF}"
cp "${V84B_DIR}/boot.img" "${V84B_DIR}/SHA256SUMS" "${V84B_DIR}/build-record.txt" "${V84B_DIR}/bootimg-record.txt" "${FIX_OFF}/"
run_expect_fail "wrong_dtb_offset" "dtb_offset" \
	--pkg-dir "${FIX_OFF}" \
	--expected-dtb-offset 0xdead00
ok "wrong --expected-dtb-offset fails at dtb_offset with single verdict"

# 6. Negative fixture B: tampered boot.img fails sha256sums.
FIX_SHA="${TMPDIR_ROOT}/fix_tampered_sha"
cp -a "${FIX_OFF}" "${FIX_SHA}"
python3 - "${FIX_SHA}/boot.img" <<'PYEOF'
import sys
p = sys.argv[1]
with open(p, "r+b") as f:
    f.seek(4096)
    b = f.read(1)
    f.seek(4096)
    f.write(bytes([b[0] ^ 0xFF]))
PYEOF
run_expect_fail "tampered_bootimg_sha256" "sha256sums" \
	--pkg-dir "${FIX_SHA}"
ok "tampered boot.img fails sha256sums with single verdict"

# 7. Negative fixture C: tampered boot.img with recomputed SHA256SUMS fails avb_verify.
FIX_AVB="${TMPDIR_ROOT}/fix_tampered_avb"
cp -a "${FIX_SHA}" "${FIX_AVB}"
(cd "${FIX_AVB}" && sha256sum boot.img > SHA256SUMS)
run_expect_fail "tampered_bootimg_avb" "avb_verify" \
	--pkg-dir "${FIX_AVB}"
ok "tampered boot.img with updated SHA256SUMS fails avb_verify with single verdict"

# 8. Negative fixture D: wrong dtb_sha256 recorded consistently fails locate_embedded_dtb.
FIX_DTB="${TMPDIR_ROOT}/fix_wrong_dtb_sha"
cp -a "${FIX_OFF}" "${FIX_DTB}"
python3 - "${FIX_DTB}/build-record.txt" "${FIX_DTB}/bootimg-record.txt" <<'PYEOF'
import re, sys
def flip_sha(path, pat):
    txt = open(path, "r", encoding="utf-8").read()
    m = re.search(pat, txt, re.MULTILINE)
    assert m, f"pattern not found in {path}"
    sha = m.group(2)
    flipped = sha[:-1] + ("0" if sha[-1] != "0" else "1")
    txt = txt[:m.start(2)] + flipped + txt[m.end(2):]
    open(path, "w", encoding="utf-8").write(txt)
flip_sha(sys.argv[1], r"(^DTB:.*\n\s+size:\s+\d+\s+bytes\n\s+sha256:\s+)([0-9a-f]{64})")
flip_sha(sys.argv[2], r"(^\s*dtb_sha256:\s+)([0-9a-f]{64})")
PYEOF
run_expect_fail "wrong_dtb_sha" "locate_embedded_dtb" \
	--pkg-dir "${FIX_DTB}"
ok "mismatched dtb_sha256 fails locate_embedded_dtb with single verdict"

# 9. Negative fixture E: nonexistent package directory fails preflight cleanly.
run_expect_fail "missing_pkg_dir" "preflight" \
	--pkg-dir "${TMPDIR_ROOT}/does-not-exist"
ok "missing package directory fails preflight with single verdict"

echo "ALL_TESTS_PASSED (${PASS})"
