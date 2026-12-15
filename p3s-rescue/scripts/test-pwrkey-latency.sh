#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-only
#
# test-pwrkey-latency.sh — Host-only tests for p3s-pwrkey-latency.sh (#129).
# Covers CLI validation, --dry-run, pure classifier truth table, fake-SSH
# exit codes (0/1/3/4/5/6/7) + SSH drop log durability, and end-to-end sandbox
# tests (verified mapping, poll bracket uncertainty, EVIOCSCLOCKID fail-safe to
# UNTESTED, NO_PRESS=UNTESTED even on wake without IRQ/input, IRQ_MISSING only
# with verified input+mapping without IRQ, unverified mapping -> UNTESTED,
# unidentified journal never fabricated, INPUT_LATE, and WAKE_LATE).

set -euo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "$0")" && pwd)
SCRIPT="${SCRIPT_DIR}/p3s-pwrkey-latency.sh"

if [ ! -x "${SCRIPT}" ]; then
	echo "FAIL: ${SCRIPT} missing or not executable" >&2
	exit 1
fi
chmod +x "${SCRIPT}"
bash -n "${SCRIPT}"
if command -v shellcheck >/dev/null 2>&1; then
	shellcheck -x -P "${SCRIPT_DIR}" "${SCRIPT}"
fi

TMPDIR_HOST=$(mktemp -d /tmp/p3s-pwrkey-latency-test.XXXXXX)
trap 'rm -rf "${TMPDIR_HOST}"' EXIT
LOG_DIR="${TMPDIR_HOST}/logs"
mkdir -p "${LOG_DIR}"

PASS_COUNT=0
ok() {
	PASS_COUNT=$((PASS_COUNT + 1))
	echo "PASS: $1"
}
fail() {
	echo "FAIL: $1" >&2
	exit 1
}

# 1. CLI validation (exit 2), including verifying removed --expect-press is rejected
for bad_args in \
	"--unknown" "--expect-press" \
	"--blank-secs 0" "--blank-secs 3601" "--blank-secs abc" \
	"--press-timeout-secs 4" "--press-timeout-secs 1801" "--press-timeout-secs abc" \
	"--threshold-ms 49" "--threshold-ms 60001" \
	"--irq-input-threshold-ms 49" "--input-dpms-threshold-ms 49" "--dpms-br-threshold-ms 49" \
	"--port abc" "--host"; do
	set +e
	# shellcheck disable=SC2086
	"${SCRIPT}" ${bad_args} >/dev/null 2>&1
	rc=$?
	set -e
	[ "${rc}" -eq 2 ] || fail "expected exit 2 for '${bad_args}', got ${rc}"
done
ok "CLI argument validation fails closed with exit 2"

# 2. Default --dry-run requires no SSH
FAKE_SSH_NOOP="${TMPDIR_HOST}/fake-ssh-noop"
cat > "${FAKE_SSH_NOOP}" <<'EOF'
#!/bin/bash
echo "ERROR: ssh must not run in --dry-run" >&2
exit 99
EOF
chmod +x "${FAKE_SSH_NOOP}"

DRY_OUT=$(P3S_SSH_CMD="${FAKE_SSH_NOOP}" P3S_PWRKEY_LOG_DIR="${LOG_DIR}" "${SCRIPT}")
grep -q '^DRY_RUN_OK target=rescue@192\.168\.178\.155 blank_secs=660 press_timeout_secs=120 irq_input_ms=1500 input_dpms_ms=1500 dpms_br_ms=1500$' <<< "${DRY_OUT}" || fail "unexpected dry-run default: ${DRY_OUT}"
ok "default --dry-run succeeds without SSH and prints 660s/120s/1500ms defaults"

# 3. Pure classifier truth table
# Args: boot_match pstore_delta coredump_delta session_ok awake_restored evdev_verified irq_map_verified clock_mono_ok irq_seen input_seen dpms_on_seen br_gt0_seen irq_to_input_min_ms input_to_dpms_ms dpms_to_br_ms irq_in_t in_dpms_t dpms_br_t
# shellcheck disable=SC1090
P3S_PWRKEY_SOURCE_ONLY=1 source "${SCRIPT}"

c_out=$(p3s_pwrkey_classify_facts 1 0 0 1 1 1 1 1 1 1 1 1 15 180 160 1500 1500 1500)
grep -q '^PWRKEY_LATENCY_RESULT=PASS reason=physical_pwrkey_wake_within_thresholds irq_to_input_min_ms=15 input_to_dpms_ms=180 dpms_to_br_ms=160$' <<< "${c_out}" || fail "PASS failed: ${c_out}"

