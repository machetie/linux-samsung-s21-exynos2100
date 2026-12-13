#!/bin/bash
# SPDX-License-Identifier: GPL-2.0
#
# Host-only regression tests for p3s-rescue/scripts/p3s-make-guard (#149).
# Verifies PATH-level interception of unsafe `-C ... M=...` invocations
# (self-referential `source -> .` symlink, `M == O` / build output dir, and
# `KBUILD_EXTMOD == KBUILD_EXTMOD_OUTPUT` conditions) while allowing safe OOT
# builds and normal in-tree / non-M= kernel builds.

set -euo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "$0")" && pwd)
REPO_DIR=$(cd -- "${SCRIPT_DIR}/../.." && pwd)
GUARD="${SCRIPT_DIR}/p3s-make-guard"
SHIM_DIR="${SCRIPT_DIR}/make-guard-bin"
SHIM_MAKE="${SHIM_DIR}/make"
OOT_BUILDER="${SCRIPT_DIR}/p3s-oot-module-build.sh"

TMPDIR_ROOT=$(mktemp -d /tmp/p3s-test-make-guard.XXXXXX)
cleanup() {
	rm -rf "${TMPDIR_ROOT}"
}
trap cleanup EXIT

PASS=0
ok() { PASS=$((PASS + 1)); echo "PASS: $*"; }
fail() { echo "FAIL: $*" >&2; exit 1; }

# 1. Static checks & PATH shim symlink verification.
[ -x "${GUARD}" ] || fail "p3s-make-guard is missing or not executable"
bash -n "${GUARD}"
[ -L "${SHIM_MAKE}" ] || fail "make-guard-bin/make symlink missing"
[ -x "${SHIM_MAKE}" ] || fail "make-guard-bin/make is not executable"
[ "$(realpath -e "${SHIM_MAKE}")" = "$(realpath -e "${GUARD}")" ] \
	|| fail "make-guard-bin/make does not resolve to p3s-make-guard"
[ "$("${GUARD}" --shim-dir)" = "${SHIM_DIR}" ] \
	|| fail "--shim-dir output mismatch"
"${GUARD}" --help >/dev/null || fail "--help failed"
ok "executable, bash -n, shim symlink, and helper flags pass"

# Prepare fake underlying `make` placed AFTER make-guard-bin in PATH, plus fake trees.
FAKE_BIN="${TMPDIR_ROOT}/real-bin"
FAKE_KSRC="${TMPDIR_ROOT}/ksrc"
FAKE_KBUILD="${TMPDIR_ROOT}/kbuild-out"
FAKE_SAFE_M="${TMPDIR_ROOT}/safe-m"
FAKE_MOD_SRC="${TMPDIR_ROOT}/mod-src"
mkdir -p "${FAKE_BIN}" "${FAKE_KSRC}" "${FAKE_KBUILD}" "${FAKE_SAFE_M}" "${FAKE_MOD_SRC}"

printf 'all:\n\t@true\n' > "${FAKE_KSRC}/Makefile"
printf 'export KBUILD_OUTPUT = %s\ninclude %s/Makefile\n' "${FAKE_KBUILD}" "${FAKE_KSRC}" > "${FAKE_KBUILD}/Makefile"
printf 'obj-m += dummy_probe.o\n' > "${FAKE_SAFE_M}/Makefile"
printf 'obj-m += dummy_probe.o\n' > "${FAKE_MOD_SRC}/Makefile"
printf 'int dummy_probe_val(void) { return 0; }\n' > "${FAKE_MOD_SRC}/dummy_probe.c"

MAKE_CALLED="${TMPDIR_ROOT}/make_called"
MAKE_LOG="${TMPDIR_ROOT}/make_args.log"
cat > "${FAKE_BIN}/make" <<EOF
#!/bin/bash
touch "${MAKE_CALLED}"
printf '%s\n' "\$*" > "${MAKE_LOG}"
exit 0
EOF
chmod +x "${FAKE_BIN}/make"

GUARDED_PATH="${SHIM_DIR}:${FAKE_BIN}:${PATH}"

expect_refused() {
	local name="$1"
	local pat="$2"
	shift 2
	local out rc
	rm -f "${MAKE_CALLED}" "${MAKE_LOG}"
	set +e
	out=$(PATH="${GUARDED_PATH}" make "$@" 2>&1)
	rc=$?
	set -e
	if [ "${rc}" -eq 0 ]; then
		fail "${name}: expected non-zero exit when guard fires, got rc=0 (${out})"
	fi
	if [ -e "${MAKE_CALLED}" ]; then
		fail "${name}: guard allowed underlying make to run"
	fi
	if ! grep -qiE "${pat}" <<< "${out}"; then
		fail "${name}: unexpected error message: ${out}"
	fi
	if ! grep -q 'p3s-oot-module-build\.sh' <<< "${out}"; then
		fail "${name}: error message missing pointer to p3s-oot-module-build.sh: ${out}"
	fi
	ok "${name}"
}

