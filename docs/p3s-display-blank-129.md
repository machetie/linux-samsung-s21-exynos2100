# Display Gray After Idle Blank & Delayed Power-Key Wake (`p3s` / `mb011`, Issue #129)

## 1. Current `v83` Panel & DCS Command Path (Source Analysis)

1. **Why DPMS Off does not power off the panel on `v83`:**
   - Scanout runs on `/chosen/framebuffer` (`simple-framebuffer`) via `drivers/gpu/drm/sysfb/simpledrm.c:580-590,931-1003` (`DRM_SYSFB_CRTC_HELPER_FUNCS` in `drivers/gpu/drm/sysfb/drm_sysfb_helper.h:170-172` defines only `.mode_valid` and `.atomic_check` — no `.atomic_enable` or `.atomic_disable`). `drm_sysfb_plane_helper_atomic_disable()` (`drivers/gpu/drm/sysfb/drm_sysfb_modeset.c:373-405`) clears `sysfb->fb_addr` (`memset_io(dst_vmap, 0, ...)`) on plane disable.
   - `p3s-dpms-bl-sync` (`p3s-rescue/scripts/build-rootfs.sh:491-569`) polls `/sys/class/drm/card*-*/dpms` (`0.15 s`) and writes `4` (`!= "On"`) or `0` (`== "On"`) to `/sys/class/backlight/s6e3had-backlight/bl_power`.
   - `bl_power_store()` (`drivers/video/backlight/backlight.c:145-175`) invokes `exynos_dsim_bl_update_status()` (`drivers/video/backlight/exynos_dsim_bl.c:202-231`), which maps `backlight_is_blank(bd) || brightness <= 0` to `dbv = 0` (`:219-220`) and calls `exynos_dsim_bl_send_dbv()` (`:146-200`).
   - `exynos_dsim_bl_send_dbv()` waits for `exynos_dsim_bl_hw_ready()` (`DSIM_VERSION == 0x02060000`, Command Mode active, `WORDCLK_EN | ESCCLK_EN`), `exynos_dsim_bl_wait_blanking()` (`!FRM_PROCESSING`, lanes `STOPSTATE`, TX FIFOs empty), clears `ESCMODE_CMD_LPDT`, writes `DSIM_PAYLOAD` + `DSIM_PKTHDR` bracketed by `CMD_PKT_GO_EN`, and checks `FIFOCTRL` + `INTSRC`.

2. **Which DCS commands can be issued today vs. hardware capability:**
   - **Runnable from `v83` without kernel changes:** **Only DCS `0x51` (`MIPI_DCS_SET_DISPLAY_BRIGHTNESS`, 11-bit `[0x51, msb, lsb]`)** via `MIPI_DSI_DCS_LONG_WRITE` (`0x39`) (`exynos_dsim_bl.c:170-171`). There is no debugfs hook, no raw DCS sysfs/ioctl attribute (`:245-316`), and no `/dev/mem` (`CONFIG_DEVMEM` unset in `arch/arm64/configs/p3s_rescue_defconfig`). `exynos_dsim_bl_get_brightness()` (`:233-243`) returns cached `current_dbv` without reading hardware. **Sending DCS `0x28`/`0x29` or reading DCS registers is NOT possible from userspace/debugfs on `v83` and requires a kernel change.**
   - **`0x28` (Display Off) / `0x29` (Display On) path comparison (follow-up kernel work):** Uses the exact same DSIM0 TX path (`hw_ready`, blanking wait, `CMD_PKT_GO_EN`, `DSIM_PKTHDR`, `FIFOCTRL`/`INTSRC`), except using `MIPI_DSI_DCS_SHORT_WRITE` (`0x05`) directly in `DSIM_PKTHDR` (`0x0058`) with no `DSIM_PAYLOAD` write (`vendor:drivers/video/fbdev/exynos/dpu30/cal_2100/regs-dsim.h:224-230`, `dsim_reg.c:2419-2430`, `dsim_drv.c:673-674`; `vendor:panel-samsung-s6e3had.c:122,255,416`).
   - **DCS/Generic readback (`0x0A` RDDPM, `0x0D` RDDISPM, `0x52` RDDISBV; `0x53` WRCTRLD readback is `0x54` RDCTRLD per `s6e3had.c:2072-2114`):** Impossible on running `v83` without new code. At the DSIM0 register block (`0x19ec0000`, `0x300` span covers `DSIM_RXFIFO` `0x0060`, `FIFOCTRL_EMPTY_RX` `BIT(12)`, `INTSRC_RX_DATA_DONE` `BIT(18)`, `regs-dsim.h:191-198,235,246`), reads share `DSIM_PKTHDR` TX **with** BTA enabled (`DSIM_PKTHDR_BTA_TYPE(1)` = `BIT(24)`), `MIPI_DSI_SET_MAXIMUM_RETURN_PACKET_SIZE` (`0x37`), and `RXFIFO` reads (`vendor:dsim_drv.c:686-693,747-830`), carrying BTA timeout stall risk (`:781-790`) if the panel fails to turn around.

## 2. Diagnostic Plan on `v83` (`p3s-blank-diag.sh`)

- **Script:** `p3s-rescue/scripts/p3s-blank-diag.sh` (tests: `p3s-rescue/scripts/test-blank-diag.sh`).
- **Command:**
  ```bash
  ./p3s-rescue/scripts/p3s-blank-diag.sh --run 192.168.178.155
  ```
- **What it measures without modifying the kernel:**
  1. Verifies `boot_id`, `pstore`, connected DRM `dpms`, `/sys/class/backlight/s6e3had-backlight`, `/dev/fb0`, and Wayland output (`wlr-randr`), and documents runtime DCS interface availability (`write_0x51` only).
  2. **Phase A (blank without black fill):** saves `/dev/fb0`, runs `wlr-randr --off`, waits `--wait-secs` (default `2 s`), records `dpms`, `bl_power`, `brightness`, `actual_brightness`, `/dev/fb0` SHA-256 + non-zero byte count, battery `status`/`current_now`, then wakes (`wlr-randr --on`).
  3. **Phase B (black fill + blank):** zeros `/dev/fb0`, runs `wlr-randr --off`, waits `2 s`, records the same metrics, restores saved `/dev/fb0`, then wakes (`wlr-randr --on`). An `EXIT` trap guarantees `/dev/fb0` restore and display wake even on abort.
  4. **Phase C (`KEY_POWER` wake symptom):** samples `s2mps23-pwrkey` IRQ counts (`/proc/interrupts`) before/after plus the bounded `--journal-mins` window (`p3s-dpms-bl-sync`, `systemd-logind`, `keel`, `dmesg`).
