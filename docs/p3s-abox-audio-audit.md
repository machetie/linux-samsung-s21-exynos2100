# Exynos 2100 (p3s) ABOX & Audio DT Audit (#60)

Stand: 2026-12-07 (`main` auf `v68-usb-audio`, **PASS**; `v66-ldo2-only` **FAIL BOOTLOOP** bestätigt, kein `cs35l41`/`gpb1`/`ldo2`).
Quellenabgleich gegen `android_kernel_samsung_universal2100` (`arch/arm64/boot/dts/exynos/exynos2100.dts`, `arch/arm64/boot/dts/samsung/p3s/p3s_eur_openx_w01_r22.dts`, `sound/soc/samsung/abox/`).

## 0. Live-Messung auf `v67` (`d84ff445`, `bafa3102`, SSH read-only 2026-12-07 19:25 CET)

- **`/proc/asound`:** Verzeichnis vorhanden (`cards`, `devices`, `modules`, `pcm`, `timers`, `version`), `/proc/asound/cards` und `/proc/asound/modules` leer (`--- no soundcards ---`).
- **Running Kernel Config (`/proc/config.gz`) & `lsmod`:**
  - `CONFIG_SND=y`, `CONFIG_SND_USB=y`, `# CONFIG_SND_USB_AUDIO is not set` (`# CONFIG_USB_AUDIO is not set`).
  - `lsmod` zeigt ausschließlich `brcmfmac_wcc`, `brcmfmac`, `brcmutil`, `ufs_exynos`, `ufshcd_pltfrm`, `ufshcd_core`, `phy_exynos_ufs` (kein Sound-Modul geladen).
- **PipeWire / WirePlumber (`rescue` UID 1000, `wpctl status`):**
  - `PipeWire 1.4.2` + `WirePlumber 0.5.8` (`libspa-0.2-bluetooth 1.4.2-1`), `Phone Shell Volume Control` (`phosh`) & `GNOME Volume Control Media Keys` verbunden; aktive Default-Sink ist `35. Dummy Output [vol: 0.64]` (keine Hardware-Audio-Devices/Sources).
- **Bluetooth-Audio-Pfad (`hci0`, `BlueZ 5.82-1.1`):**
  - `hciconfig -a hci0`: `UP RUNNING`, `BD Address 43:89:00:00:1F:AC`, `BT 5.2`, `Service Classes: Rendering, Capturing, Audio, Telephony`, `errors: 0`.
  - `bluetoothctl show`: `Powered: yes`, registrierte Audio-Profile/UUIDs aktiv: `Audio Source (0000110a-...)`, `Audio Sink (0000110b-...)`, `A/V Remote Control (0000110e-...)`, `A/V Remote Control Target (0000110c-...)`, `Handsfree (0000111e-...)`, `Handsfree Audio Gateway (0000111f-...)`.

## 1. Warum `/proc/asound` leer ist (Dummy Output)

In `v62` sind `CONFIG_SOUND=y`, `CONFIG_SND=y` und `CONFIG_SND_SOC=y` aktiv, sodass `/proc/asound/{cards,devices,modules,pcm,timers,version}` existiert (`--- no soundcards ---`). PipeWire zeigt deshalb `Dummy Output` solange keine ALSA- oder Bluetooth-Audio-Sink verbunden ist.

## 2. Vendor-ABOX Architektur (`exynos2100.dts` + `abox/`)

| Komponente | Vendor-Quelle (`universal2100`) | Abhängigkeit / Blocker im Mainline-Port |
| :--- | :--- | :--- |
| **`abox-gic@18cf0000`** | `gicd` (`0x18cf1000`), `gicc` (`0x18cf2000`), SPI `0x19` (`abox_gic.c`) | `abox_gic_init_gic()` und Register-Zugriffe nutzen `exynos_smc(SMC_CMD_REG, SMC_REG_ID_SFR_W(...))` — erfordern EL3-Secure-Monitor-Freigabe. |
| **`abox@18c50000`** | `sfr` (`0x18c50000`), `sysreg` (`0x18c10000`), `sram` (`0x18e00000`), `timer` (`0x18ce0000`), `mailbox_apm` (`0x15500000`), `pd_aud`, `cmu_aud` (`pll`, `pll1`, `audif`, `bus`, `cnt`, `cp_pcmc`, `aud_pcmc`), IOMMU + `reserved-memory` | Kein `CMU_AUD`, kein `pd_aud` und kein `abox`-Subsystem im Mainline-Kernel. |
| **`abox-core@18c55000` / `@18c55080`** | Dual CA32 Calliope DSPs, PMU `0x36c0..0x3724`, `calliope_sram.bin` (`samsung,fw-signed`), `calliope_dram.bin`, `calliope_sram_2.bin`, `calliope_dram_2.bin` + 20 `samsung,abox-ext-bin` Blobs | Signierte Calliope-Firmware + 20 ABOX-Blobs (dürfen nicht ins Git); DSP-Boot (`abox_enable()`) scheitert ohne Firmware/EL3. |
| **`abox-rdma@18c51000..` / `abox-wdma` / `abox-uaif2`** | `abox_rdma.c` (`samsung,abox-rdma`), `sound` (`exynos2100_madera`) mit `uaif2` (`dsp_a`) -> `cs35l41@41` & `cs35l41@40` | **Kein Host-only DMA ohne Calliope:** `abox_rdma.c` und `abox_tplg.c` kommunizieren über `abox_request_ipc()` mit laufendem Calliope-DSP (`CALLIOPE_ENABLED`). Eigenständige `samsung-i2s`-Host-Blöcke existieren in Exynos 2100 für den internen Lautsprecher nicht. |

## 3. Befund CS35L41 / PERIC2 / Hardware-Reset (`v60`–`v66`)

- **PERIC2 / HSI2C_19 (`v61`, `v62`):** `CMU_PERIC2` (`11d00000`), `pinctrl_peric2` (`11d30000`), `usi@11f100c0`, `hsi2c@11f10000` (`/dev/i2c-3`) sind sauber und ohne Bootloop (`measure-clk-pd` `16/0 PASS`).
- **CS35L41 / Reset / `vdd_ldo2` (`v60`, `v63`, `v64`, `v65`, `v66`):** `v66-ldo2-only` (`23b97e7d0`) bestätigte **FAIL BOOTLOOP** (~9 s nach Rescue-Start, Rollback auf `v62` `3a1f09a0` -> `fcc4c587`). Damit löst bereits das Einschalten von `vdd_ldo2` (`S2MPS23 LDO2`) allein den Hardware-Reset aus (unabhängig von `gpb1` und `cs35l41`). Alle `cs35l41`/`gpb1`/`ldo2`-DT-Änderungen bleiben deaktiviert; `v63`, `v64`, `v65`, `v66` werden nie erneut paketiert oder geflasht.

## 4. Aktiver Einzelschritt (`v68-usb-audio`) ohne `cs35l41`-DT/Reset/`vdd_ldo2`

1. **USB-Audio (`CONFIG_SND_USB_AUDIO=y` -> `v68-usb-audio`):** Einzige Konfigurationsänderung in `p3s_rescue_defconfig` (mit Kconfig-Abhängigkeiten `CONFIG_SND_USB=y`, `CONFIG_SND_HWDEP=y`, `CONFIG_SND_RAWMIDI=y`, ohne DT-Änderung) für USB-C Audio-Adapter/DACs in `/proc/asound/cards` und PipeWire.
2. **Bluetooth A2DP (`hci0`):** Bereits aktiv im Userspace (`BlueZ 5.82-1.1`, `PipeWire 1.4.2-1`, `WirePlumber 0.5.8-2`, `libspa-0.2-bluetooth 1.4.2-1` mit `Audio Source`/`Audio Sink`/`AVRCP`/`HFP`-UUIDs).

## 5. Live-Messung BT-A2DP & WirePlumber auf `v68` (`39789e1e`, SSH 2026-12-07 19:50 CET)

1. **Kernel & ALSA (`v68-usb-audio`):**
   - `boot_id`: `39789e1e-3c5d-4cb7-809d-3dd57b48fdd0`, Kernel `7.3.0-p3s-rescue` (`618ca4ccc`, SHA `0a1093e6...`), `PASS` (`RESULT.txt`, 169 s+).
   - `zcat /proc/config.gz`: `CONFIG_SND_USB_AUDIO=y`, `CONFIG_SND_USB=y`, `CONFIG_SND_HWDEP=y`, `CONFIG_SND_RAWMIDI=y`, `CONFIG_BT_HCIUART=y`, `CONFIG_BT_HCIUART_H4=y`, `CONFIG_BT_HCIUART_BCM=y`, `CONFIG_BT_BCM=y`.
   - `dmesg`: `usbcore: registered new interface driver snd-usb-audio`; `hci0`: `BCM4389C1 SEMCO E53 ES40` mit Patch `brcm/BCM.samsung,p3s.hcd`; `/proc/asound/cards`: `--- no soundcards ---` (kein USB-Audio-Geraet angesteckt).
2. **Bluetooth-Controller (`hci0`) & Pairing-/Scan-Test:**
   - `hciconfig -a hci0` / `btmgmt info`: `BD Address: 43:89:00:00:1F:AC`, `Type: Primary Bus: UART`, `UP RUNNING`, HCI/LMP `5.2 (0xb)`, `supported settings: powered connectable fast-connectable discoverable bondable link-security ssp br/edr le advertising secure-conn ...`, `current settings: powered ssp br/edr le secure-conn cis-central`.
   - `bluetoothctl show`: `Powered: yes`, `Discoverable: no`, `Pairable: no` (BlueZ-Standard fuer eingehende Requests ohne offenes Settings-Panel; ausgehendes `pair <MAC>` funktioniert mit `bondable`/`ssp`/`secure-conn` direkt), UUIDs u. a. `Audio Source (0000110a...)`, `Audio Sink (0000110b...)`, `A/V Remote Control (0000110e...)`, `A/V Remote Control Target (0000110c...)`, `Handsfree Audio Gateway (0000111f...)`, `Handsfree (0000111e...)`.
   - `bluetoothctl devices` vor Scan: keine gepairten Geraete vorhanden.
   - `bluetoothctl --timeout 6 scan on`: `SetDiscoveryFilter success`, `Discovery started` (`Discovering: yes`), innerhalb 6 s **53** Geraete via BR/EDR+BLE gefunden (darunter Audio-Beacons `4C:87:5D:13:83:81 LE-Bose Revolve+ SoundLink`, `70:26:05:3A:87:FE LE_WH-1000XM2`); danach `Discovering: no` sauber beendet.
3. **WirePlumber `bluez-monitor`, A2DP-Codecs & Default-Sink-Wechsel:**
   - Systemd-User-Dienste (`UID 1000` `rescue`): `pipewire.service` (`1.4.2-1`), `pipewire-pulse.service` (`1.4.2-1`, Socket `/run/user/1000/pulse/native`), `wireplumber.service` (`0.5.8-2`) und `bluetooth.service` (`bluetoothd 5.82`) alle `active (running)` ohne Absturz.
   - SPA-Plugins in `/usr/lib/aarch64-linux-gnu/spa-0.2/bluez5/`: `libspa-bluez5.so`, `libspa-codec-bluez5-{sbc,aptx,ldac,opus,opus-g,lc3,g722,faststream}.so` installiert (`libsbc1`, `libfreeaptx0`, `libldacbt-enc2`, `libldacbt-abr2`, `libgnome-bluetooth-3.0-13`).
   - `journalctl -u bluetooth -b` bestaetigt 19 registrierte PipeWire/WirePlumber-MediaEndpoints auf BlueZ (`sender=:1.18`): `A2DPSource/{ldac,aptx_hd,aptx,opus_g,sbc,aptx_ll_{0,1},aptx_ll_duplex_{0,1},faststream,faststream_duplex,opus_05,opus_05_duplex}` und `A2DPSink/{aptx_hd,aptx,opus_g,sbc,opus_05,opus_05_duplex}`.
   - `pw-dump` / `wpctl settings` / `wpctl status`: WirePlumber-Profil `main` laedt `bluetooth.audio`, `api.bluez`, `policy.default-nodes`, `policy.device.profile`, `policy.device.routes`, `policy.linking.standard`; `linking.follow-default-target = true`, `node.restore-default-targets = true`, `bluetooth.autoswitch-to-headset-profile = true`. `auto_null` (`id 35`, `"Dummy Output"`, `factory.name = "support.null-audio-sink"`, `node.virtual = "true"`) traegt keine Session-Prioritaet, sodass ein verbundener BT-A2DP-Sink (`bluez_output.*`) bzw. ein USB-DAC `Dummy Output` automatisch als Default-Sink abloest.
   - Userspace-Befund: Keine fehlenden A2DP-/PipeWire-/WirePlumber-Pakete (keine Rootfs-Nachinstallation noetig; `pactl` aus `pulseaudio-utils` fehlt lediglich als optionales Pulse-CLI, Steuerung erfolgt ueber `wpctl`/`pw-cli` sowie Phosh Volume Control). Kein Kernel-Build fuer BT-A2DP noetig.

## 6. LDO2- & USB-Audio-Audit auf `v68` (`39789e1e`, SSH 2026-12-07 20:09 CET)

1. **LDO2-Audit (`vdd_ldo2` / `main_pmic` S2MPS23 LDO2 aus, kein `cs35l41`/`gpb1`/`ldo2` aktiv):**
   - **Worktree (`HEAD` gegen `v62` `2f5a02e60`):** `git diff --stat 2f5a02e60 HEAD -- arch/ drivers/ sound/ include/` enthaelt nur `#62` (`s2mps23_acpm_key.c`, `exynos2100.dtsi` `vgpio_i3c`/`sysreg_vgpio2ap`, `exynos2100-p3s.dts` `s2mps23-keys`) und `v68` (`p3s_rescue_defconfig` USB-Audio). In [exynos2100-p3s.dts](../arch/arm64/boot/dts/exynos/exynos2100-p3s.dts) sind unter `&main_pmic/regulators` ausschliesslich `usb_ldo10` und `usb_ldo12` definiert (kein `vdd_ldo2`/`ldo2`), unter `&hsi2c_19` existieren keine Child-Knoten (kein `cs35l41@40/@41`), und `gpb1` hat keine DT-Verbraucher. (Hinweis zur Abgrenzung: `tsp_io: ldo2` an `i2c@10560000/pmic@60` ist der Touch-PMIC S2DOS05 fuer `s6sy761`, nicht `S2MPS23 vdd_ldo2`.)
   - **Live-Regulator auf `mb011` (`boot_id` `39789e1e-3c5d-4cb7-809d-3dd57b48fdd0`):**
     - `/sys/class/regulator/regulator.12`: `name=ldo2`, `state=disabled`, `uv=1800000`, `users=0`.
     - `/sys/kernel/debug/regulator/regulator_summary`: `ldo2`: `use=0 open=0 bypass=0 opmode=unknown voltage=1800mV`.
     - `/sys/kernel/debug/regulator/firmware:power-management:pmic-main-ldo2/`: `use_count: 0`, `open_count: 0`, `bypass_count: 0`.
   - **Live-DeviceTree / I2C / `dmesg`:** `/sys/firmware/devicetree/base/soc@0/usi@11f100c0/i2c@11f10000/` (`i2c-3`) enthaelt keine Amp-Knoten, `/sys/bus/i2c/devices/` zeigt `i2c-3` ohne `3-0040`/`3-0041`, `/sys/bus/i2c/drivers/cs35l41` hat keine gebundenen Geraete, `dmesg | grep -i -E 'ldo2|cs35l4|gpb1|11f10000'` ist leer.
2. **USB-Audio-Check (host-only, ohne angesteckten USB-DAC):**
   - `dmesg`: `[    0.280293] usbcore: registered new interface driver snd-usb-audio`.
   - `/proc/asound/cards`: `--- no soundcards ---` (`/proc/asound/modules` leer).
   - `lsusb` (`usbutils`) ist im Rootfs nicht installiert; `/sys/bus/usb/devices/` ist leer (kein USB-Host-Geraet / USB-DAC angeschlossen).

## 7. LDO2-Root-Cause: Vendor `s2mps23_regulator.c` vs. `s2mps2x-acpm-regulator.c` (2026-12-07 20:40 CET)

Quellenvergleich zwischen `android_kernel_samsung_universal2100` (`drivers/regulator/s2mps23_regulator.c`, `include/linux/mfd/samsung/s2mps23.h`, `include/linux/mfd/samsung/s2mps23-regulator.h`, `p3s_eur_openx_w01_r22.dts`) und unserem Port ([s2mps2x-acpm-regulator.c](../drivers/regulator/s2mps2x-acpm-regulator.c)) sowie Live-Regmap-Auslese auf `v68` (`39789e1e`):

1. **Register, Gruppe 4 & Spannung (identisch):**
   - Vendor: `S2MPS23_PMIC_REG_L2CTRL = 0x44`, Gruppe 4 (`S2MPS23_LDO_MIN4 = 700000 uV`, `S2MPS23_LDO_STEP4 = 25000 uV`, `VSEL_MASK = 0x3F`).
   - Port: `LDO(2, 0x44, 4)` mit `[4] = { 700000, 25000 }` und `S2MPS2X_VSEL_MASK = GENMASK(5, 0)`.
   - Live auf `v68` (`pmic-main` Reg `0x44`): **`0xec`** (`0b11_101100`); `VSEL = 0x2c (44)` -> `1800000 uV` (`1.8 V`, passt zu Vendor-DTS `1.6 V..1.95 V`). `vdd_ldo2` ist also bereits durch `sboot`/OTP mit `1.8 V` aktiv (`v62`/`v67`/`v68` laufen damit stabil).

2. **Ursache im Opmode-Bitfeld `[7:6]` (`Mode 0x03` vs. `BIT(6)` = `0x40`):**
   - **Vendor (`s2mps23.h:50-63`, `s2mps23_regulator.c:125-190, 1837`):** `[7:6]` ist ein 2-Bit-Opmode (`0x0 = SEC_OPMODE_OFF`, **`0x1 = SEC_OPMODE_SUSPEND` = "changed by PWREN pin"**, `0x2 = SEC_OPMODE_MIF/LOWPOWER`, **`0x3 = SEC_OPMODE_ON` = Always-ON**). `s2mps23_pmic_probe()` initialisiert `opmode[id] = enable_mask` (`0xC0` = `0x3 << 6`), und `p3s_eur_openx_w01_r22.dts:1027-1035` setzt fuer `LDO2` explizit `regulator-initial-mode = <0x03>;` + `regulator-always-on`. `s2m_is_enabled_regmap()` prueft `(val & 0xC0) != 0` (erkennt `0xec` als **ON**), und `s2m_enable()` schreibt `0xC0` (Mode `0x03`), laesst `0x44` also auf `0xec`.
   - **Port (`s2mps2x-acpm-regulator.c:10-12, 32-33, 92-98, 191-193`):** Setzt `S2MPS2X_ENABLE_MASK = GENMASK(7, 6)` (`0xC0`) und **`S2MPS2X_ENABLE_ON = BIT(6)` (`0x40` = `0x1 << 6`)** mit generischem `regulator_is_enabled_regmap` / `regulator_enable_regmap` (`drivers/regulator/helpers.c:44-45, 72`):
     1. `regulator_is_enabled_regmap()` prueft `(val & 0xC0) == 0x40`. Fuer Bootloader-Wert `0xec` (`0b11_101100`) schlaegt das fehl (`0xc0 != 0x40`) -> **`ldo2` wird faelschlich als `disabled` gemeldet** (sichtbar auf `v68`: `/sys/class/regulator/regulator.12/state = disabled` trotz `0x44 = 0xec`).
     2. Sobald `ldo2` aktiviert wird — per `cs35l41` `VA-supply` (`v63`/`v64`), `amp-r/l-reset` `vin-supply` (`v65`) oder `regulator-boot-on`/`always-on` (`v66`, `drivers/regulator/core.c:1665`) — ueberschreibt `regulator_enable_regmap()` die Bits `[7:6]` von **`0b11` (`0xec`, Mode `0x03` Always-ON)** auf **`0b01` (`0x6c`, Mode `0x01` `SEC_OPMODE_SUSPEND` / `PWREN`-gesteuert)**!

3. **Abgleich mit allen vier Bootloop-Tests (`v63`–`v66`) & Folgerung:**
   - Alle vier fehlgeschlagenen Builds (`v63` `dcca35986`, `v64` `556c3a93b`, `v65` `7b131d2e2`, `v66` `23b97e7d0`) haben gemeinsam, dass Linux `enable()` auf `ldo2` aufrief und `Reg 0x44` damit auf `0x6c` (`0b01` = `SEC_OPMODE_SUSPEND`) umschrieb -> Reset nach ~6–20 s (`pstore` leer).
   - Im Gegentest blieben sowohl `0xec` (`0b11`, Always-ON auf `v62`/`v67`/`v68`) als auch `0x2c` (`0b00`, OFF nach `echo 3-0040/3-0041 > unbind` -> `cs35l41_remove()` -> `regulator_bulk_disable()` in `v63`/`v64`) stabil.
   - *(Inferenz zur Reset-Verzoegerung ~6–20 s, da S2MPS23-Datenblatt/pstore fehlt:)* Im Mode `0x01` (`SEC_OPMODE_SUSPEND`) haengt `LDO2` am `PWREN`/`CONTROL_SEL`-Gating (`pmic-main` `0xa6..0xba` ist auf `mb011` identisch zur Vendor-DT gesetzt), wodurch ein Power-/Idle-Uebergang nach Rescue-Start das `LDO2`-Pin-Signal umschaltet bzw. eine Rail-/Fault-Reaktion ausloest.
   - **Sollloesung (nur Befund, noch kein Kernel-Patch/Build):** In `s2mps2x-acpm-regulator.c` muss fuer S2MPS23 `[7:6]` als 2-Bit-Opmode behandelt werden (`SEC_OPMODE_ON = 0x3 << 6 = 0xC0` statt `BIT(6)`, `is_enabled` als `(val & 0xC0) != 0` wie im Vendor-Treiber, sowie `of_map_mode`/`set_mode` entsprechend Vendor). Solange das nicht geaendert und separat verifiziert ist, bleibt `ldo2` in DT ausgeschaltet.

## 8. Einzelschritt-Fix (`v69-s2mps23-opmode`, 2026-12-07 21:08 CET)

- **Aenderung in [s2mps2x-acpm-regulator.c](../drivers/regulator/s2mps2x-acpm-regulator.c):**
  - 2-Bit-Opmode-Konstanten analog Vendor `s2mps23` eingefuehrt: `S2MPS2X_OPMODE_OFF = 0x0`, `S2MPS2X_OPMODE_SUSPEND = 0x1`, `S2MPS2X_OPMODE_LOWPOWER = 0x2`, `S2MPS2X_OPMODE_ON = 0x3`.
  - `S2MPS2X_ENABLE_ON` von `BIT(6)` (`0x40`, Mode `0x01`) auf `FIELD_PREP(S2MPS2X_ENABLE_MASK, S2MPS2X_OPMODE_ON)` (`0xC0`, Mode `0x03`, Always-ON) geaendert. Damit schreiben und pruefen `regulator_enable_regmap()` / `regulator_is_enabled_regmap()` konsistent Mode `0x03` (`0xC0`).
  - Bestehende LDO-Maske (`GENMASK(7, 6)` / `GENMASK(5, 0)`), Spannungsgruppen (`[1..4]`), DT (`exynos2100-p3s.dts`: weiterhin ohne `vdd_ldo2`/`cs35l41`/`gpb1`/`ldo2`) und SSH-Geraetestand bleiben unveraendert.
- **Paket:** `v69-s2mps23-opmode` (`BOOT-READY` vor Korrektur 21:19 erzeugt -> **`FLASH-REQUEST.txt` auf `CANCELLED / DO-NOT-FLASH` gesetzt**, nicht geflasht; siehe §9).

## 9. Read-only Systemaudit: Betroffene Regulatoren & Risiken eines Opmode-Fixes (2026-12-07 21:19 CET)

*Hinweis zu vor der 21:19-Korrektur entstandenen Artefakten:* Commit `f77f04bec` (`s2mps2x-acpm-regulator.c` `S2MPS2X_ENABLE_ON=0xC0`, `verify.sh`, `docs/`) wurde bereits vor Eingang der Korrektur um 21:17 gepusht und `/home/gregor/phone-second-life-data/mb011/images/v69-s2mps23-opmode/boot.img` (`da6e5988...`) erzeugt; dessen `FLASH-REQUEST.txt` wurde auf `CANCELLED / DO-NOT-FLASH` umgestellt. Im aktuellen Read-only-Anschlussaudit (SSH `192.168.178.155` auf laufendem `v68`, `boot_id` `39789e1e-3c5d-4cb7-809d-3dd57b48fdd0`, Uptime `1:39`) wurden **keine** Kernel-/DT-/Regulator-Schreibzugriffe vorgenommen.

### 9.1 Bestandsaufnahme auf `v68` (`pmic-main` S2MPS23 + `pmic-sub` S2MPS24)

Beide PMICs teilen sich [s2mps2x-acpm-regulator.c](../drivers/regulator/s2mps2x-acpm-regulator.c). Im Port (`v68`-Stand mit `S2MPS2X_ENABLE_ON = BIT(6) = 0x40`) sind genau **3** ACPM-LDOs ueber DT-Verbraucher angebunden:
- `usb_ldo10` (`pmic-main` Reg `0x4d = 0x4a`, `0b01`, `850 mV`, `10c00000.phy-dvdd-usb20`, `users=1`) — Vendor-DT `initial-mode = <0x03>`
- `usb_ldo12` (`pmic-main` Reg `0x4f = 0x68`, `0b01`, `1700 mV`, `10c00000.phy-vddh-usb20`, `users=1`) — Vendor-DT `initial-mode = <0x03>`
- `usb_ldo6s` (`pmic-sub` Reg `0x45 = 0x70`, `0b01`, `3300 mV`, `10c00000.phy-vdd33-usb20`, `users=1`) — Vendor-DT `initial-mode = <0x03>`

Alle uebrigen LDOs (`LDO1..33` auf `S2MPS23`, `LDO1S..23S` auf `S2MPS24`) besitzen auf `v68` keinen DT-Knoten (`constraints == NULL`):
1. **14 von 33 `S2MPS23`-LDOs + 5 von 23 `S2MPS24`-LDOs stehen im Bootloader-Register auf Mode `0b11` (`0xC0`, `Mode 0x03`, Always-ON)** und werden unter `v68` (`val == 0x40`) im sysfs **faelschlich als `state=disabled`** gemeldet:
   - `pmic-main`: `LDO1` (`0x43=0xda`), `LDO2` (`0x44=0xec`), `LDO6` (`0x49=0xd0`), `LDO7` (`0x4a=0xce`), `LDO8` (`0x4b=0xda`), `LDO9` (`0x4c=0xca`), `LDO11` (`0x4e=0xe8`), `LDO13` (`0x50=0xc6`), `LDO17` (`0x54=0xd4`), `LDO19` (`0x57=0xe8`), `LDO22` (`0x5a=0xec`), `LDO23` (`0x5b=0xec`), `LDO29` (`0x61=0xec`), `LDO31` (`0x63=0xec`).
   - `pmic-sub`: `LDO1S` (`0x40=0xd0`), `LDO4S` (`0x43=0xe6`), `LDO11S` (`0x4a=0xe6`), `LDO14S` (`0x4d=0xe6`), `LDO18S` (`0x51=0xe8`).
2. **5 `S2MPS23`-LDOs + 7 `S2MPS24`-LDOs stehen im Live-Register auf Mode `0b01` (`0x40`, `Mode 0x01`, `SEC_OPMODE_SUSPEND`/PWREN)** und erscheinen unter `v68` als `state=enabled`:
   - `pmic-main`: `LDO3` (`0x45=0x4e`), `LDO4` (`0x46=0x56`), `LDO10` (`0x4d=0x4a`), `LDO12` (`0x4f=0x68`), `LDO33` (`0x65=0x50`).
   - `pmic-sub`: `LDO2S` (`0x41=0x52`), `LDO3S` (`0x42=0x50`), `LDO5S` (`0x44=0x66`), `LDO6S` (`0x45=0x70`), `LDO7S` (`0x46=0x40`), `LDO8S` (`0x47=0x40`), `LDO22S` (`0x55=0x50`).
3. **Abweichungen zwischen Bootloader-Istzustand und Vendor-DT (`p3s_eur_openx_w01_r22.dts`):**
   - `LDO6`, `LDO8`, `LDO9`, `LDO11`, `LDO22`, `LDO31` sowie `LDO1S`, `LDO4S`, `LDO14S` starten ab Bootloader als **`0b11` (Always-ON)**, waehrend die Vendor-DT fuer sie `regulator-initial-mode = <0x01>` (+ `regulator-always-on`) setzt.
   - `LDO10`, `LDO12`, `LDO6S` (alle 3 USB-LDOs) tragen in der Vendor-DT `initial-mode = <0x03>`, laufen auf `v68` wegen `BIT(6)` aber mit **`0b01`** (`0x4a`/`0x68`/`0x70`).

### 9.2 Risiken eines spaeteren Opmode-Fixes fuer andere Rails (Code- & Datenbasis)

1. **Aktive USB-PHY-Rails (`usb_ldo10`, `usb_ldo12`, `usb_ldo6s`) beim Umschalten `0x40 -> 0xC0`:**
   - Ein globaler Fix mit `ENABLE_ON = 0xC0` laesst `exynos5-usb3drd_phy` beim naechsten Boot `0xC0` statt `0x40` in alle drei aktiven USB-LDOs schreiben (inkl. `S2MPS24 LDO6S`). Zwar stimmt `0x03` mit der Vendor-DT ueberein, praktisch getestet ist auf dem Port bisher aber ausschliesslich `0x40` (`v62`/`v67`/`v68`); bei unerwartetem PMIC-/USB-PHY-Verhalten waeren USB-NCM/ACM (`172.16.42.2`) betroffen.
2. **Dilemma in `is_enabled()` (`val == 0xC0` vs. `(val & 0xC0) != 0`):**
   - **Bei strengem `val == 0xC0` (`regulator_is_enabled_regmap` mit `enable_val = 0xC0`):** Alle 12 unter `v68` auf `0b01` laufenden Rails (`LDO3/4/33`, `LDO2S/3S/5S/7S/8S/22S` sowie `LDO10/12/6S` vor PHY-Enable) werden nun umgekehrt als **`disabled`** angezeigt; ausserdem wuerde ein zukuenftiger DT-Verbraucher einer `0x01`-Rail (`LDO6/8/9/11/22/31/1S..4S/14S/22S`) beim Enable zwangsweise auf `0x03` (`Always-ON`, ohne `PWREN`-Gating) umgestellt.
   - **Bei `(val & 0xC0) != 0` wie im Vendor-Treiber (`s2m_is_enabled_regmap()`):** `_regulator_enable()` ([core.c:3158-3182](../drivers/regulator/core.c)) ueberspringt `ops->enable()`, sobald `_regulator_is_enabled() > 0` meldet. Eine Rail, die ab Bootloader in `0b01` startet (`LDO10/12/6S` oder eine `PWREN`-Rail), wuerde beim `enable()` daher **nicht** auf `0x03` angehoben, solange `set_mode()`/`of_map_mode()` fehlen.
3. **Fehlendes `of_map_mode` / `set_mode` fuer zukuenftige DT-Rails (`0x01` vs. `0x03`):**
   - Die Vendor-DT unterscheidet pro Rail gezielt zwischen `initial-mode = <0x01>` (`PWREN`-abhaengig fuer SoC-/Suspend-Domaenen) und `<0x03>` (`Always-ON`). Ohne `of_map_mode`/`set_mode` zwingt eine globale `ENABLE_ON`-Konstante entweder alle neu verdrahteten Rails in `0x03` (Verlust von `PWREN`-Gating / hoeherer Standby-Strom) oder bei `0x40` in `0x01` (Absturzgefahr wie bei `LDO2`).
4. **`regulator_late_cleanup()` nach 30 s (`drivers/regulator/core.c:6806-6848`) fuer `0b11`-Bootloader-Rails:**
   - Solange eine Rail keinen DT-Knoten besitzt (`constraints == NULL`), laesst `regulator_late_cleanup()` sie unberuehrt. Wird kuenftig eine `0b11`-Bootloader-Rail (`LDO1`, `LDO6..9`, `LDO11`, `LDO13`, `LDO19`, `LDO22/23/29/31`, `LDO1S/4S/14S/18S`) in den DT aufgenommen, **ohne** `regulator-always-on` (oder aktiven Consumer binnen 30 s) zu setzen, schaltet `regulator_late_cleanup()` sie nach 30 s hart auf `0x00` (`OFF`) ab, sobald `is_enabled()` `0b11` als `true` erkennt (unter `v68` wurde dies bisher durch den `disabled`-Fehlbericht maskiert).
5. **Verbleibende Unsicherheiten (nicht read-only klaerbar):**
   - Exakte Lasten hinter nicht in der Vendor-DT dokumentierten aktiven Rails (`LDO3`, `LDO4`, `LDO7`, `LDO17`, `LDO33`, `LDO11S`) und EVT1-`CONTROL_SEL`-Zuordnung fuer `LDO2` (kein S2MPS23-Datenblatt im Tree).
   - Ob `v69-s2mps23-opmode` (`f77f04bec`) auf Hardware sauber mit `usb_ldo10/12/6s` in `0xC0` bootet (ungetestet, Paket zurueckgezogen) und ob `cs35l41@40/@41` bei unveraendertem `0x44 = 0xec` neben `VA-supply` keine weitere Ursache (z. B. `gpb1`, I2C/ABOX-Reset) mehr ausloest.

## 10. ABOX-Treiber-Inventur & Portierungsaufwand gegen Mainline 7.3 (2026-12-07 22:40 CET)

Quellenabgleich gegen `android_kernel_samsung_universal2100` (`exynos2100-p3sxxx_defconfig`, `exynos2100.dts`, `p3s_eur_openx_w01_r22.dts`, `sound/soc/samsung/`) und Mainline 7.3 (`sound/soc/samsung/`, `sound/soc/codecs/cs35l41*`, `clk-exynos2100.c`, `exynos-iommu.c`, `pinctrl-exynos-arm64.c`).

### 10.1 Inventur (`universal2100` / `p3s`)

- **Gesamtumfang `sound/soc/samsung/` im Vendor-Tree:** **82.154 LoC** (`abox/` 62 Dateien / `52.116 LoC`, `vts/` 33 Dateien / `11.941 LoC`, Top-Level-Dateien `18.097 LoC`).
- **Aktiver `p3s`-ABOX-Satz** (`CONFIG_SND_SOC_SAMSUNG_ABOX=m`, `ABOX_VERSION=0x30101`, `V3_1=y`, `UDMA=y`): **54 Dateien / 39.782 LoC** in `sound/soc/samsung/abox/` plus **798 LoC** Header (`include/sound/samsung/{abox,abox_ipc}.h`, `uapi/sound/sounddev_abox.h`):
  - **Core, GIC, IPC & Failsafe:** `abox.c` (`4.059`), `abox.h` (`894`), `abox_core.c/.h` (`738`/`100`), `abox_gic.c/.h` (`417`/`138`), `abox_ipc.c/.h` (`314`/`72`), `abox_msg.c/.h` (`217`/`139`), `abox_shm.c/.h` (`62`/`57`), `abox_failsafe.c/.h` (`179`/`37`).
  - **SoC, ASoC-Component & Topology:** `abox_soc.c/.h` + `abox_soc_31.h` (`2.352`/`93`/`2.476`), `abox_cmpnt.c/.h` (`7.566`/`224`), `abox_tplg.c/.h` (`1.592`/`55`), `abox_effect.c/.h` (`313`/`182`), `abox_atune.c/.h` (`2.273`/`68`), `abox_qos.c/.h` (`507`/`280`).
  - **DMA & UAIF-Interfaces:** `abox_dma.c/.h` (`2.190`/`450`), `abox_rdma.c` (`2.677`), `abox_wdma.c` (`1.245`), `abox_vdma.c/.h` (`934`/`55`), `abox_udma.c/.h` (`717`/`29`), `abox_if.c/.h` (`1.203`/`80`, `UAIF0..6`/`DSIF`/`SPDY`).
  - **Debug/Modem/Ion:** `abox_dbg.c/.h` (`1.312`/`107`), `abox_dump.c/.h` (`1.092`/`91`), `abox_log.c/.h` (`418`/`57`), `abox_proc.c/.h` (`259`/`130`), `abox_ion.c/.h` (`225`/`79`), `abox_vss.c/.h` (`147`/`39`), `abox_pci.c/.h` (`227`/`29`), `abox_util.c/.h` (`296`/`208`), `abox_memlog.h` (`82`).
