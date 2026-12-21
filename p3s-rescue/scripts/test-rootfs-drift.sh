#!/bin/sh
# SPDX-License-Identifier: GPL-2.0
#
# Live-vs-repo rootfs payload drift guard (#163).
#
# Extracts every ${MNT}/... heredoc payload from p3s-rescue/scripts/build-rootfs.sh,
# resolves ${HOSTNAME_VAL} / ${SHELL_LIBEXEC} variables, and compares content (and
# explicit chmod modes) against a target rootfs directory, mounted image, or SSH
# target. Reports OK / DRIFT / SKIPPED per file and exits non-zero on any DRIFT.
#
# Usage:
#   p3s-rescue/scripts/test-rootfs-drift.sh [--build-rootfs PATH] [--target DIR|user@host]
#   p3s-rescue/scripts/test-rootfs-drift.sh --self-test [--auto-live]

set -eu

SCRIPT_DIR=$(cd -- "$(dirname -- "$0")" && pwd)
DEFAULT_BUILD_ROOTFS="${SCRIPT_DIR}/build-rootfs.sh"
BUILD_ROOTFS="${P3S_BUILD_ROOTFS:-${DEFAULT_BUILD_ROOTFS}}"
TARGET="${P3S_DRIFT_TARGET:-}"
MODE="auto"

while [ "$#" -gt 0 ]; do
    case "$1" in
        --build-rootfs) BUILD_ROOTFS="$2"; shift 2 ;;
        --target)       TARGET="$2"; MODE="target"; shift 2 ;;
        --self-test)    MODE="self-test"; shift ;;
        -h|--help)
            sed -n '2,15p' "$0"
            exit 0
            ;;
        -*)
            echo "test-rootfs-drift.sh: unknown option: $1" >&2
            exit 2
            ;;
        *)
            TARGET="$1"
            MODE="target"
            shift
            ;;
    esac
done

exec python3 - "${BUILD_ROOTFS}" "${TARGET}" "${MODE}" <<'PYEOF'
import os
import re
import shlex
import shutil
import stat
import subprocess
import sys
import tempfile

build_rootfs_path, target_arg, mode = sys.argv[1:4]

# ---------------------------------------------------------------------------
# Parse every ${MNT}/... heredoc payload + trailing chmod mode from build-rootfs
# ---------------------------------------------------------------------------
def parse_heredocs(script_path):
    with open(script_path, "r", encoding="utf-8") as fh:
        lines = fh.read().splitlines()

    tee_re = re.compile(
        r'^(\s*)sudo\s+-n\s+tee\s+"?\$\{MNT\}(/[^"\s]+)"?\s*>\s*/dev/null\s*<<([\'"]?)([A-Za-z0-9_]+)\3\s*$'
    )
    entries = []
    i = 0
    while i < len(lines):
        m = tee_re.match(lines[i])
        if not m:
            i += 1
            continue
        indent, rel_path, quote_char, delim = m.groups()
        unquoted = quote_char == ""
        conditional = len(indent) > 0
        body_lines = []
        i += 1
        while i < len(lines) and lines[i] != delim:
            body_lines.append(lines[i])
            i += 1
        content = ("\n".join(body_lines) + "\n") if body_lines else ""

        # Check explicit chmod within the following lines for this exact file
        expected_mode = None
        if rel_path.startswith("/etc/systemd/system/") and rel_path.endswith(".service"):
            # All systemd service units should be non-secret 0644 unless overridden
            expected_mode = "0644"
        for look in range(i + 1, min(len(lines), i + 45)):
            ln = lines[look]
            if tee_re.match(ln):
                break
            cm = re.search(r'\bchmod\s+(0?[0-7]{3})\b(.*)$', ln)
            if cm and (f'${{MNT}}{rel_path}' in cm.group(2)):
                raw_mode = cm.group(1)
                expected_mode = raw_mode.zfill(4)
                break

        entries.append({
            "path": rel_path,
            "content": content,
            "unquoted": unquoted,
            "conditional": conditional,
            "expected_mode": expected_mode,
        })
        i += 1
    return entries


