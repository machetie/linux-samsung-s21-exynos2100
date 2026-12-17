#!/bin/sh
# SPDX-License-Identifier: GPL-2.0
#
# Negative-control audit for p3s-rescue/scripts/test-docs-consistency.sh:
# verifies that GitHub Actions PR merge previews (HEAD = merge(origin/main, PR))
# exclude PR-only drivers/ and arch/ changes from 'older than main' pin checks,
# while still failing when drivers/, arch/, or non-test scripts changed on main
# after the pinned SHA.

set -eu

SCRIPT_DIR=$(cd -- "$(dirname -- "$0")" && pwd)
REPO_DIR=$(cd -- "${SCRIPT_DIR}/../.." && pwd)
UNDER_TEST="${SCRIPT_DIR}/test-docs-consistency.sh"

PASS=0
FAIL=0

ok() {
	printf 'PASS: %s\n' "$1"
	PASS=$((PASS + 1))
}

bad() {
	printf 'FAIL: %s\n' "$1" >&2
	FAIL=$((FAIL + 1))
}

TMPDIR_ROOT=$(mktemp -d "${TMPDIR:-/tmp}/test-docs-consistency-audit.XXXXXX")
cleanup() {
	rm -rf "${TMPDIR_ROOT}"
}
trap cleanup EXIT INT TERM

