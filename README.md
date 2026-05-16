# OnePlus Ace 2 rescue/root helper

This repository contains a Bash helper script for OnePlus Ace 2 / OnePlus 11R-family fastboot rescue flashing and Magisk-root workflows.

> Use only on a device you own or are authorized to repair. Flashing and rooting can erase data, void warranty, break OTA updates, or brick the phone.

## What it can do

- Check host dependencies and connected `adb`/`fastboot` device state.
- Extract official firmware `payload.bin` images from a full OTA ZIP.
- Flash extracted official images in bootloader fastboot and fastbootd.
- Export `init_boot.img` or `boot.img` for Magisk patching.
- Flash a Magisk-patched `init_boot`/`boot` image for root.

## What it cannot do

- It does **not** bypass bootloader locks, FRP, account locks, or any security control.
- It does **not** automate Qualcomm 9008/EDL/MSM unbrick. If the phone can only enter EDL, use official after-sales service or a trusted authorized repair path.

## Quick start

```bash
./oneplus_ace2_rescue_root.sh --mode doctor
./oneplus_ace2_rescue_root.sh --mode extract --firmware /path/to/official_full_ota.zip
./oneplus_ace2_rescue_root.sh --mode flash --yes --erase-userdata
```

Root preparation and flashing:

```bash
./oneplus_ace2_rescue_root.sh --mode root-prep --magisk-apk /path/to/Magisk.apk
# Patch the exported image in Magisk on the phone, copy magisk_patched*.img back, then:
./oneplus_ace2_rescue_root.sh --mode root-flash --patched-image /path/to/magisk_patched.img --yes
```

Run `./oneplus_ace2_rescue_root.sh --help` for all options.
