# p3s (#148) Suspend / Idle-Sleep Bring-Up Audit and Measurement Report

- **Issue**: https://github.com/omnipha/linux-samsung-s21-exynos2100/issues/148
- **Date (UTC)**: 2026-12-13
- **Initial Audit Kernel**: `mb011` (SM-G998B, Exynos 2100), `7.3.0-p3s-rescue #1 SMP PREEMPT 1797158475 aarch64`, `boot_id=6c61b2ee-554d-4e61-ae41-e2c412541ef1` (`BLOCKED`: no auto-wake or `pm_test`)
- **v97 Post-Boot Update (`2e219561b`, 2026-12-13T16:55Z)**: `7.3.0-p3s-rescue #1 SMP PREEMPT 1797175578 aarch64`, `boot_id=d1d2f204-0879-4069-935e-b14da7982018`, `/dev/sda13` SHA-256 `8fbe87625fbbd5438c409dff3e710a5f7c00e0b8b2c80d16d8b00bf021c7e2cd` — **Verdict: `PARTIAL`** (RTC `wakealarm`, PMIC MFD IRQ domain, `alarmtimer`, `CONFIG_PM_DEBUG`/`pm_test`, and `pm_test=freezer` verified live; `devices`/`platform`/real `freeze` abort cleanly at `dpm_suspend()` on `brcmfmac` D3 timeout `-5` and `s6sy761_resume` `-19` without hanging)

---

## 1. Kernel Configuration Audit

### Running Kernel (`/proc/config.gz`)

```sh
zcat /proc/config.gz | grep -E 'CONFIG_SUSPEND|CONFIG_PM_SLEEP|CONFIG_SUSPEND_HIBERNATION|CONFIG_S2IDLE|CONFIG_PM_GENERIC|CONFIG_CPU_IDLE|CONFIG_ARM_PSCI_CPUIDLE|CONFIG_RTC_DRV_S2MPS|CONFIG_MFD_SEC_CORE'
```

```text
CONFIG_SUSPEND=y
CONFIG_SUSPEND_FREEZER=y
CONFIG_PM_SLEEP=y
CONFIG_PM_SLEEP_SMP=y
CONFIG_PM_GENERIC_DOMAINS=y
CONFIG_PM_GENERIC_DOMAINS_SLEEP=y
CONFIG_PM_GENERIC_DOMAINS_OF=y
# CONFIG_CPU_IDLE is not set
CONFIG_MFD_SEC_CORE=y
CONFIG_RTC_DRV_S2MPS23_ACPM=y
```

Additional PM / idle / debug / watchdog flags in `/proc/config.gz`:

```sh
zcat /proc/config.gz | grep -E 'IDLE|PSCI|SUSPEND|PM_SLEEP|PM_DEBUG|HIBERNAT|WATCHDOG|PMU|EXYNOS_PM'
```

```text
CONFIG_CONTEXT_TRACKING_IDLE=y
# CONFIG_NO_HZ_IDLE is not set
CONFIG_SUSPEND=y
CONFIG_SUSPEND_FREEZER=y
# CONFIG_HIBERNATION is not set
CONFIG_PM_SLEEP=y
CONFIG_PM_SLEEP_SMP=y
# CONFIG_PM_DEBUG is not set
CONFIG_ARCH_HIBERNATION_POSSIBLE=y
CONFIG_ARCH_SUSPEND_POSSIBLE=y
# CONFIG_CPU_IDLE is not set
CONFIG_GENERIC_SMP_IDLE_THREAD=y
CONFIG_GENERIC_IDLE_POLL_SETUP=y
# CONFIG_IDLE_PAGE_TRACKING is not set
CONFIG_ARM_PSCI_FW=y
# CONFIG_WATCHDOG is not set
CONFIG_USB_AUTOSUSPEND_DELAY=2
CONFIG_EXYNOS_PMU=y
CONFIG_EXYNOS_PM_DOMAINS=y
```

### Origin of `CONFIG_SUSPEND=y` vs `arch/arm64/configs/p3s_rescue_defconfig`

```sh
grep -nE 'SUSPEND|PM_SLEEP|IDLE|PM_GENERIC|SEC_CORE|S2MP|RTC' arch/arm64/configs/p3s_rescue_defconfig
```

Prior to this commit, `arch/arm64/configs/p3s_rescue_defconfig` only listed:

