#!/bin/sh
# SPDX-License-Identifier: GPL-2.0
#
# Host-side regression test for dropbear-emergency rootfs provisioning (#162):
#   - Checks build-rootfs.sh creates /etc/dropbear (0700), adds ExecStartPre to
#     dropbear-emergency.service, and pre-generates ed25519/ecdsa/rsa host keys (0600)
#   - Checks verify-rootfs.sh validates /etc/dropbear (0700), ExecStartPre, and
#     validates dropbear_ed25519_host_key (and ecdsa/rsa) with dropbearkey -y
#   - Builds tiny staged ext4 images (when mkfs.ext4, sudo -n, and dropbearkey are
#     available) to verify positive pass and negative controls (missing /etc/dropbear
#     and corrupt host key fail verify-rootfs.sh)
#
# Usage:
#   p3s-rescue/scripts/test-dropbear-emergency.sh [--build-rootfs PATH] [--verify-rootfs PATH]

set -eu
PATH="/usr/sbin:/sbin:${PATH}"

SCRIPT_DIR=$(cd -- "$(dirname -- "$0")" && pwd)
# shellcheck source=p3s-data-root.sh
. "${SCRIPT_DIR}/p3s-data-root.sh"
BUILD_ROOTFS="${P3S_BUILD_ROOTFS:-${SCRIPT_DIR}/build-rootfs.sh}"
VERIFY_ROOTFS="${P3S_VERIFY_ROOTFS:-${SCRIPT_DIR}/verify-rootfs.sh}"

while [ "$#" -gt 0 ]; do
    case "$1" in
        --build-rootfs)  BUILD_ROOTFS="$2"; shift 2 ;;
        --verify-rootfs) VERIFY_ROOTFS="$2"; shift 2 ;;
        -h|--help)
            sed -n '2,16p' "$0"
            exit 0
            ;;
        *)
            echo "test-dropbear-emergency.sh: unknown argument: $1" >&2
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
    sudo -n rm -rf "${WORK}" 2>/dev/null || rm -rf "${WORK}"
}
trap cleanup EXIT INT TERM

# 1. Static recipe assertions in build-rootfs.sh & verify-rootfs.sh
if [ -r "${BUILD_ROOTFS}" ] \
   && grep -q 'mkdir -p "\${MNT}/etc/dropbear"' "${BUILD_ROOTFS}" \
   && grep -q 'chmod 0700 "\${MNT}/etc/dropbear"' "${BUILD_ROOTFS}" \
   && grep -q '^ExecStartPre=/bin/mkdir -p -m 0700 /etc/dropbear$' "${BUILD_ROOTFS}" \
   && grep -q 'for ktype in ed25519 ecdsa rsa;' "${BUILD_ROOTFS}" \
   && grep -q 'run_dropbearkey -t "\${ktype}"' "${BUILD_ROOTFS}" \
   && grep -q 'chmod 0600 "\${kpath}"' "${BUILD_ROOTFS}"; then
    ok "build-rootfs.sh provisions /etc/dropbear (0700), ExecStartPre, and ed25519/ecdsa/rsa keys (0600)"
else
    bad "build-rootfs.sh missing /etc/dropbear, ExecStartPre, or host-key generation (#162)"
fi

if [ -r "${VERIFY_ROOTFS}" ] \
   && grep -qF '/etc/dropbear exists with mode 0700 (#162)' "${VERIFY_ROOTFS}" \
   && grep -qF 'dropbear-emergency.service (ExecStartPre) and pre-generated host keys' "${VERIFY_ROOTFS}" \
   && grep -q 'dropbearkey' "${VERIFY_ROOTFS}" \
   && grep -q -- '-y -f' "${VERIFY_ROOTFS}"; then
    ok "verify-rootfs.sh checks /etc/dropbear (0700), ExecStartPre, and dropbearkey -y"
else
    bad "verify-rootfs.sh missing /etc/dropbear (0700) or dropbearkey -y check (#162)"
fi

