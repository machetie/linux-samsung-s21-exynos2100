#!/bin/bash
# SPDX-License-Identifier: GPL-2.0
#
# p3s-gpu-accept.sh - Non-destructive, bounded Mesa EGL/GLES2 acceptance and
# failure-capture helper for Samsung Galaxy S21 Ultra 5G (p3s / Exynos 2100).
#
# Designed for issue #13 on booted Debian rootfs AFTER post-SSH opt-in activation
# (`sudo -n p3s-gpu-init --target 4`), WITHOUT restarting greetd, modifying
# /etc/environment or /etc/greetd/config.toml, touching magic registers, or
# assuming an idle renderD128 node proves rendering.
#
# Runs an isolated, timeout-bounded offscreen GBM + EGL + GLES2 FBO draw &
# glReadPixels exercise with LIBGL_ALWAYS_SOFTWARE unset (while Phosh stays on
# Pixman), across two bursts separated by a short runtime-PM idle check, and
# records:
#   - renderer identity (rejects llvmpipe/softpipe/swrast/pixman & idle-only)
#   - kernel fault deltas (GPU_SHAREABILITY_FAULT, AS_ACTIVE bit stuck,
#     shader/l2 power transition timeout, soft reset / sched / page faults)
#   - GPU stage / power / runtime PM / devfreq / regulator state
#   - USB gadget netdev + SSH listener health before and after
#   - Pixman fallback & greetd/phoc PID stability (must not be restarted)
#   - /sys/fs/pstore crash/ramoops evidence
#
# Usage:
#   p3s-gpu-accept.sh [--out DIR] [--timeout SECS] [--pm-wait-ms MS] [--ignore-prior-pstore]
#
# Exit codes:
#   0 = all acceptance gates passed (Panfrost GLES2 + pixel readback, 0 fault
#       delta, USB-SSH healthy, Pixman fallback intact, 0 pstore crashes)
#   1 = one or more acceptance gates failed (capture directory preserved)
#   2 = invalid CLI arguments

set -uo pipefail

TIMEOUT_SECS="${P3S_GPU_TIMEOUT:-15}"
PM_WAIT_MS="${P3S_GPU_PM_WAIT_MS:-150}"
OUT_DIR="${P3S_GPU_OUT:-}"
IGNORE_PRIOR_PSTORE=0

while [ $# -gt 0 ]; do
	case "$1" in
	--out)
		[ $# -ge 2 ] || { echo "missing value for --out" >&2; exit 2; }
		OUT_DIR="$2"; shift 2 ;;
	--timeout)
		[ $# -ge 2 ] || { echo "missing value for --timeout" >&2; exit 2; }
		TIMEOUT_SECS="$2"; shift 2 ;;
	--pm-wait-ms)
		[ $# -ge 2 ] || { echo "missing value for --pm-wait-ms" >&2; exit 2; }
		PM_WAIT_MS="$2"; shift 2 ;;
	--ignore-prior-pstore)
		IGNORE_PRIOR_PSTORE=1; shift ;;
	-h|--help)
		sed -n '2,32p' "$0"; exit 0 ;;
	*)
		echo "unknown argument: $1" >&2; exit 2 ;;
	esac
done

case "${TIMEOUT_SECS}" in
	''|*[!0-9]*) echo "invalid --timeout: ${TIMEOUT_SECS}" >&2; exit 2 ;;
esac
[ "${TIMEOUT_SECS}" -ge 1 ] || { echo "--timeout must be >= 1" >&2; exit 2; }

case "${PM_WAIT_MS}" in
	''|*[!0-9]*) echo "invalid --pm-wait-ms: ${PM_WAIT_MS}" >&2; exit 2 ;;
esac

if [ -z "${OUT_DIR}" ]; then
	OUT_DIR="/tmp/p3s-gpu-accept-$(date -u +%Y%m%dT%H%M%SZ)"
fi
mkdir -p "${OUT_DIR}/pstore"

# Overridable system paths/commands for host-side testing (device defaults otherwise)
DRI_NODE="${P3S_GPU_DRI_NODE:-/dev/dri/renderD128}"
GPU_SYSFS="${P3S_GPU_SYSFS:-/sys/bus/platform/devices/18500000.gpu}"
if [ ! -d "${GPU_SYSFS}" ] && [ -d /sys/class/drm/renderD128/device ]; then
	GPU_SYSFS="/sys/class/drm/renderD128/device"
fi
GPU_DT_NODE="${P3S_GPU_DT_NODE:-/proc/device-tree/soc@0/gpu@18500000}"
DEVFREQ_DIR="${P3S_GPU_DEVFREQ_DIR:-/sys/class/devfreq}"
REGULATOR_DIR="${P3S_GPU_REGULATOR_DIR:-/sys/class/regulator}"
GENPD_SUMMARY="${P3S_GPU_GENPD_SUMMARY:-/sys/kernel/debug/pm_genpd/pm_genpd_summary}"
PSTORE_DIR="${P3S_GPU_PSTORE_DIR:-/sys/fs/pstore}"
CONFIGFS_DIR="${P3S_GPU_CONFIGFS:-/sys/kernel/config}"
NET_DIR="${P3S_GPU_SYS_CLASS_NET:-/sys/class/net}"
UDC_DIR="${P3S_GPU_UDC_DIR:-/sys/class/udc}"
PROC_NET_TCP="${P3S_GPU_PROC_NET_TCP:-/proc/net/tcp}"
if [ -n "${P3S_GPU_PROC_NET_TCP6:-}" ]; then
	PROC_NET_TCP6="${P3S_GPU_PROC_NET_TCP6}"
