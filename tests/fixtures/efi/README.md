# EFI boot-variable references

Captured from a Jetson on r39.2.1 (DT platform), each with its four-byte efivarfs attribute header.
They hold no credentials.

- `Boot0001.reference`: the firmware's whole-NVMe entry, with an 88-byte device path and 16 bytes of
  optional data after it.
- `Boot000A.reference`: a UEFI-shell `bcfg` launcher entry named `Robot NVMe`, which booted. Its 180-byte
  path adds GPT HD and File nodes to the same 84-byte hardware/NVMe prefix.

Target: NSID 1, raw EUI64 `ace42e0026e1e350`; GPT partition 10, start LBA 862760, size 131072 logical
sectors (512 bytes), PARTUUID `41f65e50-129b-4fe7-9a6d-6520379bdc4a`; `\EFI\BOOT\BOOTAA64.efi`.
See [boot handoff](../../../scripts/usb_installer/README.md#boot-handoff).