```text
69:CONFIG_KEYBOARD_S2MPS23_ACPM=y
77:CONFIG_REGULATOR_S2MPS2X_ACPM=y
147:CONFIG_PM_GENERIC_DOMAINS=y
165:CONFIG_RTC_CLASS=y
166:CONFIG_RTC_HCTOSYS=y
167:CONFIG_RTC_HCTOSYS_DEVICE="rtc0"
168:CONFIG_RTC_SYSTOHC=y
169:CONFIG_RTC_SYSTOHC_DEVICE="rtc0"
170:CONFIG_RTC_INTF_SYSFS=y
171:CONFIG_RTC_INTF_PROC=y
172:CONFIG_RTC_INTF_DEV=y
173:CONFIG_RTC_DRV_S2MPS23_ACPM=y
```

`p3s-rescue/scripts/build.sh` runs `make O=${KBUILD} ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- p3s_rescue_defconfig` with no external config fragment (`P3S_DEFCONFIG` is a single defconfig, and `/proc/cmdline` sets no suspend parameter). `CONFIG_SUSPEND=y` came purely from Kconfig defaults:

- `arch/arm64/Kconfig:2665`: `config ARCH_SUSPEND_POSSIBLE` -> `def_bool y`
- `kernel/power/Kconfig:2-5`: `config SUSPEND` -> `depends on ARCH_SUSPEND_POSSIBLE`, `default y`
- `kernel/power/Kconfig:140-150`: `config PM_SLEEP` (`def_bool y` when `SUSPEND`) and `config PM_SLEEP_SMP` (`def_bool y`), which also pull in `CONFIG_SUSPEND_FREEZER=y` and `CONFIG_PM_GENERIC_DOMAINS_SLEEP=y`.

Meanwhile, `CONFIG_CPU_IDLE` (`cpuidle`), `CONFIG_NO_HZ_IDLE`, `CONFIG_PM_DEBUG` (`/sys/power/pm_test`), and `CONFIG_WATCHDOG` all default to `n` and remain `# ... is not set`.

**Repo config update**: `arch/arm64/configs/p3s_rescue_defconfig` now explicitly pins `CONFIG_SUSPEND=y`, and `p3s-rescue/scripts/verify.sh` asserts `SUSPEND`, `SUSPEND_FREEZER`, `PM_SLEEP`, `PM_GENERIC_DOMAINS`, and `PM_GENERIC_DOMAINS_SLEEP` so suspend configuration cannot silently regress. `CONFIG_CPU_IDLE` is intentionally **not** enabled yet because the SoC DT and PMU idle hooks below are still missing.

---

## 2. DTS, PMIC, Regulator, Charger, and SoC Sleep-Path Audit

Inspecting the Exynos 2100 / p3s DT and kernel drivers reveals multiple structural blockers before either `s2idle` (`freeze`) or PSCI `SYSTEM_SUSPEND` (`mem`) can provide safe, power-saving sleep:

1. **No CPU idle (`cpuidle`) states in DT or kernel**:
   - `arch/arm64/boot/dts/exynos/exynos2100.dtsi:77-139`: `cpu0`..`cpu7` declare `enable-method = "psci";` with **no** `cpu-idle-states` / `idle-states` nodes.
   - `/proc/config.gz`: `# CONFIG_CPU_IDLE is not set`, `# CONFIG_NO_HZ_IDLE is not set`.
   - In `kernel/sched/idle.c:196-201`, when `cpuidle_not_available()` is true, `s2idle` never enters `cpuidle_enter_s2idle()` (`tick_freeze()` is bypassed) and CPUs only execute `default_idle_call()` (`wfi`) with periodic ticks active.

2. **SoC PMU driver does not bind to `samsung,exynos2100-pmu`**:
   - `arch/arm64/boot/dts/exynos/exynos2100.dtsi:1242-1243` declares `compatible = "samsung,exynos2100-pmu", "syscon", "simple-mfd";`.
   - `drivers/soc/samsung/exynos-pmu.c:122-154` (`exynos_pmu_of_device_ids`) matches `google,gs101-pmu` (plus Exynos 3/4/5/7/850), **not** `samsung,exynos2100-pmu`.
   - Live `/sys/bus/platform/drivers/exynos-pmu/` has **0 bound devices** (`gs101_cpu_pm_notifier` `CPU_INFORM` ACPM hints and `exynos_cpupm_suspend_noirq` are inactive).

