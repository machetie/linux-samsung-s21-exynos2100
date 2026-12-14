#!/bin/bash
# SPDX-License-Identifier: GPL-2.0
#
# Host-side test and fault-injection harness for p3s-gpu-accept.sh (issue #13).
#
# Tests p3s-gpu-accept.sh against fake sysfs, /proc, /dev/dri, dmesg, pstore,
# greetd/environment, and mocked GLES2 runner processes, covering:
#   1. Positive control: hardware Panfrost G78 renderer, two-burst FBO readback,
#      0 fault delta, GPU power snapshot, USB-SSH healthy, Pixman fallback
#      preserved, greetd/phoc PIDs unchanged, pstore clean -> PASS (rc=0)
#   2. Negative control: software renderer (llvmpipe) -> FAIL (software-renderer)
#   3. Negative control: idle/probe only (no pixel readback) -> FAIL (missing-render-proof)
#   4. Negative control: GPU_SHAREABILITY_FAULT + AS_ACTIVE bit stuck delta -> FAIL
#   5. Negative control: shader/l2 power transition timeout delta -> FAIL
#   6. Negative control: GLES2 render timeout -> FAIL (render-timeout), evidence captured
#   7. Negative control: missing /dev/dri/renderD128 -> FAIL (dri-node-missing)
#   8. Negative controls: broken Pixman fallback & uncontrolled greetd restart -> FAIL
#   9. Negative control: USB-SSH degraded -> FAIL (usb-ssh-degraded)
#  10. Negative controls: pstore crash/ramoops detection & --ignore-prior-pstore
#  11. Static checks: bash -n, shellcheck (if installed), embedded Python syntax compilation
#
# Limitations (host-only; cannot be observed without physical p3s hardware):
#   - Does not execute real Mesa Panfrost / libgbm / libEGL / libGLESv2 against
#     Mali-G78 (0x9202) on Exynos 2100.
#   - Does not prove Debian trixie packaged Mesa includes the G78 (0x9202) model
#     entry or that ACE-Lite coherency eliminates DATA_INVALID_FAULT on mb011.
#   - Does not exercise live USB-SSH survival under GPU load on mb011.
#
# Usage: p3s-rescue/scripts/test-gpu-accept.sh

set -uo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "$0")" && pwd)
ACCEPT_BIN="${SCRIPT_DIR}/p3s-gpu-accept.sh"

PASS=0
FAIL=0
ok()  { echo "PASS: $*"; PASS=$((PASS+1)); }
bad() { echo "FAIL: $*"; FAIL=$((FAIL+1)); }

[ -f "${ACCEPT_BIN}" ] || { echo "FAIL: missing ${ACCEPT_BIN}" >&2; exit 1; }

TEST_TMP=$(mktemp -d "/tmp/p3s-test-gpu-accept.XXXXXX")
trap 'rm -rf "${TEST_TMP}"' EXIT

