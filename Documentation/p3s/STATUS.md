<div align="center">

# 📱 Galaxy S21 Ultra 5G · `p3s`

![Model](https://img.shields.io/badge/model-SM--G998B-1428A0)
![SoC](https://img.shields.io/badge/SoC-Exynos%202100-1428A0?logo=samsung&logoColor=white)
![State](https://img.shields.io/badge/state-boots%20Debian%20%2B%20core%20hardware-brightgreen)
![Units](https://img.shields.io/badge/measured%20on-1%20unit-lightgrey)

[⬅ Back to overview](../../README.md) · [🔬 Full measurements](status-details.md) · [🛠️ Build](../../README.md#-build)

</div>

✅ works · 🟡 partial or opt-in · ⚪ not measured · 🔴 not working

Measured on one unit with Debian trixie and the deck, keel and rudder session. Kernel `7.3.0-p3s-rescue`, deployed build v98, sources on `main` at `3f3b70dc6` (2026-12-13). Results do not transfer to other units or models.

## 🧱 Core

| | Area | State | Open |
|---|---|---|---|
| ✅ | Boot, storage | Boots Debian from `userdata`; 3 warm boots, UFS read/write stress passed | Cold boot |
| ✅ | USB, SSH | NCM and RNDIS gadget, key-only SSH | Role switch, charging behaviour |
| ✅ | Battery, charger | Fuel gauge 99 %, 4.38 V; charger online | Unplugged behaviour |
| ✅ | Power key | Wake from blank measured | |
| 🟡 | RTC | `rtc0`, warm reboot drift 0 s and 1 s | Cold start |
| 🟡 | Thermal | 4 SoC zones readable, 43–49 °C | Cooling trips |
| 🔴 | Suspend | Not supported, deferred by owner | |

## 🖥️ Display and input

| | Area | State | Open |
|---|---|---|---|
| ✅ | Display | 1440×3200, software-rendered session on the panel | |
| ✅ | Backlight | 8..2047 over DSI, blank/wake, no yellow tint over 20 cycles | HBM |
| ✅ | Touch | `s6sy761`, acceptance 6/6, owner confirmed | |
| 🟡 | GPU | Mali-G78, Panfrost renders the session after an opt-in service; 30 min GL soak, 0 faults | Default on |
| ✅ | Light sensor | Rear TSL2510, 0.3 to 1974 lux | Calibration reference |
| 🔴 | IMU, compass, barometer, proximity | Behind the BCM4773 sensor hub, needs proprietary stack | |

## 📡 Connectivity

| | Area | State | Open |
|---|---|---|---|
| ✅ | Wi-Fi | BCM4389, WPA2, DHCP, SSH, reconnect across warm boots | Firmware not shipped |
| ✅ | Bluetooth | `hci0` up in 2.6 s, BT 5.2, finds 46 devices | Pairing, audio |
| ⚪ | Modem, GPS, NFC | Not measured | |

## 🔊 Media

| | Area | State | Open |
|---|---|---|---|
| 🔴 | Speakers, microphone | No sound card; audio DSP clock path blocked in bootloader firmware | |
| 🟡 | Bluetooth and USB audio | Stacks present | No sink or DAC tested |
| ⚪ | Cameras | Not measured | |

## 🔗 Evidence

[Full measurements](status-details.md) · [Acceptance matrix](../../docs/p3s-acceptance-matrix.md) · [Audio investigation](../../docs/p3s-abox-audio-audit.md) · [Open issues](https://github.com/omnipha/linux-samsung-s21-exynos2100/issues)

No installer and no verified stock-restore procedure. Only the `boot` partition is written during bring-up; `recovery`, `vbmeta`, `dtbo` and `vendor_boot` stay untouched.
