#!/bin/bash
# SPDX-License-Identifier: GPL-2.0
#
# Verify the p3s Debian trixie arm64 + Phosh rootfs image on the build host.
#
# Usage:
#   p3s-rescue/scripts/verify-rootfs.sh [IMAGE_PATH]

set -uo pipefail
export PATH="/usr/sbin:/sbin:/usr/bin:/bin:${PATH}"

SCRIPT_DIR=$(cd -- "$(dirname -- "$0")" && pwd)
RESCUE_DIR=$(cd -- "${SCRIPT_DIR}/.." && pwd)
# shellcheck source=p3s-data-root.sh
. "${SCRIPT_DIR}/p3s-data-root.sh"
IMAGE="${1:-${P3S_ROOTFS_OUTDIR:-$(p3s_mb011_path "build")}/p3s-root.img}"

# shellcheck source=p3s-resolve-authkeys.sh
. "${SCRIPT_DIR}/p3s-resolve-authkeys.sh"
p3s_resolve_authkeys || exit 1
echo "Verifying rootfs authorized_keys against: ${AUTHKEYS}"

PASS=0
FAIL=0
ok()   { echo "PASS: $*"; PASS=$((PASS+1)); }
bad()  { echo "FAIL: $*"; FAIL=$((FAIL+1)); }
section() { echo; echo "### $*"; }

section "rootfs builder scripts & userdata identification"
for f in "${RESCUE_DIR}/scripts/build-rootfs.sh" \
         "${RESCUE_DIR}/scripts/p3s-phosh-session" \
         "${RESCUE_DIR}/scripts/deploy-omnipha.sh" \
         "${RESCUE_DIR}/scripts/test-deploy-omnipha.sh" \
         "${RESCUE_DIR}/initramfs/usr/sbin/p3s-gadget-init" \
         "${RESCUE_DIR}/initramfs/usr/sbin/p3s-find-userdata"; do
    if [ -x "${f}" ]; then ok "executable: ${f##*/}"; else bad "missing/not executable: ${f}"; fi
done
if grep -q 'libgstreamer1.0-0' "${RESCUE_DIR}/scripts/build-rootfs.sh" \
   && grep -q 'libgstreamer-plugins-base1.0-0' "${RESCUE_DIR}/scripts/build-rootfs.sh"; then
    ok "build-rootfs.sh includes libgstreamer1.0-0 and libgstreamer-plugins-base1.0-0 for rudder"
else
    bad "build-rootfs.sh missing libgstreamer1.0-0 or libgstreamer-plugins-base1.0-0"
fi
if grep -q 'firmware-mediatek' "${RESCUE_DIR}/scripts/build-rootfs.sh"; then
    ok "build-rootfs.sh includes firmware-mediatek for MT7612U (#257)"
else
    bad "build-rootfs.sh missing firmware-mediatek for MT7612U (#257)"
fi
if grep -q 'modemmanager' "${RESCUE_DIR}/scripts/build-rootfs.sh" \
   && grep -q 'python3-gi' "${RESCUE_DIR}/scripts/build-rootfs.sh" \
   && grep -q 'gir1.2-glib-2.0' "${RESCUE_DIR}/scripts/build-rootfs.sh" \
   && grep -q 'p3s-modemd' "${RESCUE_DIR}/scripts/build-rootfs.sh" \
   && grep -q 'p3s-modem.service' "${RESCUE_DIR}/scripts/build-rootfs.sh" \
   && grep -q 'p3s-gsm.nmconnection' "${RESCUE_DIR}/scripts/build-rootfs.sh" \
   && grep -q 'dbus-org.freedesktop.ModemManager1.service' "${RESCUE_DIR}/scripts/build-rootfs.sh"; then
    ok "build-rootfs.sh provisions modemmanager/python3-gi/gir1.2-glib-2.0, p3s-modemd, p3s-modem.service MM1 alias, and p3s-gsm.nmconnection (#256)"
else
    bad "build-rootfs.sh missing cellular packages, p3s-modemd/p3s-modem.service, or p3s-gsm.nmconnection (#256)"
fi
if ! grep -q 'scaling=@as \[\]' "${RESCUE_DIR}/scripts/build-rootfs.sh" \
   && grep -q 'rm -f "${MNT}/etc/dconf/db/local.d/01-osk-size"' "${RESCUE_DIR}/scripts/build-rootfs.sh" \
   && grep -q 'rm -f "${MNT}/usr/share/glib-2.0/schemas/99_p3s_osk_scaling.gschema.override"' "${RESCUE_DIR}/scripts/build-rootfs.sh"; then
    ok "build-rootfs.sh removes legacy mobi.phosh.osk empty-scaling workaround for v83 71x158 mm panel (#79)"
else
    bad "build-rootfs.sh still configures legacy mobi.phosh.osk empty-scaling workaround (#79)"
fi
if ! grep -qE 'psk=[A-Za-z0-9]{4,}|mindstorms' "${RESCUE_DIR}/scripts/build-rootfs.sh"; then
    ok "build-rootfs.sh contains zero hardcoded WLAN PSKs/credentials"
else
    bad "build-rootfs.sh contains hardcoded WLAN profile or PSK"
fi
if grep -q 'FORCE_PIXMAN="${P3S_FORCE_PIXMAN:-0}"' "${RESCUE_DIR}/scripts/build-rootfs.sh" \
   && grep -q 'if \[ "${FORCE_PIXMAN}" = "1" \]' "${RESCUE_DIR}/scripts/build-rootfs.sh" \
   && grep -q 'rm -f "${MNT}/etc/p3s-gpu-force-pixman"' "${RESCUE_DIR}/scripts/build-rootfs.sh"; then
    ok "build-rootfs.sh omits /etc/p3s-gpu-force-pixman by default and gates opt-out on P3S_FORCE_PIXMAN=1 (#147)"
else
    bad "build-rootfs.sh must gate /etc/p3s-gpu-force-pixman on P3S_FORCE_PIXMAN=1 and remove stale flag by default"
fi

