#!/bin/sh
# SPDX-License-Identifier: GPL-2.0
#
# Host-side YAML parser and structural guard for .github/workflows/*.yml.
# Parses every workflow YAML with PyYAML (rejecting syntax errors, tabs,
# unclosed quotes, bad indentation, duplicate mapping keys, and malformed
# trigger/job structure). Also verifies built-in negative controls when run
# with default repository workflow discovery.
#
# Usage:
#   p3s-rescue/scripts/test-workflow-lint.sh [--repo DIR] [--workflows-dir DIR]

set -eu

SCRIPT_DIR=$(cd -- "$(dirname -- "$0")" && pwd)
DEFAULT_REPO=$(cd -- "${SCRIPT_DIR}/../.." && pwd)
REPO_DIR="${P3S_REPO_DIR:-${DEFAULT_REPO}}"
WORKFLOWS_DIR="${P3S_WORKFLOWS_DIR:-}"
CUSTOM_DIR=0
if [ -n "${WORKFLOWS_DIR}" ]; then
    CUSTOM_DIR=1
fi

while [ "$#" -gt 0 ]; do
    case "$1" in
        --repo)          REPO_DIR="$2"; shift 2 ;;
        --workflows-dir) WORKFLOWS_DIR="$2"; CUSTOM_DIR=1; shift 2 ;;
        -h|--help)
            sed -n '2,11p' "$0"
            exit 0
            ;;
        *)
            echo "test-workflow-lint.sh: unknown argument: $1" >&2
            exit 2
            ;;
    esac
done

[ -n "${WORKFLOWS_DIR}" ] || WORKFLOWS_DIR="${REPO_DIR}/.github/workflows"

exec python3 - "${WORKFLOWS_DIR}" "${CUSTOM_DIR}" <<'PYEOF'
import os
import sys

workflows_dir, custom_dir_flag = sys.argv[1:3]
run_self_test = (custom_dir_flag == "0")

passes = 0
fails = 0


def ok(msg):
    global passes
    passes += 1
    print(f"PASS: {msg}")


def bad(msg):
    global fails
    fails += 1
    print(f"FAIL: {msg}", file=sys.stderr)


try:
    import yaml
except ImportError as exc:
    bad(f"python3-yaml (PyYAML) unavailable: {exc}")
    print(f"Summary: {passes} passed, {fails} failed, 0 skipped")
    sys.exit(1)


class UniqueKeyLoader(yaml.SafeLoader):
    pass


def _construct_mapping_no_duplicates(loader, node, deep=False):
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


UniqueKeyLoader.add_constructor(
    yaml.resolver.BaseResolver.DEFAULT_MAPPING_TAG,
    _construct_mapping_no_duplicates,
)


def validate_workflow_text(text, label):
    """Return error string on invalid workflow YAML/structure, else None."""
    try:
        doc = yaml.load(text, Loader=UniqueKeyLoader)
    except yaml.YAMLError as exc:
        return f"invalid YAML in {label}: {exc}"

    if not isinstance(doc, dict):
        return f"invalid workflow in {label}: top-level document must be a mapping"

    # PyYAML 1.1 treats unquoted 'on' as boolean True; accept 'on' or True.
    if "on" not in doc and True not in doc:
        return f"invalid workflow in {label}: missing 'on' trigger key"

    jobs = doc.get("jobs")
    if not isinstance(jobs, dict) or not jobs:
        return f"invalid workflow in {label}: missing or empty 'jobs' mapping"

    for job_id, job_def in jobs.items():
        if not isinstance(job_def, dict):
            return f"invalid workflow in {label}: job '{job_id}' must be a mapping"
        has_steps = isinstance(job_def.get("steps"), list) and len(job_def["steps"]) > 0
        has_uses = isinstance(job_def.get("uses"), str) and bool(job_def["uses"].strip())
        if not (has_steps or has_uses):
            return f"invalid workflow in {label}: job '{job_id}' has neither non-empty 'steps' nor 'uses'"

    return None


if not os.path.isdir(workflows_dir):
    bad(f"missing workflows directory: {workflows_dir}")
    print(f"Summary: {passes} passed, {fails} failed, 0 skipped")
    sys.exit(1)

wf_files = sorted(
    f for f in os.listdir(workflows_dir)
    if (f.endswith(".yml") or f.endswith(".yaml"))
    and os.path.isfile(os.path.join(workflows_dir, f))
)

if not wf_files:
    bad(f"no workflow YAML files found in {workflows_dir}")
else:
    for fname in wf_files:
        fpath = os.path.join(workflows_dir, fname)
        with open(fpath, "r", encoding="utf-8") as fh:
            content = fh.read()
        err = validate_workflow_text(content, fpath)
        if err:
            bad(err)
        else:
            ok(f"valid YAML workflow: {fname}")

if run_self_test:
    bad_indent = (
        "name: Bad\non:\n  push:\n    branches: [main]\n"
        "jobs:\n  test:\n    runs-on: ubuntu-latest\n    steps:\n"
        "    - name: ok\n      run: echo 1\n  - name: bad-indent\n      run: echo 2\n"
    )
    bad_quote = (
        "name: BadQuote\non: [push]\njobs:\n  test:\n    runs-on: ubuntu-latest\n"
        "    steps:\n      - name: \"unclosed quote\n        run: echo 1\n"
    )
    for label, sample in (("de-indented step", bad_indent), ("unclosed quote", bad_quote)):
        err = validate_workflow_text(sample, f"<self-test:{label}>")
        if err:
            ok(f"negative control rejected {label}")
        else:
            bad(f"negative control unexpectedly accepted {label}")

print(f"Summary: {passes} passed, {fails} failed, 0 skipped")
sys.exit(1 if fails > 0 else 0)
PYEOF