- **Machine-Treiber & Codecs:**
  - Machine-Treiber: `sound/soc/samsung/unbound_prince.c` (**1.655 LoC**, `compatible = "samsung,unbound-prince"`, bindet `12` RDMA, `8` WDMA, `UAIF0..6`, optional `VTS`/`DP`).
  - Speaker-Amps (`cs35l40`): Vendor `sound/soc/codecs/cs35l41*` + `bigdata_cs35l41_sysfs_cb.*` (**4.654 LoC**); Mainline 7.3 enthaelt bereits `cs35l41.c/.h` + `cs35l41-lib.c` + `cs35l41-i2c.c` + `cs35l41-spi.c` (**3.326 LoC**), benoetigt fuer `p3s` aber weiterhin die PMIC/Reset-Vorbedingungen (`vdd_ldo2`, `gpb1-0/3`) sowie Cirrus-Firmware/Tuning (`cs35l40-bot`/`rcv`).

### 10.2 Abhaengigkeiten & Mainline-7.3-Luecken

1. **CMU_AUD & `pd-aud`:** Fehlen in Mainline `clk-exynos2100.c` und [exynos2100.dtsi](../arch/arm64/boot/dts/exynos/exynos2100.dtsi). Vendor `pd-aud@15861880` (`exynos2100.dts:3000`) benoetigt `cmu_id = <0x18c00000>`, `need_smc = <0x18d10204>` und `flexpmu_cal_local_exynos2100.h` (`PLL_AUD0/1`, Divider & Save/Restore); `abox@18c50000` verlangt 7 Clocks (`pll`, `pll1`, `audif`, `bus`, `cnt`, `cp_pcmc`, `aud_pcmc`).
2. **IOMMU (`sysmmu_d_aud @ 0x18d50000`):** Mainline besitzt [exynos-iommu.c](../drivers/iommu/exynos-iommu.c), aber im Port-DT fehlt `sysmmu@18d50000` (`samsung,sysmmu-v8`, `sysmmu,secure-irq`). Vendor `abox.c`/`abox_dma.c` mappen direkt ueber `iommu_map()`/`iommu_unmap()` auf `abox_iommu_domain` samt `exynos-s2mpu` und `<linux/ion.h>` (`abox_ion.c`).
3. **ACPM / PMU / TZ-SMC & Firmware-Loader (kritischster Blocker):**
   - `abox@18c50000` mappt `mailbox_apm` (`0x15500000`); `abox_core.c` steuert beide Calliope-CA32-Kerne per `exynos_pmu_update`/`read` (`0x36c0..0x3724`).
   - `abox_gic.c` (`36-46, 61-71`) und `abox_core.c` (`433-453, 529`) rufen Samsung-EL3-SMC-Funktionen auf (`exynos_smc`, `exynos_smc_readsfr`, `imgloader` -> `exynos_verify_subsystem_fw()` / `exynos_request_fw_stage2_ap()`), da `abox-firmware-sram0` (`calliope_sram.bin`) mit **`samsung,fw-signed`** markiert ist; zusaetzlich werden `calliope_dram.bin`, `calliope_sram_2.bin`, `calliope_dram_2.bin` sowie `abox-ext-bin` (`dax_param.bin`, `AP_AUDIO_SLSI.bin`, `SoundBoosterParam.bin`, usw.) geladen.
4. **Pinctrl & Vendor-APIs:** `aud-i2s0..5` (`pinctrl@10730000` PERIC1 / `pinctrl@15850000` ALIVE) fehlen im Port; zudem nutzt `abox/` **12** Vendor-Kernel-Header ohne Mainline-Entsprechung (`exynos-itmon`, `exynos-modem-ctrl`, `exynos_pm_qos`, `exynos-pmu-if`, `exynos-s2mpu`, `exynos-sci`, `exynos-smc`, `imgloader`, `memlogger`, `sysevent`, `linux/ion.h`, `sound/sec_adaptation.h`).

### 10.3 Bewertung & Empfehlung

- **Direkter ABOX-Vollport (`39,8 kLoC` + `unbound_prince` `1,7 kLoC` + `imgloader`/S2MPU/SMC/`ion`): NEIN.** Unverhaeltnismaessig hoher Portierungsaufwand (mehrere Wochen bis Monate) und hohes Risiko durch EL3-SMC/S2MPU-Verifikation der signierten Calliope-Firmware sowie enge Kopplung an `cal-if`/`pd-aud`/`exynos-pmu`. Mainline 7.3 bietet nur `i2s`/`idma`/`spdif` fuer aeltere Exynos-SoCs.
- **Zwischenloesung (aktuell auf `v68` nutzbar):** **BT-A2DP** (verifiziert auf `v68`: `hci0`, WirePlumber/PipeWire `sbc`/`aptx`/`ldac`/`opus`/`lc3`, 19 MediaEndpoints) und **USB-C Audio / USB-DAC** (`CONFIG_SND_USB_AUDIO=y` aktiv in `v68`, DAC-Test ausstehend).
- **Vorgeschlagene Teil-Issues bei spaeterem Ausbau:**
  1. *PMIC/Amp-Voraussetzung:* Saubere S2MPS23/S2MPS24 2-Bit-Opmode-Unterstuetzung (`of_map_mode`/`set_mode` + `is_enabled` ohne Regressionen) und verifiziertes Probe der `cs35l40@40/@41` (`HSI2C19`, `gpb1-0/3`).
  2. *SoC-Basis Audio:* `CMU_AUD` (`0x18c00000`), `pd_aud` (`0x15861880`, SMC-Bedarf pruefen), `sysmmu_aud` (`0x18d50000`) und `aud-i2s0`-Pinctrl in Mainline 7.3.
  3. *Calliope-Spike / Minimal-ABOX:* Klaerung von signierter `calliope_sram.bin`-Ladung (`imgloader`/SMC/S2MPU) bzw. Machbarkeit eines minimalen `abox_core` + `abox_gic` + 1× `RDMA` + 1× `UAIF0` (ohne `atune`/`effect`/`vss`/`ion`/`dbg`).
  4. *Machine/Codec-Integration:* Schlanker ASoC-Machine-Treiber (`simple-audio-card` oder Minimal-Card statt `unbound_prince.c`) + Cirrus `cs35l40`-Firmware/Tuning auf Mainline `cs35l41`.

## 11. Aktuelle Live-Verifikation & naechster Schritt (#60, 2026-12-07 23:24 CET)

Read-only Messung per SSH auf dem laufenden Debian (`mb011`, `192.168.178.155`, ohne DAC anzustecken und ohne Einstellungs-/Hardware-Aenderungen):

- **Boot-ID & Kernel:** `33416fbc-1aca-46cf-9ec2-2db216c66c03`, `Linux mb011 7.3.0-p3s-rescue #1 SMP PREEMPT 1796667960 aarch64 GNU/Linux` (`v68`, `uptime 22:24:18 up  2:02,  2 users`).
- **USB-Audio-Kconfig & ALSA-Status:** `zgrep CONFIG_SND_USB_AUDIO /proc/config.gz` liefert `CONFIG_SND_USB_AUDIO=y` (`# CONFIG_SND_USB_AUDIO_MIDI_V2 is not set`). `/proc/asound` (`cards`, `devices`, `hwdep`, `modules`, `pcm`, `timers`, `version`) und `/dev/snd/timer` sind aktiv; `/proc/asound/cards` meldet `--- no soundcards ---` (`/proc/asound/modules` leer), da kein USB-DAC angesteckt ist.
- **BT-A2DP-Status:** `hci0` (`Broadcom Corporation`, `43:89:00:00:1F:AC`, `HCI 5.2`, `UP RUNNING`, `Powered: yes`, `UUIDs`: `Audio Source` `0000110a`, `Audio Sink` `0000110b`, `A/V Remote Control` `0000110e`/`0000110c`, `Handsfree` `0000111f`/`0000111e`, `bluetoothctl devices` leer). `bluetoothd[454]` registrierte **19 MediaEndpoints** (`sender=:1.18`):
  - `A2DPSource` (13): `ldac`, `aptx_hd`, `aptx`, `opus_g`, `sbc`, `aptx_ll_1`, `aptx_ll_0`, `aptx_ll_duplex_1`, `aptx_ll_duplex_0`, `faststream`, `faststream_duplex`, `opus_05`, `opus_05_duplex`
  - `A2DPSink` (6): `aptx_hd`, `aptx`, `opus_g`, `sbc`, `opus_05`, `opus_05_duplex`
- **PipeWire/WirePlumber-Steuerung:** `pactl` ist nicht installiert (`pactl: not installed`); `wpctl status` (UID `1000` `rescue`) zeigt `PipeWire 'pipewire-0' [1.4.2]`, `WirePlumber [pid:583]` und aktiven Default-Sink `*   35. Dummy Output [vol: 0.74]`.

**Naechster logischer Schritt fuer #60:**
1. **Kein lokaler Patch / kein ABOX-Vollport:** ABOX-Vollport bleibt `NEIN`; `vdd_ldo2`/`cs35l41`/`gpb1`/S2MPS23-Opmode werden nicht angefasst.
2. **USB-DAC-Test nur falls Hardware vorhanden:** USB-Audio (`CONFIG_SND_USB_AUDIO=y`) und BT-A2DP (`hci0` + 19 `MediaEndpoint`s inkl. `sbc`/`aptx`/`ldac`) sind auf dem laufenden `v68`-Boot einsatzbereit. Ein praktischer USB-DAC- oder BT-A2DP-Sink-Test erfolgt nur bei verfuegbarem externen Audio-Geraet.
3. **Issue-Aufteilung:** Falls kein externer Audio-Test ansteht, `#60` in die vier Teil-Issues aus Abschnitt 10.3 aufspalten (1. PMIC/Opmode + `cs35l40`-Probe, 2. `CMU_AUD`/`pd_aud`/`sysmmu_aud`/Pinctrl, 3. Calliope-SMC/Minimal-ABOX-Spike, 4. Schlanke Machine/Codec-Integration).

## 12. Issue #67 ABOX SRAM Read-Only Probes (`v81`, 2026-12-08)

Measured via ephemeral out-of-tree `.ko` modules on running `v81` (`efd5f4818`, `boot_id` `b25df144-0bfd-41a7-9198-3195c529ec24`, zero writes, `boot.img` on `sda13` untouched, `pd_aud` `cfg=sts=0x1` + `CMU_AUD` active + `TZPC` `res.a0=0x0` verified):

1. **Single-word probe (`p3s_abox_sram_ro.ko`, `13276.271300`):** `readl(0x18e00000) = 0x14000001`.
2. **8-word probe (`p3s_abox_sram_ro8.ko`, `16898.815109`, `insmod rc=0`, `rmmod rc=0`, 80 s soak `16978.71 s` PASS, `/sys/fs/pstore` empty):**

| Offset | Physical Addr | Measured Word | AArch64 Disassembly / Note |
|---|---|---|---|
| `+0x000000` | `0x18e00000` | `0x14000001` | `b 0x4` (`+0x4`) |
| `+0x000004` | `0x18e00004` | `0x100e3fe0` | `adr x0, 0x1c800` |
| `+0x000008` | `0x18e00008` | `0xd5384241` | `mrs x1, currentel` |
| `+0x00000c` | `0x18e0000c` | `0xf100203f` | `cmp x1, #0x8` (EL2 check) |
| `+0x001000` | `0x18e01000` | `0xb9420022` | `ldr w2, [x1, #512]` |
| `+0x02f2e0` | `0x18e2f2e0` | `0x68185387` | Non-zero data at vendor `handshake-area` offset |
| `+0x032000` | `0x18e32000` | `0x2304f64a` | Non-zero data at `calliope_sram_2` offset (not `0xe59ff018`) |
| `+0x159ffc` | `0x18f59ffc` | `0x00000000` | Zeroed SRAM tail (no `0x504E4943` `CINP` panic tag) |

- **Classification:** **Not** a uniform reset/TZPC constant and **not** Calliope firmware (`calliope_sram.bin` / `calliope_sram_2.bin` start with AArch32 `0xe59ff018`). Words `0x18e00000..+0x0c` (and `+0x001000`) form an **AArch64 bootloader/EL2 entry stub** (`b +0x4; adr x0, +0x1c800; mrs x1, CurrentEL; cmp x1, #0x8`) left resident in ABOX SRAM from boot prior to `abox_core_download_firmware()` zeroing (`memset_io(0)`).

## 13. Persistent BT A2DP Autoconnect Setup (#60)

To reconnect a paired/trusted BT A2DP sink across reboots without storing MAC addresses or pairing keys in Git:

1. **Prerequisites on `mb011`:** `rescue` (`UID 1000`) systemd linger is enabled (`/var/lib/systemd/linger/rescue` in `p3s-rescue/scripts/build-rootfs.sh`), and the target BT audio peer must be paired and trusted once via `p3s-rescue/scripts/p3s-audio-accept.sh --bt-pair <PEER_MAC>`.
2. **Install script & user unit on `mb011` (userspace only, outside Git):**
   ```bash
   sudo install -m 0755 p3s-bt-a2dp-autoconnect.sh /usr/local/bin/p3s-bt-a2dp-autoconnect.sh
   mkdir -p ~/.config/systemd/user ~/.config/p3s
   install -m 0644 p3s-bt-a2dp-autoconnect.service ~/.config/systemd/user/p3s-bt-a2dp-autoconnect.service
   ```
3. **Create out-of-git peer config (`~/.config/p3s/bt-a2dp.conf` or `/etc/p3s/bt-a2dp.conf`):**
   ```ini
   P3S_BT_A2DP_PEER=<PEER_MAC>
   P3S_BT_A2DP_PROFILE=a2dp-sink-sbc
   P3S_BT_A2DP_TIMEOUT=45
   ```
4. **Dry-run & enable:**
   ```bash
   /usr/local/bin/p3s-bt-a2dp-autoconnect.sh --dry-run
   systemctl --user daemon-reload
   systemctl --user enable --now p3s-bt-a2dp-autoconnect.service
   ```

## 14. CS35L40 Firmware/Tuning Path & Host-Side Speaker Enablement Prep (#60 / #68)

1. **Deterministic Cirrus DSP firmware/tuning path (`sound/soc/codecs/cs35l41.c` + `wm_adsp.c`):**
   - Setting `cirrus,subsystem-id = "samsung-p3s";` alongside `sound-name-prefix = "cs35l40-bot"` (`0x40`) and `"cs35l40-rcv"` (`0x41`) in `arch/arm64/boot/dts/exynos/exynos2100-p3s.dts` populates `cs35l41->dsp.system_name` during `cs35l41_get_system_name()` without failing codec probe when `/lib/firmware/cirrus/` is absent.
   - When DSP preload runs via DAPM, `wm_adsp_request_firmware_files()` resolves:
     - `/lib/firmware/cirrus/cs35l41-dsp1-spk-prot-samsung-p3s-cs35l40-bot.{wmfw,bin}`
     - `/lib/firmware/cirrus/cs35l41-dsp1-spk-prot-samsung-p3s-cs35l40-rcv.{wmfw,bin}`
   - No firmware or proprietary Cirrus tuning binaries are stored in Git; any extracted vendor blobs remain strictly in device runtime staging (`/lib/firmware/cirrus/`).
2. **Remaining hardware-gated gap:**
   - `ABOX` CPU DAI / PCM DMA (`ABOX UAIF2` `0x18c50c20`, `ABOX RDMA` `0x18c51000+`, `abox-gic` `0x18cf0000`, `sysmmu_aud` v8 `0x18d50000`) and EL2/EL3 S2MPU permission (`HVC 0xC6000100(idx=4)` vs signed Calliope `0xC6000110`/`0xC6000102`) cannot be exercised without physical `mb011` hardware.

## 15. Safe Loadable Diagnostic Probe (`p3s_abox_probe`, #60)

To verify the remaining EL2/CMU_AUD/ABOX/UAIF2 hardware questions on running `v83` (`7.3.0-p3s-rescue`, `# CONFIG_MODVERSIONS is not set`, `# CONFIG_MODULE_SIG is not set`) without rebuilding or flashing `boot.img`:

1. **Source & guards (`p3s-rescue/modules/p3s_abox_probe/p3s_abox_probe.c`):**
   - **EL2 S2MPU queries (no signed Calliope boot):** reads `0xC6000120` (`CHECK_STAGE2_ENABLE`), `0xC6000121` (`CHECK_S2MPU_ENABLE`), `0xC6000109` (`GET_S2MPU_PD_BITMAP`), then queries `HVC 0xC6000100` (`SET_S2MPU`) for subsystem index `4` (`"AUD"`) with `ATTR_NO_ACCESS (0)` (`(0, 0, 0)` and a temporary 32 KiB zeroed DRAM scratch page). Optional reversible `RW` (`3`) + immediate `NO_ACCESS` (`0`) revert requires explicit `probe_s2mpu_rw=1` (default `0`).
   - **Hard power/clock guards before any `CMU_AUD`/`ABOX` MMIO:** checks `15861880.power-domain` and `18c00000.clock-controller` `pm_runtime_active()` plus PMU `0x15861880`/`0x15861884` `BIT(0)==1`; never force-enables PDs or clocks.
   - **Clock-gated ABOX & UAIF2 reads:** reads `CMU_AUD` (`0x18c00000`) & `SYSREG_AUD` (`0x18c10000`); reads `ABOX` base (`0x18c50000+0x00..0x1c`) only when `ABOX_ACLK` (`0x2010`) and `LHM_AXI_P` (`0x2058`) `BIT(21)==1`, and reads `UAIF2` (`0x18c50c20+0x00..0x0c`) only when `ABOX_BCLK_UAIF2` (`0x2028`) and `RSTNSYNC_UAIF2` (`0x20a0`) `BIT(21)==1`.
   - **Write guard & auto-unload:** `probe_write=0` by default and any single-register test write (`0x18c50c20` idempotent restore) is compiled out unless `CONFIG_P3S_ABOX_PROBE_ALLOW_WRITE` is defined; `init` logs all lines with `p3s_abox_probe:` and returns `-ENODEV` so nothing stays loaded.
2. **Build & execute:**
   - Host cross-build against `/tmp/p3s-v83-out/kbuild`: `make -C /tmp/p3s-v83-out/kbuild M=<build-copy-dir> ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- modules`
   - Wrapper script: `p3s-rescue/scripts/p3s-abox-probe.sh` (`--dry-run` default; `--run <target>` copies `.ko`, runs `insmod` over SSH expecting `-ENODEV`, captures `dmesg` delta, and verifies `lsmod` clean).

## 16. Measured `p3s_abox_probe` Hardware Outcome on `v83` (`2026-12-10`, #60)

Supervisor execution (`p3s-rescue/scripts/p3s-abox-probe.sh --run 192.168.178.155`, log `audio60-logs/abox-probe/run-20261210T013346Z.log`, `boot_id` `6b117458-22f5-4a56-aa6d-ecbbe43f1a08`, `pstore_before=after=0`, `lsmod` clean, returned `-ENODEV`):

- **EL2 S2MPU rejection (`0x702`):** `0xC6000120` = `0x1` (Stage-2 ON), `0xC6000121` = `0x3bffffffffff` (`aud_bit26=1`), and `0xC6000109` = `0x18e1c00079ed5`, whereas `HVC 0xC6000100` (`SET_S2MPU`, `idx=4` `"AUD"`) returned `a0=0x702 a1=0x4` on both `sz=0` (`0, 0, 0`) and valid DRAM `pa=0x000000090e050000` (`sz=0x8000`, `NO_ACCESS`). Unlike `PCIE_GEN2` (`idx=7`), HARX EL2 rejects AP-direct `SET_S2MPU` (`0x702`) for `AUD`, blocking any AP-direct DMA/in-kernel playback path on `v83` without `0xC6000110`/`0xC6000102` (signed Calliope) or EL2 bypass.
- **CMU_AUD & `SYSREG_AUD` clock gating:** With `pd_aud` ON (`cfg=0x1 sts=0x1`), `cmu_aud` reported `opt=0xf1000000`, `mux_uaif2=0x0`, `div_uaif2=0x7`, gates `aclk/irq/lhm_axi_p/xclk` = `0x00300000`, `uaif2 bclk/rstnsync` = `0x00300000`, `qch_aclk/bclk2` = `0x003f0002`, while `sysreg_aud` reported `bus_drcg_en=0x0` and `memclk=0x0` (internal clocks not ungated on running `v83`).
- **Guarded ABOX & UAIF2 reads:** `abox[0x18c50000..+0x1c]` read cleanly (`0x41424f58`, `0x03010100`, followed by six zeros; no UAIF identity reported) and `uaif2[0x18c50c20..+0x0c]` read `0x01880010` followed by three zeros.

## 17. Read-Only CS35L40 Amplifier Verification on `v83` (`2026-12-10`, #60)

Supervisor read-only SSH inspection on `mb011` (`v83`, uptime `8 h`, automated wrapper `p3s-rescue/scripts/p3s-amp-status.sh`):

- **Measured facts:** `i2c-3` (`11f10000.i2c`, `usi@11f100c0` = `HSI2C_19`) exposes DT nodes `cs35l40@40` / `@41` (`3-0040` and `3-0041`, `name=cs35l40`), both **bound** to `/sys/bus/i2c/drivers/cs35l41`; `dmesg` logs `"Cirrus Logic CS35L41 (35a40), Revision: A0"` for both at `~0.4–0.55 s` boot alongside `"cs35l41 3-0041: Subsystem ID not found"` (PR `#98` DT `cirrus,subsystem-id` is in `main` `3b6fe0966` but not yet in running `v83`). No `i2c-tools`/`i2cdetect` is installed in the rootfs.
- **Wrapper contract (`p3s-rescue/scripts/p3s-amp-status.sh`, `--dry-run` default, `--run` read-only):** emits `AMP_RESULT=PASS` only when the remote `verify` stage (`p3s_amp_classify_facts`) confirms both `3-0040` and `3-0041` bound to `cs35l41`; the host enforces a single valid terminal `AMP_RESULT=` marker (`AMP_PASS` exit `0`, missing/malformed/duplicate or unbound -> `AMP_FAIL` exit `1`).
- **What this proves:** Both CS35L40 speaker amplifiers are powered, alive on `HSI2C_19`, and identified (`REVID A0`) completely independently of ABOX.
- **What this does not prove & narrowed blocker:** `/proc/asound/cards` remains empty (no PCM/I2S playback path yet); the sole missing piece for internal speaker audio is the `ABOX`/`UAIF2` I2S backend (`HARX EL2` rejects AP-direct `SET_S2MPU` for `AUD` with `0x702` per §16, and `SYSREG_AUD`/`CMU_AUD` internal audio clocks remain gated on `v83`).

## 18. USB-C Audio Verification Wrapper (`p3s-usb-audio-status.sh`, #60)

While internal speaker playback awaits ABOX/EL2 unblocking, USB-C audio (`CONFIG_SND_USB_AUDIO=y` + `snd-usb-audio`) and BT A2DP remain the active output routes requiring zero ABOX support.

- **Wrapper checks (`p3s-rescue/scripts/p3s-usb-audio-status.sh`, `--dry-run` default, `--run` read-only over SSH):**
  - Verifies `snd-usb-audio` driver (`/sys/bus/usb/drivers/snd-usb-audio`) and `CONFIG_SND_USB_AUDIO` (`/proc/config.gz` + `dmesg`).
  - Collects USB Audio Class (`bInterfaceClass=01`) interfaces in `/sys/bus/usb/devices/*/bInterfaceClass`, `lsusb` (tolerating absence if `usbutils` is not installed), `max77705-typec` bind + `/sys/class/typec/port0/{data_role,power_role}` + USB role switch, `/proc/asound/cards` cross-checked against `/sys/class/sound/cardN/device/driver`, and UID `1000` (`rescue`) PipeWire/WirePlumber `@DEFAULT_AUDIO_SINK@` (read-only, never starting services and tolerating absence).
  - Enforces single-token remote terminal marker validation (`exactly one` valid `USB_AUDIO_RESULT=(READY|NO_HW|FAIL)`).
- **Status semantics:**
  - **`USB_AUDIO_READY` (exit `0`):** Kernel USB audio stack is present and at least one ALSA soundcard in `/proc/asound/cards` is verified via `/sys/class/sound/cardN/device/driver` to be backed by `snd-usb-audio` (non-USB ALSA cards never imply `READY`).
  - **`USB_AUDIO_NO_HW` (exit `0`):** Kernel `snd-usb-audio` and Type-C reporting are healthy, and no USB audio device (`bInterfaceClass=01`) or `snd-usb-audio` ALSA card is attached (`no_usb_audio_device` or `non_usb_card_only`).
  - **`USB_AUDIO_FAIL` (exit `1`):** SSH error, remote stage failure (`stage=<name>`), missing/malformed/duplicate remote marker (`stage=result_marker`), `snd-usb-audio` absent in kernel (`stage=snd_usb_audio`), or a USB audio class device attached on USB with no usable `snd-usb-audio` ALSA card (`stage=alsa_cards reason=usb_audio_device_without_card`).

## 19. Bluetooth A2DP Verification Wrapper (`p3s-bt-audio-status.sh`, #60)

Bluetooth A2DP (`hci0` BCM4389C1 + BlueZ + PipeWire `libspa-bluez5.so`) is the active wireless audio output route requiring zero ABOX/EL2 support.

- **Wrapper checks (`p3s-rescue/scripts/p3s-bt-audio-status.sh`, `--dry-run` default, `--run` read-only over SSH):**
  - Collects kernel BT support (`CONFIG_BT`/`CONFIG_BT_HCIUART*`, `/proc/modules`, `/sys/module/{bluetooth,btusb,btrtl,btintel,btbcm,hci_uart}`, `/sys/class/bluetooth/hci*`), `rfkill` soft/hard block state, read-only `bluetoothd` status (`pgrep`/`systemctl show`, never starts/enables), read-only `bluetoothctl` `show`/`devices Paired|Connected`/`info` (requires `Connected: yes` plus A2DP Audio Sink UUID `0000110b`; never pairs/connects and tolerates missing controller/agent), and UID `1000` PipeWire `libspa-bluez5.so` + live PipeWire `bluez_output.*`/`bluez_sink.*` nodes (never starts services).
  - Enforces single-token remote marker validation (`exactly one` well-formed `BT_AUDIO_RESULT=(READY|NO_HW|FAIL)`) and matches normalized connected peer MACs (`AA_BB_CC_DD_EE_FF`) against PipeWire `bluez_output`/`bluez_sink` node names rather than human descriptions.
- **Status semantics:**
  - **`BT_AUDIO_READY` (exit `0`):** Kernel BT enabled, `rfkill` unblocked, `hci*` controller and `bluetoothd` active, connected A2DP Audio Sink peer (`0000110b`), active PipeWire + `libspa-bluez5.so`, and a MAC-matched `bluez_output`/`bluez_sink` node. (Proves A2DP sink transport wiring, not human audibility.)
  - **`BT_AUDIO_NO_HW` (exit `0`):** BT stack clean (`no_controller`, `bluetoothd_inactive`, `no_connected_a2dp_sink`, `non_audio_peer_only`, or `stale_sink_no_connected_peer` when no connected A2DP sink peer is present).
  - **`BT_AUDIO_FAIL` (exit `1`):** SSH error, remote stage failure (`stage=<name>`), missing kernel BT support, `rfkill` blocked, missing/malformed/duplicate remote marker, or a connected A2DP sink peer whose audio stack is unavailable (`audio_stack_unavailable`, `no_bluez_sink`, `sink_identity_mismatch`).

## 20. Read-Only ACPM & Audio DT/Kernel Probe (`p3s-acpm-audio-status.sh`, #60)

To measure read-only on `v83` (or any running kernel) how far the Exynos ACPM firmware/mailbox interface and the speaker audio DT/driver stack are initialized without `insmod`, firmware loads, or clock/power writes:

- **Wrapper checks (`p3s-rescue/scripts/p3s-acpm-audio-status.sh`, `--dry-run` default, `--run` read-only over SSH):**
  - Reads `/proc/config.gz` (when readable; reports `unknown` cleanly when absent/unreadable rather than confusing unavailable kconfig with proven `unset`) for `CONFIG_EXYNOS_ACPM_PROTOCOL`, `CONFIG_MAILBOX`, `CONFIG_REGULATOR_S2MPS2X_ACPM`, `CONFIG_EXYNOS_ACPM_CLK`, `CONFIG_SND_SOC_SAMSUNG`, `CONFIG_SND_SOC_SAMSUNG_P3S_CS35L40`, and `CONFIG_SND_SOC_CS35L41_I2C`.
  - Inspects sysfs driver binding (`/sys/bus/platform/drivers/exynos-acpm-protocol`, `firmware:power-management/driver` = `exynos-acpm-protocol`, `15900000.mailbox/driver` = `exynos-acpm-mbox`, and ACPM PMIC child bindings under `firmware:power-management/*`).
  - Inspects `/proc/device-tree` read-only for `/firmware/power-management`, `/soc@0/mailbox@15900000`, `pd_aud` (`power-domain@15861880`), `cmu_aud` (`clock-controller@18c00000`), `abox_uaif2` (`audio-controller@18c50c20`), `/sound`, and `cs35l40@40`/`@41` (including optional `cirrus,subsystem-id`, guarding `[ -r ... ]` so missing `v83` properties never emit shell errors).
  - Collects bounded `dmesg` lines matching `acpm`/`mailbox`/`pd_aud`/`cmu_aud`/`abox`/`p3s_cs35l40` via `sudo -n dmesg` (read-only; tolerates absence/permission denial without aborting).
  - Enforces single-token remote terminal marker validation (`exactly one` valid `ACPM_AUDIO_RESULT=(READY|NO_HW|FAIL)`).
- **Status semantics (prerequisite verification only — never claims functioning speaker audio or playback):**
  - **`ACPM_AUDIO_READY` (exit `0`, `scope=prereqs_only`):** `exynos-acpm-protocol` + `exynos-acpm-mbox` bound (`fw=1`), readable kconfig confirms `CONFIG_EXYNOS_ACPM_PROTOCOL` & `CONFIG_SND_SOC_SAMSUNG_P3S_CS35L40`, and all audio DT nodes + `cirrus,subsystem-id` are `okay`/`yes`.
  - **`ACPM_AUDIO_NO_HW` (exit `0`):** One or more prerequisites are absent or unverified: `fw_interface_missing` (`exynos-acpm-protocol` or `exynos-acpm-mbox` unbound/mismatched or `CONFIG_EXYNOS_ACPM_PROTOCOL` `unset`), `audio_nodes_disabled` (FW bound `fw=1`, while DT audio nodes or `CONFIG_SND_SOC_SAMSUNG_P3S_CS35L40` are disabled/absent), or `kconfig_unavailable` (FW bound `fw=1` and DT audio nodes `okay`, while unreadable `/proc/config.gz` prevents verifying build symbols — avoiding false `fw_interface_missing` and false `READY`).
  - **`ACPM_AUDIO_FAIL` (exit `1`):** SSH error, remote stage failure (`stage=<name>`), or missing/truncated/malformed/duplicate remote marker (`stage=result_marker`).

## 21. Measured `v83` ACPM State, Code-Path Evidence & Next Step (#60)

Supervisor execution (`p3s-rescue/scripts/p3s-acpm-audio-status.sh --run 192.168.178.155`, `2026-12-10T02:49:30Z`, log `audio60-logs/acpm-audio-status/run-20261210T024929Z.log`, `boot_id` `6b117458-22f5-4a56-aa6d-ecbbe43f1a08`, exit `0`):

- **Measured outcome:** `ACPM_AUDIO_NO_HW reason=audio_nodes_disabled fw=1 pd_aud=okay cmu_aud=okay cs35l40=okay subsys_id=no abox_uaif2=absent sound=absent snd_cfg=unset`.
- **What the bound ACPM interface actually proves (checked-in kernel evidence):**
  - `exynos_mbox_driver` (`drivers/mailbox/exynos-mailbox.c`: `exynos_mbox_probe()`, `.name = "exynos-acpm-mbox"`) is bound to `15900000.mailbox`, and `acpm_driver` (`drivers/firmware/samsung/exynos-acpm.c`: `acpm_probe()`, `acpm_channels_init()`, `.name = "exynos-acpm-protocol"`) is bound to `firmware:power-management`.
  - `acpm_probe()` initialized 15 polling APM channels (`chan[0..14]`) and populated `s2mps2x-acpm-regulator` PMIC regulator children plus `s2mps23-acpm-keys`. This proves the AP-to-APM mailbox/shmem transport is functional for **`exynos_acpm_driver_ops`** (`include/linux/firmware/samsung/exynos-acpm-protocol.h`: `.dvfs`, `.pmic`, `.tmu`).
- **No audio-specific ACPM request path exists in this tree:**
  - `acpm_exynos2100` (`drivers/firmware/samsung/exynos-acpm.c`) leaves `.acpm_clk_dev_name = NULL` (`# CONFIG_EXYNOS_ACPM_CLK is not set`, and `drivers/clk/samsung/clk-acpm.c` only registers `"gs101-acpm-clk"`).
  - Neither `exynos_pm_domains` (`drivers/pmdomain/samsung/exynos-pm-domains.c`: `exynos_pd_probe()`, `__exynos_pd_power_locked()`, `exynos_pd_tzpc_smc()` using PMU MMIO + EL3 `SMC 0x82000410`, observed at boot with `res.a0=0x0`), nor `cmu_aud` (`drivers/clk/samsung/clk-exynos2100.c`: `exynos2100_cmu_probe()`, `aud_cmu_info`, `exynos2100_enable_qch()`), nor `sound/soc/samsung/p3s_cs35l40.c` invokes `devm_acpm_get_by_*()` or `acpm_ops`.
- **What remains unknown on `v83`:**
  - Binding `exynos-acpm-protocol` + `exynos-acpm-mbox` proves only PMIC/mailbox readiness; it does **not** prove whether firmware APM channels expect audio power/clock commands (e.g. from downstream ABOX/Calliope flows), nor does it test the pending `main` speaker stack (`PR #98` `cirrus,subsystem-id`, `PR #99` `abox_uaif2`/`sound`, `PR #100`/`#101` `p3s_cs35l40`) which is absent on running `v83`.
  - Meanwhile §16 (`run-20261210T013346Z.log`) already measured that `HARX EL2` rejects AP-direct `HVC 0xC6000100` (`SET_S2MPU`, `idx=4` `"AUD"`) with `a0=0x702`, and `SYSREG_AUD` `bus_drcg_en`/`memclk` remain `0x0`.
- **Best concrete next step & risk:** Keep BT A2DP (§19) and USB-C audio (§18) as the active zero-ABOX audio paths. For internal speakers (`#60`/`#68`), resolving the **HARX EL2 S2MPU gate (`0x702`)** (signed Calliope boot via `0xC6000110`/`0xC6000102` or EL2 bypass) must precede or accompany any next test kernel enabling `abox_uaif2`/`sound`/`p3s_cs35l40`; blindly forcing ABOX/ACPM/clock state changes without EL2/Calliope clearance risks bus hangs, SErrors, or watchdog resets.

## 22. Speaker-Path Decision Record (`v83` Measured Baseline, #60 / #68)

Baseline state on `mb011` (`boot_id` `6b117458-22f5-4a56-aa6d-ecbbe43f1a08`, kernel `7.3.0-p3s-rescue` `v83`, rootfs `omnipha-debs-v16`, uptime `~9h22`):

1. **What is already proven on running `v83` (read-only logs):**
   - **Speaker amps (§17, `audio60-logs/amp-status/run-20261210T023837Z.log`):** Both `cs35l40@40` (`3-0040`) and `cs35l40@41` (`3-0041`) are bound to `cs35l41` (`cs35l41_i2c_probe()`, `cs35l41_component_probe()`), with readable regmap (`0x00035a40`, `0x000000a0` / `REVID A0`) and expected `"Subsystem ID not found"` (`device_property_read_string(cs35l41->dev, "cirrus,subsystem-id", ...)` in `sound/soc/codecs/cs35l41.c`); `/proc/asound/cards` reports `--- no soundcards ---`.
   - **ACPM mailbox & protocol (§20–§21, `audio60-logs/acpm-audio-status/run-20261210T025834Z.log`):** Single valid marker `ACPM_AUDIO_NO_HW reason=audio_nodes_disabled fw=1 acpm_cfg=y pd_aud=okay cmu_aud=okay cs35l40=okay subsys_id=no abox_uaif2=absent sound=absent snd_cfg=unset`. `exynos_mbox_probe()` (`drivers/mailbox/exynos-mailbox.c`) binds `15900000.mailbox` (`exynos-acpm-mbox`) and `acpm_probe()`/`acpm_channels_init()` (`drivers/firmware/samsung/exynos-acpm.c`) bind `firmware:power-management` (`exynos-acpm-protocol`) with `s2mps2x-acpm-regulator` children (`exynos_acpm_driver_ops`: `.dvfs`, `.pmic`, `.tmu`). No audio-specific ACPM request path exists in-tree (`acpm_exynos2100.acpm_clk_dev_name == NULL`; `exynos_pd_tzpc_smc()` handles `pd_aud` via EL3 SMC; `exynos2100_cmu_probe()`/`exynos2100_enable_qch()` handle `cmu_aud`; `sound/soc/samsung/p3s_cs35l40.c` does not call ACPM).
   - **EL2 S2MPU rejection & ABOX/UAIF2 clock state (§16, `audio60-logs/abox-probe/run-20261210T013346Z.log`):** `p3s_probe_hvc_queries()` (`p3s-rescue/modules/p3s_abox_probe/p3s_abox_probe.c`) proved Stage-2 ON (`0xC6000120=0x1`), AUD S2MPU enabled (`0xC6000121` `aud_bit26=1`), and `HVC 0xC6000100` (`SET_S2MPU`, `idx=4`) rejected with `a0=0x702 a1=0x4`. Under `p3s_check_aud_power_guards()` (`pd_aud` `cfg=sts=0x1`), `p3s_probe_mmio()` observed `cmu_aud` SFR gates `0x00300000` (`mux_uaif2=0x0`, `div_uaif2=0x7`, `qch_aclk/bclk2=0x003f0002`), `sysreg_aud` `bus_drcg_en=0x0`/`memclk=0x0`, and static `abox[0x18c50000]=0x41424f58`, `uaif2[0x18c50c20]=0x01880010` readouts with zero PCM/DMA activity.
   - **USB-C audio & BT A2DP (§18–§19, `audio60-logs/usb-audio/run-20261210T023836Z.log`, `audio60-logs/bt-audio/run-20261210T022848Z.log`):** Both host-ready stacks report `NO_HW` cleanly with no attached sink (`USB_AUDIO_NO_HW reason=no_usb_audio_device` with `snd-usb-audio` + `max77705-typec`; `BT_AUDIO_NO_HW reason=no_connected_a2dp_sink` with `hci0` + `bluetoothd` + `rfkill` unblocked + PipeWire `libspa-bluez5.so`).

