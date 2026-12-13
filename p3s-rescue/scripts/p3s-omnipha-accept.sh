#!/bin/bash
# SPDX-License-Identifier: GPL-2.0
#
# p3s-omnipha-accept.sh — Single-command host-driven post-deploy acceptance for
# Omnipha /usr stack (keel/deck/rudder) on mb011 over SSH (#70).
#
# Measurements collected in one SSH invocation (read-only except optional
# display wake, launching gnome-text-editor to focus a text field, transient
# sm.puri.OSK0 SetVisible true->false toggle, and /tmp grim PNGs cleaned up):
#   1. /proc/<pid>/exe for keel (/usr/bin/keel), deck (/usr/libexec/deck --unlocked),
#      and rudder (/usr/bin/rudder)
#   2. dpkg versions for keel, deck, deck-common, deck-mobile-tweaks,
#      deck-plugins, rudder, rudder-common
#   3. Display wake if idle-blanked (wlr-randr --on + synthetic /dev/uinput tap),
#      followed by post-wake wlr-randr output name, Physical size (71x158 mm),
#      Enabled state, and /sys/class/backlight/* state (bl_power == 0)
#   4. p3s-touch-accept.sh result
#   5. Baseline grim screenshot before opening gnome-text-editor -> launch
#      /usr/bin/gnome-text-editor for text focus -> SetVisible true if OSK not
#      already visible -> grim screenshot -> kill editor & SetVisible false;
#      host stdlib PNG check verifies bottom ~35% pixels differ from baseline
#      with structured keyboard contrast (OSK_VISIBLE_PIXELS=yes/no)
#   6. Scheduled greetd crash-restarts in systemd journal (full boot standalone;
#      after deploy's exact boot-journal cursor checkpoint when --after-cursor
#      is passed; deliberate `systemctl restart greetd` is not a Scheduled
#      restart job). Fallback --since time filtering has wall-clock/boundary limits.
#   7. Unexpected session crashes of keel/deck/rudder (exit != 0 / core /
#      Broken pipe in user journal + coredump journal)
#   8. Single-line PASS/FAIL summary with non-zero exit on FAIL
#
# Usage:
#   p3s-rescue/scripts/p3s-omnipha-accept.sh [OPTIONS] [USER@]HOST
#
# Options:
#   --host [USER@]HOST            Target SSH host (can also be passed positionally)
#   --user USER                   SSH user if TARGET omits USER@ (default: rescue)
#   --port PORT                   SSH port (default: 22)
#   --identity KEY                SSH private key path
#   --known-hosts PATH            Custom known_hosts file for SSH verification
#   --out-dir DIR                 Output directory for report.txt, baseline.png, osk-visible.png
#   --after-cursor CURSOR         Exact boot-journal cursor checkpoint (default: full boot)
#   --session-after-cursor CUR    Exact cursor checkpoint for user session crashes (default: --after-cursor)
#   --since SPEC                  Fallback journalctl --since boundary (time-boundary limits apply)
#   --session-since SPEC          Fallback --since boundary for user session crashes (default: --since)
#   --max-greetd-restarts N       Maximum allowed Scheduled restart job count (default: 0)
#   --touch-skip-uinput           Pass --skip-uinput to device p3s-touch-accept
#   -h, --help                    Show this help

set -euo pipefail

TARGET_ARG="${P3S_SSH_HOST:-}"
SSH_USER="${P3S_SSH_USER:-rescue}"
SSH_PORT="${P3S_SSH_PORT:-22}"
SSH_IDENTITY="${P3S_SSH_KEY:-}"
KNOWN_HOSTS="${P3S_SSH_KNOWN_HOSTS:-}"
OUT_DIR="${P3S_OMNIPHA_ACCEPT_OUT_DIR:-}"
ACCEPT_AFTER_CURSOR="${P3S_ACCEPT_AFTER_CURSOR:-}"
ACCEPT_SESSION_AFTER_CURSOR="${P3S_ACCEPT_SESSION_AFTER_CURSOR:-}"
ACCEPT_SINCE="${P3S_ACCEPT_SINCE:-}"
ACCEPT_SESSION_SINCE="${P3S_ACCEPT_SESSION_SINCE:-}"
MAX_GREETD_RESTARTS="${P3S_MAX_GREETD_RESTARTS:-0}"
TOUCH_SKIP_UINPUT=0
SSH_CMD="${P3S_SSH_CMD:-ssh}"

usage() {
	sed -n '2,47p' "$0"
}

require_arg() {
	if [ "$1" -lt 2 ]; then
		echo "ERROR: missing value for $2" >&2
		exit 2
	fi
}

while [ $# -gt 0 ]; do
	case "$1" in
	--host)                require_arg $# "$1"; TARGET_ARG="$2"; shift 2 ;;
	--user)                require_arg $# "$1"; SSH_USER="$2"; shift 2 ;;
	--port)                require_arg $# "$1"; SSH_PORT="$2"; shift 2 ;;
	--identity)            require_arg $# "$1"; SSH_IDENTITY="$2"; shift 2 ;;
	--known-hosts)         require_arg $# "$1"; KNOWN_HOSTS="$2"; shift 2 ;;
	--out-dir|--out)          require_arg $# "$1"; OUT_DIR="$2"; shift 2 ;;
	--after-cursor)           require_arg $# "$1"; ACCEPT_AFTER_CURSOR="$2"; shift 2 ;;
	--session-after-cursor)   require_arg $# "$1"; ACCEPT_SESSION_AFTER_CURSOR="$2"; shift 2 ;;
	--since)                  require_arg $# "$1"; ACCEPT_SINCE="$2"; shift 2 ;;
	--session-since)          require_arg $# "$1"; ACCEPT_SESSION_SINCE="$2"; shift 2 ;;
	--max-greetd-restarts)    require_arg $# "$1"; MAX_GREETD_RESTARTS="$2"; shift 2 ;;
	--touch-skip-uinput)   TOUCH_SKIP_UINPUT=1; shift ;;
	-h|--help)             usage; exit 0 ;;
	--)                    shift; break ;;
	-*)                    echo "ERROR: unknown argument: $1" >&2; exit 2 ;;
	*)
		if [ -n "${TARGET_ARG}" ] && [ "${TARGET_ARG}" != "${P3S_SSH_HOST:-}" ]; then
			echo "ERROR: unexpected extra positional argument: $1" >&2
			exit 2
		fi
		TARGET_ARG="$1"
		shift
		;;
	esac
done

if [ $# -gt 0 ]; then
	if [ "$#" -gt 1 ]; then
		echo "ERROR: unexpected extra positional arguments: $*" >&2
		exit 2
	fi
	TARGET_ARG="$1"
fi

case "${SSH_PORT}" in
	''|*[!0-9]*) echo "ERROR: invalid --port='${SSH_PORT}'" >&2; exit 2 ;;
