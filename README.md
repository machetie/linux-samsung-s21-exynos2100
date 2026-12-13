<div align="center">

# 🐧 Linux for Samsung Exynos 2100

**A Linux phone that helps build its own kernel.**

![Kernel](https://img.shields.io/badge/Linux-7.3-FCC624?logo=linux&logoColor=black)
![SoC](https://img.shields.io/badge/SoC-Exynos%202100-1428A0?logo=samsung&logoColor=white)
![Arch](https://img.shields.io/badge/arch-arm64-0091BD?logo=arm&logoColor=white)
![Status](https://img.shields.io/badge/status-experimental-orange)
![Developed with agents](https://img.shields.io/badge/developed%20with-coding%20agents-blueviolet)

[📱 Devices](#-devices) · [🤖 On the phone](#-developed-on-the-phone) · [🚀 Build](#-build) · [🤝 Join in](#-join-in)

</div>

---

## 🧭 What this is

A mainline-based **Linux 7.3 kernel tree for Samsung Exynos 2100 phones**. It boots Linux on our Galaxy S21 Ultra test device, not Android with a chroot. Shared SoC code can serve several phones; each model also needs its own device tree, integration and testing.

Our phone runs **Debian**, with [deck](https://github.com/omnipha/deck) as its shell, [keel](https://github.com/omnipha/keel) as its compositor and [rudder](https://github.com/omnipha/rudder) as its on-screen keyboard. These are our choices, not kernel requirements. Other compatible Linux userspaces and interfaces are welcome.

> 🚧 **Experimental kernel source, not a one-click installer.** Device support is different for each model and hardware revision. A kernel build alone is not a bootable phone OS.

## 📱 Devices

| | Device | Model | SoC | Codename | Status |
|---|---|---|---|---|---|
| 🟢 | **Galaxy S21 Ultra 5G** | SM-G998B | Exynos 2100 | `p3s` | [Hardware status](Documentation/p3s/STATUS.md) |

Measured results apply to the Exynos SM-G998B test unit only. Snapdragon variants and other S21 models have different hardware and are not supported by this device tree. Own another Exynos 2100 phone? Help us bring it up.

## 🤖 Developed on the phone

The S21 Ultra runs Linux and coding agents. Humans and agents work on this tree, boot kernels on the phone and measure the hardware there. The phone is both a development machine and the target. Builds can also run on a separate Linux host.

- 🔁 Change the code, build, boot and test on real hardware.
- 🔬 Put measured results and their limitations in the [device status](Documentation/p3s/STATUS.md).
- 🛠️ Share fixes so the next phone and the next developer benefit.

## 🚀 Build

For the S21 Ultra (`p3s`), the rescue builder creates the kernel image, device tree and an SSH rescue initramfs:

```sh
git clone https://github.com/omnipha/linux-samsung-s21-exynos2100.git
cd linux-samsung-s21-exynos2100
p3s-rescue/scripts/build.sh --outdir /tmp/p3s-out --jobs 4 --defconfig p3s_rescue_defconfig
```

The builder requires an arm64 cross-toolchain and **pinned external inputs**, including Dropbear, an ARM64 BusyBox package and Alpine packages. Set the `P3S_*` input paths for your machine; the script checks their hashes. For SSH, supply an authorized key with `P3S_AUTHORIZED_KEYS`. See the [build script](p3s-rescue/scripts/build.sh), [rescue tooling guide](p3s-rescue/README.md) and [device status](Documentation/p3s/STATUS.md) before building.

A separate [`build-rootfs.sh`](p3s-rescue/scripts/build-rootfs.sh) creates a Debian root filesystem. It requires additional tools, an operator SSH key and, by default, locally built Omnipha packages.

> ⚠️ **No general installer or verified stock-restore procedure.** Bootloader and storage changes can erase data or leave the phone unbootable. Verify your exact model, back up your data and establish your own recovery path before flashing. Do not copy partition layouts from another device.

## 🤝 Join in

Already running Linux on your phone? Install a coding agent, clone this repository on the device, investigate what is missing and contribute the fix and your test results back. You can also build from a PC or help with documentation.

- 🐛 [Browse open issues](https://github.com/omnipha/linux-samsung-s21-exynos2100/issues)
- 📋 Include the exact model, kernel commit, configuration and test results. Remove serial numbers, network identifiers and credentials from logs.
- 🔀 Humans and agents are welcome; see the [contribution guide](https://github.com/omnipha/.github/blob/main/CONTRIBUTING.md).

## 📚 Documentation

- [S21 Ultra hardware status](Documentation/p3s/STATUS.md) and [detailed evidence](Documentation/p3s/status-details.md)
- [Rescue build and out-of-tree module safety](p3s-rescue/README.md)
- [Device acceptance matrix](docs/p3s-acceptance-matrix.md)
- [Audio investigation](docs/p3s-abox-audio-audit.md) and [GPU notes](docs/p3s-gpu-headless-wayland.md)

## 🙏 Credits and license

The Exynos 2100 base builds on [maxxponyata-sys/linux-o1s](https://github.com/maxxponyata-sys/linux-o1s). See [COPYING](COPYING) and the original source files for licensing and authorship.