2. **What merged `main` (PRs `#98`–`#101`) adds over `v83` — and why it still cannot play speaker audio:**
   - Merged `main` adds `cirrus,subsystem-id = "samsung-p3s";` (`arch/arm64/boot/dts/exynos/exynos2100-p3s.dts`, `#98`), DT schemas plus `abox_uaif2` (`0x18c50c20` in `exynos2100.dtsi`) and `/sound` (`exynos2100-p3s.dts`) both marked **`status = "disabled"`** (`#99`), the machine driver `p3s_cs35l40_probe()`/`p3s_cs35l40_hw_params()`/`p3s_cs35l40_remove()` (`sound/soc/samsung/p3s_cs35l40.c`, `#100`/`#101`), and `arch/arm64/configs/p3s_audio_speaker.config`.
   - Even if compiled and booted, `main` cannot produce speaker sound: `abox_uaif2` and `/sound` stay disabled, no mainline ABOX CPU-DAI/RDMA PCM driver exists in-tree, `/lib/firmware/cirrus/` DSP tuning files are absent from rootfs, and **HARX EL2 still rejects `SET_S2MPU(idx=4)` with `0x702`**, preventing `AUD` DMA into DRAM.

3. **Ordered blockers before any speaker playback attempt:**
   1. **HARX EL2 S2MPU gate (`0x702`) / Calliope authentication (`0xC6000110`/`0xC6000102` or EL2 bypass):** *Risk:* un-permitted `AUD`/`sysmmu_aud` DMA or unauthenticated firmware/EL2 calls can trigger bus hangs, SErrors, or watchdog resets. *Needs new boot image / EL2 plan:* **Yes.**
   2. **Mainline ABOX CPU-DAI + RDMA PCM DMA + `SYSREG_AUD`/`CMU_AUD` clock-rate enablement (`0x18c50c20`, `0x18c51000+`, `0x18c10000`, `0x18c00000`):** *Risk:* unguarded MMIO reads/writes with `pd_aud` off or un-ungated clocks cause bus hangs and watchdog resets. *Needs new boot image:* **Yes.**
   3. **Kernel/DT rollout of PRs `#98`–`#101` + enabling `abox_uaif2` and `/sound` (`p3s_audio_speaker.config`):** *Risk:* incomplete DAI dependencies defer/fail card probe; touching amp reset/regulator rails (`gpb1`/`vdd_ldo2`) risks hardware regressions. *Needs new boot image:* **Yes.**
   4. **Runtime CS35L41/40 DSP firmware & tuning in `/lib/firmware/cirrus/` (`cs35l41-dsp1-spk-prot-samsung-p3s-cs35l40-{bot,rcv}.{wmfw,bin}` via `wm_adsp_request_firmware_files()`):** *Risk:* missing/invalid tuning disables speaker protection (thermal/excursion distortion risk). *Needs new boot image:* **No** (userspace staging outside Git).

4. **Decision:**
   - Halt further host-side probes, loadable modules, register/clock/power/mailbox writes, or kernel changes for internal speakers on `v83` until both (a) a reviewed plan clears the **HARX EL2 / S2MPU gate (`0x702`)** (with ABOX CPU-DAI/DMA), and (b) a new boot image is built carrying **PRs `#98`–`#101`**.
   - **Usable audio paths today:** **Bluetooth A2DP** (`p3s-rescue/scripts/p3s-bt-audio-status.sh`) and **USB-C audio** (`p3s-rescue/scripts/p3s-usb-audio-status.sh`) remain the safe, active audio paths requiring zero ABOX/EL2 support.

5. **`#68` status:** Issue `#68` stays open and blocked on the missing ABOX/UAIF2 CPU-DAI + DMA backend and HARX EL2 S2MPU gate (`0x702`), pending both an EL2/ABOX solution and a boot image integrating PRs `#98`–`#101`.

## 23. Audio Playback Acceptance Wrapper (`p3s-audio-accept.sh`, #60)

While `p3s-bt-audio-status.sh` (§19) and `p3s-usb-audio-status.sh` (§18) inspect readiness read-only, `p3s-rescue/scripts/p3s-audio-accept.sh` proves userspace playback when an external sink is connected:

- **What `PASS` proves per path (not human audibility):**
  - **Bluetooth A2DP (`--bt-test [MAC]`):** Connected A2DP Audio Sink peer (`0000110b`), active `a2dp-sink*` BlueZ PipeWire profile + `bluez_output.*` default sink, `pw-play` exit `0`, active `org.bluez.MediaTransport1` (`State == "active"`) during the 440 Hz tone, strictly positive `hci0` `TX bytes` growth, and zero TX error delta (`BT_A2DP_STATUS=PASS`).
  - **USB-C Audio (`--usb-test`, or strict `--require-usb`):** ALSA card verified as USB audio via `/sys/class/sound/cardN/device/driver -> snd-usb-audio` or `/proc/asound/cardN/usbid` (non-USB cards never qualify), matched PipeWire `alsa_output.usb-*` default sink, `pw-play` exit `0`, open `hw_params` + `state: RUNNING`, and advancing `hw_ptr`/`appl_ptr` on `/proc/asound/cardN/pcm*p/sub0/status` during the tone (`USB_AUDIO_STATUS=PASS`).
- **Exit codes & single-marker enforcement (`p3s_audio_accept_eval_markers`):**
  - `0` = `PASS`, `1` = `FAIL` (playback/prereq failure, `--require-usb` with missing or non-USB card, SSH/remote error), `2` = CLI error, `3` = `MARKER_ERROR` (missing, truncated, malformed, or duplicate `BT_A2DP_STATUS=` / `USB_AUDIO_STATUS=` line), `10` = `PENDING_HARDWARE` (no connected A2DP sink or no attached USB DAC without `--require-usb`).
- **Supervisor commands on `mb011`:**
  - Read-only status checks (safe anytime): `./p3s-rescue/scripts/p3s-bt-audio-status.sh --run 192.168.178.155` and `./p3s-rescue/scripts/p3s-usb-audio-status.sh --run 192.168.178.155`
  - Playback proof (run only when the corresponding sink is connected/attached; use WLAN IP when USB-C DAC occupies the port):
    - BT A2DP: `./p3s-rescue/scripts/p3s-audio-accept.sh --host 192.168.178.155 --bt-test`
    - USB-C DAC: `./p3s-rescue/scripts/p3s-audio-accept.sh --host 192.168.178.155 --require-usb`

## 24. Clean Main Build Verification (`00c1c339c`) & Future `v84` Flash GO/NO-GO Checklist (#60)

> **DO NOT FLASH in this task:** Host-only compilation and artifact verification only; only the supervisor packages or flashes future `boot.img` releases.

- **Build verified from clean `main` (`00c1c339ce1f29cd8f11ba85b2397aa34c40689a`, throwaway worktree, `p3s_rescue_defconfig` + `arch/arm64/configs/p3s_audio_speaker.config`, `Image + dtbs` only):**
  - Toolchain: `aarch64-linux-gnu-gcc (Ubuntu 15.2.0-16ubuntu1) 15.2.0`, `GNU ld (GNU Binutils for Ubuntu) 2.46`, `DTC 1.7.2` (logs: `audio60-logs/v84-build-verify.log`, `audio60-logs/v84-artifact-proof.log`).
  - `.config` (`133243` bytes): `20238d604c93d932e477832e1677df375122a206d7ce0e5cb2ad162b5af916c8`
  - `arch/arm64/boot/Image` (`15350272` bytes): `26be68a506c5b4b7c5ead8a54bea4ba521e07d5c1eb5a73a336a1d21a82aa6f2`
  - `arch/arm64/boot/dts/exynos/exynos2100-p3s.dtb` (`33272` bytes): `595772c3123058f37e5e1df9c78861ee5f10dab7377a47c744633710dc2772a0`
  - `sound/soc/samsung/p3s_cs35l40.o` (`9672` bytes): `8e88534966afd3ef7f2d4d269cb5ad057bc02a2d7ff5a6c433edab196912136c`
- **Built-artifact proof:**
  - `fdtget` and `dtc -I dtb -O dts` on `exynos2100-p3s.dtb` confirm `/soc@0/audio-controller@18c50c20` (`samsung,exynos2100-abox-uaif`) and `/sound` (`samsung,exynos2100-p3s-audio`) both remain `status = "disabled"`, while `cs35l40@40` and `cs35l40@41` contain `cirrus,subsystem-id = "samsung-p3s"`.
  - `System.map` and `nm` confirm `p3s_cs35l40_probe()`, `p3s_cs35l40_hw_params()`, and `p3s_cs35l40_remove()` compiled and linked built-in into `Image`; `lib/firmware` is absent and zero `.wmfw`/`.bin` speaker blobs exist in the tree.
  - **EL2 gate unchanged:** HARX EL2 still rejects AP-direct `SET_S2MPU(idx=4)` with `0x702` (§16), so this build proves safe scaffolding compilation/DT integration only — not speaker playback.
- **GO/NO-GO Checklist for a Future `v84` Supervisor Flash (`boot` partition only):**
  - **NO-GO** unless `p3s-rescue/scripts/build.sh` + `package-bootimg.sh` + `verify.sh` pass with `0` failures and `FLASH-REQUEST.txt` carries `BOOT-READY` + matching `boot.img` SHA-256.
  - Confirm built DTB preserves `abox_uaif2` & `/sound` as `disabled` (until EL2/ABOX backend is solved), `cirrus,subsystem-id = "samsung-p3s"`, and panel `width-mm=71`/`height-mm=158`.
  - Stage verified `v83` fallback (`/home/gregor/phone-second-life-data/mb011/images/v83-panel-mm-fwdevlink/boot.img`, SHA-256 `f5c2452b5743bc1c7891e351b815d3f5501718873c4122d4de3ed714a1d762ce`; Download Mode single-partition `heimdall flash --BOOT`; never touch `recovery`/`vbmeta`/`dtbo`/`vendor_boot`).
  - Run 3-minute (`>= 180 s`) post-flash verification over SSH: `p3s-panel-accept.sh`, `p3s-amp-status.sh` (verifying `cirrus,subsystem-id` and absence of `"Subsystem ID not found"`), `p3s-acpm-audio-status.sh`, `/sys/fs/pstore` clean, `boot_id` stable.
  - Record required `RESULT.txt` fields: Git SHA, `boot.img`/`Image`/DTB/config SHA-256s, `verify.sh` counts, new `boot_id`, 3-min soak + accept outputs, and tested `v83` rollback target.

## 25. Packaged `v84-audio-scaffold` Boot Bundle (`6a6dd00f5`, #60)

Host-only rescue boot package generated in `/home/gregor/phone-second-life-data/mb011/images/v84-audio-scaffold/` (mode `700`/`600`) from clean `main` (`6a6dd00f58fc018bb26d437c7fbfb5b4fb603947`) via `build.sh`, `package-bootimg.sh`, and `verify.sh`:

- **Package SHAs:**
  - `boot.img` (`67108864` B): `46808948276be94f4433aa23b7777cdfec0e7dd50cab67fcd785bbf4ebdd3e7c` (`avbtool verify_image`: PASS)
  - `Image` (`19806720` B): `3560b6b6358c36e06a8af5b389fc5340b77280a99b68b7b611eaa36a3e370d54`
  - `exynos2100-p3s.dtb` (`33272` B, unpacked `BUILTIN_DTB` at `0xd2a300`): `595772c3123058f37e5e1df9c78861ee5f10dab7377a47c744633710dc2772a0`
  - `.config` (`133213` B): `eb68f1eea41acf1255baf3fb2c858f7f9167e073c6bed355bf9c35572e6e4b33`
  - `initramfs.cpio.gz` (`4541240` B): `dc3351d9d9a178241987f7c3d8a4a9a570f5e04a6d4c4084a9c3b810fb92ce3e`
  - `verify.sh`: `373 passed, 1 failed` (`verify.log`; sole failure is legacy `verify.sh:2051` asserting `sound/` matches `v62` `2f5a02e60`, triggered by PR `#100`/`#101`). `test-simpledrm-panel.sh --outdir`: `ALL_TESTS_PASSED (5)`.
- **Unpacked `boot.img` proof & delta `v83` (`f7fccf8235eed`) .. `main` (`6a6dd00f5`):**
  - Extracting the Android v3 header, `Image`, ramdisk, and embedded `BUILTIN_DTB` directly from `boot.img` proves `abox_uaif2` (`0x18c50c20`) = `disabled`, `/sound` = `disabled`, `cs35l40@40`/`@41` `cirrus,subsystem-id` = `samsung-p3s`, `/panel` = `71x158 mm` (`phandle 0x4d`), and zero Cirrus/CS35 firmware blobs in the ramdisk.
  - Across `f7fccf8235eed..6a6dd00f5`, `drivers/of/property.c` (`parse_panel()` `fw_devlink` fix) and `p3s_rescue_defconfig` are unchanged; only PRs `#98`–`#101` (DT bindings, `cirrus,subsystem-id`, disabled `abox_uaif2`/`/sound`, `p3s_cs35l40` skeleton, `p3s_audio_speaker.config`), docs, `p3s_abox_probe`, and `p3s-rescue` scripts/systemd units differ.
- **Flash recommendation:** `FLASH-REQUEST.txt` is marked **`NOT-READY: supervisor decision pending; no functional gain for the phone until EL2 gate plan exists`** (fallback remains `v83` SHA `f5c2452b5743bc1c7891e351b815d3f5501718873c4122d4de3ed714a1d762ce`; never `v82`).

## 26. Hardened `verify.sh` `sound/` Subtree Guard (`6a6dd00f5` Baseline, #60)

- **Approved baseline rationale:** `git diff 2f5a02e60 6a6dd00f58fc018bb26d437c7fbfb5b4fb603947 -- sound/` differs strictly by PRs `#100`/`#101` (`sound/soc/samsung/{Kconfig,Makefile,p3s_cs35l40.c}`), and `6a6dd00f5:sound` equals current `main:sound` (Git tree SHA `d3e4d96f3897fd28182a50ca1d57f49455583ebd`). `p3s-rescue/scripts/verify.sh` replaces the stale `2f5a02e60` check with `p3s_check_sound_tree()` pinned to full commit `6a6dd00f58fc018bb26d437c7fbfb5b4fb603947` and tree `d3e4d96f3897fd28182a50ca1d57f49455583ebd`, checking missing/mismatched reference commit, `git diff --cached` (staged changes), `git diff` (working-tree edits), and `git ls-files --others --exclude-standard -- sound/` (untracked files).
- **Guard test evidence (`audio60-logs/verify-sound-guard-scripts.log`, exit `0`):** `bash -n` rc `0`, `test-verify-sound-guard.sh` `6/6` PASS (exact approved source passes; unrelated edits outside `sound/` pass; unstaged edits, staged index-only edits, untracked files in `sound/`, and unavailable/mismatched refs all fail), alongside `test-simpledrm-panel.sh` (`3/3`), `test-panel-accept.sh` (`6/6`), `test-audio-accept.sh` (`9/9`), `test-usb-audio-status.sh` (`10/10`), `test-bt-audio-status.sh` (`12/12`), `test-amp-status.sh` (`8/8`), `test-acpm-audio-status.sh` (`10/10`), `test-abox-probe.sh` (`7/7`).
- **Verification on existing `/tmp/p3s-v84-out` (`audio60-logs/v84-verify-post-fix.log`):**
  - The `sound/` subtree guard and `test-verify-sound-guard.sh` both **PASS** (`sound/ subtree matches approved #100/#101 baseline (6a6dd00f5, tree d3e4d96f3897)`).
  - Overall `verify.sh` exited `1` (`374 passed, 11 failed`) strictly on the 11 BCM4389 WLAN firmware checks (`_fw_strict=1` triggered from main workspace gitignored `p3s-rescue/firmware/p3s/`, whereas `/tmp/p3s-v84-out` was built in clean throwaway `/tmp/p3s-v84-wt` without `firmware/p3s/`).
- **Provenance & status distinction:** Updating `verify.sh` validates the current repository `sound/` tree only; it does **not** retroactively alter build provenance of the `6a6dd00f5` `v84-audio-scaffold` package. `v84-audio-scaffold` remains **`NOT-READY`** (and would also lack staged BCM4389 WLAN firmware unless built with `p3s-rescue/firmware/p3s/`), `HARX EL2` `SET_S2MPU(idx=4)` = `0x702` (§16) remains open, and `#60` / `#68` remain `OPEN`.

## 27. Complete `v84b-audio-scaffold-fw` Package with Staged WLAN Firmware (Issue #60)

- **Why `v84b` supersedes `v84`:** `v84-audio-scaffold` (`6a6dd00f5`) was built in a clean throwaway worktree without gitignored BCM4389 WLAN firmware, causing 11 `_fw_strict=1` failures in `verify.sh`. `v84b-audio-scaffold-fw` is built from clean `main` (`5084dccc5495648b15850ec11a7ca2c5b9383f48`) in a throwaway worktree with `P3S_WLAN_FW_DIR=/home/gregor/github_repos/linux-samsung-s21-exynos2100/p3s-rescue/firmware/p3s` (no blobs committed to Git; `v84-audio-scaffold` left untouched).
- **Package location & verification (`/home/gregor/phone-second-life-data/mb011/images/v84b-audio-scaffold-fw/`):**
  - `verify.sh /tmp/p3s-v84b-out`: **exit 0 (`385 passed, 0 failed`)** (`verify.log`).
  - `test-simpledrm-panel.sh --outdir /tmp/p3s-v84b-out`: **`ALL_TESTS_PASSED (5)`** (`regression-test.log`).
  - `avbtool verify_image`: **PASS**; `sha256sum -c SHA256SUMS`: **`boot.img: OK`**.
- **Measured sizes & SHA-256 (`5084dccc5495648b15850ec11a7ca2c5b9383f48`):**
  - `boot.img` (`67108864` B): `5e3dd938680774ad264a1c605187cc2d171d147acbc8f5d26389cb8e826c5931`
  - `Image` (`24132096` B): `d8b05fc80d13adca6cc9d7c1d6beb9e29c5f9043435aafe9cd63ccd901224197`
  - `exynos2100-p3s.dtb` (`33272` B, unpacked `BUILTIN_DTB` offset `0xd2a300`): `595772c3123058f37e5e1df9c78861ee5f10dab7377a47c744633710dc2772a0`
  - `.config` (`133213` B): `eb68f1eea41acf1255baf3fb2c858f7f9167e073c6bed355bf9c35572e6e4b33`
  - `initramfs.cpio.gz` (`8865277` B): `4d12126ce7ae9a0e6ea5441fab49c244be1c55c1078ef651f8591a11a6305d99`
- **Unpacked `boot.img` DTB, firmware & `v83` delta (`dtb-unpack-proof.log`, `v83-diff.log`):**
  - Unpacked embedded DTB: `/soc@0/audio-controller@18c50c20` (`samsung,exynos2100-abox-uaif`) = `disabled`, `/sound` (`samsung,exynos2100-p3s-audio`) = `disabled`, `cs35l40@40`/`@41` `cirrus,subsystem-id` = `samsung-p3s`, `/chosen/framebuffer panel` (`0x4d`) -> `/panel` `width-mm=71` / `height-mm=158`.
  - Unpacked ramdisk `/lib/firmware/brcm/` matches local `p3s-rescue/firmware/p3s/`:
    - `brcmfmac4389-pcie.bin`: `234e3abe763343689ca8026003b87c80565cca7d08be56850d723b34a60f7e71` (`MATCH=yes`)
    - `brcmfmac4389-pcie.clm_blob`: `d52bc311084ebfbfaf45ee2d483bf9de43438f6ef89e2cb43afa7d9d2300ce4c` (`MATCH=yes`)
    - `brcmfmac4389-pcie.txt`: `bb111969049ad8a4243cbac88d36748a645d6fea2ce813dd607cfbae1ffde071` (`MATCH=yes`)
  - Ramdisk Cirrus/CS35 speaker blobs: `NONE`.
  - Comparison vs unpacked `v83-panel-mm-fwdevlink/boot.img`: `262/262` ramdisk files identical (`only_in_v84b=0`, `only_in_v83=0`) and `20/20` `.ko` kernel module set identical (`same_set=True`); embedded DTB adds `cirrus,subsystem-id` and disabled `abox_uaif2`/`/sound` nodes.
- **Status (`FLASH-REQUEST.txt`):** **`NOT-READY`** (supervisor decision pending; no functional audio gain until the EL2 `S2MPU` gate plan exists; running `v83` image SHA `f5c2452b5743bc1c7891e351b815d3f5501718873c4122d4de3ed714a1d762ce` remains fallback; `#60` and `#68` remain `OPEN`).

## 28. Repeatable Packaged `boot.img` Unpack & Reference Diff Verification (Issue #60)

- **Script (`p3s-rescue/scripts/test-packaged-bootimg.sh`) & Self-Test (`p3s-rescue/scripts/test-packaged-bootimg-self.sh`):**
  - Verifies a packaged `boot.img` directory strictly from its packaged artifacts (never reading any live `/tmp/p3s-*-out` build tree) and optionally compares its unpacked ramdisk and `.ko` module set against a reference package directory:
    1. `SHA256SUMS` (`sha256sum -c` + `boot.img` entry presence) and `avbtool verify_image`.
    2. `boot.img` size and SHA-256 consistency across `build-record.txt` and `bootimg-record.txt`.
    3. `unpack_bootimg` extraction and exact size/SHA-256 verification of unpacked `kernel` and `ramdisk`.
    4. Embedded DTB discovery inside unpacked `kernel` by FDT magic (`0xd00dfeed`), header `totalsize`, and `bootimg-record.txt` `dtb_sha256` (with optional `--expected-dtb-offset` sanity check).
    5. DTB verification via `fdtget`: `/chosen/framebuffer panel` phandle match to `/panel` and `71x158` mm geometry; under strict default `--dtb-profile audio-scaffold`, `abox_uaif2` (`/soc@0/audio-controller@18c50c20`) = `disabled`, `/sound` = `disabled`, and `cirrus,subsystem-id` present on both `/soc@0/usi@11f100c0/i2c@11f10000/cs35l40@40` and `@41` (`--dtb-profile panel-only` permits pre-`#98`/`#99` packages such as `v83`).
    6. Safe gzip+cpio ramdisk unpack, `/lib/firmware/brcm/` presence/SHA-256 logging + `build-record.txt` `fw/*` match, Cirrus/CS35 blob scan, and ramdisk file-list + `.ko` module set/SHA-256 diff against `--ref-dir`.
    7. Enforces exactly one verdict line (`PKG_RESULT=PASS ...` on exit `0`, `PKG_RESULT=FAIL stage=... reason=...` on non-zero exit).
- **Measured `v84b` vs `v83` & Self-Test Results (no rebuilds, existing package dirs untouched):**
  - `./p3s-rescue/scripts/test-packaged-bootimg.sh --pkg-dir .../v84b-audio-scaffold-fw --ref-dir .../v83-panel-mm-fwdevlink`: **`PKG_RESULT=PASS`** (`dtb_offset=0xd2a300`, `uaif2=disabled,sound=disabled,subsys=samsung-p3s/samsung-p3s`, `panel=71x158`, `rd_files=262`, `ko=20`, `cirrus=NONE`, `rd_diff=0/0`, `ko_diff=0/0/chg0`).
  - `./p3s-rescue/scripts/test-packaged-bootimg-self.sh`: **`ALL_TESTS_PASSED (9)`** (`v84b` strict vs `v83`, `v84b` auto FDT search, `v83` `panel-only`, `v83` default strict fail at `dtb_audio_nodes`, wrong `--expected-dtb-offset` -> `dtb_offset`, tampered `boot.img` -> `sha256sums`, tampered `boot.img` + updated `SHA256SUMS` -> `avb_verify`, mismatched `dtb_sha256` -> `locate_embedded_dtb`, missing dir -> `preflight`).
  - Existing `v83` / `v84` / `v84b` package dirs remain unmodified; `v84b` remains **`NOT-READY`**, and `#60` / `#68` remain `OPEN`.

## 29. EL2 Gate Analysis: `AUD` S2MPU (`0x702`) & Ranked Unblock Plan (Issue #60)

Every claim below is labeled `[MEASURED]`, `[FROM-SOURCE (file:line)]`, or `[UNKNOWN]`. Repository-relative paths without a prefix refer to this tree; `vendor:` refers to local sibling `/home/gregor/github_repos/android_kernel_samsung_universal2100`.

### 29.1 Semantics of `0x702`, Function ID & Caller

- **Caller & HVC FID:**
  - `[MEASURED]` `p3s_abox_probe` (`p3s-rescue/modules/p3s_abox_probe/p3s_abox_probe.c:26,192,214`, log `audio60-logs/abox-probe/run-20261210T013346Z.log:16-17`) invoked `arm_smccc_hvc(0xC6000100, idx=4, ...)` twice on `v83`:
    - `(idx=4, pa=0x0, sz=0x0, ap=0)` -> returned `a0=0x702 a1=0x4 a2=0x0 a3=0x0`.
    - `(idx=4, pa=0x000000090e050000, sz=0x8000, ap=0)` -> returned `a0=0x702 a1=0x4`.
  - `[MEASURED]` Prior queries on the same `run-20261210T013346Z.log:13-15` confirmed Stage-2 is active (`0xC6000120` -> `a0=0x1`), `AUD` S2MPU hardware instance bit `26` is enabled (`0xC6000121` -> `a0=0x3bffffffffff`, `aud_bit26=1`), and S2MPU PD bitmap is `0xC6000109` -> `a0=0x18e1c00079ed5`.
  - `[FROM-SOURCE]` `0xC6000100` is `HVC_FID_SET_S2MPU` (`HVC_FID_BASE + 0x100`, `vendor:include/soc/samsung/exynos-hvc.h:17,26`). Its wrapper `exynos_set_dev_stage2_ap(subsystem, base, size, ap)` (`vendor:drivers/soc/samsung/exynos-s2mpu.c:292-322`) maps DT `subsystem-names[4]` = `"AUD"` (`vendor:arch/arm64/boot/dts/exynos/exynos2100.dts:18442`, `instance-names[26]` = `"aud"` at `:18444`) into `x1=4`, with `x4` permissions `ATTR_NO_ACCESS=0..ATTR_RW=3` (`vendor:include/soc/samsung/exynos-s2mpu.h:62-67`).
- **Provable vs. Unknown `0x702` Meaning:**
  - `[UNKNOWN]` No open vendor kernel header defines `0x702`: `vendor:include/soc/samsung/exynos-s2mpu.h:24-47` defines only kernel errors `0x1..0x5`, `0xE12E0001`, S2MPUFD `0x600..0x601`, and `exynos-hvc.h:45-58` defines `0x2003` and `0xE12E0010`. The internal `HARX` symbol name for `0x702` resides solely inside closed EL2 firmware.
  - `[MEASURED]` + `[FROM-SOURCE]` Because `(0, 0, 0)` and valid high-DRAM `32 KiB`-aligned `(0x90e050000, 0x8000, ATTR_NO_ACCESS)` (matching `drivers/net/wireless/broadcom/brcm80211/brcmfmac/s2mpu.c:32-42,84-90`) return identical `a0=0x702 a1=0x4`, `0x702` is proven **not** to be a bad-PA or granularity failure: `HARX` EL2 rejects AP-direct `HVC 0xC6000100` on `idx=4` (`"AUD"`). `[UNKNOWN]` Whether `a1=0x4` is explicitly set by HARX as the failing subsystem index or preserved from input `x1=4`.

### 29.2 Ownership (`EL2` vs. `Kernel`) & Stock Samsung Kernel Differences

- **Component Ownership:**
  - `[FROM-SOURCE]` `HARX` EL2 owns the physical S2MPU Stage-2 tables and early memory (`s2mpu_table@c1800000` `8 MiB`, `el2_code@c1400000` `2 MiB`, `el2_earlymem@afe800000` `24 MiB`, all `no-map` in both `vendor:exynos2100.dts:9051-9055` and `arch/arm64/boot/dts/exynos/exynos2100-p3s.dts:292-300,364-367`).
  - `[FROM-SOURCE]` The kernel never writes S2MPU hardware registers directly; `vendor:drivers/soc/samsung/exynos-s2mpu.c` and `vendor:drivers/soc/samsung/exynos-el2.c` only issue `exynos_hvc()` calls and register kernel-allocated fault/crash/lv3 buffers.
- **Two Distinct Subsystem Models in Stock Kernel:**
  - `[FROM-SOURCE]` **AP-direct DMA subsystems (`PCIE_GEN2` `idx=7`, `"hsi2"`):** `vendor:drivers/pci/controller/dwc/pcie-exynos-host-v0.c:160,216` (mirrored by mainline `drivers/net/wireless/broadcom/brcm80211/brcmfmac/s2mpu.c:28,66-68`), `abox_pci.c:152,173`, and `modem_ctrl_s5100.c:1110` call `exynos_set_dev_stage2_ap()` (`HVC 0xC6000100`) directly per `32 KiB` granule.
  - `[FROM-SOURCE]` **Firmware-authenticated subsystems (`AUD` `idx=4`):** Zero callers of `exynos_set_dev_stage2_ap("AUD", ...)` exist anywhere in `android_kernel_samsung_universal2100`. Stock `AUD` instead executes this ordered chain:
    1. *Early EL2 init (`vendor:drivers/soc/samsung/exynos-el2.c:305-441`):* Registers crash buffer/callback (`0xC6000040`), dynamic 4 MiB + 256 KiB lv3 table buffers (`0xC6000041`, `0xC6000042`), `BAN_KERNEL_RO_REGION` (`0xC6000104`), `GET_S2MPU_PD_BITMAP` (`0xC6000109`), and `INIT_S2MPUFD` (`0xC6000601`). Mainline omits all of these.
    2. *`pd_aud` S2MPU restore on power-on (`vendor:drivers/soc/samsung/cal-if/pmucal_local.c:54-60`, `vendor:drivers/soc/samsung/exynos-pd_el3.c:34-46`, `vendor:drivers/soc/samsung/exynos-s2mpu.c:522-540`):* Calls EL3 `SMC 0x82000410` (`need_smc=<0x18d10204>` in `vendor:exynos2100.dts:3003`), then passes returned `res.a1` to `exynos_pd_restore_s2mpu(res.a1)` -> **`HVC 0xC6000108`** (`HVC_FID_BACKUP_RESTORE_S2MPU`, `EXYNOS_PD_S2MPU_RESTORE=1`). Mainline `exynos_pd_tzpc_smc()` (`drivers/pmdomain/samsung/exynos-pm-domains.c:118-133`) executes `SMC 0x82000410` and saves `pd->tzpc_s2mpu_pd = res.a1`, but never calls `HVC 0xC6000108`.
    3. *ABOX GIC, signed Calliope authentication & Stage-2 unlock (`vendor:sound/soc/samsung/abox/abox.c:3232-3254`, `abox_core.c:397-482,502-533`, `imgloader.c:167-227`):* `abox_enable()` runs `abox_gic_init_gic()` (`SMC_CMD_REG` SFR writes per `abox_gic.c:36-73`), then `imgloader_boot()` copies signed `calliope_sram.bin` (`83,968` B on local `mb011/firmware-staging/`, `samsung,fw-signed`, `samsung,fw-id=0` at `vendor:exynos2100.dts:11927-11934`) to ABOX SRAM `0x18e00000`, calls **`HVC 0xC6000110`** (`exynos_verify_subsystem_fw("AUD", 0, 0x18e00000, 83968, ALIGN(83968, SZ_64K)=0x20000)`), and then calls **`HVC 0xC6000102`** (`exynos_request_fw_stage2_ap("AUD")`). Only then does it stage `calliope_dram.bin` (`443,244` B -> `abox_rmem@88d800000` mapped via `sysmmu@18D50000`), `calliope_sram_2.bin` (`52,616` B), `calliope_dram_2.bin` (`2,523,768` B), and enable Calliope CA32.
  - `[UNKNOWN]` From open sources alone, it is unknown whether `HARX` requires `HVC 0xC6000108` / `exynos-el2` init before `0xC6000110`/`0xC6000102` succeed, and whether `0xC6000102` opens `AUD` S2MPU only to firmware/carveout regions (`abox_rmem@88d800000`) or to arbitrary coherent DMA mapped via `sysmmu@18D50000` (`abox_dma.c:345,664`).

### 29.3 Ranked Candidate Approaches (Max 3)

1. **Rank 1 (Recommended prerequisite + spike): Authenticated Calliope Firmware Flow (`HVC 0xC6000110` + `0xC6000102` + `0xC6000108`) Prototyped via Ephemeral Out-of-Tree `.ko` Only**
   - **Plan:** First run the extended read-only probe (`p3s_abox_probe` with `0xC6000020` `GET_HARX_INFO` and opt-in `probe_el2_log=1` `0xC6000043`) to confirm HARX version/log behavior without state writes. Next, in a separate explicitly approved ephemeral `.ko` (`boot.img` untouched, returning `-ENODEV`), test `pd_aud` S2MPU restore (`0xC6000108`), staging runtime `calliope_sram.bin` into guarded `0x18e00000` (never in Git), calling `0xC6000110` + `0xC6000102`, and logging any HARX log / `0xC6000100` change.
   - **Boot/brick risk:** **Low boot-brick risk** while ephemeral `.ko` (`boot.img` untouched, reboot resets device); **Medium runtime hang/panic risk** on `insmod` if SRAM access with `sysreg_aud` `memclk=0` or missing `exynos-el2` buffers triggers an EL2 fault or bus hang; **High bootloop risk** if compiled into `boot.img` before `.ko` verification.
   - **Host-checkable acceptance test:** Clean cross-build of `.ko` against `/tmp/p3s-v83-out/kbuild`, `checkpatch.pl` 0 errors, `aarch64-linux-gnu-objdump`/`vermagic` match (`7.3.0-p3s-rescue`), `test-abox-probe.sh` PASS, zero firmware blobs in Git (`git status` / `test-verify-sound-guard.sh`).

2. **Rank 2 (Target production architecture, blocked on Rank 1): Minimal Mainline Calliope Loader + `sysmmu_aud` + Mainline ABOX CPU-DAI/RDMA**
   - **Plan:** Add `samsung,sysmmu-v8` (`18d50000`) binding + `exynos_pd_restore_s2mpu` (`0xC6000108`) in `exynos-pm-domains.c` + minimal Calliope `request_firmware()` loader (`0xC6000110` + `0xC6000102`) + single `RDMA` + `UAIF2` DAI feeding `sound/soc/samsung/p3s_cs35l40.c`, keeping all proprietary Calliope/Cirrus blobs strictly runtime-only outside Git.
   - **Boot/brick risk:** **Medium-High bootloop/hang risk** until Rank 1 validates every `pd_aud`/clock/`SMC`/`HVC` precondition in `.ko` runs (gated ABOX clocks or wrong Calliope IPC/SysMMU setup can stall SoC buses or trigger watchdog resets).
   - **Host-checkable acceptance test:** `ARCH=arm64` kernel build (`Image` + `dtbs`), `dt_binding_check` / `CHECK_DTBS=y`, `verify.sh` + `test-packaged-bootimg.sh`, confirming zero firmware blobs packaged in Git or `initramfs` (`cirrus=NONE`).