UD_SIM=$(mktemp -d)
mkdir -p "${UD_SIM}/dev" "${UD_SIM}/sys/class/block/sda34" "${UD_SIM}/sys/class/block/sda13"
: > "${UD_SIM}/dev/sda34"
: > "${UD_SIM}/dev/sda13"
printf 'DEVNAME=sda34\nPARTN=34\nPARTNAME=userdata\nPARTUUID=0fc63daf-8483-4772-8e79-3d69d8477de4\n' > "${UD_SIM}/sys/class/block/sda34/uevent"
printf 'DEVNAME=sda13\nPARTN=13\nPARTNAME=boot\nPARTUUID=52444e41-494f-2044-626f-6f7400000000\n' > "${UD_SIM}/sys/class/block/sda13/uevent"
if P3S_DEV_DIR="${UD_SIM}/dev" P3S_SYSFS_DIR="${UD_SIM}/sys" \
   sh "${RESCUE_DIR}/initramfs/usr/sbin/p3s-find-userdata" | grep -q "PARTNAME=userdata PARTUUID=0fc63daf-8483-4772-8e79-3d69d8477de4"; then
    ok "p3s-find-userdata identifies userdata via PARTNAME + GPT PARTUUID"
else
    bad "p3s-find-userdata positive test failed"
fi
printf 'DEVNAME=sda34\nPARTN=34\nPARTNAME=userdata\n' > "${UD_SIM}/sys/class/block/sda34/uevent"
if ! P3S_DEV_DIR="${UD_SIM}/dev" P3S_SYSFS_DIR="${UD_SIM}/sys" \
     sh "${RESCUE_DIR}/initramfs/usr/sbin/p3s-find-userdata" >/dev/null 2>&1; then
    ok "p3s-find-userdata rejects entry missing GPT PARTUUID"
else
    bad "p3s-find-userdata failed to require GPT PARTUUID"
fi
rm -rf "${UD_SIM}"

OM_SIM=$(mktemp -d)
mkdir -p "${OM_SIM}/dri" "${OM_SIM}/bin" "${OM_SIM}/run" "${OM_SIM}/sysd" \
         "${OM_SIM}/omnipha/bin" "${OM_SIM}/omnipha/libexec" "${OM_SIM}/omnipha/share" "${OM_SIM}/omnipha/lib/aarch64-linux-gnu" \
         "${OM_SIM}/omnipha/lib/systemd/user/gnome-session@deck.target.d"
: > "${OM_SIM}/dri/card0"
: > "${OM_SIM}/persist"
cat <<'EOF' > "${OM_SIM}/bin/mock-phosh-session"
#!/bin/sh
printf 'EXEC=debian\nLD_LIBRARY_PATH=%s\nWLR_RENDERER=%s\n' "${LD_LIBRARY_PATH:-}" "${WLR_RENDERER:-}" > "${P3S_TEST_ENV_OUT}"
EOF
chmod 0755 "${OM_SIM}/bin/mock-phosh-session"
cat <<'EOF' > "${OM_SIM}/omnipha/bin/deck-session"
#!/bin/sh
printf 'EXEC=omnipha\nLD_LIBRARY_PATH=%s\nXDG_DATA_DIRS=%s\nWLR_RENDERER=%s\n' \
    "${LD_LIBRARY_PATH:-}" "${XDG_DATA_DIRS:-}" "${WLR_RENDERER:-}" > "${P3S_TEST_ENV_OUT}"
EOF
chmod 0755 "${OM_SIM}/omnipha/bin/deck-session"
: > "${OM_SIM}/omnipha/libexec/deck"
chmod 0755 "${OM_SIM}/omnipha/libexec/deck"
: > "${OM_SIM}/omnipha/lib/systemd/user/deck.service"
: > "${OM_SIM}/omnipha/lib/systemd/user/gnome-session@deck.target.d/session.conf"
: > "${OM_SIM}/use-omnipha"
if P3S_DRM_DIR="${OM_SIM}/dri" \
   P3S_OMNIPHA_FLAG="${OM_SIM}/use-omnipha" P3S_OMNIPHA_ROOT="${OM_SIM}/omnipha" P3S_SYSTEMD_USER_DIR="${OM_SIM}/sysd" \
   P3S_LOGGER_CMD=true P3S_SYSTEMCTL_CMD=true P3S_DBUS_UPDATE_CMD=true P3S_DMESG_CMD=true \
   P3S_FORCE_FLAG="${OM_SIM}/run/force" P3S_PERSIST_FORCE_FLAG="${OM_SIM}/persist" P3S_CARD_WAIT_SECS=1 \
   P3S_TEST_ENV_OUT="${OM_SIM}/omnipha.out" \
   sh "${RESCUE_DIR}/scripts/p3s-phosh-session" >/dev/null 2>&1 \
   && grep -q '^EXEC=omnipha$' "${OM_SIM}/omnipha.out" \
   && grep -q "^LD_LIBRARY_PATH=${OM_SIM}/omnipha/lib/aarch64-linux-gnu$" "${OM_SIM}/omnipha.out" \
   && grep -q '^WLR_RENDERER=pixman$' "${OM_SIM}/omnipha.out" \
   && [ -L "${OM_SIM}/sysd/deck.service" ] \
   && [ -L "${OM_SIM}/sysd/gnome-session@deck.target.d/session.conf" ] \
   && rm -f "${OM_SIM}/use-omnipha" \
   && P3S_DRM_DIR="${OM_SIM}/dri" P3S_PHOSH_SESSION_CMD="${OM_SIM}/bin/mock-phosh-session" \
      P3S_OMNIPHA_FLAG="${OM_SIM}/use-omnipha" P3S_OMNIPHA_ROOT="${OM_SIM}/omnipha" P3S_SYSTEMD_USER_DIR="${OM_SIM}/sysd" \
      P3S_LOGGER_CMD=true P3S_SYSTEMCTL_CMD=true P3S_DBUS_UPDATE_CMD=true P3S_DMESG_CMD=true \
      P3S_FORCE_FLAG="${OM_SIM}/run/force" P3S_PERSIST_FORCE_FLAG="${OM_SIM}/persist" P3S_CARD_WAIT_SECS=1 \
      P3S_TEST_ENV_OUT="${OM_SIM}/rollback.out" \
      sh "${RESCUE_DIR}/scripts/p3s-phosh-session" >/dev/null 2>&1 \
   && grep -q '^EXEC=debian$' "${OM_SIM}/rollback.out" \
   && [ ! -e "${OM_SIM}/sysd/deck.service" ] \
   && [ ! -e "${OM_SIM}/sysd/gnome-session@deck.target.d/session.conf" ]; then
    ok "p3s-phosh-session switches cleanly to /opt/omnipha when flag set and rolls back when removed"