# init_fixture_repo <dir>
# Creates a minimal git repo with a pinned base commit on 'main', returns the
# short 9-char pinned SHA via stdout.
init_fixture_repo() {
	repo="$1"
	mkdir -p "${repo}/Documentation/p3s" "${repo}/docs" "${repo}/drivers/regulator" "${repo}/arch/arm64/boot/dts/exynos" "${repo}/p3s-rescue/scripts"
	git -C "${repo}" init -q -b main
	git -C "${repo}" config user.name "p3s test"
	git -C "${repo}" config user.email "p3s-test@example.invalid"

	printf 'dummy driver\n' > "${repo}/drivers/regulator/dummy.c"
	printf 'dummy dts\n' > "${repo}/arch/arm64/boot/dts/exynos/dummy.dtsi"
	printf '#!/bin/sh\necho build\n' > "${repo}/p3s-rescue/scripts/build.sh"
	printf 'Placeholder\n' > "${repo}/Documentation/p3s/STATUS.md"
	printf 'Placeholder\n' > "${repo}/Documentation/p3s/status-details.md"
	printf 'Placeholder\n' > "${repo}/docs/p3s-acceptance-matrix.md"
	cat > "${repo}/RESULT.txt" <<'EOF'
[AUDIT_151] date=2026-12-17 verify="1 passed, 0 failed" package="deck=0.1.0-1,keel=0.1.0-1,rudder=0.1.0-1" verdict=PASS
EOF
	git -C "${repo}" add .
	git -C "${repo}" commit -q -m "base (#151)"
	pinned=$(git -C "${repo}" rev-parse --short=9 HEAD)

	cat > "${repo}/Documentation/p3s/STATUS.md" <<EOF
# STATUS
docs re-measured on \`main\` at \`${pinned}\` (older than \`main\` HEAD; docs/host-test only since)
Current deployed as of 2026-12-17: \`deck=0.1.0-1\`, \`keel=0.1.0-1\`, \`rudder=0.1.0-1\`
EOF
	cat > "${repo}/Documentation/p3s/status-details.md" <<EOF
# Details
Latest verify: \`1 passed, 0 failed\`
EOF
	cat > "${repo}/docs/p3s-acceptance-matrix.md" <<EOF
# Acceptance Matrix
Base commit: \`${pinned}\` (older than \`main\` HEAD; docs/host-test only since)

| Issue | Item | Verification | Status |
|---|---|---|---|
| **#151** | Audit baseline | \`verify\` 1 passed, 0 failed | PASS |
EOF
	git -C "${repo}" add Documentation/ docs/
	git -C "${repo}" commit -q -m "docs: advance main without drivers/arch changes"
	printf '%s\n' "${pinned}"
}

# setup_pr_merge <repo>
# Sets refs/remotes/origin/main to current 'main', creates a PR branch with
# drivers/ and arch/ changes, and checks out a 2-parent merge commit at HEAD
# (matching GitHub Actions pull_request merge-preview topology).
setup_pr_merge() {
	repo="$1"
	git -C "${repo}" update-ref refs/remotes/origin/main main
	git -C "${repo}" checkout -q -b pr-branch main
	printf '// pr driver edit\n' >> "${repo}/drivers/regulator/dummy.c"
	printf '// pr dts edit\n' >> "${repo}/arch/arm64/boot/dts/exynos/dummy.dtsi"
	git -C "${repo}" add drivers/ arch/
	git -C "${repo}" commit -q -m "pr: modify drivers and arch"
	git -C "${repo}" checkout -q main
	git -C "${repo}" merge -q --no-ff pr-branch -m "Merge pull request #999 from pr-branch"
}

run_check() {
	repo="$1"
	out_file="$2"
	if sh "${UNDER_TEST}" --repo "${repo}" --result "${repo}/RESULT.txt" --main-ref HEAD >"${out_file}" 2>&1; then
		return 0
	fi
	return 1
}

# Case 1: PR merge preview with PR-only drivers/arch changes must PASS
R1="${TMPDIR_ROOT}/case1"
init_fixture_repo "${R1}" >/dev/null
setup_pr_merge "${R1}"
if run_check "${R1}" "${TMPDIR_ROOT}/case1.out"; then
	ok "PR merge preview with PR-only drivers/arch changes passed"
else
	bad "PR merge preview with PR-only drivers/arch changes failed unexpectedly"
	cat "${TMPDIR_ROOT}/case1.out" >&2
fi

# Case 2: 2-parent PR merge preview without origin/main ref must also PASS via HEAD^1
R2="${TMPDIR_ROOT}/case2"
init_fixture_repo "${R2}" >/dev/null
setup_pr_merge "${R2}"
git -C "${R2}" update-ref -d refs/remotes/origin/main
if run_check "${R2}" "${TMPDIR_ROOT}/case2.out"; then
	ok "PR merge preview without origin/main passed via HEAD^1"
else
	bad "PR merge preview without origin/main failed unexpectedly"
	cat "${TMPDIR_ROOT}/case2.out" >&2
fi

# Case 3 (negative control): drivers/ change on main after pinned SHA must FAIL
R3="${TMPDIR_ROOT}/case3"
init_fixture_repo "${R3}" >/dev/null
printf '// main driver edit\n' >> "${R3}/drivers/regulator/dummy.c"
git -C "${R3}" add drivers/
git -C "${R3}" commit -q -m "drivers: main branch change after pin"
setup_pr_merge "${R3}"
if run_check "${R3}" "${TMPDIR_ROOT}/case3.out"; then
	bad "negative control failed: drivers/ change on main after pin unexpectedly passed"
elif grep -q "has 'older than main' note but drivers/ or arch/ changed before" "${TMPDIR_ROOT}/case3.out"; then
	ok "negative control caught drivers/ change on main after pin"
else
	bad "negative control failed with unexpected diagnostic"
	cat "${TMPDIR_ROOT}/case3.out" >&2
fi

# Case 4 (negative control): arch/ change on main after pinned SHA must FAIL
R4="${TMPDIR_ROOT}/case4"
init_fixture_repo "${R4}" >/dev/null
printf '// main arch edit\n' >> "${R4}/arch/arm64/boot/dts/exynos/dummy.dtsi"
git -C "${R4}" add arch/
git -C "${R4}" commit -q -m "arch: main branch dts change after pin"
setup_pr_merge "${R4}"
if run_check "${R4}" "${TMPDIR_ROOT}/case4.out"; then
	bad "negative control failed: arch/ change on main after pin unexpectedly passed"
elif grep -q "has 'older than main' note but drivers/ or arch/ changed before" "${TMPDIR_ROOT}/case4.out"; then
	ok "negative control caught arch/ change on main after pin"
else
	bad "negative control failed with unexpected diagnostic"
	cat "${TMPDIR_ROOT}/case4.out" >&2
fi

# Case 5 (negative control): DOCS_ONLY_CLAIM with runtime script change on main must FAIL
R5="${TMPDIR_ROOT}/case5"
init_fixture_repo "${R5}" >/dev/null
printf 'echo updated\n' >> "${R5}/p3s-rescue/scripts/build.sh"
git -C "${R5}" add p3s-rescue/scripts/build.sh
git -C "${R5}" commit -q -m "scripts: modify build.sh on main after pin"
setup_pr_merge "${R5}"
if run_check "${R5}" "${TMPDIR_ROOT}/case5.out"; then
	bad "negative control failed: DOCS_ONLY_CLAIM with build.sh change on main unexpectedly passed"
elif grep -q "claims 'docs/host-test only since' but runtime/recipe script(s) changed before" "${TMPDIR_ROOT}/case5.out"; then
	ok "negative control caught runtime/recipe script change on main after pin"
else
	bad "negative control failed with unexpected diagnostic"
	cat "${TMPDIR_ROOT}/case5.out" >&2
fi

# Case 6 (negative control): #244 row enforcement + row removed -> FAIL
MATRIX_FILE="${REPO_DIR}/docs/p3s-acceptance-matrix.md"
if [ -f "${MATRIX_FILE}" ] \
	&& head -n 1 "${MATRIX_FILE}" | grep -qE '#244([^0-9]|$)' \
	&& grep -q '^| \*\*#244\*\* |' "${MATRIX_FILE}"; then
	ok "repo docs/p3s-acceptance-matrix.md includes #244 headline and summary row"
else
	bad "repo docs/p3s-acceptance-matrix.md missing #244 headline or summary row"
fi

R6="${TMPDIR_ROOT}/case6"
init_fixture_repo "${R6}" >/dev/null
cat >> "${R6}/RESULT.txt" <<'EOF'
[POWEROFF_CI_244] ts=2026-12-17T14:58:50Z verdict=PASS_CI_PENDING_OWNER_TEST issue=https://github.com/omnipha/linux-samsung-s21-exynos2100/issues/244
EOF
printf '| **#244** | Power off always reboots | PENDING_OWNER_TEST (OPEN) | v102-s2mps23-poweroff-244 |\n' >> "${R6}/docs/p3s-acceptance-matrix.md"
git -C "${R6}" add docs/p3s-acceptance-matrix.md
git -C "${R6}" commit -q -m "docs: add #244 matrix row (#244)"
if run_check "${R6}" "${TMPDIR_ROOT}/case6_pos.out"; then
	ok "fixture with [POWEROFF_CI_244] and #244 matrix row passed"
else
	bad "fixture with [POWEROFF_CI_244] and #244 matrix row failed unexpectedly"
	cat "${TMPDIR_ROOT}/case6_pos.out" >&2
fi
sed -i '/^| \*\*#244\*\* |/d' "${R6}/docs/p3s-acceptance-matrix.md"
if run_check "${R6}" "${TMPDIR_ROOT}/case6_neg.out"; then
	bad "negative control failed: #244 row removed unexpectedly passed"
elif grep -q "docs/p3s-acceptance-matrix.md missing row(s) for closed-issue RESULT.txt PASS entries: #244" "${TMPDIR_ROOT}/case6_neg.out"; then
	ok "negative control caught removed #244 matrix row"
else
	bad "negative control failed with unexpected diagnostic"
	cat "${TMPDIR_ROOT}/case6_neg.out" >&2
fi

printf 'Summary: %d passed, %d failed\n' "${PASS}" "${FAIL}"
[ "${FAIL}" -eq 0 ]
