# Mali-G78 (`0x9202`) Userspace Wayland Analysis & Optional Phosh Opt-In (`p3s` / `mb011`)

## 1. Root Cause: `es2gears_wayland` SIGSEGV Under Headless `phoc` (Issue #13)

During `v47` userspace testing (`boot_id 0fae6dd0`, `p3s-gpu-accept PASS 9/9`,
`GL_RENDERER=Mali-G78 (Panfrost)`, fault delta `0`), `es2gears_wayland` exited
with signal 11 (`SIGSEGV`) and `es2_info` / separate clients without
`WAYLAND_DISPLAY` produced no score.

Inspection of the exact Debian `trixie` (`arm64`) sources and binaries proves
that **this is a Wayland client bug in `mesa-demos`, not a Mali-G78 / Panfrost
Mesa or kernel defect**:

1. **`es2gears_wayland` (`mesa-demos 9.0.0-2+b2`) NULL pointer dereference in `seat_capabilities`:**
   - `eglut.c:209` runs `_eglutNativeInitDisplay()` **before** `eglGetDisplay()`
     (`eglut.c:210`) or `eglInitialize()` (`eglut.c:212`), so Mesa/Panfrost is
     never reached before the crash.
   - `eglut_wayland.c:250` binds `wl_seat` (version 4) and attaches `seat_listener`.
   - `phoc 0.46.0` (`src/seat.c:768-787`, `seat_update_capabilities`) under
     `WLR_BACKENDS=headless` has no `libinput` keyboard device (`seat_has_keyboard() == FALSE`),
     so it calls `wlr_seat_set_capabilities(self->seat, 0)` (`caps = 0`).
   - In `eglut_wayland.c:222-225`:
     ```c
     } else if (!(caps & WL_SEAT_CAPABILITY_KEYBOARD)) {
        wl_keyboard_destroy(d->seat.keyboard);
        d->seat.keyboard = NULL;
     }
     ```
     `d->seat.keyboard` is still `NULL` (from `static struct display display = {0, };`).
     Disassembly of `es2gears_wayland.aarch64-linux-gnu` confirms:
     `0x4c40: tbz w2, #1, 4ca8` -> `0x4ca8: ldr x0, [x0, #32]` ->
     `0x4cac: bl wl_proxy_destroy@plt`.
   - `libwayland-client` (`wayland 1.23.1`, `src/wayland-client.c:615-617`)
     immediately dereferences `proxy->display` in `wl_proxy_destroy(NULL)`,
     triggering `SIGSEGV` (signal 11) during `wayland_roundtrip()`.
   - By contrast, `glmark2-es2-wayland` (`glmark2 2023.01+dfsg-2`,
     `src/native-state-wayland.cpp:421`) guards `&& that->display_->keyboard`
     before calling `wl_keyboard_destroy()`, and normal DRM+libinput Phosh has
     `gpio-keys` so `WL_SEAT_CAPABILITY_KEYBOARD` is advertised.

2. **`es2_info` and missing `WAYLAND_DISPLAY`:**
   - `es2_info` (`mesa-demos-9.0.0/src/egl/opengles1/es1_info.c:274`) is X11-only
     (`XOpenDisplay(dpyName)`), which fails when `phoc.ini` sets `xwayland = false`.
   - Launching any Wayland client from a separate shell outside `phoc -E "..."`
     requires both `XDG_RUNTIME_DIR="$WL_TMP"` and `WAYLAND_DISPLAY=wayland-0`,
     otherwise `wl_display_connect(NULL)` fails.

3. **Comparison against Android / `linux-o1s` reference:**
   - Kernel (`drivers/gpu/drm/panfrost/panfrost_gpu.c` + `exynos2100-p3s.dts`):
     `GPU_ID 0x9202`, `dma-coherent`, `COHERENCY_ACE_LITE` (matching vendor kbase
     DT `system-coherency = <0>` and `linux-o1s` patches `0004`/`0009`/`0010`),
     verified fault-free (`0` delta) in `p3s-gpu-accept`.
   - Mesa (`p3s-rescue/mesa/mesa-25.0.7-panfrost-add-Mali-G78.patch`): adds
     `MODEL(0x9202, 0, "G78", "TBOx", HAS_ANISO, 16384, {})` in `pan_props.c`
     with `-Dplatforms=wayland,x11`, `-Degl=enabled`, `-Dgbm=enabled`,
     `-Dgles2=enabled`, `-Dglvnd=enabled`, `-Dllvm=disabled` under `/opt/mesa-g78`.