c_out=$(p3s_pwrkey_classify_facts 1 0 0 1 1 1 1 1 0 0 1 1 -1 -1 -1 1500 1500 1500)
grep -q '^PWRKEY_LATENCY_RESULT=NO_PRESS status=UNTESTED reason=no_physical_press_observed$' <<< "${c_out}" || fail "NO_PRESS failed: ${c_out}"

c_out=$(p3s_pwrkey_classify_facts 1 0 0 1 1 1 1 1 0 1 1 1 -1 50 50 1500 1500 1500)
grep -q '^PWRKEY_LATENCY_RESULT=IRQ_MISSING reason=input_seen_without_pwrkey_irq$' <<< "${c_out}" || fail "IRQ_MISSING failed: ${c_out}"

c_out=$(p3s_pwrkey_classify_facts 1 0 0 1 1 0 1 1 0 1 1 1 -1 50 50 1500 1500 1500)
grep -q '^PWRKEY_LATENCY_RESULT=UNTESTED reason=unverified_evdev_or_irq_mapping ' <<< "${c_out}" || fail "UNTESTED unverified evdev failed: ${c_out}"

c_out=$(p3s_pwrkey_classify_facts 1 0 0 1 1 1 0 1 0 1 1 1 -1 50 50 1500 1500 1500)
grep -q '^PWRKEY_LATENCY_RESULT=UNTESTED reason=unverified_evdev_or_irq_mapping ' <<< "${c_out}" || fail "UNTESTED unverified irq_map failed: ${c_out}"

c_out=$(p3s_pwrkey_classify_facts 1 0 0 1 1 1 1 0 1 1 1 1 -1 -1 -1 1500 1500 1500)
grep -q '^PWRKEY_LATENCY_RESULT=UNTESTED reason=eviocsclockid_monotonic_unavailable$' <<< "${c_out}" || fail "UNTESTED clock_mono failed: ${c_out}"

c_out=$(p3s_pwrkey_classify_facts 1 0 0 1 1 1 1 1 1 1 1 1 -1 50 50 1500 1500 1500)
grep -q '^PWRKEY_LATENCY_RESULT=UNTESTED reason=irq_input_timing_unavailable$' <<< "${c_out}" || fail "UNTESTED timing_unavailable failed: ${c_out}"

c_out=$(p3s_pwrkey_classify_facts 1 0 0 1 1 1 1 1 1 0 0 0 -1 -1 -1 1500 1500 1500)
grep -q '^PWRKEY_LATENCY_RESULT=INPUT_LATE reason=irq_seen_no_input_event ' <<< "${c_out}" || fail "INPUT_LATE missing input failed: ${c_out}"

c_out=$(p3s_pwrkey_classify_facts 1 0 0 1 1 1 1 1 1 1 1 1 1650 100 100 1500 1500 1500)
grep -q '^PWRKEY_LATENCY_RESULT=INPUT_LATE reason=irq_to_input_exceeded_threshold irq_to_input_min_ms=1650 threshold_ms=1500$' <<< "${c_out}" || fail "INPUT_LATE threshold failed: ${c_out}"

c_out=$(p3s_pwrkey_classify_facts 1 0 0 1 1 1 1 1 1 1 0 0 10 -1 -1 1500 1500 1500)
grep -q '^PWRKEY_LATENCY_RESULT=WAKE_LATE reason=wake_incomplete_after_input ' <<< "${c_out}" || fail "WAKE_LATE incomplete failed: ${c_out}"

c_out=$(p3s_pwrkey_classify_facts 1 0 0 1 1 1 1 1 1 1 1 1 10 2100 150 1500 1500 1500)
grep -q '^PWRKEY_LATENCY_RESULT=WAKE_LATE reason=wake_exceeded_threshold ' <<< "${c_out}" || fail "WAKE_LATE dpms threshold failed: ${c_out}"

c_out=$(p3s_pwrkey_classify_facts 0 0 0 1 1 1 1 1 1 1 1 1 10 100 100 1500 1500 1500)
grep -q '^PWRKEY_LATENCY_RESULT=FAIL stage=boot_id reason=boot_id_changed$' <<< "${c_out}" || fail "boot_id failed: ${c_out}"

c_out=$(p3s_pwrkey_classify_facts 1 2 0 1 1 1 1 1 1 1 1 1 10 100 100 1500 1500 1500)
grep -q '^PWRKEY_LATENCY_RESULT=FAIL stage=pstore reason=new_pstore_files pstore_delta=2$' <<< "${c_out}" || fail "pstore failed: ${c_out}"