elif [ "${PROC_NET_TCP}" = "/proc/net/tcp" ]; then
	PROC_NET_TCP6="/proc/net/tcp6"
else
	PROC_NET_TCP6="/dev/null"
fi
GREETD_CONF="${P3S_GPU_GREETD_CONF:-/etc/greetd/config.toml}"
ENV_FILE="${P3S_GPU_ENV_FILE:-/etc/environment}"
SESSION_WRAPPER="${P3S_GPU_SESSION_WRAPPER:-/usr/local/bin/p3s-phosh-session}"
MESA_LIBDIR="${P3S_GPU_MESA_LIBDIR:-/opt/mesa-g78/lib/aarch64-linux-gnu}"
DMESG_CMD="${P3S_GPU_DMESG_CMD:-dmesg}"
PGREP_CMD="${P3S_GPU_PGREP_CMD:-pgrep}"
RENDER_CMD="${P3S_GPU_RENDER_CMD:-}"

SUMMARY="${OUT_DIR}/summary.txt"
: > "${SUMMARY}"
FAIL_REASONS=""
PASS_COUNT=0
FAIL_COUNT=0

rec_pass() {
	echo "PASS: $*" | tee -a "${SUMMARY}"
	PASS_COUNT=$((PASS_COUNT + 1))
}

rec_fail() {
	local code="$1"; shift
	echo "FAIL: [${code}] $*" | tee -a "${SUMMARY}"
	FAIL_REASONS="${FAIL_REASONS:+${FAIL_REASONS},}${code}"
	FAIL_COUNT=$((FAIL_COUNT + 1))
}

rec_note() {
	echo "INFO: $*" | tee -a "${SUMMARY}"
}

capture_dmesg() {
	local dst="$1"
	if ! "${DMESG_CMD}" > "${dst}" 2> "${dst}.err"; then
		"${DMESG_CMD}" -T > "${dst}" 2>> "${dst}.err" || true
	fi
}

count_faults() {
	local logfile="$1"
	python3 - "${logfile}" <<'PYEOF'
import re, sys

text = open(sys.argv[1], errors="replace").read() if len(sys.argv) > 1 else ""
patterns = [
    ("shareability_fault", r"GPU_SHAREABILITY_FAULT"),
    ("as_active_stuck", r"AS_ACTIVE bit stuck"),
    ("power_trans_timeout", r"(?:shader|l2|tiler)\s+power transition timeout"),
    ("soft_reset_timeout", r"gpu soft reset timed out"),
    ("sched_timeout", r"gpu sched timeout"),
    ("job_config_fault", r"JOB_CONFIG_FAULT"),
    ("data_invalid_fault", r"DATA_INVALID_FAULT"),
    ("page_fault", r"Unhandled Page fault"),
    ("kernel_oops_panic", r"(?:Unable to handle kernel|Internal error:|Kernel panic|Oops:|BUG:)"),
]
for key, pat in patterns:
    print(f"{key}={len(re.findall(pat, text, re.IGNORECASE))}")
PYEOF
}

capture_gpu_power() {
	local label="$1" out="$2"
	{
		echo "=== GPU power snapshot (${label}) $(date -u +%Y-%m-%dT%H:%M:%SZ) ==="
		for attr in stage status; do
			if [ -r "${GPU_SYSFS}/${attr}" ]; then
				printf 'sysfs.%s=%s\n' "${attr}" "$(tr -d '\r\n' < "${GPU_SYSFS}/${attr}" 2>/dev/null)"
			fi
		done
		if [ -d "${GPU_SYSFS}/power" ]; then
			for attr in runtime_status control runtime_active_time runtime_suspended_time autosuspend_delay_ms; do
				if [ -r "${GPU_SYSFS}/power/${attr}" ]; then
					printf 'sysfs.%s=%s\n' "${attr}" "$(tr -d '\r\n' < "${GPU_SYSFS}/power/${attr}" 2>/dev/null)"
				fi
			done
		else
			echo "sysfs.power=absent (${GPU_SYSFS}/power)"
		fi

		if [ -d "${DEVFREQ_DIR}" ]; then
			for d in "${DEVFREQ_DIR}"/*; do
				[ -d "${d}" ] || continue
				case "${d##*/}" in
				*18500000*|*gpu*|*mali*|*panfrost*)
					for attr in cur_freq target_freq governor; do
						[ -r "${d}/${attr}" ] && printf 'devfreq.%s.%s=%s\n' "${d##*/}" "${attr}" "$(tr -d '\r\n' < "${d}/${attr}" 2>/dev/null)"
					done
					;;
				esac
			done
		fi

		if [ -d "${REGULATOR_DIR}" ]; then
			for r in "${REGULATOR_DIR}"/*; do
				[ -d "${r}" ] || continue
				rname=$(tr -d '\r\n' < "${r}/name" 2>/dev/null || printf '%s' "${r##*/}")
				case "${rname}" in
				*buck1*|*g3d*|*mali*)
					rstate=$([ -r "${r}/state" ] && tr -d '\r\n' < "${r}/state" 2>/dev/null || echo "unknown")
					ruv=$([ -r "${r}/microvolts" ] && tr -d '\r\n' < "${r}/microvolts" 2>/dev/null || echo "unknown")
					printf 'regulator.%s=state:%s microvolts:%s\n' "${rname}" "${rstate}" "${ruv}"
					;;
				esac
			done
		fi

		if [ -r "${GENPD_SUMMARY}" ]; then
			grep -iE 'g3d|gpu|domain' "${GENPD_SUMMARY}" 2>/dev/null || true
		fi
	} >> "${out}"
}