3. **S2MPS23/S2MPS24 PMIC regulators & S2DOS05 lack suspend rail control**:
   - `drivers/regulator/s2mps2x-acpm-regulator.c:1-353`: registers LDOs only (no bucks), hardcodes `ctx->opmode[i] = S2MPS2X_ENABLE_ON`, and `s2mps2x_ldo_ops` / `s2mps2x_ldo_switch_ops` implement zero suspend callbacks (`.set_suspend_disable`, `.set_suspend_voltage`, `.set_suspend_mode`).
   - `arch/arm64/boot/dts/exynos/exynos2100-p3s.dts:726-778`: exposes only `ldo2` (`regulator-always-on`), `ldo10`, `ldo12`, `ldo26`, `ldo27` on `&main_pmic` and `ldo6s` on `&sub_pmic`, with **zero** `regulator-state-mem` or `regulator-off-in-suspend` properties.
   - `arch/arm64/boot/dts/exynos/exynos2100-p3s.dts:408-453`: display PMIC `s2dos05_pmic@60` marks all 5 rails (`buck`, `ldo1`..`ldo4`) `regulator-boot-on; regulator-always-on;` with no suspend state configuration.

4. **S2MPS23 RTC has no alarm or wakeup support**:
   - `drivers/rtc/rtc-s2mps23-acpm.c:193-196,287`: `s2mps23_rtc_ops` implements only `.read_time` and `.set_time`; `s2mps23_rtc_probe()` explicitly clears `RTC_FEATURE_ALARM`.
   - `arch/arm64/boot/dts/exynos/exynos2100-p3s.dts:742-744`: `s2mps23_rtc` has no `interrupts` and no `wakeup-source`.
   - Result: `/sys/class/rtc/rtc0/wakealarm` does not exist, and `alarmtimer_rtc_add_device()` (`kernel/time/alarmtimer.c:91-94`) skips `rtc0`, leaving `alarmtimer` unattached (`alarmtimer_suspend()` is a no-op `if (!rtc) return 0;`).

5. **Charger (`max77705`), Clocks, Pinctrl, PCIe, and USB DWC3 suspend gaps**:
   - `drivers/power/supply/max77705_charger.c:787-793`: no `dev_pm_ops` and no DT `interrupts` (`arch/arm64/boot/dts/exynos/exynos2100-p3s.dts:463-470`; relies on delayed `poll_work`).
   - `drivers/pinctrl/samsung/pinctrl-exynos-arm64.c:189-234`: `exynos2100_pin_ctrl` / `exynos2100_of_data` defines no `.suspend` or `.resume` pad-retention hooks.
   - `drivers/clk/samsung/clk-exynos2100.c:2588`: registers CMUs via `exynos_arm64_register_cmu()` (not `_pm`) with zero `suspend_regs`.
   - `drivers/pci/controller/dwc/pci-exynos.c:1274-1308`: `exynos_pcie_suspend_noirq()` and `exynos_pcie_resume_noirq()` both short-circuit with `if (ep->is_exynos2100) return 0;`, while `brcmfmac` calls `brcmf_pcie_pm_enter_D3()` (`BRCMF_BUS_DOWN`), dropping `wlp1s0` on suspend.
   - `drivers/usb/dwc3/dwc3-exynos.c:226-238`: `dwc3_exynos_suspend()` disables all USB clocks as well as `vdd33` and `vdd10` regulators, so USB gadget (`ncm0`/`rndis0`/`ttyGS0`) does not survive suspend.

6. **Intentional userspace sleep inhibition**:
   - `p3s-rescue/scripts/build-rootfs.sh:421-431,609-616` installs `/etc/systemd/sleep.conf.d/10-p3s-no-suspend.conf` (`AllowSuspend=no`), `/etc/systemd/logind.conf.d/10-p3s-ignore-power.conf` (`IdleAction=ignore`), and masks `sleep.target`, `suspend.target`, `hibernate.target`, and `hybrid-sleep.target` to prevent USB/session loss.

---

## 3. Live Sysfs / Idle / Wakeup / Interrupt Raw Output

### `/sys/power/` and `suspend_stats`

```text
/sys/power/state: freeze mem
/sys/power/mem_sleep: s2idle [deep]
/sys/power/wakeup_count: 4
/sys/power/pm_test: N/A
fail: 0
failed_freeze: 0
failed_prepare: 0
failed_resume: 0
failed_resume_early: 0
failed_resume_noirq: 0
failed_suspend: 0
failed_suspend_late: 0
failed_suspend_noirq: 0
last_failed_dev: 
last_failed_errno: 0
last_failed_step: 
success: 0
```

### `cpuidle`, `rtc0`, `psci`, and `watchdog`