- **What SSH cannot measure:** optical panel darkness (`v83` has no DCS readback, and `battery/current_now` under `status=Full` cannot prove dark current), and short runs examine historical journal rather than waiting >10 minutes.

## 3. Acceptance Criteria for `#129`

1. **Baseline diagnostic (completed on `v83`):** `p3s-blank-diag.sh --run` completed on `mb011` (`2026-12-10 06:08 UTC`, `boot_id` `6b117458`, comment `7576958464`): `BLANK_DIAG_OK MEASURED reason=fb0_retained_on_dpms_off_separated` (`Phase A fb0_nonzero=1526664`, `Phase B fb0_nonzero=0`, both `dpms=Off`, `bl_power=4`, `actual_brightness=0`). Because optical blackness cannot be verified over SSH and `current_now` under `status=Full` is invalid, the kernel `0x28`/`0x29` change is required.
2. **Kernel DCS `0x28`/`0x29` change (`drivers/video/backlight/exynos_dsim_bl.c`) & hardware acceptance:**
   - **Implementation:** On blank entry (`backlight_is_blank(bd) || brightness <= 0` when `!blanked`), `exynos_dsim_bl_update_status()` sends **DCS `0x28` (`MIPI_DCS_SET_DISPLAY_OFF`)** via `MIPI_DSI_DCS_SHORT_WRITE` (`0x05`, no `PAYLOAD`), sets `blanked = true`, and still sends `DCS 0x51 DBV 0`. On wake entry (`!want_blank && blanked`), it sends **DCS `0x29` (`MIPI_DCS_SET_DISPLAY_ON`)** via `0x05`, clears `blanked = false`, and still sends the requested DBV. Repeated updates without a blank/unblank edge do not re-emit `0x28`/`0x29`; DCS `0x10`/`0x11` (sleep-in/out) is never sent; TX errors log ratelimited, still attempt DBV, and always release `dsim_bl->lock`.
   - **Host verification:** `p3s-rescue/scripts/test-exynos-dsim-bl.sh` (`11/11 PASS`), arm64 `W=1` `exynos_dsim_bl.o` compile, and `checkpatch.pl --strict` (`0` errors/warnings/checks).
   - **Hardware acceptance (pending next supervisor-built kernel image + owner check):**
     1. Panel is **visibly black** (no gray glow) after idle blank and `KEY_POWER` blank, confirmed by the owner.
     2. Wake succeeds reliably across **20 blank/wake cycles after a `>10 min` blank** with `s2mps23-pwrkey` / touch IRQ counters, `dpms=On`, `bl_power=0`, `actual_brightness > 0`, `pstore` empty, and session usable.
     3. `#129` stays **OPEN** until the owner confirms.

## 4. `v85-dcs2829` Boot Image Package (`BOOT-READY`)

Built host-only from clean `main` `6f9293da4ccbdedf901034f4f0eda649bfc1352d` (PR `#131`) via throwaway worktree with `P3S_WLAN_FW_DIR` staged and packaged into `/home/gregor/phone-second-life-data/mb011/images/v85-dcs2829/` (Mode `700`/`600`, device untouched):

- **Status (`FLASH-REQUEST.txt`):** `BOOT-READY` (boot partition only; never touch `recovery`, `vbmeta`, `dtbo`, or `vendor_boot`).
- **Fallback:** `/home/gregor/phone-second-life-data/mb011/images/v83-panel-mm-fwdevlink/boot.img` (`sha256: f5c2452b5743bc1c7891e351b815d3f5501718873c4122d4de3ed714a1d762ce`; never use `v82` or `v63`/`v64`/`v65`/`v66`/`v69`/`v75`/`v76`/`v77`).
- **Artifacts:**
  - `boot.img` (`67108864` B): `20113ca3d93d4931e2ec62f92dbda0d01badcc37fd34cc57dea3c18ee24ad8bb`
  - `Image` (`24132096` B): `f3b7f534c8777be6c899446272c714a04094108b649bbc1153c3e3ae27a63a3d`
  - `exynos2100-p3s.dtb` (`33272` B): `595772c3123058f37e5e1df9c78861ee5f10dab7377a47c744633710dc2772a0`
  - `initramfs.cpio.gz` (`8865122` B): `ae1b930cfdab7e3ee2124d023f99e3cbb76c2403f4fc05cc4cdf2b1b202b3097`
  - `.config` (`133213` B): `eb68f1eea41acf1255baf3fb2c858f7f9167e073c6bed355bf9c35572e6e4b33`
- **Host Verification & Unpacked Proof:**
  - `p3s-rescue/scripts/verify.sh /tmp/p3s-v85-out`: **`385 passed, 0 failed`** (`exit 0`, `avbtool verify_image PASS`).
  - `p3s-rescue/scripts/test-simpledrm-panel.sh --outdir /tmp/p3s-v85-out`: **`ALL_TESTS_PASSED (5)`**.
  - `p3s-rescue/scripts/test-packaged-bootimg.sh --pkg-dir .../v85-dcs2829 --ref-dir .../v83-panel-mm-fwdevlink`: **`PKG_RESULT=PASS`** (`dtb_offset=0xd2a300`, `panel=71x158`, `uaif2=disabled`, `sound=disabled`, `subsys=samsung-p3s/samsung-p3s`, `BCM.samsung,p3s.hcd` + `brcmfmac4389-pcie.{bin,clm_blob,txt}` SHA-256 match local inputs, `262/262` ramdisk files and `20/20` `.ko` identical to `v83`, `cirrus=NONE`).
  - Unpacked `Image` (`sha256: f3b7f534c8777be6c899446272c714a04094108b649bbc1153c3e3ae27a63a3d`) contains `"Exynos DSIM0 DCS 0x51 + 0x28/0x29 backlight ready (dbv %u..%u, default %u, enable=%u)"` and `vmlinux` `exynos_dsim_bl_update_status` disassembly emits `mov w1, #0x2805` and `mov w1, #0x2905` calls to `exynos_dsim_bl_send_pkt`.

