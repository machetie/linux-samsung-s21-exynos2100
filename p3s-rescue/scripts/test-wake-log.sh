#!/bin/bash
# SPDX-License-Identifier: GPL-2.0
#
# Host-side regression test for p3s-wake-log, p3s-wake-last, and
# p3s-wake-log.service in p3s-rescue/scripts/build-rootfs.sh (#225).
#
# Usage:
#   p3s-rescue/scripts/test-wake-log.sh [BUILD_ROOTFS_SH]

set -euo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "$0")" && pwd)
BUILD_ROOTFS="${1:-${P3S_BUILD_ROOTFS:-${SCRIPT_DIR}/build-rootfs.sh}}"

if [ ! -r "${BUILD_ROOTFS}" ]; then
	echo "FAIL: unreadable build-rootfs.sh: ${BUILD_ROOTFS}" >&2
	exit 1
fi

PASS=0
FAIL=0
ok()  { echo "PASS: $*"; PASS=$((PASS + 1)); }
bad() { echo "FAIL: $*" >&2; FAIL=$((FAIL + 1)); }

TMP=$(mktemp -d /tmp/p3s-test-wake-log.XXXXXX)
trap 'rm -rf "${TMP}"' EXIT

extract_payload() {
	local target_path="$1"
	local out_file="$2"
	python3 - "${BUILD_ROOTFS}" "${target_path}" "${out_file}" <<'PYEOF'
import re, sys
src, target, out = sys.argv[1:4]
with open(src, "r", encoding="utf-8") as fh:
    text = fh.read()
pat = re.compile(
    r'tee\s+"?\$\{MNT\}' + re.escape(target) + r'"?\s*>\s*/dev/null\s*<<[\'"]?EOF[\'"]?\n(.*?)\nEOF',
    re.DOTALL,
)
m = pat.search(text)
if not m:
    sys.exit(1)
with open(out, "w", encoding="utf-8") as fh:
    fh.write(m.group(1) + "\n")
PYEOF
}

WAKE_LOG="${TMP}/p3s-wake-log"
WAKE_LAST="${TMP}/p3s-wake-last"
WAKE_UNIT="${TMP}/p3s-wake-log.service"

if extract_payload "/usr/local/sbin/p3s-wake-log" "${WAKE_LOG}" \
   && extract_payload "/usr/local/bin/p3s-wake-last" "${WAKE_LAST}" \
   && extract_payload "/etc/systemd/system/p3s-wake-log.service" "${WAKE_UNIT}"; then
	chmod 0755 "${WAKE_LOG}" "${WAKE_LAST}"
	ok "extracted p3s-wake-log, p3s-wake-last, and p3s-wake-log.service from build-rootfs.sh"
else
	bad "failed to extract wake-log payloads from ${BUILD_ROOTFS}"
	exit 1
fi

if python3 -m py_compile "${WAKE_LOG}" "${WAKE_LAST}"; then
	ok "p3s-wake-log and p3s-wake-last pass python3 py_compile"
else
	bad "py_compile failed"
fi

if ! grep -qE '^\s*(import|from)\s+(socket|http|urllib|requests)\b' "${WAKE_LOG}" "${WAKE_LAST}"; then
	ok "p3s-wake-log and p3s-wake-last import zero network modules"
else
	bad "unexpected network module import in wake-log scripts"
fi

if grep -q '^User=root$' "${WAKE_UNIT}" \
   && grep -q '^ExecStart=/usr/local/sbin/p3s-wake-log$' "${WAKE_UNIT}" \
   && grep -q '^WantedBy=multi-user\.target$' "${WAKE_UNIT}" \
   && grep -q 'Before=p3s-dpms-bl-sync\.service' "${WAKE_UNIT}" \
   && grep -q 'ln -sf /etc/systemd/system/p3s-wake-log\.service "${MNT}/etc/systemd/system/multi-user\.target\.wants/p3s-wake-log\.service"' "${BUILD_ROOTFS}"; then
	ok "p3s-wake-log.service unit and multi-user.target.wants link match invariants"
else
	bad "p3s-wake-log.service unit or symlink missing required directives"
fi