check_pixman_fallback() {
	local rc=0
	if [ -r "${GREETD_CONF}" ] \
	   && grep -q 'p3s-phosh-session' "${GREETD_CONF}" \
	   && [ -r "${SESSION_WRAPPER}" ] \
	   && grep -q 'fallback_pixman' "${SESSION_WRAPPER}" \
	   && grep -q 'WLR_RENDERER=pixman' "${SESSION_WRAPPER}" \
	   && grep -q 'LIBGL_ALWAYS_SOFTWARE=1' "${SESSION_WRAPPER}" \
	   && grep -q 'GSK_RENDERER=cairo' "${SESSION_WRAPPER}"; then
		rec_pass "Automatic Pixman fallback preserved via ${SESSION_WRAPPER} in ${GREETD_CONF}"
		return 0
	fi

	if [ -r "${GREETD_CONF}" ]; then
		if grep -q 'WLR_RENDERER=pixman' "${GREETD_CONF}" \
		   && grep -q 'LIBGL_ALWAYS_SOFTWARE=1' "${GREETD_CONF}" \
		   && grep -q 'GSK_RENDERER=cairo' "${GREETD_CONF}"; then
			rec_pass "Pixman fallback preserved in ${GREETD_CONF}"
		else
			rec_fail "pixman-fallback-broken" "${GREETD_CONF} does not enforce Pixman/software fallback"
			rc=1
		fi
	else
		rec_fail "pixman-fallback-broken" "missing ${GREETD_CONF}"
		rc=1
	fi

	if [ -r "${ENV_FILE}" ]; then
		if grep -q 'WLR_RENDERER=pixman' "${ENV_FILE}" \
		   && grep -q 'LIBGL_ALWAYS_SOFTWARE=1' "${ENV_FILE}" \
		   && grep -q 'GSK_RENDERER=cairo' "${ENV_FILE}"; then
			rec_pass "Pixman fallback preserved in ${ENV_FILE}"
		else
			rec_fail "pixman-fallback-broken" "${ENV_FILE} does not preserve Pixman/software fallback"
			rc=1
		fi
	else
		rec_fail "pixman-fallback-broken" "missing ${ENV_FILE}"
		rc=1
	fi
	return "${rc}"
}

capture_session_pids() {
	local proc_name="$1"
	"${PGREP_CMD}" -x "${proc_name}" 2>/dev/null | sort | tr '\n' ',' | sed 's/,$//'
}

udc_not_attached() {
	local udc_count=0 attached_count=0 udc_state udc_f
	for udc_f in "${UDC_DIR}"/*/state; do
		[ -r "${udc_f}" ] || continue
		udc_count=$((udc_count + 1))
		udc_state=$(tr -d '\r\n' < "${udc_f}" 2>/dev/null || true)
		if [ "${udc_state}" != "not attached" ]; then
			attached_count=$((attached_count + 1))
		fi
	done
	[ "${udc_count}" -gt 0 ] && [ "${attached_count}" -eq 0 ]
}

check_usb_ssh_health() {
	local label="$1" out="$2"
	local gadget_ifs="" up_count=0 ssh_procs="" ssh_ports=0 udc_f udc_name udc_state
	{
		echo "=== USB-SSH snapshot (${label}) $(date -u +%Y-%m-%dT%H:%M:%SZ) ==="
		for udc_f in "${UDC_DIR}"/*/state; do
			[ -r "${udc_f}" ] || continue
			udc_name="${udc_f%/*}"
			udc_name="${udc_name##*/}"
			udc_state=$(tr -d '\r\n' < "${udc_f}" 2>/dev/null || echo "unknown")
			echo "udc.${udc_name}=${udc_state}"
		done
		for f in "${CONFIGFS_DIR}"/usb_gadget/*/functions/ncm.*/ifname \
		         "${CONFIGFS_DIR}"/usb_gadget/*/functions/rndis.*/ifname; do
			[ -r "${f}" ] || continue
			iface=$(tr -d '\r\n' < "${f}" 2>/dev/null)
			[ -n "${iface}" ] && gadget_ifs="${gadget_ifs:+${gadget_ifs} }${iface}"
		done
		for d in "${NET_DIR}"/ncm* "${NET_DIR}"/rndis* "${NET_DIR}"/usb* "${NET_DIR}"/enx*; do
			[ -e "${d}" ] || continue
			iface="${d##*/}"
			case " ${gadget_ifs} " in
				*" ${iface} "*) ;;
				*) gadget_ifs="${gadget_ifs:+${gadget_ifs} }${iface}" ;;
			esac
		done
		for iface in ${gadget_ifs}; do
			if [ -d "${NET_DIR}/${iface}" ]; then
				op=$(tr -d '\r\n' < "${NET_DIR}/${iface}/operstate" 2>/dev/null || echo "unknown")
				car=$(tr -d '\r\n' < "${NET_DIR}/${iface}/carrier" 2>/dev/null || echo "unknown")
				echo "net.${iface}=operstate:${op} carrier:${car}"
				case "${op}" in
					up|unknown) [ "${car}" = "1" ] && up_count=$((up_count + 1)) ;;
				esac
				[ "${op}" = "up" ] && [ "${car}" = "unknown" ] && up_count=$((up_count + 1))
			fi
		done

		ssh_procs=$("${PGREP_CMD}" -x 'sshd|dropbear|dropbear-static' 2>/dev/null | tr '\n' ' ' | sed 's/ *$//')
		echo "ssh.pids=${ssh_procs:-none}"

		if [ -r "${PROC_NET_TCP}" ]; then
			# Port 22 = 0x0016, Port 2222 = 0x08AE, TCP_LISTEN = 0A
			ssh_ports=$((ssh_ports + $(awk 'NR>1 && $4 == "0A" && ($2 ~ /:0016$/ || $2 ~ /:08AE$/) { c++ } END { print c+0 }' "${PROC_NET_TCP}" 2>/dev/null)))
		fi
		if [ -r "${PROC_NET_TCP6}" ]; then
			ssh_ports=$((ssh_ports + $(awk 'NR>1 && $4 == "0A" && ($2 ~ /:0016$/ || $2 ~ /:08AE$/) { c++ } END { print c+0 }' "${PROC_NET_TCP6}" 2>/dev/null)))
		fi
		echo "ssh.listen_sockets=${ssh_ports}"
	} >> "${out}"

	if udc_not_attached; then
		rec_note "usb-ssh: skipped (no USB cable attached) (${label})"
		return 0
	fi

	if [ "${up_count}" -ge 1 ] && [ -n "${ssh_procs}" ] && [ "${ssh_ports}" -ge 1 ]; then
		rec_pass "USB-SSH healthy (${label}): gadget_up=${up_count}, ssh_pids=[${ssh_procs}], listen=${ssh_ports}"
		return 0
	else
		rec_fail "usb-ssh-degraded" "USB-SSH unhealthy (${label}): gadget_up=${up_count}, ssh_pids=[${ssh_procs:-none}], listen=${ssh_ports}"
		return 1
	fi
}

