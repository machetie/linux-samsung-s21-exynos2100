#!/bin/sh
# SPDX-License-Identifier: GPL-2.0
#
# Host-side regression guard for Exynos 2100 / p3s haptic/vibrator status (#190):
#   - Verifies p3s_rescue_defconfig does not enable unbacked PWM or wrong haptic
#     drivers (CONFIG_PWM, CONFIG_PWM_SAMSUNG, CONFIG_INPUT_MAX77693_HAPTIC,
#     CONFIG_INPUT_GPIO_VIBRA) while exynos2100.dtsi has no pwm@ node
#   - Verifies exynos2100-p3s.dts does not fabricate unverified max77705-haptic
#     or gpio-vibrator nodes (stock p3s uses Cirrus cs40l25a at hsi2c_0 0x40,
#     which has no driver in mainline Linux 7.3)
#   - Verifies STATUS.md keeps Vibration motor (haptic) at white circle and
#     status-details.md documents #190, cs40l25a, and live capabilities/ff=0
#   - Runs built-in negative controls on temporary copies
#
# Usage:
#   p3s-rescue/scripts/test-haptic-audit.sh [--repo DIR] [--defconfig FILE] [--dtsi FILE] [--dts FILE] [--status FILE] [--details FILE]

set -eu

SCRIPT_DIR=$(cd -- "$(dirname -- "$0")" && pwd)
DEFAULT_REPO=$(cd -- "${SCRIPT_DIR}/../.." && pwd)
REPO_DIR="${P3S_REPO_DIR:-${DEFAULT_REPO}}"
DEFCONFIG_FILE="${P3S_DEFCONFIG_FILE:-}"
DTSI_FILE="${P3S_DTSI_FILE:-}"
DTS_FILE="${P3S_DTS_FILE:-}"
STATUS_FILE="${P3S_STATUS_FILE:-}"
DETAILS_FILE="${P3S_DETAILS_FILE:-}"
CUSTOM=0

while [ "$#" -gt 0 ]; do
	case "$1" in
	--repo)      REPO_DIR="$2"; shift 2 ;;
	--defconfig) DEFCONFIG_FILE="$2"; CUSTOM=1; shift 2 ;;
	--dtsi)      DTSI_FILE="$2"; CUSTOM=1; shift 2 ;;
	--dts)       DTS_FILE="$2"; CUSTOM=1; shift 2 ;;
	--status)    STATUS_FILE="$2"; CUSTOM=1; shift 2 ;;
	--details)   DETAILS_FILE="$2"; CUSTOM=1; shift 2 ;;
	-h|--help)
		sed -n '2,18p' "$0"
		exit 0
		;;
	*)
		echo "test-haptic-audit.sh: unknown argument: $1" >&2
		exit 2
		;;
	esac
done

[ -n "${DEFCONFIG_FILE}" ] || DEFCONFIG_FILE="${REPO_DIR}/arch/arm64/configs/p3s_rescue_defconfig"
[ -n "${DTSI_FILE}" ] || DTSI_FILE="${REPO_DIR}/arch/arm64/boot/dts/exynos/exynos2100.dtsi"
[ -n "${DTS_FILE}" ] || DTS_FILE="${REPO_DIR}/arch/arm64/boot/dts/exynos/exynos2100-p3s.dts"
[ -n "${STATUS_FILE}" ] || STATUS_FILE="${REPO_DIR}/Documentation/p3s/STATUS.md"
[ -n "${DETAILS_FILE}" ] || DETAILS_FILE="${REPO_DIR}/Documentation/p3s/status-details.md"

exec python3 - "${DEFCONFIG_FILE}" "${DTSI_FILE}" "${DTS_FILE}" "${STATUS_FILE}" "${DETAILS_FILE}" "${CUSTOM}" <<'PYEOF'
import re
import sys

defconfig_path, dtsi_path, dts_path, status_path, details_path, custom_flag = sys.argv[1:7]
run_neg_ctrl = (custom_flag == "0")

passes = 0
fails = 0


