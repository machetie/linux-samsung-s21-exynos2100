#!/bin/sh
# SPDX-License-Identifier: GPL-2.0
#
# Host-side regression guard for Exynos 2100 / p3s WLAN regulatory domain (#186):
#   - Verifies p3s_rescue_defconfig enables CFG80211 and BRCMFMAC_PCIE
#   - Verifies build-rootfs.sh provisions iw, wireless-regdb, upstream regulatory.db,
#     and p3s-regdb.service (iw reg reload before NetworkManager/wpa_supplicant)
#   - Verifies net/wireless/reg.c reg_get_regdomain() enforces global regdom on
#     COUNTRY_IE / USER updates and brcmfmac/cfg80211.c documents custom "99" regdom
#     without unverified DT ccode-map overrides in exynos2100-p3s.dts
#   - Verifies STATUS.md and status-details.md document the #186 country 99 vs DE
#     driver limitation
#   - Runs built-in negative controls on temporary copies
#
# Usage:
#   p3s-rescue/scripts/test-wlan-regdom.sh [--repo DIR] [--defconfig FILE] [--build-rootfs FILE] [--reg-c FILE] [--brcm-cfg FILE] [--dts FILE] [--status FILE] [--details FILE]

set -eu

SCRIPT_DIR=$(cd -- "$(dirname -- "$0")" && pwd)
DEFAULT_REPO=$(cd -- "${SCRIPT_DIR}/../.." && pwd)
REPO_DIR="${P3S_REPO_DIR:-${DEFAULT_REPO}}"
DEFCONFIG_FILE="${P3S_DEFCONFIG_FILE:-}"
BUILD_ROOTFS="${P3S_BUILD_ROOTFS:-}"
REG_C="${P3S_REG_C:-}"
BRCM_CFG="${P3S_BRCM_CFG:-}"
DTS_FILE="${P3S_DTS_FILE:-}"
STATUS_FILE="${P3S_STATUS_FILE:-}"
DETAILS_FILE="${P3S_DETAILS_FILE:-}"
CUSTOM=0

while [ "$#" -gt 0 ]; do
	case "$1" in
	--repo)         REPO_DIR="$2"; shift 2 ;;
	--defconfig)    DEFCONFIG_FILE="$2"; CUSTOM=1; shift 2 ;;
	--build-rootfs) BUILD_ROOTFS="$2"; CUSTOM=1; shift 2 ;;
	--reg-c)        REG_C="$2"; CUSTOM=1; shift 2 ;;
	--brcm-cfg)     BRCM_CFG="$2"; CUSTOM=1; shift 2 ;;
	--dts)          DTS_FILE="$2"; CUSTOM=1; shift 2 ;;
	--status)       STATUS_FILE="$2"; CUSTOM=1; shift 2 ;;
	--details)      DETAILS_FILE="$2"; CUSTOM=1; shift 2 ;;
	-h|--help)
		sed -n '2,18p' "$0"
		exit 0
		;;
	*)
		echo "test-wlan-regdom.sh: unknown argument: $1" >&2
		exit 2
		;;
	esac
done

[ -n "${DEFCONFIG_FILE}" ] || DEFCONFIG_FILE="${REPO_DIR}/arch/arm64/configs/p3s_rescue_defconfig"
[ -n "${BUILD_ROOTFS}" ] || BUILD_ROOTFS="${REPO_DIR}/p3s-rescue/scripts/build-rootfs.sh"
[ -n "${REG_C}" ] || REG_C="${REPO_DIR}/net/wireless/reg.c"
[ -n "${BRCM_CFG}" ] || BRCM_CFG="${REPO_DIR}/drivers/net/wireless/broadcom/brcm80211/brcmfmac/cfg80211.c"
[ -n "${DTS_FILE}" ] || DTS_FILE="${REPO_DIR}/arch/arm64/boot/dts/exynos/exynos2100-p3s.dts"
[ -n "${STATUS_FILE}" ] || STATUS_FILE="${REPO_DIR}/Documentation/p3s/STATUS.md"
[ -n "${DETAILS_FILE}" ] || DETAILS_FILE="${REPO_DIR}/Documentation/p3s/status-details.md"