c_out=$(p3s_pwrkey_classify_facts 1 0 1 1 1 1 1 1 1 1 1 1 10 100 100 1500 1500 1500)
grep -q '^PWRKEY_LATENCY_RESULT=FAIL stage=coredump reason=new_keel_or_deck_coredump coredump_delta=1$' <<< "${c_out}" || fail "coredump failed: ${c_out}"

ok "shared classifier enforces PASS, NO_PRESS(UNTESTED), IRQ_MISSING (only verified evdev+mapping), UNTESTED (unverified/clock/timing), INPUT_LATE, WAKE_LATE, and FAIL"

# 4. Fake-SSH harness tests for all markers, exit codes, and SSH drop partial log durability
FAKE_SSH="${TMPDIR_HOST}/fake-ssh"
cat > "${FAKE_SSH}" <<'EOF'
#!/bin/bash
cat >/dev/null
mode="${FAKE_SSH_MODE:-pass}"
case "${mode}" in
pass)
	echo "PWRKEY_LATENCY_RESULT=PASS reason=physical_pwrkey_wake_within_thresholds irq_to_input_min_ms=12 input_to_dpms_ms=140 dpms_to_br_ms=160"
	;;
no_press)
	echo "PWRKEY_LATENCY_RESULT=NO_PRESS status=UNTESTED reason=no_physical_press_observed"
	;;
irq_missing)
	echo "PWRKEY_LATENCY_RESULT=IRQ_MISSING reason=input_seen_without_pwrkey_irq"
	;;
input_late)
	echo "PWRKEY_LATENCY_RESULT=INPUT_LATE reason=irq_to_input_exceeded_threshold irq_to_input_min_ms=1800 threshold_ms=1500"
	;;
wake_late)
	echo "PWRKEY_LATENCY_RESULT=WAKE_LATE reason=wake_exceeded_threshold irq_to_input_min_ms=10 input_to_dpms_ms=2200 dpms_to_br_ms=150 input_dpms_thresh_ms=1500 dpms_br_thresh_ms=1500"
	;;
untested)
	echo "PWRKEY_LATENCY_RESULT=UNTESTED reason=eviocsclockid_monotonic_unavailable"
	;;
boot_drift)
	echo "PWRKEY_LATENCY_RESULT=FAIL stage=boot_id reason=boot_id_changed"
	;;
pstore_growth)
	echo "PWRKEY_LATENCY_RESULT=FAIL stage=pstore reason=new_pstore_files pstore_delta=1"
	;;
missing_marker)
	echo "BLANK_STATE: blank_secs=660 dpms=Off"
	;;
dup_marker)
	echo "PWRKEY_LATENCY_RESULT=NO_PRESS status=UNTESTED reason=no_physical_press_observed"
	echo "PWRKEY_LATENCY_RESULT=PASS reason=physical_pwrkey_wake_within_thresholds irq_to_input_min_ms=10 input_to_dpms_ms=10 dpms_to_br_ms=10"
	;;
bad_marker)
	echo "PWRKEY_LATENCY_RESULT=WEIRD reason=nope"
	;;
ssh_drop)
	echo "META_BEFORE: kernel=7.3.0-p3s-rescue"
	echo "# BLANK_HOLD remaining_s=30"
	echo "BLANK_STATE: blank_secs=60 dpms=Off"
	echo "packet_write_wait: Connection closed by remote host" >&2
	exit 255
	;;
esac
EOF
chmod +x "${FAKE_SSH}"

run_fake() {
	local mode="$1" expected_rc="$2" log_name="$3"
	local out_file="${TMPDIR_HOST}/${log_name}.out"
	set +e
	FAKE_SSH_MODE="${mode}" P3S_SSH_CMD="${FAKE_SSH}" P3S_PWRKEY_LOG_DIR="${LOG_DIR}" \
		"${SCRIPT}" --run --blank-secs 1 --press-timeout-secs 5 --log "${LOG_DIR}/${log_name}.log" 192.0.2.1 >"${out_file}" 2>&1
	local rc=$?
	set -e
	[ "${rc}" -eq "${expected_rc}" ] || fail "mode=${mode}: expected rc=${expected_rc}, got ${rc}; out=$(cat "${out_file}")"
	echo "${out_file}"
}

