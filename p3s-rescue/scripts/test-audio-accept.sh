#!/bin/bash
# SPDX-License-Identifier: GPL-2.0
#
# Host-only regression tests for p3s-rescue/scripts/p3s-audio-accept.sh (#60).
# Exercises the real remote script body against fake-SSH and userspace stubs
# without network access, real bluetoothctl/pw-*, or root.

set -euo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "$0")" && pwd)
TARGET="${SCRIPT_DIR}/p3s-audio-accept.sh"

TMPDIR_ROOT=$(mktemp -d /tmp/p3s-test-audio-accept.XXXXXX)
trap 'rm -rf "${TMPDIR_ROOT}"' EXIT

PASS=0
ok() { PASS=$((PASS + 1)); echo "PASS: $*"; }
fail() { echo "FAIL: $*" >&2; exit 1; }

# 1. Static checks & invalid CLI usage guards
[ -x "${TARGET}" ] || fail "p3s-audio-accept.sh is not executable"
bash -n "${TARGET}"
for bad in "--unknown-flag" "--port abc" "--bt-pair invalid-mac" "--host"; do
	set +e
	${TARGET} ${bad} >/dev/null 2>&1
	rc=$?
	set -e
	[ "${rc}" -eq 2 ] || fail "expected exit 2 for '${bad}', got ${rc}"
done
ok "executable, bash -n, and CLI guards (exit 2) pass"

# 2. Direct unit tests on p3s_audio_accept_eval_markers exit-code contract
P3S_AUDIO_ACCEPT_SOURCE_ONLY=1 source "${TARGET}"

run_eval() {
	set +e
	p3s_audio_accept_eval_markers "$@" >/dev/null 2>&1
	local rc=$?
	set -e
	echo "${rc}"
}

[ "$(run_eval 1 0 $'BT_A2DP_STATUS=PASS mac=AA:BB:CC:DD:EE:FF\n' 0)" -eq 0 ] || fail "unit BT PASS != 0"
[ "$(run_eval 1 0 $'BT_A2DP_STATUS=PENDING_HARDWARE reason=no_connected_a2dp_sink\n' 0)" -eq 10 ] || fail "unit BT PENDING_HARDWARE != 10"
[ "$(run_eval 1 0 $'BT_A2DP_STATUS=FAIL reason=x\n' 0)" -eq 1 ] || fail "unit BT FAIL != 1"
[ "$(run_eval 1 0 $'hello\n' 0)" -eq 3 ] || fail "unit BT missing marker != 3"
[ "$(run_eval 1 0 $'BT_A2DP_STATUS=PASS\nBT_A2DP_STATUS=PASS\n' 0)" -eq 3 ] || fail "unit BT duplicate marker != 3"
[ "$(run_eval 0 1 $'USB_AUDIO_STATUS=PASS card=0\n' 0)" -eq 0 ] || fail "unit USB PASS != 0"
[ "$(run_eval 0 1 $'USB_AUDIO_STATUS=PENDING_HARDWARE reason=no_usb\n' 0)" -eq 10 ] || fail "unit USB PENDING != 10"
[ "$(run_eval 0 1 $'USB_AUDIO_STATUS=FAIL reason=non_usb\n' 0)" -eq 1 ] || fail "unit USB FAIL != 1"
[ "$(run_eval 0 1 $'USB_AUDIO_STATUS=PASS\nUSB_AUDIO_STATUS=FAIL\n' 0)" -eq 3 ] || fail "unit USB duplicate marker != 3"
[ "$(run_eval 1 1 $'BT_A2DP_STATUS=PASS\nUSB_AUDIO_STATUS=PENDING_HARDWARE\n' 0)" -eq 10 ] || fail "unit mixed PASS+PENDING != 10"
[ "$(run_eval 1 0 $'ssh error\n' 255)" -eq 1 ] || fail "unit remote rc=255 != 1"
ok "marker evaluator distinguishes PASS(0), FAIL(1), CLI(2), MARKER_ERROR(3), PENDING_HARDWARE(10)"