## 5. `p3s-blank-cycles.sh` Acceptance Harness & Thresholds

`p3s-rescue/scripts/p3s-blank-cycles.sh` (tested host-only via `p3s-rescue/scripts/test-blank-cycles.sh`) automates the multi-cycle blank/wake acceptance checks without touching physical hardware unless hardware is pressed separately:

- **Modes & Key Options (`--dry-run` default):**
  - `--run [USER@]HOST`: streams output continuously via `tee` to `--log FILE` (plus `/var/tmp/p3s-blank-cycles-<UTC>.log` on target) with `ServerAliveInterval=30`, keeping partial records durable if SSH drops. Restores awake display (`wlr-randr --output <out> --on`) on `EXIT`/`INT`/`TERM`/`HUP`.
  - `--cycles N` (`1..200`, default `20`), `--blank-secs N` (`1..900`, default `3`), and `--first-blank-secs N` (`0..3600`, default `0`; e.g., `--first-blank-secs 610 --cycles 20 --blank-secs 3` runs a `>600 s` blank followed by `20` short cycles).
  - `--wake` (default: `wlr-randr --output <out> --on`) or `--wake-power-key` (injects synthetic `KEY_POWER` `0x74` via temporary `/dev/uinput` device using `python3` as root).
  - `--wake-threshold-ms N` (default `3000` ms, range `100..60000`) and `--wake-poll-ms N` (default `6000` ms).
- **Per-Cycle & Post-Run Contracts:**
  - Records blank state (`dpms!=On`, `bl_power=4`, `actual_brightness=0`), wake state (`Enabled=yes`, `dpms=On`, `bl_power=0`, `actual_brightness>0`), millisecond latencies (`dpms_ms`, `br_ms`), `/usr/bin/keel` & `/usr/libexec/deck` liveness + unchanged PIDs, `s6sy761` touch IRQ (same source as `p3s-touch-accept.sh`) and `s2mps23-pwrkey` PMIC IRQ counts before/after wake, and new `exynos-dsim-backlight` `dmesg` lines (`DCS 0x28`/`0x29` warnings, `INTSRC` errors, FIFO timeouts).
  - Physical IRQ separation: zero touch IRQ delta is reported as `physical_touch=UNTESTED` (never `PASS` or `FAIL` alone); `--wake-power-key` reports `wake_source=synthetic_uinput_key_power` and `physical_pwrkey=UNTESTED_SYNTHETIC_UINPUT` unless a physical PMIC edge increments `s2mps23-pwrkey`.
  - Post-run checks: `boot_id` unchanged, `pstore` delta `0`, zero new `keel`/`deck` coredumps (`/var/lib/systemd/coredump` + `systemd-coredump` journal).
- **Single Result Marker & Exit Codes:**
  - `0`: `BLANK_CYCLES_RESULT=PASS` (or `DRY_RUN_OK`)
  - `1`: `BLANK_CYCLES_RESULT=FAIL` (`boot_id`, `pstore`, `coredump`, wake failure, `keel`/`deck` stopped, incomplete cycles, marker/SSH error)
  - `2`: invalid CLI usage
  - `3`: `BLANK_CYCLES_RESULT=SYNC_FAIL` (blanked `dpms`/`bl_power`/`DBV 0` not reached)
  - `4`: `BLANK_CYCLES_RESULT=SLOW_WAKE` (`dpms_ms` or `br_ms` exceeded `--wake-threshold-ms`)
  - `5`: `BLANK_CYCLES_RESULT=DCS_ERROR` (new `exynos-dsim-backlight` DCS warning/error/timeout in `dmesg`)

## 6. Source Trace: Delayed `KEY_POWER` Wake After Long Blank

Measured/traced end-to-end across kernel, systemd, `keel`, and `deck` sources:

1. **PMIC IRQ -> ACPM -> Kernel Input:** `exynos2100-p3s.dts:702-716` wires `s2mps23-keys` (`GIC_SPI 2 IRQ_TYPE_LEVEL_HIGH`, `wakeup-source`, `linux,code = <KEY_POWER>` `0x74`). `s2mps23_acpm_key_irq_thread()` (`drivers/input/keyboard/s2mps23_acpm_key.c:93-145`) clears VGPIO pending (`0x0290`, lines `79-85, 101`), checks `VGPIO_MONITOR_OFF` (`0x1704`, lines `103-105`), bulk-reads PMIC `INT1..7` via ACPM channel 2 (`exynos-acpm.c:39, 323-384`, `ACPM_POLL_TIMEOUT_US` `100 ms`), resolves simultaneous edges via `STATUS1` (`lines 116-134`), emits `EV_KEY` `KEY_POWER` + `pm_wakeup_event(..., 100)` (`lines 87-91, 132-142`).
2. **logind Suppression:** `/etc/systemd/logind.conf.d/10-p3s-ignore-power.conf` (`p3s-rescue/scripts/build-rootfs.sh:602-608`) sets `HandlePowerKey=ignore`, `HandlePowerKeyLongPress=ignore`, `IdleAction=ignore`; `PhoshScreenSaverManager` also takes a `"handle-power-key"` `"block"` inhibitor (`deck/src/screen-saver-manager.c:788-796`).
3. **`keel` Dispatch & Activity:** `handle_keyboard_key()` (`keel/src/keyboard.c:665-674`) calls `phoc_keyboard_handle_key()` -> `keyboard_execute_subscribed_binding()` (`keel/src/keyboard.c:292-309, 427-432`) -> `phoc_phosh_private_forward_keysym()` (`keel/src/phosh-private.c:940-974`), and emits `signals[ACTIVITY]` -> `on_keyboard_activity()` (`keel/src/seat.c:805-842, 1966-1976`) -> `phoc_desktop_notify_activity()` -> `wlr_idle_notifier_v1_notify_activity()` (`keel/src/desktop.c:1273-1281`).
4. **`deck` Power-Key & Unblank Chain:** `PhoshScreenSaverManager` binds `"XF86PowerOff"` (`deck/src/screen-saver-manager.c:883-894`; `deck/src/keyboard-events.c:158-164`) while `PhoshGnomeShellManager` ignores `gsd`'s `XF86PowerOff` grab (`deck/src/gnome-shell-manager.c:202-214`). In `on_power_button_pressed()` (`deck/src/screen-saver-manager.c:194-235`), pressing while `self->active == TRUE` hits line `212` (`"Press already unblanks since presence status changes due to key press so nothing to do here"`) and returns without calling `screen_saver_set_active(..., FALSE, ...)`; releasing while `self->active` is still `TRUE` hits line `223` and also returns. Meanwhile `on_presence_status_changed()` (`screen-saver-manager.c:571-579`) only handles `IDLE` (with `disable-lock-screen=true`, `lock-enabled=false`, `idle-delay=300` in `build-rootfs.sh:614-625`), so unblank relies on `ext_idle_notification_v1` `resumed` -> `org.gnome.Mutter.IdleMonitor` `WatchFired` (`deck/src/idle-manager.c:114-131`) -> `gnome-session` Presence `AVAILABLE` -> `gsd-power` -> `DisplayConfig` `PowerSaveMode=0` (`deck/src/monitor-manager.c:895-916, 1693-1703`) -> `phosh_monitor_set_power_save_mode(ON)` (`deck/src/monitor/monitor.c:622-642`) -> `zwlr_output_power_v1_set_mode(..., ON)`.
5. **`keel` Output Enable & Backlight Sync:** `phoc_output_handle_output_power_manager_set_mode()` (`keel/src/output.c:2086-2126`) commits `wlr_output_state_set_enabled(&pending, true)`, and `p3s-dpms-bl-sync` polls `/sys/class/drm/card*-*/dpms` every `0.15 s` (`p3s-rescue/scripts/build-rootfs.sh:502, 549-566`) to write `bl_power=0` -> `exynos_dsim_bl_update_status()` (`DCS 0x29` + `DCS 0x51`).

### Most Likely Delay Candidates & Read-Only SSH Checks

1. **Indirect `deck` + `IdleMonitor` -> `gsd-power` D-Bus Unblank Chain (`deck/src/screen-saver-manager.c:212-224`, `deck/src/idle-manager.c:114-131`):** `KEY_POWER` relies on `ext_idle_notification_v1` `resumed` -> `gnome-session` Presence -> `gsd-power` rather than calling `screen_saver_set_active(self, FALSE, ...)` directly; if no active `DBusWatch` is armed (`!watch->active`) or `gsd-power` / `gnome-session` stalls under idle, `on_power_button_pressed()` ignores the key.
   - *SSH check:* Compare physical `KEY_POWER` wake vs synthetic `p3s-blank-cycles.sh --run --wake-power-key` while watching user D-Bus/journal (`gdbus monitor --session --dest org.gnome.SessionManager` + `org.gnome.Mutter.IdleMonitor`) and `PowerSaveMode` on `org.gnome.Mutter.DisplayConfig`.
2. **ACPM VGPIO IRQ Delivery or Edge Coalescing Under Long Idle (`s2mps23_acpm_key.c:101-134`, `exynos-acpm.c:323-384`):** After extended idle, `GIC_SPI 2` / `VGPIO_MONITOR_OFF` (`0x1704`) can return early if `S2MPS23_IBI0_PMIC_M` is unset (`line 105`), bulk ACPM reads can block up to `ACPM_POLL_TIMEOUT_US` (`100 ms`), or fast press+release edges coalesce so `STATUS1` reads released (`lines 128-131`).
   - *SSH check:* Capture `grep s2mps23-pwrkey /proc/interrupts` and run `timeout 15 libinput debug-events` (via `sudo -n` SSH) right before and during a single physical press after a `>600 s` blank to see whether IRQ count advances and `KEY_POWER` reaches `libinput` immediately.
3. **`keel` `wlr_output_commit_state()` / `p3s-dpms-bl-sync` Wake Latency (`keel/src/output.c:2114-2125`, `build-rootfs.sh:502, 549-566`):** Enabling the output after long idle can block on `wlr_output_commit_state()`, layer-surface re-configure, or DSIM0 blanking-window/FIFO waits after the `0.15 s` `p3s-dpms-bl-sync` poll.
   - *SSH check:* Run `p3s-blank-cycles.sh --run --first-blank-secs 610 --cycles 20 --wake` and inspect `dpms_ms` vs `br_ms` on `cycle=0` vs `wlr-randr --on` (bypasses `KEY_POWER` and `gsd-power`) alongside `journalctl -u greetd --since '15 min ago'`.

## 7. `p3s-pwrkey-latency.sh` Passive Physical Power-Key Latency Observer

`p3s-rescue/scripts/p3s-pwrkey-latency.sh` (tested host-only via `p3s-rescue/scripts/test-pwrkey-latency.sh`) passively observes a real physical `KEY_POWER` press after a long blank without injecting synthetic events:

- **Supervisor Execution & Press Procedure:**
  1. Start the observer over SSH (`--dry-run` default):
     `p3s-rescue/scripts/p3s-pwrkey-latency.sh --run --blank-secs 660 --press-timeout-secs 120 192.168.178.155`
  2. The script verifies both `s2mps23-keys` evdev identity (`phys=s2mps23-keys/input0`, `bustype=0019`) and `s2mps23-acpm-keys` `/proc/interrupts` (`s2mps23-pwrkey`) linkage, blanks with `wlr-randr --off`, streams `# BLANK_HOLD remaining_s=...` heartbeats every `30 s` to `--log` and `/var/tmp/p3s-pwrkey-latency-<UTC>.log`, configures `EVIOCSCLOCKID(CLOCK_MONOTONIC)` on the evdev fd (refusing mixed-clock comparisons if unsupported), and prints `READY_FOR_PRESS:`.
  3. After `READY_FOR_PRESS:` appears, the physical button is pressed **once**.
  4. The observer records a bounded `/proc/interrupts` polling interval `[t_irq_lb_ns, t_irq_ub_ns]` with `irq_poll_uncertainty_ms` (never claiming an exact hardware IRQ instant from userspace polling), `t_input_event` (`CLOCK_MONOTONIC`), strictly identified `journalctl` event lines (`unidentified` otherwise), `t_dpms_on`, and `t_actual_brightness>0`, computes `irq_to_input_min_ms..max_ms`, `input_to_dpms_ms`, and `dpms_to_br_ms`, checks `boot_id`/`pstore`/coredumps, and restores awake display on every exit path (`EXIT`/`INT`/`TERM`/`HUP`).
- **Thresholds (all configurable, default `1500 ms`):** `--threshold-ms N`, `--irq-input-threshold-ms N`, `--input-dpms-threshold-ms N`, `--dpms-br-threshold-ms N` (`50..60000 ms`).
- **Markers, Exit Codes, and Mapping to Section 6 Delay Candidates:**
  - `0` (`PASS`): physical press verified across IRQ -> input -> `dpms=On` -> `actual_brightness>0` within thresholds.
  - `1` (`FAIL`): SSH/preflight/restore failure, `boot_id` drift, `pstore` growth, `keel`/`deck` stop/coredump, or missing/duplicate/malformed marker.
  - `2`: invalid CLI usage.
  - `3` (`NO_PRESS`, `status=UNTESTED`): neither `s2mps23-pwrkey` IRQ nor `KEY_POWER` evdev observed within `--press-timeout-secs` (without independent evidence of a press, always `NO_PRESS`/`UNTESTED`, never `IRQ_MISSING` and never `PASS`).
  - `4` (`IRQ_MISSING`): physical `KEY_POWER` evdev input was observed while `s2mps23-pwrkey` IRQ did not advance, on a verified evdev device and IRQ mapping -> points to **Section 6 Candidate 2 (PMIC/ACPM/VGPIO IRQ accounting/delivery)** (if device/IRQ mapping is unverified, classified `UNTESTED` instead).
  - `5` (`INPUT_LATE`): `s2mps23-pwrkey` IRQ incremented, but `KEY_POWER` evdev event was absent or `irq_to_input_min_ms > threshold` -> points to **Section 6 Candidate 2 (ACPM `INT1..7` / `STATUS1` polling latency in `s2mps23_acpm_key_irq_thread`)**.
  - `6` (`WAKE_LATE`): `KEY_POWER` evdev event arrived promptly, but `input_to_dpms_ms` or `dpms_to_br_ms` exceeded threshold or wake stayed incomplete -> high `input_to_dpms_ms` points to **Section 6 Candidate 1 (`deck` `on_power_button_pressed` -> `IdleMonitor` -> `gsd-power` -> `keel` `wlr_output_commit_state`)**, while high `dpms_to_br_ms` points to **Section 6 Candidate 3 (`p3s-dpms-bl-sync` / DSIM0 wake wait)**.
  - `7` (`UNTESTED`): unverified evdev/IRQ mapping, failed `EVIOCSCLOCKID(CLOCK_MONOTONIC)`, or unavailable monotonic timing.

## 8. `v90` Sleep-In/Wake Extended Register & S-Boot Audit (Yellow-Tint Drift Isolation, 2026-12-11)

Follow-up investigation on running `v90-slpin-default-129` (`352f6637c`, `off_mode=3`, `wake_reinit=1`, `mask_decon=0`, `boot_id=c3ac0d26-ac28-410d-9a86-3a0001496e5c`) to verify whether any panel DDIC or PMIC write-back drift occurs after `0x10` sleep-in -> `0x11`/`0x29` wake beyond the 50 `dcs_dump` slices:

1. **S-Boot `o3_had_default` Comparison (`/var/tmp/p3s/boot_lun_sdb.img`, `G998BXXSJHZC2`):**
   - Panel ID `0x04 = 9126e8` (`0xDA..0xDC`) selects `o3_had_default` (`0x2a0808`, ID threshold `0x009026e7`, init sequence `0x2a0af8..0x2a10f8`).
   - All S-Boot writable configuration parameters (`0x91`, `0x92@0x04=0x1c`, `0x95`, `0x96`, `0xB1@0x0d=0x19`, `0xB9`, `0xBD`, `0xC2`, `0xC5`, `0xC6`, `0xC7`, `0xDD..0xDF`, `0xED`, `0xF2`, `0xF4`) match the live `v90` awake panel state.
   - `s2dos05` PMIC (`i2c-0` `0-0060`, `vdd1`/`vdd2`/`tsp_io`/`tsp_avdd`/`vdd5`) is configured `regulator-always-on` in `arch/arm64/boot/dts/exynos/exynos2100-p3s.dts:408-453`; `exynos_dsim_bl.c` and `drivers/regulator/s2dos05-regulator.c` perform zero PMIC register changes across blank/wake (`regmap/0-0060/range` exposes `0-0`, `reg 0 = ff`).
2. **`wake_reinit=0` vs `wake_reinit=1` Drift Isolation (93 Extended DCS Spans + Extended Gamma/mDNIe):**
   - Temporarily setting `/sys/module/exynos_dsim_bl/parameters/wake_reinit=0` across one `0x10` -> `0x11` cycle (`S0` vs `NO_RI`) confirmed the pre-`751d32c76` (`v87`) register loss: 7 `replay=1` slices dropped (`err_fg_f4` `0xf4@0x2c`: `18->08`, `err_fg_ed` `0xed@0x01`: `4020->0100`, `chg_pump` `0xf4@0x0c`: `c056->8055`, `wacom_2` `0xb9@0x10`: `11->21`, `smooth_dim` `0xc2@0x0d`: `18->14`, `acl_set1` `0xc7@0x291`: `558101294d15->558067294d99`, `acl_set2` `0xc7@0x29f`: `01001f00->00000410`) alongside `self_diag` (`0x0F`: `c0->80`), while skipping `DSC 0x07`, `PPS 0x0A`, `0xC6`/`0xC7`, `0xDD..0xDF`, and `0xF7 0x0F`.
   - Restoring `wake_reinit=1` returned `50/50` `dcs_dump` parity and `100%` match across all 93 extended DCS spans (`0x04..0xFF`, plus `0xC6@0x40..0x3d0`, `0xC7@0xa0..0x280`, `0xB2@0x80..0xc0`), with zero unexpected deltas after DBV sweeps (`466 -> 150 -> 466`; `idle-dim=false`).