out=$(run_fake pass 0 fk_pass)
grep -q '^PWRKEY_LATENCY_OK reason=physical_pwrkey_wake_within_thresholds ' "${out}" || fail "fk_pass missing OK"
out=$(run_fake no_press 3 fk_nopress)
grep -q '^PWRKEY_LATENCY_NO_PRESS status=UNTESTED ' "${out}" || fail "fk_nopress missing NO_PRESS"
out=$(run_fake irq_missing 4 fk_irqm)
grep -q '^PWRKEY_LATENCY_IRQ_MISSING ' "${out}" || fail "fk_irqm missing IRQ_MISSING"
out=$(run_fake input_late 5 fk_inlate)
grep -q '^PWRKEY_LATENCY_INPUT_LATE ' "${out}" || fail "fk_inlate missing INPUT_LATE"
out=$(run_fake wake_late 6 fk_wklate)
grep -q '^PWRKEY_LATENCY_WAKE_LATE ' "${out}" || fail "fk_wklate missing WAKE_LATE"
out=$(run_fake untested 7 fk_unt)
grep -q '^PWRKEY_LATENCY_UNTESTED ' "${out}" || fail "fk_unt missing UNTESTED"

for bad_mode in boot_drift pstore_growth missing_marker dup_marker bad_marker ssh_drop; do
	out=$(run_fake "${bad_mode}" 1 "fk_${bad_mode}")
	grep -q '^PWRKEY_LATENCY_FAIL ' "${out}" || fail "fk_${bad_mode} missing FAIL"
done
grep -q '^# BLANK_HOLD remaining_s=30$' "${LOG_DIR}/fk_ssh_drop.log" || fail "partial streamed hold log lost on SSH disconnect"
ok "fake-SSH enforces distinct exit codes (0/1/3/4/5/6/7), rejects missing/dup/bad markers, and preserves partial log on SSH drop"

# 5. Real remote payload end-to-end sandbox tests
SYS_SANDBOX="${TMPDIR_HOST}/sandbox"
FAKE_BIN="${TMPDIR_HOST}/sandbox-bin"
SANDBOX_UID=$(id -u rescue 2>/dev/null || id -u)
REMOTE_BAK_DIR="${TMPDIR_HOST}/remote-bak"

