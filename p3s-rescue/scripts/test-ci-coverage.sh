#!/bin/sh
# SPDX-License-Identifier: GPL-2.0
#
# Host-side regression guard ensuring every p3s-rescue/scripts/test-*.sh script
# is classified once and only once in .github/workflows/host-tests.yml
# (Class-(a) CLASS_A_TESTS, Class-(b) Run Class-(b) step, or Class-(c) SKIPPED_IN_CI),
# and no stale/missing script names remain in the workflow.
#
# Usage:
#   p3s-rescue/scripts/test-ci-coverage.sh [--repo DIR] [--workflow FILE] [--scripts-dir DIR]

set -eu

SCRIPT_DIR=$(cd -- "$(dirname -- "$0")" && pwd)
DEFAULT_REPO=$(cd -- "${SCRIPT_DIR}/../.." && pwd)
REPO_DIR="${P3S_REPO_DIR:-${DEFAULT_REPO}}"
WORKFLOW_FILE="${P3S_WORKFLOW_FILE:-}"
SCRIPTS_DIR="${P3S_SCRIPTS_DIR:-}"

while [ "$#" -gt 0 ]; do
    case "$1" in
        --repo)        REPO_DIR="$2"; shift 2 ;;
        --workflow)    WORKFLOW_FILE="$2"; shift 2 ;;
        --scripts-dir) SCRIPTS_DIR="$2"; shift 2 ;;
        -h|--help)
            sed -n '2,10p' "$0"
            exit 0
            ;;
        *)
            echo "test-ci-coverage.sh: unknown argument: $1" >&2
            exit 2
            ;;
    esac
done

[ -n "${WORKFLOW_FILE}" ] || WORKFLOW_FILE="${REPO_DIR}/.github/workflows/host-tests.yml"
[ -n "${SCRIPTS_DIR}" ] || SCRIPTS_DIR="${REPO_DIR}/p3s-rescue/scripts"

exec python3 - "${WORKFLOW_FILE}" "${SCRIPTS_DIR}" <<'PYEOF'
import os
import re
import sys

workflow_file, scripts_dir = sys.argv[1:3]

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
    print(f"FAIL: {msg}")


def skip(msg):
    global skips
    skips += 1
    print(f"SKIP: {msg}")


if not os.path.isfile(workflow_file):
    bad(f"missing workflow file: {workflow_file}")
    print(f"COVERAGE: disk=0 class_a=0 class_b=0 class_c=0 unclassified=unknown")
    print(f"Summary: {passes} passed, {fails} failed, {skips} skipped")
    sys.exit(1)

if not os.path.isdir(scripts_dir):
    bad(f"missing scripts directory: {scripts_dir}")
    print(f"COVERAGE: disk=0 class_a=0 class_b=0 class_c=0 unclassified=unknown")
    print(f"Summary: {passes} passed, {fails} failed, {skips} skipped")
    sys.exit(1)

with open(workflow_file, "r", encoding="utf-8", errors="replace") as fh:
    wf_text = fh.read()

try:
    import yaml
except ImportError as exc:
    bad(f"python3-yaml (PyYAML) unavailable; cannot validate YAML in {workflow_file}: {exc}")
    print("COVERAGE: disk=0 class_a=0 class_b=0 class_c=0 unclassified=unknown")
    print(f"Summary: {passes} passed, {fails} failed, {skips} skipped")
    sys.exit(1)


class _UniqueKeyLoader(yaml.SafeLoader):
    pass


def _construct_mapping_no_dup(loader, node, deep=False):
    seen = set()
    for key_node, _ in node.value:
        key = loader.construct_object(key_node, deep=deep)
        if key in seen:
            raise yaml.constructor.ConstructorError(
                "while constructing a mapping",
                node.start_mark,
                f"found duplicate key {key!r}",
                key_node.start_mark,
            )
        seen.add(key)
    return yaml.SafeLoader.construct_mapping(loader, node, deep=deep)


_UniqueKeyLoader.add_constructor(
    yaml.resolver.BaseResolver.DEFAULT_MAPPING_TAG,
    _construct_mapping_no_dup,
)

try:
    wf_doc = yaml.load(wf_text, Loader=_UniqueKeyLoader)
except yaml.YAMLError as exc:
    bad(f"invalid YAML in workflow file {workflow_file}: {exc}")
    print("COVERAGE: disk=0 class_a=0 class_b=0 class_c=0 unclassified=unknown")
    print(f"Summary: {passes} passed, {fails} failed, {skips} skipped")
    sys.exit(1)

if not isinstance(wf_doc, dict) or ("on" not in wf_doc and True not in wf_doc):
    bad(f"invalid workflow structure in {workflow_file}: missing top-level mapping or 'on' trigger")
elif not isinstance(wf_doc.get("jobs"), dict) or not wf_doc["jobs"]:
    bad(f"invalid workflow structure in {workflow_file}: missing or empty 'jobs' mapping")