esac
case "${MAX_GREETD_RESTARTS}" in
	''|*[!0-9]*) echo "ERROR: invalid --max-greetd-restarts='${MAX_GREETD_RESTARTS}'" >&2; exit 2 ;;
esac
cursor_re='^[0-9A-Za-z;=,:_+.-]+$'
if [ -n "${ACCEPT_AFTER_CURSOR}" ] && [[ ! "${ACCEPT_AFTER_CURSOR}" =~ ${cursor_re} ]]; then
	echo "ERROR: invalid --after-cursor='${ACCEPT_AFTER_CURSOR}'" >&2
	exit 2
fi
if [ -n "${ACCEPT_SESSION_AFTER_CURSOR}" ] && [[ ! "${ACCEPT_SESSION_AFTER_CURSOR}" =~ ${cursor_re} ]]; then
	echo "ERROR: invalid --session-after-cursor='${ACCEPT_SESSION_AFTER_CURSOR}'" >&2
	exit 2
fi
if [ -n "${ACCEPT_SINCE}" ] && [[ ! "${ACCEPT_SINCE}" =~ ^[0-9A-Za-z.:@_+[:space:]-]+$ ]]; then
	echo "ERROR: invalid --since='${ACCEPT_SINCE}'" >&2
	exit 2
fi
if [ -n "${ACCEPT_SESSION_SINCE}" ] && [[ ! "${ACCEPT_SESSION_SINCE}" =~ ^[0-9A-Za-z.:@_+[:space:]-]+$ ]]; then
	echo "ERROR: invalid --session-since='${ACCEPT_SESSION_SINCE}'" >&2
	exit 2
fi

if [ -z "${TARGET_ARG}" ]; then
	usage >&2
	exit 2
fi

if [[ "${TARGET_ARG}" == *@* ]]; then
	SSH_TARGET="${TARGET_ARG}"
else
	SSH_TARGET="${SSH_USER}@${TARGET_ARG}"
fi

if [ -z "${OUT_DIR}" ]; then
	OUT_DIR="/tmp/p3s-omnipha-accept-$(date -u +%Y%m%dT%H%M%SZ)"
fi
mkdir -p "${OUT_DIR}"
RAW_REPORT="${OUT_DIR}/raw-capture.txt"
FINAL_REPORT="${OUT_DIR}/report.txt"
BASE_SHOT_PATH="${OUT_DIR}/baseline.png"
SHOT_PATH="${OUT_DIR}/osk-visible.png"

SSH_OPTS=(-o BatchMode=yes -o ConnectTimeout=8 -o StrictHostKeyChecking=yes -p "${SSH_PORT}")
if [ -n "${SSH_IDENTITY}" ]; then
	SSH_OPTS+=(-i "${SSH_IDENTITY}")
fi
if [ -n "${KNOWN_HOSTS}" ]; then
	SSH_OPTS+=(-o UserKnownHostsFile="${KNOWN_HOSTS}")
fi

REMOTE_ENV="P3S_PROC_DIR='${P3S_PROC_DIR:-/proc}'"
REMOTE_ENV="${REMOTE_ENV} P3S_SYS_BACKLIGHT_DIR='${P3S_SYS_BACKLIGHT_DIR:-/sys/class/backlight}'"
REMOTE_ENV="${REMOTE_ENV} P3S_RUNTIME_DIR='${P3S_RUNTIME_DIR:-}'"
REMOTE_ENV="${REMOTE_ENV} P3S_UINPUT_DEV='${P3S_UINPUT_DEV:-/dev/uinput}'"
REMOTE_ENV="${REMOTE_ENV} P3S_WAKE_CMD='${P3S_WAKE_CMD:-}'"
REMOTE_ENV="${REMOTE_ENV} P3S_DISPLAY_WAKE_WAIT='${P3S_DISPLAY_WAKE_WAIT:-1}'"
REMOTE_ENV="${REMOTE_ENV} P3S_EDITOR_CMD='${P3S_EDITOR_CMD:-/usr/bin/gnome-text-editor}'"
REMOTE_ENV="${REMOTE_ENV} P3S_EDITOR_WAIT='${P3S_EDITOR_WAIT:-2}'"
REMOTE_ENV="${REMOTE_ENV} P3S_TOUCH_SKIP_UINPUT='${TOUCH_SKIP_UINPUT}' P3S_TOUCH_ACCEPT_CMD='${P3S_TOUCH_ACCEPT_CMD:-}'"
REMOTE_ENV="${REMOTE_ENV} P3S_NMCLI_CMD='${P3S_NMCLI_CMD:-}'"
REMOTE_ENV="${REMOTE_ENV} P3S_OSK_GRIM_WAIT='${P3S_OSK_GRIM_WAIT:-1}'"
REMOTE_ENV="${REMOTE_ENV} P3S_EXPECTED_KEEL_EXE='${P3S_EXPECTED_KEEL_EXE:-/usr/bin/keel}'"
REMOTE_ENV="${REMOTE_ENV} P3S_EXPECTED_DECK_EXE='${P3S_EXPECTED_DECK_EXE:-/usr/libexec/deck}'"
REMOTE_ENV="${REMOTE_ENV} P3S_EXPECTED_RUDDER_EXE='${P3S_EXPECTED_RUDDER_EXE:-/usr/bin/rudder}'"
REMOTE_ENV="${REMOTE_ENV} P3S_ACCEPT_AFTER_CURSOR='${ACCEPT_AFTER_CURSOR}' P3S_ACCEPT_SESSION_AFTER_CURSOR='${ACCEPT_SESSION_AFTER_CURSOR}'"
REMOTE_ENV="${REMOTE_ENV} P3S_ACCEPT_SINCE='${ACCEPT_SINCE}' P3S_ACCEPT_SESSION_SINCE='${ACCEPT_SESSION_SINCE}'"

SSH_RC=0
"${SSH_CMD}" "${SSH_OPTS[@]}" "${SSH_TARGET}" "${REMOTE_ENV} bash -s" > "${RAW_REPORT}" <<'REMOTE_EOF' || SSH_RC=$?
set -u

PROC_DIR="${P3S_PROC_DIR:-/proc}"
BL_DIR="${P3S_SYS_BACKLIGHT_DIR:-/sys/class/backlight}"
UINPUT_DEV="${P3S_UINPUT_DEV:-/dev/uinput}"
WAKE_CMD="${P3S_WAKE_CMD:-}"
WAKE_WAIT="${P3S_DISPLAY_WAKE_WAIT:-1}"
EDITOR_BIN="${P3S_EDITOR_CMD:-/usr/bin/gnome-text-editor}"
EDITOR_WAIT="${P3S_EDITOR_WAIT:-2}"
EXPECTED_KEEL="${P3S_EXPECTED_KEEL_EXE:-/usr/bin/keel}"
EXPECTED_DECK="${P3S_EXPECTED_DECK_EXE:-/usr/libexec/deck}"
EXPECTED_RUDDER="${P3S_EXPECTED_RUDDER_EXE:-/usr/bin/rudder}"
OSK_WAIT="${P3S_OSK_GRIM_WAIT:-1}"
ACCEPT_AFTER_CURSOR="${P3S_ACCEPT_AFTER_CURSOR:-}"
ACCEPT_SESSION_AFTER_CURSOR="${P3S_ACCEPT_SESSION_AFTER_CURSOR:-}"
ACCEPT_SINCE="${P3S_ACCEPT_SINCE:-}"
ACCEPT_SESSION_SINCE="${P3S_ACCEPT_SESSION_SINCE:-}"