else
    bad "p3s-phosh-session /opt/omnipha flag switch or rollback failed"
fi
rm -rf "${OM_SIM}"

section "ext4 image metadata"
if [ -s "${IMAGE}" ]; then
    ok "exists: ${IMAGE}"
else
    bad "missing rootfs image: ${IMAGE}"
    echo "Summary: ${PASS} passed, ${FAIL} failed"
    exit 1
fi

LABEL=$(e2label "${IMAGE}" 2>/dev/null || true)
if [ "${LABEL}" = "p3s-root" ]; then
    ok "ext4 label is p3s-root"
else
    bad "ext4 label is '${LABEL}', expected p3s-root"
fi

if e2fsck -n -f "${IMAGE}" >/dev/null 2>&1; then
    ok "e2fsck -n clean"
else
    bad "e2fsck -n reported errors"
fi

UNPACKED_MODE=0
MNT=$(mktemp -d /tmp/p3s-verify-rootfs.XXXXXX)
cleanup() {
    if mountpoint -q "${MNT}"; then
        sudo -n umount -R "${MNT}" >/dev/null 2>&1 || true
    fi
    if [ "${UNPACKED_MODE}" = "1" ]; then
        sudo -n rm -rf "${MNT}"
    else
        rm -rf "${MNT}"
    fi
}
trap cleanup EXIT

if ! sudo -n mount -o loop,ro "${IMAGE}" "${MNT}" >/dev/null 2>&1; then
    rmdir "${MNT}"
    MNT_BASE=$(dirname "${IMAGE}")
    [ -w "${MNT_BASE}" ] || MNT_BASE="/var/tmp"
    MNT=$(mktemp -d "${MNT_BASE}/.p3s-verify-rootfs.XXXXXX")
    UNPACKED_MODE=1
    sudo -n debugfs -R "rdump / ${MNT}" "${IMAGE}" >/dev/null 2>&1
    sudo -n find "${MNT}" -type d -exec chmod a+rx {} +
fi

section "Debian trixie arm64, user rescue, sudo, key-only SSH"
if grep -q "13" "${MNT}/etc/debian_version" 2>/dev/null || grep -q "trixie" "${MNT}/etc/os-release" 2>/dev/null; then
    ok "OS is Debian trixie (13)"
else
    bad "unexpected OS version in ${MNT}/etc/os-release"
fi
if [ "$(cat "${MNT}/etc/hostname" 2>/dev/null)" = "mb011" ] \
   && grep -q "^127\.0\.1\.1[[:space:]]\+mb011$" "${MNT}/etc/hosts" \
   && grep -q "^LABEL=p3s-root " "${MNT}/etc/fstab"; then
    ok "/etc/hostname=mb011, /etc/hosts=127.0.1.1 mb011, and /etc/fstab mounts LABEL=p3s-root"
else
    bad "hostname, hosts, or fstab mismatch"
fi
if [ -r "${MNT}/etc/locale.conf" ] \
   && [ "$(sudo -n stat -c %a "${MNT}/etc/locale.conf" 2>/dev/null)" = "644" ] \
   && grep -q '^LANG=C\.UTF-8$' "${MNT}/etc/locale.conf" \
   && [ -r "${MNT}/etc/default/locale" ] \
   && grep -q '^LANG=C\.UTF-8$' "${MNT}/etc/default/locale"; then
    ok "/etc/locale.conf (0644, LANG=C.UTF-8) and resolved /etc/default/locale configured (#165)"
else
    bad "/etc/locale.conf missing/wrong mode or /etc/default/locale dangling (#165)"
fi
GSM_NM="${MNT}/etc/NetworkManager/system-connections/p3s-gsm.nmconnection"
if [ -x "${MNT}/usr/bin/nmcli" ] \
   && [ -f "${MNT}/etc/NetworkManager/system-connections/.p3s-wlan-placeholder" ] \
   && sudo -n test -f "${GSM_NM}" \
   && [ "$(sudo -n stat -c %a "${GSM_NM}" 2>/dev/null)" = "600" ] \
   && sudo -n grep -q '^type=gsm$' "${GSM_NM}" \
   && sudo -n grep -q '^apn=internet$' "${GSM_NM}" \
   && sudo -n grep -q '^autoconnect-retries=0$' "${GSM_NM}" \
   && sudo -n grep -q '^route-metric=700$' "${GSM_NM}" \
   && ! find "${MNT}/etc/NetworkManager/system-connections" -maxdepth 1 -name '*.nmconnection' ! -name 'p3s-gsm.nmconnection' -print -quit | grep -q .; then
    ok "NetworkManager installed with p3s-gsm.nmconnection (0600, metric=700), WLAN placeholder, and zero baked-in WLAN .nmconnection/PSKs"
else
    bad "NetworkManager missing, p3s-gsm.nmconnection invalid, placeholder absent, or unexpected baked-in .nmconnection present"
fi
if grep -q "^rescue:x:1000:1000:" "${MNT}/etc/passwd"; then
    ok "user rescue has uid/gid 1000"
else
    bad "user rescue missing or wrong uid/gid"
fi
if [ "$(sudo -n stat -c %a "${MNT}/etc/sudoers.d/90-rescue" 2>/dev/null)" = "440" ] \
   && sudo -n grep -q "^rescue ALL=(ALL:ALL) NOPASSWD: ALL$" "${MNT}/etc/sudoers.d/90-rescue"; then
    ok "passwordless sudo (0440) configured for rescue"
else
    bad "sudoers.d/90-rescue missing or wrong mode"
fi
if sudo -n cmp -s "${AUTHKEYS}" "${MNT}/home/rescue/.ssh/authorized_keys" \
   && sudo -n cmp -s "${AUTHKEYS}" "${MNT}/root/.ssh/authorized_keys" \
   && [ "$(sudo -n stat -c %a "${MNT}/home/rescue/.ssh/authorized_keys")" = "600" ] \
   && [ "$(sudo -n stat -c %a "${MNT}/root/.ssh/authorized_keys")" = "600" ]; then
    ok "authorized_keys (0600) matches resolved operator file ${AUTHKEYS} for rescue and root"