inspect_pstore() {
	local pfiles=0 pcrash=0
	if [ -d "${PSTORE_DIR}" ]; then
		for f in "${PSTORE_DIR}"/*; do
			[ -f "${f}" ] || continue
			pfiles=$((pfiles + 1))
			cp -f "${f}" "${OUT_DIR}/pstore/${f##*/}" 2>/dev/null || true
			if grep -qiE 'Kernel panic|Oops:|Unable to handle kernel|BUG:|GPU_SHAREABILITY_FAULT|power transition timeout|soft reset timed out' "${f}" 2>/dev/null; then
				pcrash=$((pcrash + 1))
			fi
		done
	fi
	rec_note "pstore files=${pfiles}, crash_or_gpu_fault_markers=${pcrash} (dir=${PSTORE_DIR})"
	if [ "${pcrash}" -gt 0 ]; then
		if [ "${IGNORE_PRIOR_PSTORE}" -eq 1 ]; then
			rec_note "pstore crash markers archived (--ignore-prior-pstore set)"
		else
			rec_fail "pstore-crash-present" "found ${pcrash} crash/fault pstore file(s) in ${PSTORE_DIR} (archived to ${OUT_DIR}/pstore)"
		fi
	elif [ "${pfiles}" -eq 0 ]; then
		rec_pass "pstore clean (0 crash/ramoops files in ${PSTORE_DIR})"
	else
		rec_pass "pstore checked (${pfiles} file(s), 0 crash/fault markers)"
	fi
}

