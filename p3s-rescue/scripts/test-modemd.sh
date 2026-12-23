#!/bin/sh
# SPDX-License-Identifier: GPL-2.0
#
# Host-side unit tests for p3s-rescue/scripts/p3s-modemd and
# p3s-rescue/systemd/p3s-modem.service.

set -eu

SCRIPT_DIR=$(cd -- "$(dirname -- "$0")" && pwd)
DAEMON="${SCRIPT_DIR}/p3s-modemd"
UNIT="${SCRIPT_DIR}/../systemd/p3s-modem.service"

python3 - "$DAEMON" "$UNIT" <<'PYEOF'
import hashlib
import importlib.machinery
import importlib.util
import os
import struct
import sys
import tempfile

daemon_path, unit_path = sys.argv[1:3]
passes = 0
fails = 0


def check(name, cond, detail=""):
    global passes, fails
    if cond:
        passes += 1
        print(f"PASS: {name}")
    else:
        fails += 1
        print(f"FAIL: {name}" + (f" ({detail})" if detail else ""), file=sys.stderr)


loader = importlib.machinery.SourceFileLoader("p3s_modemd", daemon_path)
spec = importlib.util.spec_from_loader("p3s_modemd", loader)
mod = importlib.util.module_from_spec(spec)
loader.exec_module(mod)

# 1. Config & validation
check("validate_apn accepts internet", mod.validate_apn("internet") == "internet")
try:
    mod.validate_apn("bad apn")
    check("validate_apn rejects whitespace", False)
except ValueError:
    check("validate_apn rejects whitespace", True)
check("validate_ipv4 rejects 0.0.0.0", mod.validate_ipv4("0.0.0.0") is None)
check("validate_ipv4 accepts unicast", mod.validate_ipv4("192.0.2.10") == "192.0.2.10")

# 2. SIPC5 deframer (split reads + leading garbage resync)
f1 = mod.fmt_frame(1, 0x0D, 0x09, 2, 7, b"\x01\x02\x03")
f2 = mod.fmt_frame(1, 0x08, 0x03, 3, 8, b"abcde")
df = mod.SipcDeframer()
out = []
out += df.feed(b"\x00\xaa" + f1[:5])
out += df.feed(f1[5:] + f2[:3])
out += df.feed(f2[3:])
check("SipcDeframer reassembles split frames after resync", out == [f1, f2] and df.resyncs == 2, f"{len(out)} resyncs={df.resyncs}")

# 3. Payload encoders
lte_p = mod.lte_attach_payload(b"internet", 2, 1)
check("lte_attach_payload layout", len(lte_p) == 330 and lte_p[:3] == b"\x01\x01\x02" and lte_p[3:11] == b"internet" and lte_p[328] == 2)
def_p = mod.define_pdp_payload(1, 2, b"internet")
check("define_pdp_payload layout", len(def_p) == 142 and def_p[:3] == b"\x01\x01\x02" and def_p[3:11] == b"internet" and def_p[139] == 1)
act_p = mod.set_pdp_activate_payload(1, 1)
check("set_pdp_activate_payload layout", len(act_p) == 103 and act_p[:2] == b"\x01\x01")

# 4. Parsers
sv = mod.parse_serving(bytes([5, 2, 33]) + b"26203#" + struct.pack("<HH", 12, 345))
check("parse_serving LTE", sv["reg"] == 2 and sv["rat"] == 33 and sv["plmn"] == "26203" and sv["cid"] == 345)
ip_raw = bytes([1, 0x07, 0x20, 192, 0, 2, 10, 198, 51, 100, 1, 203, 0, 113, 2]) + bytes(10)
cfg = mod.parse_ip_cfg(ip_raw)
check("parse_ip_cfg IPv4+DNS", cfg and cfg["ip4"] == "192.0.2.10" and cfg["dns"] == ["198.51.100.1", "203.0.113.2"])
ip_v6_only = bytes([1, 0x40, 0x23]) + bytes(20)
cfg6 = mod.parse_ip_cfg(ip_v6_only)
check("parse_ip_cfg without v4 returns None ip4", cfg6 and cfg6["ip4"] is None and cfg6["dns"] == [])

