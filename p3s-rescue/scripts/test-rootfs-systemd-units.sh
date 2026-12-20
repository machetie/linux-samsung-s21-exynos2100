#!/bin/bash
# SPDX-License-Identifier: GPL-2.0
#
# Host-side regression test verifying that p3s-rescue/scripts/build-rootfs.sh
# provisions and enables every custom /etc/systemd/system/*.service unit
# (including p3s-gpu-init.service for #157) with matching symlink names.
#
# Usage:
#   p3s-rescue/scripts/test-rootfs-systemd-units.sh [BUILD_ROOTFS_SH]
#   P3S_BUILD_ROOTFS=/path/to/build-rootfs.sh p3s-rescue/scripts/test-rootfs-systemd-units.sh

set -uo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "$0")" && pwd)
TARGET="${1:-${P3S_BUILD_ROOTFS:-${SCRIPT_DIR}/build-rootfs.sh}}"

if [ ! -r "${TARGET}" ]; then
    echo "FAIL: unreadable build-rootfs script: ${TARGET}" >&2
    exit 1
fi

check_script() {
    python3 - "$1" "${TARGET}" <<'PYEOF'
import os
import re
import sys

path = sys.argv[1]
orig_dir = os.path.dirname(os.path.abspath(sys.argv[2]))
rescue_dir = os.path.dirname(orig_dir)
with open(path, "r", encoding="utf-8") as fh:
    text = fh.read()

# 1. Written /etc/systemd/system/<unit>.service heredocs and their WantedBy targets.
written = {}
write_pat = re.compile(
    r'tee\s+"?\$\{MNT\}/etc/systemd/system/([A-Za-z0-9_.@-]+\.service)"?\s*>\s*/dev/null\s*<<[\'"]?EOF[\'"]?\n(.*?)\nEOF',
    re.DOTALL,
)
for m in write_pat.finditer(text):
    unit = m.group(1)
    body = m.group(2)
    wb = re.findall(r'^WantedBy=([A-Za-z0-9_.@-]+)\s*$', body, re.MULTILINE)
    written[unit] = wb

# Fallback if a unit were created via cp/cat instead of tee heredoc.
for m in re.finditer(r'cp\s+"?(\$\{RESCUE_DIR\}/systemd/[A-Za-z0-9_.@-]+\.service)"?\s+"?\$\{MNT\}/etc/systemd/system/([A-Za-z0-9_.@-]+\.service)"?', text):
    src_rel = m.group(1).replace("${RESCUE_DIR}", rescue_dir)
    unit = m.group(2)
    wb = []
    if os.path.isfile(src_rel):
        with open(src_rel, "r", encoding="utf-8") as ufh:
            wb = re.findall(r'^WantedBy=([A-Za-z0-9_.@-]+)\s*$', ufh.read(), re.MULTILINE)
    written.setdefault(unit, wb)
for m in re.finditer(r'(?:cp\s+\S+|cat\s*>)\s+"?\$\{MNT\}/etc/systemd/system/([A-Za-z0-9_.@-]+\.service)"?', text):
    written.setdefault(m.group(1), [])

# 2. Custom /etc/systemd/system/*.service .wants symlinks and link-name consistency.
links = []
link_pat = re.compile(
    r'ln\s+-sf\s+(/etc/systemd/system/\S+\.service)\s+"?\$\{MNT\}/etc/systemd/system/([A-Za-z0-9_.@-]+\.wants)/([A-Za-z0-9_.@-]+\.service)"?'
)
for m in link_pat.finditer(text):
    src, wants_dir, dst = m.group(1), m.group(2), m.group(3)
    links.append((src, wants_dir, dst))

# 3. systemctl enable statements inside build-rootfs.sh.
systemctl_enabled = set()
for m in re.finditer(r'systemctl\s+enable\s+([^\n|;&>]+)', text):
    for tok in m.group(1).split():
        if tok.endswith(".service"):
            systemctl_enabled.add(tok)

errors = []

if not written:
    errors.append("no /etc/systemd/system/*.service writes parsed")

linked_by_unit = {}
for src, wants_dir, dst in links:
    src_base = src.rsplit("/", 1)[-1]
    if src_base != dst:
        errors.append(
            f"wants link name mismatch in {wants_dir}: link {dst} points to {src}"
        )
    if dst not in written:
        errors.append(
            f"wants link {wants_dir}/{dst} enables unprovisioned unit {dst}"
        )
    linked_by_unit.setdefault(dst, set()).add(wants_dir)

for unit in sorted(written):
    wants_dirs = linked_by_unit.get(unit, set())
    expected_targets = [
        f"{t}.wants" for t in written[unit] if t.endswith(".target")
    ]
    if expected_targets:
        for exp_wants in expected_targets:
            if exp_wants == "multi-user.target.wants":
                if exp_wants not in wants_dirs:
                    errors.append(
                        f"missing multi-user.target.wants symlink for written unit {unit}"
                    )
            elif exp_wants not in wants_dirs and unit not in systemctl_enabled:
                errors.append(
                    f"missing {exp_wants} symlink or systemctl enable for written unit {unit}"
                )
    elif not wants_dirs and unit not in systemctl_enabled:
        errors.append(
            f"written unit {unit} has neither a target.wants symlink nor systemctl enable"
        )

required_units = [
    "p3s-charge.service",
    "p3s-decon-unmask.service",
    "p3s-dpms-bl-sync.service",
    "p3s-fb-unblank.service",
    "p3s-gadget.service",
    "p3s-pcie-wlan.service",
    "p3s-regdb.service",
    "p3s-gpu-init.service",
    "p3s-modem.service",
    "p3s-wake-log.service",
]

for req in required_units:
    if req not in written:
        errors.append(f"missing required unit definition in build-rootfs.sh: {req}")
    elif req not in linked_by_unit and req not in systemctl_enabled:
        errors.append(f"required unit {req} is written but never enabled")

if errors:
    for err in errors:
        print(f"FAIL: {err}", file=sys.stderr)
    return_code = 1
    sys.exit(return_code)

multi_user_units = sorted(
    u for u, ws in linked_by_unit.items() if "multi-user.target.wants" in ws
)
print(
    "PASS: all %d provisioned systemd units enabled cleanly (required=%d, multi-user.target.wants=%s)"
    % (len(written), len(required_units), ",".join(multi_user_units))
)
sys.exit(0)
PYEOF
}