# 2. Staged image positive + negative controls via real verify-rootfs.sh
find_dropbearkey() {
    if [ -n "${P3S_DROPBEARKEY:-}" ] && [ -x "${P3S_DROPBEARKEY}" ]; then
        printf '%s\n' "${P3S_DROPBEARKEY}"
        return 0
    fi
    for sd in /var/tmp/p3s/build-out "$(p3s_mb011_path "build")" /tmp/p3s-*; do
        [ -d "${sd}" ] || continue
        if [ -x "${sd}/work/root/usr/bin/dropbearkey" ]; then
            printf '%s\n' "${sd}/work/root/usr/bin/dropbearkey"
            return 0
        fi
    done
    command -v dropbearkey 2>/dev/null || true
}

DROPBEARKEY_BIN=$(find_dropbearkey)
if [ -n "${DROPBEARKEY_BIN}" ] && [ -x "${DROPBEARKEY_BIN}" ] \
   && command -v mkfs.ext4 >/dev/null 2>&1 \
   && sudo -n true >/dev/null 2>&1; then
    run_dk() {
        if [ "$(uname -m)" != "aarch64" ] && file -b "${DROPBEARKEY_BIN}" 2>/dev/null | grep -qi 'aarch64'; then
            qemu-aarch64 "${DROPBEARKEY_BIN}" "$@"
        else
            "${DROPBEARKEY_BIN}" "$@"
        fi
    }

    STAGE_OK="${WORK}/stage_ok"
    mkdir -p \
        "${STAGE_OK}/usr/sbin" \
        "${STAGE_OK}/etc/systemd/system/multi-user.target.wants" \
        "${STAGE_OK}/etc/systemd/system/sysinit.target.wants" \
        "${STAGE_OK}/etc/dropbear"
    printf '#!/bin/sh\nexit 0\n' > "${STAGE_OK}/usr/sbin/dropbear-static"
    chmod 0755 "${STAGE_OK}/usr/sbin/dropbear-static"
    cat > "${STAGE_OK}/etc/systemd/system/dropbear-emergency.service" <<'EOF'
[Unit]
Description=Emergency Dropbear SSH Server
After=p3s-gadget.service network.target
Before=ssh.service

[Service]
Type=forking
ExecStartPre=/bin/mkdir -p -m 0700 /etc/dropbear
ExecStart=/usr/sbin/dropbear-static -R -E -b /etc/issue -p 2222
Restart=always