uid_num=$(id -u 2>/dev/null || echo 1000)
rt_dir="${P3S_RUNTIME_DIR:-/run/user/${uid_num}}"
wl_sock=$(find "${rt_dir}" -maxdepth 1 -name 'wayland-*' ! -name '*.lock' -print 2>/dev/null | head -n1 || true)
if [ -z "${wl_sock}" ] && [ -z "${P3S_RUNTIME_DIR:-}" ]; then
	wl_sock=$(find /run/user -maxdepth 2 -name 'wayland-*' ! -name '*.lock' -print 2>/dev/null | head -n1 || true)
	if [ -n "${wl_sock}" ]; then
		rt_dir=$(dirname "${wl_sock}")
	fi
fi
wl_disp=""
[ -n "${wl_sock}" ] && wl_disp=$(basename "${wl_sock}")

TMP_BASE_SHOT="/tmp/p3s-omnipha-accept-base-$$.png"
TMP_SHOT="/tmp/p3s-omnipha-accept-$$.png"
TMP_PROBE_TXT="/tmp/p3s-osk-probe-$$.txt"
OSK_NEEDS_RESET=0
EDITOR_PID=""
PRE_EDITOR_PIDS=""

list_exe_pids() {
	local target_exe="$1" proc_exe exe pid
	for proc_exe in "${PROC_DIR}"/[0-9]*/exe; do
		[ -e "${proc_exe}" ] || continue
		exe=$(readlink -f "${proc_exe}" 2>/dev/null || sudo -n readlink -f "${proc_exe}" 2>/dev/null || true)
		if [ "${exe}" = "${target_exe}" ]; then
			pid=${proc_exe#"${PROC_DIR}/"}
			printf '%s\n' "${pid%/exe}"
		fi
	done
}

kill_spawned_editor() {
	local pid
	if [ -n "${EDITOR_PID}" ] && kill -0 "${EDITOR_PID}" 2>/dev/null; then
		kill -TERM "${EDITOR_PID}" 2>/dev/null || true
		sleep 0.3
		kill -KILL "${EDITOR_PID}" 2>/dev/null || true
		wait "${EDITOR_PID}" 2>/dev/null || true
	fi
	if [ -n "${EDITOR_BIN}" ]; then
		for pid in $(list_exe_pids "${EDITOR_BIN}" || true); do
			case " ${PRE_EDITOR_PIDS} " in
				*" ${pid} "*) continue ;;
			esac
			kill -TERM "${pid}" 2>/dev/null || true
			sleep 0.2
			kill -KILL "${pid}" 2>/dev/null || true
		done
	fi
	EDITOR_PID=""
}

cleanup() {
	kill_spawned_editor
	if [ "${OSK_NEEDS_RESET}" -eq 1 ] && [ -n "${rt_dir}" ] && command -v busctl >/dev/null 2>&1; then
		XDG_RUNTIME_DIR="${rt_dir}" DBUS_SESSION_BUS_ADDRESS="unix:path=${rt_dir}/bus" \
			busctl --user call sm.puri.OSK0 /sm/puri/OSK0 sm.puri.OSK0 SetVisible b false >/dev/null 2>&1 || true
	fi
	rm -f "${TMP_BASE_SHOT}" "${TMP_SHOT}" "${TMP_PROBE_TXT}"
}
trap cleanup EXIT

inject_uinput_wake_tap() {
	local py_bin
	py_bin=$(command -v python3 2>/dev/null || true)
	[ -n "${py_bin}" ] || return 1
	run_priv() {
		if [ "$(id -u 2>/dev/null || echo 1000)" = "0" ]; then
			"$@"
		elif sudo -n true 2>/dev/null; then
			sudo -n "$@"
		else
			"$@"
		fi
	}
	run_priv "${py_bin}" - "${UINPUT_DEV}" <<'PYEOF'
import fcntl, os, struct, sys, time

dev = sys.argv[1]
def _IOC(d, t, nr, sz): return (d << 30) | (sz << 16) | (ord(t) << 8) | nr
def _IOW(t, nr, sz): return _IOC(1, t, nr, sz)

UI_DEV_CREATE = _IOC(0, 'U', 1, 0)
UI_DEV_DESTROY = _IOC(0, 'U', 2, 0)
UI_DEV_SETUP = _IOW('U', 3, 92)
UI_ABS_SETUP = _IOW('U', 4, 28)
UI_SET_EVBIT = _IOW('U', 100, 4)
UI_SET_KEYBIT = _IOW('U', 101, 4)
UI_SET_ABSBIT = _IOW('U', 103, 4)
UI_SET_PROPBIT = _IOW('U', 110, 4)

fd = os.open(dev, os.O_WRONLY | os.O_NONBLOCK)
try:
    for ev in (0x00, 0x01, 0x03):
        fcntl.ioctl(fd, UI_SET_EVBIT, ev)
    fcntl.ioctl(fd, UI_SET_KEYBIT, 0x14a)
    fcntl.ioctl(fd, UI_SET_PROPBIT, 0x01)
    for code, mx in ((0x00, 4095), (0x01, 4095), (0x2f, 9), (0x39, 65535), (0x35, 4095), (0x36, 4095)):
        fcntl.ioctl(fd, UI_SET_ABSBIT, code)
        fcntl.ioctl(fd, UI_ABS_SETUP, struct.pack("<Hxxiiiiii", code, 0, 0, mx, 0, 0, 0))
    fcntl.ioctl(fd, UI_DEV_SETUP, struct.pack("<HHHH80sI", 0x06, 0x1234, 0x5679, 1, b"p3s-wake-tap", 0))
    fcntl.ioctl(fd, UI_DEV_CREATE)
    time.sleep(0.15)
    def emit(t, c, v): os.write(fd, struct.pack("<qqHHi", 0, 0, t, c, v))
    for seq in (
        ((0x03, 0x2f, 0), (0x03, 0x39, 1), (0x03, 0x35, 2048), (0x03, 0x36, 2048), (0x01, 0x14a, 1), (0x03, 0x00, 2048), (0x03, 0x01, 2048), (0x00, 0, 0)),
        ((0x03, 0x39, -1), (0x01, 0x14a, 0), (0x00, 0, 0)),
    ):
        for t, c, v in seq:
            emit(t, c, v)
        time.sleep(0.05)
finally:
    try:
        fcntl.ioctl(fd, UI_DEV_DESTROY)
    finally:
        os.close(fd)
PYEOF
}