# Built-in GBM + EGL + GLES2 offscreen FBO render + glReadPixels probe.
# shellcheck disable=SC2329
run_builtin_gbm_gles2() {
	python3 - "${DRI_NODE}" "${PM_WAIT_MS}" <<'PYEOF'
import ctypes
import os
import sys
import time

dri_node = sys.argv[1]
pm_wait_ms = int(sys.argv[2])

gbm = ctypes.CDLL("libgbm.so.1")
egl = ctypes.CDLL("libEGL.so.1")
gles = ctypes.CDLL("libGLESv2.so.2")

EGL_NO_CONTEXT = ctypes.c_void_p(0)
EGL_NO_SURFACE = ctypes.c_void_p(0)
EGL_FALSE = 0
EGL_NONE = 0x3038
EGL_RENDERABLE_TYPE = 0x3040
EGL_SURFACE_TYPE = 0x3033
EGL_WINDOW_BIT = 0x0004
EGL_OPENGL_ES2_BIT = 0x0004
EGL_OPENGL_ES_API = 0x30A0
EGL_CONTEXT_CLIENT_VERSION = 0x3098
EGL_PLATFORM_GBM_KHR = 0x31D7
EGL_VENDOR = 0x3053
EGL_VERSION = 0x3054
EGL_EXTENSIONS = 0x3055
GBM_FORMAT_XRGB8888 = 0x34325258
GBM_BO_USE_RENDERING = 1 << 2

GL_VENDOR = 0x1F00
GL_RENDERER = 0x1F01
GL_VERSION = 0x1F02
GL_COLOR_BUFFER_BIT = 0x00004000
GL_TRIANGLES = 0x0004
GL_FLOAT = 0x1406
GL_FALSE = 0
GL_RGBA = 0x1908
GL_UNSIGNED_BYTE = 0x1401
GL_FRAGMENT_SHADER = 0x8B30
GL_VERTEX_SHADER = 0x8B31
GL_COMPILE_STATUS = 0x8B81
GL_LINK_STATUS = 0x8B82
GL_FRAMEBUFFER = 0x8D40
GL_RENDERBUFFER = 0x8D41
GL_COLOR_ATTACHMENT0 = 0x8CE0
GL_RGBA8 = 0x8058
GL_FRAMEBUFFER_COMPLETE = 0x8CD5

gbm.gbm_create_device.argtypes = [ctypes.c_int]
gbm.gbm_create_device.restype = ctypes.c_void_p
gbm.gbm_device_destroy.argtypes = [ctypes.c_void_p]
gbm.gbm_surface_create.argtypes = [ctypes.c_void_p, ctypes.c_uint32, ctypes.c_uint32, ctypes.c_uint32, ctypes.c_uint32]
gbm.gbm_surface_create.restype = ctypes.c_void_p
gbm.gbm_surface_destroy.argtypes = [ctypes.c_void_p]

egl.eglGetError.restype = ctypes.c_int
egl.eglGetProcAddress.argtypes = [ctypes.c_char_p]
egl.eglGetProcAddress.restype = ctypes.c_void_p
egl.eglGetDisplay.argtypes = [ctypes.c_void_p]
egl.eglGetDisplay.restype = ctypes.c_void_p
egl.eglInitialize.argtypes = [ctypes.c_void_p, ctypes.POINTER(ctypes.c_int), ctypes.POINTER(ctypes.c_int)]
egl.eglInitialize.restype = ctypes.c_uint
egl.eglQueryString.argtypes = [ctypes.c_void_p, ctypes.c_int]
egl.eglQueryString.restype = ctypes.c_char_p
egl.eglBindAPI.argtypes = [ctypes.c_uint]
egl.eglBindAPI.restype = ctypes.c_uint
egl.eglChooseConfig.argtypes = [ctypes.c_void_p, ctypes.POINTER(ctypes.c_int), ctypes.POINTER(ctypes.c_void_p), ctypes.c_int, ctypes.POINTER(ctypes.c_int)]
egl.eglChooseConfig.restype = ctypes.c_uint
egl.eglCreateContext.argtypes = [ctypes.c_void_p, ctypes.c_void_p, ctypes.c_void_p, ctypes.POINTER(ctypes.c_int)]
egl.eglCreateContext.restype = ctypes.c_void_p
egl.eglCreateWindowSurface.argtypes = [ctypes.c_void_p, ctypes.c_void_p, ctypes.c_void_p, ctypes.POINTER(ctypes.c_int)]
egl.eglCreateWindowSurface.restype = ctypes.c_void_p
egl.eglMakeCurrent.argtypes = [ctypes.c_void_p, ctypes.c_void_p, ctypes.c_void_p, ctypes.c_void_p]
egl.eglMakeCurrent.restype = ctypes.c_uint
egl.eglDestroySurface.argtypes = [ctypes.c_void_p, ctypes.c_void_p]
egl.eglDestroyContext.argtypes = [ctypes.c_void_p, ctypes.c_void_p]
egl.eglTerminate.argtypes = [ctypes.c_void_p]

gles.glGetString.argtypes = [ctypes.c_uint]
gles.glGetString.restype = ctypes.c_char_p
gles.glGetError.restype = ctypes.c_uint
gles.glGenFramebuffers.argtypes = [ctypes.c_int, ctypes.POINTER(ctypes.c_uint)]
gles.glBindFramebuffer.argtypes = [ctypes.c_uint, ctypes.c_uint]
gles.glGenRenderbuffers.argtypes = [ctypes.c_int, ctypes.POINTER(ctypes.c_uint)]
gles.glBindRenderbuffer.argtypes = [ctypes.c_uint, ctypes.c_uint]
gles.glRenderbufferStorage.argtypes = [ctypes.c_uint, ctypes.c_uint, ctypes.c_int, ctypes.c_int]
gles.glFramebufferRenderbuffer.argtypes = [ctypes.c_uint, ctypes.c_uint, ctypes.c_uint, ctypes.c_uint]
gles.glCheckFramebufferStatus.argtypes = [ctypes.c_uint]
gles.glCheckFramebufferStatus.restype = ctypes.c_uint
gles.glViewport.argtypes = [ctypes.c_int, ctypes.c_int, ctypes.c_int, ctypes.c_int]
gles.glClearColor.argtypes = [ctypes.c_float, ctypes.c_float, ctypes.c_float, ctypes.c_float]
gles.glClear.argtypes = [ctypes.c_uint]
gles.glCreateShader.argtypes = [ctypes.c_uint]
gles.glCreateShader.restype = ctypes.c_uint
gles.glShaderSource.argtypes = [ctypes.c_uint, ctypes.c_int, ctypes.POINTER(ctypes.c_char_p), ctypes.POINTER(ctypes.c_int)]
gles.glCompileShader.argtypes = [ctypes.c_uint]
gles.glGetShaderiv.argtypes = [ctypes.c_uint, ctypes.c_uint, ctypes.POINTER(ctypes.c_int)]
gles.glCreateProgram.restype = ctypes.c_uint
gles.glAttachShader.argtypes = [ctypes.c_uint, ctypes.c_uint]
gles.glLinkProgram.argtypes = [ctypes.c_uint]
gles.glGetProgramiv.argtypes = [ctypes.c_uint, ctypes.c_uint, ctypes.POINTER(ctypes.c_int)]
gles.glUseProgram.argtypes = [ctypes.c_uint]
gles.glVertexAttribPointer.argtypes = [ctypes.c_uint, ctypes.c_int, ctypes.c_uint, ctypes.c_ubyte, ctypes.c_int, ctypes.c_void_p]
gles.glEnableVertexAttribArray.argtypes = [ctypes.c_uint]
gles.glDrawArrays.argtypes = [ctypes.c_uint, ctypes.c_int, ctypes.c_int]
gles.glFinish.argtypes = []
gles.glReadPixels.argtypes = [ctypes.c_int, ctypes.c_int, ctypes.c_int, ctypes.c_int, ctypes.c_uint, ctypes.c_uint, ctypes.c_void_p]

fd = os.open(dri_node, os.O_RDWR)
gbm_dev = gbm.gbm_create_device(fd)
if not gbm_dev:
    sys.exit("gbm_create_device failed")

dpy = None
get_plat_ptr = egl.eglGetProcAddress(b"eglGetPlatformDisplayEXT")
if get_plat_ptr:
    get_plat = ctypes.CFUNCTYPE(ctypes.c_void_p, ctypes.c_uint, ctypes.c_void_p, ctypes.c_void_p)(get_plat_ptr)
    dpy = get_plat(EGL_PLATFORM_GBM_KHR, gbm_dev, None)
if not dpy:
    dpy = egl.eglGetDisplay(gbm_dev)
if not dpy:
    sys.exit("eglGetDisplay failed")

maj, minv = ctypes.c_int(), ctypes.c_int()
if egl.eglInitialize(dpy, ctypes.byref(maj), ctypes.byref(minv)) == EGL_FALSE:
    sys.exit(f"eglInitialize failed: 0x{egl.eglGetError():x}")
if egl.eglBindAPI(EGL_OPENGL_ES_API) == EGL_FALSE:
    sys.exit(f"eglBindAPI failed: 0x{egl.eglGetError():x}")

egl_exts = (egl.eglQueryString(dpy, EGL_EXTENSIONS) or b"").decode("utf-8", "replace")
surfaceless = "EGL_KHR_surfaceless_context" in egl_exts
cfg_attrs = (ctypes.c_int * 5)(
    EGL_RENDERABLE_TYPE, EGL_OPENGL_ES2_BIT,
    EGL_SURFACE_TYPE, EGL_WINDOW_BIT,
    EGL_NONE,
)
cfg = ctypes.c_void_p()
num_cfg = ctypes.c_int()
if egl.eglChooseConfig(dpy, cfg_attrs, ctypes.byref(cfg), 1, ctypes.byref(num_cfg)) == EGL_FALSE or num_cfg.value < 1:
    sys.exit(f"eglChooseConfig failed: 0x{egl.eglGetError():x}")

ctx_attrs = (ctypes.c_int * 3)(EGL_CONTEXT_CLIENT_VERSION, 2, EGL_NONE)
ctx = egl.eglCreateContext(dpy, cfg, EGL_NO_CONTEXT, ctx_attrs)
if not ctx:
    sys.exit(f"eglCreateContext failed: 0x{egl.eglGetError():x}")

gbm_surf = None
egl_surf = EGL_NO_SURFACE
if not surfaceless:
    gbm_surf = gbm.gbm_surface_create(gbm_dev, 64, 64, GBM_FORMAT_XRGB8888, GBM_BO_USE_RENDERING)
    if not gbm_surf:
        sys.exit("gbm_surface_create failed")
    egl_surf = egl.eglCreateWindowSurface(dpy, cfg, gbm_surf, None)
    if not egl_surf:
        sys.exit(f"eglCreateWindowSurface failed: 0x{egl.eglGetError():x}")

if egl.eglMakeCurrent(dpy, egl_surf, egl_surf, ctx) == EGL_FALSE:
    sys.exit(f"eglMakeCurrent failed: 0x{egl.eglGetError():x}")

vendor = (gles.glGetString(GL_VENDOR) or b"").decode("utf-8", "replace")
renderer = (gles.glGetString(GL_RENDERER) or b"").decode("utf-8", "replace")
version = (gles.glGetString(GL_VERSION) or b"").decode("utf-8", "replace")
print(f"EGL_VENDOR={(egl.eglQueryString(dpy, EGL_VENDOR) or b'').decode('utf-8', 'replace')}")
print(f"EGL_VERSION={(egl.eglQueryString(dpy, EGL_VERSION) or b'').decode('utf-8', 'replace')}")
print(f"GL_VENDOR={vendor}")
print(f"GL_RENDERER={renderer}")
print(f"GL_VERSION={version}")

fbo = ctypes.c_uint()
rbo = ctypes.c_uint()
gles.glGenFramebuffers(1, ctypes.byref(fbo))
gles.glBindFramebuffer(GL_FRAMEBUFFER, fbo.value)
gles.glGenRenderbuffers(1, ctypes.byref(rbo))
gles.glBindRenderbuffer(GL_RENDERBUFFER, rbo.value)
gles.glRenderbufferStorage(GL_RENDERBUFFER, GL_RGBA8, 64, 64)
gles.glFramebufferRenderbuffer(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_RENDERBUFFER, rbo.value)
if gles.glCheckFramebufferStatus(GL_FRAMEBUFFER) != GL_FRAMEBUFFER_COMPLETE:
    sys.exit("FBO incomplete")

def compile_shader(stype, src):
    sh = gles.glCreateShader(stype)
    csrc = ctypes.c_char_p(src)
    gles.glShaderSource(sh, 1, ctypes.byref(csrc), None)
    gles.glCompileShader(sh)
    ok = ctypes.c_int()
    gles.glGetShaderiv(sh, GL_COMPILE_STATUS, ctypes.byref(ok))
    if not ok.value:
        sys.exit(f"shader compile failed (type=0x{stype:x})")
    return sh

vs = compile_shader(GL_VERTEX_SHADER, b"attribute vec2 pos; void main() { gl_Position = vec4(pos, 0.0, 1.0); }")
fs = compile_shader(GL_FRAGMENT_SHADER, b"precision mediump float; void main() { gl_FragColor = vec4(0.0, 1.0, 0.0, 1.0); }")
prog = gles.glCreateProgram()
gles.glAttachShader(prog, vs)
gles.glAttachShader(prog, fs)
gles.glLinkProgram(prog)
linked = ctypes.c_int()
gles.glGetProgramiv(prog, GL_LINK_STATUS, ctypes.byref(linked))
if not linked.value:
    sys.exit("program link failed")
gles.glUseProgram(prog)

verts = (ctypes.c_float * 6)(-1.0, -1.0, 3.0, -1.0, -1.0, 3.0)
gles.glVertexAttribPointer(0, 2, GL_FLOAT, GL_FALSE, 0, verts)
gles.glEnableVertexAttribArray(0)
gles.glViewport(0, 0, 64, 64)

def render_burst(tag, frames):
    for _ in range(frames):
        gles.glClearColor(0.1, 0.0, 0.0, 1.0)
        gles.glClear(GL_COLOR_BUFFER_BIT)
        gles.glDrawArrays(GL_TRIANGLES, 0, 3)
    gles.glFinish()
    err = gles.glGetError()
    if err != 0:
        sys.exit(f"{tag}: glGetError=0x{err:x}")
    px = (ctypes.c_ubyte * 4)()
    gles.glReadPixels(32, 32, 1, 1, GL_RGBA, GL_UNSIGNED_BYTE, px)
    r, g, b, a = px[0], px[1], px[2], px[3]
    if g < 200 or r > 20 or b > 20 or a < 200:
        sys.exit(f"{tag}: glReadPixels mismatch rgba=({r},{g},{b},{a})")
    print(f"READBACK_{tag}=rgba({r},{g},{b},{a})")

render_burst("BURST1", 15)
if pm_wait_ms > 0:
    time.sleep(pm_wait_ms / 1000.0)
render_burst("BURST2", 15)
print("READBACK_OK=1")

egl.eglMakeCurrent(dpy, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT)
if egl_surf:
    egl.eglDestroySurface(dpy, egl_surf)
if gbm_surf:
    gbm.gbm_surface_destroy(gbm_surf)
egl.eglDestroyContext(dpy, ctx)
egl.eglTerminate(dpy)
gbm.gbm_device_destroy(gbm_dev)
os.close(fd)
PYEOF
}