# Mock sysfs / debugfs / MMIO / event stream
MOCK="${TMP}/mock"
mkdir -p "${MOCK}/bl" "${MOCK}/dbg"
printf '11111111-2222-3333-4444-555555555555\n' > "${MOCK}/boot_id"
printf '0\n' > "${MOCK}/bl/bl_power"
printf '2027\n' > "${MOCK}/bl/actual_brightness"
cat > "${MOCK}/dbg/tx_journal" <<'EOF'
total=10
seq=8 t_ms=1000 bl_power=0 br=2027 blank=0 mode=3 cmd=KEY2 OFF hdr=0x00000339 payload=0x00a5a5f0 fifo_pre=0x00005507 fifo_post=0x00005507 isrc=0x32140000 ret=0
seq=9 t_ms=1012 bl_power=0 br=2027 blank=0 mode=3 cmd=DCS 0x29 hdr=0x00000239 payload=0x00000029 fifo_pre=0x00005507 fifo_post=0x00005507 isrc=0x13140000 ret=0
seq=10 t_ms=1012 bl_power=0 br=2027 blank=0 mode=3 cmd=KEY1 OFF hdr=0x00000339 payload=0x005a5a9f fifo_pre=0x00005507 fifo_post=0x00005507 isrc=0x33140000 ret=0
EOF
cat > "${MOCK}/dbg/dcs_state" <<'EOF'
blanked=0 dbv=2027 off_mode=3 mask_decon=0 decon_held=0 decon_global=0x00000133 decon_trig=0x00003061 decon_te=0x10001000 dsim_mipi=0x00000000 dsim_dphy=0x0000010f dsim_isrc=0x33140000 lp=1 tx_lp=0 pkt_go=1 presc=0
reg=0x0a ret=0 isrc=0x12140000 fifo=0x00004507 clk=0x06131f05 words=1 di=0x21 ecc=0x18/0x18(OK) err=0x0000 len=1 data=9f raw=0x18009f21
reg=0x0e ret=0 isrc=0x12140000 fifo=0x00004507 clk=0x06131f05 words=1 di=0x21 ecc=0x3e/0x3e(OK) err=0x0000 len=1 data=80 raw=0x3e008021
reg=0x05 ret=0 isrc=0x12140000 fifo=0x00004507 clk=0x06131f05 words=1 di=0x21 ecc=0x12/0x12(OK) err=0x0000 len=1 data=00 raw=0x12000021
EOF
printf 'reg=0x0f ret=0 isrc=0x12140000 fifo=0x00004507 clk=0x06131f05 words=1 di=0x21 ecc=0x14/0x14(OK) err=0x0000 len=1 data=c0 raw=0x1400c021\n' > "${MOCK}/dbg/dcs_reg_0f"
printf 'reg=0xba ret=0 isrc=0x12140000 fifo=0x00004507 clk=0x06131f05 words=1 di=0x21 ecc=0x12/0x12(OK) err=0x0000 len=1 data=00 raw=0x12000021\n' > "${MOCK}/dbg/dcs_reg_ba"
printf '{"decon_trig": "0x00003061", "te0": 65530, "te1": 6, "dsim_isrc": "0x33140000"}\n' > "${MOCK}/mmio.json"

cat > "${MOCK}/events.sh" <<'EOF'
#!/bin/sh
printf 'dpms=On -> bl_power=0\n'
printf 'dpms=Off -> bl_power=4\n'
EOF
chmod 0755 "${MOCK}/events.sh"

LOG_FILE="${TMP}/p3s-wake.log"
P3S_WAKE_LOG_FILE="${LOG_FILE}" \
P3S_WAKE_LOG_DEBUG_DIR="${MOCK}/dbg" \
P3S_WAKE_LOG_BL_DIR="${MOCK}/bl" \
P3S_WAKE_LOG_BOOT_ID_PATH="${MOCK}/boot_id" \
P3S_WAKE_LOG_MMIO_FILE="${MOCK}/mmio.json" \
P3S_WAKE_LOG_TE_WAIT_S="0" \
P3S_WAKE_LOG_DMESG_CMD="true" \
P3S_WAKE_LOG_EVENT_CMD="${MOCK}/events.sh" \
P3S_WAKE_LOG_EXIT_ON_EOF="1" \
	"${WAKE_LOG}"

if [ "$(wc -l < "${LOG_FILE}")" -eq 2 ] \
   && grep -q '^ts=.*Z event=wake boot_id=11111111-2222-3333-4444-555555555555 bl_power=0 dbv=2027 decon_trig=0x00003061 te_delta_200ms=12 fdone_0x29=before:12ms dcs_0x0a=9f dcs_0x0e=80 dcs_0x0f=c0 dcs_0x05=00 dcs_0xba=00 dsim_isrc=0x33140000 dsim_err=0x00100000 bta_err=0x0000$' "${LOG_FILE}" \
   && grep -q '^ts=.*Z event=blank boot_id=11111111-2222-3333-4444-555555555555 bl_power=0 dbv=2027 decon_trig=0x00003061 te_delta_200ms=12 fdone_0x29=na dcs_0x0a=9f ' "${LOG_FILE}"; then
	ok "p3s-wake-log emitted valid wake and blank lines with wrap-around TE delta (12)"
else
	bad "p3s-wake-log output mismatch: $(cat "${LOG_FILE}")"
fi