setup_sandbox() {
	rm -rf "${SYS_SANDBOX}" "${FAKE_BIN}" "${REMOTE_BAK_DIR}"
	mkdir -p \
		"${SYS_SANDBOX}/sys/class/drm/card0-Unknown-1" \
		"${SYS_SANDBOX}/sys/class/backlight/s6e3had-backlight" \
		"${SYS_SANDBOX}/sys/class/input/event0/device/id" \
		"${SYS_SANDBOX}/sys/bus/platform/drivers/s2mps23-acpm-keys/s2mps23-keys/input/input0/event0" \
		"${SYS_SANDBOX}/dev/input" \
		"${SYS_SANDBOX}/sys/fs/pstore" \
		"${SYS_SANDBOX}/var/lib/systemd/coredump" \
		"${SYS_SANDBOX}/proc/sys/kernel/random" \
		"${SYS_SANDBOX}/run/user/${SANDBOX_UID}" \
		"${FAKE_BIN}" "${REMOTE_BAK_DIR}"

	echo "connected" > "${SYS_SANDBOX}/sys/class/drm/card0-Unknown-1/status"
	echo "On" > "${SYS_SANDBOX}/sys/class/drm/card0-Unknown-1/dpms"
	echo "0" > "${SYS_SANDBOX}/sys/class/backlight/s6e3had-backlight/bl_power"
	echo "466" > "${SYS_SANDBOX}/sys/class/backlight/s6e3had-backlight/brightness"
	echo "466" > "${SYS_SANDBOX}/sys/class/backlight/s6e3had-backlight/actual_brightness"
	echo "yes" > "${SYS_SANDBOX}/wlr_enabled"
	echo "pmic-keys: KEY_POWER" > "${SYS_SANDBOX}/sys/class/input/event0/device/name"
	echo "s2mps23-keys/input0" > "${SYS_SANDBOX}/sys/class/input/event0/device/phys"
	echo "0019" > "${SYS_SANDBOX}/sys/class/input/event0/device/id/bustype"
	: > "${SYS_SANDBOX}/dev/input/event0"
	echo "1001 1002" > "${SYS_SANDBOX}/session_pids"
	echo "11111111-2222-3333-4444-555555555555" > "${SYS_SANDBOX}/proc/sys/kernel/random/boot_id"
	echo "2222.00 100.00" > "${SYS_SANDBOX}/proc/uptime"
	printf " 34:         42   GICv3  34 Level     s2mps23-pwrkey\n" > "${SYS_SANDBOX}/proc/interrupts"
	python3 -c 'import socket; s=socket.socket(socket.AF_UNIX); s.bind("'"${SYS_SANDBOX}/run/user/${SANDBOX_UID}/wayland-0"'"); s.close()'
	echo "none" > "${SYS_SANDBOX}/sim_mode"
	echo "specific" > "${SYS_SANDBOX}/journal_mode"

	cat > "${FAKE_BIN}/wlr-randr" <<EOF
#!/bin/bash
sb="${SYS_SANDBOX}"
if [ "\$#" -eq 0 ]; then
	en=\$(cat "\${sb}/wlr_enabled")
	echo "Unknown-1 \"Samsung\""
	echo "  Enabled: \${en}"
	exit 0
fi
if [ "\$*" = "--output Unknown-1 --off" ]; then
	echo "no" > "\${sb}/wlr_enabled"
	echo "Off" > "\${sb}/sys/class/drm/card0-Unknown-1/dpms"
	echo "4" > "\${sb}/sys/class/backlight/s6e3had-backlight/bl_power"
	echo "0" > "\${sb}/sys/class/backlight/s6e3had-backlight/actual_brightness"
	sim=\$(cat "\${sb}/sim_mode")
	if [ "\${sim}" != "none" ]; then
		(
			sleep 1.2
			case "\${sim}" in
			pass_fast)
				printf " 34:         43   GICv3  34 Level     s2mps23-pwrkey\n" > "\${sb}/proc/interrupts"
				python3 -c 'import struct, time; ns=time.monotonic_ns(); open("'"\${sb}/dev/input/event0"'","ab").write(struct.pack("<qqHHi", ns//10**9, (ns%10**9)//1000, 1, 116, 1))'
				sleep 0.08
				echo "yes" > "\${sb}/wlr_enabled"
				echo "On" > "\${sb}/sys/class/drm/card0-Unknown-1/dpms"
				sleep 0.08
				echo "0" > "\${sb}/sys/class/backlight/s6e3had-backlight/bl_power"
				echo "466" > "\${sb}/sys/class/backlight/s6e3had-backlight/actual_brightness"
				;;
			evdev_no_irq)
				python3 -c 'import struct, time; ns=time.monotonic_ns(); open("'"\${sb}/dev/input/event0"'","ab").write(struct.pack("<qqHHi", ns//10**9, (ns%10**9)//1000, 1, 116, 1))'
				sleep 0.05
				echo "yes" > "\${sb}/wlr_enabled"
				echo "On" > "\${sb}/sys/class/drm/card0-Unknown-1/dpms"
				echo "0" > "\${sb}/sys/class/backlight/s6e3had-backlight/bl_power"
				echo "466" > "\${sb}/sys/class/backlight/s6e3had-backlight/actual_brightness"
				;;
			input_late)
				printf " 34:         43   GICv3  34 Level     s2mps23-pwrkey\n" > "\${sb}/proc/interrupts"
				sleep 0.35
				python3 -c 'import struct, time; ns=time.monotonic_ns(); open("'"\${sb}/dev/input/event0"'","ab").write(struct.pack("<qqHHi", ns//10**9, (ns%10**9)//1000, 1, 116, 1))'
				echo "yes" > "\${sb}/wlr_enabled"
				echo "On" > "\${sb}/sys/class/drm/card0-Unknown-1/dpms"
				echo "0" > "\${sb}/sys/class/backlight/s6e3had-backlight/bl_power"
				echo "466" > "\${sb}/sys/class/backlight/s6e3had-backlight/actual_brightness"
				;;
			wake_late)
				printf " 34:         43   GICv3  34 Level     s2mps23-pwrkey\n" > "\${sb}/proc/interrupts"
				python3 -c 'import struct, time; ns=time.monotonic_ns(); open("'"\${sb}/dev/input/event0"'","ab").write(struct.pack("<qqHHi", ns//10**9, (ns%10**9)//1000, 1, 116, 1))'
				sleep 0.35
				echo "yes" > "\${sb}/wlr_enabled"
				echo "On" > "\${sb}/sys/class/drm/card0-Unknown-1/dpms"
				echo "0" > "\${sb}/sys/class/backlight/s6e3had-backlight/bl_power"
				echo "466" > "\${sb}/sys/class/backlight/s6e3had-backlight/actual_brightness"
				;;
			esac
		) >/dev/null 2>&1 &
	fi