else
    bad "authorized_keys missing or mismatched"
fi
if grep -q "^PasswordAuthentication no$" "${MNT}/etc/ssh/sshd_config.d/p3s-rescue.conf" \
   && grep -q "^PubkeyAuthentication yes$" "${MNT}/etc/ssh/sshd_config.d/p3s-rescue.conf" \
   && grep -q "^PermitRootLogin prohibit-password$" "${MNT}/etc/ssh/sshd_config.d/p3s-rescue.conf" \
   && sudo -n test -s "${MNT}/etc/ssh/ssh_host_ed25519_key"; then
    ok "sshd configured key-only with pre-generated host keys"
else
    bad "sshd key-only config or host keys missing"
fi
if { [ "${UNPACKED_MODE}" = "1" ] \
       && sudo -n debugfs -R "stat /etc/dropbear" "${IMAGE}" 2>/dev/null | grep -qE 'Type: directory[[:space:]]+Mode:[[:space:]]+0700\b'; } \
   || { [ "${UNPACKED_MODE}" != "1" ] \
       && sudo -n test -d "${MNT}/etc/dropbear" \
       && [ "$(sudo -n stat -c %a "${MNT}/etc/dropbear" 2>/dev/null)" = "700" ]; }; then
    ok "/etc/dropbear exists with mode 0700 (#162)"
else
    bad "/etc/dropbear missing or wrong mode (expected 0700) (#162)"
fi
DROPBEAR_OK=1
if ! sudo -n test -x "${MNT}/usr/sbin/dropbear-static" \
   || ! grep -q '^ExecStartPre=/bin/mkdir -p -m 0700 /etc/dropbear$' "${MNT}/etc/systemd/system/dropbear-emergency.service" 2>/dev/null \
   || ! sudo -n test -L "${MNT}/etc/systemd/system/multi-user.target.wants/dropbear-emergency.service" \
   || ! sudo -n test -L "${MNT}/etc/systemd/system/sysinit.target.wants/dropbear-emergency.service"; then
    DROPBEAR_OK=0
fi
VERIFY_DROPBEARKEY="${P3S_DROPBEARKEY:-}"
if [ -z "${VERIFY_DROPBEARKEY}" ] || [ ! -x "${VERIFY_DROPBEARKEY}" ]; then
    for search_dir in "$(dirname "${IMAGE}")" "/var/tmp/p3s/build-out" "$(p3s_mb011_path "build")" /tmp/p3s-*; do
        [ -d "${search_dir}" ] || continue
        if [ -x "${search_dir}/work/root/usr/bin/dropbearkey" ]; then
            VERIFY_DROPBEARKEY="${search_dir}/work/root/usr/bin/dropbearkey"
            break
        fi
        VERIFY_DROPBEARKEY=$(find "${search_dir}" -maxdepth 4 -name dropbearkey -type f -perm /111 2>/dev/null | head -n 1 || true)
        [ -n "${VERIFY_DROPBEARKEY}" ] && [ -x "${VERIFY_DROPBEARKEY}" ] && break
    done
fi
if [ -z "${VERIFY_DROPBEARKEY}" ] || [ ! -x "${VERIFY_DROPBEARKEY}" ]; then
    VERIFY_DROPBEARKEY=$(command -v dropbearkey 2>/dev/null || true)
fi
dropbear_key_valid() {
    local kf="$1"
    sudo -n test -s "${kf}" || return 1
    [ "$(sudo -n stat -c %a "${kf}" 2>/dev/null)" = "600" ] || return 1
    [ -n "${VERIFY_DROPBEARKEY}" ] && [ -x "${VERIFY_DROPBEARKEY}" ] || return 1
    if [ "$(uname -m)" != "aarch64" ] && file -b "${VERIFY_DROPBEARKEY}" 2>/dev/null | grep -qi 'aarch64'; then
        sudo -n qemu-aarch64 "${VERIFY_DROPBEARKEY}" -y -f "${kf}" >/dev/null 2>&1
    else
        sudo -n "${VERIFY_DROPBEARKEY}" -y -f "${kf}" >/dev/null 2>&1
    fi
}
for ktype in ed25519 ecdsa rsa; do
    if ! dropbear_key_valid "${MNT}/etc/dropbear/dropbear_${ktype}_host_key"; then
        DROPBEAR_OK=0
    fi
done
if [ "${DROPBEAR_OK}" -eq 1 ]; then
    ok "dropbear-emergency.service (ExecStartPre) and pre-generated host keys (ed25519/ecdsa/rsa, 0600, dropbearkey -y valid) configured (#162)"
else
    bad "dropbear-emergency.service, ExecStartPre, or pre-generated Dropbear host keys invalid/missing (#162)"
fi

section "Omnipha / Phosh, Pixman on simpledrm, greetd autologin, minimal GTK4 apps, USB gadget (#51, #70)"
if [ -x "${MNT}/usr/bin/deck-session" ]; then
    for bin in usr/bin/deck-session usr/libexec/deck usr/bin/keel usr/bin/rudder usr/bin/dconf usr/bin/grim usr/bin/wlr-randr usr/sbin/greetd usr/local/bin/p3s-phosh-session usr/local/bin/p3s-phosh-check; do
        if [ -x "${MNT}/${bin}" ]; then ok "exists: /${bin}"; else bad "missing: /${bin}"; fi
    done
    if [ ! -e "${MNT}/etc/p3s-use-omnipha" ]; then
        ok "Omnipha /usr defaults active without /etc/p3s-use-omnipha flag"
    else
        bad "/etc/p3s-use-omnipha should not be required in default Omnipha rootfs"
    fi
    if [ "$(readlink "${MNT}/usr/share/applications/sm.puri.OSK0.desktop" 2>/dev/null || true)" = "/etc/alternatives/Phosh-OSK" ] \
       && [ "$(readlink "${MNT}/etc/alternatives/Phosh-OSK" 2>/dev/null || true)" = "/usr/share/rudder/rudder.desktop" ] \
       && [ "$(readlink "${MNT}/usr/lib/systemd/user/mobi.phosh.OSK.service" 2>/dev/null || true)" = "/etc/alternatives/Phosh-OSK.service" ] \
       && [ "$(readlink "${MNT}/etc/alternatives/Phosh-OSK.service" 2>/dev/null || true)" = "/usr/share/rudder/rudder.service" ]; then
        ok "Phosh-OSK alternatives point to rudder.desktop and rudder.service"
    else
        bad "Phosh-OSK alternatives do not point to rudder"
    fi
