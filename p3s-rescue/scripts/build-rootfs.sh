#!/bin/bash
# SPDX-License-Identifier: GPL-2.0
#
# Build a bootable arm64 Debian (trixie) rootfs with Phosh for Samsung Galaxy
# S21 Ultra 5G (SM-G998B, p3s).
#
# Creates an ext4 filesystem image with label 'p3s-root' (default 6 GiB) containing:
#   - systemd, udev, openssh-server, sudo, ca-certificates
#   - Phosh, phoc, squeekboard, gnome-session, fonts
#   - Mesa, libinput, grim
#   - NetworkManager, wpasupplicant, iw, wireless-regdb, bluez, systemd-timesyncd
#   - User 'rescue' (uid 1000) autologin via greetd, NO lock screen, NO PIN
#   - Passwordless sudo for 'rescue' (0440 in /etc/sudoers.d/90-rescue)
#   - Stable host SSH keys, key-only SSH login with operator public key
#   - Persistent USB gadget network (NCM 172.16.42.2, RNDIS 192.168.62.1)
#   - /usr/sbin/p3s-flash-boot, p3s-reboot-recovery, p3s-find-userdata, p3s-ufs-stress
#
# Output:
#   ${OUTDIR}/p3s-root.img (ext4, label p3s-root, default size 6 GiB)

set -euo pipefail
umask 0022
export PATH="/usr/sbin:/sbin:/usr/bin:/bin:${PATH}"

SCRIPT_DIR=$(cd -- "$(dirname -- "$0")" && pwd)
RESCUE_DIR=$(cd -- "${SCRIPT_DIR}/.." && pwd)

# shellcheck source=p3s-data-root.sh
. "${SCRIPT_DIR}/p3s-data-root.sh"

OUTDIR="${P3S_ROOTFS_OUTDIR:-$(p3s_mb011_path "build")}"
IMAGE_SIZE_G="${P3S_ROOTFS_SIZE_G:-6}"
IMAGE_NAME="${P3S_ROOTFS_IMAGE_NAME:-p3s-root.img}"
SUITE="${P3S_DEBIAN_SUITE:-trixie}"
MIRROR="${P3S_DEBIAN_MIRROR:-http://deb.debian.org/debian}"
DEFAULT_OMNIPHA="${P3S_DEFAULT_OMNIPHA:-1}"
OMNIPHA_DEBS_DIR="${P3S_OMNIPHA_DEBS_DIR:-$(p3s_mb011_path "build/omnipha-debs")}"
FORCE_PIXMAN="${P3S_FORCE_PIXMAN:-0}"

# shellcheck source=p3s-resolve-authkeys.sh
. "${SCRIPT_DIR}/p3s-resolve-authkeys.sh"
p3s_resolve_authkeys || exit 1
echo "Operator SSH key source: ${AUTHKEYS}"

mkdir -p "${OUTDIR}"
IMAGE="${OUTDIR}/${IMAGE_NAME}"
LOG="${OUTDIR}/build-rootfs.log"
: > "${LOG}"

step() {
    echo "=== $(date -u +%Y-%m-%dT%H:%M:%SZ) :: $*" | tee -a "${LOG}"
}

step "Checking host dependencies"
HOST_ARCH=$(uname -m)
REQ_CMDS="mmdebstrap truncate mkfs.ext4 e2fsck e2label"
if [ "${HOST_ARCH}" != "aarch64" ]; then
    REQ_CMDS="${REQ_CMDS} qemu-aarch64"
fi
for cmd in ${REQ_CMDS}; do
    if ! command -v "$cmd" >/dev/null 2>&1; then
        echo "ERROR: missing required command: $cmd" >&2
        exit 1
    fi
done
if ! sudo -n true 2>/dev/null; then
    echo "ERROR: passwordless sudo (sudo -n) is required for loop mount and mmdebstrap" >&2
    exit 1
fi
OMNIPHA_DEB_FILES=()
if [ "${DEFAULT_OMNIPHA}" = "1" ]; then
    for deb_pkg in keel rudder rudder-common deck deck-common deck-mobile-tweaks deck-plugins; do
        deb_match=$(find "${OMNIPHA_DEBS_DIR}" -maxdepth 1 -type f -name "${deb_pkg}_*.deb" ! -name '*-dbgsym_*.deb' 2>/dev/null | sort -V | tail -n1 || true)
        if [ -z "${deb_match}" ] || [ ! -r "${deb_match}" ]; then
            echo "ERROR: missing required Omnipha .deb for '${deb_pkg}' in ${OMNIPHA_DEBS_DIR} (set P3S_DEFAULT_OMNIPHA=0 for stock Debian)" >&2
            exit 1
        fi
        OMNIPHA_DEB_FILES+=("${deb_match}")
    done
    while IFS= read -r deb_extra; do
        [ -n "${deb_extra}" ] && [ -r "${deb_extra}" ] && OMNIPHA_DEB_FILES+=("${deb_extra}")
    done < <(find "${OMNIPHA_DEBS_DIR}" -maxdepth 1 -type f -name 'libdeck-*.deb' ! -name '*-dbgsym_*.deb' ! -name '*-dev_*.deb' 2>/dev/null | sort -V || true)
fi

if [ "${REUSE_BOOTSTRAP:-0}" = "1" ] && [ -f "${IMAGE}" ]; then
    step "Reusing existing bootstrap image at ${IMAGE}"
else
    step "Creating empty ${IMAGE_SIZE_G}G ext4 image at ${IMAGE}"
    rm -f "${IMAGE}"
    truncate -s "${IMAGE_SIZE_G}G" "${IMAGE}"
    mkfs.ext4 -F -L "p3s-root" -b 4096 -m 1 "${IMAGE}" >> "${LOG}" 2>&1
fi

STAGING_MODE=0
MNT=$(mktemp -d /tmp/p3s-rootfs-mnt.XXXXXX)
cleanup() {
    step "Cleaning up temporary mount"
    set +e
    for sub in dev sys proc; do
        if mountpoint -q "${MNT}/${sub}"; then
            sudo -n umount -R "${MNT}/${sub}" >> "${LOG}" 2>&1 || true
        fi
    done
    if mountpoint -q "${MNT}"; then
        sudo -n umount -R "${MNT}" >> "${LOG}" 2>&1 || true
    fi
    if [ "${STAGING_MODE}" = "1" ]; then
        sudo -n rm -rf "${MNT}" >> "${LOG}" 2>&1 || rm -rf "${MNT}"
    else
        rm -rf "${MNT}"
    fi
}
trap cleanup EXIT

step "Mounting image on ${MNT}"
if ! sudo -n mount -o loop "${IMAGE}" "${MNT}" >> "${LOG}" 2>&1; then
    if [ "${REUSE_BOOTSTRAP:-0}" = "1" ]; then
        echo "ERROR: loop mount failed and REUSE_BOOTSTRAP=1 requires loop device support" >&2
        exit 1
    fi
    rmdir "${MNT}"
    rm -f "${IMAGE}"
    STAGING_MODE=1
    MNT=$(mktemp -d "${OUTDIR}/.p3s-rootfs-stage.XXXXXX")
    step "Loop mount unavailable; staging rootfs in ${MNT} for mkfs.ext4 -d"
fi

if [ "${REUSE_BOOTSTRAP:-0}" = "1" ] && [ -f "${MNT}/etc/debian_version" ]; then
    step "Debian base already present (suite $(cat "${MNT}/etc/debian_version" 2>/dev/null || true)), skipping mmdebstrap"
else
    step "Bootstrapping Debian ${SUITE} (arm64) with mmdebstrap"
    PACKAGES=(
        # Base system
        systemd systemd-sysv udev dbus-broker dconf-cli
        sudo openssh-server ca-certificates curl nano less procps psmisc iproute2 e2fsprogs python3 libglib2.0-bin
        # Display & Phosh / Omnipha runtime deps
        phosh phoc squeekboard phosh-mobile-tweaks gnome-session-bin gnome-settings-daemon greetd librsvg2-common gnome-backgrounds
        libgstreamer1.0-0 libgstreamer-plugins-base1.0-0 xdg-desktop-portal-phosh
        # Minimal GTK4/libadwaita apps
        gnome-console nautilus epiphany-browser phosh-mobile-settings gnome-control-center gnome-text-editor gnome-calculator gnome-clocks
        # Mesa & GPU & Input
        libgl1-mesa-dri libegl-mesa0 libgles2 mesa-utils mesa-utils-bin glmark2-es2-wayland libinput-bin libinput-tools grim wlr-randr
        # Networking, Cellular, Wi-Fi, Bluetooth & Time
        network-manager modemmanager python3-gi gir1.2-glib-2.0 wpasupplicant iw wireless-regdb firmware-brcm80211 firmware-mediatek bluez rfkill systemd-timesyncd
        # Fonts
        fonts-dejavu-core fonts-lato
    )
    PKG_LIST=$(IFS=,; echo "${PACKAGES[*]}")

    sudo -n mmdebstrap \
        --mode=sudo \
        --architectures=arm64 \
        --variant=minbase \
        --components="main,non-free-firmware" \
        --include="${PKG_LIST}" \
        "${SUITE}" "${MNT}" "${MIRROR}" >> "${LOG}" 2>&1
fi

step "Customizing rootfs (users, sudo, ssh, greetd, phosh, gadget)"

# 1. Hostname & hosts
HOSTNAME_VAL="${P3S_HOSTNAME:-mb011}"
echo "${HOSTNAME_VAL}" | sudo -n tee "${MNT}/etc/hostname" > /dev/null
sudo -n tee "${MNT}/etc/hosts" > /dev/null <<EOF
127.0.0.1   localhost
127.0.1.1   ${HOSTNAME_VAL}
::1         localhost ip6-localhost ip6-loopback
EOF

# 1b. Static system locale (/etc/default/locale -> ../locale.conf in Debian trixie, #165)
sudo -n mkdir -p "${MNT}/etc/default"
sudo -n tee "${MNT}/etc/locale.conf" > /dev/null <<'EOF'
LANG=C.UTF-8
EOF
sudo -n chmod 0644 "${MNT}/etc/locale.conf"
sudo -n chown 0:0 "${MNT}/etc/locale.conf"
if [ ! -e "${MNT}/etc/default/locale" ] && [ ! -L "${MNT}/etc/default/locale" ]; then
    sudo -n ln -sf ../locale.conf "${MNT}/etc/default/locale"
fi

# 2. fstab (passno 0 disables systemd-fsck-root on already-mounted rootfs)
sudo -n tee "${MNT}/etc/fstab" > /dev/null <<'EOF'
LABEL=p3s-root  /  ext4  errors=remount-ro,noatime  0  0
EOF