exec python3 - "${DEFCONFIG_FILE}" "${BUILD_ROOTFS}" "${REG_C}" "${BRCM_CFG}" "${DTS_FILE}" "${STATUS_FILE}" "${DETAILS_FILE}" "${CUSTOM}" <<'PYEOF'
import re
import sys

(
    defconfig_path,
    build_rootfs_path,
    reg_c_path,
    brcm_cfg_path,
    dts_path,
    status_path,
    details_path,
    custom_flag,
) = sys.argv[1:9]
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


def validate_regdom(defconfig_raw, rootfs_raw, reg_c_raw, brcm_cfg_raw, dts_raw, status_raw, details_raw):
    errs = []
    notes = []

    for sym in ("CONFIG_CFG80211=y", "CONFIG_BRCMFMAC=m", "CONFIG_BRCMFMAC_PCIE=y"):
        if not re.search(rf"^{re.escape(sym)}$", defconfig_raw, re.M):
            errs.append(f"defconfig missing {sym}")
    if not any("defconfig" in e for e in errs):
        notes.append("p3s_rescue_defconfig enables CFG80211=y, BRCMFMAC=m, BRCMFMAC_PCIE=y")

    if not re.search(r"\bwireless-regdb\b", rootfs_raw) or not re.search(r"\biw\b", rootfs_raw):
        errs.append("build-rootfs.sh missing iw or wireless-regdb package")
    if "update-alternatives --set regulatory.db /lib/firmware/regulatory.db-upstream" not in rootfs_raw:
        errs.append("build-rootfs.sh missing upstream regulatory.db alternative selection")
    m_unit = re.search(r'tee "\$\{MNT\}/etc/systemd/system/p3s-regdb\.service".*?^EOF$', rootfs_raw, re.M | re.S)
    if not m_unit:
        errs.append("build-rootfs.sh missing p3s-regdb.service unit definition")
    else:
        unit_body = m_unit.group(0)
        for req in (
            "After=local-fs.target",
            "Before=NetworkManager.service wpa_supplicant.service",
            "ExecStart=/usr/sbin/iw reg reload",
        ):
            if req not in unit_body:
                errs.append(f"p3s-regdb.service missing {req}")
    if "multi-user.target.wants/p3s-regdb.service" not in rootfs_raw:
        errs.append("build-rootfs.sh missing p3s-regdb.service multi-user.target.wants symlink")
    if not any("build-rootfs.sh" in e or "p3s-regdb.service" in e for e in errs):
        notes.append("build-rootfs.sh provisions upstream regulatory.db and p3s-regdb.service iw reg reload")

    m_get_rd = re.search(r"static const struct ieee80211_regdomain \*reg_get_regdomain\(.*?\n\}", reg_c_raw, re.S)
    if not m_get_rd:
        errs.append("net/wireless/reg.c missing reg_get_regdomain()")
    else:
        body = m_get_rd.group(0)
        if ("NL80211_REGDOM_SET_BY_COUNTRY_IE" not in body
                or "NL80211_REGDOM_SET_BY_USER" not in body
                or "get_cfg80211_regdom()" not in body):
            errs.append("reg_get_regdomain() lacks COUNTRY_IE/USER global regdom override")
        else:
            notes.append("net/wireless/reg.c reg_get_regdomain() enforces global regdom on COUNTRY_IE/USER")

    if not re.search(r'brcmf_regdom\s*=.*?\.alpha2\s*=\s*"99"', brcm_cfg_raw, re.S):
        errs.append("brcmfmac/cfg80211.c missing custom brcmf_regdom alpha2 \"99\"")
    elif ("REGULATORY_CUSTOM_REG" not in brcm_cfg_raw
          or "wiphy_apply_custom_regulatory(wiphy, &brcmf_regdom)" not in brcm_cfg_raw):
        errs.append("brcmfmac/cfg80211.c missing REGULATORY_CUSTOM_REG setup")
    elif "brcm,ccode-map" in dts_raw:
        errs.append("exynos2100-p3s.dts unexpectedly sets unverified brcm,ccode-map")
    else:
        notes.append("brcmfmac custom \"99\" regdom confirmed without unverified DT ccode-map")

    wifi_status = [l for l in status_raw.splitlines() if "| Wi-Fi |" in l]
    if not wifi_status or "99" not in wifi_status[0] or "DFS-ETSI" not in wifi_status[0]:
        errs.append("STATUS.md Wi-Fi row missing DE DFS-ETSI / phy#0 country 99 note")
    if "#186" not in details_raw or "country 99" not in details_raw or "DFS-ETSI" not in details_raw:
        errs.append("status-details.md missing #186 country 99 / DFS-ETSI regulatory documentation")
    if not any("STATUS.md" in e or "status-details.md" in e for e in errs):
        notes.append("STATUS.md and status-details.md document #186 phy#0 country 99 vs DE DFS-ETSI")

    return notes, errs


