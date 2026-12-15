#!/bin/sh
# SPDX-License-Identifier: GPL-2.0
#
# Host-side regression guard for Exynos 2100 / p3s passive thermal cooling (#180).
# Verifies defconfig cooling options, G3D clock rate propagation in clk-exynos2100.c,
# GPU OPP table and #cooling-cells in exynos2100.dtsi, bounded passive trips and
# cooling-maps in exynos2100-p3s.dts, plus built-in negative controls.
#
# Usage:
#   p3s-rescue/scripts/test-thermal-cooling.sh [--repo DIR] [--dtsi FILE] [--dts FILE] [--defconfig FILE] [--clk FILE]

set -eu

SCRIPT_DIR=$(cd -- "$(dirname -- "$0")" && pwd)
DEFAULT_REPO=$(cd -- "${SCRIPT_DIR}/../.." && pwd)
REPO_DIR="${P3S_REPO_DIR:-${DEFAULT_REPO}}"
DTSI_FILE="${P3S_DTSI_FILE:-}"
DTS_FILE="${P3S_DTS_FILE:-}"
DEFCONFIG_FILE="${P3S_DEFCONFIG_FILE:-}"
CLK_FILE="${P3S_CLK_FILE:-}"
CUSTOM=0

while [ "$#" -gt 0 ]; do
	case "$1" in
	--repo)      REPO_DIR="$2"; shift 2 ;;
	--dtsi)      DTSI_FILE="$2"; CUSTOM=1; shift 2 ;;
	--dts)       DTS_FILE="$2"; CUSTOM=1; shift 2 ;;
	--defconfig) DEFCONFIG_FILE="$2"; CUSTOM=1; shift 2 ;;
	--clk)       CLK_FILE="$2"; CUSTOM=1; shift 2 ;;
	-h|--help)
		sed -n '2,11p' "$0"
		exit 0
		;;
	*)
		echo "test-thermal-cooling.sh: unknown argument: $1" >&2
		exit 2
		;;
	esac
done

[ -n "${DTSI_FILE}" ] || DTSI_FILE="${REPO_DIR}/arch/arm64/boot/dts/exynos/exynos2100.dtsi"
[ -n "${DTS_FILE}" ] || DTS_FILE="${REPO_DIR}/arch/arm64/boot/dts/exynos/exynos2100-p3s.dts"
[ -n "${DEFCONFIG_FILE}" ] || DEFCONFIG_FILE="${REPO_DIR}/arch/arm64/configs/p3s_rescue_defconfig"
[ -n "${CLK_FILE}" ] || CLK_FILE="${REPO_DIR}/drivers/clk/samsung/clk-exynos2100.c"

exec python3 - "${DTSI_FILE}" "${DTS_FILE}" "${DEFCONFIG_FILE}" "${CLK_FILE}" "${CUSTOM}" <<'PYEOF'
import re
import sys

dtsi_path, dts_path, defconfig_path, clk_path, custom_flag = sys.argv[1:6]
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


def strip_c_comments(text):
    text = re.sub(r"/\*.*?\*/", "", text, flags=re.S)
    text = re.sub(r"//[^\n]*", "", text)
    return text


def find_matching_brace(text, open_pos):
    depth = 0
    for idx in range(open_pos, len(text)):
        ch = text[idx]
        if ch == "{":
            depth += 1
        elif ch == "}":
            depth -= 1
            if depth == 0:
                return idx
    return -1


def parse_labeled_blocks(text):
    """Return mapping label -> (node_name, body_text) for DTS node declarations."""
    blocks = {}
    for m in re.finditer(r"(?:^|[;\s{}])([A-Za-z_][A-Za-z0-9_]*)\s*:\s*([A-Za-z0-9_,.-]+(?:@[0-9A-Za-f]+)?)\s*\{", text):
        label = m.group(1)
        node_name = m.group(2)
        brace_pos = text.find("{", m.start())
        end_pos = find_matching_brace(text, brace_pos)
        if end_pos != -1:
            blocks[label] = (node_name, text[brace_pos + 1:end_pos])
    return blocks