# 3. Environment (Pixman/Cairo software rendering on simpledrm for #51; Panfrost AFBC quirk kept for #13)
sudo -n tee "${MNT}/etc/environment" > /dev/null <<'EOF'
PAN_MESA_DEBUG=noafbc
WLR_RENDERER=pixman
LIBGL_ALWAYS_SOFTWARE=1
GSK_RENDERER=cairo
EOF
sudo -n mkdir -p "${MNT}/etc/environment.d"
sudo -n tee "${MNT}/etc/environment.d/90-p3s-pixman.conf" > /dev/null <<'EOF'
WLR_RENDERER=pixman
LIBGL_ALWAYS_SOFTWARE=1
GSK_RENDERER=cairo
EOF

# 4. User rescue (uid 1000)
if ! sudo -n chroot "${MNT}" id -u rescue >/dev/null 2>&1; then
    sudo -n chroot "${MNT}" useradd -m -u 1000 -s /bin/bash \
        -G sudo,video,input,render,audio,plugdev,dialout,netdev rescue >> "${LOG}" 2>&1
fi
sudo -n chroot "${MNT}" passwd -d rescue >> "${LOG}" 2>&1 || true

# 5. Passwordless sudo for rescue
sudo -n mkdir -p "${MNT}/etc/sudoers.d"
sudo -n tee "${MNT}/etc/sudoers.d/90-rescue" > /dev/null <<'EOF'
rescue ALL=(ALL:ALL) NOPASSWD: ALL
EOF
sudo -n chmod 0440 "${MNT}/etc/sudoers.d/90-rescue"
sudo -n chown 0:0 "${MNT}/etc/sudoers.d/90-rescue"

# 6. SSH authorized_keys (both rescue and root, key-only; only resolved operator key file)
sudo -n rm -f "${MNT}/home/rescue/.ssh/authorized_keys" "${MNT}/root/.ssh/authorized_keys"
sudo -n mkdir -p "${MNT}/home/rescue/.ssh" "${MNT}/root/.ssh"
sudo -n cp "${AUTHKEYS}" "${MNT}/home/rescue/.ssh/authorized_keys"
sudo -n cp "${AUTHKEYS}" "${MNT}/root/.ssh/authorized_keys"
sudo -n chmod 0700 "${MNT}/home/rescue/.ssh" "${MNT}/root/.ssh"
sudo -n chmod 0600 "${MNT}/home/rescue/.ssh/authorized_keys" "${MNT}/root/.ssh/authorized_keys"
sudo -n chown -R 1000:1000 "${MNT}/home/rescue/.ssh"
sudo -n chown -R 0:0 "${MNT}/root/.ssh"

# 7. Stable SSH host keys
if [ ! -f "${MNT}/etc/ssh/ssh_host_ed25519_key" ]; then
    sudo -n ssh-keygen -t ed25519 -N "" -f "${MNT}/etc/ssh/ssh_host_ed25519_key" >> "${LOG}" 2>&1
fi
if [ ! -f "${MNT}/etc/ssh/ssh_host_rsa_key" ]; then
    sudo -n ssh-keygen -t rsa -b 3072 -N "" -f "${MNT}/etc/ssh/ssh_host_rsa_key" >> "${LOG}" 2>&1
fi
sudo -n chmod 0600 "${MNT}"/etc/ssh/ssh_host_*_key
sudo -n chmod 0644 "${MNT}"/etc/ssh/ssh_host_*_key.pub

# 8. Key-only SSH daemon configuration
sudo -n mkdir -p "${MNT}/etc/ssh/sshd_config.d"
sudo -n tee "${MNT}/etc/ssh/sshd_config.d/p3s-rescue.conf" > /dev/null <<'EOF'
PermitRootLogin prohibit-password
PasswordAuthentication no
KbdInteractiveAuthentication no
PubkeyAuthentication yes
EOF

# 9. Greetd autologin directly into Phosh via p3s-phosh-session (Pixman default until HW GLES2 is proven)
sudo -n mkdir -p "${MNT}/usr/local/bin" "${MNT}/usr/local/share/p3s-mesa"
if [ -f "${RESCUE_DIR}/mesa/mesa-25.0.7-panfrost-add-Mali-G78.patch" ]; then
    sudo -n cp "${RESCUE_DIR}/mesa/mesa-25.0.7-panfrost-add-Mali-G78.patch" \
        "${MNT}/usr/local/share/p3s-mesa/mesa-25.0.7-panfrost-add-Mali-G78.patch"
fi
if [ -f "${RESCUE_DIR}/mesa/build-mesa-g78-deb.sh" ]; then
    sudo -n cp "${RESCUE_DIR}/mesa/build-mesa-g78-deb.sh" \
        "${MNT}/usr/local/share/p3s-mesa/build-mesa-g78-deb.sh"
    sudo -n chmod 0755 "${MNT}/usr/local/share/p3s-mesa/build-mesa-g78-deb.sh"
fi

# Install side-by-side Mali-G78 Mesa .deb (/opt/mesa-g78) when built (Panfrost GLES2 default; P3S_FORCE_PIXMAN=1 opts out)
MESA_DEB="${P3S_MESA_DEB:-}"
if [ -z "${MESA_DEB}" ]; then
    MESA_DEB=$(find "${RESCUE_DIR}/mesa/debs" -maxdepth 1 -type f -name 'p3s-mesa-g78_*_arm64.deb' 2>/dev/null | sort -V | tail -n1 || true)
fi
if [ -n "${MESA_DEB}" ] && [ -f "${MESA_DEB}" ]; then
    step "Installing side-by-side Mali-G78 Mesa package $(basename "${MESA_DEB}")"
    sudo -n cp "${MESA_DEB}" "${MNT}/tmp/p3s-mesa-g78.deb"
    sudo -n chroot "${MNT}" dpkg -i /tmp/p3s-mesa-g78.deb >> "${LOG}" 2>&1
    sudo -n rm -f "${MNT}/tmp/p3s-mesa-g78.deb"
elif [ "${P3S_REQUIRE_MESA_G78:-0}" = "1" ]; then
    echo "ERROR: p3s-mesa-g78_*_arm64.deb missing (run p3s-rescue/mesa/build-mesa-g78-deb.sh first)" >&2
    exit 1
fi

# Default fresh rootfs to Panfrost GLES2; write /etc/p3s-gpu-force-pixman only when P3S_FORCE_PIXMAN=1 (#147)
if [ "${FORCE_PIXMAN}" = "1" ]; then
    sudo -n tee "${MNT}/etc/p3s-gpu-force-pixman" > /dev/null <<'EOF'
# Explicit Pixman opt-out requested at rootfs build time (P3S_FORCE_PIXMAN=1).
EOF
    sudo -n chmod 0644 "${MNT}/etc/p3s-gpu-force-pixman"
else
    sudo -n rm -f "${MNT}/etc/p3s-gpu-force-pixman"
fi

sudo -n cp "${SCRIPT_DIR}/p3s-phosh-session" "${MNT}/usr/local/bin/p3s-phosh-session"
sudo -n chmod 0755 "${MNT}/usr/local/bin/p3s-phosh-session"
sudo -n chown 0:0 "${MNT}/usr/local/bin/p3s-phosh-session"

if [ "${DEFAULT_OMNIPHA}" = "1" ] && [ "${#OMNIPHA_DEB_FILES[@]}" -gt 0 ]; then
    step "Installing default Omnipha /usr .deb packages from ${OMNIPHA_DEBS_DIR}"
    sudo -n rm -rf "${MNT}/tmp/omnipha-debs"
    sudo -n mkdir -p "${MNT}/tmp/omnipha-debs"
    sudo -n cp "${OMNIPHA_DEB_FILES[@]}" "${MNT}/tmp/omnipha-debs/"
    sudo -n chmod 0755 "${MNT}/tmp/omnipha-debs"
    sudo -n chmod 0644 "${MNT}/tmp/omnipha-debs"/*.deb
    RESTORE_RESOLV=0
    if [ ! -s "${MNT}/etc/resolv.conf" ] && [ -r /etc/resolv.conf ]; then
        sudo -n cp -L /etc/resolv.conf "${MNT}/etc/resolv.conf"
        RESTORE_RESOLV=1
    fi
    sudo -n mount -t proc proc "${MNT}/proc"
    sudo -n mount -t sysfs sys "${MNT}/sys"
    sudo -n mount --bind /dev "${MNT}/dev"
    sudo -n mkdir -p "${MNT}/dev/pts"
    sudo -n chroot "${MNT}" apt-get update >> "${LOG}" 2>&1
    sudo -n chroot "${MNT}" /bin/sh -c 'DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends --allow-downgrades /tmp/omnipha-debs/*.deb' >> "${LOG}" 2>&1
    sudo -n chroot "${MNT}" apt-get clean >> "${LOG}" 2>&1 || true
    sudo -n umount -R "${MNT}/dev" || true
    sudo -n umount "${MNT}/sys" || true
    sudo -n umount "${MNT}/proc" || true
    if [ "${RESTORE_RESOLV}" -eq 1 ]; then
        sudo -n rm -f "${MNT}/etc/resolv.conf"
    fi
    sudo -n rm -rf "${MNT}/tmp/omnipha-debs"
    sudo -n rm -f "${MNT}/etc/p3s-use-omnipha"
fi

if [ -n "${P3S_OMNIPHA_TREE:-}" ]; then
    if [ ! -d "${P3S_OMNIPHA_TREE}" ] || [ ! -x "${P3S_OMNIPHA_TREE}/bin/keel" ]; then
        echo "ERROR: P3S_OMNIPHA_TREE is invalid: ${P3S_OMNIPHA_TREE}" >&2
        exit 1
    fi
    step "Installing staged /opt/omnipha tree from ${P3S_OMNIPHA_TREE}"
    sudo -n rm -rf "${MNT}/opt/omnipha"
    sudo -n mkdir -p "${MNT}/opt/omnipha"
    sudo -n cp -a "${P3S_OMNIPHA_TREE}/." "${MNT}/opt/omnipha/"
    sudo -n chown -R 0:0 "${MNT}/opt/omnipha"
    sudo -n chmod -R a+rX "${MNT}/opt/omnipha"
    if [ "${P3S_USE_OMNIPHA:-0}" = "1" ]; then
        sudo -n touch "${MNT}/etc/p3s-use-omnipha"
    fi
fi

sudo -n tee "${MNT}/usr/local/bin/p3s-phosh-check" > /dev/null <<'EOF'
#!/bin/sh
# Non-destructive Omnipha / Phosh / simpledrm diagnostic check (#51, #160, #184).
set -u

SHOT_PATH=""
while [ $# -gt 0 ]; do
    case "$1" in
        --screenshot) SHOT_PATH="$2"; shift 2 ;;
        -h|--help)
            echo "Usage: p3s-phosh-check [--screenshot PATH]"
            exit 0
            ;;
        *) echo "unknown arg: $1" >&2; exit 2 ;;
    esac
done

PROC_DIR="${P3S_PROC_DIR:-/proc}"
SYSTEMCTL_CMD="${P3S_SYSTEMCTL_CMD:-systemctl}"
PGREP_CMD="${P3S_PGREP_CMD:-pgrep}"
JOURNALCTL_CMD="${P3S_JOURNALCTL_CMD:-journalctl}"
DRI_DIR="${P3S_DRI_DIR:-/dev/dri}"
FB_BLANK="${P3S_FB_BLANK:-/sys/class/graphics/fb0/blank}"
EXPECTED_KEEL="${P3S_EXPECTED_KEEL:-/usr/bin/keel}"
EXPECTED_DECK="${P3S_EXPECTED_DECK:-/usr/libexec/deck}"
EXPECTED_RUDDER="${P3S_EXPECTED_RUDDER:-/usr/bin/rudder}"

scan_exe() {
    expected="$1"
    for proc_exe in "${PROC_DIR}"/[0-9]*/exe; do
        [ -e "${proc_exe}" ] || continue
        exe=$(readlink -f "${proc_exe}" 2>/dev/null || { [ "${PROC_DIR}" = "/proc" ] && command -v sudo >/dev/null 2>&1 && sudo -n readlink -f "${proc_exe}" 2>/dev/null; } || true)
        if [ "${exe}" = "${expected}" ]; then
            pid=${proc_exe#"${PROC_DIR}/"}
            pid=${pid%/exe}
            printf '%s(%s)' "${pid}" "${exe}"
            return 0
        fi
    done
    return 1
}