# ------------------------------------------------------------------ 1. Pre-flight
{
	echo "date_utc=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
	echo "uname=$(uname -a 2>/dev/null || echo unknown)"
	echo "dri_node=${DRI_NODE}"
	echo "gpu_sysfs=${GPU_SYSFS}"
	echo "dt_dma_coherent=$([ -e "${GPU_DT_NODE}/dma-coherent" ] && echo present || echo absent)"
} > "${OUT_DIR}/meta.txt"

rec_note "output dir: ${OUT_DIR}"
check_pixman_fallback || true

GREETD_PIDS_BEFORE=$(capture_session_pids "greetd")
PHOC_PIDS_BEFORE=$(capture_session_pids "phoc")
echo "greetd_pids_before=${GREETD_PIDS_BEFORE:-none}" >> "${OUT_DIR}/meta.txt"
echo "phoc_pids_before=${PHOC_PIDS_BEFORE:-none}" >> "${OUT_DIR}/meta.txt"

inspect_pstore
capture_dmesg "${OUT_DIR}/dmesg_before.log"
count_faults "${OUT_DIR}/dmesg_before.log" > "${OUT_DIR}/faults_before.txt"
capture_gpu_power "before" "${OUT_DIR}/gpu_power.txt"
check_usb_ssh_health "before" "${OUT_DIR}/usb_ssh.txt" || true