# 5. RFS responder (FLL open/lseek/read/close, path traversal reject, NV write/read)
with tempfile.TemporaryDirectory() as td:
    nv_p = os.path.join(td, "nv_run.bin")
    init_nv = b"\x00" * 64
    with open(nv_p, "wb") as fh:
        fh.write(init_nv)
    fll = bytes(range(144))
    rfs = mod.RfsResponder(nv_p, fll, max_nv_size=64)

    def send_rfs(cmd, rid, body):
        raw = mod.rfs_link_frame(cmd, rid, body)
        return rfs.feed(raw[:7]) + rfs.feed(raw[7:])

    # Traversal reject
    bad_path = b"../etc/passwd\x00"
    rep = send_rfs(0x11, 1, struct.pack("<II", 0, len(bad_path)) + bad_path)
    fd_ret, err_ret = struct.unpack_from("<iI", rep[0], 10)
    check("RFS rejects path traversal", fd_ret == -1 and err_ret != 0)

    # FLL.bin open/lseek/read/close
    good_path = b"/efs/root/FLL.bin\x00"
    rep = send_rfs(0x11, 2, struct.pack("<II", 0, len(good_path)) + good_path)
    fd_ret, err_ret = struct.unpack_from("<iI", rep[0], 10)
    check("RFS opens FLL.bin", fd_ret == mod.FLL_FD and err_ret == 0 and rfs.fll_seen)
    rep = send_rfs(0x05, 3, struct.pack("<iiI", fd_ret, 10, os.SEEK_SET))
    _rc, pos, err_ret = struct.unpack_from("<IiI", rep[0], 10)
    check("RFS lseek FLL.bin", pos == 10 and err_ret == 0)
    rep = send_rfs(0x03, 4, struct.pack("<iI", fd_ret, 16))
    rlen, err_ret = struct.unpack_from("<II", rep[0], 10)
    check("RFS reads FLL.bin from seek offset", rlen == 16 and err_ret == 0 and rep[0][18:] == fll[10:26])
    rep = send_rfs(0x06, 5, struct.pack("<i", fd_ret))
    check("RFS closes FLL.bin", len(rep) == 1 and struct.unpack_from("<iI", rep[0], 10) == (0, 0))

    # NV write/read + out-of-bounds reject
    rep = send_rfs(0x02, 6, struct.pack("<II", 8, 4) + b"TEST")
    ok_b, off_b, len_b = struct.unpack_from("<BII", rep[0], 10)
    exp_nv = b"\x00" * 8 + b"TEST" + b"\x00" * 52
    exp_md5 = hashlib.md5(exp_nv + mod.SALT).hexdigest()
    got_md5 = open(nv_p + ".md5").read().strip()
    check("RFS NV_WRITE updates working copy and salted md5", (ok_b, off_b, len_b) == (1, 8, 4) and got_md5 == exp_md5)
    rep = send_rfs(0x01, 7, struct.pack("<II", 8, 4))
    ok_b, off_b, len_b = struct.unpack_from("<BII", rep[0], 10)
    check("RFS NV_READ returns written data", (ok_b, off_b, len_b) == (1, 8, 4) and rep[0][19:] == b"TEST")
    rep = send_rfs(0x02, 8, struct.pack("<II", 62, 4) + b"LONG")
    ok_b, _, _ = struct.unpack_from("<BII", rep[0], 10)
    check("RFS NV_WRITE rejects out-of-bounds", ok_b == 0)

# 6. Network command builders
nm_cmds = mod.build_nm_commands("p3s-modem", "rmnet0", "192.0.2.10", ["198.51.100.1", "203.0.113.2"], 700, 200)
check("build_nm_commands sets metric and dns-priority", "700" in nm_cmds[2] and "200" in nm_cmds[2] and "198.51.100.1,203.0.113.2" in nm_cmds[2])
ip_cmds = mod.build_ip_commands("rmnet0", "192.0.2.10", ["198.51.100.1"], 700)
check("build_ip_commands adds default and DNS /32 route", any("default" in c and "700" in c for c in ip_cmds) and any("198.51.100.1/32" in c for c in ip_cmds))