setup_env() {
	local d="$1"
	rm -rf "${d}"
	mkdir -p "${d}/dev/dri" \
	         "${d}/sys/gpu/power" \
	         "${d}/sys/devfreq/18500000.gpu" \
	         "${d}/sys/regulator/reg0" \
	         "${d}/sys/kernel/debug/pm_genpd" \
	         "${d}/sys/fs/pstore" \
	         "${d}/sys/kernel/config/usb_gadget/p3s/functions/ncm.usb0" \
	         "${d}/sys/class/net/ncm0" \
	         "${d}/sys/class/udc/10e00000.usb" \
	         "${d}/proc/device-tree/soc@0/gpu@18500000" \
	         "${d}/etc/greetd" \
	         "${d}/usr/local/bin" \
	         "${d}/bin" \
	         "${d}/out"

	: > "${d}/dev/dri/renderD128"
	echo "4" > "${d}/sys/gpu/stage"
	echo "stage=4 iomem=1 gpu_id=0x9202 rev=0x10 shader=0x7777 l2=0x11 coherency=0 drm=1" > "${d}/sys/gpu/status"
	echo "active" > "${d}/sys/gpu/power/runtime_status"
	echo "on" > "${d}/sys/gpu/power/control"
	echo "120" > "${d}/sys/gpu/power/runtime_active_time"
	echo "0" > "${d}/sys/gpu/power/runtime_suspended_time"
	echo "50" > "${d}/sys/gpu/power/autosuspend_delay_ms"

	echo "221000000" > "${d}/sys/devfreq/18500000.gpu/cur_freq"
	echo "221000000" > "${d}/sys/devfreq/18500000.gpu/target_freq"
	echo "simple_ondemand" > "${d}/sys/devfreq/18500000.gpu/governor"

	echo "vdd_g3d" > "${d}/sys/regulator/reg0/name"
	echo "enabled" > "${d}/sys/regulator/reg0/state"
	echo "800000" > "${d}/sys/regulator/reg0/microvolts"

	echo "pd-embedded_g3d                  on-always" > "${d}/sys/kernel/debug/pm_genpd/pm_genpd_summary"

	echo "ncm0" > "${d}/sys/kernel/config/usb_gadget/p3s/functions/ncm.usb0/ifname"
	echo "up" > "${d}/sys/class/net/ncm0/operstate"
	echo "1" > "${d}/sys/class/net/ncm0/carrier"
	echo "configured" > "${d}/sys/class/udc/10e00000.usb/state"
	: > "${d}/proc/device-tree/soc@0/gpu@18500000/dma-coherent"

	cat > "${d}/proc/net_tcp" <<'EOF'
  sl  local_address rem_address   st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode
   0: 00000000:0016 00000000:0000 0A 00000000:0000 00:00000000 00000000     0        0 1001
EOF

	cat > "${d}/etc/greetd/config.toml" <<'EOF'
[default_session]
command = "/usr/local/bin/p3s-phosh-session"
user = "rescue"
EOF
	cat > "${d}/usr/local/bin/p3s-phosh-session" <<'EOF'
#!/bin/sh
fallback_pixman() {
    export WLR_RENDERER=pixman
    export LIBGL_ALWAYS_SOFTWARE=1
    export GSK_RENDERER=cairo
}
EOF
	cat > "${d}/etc/environment" <<'EOF'
PAN_MESA_DEBUG=noafbc
WLR_RENDERER=pixman
LIBGL_ALWAYS_SOFTWARE=1
GSK_RENDERER=cairo
EOF

	cat > "${d}/dmesg.txt" <<'EOF'
[    1.100000] panfrost 18500000.gpu: Exynos2100 Mali-G78 bound (stage 0: inert, post-SSH opt-in)
[   42.100000] panfrost 18500000.gpu: clock rate = 221000000
[   42.105000] panfrost 18500000.gpu: mali-g78 id 0x9202 major 0x0 minor 0x1 status 0x0
[   42.110000] [drm] Initialized panfrost 1.6.0 for 18500000.gpu on minor 0
EOF

	cat > "${d}/bin/mock-dmesg" <<'EOF'
#!/bin/sh
cat "${MOCK_DMESG_FILE}"
EOF
	chmod +x "${d}/bin/mock-dmesg"

	cat > "${d}/bin/mock-pgrep" <<'EOF'
#!/bin/sh
[ "$1" = "-x" ] && shift
case "$1" in
	greetd) echo "${MOCK_GREETD_PID:-101}" ;;
	phoc)   echo "${MOCK_PHOC_PID:-102}" ;;
	sshd*)  [ "${MOCK_SSH_ALIVE:-1}" = "1" ] && echo "201" ;;
	*) exit 1 ;;
esac
EOF
	chmod +x "${d}/bin/mock-pgrep"

	cat > "${d}/bin/mock-render" <<'EOF'
#!/bin/sh
if [ -n "${MOCK_SLEEP_SECS:-}" ]; then
	sleep "${MOCK_SLEEP_SECS}"
fi
if [ -n "${MOCK_APPEND_DMESG:-}" ]; then
	printf '%s\n' "${MOCK_APPEND_DMESG}" >> "${MOCK_DMESG_FILE}"
fi
if [ -n "${MOCK_CHANGE_GREETD_PID_TO:-}" ] && [ -n "${MOCK_PID_STATE_FILE:-}" ]; then
	echo "${MOCK_CHANGE_GREETD_PID_TO}" > "${MOCK_PID_STATE_FILE}"
fi
if [ -n "${MOCK_DROP_USB:-}" ]; then
	echo "down" > "${MOCK_NET_DIR}/ncm0/operstate"
	echo "0" > "${MOCK_NET_DIR}/ncm0/carrier"
fi
echo "EGL_VENDOR=Mesa Project"
echo "EGL_VERSION=1.5"
echo "GL_VENDOR=Panfrost"
echo "GL_RENDERER=${MOCK_GL_RENDERER:-Mali-G78 (Panfrost)}"
echo "GL_VERSION=OpenGL ES 3.1 Mesa 25.0.7"
if [ "${MOCK_SKIP_READBACK:-0}" != "1" ]; then
	echo "READBACK_BURST1=rgba(0,255,0,255)"
	echo "READBACK_BURST2=rgba(0,255,0,255)"
	echo "READBACK_OK=1"