else
    for bin in usr/bin/phosh-session usr/bin/phoc usr/bin/squeekboard usr/bin/dconf usr/bin/grim usr/bin/wlr-randr usr/sbin/greetd usr/local/bin/p3s-phosh-session usr/local/bin/p3s-phosh-check; do
        if [ -x "${MNT}/${bin}" ]; then ok "exists: /${bin}"; else bad "missing: /${bin}"; fi
    done
fi
CHECK_EXPECTED=$(mktemp)
awk '
    !cap && /usr\/local\/bin\/p3s-phosh-check/ && /<<.?EOF.?/ { cap=1; next }
    cap && /^EOF$/ { exit }
    cap { print }
' "${RESCUE_DIR}/scripts/build-rootfs.sh" > "${CHECK_EXPECTED}"
if [ -s "${CHECK_EXPECTED}" ] \
   && sh -n "${CHECK_EXPECTED}" >/dev/null 2>&1 \
   && grep -q 'shell=running' "${CHECK_EXPECTED}" \
   && grep -q 'shell=down' "${CHECK_EXPECTED}" \
   && grep -q '/usr/bin/keel' "${CHECK_EXPECTED}" \
   && grep -q '/usr/libexec/deck' "${CHECK_EXPECTED}" \
   && grep -q '/usr/bin/rudder' "${CHECK_EXPECTED}" \
   && sudo -n cmp -s "${CHECK_EXPECTED}" "${MNT}/usr/local/bin/p3s-phosh-check"; then
    ok "p3s-phosh-check in rootfs matches build-rootfs.sh heredoc and probes /proc/*/exe (#160)"
else
    bad "p3s-phosh-check in rootfs missing, outdated vs build-rootfs.sh, or lacks /proc/*/exe probe (#160)"
fi
rm -f "${CHECK_EXPECTED}"
for app_spec in \
    "usr/bin/kgx|usr/share/applications/org.gnome.Console.desktop" \
    "usr/bin/nautilus|usr/share/applications/org.gnome.Nautilus.desktop" \
    "usr/bin/epiphany|usr/share/applications/org.gnome.Epiphany.desktop" \
    "usr/bin/phosh-mobile-settings|usr/share/applications/mobi.phosh.MobileSettings.desktop" \
    "usr/bin/gnome-control-center|usr/share/applications/org.gnome.Settings.desktop" \
    "usr/bin/gnome-text-editor|usr/share/applications/org.gnome.TextEditor.desktop" \
    "usr/bin/gnome-calculator|usr/share/applications/org.gnome.Calculator.desktop" \
    "usr/bin/gnome-clocks|usr/share/applications/org.gnome.clocks.desktop"; do
    app_bin="${app_spec%%|*}"
    app_desk="${app_spec#*|}"
    if [ -x "${MNT}/${app_bin}" ] && [ -f "${MNT}/${app_desk}" ]; then
        ok "minimal app installed: /${app_bin} & /${app_desk}"
    else
        bad "minimal app missing: /${app_bin} or /${app_desk}"
    fi
done
if grep -q 'command = "/usr/local/bin/p3s-phosh-session"' "${MNT}/etc/greetd/config.toml" \
   && grep -q 'user = "rescue"' "${MNT}/etc/greetd/config.toml" \
   && [ -f "${MNT}/var/lib/systemd/linger/rescue" ] \
   && grep -q "Conflicts=getty@tty1.service" "${MNT}/etc/systemd/system/greetd.service.d/after-runtime.conf" \
   && grep -q "systemd-udev-trigger.service" "${MNT}/etc/systemd/system/greetd.service.d/after-runtime.conf" \
   && grep -q "p3s-decon-unmask.service" "${MNT}/etc/systemd/system/greetd.service.d/after-runtime.conf"; then
    ok "greetd autologin configured for rescue with linger and udev/decon/runtime ordering"
else
    bad "greetd autologin or linger/ordering config invalid"
fi
if grep -q '^WLR_RENDERER=pixman$' "${MNT}/etc/environment" \
   && grep -q '^LIBGL_ALWAYS_SOFTWARE=1$' "${MNT}/etc/environment" \
   && grep -q '^GSK_RENDERER=cairo$' "${MNT}/etc/environment" \
   && grep -q '^WLR_RENDERER=pixman$' "${MNT}/etc/environment.d/90-p3s-pixman.conf" \
   && grep -q '^LIBGL_ALWAYS_SOFTWARE=1$' "${MNT}/etc/environment.d/90-p3s-pixman.conf" \
   && grep -q '^GSK_RENDERER=cairo$' "${MNT}/etc/environment.d/90-p3s-pixman.conf"; then
    ok "Pixman/Cairo software environment configured in /etc/environment and /etc/environment.d/"
else
    bad "Pixman/Cairo software environment missing in /etc/environment or /etc/environment.d/"