echo "=== systemd greetd & shell (/proc/*/exe) ==="
GREETD_STATE=$("${SYSTEMCTL_CMD}" is-active greetd.service 2>&1 | tr '\n' ' ' | sed 's/[[:space:]]*$//' || true)
printf 'greetd=%s\n' "${GREETD_STATE:-unknown}"
KEEL_HIT=$(scan_exe "${EXPECTED_KEEL}" || true)
DECK_HIT=$(scan_exe "${EXPECTED_DECK}" || true)
RUDDER_HIT=$(scan_exe "${EXPECTED_RUDDER}" || true)
if [ -n "${KEEL_HIT}" ] && [ -n "${DECK_HIT}" ] && [ -n "${RUDDER_HIT}" ]; then
    echo "shell=running"
    printf 'usr_procs: keel=%s deck=%s rudder=%s\n' "${KEEL_HIT}" "${DECK_HIT}" "${RUDDER_HIT}"
else
    echo "shell=down"
    MISSING_PROCS=""
    [ -n "${KEEL_HIT}" ] || MISSING_PROCS="${MISSING_PROCS} keel!=${EXPECTED_KEEL}"
    [ -n "${DECK_HIT}" ] || MISSING_PROCS="${MISSING_PROCS} deck!=${EXPECTED_DECK}"
    [ -n "${RUDDER_HIT}" ] || MISSING_PROCS="${MISSING_PROCS} rudder!=${EXPECTED_RUDDER}"
    printf 'usr_procs_missing:%s\n' "${MISSING_PROCS}"
fi
DECK_UNIT_STATE=$("${SYSTEMCTL_CMD}" --user -M rescue@ is-active deck.service 2>&1 | tr '\n' ' ' | sed 's/[[:space:]]*$//' || true)
PHOSH_UNIT_STATE=$("${SYSTEMCTL_CMD}" --user -M rescue@ is-active mobi.phosh.Shell.service 2>&1 | tr '\n' ' ' | sed 's/[[:space:]]*$//' || true)
printf 'unit_state_supplementary (static, not activated by this session): deck.service=%s mobi.phosh.Shell.service=%s\n' \
    "${DECK_UNIT_STATE:-unknown}" "${PHOSH_UNIT_STATE:-unknown}"

echo "=== DRM / fb0 ==="
ls -la "${DRI_DIR}/" 2>&1 || true
[ -r "${FB_BLANK}" ] && echo "fb0/blank=$(cat "${FB_BLANK}")"
echo "=== processes ==="
"${PGREP_CMD}" -a 'keel|deck|rudder|phoc|phosh|squeekboard|greetd' 2>&1 || true
PHOC_PID="${KEEL_HIT%%(*}"
[ -n "${PHOC_PID}" ] || PHOC_PID=$("${PGREP_CMD}" -x keel 2>/dev/null | head -n1 || "${PGREP_CMD}" -x phoc 2>/dev/null | head -n1 || true)
if [ -n "${PHOC_PID}" ] && [ -r "${PROC_DIR}/${PHOC_PID}/environ" ]; then
    echo "=== compositor environ ==="
    tr '\0' '\n' < "${PROC_DIR}/${PHOC_PID}/environ" | grep -E '^(WLR_|LIBGL_|GSK_|XDG_|WAYLAND_)' || true
fi
PHOSH_PID="${DECK_HIT%%(*}"
[ -n "${PHOSH_PID}" ] || PHOSH_PID=$("${PGREP_CMD}" -x deck 2>/dev/null | head -n1 || "${PGREP_CMD}" -x phosh 2>/dev/null | head -n1 || true)
if [ -n "${PHOSH_PID}" ] && [ -r "${PROC_DIR}/${PHOSH_PID}/cmdline" ]; then
    echo "=== shell cmdline ==="
    tr '\0' ' ' < "${PROC_DIR}/${PHOSH_PID}/cmdline"
    echo ""
fi
echo "=== compositor journal ==="
"${JOURNALCTL_CMD}" -b -t keel -t phoc -n 25 --no-pager 2>&1 || true

run_wayland_probe() {
    wl_use_sudo="$1"
    wl_disp="$2"
    set -- env XDG_RUNTIME_DIR="${RT_DIR}" WAYLAND_DISPLAY="${wl_disp}"
    if [ "${wl_use_sudo}" = "1" ]; then
        set -- sudo -n "$@"
    fi
    echo "=== wlr-randr (${wl_disp}) ==="
    "$@" wlr-randr 2>&1 || true
    if [ -n "${SHOT_PATH}" ] && command -v grim >/dev/null 2>&1; then
        "$@" grim "${SHOT_PATH}" && ls -lh "${SHOT_PATH}"
    fi
}

UID_NUM=$(id -u rescue 2>/dev/null || echo 1000)
RT_DIR="${P3S_RUN_USER_DIR:-/run/user/${UID_NUM}}"
WL_DISP=""
WL_USE_SUDO=0
WL_UNREADABLE=0
if [ -d "${RT_DIR}" ] && [ ! -r "${RT_DIR}" ]; then
    if [ -z "${P3S_RUN_USER_DIR:-}" ] && command -v sudo >/dev/null 2>&1 \
       && WL_LIST=$(sudo -n ls -1 "${RT_DIR}" 2>/dev/null); then
        WL_DISP=$(printf '%s\n' "${WL_LIST}" | grep '^wayland-' | grep -v '\.lock$' | head -n1 || true)
        WL_USE_SUDO=1
    else
        WL_UNREADABLE=1
    fi
else
    WL_SOCK=$(find "${RT_DIR}" -maxdepth 1 -name 'wayland-*' ! -name '*.lock' -print 2>/dev/null | head -n1 || true)
    [ -n "${WL_SOCK}" ] && WL_DISP=$(basename "${WL_SOCK}")
fi

if [ -n "${WL_DISP}" ]; then
    run_wayland_probe "${WL_USE_SUDO}" "${WL_DISP}"
elif [ "${WL_UNREADABLE}" = "1" ]; then
    echo "=== wayland socket ==="
    echo "wayland socket: ${RT_DIR} not readable (permission denied)"
else
    echo "=== wayland socket ==="
    echo "none under ${RT_DIR}"
fi
EOF
sudo -n chmod 0755 "${MNT}/usr/local/bin/p3s-phosh-check"

sudo -n mkdir -p "${MNT}/etc/greetd"
sudo -n tee "${MNT}/etc/greetd/config.toml" > /dev/null <<'EOF'
[terminal]
vt = 1

[default_session]
command = "/usr/local/bin/p3s-phosh-session"
user = "rescue"

[initial_session]
command = "/usr/local/bin/p3s-phosh-session"
user = "rescue"
EOF

# Ensure /run/user/1000 exists before greetd starts phoc
sudo -n mkdir -p "${MNT}/var/lib/systemd/linger"
sudo -n touch "${MNT}/var/lib/systemd/linger/rescue"
sudo -n chmod 0644 "${MNT}/var/lib/systemd/linger/rescue"
sudo -n chown 0:0 "${MNT}/var/lib/systemd/linger/rescue"

sudo -n mkdir -p "${MNT}/etc/systemd/system/greetd.service.d"
sudo -n tee "${MNT}/etc/systemd/system/greetd.service.d/after-runtime.conf" > /dev/null <<'EOF'
[Unit]
After=user-runtime-dir@1000.service systemd-udev-trigger.service systemd-logind.service p3s-decon-unmask.service
Wants=user-runtime-dir@1000.service systemd-udev-trigger.service
Conflicts=getty@tty1.service
EOF
sudo -n chroot "${MNT}" systemctl disable getty@tty1.service >> "${LOG}" 2>&1 || true
sudo -n rm -f "${MNT}/etc/systemd/system/getty.target.wants/getty@tty1.service"

# 10. Configure 300s idle screen-off without lock screen, sleep, or PIN in GNOME/Phosh (#63).
# Authoritative repo config: /etc/dconf/db/local.d/00-no-lock (dconf local db) +
# /usr/share/glib-2.0/schemas/99_p3s_no_lockscreen.gschema.override (GLib schema default).
# No separate /etc/dconf/db/local.d/10-p3s-idle override is provisioned (#163).
sudo -n mkdir -p "${MNT}/etc/dconf/profile" "${MNT}/etc/dconf/db/local.d"
sudo -n chmod 0755 "${MNT}/etc/dconf" "${MNT}/etc/dconf/profile" "${MNT}/etc/dconf/db" "${MNT}/etc/dconf/db/local.d"
sudo -n tee "${MNT}/etc/dconf/profile/user" > /dev/null <<'EOF'
user-db:user
system-db:local
EOF

sudo -n tee "${MNT}/etc/dconf/db/local.d/00-no-lock" > /dev/null <<'EOF'
[org/gnome/desktop/screensaver]
lock-enabled=false
lock-delay=uint32 0
idle-activation-enabled=true

[org/gnome/desktop/session]
idle-delay=uint32 300

[org/gnome/desktop/lockdown]
disable-lock-screen=true

[sm/puri/phosh/lockscreen]
require-unlock=false