else:
    ok(f"valid YAML workflow: {workflow_file}")

TEST_NAME_RE = re.compile(r'\b(test-[A-Za-z0-9_.-]+\.sh)\b')

# 1. Parse Class-(a) CLASS_A_TESTS=( ... )
m_a = re.search(r'(?ms)^\s*CLASS_A_TESTS=\(\s*\n(.*?)^\s*\)', wf_text)
if not m_a:
    bad(f"unparseable workflow: missing CLASS_A_TESTS=(...) block in {workflow_file}")
    raw_a = []
else:
    raw_a = TEST_NAME_RE.findall(m_a.group(1))
    if not raw_a:
        bad(f"unparseable workflow: empty CLASS_A_TESTS=(...) block in {workflow_file}")
    else:
        ok(f"parsed CLASS_A_TESTS block ({len(raw_a)} entry/entries)")

# 2. Parse Class-(b) Run Class-(b) step block
m_b = re.search(
    r'(?ms)^\s*-\s+name:\s*Run Class-\(b\)[^\n]*\n(.*?)(?=^\s*-\s+name:|\Z)',
    wf_text,
)
if not m_b:
    bad(f"unparseable workflow: missing 'Run Class-(b)' step in {workflow_file}")
    raw_b = []
else:
    raw_b = re.findall(r'p3s-rescue/scripts/(test-[A-Za-z0-9_.-]+\.sh)\b', m_b.group(1))
    if not raw_b:
        bad(f"unparseable workflow: no Class-(b) script invocation found in {workflow_file}")
    else:
        ok(f"parsed Class-(b) step ({len(raw_b)} entry/entries)")

# 3. Parse Class-(c) SKIPPED_IN_CI heredoc block
m_c = re.search(
    r'(?ms)^\s*SKIPPED_IN_CI\b[^\n]*\n(.*?)^\s*EOF\b',
    wf_text,
)
if not m_c:
    bad(f"unparseable workflow: missing SKIPPED_IN_CI heredoc block in {workflow_file}")
    raw_c = []
else:
    raw_c = TEST_NAME_RE.findall(m_c.group(1))
    if not raw_c:
        bad(f"unparseable workflow: empty SKIPPED_IN_CI block in {workflow_file}")
    else:
        ok(f"parsed SKIPPED_IN_CI block ({len(raw_c)} entry/entries)")

# Collect test-*.sh files on disk
disk_scripts = sorted(
    f for f in os.listdir(scripts_dir)
    if f.startswith("test-") and f.endswith(".sh")
    and os.path.isfile(os.path.join(scripts_dir, f))
)
disk_set = set(disk_scripts)

# Map each script to all classes/occurrences seen
classes_seen = {}
for cls_name, entries in (("Class-(a)", raw_a), ("Class-(b)", raw_b), ("Class-(c)", raw_c)):
    seen_in_cls = set()
    for name in entries:
        if name in seen_in_cls:
            bad(f"duplicate entry within {cls_name}: {name}")
        seen_in_cls.add(name)
        classes_seen.setdefault(name, []).append(cls_name)

# Check cross-class overlaps (double-listed across classes)
overlap_count = 0
for name in sorted(classes_seen):
    cls_list = classes_seen[name]
    unique_cls = list(dict.fromkeys(cls_list))
    if len(unique_cls) > 1:
        overlap_count += 1
        bad(f"script listed in multiple CI classes ({', '.join(unique_cls)}): {name}")
if overlap_count == 0 and (raw_a or raw_b or raw_c):
    ok("zero cross-class overlaps across Class-(a)/(b)/(c)")

# Check workflow-listed scripts that do not exist on disk
listed_set = set(classes_seen.keys())
missing_on_disk = sorted(listed_set - disk_set)
for name in missing_on_disk:
    bad(f"workflow lists missing script ({', '.join(classes_seen[name])}): {name}")
if not missing_on_disk and listed_set:
    ok(f"all {len(listed_set)} workflow-listed test scripts exist on disk")

# Check scripts on disk that are not classified in any CI class
unclassified = sorted(disk_set - listed_set)
for name in unclassified:
    bad(f"unclassified script on disk (not in Class-(a), Class-(b), or Class-(c)): {name}")
if not unclassified and disk_set:
    ok(f"all {len(disk_set)} disk test-*.sh scripts are classified in workflow")

unclassified_str = ",".join(unclassified) if unclassified else "none"
print(
    f"COVERAGE: disk={len(disk_set)} class_a={len(set(raw_a))} "
    f"class_b={len(set(raw_b))} class_c={len(set(raw_c))} "
    f"unclassified={unclassified_str}"
)
print(f"Summary: {passes} passed, {fails} failed, {skips} skipped")
sys.exit(1 if fails > 0 else 0)
PYEOF