```text
$ ls -la /sys/devices/system/cpu/cpuidle/
ls: cannot access '/sys/devices/system/cpu/cpuidle/': No such file or directory

$ cat /sys/class/rtc/rtc0/name /sys/class/rtc/rtc0/date /sys/class/rtc/rtc0/time /sys/class/rtc/rtc0/wakealarm
s2mps23-acpm-rtc firmware:power-management:pmic-main:s2mps23-rtc
2026-12-13
15:19:38
cat: /sys/class/rtc/rtc0/wakealarm: No such file or directory

$ cat /sys/class/rtc/rtc0/device/power/wakeup
cat: /sys/class/rtc/rtc0/device/power/wakeup: No such file or directory

$ sudo cat /sys/kernel/debug/psci
PSCIv1.1
SMC Calling Convention v1.1
OSI is not supported
Original StateID format is used
SYSTEM_SUSPEND is supported

$ ls -la /dev/watchdog* /sys/class/watchdog/
ls: cannot access '/dev/watchdog*': No such file or directory
ls: cannot access '/sys/class/watchdog/': No such file or directory
```

### `/sys/kernel/debug/wakeup_sources` and `power/wakeup`

```text
name		active_count	event_count	wakeup_count	expire_count	active_since	total_time	max_time	last_change	prevent_suspend_time
0000:01:00.0	0		0		0		0		0		0		0		0		0
serial0-0   	0		0		0		0		0		0		0		0		0
1-0066      	0		0		0		0		0		0		0		0		0
firmware:power-management:pmic-main:s2mps23-keys	0		0		0		0		0		0		0		0		0
max170xx_battery	2		2		0		0		0		10		5		5354		0
max77705-charger	2		2		0		0		0		5		3		5352		0
deleted     	0		0		0		0		0		0		0		0		0
```

Wakeup-enabled sysfs devices:
- `/sys/devices/platform/soc@0/113b0000.pcie/pci0000:00/0000:00:00.0/0000:01:00.0/power/wakeup = enabled` (`brcmfmac` PCIe; `exynos_pcie` suspend/resume are no-ops, `iw` absent)
- `/sys/devices/platform/soc@0/108400c0.usi/10840000.serial/.../serial0/serial0-0/power/wakeup = enabled` (BT UART)
- `/sys/devices/platform/soc@0/105700c0.usi/10570000.i2c/i2c-1/1-0066/power/wakeup = enabled` (`max77705-typec`, physical cable plug/unplug)
- `/sys/devices/platform/soc@0/105700c0.usi/10570000.i2c/i2c-1/1-0036/.../max170xx_battery/power/wakeup = enabled` (polled; no DT IRQ)
- `/sys/devices/platform/soc@0/105700c0.usi/10570000.i2c/i2c-1/1-0069/power_supply/max77705-charger/power/wakeup = enabled` (polled; no DT IRQ)
- `/sys/devices/platform/firmware:power-management/firmware:power-management:pmic-main/firmware:power-management:pmic-main:s2mps23-keys/power/wakeup = enabled` (`KEY_POWER` hardware IRQ `GICv3 34`, `enable_irq_wake()` in `s2mps23_acpm_key_suspend()`)

### `/proc/interrupts`

```text
            CPU0       CPU1       CPU2       CPU3       CPU4       CPU5       CPU6       CPU7       
  11:    2171031    2171046    2170963    2171027    2171041    2171020    2171044    2171035  GICv3      27 Level     arch_timer
  90:        155          0          0          0          0          0          0          0  gpa1        0 Level     s6sy761_irq
  92:        239          0          0          0          0          0          0          0  gpa2        3 Edge      host_wake
  93:          0          0          0          0          0          0          0  gpa1        6 Level     max77705-typec
  94:          0          0          0          0          0          0          0  GICv3      34 Level     s2mps23-pwrkey
  96:          0          0          0          0          0          0          0  gpa0        4 Edge      Volume Down
  97:          0          0          0          0          0          0          0  gpa0        3 Edge      Volume Up
  98:          1          0          0          0          0          0          0  GICv3     384 Level     dwc3
  99:     214660          0          0          0          0          0          0          0  GICv3     302 Level     ufshcd
 102:     489894          0          0          0          0          0          0          0  GICv3     371 Level     panfrost-job
 103:     168648          0          0          0          0          0          0          0  GICv3     389 Level     exynos-pcie, PCIe PME, brcmf_pcie_intr
```

### Relevant `dmesg` Excerpts