fi
if [ -s "${MNT}/etc/dconf/db/local" ] \
   && grep -q "idle-delay=uint32 300" "${MNT}/etc/dconf/db/local.d/00-no-lock" \
   && grep -q "idle-activation-enabled=true" "${MNT}/etc/dconf/db/local.d/00-no-lock" \
   && grep -q "lock-enabled=false" "${MNT}/etc/dconf/db/local.d/00-no-lock" \
   && grep -q "lock-delay=uint32 0" "${MNT}/etc/dconf/db/local.d/00-no-lock" \
   && grep -q "idle-dim=false" "${MNT}/etc/dconf/db/local.d/00-no-lock" \
   && grep -q "sleep-inactive-ac-type='nothing'" "${MNT}/etc/dconf/db/local.d/00-no-lock" \
   && grep -q "require-unlock=false" "${MNT}/etc/dconf/db/local.d/00-no-lock" \
   && [ ! -e "${MNT}/etc/dconf/db/local.d/01-osk-size" ] \
   && [ ! -e "${MNT}/usr/share/glib-2.0/schemas/99_p3s_osk_scaling.gschema.override" ] \
   && [ -s "${MNT}/usr/share/backgrounds/gnome/blobs-d.svg" ] \
   && [ -s "${MNT}/usr/share/backgrounds/gnome/blobs-l.svg" ] \
   && grep -q "xwayland = false" "${MNT}/etc/phosh/phoc.ini" \
   && grep -q "mode = 1440x3200" "${MNT}/etc/phosh/phoc.ini" \
   && grep -q "disable-lock-screen=true" "${MNT}/usr/share/glib-2.0/schemas/99_p3s_no_lockscreen.gschema.override" \
   && grep -q "require-unlock=false" "${MNT}/usr/share/glib-2.0/schemas/99_p3s_no_lockscreen.gschema.override" \
   && grep -q "idle-activation-enabled=true" "${MNT}/usr/share/glib-2.0/schemas/99_p3s_no_lockscreen.gschema.override" \
   && grep -q "idle-delay=300" "${MNT}/usr/share/glib-2.0/schemas/99_p3s_no_lockscreen.gschema.override" \
   && ( [ ! -f "${MNT}/usr/share/glib-2.0/schemas/00_mobi.Phosh.gschema.override" ] || grep -q "^idle-delay=300$" "${MNT}/usr/share/glib-2.0/schemas/00_mobi.Phosh.gschema.override" ) \
   && grep -q 'ATTR{power/control}="on"' "${MNT}/etc/udev/rules.d/70-p3s-touch-power.rules"; then
    EXPECTED_EXEC="/usr/libexec/phosh --unlocked"
    if [ -x "${MNT}/usr/libexec/deck" ]; then
        EXPECTED_EXEC="/usr/libexec/deck --unlocked"
    fi
    if grep -q "Exec=${EXPECTED_EXEC}" "${MNT}/usr/share/applications/mobi.phosh.Shell.desktop" \
       && grep -q "ExecStart=${EXPECTED_EXEC}" "${MNT}/etc/systemd/user/mobi.phosh.Shell.service.d/10-p3s-unlocked.conf"; then
        ok "Shell configured for 1440x3200, gnome-backgrounds, compiled dconf local db (300s idle-blank/no-lock), s6sy761 power/control=on, and ${EXPECTED_EXEC}"
    else
        bad "Shell unlocked launcher mismatch (expected ${EXPECTED_EXEC})"
    fi
else
    bad "Phosh/Deck mode, backgrounds, dconf db, or 300s idle/touch-power override invalid"
fi
if command -v qemu-aarch64 >/dev/null 2>&1; then
    if QEMU_LD_PREFIX="${MNT}" qemu-aarch64 "${MNT}/usr/bin/glib-compile-schemas" --strict --dry-run "${MNT}/usr/share/glib-2.0/schemas" >/dev/null 2>&1; then
        ok "glib-compile-schemas --strict --dry-run passed under qemu-aarch64"
    else
        bad "glib-compile-schemas --strict --dry-run failed"
    fi
fi
PH_SIM=$(mktemp -d)
mkdir -p "${PH_SIM}/dri" "${PH_SIM}/bin" "${PH_SIM}/run"
: > "${PH_SIM}/dri/card0"
cat <<'EOF' > "${PH_SIM}/bin/mock-phosh-session"
#!/bin/sh
printf 'WLR_RENDERER=%s\nLIBGL_ALWAYS_SOFTWARE=%s\nGSK_RENDERER=%s\nWLR_RENDER_DRM_DEVICE=%s\nWLR_BACKENDS=%s\nXDG_SESSION_TYPE=%s\n' \
    "${WLR_RENDERER:-}" "${LIBGL_ALWAYS_SOFTWARE:-}" "${GSK_RENDERER:-}" "${WLR_RENDER_DRM_DEVICE:-}" "${WLR_BACKENDS:-}" "${XDG_SESSION_TYPE:-}" > "${P3S_TEST_ENV_OUT}"
exit 0
EOF
chmod 0755 "${PH_SIM}/bin/mock-phosh-session"
if P3S_DRM_DIR="${PH_SIM}/dri" \
   P3S_PHOSH_SESSION_CMD="${PH_SIM}/bin/mock-phosh-session" \
   P3S_OMNIPHA_FLAG="${PH_SIM}/no-such-flag" \
   P3S_LOGGER_CMD=true P3S_SYSTEMCTL_CMD=true P3S_DBUS_UPDATE_CMD=true P3S_DMESG_CMD=true \
   P3S_FORCE_FLAG="${PH_SIM}/run/force" P3S_PERSIST_FORCE_FLAG="${PH_SIM}/persist" \
   P3S_CARD_WAIT_SECS=1 P3S_TEST_ENV_OUT="${PH_SIM}/env.out" \
   WLR_RENDER_DRM_DEVICE="/dev/dri/renderD128" \
   sh "${MNT}/usr/local/bin/p3s-phosh-session" >/dev/null 2>&1 \
   && grep -q '^WLR_RENDERER=pixman$' "${PH_SIM}/env.out" \
   && grep -q '^LIBGL_ALWAYS_SOFTWARE=1$' "${PH_SIM}/env.out" \
   && grep -q '^GSK_RENDERER=cairo$' "${PH_SIM}/env.out" \
   && grep -q '^WLR_RENDER_DRM_DEVICE=$' "${PH_SIM}/env.out" \
   && grep -q '^WLR_BACKENDS=drm,libinput$' "${PH_SIM}/env.out" \
   && grep -q '^XDG_SESSION_TYPE=wayland$' "${PH_SIM}/env.out"; then
    ok "p3s-phosh-session selects Pixman/Cairo on simpledrm card0 when renderD128 is absent"
else
    bad "p3s-phosh-session Pixman fallback simulation failed"