[org/gnome/settings-daemon/plugins/power]
idle-dim=false
power-button-action='nothing'
sleep-inactive-ac-type='nothing'
sleep-inactive-ac-timeout=0
sleep-inactive-battery-type='nothing'
sleep-inactive-battery-timeout=0
EOF
# Kernel >= v83 (PR #80 + PR #84, 71x158 mm panel) restores valid physical DPI, so rudder's
# upstream mobi.phosh.osk schema default ['auto-portrait', 'auto-landscape'] yields
# 40 mm target OSK height (270 lpx at scale 3, 405 lpx at scale 2) instead of
# forcing 200 lpx; ensure the legacy 381x846 mm workaround file is absent (#79).
sudo -n rm -f "${MNT}/etc/dconf/db/local.d/01-osk-size"
sudo -n chmod 0644 "${MNT}/etc/dconf/profile/user" "${MNT}/etc/dconf/db/local.d/00-no-lock"

sudo -n chroot "${MNT}" dconf update >> "${LOG}" 2>&1

# 11. Disable systemd suspend/sleep (prevent USB loss)
sudo -n mkdir -p "${MNT}/etc/systemd/sleep.conf.d"
sudo -n tee "${MNT}/etc/systemd/sleep.conf.d/10-p3s-no-suspend.conf" > /dev/null <<'EOF'
[Sleep]
AllowSuspend=no
AllowHibernation=no
AllowSuspendThenHibernate=no
AllowHybridSleep=no
EOF

sudo -n chroot "${MNT}" systemctl mask sleep.target suspend.target hibernate.target hybrid-sleep.target >> "${LOG}" 2>&1 || true

# 11b. Display, power key, and unlocked Phosh (p3s 1440x3200, DECON0 at 0x19f00000+0x30)
sudo -n mkdir -p "${MNT}/usr/local/sbin"
sudo -n tee "${MNT}/usr/local/sbin/p3s-decon-unmask" > /dev/null <<'EOF'
#!/usr/bin/python3
import mmap, os, struct
fd = os.open("/dev/mem", os.O_RDWR | os.O_SYNC)
c = mmap.mmap(fd, 0x1000, mmap.MAP_SHARED, mmap.PROT_READ | mmap.PROT_WRITE, offset=0x19f00000)
v = struct.unpack_from("<I", c, 0x30)[0]
struct.pack_into("<I", c, 0x30, (v & ~0x10) | 1)
print("decon trigger %08x -> %08x" % (v, struct.unpack_from("<I", c, 0x30)[0]))
c.close()
os.close(fd)
EOF
sudo -n chmod 0755 "${MNT}/usr/local/sbin/p3s-decon-unmask"
sudo -n tee "${MNT}/etc/systemd/system/p3s-decon-unmask.service" > /dev/null <<'EOF'
[Unit]
Description=Unmask Exynos 2100 DECON0 TE trigger
DefaultDependencies=no
Before=greetd.service
After=sysinit.target
[Service]
Type=oneshot
ExecStart=/usr/local/sbin/p3s-decon-unmask
RemainAfterExit=yes
[Install]
WantedBy=sysinit.target
EOF
sudo -n mkdir -p "${MNT}/etc/systemd/system/sysinit.target.wants"
sudo -n ln -sf /etc/systemd/system/p3s-decon-unmask.service "${MNT}/etc/systemd/system/sysinit.target.wants/p3s-decon-unmask.service"

# Keep fb0 unblanked (blank=0) after greetd/phoc acquires DRM/KMS on tty1
sudo -n tee "${MNT}/usr/local/sbin/p3s-fb-unblank" > /dev/null <<'EOF'
#!/bin/sh
FB_BLANK="/sys/class/graphics/fb0/blank"
printf '\033[9;0]' > /dev/tty1 2>/dev/null || true
[ -w "${FB_BLANK}" ] || exit 0
echo 0 > "${FB_BLANK}" 2>/dev/null || true
i=0
while [ "${i}" -lt 30 ]; do
    if pgrep -x phoc >/dev/null 2>&1; then
        sleep 1
        echo 0 > "${FB_BLANK}" 2>/dev/null || true
        exit 0
    fi
    sleep 1
    i=$((i + 1))
done
echo 0 > "${FB_BLANK}" 2>/dev/null || true
EOF
sudo -n chmod 0755 "${MNT}/usr/local/sbin/p3s-fb-unblank"
sudo -n tee "${MNT}/etc/systemd/system/p3s-fb-unblank.service" > /dev/null <<'EOF'
[Unit]
Description=Keep fb0 unblanked after greetd/phoc startup
After=greetd.service
Wants=greetd.service
[Service]
Type=oneshot
ExecStart=/usr/local/sbin/p3s-fb-unblank
RemainAfterExit=yes
[Install]
WantedBy=graphical.target
EOF
sudo -n mkdir -p "${MNT}/etc/systemd/system/graphical.target.wants"
sudo -n ln -sf /etc/systemd/system/p3s-fb-unblank.service "${MNT}/etc/systemd/system/graphical.target.wants/p3s-fb-unblank.service"

# Couple DRM connector DPMS state to s6e3had-backlight bl_power 4/0 (#64)
sudo -n tee "${MNT}/usr/local/sbin/p3s-dpms-bl-sync" > /dev/null <<'EOF'
#!/usr/bin/python3
"""Synchronize DRM connector DPMS state to s6e3had-backlight bl_power."""

import glob
import os
import signal
import sys
import time

PREFERRED_BL_POWER = "/sys/class/backlight/s6e3had-backlight/bl_power"
POLL_INTERVAL_S = 0.15

_running = True


def _stop(_signum, _frame):
    global _running
    _running = False


def find_dpms_path():
    paths = sorted(glob.glob("/sys/class/drm/card*-*/dpms"))
    for p in paths:
        status_path = os.path.join(os.path.dirname(p), "status")
        try:
            with open(status_path, "r", encoding="ascii") as f:
                if f.read().strip() == "connected":
                    return p
        except OSError:
            continue
    return paths[0] if paths else None


def find_bl_power():
    if os.path.exists(PREFERRED_BL_POWER):
        return PREFERRED_BL_POWER
    paths = sorted(glob.glob("/sys/class/backlight/*/bl_power"))
    return paths[0] if paths else None


def read_stripped(path):
    with open(path, "r", encoding="ascii") as f:
        return f.read().strip()


def write_bl_power(bl_power_path, target):
    if read_stripped(bl_power_path) == target:
        return
    with open(bl_power_path, "w", encoding="ascii") as f:
        f.write(f"{target}\n")


def main():
    signal.signal(signal.SIGTERM, _stop)
    signal.signal(signal.SIGINT, _stop)

    last_dpms = None
    while _running:
        dpms_path = find_dpms_path()
        bl_power_path = find_bl_power()
        if dpms_path and bl_power_path:
            try:
                dpms = read_stripped(dpms_path)
            except OSError:
                dpms = None
            if dpms and dpms != last_dpms:
                target = "0" if dpms == "On" else "4"
                try:
                    write_bl_power(bl_power_path, target)
                    last_dpms = dpms
                    print(f"dpms={dpms} -> bl_power={target}", flush=True)
                except OSError as exc:
                    print(f"warn: dpms={dpms} write failed: {exc}", file=sys.stderr, flush=True)
        time.sleep(POLL_INTERVAL_S)


if __name__ == "__main__":
    main()
EOF
sudo -n chmod 0755 "${MNT}/usr/local/sbin/p3s-dpms-bl-sync"
sudo -n tee "${MNT}/etc/systemd/system/p3s-dpms-bl-sync.service" > /dev/null <<'EOF'
[Unit]
Description=p3s: sync DRM connector DPMS state to s6e3had-backlight bl_power
After=greetd.service
Wants=greetd.service

[Service]
Type=simple
ExecStart=/usr/local/sbin/p3s-dpms-bl-sync
Restart=always
RestartSec=2

[Install]
WantedBy=graphical.target
EOF
sudo -n ln -sf /etc/systemd/system/p3s-dpms-bl-sync.service "${MNT}/etc/systemd/system/graphical.target.wants/p3s-dpms-bl-sync.service"

# Log display wake/blank hardware state to /var/log/p3s-wake.log (#225)
sudo -n tee "${MNT}/usr/local/sbin/p3s-wake-log" > /dev/null <<'EOF'
#!/usr/bin/python3
"""Event-driven display wake/blank hardware state logger for p3s (#225)."""

from datetime import datetime, timezone
import glob
import json
import mmap
import os
import re
import shlex
import signal
import subprocess
import sys
import time

DEFAULT_LOG_PATH = "/var/log/p3s-wake.log"
DEFAULT_MAX_BYTES = 5 * 1024 * 1024
DEFAULT_DEBUG_DIR = "/sys/kernel/debug/exynos-dsim-backlight"
DEFAULT_BL_DIR = "/sys/class/backlight/s6e3had-backlight"
DEFAULT_BOOT_ID_PATH = "/proc/sys/kernel/random/boot_id"
DEFAULT_DEVMEM_PATH = "/dev/mem"
DEFAULT_EVENT_CMD = ["journalctl", "-f", "-n", "0", "-u", "p3s-dpms-bl-sync", "-o", "cat"]

DECON0_BASE = 0x19F00000
DECON0_TRIG_OFF = 0x0030
DECON0_TE_CNT_OFF = 0x0038
DSIM0_BASE = 0x19EC0000
DSIM0_INTSRC_OFF = 0x0050
DSIM_ERR_MASK = 0x00F0C000
FRAME_DONE_BIT = 1 << 24

EVENT_RE = re.compile(r"^dpms=(On|Off)\s+->\s+bl_power=(\d+)\b")
TX_LINE_RE = re.compile(
    r"seq=(\d+)\s+t_ms=(\d+)\s+bl_power=(-?\d+)\s+br=(-?\d+)\s+blank=(\d+)\s+"
    r"mode=(\d+)\s+cmd=(.+?)\s+hdr=0x([0-9a-fA-F]+)\s+payload=0x([0-9a-fA-F]+)\s+"
    r"fifo_pre=0x([0-9a-fA-F]+)\s+fifo_post=0x([0-9a-fA-F]+)\s+"
    r"isrc=0x([0-9a-fA-F]+)\s+ret=(-?\d+)"
)
DCS_REG_LINE_RE = re.compile(
    r"reg=0x([0-9a-fA-F]+)\s+ret=(-?\d+)\s+isrc=0x([0-9a-fA-F]+)\s+.*"
    r"ecc=([^\s]+)\s+err=0x([0-9a-fA-F]+)\s+len=\d+\s+data=([0-9a-fA-F]+|none)"
)

_running = True


def _stop(_signum, _frame):
    global _running
    _running = False


def read_stripped(path):
    with open(path, "r", encoding="utf-8", errors="replace") as fh:
        return fh.read().strip()