```text
[    0.000000] psci: probing for conduit method from DT.
[    0.000000] psci: PSCIv1.1 detected in firmware.
[    0.000000] psci: Using standard PSCI v0.2 function IDs
[    0.000000] psci: MIGRATE_INFO_TYPE not supported.
[    0.000000] psci: SMC Calling Convention v1.1
[    0.338442] input: pmic-keys: KEY_POWER as /devices/platform/firmware:power-management/firmware:power-management:pmic-main/firmware:power-management:pmic-main:s2mps23-keys/input/input1
[    0.340645] s2mps23-acpm-keys firmware:power-management:pmic-main:s2mps23-keys: S2MPS23 power key ready (pmic_id=0x19, code=116)
[    0.344875] s2mps23-acpm-rtc firmware:power-management:pmic-main:s2mps23-rtc: registered as rtc0
[    0.559538] PM: genpd: Disabling unused power domains
```

### Live `p3s-suspend-probe.sh` Report Output

```sh
sudo p3s-rescue/scripts/p3s-suspend-probe.sh
```

```text
SUSPEND_PROBE_MODE=report
CONFIG_SOURCE=/proc/config.gz
KERNEL_CONFIG: SUSPEND=y SUSPEND_FREEZER=y PM_SLEEP=y PM_SLEEP_SMP=y PM_GENERIC_DOMAINS=y PM_GENERIC_DOMAINS_SLEEP=y CPU_IDLE=n NO_HZ_IDLE=n PM_DEBUG=n WATCHDOG=n EXYNOS_PMU=y EXYNOS_PM_DOMAINS=y RTC_DRV_S2MPS23_ACPM=y KEYBOARD_S2MPS23_ACPM=y REGULATOR_S2MPS2X_ACPM=y
SYS_POWER: state='freeze mem' mem_sleep='s2idle [deep]' wakeup_count='4' pm_test='absent'
SUSPEND_STATS: success=0 fail=0 failed_freeze=0 failed_prepare=0 failed_suspend=0 failed_suspend_late=0 failed_suspend_noirq=0 failed_resume=0 failed_resume_early=0 failed_resume_noirq=0 last_failed_step=<empty> last_failed_dev=<empty> last_failed_errno=0
CPUIDLE: present=no driver=none governor=none
RTC0: name='s2mps23-acpm-rtc firmware:power-management:pmic-main:s2mps23-rtc' wakealarm=no wakeup_attr='absent'
PLATFORM: exynos_pmu_bound=0 psci_system_suspend=yes watchdog=no wakeup_enabled_devs=6 policy=AllowSuspend=no
SUMMARY: auto_wake_ready=no blockers=no_cpuidle,no_rtc_wakealarm,no_pm_test,no_watchdog,no_exynos_pmu_bind,userspace_no_suspend
```

---

## 4. Pre-Attempt Risk Assessment & Why `/sys/power/state` Was Not Written Unattended

Rule check: *"Do it only in a way where you can always get the device back (plan the wakeup: use an RTC alarm if the kernel supports it, otherwise rely on the fact that the phone wakes on KEY_POWER; test with a watchdog/auto-resume first and document the risk before each attempt)."*

Both `echo freeze > /sys/power/state` and `echo mem > /sys/power/state` lack any automated recovery path on live `mb011`:

1. **No timed wakeup**: `s2mps23-acpm-rtc` has no alarm support (`RTC_FEATURE_ALARM` cleared, `wakealarm` absent, `alarmtimer` unattached). Userspace `timeout`/`sleep` and kernel `hrtimer`s do **not** call `s2idle_wake()` and cannot wake either `freeze` (`s2idle_wait_head`) or `mem`.
2. **No dry-run / watchdog fallback**: `/sys/power/pm_test` is absent (`# CONFIG_PM_DEBUG is not set`) and `/dev/watchdog*` is absent (`# CONFIG_WATCHDOG is not set`).
3. **No programmatic `KEY_POWER`**: `CONFIG_SUSPEND_FREEZER=y` freezes userspace before sleep entry, so `/dev/uinput` cannot inject `KEY_POWER`; only physical button actuation triggers `s2mps23-pwrkey` (`GICv3 34`), and no operator was present for physical press/power-cycle recovery.
4. **Connectivity loss across suspend**: `dwc3_exynos_suspend()` turns off USB clocks and `vdd33`/`vdd10` (and `ncm0`/`rndis0` have no carrier), while `brcmf_pcie_pm_enter_D3()` tears down `wlp1s0` with `exynos_pcie_suspend_noirq()`/`resume_noirq()` stubbed as no-ops on Exynos 2100.
5. **High hard-hang risk on `mem`**: PSCI `SYSTEM_SUSPEND` is reported as supported by firmware, but `exynos-pmu` is unbound (`samsung,exynos2100-pmu`), `s2mps2x-acpm-regulator` has no suspend callbacks, `clk-exynos2100` lacks `suspend_regs`, and `exynos2100` pinctrl has no `.suspend`/`.resume` hooks.

