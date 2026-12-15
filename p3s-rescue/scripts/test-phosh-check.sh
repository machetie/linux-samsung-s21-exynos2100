#!/bin/sh
# SPDX-License-Identifier: GPL-2.0
#
# Host-side regression test for p3s-phosh-check (#160):
#   - Extracts the p3s-phosh-check heredoc from build-rootfs.sh
#   - Proves shell=running when /proc/<pid>/exe matches keel/deck/rudder even
#     when static units (deck.service, mobi.phosh.Shell.service) report inactive
#   - Proves greetd status and clearly labelled unit_state_supplementary output
#   - Proves shell=down negative controls (all absent, and partial stack)
#   - Verifies verify-rootfs.sh checks image p3s-phosh-check against recipe
#
# Usage:
#   p3s-rescue/scripts/test-phosh-check.sh [--build-rootfs PATH] [--verify-rootfs PATH]

set -eu

SCRIPT_DIR=$(cd -- "$(dirname -- "$0")" && pwd)
BUILD_ROOTFS="${P3S_BUILD_ROOTFS:-${SCRIPT_DIR}/build-rootfs.sh}"
VERIFY_ROOTFS="${P3S_VERIFY_ROOTFS:-${SCRIPT_DIR}/verify-rootfs.sh}"

while [ "$#" -gt 0 ]; do
    case "$1" in
        --build-rootfs)  BUILD_ROOTFS="$2"; shift 2 ;;
        --verify-rootfs) VERIFY_ROOTFS="$2"; shift 2 ;;
        -h|--help)
            sed -n '2,15p' "$0"
            exit 0
            ;;
        *)
            echo "test-phosh-check.sh: unknown argument: $1" >&2
            exit 2
            ;;
    esac
done

PASS=0
FAIL=0

ok()  { printf 'PASS: %s\n' "$*"; PASS=$((PASS + 1)); }
bad() { printf 'FAIL: %s\n' "$*" >&2; FAIL=$((FAIL + 1)); }

WORK=$(mktemp -d)
cleanup() {
    chmod 0700 "${WORK}/run_unreadable" 2>/dev/null || true
    rm -rf "${WORK}"
}
trap cleanup EXIT INT TERM

CHECK_SCRIPT="${WORK}/p3s-phosh-check"
awk '
    !cap && /usr\/local\/bin\/p3s-phosh-check/ && /<<.?EOF.?/ { cap=1; next }
    cap && /^EOF$/ { exit }
    cap { print }
' "${BUILD_ROOTFS}" > "${CHECK_SCRIPT}"

if [ -s "${CHECK_SCRIPT}" ] && sh -n "${CHECK_SCRIPT}" 2>/dev/null; then
    ok "extracted valid p3s-phosh-check heredoc from ${BUILD_ROOTFS##*/}"
else
    bad "failed to extract valid p3s-phosh-check heredoc from ${BUILD_ROOTFS}"
    printf 'Summary: %d passed, %d failed\n' "${PASS}" "${FAIL}"
    exit 1
fi

MOCK_ROOT="${WORK}/root"
MOCK_BIN="${WORK}/bin"
MOCK_DRI="${WORK}/dri"
MOCK_RUN="${WORK}/run"
MOCK_FB="${WORK}/fb_blank"
mkdir -p \
    "${MOCK_ROOT}/usr/bin" \
    "${MOCK_ROOT}/usr/libexec" \
    "${MOCK_BIN}" \
    "${MOCK_DRI}" \
    "${MOCK_RUN}"

cat > "${MOCK_ROOT}/usr/bin/keel" <<'EOF'
#!/bin/sh
exit 0
EOF
cat > "${MOCK_ROOT}/usr/libexec/deck" <<'EOF'
#!/bin/sh
exit 0
EOF
cat > "${MOCK_ROOT}/usr/bin/rudder" <<'EOF'
#!/bin/sh
exit 0
EOF
cat > "${MOCK_ROOT}/usr/bin/other" <<'EOF'
#!/bin/sh
exit 0
EOF
chmod 0755 \
    "${MOCK_ROOT}/usr/bin/keel" \
    "${MOCK_ROOT}/usr/libexec/deck" \
    "${MOCK_ROOT}/usr/bin/rudder" \
    "${MOCK_ROOT}/usr/bin/other"