elif [ "\$*" = "--output Unknown-1 --on" ]; then
	echo "yes" > "\${sb}/wlr_enabled"
	echo "On" > "\${sb}/sys/class/drm/card0-Unknown-1/dpms"
	echo "0" > "\${sb}/sys/class/backlight/s6e3had-backlight/bl_power"
	echo "466" > "\${sb}/sys/class/backlight/s6e3had-backlight/actual_brightness"
fi
EOF
	chmod +x "${FAKE_BIN}/wlr-randr"

	cat > "${FAKE_BIN}/journalctl" <<EOF
#!/bin/bash
jmode=\$(cat "${SYS_SANDBOX}/journal_mode")
case "\$*" in
*systemd-coredump*)
	exit 0
	;;
*systemd-logind*)
	if [ "\${jmode}" = "noise" ]; then
		echo "[ 2222.500000] mb011 systemd-logind[300]: Session 1 logged out."
	fi
	exit 0
	;;
*p3s-dpms-bl-sync*)
	if [ "\${jmode}" = "noise" ]; then
		echo "[ 2222.500000] mb011 p3s-dpms-bl-sync[400]: dpms=Off -> bl_power=4"
	else
		echo "[ 2222.660000] mb011 p3s-dpms-bl-sync[400]: dpms=On -> bl_power=0"
	fi
	exit 0
	;;
esac
if [ "\${jmode}" = "noise" ]; then
	echo "[ 2222.500000] mb011 deck[1002]: unrelated idle notice"
	echo "[ 2222.510000] mb011 keel[1001]: frame rendered"
else
	echo "[ 2222.520000] mb011 deck[1002]: Signaling WakeUpScreen"
	echo "[ 2222.580000] mb011 keel[1001]: Enabling output Unknown-1"
fi
EOF
	chmod +x "${FAKE_BIN}/journalctl"
}

SANDBOX_SSH="${TMPDIR_HOST}/sandbox-ssh"
cat > "${SANDBOX_SSH}" <<EOF
#!/bin/bash
export PATH="${FAKE_BIN}:\${PATH}"
export P3S_TEST_SYS_ROOT="${SYS_SANDBOX}"
export P3S_TEST_PROC_DIR="${SYS_SANDBOX}/proc"
export P3S_TEST_REMOTE_LOG_DIR="${REMOTE_BAK_DIR}"
export P3S_TEST_ASSUME_MONOTONIC_EVDEV=1
exec bash -s
EOF
chmod +x "${SANDBOX_SSH}"

SANDBOX_SSH_NOCLK="${TMPDIR_HOST}/sandbox-ssh-noclk"
cat > "${SANDBOX_SSH_NOCLK}" <<EOF
#!/bin/bash
export PATH="${FAKE_BIN}:\${PATH}"
export P3S_TEST_SYS_ROOT="${SYS_SANDBOX}"
export P3S_TEST_PROC_DIR="${SYS_SANDBOX}/proc"
export P3S_TEST_REMOTE_LOG_DIR="${REMOTE_BAK_DIR}"
export P3S_TEST_ASSUME_MONOTONIC_EVDEV=0
exec bash -s
EOF
chmod +x "${SANDBOX_SSH_NOCLK}"

# 5a. Physical press PASS within threshold in sandbox + bounded poll bracket check
setup_sandbox
echo "pass_fast" > "${SYS_SANDBOX}/sim_mode"
E2E_PASS_LOG="${LOG_DIR}/sb-pass.log"
set +e
P3S_SSH_CMD="${SANDBOX_SSH}" P3S_PWRKEY_LOG_DIR="${LOG_DIR}" \
	"${SCRIPT}" --run --blank-secs 1 --press-timeout-secs 5 --threshold-ms 1500 --log "${E2E_PASS_LOG}" 192.0.2.1 > "${TMPDIR_HOST}/sb_pass.out" 2>&1
rc=$?
set -e
[ "${rc}" -eq 0 ] || fail "sandbox pass_fast failed rc=${rc}: out=$(cat "${TMPDIR_HOST}/sb_pass.out") log=$(cat "${E2E_PASS_LOG}")"
grep -q '^PWRKEY_LATENCY_OK reason=physical_pwrkey_wake_within_thresholds ' "${TMPDIR_HOST}/sb_pass.out" || fail "missing PASS output"
grep -q 'IRQ_POLL_BRACKET: t_irq_lb_ns=[0-9].* t_irq_ub_ns=[0-9].* irq_poll_uncertainty_ms=[0-9]' "${E2E_PASS_LOG}" || fail "missing IRQ_POLL_BRACKET"
grep -q 'JOURNAL_REACTION: logind_identified=0 logind=unidentified' "${E2E_PASS_LOG}" || fail "logind should be unidentified when no Power key pressed log exists"
grep -q 'JOURNAL_REACTION: phosh_deck_identified=1 ' "${E2E_PASS_LOG}" || fail "phosh_deck specific reaction missing"
ok "sandbox physical press measures bounded IRQ poll bracket + EVIOCSCLOCKID + honest journal identification -> PASS"