Accordingly, neither `freeze` nor `mem` was triggered unattended (`suspend_stats/success=0`, `fail=0`, `last_failed_step=""`, `last_failed_dev=""`, `last_failed_errno=0`, device remained online and intact).

When a physical operator is at the phone with `KEY_POWER` in hand, `freeze` can be probed manually via:

```sh
sudo p3s-rescue/scripts/p3s-suspend-probe.sh --try-suspend freeze --allow-manual-wake
```

---

## 5. Required Roadmap to Reachable Sleep on p3s

1. **Programmable wake source**: Implement RTC alarm + IRQ + `device_init_wakeup()` in `drivers/rtc/rtc-s2mps23-acpm.c` and `exynos2100-p3s.dts` (`&main_pmic/s2mps23-rtc`), and enable `CONFIG_PM_DEBUG=y` during bring-up so `/sys/power/pm_test` and `wakealarm` can validate device suspend/resume safely.
2. **CPU idle**: Add `cpu-idle-states` / `idle-states` to `arch/arm64/boot/dts/exynos/exynos2100.dtsi`, add `samsung,exynos2100-pmu` `CPU_INFORM` / `pmu-intr-gen` support in `drivers/soc/samsung/exynos-pmu.c`, and enable `CONFIG_CPU_IDLE=y`, `CONFIG_ARM_PSCI_CPUIDLE=y`, `CONFIG_NO_HZ_IDLE=y`.
3. **PMIC / Regulator / Clock / Pinctrl / PCIe suspend hooks**:
   - Wire buck/LDO suspend opmodes (`S2MPS2X_OPMODE_SUSPEND`) and `regulator-state-mem` constraints in `s2mps2x-acpm-regulator.c` and `exynos2100-p3s.dts` (and drop `always-on` where appropriate for display/panel rails).
   - Add Exynos 2100 pinctrl `.suspend`/`.resume` pad retention, CMU `exynos_arm64_register_cmu_pm()` `suspend_regs`, `max77705` charger PM ops/IRQ, and real `exynos_pcie` Exynos 2100 link teardown/retrain across suspend/resume.
4. **Userspace policy**: Remove `10-p3s-no-suspend.conf` and target masking in `p3s-rescue/scripts/build-rootfs.sh` only after `freeze` and `mem` pass wake + Wi-Fi + UI + idle-drain verification.

---

## 6. Post-Boot v97 Verification & Measurements (`2e219561b`)

- **Flashed boot image**: `/var/tmp/p3s/BOOT-READY/v97-suspend-wake-148/boot.img` on `/dev/sda13`, SHA-256 `8fbe87625fbbd5438c409dff3e710a5f7c00e0b8b2c80d16d8b00bf021c7e2cd`
- **Running kernel**: `Linux mb011 7.3.0-p3s-rescue #1 SMP PREEMPT 1797175578 aarch64`
- **Boot ID**: `d1d2f204-0879-4069-935e-b14da7982018` (pre-flash `boot_id=6c61b2ee-554d-4e61-ae41-e2c412541ef1`; rollback image `/var/tmp/p3s/boot-v85-known-good.img` SHA-256 `20113ca3d93d4931e2ec62f92dbda0d01badcc37fd34cc57dea3c18ee24ad8bb` untouched)

### Implemented in v97 (`2e219561b`)

- `drivers/regulator/s2mps2x-acpm-regulator.c`: PMIC MFD `irq_chip` / `irq_domain` (`s2mps2x-pmic`) on `GIC_SPI 2`, child IRQ dispatch across `INT1..7`, and `irq_set_wake` forwarding.
- `drivers/input/keyboard/s2mps23_acpm_key.c`: consumes PMIC MFD child IRQs without draining `INT1..7` directly.
- `drivers/rtc/rtc-s2mps23-acpm.c`: `ALARM0` support (`.read_alarm`, `.set_alarm`, `.alarm_irq_enable`), threaded alarm IRQ (`s2mps23-rtc`), `device_init_wakeup(dev, true)`, `enable_irq_wake()` / `disable_irq_wake()` in PM ops (`RTC_FEATURE_ALARM` retained when IRQ is present).
- `arch/arm64/boot/dts/exynos/exynos2100-p3s.dts`: `&main_pmic` marked `interrupt-controller`; `s2mps23-rtc` wired to `RTCA0` hwirq `10` with `wakeup-source`.
- `arch/arm64/configs/p3s_rescue_defconfig`: `CONFIG_PM_DEBUG=y` enabled for bring-up (`CONFIG_CPU_IDLE`, `CONFIG_NO_HZ_IDLE`, `CONFIG_WATCHDOG` remain off).