fi
: > "${PH_SIM}/dri/renderD128"
cat <<'EOF' > "${PH_SIM}/bin/timeout"
#!/bin/sh
echo "Mali-G78 (Panfrost)"
EOF
chmod 0755 "${PH_SIM}/bin/timeout"
if PATH="${PH_SIM}/bin:${PATH}" \
   P3S_DRM_DIR="${PH_SIM}/dri" \
   P3S_PHOSH_SESSION_CMD="${PH_SIM}/bin/mock-phosh-session" \
   P3S_OMNIPHA_FLAG="${PH_SIM}/no-such-flag" \
   P3S_LOGGER_CMD=true P3S_SYSTEMCTL_CMD=true P3S_DBUS_UPDATE_CMD=true P3S_DMESG_CMD=true \
   P3S_FORCE_FLAG="${PH_SIM}/run/force" P3S_PERSIST_FORCE_FLAG="${PH_SIM}/persist" \
   P3S_CARD_WAIT_SECS=1 P3S_TEST_ENV_OUT="${PH_SIM}/gles2.out" \
   LIBGL_ALWAYS_SOFTWARE=1 GSK_RENDERER=cairo \
   sh "${MNT}/usr/local/bin/p3s-phosh-session" >/dev/null 2>&1 \
   && grep -q '^WLR_RENDERER=gles2$' "${PH_SIM}/gles2.out" \
   && grep -q "^WLR_RENDER_DRM_DEVICE=${PH_SIM}/dri/renderD128$" "${PH_SIM}/gles2.out" \
   && grep -q '^LIBGL_ALWAYS_SOFTWARE=$' "${PH_SIM}/gles2.out" \
   && grep -q '^GSK_RENDERER=$' "${PH_SIM}/gles2.out"; then
    ok "p3s-phosh-session selects Panfrost gles2 on renderD128 when persistent Pixman flag is absent"
else
    bad "p3s-phosh-session Panfrost gles2 selection simulation failed"
fi
rm -rf "${PH_SIM}"
if [ -x "${MNT}/usr/sbin/p3s-gadget-init" ] \
   && grep -q '172.16.42.2' "${MNT}/usr/sbin/p3s-gadget-init" \
   && grep -q 'NamePolicy=keep kernel' "${MNT}/etc/systemd/network/10-gadget.link" \
   && grep -q 'unmanaged-devices=interface-name:ncm\*' "${MNT}/etc/NetworkManager/conf.d/10-unmanaged-usb.conf"; then
    ok "USB gadget systemd service keeps 172.16.42.2 and kernel names unmanaged by NM"
else
    bad "USB gadget systemd integration invalid"
fi
if [ -x "${MNT}/usr/sbin/p3s-blockmap" ] \
   && [ -x "${MNT}/usr/sbin/p3s-flash-boot" ] \
   && [ -x "${MNT}/usr/sbin/p3s-flash-rootfs" ] \
   && [ -x "${MNT}/usr/sbin/p3s-ufs-stress" ] \
   && [ -x "${MNT}/usr/sbin/p3s-reboot-recovery" ] \
   && [ -x "${MNT}/usr/sbin/p3s-find-userdata" ] \
   && grep -q 'SYMLINK+="block/by-name/\$env{PARTNAME}"' "${MNT}/etc/udev/rules.d/60-p3s-by-name.rules"; then
    ok "p3s rescue utilities (incl. 64-bit flash/stress, blockmap, udev by-name rule) installed in rootfs"
else
    bad "missing p3s rescue utilities or udev by-name rule in rootfs"
fi
if [ -x "${MNT}/usr/sbin/p3s-pcie-init" ] \
   && [ -r "${MNT}/usr/lib/p3s-pcie.sh" ] \
   && [ -r "${MNT}/etc/systemd/system/p3s-pcie-wlan.service" ] \
   && [ -L "${MNT}/etc/systemd/system/multi-user.target.wants/p3s-pcie-wlan.service" ] \
   && grep -q 'ExecStart=/usr/sbin/p3s-pcie-init --target 7' "${MNT}/etc/systemd/system/p3s-pcie-wlan.service" \
   && grep -q 'Before=NetworkManager.service' "${MNT}/etc/systemd/system/p3s-pcie-wlan.service"; then
    ok "p3s-pcie-wlan.service enabled before NetworkManager.service with p3s-pcie-init --target 7 (#52)"
else
    bad "p3s-pcie-wlan.service or p3s-pcie-init helper missing/disabled in rootfs"
fi
LOCAL_FW_DIR="${P3S_WLAN_FW_DIR:-${RESCUE_DIR}/firmware/p3s}"
if [ -s "${LOCAL_FW_DIR}/brcmfmac4389-pcie.bin" ] \
   && [ -s "${LOCAL_FW_DIR}/brcmfmac4389-pcie.clm_blob" ] \
   && [ -s "${LOCAL_FW_DIR}/brcmfmac4389-pcie.txt" ]; then
    if [ -s "${MNT}/lib/firmware/brcm/brcmfmac4389-pcie.bin" ] \
       && [ -s "${MNT}/lib/firmware/brcm/brcmfmac4389-pcie.clm_blob" ] \
       && [ -s "${MNT}/lib/firmware/brcm/brcmfmac4389-pcie.txt" ] \
       && [ -s "${MNT}/lib/firmware/brcm-p3s/bcmdhd_sta.bin_c1" ]; then
        ok "BCM4389 firmware/CLM/NVRAM staged in rootfs /lib/firmware/brcm/ and brcm-p3s/"
    else
        bad "BCM4389 firmware/CLM/NVRAM missing in rootfs despite local inputs in ${LOCAL_FW_DIR}"
    fi
fi
if [ -s "${MNT}/lib/firmware/mediatek/mt7662.bin" ] \
   && [ -s "${MNT}/lib/firmware/mediatek/mt7662_rom_patch.bin" ] \
   && [ -e "${MNT}/lib/firmware/mt7662.bin" ] \
   && [ -e "${MNT}/lib/firmware/mt7662_rom_patch.bin" ]; then
    ok "MediaTek MT7662 firmware (mt7662.bin, mt7662_rom_patch.bin) staged in rootfs via firmware-mediatek (#257)"
else
    bad "MediaTek MT7662 firmware missing in rootfs (#257)"
fi
if [ -x "${MNT}/usr/sbin/p3s-gpu-init" ] \
   && [ -r "${MNT}/usr/lib/p3s-gpu.sh" ] \
   && [ -x "${MNT}/usr/sbin/p3s-gpu-accept" ] \
   && [ -x "${MNT}/usr/bin/glmark2-es2-wayland" ]; then
    if [ "${P3S_FORCE_PIXMAN:-0}" = "1" ]; then
        if [ -f "${MNT}/etc/p3s-gpu-force-pixman" ]; then
            ok "GPU tools present and /etc/p3s-gpu-force-pixman created for P3S_FORCE_PIXMAN=1"
        else
            bad "P3S_FORCE_PIXMAN=1 set but /etc/p3s-gpu-force-pixman missing in rootfs"
        fi
    elif [ ! -e "${MNT}/etc/p3s-gpu-force-pixman" ]; then
        ok "GPU tools (p3s-gpu-init, p3s-gpu-accept, glmark2-es2-wayland) present and /etc/p3s-gpu-force-pixman absent by default (GLES2 on renderD128)"
    else
        bad "fresh rootfs must not contain /etc/p3s-gpu-force-pixman when P3S_FORCE_PIXMAN!=1"
    fi