def extract_named_block(text, name):
    m = re.search(rf"(?:^|[;\s{{}}]){re.escape(name)}\s*\{{", text)
    if not m:
        return None
    brace_pos = text.find("{", m.start())
    end_pos = find_matching_brace(text, brace_pos)
    if end_pos == -1:
        return None
    return text[brace_pos + 1:end_pos]


def extract_top_children(body):
    children = []
    idx = 0
    while idx < len(body):
        m = re.search(r"([A-Za-z_][A-Za-z0-9_,.-]*(?:\s*:\s*[A-Za-z0-9_,.-]+(?:@[0-9A-Za-f]+)?)?)\s*\{", body[idx:])
        if not m:
            break
        header = m.group(1).strip()
        brace_pos = idx + m.start() + m.group(0).rfind("{")
        end_pos = find_matching_brace(body, brace_pos)
        if end_pos == -1:
            break
        children.append((header, body[brace_pos + 1:end_pos]))
        idx = end_pos + 1
    return children


def validate_thermal(dtsi_raw, dts_raw, defconfig_raw, clk_raw):
    errs = []
    notes = []

    for sym in ("CONFIG_THERMAL=y", "CONFIG_THERMAL_HWMON=y",
                "CONFIG_EXYNOS_ACPM_THERMAL=y", "CONFIG_DEVFREQ_THERMAL=y",
                "CONFIG_DRM_PANFROST=y"):
        if not re.search(rf"^{re.escape(sym)}$", defconfig_raw, re.M):
            errs.append(f"defconfig missing {sym}")
    if not any("defconfig missing" in e for e in errs):
        notes.append("defconfig enables THERMAL, EXYNOS_ACPM_THERMAL, DEVFREQ_THERMAL, DRM_PANFROST")

    for pat, desc in (
        (r"nMUX_F\(\s*CLK_MOUT_CMU_G3D_SHADER\b.*?CLK_SET_RATE_PARENT", "CLK_MOUT_CMU_G3D_SHADER nMUX_F + CLK_SET_RATE_PARENT"),
        (r"MUX_F\(\s*CLK_MOUT_G3D_EMBEDDED_SHADER_USER\b.*?CLK_SET_RATE_PARENT", "CLK_MOUT_G3D_EMBEDDED_SHADER_USER CLK_SET_RATE_PARENT"),
        (r"MUX_F\(\s*CLK_MOUT_G3D_SHADER_USER\b.*?CLK_SET_RATE_PARENT", "CLK_MOUT_G3D_SHADER_USER CLK_SET_RATE_PARENT"),
        (r"FFACTOR\(\s*CLK_MOUT_G3D_SHADER_STR\b.*?CLK_SET_RATE_PARENT", "CLK_MOUT_G3D_SHADER_STR CLK_SET_RATE_PARENT"),
        (r"FFACTOR\(\s*CLK_DOUT_G3D_SHADER\b.*?CLK_SET_RATE_PARENT", "CLK_DOUT_G3D_SHADER CLK_SET_RATE_PARENT"),
    ):
        if not re.search(pat, clk_raw, re.S):
            errs.append(f"clk-exynos2100.c missing {desc}")
    if not any("clk-exynos2100.c" in e for e in errs):
        notes.append("clk-exynos2100.c propagates G3D shader rates through nMUX_F/MUX_F/FFACTOR")

    dtsi = strip_c_comments(dtsi_raw)
    dts = strip_c_comments(dts_raw)
    labeled = {}
    labeled.update(parse_labeled_blocks(dtsi))
    labeled.update(parse_labeled_blocks(dts))

    # Resolve &gpu overrides if any
    gpu_bodies = []
    if "gpu" in labeled:
        gpu_bodies.append(labeled["gpu"][1])
    for m in re.finditer(r"&gpu\s*\{", dts):
        brace_pos = dts.find("{", m.start())
        end_pos = find_matching_brace(dts, brace_pos)
        if end_pos != -1:
            gpu_bodies.append(dts[brace_pos + 1:end_pos])
    gpu_combined = "\n".join(gpu_bodies)

    if not re.search(r"#cooling-cells\s*=\s*<2>\s*;", gpu_combined):
        errs.append("gpu@18500000 missing #cooling-cells = <2>")
    m_opp_ref = re.search(r"operating-points-v2\s*=\s*<&([A-Za-z_][A-Za-z0-9_]*)>\s*;", gpu_combined)
    if not m_opp_ref:
        errs.append("gpu@18500000 missing operating-points-v2 phandle")
    else:
        opp_label = m_opp_ref.group(1)
        if opp_label not in labeled:
            errs.append(f"gpu operating-points-v2 references missing label &{opp_label}")
        else:
            opp_freqs = [int(x) for x in re.findall(r"opp-hz\s*=\s*(?:/bits/\s*64\s+)?<(\d+)>", labeled[opp_label][1])]
            if len(set(opp_freqs)) < 2:
                errs.append(f"gpu opp-table &{opp_label} needs >= 2 distinct frequencies, found {opp_freqs}")
            elif max(opp_freqs) > 130000000:
                errs.append(f"gpu opp-table max freq {max(opp_freqs)} exceeds 130000000 Hz boot PLL")
            else:
                notes.append(f"gpu opp-table &{opp_label} has {len(opp_freqs)} OPPs ({min(opp_freqs)}..{max(opp_freqs)} Hz) and #cooling-cells = <2>")

    tz_body = extract_named_block(dts, "thermal-zones")
    if not tz_body:
        errs.append("exynos2100-p3s.dts missing thermal-zones node")
        return notes, errs

    passive_count = 0
    mapped_count = 0
    for zname, zbody in extract_top_children(tz_body):
        m_pdelay = re.search(r"polling-delay-passive\s*=\s*<(\d+)>\s*;", zbody)
        pdelay = int(m_pdelay.group(1)) if m_pdelay else 0

        trips_body = extract_named_block(zbody, "trips")
        trips_by_label = {}
        hot_temps = []
        zone_passive = []
        if trips_body:
            for theader, tbody in extract_top_children(trips_body):
                m_temp = re.search(r"temperature\s*=\s*<(\d+)>\s*;", tbody)
                m_type = re.search(r'type\s*=\s*"([^"]+)"\s*;', tbody)
                if not m_temp or not m_type:
                    errs.append(f"{zname}: trip {theader} missing temperature or type")
                    continue
                temp = int(m_temp.group(1))
                ttype = m_type.group(1)
                tlabel = theader.split(":")[0].strip() if ":" in theader else None
                if ttype == "hot":
                    hot_temps.append(temp)
                elif ttype == "passive":
                    passive_count += 1
                    zone_passive.append((theader, temp))
                    if tlabel:
                        trips_by_label[tlabel] = temp
        if zone_passive:
            if pdelay <= 0:
                errs.append(f"{zname}: has passive trips but polling-delay-passive={pdelay}")
            if not hot_temps:
                errs.append(f"{zname}: has passive trips without hot ceiling trip")
            else:
                min_hot = min(hot_temps)
                for theader, temp in zone_passive:
                    if temp >= min_hot:
                        errs.append(f"{zname}: passive trip {theader} ({temp}) >= hot ({min_hot})")

        cm_body = extract_named_block(zbody, "cooling-maps")
        if cm_body:
            maps = extract_top_children(cm_body)
            if not maps:
                errs.append(f"{zname}: empty cooling-maps block")
            for mname, mbody in maps:
                m_trip = re.search(r"trip\s*=\s*<&([A-Za-z_][A-Za-z0-9_]*)>\s*;", mbody)
                if not m_trip:
                    errs.append(f"{zname}/{mname}: missing trip phandle")
                elif m_trip.group(1) not in trips_by_label:
                    errs.append(f"{zname}/{mname}: trip <&{m_trip.group(1)}> is not a passive trip in {zname}")
                cdevs = re.findall(r"<&([A-Za-z_][A-Za-z0-9_]*)\b[^>]*>",
                                   (re.search(r"cooling-device\s*=\s*([^;]+);", mbody, re.S) or type("", (), {"group": lambda *_: ""})()).group(1))
                if not cdevs:
                    errs.append(f"{zname}/{mname}: missing cooling-device entries")
                for cdev_label in cdevs:
                    if cdev_label not in labeled:
                        errs.append(f"{zname}/{mname}: cooling-device references missing label &{cdev_label}")
                    else:
                        cdev_body = labeled[cdev_label][1]
                        if not re.search(r"#cooling-cells\s*=\s*<2>\s*;", cdev_body):
                            errs.append(f"{zname}/{mname}: cooling-device &{cdev_label} lacks #cooling-cells = <2>")
                        else:
                            mapped_count += 1

    if passive_count == 0:
        errs.append("thermal-zones defines 0 passive trips")
    if mapped_count == 0:
        errs.append("thermal-zones defines 0 valid cooling-maps")
    if passive_count > 0 and mapped_count > 0 and not any("thermal-zones" in e or "cooling-device" in e or "passive" in e for e in errs):
        notes.append(f"thermal-zones defines {passive_count} bounded passive trip(s) and {mapped_count} verified cooling-map binding(s)")

    return notes, errs