### Live Sysfs, RTC Wakealarm, and `pm_test` Report

```text
$ sudo p3s-rescue/scripts/p3s-suspend-probe.sh --report
SUSPEND_PROBE_MODE=report
CONFIG_SOURCE=/proc/config.gz
KERNEL_CONFIG: SUSPEND=y SUSPEND_FREEZER=y PM_SLEEP=y PM_SLEEP_SMP=y PM_GENERIC_DOMAINS=y PM_GENERIC_DOMAINS_SLEEP=y CPU_IDLE=n NO_HZ_IDLE=n PM_DEBUG=y WATCHDOG=n EXYNOS_PMU=y EXYNOS_PM_DOMAINS=y RTC_DRV_S2MPS23_ACPM=y KEYBOARD_S2MPS23_ACPM=y REGULATOR_S2MPS2X_ACPM=y
SYS_POWER: state='freeze mem' mem_sleep='s2idle [deep]' wakeup_count='5' pm_test='[none] core processors platform devices freezer'
SUSPEND_STATS: success=0 fail=0 failed_freeze=0 failed_prepare=0 failed_suspend=0 failed_suspend_late=0 failed_suspend_noirq=0 failed_resume=0 failed_resume_early=0 failed_resume_noirq=0 last_failed_step=<empty> last_failed_dev=<empty> last_failed_errno=0
CPUIDLE: present=no driver=none governor=none
RTC0: name='s2mps23-acpm-rtc firmware:power-management:pmic-main:s2mps23-rtc' wakealarm=yes wakeup_attr='enabled' alarmtimer=yes
PLATFORM: exynos_pmu_bound=0 psci_system_suspend=yes watchdog=no wakeup_enabled_devs=8 policy=AllowSuspend=no
SUMMARY: auto_wake_ready=yes blockers=no_cpuidle,no_watchdog,no_exynos_pmu_bind,userspace_no_suspend
```

Standalone hardware `wakealarm` verification (while awake, `now=1797180907`, target `1797180912` = `+5s`):
- `/proc/driver/rtc`: `alarm_IRQ: yes` while armed -> `alarm_IRQ: no` after firing.
- `/proc/interrupts`: IRQ `94` (`GICv3 34 Level s2mps23-pmic`) `0 -> 1`; IRQ `99` (`s2mps2x-pmic 10 Edge s2mps23-rtc`) `0 -> 1`.
- `/sys/kernel/debug/wakeup_sources`: `firmware:power-management:pmic-main:s2mps23-rtc` `active_count=3`, `event_count=4`; `alarmtimer.2.auto` attached under `/sys/bus/platform/drivers/alarmtimer/`.

### `pm_test` Dry-Runs & Real `freeze` Cycle

| Step | `/sys/power/pm_test` | Outcome | `suspend_stats` after step | Key kernel log observations |
| --- | --- | --- | --- | --- |
| Dry-run 1 | `freezer` | `PASS` (returned after 5s wait) | `success=1 fail=0` | `PM: suspend entry (s2idle)` -> `Freezing user space processes` -> `Waiting for 5 second(s)` -> `PM: suspend exit` |
| Dry-run 2 | `devices` | Aborted `-EIO` (`-5`) in ~2.6s (no hang) | `success=1 fail=1 failed_suspend=1 failed_resume=1 last_failed_step=resume last_failed_dev=3-0048 last_failed_errno=-5` | `brcmfmac 0000:01:00.0: brcmf_pcie_pm_enter_D3: Timeout on response for entering D3 substate` (`-5`); abort-resume: `s6sy761 3-0048: s6sy761_resume returns -19`; `exynos-ufshc 13100000.ufs: __ufshcd_wl_resume: hibern8 exit failed 5` (recovered via `host_reset`) |
| Dry-run 3 | `platform` | Aborted `-EIO` (`-5`) in ~4.5s (no hang) | `success=1 fail=2 failed_suspend=2 failed_resume=2 last_failed_step=resume last_failed_dev=3-0048 last_failed_errno=-5` | Same `brcmfmac` D3 timeout (`-5`), `s6sy761_resume` (`-19`), and `exynos-ufshc` hibern8 exit `5` + `host_reset` (`FAST series_B G_3 L_2`) |
| Real cycle 1 (`wakealarm=now+90s`) | `none` | Aborted `-EIO` (`-5`) in ~4.3s before `s2idle_loop()` (no hang) | `success=1 fail=3 failed_suspend=3 failed_resume=3 last_failed_step=resume last_failed_dev=3-0048 last_failed_errno=-5` | `dpm_suspend()` aborted at `brcmf_pcie_pm_enter_D3` (`-5`) before entering `s2idle` / waiting for RTC alarm; `p3s-suspend-probe.sh` exited `141` (`SIGPIPE` on `head -n 40` under `pipefail` when >40 dmesg lines printed) |