# Verify rotation at threshold
ROT_LOG="${TMP}/rot-wake.log"
P3S_WAKE_LOG_FILE="${ROT_LOG}" \
P3S_WAKE_LOG_MAX_BYTES="200" \
P3S_WAKE_LOG_DEBUG_DIR="${MOCK}/dbg" \
P3S_WAKE_LOG_BL_DIR="${MOCK}/bl" \
P3S_WAKE_LOG_BOOT_ID_PATH="${MOCK}/boot_id" \
P3S_WAKE_LOG_MMIO_FILE="${MOCK}/mmio.json" \
P3S_WAKE_LOG_TE_WAIT_S="0" \
P3S_WAKE_LOG_DMESG_CMD="true" \
P3S_WAKE_LOG_EVENT_CMD="${MOCK}/events.sh" \
P3S_WAKE_LOG_EXIT_ON_EOF="1" \
	"${WAKE_LOG}"
if [ -f "${ROT_LOG}.1" ] && [ -f "${ROT_LOG}" ]; then
	ok "p3s-wake-log rotates log to .1 when threshold reached"
else
	bad "p3s-wake-log failed to rotate log"
fi

# Positive & negative control for p3s-wake-last (55 healthy wakes, then 1 anomalous wake)
LAST_LOG="${TMP}/last-wake.log"
python3 - "${LAST_LOG}" <<'PYEOF'
import sys
p = sys.argv[1]
with open(p + ".1", "w", encoding="utf-8") as fh:
    for i in range(40):
        fd = 12 if i % 2 == 0 else 16
        te = 12 if i % 5 != 0 else 13
        fh.write(
            f"ts=2026-12-16T20:00:{i:02d}.000Z event=wake boot_id=1111 bl_power=0 dbv=2027 "
            f"decon_trig=0x00003061 te_delta_200ms={te} fdone_0x29=before:{fd}ms "
            f"dcs_0x0a=9f dcs_0x0e=80 dcs_0x0f=c0 dcs_0x05=00 dcs_0xba=00 "
            f"dsim_isrc=0x33140000 dsim_err=0x00100000 bta_err=0x0000\n"
        )
with open(p, "w", encoding="utf-8") as fh:
    for i in range(15):
        fh.write(
            f"ts=2026-12-16T20:01:{i:02d}.000Z event=wake boot_id=1111 bl_power=0 dbv=1450 "
            f"decon_trig=0x00003061 te_delta_200ms=12 fdone_0x29=before:12ms "
            f"dcs_0x0a=9f dcs_0x0e=80 dcs_0x0f=c0 dcs_0x05=00 dcs_0xba=00 "
            f"dsim_isrc=0x33140000 dsim_err=0x00100000 bta_err=0x0000\n"
        )
        fh.write(
            f"ts=2026-12-16T20:01:{i:02d}.500Z event=blank boot_id=1111 bl_power=4 dbv=0 "
            f"decon_trig=0x00003061 te_delta_200ms=12 fdone_0x29=na "
            f"dcs_0x0a=08 dcs_0x0e=80 dcs_0x0f=c0 dcs_0x05=00 dcs_0xba=00 "
            f"dsim_isrc=0x33140000 dsim_err=0x00100000 bta_err=0x0000\n"
        )
PYEOF

pos_out=$("${WAKE_LAST}" --log "${LAST_LOG}" --fail-on-diff)
if printf '%s\n' "${pos_out}" | grep -q 'SUMMARY: shown=20 ref=50 diff=0'; then
	ok "p3s-wake-last prints last 20 wakes across rotated logs and finds diff=0 on healthy wakes"
else
	bad "p3s-wake-last positive check failed: ${pos_out}"
fi

# Negative control: inject static-like / anomalous wake
printf 'ts=2026-12-16T20:02:00.000Z event=wake boot_id=1111 bl_power=0 dbv=2027 decon_trig=0x00003060 te_delta_200ms=0 fdone_0x29=missing:52ms dcs_0x0a=99 dcs_0x0e=80 dcs_0x0f=80 dcs_0x05=00 dcs_0xba=00 dsim_isrc=0x33940000 dsim_err=0x00900000 bta_err=0x0000\n' >> "${LAST_LOG}"

set +e
neg_out=$("${WAKE_LAST}" --log "${LAST_LOG}" --fail-on-diff 2>&1)
neg_rc=$?
set -e
if [ "${neg_rc}" -ne 0 ] \
   && printf '%s\n' "${neg_out}" | grep -q 'SUMMARY: shown=20 ref=50 diff=1' \
   && printf '%s\n' "${neg_out}" | grep -q '^\* DIFF .*decon_trig=0x00003060!=0x00003061' \
   && printf '%s\n' "${neg_out}" | grep -q 'dcs_0x0a=99!=9f' \
   && printf '%s\n' "${neg_out}" | grep -q 'dcs_0x0f=80!=c0' \
   && printf '%s\n' "${neg_out}" | grep -q 'dsim_err=0x00900000!=0x00100000' \
   && printf '%s\n' "${neg_out}" | grep -q 'te_delta_200ms=0!=12'; then
	ok "negative control: p3s-wake-last marked anomalous wake (* DIFF) and failed closed"
else
	bad "negative control failed (rc=${neg_rc}): ${neg_out}"
fi

echo "Summary: ${PASS} passed, ${FAIL} failed"
[ "${FAIL}" -eq 0 ]