dtsi_raw = read_text(dtsi_path)
dts_raw = read_text(dts_path)
defconfig_raw = read_text(defconfig_path)
clk_raw = read_text(clk_path)

notes, errs = validate_thermal(dtsi_raw, dts_raw, defconfig_raw, clk_raw)
for n in notes:
    ok(n)
for e in errs:
    bad(e)

if run_neg_ctrl:
    # Neg-ctrl 1: cooling-maps referencing nonexistent cooling device must fail
    broken_cdev_dts = re.sub(
        r"cooling-device\s*=\s*<&gpu\b",
        "cooling-device = <&missing_cooling_dev",
        dts_raw,
        count=1,
    )
    _, neg1_errs = validate_thermal(dtsi_raw, broken_cdev_dts, defconfig_raw, clk_raw)
    if any("missing label &missing_cooling_dev" in e for e in neg1_errs):
        ok("neg-ctrl: missing cooling-device phandle rejected cleanly")
    else:
        bad(f"neg-ctrl: failed to reject missing cooling-device phandle (errs={neg1_errs})")

    # Neg-ctrl 2: passive trips and cooling-maps removed (hot-only) must fail
    hot_only_dts = re.sub(
        r"gpu-thermal\s*\{.*?\n\t\t\};",
        "gpu-thermal {\n\t\t\tpolling-delay-passive = <0>;\n\t\t\tpolling-delay = <0>;\n\t\t\tthermal-sensors = <&acpm_tmu 3>;\n\t\t\ttrips {\n\t\t\t\tgpu-hot {\n\t\t\t\t\ttemperature = <115000>;\n\t\t\t\t\thysteresis = <5000>;\n\t\t\t\t\ttype = \"hot\";\n\t\t\t\t};\n\t\t\t};\n\t\t};",
        dts_raw,
        count=1,
        flags=re.S,
    )
    _, neg2_errs = validate_thermal(dtsi_raw, hot_only_dts, defconfig_raw, clk_raw)
    if any("0 passive trips" in e for e in neg2_errs):
        ok("neg-ctrl: absent passive trips rejected cleanly")
    else:
        bad(f"neg-ctrl: failed to reject absent passive trips (errs={neg2_errs})")

print(f"Summary: {passes} passed, {fails} failed")
sys.exit(0 if fails == 0 else 1)
PYEOF