def ok(msg):
    global passes
    passes += 1
    print(f"PASS: {msg}")


def bad(msg):
    global fails
    fails += 1
    print(f"FAIL: {msg}")


def read_text(path):
    with open(path, "r", encoding="utf-8") as fh:
        return fh.read()


def validate_haptic(defconfig_raw, dtsi_raw, dts_raw, status_raw, details_raw):
    errs = []
    notes = []

    for sym in (
        "CONFIG_PWM",
        "CONFIG_PWM_SAMSUNG",
        "CONFIG_INPUT_MAX77693_HAPTIC",
        "CONFIG_INPUT_GPIO_VIBRA",
    ):
        if re.search(rf"^{re.escape(sym)}=[ym]$", defconfig_raw, re.M):
            errs.append(f"defconfig unexpectedly enables {sym} without Exynos2100/p3s hardware backing")
    if re.search(r"\bpwm@[0-9a-fA-F]+", dtsi_raw):
        errs.append("exynos2100.dtsi unexpectedly adds unverified pwm@ node")
    if not any("defconfig" in e or "pwm@" in e for e in errs):
        notes.append("defconfig and exynos2100.dtsi omit unbacked PWM/max77693-haptic/gpio-vibrator options")

    for pat, label in (
        (r"maxim,max77705-haptic", "maxim,max77705-haptic"),
        (r"gpio-vibrator", "gpio-vibrator"),
    ):
        if re.search(pat, dts_raw):
            errs.append(f"exynos2100-p3s.dts unexpectedly defines unverified {label} node")
    if not any("exynos2100-p3s.dts" in e for e in errs):
        notes.append("exynos2100-p3s.dts contains no fabricated max77705-haptic or gpio-vibrator node")

    haptic_rows = [l for l in status_raw.splitlines() if "Vibration motor (haptic)" in l]
    if not haptic_rows:
        errs.append("STATUS.md missing Vibration motor (haptic) row")
    elif not haptic_rows[0].startswith("| ⚪ |") or "cs40l25a" not in haptic_rows[0]:
        errs.append("STATUS.md Vibration motor row must stay white circle and cite cs40l25a")
    else:
        notes.append("STATUS.md Vibration motor row stays white circle and documents cs40l25a")

    haptic_detail_rows = [l for l in details_raw.splitlines() if l.startswith("| Vibration motor (haptic) |")]
    sbd_232_rows = [
        l for l in details_raw.splitlines()
        if re.match(r"^\|\s*2026-12-17\s*\|", l) and "d0754be14" in l and "#232" in l
    ]
    if ("#190" not in details_raw
            or "cs40l25a" not in details_raw
            or "hsi2c_0" not in details_raw
            or "capabilities/ff" not in details_raw):
        errs.append("status-details.md missing #190 / cs40l25a / hsi2c_0 / capabilities/ff evidence")
    elif "#232" not in details_raw or "CHIP_NOT_REACHABLE" not in details_raw:
        errs.append("status-details.md missing #232 / CHIP_NOT_REACHABLE haptic bus audit evidence")
    elif (not haptic_detail_rows
            or "d0754be14" not in haptic_detail_rows[0]
            or "2026-12-17T09:40:28Z" not in haptic_detail_rows[0]
            or "db0acc01-6f68-4563-b5da-812b2bca494c" not in haptic_detail_rows[0]
            or "chip unreachable on running kernel" not in haptic_detail_rows[0]
            or not sbd_232_rows
            or "2026-12-17T09:40:28Z" not in sbd_232_rows[0]
            or "chip unreachable on running kernel" not in sbd_232_rows[0]):
        errs.append("status-details.md missing #232 v101 live recheck marker or timestamp")
    else:
        notes.append("status-details.md documents #190/#232 cs40l25a wiring, CHIP_NOT_REACHABLE, capabilities/ff=0, and v101 live recheck (d0754be14, 2026-12-17T09:40:28Z)")

    return notes, errs