# ------------------------------------------------------------------ 2. Render node check
if [ ! -e "${DRI_NODE}" ]; then
	rec_fail "dri-node-missing" "missing DRM render node ${DRI_NODE} (run sudo -n p3s-gpu-init --target 4 first)"
else
	rec_pass "DRM render node present (${DRI_NODE}); idle presence does not prove rendering"

	# -------------------------------------------------------------- 3. GLES2 exercise
	RENDER_LOG="${OUT_DIR}/render.log"
	if [ -n "${RENDER_CMD}" ]; then
		timeout "${TIMEOUT_SECS}" env -u LIBGL_ALWAYS_SOFTWARE -u WLR_RENDERER -u GSK_RENDERER \
			PAN_MESA_DEBUG=noafbc "${RENDER_CMD}" "${DRI_NODE}" "${PM_WAIT_MS}" > "${RENDER_LOG}" 2>&1
		RENDER_RC=$?
	else
		export -f run_builtin_gbm_gles2 2>/dev/null || true
		MESA_ENV=""
		if [ -d "${MESA_LIBDIR}" ]; then
			MESA_ENV="LD_LIBRARY_PATH=${MESA_LIBDIR} LIBGL_DRIVERS_PATH=${MESA_LIBDIR}/dri GBM_BACKENDS_PATH=${MESA_LIBDIR}/gbm"
			if [ -f "${MESA_LIBDIR}/../../share/glvnd/egl_vendor.d/50_mesa.json" ]; then
				MESA_ENV="${MESA_ENV} __EGL_VENDOR_LIBRARY_FILENAMES=${MESA_LIBDIR}/../../share/glvnd/egl_vendor.d/50_mesa.json"
			fi
		fi
		# shellcheck disable=SC2086
		timeout "${TIMEOUT_SECS}" env -u LIBGL_ALWAYS_SOFTWARE -u WLR_RENDERER -u GSK_RENDERER \
			PAN_MESA_DEBUG=noafbc DRI_NODE="${DRI_NODE}" PM_WAIT_MS="${PM_WAIT_MS}" \
			${MESA_ENV} bash -c 'run_builtin_gbm_gles2' > "${RENDER_LOG}" 2>&1
		RENDER_RC=$?
	fi

	if [ "${RENDER_RC}" -eq 124 ] || [ "${RENDER_RC}" -eq 137 ]; then
		rec_fail "render-timeout" "GLES2 render exercise timed out after ${TIMEOUT_SECS}s (rc=${RENDER_RC})"
	elif [ "${RENDER_RC}" -ne 0 ]; then
		rec_fail "render-failed" "GLES2 render exercise failed (rc=${RENDER_RC}); see ${RENDER_LOG}"
	else
		GL_REND=$(sed -n 's/^GL_RENDERER=//p' "${RENDER_LOG}" | head -n1)
		READBACK=$(sed -n 's/^READBACK_OK=//p' "${RENDER_LOG}" | head -n1)
		if [ -z "${GL_REND}" ]; then
			rec_fail "missing-renderer-identity" "render exercise produced no GL_RENDERER identity"
		elif printf '%s\n' "${GL_REND}" | grep -qiE 'llvmpipe|softpipe|swrast|swiftshader|pixman'; then
			rec_fail "software-renderer" "software fallback detected (GL_RENDERER=${GL_REND}), hardware acceleration unproven"
		elif ! printf '%s\n' "${GL_REND}" | grep -qiE 'panfrost|mali'; then
			rec_fail "unexpected-renderer" "unexpected GL_RENDERER=${GL_REND} (expected Panfrost/Mali)"
		else
			rec_pass "hardware GL_RENDERER confirmed: ${GL_REND}"
		fi

		if [ "${READBACK}" = "1" ] && grep -q '^READBACK_BURST1=' "${RENDER_LOG}" && grep -q '^READBACK_BURST2=' "${RENDER_LOG}"; then
			rec_pass "two-burst GLES2 FBO draw + glReadPixels verified across ${PM_WAIT_MS}ms gap"
		else
			rec_fail "missing-render-proof" "missing two-burst GLES2 glReadPixels proof (idle probe is insufficient)"
		fi
	fi