# 7. resolv.conf fallback
with tempfile.TemporaryDirectory() as td:
    rp = os.path.join(td, "resolv.conf")
    nc = mod.NetConfigurator(mod.load_config("/nonexistent"))
    nc.active_backend = "ip"
    open(rp, "w").write("# Generated by NetworkManager\n")
    wrote = nc.ensure_resolv_fallback(["198.51.100.1"], rp)
    check("resolv fallback writes when empty", wrote and "nameserver 198.51.100.1" in open(rp).read())
    cleared = nc.clear_resolv_fallback(rp)
    check("resolv fallback clears its own file", cleared and "nameserver" not in open(rp).read())
    open(rp, "w").write("# Generated by NetworkManager\nnameserver 192.0.2.1\n")
    wrote2 = nc.ensure_resolv_fallback(["198.51.100.1"], rp)
    cleared2 = nc.clear_resolv_fallback(rp)
    check("resolv fallback preserves existing nameserver", not wrote2 and not cleared2)
    sym = os.path.join(td, "resolv.link")
    os.symlink(rp, sym)
    check("resolv fallback ignores symlink", not nc.ensure_resolv_fallback(["198.51.100.1"], sym))

# 8. Dual-stack IP_CFG and MM1 helpers
import ipaddress as _ip
ds_raw = bytearray(160)
ds_raw[0] = 1
ds_raw[1:3] = struct.pack("<H", 0x2347)
ds_raw[3:7] = _ip.IPv4Address("192.0.2.10").packed
ds_raw[7:11] = _ip.IPv4Address("198.51.100.1").packed
ds_raw[11:15] = _ip.IPv4Address("203.0.113.2").packed
ds_raw[35:51] = _ip.IPv6Address("2001:db8::10").packed
ds_raw[99:115] = _ip.IPv6Address("2001:db8::53").packed
ds_raw[115:131] = _ip.IPv6Address("2001:db8::54").packed
ds_raw[152:154] = struct.pack("<H", 1420)
ds_cfg = mod.parse_ip_cfg(bytes(ds_raw))
check(
    "parse_ip_cfg dual-stack IPv4v6 + MTU",
    ds_cfg
    and ds_cfg["ip4"] == "192.0.2.10"
    and ds_cfg["ip6"] == "2001:db8::10"
    and ds_cfg["dns"] == ["198.51.100.1", "203.0.113.2"]
    and ds_cfg["dns6"] == ["2001:db8::53", "2001:db8::54"]
    and ds_cfg["mtu"] == 1420,
    str(ds_cfg),
)
b4 = mod.build_bearer_ip4_config(ds_cfg)
b6 = mod.build_bearer_ip6_config(ds_cfg)
b6_empty = mod.build_bearer_ip6_config(None)
check(
    "build_bearer_ip4/ip6_config static and empty method=0",
    b4["method"] == ("u", 2)
    and b4["address"] == ("s", "192.0.2.10")
    and b4["mtu"] == ("u", 1420)
    and b6["method"] == ("u", 2)
    and b6["address"] == ("s", "2001:db8::10")
    and b6["prefix"] == ("u", 128)
    and b6["gateway"] == ("s", "::")
    and b6["dns1"] == ("s", "2001:db8::53")
    and b6_empty == {"method": ("u", 0)},
)
check("parse_net_identity decodes operator", mod.parse_net_identity(b"\x00\xff\x01\x05\x01o2-de\x00\x00") == "o2-de")
ver = mod.parse_me_version(b"\x9f" + b"TESTSW".ljust(32, b"\x00") + b"REV0.5".ljust(32, b"\x00"))
check("parse_me_version extracts sw and hw", ver == {"sw": "TESTSW", "hw": "REV0.5"}, str(ver))
check("parse_icon_info extracts bars", mod.parse_icon_info(bytes([0xFF, 0, 0, 0, 0, 0, 0xFF, 0xFF, 0xFF, 0xFF, 4, 0])) == {"bars": 4})
lte_rssi = mod.parse_rssi_info(bytes([0x68, 0x63, 0x63, 0x07, 0x68]), 33)
gsm_rssi = mod.parse_rssi_info(bytes([0x4B, 0x13, 0x00, 0x63, 0x00]), 3)
check(
    "parse_rssi_info LTE and GSM",
    lte_rssi.get("rsrp_dbm") == -104 and lte_rssi.get("pct") == 47 and gsm_rssi.get("rssi_dbm") == -75 and gsm_rssi.get("pct") == 61,
    f"lte={lte_rssi} gsm={gsm_rssi}",
)
check(
    "MM RAT and REG mapping",
    mod.rat_to_mm_access_tech(33) == mod.MM_ACT_LTE
    and mod.rat_to_mm_access_tech(3, 1) == mod.MM_ACT_EDGE
    and mod.rat_to_mm_access_tech(3, 0) == mod.MM_ACT_GPRS
    and mod.reg_to_mm_3gpp_reg(2) == mod.MM_REG_HOME
    and mod.reg_to_mm_3gpp_reg(6) == mod.MM_REG_ROAMING
    and mod.reg_to_mm_3gpp_reg(7) == mod.MM_REG_SEARCHING,
)
check(
    "MM1 D-Bus ObjectManager path uses MM_PATH and defers expose_modem",
    "(MM_PATH, MM_ROOT_XML)" in open(daemon_path).read()
    and "if self.modem_exposed else {}" in open(daemon_path).read(),
)