defconfig_raw = read_text(defconfig_path)
dtsi_raw = read_text(dtsi_path)
dts_raw = read_text(dts_path)
status_raw = read_text(status_path)
details_raw = read_text(details_path)

notes, errs = validate_haptic(defconfig_raw, dtsi_raw, dts_raw, status_raw, details_raw)
for n in notes:
    ok(n)
for e in errs:
    bad(e)

if run_neg_ctrl:
    # Neg-ctrl 1: enabling CONFIG_INPUT_MAX77693_HAPTIC=y without Exynos2100 PWM must fail
    broken_defconfig = defconfig_raw + "\nCONFIG_INPUT_MAX77693_HAPTIC=y\n"
    _, neg1_errs = validate_haptic(broken_defconfig, dtsi_raw, dts_raw, status_raw, details_raw)
    if any("CONFIG_INPUT_MAX77693_HAPTIC" in e for e in neg1_errs):
        ok("neg-ctrl: unbacked CONFIG_INPUT_MAX77693_HAPTIC=y rejected cleanly")
    else:
        bad(f"neg-ctrl: failed to reject CONFIG_INPUT_MAX77693_HAPTIC=y (errs={neg1_errs})")

    # Neg-ctrl 2: fabricated gpio-vibrator node in exynos2100-p3s.dts must fail
    broken_dts = dts_raw + '\n/ { vibrator { compatible = "gpio-vibrator"; }; };\n'
    _, neg2_errs = validate_haptic(defconfig_raw, dtsi_raw, broken_dts, status_raw, details_raw)
    if any("gpio-vibrator" in e for e in neg2_errs):
        ok("neg-ctrl: fabricated gpio-vibrator DT node rejected cleanly")
    else:
        bad(f"neg-ctrl: failed to reject fabricated gpio-vibrator DT node (errs={neg2_errs})")

    # Neg-ctrl 3: marking Vibration motor green/working or dropping #190 evidence must fail
    broken_status = status_raw.replace("| ⚪ | Vibration motor (haptic) |", "| ✅ | Vibration motor (haptic) |")
    _, neg3_errs = validate_haptic(defconfig_raw, dtsi_raw, dts_raw, broken_status, details_raw)
    if any("STATUS.md Vibration motor row" in e for e in neg3_errs):
        ok("neg-ctrl: unmeasured STATUS.md promotion away from white circle rejected cleanly")
    else:
        bad(f"neg-ctrl: failed to reject premature STATUS.md promotion (errs={neg3_errs})")

    # Neg-ctrl 4: dropping #232 / CHIP_NOT_REACHABLE evidence from status-details.md must fail
    broken_details = details_raw.replace("#232", "#000").replace("CHIP_NOT_REACHABLE", "REMOVED")
    _, neg4_errs = validate_haptic(defconfig_raw, dtsi_raw, dts_raw, status_raw, broken_details)
    if any("#232" in e and "CHIP_NOT_REACHABLE" in e for e in neg4_errs):
        ok("neg-ctrl: missing #232 / CHIP_NOT_REACHABLE evidence in status-details.md rejected cleanly")
    else:
        bad(f"neg-ctrl: failed to reject missing #232 / CHIP_NOT_REACHABLE evidence (errs={neg4_errs})")

    # Neg-ctrl 5: dropping v101 live recheck marker / timestamp from status-details.md must fail
    broken_recheck = details_raw.replace("2026-12-17T09:40:28Z", "0000-00-00T00:00:00Z").replace("chip unreachable on running kernel", "removed")
    _, neg5_errs = validate_haptic(defconfig_raw, dtsi_raw, dts_raw, status_raw, broken_recheck)
    if any("v101 live recheck marker" in e for e in neg5_errs):
        ok("neg-ctrl: missing #232 v101 live recheck marker in status-details.md rejected cleanly")
    else:
        bad(f"neg-ctrl: failed to reject missing #232 v101 live recheck marker (errs={neg5_errs})")

print(f"Summary: {passes} passed, {fails} failed")
sys.exit(0 if fails == 0 else 1)
PYEOF