def find_bl_dir():
    env_dir = os.environ.get("P3S_WAKE_LOG_BL_DIR")
    if env_dir:
        return env_dir
    if os.path.isdir(DEFAULT_BL_DIR):
        return DEFAULT_BL_DIR
    paths = sorted(glob.glob("/sys/class/backlight/*"))
    return paths[0] if paths else DEFAULT_BL_DIR


def count_fdone_warns():
    dmesg_cmd = os.environ.get("P3S_WAKE_LOG_DMESG_CMD")
    cmd = shlex.split(dmesg_cmd) if dmesg_cmd else ["dmesg"]
    try:
        out = subprocess.check_output(cmd, text=True, stderr=subprocess.DEVNULL)
    except (OSError, subprocess.CalledProcessError):
        return 0
    return sum(1 for ln in out.splitlines() if "DSIM0 no FRAME_DONE" in ln)


def read_tx_fdone_rel(debug_dir, last_0x29_seq, warn_base):
    tx_path = os.path.join(debug_dir, "tx_journal")
    try:
        txt = read_stripped(tx_path)
    except OSError:
        return "err", last_0x29_seq, warn_base

    entries = []
    for line in txt.splitlines():
        m = TX_LINE_RE.match(line.strip())
        if not m:
            continue
        entries.append({
            "seq": int(m.group(1)),
            "t_ms": int(m.group(2)),
            "cmd": m.group(7).strip(),
            "isrc": int(m.group(12), 16),
            "ret": int(m.group(13)),
        })

    cands = [e for e in entries if e["cmd"] == "DCS 0x29" and e["seq"] > last_0x29_seq]
    if not cands:
        warn_now = count_fdone_warns()
        if warn_now > warn_base:
            return "evicted_warn", last_0x29_seq, warn_now
        return "evicted_no_warn", last_0x29_seq, warn_now

    e29 = cands[-1]
    new_last = e29["seq"]
    k2_pre = [e for e in entries if e["cmd"] == "KEY2 OFF" and e["seq"] < e29["seq"]]
    delta_ms = (e29["t_ms"] - k2_pre[-1]["t_ms"]) if k2_pre else -1
    has_fdone = bool(e29["isrc"] & FRAME_DONE_BIT)
    if e29["ret"] == 0 and has_fdone and delta_ms >= 0:
        return f"before:{delta_ms}ms", new_last, warn_base
    if e29["ret"] == 0 and has_fdone:
        return "before:unknown", new_last, warn_base
    if delta_ms >= 0:
        return f"missing:{delta_ms}ms", new_last, warn_base
    return "missing:unknown", new_last, warn_base


def read_mmio_200ms():
    mmio_file = os.environ.get("P3S_WAKE_LOG_MMIO_FILE")
    wait_s = float(os.environ.get("P3S_WAKE_LOG_TE_WAIT_S", "0.2"))
    if mmio_file:
        with open(mmio_file, "r", encoding="utf-8") as fh:
            data = json.load(fh)
        if wait_s > 0:
            time.sleep(wait_s)
        te_delta = (int(data["te1"]) - int(data["te0"])) & 0xFFFF
        trig = int(str(data["decon_trig"]), 0)
        isrc = data.get("dsim_isrc")
        return trig, te_delta, (int(str(isrc), 0) if isrc is not None else None)

    devmem = os.environ.get("P3S_WAKE_LOG_DEVMEM", DEFAULT_DEVMEM_PATH)
    fd = os.open(devmem, os.O_RDONLY | os.O_SYNC)
    try:
        m_decon = mmap.mmap(fd, 4096, mmap.MAP_SHARED, mmap.PROT_READ, offset=DECON0_BASE)
        m_dsim = mmap.mmap(fd, 4096, mmap.MAP_SHARED, mmap.PROT_READ, offset=DSIM0_BASE)
        v_decon = memoryview(m_decon).cast("I")
        v_dsim = memoryview(m_dsim).cast("I")
        try:
            te0 = v_decon[DECON0_TE_CNT_OFF >> 2] & 0xFFFF
            if wait_s > 0:
                time.sleep(wait_s)
            te1 = v_decon[DECON0_TE_CNT_OFF >> 2] & 0xFFFF
            trig = v_decon[DECON0_TRIG_OFF >> 2]
            isrc = v_dsim[DSIM0_INTSRC_OFF >> 2]
            return trig, (te1 - te0) & 0xFFFF, isrc
        finally:
            v_decon.release()
            v_dsim.release()
            m_decon.close()
            m_dsim.close()
    finally:
        os.close(fd)


def parse_dcs_line(line):
    m = DCS_REG_LINE_RE.match(line.strip())
    if not m:
        return None
    return {
        "reg": m.group(1).lower(),
        "ret": int(m.group(2)),
        "isrc": int(m.group(3), 16),
        "ecc": m.group(4),
        "err": int(m.group(5), 16),
        "data": m.group(6).lower(),
    }


def read_dcs_probe(debug_dir, reg_hex):
    reg_path = os.path.join(debug_dir, "dcs_reg")
    mock_path = os.path.join(debug_dir, f"dcs_reg_{reg_hex.lower()}")
    try:
        if os.path.exists(mock_path):
            txt = read_stripped(mock_path)
        else:
            with open(reg_path, "w", encoding="ascii") as fh:
                fh.write(f"{reg_hex} 1 0 0\n")
            txt = read_stripped(reg_path)
        parsed = parse_dcs_line(txt)
        if not parsed:
            return "err", 0x8000
        if parsed["ret"] != 0 or "(OK)" not in parsed["ecc"] or parsed["data"] == "none":
            return "err", parsed["err"] | 0x8000
        return parsed["data"], parsed["err"]
    except OSError:
        return "err", 0x8000


def collect_sample(event_name, last_0x29_seq, warn_base):
    debug_dir = os.environ.get("P3S_WAKE_LOG_DEBUG_DIR", DEFAULT_DEBUG_DIR)
    bl_dir = find_bl_dir()
    boot_id_path = os.environ.get("P3S_WAKE_LOG_BOOT_ID_PATH", DEFAULT_BOOT_ID_PATH)

    if event_name == "wake":
        fdone_str, last_0x29_seq, warn_base = read_tx_fdone_rel(debug_dir, last_0x29_seq, warn_base)
    else:
        fdone_str = "na"

    ts = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.%f")[:-3] + "Z"
    try:
        boot_id = read_stripped(boot_id_path)
    except OSError:
        boot_id = "unknown"

    try:
        bl_power = read_stripped(os.path.join(bl_dir, "bl_power"))
    except OSError:
        bl_power = "unknown"

    hdr = {}
    regs = {}
    try:
        state_txt = read_stripped(os.path.join(debug_dir, "dcs_state"))
        lines = state_txt.splitlines()
        if lines:
            for tok in lines[0].split():
                if "=" in tok:
                    k, v = tok.split("=", 1)
                    hdr[k] = v
        for ln in lines[1:]:
            parsed = parse_dcs_line(ln)
            if parsed:
                regs[parsed["reg"]] = parsed
    except OSError:
        pass

    dbv = hdr.get("dbv")
    if dbv is None:
        try:
            dbv = read_stripped(os.path.join(bl_dir, "actual_brightness"))
        except OSError:
            dbv = "unknown"

    bta_err = 0
    reg_vals = {}
    for reg_hex in ("0a", "0e", "05"):
        ent = regs.get(reg_hex)
        if not ent or ent["ret"] != 0 or "(OK)" not in ent["ecc"] or ent["data"] == "none":
            reg_vals[reg_hex] = "err"
            bta_err |= (ent["err"] if ent else 0) | 0x8000
        else:
            reg_vals[reg_hex] = ent["data"]
            bta_err |= ent["err"]

    for reg_hex in ("0f", "ba"):
        val, err_bits = read_dcs_probe(debug_dir, reg_hex)
        reg_vals[reg_hex] = val
        bta_err |= err_bits

    try:
        mmio_trig, te_delta, mmio_isrc = read_mmio_200ms()
    except OSError:
        mmio_trig, te_delta, mmio_isrc = None, -1, None

    if mmio_trig is not None:
        decon_trig = f"0x{mmio_trig:08x}"
    else:
        decon_trig = hdr.get("decon_trig", "unknown")

    if mmio_isrc is not None:
        isrc_val = mmio_isrc
        dsim_isrc = f"0x{isrc_val:08x}"
    elif "dsim_isrc" in hdr:
        isrc_val = int(hdr["dsim_isrc"], 16)
        dsim_isrc = hdr["dsim_isrc"]
    else:
        isrc_val = 0
        dsim_isrc = "unknown"

    dsim_err = f"0x{isrc_val & DSIM_ERR_MASK:08x}" if dsim_isrc != "unknown" else "unknown"
    line = (
        f"ts={ts} event={event_name} boot_id={boot_id} bl_power={bl_power} dbv={dbv} "
        f"decon_trig={decon_trig} te_delta_200ms={te_delta} fdone_0x29={fdone_str} "
        f"dcs_0x0a={reg_vals['0a']} dcs_0x0e={reg_vals['0e']} dcs_0x0f={reg_vals['0f']} "
        f"dcs_0x05={reg_vals['05']} dcs_0xba={reg_vals['ba']} "
        f"dsim_isrc={dsim_isrc} dsim_err={dsim_err} bta_err=0x{bta_err:04x}"
    )
    return line, last_0x29_seq, warn_base


def append_with_rotate(log_path, max_bytes, line):
    parent = os.path.dirname(log_path)
    if parent:
        os.makedirs(parent, exist_ok=True)
    if os.path.exists(log_path) and os.path.getsize(log_path) >= max_bytes:
        os.replace(log_path, f"{log_path}.1")
    with open(log_path, "a", encoding="utf-8") as fh:
        fh.write(line + "\n")
        fh.flush()
        os.fsync(fh.fileno())


def main():
    signal.signal(signal.SIGTERM, _stop)
    signal.signal(signal.SIGINT, _stop)

    log_path = os.environ.get("P3S_WAKE_LOG_FILE", DEFAULT_LOG_PATH)
    max_bytes = int(os.environ.get("P3S_WAKE_LOG_MAX_BYTES", str(DEFAULT_MAX_BYTES)))
    ev_cmd_env = os.environ.get("P3S_WAKE_LOG_EVENT_CMD")
    event_cmd = shlex.split(ev_cmd_env) if ev_cmd_env else DEFAULT_EVENT_CMD
    exit_on_eof = os.environ.get("P3S_WAKE_LOG_EXIT_ON_EOF", "0") == "1"

    last_0x29_seq = 0
    warn_base = count_fdone_warns()

    while _running:
        proc = subprocess.Popen(
            event_cmd,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            text=True,
            bufsize=1,
        )
        try:
            assert proc.stdout is not None
            while _running:
                raw = proc.stdout.readline()
                if raw == "":
                    break
                m = EVENT_RE.match(raw.strip())
                if not m:
                    continue
                event_name = "wake" if m.group(1) == "On" else "blank"
                line, last_0x29_seq, warn_base = collect_sample(event_name, last_0x29_seq, warn_base)
                append_with_rotate(log_path, max_bytes, line)
        finally:
            if proc.poll() is None:
                proc.terminate()
                try:
                    proc.wait(timeout=2)
                except subprocess.TimeoutExpired:
                    proc.kill()
                    proc.wait()
        if exit_on_eof or not _running:
            break
        time.sleep(1.0)