# 5b. Unrelated journal noise is never fabricated as event evidence
setup_sandbox
echo "pass_fast" > "${SYS_SANDBOX}/sim_mode"
echo "noise" > "${SYS_SANDBOX}/journal_mode"
E2E_NOISE_LOG="${LOG_DIR}/sb-noise.log"
set +e
P3S_SSH_CMD="${SANDBOX_SSH}" P3S_PWRKEY_LOG_DIR="${LOG_DIR}" \
	"${SCRIPT}" --run --blank-secs 1 --press-timeout-secs 5 --log "${E2E_NOISE_LOG}" 192.0.2.1 > "${TMPDIR_HOST}/sb_noise.out" 2>&1
rc=$?
set -e
[ "${rc}" -eq 0 ] || fail "sandbox noise failed rc=${rc}"
grep -q 'JOURNAL_REACTION: phosh_deck_identified=0 phosh_deck=unidentified' "${E2E_NOISE_LOG}" || fail "unrelated deck log falsely identified"
grep -q 'JOURNAL_REACTION: keel_identified=0 keel=unidentified' "${E2E_NOISE_LOG}" || fail "unrelated keel log falsely identified"
grep -q 'JOURNAL_REACTION: dpms_sync_identified=0 dpms_sync=unidentified' "${E2E_NOISE_LOG}" || fail "unrelated dpms=Off falsely identified as wake"
ok "unrelated journal lines are reported unidentified and never fabricated as event timing"

# 5c. No press -> strictly NO_PRESS/UNTESTED (exit 3)
setup_sandbox
set +e
P3S_SSH_CMD="${SANDBOX_SSH}" P3S_PWRKEY_LOG_DIR="${LOG_DIR}" \
	"${SCRIPT}" --run --blank-secs 1 --press-timeout-secs 5 --log "${LOG_DIR}/sb-nopress.log" 192.0.2.1 > "${TMPDIR_HOST}/sb_np.out" 2>&1
rc=$?
set -e
[ "${rc}" -eq 3 ] || fail "sandbox no_press expected rc=3, got ${rc}"
grep -q '^PWRKEY_LATENCY_NO_PRESS status=UNTESTED ' "${TMPDIR_HOST}/sb_np.out" || fail "missing NO_PRESS output"
[ "$(cat "${SYS_SANDBOX}/wlr_enabled")" = "yes" ] || fail "display not restored on NO_PRESS"
ok "no-press window exits 3 (NO_PRESS/UNTESTED) without blaming IRQ hardware"

# 5d. Physical evdev KEY_POWER observed without IRQ on verified device+mapping -> IRQ_MISSING (exit 4)
setup_sandbox
echo "evdev_no_irq" > "${SYS_SANDBOX}/sim_mode"
set +e
P3S_SSH_CMD="${SANDBOX_SSH}" P3S_PWRKEY_LOG_DIR="${LOG_DIR}" \
	"${SCRIPT}" --run --blank-secs 1 --press-timeout-secs 5 --log "${LOG_DIR}/sb-irqm.log" 192.0.2.1 > "${TMPDIR_HOST}/sb_irqm.out" 2>&1
rc=$?
set -e
[ "${rc}" -eq 4 ] || fail "sandbox evdev_no_irq expected rc=4, got ${rc}: $(cat "${TMPDIR_HOST}/sb_irqm.out")"
grep -q '^PWRKEY_LATENCY_IRQ_MISSING reason=input_seen_without_pwrkey_irq ' "${TMPDIR_HOST}/sb_irqm.out" || fail "missing IRQ_MISSING output"
ok "evdev KEY_POWER without IRQ on verified s2mps23 mapping exits 4 (IRQ_MISSING)"

# 5e. Evdev without IRQ when driver/IRQ mapping is unverified -> UNTESTED (exit 7)
setup_sandbox
echo "evdev_no_irq" > "${SYS_SANDBOX}/sim_mode"
rm -rf "${SYS_SANDBOX}/sys/bus/platform/drivers/s2mps23-acpm-keys"
set +e
P3S_SSH_CMD="${SANDBOX_SSH}" P3S_PWRKEY_LOG_DIR="${LOG_DIR}" \
	"${SCRIPT}" --run --blank-secs 1 --press-timeout-secs 5 --log "${LOG_DIR}/sb-unver.log" 192.0.2.1 > "${TMPDIR_HOST}/sb_unver.out" 2>&1