setup_fake_remote() {
	local name="$1"
	local root="${TMPDIR_ROOT}/${name}"
	local bin="${root}/bin"
	mkdir -p "${bin}" "${root}/tmp" \
		"${root}/sys/class/sound/card0/device" \
		"${root}/sys/bus/usb/drivers/snd-usb-audio" \
		"${root}/sys/bus/usb/devices/1-1:1.0" \
		"${root}/sys/class/typec/port0" \
		"${root}/sys/class/usb_role/10e00000.usb-role-switch" \
		"${root}/proc/asound/card0/pcm0p/sub0" \
		"${root}/usr/lib/aarch64-linux-gnu/spa-0.2/alsa" \
		"${root}/run/user/1000"

	ln -sfn "${root}/sys/bus/usb/drivers/snd-usb-audio" "${root}/sys/class/sound/card0/device/driver"
	printf '01\n' > "${root}/sys/bus/usb/devices/1-1:1.0/bInterfaceClass"
	printf '[host]\n' > "${root}/sys/class/typec/port0/data_role"
	printf 'host\n' > "${root}/sys/class/usb_role/10e00000.usb-role-switch/role"
	printf 'CONFIG_SND_USB_AUDIO=y\n' | gzip -c > "${root}/proc/config.gz"
	printf ' 0 [DAC            ]: USB-Audio - Test USB DAC\n                      Test USB DAC\n' > "${root}/proc/asound/cards"
	printf '1234:5678\n' > "${root}/proc/asound/card0/usbid"
	: > "${root}/usr/lib/aarch64-linux-gnu/spa-0.2/alsa/libspa-alsa.so"
	: > "${root}/tmp/hci_tx_counter"
	printf '0\n' > "${root}/tmp/pcm_poll_count"
	printf 'closed\n' > "${root}/proc/asound/card0/pcm0p/sub0/hw_params"
	printf 'state: OPEN\n' > "${root}/proc/asound/card0/pcm0p/sub0/status"

	python3 -c "import socket, sys; s = socket.socket(socket.AF_UNIX); s.bind(sys.argv[1]); s.close()" \
		"${root}/run/user/1000/bus" 2>/dev/null || true

	cat > "${bin}/id" <<'EOF'
#!/bin/bash
if [ "${1:-}" = "-u" ]; then echo "1000"; else /usr/bin/id "$@"; fi
EOF
	cat > "${bin}/sleep" <<'EOF'
#!/bin/bash
exec /bin/sleep "$@"
EOF
	cat > "${bin}/systemctl" <<'EOF'
#!/bin/bash
echo "active"
exit 0
EOF
	cat > "${bin}/hciconfig" <<EOF
#!/bin/bash
if [ -s "${root}/tmp/hci_tx_counter" ]; then
	TX=8192
else
	TX=1000
fi
cat <<OUT
hci0:	Type: Primary  Bus: UART
	BD Address: 43:89:00:00:1F:AC  ACL MTU: 1021:8  SCO MTU: 64:1
	UP RUNNING PSCAN ISCAN
	HCI Version: 5.2 (0xb)
	TX bytes:\${TX} acl:20 sco:0 commands:10 errors:0
OUT
EOF
	cat > "${bin}/bluetoothctl" <<'EOF'
#!/bin/bash
case "${1:-} ${2:-}" in
"devices Connected"|"devices Paired")
	echo "Device AA:BB:CC:DD:EE:FF Test-A2DP-Speaker"
	;;
"info AA:BB:CC:DD:EE:FF")
	echo "Device AA:BB:CC:DD:EE:FF (public)"
	echo "	Name: Test-A2DP-Speaker"
	echo "	Paired: yes"
	echo "	Bonded: yes"
	echo "	Trusted: yes"
	echo "	Connected: yes"
	echo "	UUID: Audio Sink                (0000110b-0000-1000-8000-00805f9b34fb)"
	;;
esac
EOF
	cat > "${bin}/pw-dump" <<'EOF'
#!/bin/bash
cat <<'JSON'
[
  {
    "id": 41,
    "type": "PipeWire:Interface:Device",
    "info": {
      "props": {
        "device.name": "bluez_card.AA_BB_CC_DD_EE_FF",
        "bluez5.profile": "a2dp-sink"
      },
      "params": {
        "EnumProfile": [
          {"index": 1, "name": "a2dp-sink-sbc", "available": "yes"}
        ]
      }
    }
  },
  {
    "id": 51,
    "type": "PipeWire:Interface:Node",
    "info": {
      "props": {
        "media.class": "Audio/Sink",
        "node.name": "bluez_output.AA_BB_CC_DD_EE_FF.1",
        "api.bluez5.codec": "sbc"
      }
    }
  },
  {
    "id": 52,
    "type": "PipeWire:Interface:Node",
    "info": {
      "props": {
        "media.class": "Audio/Sink",
        "node.name": "alsa_output.usb-Test_DAC-00.analog-stereo",
        "alsa.card": 0
      }
    }
  }
]
JSON
EOF
	cat > "${bin}/wpctl" <<'EOF'