3. **Rank 3 (Rejected): Replace or Patch Closed `HARX` EL2 / Drop EL2 in Custom Bootloader**
   - **Plan:** Modify/replace Samsung's signed EL2 `HARX` binary or bypass Stage-2 entirely via an alternative EL2 chain (`lk3rd` or binary-patched `sboot`/EL2).
   - **Boot/brick risk:** **Critical / Hard-brick risk** — `HARX` has no open source, participates in Samsung bootloader/AVB trust (`stock-vbmeta-ap.img`), and touching non-`boot` partitions (`sboot`/`bl`/`vbmeta`/`recovery`/`dtbo`/`vendor_boot`) violates hard project safety rules and can break boot recovery.
   - **Host-checkable acceptance test:** Out of scope (`N/A` — prohibited without open signed chain / explicit multi-partition recovery plan).

### 29.4 Host-Built Read-Only HARX Probe Update (Not Run on Device)

- Extended `p3s-rescue/modules/p3s_abox_probe/p3s_abox_probe.c` (kept strictly read-only by default, still returns `-ENODEV`, never in `boot.img`) with `p3s_probe_harx_info()`:
  - Unconditionally issues 5 read-only register queries for `HVC 0xC6000020` (`HVC_FID_GET_HARX_INFO` types `0..4`: `version`, `harx_base`, `harx_size`, `ram_log_base`, `ram_log_size`).
  - Adds opt-in `probe_el2_log=1` (default `0`, wired as `--probe-el2-log` in `p3s-rescue/scripts/p3s-abox-probe.sh`) to invoke read-only `HVC 0xC6000043` (`GET_EL2_LOG_BUF` with `arg2=0`, never `CLEAR=1`) into a zeroed `PAGE_SIZE` DRAM buffer.
- **Host build & checks (NOT executed on `mb011`):**
  - Cross-built `p3s_abox_probe.ko` against `/tmp/p3s-v83-out/kbuild` (`SHA256=8a93e396c40152081d75b274db4c1a273d2e0b2f4ce7212406d6e9cd0e02dc93`, staged in `audio60-logs/abox-probe/`); `scripts/checkpatch.pl` `0 errors, 0 warnings`; `p3s-abox-probe.sh --dry-run` `DRY_RUN_OK`; `test-abox-probe.sh` `ALL_TESTS_PASSED (8)`.
  - DT nodes (`abox_uaif2`, `/sound`) stay **`disabled`**; `#60` and `#68` remain `OPEN`.

## 30. Measured HARX Layout (`0xC6000020`/`0xC6000043`) & Full EL2 Log Dump Probe (Issue #60)

### 30.1 Measured HARX Parameters & Boot-Time EL2 Log (`run-20261210T043858Z.log`)

Supervisor read-only `insmod` on running `v83` (`p3s-abox-probe.sh --run --probe-el2-log 192.168.178.155`, log `audio60-logs/abox-probe/run-20261210T043858Z.log`, `boot_id` `6b117458-22f5-4a56-aa6d-ecbbe43f1a08` unchanged, `pstore_before=after=0`, `lsmod` clean, `#60` `issuecomment-7575236436`):

- **`[MEASURED]` `HVC 0xC6000020` (`GET_HARX_INFO`):** `ver=0xe1200100` (`HARX v1.0`), `base=0xc0000000`, `sz=0x1400000` (`20 MiB`), `log_base=0xc1200000`, `log_sz=0x200000` (`2 MiB`).
- **`[MEASURED]` Physical isolation note:** `log_base 0xc1200000 + 0x200000` (`0xc1200000..0xc1400000`) lies strictly inside the EL2 region (`harx base 0xc0000000 + 0x1400000` = `0xc0000000..0xc1400000`), and outside AP DRAM `memory` nodes (`arch/arm64/boot/dts/exynos/exynos2100-p3s.dts:135-141` ends low bank at `0xb8a00000` and resumes at `0xc1400000`). The AP cannot directly map or read `0xc1200000`; the EL2 log is reachable only through `HVC 0xC6000043`.
- **`[MEASURED]` `HVC 0xC6000043` (`arg2=0`, single page, `pa=0x8aa060000`):** Returned `a0=0x0` and 24 boot-time EL2 lines (`harx_log[0..23]`, `[ 2.216404..2.246665 : 0]`):
  - Stage-2 Level-3 page table `0xc0200000` (`0x1000000`), EL2 RAM log `0xc1200000` (`0x200000`), S2MPU table `0xc1800000` (`0x800000`).
  - `DRAM size = 0x300000000`, reserved security DRAM `0x7600000`, Secure DRAM `0xb8a00000` (`0x75ff000`).
  - `S2MPU PD bitmap = 18e1c00079ed5`, `pd_offset_mask for vgen restore = 1000000000000`, Secure iRAM `0x2020000` (`0x16000`), Secure APM SRAM `0x2039000` (`0x4000`), Secure sysmmu page table `0xe0000000` (`0x1300000`).
  - `H-Arx Start`, `[Plug-in]` `TEXT` `0xc1401000` (`0x12000`), `RODATA` `0xc1413000` (`0x3000`), `RWDATA` `0xc1416000` (truncated at the 24-line probe limit); `SET_S2MPU(idx=4)` still returned `a0=0x702 a1=0x4`.

### 30.2 How Vendor Kernel Reads the EL2 Log (`exynos-el2.c` / `debug-snapshot.c`)

- **`[FROM-SOURCE]` Single-page sysfs read (`vendor:drivers/soc/samsung/exynos-el2.c:180-224`):** `exynos_el2_log_print()` allocates one `PAGE_SIZE` (`4096` B) buffer (`kzalloc`), passes `buf_pa = virt_to_phys(buf_tmp)` and `arg2=0` to `exynos_hvc(HVC_FID_GET_EL2_LOG_BUF, buf_pa, 0, 0, 0)` (no offset or size argument), and copies it via `snprintf(buf, PAGE_SIZE, "%s", buf_tmp)`. Separate `exynos_el2_log_clear()` (`:208-224`) invokes `(0, EL2_LOG_BUFFER_CLEAR=1, 0, 0)` (`"Successfully reset EL2 log cur"`).
- **`[FROM-SOURCE]` Whole-log ramdump registration (`vendor:drivers/soc/samsung/exynos-el2.c:391-415`, `vendor:drivers/soc/samsung/debug/debug-snapshot.c:91-121`):** `exynos_el2_crash_info_init()` queries `HARX_INFO_TYPE_RAM_LOG_BASE`/`SIZE` (`0xC6000020` types `3`/`4`) and calls `dbg_snapshot_add_bl_item_info("log_harx", log_base, log_size)`, recording the `2 MiB` physical range for offline bootloader/ramdump export rather than multi-page runtime kernel MMIO reads.
- **`[UNKNOWN]` Repeated `0xC6000043` (`arg2=0`) cursor behavior:** Open vendor sources pass no chunk offset and only read one page at a time; whether repeated calls to `HVC 0xC6000043` (`arg2=0`) advance an internal HARX log cursor sequentially across the 2 MiB buffer or return the same head page on every call is `UNKNOWN` until measured on `mb011`.

### 30.3 Opt-in Bounded EL2 Log Probe (`probe_el2_log_full=1`, Initial v3 Build & Update Note)

- **Module update (`p3s-rescue/modules/p3s_abox_probe/p3s_abox_probe.c`):**
  - Preserves default read-only behavior (`probe_el2_log=0`, `probe_el2_log_full=0`, `-ENODEV`), never passes `CLEAR=1`, and leaves single-page `probe_el2_log=1` unchanged at `24` lines (`EXYNOS_EL2_LOG_SINGLE_MAX_LINES`).
  - Adds opt-in `probe_el2_log_full=1` (wired via `--probe-el2-log-full` in `p3s-rescue/scripts/p3s-abox-probe.sh`): zero-fills a `PAGE_SIZE` DRAM page (`wmb()` before each `HVC`) and loops `HVC 0xC6000043` (`arg2=0`) up to hard caps of `64` pages (`256 KiB`) or `4096` lines, initially stopping on `a0 != 0`, an empty page, or an identical consecutive page (`memcmp` no-progress guard), noting `v83` `CONFIG_LOG_BUF_SHIFT=17` (`128 KiB` kernel `dmesg` ring).
- **Host build v3 (superseded by §31 after measured device run `run-20261210T044929Z.log`):**
  - Cross-built `p3s_abox_probe.ko` against `/tmp/p3s-v83-out/kbuild` (`build-v3.log`, `vermagic=7.3.0-p3s-rescue SMP preempt mod_unload aarch64`, `SHA256=545d2c49740551668496ce68976c86e556b5067f82699c84007c4d9324e9b908`). Superseded by the `§31` `v4` build (`6d6f94be...`) because `0xC6000043` emits timestamp-varying self-notices that bypassed raw `memcmp`; see §31 for the measured device evidence and fix.

## 31. Measured HARX EL2 Log Self-Notice Feedback & Bounded Stop Fix (`#60`)

### 31.1 Measured Device Evidence vs. Source & Unknowns

- **`[MEASURED]` Initial single-page run (`run-20261210T043858Z.log`, `probe_el2_log=1`):** returned `a0=0` and printed `24` boot-time EL2 lines `[2.216404..2.246665 : 0]` ending at `[Plug-in] RWDATA section - start : 0xc1416000` (line-capped at 24 lines).
- **`[MEASURED]` Subsequent multi-page run (`run-20261210T044929Z.log`, `probe_el2_log_full=1` on `v83`, `boot_id=6b117458-22f5-4a56-aa6d-ecbbe43f1a08`, `pstore=0`):**
  - `HVC 0xC6000043` (`arg2=0`) returned `a0=0` across all `64` pages (`pages=64`, `lines=64`, `max_bytes=262144`, `stop=byte_cap`).
  - Every captured line was a timestamp-advancing self-notice: `[ 40409.211016 : 1] NOTICE:  exynos_set_el2_log: exynos_get_el2_log called` through `[ 40409.213719 : 1] NOTICE:  exynos_set_el2_log: exynos_get_el2_log called`.
  - Because each page carried a monotonically increasing EL2 timestamp, raw `memcmp(cur, prev, PAGE_SIZE)` never matched and the loop ran to the `64`-page byte cap.
  - `SET_S2MPU(idx=4)` still returned `a0=0x702 a1=0x4` (`PROBE_PASS`, `boot_id` unchanged).
- **`[FROM-SOURCE]` Vendor caller (`vendor:drivers/soc/samsung/exynos-el2.c:180-224`):** `exynos_el2_log_print()` invokes `0xC6000043` with `(buf_pa, 0, 0, 0)` on a `PAGE_SIZE` (`4096` B) buffer; `exynos_el2_log_clear()` passes `arg2=1` (`"Successfully reset EL2 log cur"`).
- **`[INFERENCE]` / `[UNKNOWN]` Side-effect & completeness boundaries:**
  - `[INFERENCE]` `HVC 0xC6000043` (`arg2=0`) mutates the EL2 log by appending `exynos_set_el2_log: exynos_get_el2_log called` on every call and appears to advance an internal HARX read cursor. It is therefore **not** strictly side-effect-free.
  - `[UNKNOWN]` Because HARX binary internals are closed-source, whether intermediate boot/runtime EL2 entries or `0x702` rejection records were skipped, overwritten by ring wrap, filtered by log level, or already drained cannot be established from the `24`-line + `64`-notice captures.
  - Accordingly, both documentation and runtime output drop "full/complete log dump" wording in favor of **bounded best-effort snapshot (may affect EL2 log/cursor; incomplete capture)**.

### 31.2 Self-Notice Stop State Machine, Honest Summary & Regression Coverage

- **Shared parser and state machine (`p3s-rescue/modules/p3s_abox_probe/p3s_el2_log.h`):**
  - Dual-compiled for kernel (`__KERNEL__`) and host C unit tests (`gcc -Wall -Wextra -Werror`) so test assertions exercise the exact kernel state machine.
  - `p3s_el2_strip_ts_prefix()` strips leading `[ <ts> : <cpu> ]` timestamps and `p3s_el2_line_is_self_notice()` recognizes timestamped or bare `exynos_set_el2_log: exynos_get_el2_log called` / `exynos_get_el2_log called` notices.
  - `p3s_el2_scan_page()` counts meaningful vs. self-notice lines and hashes timestamp-stripped meaningful content:
    - Pages containing `>= 1` meaningful line emit all sanitized lines (preserving mixed pages without dropping diagnostics) and reset the consecutive self-notice-only counter.
    - Consecutive pages containing **only** self-notices stop at `EXYNOS_EL2_LOG_SELF_NOTICE_LIMIT` (`2` pages) with `stop=incomplete_self_notice_loop`.
    - Mixed or meaningful pages whose timestamp-stripped meaningful content hashes identically to the previous meaningful page stop with `stop=incomplete_no_progress`.
    - Other distinct non-complete stop reasons (`complete` is always `0`): `incomplete_hvc_error`, `incomplete_empty_page`, `incomplete_identical_page`, `incomplete_dmesg_budget_cap` (`P3S_EL2_DMESG_BUDGET` = `1 << (CONFIG_LOG_BUF_SHIFT - 1)` = `64 KiB` on `v83` `CONFIG_LOG_BUF_SHIFT=17` to prevent `128 KiB` ring wrap), `incomplete_line_cap` (`4096`), `incomplete_byte_cap` (`64` pages / `256 KiB`), `incomplete_single_page_line_cap` (`24`), and `incomplete_single_page_limit`.
- **Module & wrapper contract (`p3s_abox_probe.c`, `p3s-rescue/scripts/p3s-abox-probe.sh`):**
  - Preserves defaults (`probe_el2_log=0`, `probe_el2_log_full=0`, `-ENODEV`, `arg2=0`, never `CLEAR=1`).
  - Logs `hvc get_el2_log_(single|full): summary complete=0 ... stop=<reason>` to `dmesg`.
  - Wrapper verifies the `p3s_abox_probe: start (` marker remains in `DMESG_DELTA` (`stage=verify`), prints/logs `EL2_LOG_CAPTURE: status=incomplete ...`, and fails closed at `stage=el2_log_summary` if an EL2 log flag was set without capturing a summary line.
- **Host verification (build `v4`, NOT re-run on `mb011`):**
  - `./p3s-rescue/scripts/test-abox-el2-log.sh`: **`ALL_TESTS_PASSED (8)`** (7 C state-machine tests + Python caller invariant check).
  - `./p3s-rescue/scripts/test-abox-probe.sh`: **`ALL_TESTS_PASSED (13)`** (including `EL2_LOG_CAPTURE` incomplete reporting, `stage=el2_log_summary`, and `stage=verify` ring-wrap guard).
  - `./p3s-rescue/scripts/test-verify-sound-guard.sh`: **`ALL_TESTS_PASSED (6)`**; `./scripts/checkpatch.pl --strict`: `0 errors, 0 warnings, 0 checks`.
  - Cross-built `p3s_abox_probe.ko` against `/tmp/p3s-v83-out/kbuild` (`build-v4.log`, `SHA256=6d6f94bebd8c1c3c70ada76bb7e44d60741d9ed7807334380054360025e5643e`, `p3s-abox-probe.sh --dry-run` `DRY_RUN_OK`).
  - **Device status:** intentionally not re-run automatically on `mb011` (`run-20261210T044929Z.log` already showed self-notices); any future supervisor run remains opt-in and will not yield full boot history if the EL2 cursor stays at tail.

## 32. Ephemeral Spike for Stock `AUD` / Calliope Authentication Path (`p3s_calliope_spike`, #60)

> **Execution status:** **Host-built only — do NOT run `insmod` on `mb011` until the supervisor explicitly authorizes execution.** Not compiled into `boot.img`, zero DT nodes enabled, zero firmware blobs in Git, and `v84b` remains `NOT-READY`.

### 32.1 Stock Sequence (`[FROM-SOURCE]`) vs. Measured `v83` Baseline & Unknowns

1. **`pd_aud` TZPC/S2MPU Restore Sequence (`[FROM-SOURCE]`):**
   - `vendor:drivers/soc/samsung/cal-if/pmucal_local.c:18-61`: `pmucal_local_enable()` executes PMU enable (`:39-40`), then if `pmucal_pd_list[pd_id].need_smc` is set (`<0x18d10204>` for `pd_aud` per `vendor:exynos2100.dts:3003`), invokes `exynos_pd_tz_restore()` (`:54-61`), followed by save/restore sequence (`:63-64`, restoring `SYSREG_AUD_BUS_COMPONENT_DRCG_EN=0xFFFFFFFF` and `SYSREG_AUD_MEMCLK=0x0` per `flexpmu_cal_local_exynos2100.h:177-178`).
   - `vendor:drivers/soc/samsung/exynos-pd_el3.c:34-46`: `exynos_pd_tz_restore()` calls `SMC_CMD_PREAPRE_PD_ONOFF` (`0x82000410`, `EXYNOS_WAKEUP_PD_DOWN`, `addr`, `RUNTIME_PM_TZPC_GROUP`) (`:38-41`), checks `res.a0` (`:42-43`), and forwards the post-SMC `pd` id `res.a1` (not a saved TZPC MMIO address) to `exynos_pd_restore_s2mpu(res.a1)` (`:45`), which calls `HVC_FID_BACKUP_RESTORE_S2MPU` (`0xC6000108`, `(EXYNOS_PD_S2MPU_RESTORE=1, pd, 0, 0)`) (`vendor:include/soc/samsung/exynos-hvc.h:31`, `vendor:include/soc/samsung/exynos-s2mpu.h:32-33`, `vendor:drivers/soc/samsung/exynos-s2mpu.c:522-531`).
   - Mainline `drivers/pmdomain/samsung/exynos-pm-domains.c:51-65,108-134,427-441` executes `SMC 0x82000410` at boot for `initial_on=1` `pd_aud` and saves the post-SMC `res.a1` in `pd->tzpc_s2mpu_pd`, **without** calling `0xC6000108` and without exporting any getter (`struct exynos_pm_domain` is file-local, and `Module.symvers` / `System.map` expose no accessor).
2. **Signed `calliope_sram.bin` Staging, Signature Verify & Stage-2 Unlock (`[FROM-SOURCE]`):**
   - `vendor:sound/soc/samsung/abox/abox_core.c:502-533`: `abox_core_download_firmware()` checks `fw->code_signed && fw->fw_imgloader_desc` (`:528-532`) and calls `imgloader_boot(fw->fw_imgloader_desc)`.
   - `vendor:drivers/soc/samsung/imgloader.c:98-121,150-247`: loads firmware (`:152-160`), calls `desc->ops->mem_setup()` (`:167-173`) -> `abox_imgloader_mem_setup()` (`vendor:abox_core.c:397-431`) which `memcpy_toio()`s `calliope_sram.bin` into `data->sram_base + 0` (`0x18e00000`, `vendor:exynos2100.dts:11890,11927-11934`, `fw_id=0`, `offset=0`), and runs `verify` then `stage2` (`imgloader.c:103-114` / `abox_imgloader_verify_fw()` at `vendor:abox_core.c:433-453`):
     - `exynos_verify_subsystem_fw("AUD", 0, 0x18e00000, size, ALIGN(size, SZ_64K))` (`vendor:abox_core.c:438-440`, `exynos-s2mpu.c:446-489`, shifts `exynos-s2mpu.h:20-21`) -> **`HVC 0xC6000110`** (`HVC_FID_VERIFY_SUBSYSTEM_FW`, `vendor:include/soc/samsung/exynos-hvc.h:34`, args `(x1=(fw_id<<32)|idx = 4, x2=0x18e00000 [64 KiB aligned], x3=83968 [4B aligned], x4=0x20000 [64 KiB aligned])`).
     - `exynos_request_fw_stage2_ap("AUD")` (`vendor:abox_core.c:446`, `exynos-s2mpu.c:386-414`) -> **`HVC 0xC6000102`** (`HVC_FID_REQUEST_FW_STAGE2_AP`, `vendor:include/soc/samsung/exynos-hvc.h:28`, args `(4, 0, 0, 0)`).
3. **`[MEASURED]` Baseline vs. `[UNKNOWN]` & Hang Risks:**
   - `[MEASURED]` On `v83` (`run-20261210T013346Z.log`), `pd_aud` is on (`cfg=0x1 sts=0x1`), `CMU_AUD` `gat_aclk` / `lhm_axi_p` = `0x00300000` (enabled), `sysreg_aud` `bus_drcg_en=0x0` `memclk=0x0`, and `SET_S2MPU(idx=4)` returns `a0=0x702`. Local host staging `mb011/firmware-staging/calliope_sram.bin` measures `83968` bytes (`0x14800`); zero blobs exist in Git or rootfs.
   - `[UNKNOWN]` Whether `0xC6000110` / `0xC6000102` succeed inside closed HARX EL2 on running `v83` without `0xC6000108` (`NOT_AVAILABLE` to an out-of-tree `.ko`) or early `exynos-el2` buffers, and whether an `83,968`-byte `memcpy_toio()` to `0x18e00000` + `0xC6000110` triggers an AXI/memory hang, SError, or watchdog reset on `v83` without `abox_enable()`/`MEMPG`/`CCLK_ASB`/`audif` setup (see §32.3).

### 32.2 Ephemeral Module (`p3s_calliope_spike`), Wrapper & Host Verification

- **Module & Shared Gate (`p3s-rescue/modules/p3s_calliope_spike/{Makefile,p3s_calliope_gate.h,p3s_calliope_spike.c}`):**
  - Strictly separate from read-only `p3s_abox_probe` (which stays untouched). Always returns `-ENODEV` so nothing remains loaded; never invokes `SMC`, `0xC6000100`, EL2 `CLEAR`, or clock/power register writes.
  - All opt-in boolean parameters default `0` (`bare insmod` prints plan only and returns `-ENODEV`):
    1. `do_pd_restore=1`: invokes `HVC 0xC6000108` (`(EXYNOS_PD_S2MPU_RESTORE=1, pd, 0, 0)`) only if the post-SMC `pd` id (`res.a1`) is readable by a module; otherwise logs `NOT_AVAILABLE` and skips without issuing any SMC.
    2. `do_sram_check=1`: verifies `pd_aud` PMU (`cfg`/`sts`), `cmu_aud` (`aclk`/`lhm_axi_p` gates), logs `sysreg_aud` (`drcg`, `memclk`), and reads first `16` bytes at `0x18e00000` read-only.
    3. `do_verify=1`: `request_firmware("calliope_sram.bin")` at runtime; logs `MISSING` and skips copy/HVC if absent; requires exact `size == 83968`; checks SRAM guards, `memcpy_toio` to `0x18e00000` (`wmb()`), then invokes `HVC 0xC6000110` (`AUD=4`, `fw_id=0`, `0x14800`, `0x20000`) and logs FID, args, `a0..a3`.
    4. `do_stage2=1`: invokes `HVC 0xC6000102` (`AUD=4`) **only** if `do_verify` succeeded (`a0==0`) in the same `insmod`; refused otherwise.
  - Any runtime/guard/`HVC` failure in an earlier requested step refuses all subsequent requested steps (`p3s_spike_run()` in `p3s_calliope_gate.h`).
- **Wrapper & Host Verification (NOT executed on `mb011`):**
  - `p3s-rescue/scripts/p3s-calliope-spike.sh`: defaults to `--dry-run` (zero SSH, `SHA256SUMS` enforced); `--run` passes zero params by default, captures `boot_id` + `pstore` before/after + `dmesg` delta, expects `-ENODEV`, verifies `start`/`plan`/`summary`/`done`, and fails closed on drift/errors.
  - `./p3s-rescue/scripts/test-calliope-spike-gate.sh`: **`ALL_TESTS_PASSED (8)`** (7 C state-machine & HVC-vector tests compiled with `gcc -Wall -Wextra -Werror` against `p3s_calliope_gate.h` + Python ABI/safety invariant check).
  - `./p3s-rescue/scripts/test-calliope-spike.sh`: **`ALL_TESTS_PASSED (9)`** (CLI/dry-run/param-0/arg-matrix/missing-fw/stage2-refused/earlier-fail/negative-controls).
  - `./scripts/checkpatch.pl --strict --no-tree -f p3s-rescue/modules/p3s_calliope_spike/{p3s_calliope_gate.h,p3s_calliope_spike.c}`: `0 errors, 0 warnings, 0 checks`.
  - Cross-built `p3s_calliope_spike.ko` against `/tmp/p3s-v83-out/kbuild` (`audio60-logs/calliope-spike/{build.log,modinfo.txt,SHA256SUMS}`): `SHA256=5df92cb2c5019c23835b87a5247911e3b5c828e54ed8737970cfd5c715432605`, `vermagic=7.3.0-p3s-rescue SMP preempt mod_unload aarch64`, `--dry-run` `DRY_RUN_OK`.
  - `[MEASURED]` Supervisor ran bare `insmod` on `mb011` (`run-20261210T051447Z.log`): plan printed, returned `-ENODEV`, `boot_id` unchanged.

### 32.3 Source Audit: `0xC6000108` Post-SMC PD ID & `v83` SRAM Clock / `--do-verify` Safety

1. **Post-SMC `pd` ID for `HVC 0xC6000108` (Decision: leave module unchanged, `NOT_AVAILABLE` + skip):**
   - `[FROM-SOURCE]` **Mainline storage & exposure (`drivers/pmdomain/samsung/exynos-pm-domains.c` + `/tmp/p3s-v83-out/kbuild`):**
     - `exynos_pd_tzpc_smc()` (`exynos-pm-domains.c:108-134`, called at boot for `initial_on=1` `pd_aud` at `:427-441`) invokes EL3 `SMC 0x82000410` and saves `res.a1` in `pd->tzpc_s2mpu_pd` (`:59,120`, `tzpc_s2mpu_pd_valid = true` at `:132`) inside file-local `struct exynos_pm_domain` (`:51-65`).
     - No symbol exports it (`Module.symvers` contains `0` `exynos_pd_*`/`tzpc` exports; `System.map:16169-16177,67217` shows internal `t`/`d` symbols only), `sysfs` exposes only write-only `power_cycle_test` (`DEVICE_ATTR_WO` at `:326,448`), `debugfs` creates zero entries (`CONFIG_DEBUG_FS=y` at `.config:4773`, `<linux/debugfs.h>` absent), `.config:619` (`# CONFIG_KPROBES is not set`) and `:4869` (`# CONFIG_FTRACE is not set`) disable dynamic probing/tracing, and DT (`arch/arm64/boot/dts/exynos/exynos2100.dtsi:1241-1250`) only carries `samsung,tzpc-addr = <0x18d10204>;` (EL3 input `x2`).
   - `[FROM-SOURCE]` + `[MEASURED]` **Vendor derivation (`exynos-pd_el3.c`, `pmucal_local.c`, `exynos-s2mpu.c`, `flexpmu_cal_local_exynos2100.h`, `exynos2100.dts`):**
     - `vendor:drivers/soc/samsung/cal-if/pmucal_local.c:54-61` passes `need_smc` (`0x18d10204`, `vendor:exynos2100.dts:3003`) to `exynos_pd_tz_restore()`, which (`vendor:exynos-pd_el3.c:34-46`) forwards EL3's runtime `SMC 0x82000410` return `res.a1` directly to `exynos_pd_restore_s2mpu(res.a1)` -> `HVC 0xC6000108` (`vendor:exynos-s2mpu.c:522-540`). No vendor code passes a compile-time constant.
     - `vendor:exynos2100.dts:18438-18448` (`s2mpu` node) lists `subsystem-names` (`"AUD"` = `4`) and `instance-names` (`"aud"` = `26`), not `s2mpu_pd_bitmap` (`exynos-s2mpu.c:287-290,564`) indices.
     - `vendor:flexpmu_cal_local_exynos2100.h:2360-2392` numbers `PD_AUD = 0` among `28` `pmucal_local_pdnum` entries (`0..27`), whereas `[MEASURED]` `HVC 0xC6000109` returned `s2mpu_pd_bitmap = 0x18e1c00079ed5` (`run-20261210T013346Z.log:35`, bits up to `48`), proving EL2/EL3 owns the S2MPU PD index space internally.
     - `[MEASURED]` Boot log `audio60-logs/acpm-audio-status/run-20261210T024929Z.log:13` recorded EL3 returning `TZPC init for power-domain@15861880: initial_on=1 res.a0=0x0 res.a1=0x0`.
   - **Conclusion:** Because `res.a1` comes only from EL3 `SMC 0x82000410` and is **not** a compile-time constant proven by two independent source locations (plus `0x0` would collide with `pd_id=0 = skip`), `p3s_calliope_spike` is left unchanged (`pd_restore=NOT_AVAILABLE`, skipped without SMC).

2. **`SYSREG_AUD_MEMCLK`, `CMU_AUD` & SRAM Safety (`do_sram_check` Safe; `--do-verify` NOT to be Run on `v83`):**
   - `[FROM-SOURCE]` **`SYSREG_AUD_MEMCLK=0x0` (`0x18c10108`) is ALREADY active/ungated:** `drivers/clk/samsung/clk.c:493,511-514` defines `MEMCLK_EN BIT(0)` and writes `0x0` to enable memory clocks (`1` = clock-gated), matching `vendor:flexpmu_cal_local_exynos2100.h:178` (`PMUCAL_SEQ_DESC(..., "SYSREG_AUD_MEMCLK", 0x18c10000, 0x0108, (0x1 << 0), (0x0 << 0), ...)`). Meanwhile `SYSREG_AUD_BUS_DRCG_EN=0x0` (`0x18c10104`, vendor `0xFFFFFFFF` at `:177`) occurs because mainline `aud_cmu_info` (`drivers/clk/samsung/clk-exynos2100.c:2515-2530`) and `exynos2100.dtsi:1363-1372` omit `.drcg_offset`/`.memclk_offset`/`samsung,sysreg` — leaving DRCG power-saving gating off, not cutting SRAM bus clocks.
   - `[FROM-SOURCE]` + `[MEASURED]` **`do_sram_check=1` (16-byte read-only read at `0x18e00000`) IS safe on `v83`:** `pd_aud` (`exynos2100.dtsi:1241-1250`) stays on (`cfg=sts=0x1`), `exynos2100_cmu_probe()` (`clk-exynos2100.c:2559-2586,2614-2616`) keeps `"cpu"` (`CLK_DOUT_CMU_AUD_CPU`) enabled and sets `QCH_CLOCK_REQ=1` across all 39 `aud_qch_regs` (`:2132-2172`), all 69 `aud_gate_clks` keep `CLK_IGNORE_UNUSED` (`:2311-2511`; measured `aclk=irq=lhm_axi_p=xclk=0x00300000`), and `v81` already read `0x18e00000..0x18f59ffc` (`§12`) cleanly with `/sys/fs/pstore` empty.
   - `[FROM-SOURCE]` + `[UNKNOWN]` **`--do-verify` (`83,968`-byte `memcpy_toio` to `0x18e00000` + `HVC 0xC6000110`) MUST NOT be run on `v83`:**
     - Mainline `v83` only enables `cmu_aud` `"cpu"` (`clk-exynos2100.c:2579`); unlike vendor `abox_enable()` (`vendor:abox.c:3198-3234`) + `flexpmu_cal_local_exynos2100.h:164-177`, `v83` never calls `clk_enable(clk_audif)`, leaves `"bus"`/`PLL_AUD0`/`PLL_AUD1` unrequested, never clears `ABOX_ARAM_CTRL` or runs `abox_silent_reset(false)` / `abox_gic_init_gic()`, and neither configures nor verifies `MEMPG_CON_ABOX_*` (`0x18c03004..0x3098`), `CLK_CON_GAT_ABOX_CCLK_ASB` (`0x203c`), or `CLK_CON_GAT_ABOX_CCLK_CA32` (`0x2040`).
     - In addition, `[UNKNOWN]` remains whether writing `83,968` bytes over the resident `0x18e00000` bootloader stub (`§12`) or calling `0xC6000110` on `v83` without `0xC6000108` / `exynos-el2` init triggers a bus hang or EL2 panic.
     - **Policy:** **Mark `--do-verify` (and therefore `--do-stage2`) as NOT TO BE RUN on `v83`** without explicit clock/ABOX/EL2 enablement and Download Mode recovery staging. Read-only `do_sram_check=1` alone is safe on `v83`.

### 32.4 Opt-In `pd_id` / `pd_id_set` Override for Step 1 (`0xC6000108`, Supervisor Decision Only)

- **Parameter & wrapper addition (`p3s-rescue/modules/p3s_calliope_spike/{p3s_calliope_gate.h,p3s_calliope_spike.c}`, `p3s-rescue/scripts/p3s-calliope-spike.sh`):**
  - Adds two separate parameters defaulting to `0`: `pd_id` (`ulong`, default `0`) and `pd_id_set` (`bool`, default `0`), wired in `p3s-calliope-spike.sh` via `--pd-id N` (requires `--do-pd-restore`, validates numeric `N`, forwards `pd_id_set=1 pd_id=N`).
  - Only when `do_pd_restore=1` **and** `pd_id_set=1` does step 1 invoke `HVC 0xC6000108` with `(EXYNOS_PD_S2MPU_RESTORE=1, pd_id, 0, 0)`; `pd_id_set=1 pd_id=0` executes `(1, 0, 0, 0)` cleanly with zero `0`-means-skip collision, and any `a0 != 0` failure still refuses all later requested steps.
  - Without `pd_id_set=1`, step 1 remains `NOT_AVAILABLE` and skips with zero HVC calls; default bare `insmod` passes no params and returns `-ENODEV`; no SMC is ever issued by the module.
- **Evidence classification & safety boundaries:**
  - `[MEASURED]` Once on `v83` (`audio60-logs/acpm-audio-status/run-20261210T024929Z.log:13`), `exynos-pd 15861880.power-domain` logged `SMC 0x82000410` returning `initial_on=1 res.a0=0x0 res.a1=0x0` at boot on this exact boot chain.
  - `[FROM-SOURCE]` Because `res.a1=0x0` comes from a single runtime boot observation rather than a two-source compile-time constant (§32.3), supplying it remains strictly opt-in (`pd_id_set=1`) at explicit supervisor discretion.
  - `[UNKNOWN]` Whether `HVC 0xC6000108(1, 0, 0, 0)` returns `a0=0` or mutates EL2 state on running `v83`.
  - **`v83` execution hold unchanged:** `--do-verify` and `--do-stage2` remain **NOT TO BE RUN on `v83`** (§32.3); only host cross-build and offline tests were executed (`p3s_calliope_spike.ko` `SHA256=55d617376583bd7a89a49119db164026fc539550955a1c365551cf2195b04b82`, `checkpatch.pl --strict` `0 errors, 0 warnings, 0 checks`, `test-calliope-spike-gate.sh` **`ALL_TESTS_PASSED (9)`**, `test-calliope-spike.sh` **`ALL_TESTS_PASSED (11)`**).

### 32.5 `v83` Supervisor Run Decision: `HVC 0xC6000108(1, 0, 0, 0)` vs. `do_sram_check`