# 8b. MM1 disabled-state clearing and bearer ip-type handling
class FakeMM:
    def __init__(self):
        self.active = True
        self.props = {}
        self.modem_state = 0
        self.calls = []
    def update_props(self, path, iface, updates):
        self.props.setdefault((path, iface), {}).update(updates)
    def set_modem_state(self, state, reason=0):
        self.modem_state = state
    def finish_call(self, inv, sig=None, val=None, error=None):
        self.calls.append((sig, val, error))

fake_td = tempfile.TemporaryDirectory()
fake_cfg = mod.load_config("/nonexistent-p3s-modem.env")
fake_cfg["runtime_dir"] = fake_td.name
dm = mod.ModemDaemon(fake_cfg, no_net=True, enable_mm_dbus=False)
dm.mm = FakeMM()
dm.sim_ch = 1
dm.serving = {"reg": 2, "rat": 33, "plmn": "26203"}
dm.operator_name = "TestNet"
dm.rssi_info = {"rsrp_dbm": -100, "rssi_dbm": -100, "pct": 56}
dm.user_disabled = True
dm._sync_mm_state()
m_props = dm.mm.props[(mod.MM_MODEM_PATH, "org.freedesktop.ModemManager1.Modem")]
g_props = dm.mm.props[(mod.MM_MODEM_PATH, "org.freedesktop.ModemManager1.Modem.Modem3gpp")]
s_props = dm.mm.props[(mod.MM_MODEM_PATH, "org.freedesktop.ModemManager1.Modem.Signal")]
check(
    "MM1 disabled clears ACT, signal, reg, operator",
    m_props["AccessTechnologies"] == ("u", mod.MM_ACT_UNKNOWN)
    and m_props["SignalQuality"] == ("(ub)", (0, False))
    and g_props["RegistrationState"] == ("u", mod.MM_REG_IDLE)
    and g_props["OperatorCode"] == ("s", "")
    and g_props["OperatorName"] == ("s", "")
    and s_props["Lte"] == ("a{sv}", {})
    and dm.mm.modem_state == mod.MM_STATE_DISABLED,
    f"m={m_props} g={g_props} s={s_props} st={dm.mm.modem_state}",
)
dm.user_disabled = False
dm._sync_mm_state()
m_props = dm.mm.props[(mod.MM_MODEM_PATH, "org.freedesktop.ModemManager1.Modem")]
g_props = dm.mm.props[(mod.MM_MODEM_PATH, "org.freedesktop.ModemManager1.Modem.Modem3gpp")]
s_props = dm.mm.props[(mod.MM_MODEM_PATH, "org.freedesktop.ModemManager1.Modem.Signal")]
check(
    "MM1 re-enabled restores ACT, signal, reg, operator",
    m_props["AccessTechnologies"] == ("u", mod.MM_ACT_LTE)
    and m_props["SignalQuality"] == ("(ub)", (56, True))
    and g_props["RegistrationState"] == ("u", mod.MM_REG_HOME)
    and g_props["OperatorCode"] == ("s", "26203")
    and g_props["OperatorName"] == ("s", "TestNet")
    and s_props["Lte"][1].get("rsrp") == ("d", -100.0)
    and dm.mm.modem_state == mod.MM_STATE_REGISTERED,
    f"m={m_props} g={g_props} s={s_props} st={dm.mm.modem_state}",
)
dm._handle_mm_cmd("create_bearer", {"properties": {"apn": "web.example", "ip-type": mod.MM_IP_FAMILY_IPV6}}, object())
check(
    "MM1 create_bearer honors apn and ip-type",
    dm.bearer_apn == "web.example" and dm.bearer_ip_type == mod.MM_IP_FAMILY_IPV6 and dm.bearer_created,
    f"apn={dm.bearer_apn} ip_type={dm.bearer_ip_type}",
)
class FakeInv:
    def get_interface_name(self):
        return "org.freedesktop.ModemManager1.Bearer"