defconfig_raw = read_text(defconfig_path)
rootfs_raw = read_text(build_rootfs_path)
reg_c_raw = read_text(reg_c_path)
brcm_cfg_raw = read_text(brcm_cfg_path)
dts_raw = read_text(dts_path)
status_raw = read_text(status_path)
details_raw = read_text(details_path)

notes, errs = validate_regdom(
    defconfig_raw, rootfs_raw, reg_c_raw, brcm_cfg_raw, dts_raw, status_raw, details_raw
)
for n in notes:
    ok(n)
for e in errs:
    bad(e)

if run_neg_ctrl:
    # Neg-ctrl 1: missing iw reg reload ExecStart in p3s-regdb.service must fail
    broken_rootfs = rootfs_raw.replace("ExecStart=/usr/sbin/iw reg reload", "ExecStart=/bin/true", 1)
    _, neg1_errs = validate_regdom(
        defconfig_raw, broken_rootfs, reg_c_raw, brcm_cfg_raw, dts_raw, status_raw, details_raw
    )
    if any("p3s-regdb.service missing ExecStart=/usr/sbin/iw reg reload" in e for e in neg1_errs):
        ok("neg-ctrl: missing p3s-regdb.service iw reg reload rejected cleanly")
    else:
        bad(f"neg-ctrl: failed to reject broken p3s-regdb.service (errs={neg1_errs})")

    # Neg-ctrl 2: reg_get_regdomain() without USER override must fail
    broken_reg_c = re.sub(
        r"(static const struct ieee80211_regdomain \*reg_get_regdomain\(.*?\n\})",
        lambda m: m.group(1).replace("NL80211_REGDOM_SET_BY_USER", "NL80211_REGDOM_SET_BY_CORE"),
        reg_c_raw,
        count=1,
        flags=re.S,
    )
    _, neg2_errs = validate_regdom(
        defconfig_raw, rootfs_raw, broken_reg_c, brcm_cfg_raw, dts_raw, status_raw, details_raw
    )
    if any("reg_get_regdomain() lacks COUNTRY_IE/USER" in e for e in neg2_errs):
        ok("neg-ctrl: reg_get_regdomain() missing USER override rejected cleanly")
    else:
        bad(f"neg-ctrl: failed to reject broken reg_get_regdomain() (errs={neg2_errs})")

    # Neg-ctrl 3: missing #186 / country 99 documentation in status-details.md must fail
    broken_details = details_raw.replace("country 99", "country XX").replace("#186", "#000")
    _, neg3_errs = validate_regdom(
        defconfig_raw, rootfs_raw, reg_c_raw, brcm_cfg_raw, dts_raw, status_raw, broken_details
    )
    if any("status-details.md missing #186" in e for e in neg3_errs):
        ok("neg-ctrl: undocumented #186 driver limitation rejected cleanly")
    else:
        bad(f"neg-ctrl: failed to reject missing #186 doc note (errs={neg3_errs})")

print(f"Summary: {passes} passed, {fails} failed")
sys.exit(0 if fails == 0 else 1)
PYEOF