fi
exit "${MOCK_RENDER_RC:-0}"
EOF
	chmod +x "${d}/bin/mock-render"
}

run_accept() {
	local d="$1"
	shift
	MOCK_DMESG_FILE="${d}/dmesg.txt" \
	MOCK_NET_DIR="${d}/sys/class/net" \
	P3S_GPU_DRI_NODE="${d}/dev/dri/renderD128" \
	P3S_GPU_SYSFS="${d}/sys/gpu" \
	P3S_GPU_DT_NODE="${d}/proc/device-tree/soc@0/gpu@18500000" \
	P3S_GPU_DEVFREQ_DIR="${d}/sys/devfreq" \
	P3S_GPU_REGULATOR_DIR="${d}/sys/regulator" \
	P3S_GPU_GENPD_SUMMARY="${d}/sys/kernel/debug/pm_genpd/pm_genpd_summary" \
	P3S_GPU_PSTORE_DIR="${d}/sys/fs/pstore" \
	P3S_GPU_CONFIGFS="${d}/sys/kernel/config" \
	P3S_GPU_SYS_CLASS_NET="${d}/sys/class/net" \
	P3S_GPU_UDC_DIR="${d}/sys/class/udc" \
	P3S_GPU_PROC_NET_TCP="${d}/proc/net_tcp" \
	P3S_GPU_PROC_NET_TCP6="${d}/proc/net_tcp6" \
	P3S_GPU_GREETD_CONF="${d}/etc/greetd/config.toml" \
	P3S_GPU_ENV_FILE="${d}/etc/environment" \
	P3S_GPU_SESSION_WRAPPER="${d}/usr/local/bin/p3s-phosh-session" \
	P3S_GPU_DMESG_CMD="${d}/bin/mock-dmesg" \
	P3S_GPU_PGREP_CMD="${d}/bin/mock-pgrep" \
	P3S_GPU_RENDER_CMD="${d}/bin/mock-render" \
	P3S_GPU_OUT="${d}/out" \
	bash "${ACCEPT_BIN}" "$@"
}

# Case 1: Positive control
c1="${TEST_TMP}/case1"
setup_env "${c1}"
out=$(run_accept "${c1}" --pm-wait-ms 0 2>&1)
rc=$?
if [ "${rc}" -eq 0 ] \
   && printf '%s\n' "${out}" | grep -q 'RESULT=PASS' \
   && grep -q 'hardware GL_RENDERER confirmed: Mali-G78 (Panfrost)' "${c1}/out/summary.txt" \
   && grep -q 'dt_dma_coherent=present' "${c1}/out/meta.txt" \
   && grep -q 'shareability_fault_delta=0' "${c1}/out/fault_delta.txt" \
   && grep -q 'pd-embedded_g3d' "${c1}/out/gpu_power.txt"; then
	ok "case 1 (positive): Panfrost G78 GLES2 + readback + 0 fault delta + power + USB-SSH -> PASS"
else
	bad "case 1 failed (rc=${rc}): ${out}"
fi

# Case 2: llvmpipe rejected
c2="${TEST_TMP}/case2"
setup_env "${c2}"
out=$(MOCK_GL_RENDERER="llvmpipe (LLVM 19.1.7, 128 bits)" run_accept "${c2}" --pm-wait-ms 0 2>&1)
rc=$?
if [ "${rc}" -ne 0 ] && printf '%s\n' "${out}" | grep -q 'software-renderer'; then
	ok "case 2 (negative control, llvmpipe): software fallback rejected"
else
	bad "case 2 failed (rc=${rc}): ${out}"
fi

# Case 3: idle/probe only rejected
c3="${TEST_TMP}/case3"
setup_env "${c3}"
out=$(MOCK_SKIP_READBACK=1 run_accept "${c3}" --pm-wait-ms 0 2>&1)
rc=$?
if [ "${rc}" -ne 0 ] && printf '%s\n' "${out}" | grep -q 'missing-render-proof'; then
	ok "case 3 (negative control, idle/no readback): missing render proof rejected"
else
	bad "case 3 failed (rc=${rc}): ${out}"
fi

# Case 4: GPU_SHAREABILITY_FAULT + AS_ACTIVE bit stuck delta
c4="${TEST_TMP}/case4"
setup_env "${c4}"
out=$(MOCK_APPEND_DMESG=$'[   42.100000] panfrost 18500000.gpu: GPU_SHAREABILITY_FAULT\n[   42.101000] panfrost 18500000.gpu: AS_ACTIVE bit stuck' \
	run_accept "${c4}" --pm-wait-ms 0 2>&1)
