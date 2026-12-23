<h1 align="center">UniXNU Violin</h1>

<p align="center">
  <b>在小米平板 7S Pro 上从 UEFI 原生裸机引导 iPadOS 27</b><br>
  Xiaomi Pad 7S Pro (O81A / violin) · 玄戒 XRING O1 · 10 核 arm64e · Immortalis-G925 MC16 · iPadOS 27.0.1 (24A446)
</p>

<p align="center">
  <a href="README.md">English</a> · <b>简体中文</b>
</p>

<p align="center">
  <a href="docs/README.md">架构文档</a> ·
  <a href="reports/WAVE354-PERIPHERALS-SUMMARY.md">Wave 3.54 外设/相机报告</a> ·
  <a href="reports/WAVE3-VERIFICATION-SUMMARY.md">Wave 3 汇总报告</a> ·
  <a href="docs/WAVE2-ARCHITECTURE.md">系统架构</a> ·
  <a href="porting.toml">移植记录</a>
</p>

---

> [!WARNING]
> 本项目为实验性开源软件，按“现状”提供。刷入不当可能导致设备无法开机或数据丢失，操作前请务必完整备份并仅在备用设备上尝试。本项目为独立非营利社区研究，与 Apple、小米或 ARM 无任何关联，仓库内**不包含**任何 Apple 系统文件或小米/厂商闭源固件。

## 项目简介

UniXNU Violin 让 **小米平板 7S Pro（`violin` / `O81A` / 玄戒 XRING O1）直接裸机运行 iPadOS 27.0.1 (24A446)**，不依赖虚拟机或 Linux 宿主机，并与 `slot a` 原厂 Android 双系统安全共存。完整引导链如下：

```
原厂 EDK2-XRING → uefi-violin (11.75 GiB) → DarwinBoot → XNU (EL1, EL2 保留 XHEE) + 原生驱动栈
```

内核基于 Apple 开源 `xnu-12377.121.6`（`arm64e`），采用 UniXNU Format 2 四层配置（`arch` → `xring-o1` SoC → `ipados-27.0.1-24A446` OS → `violin` 板级，并保留 `macos-27.3-26C5035r` `os_overrides`）。每次刷入非活动 `boot_b` 前均通过双 10 核 QEMU 离线门禁（Quick `90/90` + Full `209/209`）。

## 硬件支持状态