if __name__ == "__main__":
    main()
EOF
sudo -n chmod 0755 "${MNT}/usr/local/sbin/p3s-wake-log"
sudo -n tee "${MNT}/etc/systemd/system/p3s-wake-log.service" > /dev/null <<'EOF'
[Unit]
Description=p3s: log display wake and blank hardware state
After=systemd-journald.service
Before=p3s-dpms-bl-sync.service

[Service]
Type=simple
User=root
ExecStart=/usr/local/sbin/p3s-wake-log
Restart=always
RestartSec=2

[Install]
WantedBy=multi-user.target
EOF
sudo -n ln -sf /etc/systemd/system/p3s-wake-log.service "${MNT}/etc/systemd/system/multi-user.target.wants/p3s-wake-log.service"

sudo -n tee "${MNT}/usr/local/bin/p3s-wake-last" > /dev/null <<'EOF'
#!/usr/bin/python3
"""Print the last 20 display wakes and mark any differing from the median of the last 50 (#225)."""

import argparse
import os
import sys

DEFAULT_LOG_PATH = "/var/log/p3s-wake.log"
STRICT_FIELDS = (
    "bl_power",
    "decon_trig",
    "fdone_state",
    "dcs_0x0a",
    "dcs_0x0e",
    "dcs_0x0f",
    "dcs_0x05",
    "dcs_0xba",
    "dsim_err",
    "bta_err",
)


def parse_line(line):
    fields = {}
    for tok in line.strip().split():
        if "=" in tok:
            k, v = tok.split("=", 1)
            fields[k] = v
    fdone_raw = fields.get("fdone_0x29", "unknown")
    if ":" in fdone_raw:
        st, ms_s = fdone_raw.split(":", 1)
        fields["fdone_state"] = st
        if ms_s.endswith("ms") and ms_s[:-2].isdigit():
            fields["fdone_ms"] = ms_s[:-2]
    else:
        fields["fdone_state"] = fdone_raw
    return fields


def read_wakes(log_path):
    wakes = []
    for path in (f"{log_path}.1", log_path):
        if not os.path.isfile(path):
            continue
        with open(path, "r", encoding="utf-8", errors="replace") as fh:
            for raw in fh:
                ln = raw.strip()
                if not ln:
                    continue
                fields = parse_line(ln)
                if fields.get("event") == "wake":
                    wakes.append((ln, fields))
    return wakes


