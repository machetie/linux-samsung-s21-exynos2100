<div align="center">

# 📱 Galaxy S21 Ultra 5G · `p3s`

![Model](https://img.shields.io/badge/model-SM--G998B-1428A0)
![SoC](https://img.shields.io/badge/SoC-Exynos%202100-1428A0?logo=samsung&logoColor=white)
![State](https://img.shields.io/badge/state-boots%20Debian%20%2B%20core%20hardware-brightgreen)
![Units](https://img.shields.io/badge/measured%20on-1%20unit-lightgrey)

[⬅ Back to overview](../../README.md) · [🔬 Full measurements](status-details.md) · [🛠️ Build](../../README.md#-build)

</div>

✅ works · 🟡 partial or opt-in · ⚪ not measured · 🔴 not working

Measured on one unit with Debian trixie and the deck (`0.59.0-1omnipha17`), keel (`0.59.0-1omnipha11`) and rudder (`0.59.0-1omnipha13`) session. Kernel `7.3.0-p3s-rescue`, deployed build `v103` (`main` `4e96a5b7b`, `#247`/`#248` flashed `2026-12-17T18:46Z`, `boot.img`/readback sha256 `d6b6ddca...d448`, `7.3.0-p3s-rescue #1 SMP PREEMPT 1797529990`, power-off [#244](https://github.com/omnipha/linux-samsung-s21-exynos2100/issues/244) owner test PASS `2026-12-17T19:33Z` on `v103`; prior `v102` flashed `2026-12-17T15:34Z` owner test failed), docs re-measured on `main` at `c3f0fc2bf` (newest measurement row `#188` `v103` volume-keys recheck; `#252` CP boot path measured on the same unit since; docs/host-test only since, 2026-12-19). Results do not transfer to other units or models.

## 🧱 Core

| | Area | State | Open |
|---|---|---|---|
| ✅ | Boot, storage | Boots Debian from `userdata`; 3 warm boots, UFS read/write stress passed; 1 power-cycle cold boot on `v103` (owner-triggered power-off `2026-12-17T19:33Z` stayed off, manual power-key boot `19:34:28Z` into Debian, boot `52bbb5e0`, [#221](https://github.com/omnipha/linux-samsung-s21-exynos2100/issues/221), [#244](https://github.com/omnipha/linux-samsung-s21-exynos2100/issues/244)) | |
| ✅ | USB, SSH | NCM and RNDIS gadget, key-only SSH; `dwc3` role switch (`device`↔`host`) & `max77705` Type-C/PD sink measured | Host-mode device enumeration, PD contract renegotiation ([#217](https://github.com/omnipha/linux-samsung-s21-exynos2100/issues/217)) |
| ✅ | Battery, charger | Fuel gauge 99 % (Full), 4.38 V, 29.6 °C; charger online | Unplugged behaviour (battery-only discharge, charger detach/re-attach, PD renegotiation, [#223](https://github.com/omnipha/linux-samsung-s21-exynos2100/issues/223)) |
| ✅ | Power key | Wake from blank measured | |
| ⚪ | Volume keys | `gpio-keys` (`event2`, keys 114–115, IRQ 96–97) registered, 0 IRQs; physical press not measured | Physical press pending owner ([#188](https://github.com/omnipha/linux-samsung-s21-exynos2100/issues/188)) |
| ✅ | RTC | `rtc0` `hctosys`, warm reboot drift 0 s / −1 s ([#143](https://github.com/omnipha/linux-samsung-s21-exynos2100/issues/143)), cold power-off persistence measured via [#244](https://github.com/omnipha/linux-samsung-s21-exynos2100/issues/244) owner cycle (`rtc0` monotonic across PMIC-off, `hctosys` `19:34:14Z`, `v103` drift `<= 1 s`) | RTC alarm wake only on unmerged `fix/suspend-148` ([#143](https://github.com/omnipha/linux-samsung-s21-exynos2100/issues/143)) |
| 🟡 | Thermal | 4 SoC zones 41–43 °C idle; GPU devfreq cooling (`82.875–130 MHz`, `85/95 °C` passive) | CPUFreq / CPU cooling (no CPU OPPs or Exynos 2100 ACPM DVFS IDs, #203) |
| 🔴 | Suspend | Not supported, deferred by owner | |

## 🖥️ Display and input

| | Area | State | Open |
|---|---|---|---|
| 🟡 | Display | 1440×3200 @ 60 Hz (`simpledrm`), 71×158 mm; `keel` composites on Panfrost GLES2 (`renderD128`); `v101` `exynos_dsim_bl` `HW_TRIG_EN` + pre-`0x29` `FRAME_DONE` + `KEY1`-after-`0x29` wake fix verified at register/DDIC level (`0x0A=0x9f`, `gamma_mtp` `MATCH`), pending owner panel verification | Native DPU DRM (no Exynos 2100 DECON/DSIM or `s6e3had` DSC binding in mainline 7.3, [#205](https://github.com/omnipha/linux-samsung-s21-exynos2100/issues/205); post-wake full-screen RGB static observed on `v99` at `TRIG=0x3060`, `v101` fix pending same-wake panel photo, [#225](https://github.com/omnipha/linux-samsung-s21-exynos2100/issues/225)) |
| ✅ | Backlight | 8..2047 over DSI, blank/wake, no yellow tint over 20 cycles | HBM (no vendor HBM gamma/ELVSS data in DTBO/shipped sources; WRCTRLD `& ~0xc0`, [#207](https://github.com/omnipha/linux-samsung-s21-exynos2100/issues/207)) |
| ✅ | Touch | `s6sy761`, acceptance 6/6, owner confirmed | |
| 🟡 | GPU | Mali-G78, Panfrost renders the session after an opt-in service; 30 min GL soak, 0 faults | `RESCUE_GPU_AUTO=0` in rescue initramfs (kernel stage-0 opt-in; `p3s-gpu-init.service` enabled in Debian rootfs, [#234](https://github.com/omnipha/linux-samsung-s21-exynos2100/issues/234)) |
| ✅ | Light sensor | Rear TSL2510, 0.3 to 1974 lux | Calibration reference (fixed-coefficient `tsl2510`, no external lux reference or vendor DTBO consumer, [#211](https://github.com/omnipha/linux-samsung-s21-exynos2100/issues/211)) |
| 🔴 | IMU, compass, barometer, proximity | Behind the BCM4773 sensor hub, needs proprietary stack | |
| ⚪ | Vibration motor (haptic) | Not measured; stock DT uses Cirrus `cs40l25a` (`0x40`, `hsi2c_0`); no mainline driver or `EV_FF` device | `cs40l25a` driver + fw ([#232](https://github.com/omnipha/linux-samsung-s21-exynos2100/issues/232)) |
| ⚪ | Fingerprint reader | Not measured; `qcom,qbt2000` (`QBT2608`) ultrasonic sensor on `spi@10590000` has no mainline 7.3 driver or Exynos 2100 SPI binding (`CONFIG_SPI` unset) | #192 |

## 📡 Connectivity

| | Area | State | Open |
|---|---|---|---|
| ✅ | Wi-Fi | BCM4389, WPA2, DHCP, SSH, reconnect; DE DFS-ETSI active (`phy#0` displays `99`) | Firmware not shipped (proprietary stock SM-G998B blobs staged locally via `P3S_WLAN_FW_DIR`, absent from `linux-firmware`/`firmware-brcm80211`, [#213](https://github.com/omnipha/linux-samsung-s21-exynos2100/issues/213)) |
| ✅ | Bluetooth | `hci0` up in 2.6 s, BT 5.2, finds 46 devices; unproven stored bond unreachable | Active pairing proof, A2DP sink audio ([#215](https://github.com/omnipha/linux-samsung-s21-exynos2100/issues/215)) |
| 🟡 | Modem | CP (`s5123ap`) boots and SBD IPC is up via `exynos-cpboot` (`power_state=1`, `init_start=1`, `phone_start=1`); SIM live on `umts_ipc1` (`ds_det=1`, `INIT_DONE`); `8x NV_WRITE` + `FLL.bin` clean (`0` resyncs, `reset_req=0`, `cp_active=44`, `cp_mainlog` `nvStatus 0`); `RF_MIPI_INFO` (`0x0a,0x53`) shows dual `S5511` (`0x1587`) + 5 RFFE IDs (identical `ipc0`/`ipc1`); `ServiceMode` (`0x04,0x0000` / `0x0b` on `umts_ipc0`) reports `MIPI FAIL(6):0x1,0x1,0xB,0x3C6` (`MAIN` decode: ADC ch 8 rev `6`, `QM13145_ID0_2ND` `ch=1, usid=1`, `ID1_2ND` `ch=1, usid=9` passed on same bus); `COAX` (`0x0a,0x57`) `CABLE_DET_1='E'`; `RACH=0`, `FPLMN` empty, `REJ_SM` `0`, `PWR_PHONE_STATE=02`, `BAND_SEL=02ff..ff`, `PCI_EARFCN_LOCK=0`, `PCI_NR_ARFCN_LOCK=0`, `ENDC_STATUS=0000`, `NR_MODE_CFG=00`, `HPUE=01`, `S2_BAND_DIS_WCDMA` none disabled; `umts_router` (`ch=25`) AT live (`+CSQ: 99,99`, `AT+COPS=? -> ERROR`); `PLMN_LIST` `0` networks across 20 `sys_rev` values, `MODE_SELECT` `0x01..0x03`/`0x0a`/`0x0b`/`0x40`/`0x4b`, `2G` `Main`/`Sub`/`Always Div` (`4 s`, `RSSI=00`), `LTE PRX ONLY` (`11.1 s`, `RSSI=8d`), and `LTE DRX ONLY` (`38.5–38.8 s`, `RSSI=8d` steady, one non-repro `6e`); `NETWORK_SCAN` (`0x08,0x37 SET`) returned `020000` (`0` records, Default `24.2 s` & DRX `7.1 s`); `DISP_RSSI_INFO` `0x8d` = `-141 dBm` floor (`abs(val/100)`); on `b35408fd2` `ext_backtrace=1` aborts `DATA ABORT(BTL) T1` at `T+1.30s` (`ext_backtrace=0` clean); `gpa0-6`/`gpm24-0` read `0` under `PULL_DOWN`/`DISABLED`/`PULL_UP` (externally held low) | `MIPI FAIL(6):0x1,0x1,0xB,0x3C6` (`QM13145_ID0_2ND`, `CABLE_DET_1='E'`, `RSCP -125`, `RSSI -141 dBm`, `RACH=0`, `MM/GMM/SM` reject `0`, `umts_dm0` `DBGCMD2` gated `rp=(8,8,0,0)`, keep `ext_backtrace=0`, stock Android/sub-board/flex/coax/antenna check open, [#252](https://github.com/omnipha/linux-samsung-s21-exynos2100/issues/252)); mobile data ([#253](https://github.com/omnipha/linux-samsung-s21-exynos2100/issues/253)) |

| ⚪ | GPS, NFC | Not measured; `pn547@2B` (`oscclk_nfc`) lacks mainline binding/clock and GNSS sits behind `BCM4773` SSP (`CONFIG_NFC`/`CONFIG_GNSS` unset) | #197 |

## 🔊 Media

| | Area | State | Open |
|---|---|---|---|
| 🔴 | Speakers, microphone | No sound card; audio DSP clock path blocked in bootloader firmware | |
| 🟡 | Bluetooth and USB audio | Stacks present (`SND_USB_AUDIO=y`, PipeWire `auto_null` dummy sink only, `/dev/snd/timer` only) | Hardware-gated: reachable paired BT A2DP sink ([#215](https://github.com/omnipha/linux-samsung-s21-exynos2100/issues/215)) or USB-C DAC in host mode ([#217](https://github.com/omnipha/linux-samsung-s21-exynos2100/issues/217), [#219](https://github.com/omnipha/linux-samsung-s21-exynos2100/issues/219)) |
| ⚪ | Front camera | Not measured; `S5KGH1` / `SAK3J1` (`exynos-is-cis-*`) & CSI/ISP have no mainline 7.3 binding (`MEDIA_SUPPORT` unset, only `camera_rmem` carveouts) | #199 |
| ⚪ | Rear cameras | Not measured; `S5KHM3`/`S5KHM1`/`IMX563`/`SAK3J1` (`exynos-is-cis-*`) & CSI/ISP have no mainline 7.3 binding (`MEDIA_SUPPORT` unset) | #201 |

## 🔗 Evidence

[Full measurements](status-details.md) · [Acceptance matrix](../../docs/p3s-acceptance-matrix.md) · [Audio investigation](../../docs/p3s-abox-audio-audit.md) · [Open issues](https://github.com/omnipha/linux-samsung-s21-exynos2100/issues)

No installer and no verified stock-restore procedure. Only the `boot` partition is written during bring-up; `recovery`, `vbmeta`, `dtbo` and `vendor_boot` stay untouched.
