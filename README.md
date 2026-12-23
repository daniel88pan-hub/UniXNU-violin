<h1 align="center">UniXNU Violin</h1>

<p align="center">
  <b>iPadOS 27 booting straight from UEFI on Xiaomi Pad 7S Pro</b><br>
  Xiaomi Pad 7S Pro (O81A / violin) · XRING O1 · 10-core arm64e · Immortalis-G925 MC16 · iPadOS 27.0.1 (24A446)
</p>

<p align="center">
  <b>English</b> · <a href="README.zh-CN.md">简体中文</a>
</p>

<p align="center">
  <a href="docs/en/README.md">Docs</a> ·
  <a href="reports/WAVE354-PERIPHERALS-SUMMARY.md">Wave 3.54 Report</a> ·
  <a href="reports/WAVE3-VERIFICATION-SUMMARY.md">Wave 3 Report</a> ·
  <a href="docs/en/WAVE2-ARCHITECTURE.md">Architecture</a> ·
  <a href="porting.toml">Porting Record</a>
</p>

---

> [!WARNING]
> This is experimental software, provided as is. Installing it can leave your device unbootable or lose data, so back up first and only try it on a spare device. This is an independent, open-source, non-profit community project with no affiliation to Apple, Xiaomi, or ARM. It does **not** distribute any Apple system files or Xiaomi/vendor firmware.

## What is it

UniXNU Violin runs **iPadOS 27.0.1 (24A446) directly on Xiaomi Pad 7S Pro (`violin` / `O81A` / XRING O1)** with no virtual machine and no Linux host, dual-booting safely alongside untouched Android on slot `a`. The boot chain is:

```
Stock EDK2-XRING → uefi-violin (11.75 GiB) → DarwinBoot → XNU (EL1, XHEE at EL2) + native drivers
```

The kernel is based on Apple's open-source `xnu-12377.121.6` (`arm64e`) with UniXNU Format 2 layered configuration (`arch` → `xring-o1` SoC → `ipados-27.0.1-24A446` OS → `violin` board, plus `macos-27.3-26C5035r` `os_overrides`). All resident builds pass dual 10-core QEMU offline gates (Quick `90/90` + Full `209/209`) before flashing inactive `boot_b` only.

## Hardware support