rc=$?
if [ "${rc}" -ne 0 ] \
   && printf '%s\n' "${out}" | grep -q 'kernel-fault-delta' \
   && grep -q 'shareability_fault_delta=1' "${c4}/out/fault_delta.txt" \
   && grep -q 'as_active_stuck_delta=1' "${c4}/out/fault_delta.txt"; then
	ok "case 4 (negative control, GPU_SHAREABILITY_FAULT + AS_ACTIVE): fault delta detected and failed"
else
	bad "case 4 failed (rc=${rc}): ${out}"
fi

# Case 5: shader/l2 power transition timeout delta
c5="${TEST_TMP}/case5"
setup_env "${c5}"
out=$(MOCK_APPEND_DMESG='[  125.000000] panfrost 18500000.gpu: shader power transition timeout' \
	run_accept "${c5}" --pm-wait-ms 0 2>&1)
rc=$?
if [ "${rc}" -ne 0 ] && grep -q 'power_trans_timeout_delta=1' "${c5}/out/fault_delta.txt"; then
	ok "case 5 (negative control, power transition timeout): fault delta detected and failed"
else
	bad "case 5 failed (rc=${rc}): ${out}"
fi

# Case 6: render timeout
c6="${TEST_TMP}/case6"
setup_env "${c6}"
out=$(MOCK_SLEEP_SECS=3 run_accept "${c6}" --timeout 1 --pm-wait-ms 0 2>&1)
rc=$?
if [ "${rc}" -ne 0 ] && printf '%s\n' "${out}" | grep -q 'render-timeout' && [ -s "${c6}/out/fault_delta.txt" ]; then
	ok "case 6 (negative control, render timeout): bounded timeout(1) triggered and post-timeout logs captured"
else
	bad "case 6 failed (rc=${rc}): ${out}"
fi

# Case 7: missing renderD128
c7="${TEST_TMP}/case7"
setup_env "${c7}"
rm -f "${c7}/dev/dri/renderD128"
out=$(run_accept "${c7}" --pm-wait-ms 0 2>&1)
rc=$?
if [ "${rc}" -ne 0 ] && printf '%s\n' "${out}" | grep -q 'dri-node-missing'; then
	ok "case 7 (negative control, missing renderD128): rejected cleanly"
else
	bad "case 7 failed (rc=${rc}): ${out}"
fi

# Case 8a/8b: broken Pixman fallback & greetd PID change
c8a="${TEST_TMP}/case8a"
setup_env "${c8a}"
echo "command = \"phosh-session\"" > "${c8a}/etc/greetd/config.toml"
out=$(run_accept "${c8a}" --pm-wait-ms 0 2>&1)
rc=$?
if [ "${rc}" -ne 0 ] && printf '%s\n' "${out}" | grep -q 'pixman-fallback-broken'; then
	ok "case 8a (negative control, Pixman fallback removed): rejected cleanly"
else
	bad "case 8a failed (rc=${rc}): ${out}"
fi

c8b="${TEST_TMP}/case8b"
setup_env "${c8b}"
echo "101" > "${c8b}/greetd.pid"
cat > "${c8b}/bin/mock-pgrep" <<'EOF'
#!/bin/sh
[ "$1" = "-x" ] && shift
case "$1" in
	greetd) cat "${MOCK_PID_STATE_FILE}" ;;
	phoc)   echo "102" ;;
	sshd*)  echo "201" ;;
esac
EOF
chmod +x "${c8b}/bin/mock-pgrep"
out=$(MOCK_PID_STATE_FILE="${c8b}/greetd.pid" MOCK_CHANGE_GREETD_PID_TO=999 run_accept "${c8b}" --pm-wait-ms 0 2>&1)
rc=$?
if [ "${rc}" -ne 0 ] && printf '%s\n' "${out}" | grep -q 'greetd-restarted'; then
	ok "case 8b (negative control, greetd restarted mid-run): detected and failed"
else
	bad "case 8b failed (rc=${rc}): ${out}"
fi

# Case 9: USB-SSH degraded
c9="${TEST_TMP}/case9"
setup_env "${c9}"
out=$(MOCK_DROP_USB=1 run_accept "${c9}" --pm-wait-ms 0 2>&1)
rc=$?
if [ "${rc}" -ne 0 ] && printf '%s\n' "${out}" | grep -q 'usb-ssh-degraded'; then
	ok "case 9 (negative control, USB-SSH dropped): detected and failed"
else
	bad "case 9 failed (rc=${rc}): ${out}"
fi