dm.mm_manages_net = True
dm.user_disabled = False
dm.ip_cfg = {"ip4": "192.0.2.5", "ip6": "2001:db8::5", "dns": [], "dns6": [], "mtu": 1500}
dm._activate_pdp = lambda settle_s, apn=None, ip_type=None: True
dm._deactivate_pdp = lambda: None
dm.last_ip_seen = (None, None)
dm._handle_mm_cmd("connect", {}, FakeInv())
connect_err = dm.mm.calls[-1][2]
ip_after_connect = dm.last_ip_seen
dm._handle_mm_cmd("disconnect", {}, FakeInv())
disconnect_err = dm.mm.calls[-1][2]
check(
    "MM1 connect/disconnect tracks last_ip_seen to prevent spurious IP_CFG refresh",
    connect_err is None
    and disconnect_err is None
    and ip_after_connect == ("192.0.2.5", "2001:db8::5")
    and dm.last_ip_seen == (None, None),
    f"connect_err={connect_err} disconnect_err={disconnect_err} after_connect={ip_after_connect} after_disconnect={dm.last_ip_seen}",
)

# 8c. Bearer renewal / IP_CFG change propagation under NM and standalone modes
dm.mm_manages_net = True
dm.user_disabled = False
dm.serving = {"reg": 2, "rat": 33, "plmn": "26203"}
dm.ip_cfg = {"ip4": "192.0.2.5", "ip6": "2001:db8::5", "dns": ["198.51.100.1"], "dns6": ["2001:db8::53"], "mtu": 1500}
dm._activate_pdp = lambda settle_s, apn=None, ip_type=None: True
dm._handle_mm_cmd("connect", {}, FakeInv())
dm._activate_pdp = lambda settle_s, apn=None, ip_type=None: (_ for _ in ()).throw(AssertionError("unexpected direct _activate_pdp in NM mode"))
# IP change under NM drops bearer instead of leaving stale rmnet0 IPs
dm.ip_cfg = {"ip4": "192.0.2.99", "ip6": "2001:db8::99", "dns": ["198.51.100.1"], "dns6": ["2001:db8::53"], "mtu": 1500}
dm._process_bearer_events(10.0)
b_props = dm.mm.props[(mod.MM_BEARER_PATH, "org.freedesktop.ModemManager1.Bearer")]
check(
    "NM mode IP_CFG change drops bearer to REGISTERED with cleared IP configs",
    not dm.bearer_connected
    and dm.ip_cfg is None
    and dm.last_ip_seen == (None, None)
    and dm.mm.modem_state == mod.MM_STATE_REGISTERED
    and b_props["Connected"] == ("b", False)
    and b_props["Ip4Config"] == ("a{sv}", {"method": ("u", 0)})
    and b_props["Ip6Config"] == ("a{sv}", {"method": ("u", 0)}),
    f"conn={dm.bearer_connected} st={dm.mm.modem_state} b={b_props}",
)

# DNS-only change under NM also drops bearer
dm.ip_cfg = {"ip4": "192.0.2.5", "ip6": "2001:db8::5", "dns": ["198.51.100.1"], "dns6": ["2001:db8::53"], "mtu": 1500}
dm._activate_pdp = lambda settle_s, apn=None, ip_type=None: True
dm._handle_mm_cmd("connect", {}, FakeInv())
dm.ip_cfg = {"ip4": "192.0.2.5", "ip6": "2001:db8::5", "dns": ["198.51.100.2"], "dns6": ["2001:db8::53"], "mtu": 1500}
dm._process_bearer_events(11.0)
check(
    "NM mode DNS change drops bearer to REGISTERED",
    not dm.bearer_connected and dm.mm.modem_state == mod.MM_STATE_REGISTERED,
    f"conn={dm.bearer_connected} st={dm.mm.modem_state}",
)