1. **Trace & evidence classification of `HVC 0xC6000108(1, 0, 0, 0)` (`--do-pd-restore --pd-id 0`):**
   - `[MEASURED]` **Host artifact search:** Searching `~/phone-second-life-data` and `~/github_repos` found no HARX EL2 binary dump, disassembly, `sboot`/`hyp` partition image, or EL2 symbol table on host (`vendor:drivers/soc/samsung/exynos-el2.c:46-106,305-441` registers only the Linux crash buffer `0xC6000015`, dynamic LV3 tables `0xC6000010`/`0xC6000011`, and EL2 RAM log queries `0xC6000020`/`0xC6000043`). Runtime EL2 boot output on `mb011` (`audio60-logs/abox-probe/run-20261210T043858Z.log:12-37`) shows closed binary `H-Arx` (`ver=0xe1200100`, `base=0xc0000000 size=0x1400000`, S2MPU table `0xc1800000` `size=0x800000`, `pd_desc: S2MPU PD bitmap - 18e1c00079ed5`, plug-in `TEXT=0xc1401000..0xc1413000`, `RODATA=0xc1413000..0xc1416000`, `RWDATA=0xc1416000+`).
   - `[FROM-SOURCE]` **Vendor S2MPU backup/restore contract:**
     - `vendor:drivers/soc/samsung/exynos-s2mpu.c:522-540` defines `exynos_pd_restore_s2mpu(uint32_t pd)`: it checks `has_s2mpu(pd)` (`exynos-s2mpu.c:287-290`, testing `s2mpu_pd_bitmap & BIT_ULL_MASK(pd)` populated via `HVC 0xC6000109` at `:868-870`) and then invokes `exynos_hvc(HVC_FID_BACKUP_RESTORE_S2MPU, EXYNOS_PD_S2MPU_RESTORE, pd, 0, 0)` = `HVC 0xC6000108(1, pd, 0, 0)` (`vendor:include/soc/samsung/exynos-hvc.h:31`, `vendor:include/soc/samsung/exynos-s2mpu.h:32-33`). Its counterpart `exynos_pd_backup_s2mpu(uint32_t pd)` (`exynos-s2mpu.c:502-520`) passes `EXYNOS_PD_S2MPU_BACKUP=0`.
     - `vendor:drivers/soc/samsung/exynos-pd_el3.c:19-47` & `vendor:drivers/soc/samsung/cal-if/pmucal_local.c:54-61,116-123` execute `SMC 0x82000410(IN_DOWN=0)` -> `exynos_pd_backup_s2mpu(res.a1)` (`BACKUP=0`) before PMU power-off, and `SMC 0x82000410(WAKEUP=1)` -> `exynos_pd_restore_s2mpu(res.a1)` (`RESTORE=1`) after PMU power-on.
     - Mainline `drivers/pmdomain/samsung/exynos-pm-domains.c:108-134,250-274,427-441` issues `SMC 0x82000410(WAKEUP=1)` once at boot for `initial_on=1` (`pd_aud` `15861880.power-domain`) without ever calling `BACKUP=0` or `HVC 0xC6000108`.
   - `[MEASURED]` **Runtime preconditions on `v83`:** `HVC 0xC6000109` returns `s2mpu_pd_bitmap = 0x18e1c00079ed5` (bit `0` = `1`, `audio60-logs/abox-probe/run-20261210T013346Z.log:15`), `SMC 0x82000410` returned `res.a0=0x0 res.a1=0x0` once at boot for `15861880.power-domain` (`audio60-logs/acpm-audio-status/run-20261210T024929Z.log:13`), `pd_aud` is on (`cfg=0x1 sts=0x1`, `run-20261210T013346Z.log:18`), `HVC 0xC6000100(idx=4)` returns `a0=0x702`, and neither `exynos-s2mpu` (`vendor:exynos-s2mpu.c:152-199,699-725`) nor `exynos-el2` crash-reporting (`vendor:exynos-el2.c:370-377`) is wired in `v83`.
   - `[UNKNOWN]` **Internal HARX behavior (dominates safety assessment):**
     - **Which S2MPU channel(s) map to `pd=0`:** Linux never sees EL2's `pd_desc` table mapping `pd_bitmap` index `0` (`0x18e1c00079ed5`) vs. subsystem enable mask bit `26` (`0xC6000121 = 0x3bffffffffff`).
     - **State read by EL2 on `(1, 0, 0, 0)`:** Unknown whether HARX validates a per-`pd` "backup valid" flag in `RWDATA` (`0xc1416000+`) populated only by `BACKUP=0`, reads a static boot-initialized backup slot, or reads/writes `0xc1800000+` S2MPU tables.
     - **State written, failure, hang, and S2MPU re-arm behavior:** Because `BACKUP=0` was never called on `v83`, it is unknown whether `HVC 0xC6000108(1, 0, 0, 0)` (a) safely rejects with a non-zero error code, (b) overwrites live S2MPU hardware registers for `pd=0` from a zeroed/stale slot — re-arming, misconfiguring, or locking `pd=0` DMA/channel attributes — or (c) raises an unhandled synchronous EL2 fault / SError / AXI bus hang on unclocked S2MPU MMIO (without `v83` `HVC 0xC6000015` crash reporting or S2MPUFD IRQs).

2. **Trace & evidence classification of `do_sram_check` (`0x18e00000`, `16` B) with `memclk=0`:**
   - `[FROM-SOURCE]` **`sysreg_aud memclk=0` (`0x18c10108`) means SRAM clocks are UNGATED/ENABLED:** `drivers/clk/samsung/clk.c:493,511-514` defines `MEMCLK_EN BIT(0)` and writes `0x0` to enable memory clocks (`1` = gated), matching `vendor:drivers/soc/samsung/cal-if/exynos2100/flexpmu_cal_local_exynos2100.h:178` (`SYSREG_AUD_MEMCLK`, mask `0x1`, value `0x0`). `SYSREG_AUD_BUS_DRCG_EN=0x0` (`0x18c10104`) only disables power-saving dynamic clock gating (`§32.3`).
   - `[FROM-SOURCE]` **`p3s_calliope_spike` clock/power guards:** `p3s_spike_read_sram_head()` (`p3s-rescue/modules/p3s_calliope_spike/p3s_calliope_spike.c:101-167,206-234`) verifies `15861880.power-domain` and `18c00000.clock-controller` `pm_runtime_active()`, `pd_aud` PMU `cfg`/`sts` `BIT(0)==1`, and `CMU_AUD` `gat_aclk` (`0x2010`) + `gat_lhm_axi_p` (`0x2058`) `BIT(21)==1` before `ioremap(0x18e00000, 0x20000)` and `4` `readl_relaxed()` calls (`16` B, zero writes). Mainline `clk-exynos2100.c:2559-2586,2614-2616,2311-2511` keeps `cpu` clock, `aud_qch_regs` (`QCH_CLOCK_REQ=1`), and `CLK_IGNORE_UNUSED` gates active.
   - `[MEASURED]` **`v81` SRAM probe + `v83` MMIO proof:** On `v81` (`§12`, `docs/p3s-abox-audio-audit.md:190-208`), ephemeral `p3s_abox_sram_ro` (single `readl(0x18e00000)=0x14000001`) and `p3s_abox_sram_ro8` (`8` words across `0x18e00000..0x18f59ffc`) passed cleanly with `insmod`/`rmmod rc=0`, an `80 s` soak, zero SError, and `/sys/fs/pstore` empty. On `v83` (`audio60-logs/abox-probe/run-20261210T013346Z.log:18-36`), with the exact measured state `pd_aud cfg=0x1 sts=0x1`, `aclk=0x00300000`, `lhm_axi_p=0x00300000`, `bus_drcg_en=0x0`, `memclk=0x0`, guarded reads across `abox[0x18c50000..+0x1c]` and `uaif2[0x18c50c20..+0x0c]` completed cleanly (`boot_id` unchanged, `pstore_after=0`). Taken together with the module's runtime guards, reading `16` B at `0x18e00000` with `do_sram_check=1` is assessed as safe enough to run on `v83` (while noting `memclk=0x0` alone is not proof that a read can never stall; see `§32.6`).

3. **Per-step `v83` execution verdicts, abort criteria & next resolution step:**

   | Spike step / flag | `v83` Verdict | Rationale summary |
   |---|---|---|
   | Bare `insmod` (no `--do-*`) | **`RUN`** (done) | Already verified `SPIKE_PASS` on `v83` (`run-20261210T051447Z.log`, `-ENODEV`, prints plan). |
   | `--do-sram-check` (`do_sram_check=1`, alone) | **`RUN`** | Safe read-only `16` B read at `0x18e00000` under PMU/`CMU_AUD` guards; proven non-stalling by `clk.c:493,511-514` + `v81` `§12` + `v83` `run-20261210T013346Z.log`. |
   | `--do-pd-restore --pd-id 0` (`HVC 0xC6000108(1, 0, 0, 0)`) | **`DO-NOT-RUN`** | `[UNKNOWN]` dominates: closed HARX EL2, no EL2 dump on host, `BACKUP=0` never executed on `v83`; risk of S2MPU register overwrite/re-arm or unlogged EL2 fault/hang. |
   | `--do-verify` (`0xC6000110`) / `--do-stage2` (`0xC6000102`) | **`DO-NOT-RUN`** | Unchanged hold per `§32.3`/`§32.4` (`83,968` B SRAM write + unverified HVC path without ABOX/EL2 setup). |

   - **Exact supervisor command line for the single authorized `v83` run (`--do-sram-check` only):**
     ```bash
     p3s-rescue/scripts/p3s-calliope-spike.sh --run 192.168.178.155 --do-sram-check \
       --log ~/phone-second-life-data/mb011/build/audio60-logs/calliope-spike/run-sram-check.log
     ```
     (Expect `INS_RC=1` from `-ENODEV`, `loaded=none`, `boot_before == boot_after`, `pstore_before == pstore_after == 0`, `sram_check=ok`, `SPIKE_PASS`.)
   - **Abort & rollback criteria (`p3s-rescue/scripts/p3s-calliope-spike.sh:134-144,304-361` & `p3s_calliope_spike.c:101-167`):**
     - **Pre-run abort:** abort immediately if `--dry-run` fails, `SHA256SUMS` mismatches (`55d617376583bd7a89a49119db164026fc539550955a1c365551cf2195b04b82`), or target kernel != `7.3.0-p3s-rescue`.
     - **In-module guard abort:** skip `ioremap`/`readl_relaxed` cleanly and log `guard skip:` if `15861880.power-domain` / `18c00000.clock-controller` runtime PM is inactive, `pd_aud` `cfg`/`sts` `BIT(0) != 1`, or `CMU_AUD` `gat_aclk`/`gat_lhm_axi_p` `BIT(21) != 1`.
     - **Post-run abort:** fail if `INS_RC == 0`, module stays loaded (wrapper attempts `rmmod`), `dmesg` delta lacks `start`/`plan`/`done`/`summary`, `boot_after != boot_before`, `pstore_after != pstore_before`, or `sram_check != ok` (if an unexpected fault/reboot occurs, inspect `/sys/fs/pstore` first; `boot.img` on flash stays untouched `v83` with Download Mode + `heimdall flash --BOOT` as fallback).
   - **Single cheapest measurement to resolve `HVC 0xC6000108` `[UNKNOWN]`:**
     - **Offline static disassembly on host of the matching Samsung `SM-G998B` (`p3s`) signed HARX / EL2 firmware binary** (see §32.6 below regarding `SM-G998B` vs. `SM-G991B`) extracted **read-only** from the device's stock `BL` / `harx` partition slice or matching stock Samsung `BL_*.tar.md5` firmware archive (do **not** attempt to read `0xc0000000..0xc1400000` from an NS-EL1 `.ko`, as EL2 Stage-2/S2MPU protects hypervisor memory). Static inspection of the `0xC6000108` (`EXYNOS_PD_S2MPU_RESTORE`) and `0xC6000100` (`SET_S2MPU`) HVC handlers answers with zero device mutation: (1) what `pd_desc` index `pd=0` maps to, (2) whether `RESTORE=1` checks a `BACKUP=0` flag or writes live S2MPU registers unconditionally, and (3) what exact condition causes `0xC6000100(idx=4)` to return `0x702`.

### 32.6 Host Firmware Inventory, Acquisition Path & Offline HARX Inspection Helper

1. **Local host inventory (`vmware006`, read-only):**
   - **Present under `~/phone-second-life-data/mb011/stock/`:** `stock-recovery.img` (`5.4.242-30958140-abG998BXXSJHZC2`, board `SRPTH19D019RU`, `SAMSUNG,P3S_EUR_OPENX`), `stock-dtbo.img`, `stock-vbmeta-ap.img`, `stock-vbmeta-bl.img` (byte-identical `10,128`-byte `cd86d91b...` copy of `stock-vbmeta-ap.img` carrying only `recovery`/`dtbo`/`prism`/`optics` AVB descriptors), `stock-vbmeta_system.img`, `super.img.lz4`, `wifi-vendor/`, and `bt-vendor/`. **Zero `BL_*.tar.md5`, `harx.bin(.lz4)`, `sboot.bin`, `uh.bin`, or `uhuh.bin` files for Exynos 2100 exist on `vmware006`.**
   - **Other models/SoCs on host (not valid candidates for `mb011`):** `mb013` holds `SM-G973F` (Exynos 9820 `listing-BL_G973FXXSGHWC1` with `uh.bin.lz4`, no `harx.bin`), and `mb007` holds S10+ `uh.bin` under `/mnt/sd512/`. Meanwhile `mb011` PIT entry `#16` (`~/phone-second-life-data/mb011/pit/pit.txt:271-283`) explicitly separates `HARX` (`harx.bin`, `768` x `4 KiB` blocks = `3 MiB`) from `UH` (`uh.bin`) and `BOOTLOADER` (`sboot.bin`).
   - **Device model provenance (`SM-G998B` vs. `SM-G991B`):** Local `mb011` records (`~/github_repos/phone-second-life/devices/mb011/README.md`, `devices.json`, `stock-recovery.img`) identify `mb011` as **`p3s` / Galaxy S21 Ultra 5G `SM-G998B`** on bootloader **`G998BXXSJHZC2`** (`rp=19`, CSC `DBT`/`OXM`), **not** `SM-G991B` (`o1s` / Galaxy S21 base). An `SM-G991B` `BL` cannot be assumed identical to `mb011`'s `v83` `H-Arx` (`ver=0xe1200100`, `pd_bitmap=0x18e1c00079ed5`) without direct binary comparison.
   - **Host unpacking / RE tools:** Present on `vmware006`: `aarch64-linux-gnu-objdump`, `objdump`, `readelf`, `strings` (GNU Binutils `2.46`), `lz4` (`v1.10.0`), `tar` (`1.35`), `unzip`, `python3` (`3.14.4`), `unpack_bootimg`. Absent: `ghidra`, `radare2`/`r2`, `rizin`, `binwalk`, and `FUS auth_param.dat` (required by `~/github_repos/phone-second-life/tools/samsung_fus.py`; `samloader` binary exists separately in `mb013/firmware/android12/samloader-2.2.0/`).

2. **Exact missing artifact & legitimate acquisition path:**
   - **Exact missing artifact:** **`BL_G998BXXSJHZC2_*.tar.md5`** (`10,936,433` B, `SHA-256` prefix `91ed463e...`) containing **`harx.bin.lz4`** / **`harx.bin`**.
   - **Existing verified source (`mb005`):** Per `~/github_repos/phone-second-life/devices/mb011/README.md` and `~/phone-second-life-data/mb011/recovery/RESEARCH-REPORT.md`, the CRC/MD5-verified Samsung FUS package is already stored on `mb005` at `/home/user/mb011-stock/SM-G998B_5_20260310114221_btvwlikit9_fac.zip` (`9,660,966,859` B, `SHA-256 1b06b3d00e213c75eb6db9c85ec5a5d92e4c1218e3172e5c896882f3e2861b77`, `G998BXXSJHZC2/G998BOXMJHZC2/G998BXXSJHZA6`, `DBT`). Copying only that `BL_*.tar.md5` into private gitignored `~/phone-second-life-data/mb011/stock/` on `vmware006` (never into any Git repo) completes local host availability; otherwise it must be fetched via Samsung FUS (`SM-G998B`, `DBT`/`EUX`, build `G998BXXSJHZC2`).