def lower_median(vals):
    s = sorted(vals)
    return s[len(s) // 2]


def num_median(vals):
    s = sorted(vals)
    return s[len(s) // 2]


def compute_medians(ref_wakes):
    med = {}
    for key in STRICT_FIELDS:
        vals = [f[key] for _, f in ref_wakes if key in f]
        if vals:
            med[key] = lower_median(vals)
    for nkey in ("te_delta_200ms", "dbv", "fdone_ms"):
        nvals = []
        for _, f in ref_wakes:
            v = f.get(nkey, "")
            if v.lstrip("-").isdigit():
                nvals.append(int(v))
        if nvals:
            med[nkey] = num_median(nvals)
    return med


def wake_diffs(fields, med):
    diffs = []
    for key in STRICT_FIELDS:
        if key in med and fields.get(key) != med[key]:
            diffs.append(f"{key}={fields.get(key, 'missing')}!={med[key]}")

    if "te_delta_200ms" in med:
        te_s = fields.get("te_delta_200ms", "")
        if not te_s.lstrip("-").isdigit():
            diffs.append(f"te_delta_200ms={te_s or 'missing'}!={med['te_delta_200ms']}")
        else:
            te_v = int(te_s)
            if te_v <= 0 or abs(te_v - med["te_delta_200ms"]) > 2:
                diffs.append(f"te_delta_200ms={te_v}!={med['te_delta_200ms']}")

    if "fdone_ms" in fields:
        f_ms = int(fields["fdone_ms"])
        if f_ms > 50:
            diffs.append(f"fdone_ms={f_ms}>50")

    if "dbv" in med and med["dbv"] > 0:
        dbv_s = fields.get("dbv", "")
        if not dbv_s.isdigit() or int(dbv_s) <= 0:
            diffs.append(f"dbv={dbv_s or 'missing'}!={med['dbv']}")
    return diffs


def main():
    parser = argparse.ArgumentParser(description="Show last 20 wakes vs median of last 50")
    parser.add_argument(
        "--log",
        default=os.environ.get("P3S_WAKE_LOG_FILE", DEFAULT_LOG_PATH),
        help="Path to p3s wake log",
    )
    parser.add_argument(
        "--fail-on-diff",
        action="store_true",
        help="Exit non-zero if any shown wake differs from the median",
    )
    args = parser.parse_args()

    wakes = read_wakes(args.log)
    if not wakes:
        print(f"p3s-wake-last: no wake entries in {args.log}")
        return 0

    ref_wakes = wakes[-50:]
    show_wakes = wakes[-20:]
    med = compute_medians(ref_wakes)

    med_parts = [f"{k}={med[k]}" for k in (*STRICT_FIELDS, "te_delta_200ms", "dbv", "fdone_ms") if k in med]
    print(f"MEDIAN(ref={len(ref_wakes)}): {' '.join(med_parts)}")

    diff_count = 0
    for ln, fields in show_wakes:
        diffs = wake_diffs(fields, med)
        if diffs:
            diff_count += 1
            print(f"* DIFF {ln} [diff: {','.join(diffs)}]")
        else:
            print(f"  OK   {ln}")

    print(f"SUMMARY: shown={len(show_wakes)} ref={len(ref_wakes)} diff={diff_count}")
    if args.fail_on_diff and diff_count > 0:
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
EOF
sudo -n chmod 0755 "${MNT}/usr/local/bin/p3s-wake-last"

# p3s panel: 1440x3200
sudo -n mkdir -p "${MNT}/etc/phosh"
sudo -n tee "${MNT}/etc/phosh/phoc.ini" > /dev/null <<'EOF'
[core]
xwayland = false

[output:Unknown-1]
scale = 3
mode = 1440x3200
EOF

# Power key must not shut the phone down
sudo -n mkdir -p "${MNT}/etc/systemd/logind.conf.d"
sudo -n tee "${MNT}/etc/systemd/logind.conf.d/10-p3s-ignore-power.conf" > /dev/null <<'EOF'
[Login]
HandlePowerKey=ignore
HandlePowerKeyLongPress=ignore
HandleSuspendKey=ignore
IdleAction=ignore
EOF

# 300s idle screen-off without lock screen or PIN (#63)
sudo -n mkdir -p "${MNT}/usr/share/glib-2.0/schemas"
sudo -n tee "${MNT}/usr/share/glib-2.0/schemas/99_p3s_no_lockscreen.gschema.override" > /dev/null <<'EOF'
[org.gnome.desktop.lockdown]
disable-lock-screen=true

[org.gnome.desktop.screensaver]
lock-enabled=false
lock-delay=0
idle-activation-enabled=true

[org.gnome.desktop.session]
idle-delay=300

[sm.puri.phosh.lockscreen]
require-unlock=false

[org.gnome.settings-daemon.plugins.power]
power-button-action='nothing'
sleep-inactive-ac-type='nothing'
sleep-inactive-battery-type='nothing'
EOF
# Kernel >= v83 (PR #80 + PR #84) reports 71x158 mm (1440x3200), allowing rudder auto-portrait
# scaling (270 lpx / 40 mm at scale 3) instead of disabling OSK scaling (#79).
sudo -n rm -f "${MNT}/usr/share/glib-2.0/schemas/99_p3s_osk_scaling.gschema.override"
sudo -n chmod 0644 "${MNT}/usr/share/glib-2.0/schemas/99_p3s_no_lockscreen.gschema.override"
if [ -f "${MNT}/usr/share/glib-2.0/schemas/00_mobi.Phosh.gschema.override" ]; then
    sudo -n sed -i 's/^idle-delay=.*/idle-delay=300/' "${MNT}/usr/share/glib-2.0/schemas/00_mobi.Phosh.gschema.override"
fi
sudo -n chroot "${MNT}" glib-compile-schemas --strict /usr/share/glib-2.0/schemas >> "${LOG}" 2>&1
SHELL_LIBEXEC="/usr/libexec/phosh"
if [ -x "${MNT}/usr/libexec/deck" ]; then
    SHELL_LIBEXEC="/usr/libexec/deck"
fi
if [ -f "${MNT}/usr/share/applications/mobi.phosh.Shell.desktop" ]; then
    if [ ! -e "${MNT}/usr/share/applications/mobi.phosh.Shell.desktop.orig" ]; then
        sudo -n cp "${MNT}/usr/share/applications/mobi.phosh.Shell.desktop" "${MNT}/usr/share/applications/mobi.phosh.Shell.desktop.orig"
    fi
    sudo -n sed -i "s|^Exec=${SHELL_LIBEXEC}$|Exec=${SHELL_LIBEXEC} --unlocked|" "${MNT}/usr/share/applications/mobi.phosh.Shell.desktop"
fi
sudo -n mkdir -p "${MNT}/etc/systemd/user/mobi.phosh.Shell.service.d"
sudo -n tee "${MNT}/etc/systemd/user/mobi.phosh.Shell.service.d/10-p3s-unlocked.conf" > /dev/null <<EOF
[Service]
ExecStart=
ExecStart=${SHELL_LIBEXEC} --unlocked
EOF
if [ "${SHELL_LIBEXEC}" = "/usr/libexec/deck" ]; then
    sudo -n mkdir -p "${MNT}/etc/systemd/user/deck.service.d"
    sudo -n cp "${MNT}/etc/systemd/user/mobi.phosh.Shell.service.d/10-p3s-unlocked.conf" \
        "${MNT}/etc/systemd/user/deck.service.d/10-p3s-unlocked.conf"
fi

# 12. USB Gadget network initializer & p3s utilities
sudo -n mkdir -p "${MNT}/usr/lib" "${MNT}/usr/sbin"
for lib in p3s-gadget.sh p3s-pcie.sh p3s-gpu.sh; do
    if [ -f "${RESCUE_DIR}/initramfs/usr/lib/${lib}" ]; then
        sudo -n cp "${RESCUE_DIR}/initramfs/usr/lib/${lib}" "${MNT}/usr/lib/${lib}"
        sudo -n chmod 0644 "${MNT}/usr/lib/${lib}"
    fi
done

for tool in p3s-blockmap p3s-flash-boot p3s-flash-rootfs p3s-reboot-recovery p3s-find-userdata p3s-ufs-stress p3s-gadget-init p3s-pcie-init p3s-gpu-init p3s-touch-probe p3s-touch-selftest; do
    if [ -f "${RESCUE_DIR}/initramfs/usr/sbin/${tool}" ]; then
        sudo -n cp "${RESCUE_DIR}/initramfs/usr/sbin/${tool}" "${MNT}/usr/sbin/${tool}"
        sudo -n chmod 0755 "${MNT}/usr/sbin/${tool}"
    fi
done
for helper in p3s-touch-accept.sh p3s-gpu-accept.sh p3s-wlan-accept.sh p3s-wlan-try.sh; do
    if [ -f "${RESCUE_DIR}/scripts/${helper}" ]; then
        dst_name="${helper%.sh}"
        sudo -n cp "${RESCUE_DIR}/scripts/${helper}" "${MNT}/usr/sbin/${dst_name}"
        sudo -n chmod 0755 "${MNT}/usr/sbin/${dst_name}"
    fi
done

sudo -n mkdir -p "${MNT}/etc/udev/rules.d"
sudo -n tee "${MNT}/etc/udev/rules.d/60-p3s-by-name.rules" > /dev/null <<'EOF'
SUBSYSTEM=="block", ENV{PARTNAME}=="?*", SYMLINK+="block/by-name/$env{PARTNAME}"
EOF
sudo -n chmod 0644 "${MNT}/etc/udev/rules.d/60-p3s-by-name.rules"
sudo -n tee "${MNT}/etc/udev/rules.d/70-p3s-touch-power.rules" > /dev/null <<'EOF'
ACTION=="add|change", SUBSYSTEM=="i2c", ATTR{name}=="s6sy761", TEST=="power/control", ATTR{power/control}="on"
EOF
sudo -n chmod 0644 "${MNT}/etc/udev/rules.d/70-p3s-touch-power.rules"

sudo -n mkdir -p "${MNT}/etc/systemd/network"
sudo -n cp "${RESCUE_DIR}/initramfs/etc/systemd/network/10-gadget.link" "${MNT}/etc/systemd/network/10-gadget.link"
sudo -n chmod 0644 "${MNT}/etc/systemd/network/10-gadget.link"

sudo -n tee "${MNT}/etc/systemd/system/p3s-gadget.service" > /dev/null <<'EOF'
[Unit]
Description=p3s USB Gadget Network Initializer
DefaultDependencies=no
After=local-fs.target
Before=network-pre.target ssh.service
Wants=network-pre.target

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/sbin/p3s-gadget-init

[Install]
WantedBy=sysinit.target
EOF

# NetworkManager: keep gadget USB interfaces unmanaged
sudo -n mkdir -p "${MNT}/etc/NetworkManager/conf.d"
sudo -n tee "${MNT}/etc/NetworkManager/conf.d/10-unmanaged-usb.conf" > /dev/null <<'EOF'
[keyfile]
unmanaged-devices=interface-name:ncm*;interface-name:rndis*;interface-name:usb*;interface-name:enx*
EOF

# Raise MAX77705 input/charge current limits to 2 A on boot
sudo -n tee "${MNT}/usr/local/bin/p3s-charge-setup" > /dev/null <<'EOF'
#!/bin/sh
CH=/sys/class/power_supply/max77705-charger
[ -d "$CH" ] || exit 0
echo 2000000 > "$CH/input_current_limit" 2>/dev/null || true
echo 2000000 > "$CH/constant_charge_current" 2>/dev/null || true
EOF
sudo -n chmod 0755 "${MNT}/usr/local/bin/p3s-charge-setup"
sudo -n tee "${MNT}/etc/systemd/system/p3s-charge.service" > /dev/null <<'EOF'
[Unit]
Description=p3s: raise MAX77705 charge + input current limits
After=multi-user.target

[Service]
Type=oneshot
ExecStart=/usr/local/bin/p3s-charge-setup
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
EOF
sudo -n mkdir -p "${MNT}/etc/systemd/system/multi-user.target.wants"
sudo -n ln -sf /etc/systemd/system/p3s-charge.service "${MNT}/etc/systemd/system/multi-user.target.wants/p3s-charge.service"

# Optional runtime-only BCM4389 firmware & NM connection provisioning (never committed to git)
WLAN_FW_DIR="${P3S_WLAN_FW_DIR:-${RESCUE_DIR}/firmware/p3s}"
WLAN_FW_MISSING=0
sudo -n mkdir -p "${MNT}/lib/firmware/brcm" "${MNT}/lib/firmware/brcm-p3s"
for fw_name in brcmfmac4389-pcie.bin brcmfmac4389-pcie.clm_blob brcmfmac4389-pcie.txt; do
    fw_src="${WLAN_FW_DIR}/${fw_name}"
    if [ -s "${fw_src}" ]; then
        sudo -n cp "${fw_src}" "${MNT}/lib/firmware/brcm/${fw_name}"
        sudo -n chmod 0644 "${MNT}/lib/firmware/brcm/${fw_name}"
        sudo -n chown 0:0 "${MNT}/lib/firmware/brcm/${fw_name}"
    else
        WLAN_FW_MISSING=1
    fi
done
if [ -s "${WLAN_FW_DIR}/BCM.samsung,p3s.hcd" ]; then
    sudo -n cp "${WLAN_FW_DIR}/BCM.samsung,p3s.hcd" "${MNT}/lib/firmware/brcm/BCM.samsung,p3s.hcd"
    sudo -n chmod 0644 "${MNT}/lib/firmware/brcm/BCM.samsung,p3s.hcd"
    sudo -n chown 0:0 "${MNT}/lib/firmware/brcm/BCM.samsung,p3s.hcd"
fi
if [ -d "${WLAN_FW_DIR}/alt" ]; then
    for fw_src in "${WLAN_FW_DIR}/alt/"*; do
        [ -s "${fw_src}" ] || continue
        fw_name="${fw_src##*/}"
        sudo -n cp "${fw_src}" "${MNT}/lib/firmware/brcm-p3s/${fw_name}"
        sudo -n chmod 0644 "${MNT}/lib/firmware/brcm-p3s/${fw_name}"
        sudo -n chown 0:0 "${MNT}/lib/firmware/brcm-p3s/${fw_name}"
    done
fi
if [ "${P3S_REQUIRE_WLAN_FW:-0}" = "1" ] && [ "${WLAN_FW_MISSING}" -ne 0 ]; then
    echo "ERROR: P3S_REQUIRE_WLAN_FW=1 and required BCM4389 firmware input(s) missing in ${WLAN_FW_DIR}" >&2
    exit 1
fi

if [ -e "${MNT}/lib/firmware/regulatory.db-upstream" ]; then
    sudo -n chroot "${MNT}" update-alternatives --set regulatory.db /lib/firmware/regulatory.db-upstream >> "${LOG}" 2>&1 || true
fi
sudo -n tee "${MNT}/etc/systemd/system/p3s-regdb.service" > /dev/null <<'EOF'
[Unit]
Description=p3s: reload cfg80211 regulatory.db from rootfs
After=local-fs.target
Before=NetworkManager.service wpa_supplicant.service

[Service]
Type=oneshot
ExecStart=/usr/sbin/iw reg reload
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
EOF
sudo -n ln -sf /etc/systemd/system/p3s-regdb.service "${MNT}/etc/systemd/system/multi-user.target.wants/p3s-regdb.service"

# Bring up Exynos2100 PCIe0/BCM4389 WLAN before NetworkManager on boot (#52)
sudo -n tee "${MNT}/etc/systemd/system/p3s-pcie-wlan.service" > /dev/null <<'EOF'
[Unit]
Description=p3s: staged Exynos2100 PCIe0/BCM4389 WLAN bring-up (#52)
After=local-fs.target p3s-gadget.service
Before=NetworkManager.service wpa_supplicant.service
Wants=network-pre.target
ConditionPathExists=/sys/bus/platform/devices/113b0000.pcie/stage

[Service]
Type=oneshot
TimeoutStartSec=30
ExecStart=/usr/sbin/p3s-pcie-init --target 7
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
EOF
sudo -n ln -sf /etc/systemd/system/p3s-pcie-wlan.service "${MNT}/etc/systemd/system/multi-user.target.wants/p3s-pcie-wlan.service"

# Bring up Exynos2100 Mali-G78 Panfrost GPU stages 1..4 before greetd on boot (#147, #157)
sudo -n tee "${MNT}/etc/systemd/system/p3s-gpu-init.service" > /dev/null <<'EOF'
[Unit]
Description=p3s: staged Exynos2100 Mali-G78 Panfrost GPU bring-up (#147)
After=local-fs.target p3s-gadget.service
Before=greetd.service
Wants=local-fs.target
ConditionPathExists=/sys/bus/platform/devices/18500000.gpu/stage

[Service]
Type=oneshot
TimeoutStartSec=30
ExecStart=/usr/sbin/p3s-gpu-init --target 4
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
EOF
sudo -n chmod 0644 "${MNT}/etc/systemd/system/p3s-gpu-init.service"
sudo -n ln -sf /etc/systemd/system/p3s-gpu-init.service "${MNT}/etc/systemd/system/multi-user.target.wants/p3s-gpu-init.service"

# Provision persistent s5123ap cellular daemon and MM1 D-Bus bridge (#252, #253, #256).
# Disable stock ModemManager.service so p3s-modem.service owns org.freedesktop.ModemManager1.
sudo -n cp "${SCRIPT_DIR}/p3s-modemd" "${MNT}/usr/local/sbin/p3s-modemd"
sudo -n chmod 0755 "${MNT}/usr/local/sbin/p3s-modemd"
sudo -n chown 0:0 "${MNT}/usr/local/sbin/p3s-modemd"
sudo -n cp "${RESCUE_DIR}/systemd/p3s-modem.service" "${MNT}/etc/systemd/system/p3s-modem.service"
sudo -n chmod 0644 "${MNT}/etc/systemd/system/p3s-modem.service"
sudo -n chown 0:0 "${MNT}/etc/systemd/system/p3s-modem.service"
sudo -n chroot "${MNT}" systemctl disable ModemManager.service >> "${LOG}" 2>&1 || true
sudo -n rm -f "${MNT}/etc/systemd/system/multi-user.target.wants/ModemManager.service"
sudo -n rm -f "${MNT}/etc/systemd/system/dbus-org.freedesktop.ModemManager1.service"
sudo -n ln -sf /etc/systemd/system/p3s-modem.service "${MNT}/etc/systemd/system/multi-user.target.wants/p3s-modem.service"
sudo -n ln -sf /etc/systemd/system/p3s-modem.service "${MNT}/etc/systemd/system/dbus-org.freedesktop.ModemManager1.service"

sudo -n mkdir -p "${MNT}/etc/NetworkManager/system-connections"
sudo -n chmod 0755 "${MNT}/etc/NetworkManager/system-connections"
sudo -n tee "${MNT}/etc/NetworkManager/system-connections/.p3s-wlan-placeholder" > /dev/null <<'EOF'
# Placeholder: operator WLAN .nmconnection profile is provisioned out-of-band
# via p3s-rescue/scripts/apply-network.sh or P3S_NM_CONNECTION_FILE (never committed to git).
EOF
sudo -n chmod 0644 "${MNT}/etc/NetworkManager/system-connections/.p3s-wlan-placeholder"
sudo -n chown 0:0 "${MNT}/etc/NetworkManager/system-connections/.p3s-wlan-placeholder"
sudo -n tee "${MNT}/etc/NetworkManager/system-connections/p3s-gsm.nmconnection" > /dev/null <<'EOF'
[connection]
id=p3s-gsm
uuid=37525beb-3f40-4436-a821-6d1b6b7de93c
type=gsm
autoconnect-retries=0

[gsm]
apn=internet

[ipv4]
dns-priority=100
method=auto
route-metric=700

[ipv6]
addr-gen-mode=default
dns-priority=100
method=auto
route-metric=700

[proxy]
EOF
sudo -n chmod 0600 "${MNT}/etc/NetworkManager/system-connections/p3s-gsm.nmconnection"
sudo -n chown 0:0 "${MNT}/etc/NetworkManager/system-connections/p3s-gsm.nmconnection"
if [ -n "${P3S_NM_CONNECTION_FILE:-}" ] && [ -r "${P3S_NM_CONNECTION_FILE}" ]; then
    NM_CONN_DST="${MNT}/etc/NetworkManager/system-connections/$(basename "${P3S_NM_CONNECTION_FILE}")"
    sudo -n cp "${P3S_NM_CONNECTION_FILE}" "${NM_CONN_DST}"
    sudo -n chmod 0600 "${NM_CONN_DST}"
    sudo -n chown 0:0 "${NM_CONN_DST}"
fi

# Ensure /run/sshd is created before sshd starts
sudo -n mkdir -p "${MNT}/etc/systemd/system/ssh.service.d"
sudo -n tee "${MNT}/etc/systemd/system/ssh.service.d/10-runtime-dir.conf" > /dev/null <<'EOF'
[Service]
ExecStartPre=/bin/mkdir -p -m 0755 /run/sshd
EOF

# Forward journal logs to kmsg so they stream over USB ACM console (/dev/ttyGS0)
sudo -n mkdir -p "${MNT}/etc/systemd/journald.conf.d"
sudo -n tee "${MNT}/etc/systemd/journald.conf.d/10-kmsg-forward.conf" > /dev/null <<'EOF'
[Journal]
ForwardToKmsg=yes
ForwardToConsole=yes
TTYPath=/dev/console
EOF

# Ensure /etc/dropbear exists with mode 0700 in every rootfs image (#162)
sudo -n mkdir -p "${MNT}/etc/dropbear"
sudo -n chmod 0700 "${MNT}/etc/dropbear"
sudo -n chown 0:0 "${MNT}/etc/dropbear"

# Install static dropbear fallback binary, emergency service on port 2222, and pre-generated host keys
DROPBEAR_SRC="${P3S_DROPBEAR_STATIC:-}"
if [ -z "${DROPBEAR_SRC}" ] || [ ! -f "${DROPBEAR_SRC}" ]; then
    for search_dir in "${OUTDIR}" "/var/tmp/p3s/build-out" "$(p3s_mb011_path "build")" /tmp/p3s-*; do
        [ -d "${search_dir}" ] || continue
        if [ -x "${search_dir}/work/root/usr/sbin/dropbear" ]; then
            DROPBEAR_SRC="${search_dir}/work/root/usr/sbin/dropbear"
            break
        fi
        DROPBEAR_SRC=$(find "${search_dir}" -maxdepth 4 -name dropbear -type f -perm /111 2>/dev/null | head -n 1 || true)
        [ -n "${DROPBEAR_SRC}" ] && [ -f "${DROPBEAR_SRC}" ] && break
    done
fi
DROPBEARKEY_BIN="${P3S_DROPBEARKEY:-}"
if [ -z "${DROPBEARKEY_BIN}" ] || [ ! -x "${DROPBEARKEY_BIN}" ]; then
    if [ -n "${DROPBEAR_SRC}" ] && [ -f "${DROPBEAR_SRC}" ]; then
        for cand in \
            "$(dirname "${DROPBEAR_SRC}")/../bin/dropbearkey" \
            "$(dirname "${DROPBEAR_SRC}")/dropbearkey"; do
            if [ -x "${cand}" ]; then
                DROPBEARKEY_BIN="${cand}"
                break
            fi
        done
    fi
fi
if [ -z "${DROPBEARKEY_BIN}" ] || [ ! -x "${DROPBEARKEY_BIN}" ]; then
    for search_dir in "${OUTDIR}" "/var/tmp/p3s/build-out" "$(p3s_mb011_path "build")" /tmp/p3s-*; do
        [ -d "${search_dir}" ] || continue
        if [ -x "${search_dir}/work/root/usr/bin/dropbearkey" ]; then
            DROPBEARKEY_BIN="${search_dir}/work/root/usr/bin/dropbearkey"
            break
        fi
        DROPBEARKEY_BIN=$(find "${search_dir}" -maxdepth 4 -name dropbearkey -type f -perm /111 2>/dev/null | head -n 1 || true)
        [ -n "${DROPBEARKEY_BIN}" ] && [ -x "${DROPBEARKEY_BIN}" ] && break
    done
fi
if [ -z "${DROPBEARKEY_BIN}" ] || [ ! -x "${DROPBEARKEY_BIN}" ]; then
    DROPBEARKEY_BIN=$(command -v dropbearkey 2>/dev/null || true)
fi

run_dropbearkey() {
    if [ "${HOST_ARCH}" != "aarch64" ] && file -b "${DROPBEARKEY_BIN}" 2>/dev/null | grep -qi 'aarch64'; then
        sudo -n qemu-aarch64 "${DROPBEARKEY_BIN}" "$@"
    else
        sudo -n "${DROPBEARKEY_BIN}" "$@"
    fi
}

if [ -n "${DROPBEAR_SRC}" ] && [ -f "${DROPBEAR_SRC}" ]; then
    sudo -n cp "${DROPBEAR_SRC}" "${MNT}/usr/sbin/dropbear-static"
    sudo -n chmod 0755 "${MNT}/usr/sbin/dropbear-static"
    sudo -n chown 0:0 "${MNT}/usr/sbin/dropbear-static"
    sudo -n tee "${MNT}/etc/systemd/system/dropbear-emergency.service" > /dev/null <<'EOF'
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
    if [ -z "${DROPBEARKEY_BIN}" ] || [ ! -x "${DROPBEARKEY_BIN}" ]; then
        echo "ERROR: dropbearkey not found to pre-generate host keys in /etc/dropbear (#162)" >&2
        exit 1
    fi
    step "Pre-generating Dropbear host keys in /etc/dropbear (#162)"
    for ktype in ed25519 ecdsa rsa; do
        kpath="${MNT}/etc/dropbear/dropbear_${ktype}_host_key"
        sudo -n rm -f "${kpath}"
        run_dropbearkey -t "${ktype}" -f "${kpath}" >> "${LOG}" 2>&1
        sudo -n chmod 0600 "${kpath}"
        sudo -n chown 0:0 "${kpath}"
    done
fi

# Enable services in chroot
sudo -n chroot "${MNT}" systemctl enable ssh.service ssh.socket greetd.service p3s-gadget.service systemd-timesyncd.service >> "${LOG}" 2>&1 || true
sudo -n mkdir -p "${MNT}/etc/systemd/system/graphical.target.wants" "${MNT}/etc/systemd/system/getty.target.wants" "${MNT}/etc/systemd/system/multi-user.target.wants" "${MNT}/etc/systemd/system/sysinit.target.wants"
sudo -n ln -sf /usr/lib/systemd/system/systemd-timesyncd.service "${MNT}/etc/systemd/system/sysinit.target.wants/systemd-timesyncd.service"
sudo -n ln -sf /usr/lib/systemd/system/greetd.service "${MNT}/etc/systemd/system/display-manager.service"
sudo -n ln -sf /usr/lib/systemd/system/greetd.service "${MNT}/etc/systemd/system/graphical.target.wants/display-manager.service"
sudo -n ln -sf /usr/lib/systemd/system/greetd.service "${MNT}/etc/systemd/system/graphical.target.wants/greetd.service"
sudo -n ln -sf /usr/lib/systemd/system/serial-getty@.service "${MNT}/etc/systemd/system/getty.target.wants/serial-getty@ttyGS0.service"
if [ -f "${MNT}/etc/systemd/system/dropbear-emergency.service" ]; then
    sudo -n ln -sf /etc/systemd/system/dropbear-emergency.service "${MNT}/etc/systemd/system/multi-user.target.wants/dropbear-emergency.service"
    sudo -n ln -sf /etc/systemd/system/dropbear-emergency.service "${MNT}/etc/systemd/system/sysinit.target.wants/dropbear-emergency.service"
fi

if [ "${STAGING_MODE}" = "1" ]; then
    step "Packing staged rootfs into ${IMAGE} (mkfs.ext4 -d)"
    sync
    rm -f "${IMAGE}"
    truncate -s "${IMAGE_SIZE_G}G" "${IMAGE}"
    sudo -n mkfs.ext4 -F -L "p3s-root" -b 4096 -m 1 -d "${MNT}" "${IMAGE}" >> "${LOG}" 2>&1
    sudo -n chown "$(id -u):$(id -g)" "${IMAGE}"
    sudo -n rm -rf "${MNT}"
    mkdir -p "${MNT}"
else
    step "Syncing and unmounting image"
    sync
    sudo -n umount -R "${MNT}"
fi

step "Checking filesystem"
e2fsck -f -y "${IMAGE}" >> "${LOG}" 2>&1 || true

step "Verifying image metadata"
ACTUAL_LABEL=$(e2label "${IMAGE}")
ACTUAL_SIZE=$(stat -c %s "${IMAGE}")
ACTUAL_SHA256=$(sha256sum "${IMAGE}" | awk '{print $1}')

echo "Image built successfully:"
echo "  Path:   ${IMAGE}"
echo "  Label:  ${ACTUAL_LABEL}"
echo "  Size:   ${ACTUAL_SIZE} bytes"
echo "  SHA256: ${ACTUAL_SHA256}"

(cd "${OUTDIR}" && sha256sum "${IMAGE_NAME}" > "${IMAGE_NAME}.sha256")
step "Done"
