#!/bin/sh
# SPDX-License-Identifier: GPL-2.0
#
# Host-side regression test catching stale pinned SHAs, stale verify/verify-rootfs
# counters, stale deck/keel/rudder package versions (vs /var/tmp/p3s/RESULT.txt),
# invalid issue references, and closed-issue RESULT.txt PASS entries missing from
# docs/p3s-acceptance-matrix.md.
#
# Usage:
#   p3s-rescue/scripts/test-docs-consistency.sh [--repo DIR] [--result FILE] [--main-ref REF]

set -eu

SCRIPT_DIR=$(cd -- "$(dirname -- "$0")" && pwd)
DEFAULT_REPO=$(cd -- "${SCRIPT_DIR}/../.." && pwd)
REPO_DIR="${P3S_REPO_DIR:-${DEFAULT_REPO}}"
RESULT_FILE="${P3S_RESULT_FILE:-/var/tmp/p3s/RESULT.txt}"
MAIN_REF="${P3S_DOCS_MAIN_REF:-}"

while [ "$#" -gt 0 ]; do
    case "$1" in
        --repo)     REPO_DIR="$2"; shift 2 ;;
        --result)   RESULT_FILE="$2"; shift 2 ;;
        --main-ref) MAIN_REF="$2"; shift 2 ;;
        -h|--help)
            sed -n '2,9p' "$0"
            exit 0
            ;;
        *)
            echo "test-docs-consistency.sh: unknown argument: $1" >&2
            exit 2
            ;;
    esac
done

exec python3 - "${REPO_DIR}" "${RESULT_FILE}" "${MAIN_REF}" <<'PYEOF'
import os
import re
import subprocess
import sys

repo_dir, result_file, main_ref = sys.argv[1:4]

DOC_FILES = [
    "Documentation/p3s/STATUS.md",
    "Documentation/p3s/status-details.md",
    "docs/p3s-acceptance-matrix.md",
]

def git_out(*args):
    return subprocess.check_output(
        ["git", "-C", repo_dir, *args], text=True, stderr=subprocess.DEVNULL
    ).strip()

def git_rc(*args):
    return subprocess.call(
        ["git", "-C", repo_dir, *args],
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )

if not main_ref:
    main_ref = "origin/main" if git_rc("rev-parse", "--verify", "-q", "origin/main") == 0 else "HEAD"

try:
    main_head = git_out("rev-parse", "--short=9", main_ref)
except subprocess.CalledProcessError:
    print(f"FAIL: cannot resolve git ref '{main_ref}' in {repo_dir}", file=sys.stderr)
    sys.exit(1)

# On PR merge previews (e.g. GitHub Actions pull_request HEAD), main_ref is a
# synthetic merge of origin/main and the PR head. Diffing pinned..main_ref would
# pull in the PR's own drivers/arch changes and reject valid 'older than main'
# pins even when main itself has no drivers/arch or non-test script delta.
# Resolve the main-side tip via merge-base(origin/main, main_ref) when possible,
# or parent 1 of a 2-parent merge commit when origin/main is absent.
main_side_ref = main_ref
if git_rc("rev-parse", "--verify", "-q", "origin/main") == 0:
    try:
        main_side_ref = git_out("merge-base", "origin/main", main_ref)
    except subprocess.CalledProcessError:
        main_side_ref = main_ref
elif git_rc("rev-parse", "--verify", "-q", f"{main_ref}^2") == 0:
    try:
        main_side_ref = git_out("rev-parse", f"{main_ref}^1")
    except subprocess.CalledProcessError:
        main_side_ref = main_ref
main_side_head = git_out("rev-parse", "--short=9", main_side_ref)

passes = 0
fails = 0
skips = 0

def ok(msg):
    global passes
    passes += 1
    print(f"PASS: {msg}")

def bad(msg):
    global fails
    fails += 1
    print(f"FAIL: {msg}", file=sys.stderr)

def skip(msg):
    global skips
    skips += 1
    print(f"SKIP: {msg}")

