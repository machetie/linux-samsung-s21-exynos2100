# Issue #244 One-Cycle Power-Off Test Procedure (`mb011`)

Non-destructive procedure for flashing a candidate `boot.img` to `boot` only (`/dev/block/by-name/boot`, `/dev/sda13`), preserving automatic rollback, and capturing one power-off cycle.

## Safety rules

- Execute **only** after explicit owner confirmation.
- Write **only** `boot` (`PARTNAME=boot`, `/dev/sda13`). Never write `recovery`, `vbmeta`, `dtbo`, or `vendor_boot`.
- Never read `/sys/kernel/debug/regmap/...`.
- Run exactly one power-off cycle, then collect persistent evidence.

## 1. Build, package, and flash `boot` (single command, no reboot)

Run on the target/build host after owner go:

```sh
p3s-rescue/scripts/build.sh --outdir /tmp/p3s-out && p3s-rescue/scripts/package-bootimg.sh --outdir /tmp/p3s-out && sudo p3s-rescue/scripts/flash-boot.sh --image /tmp/p3s-out/boot.img --confirm
```

- `flash-boot.sh` automatically saves `/dev/block/by-name/boot` (`67108864` bytes) to `/var/tmp/p3s/boot-backups/boot-pre-<UTC>.img` (+ `.sha256` and `boot-latest-rollback.img`), flashes `boot.img`, verifies readback SHA-256, and automatically restores the pre-flash backup on write or readback mismatch.
- Note the printed `backup=` path and `FLASH_OK:` SHA-256.

## 2. Boot new image & verify reset-reason instrumentation

```sh
sudo systemctl reboot
```

After SSH reconnects, verify new kernel timestamp and boot diagnostics:

```sh
uname -a
sudo dmesg | grep -E 's2mps2x|s2mps23-rtc|reset_reason|ramoops|pstore'
systemctl status systemd-pstore.service --no-pager
```

Expected boot lines:
- `s2mps2x: reset_reason: PMU RST_STAT=... INFORM2=... INFORM3=... PMIC PWRONSRC=... OFFSRC1=... OFFSRC2=...`
- `s2mps2x: registered sys-off handlers: prepare prio=0 power_off prio=192`
- `s2mps2x: sub PMIC WTSR (0x18)=...`
- `s2mps23-rtc: RTC WTSR_SMPL (0x01)=...`
- `console [ramoops-1] enabled`

Wait at least 35 s so `systemd-pstore.service` has archived any prior boot artifact and `systemd` boot finishes settling.

## 3. Execute one power-off cycle

```sh
sudo systemctl poweroff
```

Observe hardware for at least 45 s:
- **Pass condition**: device powers off and remains off (no auto-restart at ~30 s) until power key is pressed.
- **Fail condition**: device restarts on its own.

## 4. Post-cycle evidence collection

After next boot (either manual power-key boot on PASS, or automatic restart on FAIL):

```sh
sudo ls -la /sys/fs/pstore /var/lib/systemd/pstore
sudo tail -n 120 /var/lib/systemd/pstore/pmsg-ramoops-0
sudo dmesg | grep -E 's2mps2x|s2mps23-rtc|reset_reason|WTSR|INFORM2'
journalctl --list-boots | tail -n 6
```

Record verbatim on `#244`:
- Pre-cut trace lines from `/var/lib/systemd/pstore/pmsg-ramoops-0` (`s2mps23-rtc: shutdown`, `s2mps2x: shutdown`, `seq_wa`, `enter_wfi`, `power_off`, `PMU INFORM2`, `PS_HOLD`).
- Post-cycle `RST_STAT`, `INFORM2`, `INFORM3`, `PWRONSRC`, `OFFSRC1`, `OFFSRC2`, `RTC WTSR_SMPL (0x01)`, `sub PMIC WTSR (0x18)` values.

## 5. Rollback (if kernel fails to stabilize or regression occurs)

```sh
sudo p3s-rescue/scripts/flash-boot.sh --rollback-from /var/tmp/p3s/boot-backups/boot-latest-rollback.img --confirm
```