printf '0\n' > "${MOCK_FB}"

# Mock systemctl: greetd is active, static user units are inactive (real #160 state).
cat > "${MOCK_BIN}/systemctl" <<'EOF'
#!/bin/sh
case "$*" in
    *"greetd.service"*)
        printf 'active\n'
        exit 0
        ;;
    *"is-active"*)
        printf 'inactive\n'
        exit 3
        ;;
esac
printf 'unknown\n'
exit 1
EOF
chmod 0755 "${MOCK_BIN}/systemctl"

# Minimal harmless stubs so host diagnostics never stall on unrelated tools.
cat > "${MOCK_BIN}/pgrep" <<'EOF'
#!/bin/sh
exit 1
EOF
cat > "${MOCK_BIN}/journalctl" <<'EOF'
#!/bin/sh
exit 0
EOF
chmod 0755 "${MOCK_BIN}/pgrep" "${MOCK_BIN}/journalctl"

run_probe() {
    proc_dir="$1"
    run_user_dir="${2:-${MOCK_RUN}}"
    PATH="${MOCK_BIN}:${PATH}" \
    P3S_PROC_DIR="${proc_dir}" \
    P3S_SYSTEMCTL_CMD="${MOCK_BIN}/systemctl" \
    P3S_PGREP_CMD="${MOCK_BIN}/pgrep" \
    P3S_JOURNALCTL_CMD="${MOCK_BIN}/journalctl" \
    P3S_DRI_DIR="${MOCK_DRI}" \
    P3S_FB_BLANK="${MOCK_FB}" \
    P3S_RUN_USER_DIR="${run_user_dir}" \
    P3S_EXPECTED_KEEL="${MOCK_ROOT}/usr/bin/keel" \
    P3S_EXPECTED_DECK="${MOCK_ROOT}/usr/libexec/deck" \
    P3S_EXPECTED_RUDDER="${MOCK_ROOT}/usr/bin/rudder" \
    sh "${CHECK_SCRIPT}" 2>&1
}

# 1. Positive control: all 3 /proc/<pid>/exe running while static user units are inactive.
PROC_RUN="${WORK}/proc_running"
mkdir -p "${PROC_RUN}/101" "${PROC_RUN}/102" "${PROC_RUN}/103"
ln -s "${MOCK_ROOT}/usr/bin/keel" "${PROC_RUN}/101/exe"
ln -s "${MOCK_ROOT}/usr/libexec/deck" "${PROC_RUN}/102/exe"
ln -s "${MOCK_ROOT}/usr/bin/rudder" "${PROC_RUN}/103/exe"
printf 'WAYLAND_DISPLAY=wayland-0\nWLR_RENDERER=gles2\n' | tr '\n' '\0' > "${PROC_RUN}/101/environ"
printf '/usr/libexec/deck\0--unlocked\0' > "${PROC_RUN}/102/cmdline"

OUT_RUN=$(run_probe "${PROC_RUN}") || true
if printf '%s\n' "${OUT_RUN}" | grep -qx 'shell=running' \
   && ! printf '%s\n' "${OUT_RUN}" | grep -qx 'shell=down' \
   && printf '%s\n' "${OUT_RUN}" | grep -qx 'greetd=active' \
   && printf '%s\n' "${OUT_RUN}" | grep -q '^unit_state_supplementary (static, not activated by this session): .*deck\.service=inactive.*mobi\.phosh\.Shell\.service=inactive' \
   && printf '%s\n' "${OUT_RUN}" | grep -q 'usr_procs: keel=101(' \
   && printf '%s\n' "${OUT_RUN}" | grep -q 'deck=102(' \
   && printf '%s\n' "${OUT_RUN}" | grep -q 'rudder=103('; then
    ok "running /proc/*/exe reports shell=running, greetd=active, and supplementary static units"