# ---------------------------------------------------------------------------
# 1. Check pinned `main` 9-hex SHAs:
#    - Must be an ancestor of main_ref.
#    - Top-level current pins (STATUS.md re-measured SHA & matrix Base commit)
#      must equal main_head unless accompanied by an explicit "older than main"
#      note (and still zero drivers/ or arch/ diff since that SHA).
# ---------------------------------------------------------------------------
MAIN_PIN_PATTERNS = [
    re.compile(r'on\s+`?main`?\s+at\s+`([0-9a-f]{9})`'),
    re.compile(r'^Base commit:\s*`([0-9a-f]{9})`'),
    re.compile(r'`main`\s+`([0-9a-f]{9})`'),
    re.compile(r'`([0-9a-f]{9})`\s*\([^)]*\bmain\b'),
    re.compile(r'→\s*`main`\s+`([0-9a-f]{9})`'),
    re.compile(r'since\s+`([0-9a-f]{9})`'),
    re.compile(r'in\s+`(eaf881373)`'),
    re.compile(r'squash-merged\s+to\s+`main`\s+as\s+\[`([0-9a-f]{9})`\]'),
]

HEAD_PIN_PATTERNS = {
    "Documentation/p3s/STATUS.md": re.compile(r'docs\s+re-measured\s+on\s+`?main`?\s+at\s+`([0-9a-f]{9})`'),
    "docs/p3s-acceptance-matrix.md": re.compile(r'^Base commit:\s*`([0-9a-f]{9})`'),
}

OLDER_NOTE_RE = re.compile(r'older\s+than\s+`?main`?', re.IGNORECASE)
DOCS_ONLY_CLAIM_RE = re.compile(r'docs\s*/\s*host-?test\s+only\s+since', re.IGNORECASE)

ancestor_checked = 0
for rel in DOC_FILES:
    abspath = os.path.join(repo_dir, rel)
    with open(abspath, "r", encoding="utf-8") as fh:
        lines = fh.read().splitlines()

    found_head_pin = False
    for lineno, line in enumerate(lines, 1):
        seen_on_line = set()
        for pat in MAIN_PIN_PATTERNS:
            for m in pat.finditer(line):
                sha = m.group(1)
                if sha in seen_on_line:
                    continue
                seen_on_line.add(sha)
                ancestor_checked += 1
                if git_rc("merge-base", "--is-ancestor", sha, main_ref) != 0:
                    bad(f"{rel}:{lineno}: pinned main SHA {sha} is not an ancestor of {main_ref}")

        head_pat = HEAD_PIN_PATTERNS.get(rel)
        if head_pat:
            hm = head_pat.search(line)
            if hm:
                found_head_pin = True
                pinned = hm.group(1)
                if pinned == main_head:
                    ok(f"{rel}:{lineno}: pinned main SHA {pinned} matches {main_ref} ({main_head})")
                elif OLDER_NOTE_RE.search(line):
                    diff_target = main_side_ref if git_rc("merge-base", "--is-ancestor", pinned, main_side_ref) == 0 else main_ref
                    diff_head = main_side_head if diff_target == main_side_ref else main_head
                    if git_rc("diff", "--quiet", f"{pinned}..{diff_target}", "--", "drivers/", "arch/") != 0:
                        bad(f"{rel}:{lineno}: pinned main SHA {pinned} has 'older than main' note but drivers/ or arch/ changed before {diff_head}")
                    elif DOCS_ONLY_CLAIM_RE.search(line):
                        changed_scripts = [
                            p for p in git_out("diff", "--name-only", f"{pinned}..{diff_target}", "--", "p3s-rescue/scripts/").splitlines()
                            if p.strip()
                        ]
                        non_test_scripts = [
                            p for p in changed_scripts
                            if p.endswith(".sh") and not os.path.basename(p).startswith("test-")
                        ]
                        if non_test_scripts:
                            bad(
                                f"{rel}:{lineno}: pinned main SHA {pinned} claims 'docs/host-test only since' "
                                f"but runtime/recipe script(s) changed before {diff_head}: {', '.join(non_test_scripts)}"
                            )
                        else:
                            ok(f"{rel}:{lineno}: pinned main SHA {pinned} has explicit 'older than main' + valid 'docs/host-test only since' note vs {diff_head} (drivers/arch/non-test scripts unchanged)")
                    else:
                        ok(f"{rel}:{lineno}: pinned main SHA {pinned} has explicit 'older than main' note vs {diff_head} (drivers/arch unchanged)")
                else:
                    bad(f"{rel}:{lineno}: pinned main SHA {pinned} differs from {main_ref} ({main_head}) without an explicit 'older than main' note")

    if rel in HEAD_PIN_PATTERNS and not found_head_pin:
        bad(f"{rel}: missing expected pinned main SHA line")