| Feature | Status | Notes |
| --- | :---: | --- |
| XRING O1 CPU (10 cores) | ✅ | `2× Cortex-A520 + 6× Cortex-A725 + 2× Cortex-X925`, all-core SMP, `sched_clutch` X925 `policy=3`, `24.0 MHz` virtual Mach timebase, `64-bit CCIDX` / `SSBS` / `crypto`, `PM v9.5` DDR-9600 & thermal DVFS |
| Immortalis-G925 MC16 GPU | ✅ | Standalone native `arm64e` Metal V2 ([NativeMaliMetal](https://github.com/liang1228/NativeMaliMetal), CSF v13, zero runtime Vulkan/libLLVM dependency), `1 MiB` WC small-buffer slab, `15/15` deterministic pixel regression (`max_delta=0`), `0` MMU faults |
| Built-in 3200×2136 LCD | ✅ | `120 Hz` DPU RCH9 double-buffer hardware flip (`rdma_err=0`), dual `KTZ8866A` backlight control (`I2C3`/`I2C11`) |
| UFS 4.1 / APFS Dual-Boot | ✅ | Dual-Boot Scheme D1: read-only VerifiedRoot `SHNGROOT v2` + range-fenced persistent `SHNGDATA` alongside untouched Android slot `a` (`GPT #1..#79` conserved) |
| Touchscreen (`NVT-36536`) | ✅ | SPI9 + ARM FF-A `xsp1`, 10-finger multi-touch and Lock Screen edge-swipe unlock |
| Original Focus Pen (Stylus) | ✅ | `stylus@2.12` (`240 Hz` pressure/hover + `SC96231` magnetic dock) + native `launchd` `violin-pen-pair` BLE pairing popup & battery daemon |
| Original Pogo Keyboard Cover | ✅ | `keyboard@3.5` (Nanosic `8030` on `I2C10@0x4C`, `HLDO3 3.3V` / `MLDO5 1.8V`, native HID typing auto-enabled on cold boot) |
| Rear & Front Cameras | ✅ | Native XRING O1 hardware ISP (`FE→BE→PE→PE:250`, `camera@2.69` + `applecam@1.5` + `ISP.mediacapture` v12): Rear `S5KJN1` `4080×3072 @ 11.94 fps` (`GRBG`, `I3C4 0x0C` VCM focus) & Front `OV32D40` `3264×2448 @ 15.01 fps` (`BGGR`), `1×` full-FOV landscape viewfinder & upright landscape HEIC (`EXIF=1`, `irot=0`) |
| Wi-Fi 7 (`MT6639`) | ✅ | PCIe Wi-Fi STA (Open / WPA2-PSK / WPA3-SAE) + optional pubkey-only Dropbear SSH |
| Bluetooth (`MT6639`) | ✅ | `bt@2.7g` UART Skywalk / H4BC (`READY(15)` zero-touch cold boot, Wi-Fi 7 coexistence, BLE stylus tap) |
| Quad Speakers (`CS35L42`) | ✅ | `XringAudio` v1.6 + `ViolinAudioPlugIn` CoreAudio HAL with hardware woofer safety invariants |
| 4K Video Hardware Codec | ✅ | `XringVcodec` v2.6 (`VC9000E/D` + `AppleD5500` paravirt H.264 / HEVC 8-bit & 10-bit B-pyramid + AV1, `13/13` HW streams pass) |
| Sensors & Hardware Buttons | ✅ | `XringSensors` v2.4 SensorHub PL320 IMU (`360°` auto-rotation, `0 Hz` screen-off idle pause), Hall lid/table sensor, SPMI Ch1 physical buttons |
| USB-C (`DWC3` Device & Host) | ✅ | Dual-CDC diagnostics (`diag.*`/`knob.*`), USB Host peripherals, and [UniXNU-usb-mirror](https://github.com/liang1228/UniXNU-usb-mirror) reverse control |
| Battery & Fast Charge | ✅ | Dual `bq27z561` fuel gauges, `SC6601A` `FastCharge` v2.2 (`Rp=3A` / PD / MiPPS / JEITA), `LowBatGuard`, `256 s` `DW_APB_WDT0` feeder |
| Cryptex VFS & `shared_region` | ✅ | Bindfs overlay & `shared_region` verified (`10/10` `violin-cryptex-probe` pass) |
| Built-in Microphone | 🔧 | Speaker playback verified; microphone capture & Bluetooth A2DP/HFP routing in progress |
| `macOS 27.3` (`26C5035r`) | 🔧 | Profile `os_overrides` wired in `board.toml`; live hardware bring-up pending |
| Deep Sleep (Suspend-to-RAM) | ⏳ | Disabled (`sleep-disabled = 1`); screen-off idle power saving active |

✅ verified on real hardware · 🔧 in progress · ⏳ not yet verified.

## Quick start

1. Clone UniXNU and the companion repositories as siblings under one workspace directory:

```sh
git clone https://github.com/UniXNU/UniXNU.git
git clone https://github.com/liang1228/UniXNU-xring-o1-common.git
git clone https://github.com/liang1228/NativeMaliMetal.git
git clone https://github.com/liang1228/uefi-violin.git
git clone --recurse-submodules https://github.com/liang1228/UniXNU-violin.git
```

2. Extract the required device firmware blobs from your own Xiaomi Pad 7S Pro and verify their hashes against [proprietary-files.txt](proprietary-files.txt) (zero OEM or Apple binaries are shipped in this repo).
3. Prepare your own `iPadOS 27.0.1 (24A446)` IPSW inputs and back up your stock `boot_b` image before making any changes.
4. Validate the Format 2 device tree, porting record, and board configuration from `../UniXNU`:

```sh
dtc -I dts -O dtb -i ../UniXNU-xring-o1-common/dts -o /tmp/violin.dtb ../UniXNU-violin/dts/violin.dts
python3 scripts/porting-record.py check --device ../UniXNU-violin
./unixnu defconfig violin_defconfig -D ../UniXNU-violin
./unixnu status --json -D ../UniXNU-violin
./unixnu tree -D ../UniXNU-violin
```

5. Build the unified `ANDROID!` v4 boot image, run the offline 10-core QEMU gates (`Quick 90/90` + `Full 209/209`), and flash **inactive `boot_b` only**:

```sh
fastboot flash boot_b violin-boot_b.img
fastboot set_active b
fastboot reboot
```

> [!IMPORTANT]
> EDK2-XRING omits `fastboot boot`. **Only ever flash `boot_b`** — never write `boot_a`, `vendor_boot_a`, `xhee_a/b`, or `misc`. Use `ViolinAndroidReturn` in the UEFI menu or `reboot.android` over CDC serial to switch back to untouched Android on slot `a`.

## Companion repositories

| Repository | Role |
| --- | --- |
| [`liang1228/UniXNU-violin`](https://github.com/liang1228/UniXNU-violin) | Format 2 board config, DTS, Audio HAL, Camera/Stylus userspace HALs, diagnostics & docs |
| [`liang1228/UniXNU-xring-o1-common`](https://github.com/liang1228/UniXNU-xring-o1-common) | Shared XRING O1 SoC drivers (`Camera v2.69`, `AppleCamera v1.5`, `Stylus v2.12`, `Keyboard v3.5`, `BT v2.7g`, `VCodec v2.6`, `Sensors v2.4`, `Perf v2.7`, `Audio v1.6`, `Wifi`, `Ufs`, `Power`) & XNU patches (`01`..`10`) |
| [`liang1228/NativeMaliMetal`](https://github.com/liang1228/NativeMaliMetal) | Standalone native `arm64e` Mali CSF v13 Metal V2 compiler & runtime |
| [`liang1228/uefi-violin`](https://github.com/liang1228/uefi-violin) | EDK II `ViolinPkg` 11.75 GiB UEFI firmware, `VNPDISK2` CRC-32 & offline charger |
| [`liang1228/UniXNU-usb-mirror`](https://github.com/liang1228/UniXNU-usb-mirror) | USB-C screen mirror & reverse control submodule (`modules/usb-mirror`) |

## Repository layout

| Path | Contents |
| --- | --- |
| [board.toml](board.toml), [feeds.toml](feeds.toml), [configs/](configs/) | UniXNU Format 2 board manifest, pinned SoC/GPU commits, and defconfigs |
| [dts/](dts/) | Xiaomi Pad 7S Pro (`violin`) device tree overlay |
| [drivers/](drivers/) | Board-specific drivers (`ViolinTouch`, `ViolinHidInput`, `ViolinGopProbe`, `XringBacklight`, `ViolinStorage`, `ViolinRamOverlay`, `ViolinMaliMetal`) |
| [hal/ViolinAudioPlugIn/](hal/ViolinAudioPlugIn/) | CoreAudio userspace HAL driver for quad `CS35L42` speakers |
| [userspace/violin-isp-mediacapture/](userspace/violin-isp-mediacapture/) | `ISP.mediacapture` v12 `arm64e` camera HAL (`1×` landscape preview + upright HEIC + `XRC3` ring consumer) |
| [userspace/violin-pen-pair/](userspace/violin-pen-pair/) | Focus Pen BLE pairing popup & battery `launchd` daemon (`v9.2`) |
| [userspace/](userspace/) | `violin-hotd`, `violin-bluetool`, `ssh-dropbear`, `violin-cryptex-probe`, `vt-d5500-probe`, `perf-suite`, `ipawatch` |
| [patches/](patches/) | Board XNU, Mesa, and Metal patches |
| [reports/](reports/), [docs/](docs/), [porting.toml](porting.toml) | Bilingual architecture docs, verification summaries, and CI-checked porting record |

## Credits

Built on the open-source work of [UniXNU](https://github.com/UniXNU), [Apple XNU](https://github.com/apple-oss-distributions/xnu), [Mesa](https://gitlab.freedesktop.org/mesa/mesa), [MiCode/Xiaomi_Kernel_OpenSource (`violin-v-oss`)](https://github.com/MiCode/Xiaomi_Kernel_OpenSource), and the broader Apple-on-ARM community.

## License

`BSD-2-Clause-Patent` — see [LICENSE](LICENSE). This repository contains zero Apple, Xiaomi, or vendor proprietary binaries.