3. **Offline host inspection helper (`p3s-rescue/scripts/p3s-harx-inspect.py` & `test-harx-inspect.sh`):**
   - **Capabilities & safety guards:** Accepts an explicit local `--input` (`.zip`, Odin `.tar`/`.tar.md5`, `.lz4`, ELF64, or raw binary); performs zero network fetches; rejects path traversal (`..`, leading `/`, `\`, NUL), symlinks/non-regular tar or zip members, oversized inputs (`128 MiB` tar / `16 MiB` harx caps), and `--extract-dir` paths inside any `.git` repository; validates optional Odin trailing MD5 footers; checks model/build provenance against `SM-G998B` (`p3s`) vs. mismatching models (`SM-G991B`/`SM-G973F`); and scans aligned `le32` literals plus AArch64 `MOVZ`+`MOVK(LSL #16)` pairs for `0xC6000108`/`0xC6000100` with optional bounded `objdump` disassembly (`--disasm`).
   - **Next-step invocation once `BL_*.tar.md5` is copied privately to `vmware006`:**
     ```bash
     ./p3s-rescue/scripts/p3s-harx-inspect.py \
       --input ~/phone-second-life-data/mb011/stock/BL_G998BXXSJHZC2_*.tar.md5 --disasm
     ```
   - **Limitations:** Cannot bypass encrypted/compressed proprietary headers if Samsung wraps `harx.bin` in a non-ELF envelope (if `harx.bin` has a signed wrapper header or jump-table-only dispatch without direct `MOVZ`/`MOVK` or `le32` literals, interactive reverse engineering with Ghidra/radare2 on the private binary is still needed after extraction).

4. **`v83` run decision & `memclk=0` nuance (`RUN` / `DO-NOT-RUN`):**
   - **`--do-pd-restore --pd-id 0` (`HVC 0xC6000108(1, 0, 0, 0)`):** **`DO-NOT-RUN`** remains in force (no local `SM-G998B` `BL`/`harx.bin` exists on `vmware006` yet to inspect `0xC6000108` or `0xC6000100`).
   - **`--do-verify` (`0xC6000110`) / `--do-stage2` (`0xC6000102`):** **`DO-NOT-RUN`** remains in force (`§32.3`/`§32.4`).
   - **`--do-sram-check` (`0x18e00000`, `16` B, alone):** **`RUN`** remains authorized, noting explicitly that **`sysreg_aud memclk=0x0` alone is NOT proof that a read can never stall**; the `RUN` decision rests jointly on `memclk=0x0` indicating ungated memory clocks (`drivers/clk/samsung/clk.c:493,511-514`), in-module `pd_aud` + `CMU_AUD` gate checks (`p3s_calliope_spike.c:101-167`), and prior clean `v81` SRAM (`§12`) and `v83` guarded MMIO (`run-20261210T013346Z.log`) measurements under `-ENODEV` abort rules (`§32.5`).

### 32.7 HARX binary acquired on-device: HVC 0xC6000108/0xC6000100 semantics

1. **Extraction & `p3s-harx-inspect.py` scan (`mb011`, read-only, no `insmod`):**
   - **Partition source:** `/dev/disk/by-partlabel/harx` (`-> /dev/sda8`, `3 MiB` = `3,145,728` B) copied via `sudo dd` to private non-git `/var/tmp/harx-priv/harx.bin` (`dir 0700`, `file 0600`).
   - **SHA-256:** `5564dcb1f59c4a66a4c69f7042fb30ee14c97a31ba5a77427c4a08612e1dc21e`.
   - **Header / image layout:** `"Exynos_H-Arx"` at `0x10`; HARX base `0xc0000000` (`[0xf558]`); pointer table at `0xf3c0..0xf560` (`[0xf3d8]=0xc00105a8` `48` S2MPU instances stride `0x14c`, `[0xf3e8]=0xc0014470` `13` subsystems stride `0x58`, `[0xf3f8]=0xc0029e40` `49`-entry `pd_desc` table stride `16`, `[0xf500]=0xc002a150` `pd_bitmap`).
   - **HVC dispatcher hits (`p3s-harx-inspect.py --disasm --json`, `aarch64-movz-movk` on `w1` inside `0x1534..0x1780`):**
     - `0xC6000020` (`GET_HARX_INFO`): `0x15f0`
     - `0xC6000043` (`GET_EL2_LOG`): `0x1624`, `0x1634`
     - `0xC6000100` (`SET_S2MPU`): `0x1680` (`-> 0x1e24`)
     - `0xC6000109` (`GET_S2MPU_PD_BITMAP`): `0x1694`, `0x16a4` (`-> 0x1ea4 -> 0x33f8`)
     - `0xC6000102` (`REQUEST_FW_STAGE2_AP`): `0x16d4` (`-> 0x1fc8 -> 0x5460`)
     - `0xC6000108` (`BACKUP_RESTORE_S2MPU`): `0x1714` (`-> 0x3408`; also reached via SMC/helper `0xd34 -> 0x3408`)
     - `0xC6000121` (`CHECK_S2MPU_ENABLE`): `0x1734`, `0x1744` (`-> 0x1eb0 -> 0x3b20`)
     - `0xC6000110` (`VERIFY_SUBSYSTEM_FW`): `0x1754` (`-> 0x1fd4 -> 0x565c`)
     - `0xC6000120` (`CHECK_STAGE2_ENABLE`): `0x1764` (`-> 0x3b14`)
   - Note: `0x156c..0x1574` saves NS-EL1 HVC registers `x1->x28` (1st arg), `x2->x26` (2nd arg), `x3->x19` (3rd arg), `x4->x20` (4th arg).

2. **`HVC 0xC6000108` (`BACKUP_RESTORE_S2MPU`) disassembly & exact semantics:**
   - **Dispatch (`0x1714..0x1730`):**
     ```text
     1714: 52802101  mov w1, #0x108
     1718: 72b8c001  movk w1, #0xc600, lsl #16
     171c: 6b01001f  cmp w0, w1
     1720: 54004f61  b.ne 0x210c
     1724: 2a0203e0  mov w0, w2        // w0 = pd (2nd HVC arg, x2)
     1728: 2a1c03e1  mov w1, w28       // w1 = op (1st HVC arg, x1: 0=BACKUP, 1=RESTORE)
     172c: 94000737  bl 0x3408
     ```
     This matches vendor `exynos-pd_el3.c:30` (`x1 = op`, `x2 = pd`) and `p3s_calliope_spike.c` (`arg1=1, arg2=pd`).
   - **Handler `0x3408..0x3518` (`w0=pd`, `w1=op`):**
     ```text
     340c: cmp w0, #0x30               // pd > 0x30 -> log 0xd8e8, return 0x2001
     3448: cmp w1, #0x1                // op > 1 -> return 0x2002
     3454: mov x1, #0x1000000000000    // BIT(48)
     3458: lsr x1, x1, x0
     345c: tbz w1, #0, 0x3474          // pd == 0x30:
     3460: cmp w21, #0x1               //   if op == 1: bl 0x453c (*(u32*)0x15440000 = 1)
     346c: mov x2, #0x0                //   return 0
     3478: ubfiz x2, x4, #4, #32       // entry = *(0xf3f8)[0xc0029e40] + pd*16
     3484: ldrb w3, [x1, #12]          // flag == 0 ("has no S2MPU") -> log 0xd904, return 0x2003
     34ac: ldr w2, [x0, x2]            // start (+0)
     34b0: ldr w20, [x1, #4]           // limit (+4)
     34b8: cmp w2, w20                 // start > limit -> log 0xd939, return 0x2004
     34e0..3504: for w19 = start..limit:
       x0 = 0x4bb4(w19)                // s2[w19] at 0xc00105a8 + w19*0x14c
       op==0 -> bl 0x43a4 (BACKUP)
       op==1 -> bl 0x4444 (RESTORE)
     ```
   - **Per-PD table initialization (`0x5f14`, called from boot `S2MPU_INIT` at `0x4a9c`):**
     - `0xc0029e40` is all zeros in the on-disk binary; at boot `0x5f14` walks S2MPU instances `w19=0..0x2f` (`48` entries at `0x105a8`, skipping `{42,46}` when `*(0x10000010) & 0xf00000` is non-zero), reads `pd = s2[w19]+24`, sets `entry[+0] = w19` and `entry[+12] = 1` on first sight of `pd`, updates `entry[+4] = w19` (`limit`) and `entry[+8] = s2[w19]+32`, ORs `BIT(pd)` into `pd_bitmap`, ORs `BIT(48)`, and stores `0x18e1c00079ed5` to `*(0xf500)` (`0xc002a150`).
     - In `s2[0..47]`, **`s2[26]` (offset `0x12760`) is `"AUD"`, `subsys=4`, `PA=0x18d70000`, `pd=0`, `vid=0`, `+32=2`**, and no other entry has `pd=0`. Thus at runtime `pd_desc[0]` has `start=26, limit=26, flag=1`.
   - **Backup (`0x43a4`) vs. Restore (`0x4444`) and live S2MPU state:**
     - `0x43a4` (`BACKUP=0`) copies live S2MPU SFRs at `[s2+20] + {0x00, 0x04, 0x08, 0x28, 0x30, 0x38}` into RAM slots `s2 + {0x24, 0x28, 0x2c, 0x140, 0x144, 0x148}` and copies `34` MPTC/L2 entries (`w2=0..0x21`) from `[s2+20] + 0x4000 + (vid<<9) + (w2<<3) + (w2>3?0xf0:0) + {+4,+0}` into `s2+0xb8+w2*4` and `s2+0x30+w2*4`.
     - `0x4444` (`RESTORE=1`) copies those RAM save slots **unconditionally back** into the live MPTC/L2 registers and live SFRs `[s2+20] + {0x20, 0x38, 0x30, 0x08, 0x04, 0x00}` (`0x18d70000` = `CTRL0`).
     - **No `backup_valid` guard exists in `0x3408` or `0x4444`:** neither `0x4750..0x4aa8` (`S2MPU_INIT`) nor any other boot path calls `0x43a4` (only `0x34fc` via `0xC6000108(0, pd)` and `0x354c` suspend-all call it). In `harx.bin`, bytes `s2[26]+0x24..+0x14b` (`296` B) are **all `0x00`**. Calling `HVC 0xC6000108(1, 0, 0, 0)` without a prior `BACKUP=0` writes `0` over `0x18d70000` (`CTRL0`, previously enabled to `0x7` by `0x3c6c` at boot) and its L2/config registers.

3. **Plain answers to the three `[UNKNOWN]` of §32.5:**
   1. *Which S2MPU channel(s) map to `pd=0`?* **`s2[26]` (`"AUD"`, S2MPU base `0x18d70000`, `vid=0`, `subsys=4` `"ABOX"`).** `pd_desc[0]` maps `pd=0` to `start=26, limit=26, flag=1`.
   2. *What state does EL2 read on `(1, 0, 0, 0)`?* **It reads `s2[26]+0x24..0x148` in HARX RW data without checking any `backup_valid` flag.** If `BACKUP=0` was never executed after boot, those `296` B are all zeros (`0/296` non-zero in image).
   3. *What does it write / can it fail cleanly or corrupt/hang?* It will **not** reject `(1, 0, 0, 0)` (`flag=1`, `26<=26`); instead `0x4444` **blindly overwrites `0x18d70000` (`CTRL0`) and its MPTC/L2 registers with zeroed save slots** (disabling/corrupting an already live `AUD` S2MPU whose `BIT(26)=1` in `0xC6000121`), or traps/faults if `pd_aud` clocks are gated.

4. **Other HVC handlers (`0x1534..0x5e18`) & reachability on `mb011`:**
   - **`0xC6000100` (`SET_S2MPU`, `0x1e24..0x1ea0`):** Takes lock `[0xf548]`, checks `idx <= 0xc` (`12`) and **`0x4be8(idx)` (`sub[idx].type(+16)`) `== 2`**; otherwise returns **`0x702`**. Dispatches on `arg3` size (`0x8000->0x5d38`, `0x1000->0x5e18`, `0x10000->0x5c54`, else `0x5b88` -> `0x4fcc` blacklist overlap `0xe018`, `0x5ae4` S2MPU MMIO overlap `0x...70b`, `0x3928` PT update, `0x4c04 -> 0x42f8` range invalidation). **`type(+16) == 2` holds ONLY for `sub[7]` (`PCIE_GEN2`) and `sub[11]` (`PCIE_GEN4`); `sub[4]` (`ABOX`) has `type=1`, explaining `a0=0x702` on `mb011` (`NOT_APPLICABLE` to `ABOX`).**
   - **`0xC6000109` (`GET_S2MPU_PD_BITMAP`, `0x1ea4 -> 0x33f8`):** Ignores args; returns `*(u64*)(*(0xf500))` = `0x18e1c00079ed5` (**reachable**, matches measured `run-20261210T013346Z.log:15`).
   - **`0xC6000120` (`CHECK_STAGE2_ENABLE`, `0x1764 -> 0x3b14`):** Ignores args; returns `mrs x0, hcr_el2; and x0, x0, #1` (**reachable**).
   - **`0xC6000121` (`CHECK_S2MPU_ENABLE`, `0x1eb0 -> 0x3b20`):** Walks `sub[0..12]` `s2_list` (`0x30`-terminated; `sub[4]` `"ABOX"` list `[26, 0x30]`), checks `([s2+20]+0) & 7 == 7` (`0x3c54`), ORs `BIT(s2_idx)` into `x21` -> `0x3bffffffffff` (**reachable**; `BIT(26)=1` proves `AUD` S2MPU `0x18d70000` is already enabled at boot on `mb011`).
   - **`0xC6000110` (`VERIFY_SUBSYSTEM_FW`, `0x1fd4 -> 0x565c`):** Validates `x2,x3,x4 != 0` (else `0xe002`), `subsys_idx <= 12` (`0x702`), `sub[idx] != NULL` (`0x703`), `sub[idx].type == 1` (`0x800`), `fw_id < sub[idx].fw_cnt` (`sub[4].fw_cnt(+32) == 12`, else `0x808`), granule from `+56` (`fw_base < 1 GiB`, `0`=`4 KiB` for `ABOX`, else `0x801`) alignment of `fw_base` (`0x802`) and `fw_mem_size` (`0x803`), sets S2MPU blacklist (`0x520c`, `0x807` on fail), invokes TF-A EL3 SMCs `0xc2001027` + `0xc200101d` (`0x9aa4`) on the last `0x200`/`0x210` B footer of `fw_bin_size`, and on match copies the `64` B hash and sets **`sub[idx].verified(+80) = 1`** (on mismatch, restores blacklist via `0x5324` and returns the verification error). **Reachable on `mb011`** only with Samsung-signed `calliope_sram.bin` staged in `4 KiB`-aligned ABOX SRAM (`0x18e00000`).
   - **`0xC6000102` (`REQUEST_FW_STAGE2_AP`, `0x1fc8 -> 0x5460`):** Validates `subsys_idx <= 12` (`0x702`), `sub[idx] != NULL` (`0x703`), `type == 1` (`0x800`), **`sub[idx].verified(+80) != 0`** (else **`0x804`**), then programs S2MPU stage-2 PT entries (`0x41c0`) and writes `(vid<<16)|3` (`0x42dc`) to `[s2+20]+0x1000` for every instance in `sub[idx].s2_list` (`s2[26]` for `ABOX`). **Reachable on `mb011` only after `0xC6000110` succeeds (`verified==1`).**

5. **Spike recommendations (`RUN` / `DO-NOT-RUN`; no `insmod` executed here):**
   - **`--do-pd-restore` (`0xC6000108`):** **`DO-NOT-RUN`** (`AUD` S2MPU `s2[26]` is already enabled per `0xC6000121` bit `26`, while `(1, 0, 0, 0)` overwrites `0x18d70000` with uninitialized zero save slots unless `BACKUP=0` ran first).
   - **`--do-verify` (`0xC6000110`):** **`DO-NOT-RUN`** as a standalone spike (writes `83,968` B to live SRAM, blacklists `[0x18e00000..+0x20000)`, requires signed stock `calliope_sram.bin` trailer + paired `0xC6000102` under proper ABOX reset/power sequencing).
   - **`--do-stage2` (`0xC6000102`):** **`DO-NOT-RUN`** standalone (returns `0x804` without prior `0xC6000110` verification; when armed, enables AP/master stage-2 S2MPU access for ABOX SRAM).

### 32.8 CALLIOPE_SRAM payload vs `0xC6000110` verification requirements

1. **HARX `0xC6000110` (`0x565c..0x5a94`) & EL3 SMCs `0xC2001027` / `0xC200101D`:**
   - **Pre-SMC S2MPU blacklist (`0x5824 -> 0x520c`):** Checks `0x5ae4` (no overlap with any S2MPU SFR `0x10000`-byte window), calls `0x4d98` to append `(fw_base, fw_base + fw_mem_size, subsys_idx=4)` to the `30`-entry HARX blacklist table, and calls `0x4c90` (`0x3928`) to mark `[0x18e00000..0x18e20000)` `NO_ACCESS` in every other subsystem's `< 1 GiB` page table (`[sub[i]+0x30]`).
   - **SMC #1 — Digest computation (`0x585c..0x58c0`, FID `0xC2001027` via `0x9aa4: dsb sy; smc #0; ret`):**
     - Registers: `x0=0xc2001027`, `x1=x19` (`384`-byte `dc civac`-cleaned struct at `[sp]`), `x2=w24` (`3` when `fw_base < 1 GiB`, else `2`), `x3=0`, `x4=0`.
     - Struct `x19` fields: `[+0x00]=3`, `[+0x04]=2`, `[+0x08]=fw_base`, **`[+0x10]=fw_bin_size - 0x200`** (hashes payload + `16`-byte header, excluding the trailing `0x200`-byte signature block), `[+0x18]=x21` (`64`-byte output buffer invalidated via `dc ivac` at `0xa3e4`), `[+0x20]=0x40` (`64` B). Non-zero SMC return aborts via `0x59b4` (`0x5324` blacklist restore).
   - **Cached digest comparison & `64`-byte verified slot (`0x58d8..0x5900`):**
     - Computes `x27 = *(u64*)(sub[idx]+40) + fw_id * 64` (`0xc002a3b0 + fw_id * 64` for `sub[4]="ABOX"`, zero-initialized in `harx.bin`).
     - Calls `0xa5b8` (`memcmp(x27, x21, 64)`): if equal (`cbz w0, 0x59fc`), skips EL3 signature verification and sets `sub[idx].verified(+80) = 1`; on mismatch (`0x5904+`), invokes SMC #2.
   - **SMC #2 — Signature verification (`0x5924..0x59ec`, FID `0xC200101D` via `0x9aa4`):**
     - Registers: `x0=0xc200101D`, `x1=[x29,#108]` (`22` when `fw_base < 1 GiB`, else `21`), `x2=x24` (`x19 + 0x180`, `192`-byte `dc civac`-cleaned struct), `x3=0`, `x4=0`.
     - Struct `x24` fields populated before SMC: **`[+0x38]=fw_base + fw_bin_size - 0x210`** (footer pointer), **`[+0x40]=0x210`** (`528` B), `[+0x48..+0x87]=x21` (`64` B computed digest from `0xC2001027`), `[+0x90..+0x99]="ABOX\0..."` (`10` B subsystem name from `sub[idx]`).
     - On `0xC200101D == 0` (`0x59ec..0x5a04`): copies `x21` (`64` B) into `x27` (`0xc002a3b0 + fw_id * 64`) and sets **`sub[idx].verified(+80) = 1`**. On error (`cbnz x0`), calls `0x59b4 -> 0x5324` (`exynos_s2mpu_restore_blacklist`, clearing blacklist + returning `0xe018`/`0x706`/`0x707` on internal failure or the EL3 return code).

2. **Offline inspection of `/lib/firmware/calliope*.bin` on `mb011` (read-only, no `insmod`, no SRAM writes):**
   - **Inventory (`root`-owned `0644`, outside git):**
     - `/lib/firmware/calliope_sram.bin`: `size=83968` (`0x14800`), `sha256=ae492b5d28f6790190d15a74824f61ec060adc23d14bce7ea4eec278e8131633`
     - `/lib/firmware/calliope_sram_2.bin`: `size=52616` (`0xcd88`), `sha256=5190a9e15eedb4f85ea1c715a59692f1d09fbd5bb61b8cd8cd01dce26eb846f9`
     - `/lib/firmware/calliope_dram.bin`: `size=443244` (`0x6c36c`), `sha256=0414417a1decb6305c4919cda8bdcc1ed5f86edca26bed846f594b1f764861fa`
     - `/lib/firmware/calliope_dram_2.bin`: `size=2523768` (`0x268278`), `sha256=8cf600aea7eaab88a07a79342db667dbd7ded74d6313675b3e0d5a75d81e77ea`
   - **`calliope_sram.bin` payload & `0x210` B trailer (`0x145f0..0x147ff`):**
     - Body (`0x00000..0x145ef`, `83,440` B): ARM32 Calliope Cortex-A32 / Keil RTX RTOS image (`0x00..0x1f`: `0xe59ff018` vectors; entropy `4.215` bits/B; strings `"Calliope suspend"`, `"osRtxError..."`).
     - Trailer header (`0x145f0..0x145ff`, `-0x210..-0x201`, `16` B): `<4I> = (0x13, 0x04, 0x01, 0x13bd3167)`.
     - Signature block (`0x14600..0x147ff`, `-0x200..-0x001`, `512` B = `0x200` B): fixed-width binary structure (zero DER/PKCS#1 markers: `30 82`, `30 81`, `30 44/45/46`, `00 01 ff ff` all `NONE`) comprising `0x14600..0x14613` (`20` B `0x00`), `0x14614..0x14643` (`48` B high-entropy field, `5.418` bits/B), `0x14644..0x14657` (`20` B `0x00`), and `0x14658..0x147ff` (`424` B high-entropy signature block, `6.187` bits/B).
     - Hash check: neither `sha256(body[:-0x210])` (`9e8f5e60edc910ba8b885d76bee521ed744bd852db90d2c824df4f737098fe9f`), `sha256(body[:-0x200])` (`b3565ab5a4f8f53e936ff9d213a10528a38bd8aa2bae0c96e8b417156e496a8f`), nor any `sha256(sram[:X])` (`X` in `0x14400..0x14800`), `sha384`, or `sha512` appears plaintext in the trailer (`NONE`); the digest is signed inside the `0x200`-byte signature block and checked by EL3 `0xC200101D`.
     - **Classification:** `calliope_sram.bin` IS a Samsung-signed ABOX SRAM payload (matching `samsung,fw-signed` and HARX's exact `0x210`-byte trailer layout at `fw_bin_size - 0x210`); `calliope_sram_2.bin`, `calliope_dram.bin`, and `calliope_dram_2.bin` lack this trailing `0x210` footer.

3. **HARX `0xC6000110` constraint matrix for `calliope_sram.bin` at `0x18e00000`:**

   | Constraint / check | Required by HARX / spike | `calliope_sram.bin` value | Verdict |
   |---|---|---|---|
   | `fw_id` in `[0, sub[4].fw_cnt)` | `fw_id < 12` (`sub[4]+32 == 12`, `0x572c`, else `0x808`) | `fw_id = 0` (`p3s_calliope_gate.h:27`, `abox_core.c:438`) | **YES** (`0 < 12`) |
   | ABOX granule (`< 1 GiB`) | `sub[4]+56 == 0` -> `4 KiB` (`x5 = 0xfff`, `0x5768..0x57bc`) | `fw_base = 0x18e00000` (`fw_base >> 30 == 0`) | **YES** (`4 KiB`) |
   | `fw_base` alignment (`0x802`) | `fw_base & 0xfff == 0` (`0x57d0`) | `0x18e00000 & 0xfff == 0` (`p3s_calliope_spike` enforces `SZ_64K`) | **YES** (`0`) |
   | `fw_mem_size` alignment (`0x803`) | `fw_mem_size & 0xfff == 0` (`0x57f8..0x5800`) | Spike passes `0x20000` (`131,072` B = `32 x 4 KiB`); raw `83968` (`0x14800`) has `+0x800` remainder | **YES** (`0x20000`; **`NO`** if unpadded `0x14800`) |
   | `fw_bin_size` alignment | HARX checks `x3 != 0` (`0x1fd4`) only; uses `0x14800` for `-0x200`/`-0x210` | `83968 = 0x14800` (`20.5 x 4 KiB`, `4 B`-aligned, not `4 KiB`-aligned) | **YES** (`0x14800 != 0`; `4 B`-aligned for `memcpy_toio`) |

4. **Which constraints STILL fail / block execution even with a signed `calliope_sram.bin`:**
   - **If raw `83,968` (`0x14800`) B were passed as `fw_mem_size` (`x4`):** fails immediately at `0x57fc` with **`0x803`** (`0x14800 & 0xfff == 0x800 != 0`); `p3s_calliope_spike` avoids this by passing `fw_mem_size = 0x20000`.
   - **ABOX clock/reset/MMU prerequisites missing on `v90` (`§32.3`):** `v90` only leaves `cmu_aud` `"cpu"` enabled; `PLL_AUD0`/`PLL_AUD1`, `"bus"`, `clk_audif`, `CCLK_ASB` (`0x203c`), `CCLK_CA32` (`0x2040`), `MEMPG_CON_ABOX_*` (`0x18c03004..0x3098`), `abox_silent_reset(false)`, `abox_gic_init_gic()`, and `sysmmu@18d50000` are uninitialized, and TF-A BL31 `0xC2001027`/`0xC200101D` handling of physical SRAM `0x18e00000` (`83,968` B write over the resident stub leaving `0x18e14800..0x18e20000` unzeroed) has not been verified offline.

5. **Resulting `RUN` / `DO-NOT-RUN` table (`p3s_calliope_spike` on `v90`):**

   | Spike step | Verdict | Reason & remaining prerequisites |
   |---|---|---|
   | `--do-verify` (`0xC6000110`) | **`DO-NOT-RUN`** | Even though `/lib/firmware/calliope_sram.bin` is a valid signed `83,968`-byte payload matching HARX's `0x210` footer and `0x20000` `fw_mem_size` passes `0x802`/`0x803`, `v90` lacks ABOX clocks (`bus`/`audif`/`CCLK_ASB`/`MEMPG_CON`), SRAM zeroing/staging lifecycle, and BL31 `0xC2001027`/`0xC200101D` verification. |
   | `--do-stage2` (`0xC6000102`) | **`DO-NOT-RUN`** | Standalone fails `0x804` (`verified == 0`); if run after `0xC6000110`, opens stage-2 S2MPU (`0x18d71000`) while Calliope CA32 reset, `abox-gic`, `sysmmu_aud`, and unverified DRAM blobs remain unconfigured. |

### 32.9 AUD clock/reset bring-up inventory on `v90`

1. **Phase A source & live-tree inventory (`drivers/clk/samsung/clk-exynos2100.c`, `include/dt-bindings/clock/samsung,exynos2100-cmu.h`, `drivers/pmdomain/samsung/exynos-pm-domains.c`, `/sys/kernel/debug/clk/clk_summary`):**
   - **`CMU_TOP` AUD feeds (`exynos2100.dtsi:1363-1372`, `cmu_aud` at `0x18c00000` size `0x8000`, attached to `pd_aud` `power-domain@15861880`):**
     - CPU feed: `CLK_MOUT_CMU_AUD_CPU` (`80`, `0x1008`) -> `CLK_GOUT_CMU_AUD_CPU` (`82`, `0x200c` bit `21`, `CLK_SET_RATE_PARENT | CLK_IGNORE_UNUSED`) -> `CLK_DOUT_CMU_AUD_CPU` (`84`, `0x1804`); active on `v90` at `800,000,000` Hz (`enable_cnt=1`, held by `devm_clk_get_enabled(dev, "cpu")` at `clk-exynos2100.c:2579`).
     - BUS feed: `CLK_MOUT_CMU_AUD_BUS` (`81`, `0x1070`) -> `CLK_GOUT_CMU_AUD_BUS` (`83`, `0x2044` bit `21`, `CLK_SET_RATE_PARENT | CLK_IGNORE_UNUSED`) -> `CLK_DOUT_CMU_AUD_BUS` (`85`, `0x1808`); also active on `v90` at `533,000,000` Hz (`enable_cnt=1`, held by `aud_cmu_info.clk_name = "bus"`).
   - **`PLL_AUD0` / `PLL_AUD1` (`pll_0822x`, min_ops read-only integer calculation):**
     - `PLL_AUD0` (`CLK_FOUT_AUD0_PLL=1`): `LOCKTIME=0x0000`, `CON0=0x0100` (`CLK_MOUT_AUD0_PLL=3`, mux bit `4`), `CON3=0x010c` (`ENABLE` bit `31`, `LOCK` bit `29`, `MDIV` `[25:16]`, `PDIV` `[13:8]`, `SDIV` `[2:0]`), plus `CON1..CON9` (`0x0104, 0x0108, 0x0110..0x0124`; `CON8=0x0120` fractional for `1179.648` MHz). Integer `min_ops` reports `1,183,000,000` Hz (`HW_ENABLED`, CCF `enable_cnt=0`).
     - `PLL_AUD1` (`CLK_FOUT_AUD1_PLL=2`): `LOCKTIME=0x0004`, `CON0=0x0140` (`CLK_MOUT_AUD1_PLL=4`, mux bit `4`), `CON3=0x014c`, plus `CON1..CON9` (`0x0144, 0x0148, 0x0150..0x0164`; `CON8=0x0160` fractional for `67.7376` MHz). Integer `min_ops` reports `67,437,500` Hz (`HW_ENABLED`, CCF `enable_cnt=0`).
   - **USER / internal muxes & dividers:** `CLK_MOUT_AUD_CPU_USER` (`5`, `0x0600`), `CLK_MOUT_AUD_BUS_USER` (`6`, `0x0610`), `CLK_MOUT_AUD_CP_PCMC_USER` (`7`, `0x0620`), `CLK_MOUT_AUD_CPU` (`9`, `0x1004`), `CLK_MOUT_AUD_BUS` (`18`, `0x102c`), `CLK_MOUT_AUD_UAIF2` (`13`, `0x1014`), `CLK_DOUT_AUD_AUDIF` (`20`, `0x1800`, `394.333` MHz), `CLK_DOUT_AUD_BUS` (`21`, `0x1804`, `147.875` MHz), `CLK_DOUT_AUD_BUSP` (`22`, `0x1808`, `49.292` MHz), `CLK_DOUT_AUD_CPU` (`29`, `0x1824`, `147.875` MHz), `CLK_DOUT_AUD_CPU_ACLK` (`24`, `0x1810`, `73.9375` MHz), `CLK_DOUT_AUD_CPU_PCLKDBG` (`25`, `0x1814`, `18.484` MHz), `CLK_DOUT_AUD_UAIF2` (`33`, `0x1834`, `49.292` MHz).
   - **Gates & Q-channel:** All `69` `aud_gate_clks[]` (bit `21`, `clk-exynos2100.c:2311-2511`) carry **`CLK_IGNORE_UNUSED`**, including `ABOX_ACLK` (`45`, `0x2010`), `ACLK_IRQ` (`46`, `0x2014`), `BCLK_UAIF0..6` (`49..55`, `0x2020..0x2038`), `ABOX_CCLK_ASB` (`56`, `0x203c`), `ABOX_CCLK_CA32` (`57`, `0x2040`), `ABOX_CCLK_DAP` (`58`, `0x2044`), `ABOX_SCLK` (`59`, `0x2048`), `LHM_AXI_P` (`63`, `0x2058`), `LHS_AXI_D` (`64`, `0x205c`), `RSTNSYNC_BUSP/BUSD/CPU0_SW_RESET/CPU1_SW_RESET/CPU_ACLK/CPU_CLKIN/CPU_PCLKDBG/UAIF2` (`69..76, 81`, `0x2070..0x208c, 0x20a0`), `SMMU_CLK_S1/S2` (`86/87`, `0x20b4/0x20b8`), and `AD_APB_SMMU_PCLKM` (`60`, `0x204c`). Probe (`exynos2100_enable_qch()`, `:2532-2551, 2614-2616`) sets `QCH_CLOCK_REQ` (`BIT(1)`) and clears `QCH_ENABLE` (`BIT(0)`) across all `39` `aud_qch_regs[]`, including `DMYQCH_CON_ABOX_QCH_CPU` (`0x3000`), `QCH_CON_ABOX_QCH_ACLK` (`0x301c`), and `QCH_CON_ABOX_QCH_CCLK_ASB` (`0x3040`).
   - **`MEMPG_CON_ABOX_*` candidate offsets (`UNVERIFIED` bit names):** `clk-exynos2100.c` has **zero** `MEMPG_*` macros. Set-differencing `exynos2100_aud_cmu_offs[]` (`exynos-pm-domains.c:96-103`, `52` offsets in `0x3000..0x30f8`) against the `39` `QCH_CON_*` registers in `aud_qch_regs[]` yields `13` non-QCH `0x30xx` candidate offsets: **`0x3004, 0x3008, 0x300c, 0x3010, 0x307c, 0x3080, 0x3084, 0x3088, 0x308c, 0x3090, 0x3094, 0x3098, 0x309c`** (`UNVERIFIED`).
   - **Consumer driver absence:** No ABOX driver (`abox.c`, `abox_core.c`, `abox.h`, `abox_gic.c`, `abox_rdma.c`) exists in mainline `sound/soc/samsung/`; `abox_uaif2` (`exynos2100.dtsi:1396`) and `sysmmu_aud` (`exynos2100.dtsi:1380`) remain `status = "disabled"`. Active clock/gate control beyond CCF/PD boot defaults must stay spike-only until an ABOX driver lands.

2. **Phase B strictly read-only probe measurement (`p3s_aud_clk_ro.ko`, `mb011`, `v90`):**
   - Built out-of-tree against `/proc/config.gz` (`vermagic=7.3.0-p3s-rescue SMP preempt mod_unload aarch64`, `SHA256=e4256f95ab0f822d0e1913fccf6ba0cbe0f3028e5cf8971a0b13ff5a5ff25ba7`) with **zero** `writel`/`iowrite`/`arm_smccc` paths, guarded identically to `p3s_abox_probe` (`15861880.power-domain` + `18c00000.clock-controller` `pm_runtime_active()`, `pd_aud` `cfg/sts BIT(0)==1`), single `ioremap(0x18c00000, 0x4000)` (`<= 0x8000`), returning `-ENODEV` (`insmod` rc=`1`, `lsmod=none`, log `/var/tmp/p3s/audio60-aud-clk-ro-20261211T002220Z.log`, mode `0600`), followed by a `> 80 s` soak (`pstore=0`, `boot_id=c3ac0d26-ac28-410d-9a86-3a0001496e5c`, `dmesg_faults=0`).
   - **Measured register values on running `v90`:**

     | Block / Register | Offset(s) | Measured Value | Decoded State (`v90`) |
     |---|---|---|---|
     | `pd_aud` PMU (`0x15861880`) | `+0x00 / +0x04` | `0x00000001 / 0x00000001` | **ON** (`pm_genpd`: active) |
     | `PLL_AUD0` (`LOCKTIME/CON0/CON3/CON8`) | `0x0000 / 0x0100 / 0x010c / 0x0120` | `0x000003e8 / 0x00000010 / 0xa05b0200 / 0xbe01540f` | **ON & LOCKED** (`ENABLE=1, LOCK=1, MUX=PLL, M=91 P=2 S=0`) |
     | `PLL_AUD1` (`LOCKTIME/CON0/CON3/CON8`) | `0x0004 / 0x0140 / 0x014c / 0x0160` | `0x000005dc / 0x00000010 / 0x80530204 / 0x5e8df941` | **ON, `LOCK=0`** (`ENABLE=1, BIT(29)=0, MUX=PLL, M=83 P=2 S=4`) |
     | `PLL_CON0_MUX_CPU_USER / BUS_USER / CP_PCMC_USER` | `0x0600 / 0x0610 / 0x0620` | `0x00000010 / 0x00000010 / 0x00000000` | `CMU_AUD_CPU` (`800` MHz) & `BUS` (`533` MHz) selected; `CP_PCMC` `oscclk` |
     | `CMU_CTRL_OPT` | `0x0800` | `0xf1000000` | `MEM_PWR_GATING` (`BIT(24)`) `= 1` |
     | `MUX_AUD_{CPU,UAIF2,BUS}` | `0x1004 / 0x1014 / 0x102c` | `0x00000000 / 0x00000000 / 0x00000000` | Rooted on `PLL_AUD0` dividers |
     | `DIV_AUD_{AUDIF,BUS,BUSP,ACLK,DBG,CPU,UAIF2}` | `0x1800..0x1834` | `0x2 / 0x7 / 0x2 / 0x1 / 0x7 / 0x7 / 0x7` | Matches live `clk_summary` ratios (`394.3 / 147.9 / 49.3 / 73.9 / 18.5 / 147.9 / 49.3` MHz) |
     | `CLK_CON_GAT_ABOX_CCLK_ASB` (`56`) | `0x203c` | `0x00300000` | **UNGATED / ON** (`BIT(21)=1, BIT(20)=1`; CCF `enable_cnt=0`) |
     | `CLK_CON_GAT_ABOX_CCLK_CA32` (`57`) | `0x2040` | `0x00300000` | **UNGATED / ON** (`BIT(21)=1, BIT(20)=1`; CCF `enable_cnt=0`) |
     | All other measured `CMU_AUD` gates (`19` regs) | `0x2010..0x20d4` | `0x00300000` (each) | **ALL UNGATED / ON** (`ACLK, IRQ, UAIF2, DAP, SCLK, AXI_P/D, RSTNSYNC_*, SMMU_S1/S2, XCLK`) |
     | `QCH_CON_ABOX_QCH_{ACLK,CCLK_ASB}` / `DMYQCH_CPU` | `0x301c / 0x3040 / 0x3000` | `0x003f0002 / 0x003f0002 / 0x00000002` | `QCH_ENABLE=0`, `QCH_CLOCK_REQ=1` (`exynos2100_enable_qch()`) |
     | Derived `MEMPG` / non-QCH subset (`13` regs, `UNVERIFIED`) | `0x3004..0x3010`, `0x307c..0x309c` | `0x00010000` (all `13`) | Identical boot default `0x00010000` (`BIT(16)=1`) |
     | `sysreg_aud` (`BUS_DRCG_EN / MEMCLK`) | `0x18c10104 / 0x18c10108` | `0x00000000 / 0x00000000` | DRCG off; `MEMCLK_EN=0` (SRAM clocks active) |

3. **Ordered minimal prerequisite list for `--do-verify` & active gate enablement:**
   1. **`pd_aud` + `CMU_TOP` `"cpu"`/`"bus"` (`CLK_DOUT_CMU_AUD_CPU=84`, `CLK_DOUT_CMU_AUD_BUS=85`):** **Measured ON** (`pm_runtime` active, `800`/`533` MHz, `enable_cnt=1`). No change needed.
   2. **`PLL_AUD0` (`0x0100/0x010c/0x0120`):** **Measured ON & LOCKED** (`0xa05b0200`). Consumer `set_rate` later requires PLL rate tables / DT/driver.
   3. **`PLL_AUD1` (`0x014c`):** **Measured `ENABLE=1, LOCK=0` (`0x80530204`).** Verify/re-lock before UAIF/44.1 kHz audio rates (DT/driver PLL table; risk: bad rate/clock glitch if mutated mid-transfer).
   4. **`SYSREG_AUD_MEMCLK` (`0x18c10108=0x0`):** **Measured ON/ungated.** Keep `0x0` (`1` gates SRAM -> bus hang/SError risk).
   5. **`CMU_AUD` ABOX/ASB/CA32/AXI/SMMU/RSTNSYNC gates (`45..87`, `0x2010..0x20d4`):** **Measured ON (`0x00300000`, `BIT(21)=1`)** via `sboot` + `CLK_IGNORE_UNUSED`, though deviceless in CCF (`enable_cnt=0`). Consumer tracking (`clk_prepare_enable`) requires an ABOX DT/driver or spike `of_clk_get`; risk: disabling/toggling gates with active bus/DSP causes AXI stall/SError.
   6. **`aud_qch_regs` (`0x3000..0x30f8`) & `MEMPG` subset (`0x3004..0x3010, 0x307c..0x309c`, `UNVERIFIED`):** `QCH` already `CLOCK_REQ=1`; `MEMPG` reads `0x00010000` (`UNVERIFIED` fields). Keep unmodified unless vendor ABOX PM/power-gating sequence is ported (premature SRAM power-gating risks data loss / bus hang).
   7. **BL31 / ABOX non-clock blockers (`first prerequisite`):** Even though `CCLK_ASB` (`0x203c`) & `CCLK_CA32` (`0x2040`) are already ON in hardware, **offline TF-A BL31 audit of `0xC2001027` / `0xC200101D` on physical SRAM `0x18e00000`** is the **first prerequisite that must land**, paired with full SRAM zeroing (`0x18e00000..+0x20000`), `ABOX_ARAM_CTRL` / PMU core reset (`0x36c0..0x3724`), `abox-gic`, and `sysmmu@18d50000`.

4. **Verdicts (`v90`):**
   - **Phase B probe (`p3s_aud_clk_ro.ko`):** **RAN & PASSED** (read-only, `-ENODEV`, `> 80 s` soak, `pstore=0`, `boot_id` unchanged, `0` faults).
   - **Actively enabling `CCLK_ASB` (`0x203c`) / `CCLK_CA32` (`0x2040`) gates now:** **`DO-NOT-RUN`** — both hardware gates already read `0x00300000` (`ON`) with `CLK_IGNORE_UNUSED`; writing/toggling them without an ABOX consumer driver, `PLL_AUD1` lock (`BIT(29)=0`), and offline BL31 `0xC2001027`/`0xC200101D` verification adds risk without unblocking `--do-verify`.

### 32.10 Offline BL31 audit of `0xC2001027`/`0xC200101D` and SRAM staging lifecycle

1. **Partition scan & location of TF-A `BL31` (`read-only`, no `insmod`, no flash/reboot):**
   - **Scanned `/dev/disk/by-partlabel/` images in private non-git `/var/tmp/harx-priv/` (`dir 0700`, `file 0600`):**
     - `harx` (`/dev/sda8`, `3,145,728` B, `sha256=5564dcb1f59c4a66a4c69f7042fb30ee14c97a31ba5a77427c4a08612e1dc21e`, `53,302` non-zero B, `last_nz=0x2fffe4`): `"Exynos_H-Arx"` at `0x10`, EL2 hypervisor (`sctlr_el2`, `hcr_el2`, `vtcr_el2`, `esr_el2`). Its `"bl31_platform_setup"` (`0xc000`, xref `0x4a8..0x4b0`) and `" 0x%lx at EL3!"` (`0xebcf`, xref `0x7d04`) strings belong to EL2 init/panic diagnostics, **not** an EL3 monitor.
     - `uh` (`/dev/sda9`, `2,097,152` B, `sha256=267985b8a6ae40eca690ed55aaf064d87a9fdadbd43723836ac5e054c88cf352`, `72,132` non-zero B, `last_nz=0x16e88`): `"GREENTEA"` header (`0x00`), `"harx_rlp"` (`0x1044`), and `RKP_*` strings (`0x1300e+`) — EL2 RKP runtime plug-in, **not** BL31.
     - `blcmd` (`/dev/sda12`, `65,536` B, `sha256=de2f2560...`), `uhcfg` (`/dev/sda10`, `4,194,304` B, `sha256=bb9f8df6...`), `bota` (`/dev/sda7`, `41,943,040` B, `sha256=80a37211...`): **all `0` non-zero bytes** (`100%` zero-filled; temporary copies removed).
   - **Result — `BL31` EL3 monitor is NOT in `/dev/sda` `harx`/`uh`/`blcmd`/`uhcfg`/`bota` partitions:** TF-A `BL31` resides inside Samsung `sboot.bin` (`BL_G998BXXSJHZC2_*.tar.md5`, corresponding to the `4 MiB` UFS boot LUNs `sdb`/`sdc` shown by `lsblk`, not present under `/dev/disk/by-partlabel/*` or `/home/user`).

2. **All `0xC2001027` / `0xC200101D` & `SMC` references found in `harx.bin` and `uh.bin` (disassembly `MOVZ`+`MOVK` and `le32` scan):**
   - Zero `le32` literals of `0xC2001027` or `0xC200101D` exist in `harx.bin` or `uh.bin`. Both binaries contain **callers (`smc #0`) into EL3 BL31 only**, never the EL3 SMC dispatch handlers:
     - **`harx.bin` (`2` total `smc #0` instructions at `0x9aa8` [via `0x9aa4: dsb sy; smc #0; ret`] and `0xa0e8`):**
       - **`0xC2001027` caller at `0x58a0..0x58b8` (inside `0xC6000110` `0x565c..0x5a94`):** `x0=0xc2001027`, `x1=x19` (`384`-byte `dc civac`-cleaned struct: `[+0x00]=3, [+0x04]=2, [+0x08]=fw_base, [+0x10]=fw_bin_size-0x200, [+0x18]=x21 (64 B, dc ivac), [+0x20]=0x40`), `x2=w24` (`3` if `fw_base < 1 GiB` e.g. `0x18e00000`, else `2`), `x3=0`, `x4=0`.
       - **`0xC200101D` caller #1 at `0x1998..0x19b0` (EL2 plug-in secure-boot verify after `SMC 0x820003fe` at `0x1960..0x1978`):** `x0=0xc200101d`, `x1=0x7`, `x2=x22` (`192`-byte `dc civac`-cleaned struct), `x3=0`, `x4=0`.
       - **`0xC200101D` caller #2 at `0x5970..0x5988` (inside `0xC6000110` `0x565c..0x5a94`):** `x0=0xc200101d`, `x1=[x29,#108]` (`22` if `fw_base < 1 GiB`, else `21`), `x2=x24=x19+0x180` (`192`-byte `dc civac`-cleaned struct: `[+0x38]=fw_base+fw_bin_size-0x210, [+0x40]=0x210, [+0x48..+0x87]=x21 (64 B), [+0x90..+0x99]="ABOX"`), `x3=0`, `x4=0`.
     - **`uh.bin` (`1` total `smc #0` instruction at `0xd1d0`):**
       - **`0xC200101D` caller at `0xd1b4..0xd1d0`:** `w0=0xc200101d`, `w1=0xc`, `x2=sp+0x40` (`0xc0` B `dc civac`-cleaned struct), `x3=0`.

3. **Hardware touch evidence (`PROVEN` in EL2 vs. `UNKNOWN` in missing BL31):**

   | Target / behavior | EL2 status (`harx.bin` / `uh.bin`) | EL3 status (`BL31`, `sboot.bin` absent) |
   |---|---|---|
   | Direct read/write of `0x18e00000..+0x20000` | **`PROVEN NO`:** EL2 never reads/writes `0x18e00000`; `0x18e00000` is passed dynamically as `fw_base` inside descriptors `x19`/`x24` | **`UNKNOWN`:** `0xC2001027` (`w2=3`) needs SRAM access to hash `[0x18e00000..+0x14600)`; EL3 MMU map & `w2=3`/`w1=22` semantics unverified |
   | Pre-zeroing `0x18e00000..+0x20000` | **`PROVEN NO`:** HARX does not zero SRAM (`0x565c..0x5a94`, `0x5460..0x55ac`) | **`UNKNOWN`:** must be done by NS-EL1 (`abox_core` `memset_io(0)`) unless BL31 clears tail `[0x14800..0x20000)` |
   | `ABOX_ARAM_CTRL` (`0x18c5xxxx`), PMU reset `0x36c0..0x3724`, `abox-gic@18cf0000`, `sysmmu@18d50000`/`0x18d60000` | **`PROVEN NO` in ABOX HVCs:** zero `0x18c5`/`0x18cf`/`0x18d5`/`0x18d6`/`0x158636c0` constants in `harx.bin`/`uh.bin` (only `0x15860990` at `0x9bb8` and boot sysmmu init at `0x618`) | **`UNKNOWN`:** whether `0xC2001027`/`0xC200101D` touch only crypto/SRAM vs any ABOX/SYSMMU secure register is unverified without BL31 |

4. **Ordered minimal staging lifecycle & risk table for `83,968`-byte signed `calliope_sram.bin`:**
   1. **Power & clocks (`v90` `§32.9`):** `pd_aud` ON (`0x1`), `CMU_TOP` `cpu`/`bus` ON (`800`/`533` MHz), `SYSREG_AUD_MEMCLK=0x0`, `CMU_AUD` gates (`0x2010..0x20d4`) = `0x00300000`; resolve `PLL_AUD1` lock (`BIT(29)` of `0x18c0014c = 0` on `v90`) before UAIF audio.
   2. **Quiesce & full SRAM pre-zero (`[0x18e00000..0x18e20000)`):** Ensure Calliope CA32 cores remain in reset (`PMU 0x36c0..0x3724`), then zero the entire `0x20000`-byte (`128 KiB`) window to clear the boot-resident AArch64 stub (`§12`) across the whole tail `[0x18e14800..0x18e20000)`. *Risk if omitted:* leftover stub code stays inside the stage-2 unlocked ABOX SRAM window.
   3. **Stage signed payload + ordering barrier:** `memcpy_toio(ioremap(0x18e00000, 0x20000), calliope_sram.bin, 83968)` followed by `wmb()` / `dsb sy`. *Risk if Device writes aren't drained:* BL31 reads stale SRAM contents (`digest`/`sig` mismatch).
   4. **Authenticate (`HVC 0xC6000110(4, 0x18e00000, 0x14800, 0x20000)`):** HARX blacklists `[0x18e00000..0x18e20000)` in other subsystems' S2MPU PTs (`0x520c`), invokes EL3 `0xC2001027` (`len=0x14600`) and `0xC200101D` (`footer=0x18e145f0`, `len=0x210`), and on `0` caches `64` B at `0xc002a3b0` + sets `sub[4].verified=1`. *Risk before BL31 audit:* EL3 External Abort / SError / bus hang if BL31 lacks `0x18e00000` EL3 mapping or expects unverified clock/cache state; blacklist lock (`0x809`/`0x706`/`0x707`) if `0x5324` rollback fails.
   5. **Unlock Stage-2 (`HVC 0xC6000102(4, 0, 0, 0)`):** Programs `s2[26]` stage-2 PT and writes `0x18d71000 = 3`.
   6. **Post-stage2 ABOX bringup (driver scope):** Configure `ABOX_ARAM_CTRL`, `sysmmu@18d50000`, `abox-gic@18cf0000`, stage DRAM payloads, and deassert Calliope CA32 resets via PMU `0x36c0..0x3724`.

5. **Exact missing artifact & acquisition path (`do-verify` remains `DO-NOT-RUN`):**
   - **Missing artifact:** TF-A **`BL31`** image inside **`sboot.bin`** (`BOOTLOADER` in `BL_G998BXXSJHZC2_*.tar.md5`, `10,936,433` B, stored on `mb005:/home/user/mb011-stock/SM-G998B_5_20260310114221_btvwlikit9_fac.zip` per `§32.6`; also flashed on the device's `4 MiB` UFS boot LUNs `sdb`/`sdc`).
   - **Offline acquisition & inspection path (run on host with `BL` tar, no SSH from `mb011`):**
     ```bash
     ssh mb005 'unzip -p /home/user/mb011-stock/SM-G998B_5_20260310114221_btvwlikit9_fac.zip "BL_G998BXXSJHZC2_*.tar.md5"' \
       | tar -xOf - sboot.bin.lz4 | lz4 -d > sboot.bin && chmod 0600 sboot.bin
     # Scan sboot.bin for BL31 SMC dispatch (0xC2001027 / 0xC200101D via MOVZ+MOVK or le32) and disassemble with aarch64-linux-gnu-objdump
     ```

### 32.11 Local boot-LUN S-Boot / BL31 audit of 0xC2001027 / 0xC200101D

Offline audit of the device's read-only UFS Boot LUN snapshots stored under `/var/tmp/p3s/` (`mode 0600`, `root:root`; no register writes, no `insmod`, no flash, no reboot).

1. **Snapshot triage (`/var/tmp/p3s/boot_lun_sdc.img` vs `/var/tmp/p3s/boot_lun_sdb.img`):**
   - `/var/tmp/p3s/boot_lun_sdc.img` (`4,194,304` B, `nz=946,678`, `sha256=51ea6a97892c47011e3dbdf0c4a08c916b5b1ab8a23dd418d902c013021e0833`, no GPT): starts with ASCII `"VDDCALFW=REV0004"` (`0x000000..`) and contains zero `BL31` / `EL3` / `ABOX` strings — **DISCARDED** as a `BL31` source.
   - `/var/tmp/p3s/boot_lun_sdb.img` (`4,194,304` B, `nz=2,381,083`, `sha256=2527eff3c3a2fce4407eb3f85adeedd23494691aea47038e6471829f5c7e6c92`, no GPT): Boot LUN 1 raw `S-Boot` / `BL31` image matching `G998BXXSJHZC2`.
   - `SignerVer03` / `AVB0` trailer metadata (`0x3abfff..0x3ad3ff`):
     - `0x3abfff`: `"+SM-G998B"`, `0x3ac009`: `"EVT01"`, `0x3ac020`: `"SignerVer03"`, `0x3ac030`: `"107295426R"`, `0x3ac040`: `"G998BXXSJHZC2"`, `0x3ac060`: `"20260309200332"`, `0x3ac070`: `"SM-G998B_EUR_XX_EKEY0"`, `0x3ac090`/`0x3ac0a0`: `"SRPTH19D019"`, `0x3ac0b0..0x3ac0c5`: `"usr\0frp\0mrk\0sboot.bin"` (`"sboot.bin"` at `0x3ac0bc`), `0x3ad000`: `"AVB0"` (`avbtool 1.1.0`, `"bootloader"` at `0x3ad3c4`).

2. **`BL31` container location & encryption boundary (`0x36be14..0x386dff`):**
   - Header / signature prefix: `0x36be14..0x36bfff` (`492` B), followed by container header `<3I>` at `0x36c000` (`0x0001a000`, `0x00000310`, `0x06c00000`; load base `0xbff80000` via literal pool at `0x36c314`).
   - **Plaintext `BL31` early-entry stub (`0x36c020..0x36c4ff`, `1,248` B):** AArch64 reset vector at `0x36c020`, `sctlr_el3=0x30c50830`, `vbar_el3` target `0x385000` (offset in image), `scr_el3=0x238`, `mdcr_el3=0x18000`, version string `"v1.5(release):Athens-RP1A-1A19R1-1-gbfac7c7"` / `"Built : 16:37:57, Sep  3 2024"`, and early CPU/PMU (`0x15860804` / `0x15861000` at `0x36c4f0`, `0xbffff02c` at `0x36c4f8`) bootstrap `0x36c350..0x36c4eb`, branching to encrypted `bl 0x3813e4`.
   - **Encrypted `BL31` runtime body (`0x36c500..0x386abf`, `0x1a5c0` = `107,968` B):** uniform high-entropy ciphertext (`7.949..7.960` bits/byte across every `4 KiB` block), covering the entire EL3 runtime, exception vector table (`vbar_el3@0x385000`), and all `SMC` dispatchers/handlers (decrypted at boot by SoC hardware crypto before entering `BL31`). Followed by `91` plaintext `64`-bit `0xbff96fb8..0xbffabae8` pointers at `0x386ac8..0x386d98`.

3. **Full-image `SMC` & MMIO scan (`0xC2001027` / `0xC200101D` / ABOX bases):**
   - `le32 0xC2001027`, `le32 0xC200101D`, `le32 0x18C50000`, `le32 0x18CF0000`, `le32 0x18D50000`, `le32 0x158636C0`: **`0` hits** across all `4,194,304` B.
   - `le32 0x18E00000`: **`1` false-positive** unaligned slice at `0x2f8b06` (overlapping `64`-bit `S-Boot` VA `0xe81318e0` + trailing upper `0x0000` inside an `S-Boot` PMU table entry next to `0x16e00000` and `0x15860000`/`0x3104`).
   - `MOVZ+MOVK 0xC200xxxx`: **`52` hits**, **all** inside plaintext `S-Boot` (`0x0f6a2c..0x180cf0`), **`0` hits** `>= 0x1e0000`, and **`0` plaintext hits** for `0xC2001027` anywhere in the LUN. `S-Boot` (`0x214fa9` `"EL3 Monitor information:"`, `0x242f98` `"S-BOOT # "`, `0x224d48..0x224ec8` `DBG_NFO_MEMPG_CON_*` `TREX_AUD_22` / `ABOX_*` / `SMMU_AUD_13`) only issues **`0xC200101D`** CM/crypto requests via `smc #0` (`0x0f6088`) — e.g. `0x0f6a2c` (`x1=3` CM set key / `erase=5`) and `0x180cf0` (`x1=0x10`).
   - Because `S-Boot` is an `SMC` caller and `BL31` `0x36c500..0x386abf` is encrypted on disk, **only the `harx.bin` EL2 caller-side argument contract (`§32.10`) is statically known** for the ABOX pair:
     - `0xC2001027` (EL2 caller `0x58a0..0x58b8` via `0x59e8`/`smc #0`): `x0=0xC2001027`, `x1=pa(buf)`, `x2=size` (`w2=3` in caller — exact EL3 `x1..x4` semantics inside `BL31` remain `UNKNOWN`).
     - `0xC200101D` (EL2 caller `0x5970..0x5988`): `x0=0xC200101D`, `x1=arg1` (`w1=22` vs `S-Boot` `x1=3`/`0x10`), `x2=pa`, `x3=size` (`fw_bin_size-0x200` / footer `0x210` in HARX sub-check — EL3 internal behavior remains `UNKNOWN`).

4. **`PROVEN` vs `UNKNOWN` matrix (`boot_lun_sdb.img` + `§32.7..32.10` combined):**

   | Question | Status | Evidence (`boot_lun_sdb.img` / `§32.7..32.10`) |
   | --- | --- | --- |
   | Physical location & version of `BL31` | **`PROVEN YES`** | `0x36c000` (`0x1a000` hdr / `0xbff80000` base), `"v1.5(release):Athens-RP1A-1A19R1-1-gbfac7c7"`, `G998BXXSJHZC2` (`0x3ac040`) |
   | Why `0xC2001027`/`0xC200101D` handlers are absent in plaintext scans | **`PROVEN YES`** | `BL31` runtime body (`0x36c500..0x386abf`, `ent=7.949..7.960`, covering `vbar_el3@0x385000`) is encrypted on disk; `S-Boot` has only callers |
   | `BL31` `0xC2001027` / `0xC200101D` read/write of physical SRAM `0x18e00000` | **`UNKNOWN`** | Handler body encrypted in `0x36c500..0x386abf` (no direct MMIO proof in static image; caller only at `harx.bin` `0x58a0`/`0x5970`) |
   | `BL31` zeroing of `0x18e00000..+0x20000` | **`UNKNOWN`** | Handler body encrypted (not performed by `harx.bin` or `uh.bin` per `§32.10`) |
   | `BL31` writes to `ABOX_ARAM_CTRL` (`0x18c5xxxx`), PMU reset (`0x36c0..0x3724`), `abox-gic@18cf0000`, `sysmmu@18d50000` | **`UNKNOWN`** | Handler body encrypted (`0` `le32` hits in plaintext `S-Boot`/`BL31` stub; `0` hits in `harx.bin`/`uh.bin`) |
   | Offline `sboot.bin.lz4` from `mb005` tar resolves the `UNKNOWN`s? | **`PROVEN NO`** | Flashable `sboot.bin` stores the same encrypted `BL31` payload flashed into Boot LUN 1 (`boot_lun_sdb.img`) |

5. **Ordered minimal staging lifecycle & risk table (before `HVC 0xC6000110` / `0xC6000102` / `--do-verify`):**
   1. **`pd_aud` + `CMU_AUD` clocks (`0x18c00000`) & `PLL_AUD0`/`PLL_AUD1`:** `v90` `CMU_AUD` gates `0x203c`/`0x2040` already read `0x00300000` (`§32.9`), but `PLL_AUD1` `LOCK=0`; keep clocks/PLL validated before touching `0x18e00000`.
   2. **ABOX reset / GIC / `sysmmu@18d50000` / `ABOX_ARAM_CTRL` (`0x18c5xxxx`) prep (`UNKNOWN` if done by kernel vs `BL31`):** requires Exynos ABOX/IOMMU initialization state before execution; `BL31` assistance cannot be verified statically.
   3. **Pre-zeroing & DMA-coherent DRAM staging buffer (`83,968` B signed `calliope_sram.bin`):** `HVC 0xC6000110` hashes/verifies from DRAM (`fw_bin`, `fw_bin_size`, footer `0x210`) via EL3 (`0xC2001027` -> `0xC200101D`) before SRAM copy to `0x18e00000` (`§32.8`: current `/lib/firmware/calliope_sram.bin` has no valid `0x210` Samsung signature and is `20.5 x 4 KiB` unaligned, so `--do-verify` would fail `0x802`/`0x803`/`-EPERM`).
   4. **Post-verify `HVC 0xC6000102` S2MPU protection + CA32 core release:** **`--do-verify` and `--do-stage2` remain `DO-NOT-RUN`**.

   | Failure / Mis-ordered Step | Hardware Risk |
   | --- | --- |
   | Access `0x18e00000` / `0x18c5xxxx` / `0x18cf0000` with `pd_aud` or `CMU_AUD` gated | Fabric hang / async `SError` (Data Abort) |
   | Call `HVC 0xC6000110` with unsigned/unaligned `83,968` B payload | `0x802`/`0x803` alignment fault or EL3 `0xC2001027`/`0xC200101D` rejection (or `EL3 abort` if unmapped PA/secure violation) |
   | Call `0xC2001027`/`0xC200101D` outside HARX/EL2 expectation or before ABOX reset/GIC prep | Unaudited `BL31` fault / SoC watchdog reset (`EL3 abort`) |

6. **Exact remaining gap (`#60` audit verdict):**
   - Plaintext offline disassembly of `BL31` `0xC2001027` / `0xC200101D` is **blocked by on-flash encryption of `BL31` (`0x36c500..0x386abf`)** in `sboot.bin` / `boot_lun_sdb.img`. Resolving the `UNKNOWN`s requires either a decrypted EL3 RAM dump / vendor EL3 source, or hardware validation after an ABOX driver/staging path with valid signed firmware is prepared.

### 32.12 `PLL_AUD1` `LOCK=0` root cause and guarded-enable plan

Read-only source, firmware (`boot_lun_sdb.img`), and two-sample `v90` hardware audit for `PLL_AUD1` (`§32.11` staging step 1 prerequisite). No register writes, no flash, no reboot.

1. **`CMU_AUD` / `PLL_AUD1` source & DT inventory (`clk-exynos2100.c`, `clk-pll.c`, `exynos2100.dtsi`):**
   - **DT (`exynos2100.dtsi:142-147, 1363-1372`):** `cmu_aud: clock-controller@18c00000` (`reg = <0x18c00000 0x8000>`, `power-domains = <&pd_aud>`) receives `bus` (`CLK_DOUT_CMU_AUD_BUS=85`, `533` MHz), `cpu` (`CLK_DOUT_CMU_AUD_CPU=84`, `800` MHz), and `oscclk` (`26,000,000` Hz `fixed-clock`). `pd_aud` (`15861880`, `:1241-1250`) has `samsung,always-on;`.
   - **Register map (`clk-exynos2100.c:1862-1871`, `exynos-pm-domains.c:76`):**
     - `PLL_LOCKTIME_PLL_AUD1`: `0x0004` (`0x18c00004`).
     - `PLL_CON0_PLL_AUD1`: `0x0140` (`0x18c00140`; `CLK_MOUT_AUD1_PLL=4`, `MUX_SEL` bit `4`, `BUSY` bit `16`; `{"oscclk", "fout_aud1_pll"}`).
     - `PLL_CON1..CON9_PLL_AUD1`: `0x0144..0x0164` (`0x0148=CON2`, `0x0158=CON6`, `0x015c=CON7`, `0x0160=CON8`).
     - `PLL_CON3_PLL_AUD1`: `0x014c` (`0x18c0014c`; `CLK_FOUT_AUD1_PLL=2`, `pll_0822x`: `ENABLE` bit `31`, `LOCK` bit `29`, `MDIV` `[25:16]`, `PDIV` `[13:8]`, `SDIV` `[2:0]`).
   - **Driver lock path (`clk-exynos2100.c:2178-2183`, `clk-pll.c:73-120, 428-526, 1650-1663`):** Both `CLK_FOUT_AUD0_PLL` and `CLK_FOUT_AUD1_PLL` pass `rate_table = NULL`, so `samsung_clk_register_pll()` binds **`samsung_pll0822x_clk_min_ops`** (`.recalc_rate` ONLY). Mainline Linux never executes `.enable`, `.set_rate`, or `samsung_pll_lock_wait()` (`PLL_TIMEOUT_LOOPS=20000`, `PLL0822X_LOCK_FACTOR=150 * PDIV`).
   - **Consumers of `PLL_AUD1` (`clk-exynos2100.c:2198-2446`):**
     - USER muxes (`0x0600, 0x0610, 0x0620`): `CPU_USER=0x10` (`800` MHz), `BUS_USER=0x10` (`533` MHz), `CP_PCMC_USER=0x0` (`oscclk`).
     - Fixed downstream of `CLK_MOUT_AUD1_PLL` (`0x0140`): `CLK_DOUT_AUD_DMIC1` (`0x181c`) -> `CLK_GOUT_AUD_VTS_DMIC1` (`0x2004`); `CLK_DOUT_AUD_DSIF` (`0x1820`) -> `CLK_MOUT_AUD_DSIF` (`0x1008`) -> `RSTNSYNC_DSIF`/`BCLK_DSIF`.
     - Optional mux parent (idx `1`): `CLK_MOUT_AUD_CNT` (`0x1000`) and `CLK_MOUT_AUD_UAIF0..6` (`0x100c..0x1024`) -> `ABOX_BCLK_*` / `RSTNSYNC_UAIF*` (all currently `0x0`, selecting `PLL_AUD0`-derived `dout_aud_audif`). `ABOX_CCLK_ASB` (`0x203c`) & `ABOX_CCLK_CA32` (`0x2040`) take `PLL_AUD0` (`dout_aud_cpu_aclk` / `dout_aud_cpu`), NOT `PLL_AUD1`.

2. **Two-sample strictly read-only probe (`p3s_pll_aud1_ro.ko`, `t0` & `t0+31s` + `80s` soak):**
   - Built out-of-tree against `/proc/config.gz` (`vermagic=7.3.0-p3s-rescue SMP preempt mod_unload aarch64`, `KO_SHA256=5bdc3203d57560ecca004de36958eebf1c8af3c49ee2267c626f2dca60516b21`, `objdump` verified `0` MMIO stores / `0` `smc` / `0` `hvc`), single `ioremap(0x18c00000, 0x8000)`, returning `-ENODEV` at `t0=2026-12-11T01:18:46Z` and `t1=2026-12-11T01:19:17Z`, followed by an `80 s` soak ending `t2=2026-12-11T01:20:37Z` (`log=/var/tmp/p3s/audio60-pll-aud1-ro-20261211T011846Z.log`, `mode 0600`).
   - **CCF & Guard state (both `t0` and `t1`):** `oscclk=26,000,000 Hz (en=1)`, `cpu=800,000,000 Hz (en=1)`, `bus=533,000,000 Hz (en=1)`, `pd_aud(cfg=0x1 sts=0x1)`, `aclk=0x00300000`, `lhm=0x00300000`.
   - **Bit-identical `t0` vs `t1` register dump (proving `LOCK=0` is static, not a boot-time race):**
     - `PLL_AUD0` (`LOCK=1` control): `0x0000=0x000003e8`, `0x0100=0x00000010`, `0x0104=0x10000001`, `0x0108=0x8000000f`, `0x010c=0xa05b0200`, `0x0118=0xa0800000`, `0x011c=0x00008000`, `0x0120=0xbe01540f`.
     - `PLL_AUD1` (`LOCK=0`): `0x0004=0x000005dc`, `0x0140=0x00000010`, `0x0144=0x10000001`, **`0x0148=0x000000ff`**, **`0x014c=0x80530204` (`EN=1, LOCK=0, M=83, P=2, S=4`)**, `0x0150=0x0000f300`, `0x0154=0x00000000`, `0x0158=0xa0800000`, `0x015c=0x00008000`, `0x0160=0x5e8df941` (`+0x5e8df941/2^32 = +0.369353764` -> `67,737,599.93` Hz fractional), `0x0164=0x01836e21`.
     - `CMU_AUD` muxes/dividers/gates/QCH: `0x0600=0x10`, `0x0610=0x10`, `0x0620=0x0`, `0x0800=0xf1000000`, `0x0850=0x1`, `0x1000..0x102c=0x0`, `0x181c=0x0`, `0x1820=0x2`, `0x1834=0x7`, `0x2004/200c/2018/201c/2028/203c/2040=0x00300000`, `0x3040=0x003f0002`.

3. **Root-cause synthesis (`S-Boot 0x16acc` + `APM 0x58d78` + `v90` measurements):**
   - `S-Boot BL2` (`boot_lun_sdb.img:0x16acc..0x16bd8`, called from `0x1786c` <- `0x18020`) programs `PLL_AUD1` with the **exact** measured `LOCKTIME=0x5dc`, `CON6=0xa0800000`, `CON8=0x5e8df941`, `CON3=0x80530204`, `CON7|=0x8000`, polls `CON3[29] (LOCK)` until `1` (`0x16b84`), then writes `CON1=0x10000001` and `CON0|=0x10` (`MUX_SEL=PLL`), leaving `CON2` (`0x18c00148`) untouched (`0x000000ff`).
   - Meanwhile, `APM` (`boot_lun_sdb.img:0x58d78..0x58e52`) re-initializes **`PLL_AUD0` ONLY** (`0xa8c00100..0xa8c00120`, toggling `CON3[31] 1->0->1`, locking, and explicitly writing **`CON2 = 0x8000000f`** at `0x58e3a`), and has **zero** references to `PLL_AUD1`.
   - **Why `PLL_AUD1` sits `EN=1, LOCK=0` on `v90`:**
     - *(Supported)* Any subsequent power/sleep/clock-glitch event after `S-Boot 0x16acc` caused `APM` to relock `PLL_AUD0` (and set `CON2=0x8000000f`), leaving `PLL_AUD1` untouched with `CON3[31]=1` latched (`ENABLE=1`), `CON2=0x000000ff`, `CON0[4]=1` (PLL path selected), and `LOCK=0`; mainline Linux `min_ops` never enables or relocks it, and `pd_aud` (`always-on`) never runs save/restore.
     - *(Ruled out)* `oscclk` absence (`26` MHz `en=1` feeds locked `PLL_AUD0`), wrong `M/P/S/CON8`/`LOCKTIME` (`0x5dc=1500` cycles, fractional `67.7376` MHz verified by `S-Boot 0x16b84`), or a boot-time lock race (`t0` == `t0+31s` == `§32.9` `56` min earlier).
     - *(Remaining `UNKNOWN`)* Whether `PLL_AUD1` lost lock due to an unlogged APM/PMU/BL31 idle/clock-freeze event on `CMU_AUD` or requires `CON2` `BIT(31)` (`0x8000000f` vs `0x000000ff`) to relock cleanly after loss of lock.

4. **Derived minimal write & rollback sequence (for next-round guarded probe, NOT executed this round):**
   - **Pre-write guards:** `pd_aud cfg=1 sts=1`, `pm_runtime_active()` on `15861880.power-domain` & `18c00000.clock-controller`, `oscclk/cpu/bus` active, `0x2010/2058/200c BIT(21)==1`, `readl(0x18c0014c)` still has `BIT(29)==0`. Snapshot `orig_locktime=0x000005dc`, `orig_con0=0x00000010`, `orig_con2=0x000000ff`, `orig_con3=0x80530204`.
   - **Write sequence (keeping `CON3=0x80530204`, `LOCKTIME=0x5dc`, `CON8=0x5e8df941`):**
     1. Write `0x18c00140` (`CON0`) = `orig_con0 & ~BIT(4)` (`0x00000000`, switch `MOUT_AUD1_PLL` to `oscclk`); poll `CON0[16]` (`BUSY==0`, timeout `100` us).
     2. Write `0x18c0014c` (`CON3`) = `orig_con3 & ~BIT(31)` (`0x00530204`, `ENABLE=0` edge per `APM 0x58d84`); `readl` barrier + `udelay(10)`.
     3. Verify `0x18c00004 == 0x5dc`, `0x18c00158 == 0xa0800000`, `0x18c0015c == 0x8000`, `0x18c00160 == 0x5e8df941`.
     4. Write `0x18c0014c` (`CON3`) = `0x80530204` (`ENABLE=1, M=83, P=2, S=4`).
     5. Poll `readl(0x18c0014c) & BIT(29)` (`LOCK==1`) with `udelay(1)` up to `2000` us (`LOCKTIME=1500 @ 26 MHz ~ 57.7 us`; expected readback **`0xa0530204`**).
     6. **If `LOCK==1`:** write `0x18c00140` (`CON0`) = `orig_con0 | BIT(4)` (`0x00000010`), poll `CON0[16]==0`, verify readback `CON3=0xa0530204`, `CON0=0x10`.
     7. **If `LOCK` poll times out (`BIT(29)==0` after `2000` us) — Abort & Rollback:** write `0x18c0014c` (`CON3`) = `orig_con3` (`0x80530204`), write `0x18c00140` (`CON0`) = `orig_con0` (`0x00000010`), poll `CON0[16]==0`, verify readback matches initial state (`CON2=0x000000ff` NOT touched in first attempt; evaluate `CON2=0x8000000f` only in a separate reviewed step if step 5 fails).

5. **`PROVEN` vs `UNKNOWN` table and next-round verdicts:**

   | Item | Status | Evidence / Basis |
   | --- | --- | --- |
   | `PLL_AUD1` reg offsets, `CON0..CON9` values, `LOCK=0` static (`t0` == `t0+31s` == `56`m) | **`PROVEN`** | `audio60-pll-aud1-ro-20261211T011846Z.log`, `audio60-aud-clk-ro-20261211T002220Z.log` |
   | Mainline Linux uses `min_ops` (read-only) for `PLL_AUD1` | **`PROVEN`** | `clk-exynos2100.c:2178-2183`, `clk-pll.c:524-526, 1659-1660` (`rate_table=NULL`) |
   | `S-Boot 0x16acc` programmed `PLL_AUD1` & locked (`BIT(29)=1`); `APM 0x58d78` manages `PLL_AUD0` only + `CON2=0x8000000f` | **`PROVEN`** | `boot_lun_sdb.img` disasm (`0x16acc..0x16bd8`, `0x58d78..0x58e52`) |
   | Exact event between `S-Boot` and Linux clearing `PLL_AUD1[29]` (`APM`/`PMU 0x36c0..0x3724`/`BL31`) | **`UNKNOWN`** | `BL31` (`0x36c500..0x386abf`) encrypted (`§32.11`); no vendor EL3/APM source |
   | Hardware effect of `PLL_AUD1 CON2` `0x000000ff` vs `0x8000000f` on relock | **`UNKNOWN`** | Untested on hardware (`APM` writes `0x8000000f` on `PLL_AUD0`, `S-Boot` omits `CON2` on `PLL_AUD1`) |

   - **Next-round verdicts:**
     - **Guarded single-shot `PLL_AUD1` relock probe (`CON0` -> `0x0`, `CON3` -> `0x00530204` -> `0x80530204` + lock poll + rollback on timeout):** **`RUN (GUARDED)`** — reversible, no gate/MEMPG/ABOX/CON2 writes, proves empirically whether `ENABLE` `0->1` locks `PLL_AUD1` to `0xa0530204`.
     - **Touching `PLL_AUD0`, `CMU_TOP`, `0x2010..0x20d4` gates, `0x3004..0x309c` `MEMPG`, `SYSREG_AUD_MEMCLK`, `pd_aud` power cycle (`0x15861880`), PMU `0x36c0..0x3724`, `0x18e00000`, `0x18c5xxxx`, `sysmmu@18d50000`, `--do-verify`, `--do-stage2`:** **`DO-NOT-RUN`**.

### 32.13 `PLL_AUD1` guarded relock (write round)

Single guarded write round executing the `§32.12` `CON0`/`CON3` sequence on running `v90` (`7.3.0-p3s-rescue`, no DT/driver change, no flash, no reboot; log `/var/tmp/p3s/audio60-pll-aud1-relock-20261211T013907Z.log`, `mode 0600`).

1. **Module & Pre-flight check (`p3s_pll_aud1_relock.ko`, `t0=2026-12-11T01:39:07Z`):**
   - `vermagic=7.3.0-p3s-rescue SMP preempt mod_unload aarch64`, `KO_SHA256=38c23c48540897f4a2dbd88fe75b2b3c750e6bcf197f2d512fb1f7cf5e7cde86`, `objdump` verified `str` targets limited exclusively to `CON0(0x140)` and `CON3(0x14c)`, single `ioremap(0x18c00000, 0x8000)`, returning `-ENODEV` (`lsmod=0`).
   - **Pre-flight delta vs `§32.9`/`§32.12`:** **`0` deltas** (`pd_aud cfg=0x1 sts=0x1`, `PLL_AUD1` `0x0004=0x5dc`, `0x0140=0x10`, `0x0144=0x10000001`, `0x0148=0x000000ff`, `0x014c=0x80530204` (`EN=1, LOCK=0`), `0x0158=0xa0800000`, `0x015c=0x8000`, `0x0160=0x5e8df941`, `0x0164=0x01836e21`; `PLL_AUD0` `0x0100=0x10`, `0x010c=0xa05b0200`, `0x0120=0xbe01540f`; `0x2010/203c/2040/2058=0x00300000`; `0x3040=0x003f0002`).

2. **Guarded Write Sequence & Per-Write Readbacks:**

   | Step | Register | Written Value | Readback (`readl`) | Outcome |
   | --- | --- | --- | --- | --- |
   | `2a` | `CON0` (`0x18c00140`) | `0x00000000` | `rb_imm=0x00010000` (`BUSY`), `rb_settled=0x00000000` | Mux switched `PLL->oscclk` cleanly |
   | `2b` | `CON3` (`0x18c0014c`) | `0x00530204` | `rb=0x00530204` (`EN=0`) | Clean disable edge (`+10 us` hold) |
   | `2c` | `CON3` (`0x18c0014c`) | `0x80530204` | `rb=0x80530204` (`EN=1, LOCK=0`) | Clean re-enable write |
   | `2d` | `CON3` (`0x18c0014c`) | Poll `5 us` x `400` (`max 2000 us`) | `locked=0`, `elapsed_us=2005`, `con3=0x80530204` | **`TIMEOUT`** (`BIT(29)` stayed `0`) |
   | `2f` | `CON3` -> `CON0` | `0x80530204`, `0x00000010` | `rb_con3=0x80530204`, `rb_con0=0x00000010` | **`ROLLBACK-APPLIED`** |

3. **Post-State RO Soak (`t0`, `t0+30s` @ `01:39:37Z`, `t0+80s` @ `01:40:28Z`, `do_relock=0`):**
   - **`[post_t0]`, `[ro_soak]` (`+30s`), and `[ro_soak]` (`+80s`) all read 100% identically to pre-flight** (`0` collateral deltas):
     - `PLL_AUD1`: `LOCK=0` (`CON3=0x80530204`), `CON0=0x00000010`, `CON2=0x000000ff`, `CON8=0x5e8df941`, `CON9=0x01836e21` (unchanged fractional parameters -> nominal `fout` formula unchanged at `67,737,599.93` Hz / CCF integer `67,437,500` Hz).
     - `PLL_AUD0`: `CON0=0x00000010`, `CON3=0xa05b0200` (`LOCK=1`, `1,183,000,000` Hz int), `CON8=0xbe01540f` (unchanged).
     - Gates/QCH/`pd_aud`: `0x2010/203c/2040/2058=0x00300000`, `0x3040=0x003f0002`, `pd_aud(cfg=0x1, sts=0x1)` (unchanged).
   - **Health:** `pstore=0`, `boot_id=c3ac0d26-ac28-410d-9a86-3a0001496e5c`, `dmesg_err=0` (`0` `SError`/`panic`/`lockup`), `lsmod=0`.

4. **Verdict & Next Hypotheses (`UNKNOWN` gap narrowed):**
   - **Round verdict:** **`TIMEOUT / ROLLBACK-APPLIED`** — hardware accepted both `CON0` mux-to-`oscclk` (`BUSY` cleared to `0x00000000`) and `CON3` `EN` `1->0->1` (`0x00530204` -> `0x80530204`), yet `PLL_AUD1` did **not** assert `LOCK` (`BIT(29)=1`) within `2005 us`, and full pre-state was restored with zero instability.
   - **What this rules out vs leaves `UNKNOWN`:**
     - *Ruled out:* stale `ENABLE=1` latch alone (toggling `0->1` on `CON3` with `CON0=oscclk` did not lock `PLL_AUD1`).
     - *Remaining `UNKNOWN`s:* (1) `PLL_AUD1 CON2` (`0x18c00148 = 0x000000ff` vs `APM 0x58e3a`'s `CON2 = 0x8000000f` written on `PLL_AUD0` and all `6` other APM PLLs); (2) lock ordering vs `CON1` (`0x18c00144 = 0x10000001`, which `S-Boot 0x16b88` wrote only *after* `LOCK=1`); or (3) an undocumented external analog/refclk/PMU enable needed for `PLL_AUD1` outside `CON0`/`CON3`.
   - **Blocking status:** `--do-verify`, `--do-stage2`, and active ABOX/DMIC1/DSIF use of `PLL_AUD1` remain **`DO-NOT-RUN`** (`PLL_AUD0` `800`/`533`/`1179.648` MHz remains healthy for non-`PLL_AUD1` `CMU_AUD` buses). Any further `PLL_AUD1` write experiment (`CON2=0x8000000f` or `CON1`/`CON7` ordering) requires a dedicated audit and owner go-ahead.

### 32.14 `PLL_AUD1` guarded relock round 2 (`CON2` mirror)

Second guarded write round on running `v90` (`7.3.0-p3s-rescue`, no DT/driver change, no flash, no reboot) testing the `CON2=0x8000000f` hypothesis (`APM 0x58e3a`) prior to `CON0`/`CON3` relock (`log=/var/tmp/p3s/audio60-pll-aud1-r2-20261211T015359Z.log`, `mode 0600`).

1. **Module & Pre-flight check (`p3s_pll_aud1_r2.ko`, `t0=2026-12-11T01:53:59Z`):**
   - `vermagic=7.3.0-p3s-rescue SMP preempt mod_unload aarch64`, `KO_SHA256=241ad4bbb811cbb7634c62342901c6bd2aef7d0a477c4c9ce7f971e9d25bf00c`, `objdump` verified `str` targets limited exclusively to `0x148`, `0x140`, `0x14c`, single `ioremap(0x18c00000, 0x8000)`, returning `-ENODEV` (`lsmod=0`).
   - **Pre-flight delta vs `§32.13` post-state:** **`0` deltas** (`pd_aud=0x1/0x1`, `PLL_AUD1`: `0x0004=0x5dc`, `0x0140=0x10`, `0x0144=0x10000001`, `0x0148=0x000000ff`, `0x014c=0x80530204`, `0x0160=0x5e8df941`, `0x0164=0x01836e21`; `PLL_AUD0`: `0x0100=0x10`, `0x0108=0x8000000f`, `0x010c=0xa05b0200`; `0x2010/203c/2040/2058=0x00300000`; `0x3040=0x003f0002`).

2. **Guarded Write Sequence & Per-Write Readbacks:**

   | Step | Register | Written Value | Readback (`readl`) | Outcome |
   | --- | --- | --- | --- | --- |
   | `2a` | `CON2` (`0x18c00148`) | `0x8000000f` | `rb=0x8000000f` | Accepted (`CON2` verified writable) |
   | `2b` | `CON0` (`0x18c00140`) | `0x00000000` | `rb_imm=0x00010000` (`BUSY`), `rb_settled=0x00000000` | Mux switched `PLL->oscclk` |
   | `2c` | `CON3` (`0x18c0014c`) | `0x00530204` | `rb=0x00530204` (`EN=0`, `+10 us`) | Clean disable edge |
   | `2d` | `CON3` (`0x18c0014c`) | `0x80530204` | `rb=0x80530204` (`EN=1, LOCK=0`) | Re-enabled at `29261.824500 s` |
   | `2e` | `CON3` (`0x18c0014c`) | Poll `5 us` x `400` (`max 2000 us`) | `locked=0`, `elapsed_us=2005`, `con3=0x80530204` (`+2817 us` wall) | **`TIMEOUT`** (`BIT(29)=0` at poll end) |
   | `2g` | `CON3 -> CON0 -> CON2` | `0x80530204`, `0x10`, `0x000000ff` | `rb_con3=0x80530204`, `rb_con0=0x00000010`, `rb_con2=0x000000ff` | **`ROLLBACK-APPLIED`** (`29261.827402 s`) |

3. **Transient `LOCK=1` at `[post_t0]` (`+3133 us`) & Post-State RO Soak (`t0+30s`, `t0+80s`):**
   - **Critical timing observation (`29261.827633 s`, `231 us` after `2g` rollback, `+3133 us` after `2d`):** `[post_t0]` read **`PLL_AUD1 CON3 = 0xa0530204` (`LOCK = 1`)** with `CON2=0x000000ff` (rollback having already written `CON2=0x000000ff`). By contrast, Round 1 (`§32.13`, `CON2` untouched) still read `0x80530204` (`LOCK=0`) at `+3228 us` (`28369.443245 s`).
   - **Soak dumps (`t1=01:54:30Z` `+30 s`, `t2=01:55:20Z` `+80 s`, `do_relock=0`):** With `CON2` rolled back to `0x000000ff`, `LOCK=1` did **not** persist: `CON3` returned to **`0x80530204` (`LOCK=0`)** at both `+30 s` and `+80 s`, matching pre-flight with `0` other deltas:
     - `PLL_AUD1`: `CON0=0x10`, `CON1=0x10000001`, `CON2=0x000000ff`, `CON3=0x80530204` (`fout` nominal formula unchanged: `67,437,500` Hz int / `67,737,599.93` Hz frac), `CON8=0x5e8df941`, `CON9=0x01836e21`.
     - `PLL_AUD0`: `CON0=0x10`, `CON2=0x8000000f`, `CON3=0xa05b0200` (`LOCK=1`, `1,183,000,000` Hz int), `CON8=0xbe01540f` (unchanged).
     - Gates/QCH/`pd_aud`: `0x2010/203c/2040/2058=0x00300000`, `0x3040=0x003f0002`, `pd_aud(cfg=0x1, sts=0x1)` (unchanged).
   - **Health:** `pstore=0`, `boot_id=c3ac0d26-ac28-410d-9a86-3a0001496e5c`, `dmesg_err=0`, `lsmod=0`.

4. **Verdict & Next Step:**
   - **Round 2 Verdict:** **`TIMEOUT-ROLLBACK-APPLIED`** — `CON2=0x8000000f` write + readback succeeded cleanly, `2e` timed out at `2005 us` (`~2.82 ms` wall), `2g` rolled `CON2` back to `0x000000ff`, `LOCK=1` (`0xa0530204`) briefly asserted `231 us` later (`+3.13 ms`), and unlocked (`0x80530204`) before `t0+30 s`.
   - **`PROVEN` vs `UNKNOWN`:**
     - *Proven:* `CON2 (0x18c00148)` is writable to `0x8000000f`; `PLL_AUD1` takes `> 2.82 ms` (`~3.1 ms` observed) to assert `LOCK=1` (`0xa0530204`) when re-enabled via `CON2=0x8000000f` + `CON0=0x0` + `CON3=0x00530204->0x80530204`.
     - *Remaining `UNKNOWN`s:* (1) exact lock settling time above `2005 us` (`<= 10 ms`?); (2) whether keeping `CON2=0x8000000f` keeps `PLL_AUD1 CON3=0xa0530204` (`LOCK=1`) stable across `+30 s`/`+80 s` instead of dropping back to `LOCK=0`.
   - **Recommended next round:** **`RUN (GUARDED)`** Round 3 identical to Round 2 (`CON2=0x8000000f` -> `CON0=0x0` -> `CON3=0x00530204->0x80530204`), expanding the `step2e` poll budget from `2000 us` to **`10000 us` (`10 ms`)** so `CON2=0x8000000f` is retained when `LOCK=1` asserts and soak persistence can be directly measured. `--do-verify` / `--do-stage2` remain **`DO-NOT-RUN`**.

### 32.15 `PLL_AUD1` guarded relock round 3 (`CON2` hold, `10 ms` poll)

Third guarded write round on running `v90` (`7.3.0-p3s-rescue`, no DT/driver change, no flash, no reboot) expanding the Round-2 lock poll window to `10000 us` while holding `CON2=0x8000000f` (`log=/var/tmp/p3s/audio60-pll-aud1-r3-20261211T020904Z.log`, `mode 0600`).

1. **Module & Pre-flight check (`p3s_pll_aud1_r3.ko`, `t0=2026-12-11T02:09:04Z`):**
   - `vermagic=7.3.0-p3s-rescue SMP preempt mod_unload aarch64`, `KO_SHA256=f26381c5686d57bcb9e3782532e8329bc1105b98cbebce4e7e8d5aa45d347189`, `objdump` verified `str` targets limited strictly to `0x148`/`0x140`/`0x14c`, single `ioremap(0x18c00000, 0x8000)`, returning `-ENODEV` (`lsmod=0`).
   - `boot_id == c3ac0d26-ac28-410d-9a86-3a0001496e5c`, **pre-flight delta vs `§32.14` post-state: `0`** (`pd_aud=0x1/0x1`, `PLL_AUD1` `0x0004=0x5dc`, `0x0140=0x10`, `0x0144=0x10000001`, `0x0148=0x000000ff`, `0x014c=0x80530204`, `0x0160=0x5e8df941`, `0x0164=0x01836e21`; `PLL_AUD0` `0x0100=0x10`, `0x0108=0x8000000f`, `0x010c=0xa05b0200`; `0x2010/203c/2040/2058=0x00300000`; `0x3040=0x003f0002`).

2. **Guarded Write Sequence, `10 ms` Poll & Post-Rollback Characterization:**

   | Step | Register | Action / Poll | Readback (`readl`) | Outcome |
   | --- | --- | --- | --- | --- |
   | `2a` | `CON2` (`0x18c00148`) | `-> 0x8000000f` | `rb=0x8000000f` | Accepted |
   | `2b` | `CON0` (`0x18c00140`) | `-> 0x00000000` | `rb_imm=0x00010000`, `rb_settled=0x00000000` | Mux switched to `oscclk` |
   | `2c` | `CON3` (`0x18c0014c`) | `-> 0x00530204` (`+10 us`) | `rb=0x00530204` | Clean `EN=0` edge |
   | `2d` | `CON3` (`0x18c0014c`) | `-> 0x80530204` | `rb=0x80530204` | `EN=1`, `LOCK=0` |
   | `2e` | `CON3` (`0x18c0014c`) | Poll `5 us` x `2000` (`max 10000 us`) | `locked=0`, `iter_us=10005`, `wall_us=14266`, `con3=0x80530204` | **`TIMEOUT`** (`BIT(29)=0` entire `14.27 ms`) |
   | `2g` | `CON3 -> CON0 -> CON2` | `0x80530204`, `0x10`, `0x000000ff` | `rb_con3=0x80530204`, `rb_con0=0x00000010`, `rb_con2=0x000000ff` | **`ROLLBACK-APPLIED`** |
   | `2g+` | `CON3` RO trace | `+3ms`, `+10ms`, `post_t0`, `+60s` (`02:10:05Z`) | `0x80530204`, `0x80530204`, `0x80530204`, `0x80530204` | Clean baseline, no transient |

3. **Soak / Post-Timeout Verification (`02:10:05Z`, `+60 s`, `mode=0`) & Health:**
   - All `24` dumped `CMU_AUD` / `PLL_AUD0` / `PLL_AUD1` / gate / `QCH` / `pd_aud` registers matched `§32.14` pre-flight (`0` deltas): `PLL_AUD1 CON3=0x80530204` (`LOCK=0`, `67,437,500` Hz int / `67,737,599.93` Hz nominal frac), `CON2=0x000000ff`, `CON8=0x5e8df941`, `CON9=0x01836e21`; `PLL_AUD0=0xa05b0200` (`LOCK=1`); `0x2010/203c/2040/2058=0x00300000`; `0x3040=0x003f0002`; `pd_aud=0x1/0x1`.
   - Health: `pstore=0`, `boot_id=c3ac0d26-ac28-410d-9a86-3a0001496e5c`, `dmesg_err=0`, `lsmod=0`.

4. **Verdict & Structural Conclusions (`TIMEOUT-ROLLBACK-APPLIED`):**
   - **Verdict:** **`TIMEOUT-ROLLBACK-APPLIED`**. Holding `CON2=0x8000000f` with `CON0=oscclk` and toggling `CON3` `0x00530204 -> 0x80530204` across `14,266 us` (`14.27 ms`, `~247x` `LOCKTIME=1500` cycles) did **not** lock `PLL_AUD1`, and Round 2's single transient `0xa0530204` post-`2g` did not reproduce during `14.27 ms` or at `+3ms` / `+10ms` / `+60s`.
   - **Hypotheses ruled out across Rounds 1-3:**
     1. `2000 us` vs `10000 us` (`14.27 ms` wall) poll budget shortage (`§32.15`).
     2. `CON2` `0x000000ff` vs `0x8000000f` alone (`§32.14`/`§32.15`).
     3. Stale `CON3[31]=1` enable latch (`§32.13`).
   - **Remaining `UNKNOWN`s for `PLL_AUD1` `LOCK=1`:**
     1. `CON1` (`0x18c00144 = 0x10000001`, written *post-lock* by `S-Boot 0x16b88`) or `CON7` (`0x15c` DSM bit `15`) ordering relative to `CON3` enable.
     2. Missing SoC PMU / analog `PLL_AUD1` bias/power control bit outside `CMU_AUD` (`0x1586xxxx` / encrypted `BL31`), or `PLL_AUD1` hardware/fractional block shutdown outside `pd_aud`.
   - **`--do-verify` / `--do-stage2` status:** remain **`DO-NOT-RUN`** (`PLL_AUD0` `800/533/1179.648` MHz unaffected; `PLL_AUD1` consumers `DMIC1`/`DSIF`/`UAIF*` unused).

### 32.16 `PLL_AUD1` `S-Boot` init-order audit (offline)

Strictly offline disassembly of `/var/tmp/p3s/boot_lun_sdb.img` (`S-Boot v1.5(release):Athens-RP1A-1A19R1-1-gbfac7c7`, `G998BXXSJHZC2`, `mode 0600`) cross-checked against the latest saved `v90` `CMU_AUD` read-only dump (`/var/tmp/p3s/audio60-pll-aud1-r3-20261211T020904Z.log`, `lsmod=0`, plus `/sys/kernel/debug/clk/clk_summary`). Zero probe modules built/loaded; zero phone writes.

1. **`S-Boot` caller chain & `PLL_AUD1` function (`0x16acc..0x16bd8`):**
   - Call chain in `BL2` (`boot_lun_sdb.img`): `0x17eb0` -> `bl 0x17974` (`"APM "` bring-up) -> `0x18020`: `bl 0x17864` -> `0x1786c`: `bl 0x16acc` (`PLL_AUD1` + `CMU_AUD` init; zero other callers).
   - **Exact program-order write sequence (`0x16acc..0x16bd8`):**

     | Order | Insn Addr | Register (`MMIO`) | Operation / Value | Phase vs `LOCK` Wait |
     | --- | --- | --- | --- | --- |
     | `1` | `0x16ad4..0x16ae0` | `CON0` (`0x18c00140`) | `val &= ~0x10` (`MUX_SEL = oscclk`) | Pre-lock |
     | `2` | `0x16ae4..0x16af4` | `CON6` (`0x18c00158`) | `val \|= 0x80000000` | Pre-lock |
     | `3` | `0x16af8..0x16b0c` | `CON6` (`0x18c00158`) | `if ([0x31a40]!=0) val &= ~0x00700000` (`0xff` -> taken -> `0xa0800000`) | Pre-lock |
     | `4` | `0x16b10..0x16b30` | `LOCKTIME` (`0x18c00004`) | `= 0x000005dc` (`1500` cycles) | Pre-lock |
     | `5` | `0x16b34..0x16b40` | `CON8` (`0x18c00160`) | `= 0x5e8df941` (`+0.369353764` frac -> `67.7376` MHz) | Pre-lock |
     | `6` | `0x16b48..0x16b54` | `CON3` (`0x18c0014c`) | `= 0x80530204` (`EN=1, M=83, P=2, S=4`) | Enable write |
     | `7` | `0x16b58..0x16b60` | `CON7` (`0x18c0015c`) | `val \|= 0x00008000` (after `CON3`, *before* `LOCK` wait) | Pre-lock (post-`CON3`) |
     | `8` | `0x16b64..0x16b6c` | `DIV` (`0x18c01800..1850`) | `bl 0x16a90` (`0x30528`, `16` non-`0xffff` entries: `0x1800=2`, `180c=3`, `1818=3`, `181c=0`, `1820=2`, `1828..1844=7`, `1848=4`, `184c=0x3a`, `1850=0x17`) | Pre-lock |
     | `9` | `0x16b70..0x16b7c` | `MUX` (`0x18c01000..1030`) | `bl 0x16a60` (`0x30558`, `11` non-`0xff` entries, all `0x00`) | Pre-lock |
     | `10` | `0x16b80..0x16b84` | `CON3` (`0x18c0014c`) | **Busy poll:** `ldr w0,[x8]; tbz w0,#29,0x16b80` (unbounded, no timeout) | **`LOCK` wait** |
     | `11` | `0x16b88..0x16bb4` | `CON1` (`0x18c00144`) | `(old & 0xcffffffc) \| 0x10000001` (`0x10000001`) | **Post-lock only** |
     | `12` | `0x16bb8..0x16bc0` | `CON0` (`0x18c00140`) | `val \|= 0x10` (`MUX_SEL = fout_aud1_pll`) | **Post-lock only** |
     | `13` | `0x16bc4..0x16bd0` | `CMU_CTRL_OPT` (`0x18c00800`) | `val \|= 0xf1000000` | **Post-lock only** |

   - **Never written by `0x16acc`:** `CON2` (`0x148`), `CON4` (`0x150`), `CON5` (`0x154`), `CON9` (`0x164`).
   - **`LOCK` wait bound & ordering:** `0x16b80..0x16b84` (`ldr w0, [x8]; tbz w0, #29, 0x16b80`) is an **unbounded infinite spin** (zero cycle cap, zero timeout). Crucially, `LOCK` wait runs **after** `CON7 |= 0x8000` (`0x16b60`, which itself executes after `CON3=0x80530204`) and strictly **before** `CON1 = 0x10000001` (`0x16b88`). (`APM 0x58d78` for `PLL_AUD0` follows the exact same `CON3 -> CON7|=0x8000 -> LOCK wait -> CON0|=0x10 -> CON1=0x10000001 -> CON2=0x8000000f` ordering, adding a leading `CON3 &= ~BIT(31)` at `0x58d84`.)

2. **Plaintext full-image PMU / analog bias / external write search (`boot_lun_sdb.img`):**
   - `A64 0x18c0..0x18cf`: only the `7` `MOVZ+MOVK` hits inside `0x16acc` (`0` hits in `SYSREG_AUD` `0x18c1xxxx`, `0` hits in `ABOX` `0x18c5xxxx`, `0` hits `>= 0x0e0000`).
   - `A64 0x11c0..0x11cf`: **`0` hits**.
   - `A64 0x1586xxxx` (`156` total hits across `0x000000..0x036000` and `0x0e0000..0x36c500`): **`0` hits** in `BLK_AUD` PMU (`0x15861880..18ff` or `0x158618xx`), **`0` hits** in `0x158636c0..0x3740` (`0` hits for `MOVZ 0x1586<<16` + `ADD #0x880/0x884/0x8a0`). Non-AUD PMU hits are `ALIVE`/`APM`/other blocks (`0x15860404`, `0x15860714..0a08`, `0x15861220..1244`, `0x15863620`, `0x15863760`, etc.).
   - `A64 0x1000..0x100f` (`65` hits): MCT (`0x10040100`/`0240`) and GPIO/ALIVE (`0x1000xxxx`/`0x1005xxxx`); no AUD/PLL hits.
   - `APM (0x036000..0x098000)`: `0xa8c00000..0850` (`0x58e58..0x58ea0`) manages **`PLL_AUD0` ONLY** + `CMU_AUD` dividers (`0x5cb60..0x5cb70`), `0` `PLL_AUD1` (`0xa8c00140..0164`) refs; `0xa58618xx` hits (`0x5a29c`: `0xa58618a0`; `0x81ef0..0x82324`: `0xa5861810/1820/1824`) do not touch `0xa5861880` (`pd_aud`).
   - **Finding:** **None found** — zero plaintext `PLL_AUD1`-specific PMU/analog writes exist outside `0x18c00000` (if any exist at runtime, they would reside inside encrypted `BL31` `0x36c500..0x386abf` or `ACP/hardware` POR state).

3. **Linux-vs-`S-Boot` `PLL_AUD1` register cross-check (`audio60-pll-aud1-r3-20261211T020904Z.log`, `ro_soak`):**

   | Offset (`0x18c0+`) | S-Boot Lock-Time (`0x16b80`) | S-Boot Post-Init (`0x16bd0`) | Live `v90` (`ro_soak`) | Delta vs Pre-Lock / Role |
   | --- | --- | --- | --- | --- |
   | `0x0004` (`LOCKTIME`) | `0x000005dc` | `0x000005dc` | `0x000005dc` | Match |
   | `0x0140` (`CON0`) | `0x00000000` (`oscclk`) | `0x00000010` (`PLL`) | `0x00000010` | Post-init match |
   | **`0x0144` (`CON1`)** | **POR / un-ORed (`& 0xcffffffc`)** | `0x10000001` | **`0x10000001`** | **ALREADY SET BEFORE LOCK IN ROUNDS 1-3** |
   | `0x0148` (`CON2`) | `0x000000ff` (untouched) | `0x000000ff` (untouched) | `0x000000ff` | Match (`APM` sets `0x8000000f` on `AUD0` post-lock) |
   | `0x014c` (`CON3`) | `0x80530204` -> `0xa0530204` | `0xa0530204` (`LOCK=1`) | `0x80530204` (`LOCK=0`) | **`BIT(29)=0` unlocked** |
   | `0x0158` (`CON6`) | `0xa0800000` | `0xa0800000` | `0xa0800000` | Match |
   | **`0x015c` (`CON7`)** | `0x00000000` at `CON3` -> `\|= 0x8000` | `0x00008000` | **`0x00008000`** | **ALREADY SET BEFORE `CON3` IN ROUNDS 1-3** |
   | `0x0160` (`CON8`) | `0x5e8df941` | `0x5e8df941` | `0x5e8df941` | Match |

4. **Derived Round-4 Candidate Order (`CON1`/`CON7` pre-lock reset + `S-Boot` sequence):**
   - **Snapshot for rollback:** `orig_con0=0x10`, `orig_con1=0x10000001`, `orig_con3=0x80530204`, `orig_con7=0x00008000` (`CON2=0x000000ff` kept; assert `LOCKTIME=0x5dc`, `CON6=0xa0800000`, `CON8=0x5e8df941`, `pd_aud=1/1`).
   - **Candidate sequence (bounded, reversible, NOT executed this round):**
     1. `CON0 (0x140) -> 0x00000000` (`oscclk`; poll `BUSY[16]==0`).
     2. `CON3 (0x14c) -> 0x00530204` (`EN=0` clean disable edge, `+10 us`).
     3. `CON1 (0x144) -> 0x00000000` (`orig_con1 & 0xcffffffc` -> restore pre-lock `CON1`).
     4. `CON7 (0x15c) -> 0x00000000` (`orig_con7 & ~0x8000` -> clear `BIT(15)` before `CON3` enable).
     5. `CON3 (0x14c) -> 0x80530204` (`EN=1`, `0x16b54`).
     6. `CON7 (0x15c) -> 0x00008000` (`|= 0x8000` post-enable / pre-poll per `0x16b5c`).
     7. Poll `CON3[29]` every `5 us` up to `20000 us` (`20 ms`).
     8. **On `LOCK=1` (`0xa0530204`):** `CON1 (0x144) -> 0x10000001` (`0x16bb4`), then `CON0 (0x140) -> 0x00000010` (`0x16bc0`, poll `BUSY==0`).
     9. **On timeout:** restore `CON7 -> 0x00008000`, `CON1 -> 0x10000001`, `CON3 -> 0x80530204`, `CON0 -> 0x00000010` (`+` verify readbacks).
   - **Explicit `UNKNOWN`s until a future Round-4 assignment authorizes hardware testing:**
     - Exact bit-level hardware semantics of `CON1=0x10000001`, `CON7=0x8000`, and `CON2=0x000000ff` vs `0x8000000f` (no TRM in tree).
     - Whether resetting `CON1`/`CON7` pre-enable achieves `LOCK=1` or whether an external encrypted-`BL31`/hardware analog state is responsible.
     - **`--do-verify` / `--do-stage2` remain `DO-NOT-RUN`.**

### 32.17 `PLL_AUD1` guarded relock round 4 (`S-Boot` order)

Fourth guarded write round on running `v90` (`7.3.0-p3s-rescue`, no DT/driver change, no flash, no reboot) executing the `§32.16` `S-Boot 0x16acc` sequence (`CON1`/`CON7` cleared pre-enable, `CON7=0x8000` post-`CON3`, `20 ms` lock poll; `log=/var/tmp/p3s/audio60-pll-aud1-r4-20261211T024048Z.log`, `mode 0600`).

1. **Module & Pre-flight check (`p3s_pll_aud1_r4.ko`, `t0=2026-12-11T02:40:49Z`):**
   - `vermagic=7.3.0-p3s-rescue SMP preempt mod_unload aarch64`, `KO_SHA256=8b66b1a24a84ec71383878f470bce5315a75bb7bb94fa5a27559f99f2a66cb80`, `objdump` verified `str` targets limited strictly to `0x140`/`0x144`/`0x14c`/`0x15c`, single `ioremap(0x18c00000, 0x8000)`, returning `-ENODEV` (`lsmod=0`).
   - `boot_id == c3ac0d26-ac28-410d-9a86-3a0001496e5c`, **pre-flight delta vs `§32.15` post-state: `0`** (`pd_aud=0x1/0x1`, `PLL_AUD1` `0x004=0x5dc`, `0x140=0x10`, `0x144=0x10000001`, `0x148=0x000000ff`, `0x14c=0x80530204`, `0x15c=0x00008000`, `0x160=0x5e8df941`, `0x164=0x01836e21`; `PLL_AUD0` `0x100=0x10`, `0x108=0x8000000f`, `0x10c=0xa05b0200`; `0x2010/203c/2040/2058=0x00300000`; `0x3040=0x003f0002`).

2. **Guarded `S-Boot` Order Write Sequence (`0x16acc`), Readbacks & Poll (`20 ms`):**

   | Step | `S-Boot` Ref | Register (`0x18c0+`) | Written Value | Readback (`readl`) | Outcome |
   | --- | --- | --- | --- | --- | --- |
   | `2a` | `0x16ad4..0x16ae0` | `CON0` (`0x140`) | `0x00000000` | `rb_imm=0x00010000`, `rb_settled=0x00000000` | Mux -> `oscclk` |
   | `2b` | `APM 0x58d84` | `CON3` (`0x14c`) | `0x00530204` (`+10 us`) | `rb=0x00530204` | Clean `EN=0` edge |
   | `2c` | Pre-`0x16b88` state | `CON1` (`0x144`) | `0x00000000` | `rb=0x00000000` | Cleared post-lock bits |
   | `2d` | Pre-`0x16b58` state | `CON7` (`0x15c`) | `0x00000000` | `rb=0x00000000` | Cleared `BIT(15)` pre-`CON3` |
   | `2e` | `0x16b48..0x16b54` | `CON3` (`0x14c`) | `0x80530204` | `rb=0x80530204` | `EN=1, LOCK=0` |
   | `2f` | `0x16b58..0x16b60` | `CON7` (`0x15c`) | `0x00008000` | `rb=0x00008000` | Post-`CON3` `BIT(15)=1` |
   | `2g` | `0x16b80..0x16b84` | `CON3` (`0x14c`) | Poll `5 us` x `4000` (`max 20000 us`) | `locked=0`, `iter_us=20005`, `wall_us=28249`, `con3=0x80530204` | **`TIMEOUT`** (`28.25 ms` wall) |
   | `2h` | Rollback | `CON7/1/3/0` | `0x8000`, `0x10000001`, `0x80530204`, `0x10` | `rb_con7=0x00008000`, `rb_con1=0x10000001`, `rb_con3=0x80530204`, `rb_con0=0x00000010` (`imm=0x00010010`) | **`ROLLBACK-APPLIED`** |
   | `2h+` | RO trace | `CON3` (`0x14c`) | `+3ms`, `+10ms`, `post_t0`, `+60s` (`02:41:49Z`) | `0x80530204`, `0x80530204`, `0x80530204`, `0x80530204` | Clean baseline, `0` transients |

3. **Soak / Post-Timeout Verification (`02:41:49Z`, `+60 s`, `mode=0`) & Health:**
   - All `24` dumped registers match `§32.15` pre-flight (`0` collateral deltas): `PLL_AUD1 CON3=0x80530204` (`LOCK=0`, `67,437,500` Hz int / `67,737,599.93` Hz nominal frac), `CON0=0x10`, `CON1=0x10000001`, `CON2=0x000000ff`, `CON7=0x00008000`, `CON8=0x5e8df941`, `CON9=0x01836e21`; `PLL_AUD0=0xa05b0200` (`LOCK=1`); `0x2010/203c/2040/2058=0x00300000`; `0x3040=0x003f0002`; `pd_aud=0x1/0x1`.
   - Health: `pstore=0`, `boot_id=c3ac0d26-ac28-410d-9a86-3a0001496e5c`, `dmesg_err=0`, `lsmod=0`.

4. **Verdict (`TIMEOUT-ROLLBACK-APPLIED`) & Cumulative Conclusion (Rounds 1–4):**
   - **Round 4 Verdict:** **`TIMEOUT-ROLLBACK-APPLIED`**. Replaying `S-Boot 0x16acc`'s exact `CON1`/`CON7` pre-lock clearing and post-`CON3` `CON7=0x8000` sequencing across `28,249 us` (`28.25 ms`, `~490x` `LOCKTIME=1500` cycles) still yielded `LOCK=0`; full rollback restored pre-state cleanly.
   - **Cumulative conclusion (`§32.13..32.17`):** Four guarded `CMU_AUD` write rounds (`R1`: `CON0/CON3` `2 ms`; `R2`: `CON2=0x8000000f` `2 ms`; `R3`: `CON2` hold `14.27 ms`; `R4`: `S-Boot` `CON1`/`CON7` order `28.25 ms`) ruled out `CMU_AUD` `CON0/1/2/3/7` ordering and poll duration as sufficient to re-lock `PLL_AUD1` on running `v90`. Remaining blockers sit outside standalone `CON0/1/2/3/7` relock (`UNKNOWN` external/analog/PMU/encrypted-`BL31` power/bias state, or hardware idle shutdown of `PLL_AUD1`). Stop further blind `PLL_AUD1` relock rounds (`DO-NOT-RUN`); `--do-verify` / `--do-stage2` remain **`DO-NOT-RUN`** (`PLL_AUD0`-fed ABOX clocks are unaffected).

### 32.18 `PLL_AUD1` power/bias/enable path audit (offline)

Strictly offline, read-only audit of `/var/tmp/p3s/boot_lun_sdb.img` (`S-Boot v1.5(release):Athens-RP1A-1A19R1-1-gbfac7c7`, `G998BXXSJHZC2`, mode `0600`), kernel/DT sources on `v90`, and read-only runtime sysfs/debugfs (`log=/var/tmp/p3s/audio60-pllaud1-pwr-path-20261211T030209Z.log`, `mode 0600`). Zero phone writes, zero module builds/loads.

1. **`S-Boot` / `BL2` pre-`PLL_AUD1` sequence audit (`boot_lun_sdb.img` backwards from `0x16acc`):**
   - **Plaintext call chain:** Cold-boot `BL2` (`0x016000..0x036000`, plaintext AArch64): `0x16000` -> `0x160bc: bl 0x17e14` -> `0x18020: bl 0x17864` -> `0x17868: bl 0x167a0` (`CMU_TOP`) -> `0x1786c: bl 0x16acc` (`PLL_AUD1` + `CMU_AUD`). Notice `0x16b80..0x16b84` (`ldr w0,[x8]; tbz w0,#29,0x16b80`) is an unbounded spin waiting for `PLL_AUD1 CON3[29] == 1`; because the device boots past `BL2`, `PLL_AUD1` locked in `BL2` at cold boot.
   - **Every MMIO write observed before `0x16acc` (`0x16000..0x1786c`):**
     - `0x16050..0x16058` (`0x16130/154/178`): `PMU` `0x15860804 = 0x0` (if reset flags set in `0x15860404`).
     - `0x16088..0x16090`: `PMU` `0x1586030c = 0x00005300`.
     - `0x16098` (`0x162dc`): `PMU` `0x158609bc &= ~0xf`.
     - `0x1609c` (`0x163c0`): `SYSREG/GPIO` `0x104300e0/e4/e8` (literal pointers in `0x16408..0x16418`).
     - `0x17e50..0x17e90`: `CMU_CPUCL*` `0x1a030600`, `0x1a300600`, `0x1a400600`, `0x1a600600` (`&= ~0x10`, switch USER muxes to `oscclk`); `0x17e94..0x17ea4`: `0x1a350018 = 0x000c4400`.
     - `0x17eb0` (`0x17974`, `APM` bring-up): `0x15900100/104/108 = 0`, `0x15820434 = 0x40`, `0x1a4a0000 = 0`, `PMU` `0x15863620 |= 1` (APM reset release), polls `0x1590010c == 0x1234abcd` (`APM` ready).
     - `0x17f18..0x17fb0`: `0x158d0100/104 = 0`, `PMU` `0x15863760 = 0; |= 1; |= 2` (`DBGCORE` reset), polls `0x158d0100 == 0xdb9c5a1d`.
     - `0x17fdc..0x17ff4`: `PMU` `0x158609a0 = 0xa0001000`.
     - `0x17868` (`0x167a0`): `CMU_TOP` (`0x1a33xxxx` only: `PLL_SHARED1` at `0x1a330140/144/14c/154/15c/004` + `0x1a331018..194c`). Leaves `CMU_TOP` AUD mux/div/gates (`0x1008/1070/1804/1808/200c/2044`) untouched.
   - **`PD_AUD` & reset absence:** Zero writes to `PD_AUD` (`0x15861880`/`0x15861884`), `SYSREG_AUD` (`0x18c1xxxx`), `DTPMU` (`0x11c0xxxx`), or `CMU_AUD` (`0x18c0xxxx`) before `0x16ad4` (`CON0`), and zero `RSTNSYNC`/power-domain enable in `BL2` — hardware POR leaves `PD_AUD` ON (`initial_on=1` in Linux).

2. **Full plaintext `boot_lun_sdb.img` search (`BL2` `0..0x36000`, `APM` `0x38000..0x98000`, `S-Boot` `0x0ec000..0x36c500`):**
   - `0x11c0xxxx` (`DTPMU` / CMGP): **`0` code/MMIO hits** across `BL2` (`MOVZ+MOVK`), `APM` (`0xa1c0xxxx` `MOVW+MOVT`), and `S-Boot` (`4` unrelated non-MMIO/string/encrypted `u32` words at `0x29d234`, `0x29f300`, `0x29fa14`, `0x381b70`).
   - `0x15861880..0x1586189c` (`PD_AUD`): **`0` hits** in `BL2`, `APM` (`0xa5861880`), or `S-Boot`. Single `0x158618a0` hit in `APM @0x5a1b8` (pool `0x5a29c = 0xa58618a0`) sets `BIT(21)` (`0x00200000`) alongside `0x15863b20 |= 0x06000000`, `0x15861c20 |= 0x00200000`, and `CMU_TOP` (`0x1a33xxxx`) inside resume helper `0x5a140` (`0x5a644`), not `PD_AUD` or `PLL_AUD1`.
   - `0x158636c0..0x15863740`: **`0` hits** in `BL2` (`0x15863760` is `DBGCORE`) and `S-Boot` (`0xf28d0` accesses `0x15863744`); in `APM`, `0x49d34` (`0xa58636e4`) and `0x49d46` (`0xa5863724`) only call read-only bit-test helper `0x4afc0`.
   - `0x18c0xxxx` (`CMU_AUD`) outside `0x16acc..0x16bd0`: **`0` hits** in `BL2` and `S-Boot`. `APM` (`0xa8c0xxxx`) manages **`PLL_AUD0` ONLY** (`0x58d78..0x58ea0`: `0xa8c00000/100/104/108/10c/118/11c/120/600/610/800/850`) + `DIV_AUD_*` (`0x5cb60..0x5cb70`: `0xa8c01808/1810/1814`), **`0` `PLL_AUD1` (`0xa8c00140..0164`) accesses**.
   - `ABOX` / `ABOX_ARAM_CTRL` (`0x18c5xxxx`): **`0` code/MMIO hits** in `BL2`, `APM`, or `S-Boot`.
   - `S-Boot` `PMUCAL` (`0x2f7930`, `19` entries, TZPC `0x1541..0x19a1`): no Exynos2100 `PD_AUD` (`0x15861880` / `tzpc=0x18d10204`) entry; unused/sibling PMUCAL debug tables (`0x2f1e00..0x300500`) reference `0x15c0`/`0x1740`/`0x1890` + `0x15862700`, not `0x18c00000`. Meanwhile `S-Boot` (`0x107f04`, `0x10807c`) invokes **`SMC 0x82000410`** (`EXYNOS_PD_SMC_PREPARE_PD_ONOFF`) into encrypted `BL31` (`0x36c500..0x386abf`).

3. **Device tree & Linux kernel source audit:**
   - **DT (`arch/arm64/boot/dts/exynos/exynos2100.dtsi`):** `pd_aud: power-domain@15861880` (`lines 1241-1250`, `reg = <0x15861880 0x20>, <0x18c00000 0x8000>, <0x18c10000 0x1000>`, `samsung,tzpc-addr = <0x18d10204>`, `samsung,always-on`); `cmu_aud: clock-controller@18c00000` (`lines 1363-1372`, `clocks = bus, cpu, oscclk`, `power-domains = <&pd_aud>`); `sysmmu_aud` (`lines 1380-1393`) and `abox_uaif2` (`lines 1396-1411`) remain `disabled`. No `audclk_aud1` / `aud1 pwr clk` or `PLL_AUD1` regulator supply exists in DT (`exynos2100-p3s.dts` leaves S2MPS23/24 rails at OTP/bootloader state).
   - **PD driver (`drivers/pmdomain/samsung/exynos-pm-domains.c`):** `exynos_pd_probe()` (`lines 364-465`) reads `0x15861884` (`initial_on = 1`), skips `exynos_pd_power_on()`, calls `exynos_pd_tzpc_smc(0x82000410, 1, 0x18d10204, 2)` into encrypted `BL31`, sets `GENPD_FLAG_ALWAYS_ON`, and leaves `pd_aud` continuously ON. No analog/bias/PMU step for `PLL_AUD1` exists.
   - **Clock driver (`drivers/clk/samsung/clk-exynos2100.c`, `clk-exynos-arm64.c`, `clk-pll.c`):** `aud_pll_clks` (`lines 2178-2183`) registers `CLK_FOUT_AUD1_PLL` (`pll_0822x`, `rate_table = NULL`), selecting `samsung_pll0822x_clk_min_ops` (`clk-pll.c:524-526`, `.recalc_rate` only — no `.enable`/`.disable`/`.set_rate`). `exynos2100_cmu_probe()` (`lines 2553-2619`) acquires `pd_aud` runtime PM, enables `"cpu"` (`dout_cmu_aud_cpu`) and `"bus"`, runs `exynos_arm64_init_clocks()` (`clk-exynos-arm64.c:114-131`, sets `GATE_MANUAL` / clears `GATE_ENABLE_HWACG` on all 69 gates; `manual_plls = false`), and calls `exynos2100_enable_qch(aud_qch_regs)` (`QCH_ENABLE=0`, `QCH_CLOCK_REQ=1`). All 69 `AUD` gates carry `CLK_IGNORE_UNUSED` (`lines 2313-2510`).

4. **Kernel runtime observation (read-only) & idle-shutdown check:**
   - **`dmesg` & `pm_genpd_summary`:** `[0.039542] exynos-pd 15861880.power-domain: TZPC init for power-domain@15861880: initial_on=1 res.a0=0x0 res.a1=0x0`; `/sys/kernel/debug/pm_genpd/pm_genpd_summary` reports `power-domain@15861880 on` / `18c00000.clock-controller active`. Across `/sys/class/regulator/regulator.*` (`67` regulators), none bind to `AUD`/`ABOX`/`PLL_AUD1`.
   - **Runtime "AUD idle shutdown" search:** None exists (`samsung,always-on` on `pd_aud`, `CLK_IGNORE_UNUSED` on all 69 `CMU_AUD` gates, `samsung_pll0822x_clk_min_ops` read-only on `fout_aud1_pll`).
   - **`/sys/kernel/debug/clk/clk_summary`:** `oscclk` = `26000000` Hz (enabled, refcnt `9`, `Y`) feeds `fout_aud1_pll` = `67437500` Hz (int formula `M=83,P=2,S=4`; frac nominal `67,737,599.93` Hz) -> `mout_aud1_pll` -> `dout_aud_dsif` (`22479167`) -> `gout_aud_abox_bclk_dsif` / `gout_aud_rstnsync_dsif` (`22479167`) and `dout_aud_dmic1` (`67437500`) -> `gout_aud_vts_dmic1` (`67437500`); `fout_aud0_pll` = `1183000000` Hz (int) feeds `dout_aud_cpu` (`147875000`), `dout_aud_cpu_aclk` (`73937500`), `dout_aud_bus` (`147875000`), `dout_aud_busp` (`49291667`), `dout_aud_pcmc` (`49291667`); `dout_cmu_aud_cpu` = `800000000` Hz (`1` consumer). **`PLL_AUD1`'s parent `oscclk` is present and active (`26 MHz`), and downstream gates are hardware-enabled (`0x00300000`), not missing or gated.**

5. **Verdict (`BLOCKED-BL31-OPAQUE`):**
   - **Verdict:** **`BLOCKED-BL31-OPAQUE`**. Plaintext `BL2` (`0x16acc`), `APM`, and `S-Boot` contain **zero** hidden `CMU_AUD`/`PD_AUD`/`SYSREG_AUD`/`DTPMU` power, bias, or reset-enable writes for `PLL_AUD1` beyond the `CON0/1/2/3/6/7/8/LOCKTIME` sequence already tested to failure across `§32.13..32.17`, and Linux has no skipped driver/DT power/clock/regulator step (`oscclk=26 MHz` ON, `pd_aud=1/1`, `CLK_IGNORE_UNUSED`, no idle shutdown). Whatever analog/PMU/fractional/EL3 state gates `PLL_AUD1` lock after `BL2` sits outside plaintext bootloader code and outside Linux-reachable registers (encrypted `BL31` `0x36c500..0x386abf` / analog silicon path). **Lane closed (`PLL_AUD1` relock / `--do-verify` / `--do-stage2` remain `DO-NOT-RUN`).**

### 32.19 Host-I2S audit for dual `cs35l40@40/@41` (`#60` / `#68` unblock gate)

Read-only mainline DT/driver/clock/pinctrl audit of whether any vendor-free host I2S controller exists on Exynos 2100 (`p3s` / `v90`) without ABOX / Calliope / vendor `abox` driver (`boot_id=c3ac0d26-ac28-410d-9a86-3a0001496e5c`, `kernel=7.3.0-p3s-rescue`, zero phone writes, zero module loads).

1. **Mainline DT, clock, USI, and driver audit (`samsung-i2s`, `CMU_PERIC*`, `USI`):**
   - **I2S controller nodes (`arch/arm64/boot/dts/exynos/exynos2100.dtsi`):** `0` `samsung,*-i2s` (`i2s0..i2s3`) DT nodes exist on Exynos 2100. Only `abox_uaif2: audio-controller@18c50c20` (`compatible = "samsung,exynos2100-abox-uaif"`, `power-domains = <&pd_aud>`, `status = "disabled"`) exists.
   - **Driver match (`sound/soc/samsung/i2s.c:1706-1728`, `/proc/config.gz`):** `exynos_i2s_match[]` binds only `samsung,s3c6410-i2s`, `samsung,s5pv210-i2s`, `samsung,exynos5420-i2s`, `samsung,exynos7-i2s`, `samsung,exynos7-i2s1`, and `tesla,fsd-i2s` — `0` `exynos2100` match. On `v90`, `CONFIG_SND_SAMSUNG_*` and `CONFIG_SND_SOC_SAMSUNG_P3S_CS35L40` are unset (`CONFIG_SND_SOC_CS35L41_LIB=y`, `CONFIG_SND_SOC_CS35L41=y`, `CONFIG_SND_SOC_CS35L41_I2C=y` only).
   - **PERIC CMUs (`drivers/clk/samsung/clk-exynos2100.c`, `exynos2100.dtsi`):** Only `cmu_peric0@10400000`, `cmu_peric1@10700000`, and `cmu_peric2@11d00000` exist (`CMU_PERIC3` does not exist). None expose I2S/audio clocks: `CMU_PERIC0` exposes `USI00..05` + `USI_I2C` + GPIO/SYSREG/BUS gates; `CMU_PERIC1` (`lines 1666-1732`) exposes `UART_BT`, GPIO, CMU/D_TZPC/SYSREG/BUS gates; `CMU_PERIC2` (`lines 1740-1855`) exposes `USI_I2C`/`USI09_I2C`, GPIO, CMU/D_TZPC/SYSREG/BUS gates. All UAIF clocks (`CLK_MOUT_AUD_UAIF0..6`, `CLK_DOUT_AUD_UAIF0..6`, `CLK_GOUT_AUD_ABOX_BCLK_UAIF0..6`, `CLK_GOUT_AUD_RSTNSYNC_UAIF0..6`) reside in `cmu_aud@18c00000`.
   - **USI modes (`include/dt-bindings/soc/samsung,exynos-usi.h:12-18`):** `USI_MODE_{NONE,UART,SPI,I2C,I2C1,I2C0_1,UART_I2C1}` (`0..6`) only — `0` I2S mode.

2. **Physical I2S & pinctrl wiring (`cs35l40@40/@41`):**
   - **Pinctrl (`exynos2100.dtsi:546-568`, `pinctrl_peric1@10730000`):** Defines `aud_i2s0_bus`/`idle` (`gpb0-0..3`, `pin-function = <2>`/`<0>`, `0` DT consumers) and `aud_i2s2_bus`/`idle` (`gpb2-0..3`, `pin-function = <2>`/`<0>`, referenced solely by `abox_uaif2@18c50c20` at `lines 1405-1406`). External I2S/TDM pads (`gpb0`/`gpb2` `func=2`) mux directly to `ABOX` (`UAIF0`/`UAIF2`) hardware pins, with no standalone `samsung-i2s` block behind them.
   - **Amplifier wiring (`exynos2100-p3s.dts:645-760`, `sound/soc/samsung/p3s_cs35l40.c:124-150`, `§2` vendor `p3s_eur_openx_w01_r22.dts`):** `cs35l40_bot: cs35l40@40` and `cs35l40_rcv: cs35l40@41` sit on `hsi2c_19` (`PERIC2`), with resets `gpb1-0`/`gpb1-3` and IRQ `gpm16-0`; `/sound` (`compatible = "samsung,exynos2100-p3s-audio"`, `status = "disabled"`, `DSP_A | NB_NF | CBC_CFC`) wires `cpu { sound-dai = <&abox_uaif2>; }` exclusively to `abox_uaif2` (`0x18c50c20`, matching vendor `unbound_prince` `uaif2`).

3. **Live RO check & health:**
   - **Candidate probe:** Skipped per audit gate (`0` non-ABOX host-I2S controller/clock/USI candidate found in Steps 1–2; prior live RO captures in `§32.9`/`§32.18` already documented `pd_aud` ON, `CMU_AUD` gates `0x203c`/`0x2040=0x00300000`, `fout_aud1_pll LOCK=0`).
   - **Health:** `pstore=0`, `lsmod` clean (`0` `p3s_*` modules), `dmesg_err=0`, `boot_id=c3ac0d26-ac28-410d-9a86-3a0001496e5c`.

4. **Verdict (`NO_VENDOR_FREE_HOST_I2S`):**
   - **Verdict:** **`NO_VENDOR_FREE_HOST_I2S`**. Exynos 2100 (`p3s`) has no standalone `samsung-i2s`, `CMU_PERIC*`, or `USI` I2S controller/clock path; `gpb2-0..3` (`aud_i2s2_bus`) connects the dual `cs35l40@40/@41` amplifiers solely to `ABOX UAIF2` (`0x18c50c20`). `#68` stays blocked alongside `#60`/`#67` (neither ABOX/Calliope nor a vendor-free host I2S alternative is viable).

### 32.20 Guarded out-of-tree module build (`#137`)

1. **Incident (`#137`, `2026-12-11 00:25 UTC`, ad-hoc `p3s_aud_clk_ro.ko` / `p3s_pll_aud1_r3.ko` builds):**
   - Running `make -C <kbuild> O=/tmp/p3s-kbuild M=/tmp/p3s-aud-clk-ro clean modules -j8` when `M` and `O` resolve to the same directory (`KBUILD_EXTMOD == KBUILD_EXTMOD_OUTPUT` in `Makefile:687-705`) overwrites `Makefile` with the Kbuild wrapper and creates/re-enters a self-referential `source -> .` symlink, spawning unbounded `Makefile.build obj=.` recursion (`~1800` idle `make` processes, `0` `.ko` produced for `54` min until manual `pkill`).

2. **Guarded entry point (`p3s-rescue/scripts/p3s-oot-module-build.sh`):**
   - Accepts `<module-src-dir>` (positional or `--mod-dir`) and optional `clean` / `modules` targets (default `modules`), with separate external `-O` (`--kbuild`, default `/tmp/p3s-kbuild-v90` if present else `/tmp/p3s-oot-kbuild`) and `-M` (`--mod-out`, default `/tmp/p3s-oot-mod-<name>`).
   - **Pre-`make` hard-fail guards (`exit 1`, zero `make` spawned):**
     1. Rejects `O` or `M` resolving inside the git repo working tree or kernel source tree.
     2. Rejects `M == O` (exact canonical match or symlink alias) and overlapping/nested `O`/`M` subpaths.
     3. Rejects self-referential `source -> .` symlinks in `module-source`, `M`, or `O` (and any `source` entry or Kbuild-generated `export KBUILD_OUTPUT`/`KBUILD_EXTMOD_OUTPUT` wrapper `Makefile` in `module-source`/`M`).
   - **Staging & dry-run:** `--dry-run` validates all guards and prints the exact `OOT_MAKE_CMD:` without modifying directories or running `make`. Normal builds stage regular module files (`*.c`, `*.h`, `*.S`, `Makefile`, `Kbuild`) into `M` without creating a `source` symlink and invoke `make -C <ksrc> ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- O=<O> M=<M> -j<J> <targets>`.

3. **Regression tests (`p3s-rescue/scripts/test-oot-module-build.sh`):**
   - Uses an injected fake `make` binary (`P3S_OOT_MAKE_CMD`) so every guard failure verifies both non-zero exit and zero `make` invocations (any removed guard fails loudly). Covers CLI checks, `M == O` (direct, symlink alias, nested), `source -> .` in `M` and `module-src`, generated wrapper `Makefile` in `M`, repo-tree `M`/`O`, `--dry-run` side-effect-free command output, and clean source staging (`ALL_TESTS_PASSED (12)`).

### 32.21 PATH-level `make` guard (`#149`)

1. **Follow-up incident (`#149`, `2026-12-13 15:54 UTC`):**
   - Running raw `make -C /tmp/p3s-out-v97/kbuild M=/tmp/p3s-s2mps23-probe-mod ... modules` against an extmod dir with `KBUILD_EXTMOD = KBUILD_EXTMOD_OUTPUT` and `source -> .` bypassed `p3s-oot-module-build.sh` and re-triggered unbounded `Makefile.build obj=.` recursion (`476+` processes).
2. **PATH-level wrapper (`p3s-rescue/scripts/p3s-make-guard` + `p3s-rescue/scripts/make-guard-bin/make`):**
   - **Rule:** Always use `p3s-rescue/scripts/p3s-oot-module-build.sh` for OOT modules; raw `make -C ... M=...` is refused when unsafe.
   - Placing `p3s-rescue/scripts/make-guard-bin` first in `PATH` intercepts `make` calls carrying both `-C` and `M=`, refuses self-referential `source` symlinks, `M == output` overlaps, and `KBUILD_EXTMOD == KBUILD_EXTMOD_OUTPUT` wrappers (`exit 1`, zero `make` spawned), and passes normal in-tree builds, non-`M=` `make` calls, and safe OOT builds through to `/usr/bin/make`.
   - Covered by `p3s-rescue/scripts/test-make-guard.sh` and wired into `p3s-rescue/scripts/verify.sh` (see `p3s-rescue/README.md`).