# CALL_STATUS=3 while reg=1 under NM drops bearer to ENABLED without direct reactivate
dm.ip_cfg = {"ip4": "192.0.2.5", "ip6": "2001:db8::5", "dns": [], "dns6": [], "mtu": 1500}
dm._handle_mm_cmd("connect", {}, FakeInv())
dm._activate_pdp = lambda settle_s, apn=None, ip_type=None: (_ for _ in ()).throw(AssertionError("unexpected direct _activate_pdp in NM mode"))
dm.serving = {"reg": 1, "rat": 33, "plmn": "26203"}
dm.call_state = 3
dm._process_bearer_events(12.0)
check(
    "NM mode CALL_STATUS=3 while reg=1 drops bearer to ENABLED",
    not dm.bearer_connected and dm.mm.modem_state == mod.MM_STATE_ENABLED and dm.ip_cfg is None,
    f"conn={dm.bearer_connected} st={dm.mm.modem_state}",
)

# Mismatched cid IP_CFG frame is ignored
dm.ip_cfg = {"cid": 1, "ip4": "192.0.2.5", "ip6": None, "dns": [], "dns6": [], "mtu": 1500}
other_cid = bytes([2, 0x07, 0x20, 198, 51, 100, 99]) + bytes(20)
dm._handle_ipc_frame(1, mod.fmt_frame(1, 0x0D, 0x09, 2, 1, other_cid))
check("IP_CFG for mismatched cid is ignored", dm.ip_cfg["ip4"] == "192.0.2.5")

# Standalone mode still reactivates on CALL_STATUS=3 and reapplies network
dm.mm_manages_net = False
dm.serving = {"reg": 2, "rat": 33, "plmn": "26203"}
dm.bearer_connected = True
dm.last_ip_seen = dm._current_ip_pair()
dm.last_ip_extra = dm._current_ip_extra()
dm.call_state = 3
dm.next_reactivate = 0.0
dm.reactivate_attempts = 0
applied = []
dm._apply_network = lambda: applied.append(dm.ip_cfg["ip4"])
def fake_react(settle_s, apn=None, ip_type=None):
    dm.ip_cfg = {"ip4": "192.0.2.77", "ip6": None, "dns": [], "dns6": [], "mtu": 1500}
    dm.call_state = 1
    return True
dm._activate_pdp = fake_react
dm._process_bearer_events(20.0)
check(
    "standalone mode reactivates on CALL_STATUS=3 and applies new IP",
    dm.bearer_connected and applied == ["192.0.2.77"] and dm.last_ip_seen == ("192.0.2.77", None),
    f"conn={dm.bearer_connected} applied={applied} last={dm.last_ip_seen}",
)

# 8d. Transient CALL_STATUS=3->1 burst, non-sticky IPv4 fallback, DEFINE_PDP stale call_state, and _try_lte proto=6
dm.mm_manages_net = True
dm.user_disabled = False
dm.serving = {"reg": 2, "rat": 33, "plmn": "26203"}
dm.bearer_connected = True
dm.call_state = 1
dm.call_drop_seen = False
dm.ip_cfg = {"cid": 1, "ip4": "192.0.2.5", "ip6": "2001:db8::5", "dns": [], "dns6": [], "mtu": 1500}
dm.last_ip_seen = dm._current_ip_pair()
dm.last_ip_extra = dm._current_ip_extra()
dm._handle_ipc_frame(1, mod.fmt_frame(1, 0x0D, 0x10, 3, 10, bytes([1, 3]) + bytes(8)))
dm._handle_ipc_frame(1, mod.fmt_frame(1, 0x0D, 0x10, 3, 11, bytes([1, 1]) + bytes(8)))
dm._process_bearer_events(21.0)
check(
    "NM mode catches transient CALL_STATUS=3->1 burst and clears call_drop_seen",
    not dm.bearer_connected and not dm.call_drop_seen and dm.mm.modem_state == mod.MM_STATE_REGISTERED,
    f"conn={dm.bearer_connected} drop_seen={dm.call_drop_seen} st={dm.mm.modem_state}",
)