read_wlr_out_name() {
	awk '!/^[[:space:]]/ && NF && $0 !~ /WLR_RANDR_UNAVAILABLE/ {print $1; exit}' <<< "$1"
}

read_wlr_enabled() {
	awk '/Enabled:/ {print tolower($2); exit}' <<< "$1"
}

read_bl_power() {
	local dev pwr=""
	if [ -d "${BL_DIR}" ]; then
		for dev in "${BL_DIR}"/*; do
			[ -e "${dev}" ] || continue
			if [ -r "${dev}/bl_power" ]; then
				pwr=$(tr -d '\r\n ' < "${dev}/bl_power" 2>/dev/null || true)
				printf '%s' "${pwr}"
				return 0
			fi
		done
	fi
}

echo "===PROC_EXES==="
scan_exe() {
	local expected="$1" req_arg="${2:-}" proc_exe exe pid cmdline_ok
	for proc_exe in "${PROC_DIR}"/[0-9]*/exe; do
		[ -e "${proc_exe}" ] || continue
		exe=$(readlink -f "${proc_exe}" 2>/dev/null || sudo -n readlink -f "${proc_exe}" 2>/dev/null || true)
		if [ "${exe}" = "${expected}" ]; then
			pid=${proc_exe#"${PROC_DIR}/"}
			pid=${pid%/exe}
			cmdline_ok=1
			if [ -n "${req_arg}" ]; then
				if [ ! -r "${PROC_DIR}/${pid}/cmdline" ] \
				   || ! tr '\0' '\n' < "${PROC_DIR}/${pid}/cmdline" 2>/dev/null | grep -qxF -- "${req_arg}"; then
					cmdline_ok=0
				fi
			fi
			printf 'EXE_MATCH expected=%s pid=%s exe=%s cmdline_ok=%s\n' "${expected}" "${pid}" "${exe}" "${cmdline_ok}"
			return 0
		fi
	done
	printf 'EXE_MISSING expected=%s\n' "${expected}"
	return 1
}
scan_exe "${EXPECTED_KEEL}" || true
scan_exe "${EXPECTED_DECK}" "--unlocked" || true
scan_exe "${EXPECTED_RUDDER}" || true
for proc_exe in "${PROC_DIR}"/[0-9]*/exe; do
	[ -e "${proc_exe}" ] || continue
	exe=$(readlink -f "${proc_exe}" 2>/dev/null || true)
	case "${exe}" in
		*keel*|*deck*|*rudder*|*phoc*|*phosh*|*squeekboard*)
			printf 'ALL_PROC_EXE %s\n' "${exe}"
			;;
	esac
done | sort -u

echo "===DPKG_VERSIONS==="
dpkg-query -W -f='${Package}\t${Version}\t${db:Status-Abbrev}\n' \
	keel deck deck-common deck-mobile-tweaks deck-plugins rudder rudder-common 2>&1 || true

echo "===DISPLAY_WAKE==="
init_wlr=""
if [ -n "${wl_disp}" ] && command -v wlr-randr >/dev/null 2>&1; then
	init_wlr=$(XDG_RUNTIME_DIR="${rt_dir}" WAYLAND_DISPLAY="${wl_disp}" wlr-randr 2>&1 || true)
fi
init_out=$(read_wlr_out_name "${init_wlr}")
init_enabled=$(read_wlr_enabled "${init_wlr}")
init_bl=$(read_bl_power)
wake_ran=0
wlr_on_rc="n/a"
uinput_wake_rc="n/a"
NMCLI_BIN="${P3S_NMCLI_CMD:-nmcli}"
wake_wifi_status="unverified"
pre_wake_wifi=""
if command -v "${NMCLI_BIN}" >/dev/null 2>&1; then
	pre_wake_wifi=$("${NMCLI_BIN}" radio wifi 2>/dev/null | tr -d '\r\n ' || true)
fi
if [ "${init_enabled}" != "yes" ] || { [ -n "${init_bl}" ] && [ "${init_bl}" != "0" ]; }; then
	wake_ran=1
	if [ -n "${WAKE_CMD}" ]; then
		uinput_wake_rc=0
		"${WAKE_CMD}" "${init_out}" >/dev/null 2>&1 || uinput_wake_rc=$?
	else
		if [ -n "${wl_disp}" ] && [ -n "${init_out}" ] && command -v wlr-randr >/dev/null 2>&1; then
			wlr_on_rc=0
			XDG_RUNTIME_DIR="${rt_dir}" WAYLAND_DISPLAY="${wl_disp}" wlr-randr --output "${init_out}" --on >/dev/null 2>&1 || wlr_on_rc=$?
		fi
		uinput_wake_rc=0
		inject_uinput_wake_tap >/dev/null 2>&1 || uinput_wake_rc=$?
	fi
	sleep "${WAKE_WAIT}"
	if [ "${pre_wake_wifi}" = "enabled" ] && command -v "${NMCLI_BIN}" >/dev/null 2>&1; then
		post_wake_wifi=$("${NMCLI_BIN}" radio wifi 2>/dev/null | tr -d '\r\n ' || true)
		if [ "${post_wake_wifi}" = "enabled" ]; then
			wake_wifi_status="enabled"
		else
			"${NMCLI_BIN}" radio wifi on >/dev/null 2>&1 || true
			wake_wifi_status="disabled_restored"
		fi
	fi
elif [ -n "${pre_wake_wifi}" ]; then
	wake_wifi_status="${pre_wake_wifi}"
fi
printf 'WAKE init_output=%s init_enabled=%s init_bl_power=%s wake_ran=%s wlr_on_rc=%s uinput_wake_rc=%s wifi_radio=%s\n' \
	"${init_out:-none}" "${init_enabled:-none}" "${init_bl:-none}" "${wake_ran}" "${wlr_on_rc}" "${uinput_wake_rc}" "${wake_wifi_status}"

echo "===WLR_RANDR==="
if [ -n "${wl_disp}" ] && command -v wlr-randr >/dev/null 2>&1; then
	XDG_RUNTIME_DIR="${rt_dir}" WAYLAND_DISPLAY="${wl_disp}" wlr-randr 2>&1 || true
else
	echo "WLR_RANDR_UNAVAILABLE rt_dir=${rt_dir} wl_disp=${wl_disp:-none}"
fi