if ancestor_checked > 0:
    ok(f"verified {ancestor_checked} pinned main 9-hex SHA ancestor references against {main_ref}")
else:
    bad("no pinned main 9-hex SHAs extracted from doc files")

# ---------------------------------------------------------------------------
# 2. Check verify / verify-rootfs "N passed, M failed" counts vs RESULT.txt
# ---------------------------------------------------------------------------
if not os.path.isfile(result_file):
    bad(f"missing RESULT file: {result_file}")
    print(f"Summary: {passes} passed, {fails} failed, {skips} skipped")
    sys.exit(1)

with open(result_file, "r", encoding="utf-8", errors="replace") as fh:
    result_lines = [l.strip() for l in fh if l.strip()]

def extract_result_counters(line):
    out = {}
    m = re.search(r'\bverify=(\d+)/(\d+)\b', line)
    if m:
        out["verify"] = (int(m.group(1)), int(m.group(2)))
    m2 = re.search(r'\bverify="(\d+)\s+passed,\s+(\d+)\s+failed"', line)
    if m2:
        out["verify"] = (int(m2.group(1)), int(m2.group(2)))
    m3 = re.search(r'\bverify_rootfs=(\d+)/(\d+)\b', line)
    if m3:
        out["verify_rootfs"] = (int(m3.group(1)), int(m3.group(2)))
    m4 = re.search(r'\bverify_rootfs="(\d+)\s+passed,\s+(\d+)\s+failed"', line)
    if m4:
        out["verify_rootfs"] = (int(m4.group(1)), int(m4.group(2)))
    m5 = re.search(r'\bpost_fix_main="[^"]*?(\d+)\s+passed,\s+(\d+)\s+failed"', line)
    if m5:
        out["docs_test"] = (int(m5.group(1)), int(m5.group(2)))
    return out

newest_by_kind = {}
by_tag = {}
for idx, rline in enumerate(result_lines):
    tag_m = re.match(r'^\[([A-Z0-9_]+)\]', rline)
    counters = extract_result_counters(rline)
    for k, val in counters.items():
        newest_by_kind[k] = (idx, val, rline)
    if tag_m:
        by_tag[tag_m.group(1)] = (rline, counters)

def find_newest_matching_tag(tags):
    best_idx = -1
    best = None
    for idx, rline in enumerate(result_lines):
        m = re.match(r'^\[([A-Z0-9_]+)\]', rline)
        if m and m.group(1) in tags:
            best_idx = idx
            best = (m.group(1), extract_result_counters(rline), rline)
    return best

def find_newest_for_commit(sha, kind):
    for rline in reversed(result_lines):
        if sha in rline:
            c = extract_result_counters(rline)
            if kind in c:
                return c[kind]
    return None

COUNT_RE = re.compile(r'\b(\d+)\s+passed,\s+(\d+)\s+failed\b')