PASS=0
FAIL=0
ok()  { echo "PASS: $*"; PASS=$((PASS + 1)); }
bad() { echo "FAIL: $*"; FAIL=$((FAIL + 1)); }

if check_script "${TARGET}"; then
    ok "target ${TARGET} satisfies systemd unit & wants-link invariants"
else
    bad "target ${TARGET} failed systemd unit invariant check"
    echo "### test-rootfs-systemd-units summary: ${PASS} passed, ${FAIL} failed"
    exit 1
fi

# Self-contained negative controls when verifying the repo script directly.
if [ $# -eq 0 ] && [ -z "${P3S_BUILD_ROOTFS:-}" ]; then
    TMP_DIR=$(mktemp -d /tmp/p3s-test-units.XXXXXX)
    trap 'rm -rf "${TMP_DIR}"' EXIT

    # Negative 1: missing p3s-gpu-init.service definition/link
    sed '/p3s-gpu-init\.service/d' "${TARGET}" > "${TMP_DIR}/missing-unit.sh"
    neg1_out=$(check_script "${TMP_DIR}/missing-unit.sh" 2>&1)
    rc1=$?
    if [ "${rc1}" -ne 0 ] && printf '%s' "${neg1_out}" | grep -q 'p3s-gpu-init.service'; then
        ok "negative control 1: missing unit detected and named (p3s-gpu-init.service)"
    else
        bad "negative control 1 failed (rc=${rc1}, out=${neg1_out})"
    fi

    # Negative 2: missing multi-user.target.wants link while unit file still written
    sed '/ln -sf .*multi-user\.target\.wants\/p3s-gpu-init\.service/d' "${TARGET}" > "${TMP_DIR}/missing-link.sh"
    neg2_out=$(check_script "${TMP_DIR}/missing-link.sh" 2>&1)
    rc2=$?
    if [ "${rc2}" -ne 0 ] && printf '%s' "${neg2_out}" | grep -q 'p3s-gpu-init.service'; then
        ok "negative control 2: missing multi-user.target.wants link detected (p3s-gpu-init.service)"
    else
        bad "negative control 2 failed (rc=${rc2}, out=${neg2_out})"
    fi

    # Negative 3: mismatched wants link target name vs symlink basename
    sed 's|ln -sf /etc/systemd/system/p3s-regdb.service|ln -sf /etc/systemd/system/p3s-other.service|' "${TARGET}" > "${TMP_DIR}/mismatch-link.sh"
    neg3_out=$(check_script "${TMP_DIR}/mismatch-link.sh" 2>&1)
    rc3=$?
    if [ "${rc3}" -ne 0 ] && printf '%s' "${neg3_out}" | grep -q 'p3s-regdb.service'; then
        ok "negative control 3: link name mismatch detected (p3s-regdb.service)"
    else
        bad "negative control 3 failed (rc=${rc3}, out=${neg3_out})"
    fi
fi

echo "### test-rootfs-systemd-units summary: ${PASS} passed, ${FAIL} failed"
[ "${FAIL}" -eq 0 ]