expect_allowed() {
	local name="$1"
	local expected_args="$2"
	shift 2
	local out rc
	rm -f "${MAKE_CALLED}" "${MAKE_LOG}"
	set +e
	out=$(PATH="${GUARDED_PATH}" make "$@" 2>&1)
	rc=$?
	set -e
	if [ "${rc}" -ne 0 ]; then
		fail "${name}: expected rc=0, got rc=${rc} (${out})"
	fi
	if [ ! -e "${MAKE_CALLED}" ]; then
		fail "${name}: underlying make was not invoked"
	fi
	if [ -n "${expected_args}" ] && ! grep -qF -- "${expected_args}" "${MAKE_LOG}"; then
		fail "${name}: expected args '${expected_args}' not found in '$(cat "${MAKE_LOG}")'"
	fi
	ok "${name}"
}

# 2. Exact #149 reproduction: `source -> .` self-symlink + KBUILD_EXTMOD_OUTPUT wrapper + `-C <kbuild>`.
REPRO_M="${TMPDIR_ROOT}/p3s-s2mps23-probe-mod"
mkdir -p "${REPRO_M}"
ln -s . "${REPRO_M}/source"
cat > "${REPRO_M}/Makefile" <<EOF
export KBUILD_OUTPUT = ${FAKE_KBUILD}
export KBUILD_EXTMOD = ${REPRO_M}
export KBUILD_EXTMOD_OUTPUT = ${REPRO_M}
obj-m += p3s_rtc_hw_probe.o
EOF
expect_refused "issue #149 repro (source -> . and KBUILD_EXTMOD_OUTPUT in M) refused" \
	"self-referential symlink" \
	-C "${FAKE_KBUILD}" "M=${REPRO_M}" ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- LOCALVERSION= modules

# Self-symlink alone in M with clean -C <ksrc> O=<kbuild> must also be refused.
SELFLINK_M="${TMPDIR_ROOT}/selflink-only-m"
mkdir -p "${SELFLINK_M}"
ln -s . "${SELFLINK_M}/source"
printf 'obj-m += x.o\n' > "${SELFLINK_M}/Makefile"
expect_refused "self-symlink source -> . alone in M refused" \
	"self-referential symlink" \
	-C "${FAKE_KSRC}" "O=${FAKE_KBUILD}" "M=${SELFLINK_M}" modules

# 3. M == output dir cases (O=, KBUILD_OUTPUT=, symlink alias, nested, and M == -C).
expect_refused "M == O refused" \
	"equals or overlaps build output dir O" \
	-C "${FAKE_KSRC}" "O=${FAKE_KBUILD}" "M=${FAKE_KBUILD}" modules

set +e
rm -f "${MAKE_CALLED}"
OUT_KBO=$(PATH="${GUARDED_PATH}" KBUILD_OUTPUT="${FAKE_KBUILD}" make -C "${FAKE_KSRC}" "M=${FAKE_KBUILD}" modules 2>&1)
RC_KBO=$?
set -e
[ "${RC_KBO}" -ne 0 ] && [ ! -e "${MAKE_CALLED}" ] && grep -qiE "equals or overlaps build output dir O" <<< "${OUT_KBO}" \
	|| fail "KBUILD_OUTPUT == M was not refused (rc=${RC_KBO}, out=${OUT_KBO})"
ok "KBUILD_OUTPUT == M refused"

ln -s "${FAKE_KBUILD}" "${TMPDIR_ROOT}/kbuild-alias"
expect_refused "M == O via symlink alias refused" \
	"equals or overlaps build output dir O" \
	-C "${FAKE_KSRC}" "O=${FAKE_KBUILD}" "M=${TMPDIR_ROOT}/kbuild-alias" modules

expect_refused "M nested inside O refused" \
	"equals or overlaps build output dir O" \
	-C "${FAKE_KSRC}" "O=${FAKE_KBUILD}" "M=${FAKE_KBUILD}/submod" modules

expect_refused "M == -C refused" \
	"equals -C directory" \
	"-C${FAKE_KBUILD}" "M=${FAKE_KBUILD}" modules

# 4. KBUILD_EXTMOD == KBUILD_EXTMOD_OUTPUT cases (MO == M, wrapper Makefile, -C kbuild without MO).
expect_refused "MO == M (KBUILD_EXTMOD == KBUILD_EXTMOD_OUTPUT) refused" \
	"KBUILD_EXTMOD == KBUILD_EXTMOD_OUTPUT" \
	-C "${FAKE_KSRC}" "O=${FAKE_KBUILD}" "M=${FAKE_SAFE_M}" "MO=${FAKE_SAFE_M}" modules