3. **10-Cycle Sleep-In/Wake Retest (`/var/tmp/p3s/v90-yellow-10x-20261211T040034Z.log`):**
   - Executed 10 consecutive cycles of `wlr-randr --off` (`15 s` sleep-in hold) -> synthetic `KEY_POWER` (`/dev/uinput`) wake on `v90` (`wake_reinit=1`, `off_mode=3`).
   - `10/10` cycles entered sleep-in (`0x0A=08`, `0x52=0000`, `bl_power=4`, `decon_te` frozen) and woke cleanly (`0x0A=9f`, `0x52=01d2`, `0x54=28`, `bl_power=0`, `actual_brightness=466`, `wlr=yes`).
   - `dcs_dump`: `rdiff=0` in `10/10` cycles (`50/50` in even cycles, `49/50` in odd cycles with only dynamic `self_diag 0x0F c0->80`); `1280/1280` `tx_journal` packets `ret=0`.
   - 93 extended spans: zero drift in gamma (`0xC6`, `0xC7`, `0xB2@0x27..0xc0`), mDNIe (`0xDD..0xDF`), AOR/VINT (`0xC2`, `0xC7`, `0xF4`), or timing registers across all 10 cycles; only expected dynamic fields varied (`0x0F`, `0x45` scan counter, `0xFB@+1` sensor `93->8c..92`, and `0xB2@+18`/`+26` pre-`0x27` 1-LSB status bytes `2f->2e`/`64->63`).
   - Framebuffer (`grim` PPM, `R>=200 & G>=200`) stayed `B/R=1.000`, `B/G=1.000` (`mean_RGB=253.15..253.32`) across `10/10` wakes.
4. **Local Build Check & Unprobed Boundaries:**
   - Host `p3s-rescue/scripts/test-exynos-dsim-bl.sh` passed `19/19`, and local `make ARCH=arm64 W=1 drivers/video/backlight/exynos_dsim_bl.o` compiled cleanly (`0` errors, `0` warnings).
   - Unprobed without kernel write hooks: S-Boot also unlocks `0xF1 0x5A 0x5A` alongside `0xF0`/`0xFC`, while `0xF1` reads `a5a50000` under `KEY1|KEY2|KEY3` and `0xB5`/`0xB6`/`0xB8`/`0xCA`/`0xCD` read `00*N`; additionally, `grim` measures DRM framebuffer pixels rather than physical OLED light emission. Because `0` DDIC write-back drift was isolated on `v90` (`352f6637c`), no kernel patch or new boot image (`v91`) is needed (`pstore=0`, `dmesg` DSIM/panel/PMIC errors `0`, `idle-delay=uint32 300`).

## 9. Alternating Wake Yellow Tint & Self-Diag `0x0F` Investigation (`#139`, 2026-12-11)

Follow-up on `v90-slpin-default-129` (`352f6637c`) after the owner reproduced yellowish-white output on every 2nd short `KEY_POWER` off/on (`2 s`) wake:

1. **20-Cycle Short `KEY_POWER` (`2 s`) Reproduction (`/var/tmp/p3s/repro139-20x-20261211T093923Z.log`):**
   - `20/20` consecutive `2 s` `KEY_POWER` blank/wake cycles completed (`tx=91` per cycle: `7` blank + `84` wake, `0` non-zero `ret`; `s2dos05` rails constant: `vdd1=1800000`, `vdd2=1800000`, `vdd5=3000000`).
   - Exact odd/even alternation: `10/10` `ODD` wakes (`C01, C03..C19`) landed on `0x0F=0xc0` (`dcs_dump 50/50 MATCH`); `10/10` `EVEN` wakes (`C02, C04..C20`) landed on `0x0F=0x80` (`dcs_dump 49/50`, only `self_diag 0x0f DIFF@0x00(c0!=80)`).
   - Zero other odd/even deltas across all `243` readable `0x00..0xFF` DCS registers (skipping action opcodes), extended `0xB2@0x10..0x30` (`1a01d201d20207012e008400f900`), `0xFB`, `0x54=28`, `0x56=02`, `decon_trig=0x00003061`, or `tx_journal` timing/FIFO/INTSRC sequences.
2. **Root-Cause Ablation Across `off_mode`, `wake_reinit`, and `mask_decon`:**
   - `off_mode=0` (`0x28`/`0x29`) and `off_mode=1` (`KEY1+0x28`/`0x29`): `0x0F` remained constant across `4/4` cycles (`0x80`), never toggling bit 6.
   - `off_mode=3` with `wake_reinit=0`: `0x0F` still toggled bit 6 on every `0x11` (`c0 -> 00 -> c0 -> 00` / `80 -> 40 -> 80 -> 40`).
   - `off_mode=3` with `mask_decon=1`: `0x0F` still toggled `c0 <-> 80` across `4/4` cycles (ruling out a DECON0 TE frame race during `0x11..0x29`).
   - `off_mode=2` (`KEY1` locked so `0x10` left `0x0A=0x9f`): `wake_on` `0x11` still toggled `0x0F` `c0 <-> 80`.
   - Conclusion: `s6e3had` flips `0x0F` bit 6 (`Functionality Detection`, `0x40`) on every `MIPI_DCS_EXIT_SLEEP_MODE` (`0x11`) when woken repeatedly without hardware `LCD_RESET`.
