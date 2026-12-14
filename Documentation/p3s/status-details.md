# Detailed hardware evidence (Galaxy S21 Ultra 5G, `p3s`)

[⬅ Back to device status](STATUS.md)

![Kernel](https://img.shields.io/badge/Linux-7.3-FCC624?logo=linux&logoColor=black)
![SoC](https://img.shields.io/badge/SoC-Exynos%202100-1428A0?logo=samsung&logoColor=white)
![Model](https://img.shields.io/badge/model-SM--G998B-0091BD)
![Status](https://img.shields.io/badge/status-experimental-orange)

**Status: experimental, not a finished phone OS or an installation image.** Nothing here has been submitted to or accepted by upstream Linux.

All rows below were measured on **one Galaxy S21 Ultra 5G SM-G998B (`p3s`)** running Debian trixie arm64 with the Omnipha `deck`/`keel`/`rudder` shell. They do not establish support for other units, hardware revisions or models. Kernel release on every tested image: `7.3.0-p3s-rescue`. The deployed kernel as of 2026-12-13 is **v98**, built from `8cf468f9b` and flashed to `boot` only with readback confirmed; its change was squash-merged to `main` as [`3f3b70dc6`](https://github.com/omnipha/linux-samsung-s21-exynos2100/commit/3f3b70dc666950e2c08d5f7280027868ca9b303f) (PR [#152](https://github.com/omnipha/linux-samsung-s21-exynos2100/pull/152)). The `fix/suspend-148` branch is **not** on `main` (see the suspend row under [Boot, storage, power](#boot-storage-power)).

Legend: 🟢 tested on hardware · 🟡 partial or opt-in · 🔴 not working · ⚪ untested

## Boot, storage, power

| Component | Status | Measured | Evidence |
|---|---|---|---|
| Boot into Debian | 🟢 | Boots `main`-based kernels to `greetd`/Phosh from `userdata`; 3 consecutive warm boots passed (kernel `c9fa47a51`, 2026-12-07). Cold boot and other units not measured. | [#47](https://github.com/omnipha/linux-samsung-s21-exynos2100/issues/47), [#50](https://github.com/omnipha/linux-samsung-s21-exynos2100/issues/50) |
| USB-C rescue and SSH | 🟢 | `18d1:4ee2` gadget, NCM and RNDIS, key-only SSH for `root`/`rescue`, `sudo -n`. USB role switch and charging behaviour not measured. | [#47](https://github.com/omnipha/linux-samsung-s21-exynos2100/issues/47) |
| UFS | 🟢 | `sda` read/write, boot LUNs `sdb`–`sde` read-only; 3× 6 GiB parallel write+readback passed, persistence checked across a reboot. | [#48](https://github.com/omnipha/linux-samsung-s21-exynos2100/issues/48) |
| Battery, charger | 🟢 | `max170xx_battery`: 100 % (Full), 4.38 V, 29.7 mA, 29.6 °C, health Good; `max77705-charger online=1`; `upower` 100 % (re-measured 2026-12-14). Unplugged behaviour not measured. | [#59](https://github.com/omnipha/linux-samsung-s21-exynos2100/issues/59) |
| Power key | 🟢 | `KEY_POWER` via S2MPS23 ACPM PMIC, `event1`; physical press wakes from blank after long idle measured 2026-12-13. | [#62](https://github.com/omnipha/linux-samsung-s21-exynos2100/issues/62), [#129](https://github.com/omnipha/linux-samsung-s21-exynos2100/issues/129) |
| Volume keys | ⚪ | `gpio-keys` (`gpa0-4` `KEY_VOLUMEDOWN` 114, `gpa0-3` `KEY_VOLUMEUP` 115) registered as `input2`/`event2`; `/proc/interrupts` shows IRQ 96 and 97 at 0 on boot (2026-12-14). Physical key press not tested. | |
| RTC | 🟡 | `rtc0` (`s2mps23-acpm`), `hctosys`; warm reboot drift 0 s and −1 s on v93 (`750708c87`), 0 s drift vs system UTC on v98 (2026-12-14). **Cold start (power off) persistence not tested.** RTC alarm wake exists only on the unmerged `fix/suspend-148` branch. | [#143](https://github.com/omnipha/linux-samsung-s21-exynos2100/issues/143) |
| Thermal | 🟡 | Four ACPM zones (`big`, `mid`, `little`, `gpu`) on v94 (`99d3f3855`): 43–45 °C idle, 48–49 °C after 8 s load; live on v98 (2026-12-14): 48–50 °C (`big`/`mid` 49, `little` 50, `gpu` 48 °C). **Cooling trips and throttling not verified**; ISP/NPU/CP zones not wired. | [#141](https://github.com/omnipha/linux-samsung-s21-exynos2100/issues/141) |
| Suspend | 🔴 | Not supported. `pm_test=freezer` passes on v97; `devices`, `platform` and real `freeze` fail with `-EIO` (`brcmf_pcie_pm_enter_D3` timeout). Deferred by the owner; userspace suspend stays masked. Suspend tests left touch and `dmesg` degraded until reboot. | [#148](https://github.com/omnipha/linux-samsung-s21-exynos2100/issues/148) |

## Display, input, graphics

| Component | Status | Measured | Evidence |
|---|---|---|---|
| Panel (simpledrm) | 🟢 | 1440×3200 @ 60.000 Hz, physical size 71×158 mm via DT (fixed from 381×846 mm); `keel` (`0.59.0-1omnipha11`) composites `deck` (`0.59.0-1omnipha17`) and `rudder` (`0.59.0-1omnipha13`) on Mali-G78 Panfrost GLES2 (`OpenGL ES 3.1 Mesa 25.0.7`, `EGL 1.5`, `/dev/dri/renderD128`) over `card1` (`simpledrm`) after `p3s-gpu-init.service` (re-measured 2026-12-14). Unit-specific panel defects are not a kernel property. | [#79](https://github.com/omnipha/linux-samsung-s21-exynos2100/issues/79), [#147](https://github.com/omnipha/linux-samsung-s21-exynos2100/issues/147) |
| Backlight | 🟢 | `s6e3had-backlight` over DSIM0 DCS 0x51, range 8..2047; DCS 0x28/0x29 on blank/wake; alternating yellow tint fixed by SWRESET on wake (v92, 20/20 cycles, 0 yellow in grim); DSIM0 FIFO timeout under GPU rendering fixed in v98 (0 timeouts over 120 brightness writes during glmark2). | [#58](https://github.com/omnipha/linux-samsung-s21-exynos2100/issues/58), [#139](https://github.com/omnipha/linux-samsung-s21-exynos2100/issues/139), [#151](https://github.com/omnipha/linux-samsung-s21-exynos2100/issues/151) |
| Brightness at high levels | 🟢 | Slider sweep 0/10/50/100 % on v92: DCS state identical except DBV, no extra current at 100 %; owner visual check 2026-12-12. HBM/ELVSS not implemented. | [#142](https://github.com/omnipha/linux-samsung-s21-exynos2100/issues/142) |
| Display blank | 🟡 | DPMS off reaches `bl_power=4`, `actual_brightness=0`; black fill separated from fb0 retention. Optical blackness confirmed by owner statement, not instrumented. | [#129](https://github.com/omnipha/linux-samsung-s21-exynos2100/issues/129) |
| Status bar / cutout | 🟢 | Fixed in userspace (`deck`), not kernel: corner and cutout insets for `samsung,p3s`. | [#144](https://github.com/omnipha/linux-samsung-s21-exynos2100/issues/144) |
| Touchscreen | 🟢 | `s6sy761`, `devid=0x3792`, selftest 12/12, acceptance 6/6 (uinput chain to libinput); owner confirmed finger input 2026-12-06. | [#12](https://github.com/omnipha/linux-samsung-s21-exynos2100/issues/12) |
| GPU (Mali-G78) | 🟡 | Panfrost, `gpu_id=0x9202`, `renderD128`. Kernel boots at stage 0 (inert); `p3s-gpu-init.service --target 4` enables it. 30 min GL soak 0 faults (v96, `a2294fcd2`); live session on v98 (2026-12-14) composites on Panfrost gles2 (`OpenGL ES 3.1 Mesa 25.0.7`, `3246` `panfrost-job` IRQs); 15 min UI+GL soak glmark2 score 263. Mesa build (`25.0.7-2+deb13u1+g78.1`) from `p3s-rescue/mesa`. **Opt-in, not a kernel default.** | [#13](https://github.com/omnipha/linux-samsung-s21-exynos2100/issues/13), [#147](https://github.com/omnipha/linux-samsung-s21-exynos2100/issues/147) |
| Light sensor (rear) | 🟢 | TSL2510 (`tsl2510`, IIO `iio:device0`): 0.30 lux dim, 1962–1974 lux bright on v96 (`a2294fcd2`), 126.27 lux indoor on v98 (2026-12-14); `iio-sensor-proxy` reports the same. No calibration reference; cover-by-hand not documented. | [#140](https://github.com/omnipha/linux-samsung-s21-exynos2100/issues/140), [#146](https://github.com/omnipha/linux-samsung-s21-exynos2100/issues/146) |
| IMU, magnetometer, barometer, proximity, front light | 🔴 | Behind the Broadcom BCM4773 sensorhub MCU; no standalone sensors on I²C, no SPI bus instantiated. Needs `bbdpl`/SSP stack and proprietary firmware. Closed as unreachable for now. | [#145](https://github.com/omnipha/linux-samsung-s21-exynos2100/issues/145) |
| Vibration motor (haptic) | ⚪ | Not measured on device (2026-12-14): no `/sys/class/leds`, no `EV_FF` input device, no DT haptic node; `CONFIG_INPUT_FF_MEMLESS`, `CONFIG_MFD_MAX77693`, and `CONFIG_INPUT_*_HAPTIC` unset (`max77705` wired as separate subnodes without `max77705-haptic`). | |
| Fingerprint reader | ⚪ | Not measured on device (2026-12-14): no DT node, no SPI bus instantiated (`CONFIG_SPI` unset, `/sys/bus/spi/devices` absent), no biometric device on I²C/USB/platform. | |

## Connectivity

| Component | Status | Measured | Evidence |
|---|---|---|---|
| Wi-Fi (BCM4389, PCIe) | 🟢 | `wlp1s0`, WPA2/CCMP association, DHCP, SSH, autoconnect across 3 warm boots (`c9fa47a51`). P2P disabled for this chip (`err=-5` fixed by skipping P2P device creation). Firmware not shipped here. | [#52](https://github.com/omnipha/linux-samsung-s21-exynos2100/issues/52) |
| Bluetooth (BCM4389C1, HCI UART) | 🟢 | `hci0` up in ~2.6 s, BT 5.2, scan finds 46 devices. Pairing and BT audio not verified. | [#61](https://github.com/omnipha/linux-samsung-s21-exynos2100/issues/61) |

## Audio, cameras, modem

| Component | Status | Measured | Evidence |
|---|---|---|---|
| Internal speakers and mic | 🔴 | No sound card. `cs35l40` amps are wired only to the ABOX `uaif2` DAI; `PLL_AUD1` does not lock and its enable path is in opaque BL31. `v63`–`v66` bootlooped and were rolled back. Do not flash those images. | [#60](https://github.com/omnipha/linux-samsung-s21-exynos2100/issues/60), [#68](https://github.com/omnipha/linux-samsung-s21-exynos2100/issues/68), [audit](../../docs/p3s-abox-audio-audit.md) |
| BT A2DP and USB audio | 🟡 | Stacks present (`SND_USB_AUDIO=y`, PipeWire/WirePlumber A2DP endpoints registered) but **no hardware playback or capture tested**: no BT sink or USB DAC was attached. | [#60](https://github.com/omnipha/linux-samsung-s21-exynos2100/issues/60) |
| Front camera | ⚪ | Not measured on device (2026-12-14): `CONFIG_MEDIA_SUPPORT` unset, no `/dev/video*` or `/dev/media*`, DT has only bootloader `secure_camera@96000000` (58048 KiB) and `camera_rmem@ed210000` (1024 KiB) carveouts. | |
| Rear cameras | ⚪ | Not measured on device (2026-12-14): `CONFIG_MEDIA_SUPPORT` unset, no `/dev/video*` or `/dev/media*`, DT has no camera sensor, MIPI CSI-2, or ISP nodes. | |
| Modem | ⚪ | Not measured on device (2026-12-14): `CONFIG_WWAN` unset, only `pcie_0@113b0000` (WLAN) wired in DT, `ModemManager` running with `mmcli -L` reporting no modems; DT reserves `cp_rmem@880000000` (216 MiB) and `cp_rmem1@890000000` (160 MiB), UFS has `radio`/`cpefs`/`cp_debug`. | |
| GPS, NFC | ⚪ | Not tested by this project (`CONFIG_NFC` unset, no GNSS node in DT). | |

## Stability and known caveats

- **One unit.** Every result comes from a single SM-G998B. Long-term stability across units is not established.
- **No suspend, no cpuidle.** `CONFIG_CPU_IDLE` and `NO_HZ_IDLE` are off; the device runs fully awake.
- **GPU is opt-in.** Without `p3s-gpu-init.service` the kernel stays at stage 0 and the session falls back to Pixman. On the live device (2026-12-14), `/etc/p3s-gpu-force-pixman` and `/run/p3s-gpu-force-pixman` are absent and `/usr/local/bin/p3s-phosh-session` matches `main`, so `keel` runs on Panfrost GLES2 even though `/etc/environment` and `/etc/environment.d/90-p3s-pixman.conf` still set `WLR_RENDERER=pixman`, `LIBGL_ALWAYS_SOFTWARE=1`, and `GSK_RENDERER=cairo` (`p3s-phosh-session` overrides them). `build-rootfs.sh` stopped forcing Pixman in `eaf881373`, provisions/enables `p3s-gpu-init.service` since `a819d87c7`, checks `p3s-phosh-check` via `/proc/*/exe` since `390df2eaf`, creates `/etc/dropbear` (`0700`) + `ExecStartPre` + host keys since `db087c287`, and enforces `0644` on `p3s-gpu-init.service` since `9d7766ba4`; a fresh `p3s-root.img` was built on the device on 2026-12-14 (`main` `9d7766ba4`, `/var/tmp/p3s/rootfs-build/p3s-root.img`, sha256 `82d87a0ff9f439f1cb9dd29a909ebca4deeb1db1dc9ef480b5e3351dbaa4acac`), `/etc/p3s-gpu-force-pixman` is absent inside it, `/usr/local/bin/p3s-phosh-session` and `/usr/local/bin/p3s-phosh-check` match `main`, `p3s-gpu-init.service` matches the live unit (`0644`) and is linked in `multi-user.target.wants`, `/etc/dropbear` (`0700`) + pre-generated host keys are valid, and `verify-rootfs.sh` passes `58 passed, 0 failed` (`/var/tmp/p3s/verify-rootfs-164-20261214.log`, including `glib-compile-schemas` under `qemu-aarch64`).
- **v98 does not contain the v97 PM changes** (RTC alarm wake, PMIC MFD irq domain, `CONFIG_PM_DEBUG`): `8cf468f9b` branched from `main` at `06d7e2d6b`, before `fix/suspend-148`. That follows from the git topology; `wakealarm` was not re-checked on v98.
- **Thermal is readout only.** Trip points exist in the tree but no throttling action was measured.
- **Panel tint fixes are proven by DCS register state, current draw and `grim`**, none of which see panel light; the final "looks fine" is an owner statement.
- **Incident 2026-12-12:** masking `systemd-timesyncd` across a reboot took an on-phone agent gateway offline for ~16.5 h because it waits for NTP. Do not mask NTP on a device that depends on it.
- **Verification provenance:** measurements are self-reported by agents in issue comments and on the live device. `verify.sh` previously showed 9 host-environment fails/skips on v94–v96 (or `100 passed, 305 failed` without a build output directory). Re-checked on the device on 2026-12-14 against persistent `/var/tmp/p3s/build-out` with `qemu-user-static` (`1:10.0.13+ds-0+deb13u1`) and the initramfs symlink fix (`#158`): `verify.sh` passes `409 passed, 0 failed`, `verify-rootfs.sh` passes `58 passed, 0 failed` against `/var/tmp/p3s/rootfs-build/p3s-root.img`, and standalone `test-*.sh` host scripts (self-contained unit/harness checks, excluding argument-gated `test-packaged-bootimg` and `test-ufs-rw`) all pass.
- **Bootloader unlocked, Android boot-back and stock restore untested.** `recovery`, `vbmeta`, `dtbo` and `vendor_boot` were never modified during bring-up; only `boot` was written.

## Sources by date

| Date (UTC) | Kernel | What was measured | Evidence |
|---|---|---|---|
| 2026-12-14 | v98, `main` `9d7766ba4` | Rebuilt `/var/tmp/p3s/rootfs-build/p3s-root.img` (`6442450944` B, sha256 `82d87a0ff9f439f1cb9dd29a909ebca4deeb1db1dc9ef480b5e3351dbaa4acac`): `verify-rootfs.sh` `58 passed, 0 failed`, `test-rootfs-drift.sh` `35 ok, 0 drifted, 1 skipped` (`p3s-gpu-init.service` `0644`, `/etc/dropbear` `0700` + valid host keys) | [#164](https://github.com/omnipha/linux-samsung-s21-exynos2100/issues/164) |
| 2026-12-14 | v98, `main` `db087c287` | `/etc/dropbear` (`0700`), `ExecStartPre`, and pre-generated Dropbear `ed25519`/`ecdsa`/`rsa` host keys (`0600`) in rebuilt `/var/tmp/p3s/rootfs-build/p3s-root.img` (`sha256` `361cdc404f2b70e10da824c121b5f93aa9870e3f6c75995b5f333e8f4312cf85`): `verify-rootfs.sh` `58 passed, 0 failed`, `test-dropbear-emergency.sh` `5/0`, chroot `dropbear-static` KEX + banner verified; live `/etc/dropbear` untouched | [#162](https://github.com/omnipha/linux-samsung-s21-exynos2100/issues/162) |
| 2026-12-14 | v98, `main` `20d4bf764` (`#158`) | Persistent host build (`/var/tmp/p3s/build-out`), `qemu-user-static` `1:10.0.13+ds-0+deb13u1`, and `verify.sh` `_cpio_entry_exists` symlink fix: `verify.sh` `409 passed, 0 failed`, `verify-rootfs.sh` `55 passed, 0 failed` (`/var/tmp/p3s/rootfs-build/p3s-root.img`, incl. `qemu-aarch64` `glib-compile-schemas`) | [#158](https://github.com/omnipha/linux-samsung-s21-exynos2100/issues/158) |
| 2026-12-14 | v98, `main` `a819d87c7` | `p3s-gpu-init.service` provisioned and enabled (`multi-user.target.wants`) in rootfs build and verified in `/var/tmp/p3s/rootfs-build/p3s-root.img` (`6442450944` B, sha256 `5c193bf723ce883daae95917b941c195542ee45a7ec4f088065d803fc6e257f6`); `verify-rootfs.sh` `54 passed, 0 failed`; `test-gpu-init.sh` `11/11`, `test-gpu-accept.sh` `15/15`, `test-rootfs-systemd-units.sh` `4/0` | [#157](https://github.com/omnipha/linux-samsung-s21-exynos2100/issues/157#issuecomment-7708356257) |
| 2026-12-14 | v98, `main` `334a17630` → `a819d87c7` | Fresh Debian trixie arm64 `p3s-root.img` built on device (`/var/tmp/p3s/rootfs-build/p3s-root.img`, `6442450944` B, sha256 `5c193bf723ce883daae95917b941c195542ee45a7ec4f088065d803fc6e257f6`): `/etc/p3s-gpu-force-pixman` absent, `p3s-phosh-session` matches `main`, GPU helpers and `p3s-gpu-init.service` present; `verify-rootfs.sh` `54 passed, 0 failed` | [#147](https://github.com/omnipha/linux-samsung-s21-exynos2100/issues/147), [#155](https://github.com/omnipha/linux-samsung-s21-exynos2100/issues/155), [#157](https://github.com/omnipha/linux-samsung-s21-exynos2100/issues/157) |
| 2026-12-14 | v98, `main` `a8e361fbb` (kernel `3f3b70dc6`) | Live SM-G998B re-measurement (`deck 0.59.0-1omnipha16`, `keel 0.59.0-1omnipha10`, `rudder 0.59.0-1omnipha12`): `keel` on Panfrost GLES2 (`Mali-G78`, Mesa `25.0.7`, `renderD128`), battery `100 %` (`4.38 V`), thermal `48–50 °C`, `rtc0` `0 s` drift, `tsl2510` `126.27 lux`, `gpio-keys` `event2` (0 IRQs), absent haptic/fingerprint/camera/modem nodes, `verify.sh` `100/305` (no `OUTDIR`), `verify-rootfs.sh` `13/1`, 17 `test-*.sh` PASS, acceptance `9/9`, touch `6/6` | [#147](https://github.com/omnipha/linux-samsung-s21-exynos2100/issues/147#issuecomment-7672710235), [#151](https://github.com/omnipha/linux-samsung-s21-exynos2100/issues/151#issuecomment-7677358250), [#59](https://github.com/omnipha/linux-samsung-s21-exynos2100/issues/59) |
| 2026-12-13 | v98, `8cf468f9b` → `main` `3f3b70dc6` | DSIM0 FIFO timeout under active composition fixed; 0 failures, 0 timeouts in 75 s glmark2 with 120 brightness writes; acceptance 9/9, touch 6/6 | [#151](https://github.com/omnipha/linux-samsung-s21-exynos2100/issues/151#issuecomment-7677358250) |
| 2026-12-13 | v97, `2e219561b` (`fix/suspend-148`) | Suspend attempts fail `-EIO`; deferred | [#148](https://github.com/omnipha/linux-samsung-s21-exynos2100/issues/148#issuecomment-7676441441) |
| 2026-12-13 | v96, `a2294fcd2` | GPU boot-time activation via systemd unit, 30 min GL soak 0 faults; compositor on Panfrost gles2, 15 min soak; lux reads 0.30 and ~1970 lux | [#147](https://github.com/omnipha/linux-samsung-s21-exynos2100/issues/147#issuecomment-7672710235), [#146](https://github.com/omnipha/linux-samsung-s21-exynos2100/issues/146#issuecomment-7671104722) |
| 2026-12-12 | v95, `2466f9b79` | TSL2510 detected, IIO device present; sensorhub unreachable (no I²C/SPI sensors) | [#140](https://github.com/omnipha/linux-samsung-s21-exynos2100/issues/140#issuecomment-7656805663), [#145](https://github.com/omnipha/linux-samsung-s21-exynos2100/issues/145#issuecomment-7657315012) |
| 2026-12-12 | v94, `99d3f3855` | Four ACPM thermal zones, idle/load response | [#141](https://github.com/omnipha/linux-samsung-s21-exynos2100/issues/141#issuecomment-7656228678) |
| 2026-12-12 | v93, `750708c87` | `rtc0`, warm-reboot drift 0 s / −1 s, NTP offset +9.6 ms | [#143](https://github.com/omnipha/linux-samsung-s21-exynos2100/issues/143#issuecomment-7655465405) |
| 2026-12-12 | v92, `ca1d74db4` + `3dbd97b0a` | Alternating yellow tint gone over 20 wake cycles; brightness sweep without current increase; owner visual check | [#139](https://github.com/omnipha/linux-samsung-s21-exynos2100/issues/139#issuecomment-7638156215), [#142](https://github.com/omnipha/linux-samsung-s21-exynos2100/issues/142) |
| 2026-12-07 | v54–v58, `main` `c9fa47a51`…`7de7477fa` | UFS stress, 3 warm boots, WLAN autoconnect, battery, Bluetooth, backlight | [Acceptance matrix](../../docs/p3s-acceptance-matrix.md) |
| 2026-12-06 | v26, `5b5816b30` | GPU stages 1–4 on device, `glmark2` `Mali-G78 (Panfrost)` score 1144 | [Acceptance matrix](../../docs/p3s-acceptance-matrix.md) |

## Building

See the [repository README](../../README.md#-build). Kernel configuration is `arch/arm64/configs/p3s_rescue_defconfig`; the device tree is `arch/arm64/boot/dts/exynos/exynos2100-p3s.dts`. This is a kernel source tree, not a bootable image; `p3s-rescue/scripts/build.sh` produces the tested Image, DTB and rescue initramfs.

## Getting involved

Report results with exact model, kernel commit, configuration, logs and what you tested. Remove serial numbers, credentials, MAC/IP addresses, SSIDs and other personal data from public logs. There is no tested general installer or recovery guide; do not flash based only on this page.