#!/bin/bash
case "${1:-}" in
set-profile|set-default) exit 0 ;;
status)
	echo "Audio"
	echo " ├─ Sinks:"
	echo " *   51. Audio Sink [vol: 0.80]"
	echo " ├─ Streams:"
	echo "Settings"
	echo " └─ Default Configured Devices:"
	;;
esac
EOF
	cat > "${bin}/pw-top" <<'EOF'
#!/bin/bash
echo "S  51  0.000  48000  bluez_output"
EOF
	cat > "${bin}/busctl" <<'EOF'
#!/bin/bash
case "${1:-} ${2:-}" in
"tree org.bluez")
	echo "  └─/org/bluez/hci0/dev_AA_BB_CC_DD_EE_FF/sep1/fd0"
	;;
"get-property org.bluez")
	if [[ "$*" == *"State"* ]]; then
		echo 's "active"'
	fi
	if [[ "$*" == *"Codec"* ]]; then
		echo 'y 0'
		echo 'q 1500'
		echo 'q 64'
	fi
	;;
esac
EOF
	cat > "${bin}/pw-play" <<EOF
#!/bin/bash
wav="\${1:-}"
[ -s "\${wav}" ] || exit 1
echo "played" > "${root}/tmp/hci_tx_counter"
if [ -d "${root}/proc/asound/card0/pcm0p/sub0" ]; then
	printf 'access: MMAP_INTERLEAVED\nformat: S16_LE\nrate: 48000\n' > "${root}/proc/asound/card0/pcm0p/sub0/hw_params"
	printf 'state: RUNNING\nhw_ptr      : 24000\nappl_ptr    : 48000\n' > "${root}/proc/asound/card0/pcm0p/sub0/status"
fi
EOF
	cat > "${bin}/cat" <<EOF
#!/bin/bash
p="\${1:-}"
if [ "\${p}" = "${root}/proc/asound/card0/pcm0p/sub0/status" ]; then
	n=\$(/bin/cat "${root}/tmp/pcm_poll_count")
	n=\$((n + 1))
	printf '%s\n' "\${n}" > "${root}/tmp/pcm_poll_count"
	if [ "\${n}" -ge 2 ] && grep -q 'RUNNING' "\${p}" 2>/dev/null; then
		printf 'state: RUNNING\nhw_ptr      : 48000\nappl_ptr    : 72000\n' > "\${p}"
	fi
fi
/bin/cat "\$@"
EOF
	cat > "${bin}/readlink" <<EOF