| 硬件 / 功能 | 状态 | 说明 |
| --- | :---: | --- |
| 玄戒 XRING O1 10 核 CPU | ✅ | `2× Cortex-A520 + 6× Cortex-A725 + 2× Cortex-X925` 全核 SMP、`sched_clutch` X925 `policy=3`、`24.0 MHz` 虚拟 Mach 时基、`64-bit CCIDX`/`SSBS`/`crypto`、`PM v9.5` DDR-9600 与温控 DVFS |
| Immortalis-G925 MC16 GPU | ✅ | 独立原生 `arm64e` Metal V2（[NativeMaliMetal](https://github.com/liang1228/NativeMaliMetal)，CSF v13，零运行时 Vulkan/libLLVM 依赖）、`1 MiB` WC 小缓冲 slab、`15/15` 像素回归零偏差（`max_delta=0`）、`0` MMU 故障 |
| 3200×2136 120 Hz LCD 屏幕 | ✅ | DPU RCH9 双缓冲硬件翻页（`rdma_err=0`），双 `KTZ8866A`（`I2C3`/`I2C11`）背光调节 |
| UFS 4.1 / APFS 双系统 | ✅ | 双系统方案 D1：只读 `VerifiedRoot` `SHNGROOT v2` + 范围围栏保护的可写 `SHNGDATA`，原厂 Android `slot a` 与 `GPT #1..#79` 100% 守恒 |
| 触控屏（`NVT-36536`） | ✅ | SPI9 + ARM FF-A `xsp1`，10 指多点触控与锁屏底边上滑解锁 |
| 原装焦点触控笔 | ✅ | `stylus@2.12`（`240 Hz` 压感/悬停 + `SC96231` 磁吸充电坞）+ 原生 `launchd` 守护进程 `violin-pen-pair` 蓝牙配对弹窗与电量上报 |
| 原装 Pogo 磁吸键盘壳 | ✅ | `keyboard@3.5`（Nanosic `8030` `I2C10@0x4C`，`HLDO3 3.3V` / `MLDO5 1.8V`，冷启动自动激活原生 HID 打字） |
| 前后双摄像头（硬件 ISP） | ✅ | 原生玄戒 O1 硬件 ISP 管线（`FE→BE→PE→PE:250`，`camera@2.69` + `applecam@1.5` + `ISP.mediacapture` v12）：后置 `S5KJN1` `4080×3072 @ 11.94 fps`（`GRBG` + `I3C4 0x0C` VCM 对焦）、前置 `OV32D40` `3264×2448 @ 15.01 fps`（`BGGR`），支持 `1×` 完整广角横屏取景与正向横屏 HEIC 拍照（`EXIF=1, irot=0`） |
| Wi-Fi 7（`MT6639`） | ✅ | PCIe Wi-Fi STA（Open / WPA2-PSK / WPA3-SAE）+ 可选公钥认证 Dropbear SSH |
| 蓝牙（`MT6639`） | ✅ | `bt@2.7g` UART Skywalk / H4BC（冷启动免干预 `READY(15)`、Wi-Fi 7 共存与 BLE 触控笔通信） |
| 四扬声器（`CS35L42`） | ✅ | `XringAudio` v1.6 + `ViolinAudioPlugIn` CoreAudio HAL，内置低音保护约束 |
| 4K 硬件视频编解码 | ✅ | `XringVcodec` v2.6（`VC9000E/D` + `AppleD5500` H.264 / HEVC 8/10-bit B-pyramid + AV1，`13/13` 硬件流通过） |
| 传感器与实体按键 | ✅ | `XringSensors` v2.4 SensorHub PL320 IMU（360° 自动旋转、息屏 `0 Hz` 暂停）、霍尔合盖传感器、SPMI Ch1 实体键 |
| USB-C（`DWC3` 从/主机） | ✅ | 双路 CDC 串口诊断（`diag.*`/`knob.*`）、USB Host 外设与 [UniXNU-usb-mirror](https://github.com/liang1228/UniXNU-usb-mirror) 投屏反控 |
| 电池与快充保护 | ✅ | 双 `bq27z561` 电量计、`SC6601A` 快充 v2.2（`Rp=3A`/PD/MiPPS/JEITA）、低电保护与 `256 s` `DW_APB_WDT0` 喂狗 |
| Cryptex VFS 与 `shared_region` | ✅ | Bindfs 覆盖与共享区映射实机验证通过（`10/10` `violin-cryptex-probe`） |
| 内置麦克风 | 🔧 | 扬声器回放已打通；麦克风录音与蓝牙 A2DP/HFP 路由完善中 |
| `macOS 27.3`（`26C5035r`） | 🔧 | 已接入 `board.toml` `os_overrides`，待实机启动联调 |
| 深度休眠（S3） | ⏳ | 默认关闭（`sleep-disabled = 1`），已支持息屏传感器休眠节能 |

✅ 实机验证通过 · 🔧 适配完善中 · ⏳ 尚未验证。

## 快速开始

1. 在同一工作目录下并列克隆上游框架与配套仓库：

```sh
git clone https://github.com/UniXNU/UniXNU.git
git clone https://github.com/liang1228/UniXNU-xring-o1-common.git
git clone https://github.com/liang1228/NativeMaliMetal.git
git clone https://github.com/liang1228/uefi-violin.git
git clone --recurse-submodules https://github.com/liang1228/UniXNU-violin.git
```

2. 从你自己的小米平板 7S Pro 提取所需厂商固件，并对照 [proprietary-files.txt](proprietary-files.txt) 校验 SHA-256（仓库不分发任何闭源二进制）。
3. 自行准备 `iPadOS 27.0.1 (24A446)` IPSW，并预先完整备份原厂 `boot_b`。
4. 在 `../UniXNU` 目录校验 Format 2 设备树、移植记录与板级配置：

```sh
dtc -I dts -O dtb -i ../UniXNU-xring-o1-common/dts -o /tmp/violin.dtb ../UniXNU-violin/dts/violin.dts
python3 scripts/porting-record.py check --device ../UniXNU-violin
./unixnu defconfig violin_defconfig -D ../UniXNU-violin
./unixnu status --json -D ../UniXNU-violin
./unixnu tree -D ../UniXNU-violin
```

5. 构建 `ANDROID!` v4 镜像并通过离线 10 核 QEMU 门禁（Quick `90/90` + Full `209/209`）后，**仅刷入非活动槽位 `boot_b`**：

```sh
fastboot flash boot_b violin-boot_b.img
fastboot set_active b
fastboot reboot
```

> [!IMPORTANT]
> EDK2-XRING 已移除 `fastboot boot`。**仅允许刷写 `boot_b`**——严禁写入 `boot_a`、`vendor_boot_a`、`xhee_a/b` 或 `misc`。如需回到原厂 Android，请在 UEFI 菜单选择 `ViolinAndroidReturn` 或通过 CDC 串口执行 `reboot.android`。

## 配套仓库

| 仓库 | 职责 |
| --- | --- |
| [`liang1228/UniXNU-violin`](https://github.com/liang1228/UniXNU-violin) | Format 2 板级配置、设备树、Audio HAL、相机/触控笔用户态 HAL、诊断工具与文档 |
| [`liang1228/UniXNU-xring-o1-common`](https://github.com/liang1228/UniXNU-xring-o1-common) | 玄戒 O1 共享 SoC 驱动（`Camera v2.69`、`AppleCamera v1.5`、`Stylus v2.12`、`Keyboard v3.5`、`BT v2.7g`、`VCodec v2.6`、`Sensors v2.4`、`Perf v2.7`、`Audio v1.6`、`Wifi`、`Ufs`、`Power`）及 XNU 补丁（`01`..`10`） |
| [`liang1228/NativeMaliMetal`](https://github.com/liang1228/NativeMaliMetal) | 独立原生 `arm64e` Mali CSF v13 Metal V2 编译器与运行时 |
| [`liang1228/uefi-violin`](https://github.com/liang1228/uefi-violin) | EDK II `ViolinPkg` 11.75 GiB UEFI 固件、`VNPDISK2` CRC-32 与离线充电保护 |
| [`liang1228/UniXNU-usb-mirror`](https://github.com/liang1228/UniXNU-usb-mirror) | USB-C 投屏与反控子模块（`modules/usb-mirror`） |

## 仓库目录

| 路径 | 内容 |
| --- | --- |
| [board.toml](board.toml), [feeds.toml](feeds.toml), [configs/](configs/) | UniXNU Format 2 板级清单、锁定 SoC/GPU 提交与默认配置 |
| [dts/](dts/) | 小米平板 7S Pro（`violin`）板级设备树 |
| [drivers/](drivers/) | 板级驱动（`ViolinTouch`、`ViolinHidInput`、`ViolinGopProbe`、`XringBacklight`、`ViolinStorage`、`ViolinRamOverlay`、`ViolinMaliMetal`） |
| [hal/ViolinAudioPlugIn/](hal/ViolinAudioPlugIn/) | 四扬声器 `CS35L42` CoreAudio 用户态 HAL |
| [userspace/violin-isp-mediacapture/](userspace/violin-isp-mediacapture/) | `ISP.mediacapture` v12 `arm64e` 相机 HAL（1× 横屏广角取景 + 正向横屏 HEIC + `XRC3` 环形消费） |
| [userspace/violin-pen-pair/](userspace/violin-pen-pair/) | 原装焦点触控笔蓝牙配对弹窗与电量 `launchd` 守护进程（`v9.2`） |
| [userspace/](userspace/) | `violin-hotd`、`violin-bluetool`、`ssh-dropbear`、`violin-cryptex-probe`、`vt-d5500-probe`、`perf-suite`、`ipawatch` |
| [patches/](patches/) | 板级 XNU、Mesa 与 Metal 补丁 |
| [reports/](reports/), [docs/](docs/), [porting.toml](porting.toml) | 中英双语架构文档、验证汇总与 CI 校验的移植记录 |

## 致谢

本项目基于 [UniXNU](https://github.com/UniXNU)、[Apple XNU](https://github.com/apple-oss-distributions/xnu)、[Mesa](https://gitlab.freedesktop.org/mesa/mesa)、[MiCode/Xiaomi_Kernel_OpenSource (`violin-v-oss`)](https://github.com/MiCode/Xiaomi_Kernel_OpenSource) 及 ARM Apple 移植社区的开源成果构建。

## 许可协议

采用 `BSD-2-Clause-Patent` 许可，详见 [LICENSE](LICENSE)。本仓库不包含任何 Apple、小米或厂商闭源二进制文件。