3. **Causal Test (`/var/tmp/p3s/causal139-20261211T101633Z.log`):**
   - `0x0F` (`MIPI_DCS_GET_DIAGNOSTIC_RESULT`) is a read-only DCS command (`replay=false`); `exynos-dsim-backlight` debugfs has no arbitrary DCS write path (`dcs_reg` issues `0x06` reads only).
   - Triggering guarded `off_mode=2` `wake_on()` (`0x11` re-sync on `0x0A=0x9f` via `bl_power=4->0`) after an even wake (`0x0F=0x80`) flipped live hardware `0x0F` back to `0xC0`.
   - `grim` framebuffer stats before (`0x0F=0x80`) and after (`0x0F=0xC0`) were byte-identical (`all 1440x3198 R=75.32 G=33.05 B=62.14 R/G=2.2791 B/G=1.8804`; `br150_n=563 R=252.58 G=252.58 B=252.58 R/G=1.0000 B/G=1.0000`), confirming `grim` reads pre-DDIC DRM memory and cannot observe hardware panel yellow tint. The next standard `off_mode=3` blank/wake toggled `0x0F` back `0xc0 -> 0x80` (`dcs_dump 49/50`).
4. **Fix Candidate & Build/Test Verification (`NEEDS_BOOT_IMAGE`):**
   - Updated `drivers/video/backlight/exynos_dsim_bl.c` (`wake_diag_retry=true` default, `exynos_dsim_bl_verify_wake_diag()`): after `exynos_dsim_bl_replay_slices()` (while `DECON0` TE remains masked and before `0x29` `SET_DISPLAY_ON`), reads `0x0F`; if `(diag.data[0] & 0xc0) != 0xc0`, issues one bounded `0x11` + `msleep(120)` + `exynos_dsim_bl_replay_slices()` retry and re-verifies `0x0F`.
   - Compiled `O=/tmp/p3s-kbuild-v90 ARCH=arm64 W=1 drivers/video/backlight/exynos_dsim_bl.o` (`46184` bytes, `0` errors, `0` warnings) and passed `p3s-rescue/scripts/test-exynos-dsim-bl.sh` (`21/21 PASS`, including 10-cycle odd/even `0x11` bit-6 toggle self-healing before `0x29` and zero-retry no-op when `0x0F == 0xC0`).
   - Because `CONFIG_BACKLIGHT_EXYNOS_DSIM=y` is built-in, a new `boot.img` (`v91`) + owner 10x short off/on verification is required (`NEEDS_BOOT_IMAGE`; not flashed in this run).
5. **OOT Module Build Recursion Note (`#137` follow-up):**
   - Passing `clean modules` with `-j4` via `p3s-oot-module-build.sh -O /tmp/p3s-kbuild-v90 -M /tmp/p3s-dpu-ro-out` triggers Linux 7.3 Kbuild `outputmakefile` (`Makefile:687-729`), which overwrote `/tmp/p3s-dpu-ro-out/Makefile` with a `309`-byte `export KBUILD_EXTMOD_OUTPUT` + `include .../Makefile` wrapper and created `source -> .`, causing `scripts/Makefile.build obj=.` to recurse infinitely (`684` procs). Using a `Kbuild` file (never `Makefile`) or avoiding combined `clean modules` in `-j4` prevents Kbuild from clobbering `obj-m`.

## 10. `v91` Flash, Soak2 & `C03` Triage (`#139`, 2026-12-11)

Verification results on flashed `v91` (`[V91_PACKAGE_139]`, `[V91_FLASH_RESULT_139]`, `[V91_SOAK_139_FAIL]`, `[V91_SOAK2_139]` in `/var/tmp/p3s/RESULT.txt`):

1. **Image & Boot State:**
   - Kernel: `7.3.0-p3s-rescue #1 SMP PREEMPT 1796984434 aarch64`, commit `a9b9a8adc2cec5e2a56c8e7345e902b173581458`, `boot_id=634e08e4-12dd-4b70-af6a-11c6e725a8ae`.
   - `boot.img` (`67108864` B, `/dev/sda13` boot partition only): SHA-256 `92deba12435f84fa81e78be57574f4d404d9967c00fc1fc09431a4ed3f639065` (`Image` `924c6c2e...`, `exynos2100-p3s.dtb` `595772c3...`, `initramfs.cpio.gz` `8f32c51f...`; rollback `/var/tmp/p3s/boot-v85-known-good.img` `20113ca3...`).
   - Parameters: `off_mode=3`, `wake_reinit=Y`, `wake_diag_retry=Y`, `pstore=0`, `dmesg_err=53` (early boot only, `0` new, `dsim_err=0`), `lsmod_p3s=0`, `git_clean=yes`.
2. **Post-Flash 20-Cycle Verification (`[V91_FLASH_RESULT_139]`, `/tmp/v91-step3.log`):**
   - `20/20` wakes (`odd=10, even=10`): `0x0F=c0` (`10/10` odd, `10/10` even), `dcs_dump=50/50 MATCH` across all `20/20` (`odd_vs_even_diff=0`, `tx_nonzero=0`).
   - `grim` (`rg>=230`, `n=1119..1126` after `BASELINE`): `R/G=1.0000`, `B/G=1.0000`, `yellow_flag=NO` (`0/20`).
3. **Initial 60x Short-Cycle Stop & `C03` Triage (`[V91_SOAK_139_FAIL]`, `/tmp/v91-soak2-triage.log`):**
   - `[V91_SOAK_139_FAIL]` stopped at `C03/60` (`odd=2, even=1`): `0x0F=c0` (`3/3`), `dcs_dump=50/50 MATCH` (`mismatches=0`), `tx_journal=7672` (`nonzero_ret=0`), `dmesg_new_err=0`, while `grim` jumped `n=1060..1064` -> `n=18949` (`R=247.93 G=246.67 B=239.04`, `R/G=1.0051`, `B/G=0.9691`, `yellow_flag=YES`).
   - Triage verdict (`CONTENT_IN_FRAME`, `/tmp/v91-soak2-triage.log`): reproduced `n != baseline` and `yellow_flag=YES` at ~1.2s post `wlr-randr --on`; full-frame `grim` PPMs showed `(0,0,0)` output for ~0.4–2.0s followed by transient `keel`/`deck` wake fade-in and dock/favorite-icon artwork (`y=2600..3199`, e.g. `rgb(255,239,76)` at `(748,2825)`, plus `y=0..399` top bar/card) before settling (`ALL=(75.32,33.05,62.14)`, `rg230 n=1147`, `R/G=1.0000`, `B/G=1.0000`), with `night-light-enabled=false`, `ScreenSaver.GetActive=false`, `0x0F=c0c0c0c0`.