fi

# ------------------------------------------------------------------ 4. Post-run evidence
capture_gpu_power "after" "${OUT_DIR}/gpu_power.txt"
capture_dmesg "${OUT_DIR}/dmesg_after.log"
count_faults "${OUT_DIR}/dmesg_after.log" > "${OUT_DIR}/faults_after.txt"

DELTA_SUM=$(python3 - "${OUT_DIR}/faults_before.txt" "${OUT_DIR}/faults_after.txt" "${OUT_DIR}/fault_delta.txt" <<'PYEOF'
import sys

def load(p):
    d = {}
    for line in open(p):
        k, v = line.strip().split("=", 1)
        d[k] = int(v)
    return d

b = load(sys.argv[1])
a = load(sys.argv[2])
total = 0
lines = []
for k in a:
    delta = a[k] - b.get(k, 0)
    if delta < 0:
        delta = a[k]
    total += delta
    lines.append(f"{k}_before={b.get(k, 0)} {k}_after={a[k]} {k}_delta={delta}")
open(sys.argv[3], "w").write("\n".join(lines) + "\n")
print(total)
PYEOF
)

if [ "${DELTA_SUM:-0}" -eq 0 ]; then
	rec_pass "kernel fault delta == 0 across GLES2 test (see ${OUT_DIR}/fault_delta.txt)"
else
	rec_fail "kernel-fault-delta" "detected ${DELTA_SUM} new kernel/GPU fault(s) during GLES2 run (see ${OUT_DIR}/fault_delta.txt)"
fi

check_usb_ssh_health "after" "${OUT_DIR}/usb_ssh.txt" || true

GREETD_PIDS_AFTER=$(capture_session_pids "greetd")
PHOC_PIDS_AFTER=$(capture_session_pids "phoc")
echo "greetd_pids_after=${GREETD_PIDS_AFTER:-none}" >> "${OUT_DIR}/meta.txt"
echo "phoc_pids_after=${PHOC_PIDS_AFTER:-none}" >> "${OUT_DIR}/meta.txt"

if [ "${GREETD_PIDS_BEFORE}" = "${GREETD_PIDS_AFTER}" ] && [ "${PHOC_PIDS_BEFORE}" = "${PHOC_PIDS_AFTER}" ]; then
	rec_pass "greetd/phoc session undisturbed (PIDs unchanged; Pixman session not restarted)"
else
	rec_fail "greetd-restarted" "greetd/phoc PIDs changed during run (before=${GREETD_PIDS_BEFORE:-none}/${PHOC_PIDS_BEFORE:-none}, after=${GREETD_PIDS_AFTER:-none}/${PHOC_PIDS_AFTER:-none})"
fi

echo "===================================" | tee -a "${SUMMARY}"
if [ "${FAIL_COUNT}" -eq 0 ]; then
	echo "RESULT=PASS pass=${PASS_COUNT} fail=${FAIL_COUNT} out=${OUT_DIR}" | tee -a "${SUMMARY}"
	exit 0
else
	echo "RESULT=FAIL pass=${PASS_COUNT} fail=${FAIL_COUNT} reasons=${FAIL_REASONS} out=${OUT_DIR}" | tee -a "${SUMMARY}"
	exit 1
fi