#!/bin/bash
arg="\${@: -1}"
if [[ "\${arg}" == /sys/* ]]; then
	/bin/readlink -f "${root}\${arg}"
else
	/bin/readlink "\$@"
fi
EOF
	cat > "${bin}/zcat" <<EOF
#!/bin/bash
if [ "\${1:-}" = "/proc/config.gz" ]; then
	/bin/zcat "${root}/proc/config.gz"
else
	/bin/zcat "\$@"
fi
EOF
	cat > "${bin}/dmesg" <<'EOF'
#!/bin/bash
echo "[ 0.28] usbcore: registered new interface driver snd-usb-audio"
EOF
	chmod +x "${bin}/id" "${bin}/sleep" "${bin}/systemctl" "${bin}/hciconfig" \
		"${bin}/bluetoothctl" "${bin}/pw-dump" "${bin}/wpctl" "${bin}/pw-top" \
		"${bin}/busctl" "${bin}/pw-play" "${bin}/cat" "${bin}/readlink" \
		"${bin}/zcat" "${bin}/dmesg"
	echo "${root}"
}

make_rewriting_ssh() {
	local root="$1"
	local ssh_log="$2"
	local minimal_path="${root}/bin:/bin:/usr/bin"
	cat > "${TMPDIR_ROOT}/fake-ssh" <<EOF
#!/bin/bash
set -euo pipefail
printf 'ARGS: %s\n' "\$*" >> "${ssh_log}"
while [ \$# -gt 0 ]; do
	case "\$1" in
	-p|-i|-o) shift 2 ;;
	*) shift ;;
	esac
done
SCRIPT=\$(cat)
SCRIPT=\${SCRIPT//\/tmp\/p3s-/${root}\/tmp\/p3s-}
SCRIPT=\${SCRIPT//\/sys\/class\/sound/${root}\/sys\/class\/sound}
SCRIPT=\${SCRIPT//\/sys\/class\/typec/${root}\/sys\/class\/typec}
SCRIPT=\${SCRIPT//\/sys\/class\/usb_role/${root}\/sys\/class\/usb_role}
SCRIPT=\${SCRIPT//\/sys\/bus\/usb/${root}\/sys\/bus\/usb}
SCRIPT=\${SCRIPT//\/proc\/asound/${root}\/proc\/asound}
SCRIPT=\${SCRIPT//\/proc\/config.gz/${root}\/proc\/config.gz}
SCRIPT=\${SCRIPT//\/usr\/lib\/aarch64-linux-gnu\/spa-0.2/${root}\/usr\/lib\/aarch64-linux-gnu\/spa-0.2}
SCRIPT=\${SCRIPT//\/run\/user\//${root}\/run\/user\/}
PATH="${minimal_path}" bash -s <<< "\${SCRIPT}"
EOF
	chmod +x "${TMPDIR_ROOT}/fake-ssh"
}

FAKE_SSH="${TMPDIR_ROOT}/fake-ssh"

# 3. BT PASS against real remote script + stubs -> exit 0, known_hosts preserved
R_BT_PASS=$(setup_fake_remote "bt-pass")
make_rewriting_ssh "${R_BT_PASS}" "${R_BT_PASS}/ssh.args"
KH_FILE="${TMPDIR_ROOT}/known_hosts"
printf '10.0.0.2 ssh-ed25519 AAAATESTKEY\n' > "${KH_FILE}"

set +e
OUT_BT=$(P3S_SSH_CMD="${FAKE_SSH}" "${TARGET}" --host 10.0.0.2 --known-hosts "${KH_FILE}" --log "${TMPDIR_ROOT}/bt-pass.log" --bt-test AA:BB:CC:DD:EE:FF)
RC_BT=$?
set -e
[ "${RC_BT}" -eq 0 ] || fail "expected BT PASS exit 0, got ${RC_BT}: ${OUT_BT}"
grep -q '^BT_A2DP_STATUS=PASS mac=AA:BB:CC:DD:EE:FF codec=sbc tp_active=1 tx_bytes_delta=7192$' <<< "${OUT_BT}" || fail "missing BT PASS marker: ${OUT_BT}"
grep -q 'MediaTransport1 (/org/bluez/hci0/dev_AA_BB_CC_DD_EE_FF/sep1/fd0):.*active' "${TMPDIR_ROOT}/bt-pass.log" || fail "missing active MediaTransport1 in log"
grep -q 'StrictHostKeyChecking=accept-new' "${R_BT_PASS}/ssh.args" || fail "missing StrictHostKeyChecking=accept-new"
grep -q 'AAAATESTKEY' "${KH_FILE}" || fail "known_hosts modified"
ok "BT PASS with MediaTransport1 active + tx_bytes growth returns exit 0"

# 4. BT negative control: pw-play rc=0 without active MediaTransport1 or tx growth -> exit 1 FAIL
R_BT_FAIL=$(setup_fake_remote "bt-idle")
cat > "${R_BT_FAIL}/bin/busctl" <<'EOF'
#!/bin/bash
case "${1:-} ${2:-}" in
"tree org.bluez") echo "  └─/org/bluez/hci0/dev_AA_BB_CC_DD_EE_FF/sep1/fd0" ;;
"get-property org.bluez") echo 's "idle"' ;;
esac
EOF
chmod +x "${R_BT_FAIL}/bin/busctl"
make_rewriting_ssh "${R_BT_FAIL}" "${R_BT_FAIL}/ssh.args"

set +e
OUT_BT_FAIL=$(P3S_SSH_CMD="${FAKE_SSH}" "${TARGET}" --host 10.0.0.2 --bt-test AA:BB:CC:DD:EE:FF 2>&1)
RC_BT_FAIL=$?
set -e
[ "${RC_BT_FAIL}" -eq 1 ] || fail "expected idle MediaTransport1 to exit 1, got ${RC_BT_FAIL}: ${OUT_BT_FAIL}"
grep -q '^BT_A2DP_STATUS=FAIL stage=bt_playback reason=playback_unproven ' <<< "${OUT_BT_FAIL}" || fail "missing BT FAIL marker: ${OUT_BT_FAIL}"
ok "BT playback without active MediaTransport1 rejects PASS (exit 1)"

# 5. BT no connected A2DP sink -> PENDING_HARDWARE exit 10
R_BT_PEND=$(setup_fake_remote "bt-pending")
cat > "${R_BT_PEND}/bin/bluetoothctl" <<'EOF'
#!/bin/bash
exit 0
EOF
chmod +x "${R_BT_PEND}/bin/bluetoothctl"
make_rewriting_ssh "${R_BT_PEND}" "${R_BT_PEND}/ssh.args"

set +e
OUT_BT_PEND=$(P3S_SSH_CMD="${FAKE_SSH}" "${TARGET}" --host 10.0.0.2 --bt-test 2>&1)
RC_BT_PEND=$?
set -e
[ "${RC_BT_PEND}" -eq 10 ] || fail "expected BT PENDING_HARDWARE exit 10, got ${RC_BT_PEND}: ${OUT_BT_PEND}"
grep -q '^BT_A2DP_STATUS=PENDING_HARDWARE reason=no_connected_a2dp_sink$' <<< "${OUT_BT_PEND}" || fail "missing PENDING_HARDWARE marker: ${OUT_BT_PEND}"
ok "BT with no connected A2DP sink returns PENDING_HARDWARE (exit 10)"

# 6. USB PASS with real USB audio class card & advancing PCM hw_ptr/appl_ptr -> exit 0
R_USB_PASS=$(setup_fake_remote "usb-pass")
make_rewriting_ssh "${R_USB_PASS}" "${R_USB_PASS}/ssh.args"

set +e
OUT_USB=$(P3S_SSH_CMD="${FAKE_SSH}" "${TARGET}" --host 10.0.0.2 --require-usb)
RC_USB=$?
set -e
[ "${RC_USB}" -eq 0 ] || fail "expected USB PASS exit 0, got ${RC_USB}: ${OUT_USB}"
grep -q '^USB_AUDIO_STATUS=PASS card=0 sink=alsa_output.usb-Test_DAC-00.analog-stereo hw_ptr_delta=24000 appl_ptr_delta=24000$' <<< "${OUT_USB}" || fail "missing USB PASS marker: ${OUT_USB}"
ok "USB PASS with USB class card and advancing PCM pointers returns exit 0"

# 7. USB negative control: stalled PCM pointers (hw_ptr 0 -> 0) -> exit 1 FAIL
R_USB_STALL=$(setup_fake_remote "usb-stall")
cat > "${R_USB_STALL}/bin/pw-play" <<EOF
#!/bin/bash
printf 'access: MMAP_INTERLEAVED\nformat: S16_LE\nrate: 48000\n' > "${R_USB_STALL}/proc/asound/card0/pcm0p/sub0/hw_params"
printf 'state: RUNNING\nhw_ptr      : 0\nappl_ptr    : 0\n' > "${R_USB_STALL}/proc/asound/card0/pcm0p/sub0/status"
EOF
cat > "${R_USB_STALL}/bin/cat" <<'EOF'
#!/bin/bash
/bin/cat "$@"
EOF
chmod +x "${R_USB_STALL}/bin/pw-play" "${R_USB_STALL}/bin/cat"
make_rewriting_ssh "${R_USB_STALL}" "${R_USB_STALL}/ssh.args"

set +e
OUT_USB_STALL=$(P3S_SSH_CMD="${FAKE_SSH}" "${TARGET}" --host 10.0.0.2 --require-usb 2>&1)
RC_USB_STALL=$?
set -e
[ "${RC_USB_STALL}" -eq 1 ] || fail "expected stalled USB PCM pointers to exit 1, got ${RC_USB_STALL}: ${OUT_USB_STALL}"
grep -q '^USB_AUDIO_STATUS=FAIL stage=usb_playback reason=pcm_movement_unproven ' <<< "${OUT_USB_STALL}" || fail "missing pcm_movement_unproven FAIL: ${OUT_USB_STALL}"
ok "USB playback without PCM position movement fails cleanly (exit 1)"

# 8. USB with ONLY a non-USB card + --require-usb -> FAIL exit 1; without --require-usb -> PENDING_HARDWARE exit 10
R_NONUSB=$(setup_fake_remote "nonusb")
rm -rf "${R_NONUSB}/sys/bus/usb/devices/1-1:1.0" "${R_NONUSB}/proc/asound/card0/usbid"
mkdir -p "${R_NONUSB}/sys/bus/platform/drivers/snd_dummy"
ln -sfn "${R_NONUSB}/sys/bus/platform/drivers/snd_dummy" "${R_NONUSB}/sys/class/sound/card0/device/driver"
printf ' 0 [Dummy          ]: Dummy - Dummy\n                      Dummy 1\n' > "${R_NONUSB}/proc/asound/cards"
make_rewriting_ssh "${R_NONUSB}" "${R_NONUSB}/ssh.args"

set +e
OUT_NONUSB_REQ=$(P3S_SSH_CMD="${FAKE_SSH}" "${TARGET}" --host 10.0.0.2 --require-usb 2>&1)
RC_NONUSB_REQ=$?
OUT_NONUSB_OPT=$(P3S_SSH_CMD="${FAKE_SSH}" "${TARGET}" --host 10.0.0.2 --usb-test 2>&1)
RC_NONUSB_OPT=$?
set -e
[ "${RC_NONUSB_REQ}" -eq 1 ] || fail "expected non-USB card + --require-usb to exit 1, got ${RC_NONUSB_REQ}: ${OUT_NONUSB_REQ}"
grep -q '^USB_AUDIO_STATUS=FAIL stage=usb_card reason=non_usb_card_only ' <<< "${OUT_NONUSB_REQ}" || fail "missing non_usb_card_only FAIL: ${OUT_NONUSB_REQ}"
[ "${RC_NONUSB_OPT}" -eq 10 ] || fail "expected non-USB card without --require-usb to exit 10, got ${RC_NONUSB_OPT}: ${OUT_NONUSB_OPT}"
grep -q '^USB_AUDIO_STATUS=PENDING_HARDWARE reason=non_usb_card_only ' <<< "${OUT_NONUSB_OPT}" || fail "missing non_usb_card_only PENDING_HARDWARE: ${OUT_NONUSB_OPT}"
ok "non-USB card rejected with --require-usb (exit 1) and PENDING_HARDWARE otherwise (exit 10)"

# 9. Missing, truncated, malformed, and duplicate remote markers -> exit 3 (MARKER_ERROR)
for kind in missing truncated malformed duplicate; do
	cat > "${FAKE_SSH}" <<EOF
#!/bin/bash
cat >/dev/null
case "${kind}" in
missing)
	echo "=== BT-A2DP Readiness & Playback Proof ==="
	;;
truncated)
	printf 'BT_A2DP_STAT'
	;;
malformed)
	echo "BT_A2DP_STATUS=MAYBE"
	;;
duplicate)
	echo "BT_A2DP_STATUS=PENDING_HARDWARE reason=no_connected_a2dp_sink"
	echo "BT_A2DP_STATUS=PASS mac=AA:BB:CC:DD:EE:FF"
	;;
esac
EOF
	chmod +x "${FAKE_SSH}"
	set +e
	ERR_MK=$(P3S_SSH_CMD="${FAKE_SSH}" "${TARGET}" --host 10.0.0.2 --bt-test 2>&1)
	RC_MK=$?
	set -e
	[ "${RC_MK}" -eq 3 ] || fail "expected ${kind} marker to exit 3, got ${RC_MK}: ${ERR_MK}"
	grep -q 'AUDIO_ACCEPT_FAIL stage=result_marker ' <<< "${ERR_MK}" || fail "expected stage=result_marker for ${kind}: ${ERR_MK}"
done

cat > "${FAKE_SSH}" <<'EOF'
#!/bin/bash
echo "ssh: connect to host 10.0.0.2 port 22: Connection timed out" >&2
exit 255
EOF
chmod +x "${FAKE_SSH}"
set +e
ERR_SSH=$(P3S_SSH_CMD="${FAKE_SSH}" "${TARGET}" --host 10.0.0.2 --bt-test 2>&1)
RC_SSH=$?
set -e
[ "${RC_SSH}" -eq 1 ] || fail "expected SSH failure exit 1, got ${RC_SSH}: ${ERR_SSH}"
ok "missing, truncated, malformed, and duplicate markers exit 3 cleanly; SSH error exits 1"

echo "ALL_TESTS_PASSED (${PASS})"
