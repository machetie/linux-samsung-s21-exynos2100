<div align="center">

# 📱 Galaxy S21 Ultra 5G · `p3s`

![Model](https://img.shields.io/badge/model-SM--G998B-1428A0)
![SoC](https://img.shields.io/badge/SoC-Exynos%202100-1428A0?logo=samsung&logoColor=white)
![State](https://img.shields.io/badge/state-boots%20Debian%20%2B%20core%20hardware-brightgreen)
![Units](https://img.shields.io/badge/measured%20on-1%20unit-lightgrey)

[⬅ Back to overview](../../README.md) · [🔬 Full measurements](status-details.md) · [🛠️ Build](../../README.md#-build)

</div>

✅ works · 🟡 partial or opt-in · ⚪ not measured · 🔴 not working

Measured on one unit with Debian trixie and the deck (`0.59.0-1omnipha17`), keel (`0.59.0-1omnipha11`) and rudder (`0.59.0-1omnipha13`) session. Kernel `7.3.0-p3s-rescue`, deployed build v98 (`3f3b70dc6`), docs re-measured on `main` at `f76260766` (older than `main` HEAD; rootfs recipe updated in `db087c287`, `9d7766ba4`, `f76260766`; CI workflow, `verify.sh`, host tests, and docs updated since, 2026-12-15). Results do not transfer to other units or models.

## 🧱 Core

| | Area | State | Open |
|---|---|---|---|
| ✅ | Boot, storage | Boots Debian from `userdata`; 3 warm boots, UFS read/write stress passed | Cold boot |
| ✅ | USB, SSH | NCM and RNDIS gadget, key-only SSH | Role switch, charging behaviour |
| ✅ | Battery, charger | Fuel gauge 100 % (Full), 4.38 V, 29.6 °C; charger online | Unplugged behaviour |
| ✅ | Power key | Wake from blank measured | |
| ⚪ | Volume keys | `gpio-keys` (`event2`, keys 114–115, IRQ 96–97) registered, 0 IRQs; physical press not measured | |
| 🟡 | RTC | `rtc0`, warm reboot drift 0 s and 1 s | Cold start |
| 🟡 | Thermal | 4 SoC zones readable, 43–50 °C | Cooling trips |
| 🔴 | Suspend | Not supported, deferred by owner | |

## 🖥️ Display and input

| | Area | State | Open |
|---|---|---|---|
| ✅ | Display | 1440×3200 @ 60 Hz (`simpledrm`), 71×158 mm; `keel` composites on Panfrost GLES2 (`renderD128`) | Native DPU DRM |
| ✅ | Backlight | 8..2047 over DSI, blank/wake, no yellow tint over 20 cycles | HBM |
| ✅ | Touch | `s6sy761`, acceptance 6/6, owner confirmed | |
| 🟡 | GPU | Mali-G78, Panfrost renders the session after an opt-in service; 30 min GL soak, 0 faults | Default on |
| ✅ | Light sensor | Rear TSL2510, 0.3 to 1974 lux | Calibration reference |
| 🔴 | IMU, compass, barometer, proximity | Behind the BCM4773 sensor hub, needs proprietary stack | |
| ⚪ | Vibration motor (haptic) | Not measured; no DT haptic node, `INPUT_FF_MEMLESS`, or haptic driver enabled | |
| ⚪ | Fingerprint reader | Not measured; no DT node or SPI bus (`CONFIG_SPI` unset) | |

## 📡 Connectivity

| | Area | State | Open |
|---|---|---|---|
| ✅ | Wi-Fi | BCM4389, WPA2, DHCP, SSH, reconnect across warm boots | Firmware not shipped |
| ✅ | Bluetooth | `hci0` up in 2.6 s, BT 5.2, finds 46 devices | Pairing, audio |
| ⚪ | Modem | Not measured; `WWAN` unset, `mmcli -L` finds no modems, DT has only `cp_rmem` carveouts | |
| ⚪ | GPS, NFC | Not measured (`NFC` unset, no GNSS node) | |

## 🔊 Media

| | Area | State | Open |
|---|---|---|---|
| 🔴 | Speakers, microphone | No sound card; audio DSP clock path blocked in bootloader firmware | |
| 🟡 | Bluetooth and USB audio | Stacks present | No sink or DAC tested |
| ⚪ | Front camera | Not measured; `MEDIA_SUPPORT` unset, no `/dev/video*`, DT has only `camera_rmem` carveouts | |
| ⚪ | Rear cameras | Not measured; `MEDIA_SUPPORT` unset, no `/dev/video*`, DT has no CSI/ISP or sensor nodes | |

## 🔗 Evidence

[Full measurements](status-details.md) · [Acceptance matrix](../../docs/p3s-acceptance-matrix.md) · [Audio investigation](../../docs/p3s-abox-audio-audit.md) · [Open issues](https://github.com/omnipha/linux-samsung-s21-exynos2100/issues)

No installer and no verified stock-restore procedure. Only the `boot` partition is written during bring-up; `recovery`, `vbmeta`, `dtbo` and `vendor_boot` stay untouched.