## 2. Offline `glmark2-es2-wayland` Package & Headless Measurement Sequence

When the target rootfs lacks `glmark2-es2-wayland` (or offline apt access),
install the verified Debian `trixie` (`arm64`/`all`) packages from the `v48`
package directory (`glmark2-data_2023.01+dfsg-2_all.deb` and
`glmark2-es2-wayland_2023.01+dfsg-2_arm64.deb`; all remaining shared-library
dependencies are already present in the `p3s-root` image):

```sh
dpkg -i /tmp/glmark2-data_2023.01+dfsg-2_all.deb /tmp/glmark2-es2-wayland_2023.01+dfsg-2_arm64.deb
```

Run isolated headless `phoc` + `glmark2-es2-wayland` with explicit
`WAYLAND_DISPLAY=wayland-0` and `MESA_DEBUG` (leaving the active Pixman Phosh
session on `/run/user/1000` untouched):

```sh
touch /etc/p3s-gpu-force-pixman
p3s-gpu-init --target 4
WL_TMP=$(mktemp -d /tmp/p3s-wl-g78.XXXXXX)
chmod 0700 "$WL_TMP"
printf "[core]\nxwayland = false\n" > "$WL_TMP/phoc.ini"

env -u LIBGL_ALWAYS_SOFTWARE -u WLR_RENDERER -u GSK_RENDERER \
  XDG_RUNTIME_DIR="$WL_TMP" \
  WLR_BACKENDS=headless WLR_HEADLESS_OUTPUTS=1 \
  WLR_RENDERER=gles2 WLR_RENDER_DRM_DEVICE=/dev/dri/renderD128 \
  PAN_MESA_DEBUG=noafbc \
  MESA_DEBUG=context,incomplete_tex,incomplete_fbo \
  EGL_LOG_LEVEL=debug \
  LD_LIBRARY_PATH=/opt/mesa-g78/lib/aarch64-linux-gnu \
  LIBGL_DRIVERS_PATH=/opt/mesa-g78/lib/aarch64-linux-gnu/dri \
  GBM_BACKENDS_PATH=/opt/mesa-g78/lib/aarch64-linux-gnu/gbm \
  __EGL_VENDOR_LIBRARY_FILENAMES=/opt/mesa-g78/share/glvnd/egl_vendor.d/50_mesa.json \
  phoc -C "$WL_TMP/phoc.ini" >"$WL_TMP/phoc.log" 2>&1 &
PHOC_PID=$!

for _i in $(seq 1 50); do [ -S "$WL_TMP/wayland-0" ] && break; sleep 0.1; done

env -u LIBGL_ALWAYS_SOFTWARE -u WLR_RENDERER -u GSK_RENDERER \
  XDG_RUNTIME_DIR="$WL_TMP" \
  WAYLAND_DISPLAY=wayland-0 \
  PAN_MESA_DEBUG=noafbc \
  MESA_DEBUG=context,incomplete_tex,incomplete_fbo \
  EGL_LOG_LEVEL=debug \
  LD_LIBRARY_PATH=/opt/mesa-g78/lib/aarch64-linux-gnu \
  LIBGL_DRIVERS_PATH=/opt/mesa-g78/lib/aarch64-linux-gnu/dri \
  GBM_BACKENDS_PATH=/opt/mesa-g78/lib/aarch64-linux-gnu/gbm \
  __EGL_VENDOR_LIBRARY_FILENAMES=/opt/mesa-g78/share/glvnd/egl_vendor.d/50_mesa.json \
  timeout 30 glmark2-es2-wayland -b shading:duration=2.0 -b build:duration=2.0

# Optional forensic backtrace if gdb/coredumpctl is present on device:
if command -v gdb >/dev/null 2>&1; then
  env -u LIBGL_ALWAYS_SOFTWARE -u WLR_RENDERER -u GSK_RENDERER \
    XDG_RUNTIME_DIR="$WL_TMP" WAYLAND_DISPLAY=wayland-0 \
    LD_LIBRARY_PATH=/opt/mesa-g78/lib/aarch64-linux-gnu \
    LIBGL_DRIVERS_PATH=/opt/mesa-g78/lib/aarch64-linux-gnu/dri \
    GBM_BACKENDS_PATH=/opt/mesa-g78/lib/aarch64-linux-gnu/gbm \
    __EGL_VENDOR_LIBRARY_FILENAMES=/opt/mesa-g78/share/glvnd/egl_vendor.d/50_mesa.json \
    gdb -batch -ex "run" -ex "bt" --args es2gears_wayland || true
elif command -v coredumpctl >/dev/null 2>&1; then
  coredumpctl info es2gears_wayland || true
fi

kill "$PHOC_PID" 2>/dev/null || true
wait "$PHOC_PID" 2>/dev/null || true
rm -rf "$WL_TMP"
```