for rel in DOC_FILES:
    abspath = os.path.join(repo_dir, rel)
    with open(abspath, "r", encoding="utf-8") as fh:
        lines = fh.read().splitlines()

    doc_counts_seen = 0
    doc_counts_matched = 0
    in_verify_section = False
    for lineno, line in enumerate(lines, 1):
        if line.startswith("## "):
            in_verify_section = "verify.sh" in line
        for m in COUNT_RE.finditer(line):
            got = (int(m.group(1)), int(m.group(2)))
            prefix = line[max(0, m.start() - 120):m.start()]
            near_prefix = line[max(0, m.start() - 60):m.start()]
            near_ctx = line[max(0, m.start() - 40):min(len(line), m.end() + 45)]

            # Identify verify / verify-rootfs counter kind from context; skip unrelated helpers (e.g. measure-clk-pd)
            if "verify-rootfs" in near_prefix or "verify_rootfs" in near_prefix or "[ROOTFS_IMAGE]" in near_prefix or "[ROOTFS_GPU_INIT]" in near_prefix:
                kind = "verify_rootfs"
            elif "verify.sh" in near_prefix or "verify=" in near_prefix or (in_verify_section and line.startswith("- `v")):
                kind = "verify"
            elif "test-rootfs-systemd-units" in prefix or "[ROOTFS_DOCS_TEST]" in prefix:
                kind = "docs_test"
            elif "measure-clk-pd" in near_prefix:
                skip(f"{rel}:{lineno}: non-verify helper counter '{got[0]} passed, {got[1]} failed' (measure-clk-pd)")
                continue
            else:
                kind = "verify"

            doc_counts_seen += 1

            # Negative without-build-dir baseline (not a green RESULT.txt run)
            if "without a " in near_ctx or "no `OUTDIR`" in line:
                skip(f"{rel}:{lineno}: '{got[0]} passed, {got[1]} failed' is negative/no-OUTDIR reference (not in RESULT.txt)")
                continue

            ver_m = re.match(r'^-\s+`?(v\d+)\b', line)
            if ver_m:
                ver = ver_m.group(1)
                found_ver = None
                for rline in reversed(result_lines):
                    if re.search(rf'\b{re.escape(ver)}\b', rline):
                        c = extract_result_counters(rline)
                        if kind in c:
                            found_ver = c[kind]
                            break
                if found_ver is None:
                    skip(f"{rel}:{lineno}: historical {ver} {kind} '{got[0]} passed, {got[1]} failed' not covered in RESULT.txt")
                elif got == found_ver:
                    doc_counts_matched += 1
                    ok(f"{rel}:{lineno}: {ver} {kind} matches RESULT.txt ({got[0]}/{got[1]})")
                else:
                    bad(f"{rel}:{lineno}: {ver} {kind} {got[0]}/{got[1]} mismatches RESULT.txt {found_ver[0]}/{found_ver[1]}")
                continue

            # Explicit RESULT tag scoped count (e.g. [ROOTFS_IMAGE], [ROOTFS_GPU_INIT], [ROOTFS_DOCS_TEST])
            tags_in_prefix = re.findall(r'\[([A-Z0-9_]+)\]', prefix)
            if tags_in_prefix:
                tag = tags_in_prefix[-1]
                if tag in by_tag and kind in by_tag[tag][1]:
                    exp = by_tag[tag][1][kind]
                    if got == exp:
                        doc_counts_matched += 1
                        ok(f"{rel}:{lineno}: [{tag}] {kind} matches RESULT.txt ({got[0]}/{got[1]})")
                    else:
                        bad(f"{rel}:{lineno}: [{tag}] {kind} {got[0]}/{got[1]} mismatches RESULT.txt [{tag}] {exp[0]}/{exp[1]}")
                else:
                    skip(f"{rel}:{lineno}: tag [{tag}] {kind} '{got[0]} passed, {got[1]} failed' not covered in RESULT.txt")
                continue

            # Explicit dated-source historical row pinned to an older commit (e.g. a819d87c7)
            row_shas = re.findall(r'`([0-9a-f]{9})`', line.split("|")[2] if line.startswith("|") and len(line.split("|")) > 2 else "")
            if line.startswith("|") and row_shas and row_shas[-1] != main_head:
                sha = row_shas[-1]
                exp = find_newest_for_commit(sha, kind)
                if exp is not None:
                    if got == exp:
                        doc_counts_matched += 1
                        ok(f"{rel}:{lineno}: dated row ({sha}) {kind} matches RESULT.txt ({got[0]}/{got[1]})")
                    else:
                        bad(f"{rel}:{lineno}: dated row ({sha}) {kind} {got[0]}/{got[1]} mismatches RESULT.txt {exp[0]}/{exp[1]}")
                    continue

            # Current/latest doc claim -> must match newest matching counter line in RESULT.txt
            if kind in newest_by_kind:
                exp = newest_by_kind[kind][1]
                if got == exp:
                    doc_counts_matched += 1
                    ok(f"{rel}:{lineno}: latest {kind} '{got[0]} passed, {got[1]} failed' matches newest RESULT.txt ({exp[0]}/{exp[1]})")
                else:
                    bad(f"{rel}:{lineno}: {kind} '{got[0]} passed, {got[1]} failed' mismatches newest RESULT.txt {exp[0]}/{exp[1]}")
            else:
                bad(f"{rel}:{lineno}: {kind} '{got[0]} passed, {got[1]} failed' has no matching entry in RESULT.txt")

    if doc_counts_seen > 0 and doc_counts_matched == 0:
        bad(f"{rel}: mentions {doc_counts_seen} verify count(s) with no RESULT.txt match")

