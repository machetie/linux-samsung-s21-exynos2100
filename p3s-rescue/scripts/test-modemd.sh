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

# 8. systemd unit sanity
unit_text = open(unit_path).read()
check(
    "systemd unit declares Conflicts and Restart=on-failure",
    "Conflicts=p3s-rfs-serve.service" in unit_text
    and "Restart=on-failure" in unit_text
    and "ExecStart=/usr/local/sbin/p3s-modemd" in unit_text
    and "WantedBy=multi-user.target" in unit_text,
)

print(f"Summary: {passes} passed, {fails} failed")
sys.exit(0 if fails == 0 else 1)
PYEOF