## 3. Phosh/Keel Mali-G78 Default & Pixman Recovery Switch (#147)

Fresh rootfs builds from `p3s-rescue/scripts/build-rootfs.sh` do **not** write
`/etc/p3s-gpu-force-pixman` by default (set `P3S_FORCE_PIXMAN=1` at build time
to opt out). Once `p3s-gpu-init --target 4` registers `/dev/dri/renderD128`,
`/usr/local/bin/p3s-phosh-session` probes Mali-G78 via `/opt/mesa-g78` and
launches the compositor with `WLR_RENDERER=gles2` and
`WLR_RENDER_DRM_DEVICE=/dev/dri/renderD128` (verified over a 15-minute UI +
`glmark2-es2-wayland` soak in `#147`).

1. Ensure `/usr/local/bin/p3s-phosh-session` on the device includes the
   `/opt/mesa-g78` library/vendor export block (present in `build-rootfs.sh`
   from commit `5b5816b30` / `10e92736a` onward; an earlier `v21` rootfs
   wrapper without `/opt/mesa-g78` would probe system Mesa, detect `llvmpipe`,
   and fall back to Pixman).
2. On devices provisioned with an older rootfs that still carries
   `/etc/p3s-gpu-force-pixman`, activate GPU stage 4 and remove the flag:
   ```sh
   p3s-gpu-init --target 4
   rm -f /etc/p3s-gpu-force-pixman /run/p3s-gpu-force-pixman
   systemctl restart greetd
   ```
3. **Automatic Pixman fallback:** `p3s-phosh-session` automatically falls back
   to Pixman whenever `/dev/dri/renderD128` is absent (such as on reboot before
   `p3s-gpu-init --target 4`), `dmesg` contains GPU faults, or the EGL probe
   does not return `Panfrost`/`Mali`. If the session exits non-zero or logs
   a GPU fault, `p3s-phosh-session` arms `/run/p3s-gpu-force-pixman`.
4. **Manual recovery / persistent Pixman opt-out:**
   ```sh
   touch /etc/p3s-gpu-force-pixman
   rm -f /run/p3s-gpu-force-pixman
   systemctl restart greetd
   ```

## 4. Packaged Omnipha (`/usr` `.deb`) Deploy, Acceptance & Headless E2E Scripts (#70)

All host-side Omnipha `.deb` lifecycle helpers live under `p3s-rescue/scripts/`:

- **Check/rebuild `.deb` packages (`omnipha/{deck,keel,rudder}` -> `omnipha-debs-vN`):**
  ```sh
  p3s-rescue/scripts/build-omnipha-debs.sh [--check-only] [--debs-root PATH] [--headless-e2e]
  ```
  Pass `--headless-e2e` (default off) to run the packaged headless E2E check against the staged `.deb`s before `BUILD_READY` is emitted.
- **Packaged headless Wayland E2E harness (no device access, runs in `omnipha-chroot`):**
  ```sh
  p3s-rescue/scripts/test-omnipha-headless-e2e.sh --debs-dir /home/gregor/phone-second-life-data/mb011/build/omnipha-debs-v16 --cycles 7
  ```
  Runs Phase A (0-output `rudder` startup -> `SetVisible(true)` -> output enable -> `Visible=true`) and Phase B (`N`-cycle simultaneous 2-output off/on with `SetVisible(true)` at 0 outputs), failing non-zero on any `CRITICAL`, `Broken pipe`, `configures pending`, `error in client communication`, process death, or failed visibility toggle.
- **Deploy `.deb`s over SSH with automatic rollback + integrated acceptance:**
  ```sh
  p3s-rescue/scripts/deploy-omnipha-debs.sh --debs-dir PATH --host 192.168.178.155 [--dry-run] [--no-accept]
  ```
- **Standalone post-deploy live device acceptance (9 checks):**
  ```sh
  p3s-rescue/scripts/p3s-omnipha-accept.sh [--out-dir PATH] rescue@192.168.178.155
  ```
- **Idempotent check -> build -> deploy -> accept wrapper & optional timer:**
  ```sh
  p3s-rescue/scripts/p3s-omnipha-sync.sh [--dry-run] [--target 192.168.178.155]
  p3s-rescue/scripts/install-omnipha-sync-timer.sh [--dry-run] [--uninstall]
  ```