# ---------------------------------------------------------------------------
# 3. Check every issue/PR number in docs/p3s-acceptance-matrix.md rows exists
#    in local git history (offline, zero network).
# ---------------------------------------------------------------------------
matrix_path = os.path.join(repo_dir, "docs/p3s-acceptance-matrix.md")
git_log_text = git_out("log", "--all", "--format=%s%n%b")

row_issues = set()
with open(matrix_path, "r", encoding="utf-8") as fh:
    for line in fh:
        if line.startswith("| **#"):
            for m in re.finditer(r'(?<![0-9A-Za-z])#([0-9]+)\b(?!\s+SMP\b)', line):
                row_issues.add(int(m.group(1)))

if not row_issues:
    bad("docs/p3s-acceptance-matrix.md: no issue numbers found in summary rows")
else:
    missing_issues = []
    for n in sorted(row_issues):
        pat = re.compile(rf'(?<![0-9A-Za-z])#{n}(?![0-9A-Za-z])')
        if not pat.search(git_log_text):
            missing_issues.append(n)
    if missing_issues:
        bad("docs/p3s-acceptance-matrix.md references issue(s) absent from local git history: " + ", ".join(f"#{n}" for n in missing_issues))
    else:
        ok(f"all {len(row_issues)} issue/PR numbers in acceptance matrix rows exist in local git history")

# ---------------------------------------------------------------------------
# 4. Check documented deck/keel/rudder package versions vs newest package=
#    entry in RESULT.txt ([DEPLOY]/[PACKAGE]-style lines). Leave older dated
#    historical rows skipped so history stays valid.
# ---------------------------------------------------------------------------
PKG_BASE = {
    "deck": "deck",
    "deck-common": "deck",
    "deck-mobile-tweaks": "deck",
    "deck-plugins": "deck",
    "keel": "keel",
    "rudder": "rudder",
    "rudder-common": "rudder",
}

newest_pkg = {}
all_pkg_vers = {"deck": set(), "keel": set(), "rudder": set()}
for rline in result_lines:
    tag_m = re.match(r'^\[([A-Z0-9_]+)\]', rline)
    tag = tag_m.group(1) if tag_m else ""
    pm = re.search(r'\bpackage=(?:"([^"]+)"|([^\s"]+))', rline)
    if not pm:
        continue
    pval = pm.group(1) if pm.group(1) is not None else pm.group(2)
    if "=" in pval:
        for item in pval.split(","):
            item = item.strip()
            if "=" not in item:
                continue
            k, v = item.split("=", 1)
            base = PKG_BASE.get(k.strip())
            v = v.strip()
            if base and v:
                newest_pkg[base] = v
                all_pkg_vers[base].add(v)
    elif tag:
        for prefix, base in (("DECK", "deck"), ("KEEL", "keel"), ("RUDDER", "rudder")):
            if tag.startswith(prefix):
                newest_pkg[base] = pval
                all_pkg_vers[base].add(pval)
                break

PKG_BLOCK_RE = re.compile(r'\bpackage="([^"]+)"')
PKG_INLINE_RE = re.compile(
    r'(?<![0-9A-Za-z._-])'
    r'(deck(?:-common|-mobile-tweaks|-plugins)?|keel|rudder(?:-common)?)'
    r'[\s`"=()]+'
    r'([0-9]+\.[0-9]+\.[0-9]+-[0-9A-Za-z.+~-]+)'
)