tx_log = []
orig_tx = dm.tx_ipc
orig_pump = dm.pump
def fake_tx(mc, sc, tp, payload=b"", wait_s=1.0):
    tx_log.append((mc, sc, tp, payload))
    if (mc, sc) == (0x0D, 0x01):
        # Simulate stale CALL_STATUS=3 arriving during DEFINE_PDP.
        dm.call_state = 3
    elif (mc, sc) == (0x0D, 0x04):
        proto_used = [p[2] for m, s, _t, p in tx_log if (m, s) == (0x0D, 0x01)][-1]
        if proto_used == 6:
            dm.call_state = 3
        else:
            dm.ip_cfg = {"cid": 1, "ip4": "192.0.2.88", "ip6": None, "dns": [], "dns6": [], "mtu": 1500}
            dm.call_state = 1
dm.tx_ipc = fake_tx
dm.pump = lambda _s, dispatch_mm=False: None
dm.bearer_ip_type = mod.MM_IP_FAMILY_IPV4V6
ok_fb = mod.ModemDaemon._activate_pdp(dm, settle_s=0.0, apn="internet", ip_type=mod.MM_IP_FAMILY_IPV4V6)
protos_tried = [p[2] for m, s, _t, p in tx_log if (m, s) == (0x0D, 0x01)]
check(
    "_activate_pdp fallback keeps IPV4V6 preference and ignores stale DEFINE_PDP call_state=3",
    ok_fb and protos_tried == [6, 2] and dm.bearer_ip_type == mod.MM_IP_FAMILY_IPV4V6,
    f"ok={ok_fb} protos={protos_tried} ip_type={dm.bearer_ip_type}",
)

tx_lte = []
dm.tx_ipc = lambda mc, sc, tp, payload=b"", wait_s=1.0: tx_lte.append((mc, sc, tp, payload))
dm.serving = {"reg": 2, "rat": 33, "plmn": "26203"}
dm._activate_pdp = lambda settle_s, apn=None, ip_type=None: True
ok_lte = dm._try_lte()
check(
    "_try_lte requests dual-stack IPv4v6 (proto=6)",
    ok_lte and tx_lte and tx_lte[0][:2] == (0x0D, 0x14) and tx_lte[0][3][2] == 6,
    f"ok={ok_lte} tx={[(m, s, p[2] if len(p) > 2 else None) for m, s, _t, p in tx_lte]}",
)

# 8e. MM1 CONNECTING/DISCONNECTING state preservation across unsolicited IPC frames
dm.mm_manages_net = True
dm.user_disabled = False
dm.bearer_connected = False
dm.serving = {"reg": 1, "rat": 33, "plmn": "26203"}
dm.ip_cfg = None
seen_states_conn = []
def fake_reg_during_connect(set_searching=True):
    seen_states_conn.append(("pre_reg", dm.mm.modem_state, set_searching))
    dm._handle_ipc_frame(1, mod.fmt_frame(1, 0x08, 0x03, 3, 12, bytes([5, 2, 33]) + b"26203#"))
    seen_states_conn.append(("post_serving", dm.mm.modem_state))
    dm._handle_ipc_frame(1, mod.fmt_frame(1, 0x07, 0x01, 3, 13, bytes([0xFF, 0, 0, 0, 0, 0, 0xFF, 0xFF, 0xFF, 0xFF, 4, 0])))
    seen_states_conn.append(("post_icon", dm.mm.modem_state))
    return True
orig_reg = dm._register_network
dm._register_network = fake_reg_during_connect
dm._activate_pdp = lambda settle_s, apn=None, ip_type=None: (
    setattr(dm, "ip_cfg", {"cid": 1, "ip4": "192.0.2.5", "ip6": None, "dns": [], "dns6": [], "mtu": 1500}),
    True,
)[1]
dm._handle_mm_cmd("connect", {}, FakeInv())
check(
    "MM1 connect keeps CONNECTING state across unsolicited SERVING/ICON frames",
    seen_states_conn == [
        ("pre_reg", mod.MM_STATE_CONNECTING, False),
        ("post_serving", mod.MM_STATE_CONNECTING),
        ("post_icon", mod.MM_STATE_CONNECTING),
    ] and dm.mm.modem_state == mod.MM_STATE_CONNECTED,
    f"seen={seen_states_conn} final={dm.mm.modem_state}",
)