else
    bad "missing GPU tools (p3s-gpu-init, p3s-gpu-accept) or glmark2-es2-wayland in rootfs"
fi
GPU_UNIT="${MNT}/etc/systemd/system/p3s-gpu-init.service"
GPU_WANT="${MNT}/etc/systemd/system/multi-user.target.wants/p3s-gpu-init.service"
GPU_WANT_TARGET=$(readlink "${GPU_WANT}" 2>/dev/null || true)
if [ -r "${GPU_UNIT}" ] \
   && [ "$(sudo -n stat -c %a "${GPU_UNIT}" 2>/dev/null)" = "644" ] \
   && [ -L "${GPU_WANT}" ] \
   && { [ "${GPU_WANT_TARGET}" = "/etc/systemd/system/p3s-gpu-init.service" ] || [ "${GPU_WANT_TARGET}" = "../p3s-gpu-init.service" ]; } \
   && grep -q 'ExecStart=/usr/sbin/p3s-gpu-init --target 4' "${GPU_UNIT}" \
   && grep -q 'Before=greetd.service' "${GPU_UNIT}" \
   && grep -q 'ConditionPathExists=/sys/bus/platform/devices/18500000.gpu/stage' "${GPU_UNIT}"; then
    ok "p3s-gpu-init.service enabled before greetd.service with p3s-gpu-init --target 4 (#147, #157)"
else
    bad "p3s-gpu-init.service missing, not linked in multi-user.target.wants, or misconfigured"
fi
MODEM_UNIT="${MNT}/etc/systemd/system/p3s-modem.service"
MODEM_WANT="${MNT}/etc/systemd/system/multi-user.target.wants/p3s-modem.service"
MODEM_WANT_TARGET=$(readlink "${MODEM_WANT}" 2>/dev/null || true)
MODEM_ALIAS="${MNT}/etc/systemd/system/dbus-org.freedesktop.ModemManager1.service"
MODEM_ALIAS_TARGET=$(readlink "${MODEM_ALIAS}" 2>/dev/null || true)
if [ -x "${MNT}/usr/local/sbin/p3s-modemd" ] \
   && [ -x "${MNT}/usr/bin/mmcli" ] \
   && [ -f "${MNT}/usr/lib/python3/dist-packages/gi/__init__.py" ] \
   && [ -r "${MODEM_UNIT}" ] \
   && [ "$(sudo -n stat -c %a "${MODEM_UNIT}" 2>/dev/null)" = "644" ] \
   && sudo -n cmp -s "${RESCUE_DIR}/scripts/p3s-modemd" "${MNT}/usr/local/sbin/p3s-modemd" \
   && sudo -n cmp -s "${RESCUE_DIR}/systemd/p3s-modem.service" "${MODEM_UNIT}" \
   && [ -L "${MODEM_WANT}" ] \
   && { [ "${MODEM_WANT_TARGET}" = "/etc/systemd/system/p3s-modem.service" ] || [ "${MODEM_WANT_TARGET}" = "../p3s-modem.service" ]; } \
   && [ -L "${MODEM_ALIAS}" ] \
   && { [ "${MODEM_ALIAS_TARGET}" = "/etc/systemd/system/p3s-modem.service" ] || [ "${MODEM_ALIAS_TARGET}" = "p3s-modem.service" ]; } \
   && [ ! -e "${MNT}/etc/systemd/system/multi-user.target.wants/ModemManager.service" ]; then
    ok "p3s-modemd, p3s-modem.service (0644), MM1 D-Bus alias, mmcli, and python3-gi installed with stock ModemManager disabled (#256)"
else
    bad "p3s-modemd, p3s-modem.service, MM1 D-Bus alias, mmcli, or python3-gi missing/misconfigured (#256)"
fi
if [ -f "${MNT}/opt/mesa-g78/lib/aarch64-linux-gnu/libgallium-25.0.7.so" ]; then
    if strings "${MNT}/opt/mesa-g78/lib/aarch64-linux-gnu/libgallium-25.0.7.so" | grep -x 'Mali-G78' >/dev/null \
       && [ -f "${MNT}/opt/mesa-g78/share/glvnd/egl_vendor.d/50_mesa.json" ]; then
        ok "/opt/mesa-g78 Mali-G78 driver and EGL vendor JSON installed in rootfs"
    else
        bad "/opt/mesa-g78 missing Mali-G78 string or 50_mesa.json"
    fi
fi
if [ -n "${P3S_OMNIPHA_TREE:-}" ]; then
    if [ -x "${MNT}/opt/omnipha/bin/keel" ] \
       && [ -x "${MNT}/opt/omnipha/libexec/deck" ] \
       && [ -x "${MNT}/opt/omnipha/bin/rudder" ] \
       && [ -x "${MNT}/opt/omnipha/bin/deck-session" ] \
       && [ -f "${MNT}/opt/omnipha/share/glib-2.0/schemas/gschemas.compiled" ] \
       && find "${MNT}/opt/omnipha/share/glib-2.0/schemas/gschemas.compiled" -perm -0004 | grep -q . \
       && [ -e "${MNT}/usr/lib/aarch64-linux-gnu/libgstreamer-1.0.so.0" ] \
       && [ -e "${MNT}/usr/lib/aarch64-linux-gnu/libgstapp-1.0.so.0" ]; then
        ok "optional /opt/omnipha tree, world-readable schemas, and gstreamer runtime libs staged in rootfs"
    else
        bad "/opt/omnipha tree missing required binaries, world-readable schemas, or gstreamer runtime libs despite P3S_OMNIPHA_TREE=${P3S_OMNIPHA_TREE}"
    fi
fi

echo
echo "Summary: ${PASS} passed, ${FAIL} failed"
[ "${FAIL}" -eq 0 ]
