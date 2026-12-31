# Robot USB installer

`make_installer_usb.sh` turns the JetPack 7.2.1 / r39.2.1 installer into an unattended one for one
robot: GRUB picks **Install on NVMe**, skips the OEM questions and runs `oem-iso-cfg.sh` in the
installed system. Arguments and settings are in the script's header.

**The ISO holds the password hash, SSH public key and any Tailscale secret. Protect it and the stick.**

The OEM hook creates the robot user, gives it passwordless sudo (unattended setup needs it) and enables
`robot-firstboot.service` for the setup that needs a network.

## First boot

After host setup reboots the robot, `robot-firstboot.service` pulls the registry image matching the
workspace branch and builds the [robot overlay](../../docker/README.md#building-the-robots-image). It
needs the network until both finish.

The detection model is not provisioned. Copy the ONNX (or a built engine) into the workspace at the path
named by `ONNX_REL_PATH` (or `ENGINE_REL_PATH`) in `/etc/thornbots/launch.env`, then run
`sudo systemctl start robot-firstboot`. Until the image, overlay and model are all present the unit
fails, stays enabled and retries at each boot; `journalctl -u robot-firstboot` says what is missing.

## Boot handoff

**`reinstall_from_usb.sh --yes` erases the NVMe without asking again.** Back up first, and check with
`efibootmgr` that `Boot00FE` is unused or ours: the script deletes it unchecked.

The script boots the stick once, through BootNext and the reserved entry `Boot00FE`,
`Robot installer (USB)`. NVIDIA's `set-hd-boot-1st` late commands can then put that USB entry first,
because it also has an `HD()` path. So the OEM hook runs `finish-boot-order.sh` after them, before the
reboot: a first-boot service could not fix a loop that never reaches the installed system.

1. It finds the ESP mounted at `/boot/efi` and requires it to be on the installed root's NVMe.
2. It finds or creates a boot entry with the full hardware/PCI/NVMe path to that partition and
   `EFI/BOOT/BOOTAA64.efi`. `efibootmgr --full-dev-path` can fail with `EINVAL` on the r39.2.1 DT
   platform; `nvme_boot_entry.py` then builds the entry from the firmware's own whole-NVMe entry.
3. It activates that entry, puts it first and keeps the others in order, then removes the USB entry and
   its BootNext. It checks the entry by exact binary readback before and after.

Any doubt fails the install: EFI variables unavailable, an ambiguous disk, a missing launcher, duplicate
matches, or a `Boot00FE` that is not ours. Other disk layouts, encrypted roots and other installer
versions need review first.

The Python writer has not been proven on hardware: it still needs a check with a separate entry, BootNext
and a reboot. An equivalent entry made with UEFI-shell `bcfg` did boot; the
[fixtures](../../tests/fixtures/efi/README.md) hold it, and the tests reproduce it exactly.

## Constraints

- Abbreviated `HD()/File()` entries are kept but never chosen: they failed to boot on r39.2.1 after a
  capsule update, though NVIDIA's
  [boot manager supports them](https://github.com/NVIDIA/edk2/blob/5acf429321649bc191baf19de19670216a75cfb0/MdeModulePkg/Library/UefiBootManagerLib/BmBoot.c#L1002-L1013).
- `nvme_boot_entry.py` needs a valid whole-device entry even when a full one exists, and matches the disk
  by NSID and EUI64. EUI bytes are in `nvme id-ns -o json` order; EDK2 displays them reversed.
- sysfs partition geometry is in 512-byte units and must be converted to logical LBAs for the HD node.
- Variable attributes (`7`) and load-option attributes (`1`, active) are different fields.
- The writer only creates an unused `Boot####`, through one exclusive descriptor. Do not switch it to
  `efivar --write`, which reopens by name and can overwrite another writer's new entry.
- Both install hooks keep command tracing off, so `robot.env` secrets stay out of the journals.

## Test

These use fake firmware and disks, so they prove nothing about real firmware or an installation:

```sh
python3 -m unittest discover -s tests -p test_usb_installer.py -v
python3 -m unittest discover -s tests -p test_nvme_boot_entry.py -v
```