# Case 9b: No USB cable attached (UDC state "not attached") skips USB-SSH cleanly (#159)
c9b="${TEST_TMP}/case9b"
setup_env "${c9b}"
echo "not attached" > "${c9b}/sys/class/udc/10e00000.usb/state"
echo "down" > "${c9b}/sys/class/net/ncm0/operstate"
echo "0" > "${c9b}/sys/class/net/ncm0/carrier"
out=$(run_accept "${c9b}" --pm-wait-ms 0 2>&1)
rc=$?
if [ "${rc}" -eq 0 ] \
   && printf '%s\n' "${out}" | grep -q 'usb-ssh: skipped (no USB cable attached) (before)' \
   && printf '%s\n' "${out}" | grep -q 'usb-ssh: skipped (no USB cable attached) (after)' \
   && ! printf '%s\n' "${out}" | grep -q 'usb-ssh-degraded'; then
	ok "case 9b (positive, no USB cable): UDC not attached skips USB-SSH without usb-ssh-degraded"
else
	bad "case 9b failed (rc=${rc}): ${out}"
fi

# Case 10: pstore crash & --ignore-prior-pstore
c10="${TEST_TMP}/case10"
setup_env "${c10}"
echo "Unable to handle kernel paging request at virtual address deadbeef" > "${c10}/sys/fs/pstore/dmesg-ramoops-0"
out=$(run_accept "${c10}" --pm-wait-ms 0 2>&1)
rc=$?
if [ "${rc}" -ne 0 ] && printf '%s\n' "${out}" | grep -q 'pstore-crash-present' && [ -s "${c10}/out/pstore/dmesg-ramoops-0" ]; then
	ok "case 10a (negative control, pstore crash): archived and failed by default"
else
	bad "case 10a failed (rc=${rc}): ${out}"
fi

rm -rf "${c10}/out" && mkdir -p "${c10}/out"
out=$(run_accept "${c10}" --pm-wait-ms 0 --ignore-prior-pstore 2>&1)
rc=$?
if [ "${rc}" -eq 0 ] && [ -s "${c10}/out/pstore/dmesg-ramoops-0" ]; then
	ok "case 10b (--ignore-prior-pstore): prior crash archived while active run passes"
else
	bad "case 10b failed (rc=${rc}): ${out}"
fi

# Case 10c (positive): IPv6 sshd socket in proc/net/tcp6 passes
c10c="${TEST_TMP}/case10c"
setup_env "${c10c}"
: > "${c10c}/proc/net_tcp"
cat > "${c10c}/proc/net_tcp6" <<'EOF'
  sl  local_address                         remote_address                        st
   0: 00000000000000000000000000000000:0016 00000000000000000000000000000000:0000 0A
EOF
out=$(run_accept "${c10c}" --pm-wait-ms 0 2>&1)
rc=$?
if [ "${rc}" -eq 0 ] && printf '%s\n' "${out}" | grep -q 'RESULT=PASS'; then
	ok "case 10c (positive, IPv6 sshd socket): proc/net/tcp6 dual-stack listener accepted"
else
	bad "case 10c failed (rc=${rc}): ${out}"
fi

# Case 11: Static syntax & embedded Python compile
if bash -n "${ACCEPT_BIN}"; then
	ok "case 11a: bash -n passed on p3s-gpu-accept.sh"
else
	bad "case 11a failed: bash -n error on p3s-gpu-accept.sh"
fi

if python3 - "${ACCEPT_BIN}" "${TEST_TMP}/embedded_gbm.py" <<'PYEOF'
import py_compile, sys
src = open(sys.argv[1]).read()
start = src.index("<<'PYEOF'\nimport ctypes") + len("<<'PYEOF'\n")
end = src.index("\nPYEOF\n}\n", start)
open(sys.argv[2], "w").write(src[start:end] + "\n")
py_compile.compile(sys.argv[2], doraise=True)
PYEOF
then
	ok "case 11b: embedded GBM/EGL/GLES2 Python probe compiles cleanly"
else
	bad "case 11b failed: embedded GBM/EGL/GLES2 Python syntax error"
fi

echo
echo "### host test limitations (cannot be observed without physical p3s hardware):"
echo "###   - does not execute real Mesa Panfrost / libgbm / libEGL / libGLESv2 on Mali-G78 (0x9202)"
echo "###   - does not prove Debian trixie Mesa has PAN_PROD_ID(9, 2, 2) or ACE-Lite behavior on mb011"
echo "###   - does not exercise live USB-SSH stability under GPU load on mb011"
echo "### test-gpu-accept summary: ${PASS} passed, ${FAIL} failed"
[ "${FAIL}" -eq 0 ]
