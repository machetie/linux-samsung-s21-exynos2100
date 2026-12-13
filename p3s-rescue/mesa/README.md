# Mesa Mali-G78 (`0x9202`) Side-by-Side Debian Package for `p3s` (Issue #13)

The Samsung Galaxy S21 Ultra (`p3s`, Exynos 2100) has an Arm Mali-G78 MP14
GPU (Valhall gen2, JM) reporting `GPU_ID 0x9202` (`r0p1`) after `p3s-gpu-init --target 4`.

Debian 13 (`trixie`) ships `mesa 25.0.7-2+deb13u1`, whose `panfrost_model_list` in
`src/panfrost/lib/pan_props.c` includes Mali-G57 (`0x9091`, `0x9093`) and Valhall
`G610` (`0xa867`) plus `G78.xml` (`TBOx` perf counters), but omits `0x9202`.
Consequently stock Mesa falls back to `llvmpipe`.

## Files

- `mesa-25.0.7-panfrost-add-Mali-G78.patch`: ports the Mali-G78 model entry from
  `linux-o1s/patches/mesa/0001-panfrost-add-Mali-G78.patch` (`PAN_PROD_ID(9, 2, 2)`,
  Mesa 26.x `pan_model.c`) to Debian trixie's Mesa `25.0.7-2+deb13u1` (`pan_props.c`).
- `build-mesa-g78-deb.sh`: cross-builds Mesa `25.0.7-2+deb13u1` (Panfrost Gallium,
  GBM, EGL, GLES2, Wayland+X11, GLVND; `-Dllvm=disabled` to keep LLVM/llvmpipe out
  and leave `/usr/lib/aarch64-linux-gnu` untouched) inside a Debian `trixie`
  cross-build chroot and outputs `p3s-mesa-g78_25.0.7-2+deb13u1+g78.1_arm64.deb`
  installing into `/opt/mesa-g78`.

## Runtime Safety (Panfrost GLES2 Default With Automatic Pixman Fallback)

`p3s-rescue/scripts/build-rootfs.sh` installs `p3s-mesa-g78_*.deb` when present in
`p3s-rescue/mesa/debs/` (gitignored) and leaves `/etc/p3s-gpu-force-pixman`
unset by default so the compositor uses Panfrost `gles2` once `p3s-gpu-init --target 4`
registers `/dev/dri/renderD128` (#147). Set `P3S_FORCE_PIXMAN=1` at rootfs build
time to opt out persistently; `p3s-phosh-session` also retains automatic Pixman
fallback via `/run/p3s-gpu-force-pixman` or when `/dev/dri/renderD128` is absent.