[Install]
WantedBy=multi-user.target sysinit.target
EOF
    ln -sf /etc/systemd/system/dropbear-emergency.service "${STAGE_OK}/etc/systemd/system/multi-user.target.wants/dropbear-emergency.service"
    ln -sf /etc/systemd/system/dropbear-emergency.service "${STAGE_OK}/etc/systemd/system/sysinit.target.wants/dropbear-emergency.service"
    for kt in ed25519 ecdsa rsa; do
        run_dk -t "${kt}" -f "${STAGE_OK}/etc/dropbear/dropbear_${kt}_host_key" >/dev/null 2>&1
        chmod 0600 "${STAGE_OK}/etc/dropbear/dropbear_${kt}_host_key"
    done
    chmod 0700 "${STAGE_OK}/etc/dropbear"

    AUTH_DUMMY="${WORK}/authkeys"
    printf 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAI test@p3s\n' > "${AUTH_DUMMY}"

    IMG_OK="${WORK}/ok.img"
    truncate -s 8M "${IMG_OK}"
    sudo -n mkfs.ext4 -F -L p3s-root -b 4096 -d "${STAGE_OK}" "${IMG_OK}" >/dev/null 2>&1
    OUT_OK=$(P3S_AUTHORIZED_KEYS="${AUTH_DUMMY}" P3S_DROPBEARKEY="${DROPBEARKEY_BIN}" bash "${VERIFY_ROOTFS}" "${IMG_OK}" 2>&1 || true)
    if printf '%s\n' "${OUT_OK}" | grep -qF 'PASS: /etc/dropbear exists with mode 0700 (#162)' \
       && printf '%s\n' "${OUT_OK}" | grep -qF 'PASS: dropbear-emergency.service (ExecStartPre) and pre-generated host keys'; then
        ok "staged ext4 image with /etc/dropbear (0700) + keys passes dropbear verify-rootfs checks"
    else
        bad "staged positive ext4 image failed dropbear verify-rootfs checks: $(printf '%s\n' "${OUT_OK}" | grep -E 'dropbear|FAIL:')"
    fi

    # Negative control 1: staged image without /etc/dropbear must fail
    STAGE_NO_DIR="${WORK}/stage_no_dir"
    cp -a "${STAGE_OK}" "${STAGE_NO_DIR}"
    rm -rf "${STAGE_NO_DIR}/etc/dropbear"
    IMG_NO_DIR="${WORK}/nodir.img"
    truncate -s 8M "${IMG_NO_DIR}"
    sudo -n mkfs.ext4 -F -L p3s-root -b 4096 -d "${STAGE_NO_DIR}" "${IMG_NO_DIR}" >/dev/null 2>&1
    if P3S_AUTHORIZED_KEYS="${AUTH_DUMMY}" P3S_DROPBEARKEY="${DROPBEARKEY_BIN}" bash "${VERIFY_ROOTFS}" "${IMG_NO_DIR}" > "${WORK}/nodir.out" 2>&1; then
        bad "negative control image without /etc/dropbear unexpectedly passed verify-rootfs.sh"
    elif grep -qF 'FAIL: /etc/dropbear missing or wrong mode (expected 0700) (#162)' "${WORK}/nodir.out" \
       && grep -qF 'FAIL: dropbear-emergency.service, ExecStartPre, or pre-generated Dropbear host keys invalid/missing (#162)' "${WORK}/nodir.out"; then
        ok "negative control image without /etc/dropbear fails verify-rootfs.sh (#162)"
    else
        bad "negative control image without /etc/dropbear lacked expected FAIL lines"
    fi

    # Negative control 2: corrupt ed25519 host key must fail dropbearkey -y check
    STAGE_BAD_KEY="${WORK}/stage_bad_key"
    cp -a "${STAGE_OK}" "${STAGE_BAD_KEY}"
    printf 'not-a-valid-dropbear-key\n' > "${STAGE_BAD_KEY}/etc/dropbear/dropbear_ed25519_host_key"
    chmod 0600 "${STAGE_BAD_KEY}/etc/dropbear/dropbear_ed25519_host_key"
    IMG_BAD_KEY="${WORK}/badkey.img"
    truncate -s 8M "${IMG_BAD_KEY}"
    sudo -n mkfs.ext4 -F -L p3s-root -b 4096 -d "${STAGE_BAD_KEY}" "${IMG_BAD_KEY}" >/dev/null 2>&1
    if P3S_AUTHORIZED_KEYS="${AUTH_DUMMY}" P3S_DROPBEARKEY="${DROPBEARKEY_BIN}" bash "${VERIFY_ROOTFS}" "${IMG_BAD_KEY}" > "${WORK}/badkey.out" 2>&1; then
        bad "negative control image with corrupt host key unexpectedly passed verify-rootfs.sh"
    elif grep -qF 'PASS: /etc/dropbear exists with mode 0700 (#162)' "${WORK}/badkey.out" \
       && grep -qF 'FAIL: dropbear-emergency.service, ExecStartPre, or pre-generated Dropbear host keys invalid/missing (#162)' "${WORK}/badkey.out"; then
        ok "negative control image with corrupt ed25519 key fails verify-rootfs.sh (#162)"
    else
        bad "negative control image with corrupt host key lacked expected FAIL line"
    fi
else
    ok "skipped staged ext4 image negative control (mkfs.ext4, sudo -n, or dropbearkey unavailable on host)"
fi

printf 'Summary: %d passed, %d failed\n' "${PASS}" "${FAIL}"
[ "${FAIL}" -eq 0 ]