if not newest_pkg:
    bad(f"no package= entries found in {result_file}")
else:
    pkg_checked = 0
    for rel in DOC_FILES:
        abspath = os.path.join(repo_dir, rel)
        with open(abspath, "r", encoding="utf-8") as fh:
            lines = fh.read().splitlines()

        in_sources_by_date = False
        for lineno, line in enumerate(lines, 1):
            if line.startswith("## "):
                in_sources_by_date = "Sources by date" in line

            # Older dated historical table rows pinned to an older commit stay valid
            is_dated_historical = False
            if in_sources_by_date and line.startswith("|"):
                cols = line.split("|")
                row_shas = re.findall(r'`([0-9a-f]{9})`', cols[2] if len(cols) > 2 else "")
                if row_shas and row_shas[-1] != main_head:
                    is_dated_historical = True

            cur_deploy_m = re.search(r'current\s+deployed\s+as\s+of', line, re.IGNORECASE)
            cur_deploy_pos = cur_deploy_m.start() if cur_deploy_m else None

            matches = []
            covered_spans = []
            for bm in PKG_BLOCK_RE.finditer(line):
                block_start = bm.start()
                for item in bm.group(1).split(","):
                    item = item.strip()
                    if "=" not in item:
                        continue
                    k, v = item.split("=", 1)
                    k = k.strip()
                    v = v.strip()
                    if k in PKG_BASE:
                        matches.append((block_start, k, v))
                        covered_spans.append((bm.start(), bm.end()))

            for im in PKG_INLINE_RE.finditer(line):
                if any(s <= im.start() < e for s, e in covered_spans):
                    continue
                matches.append((im.start(), im.group(1), im.group(2)))

            for pos, pkg_name, ver in matches:
                base = PKG_BASE[pkg_name]
                if is_dated_historical:
                    skip(f"{rel}:{lineno}: older dated historical row pkg {pkg_name}={ver} skipped")
                    continue
                if cur_deploy_pos is not None and pos < cur_deploy_pos:
                    skip(f"{rel}:{lineno}: historical baseline pkg {pkg_name}={ver} skipped")
                    continue

                pkg_checked += 1
                if base not in newest_pkg:
                    bad(f"{rel}:{lineno}: {pkg_name}={ver} has no package= entry for {base} in {result_file}")
                elif ver != newest_pkg[base]:
                    if ver not in all_pkg_vers[base]:
                        bad(f"{rel}:{lineno}: {pkg_name}={ver} not present in {result_file} (newest {base}={newest_pkg[base]})")
                    else:
                        bad(f"{rel}:{lineno}: {pkg_name}={ver} mismatches newest RESULT.txt {base}={newest_pkg[base]}")
                else:
                    ok(f"{rel}:{lineno}: {pkg_name}={ver} matches newest RESULT.txt ({base}={newest_pkg[base]})")

    if pkg_checked == 0:
        bad("no current deck/keel/rudder package versions extracted from doc files")

# ---------------------------------------------------------------------------
# 5. Check every closed repo issue that has a [TAG] PASS entry in RESULT.txt
#    has a summary row in docs/p3s-acceptance-matrix.md.
#
#    Skip rules (documented):
#    - Non-PASS entries (FAIL/BLOCKED) are skipped.
#    - External-repo / meta tags (SKILLS*, DECK*, KEEL*, RUDDER*, OMNIPHA_DEPLOY*,
#      STATUS_*, DOCS_*, STACK_SOAK_*, POSTBOOT_*, POSTDEPLOY_*, GPU_STAGE_*,
#      ACCEPTANCE_MATRIX_*, MATRIX_ROWS_*, VERIFY_SYMLINK_*, FULL_VERIFY) are
#      skipped unless they name an explicit linux-samsung-s21-exynos2100 issue URL
#      (for feature/fix work; MATRIX_ROWS_* is skipped as matrix maintenance).
#    - Non-issue numeric suffixes (YYYYMMDD dates or HHMM timestamps >= 1000)
#      and pre-#151 historical issues covered outside standalone matrix rows
#      (#139 in #129, #140 in #146, #142/#144 in status-details, #149 OOT guard)
#      are skipped with an explicit SKIP line.
# ---------------------------------------------------------------------------
matrix_row_issues = set()
with open(matrix_path, "r", encoding="utf-8") as fh:
    for line in fh:
        if line.startswith("| **#"):
            col0 = line.split("|")[1]
            for m in re.finditer(r'#([0-9]+)\b', col0):
                matrix_row_issues.add(int(m.group(1)))