4. **Content-Controlled 60x Short-Cycle Soak (`[V91_SOAK2_139]`, `/tmp/v91-soak2-step2.log`):**
   - Forced fullscreen neutral Gtk4 pattern (`rgb(245,245,245)`) on `wayland-0` (`1.2s` `wlr-randr --off` -> `--on`) and verified `n=657463` in `[650000..657875]` on all `60/60` cycles (`odd=30, even=30`).
   - `0x0F=c0`: odd `30/30`, even `30/30`.
   - `grim`: odd `R=245.00 G=245.00 B=245.00 R/G=1.0000 B/G=1.0000 yellow=0/30`; even `R=245.00 G=245.00 B=245.00 R/G=1.0000 B/G=1.0000 yellow=0/30`.
   - End checks: `dcs_dump=50/50 MATCH` (`mismatches=0`), `DMESG_NEW_LINES=0`, `DMESG_NEW_ERR=0`.
5. **6x 300s Idle-Blank Soak (`[V91_SOAK2_139]`, `/tmp/v91-soak2-idle*.log`):**
   - `6/6` cycles via `p3s-rescue/scripts/p3s-blank-cycles.sh --run --host rescue@localhost --cycles 1 --blank-secs 300`: `BLANK_CYCLES_RESULT=PASS` (`dpms_ms=81..88`, `br_ms=81..184`, `dcs_new_errs=0`; 1 initial attempt interrupted at `12:14` by external physical touch `+69` / pwrkey `+8`, post-wake `0x0F=c0`, `50/50 MATCH`).
   - Post-wake across all `6/6` cycles: `0x0F=c0c0c0c0` (`6/6`), `dcs_dump=50/50 MATCH` (`mismatches=0`), `real_drift=0`, `gamma_shift=0`, `tx_journal total=35122` (`ring_nonzero_ret=0`).
6. **Remaining Open Point (`verdict=PASS_PENDING_OWNER_VISUAL_CONFIRMATION`):**
   - Automated framebuffer (`grim`) and DDIC register checks are green, but `grim` cannot observe physical OLED emission. Issue `#139` remains **OPEN** until the owner visually confirms **10 neutral wakes on `v91`** (see `p3s-rescue/docs/owner-139-wake-check.md`).

---

## 11. DSIM0 FIFO Drain Timeout Fix Under Active Composition (`#151`, 2026-12-13)

1. **Observed failure (`#151`, `2026-12-13T17:16:13Z`):**
   - During a 180s on-screen UI + Panfrost GPU soak (`glmark2-es2-wayland` on `keel` `wayland-0`), a brightness write from `(sd-bright)` hit `-ETIMEDOUT` in `exynos-dsim-backlight`:
     `DSIM0 FIFO drain timeout (KEY1 ON, FIFOCTRL=0x00011107 INTSRC=0x23140000)`.
   - Register decode: `FIFOCTRL=0x00011107` shows `EMPTY_PL_SFR` (`BIT(8)`) = `1`, `EMPTY_PH_SFR` (`BIT(10)`) = `0`, and `BIT(16)` = `1` (payload drained, header still queued in `PH_SFR`), while `INTSRC=0x23140000` shows `PL_EMPTY` (`BIT(29)`) = `1` and `PH_EMPTY` (`BIT(28)`) = `0` (`0x03140000` are pre-existing sticky status bits not cleared by `EXYNOS_DSIM_INTSRC_CMD_MASK`). Subsequent `tx_journal` entries showed `fifo_pre=0x00005507`, proving the packet drained cleanly after the active frame finished.
2. **Root cause (`drivers/video/backlight/exynos_dsim_bl.c`):**
   - `exynos_dsim_bl_send_raw()` checked `exynos_dsim_bl_wait_blanking()` without masking `DECON0` HW TE trigger (`EXYNOS_DECON_TRIG_MASK`), allowing a TE-triggered `1440x3200` frame transfer to start between `wait_blanking()` and `PKTHDR` submission under active 60 Hz Wayland/GPU composition.
   - `EXYNOS_DSIM_BL_FIFO_TIMEOUT_US` was `10000` us (10 ms) — shorter than one 60 Hz frame interval (`16667` us) — and `readl_poll_timeout()` returned `-ETIMEDOUT` without re-sampling `FIFOCTRL` on the deadline boundary.
3. **Fix:**
   - Derived `EXYNOS_DSIM_BL_FIFO_TIMEOUT_US` from the 60 Hz frame period (`EXYNOS_DSIM_BL_FRAME_PERIOD_US = 16667`, timeout `2 * 16667 + 6666 = 40000` us > 2 frames).
   - Extracted shared `exynos_dsim_bl_wait_tx_empty()` helper (used by both `exynos_dsim_bl_send_raw()` and `exynos_dsim_bl_read_dcs_ofs_locked()`) that polls `EXYNOS_DSIM_FIFO_TX_EMPTY` and re-samples `FIFOCTRL` once on poll expiry so a late-but-clean deadline drain succeeds.
   - Masked `EXYNOS_DECON_TRIG_MASK` around `wait_blanking()` -> `PKTHDR` -> `wait_tx_empty()` in `exynos_dsim_bl_send_raw()` when `!dsim_bl->decon_held_masked`.
4. **Verification:**
   - Host unit tests (`p3s-rescue/scripts/test-exynos-dsim-bl.sh`, wired into `verify.sh`): `ALL_TESTS_PASSED (26)` (covering 18 ms `PH_SFR` drain > 1 frame, deadline boundary drain, genuine stuck FIFO `-ETIMEDOUT` + `tx_journal`, `DECON0` TE mask across `PKTHDR`, and 18 ms LP readback drain).