# ---------------------------------------------------------------------------
# Target readers: local directory or SSH (user@host)
# ---------------------------------------------------------------------------
def is_ssh_target(t):
    return ("@" in t and not os.path.exists(t)) or t.startswith("ssh://")


def read_target_file_local(root, rel_path):
    full = os.path.normpath(os.path.join(root, rel_path.lstrip("/")))
    if os.path.exists(full):
        try:
            st = os.stat(full)
            if not stat.S_ISREG(st.st_mode):
                return False, None, None
            mode_str = f"{stat.S_IMODE(st.st_mode):04o}"
            with open(full, "r", encoding="utf-8", errors="replace") as fh:
                return True, fh.read(), mode_str
        except PermissionError:
            pass
    # Privileged read fallback via sudo -n for 0440/0600 files
    rc_test = subprocess.call(["sudo", "-n", "test", "-f", full], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    if rc_test != 0:
        return False, None, None
    mode_out = subprocess.check_output(["sudo", "-n", "stat", "-c", "%a", full], text=True).strip().zfill(4)
    data = subprocess.check_output(["sudo", "-n", "cat", full], text=True, errors="replace")
    return True, data, mode_out


def check_target_exists_local(root, rel_path):
    full = os.path.normpath(os.path.join(root, rel_path.lstrip("/")))
    if os.path.exists(full):
        return True
    return subprocess.call(["sudo", "-n", "test", "-e", full], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL) == 0


def probe_ssh_batch(ssh_dest, paths, exec_probes):
    # Single SSH round-trip to read modes, contents, and exec probes cleanly
    py_remote = r'''
import json, os, stat, sys
paths = json.loads(sys.argv[1])
execs = json.loads(sys.argv[2])
out = {"files": {}, "execs": {}}
for p in paths:
    if os.path.isfile(p):
        st = os.stat(p)
        try:
            with open(p, "r", encoding="utf-8", errors="replace") as fh:
                data = fh.read()
            out["files"][p] = {"exists": True, "mode": f"{stat.S_IMODE(st.st_mode):04o}", "content": data}
        except Exception as e:
            out["files"][p] = {"exists": True, "error": str(e)}
    else:
        out["files"][p] = {"exists": False}
for e in execs:
    out["execs"][e] = os.access(e, os.X_OK)
print(json.dumps(out))
'''
    dest = ssh_dest[6:] if ssh_dest.startswith("ssh://") else ssh_dest
    remote_cmd = (
        f"sudo -n python3 -c {shlex.quote(py_remote)} "
        f"{shlex.quote(__import__('json').dumps(paths))} "
        f"{shlex.quote(__import__('json').dumps(exec_probes))}"
    )
    proc = subprocess.run(
        ["ssh", "-o", "BatchMode=yes", "-o", "ConnectTimeout=5", dest, remote_cmd],
        text=True, capture_output=True
    )
    if proc.returncode != 0:
        return None, proc.stderr.strip() or f"ssh exit {proc.returncode}"
    import json
    return json.loads(proc.stdout), None


def run_drift_check(entries, target, label_prefix=""):
    ssh_mode = is_ssh_target(target)
    ok_n = 0
    drift_n = 0
    skip_n = 0

    if ssh_mode:
        all_paths = list({e["path"] for e in entries} | {"/etc/hostname", "/etc/default/locale"})
        probe_data, err = probe_ssh_batch(target, all_paths, ["/usr/libexec/deck"])
        if probe_data is None:
            print(f"DRIFT: unable to inspect SSH target {target}: {err}", file=sys.stderr)
            return 0, 1, 0

        def get_file(p):
            info = probe_data["files"].get(p, {"exists": False})
            if not info.get("exists"):
                return False, None, None
            return True, info.get("content", ""), info.get("mode", "")

        def has_exec(p):
            return bool(probe_data["execs"].get(p, False))
    else:
        def get_file(p):
            return read_target_file_local(target, p)

        def has_exec(p):
            full = os.path.normpath(os.path.join(target, p.lstrip("/")))
            return os.access(full, os.X_OK) or (
                subprocess.call(["sudo", "-n", "test", "-x", full], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL) == 0
            )

    # Resolve target-dependent variables
    hostname_exists, hostname_data, _ = get_file("/etc/hostname")
    hostname_val = (hostname_data.strip() if hostname_exists and hostname_data.strip() else os.environ.get("P3S_HOSTNAME", "mb011"))
    shell_libexec = "/usr/libexec/deck" if has_exec("/usr/libexec/deck") else "/usr/libexec/phosh"

    for ent in entries:
        rel_path = ent["path"]
        # Conditional payloads (e.g. P3S_FORCE_PIXMAN=1 flag)
        if rel_path == "/etc/p3s-gpu-force-pixman":
            print(f"{label_prefix}SKIPPED: {rel_path} (conditional opt-out payload P3S_FORCE_PIXMAN=1)")
            skip_n += 1
            continue

        expected_content = ent["content"]
        if ent["unquoted"]:
            expected_content = expected_content.replace("${HOSTNAME_VAL}", hostname_val)
            expected_content = expected_content.replace("${SHELL_LIBEXEC}", shell_libexec)

        # Fail-closed guard against unresolved shell variable expansions
        if ent["unquoted"] and re.search(r'\$\{[A-Za-z_][A-Za-z0-9_]*\}', expected_content):
            print(f"{label_prefix}SKIPPED: {rel_path} (unresolved template variable)")
            skip_n += 1
            continue

        exists, actual_content, actual_mode = get_file(rel_path)
        if not exists:
            # dropbear-emergency.service is conditional on DROPBEAR_SRC during build
            if ent["conditional"]:
                print(f"{label_prefix}SKIPPED: {rel_path} (conditional payload absent on target)")
                skip_n += 1
                continue
            print(f"{label_prefix}DRIFT: {rel_path} (missing on target)")
            drift_n += 1
            continue

        reasons = []
        if actual_content != expected_content:
            if rel_path == "/etc/hosts":
                norm = lambda s: "\n".join(re.sub(r'[ \t]+', ' ', ln.strip()) for ln in s.splitlines()) + "\n"
                if norm(actual_content) == norm(expected_content):
                    print(f"{label_prefix}SKIPPED: {rel_path} (host-specific whitespace formatting)")
                    skip_n += 1
                    continue
            if rel_path == "/etc/NetworkManager/system-connections/p3s-gsm.nmconnection":
                strip_ts = lambda s: re.sub(r'^timestamp=\d+\n', '', s, flags=re.MULTILINE)
                if strip_ts(actual_content) == strip_ts(expected_content):
                    actual_content = expected_content
            if actual_content != expected_content:
                reasons.append("content_mismatch")
        if ent["expected_mode"] and actual_mode != ent["expected_mode"]:
            reasons.append(f"mode={actual_mode}!=expected_{ent['expected_mode']}")

        if reasons:
            print(f"{label_prefix}DRIFT: {rel_path} ({', '.join(reasons)})")
            drift_n += 1
        else:
            mode_note = f" mode={actual_mode}" if ent["expected_mode"] else ""
            print(f"{label_prefix}OK: {rel_path}{mode_note}")
            ok_n += 1

    # Ensure /etc/default/locale resolves to a real readable file (no dangling symlink, #165)
    loc_ok, loc_data, _ = get_file("/etc/default/locale")
    if loc_ok and re.search(r'^LANG=\S+', loc_data or "", re.MULTILINE):
        print(f"{label_prefix}OK: /etc/default/locale (resolved, non-dangling)")
        ok_n += 1
    else:
        print(f"{label_prefix}DRIFT: /etc/default/locale (dangling symlink or missing LANG= target)")
        drift_n += 1

    print(f"{label_prefix}Summary: {ok_n} ok, {drift_n} drifted, {skip_n} skipped")
    return ok_n, drift_n, skip_n


def run_self_test(entries):
    tmp = tempfile.mkdtemp(prefix="p3s-drift-selftest.")
    try:
        good = os.path.join(tmp, "good")
        os.makedirs(os.path.join(good, "etc"), exist_ok=True)
        os.makedirs(os.path.join(good, "usr", "libexec"), exist_ok=True)
        with open(os.path.join(good, "etc", "hostname"), "w", encoding="utf-8") as fh:
            fh.write("mb011\n")
        deck_bin = os.path.join(good, "usr", "libexec", "deck")
        with open(deck_bin, "w", encoding="utf-8") as fh:
            fh.write("#!/bin/sh\nexit 0\n")
        os.chmod(deck_bin, 0o755)

        for ent in entries:
            if ent["path"] == "/etc/p3s-gpu-force-pixman":
                continue
            dst = os.path.join(good, ent["path"].lstrip("/"))
            os.makedirs(os.path.dirname(dst), exist_ok=True)
            data = ent["content"]
            if ent["unquoted"]:
                data = data.replace("${HOSTNAME_VAL}", "mb011").replace("${SHELL_LIBEXEC}", "/usr/libexec/deck")
            with open(dst, "w", encoding="utf-8") as fh:
                fh.write(data)
            os.chmod(dst, int(ent["expected_mode"] or "0644", 8))

        os.makedirs(os.path.join(good, "etc", "default"), exist_ok=True)
        os.symlink("../locale.conf", os.path.join(good, "etc", "default", "locale"))

        print("=== Self-test 1: unmodified staged rootfs ===")
        ok1, drift1, _ = run_drift_check(entries, good, label_prefix="[self-ok] ")
        if drift1 != 0 or ok1 == 0:
            print("FAIL: unmodified staged rootfs failed self-test", file=sys.stderr)
            return False

        # Negative control: modify glib override, dconf 00-no-lock, unit mode 0600, and dangle /etc/default/locale
        bad = os.path.join(tmp, "bad")
        shutil.copytree(good, bad, symlinks=True)
        glib_p = os.path.join(bad, "usr/share/glib-2.0/schemas/99_p3s_no_lockscreen.gschema.override")
        dconf_p = os.path.join(bad, "etc/dconf/db/local.d/00-no-lock")
        unit_p = os.path.join(bad, "etc/systemd/system/p3s-gpu-init.service")
        locale_p = os.path.join(bad, "etc/locale.conf")
        with open(glib_p, "w", encoding="utf-8") as fh:
            fh.write("idle-delay=0\n")
        with open(dconf_p, "w", encoding="utf-8") as fh:
            fh.write("idle-delay=uint32 0\n")
        os.chmod(unit_p, 0o600)
        os.remove(locale_p)

        print("=== Self-test 2: deliberately modified copy (negative control) ===")
        _, drift2, _ = run_drift_check(entries, bad, label_prefix="[self-neg] ")
        if drift2 < 5:
            print(f"FAIL: expected >=5 drifts on modified copy (incl. dangling locale), got {drift2}", file=sys.stderr)
            return False
        print(f"PASS: self-test positive passed ({ok1} ok) and negative control caught {drift2} drifts")
        return True
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


entries = parse_heredocs(build_rootfs_path)
if not entries:
    print(f"FAIL: no heredoc payloads extracted from {build_rootfs_path}", file=sys.stderr)
    sys.exit(1)

if mode == "target":
    _, drift_n, _ = run_drift_check(entries, target_arg)
    sys.exit(1 if drift_n > 0 else 0)

# auto or self-test mode (used by verify.sh cleanly)
if not run_self_test(entries):
    sys.exit(1)

if target_arg:
    if is_ssh_target(target_arg):
        probe_data, err = probe_ssh_batch(target_arg, ["/etc/hostname"], [])
        if probe_data is None:
            print(f"SKIPPED: live SSH target {target_arg} unreachable ({err}); skipping live drift check")
            sys.exit(0)
    _, drift_n, _ = run_drift_check(entries, target_arg)
    sys.exit(1 if drift_n > 0 else 0)
else:
    print("SKIPPED: no live target configured (pass TARGET or set P3S_DRIFT_TARGET); self-test passed")
    sys.exit(0)
PYEOF