NON_ISSUE_TAG_PREFIXES = (
    "SKILLS", "DECK", "KEEL", "RUDDER", "OMNIPHA_DEPLOY",
    "STATUS_", "DOCS_", "STACK_SOAK_", "POSTBOOT_", "POSTDEPLOY_",
    "ACCEPTANCE_MATRIX_", "MATRIX_ROWS_", "VERIFY_SYMLINK_", "FULL_VERIFY",
    "GPU_STAGE_", "V91_", "V92_", "V95_", "UI_GPU_SOAK_", "MAKE_GUARD_",
    "WAKE_REGRESS_",
)
PRE_MATRIX_CONSOLIDATED_ISSUES = {139, 140, 142, 144, 149}

closed_pass_issues = set()
skipped_non_issue_tags = set()
for rline in result_lines:
    tm = re.match(r'^\[([A-Z0-9_]+)\]\s+(.*)$', rline)
    if not tm:
        continue
    tag, rest = tm.group(1), tm.group(2)
    if not re.search(r'\bverdict=PASS(?:_[A-Z0-9_]+)?\b', rest):
        continue
    if tag.startswith("MATRIX_ROWS_") or tag.startswith("ACCEPTANCE_MATRIX_") or tag == "FULL_VERIFY":
        skipped_non_issue_tags.add(tag)
        continue

    rest_for_urls = re.sub(r'\bnext_issue=\S+', '', rest)
    url_issues = {int(x) for x in re.findall(r'omnipha/linux-samsung-s21-exynos2100/issues/([0-9]+)', rest_for_urls)}
    for n in url_issues:
        if n not in PRE_MATRIX_CONSOLIDATED_ISSUES:
            closed_pass_issues.add(n)

    if any(tag.startswith(pfx) for pfx in NON_ISSUE_TAG_PREFIXES):
        if not url_issues:
            skipped_non_issue_tags.add(tag)
        continue

    suffix_nums = [int(x) for x in re.findall(r'(?:^|_)([0-9]+)(?=_DEPLOY$|$)', tag)]
    if not suffix_nums and not url_issues:
        skipped_non_issue_tags.add(tag)
        continue
    for n in suffix_nums:
        if n >= 1000:
            skipped_non_issue_tags.add(tag)
            continue
        if n in PRE_MATRIX_CONSOLIDATED_ISSUES:
            continue
        if re.search(rf'(?<![0-9A-Za-z])#{n}(?![0-9A-Za-z])', git_log_text):
            closed_pass_issues.add(n)

for tag in sorted(skipped_non_issue_tags):
    skip(f"RESULT.txt [{tag}] skipped (not a closed-issue acceptance tag)")

for n in sorted(PRE_MATRIX_CONSOLIDATED_ISSUES):
    if n not in matrix_row_issues:
        skip(f"RESULT.txt issue #{n} skipped (pre-#151 legacy/consolidated row)")

if not closed_pass_issues:
    bad("no closed-issue RESULT.txt PASS entries extracted for acceptance matrix coverage check")
else:
    missing_matrix_rows = sorted(n for n in closed_pass_issues if n not in matrix_row_issues)
    if missing_matrix_rows:
        bad(
            "docs/p3s-acceptance-matrix.md missing row(s) for closed-issue RESULT.txt PASS entries: "
            + ", ".join(f"#{n}" for n in missing_matrix_rows)
        )
    else:
        ok(
            f"all {len(closed_pass_issues)} closed-issue RESULT.txt PASS entries have rows in "
            f"docs/p3s-acceptance-matrix.md ({', '.join(f'#{n}' for n in sorted(closed_pass_issues))})"
        )

print(f"Summary: {passes} passed, {fails} failed, {skips} skipped")
sys.exit(1 if fails > 0 else 0)
PYEOF
