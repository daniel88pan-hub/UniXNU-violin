# Wave 3.50–3.54 Peripherals & Dual-Camera Bring-Up Verification Summary

- **Target**: Xiaomi Pad 7S Pro (`violin` / `O81A` / XRING O1, 10-core `arm64e`, Immortalis-G925 MC16, 16 GiB RAM), `iPadOS 27.0.1 (24A446)`
- **Scope**: Native dual-camera hardware ISP (`camera@2.69` + `applecam@1.5` + `ISP.mediacapture` v12), active stylus (`stylus@2.12` + `violin-pen-pair` v9.2), Pogo keyboard cover (`keyboard@3.5`), PMIC NS regulator rail (`pmic-ns-rail`), and MT6639 Bluetooth BLE/stylus tap (`bt@2.7g`)
- **Clean Open-Source Boundary**: Zero OEM/Apple binaries committed; all runtime firmware blobs remain user-extracted per `proprietary-files.txt`.

## Verification Matrix

| Subsystem | Version | Offline / Host TDD & QEMU Gates | Live Hardware Result (`boot_b`) |
| --- | --- | --- | --- |
| Dual Camera ISP (`XringCamera` + `XringAppleCamera`) | `camera@2.69` + `applecam@1.5` | 138/138 freestanding selftests (`ubsan=0`, `fp_simd=0`, stack `1520 B`), Quick `90/90` + Full `209/209` | Rear `S5KJN1` `4080×3072 @ 11.94 fps` (`GRBG=1`, VCM `I3C4 0x0C DAC=500`, `drop=0 err=0`); Front `OV32D40` `3264×2448 @ 15.01 fps` (`BGGR=0`, `drop=0 err=0`) |
| Camera Userspace HAL (`ISP.mediacapture`) | `v12` | Host TDD GCC ASan+UBSan + Clang UBSan-trap + AArch64 freestanding (`160 B` stack, `0` undefs), `15/15` 24A446 PAC discriminators, `0` PrivateFrameworks links | True `1×` full-FOV landscape preview (`2232×1674` Rear / `2736×2052` Front via `BWPixelTransferNode` format normalization); upright landscape HEIC (`4032×3024` Rear & `2936×2204` Front, `EXIF=1`, `irot=0`, `status=0`) |
| Active Stylus (`XringStylus` + `violin-pen-pair`) | `stylus@2.12` + `v9.2` | Host TDD + freestanding checks + QEMU `90/90` / `209/209` | `240 Hz` active pen pressure/hover/dock (`stg=5`, `en=1/1`, `sr=240`) + on-device `launchd` pairing popup daemon |
| Pogo Keyboard Cover (`XringKeyboard`) | `keyboard@3.5` | Host TDD + freestanding checks + QEMU `90/90` / `209/209` | Nanosic `8030` (`I2C10@0x4C`, `HLDO3=3.3V`, `MLDO5=1.8V`, `bid=0xc8`, `att=1`, `fw=LOADED`) auto-enabled on cold boot |
| Bluetooth (`XringBt`) | `bt@2.7g` | Host TDD (`test_wave316_bt` + `test_xring_bt_stylus_tap`) + QEMU gates | `stage=READY(15)`, `lef=1`, Wi-Fi 7 coexistence + BLE stylus tap |
| System Stability | `wave3.54` | Dual 10-core QEMU Quick `90/90` + Full `209/209` (`all_pass=True`) | Cold boot `0` panics, `0` SErrors, `CrashReporter` delta `= 0` |
