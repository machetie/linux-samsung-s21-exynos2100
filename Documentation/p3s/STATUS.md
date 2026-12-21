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
| ✅ | Wi-Fi | BCM4389 (`wlp1s0`, `phy#1` when USB Wi-Fi is attached; `phy#0` displays `99` on single-phy), WPA2, DHCP, SSH, reconnect; DE DFS-ETSI active; MT7612U USB (`0e8d:7612`, `mt76x2u`, `e09fe6160` `#1` Dec 21): `rfkill` unblocked, managed scan `55` BSS, monitor switch verified ([#257](https://github.com/omnipha/linux-samsung-s21-exynos2100/issues/257)) | Firmware not shipped (proprietary stock SM-G998B blobs staged locally via `P3S_WLAN_FW_DIR`, absent from `linux-firmware`/`firmware-brcm80211`, [#213](https://github.com/omnipha/linux-samsung-s21-exynos2100/issues/213)) |
| ✅ | Bluetooth | `hci0` up in 2.6 s, BT 5.2, finds 46 devices; unproven stored bond unreachable | Active pairing proof, A2DP sink audio ([#215](https://github.com/omnipha/linux-samsung-s21-exynos2100/issues/215)) |
| 🟡 | Modem | CP (`s5123ap`) boots via `exynos-cpboot` with `s2mps24` `BUCK7S` (`vdd_lldo1s`, `always-on`, `enable_count=1`) + `PKTPROC v2` SKTBUF DL (`e09fe6160`, `7.3.0-p3s-rescue #1` Dec 21; prior `ae9119a40` `#7`): `LTE_V4`/`LTE_V6`/`GSM_V4` verified (`0` drops); `p3s-modem.service` (`p3s-modemd` `ef42134c...2ed7` + `org.freedesktop.ModemManager1` D-Bus, `ModemManager.service` disabled, alias intact, provisioned in `build-rootfs.sh` with `verify-rootfs.sh` `63/0` on rebuilt `p3s-root.img`) exposes `Modem/0`, `SIM/0`, `Bearer/0` (`o2 - de`, `26203`, `lte`, `38–60%`, `-99..-105 dBm`, dual-stack `IPv4v6` `proto=6` `field=0x2347` `mtu=1500`); NM `p3s-gsm` (`autoconnect=yes`, `retries=0` forever, `metric=700` under Wi-Fi `600`); `2026-12-21` stall root-caused to stale `rmnet0` IPs after ~2 h carrier `CALL_STATUS=3` renewal (fixed in `f41b7a0ff`; live NM harness `11->8`/`11->6->8`/`11->7->8` passed); `10:40Z` Telegram test and `10:44Z` Wi-Fi-off reboot (`boot_id=b27f714b`, `45 s` to `IP_CFG`, `47 s` to NM up, `curl` `302` `0.17 s`, `rx=2655 drops=0`) passed; `12:40Z` `p3s-modemd` `5e11a44c...c87a` (`#256` toggles `3 s`) and `13:25Z` `ef42134c...2ed7` (`Scan` `PLMN_LIST` `7` networks in `51.2 s` via `mmcli -m 0 --3gpp-scan`, `313 s` / `5m37s` Wi-Fi-off soak `19/19` plain `curl` v4+v6 `200`/`302`, `pktproc_dl rx=0->10808` `5.27x` wrap `drops=0`, `rmnet0 RX 13377354 B` `0` err/drop, `rfs_resyncs=0`, `reset_req=0`, Wi-Fi restored `600`) passed; `15:07Z` post-reboot on `e09fe6160` (`boot_id=ff9b92dc`) `mmcli`/`rmnet0` v4+v6 `200` (`0` err/drop) verified; `exynos-cpboot` PKTPROC v2 matches vendor `link_rx_pktproc.{c,h}` | Long-term carrier renewal soak; `5GNR` not tested; [#252](https://github.com/omnipha/linux-samsung-s21-exynos2100/issues/252), [#253](https://github.com/omnipha/linux-samsung-s21-exynos2100/issues/253), [#256](https://github.com/omnipha/linux-samsung-s21-exynos2100/issues/256) |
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