- **3x repeat alarm-wake & 10x `KEY_POWER` wake**:
  - 3x repeat alarm-wake could not complete because real `echo freeze > /sys/power/state` aborts in `dpm_suspend()` (`brcmfmac` `-5`) before entering `s2idle_loop()` / `alarmtimer_suspend()`.
  - 10x physical `KEY_POWER` wake (`--allow-manual-wake`) was skipped because this session runs unattended with no physical operator at the button (and `CONFIG_SUSPEND_FREEZER=y` freezes userspace `/dev/uinput`).

### Post-Cycle Subsystem & Regression Status

- **`boot_id` / `pstore`**: `boot_id=d1d2f204-0879-4069-935e-b14da7982018` unchanged (no reboot/rollback needed), `/sys/fs/pstore/` empty.
- **Wi-Fi**: `wlp1s0` `UP`, `nmcli` `wlp1s0:connected:mindstorms` intact (default route `192.168.178.1`, IP `192.168.178.155`).
- **USB gadget**: `/sys/kernel/config/usb_gadget/p3s/UDC = 10e00000.usb` intact (`ncm0`/`rndis0` present).
- **Compositor / Display / Audio / Power key**: `greetd` (`613`), `keel` (`759`), `deck` (`818`), `rudder` (`1125`) alive; `p3s-rescue/scripts/p3s-acceptance.sh` **PASS 9/9** (`/var/tmp/p3s/p3s-acceptance-20261213T165554Z.log`).
- **Touchscreen (`s6sy761 3-0048`)**: **DEGRADED after `dpm_suspend` abort** — `p3s-rescue/scripts/p3s-touch-accept.sh --skip-uinput` returned `3 pass / 1 fail` (`status=FAIL irq_delta=0 event_delta=0 proc_irq_delta=0`). Because regulators remain powered while `s6sy761_power_off()` disables the IRQ and `s6sy761_power_on()` expects `S6SY761_INFO_BOOT_COMPLETE`, `s6sy761_resume()` returned `-ENODEV` (`-19`) and returned early before `enable_irq(sdata->client->irq)`.
- **`dmesg` errors**: `dmesg -T --level=err,crit,alert,emerg | wc -l` increased from `53` (baseline) to `216` (+163 lines from the 3 failed `dpm_suspend`/abort-resume cycles).
- **Unit tests**: `test-s2mps23-rtc.sh` PASS; `test-suspend-probe.sh` PASS (`7 passed, 0 failed`). (`verify.sh` artifact/DTB checks fail on-device after reboot because `/tmp/p3s-out` tmpfs is cleared; rebuild intentionally skipped.)

### Remaining Open Blockers (Next Steps)

1. **`brcmfmac` / `exynos_pcie` suspend**: `brcmf_pcie_pm_enter_D3` times out (`-5`) while `exynos_pcie_suspend_noirq()`/`resume_noirq()` are no-ops on Exynos 2100.
2. **`s6sy761` touch suspend/resume**: fails with `-ENODEV` (`-19`) and leaves touch IRQ disabled until `s2mps2x-acpm-regulator` / DT rail power-cycling or driver resume handling is aligned.
3. **`exynos-ufshc` hibern8 exit on abort-resume**: fails hibern8 exit (`5`) and requires `host_reset` recovery.
4. **Regulator suspend callbacks, pinctrl, CMU, PMU, cpuidle, and userspace policy**: still open (`s2mps2x-acpm-regulator` suspend opmodes & `regulator-state-mem`, Exynos 2100 pinctrl `.suspend`/`.resume`, `clk-exynos2100` `suspend_regs`, `samsung,exynos2100-pmu` bind + `cpuidle`, and `10-p3s-no-suspend.conf` kept intact).