GEN_M="${TMPDIR_ROOT}/gen-wrapper-m"
mkdir -p "${GEN_M}"
printf 'export KBUILD_EXTMOD_OUTPUT = %s\n' "${GEN_M}" > "${GEN_M}/Makefile"
expect_refused "M/Makefile containing KBUILD_EXTMOD_OUTPUT wrapper refused" \
	"KBUILD_EXTMOD_OUTPUT" \
	"--directory=${FAKE_KSRC}" "O=${FAKE_KBUILD}" "M=${GEN_M}" modules

expect_refused "-C kbuild output dir without separate MO= refused" \
	"KBUILD_EXTMOD == KBUILD_EXTMOD_OUTPUT" \
	-C "${FAKE_KBUILD}" "M=${FAKE_SAFE_M}" modules

# 5. Safe OOT builds remain allowed (both direct safe make and p3s-oot-module-build.sh).
expect_allowed "safe OOT make (-C ksrc O=kbuild M=safe-m) allowed" \
	"-C ${FAKE_KSRC} O=${FAKE_KBUILD} M=${FAKE_SAFE_M} modules" \
	-C "${FAKE_KSRC}" "O=${FAKE_KBUILD}" "M=${FAKE_SAFE_M}" modules

expect_allowed "safe OOT make with separate MO= (-C kbuild M=safe-m MO=mo) allowed" \
	"MO=${TMPDIR_ROOT}/safe-mo" \
	-C "${FAKE_KBUILD}" "M=${FAKE_SAFE_M}" "MO=${TMPDIR_ROOT}/safe-mo" modules

rm -f "${MAKE_CALLED}" "${MAKE_LOG}"
OOT_STAGE="${TMPDIR_ROOT}/oot-stage"
PATH="${GUARDED_PATH}" "${OOT_BUILDER}" --ksrc "${FAKE_KSRC}" -O "${FAKE_KBUILD}" -M "${OOT_STAGE}" \
	"${FAKE_MOD_SRC}" modules >/dev/null
[ -e "${MAKE_CALLED}" ] || fail "p3s-oot-module-build.sh did not invoke guarded make"
grep -q "M=${OOT_STAGE}" "${MAKE_LOG}" || fail "p3s-oot-module-build.sh make args missing M=${OOT_STAGE}"
ok "p3s-oot-module-build.sh works cleanly with p3s-make-guard first in PATH"

# 6. Normal in-tree kernel builds and non-M= make invocations remain allowed.
expect_allowed "normal kernel Image build (-C ksrc O=kbuild Image) allowed" \
	"-C ${FAKE_KSRC} O=${FAKE_KBUILD} ARCH=arm64 Image" \
	-C "${FAKE_KSRC}" "O=${FAKE_KBUILD}" ARCH=arm64 Image

expect_allowed "normal defconfig (-C ksrc defconfig) allowed" \
	"-C ${FAKE_KSRC} defconfig" \
	-C "${FAKE_KSRC}" defconfig

expect_allowed "plain make without -C or M= allowed" \
	"-j4 all" \
	-j4 all

set +e
rm -f "${MAKE_CALLED}" "${MAKE_LOG}"
SUB_OUT=$(PATH="${GUARDED_PATH}" KBUILD_EXTMOD="${REPRO_M}" make -C "${FAKE_KBUILD}" -f "${FAKE_KSRC}/Makefile" modules 2>&1)
SUB_RC=$?
set -e
[ "${SUB_RC}" -eq 0 ] && [ -e "${MAKE_CALLED}" ] \
	|| fail "Kbuild internal sub-make without M= arg was wrongly blocked (rc=${SUB_RC}, out=${SUB_OUT})"
ok "Kbuild internal sub-make (-C without M= arg) allowed"

# 7. Real /usr/bin/make check against #149 repro (guard stops it before spawning real make).
if [ -x /usr/bin/make ]; then
	REAL_ONLY_PATH="${SHIM_DIR}:/usr/bin:/bin"
	set +e
	REAL_OUT=$(PATH="${REAL_ONLY_PATH}" make -C "${FAKE_KBUILD}" "M=${REPRO_M}" modules 2>&1)
	REAL_RC=$?
	set -e
	[ "${REAL_RC}" -eq 1 ] || fail "real make PATH check expected rc=1, got rc=${REAL_RC} (${REAL_OUT})"
	grep -q 'p3s-make-guard refused' <<< "${REAL_OUT}" || fail "real make PATH check missing guard message"

	REAL_OK=$(PATH="${REAL_ONLY_PATH}" make -C "${FAKE_KSRC}" --no-print-directory all 2>&1)
	[ $? -eq 0 ] || fail "real make normal build failed through guard: ${REAL_OK}"
	ok "real /usr/bin/make behind PATH shim refuses #149 repro and passes normal make"
fi

echo "ALL_TESTS_PASSED (${PASS})"