seen_states_disc = []
def fake_deact():
    dm._handle_ipc_frame(1, mod.fmt_frame(1, 0x07, 0x01, 3, 14, bytes([0xFF, 0, 0, 0, 0, 0, 0xFF, 0xFF, 0xFF, 0xFF, 3, 0])))
    seen_states_disc.append(dm.mm.modem_state)
dm._deactivate_pdp = fake_deact
dm._handle_mm_cmd("disconnect", {}, FakeInv())
check(
    "MM1 disconnect keeps DISCONNECTING state across unsolicited ICON frames",
    seen_states_disc == [mod.MM_STATE_DISCONNECTING] and dm.mm.modem_state == mod.MM_STATE_REGISTERED,
    f"seen={seen_states_disc} final={dm.mm.modem_state}",
)

dm._activate_pdp = lambda settle_s, apn=None, ip_type=None: False
dm._handle_mm_cmd("connect", {}, FakeInv())
check(
    "MM1 failed connect restores REGISTERED state cleanly",
    dm.state == "registered" and dm.mm.modem_state == mod.MM_STATE_REGISTERED,
    f"state={dm.state} mm_state={dm.mm.modem_state}",
)

# 8f. MM1 scan (PLMN_LIST) waits for completion and maps s5123ap RAT bytes
dm.mm.GLib = type("_FakeGLib", (), {"Variant": staticmethod(lambda s, v: (s, v))})
dm.sim_ch = 1
dm.operator_name = "o2 - de"
dm.serving = {"reg": 2, "rat": 33, "plmn": "26203"}
dm.tx_ipc = lambda mc, sc, tp, payload=b"", wait_s=1.0: (
    dm._handle_ipc_frame(
        1,
        mod.fmt_frame(
            1,
            0x08,
            0x04,
            2,
            15,
            bytes([2])
            + bytes([3]) + b"26203#" + bytes([0x21, 0, 0])
            + bytes([2]) + b"26201#" + bytes([0x03, 0, 0]),
        ),
    )
    if (mc, sc) == (0x08, 0x04)
    else None
)
dm._handle_mm_cmd("scan", {}, FakeInv())
scan_sig, scan_val, scan_err = dm.mm.calls[-1]
scan_items = scan_val[0] if scan_sig == "(aa{sv})" and scan_val else []
check(
    "MM1 scan maps 0x21->LTE and 0x03->GPRS with operator name",
    scan_err is None
    and len(scan_items) == 2
    and scan_items[0]["operator-code"] == ("s", "26203")
    and scan_items[0]["operator-long"] == ("s", "o2 - de")
    and scan_items[0]["access-technology"] == ("u", mod.MM_ACT_LTE)
    and scan_items[0]["status"] == ("u", 2)
    and scan_items[1]["operator-code"] == ("s", "26201")
    and scan_items[1]["access-technology"] == ("u", mod.MM_ACT_GPRS)
    and scan_items[1]["status"] == ("u", 1),
    f"scan_sig={scan_sig} scan_val={scan_val} scan_err={scan_err}",
)

dm.cfg["scan_wait"] = 0.05
dm.tx_ipc = lambda mc, sc, tp, payload=b"", wait_s=1.0: None
dm._handle_mm_cmd("scan", {}, FakeInv())
_, _, timeout_err = dm.mm.calls[-1]
check(
    "MM1 scan returns Retry error on timeout",
    timeout_err is not None and "Retry" in timeout_err[0],
    f"timeout_err={timeout_err}",
)

dm._register_network = orig_reg
dm.tx_ipc = orig_tx
dm.pump = orig_pump
fake_td.cleanup()

# 9. systemd unit sanity
unit_text = open(unit_path).read()
check(
    "systemd unit declares Conflicts, Alias, and Restart=on-failure",
    "Conflicts=p3s-rfs-serve.service ModemManager.service" in unit_text
    and "Alias=dbus-org.freedesktop.ModemManager1.service" in unit_text
    and "After=local-fs.target dbus.service NetworkManager.service" in unit_text
    and "Restart=on-failure" in unit_text
    and "ExecStart=/usr/local/sbin/p3s-modemd" in unit_text
    and "WantedBy=multi-user.target" in unit_text,
)

print(f"Summary: {passes} passed, {fails} failed")
sys.exit(0 if fails == 0 else 1)
PYEOF