else
    bad "running /proc/*/exe probe mismatch: ${OUT_RUN}"
fi

# 2. Negative control 1: shell processes absent -> must report shell=down.
PROC_DOWN="${WORK}/proc_down"
mkdir -p "${PROC_DOWN}/201"
ln -s "${MOCK_ROOT}/usr/bin/other" "${PROC_DOWN}/201/exe"

OUT_DOWN=$(run_probe "${PROC_DOWN}") || true
if printf '%s\n' "${OUT_DOWN}" | grep -qx 'shell=down' \
   && ! printf '%s\n' "${OUT_DOWN}" | grep -qx 'shell=running' \
   && printf '%s\n' "${OUT_DOWN}" | grep -qx 'greetd=active' \
   && printf '%s\n' "${OUT_DOWN}" | grep -q 'usr_procs_missing:.*keel!=' \
   && printf '%s\n' "${OUT_DOWN}" | grep -q 'deck!=' \
   && printf '%s\n' "${OUT_DOWN}" | grep -q 'rudder!='; then
    ok "absent shell processes report shell=down with missing keels/deck/rudder diagnostics"
else
    bad "absent shell negative control failed: ${OUT_DOWN}"
fi

# 3. Negative control 2: partial stack (keel + deck present, rudder absent) -> shell=down.
PROC_PART="${WORK}/proc_partial"
mkdir -p "${PROC_PART}/301" "${PROC_PART}/302"
ln -s "${MOCK_ROOT}/usr/bin/keel" "${PROC_PART}/301/exe"
ln -s "${MOCK_ROOT}/usr/libexec/deck" "${PROC_PART}/302/exe"

OUT_PART=$(run_probe "${PROC_PART}") || true
if printf '%s\n' "${OUT_PART}" | grep -qx 'shell=down' \
   && ! printf '%s\n' "${OUT_PART}" | grep -qx 'shell=running' \
   && printf '%s\n' "${OUT_PART}" | grep -q 'usr_procs_missing: rudder!=' \
   && ! printf '%s\n' "${OUT_PART}" | grep -q 'keel!=' \
   && ! printf '%s\n' "${OUT_PART}" | grep -q 'deck!='; then
    ok "partial stack (missing rudder) reports shell=down and names rudder"
else
    bad "partial stack negative control failed: ${OUT_PART}"
fi

# 4. Negative control 3: unreadable P3S_RUN_USER_DIR must report permission denied, not "none under".
MOCK_RUN_UNREADABLE="${WORK}/run_unreadable"
mkdir -p "${MOCK_RUN_UNREADABLE}"
chmod 000 "${MOCK_RUN_UNREADABLE}"
OUT_UNREADABLE=$(run_probe "${PROC_RUN}" "${MOCK_RUN_UNREADABLE}") || true
if printf '%s\n' "${OUT_UNREADABLE}" | grep -qx "wayland socket: ${MOCK_RUN_UNREADABLE} not readable (permission denied)" \
   && ! printf '%s\n' "${OUT_UNREADABLE}" | grep -q 'none under'; then
    ok "unreadable P3S_RUN_USER_DIR reports permission denied instead of none under"
else
    bad "unreadable P3S_RUN_USER_DIR negative control failed: ${OUT_UNREADABLE}"
fi

# 5. Ensure verify-rootfs.sh validates built image p3s-phosh-check matches build-rootfs.sh.
if [ -r "${VERIFY_ROOTFS}" ] \
   && grep -q 'p3s-phosh-check in rootfs matches build-rootfs.sh' "${VERIFY_ROOTFS}" \
   && grep -q 'sudo -n cmp -s "\${CHECK_EXPECTED}" "\${MNT}/usr/local/bin/p3s-phosh-check"' "${VERIFY_ROOTFS}"; then
    ok "verify-rootfs.sh verifies image p3s-phosh-check payload matches build-rootfs.sh"
else
    bad "verify-rootfs.sh missing p3s-phosh-check recipe match check"
fi

printf 'Summary: %d passed, %d failed\n' "${PASS}" "${FAIL}"
[ "${FAIL}" -eq 0 ]