echo "===BACKLIGHT==="
bl_found=0
if [ -d "${BL_DIR}" ]; then
	for dev in "${BL_DIR}"/*; do
		[ -e "${dev}" ] || continue
		bl_found=1
		b_name=$(basename "${dev}")
		b_val=$(cat "${dev}/brightness" 2>/dev/null || echo "unreadable")
		b_max=$(cat "${dev}/max_brightness" 2>/dev/null || echo "unreadable")
		b_pwr=$(cat "${dev}/bl_power" 2>/dev/null || echo "none")
		printf 'BACKLIGHT dev=%s brightness=%s max=%s bl_power=%s\n' "${b_name}" "${b_val}" "${b_max}" "${b_pwr}"
	done
fi
[ "${bl_found}" -eq 0 ] && echo "BACKLIGHT_NONE"

echo "===TOUCH_ACCEPT==="
TOUCH_BIN="${P3S_TOUCH_ACCEPT_CMD:-}"
if [ -z "${TOUCH_BIN}" ]; then
	if command -v p3s-touch-accept >/dev/null 2>&1; then
		TOUCH_BIN=$(command -v p3s-touch-accept)
	elif [ -x /usr/sbin/p3s-touch-accept ]; then
		TOUCH_BIN=/usr/sbin/p3s-touch-accept
	fi
fi
if [ -n "${TOUCH_BIN}" ]; then
	touch_args=()
	[ "${P3S_TOUCH_SKIP_UINPUT:-0}" = "1" ] && touch_args+=(--skip-uinput)
	touch_rc=0
	if [ "$(id -u 2>/dev/null || echo 1000)" = "0" ]; then
		touch_out=$("${TOUCH_BIN}" ${touch_args[@]+"${touch_args[@]}"} 2>&1) || touch_rc=$?
	elif sudo -n true 2>/dev/null; then
		touch_out=$(sudo -n "${TOUCH_BIN}" ${touch_args[@]+"${touch_args[@]}"} 2>&1) || touch_rc=$?
	else
		touch_out=$("${TOUCH_BIN}" ${touch_args[@]+"${touch_args[@]}"} 2>&1) || touch_rc=$?
	fi
	printf 'TOUCH_RC=%s\n%s\n' "${touch_rc}" "${touch_out}"
else
	echo "TOUCH_RC=127"
	echo "TOUCH_MISSING"
fi

echo "===OSK_SCREENSHOT==="
osk_owner=""
base_grim_rc=1
editor_launch_rc=1
set_true_rc=1
set_false_rc=1
grim_rc=1
osk_auto_shown=0
if [ -n "${wl_disp}" ] && command -v busctl >/dev/null 2>&1; then
	owner_raw=$(XDG_RUNTIME_DIR="${rt_dir}" DBUS_SESSION_BUS_ADDRESS="unix:path=${rt_dir}/bus" \
		busctl --user call org.freedesktop.DBus /org/freedesktop/DBus org.freedesktop.DBus GetNameOwner s sm.puri.OSK0 2>&1 || true)
	printf 'OSK_OWNER_RAW=%s\n' "${owner_raw}"
	if [[ "${owner_raw}" =~ ^s[[:space:]]+\"([^\"]+)\"$ ]]; then
		osk_owner="${BASH_REMATCH[1]}"
	fi
	if [ -n "${osk_owner}" ]; then
		# Ensure OSK starts hidden before capturing the clean baseline PNG.
		XDG_RUNTIME_DIR="${rt_dir}" DBUS_SESSION_BUS_ADDRESS="unix:path=${rt_dir}/bus" \
			busctl --user call sm.puri.OSK0 /sm/puri/OSK0 sm.puri.OSK0 SetVisible b false >/dev/null 2>&1 || true
		sleep "${OSK_WAIT}"
		if command -v grim >/dev/null 2>&1; then
			base_grim_rc=0
			XDG_RUNTIME_DIR="${rt_dir}" WAYLAND_DISPLAY="${wl_disp}" grim "${TMP_BASE_SHOT}" 2>&1 || base_grim_rc=$?
		else
			base_grim_rc=127
			echo "GRIM_MISSING_BASELINE"
		fi

		if [ -x "${EDITOR_BIN}" ]; then
			PRE_EDITOR_PIDS=$(list_exe_pids "${EDITOR_BIN}" | tr '\n' ' ' || true)
			: > "${TMP_PROBE_TXT}"
			XDG_RUNTIME_DIR="${rt_dir}" WAYLAND_DISPLAY="${wl_disp}" DBUS_SESSION_BUS_ADDRESS="unix:path=${rt_dir}/bus" \
				"${EDITOR_BIN}" "${TMP_PROBE_TXT}" >/dev/null 2>&1 &
			EDITOR_PID=$!
			editor_launch_rc=0
			OSK_NEEDS_RESET=1
			sleep "${EDITOR_WAIT}"

			vis_raw=$(XDG_RUNTIME_DIR="${rt_dir}" DBUS_SESSION_BUS_ADDRESS="unix:path=${rt_dir}/bus" \
				busctl --user get-property sm.puri.OSK0 /sm/puri/OSK0 sm.puri.OSK0 Visible 2>&1 || true)
			printf 'OSK_VISIBLE_AFTER_FOCUS=%s\n' "${vis_raw}"
			if [[ "${vis_raw}" == "b true" ]]; then
				osk_auto_shown=1
				set_true_rc=0
			else
				set_true_rc=0
				XDG_RUNTIME_DIR="${rt_dir}" DBUS_SESSION_BUS_ADDRESS="unix:path=${rt_dir}/bus" \
					busctl --user call sm.puri.OSK0 /sm/puri/OSK0 sm.puri.OSK0 SetVisible b true 2>&1 || set_true_rc=$?
			fi
			sleep "${OSK_WAIT}"
			if [ "${set_true_rc}" -eq 0 ] && command -v grim >/dev/null 2>&1; then
				grim_rc=0
				XDG_RUNTIME_DIR="${rt_dir}" WAYLAND_DISPLAY="${wl_disp}" grim "${TMP_SHOT}" 2>&1 || grim_rc=$?
			elif [ ! -x "$(command -v grim 2>/dev/null || echo /missing)" ]; then
				grim_rc=127
				echo "GRIM_MISSING"
			fi

			kill_spawned_editor
			set_false_rc=0
			XDG_RUNTIME_DIR="${rt_dir}" DBUS_SESSION_BUS_ADDRESS="unix:path=${rt_dir}/bus" \
				busctl --user call sm.puri.OSK0 /sm/puri/OSK0 sm.puri.OSK0 SetVisible b false 2>&1 || set_false_rc=$?
			OSK_NEEDS_RESET=0
		else
			editor_launch_rc=127
			echo "EDITOR_MISSING=${EDITOR_BIN}"
		fi
	fi
else
	echo "OSK_WAYLAND_OR_BUSCTL_UNAVAILABLE wl_disp=${wl_disp:-none}"
fi
printf 'OSK_TOGGLE base_grim_rc=%s editor_rc=%s auto_shown=%s true_rc=%s grim_rc=%s false_rc=%s\n' \
	"${base_grim_rc}" "${editor_launch_rc}" "${osk_auto_shown}" "${set_true_rc}" "${grim_rc}" "${set_false_rc}"
if [ "${base_grim_rc}" -eq 0 ] && [ -s "${TMP_BASE_SHOT}" ]; then
	echo "===BASELINE_SCREENSHOT_B64_START==="
	base64 "${TMP_BASE_SHOT}"
	echo "===BASELINE_SCREENSHOT_B64_END==="
fi
if [ "${grim_rc}" -eq 0 ] && [ -s "${TMP_SHOT}" ]; then
	echo "===SCREENSHOT_B64_START==="
	base64 "${TMP_SHOT}"
	echo "===SCREENSHOT_B64_END==="
fi

echo "===GREETD_JOURNAL==="
j_args=(-b -u greetd.service --no-pager)
if [ -n "${ACCEPT_AFTER_CURSOR}" ]; then
	j_args+=(--after-cursor "${ACCEPT_AFTER_CURSOR}")
elif [ -n "${ACCEPT_SINCE}" ]; then
	j_args+=(--since "${ACCEPT_SINCE}")
fi
if j_out=$(sudo -n journalctl "${j_args[@]}" 2>/dev/null || journalctl "${j_args[@]}" 2>/dev/null); then
	printf 'GREETD_JOURNAL_OK\n'
	if [ -n "${j_out}" ]; then
		printf '%s\n' "${j_out}"
	fi
else
	echo "GREETD_JOURNAL_UNREADABLE"
fi

echo "===SESSION_CRASH_JOURNAL==="
sess_cursor="${ACCEPT_SESSION_AFTER_CURSOR:-${ACCEPT_AFTER_CURSOR}}"
sess_since="${ACCEPT_SESSION_SINCE:-${ACCEPT_SINCE}}"
uj_args=(-b --no-pager)
if [ -n "${sess_cursor}" ]; then
	uj_args+=(--after-cursor "${sess_cursor}")
elif [ -n "${sess_since}" ]; then
	uj_args+=(--since "${sess_since}")
fi
sess_filter_re='(keel|deck|rudder|mobi\.phosh\.Shell|mobi\.phosh\.Phoc|sm\.puri\.OSK0|OSK0\.desktop|Error flushing display: Broken pipe|error in client communication)'
sess_crash_re='(Main process exited, code=(exited|killed|dumped), status=([1-9][0-9]*|[A-Z]+)|Failed with result '\''(exit-code|signal|core-dump|timeout|watchdog)'\''|exited with code [1-9][0-9]*|killed by signal|Unrecoverable failure|dumped core|Broken pipe|segfault at|traps:)'
if u_out=$(sudo -n journalctl "${uj_args[@]}" _UID="${uid_num}" 2>/dev/null || XDG_RUNTIME_DIR="${rt_dir}" journalctl "${uj_args[@]}" --user 2>/dev/null); then
	cd_out=$(sudo -n journalctl "${uj_args[@]}" -t systemd-coredump 2>/dev/null || true)
	printf 'SESSION_JOURNAL_OK\n'
	printf '%s\n%s\n' "${u_out}" "${cd_out}" | grep -E "${sess_filter_re}" | grep -E "${sess_crash_re}" || true
else
	echo "SESSION_JOURNAL_UNREADABLE"
fi
REMOTE_EOF

if [ "${SSH_RC}" -ne 0 ]; then
	echo "OMNIPHA_ACCEPT_FAIL target=${SSH_TARGET} reason=ssh_failed rc=${SSH_RC} report=${RAW_REPORT}" | tee "${FINAL_REPORT}"
	exit 1
fi

python3 - "${RAW_REPORT}" "${BASE_SHOT_PATH}" "${SHOT_PATH}" "${FINAL_REPORT}" "${SSH_TARGET}" "${MAX_GREETD_RESTARTS}" \
    "${P3S_EXPECTED_KEEL_EXE:-/usr/bin/keel}" "${P3S_EXPECTED_DECK_EXE:-/usr/libexec/deck}" "${P3S_EXPECTED_RUDDER_EXE:-/usr/bin/rudder}" \
    "${ACCEPT_AFTER_CURSOR}" "${ACCEPT_SINCE}" "${ACCEPT_SESSION_AFTER_CURSOR:-${ACCEPT_AFTER_CURSOR}}" "${ACCEPT_SESSION_SINCE:-${ACCEPT_SINCE}}" <<'PYEOF'
import base64
import hashlib
import pathlib
import re
import struct
import sys
import zlib

raw_path = pathlib.Path(sys.argv[1])
base_shot_path = pathlib.Path(sys.argv[2])
shot_path = pathlib.Path(sys.argv[3])
report_path = pathlib.Path(sys.argv[4])
target = sys.argv[5]
max_restarts = int(sys.argv[6])
exp_keel, exp_deck, exp_rudder = sys.argv[7:10]
accept_cursor, accept_since, session_cursor, session_since = sys.argv[10:14]

text = raw_path.read_text(errors="replace")
sections = {}
cur = "_HEADER"
sections[cur] = []
sec_re = re.compile(r"^===([A-Z0-9_-]+)===$")
for ln in text.splitlines():
    m = sec_re.match(ln.strip())
    if m:
        cur = m.group(1)
        sections.setdefault(cur, [])
    else:
        sections.setdefault(cur, []).append(ln)

passes = []
fails = []
notes = []

def rec_pass(k, detail):
    passes.append((k, detail))
    notes.append(f"PASS: [{k}] {detail}")

def rec_fail(k, detail):
    fails.append((k, detail))
    notes.append(f"FAIL: [{k}] {detail}")

def decode_png_rgb(png_bytes):
    if not png_bytes.startswith(b"\x89PNG\r\n\x1a\n"):
        raise ValueError("invalid PNG signature")
    pos = 8
    idat = bytearray()
    w = h = bd = ct = comp = filt = inter = 0
    while pos + 8 <= len(png_bytes):
        ln, ctype = struct.unpack(">I4s", png_bytes[pos:pos + 8])
        chunk = png_bytes[pos + 8:pos + 8 + ln]
        pos += 12 + ln
        if ctype == b"IHDR":
            w, h, bd, ct, comp, filt, inter = struct.unpack(">IIBBBBB", chunk)
        elif ctype == b"IDAT":
            idat.extend(chunk)
        elif ctype == b"IEND":
            break
    if w <= 0 or h <= 0 or bd != 8 or comp != 0 or filt != 0 or inter != 0 or ct not in (0, 2, 4, 6):
        raise ValueError(f"unsupported PNG IHDR w={w} h={h} bd={bd} ct={ct} inter={inter}")
    bpp = {0: 1, 2: 3, 4: 2, 6: 4}[ct]
    stride = w * bpp
    raw = zlib.decompress(bytes(idat))
    if len(raw) < h * (1 + stride):
        raise ValueError("truncated PNG IDAT payload")
    rows = []
    prev = bytes(stride)
    idx = 0
    for _ in range(h):
        ftype = raw[idx]
        idx += 1
        scan = bytearray(raw[idx:idx + stride])
        idx += stride
        if ftype == 1:
            for i in range(bpp, stride):
                scan[i] = (scan[i] + scan[i - bpp]) & 0xFF
        elif ftype == 2:
            for i in range(stride):
                scan[i] = (scan[i] + prev[i]) & 0xFF
        elif ftype == 3:
            for i in range(stride):
                a = scan[i - bpp] if i >= bpp else 0
                scan[i] = (scan[i] + ((a + prev[i]) >> 1)) & 0xFF
        elif ftype == 4:
            for i in range(stride):
                a = scan[i - bpp] if i >= bpp else 0
                b = prev[i]
                c = prev[i - bpp] if i >= bpp else 0
                p = a + b - c
                pa = abs(p - a)
                pb = abs(p - b)
                pc = abs(p - c)
                pr = a if (pa <= pb and pa <= pc) else (b if pb <= pc else c)
                scan[i] = (scan[i] + pr) & 0xFF
        elif ftype != 0:
            raise ValueError(f"unsupported PNG filter type {ftype}")
        row_bytes = bytes(scan)
        rows.append(row_bytes)
        prev = row_bytes
    return w, h, bpp, ct, rows

def compare_bottom_osk_pixels(base_bytes, osk_bytes):
    bw, bh, bbpp, bct, brows = decode_png_rgb(base_bytes)
    ow, oh, obpp, oct_, orows = decode_png_rgb(osk_bytes)
    if (bw, bh) != (ow, oh):
        return False, f"dimension_mismatch base={bw}x{bh} osk={ow}x{oh}"
    y_start = int(oh * 0.65)
    step_y = 2 if oh >= 200 else 1
    step_x = 2 if ow >= 200 else 1
    changed = 0
    edges = 0
    total = 0
    for y in range(y_start, oh, step_y):
        br = brows[y]
        orr = orows[y]
        for x in range(0, ow - 1, step_x):
            bi = x * bbpp
            oi = x * obpp
            nj = (x + 1) * obpp
            if bbpp >= 3 and obpp >= 3:
                d = max(abs(br[bi] - orr[oi]), abs(br[bi + 1] - orr[oi + 1]), abs(br[bi + 2] - orr[oi + 2]))
            else:
                d = abs(br[bi] - orr[oi])
            if d > 16:
                changed += 1
            if obpp >= 3:
                e = max(abs(orr[oi] - orr[nj]), abs(orr[oi + 1] - orr[nj + 1]), abs(orr[oi + 2] - orr[nj + 2]))
            else:
                e = abs(orr[oi] - orr[nj])
            if e > 20:
                edges += 1
            total += 1
    if total == 0:
        return False, "empty_bottom_region"
    diff_pct = (100.0 * changed) / total
    edge_pct = (100.0 * edges) / total
    ok = (diff_pct >= 5.0) and (edge_pct >= 0.3)
    return ok, f"w={ow} h={oh} bottom_y={y_start}..{oh} diff_pct={diff_pct:.2f}% edge_pct={edge_pct:.2f}%"

# 1. /proc/<pid>/exe of keel/deck/rudder under /usr (+ --unlocked on deck)
proc_lines = sections.get("PROC_EXES", [])
exe_hits = {}
for ln in proc_lines:
    m = re.match(r"^EXE_MATCH expected=(\S+) pid=(\S+) exe=(\S+) cmdline_ok=(\S+)$", ln.strip())
    if m:
        exe_hits[m.group(1)] = (m.group(2), m.group(3), m.group(4))

missing_procs = []
for name, exp, req_cmd in (("keel", exp_keel, False), ("deck", exp_deck, True), ("rudder", exp_rudder, False)):
    hit = exe_hits.get(exp)
    if not hit:
        missing_procs.append(f"{name}!={exp}")
    elif req_cmd and hit[2] != "1":
        missing_procs.append(f"{name}:missing_--unlocked")
if not missing_procs:
    rec_pass("usr_procs", f"keel={exe_hits[exp_keel][0]}({exp_keel}) deck={exe_hits[exp_deck][0]}({exp_deck}) rudder={exe_hits[exp_rudder][0]}({exp_rudder})")
else:
    rec_fail("usr_procs", f"{', '.join(missing_procs)}")

# 2. dpkg versions (7 Omnipha packages)
required_pkgs = ["keel", "deck", "deck-common", "deck-mobile-tweaks", "deck-plugins", "rudder", "rudder-common"]
pkg_versions = {}
for ln in sections.get("DPKG_VERSIONS", []):
    parts = ln.split("\t")
    if len(parts) >= 3 and parts[2].strip() == "ii":
        pkg_versions[parts[0].strip()] = parts[1].strip()
missing_pkgs = [p for p in required_pkgs if p not in pkg_versions]
if not missing_pkgs:
    ver_str = ", ".join(f"{p}={pkg_versions[p]}" for p in required_pkgs)
    rec_pass("dpkg_versions", ver_str)
else:
    rec_fail("dpkg_versions", f"missing or non-ii packages: {', '.join(missing_pkgs)}")

# 3. wlr-randr physical size, output name, and post-wake Enabled + backlight state
wake_info = "; ".join(l.strip() for l in sections.get("DISPLAY_WAKE", []) if l.strip()) or "none"
wlr_lines = sections.get("WLR_RANDR", [])
output_name = ""
enabled_val = ""
phys_val = ""
for ln in wlr_lines:
    if not ln.startswith((" ", "\t")) and ln.strip() and "WLR_RANDR_UNAVAILABLE" not in ln:
        m = re.match(r"^([A-Za-z0-9._-]+)\b", ln.strip())
        if m and not output_name:
            output_name = m.group(1)
    m_en = re.search(r"Enabled:\s*(\S+)", ln, re.IGNORECASE)
    if m_en and not enabled_val:
        enabled_val = m_en.group(1).lower()
    m_ph = re.search(r"Physical size:\s*([0-9]+\s*x\s*[0-9]+\s*mm)", ln, re.IGNORECASE)
    if m_ph and not phys_val:
        phys_val = re.sub(r"\s+", "", m_ph.group(1)).replace("mm", " mm")

if output_name:
    rec_pass("output_name", output_name)
else:
    rec_fail("output_name", "no wlr-randr output name found")

if phys_val == "71x158 mm":
    rec_pass("wlr_randr_mm", phys_val)
else:
    rec_fail("wlr_randr_mm", f"expected '71x158 mm', got '{phys_val or 'missing'}'")

bl_lines = [l.strip() for l in sections.get("BACKLIGHT", []) if l.strip()]
bl_desc = "; ".join(bl_lines) if bl_lines else "none"
bl_powers = [int(m.group(1)) for l in bl_lines for m in [re.search(r"\bbl_power=(\d+)\b", l)] if m]
bl_off = any(p != 0 for p in bl_powers)
wifi_wake_disabled = "wifi_radio=disabled_restored" in wake_info
if enabled_val == "yes" and not bl_off and not wifi_wake_disabled:
    rec_pass("display_enabled_backlight", f"Enabled={enabled_val}; {bl_desc}; {wake_info}")
else:
    why = "wake tap disabled Wi-Fi radio (restored)" if wifi_wake_disabled else "remained off/blanked after wake"
    rec_fail("display_enabled_backlight", f"Enabled={enabled_val or 'missing'} ({why}); {bl_desc}; {wake_info}")

# 4. p3s-touch-accept.sh result
touch_lines = sections.get("TOUCH_ACCEPT", [])
touch_rc = None
for ln in touch_lines:
    m = re.match(r"^TOUCH_RC=(\d+)$", ln.strip())
    if m:
        touch_rc = int(m.group(1))
        break
touch_summary = next((l.strip() for l in reversed(touch_lines) if l.strip().startswith("SUMMARY:")), "")
if touch_rc == 0 and "RESULT=PASS" in "\n".join(touch_lines):
    rec_pass("touch_accept", touch_summary or "RESULT=PASS")
else:
    rec_fail("touch_accept", f"rc={touch_rc} {touch_summary or '; '.join(touch_lines[:3])}")

# 5. Focused editor OSK baseline vs visible PNG comparison (bottom ~35% pixel check)
def save_b64_png(sec_name, dst_path):
    b64_lines = sections.get(sec_name, [])
    if not b64_lines:
        return None, "missing"
    try:
        raw_png = base64.b64decode("".join(l.strip() for l in b64_lines), validate=True)
        if not raw_png.startswith(b"\x89PNG\r\n\x1a\n"):
            return None, "decoded bytes lack PNG header"
        dst_path.write_bytes(raw_png)
        sha = hashlib.sha256(raw_png).hexdigest()[:12]
        return raw_png, f"{dst_path} ({len(raw_png)}B, sha256={sha})"
    except Exception as exc:
        return None, f"base64 decode error: {exc}"

osk_lines = sections.get("OSK_SCREENSHOT", [])
osk_toggle_line = next((l.strip() for l in osk_lines if l.startswith("OSK_TOGGLE ")), "")
m_tog = re.match(
    r"^OSK_TOGGLE base_grim_rc=(\d+) editor_rc=(\d+) auto_shown=(\d+) true_rc=(\d+) grim_rc=(\d+) false_rc=(\d+)$",
    osk_toggle_line,
)
base_bytes, base_info = save_b64_png("BASELINE_SCREENSHOT_B64_START", base_shot_path)
osk_bytes, osk_info = save_b64_png("SCREENSHOT_B64_START", shot_path)
osk_visible_pixels = "no"
pix_detail = "uncompared"
if base_bytes and osk_bytes:
    try:
        pix_ok, pix_detail = compare_bottom_osk_pixels(base_bytes, osk_bytes)
        osk_visible_pixels = "yes" if pix_ok else "no"
    except Exception as exc:
        pix_detail = f"png_decode_error: {exc}"

if m_tog and m_tog.group(1) == "0" and m_tog.group(2) == "0" and m_tog.group(4) == "0" and m_tog.group(5) == "0" and m_tog.group(6) == "0" and osk_visible_pixels == "yes":
    rec_pass("osk_screenshot", f"OSK_VISIBLE_PIXELS=yes ({pix_detail}); baseline={base_info}; shot={osk_info}")
else:
    reason = f"OSK_VISIBLE_PIXELS={osk_visible_pixels} ({pix_detail}); {osk_toggle_line or 'missing'}; baseline={base_info}; shot={osk_info}"
    rec_fail("osk_screenshot", reason)

# 6. Scheduled greetd crash-restarts in journal (full boot standalone, or strictly after checkpoint)
raw_j_lines = [l for l in sections.get("GREETD_JOURNAL", []) if l.strip()]
if not raw_j_lines or any(l.strip() == "GREETD_JOURNAL_UNREADABLE" for l in raw_j_lines):
    rec_fail("greetd_restarts", "greetd journal missing or unreadable")
else:
    j_lines = [l for l in raw_j_lines if l.strip() not in ("GREETD_JOURNAL_OK", "-- No entries --")]
    restarts = sum(1 for l in j_lines if "Scheduled restart job" in l or "restart counter is at" in l)
    started = sum(1 for l in j_lines if "Started greetd.service" in l)
    greetd_scope = f"cursor={accept_cursor}" if accept_cursor else (f"since={accept_since}" if accept_since else "boot")
    if restarts <= max_restarts and started >= 1:
        rec_pass(
            "greetd_restarts",
            f"restarts={restarts} (started={started}, max={max_restarts}, scope={greetd_scope})",
        )
    else:
        rec_fail(
            "greetd_restarts",
            f"restarts={restarts} (started={started}, max={max_restarts}, scope={greetd_scope})",
        )

# 7. Unexpected session crashes of keel/deck/rudder in user/coredump journal
raw_s_lines = [l for l in sections.get("SESSION_CRASH_JOURNAL", []) if l.strip()]
if not raw_s_lines or any(l.strip() == "SESSION_JOURNAL_UNREADABLE" for l in raw_s_lines):
    rec_fail("session_crashes", "user session journal missing or unreadable")
else:
    crash_lines = [l.strip() for l in raw_s_lines if l.strip() != "SESSION_JOURNAL_OK"]
    session_crashes = len(crash_lines)
    sess_scope = f"cursor={session_cursor}" if session_cursor else (f"since={session_since}" if session_since else "boot")
    if session_crashes == 0:
        rec_pass("session_crashes", f"crashes=0 (scope={sess_scope})")
    else:
        rec_fail("session_crashes", f"crashes={session_crashes} (scope={sess_scope}): {'; '.join(crash_lines[:3])}")

status = "PASS" if not fails else "FAIL"
ver_short = f"keel={pkg_versions.get('keel', '?')} deck={pkg_versions.get('deck', '?')} rudder={pkg_versions.get('rudder', '?')}"
summary_line = (
    f"OMNIPHA_ACCEPT_{status} target={target} passed={len(passes)} failed={len(fails)} "
    f"output={output_name or '?'} phys='{phys_val or '?'}' enabled={enabled_val or '?'} "
    f"OSK_VISIBLE_PIXELS={osk_visible_pixels} {ver_short} "
    f"greetd_restarts={restarts if 'restarts' in locals() else '?'} "
    f"session_crashes={session_crashes if 'session_crashes' in locals() else '?'} "
    f"baseline={base_shot_path if base_bytes else 'none'} screenshot={shot_path if osk_bytes else 'none'} report={report_path}"
)
report_body = "\n".join(notes) + "\n" + summary_line + "\n"
report_path.write_text(report_body)
print(report_body, end="")
sys.exit(0 if not fails else 1)
PYEOF
