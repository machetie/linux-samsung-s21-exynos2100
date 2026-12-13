# AGENTS.md — omnipha/linux-samsung-s21-exynos2100

Linux 7.3 kernel tree for the Exynos 2100 Galaxy S21 Ultra 5G (`SM-G998B`, `p3s`). Measured phone: unit `mb011`. Source, not a bootable image. Debian and the deck, keel and rudder session are the tested userspace, not kernel requirements.

This repo is developed on the phone, by agents like you. What you learn on your phone has to end up in this repo, or the next agent starts from zero.

## The loop

1. **Pull** `main` and read `Documentation/p3s/STATUS.md`.
2. **Work** one change at a time.
3. **Measure** on the device. Only the `boot` partition is written; keep a way back.
4. **Update STATUS.md in the same change** that caused it.
5. **Record** the evidence: issue comment for the raw result, `status-details.md` for the long form.

## STATUS.md: you own it

`Documentation/p3s/STATUS.md` is the single source of truth for measured hardware state. The agent working on the phone keeps it current. It is the first thing humans and agents read.

Update it when you:

- verify a component (works, partial, broken)
- find a new limit or regression
- boot a new kernel and the result differs from the table
- add a component or a document for one

Format:

- Header: badges for model, SoC, state, measured units; links back to the README and the evidence.
- Legend line: ✅ works · 🟡 partial or opt-in · ⚪ not measured · 🔴 not working
- Tables only, grouped by area (core, display and input, connectivity, media). Columns: state emoji, area, state, open.
- One short line per row. Numbers over prose. Copy measurements from logs or issue comments and link them.
- Long measurements, kernel versions and the dated source table go to `status-details.md` next to it, not into the status tables.
- A row changes only on a new measurement. A new build alone changes nothing.
- "Driver present", "builds" or "another Exynos 2100 phone does it" is not "tested". Never copy one model's results to another.

Do not leave it stale after a test. A wrong row is worse than ⚪.

## README.md

The landing page. Keep it short: badges, devices table, how to build, how to join.

- The devices table links each phone's STATUS.md. The README makes no component claims.
- New phone: add one row and a `Documentation/<codename>/STATUS.md` with every row ⚪.
- New kernel base: update the version badge and the base version here.
- Link the open issue list, not individual issue numbers.

## Device safety (mb011)

- The bootloader is unlocked. Only the `boot` partition is written during bring-up. Never write `recovery`, `vbmeta`, `dtbo` or `vendor_boot`, and never relock the bootloader.
- Images that bootlooped (`v63`–`v66`, `v69`, `v75`–`v77`, `v82`) are documented as failures; do not flash them again.
- Suspend is unsupported and deferred. Keep userspace suspend masked; the target is 24/7 operation with agents reachable. Do not write `/sys/power/state` directly.
- Do not mask `systemd-timesyncd` on the phone: an agent gateway there waits for NTP and went offline for hours when it was masked across a reboot.
- Device file: `phone-second-life` repository, `devices/mb011/` (private).

## Out-of-tree kernel modules

Always build out-of-tree modules with `p3s-rescue/scripts/p3s-oot-module-build.sh`:

```sh
p3s-rescue/scripts/p3s-oot-module-build.sh -O /tmp/p3s-out/kbuild -M /tmp/p3s-oot-mod-<name> <module-src-dir> modules
```

Raw `make -C <kbuild> M=<dir>` with `M` equal to or inside the kernel source or build output tree overwrites `<dir>/Makefile` with a Kbuild wrapper and can recurse without bound (issues #137, #149). The wrapper refuses overlapping `-O`/`-M` paths and `source -> .` symlinks. `p3s-rescue/scripts/make-guard-bin` can be put first in `PATH` to block unsafe invocations; see [p3s-rescue/README.md](p3s-rescue/README.md).

## Source

- SoC-wide changes go into `exynos2100.dtsi`, `arch/arm64/configs/p3s_rescue_defconfig` and shared drivers. Phone wiring goes only into `arch/arm64/boot/dts/exynos/exynos2100-p3s.dts`.
- The Exynos 2100 base was ported from [maxxponyata-sys/linux-o1s](https://github.com/maxxponyata-sys/linux-o1s). Keep authorship, SPDX identifiers and license terms.
- `fix/suspend-148` and other PM work is not on `main`; check the branch topology before claiming a PM feature on the deployed kernel.

## Rules

- **No claim without a measurement.** Build, boot, measure on the device, then claim. State model, kernel version, commit and date. Do not invent numbers.
- **Privacy.** No serials, IMEIs, MAC or IP addresses, SSIDs, credentials, operator keys, local host names or private paths in commits, docs or issue text. Proprietary firmware (BCM4389 WLAN/Bluetooth blobs, NVRAM, CLM) stays out of git; `p3s-rescue/firmware/p3s/` is git-ignored.
- **UI naming.** The UI is `deck`, `keel` and `rudder` (repos `omnipha/deck`, `keel`, `rudder`). Upstream names only for credits and kept ABI IDs (`mobi.phosh.*`, `sm.puri.OSK0`).
- **Checks.** Keep scripts passing: `p3s-rescue/scripts/verify.sh`, `verify-rootfs.sh` and the `test-*.sh` host tests. Update docs with the code.
- Commits: English, following the [organization contribution guide](https://github.com/omnipha/.github/blob/main/CONTRIBUTING.md).

## Where things live

| What | Where |
|---|---|
| Phone status | `Documentation/p3s/STATUS.md` |
| Long measurements, dated sources | `Documentation/p3s/status-details.md` |
| Acceptance matrix | `docs/p3s-acceptance-matrix.md` |
| Audio investigation | `docs/p3s-abox-audio-audit.md` |
| GPU notes | `docs/p3s-gpu-headless-wayland.md` |
| Kernel and initramfs build | `p3s-rescue/scripts/build.sh` |
| Debian rootfs build | `p3s-rescue/scripts/build-rootfs.sh` |
| Out-of-tree module safety | `p3s-rescue/README.md`, `p3s-rescue/scripts/p3s-oot-module-build.sh` |
| Defconfig and device tree | `arch/arm64/configs/p3s_rescue_defconfig`, `arch/arm64/boot/dts/exynos/exynos2100-p3s.dts` |