rc=$?
set -e
[ "${rc}" -eq 7 ] || fail "sandbox unverified mapping expected rc=7, got ${rc}: $(cat "${TMPDIR_HOST}/sb_unver.out")"
grep -q '^PWRKEY_LATENCY_UNTESTED reason=unverified_evdev_or_irq_mapping ' "${TMPDIR_HOST}/sb_unver.out" || fail "missing UNTESTED unverified mapping"
ok "unverified evdev/IRQ mapping degrades safely to exit 7 (UNTESTED) instead of false IRQ_MISSING"

# 5f. Unavailable EVIOCSCLOCKID(CLOCK_MONOTONIC) degrades safely to UNTESTED (exit 7)
setup_sandbox
echo "pass_fast" > "${SYS_SANDBOX}/sim_mode"
set +e
P3S_SSH_CMD="${SANDBOX_SSH_NOCLK}" P3S_PWRKEY_LOG_DIR="${LOG_DIR}" \
	"${SCRIPT}" --run --blank-secs 1 --press-timeout-secs 5 --log "${LOG_DIR}/sb-noclk.log" 192.0.2.1 > "${TMPDIR_HOST}/sb_noclk.out" 2>&1
rc=$?
set -e
[ "${rc}" -eq 7 ] || fail "sandbox noclk expected rc=7, got ${rc}: $(cat "${TMPDIR_HOST}/sb_noclk.out")"
grep -q '^PWRKEY_LATENCY_UNTESTED ' "${TMPDIR_HOST}/sb_noclk.out" || fail "missing UNTESTED on unavailable EVIOCSCLOCKID"
ok "unavailable EVIOCSCLOCKID(CLOCK_MONOTONIC) marks timing UNTESTED (exit 7) and never compares mixed clocks"

# 5g. IRQ->input exceeding threshold -> INPUT_LATE (exit 5)
setup_sandbox
echo "input_late" > "${SYS_SANDBOX}/sim_mode"
set +e
P3S_SSH_CMD="${SANDBOX_SSH}" P3S_PWRKEY_LOG_DIR="${LOG_DIR}" \
	"${SCRIPT}" --run --blank-secs 1 --press-timeout-secs 5 --irq-input-threshold-ms 150 --input-dpms-threshold-ms 1500 --dpms-br-threshold-ms 1500 --log "${LOG_DIR}/sb-inlate.log" 192.0.2.1 > "${TMPDIR_HOST}/sb_inlate.out" 2>&1
rc=$?
set -e
[ "${rc}" -eq 5 ] || fail "sandbox input_late expected rc=5, got ${rc}: $(cat "${TMPDIR_HOST}/sb_inlate.out")"
grep -q '^PWRKEY_LATENCY_INPUT_LATE ' "${TMPDIR_HOST}/sb_inlate.out" || fail "missing INPUT_LATE output"
ok "sandbox slow IRQ->input exceeding threshold exits 5 (INPUT_LATE)"

# 5h. input->dpms exceeding threshold -> WAKE_LATE (exit 6)
setup_sandbox
echo "wake_late" > "${SYS_SANDBOX}/sim_mode"
set +e
P3S_SSH_CMD="${SANDBOX_SSH}" P3S_PWRKEY_LOG_DIR="${LOG_DIR}" \
	"${SCRIPT}" --run --blank-secs 1 --press-timeout-secs 5 --irq-input-threshold-ms 1500 --input-dpms-threshold-ms 150 --dpms-br-threshold-ms 1500 --log "${LOG_DIR}/sb-wklate.log" 192.0.2.1 > "${TMPDIR_HOST}/sb_wklate.out" 2>&1
rc=$?
set -e
[ "${rc}" -eq 6 ] || fail "sandbox wake_late expected rc=6, got ${rc}: $(cat "${TMPDIR_HOST}/sb_wklate.out")"
grep -q '^PWRKEY_LATENCY_WAKE_LATE ' "${TMPDIR_HOST}/sb_wklate.out" || fail "missing WAKE_LATE output"
ok "sandbox slow input->dpms exceeding threshold exits 6 (WAKE_LATE)"

echo "ALL_TESTS_PASSED (${PASS_COUNT})"
