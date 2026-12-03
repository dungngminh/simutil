# Changelog

## 1.0.0

- `HarmonyDeviceService` implements `DeviceService` for HarmonyOS:
  discovery of hardware devices and DevEco emulators, launch, shutdown,
  delete and wipe.
- Emulator lifecycle through the DevEco Emulator CLI (`Emulator`):
  `-list`, `-create`, `-start` (with `-noWindow`), `-stop` and `-delete`.
  Instance names with hyphens are rejected up front, and an unaccepted
  HarmonyOS licence produces an actionable `-license accept` message.
- hdc operations: `list targets`, `install`, `uninstall`, `shell`, `hilog`,
  `file send` / `file recv`, `fport` / `rport`, `tconn`.
- Screenshots on hardware through `snapshot_display` + `file recv`, and on
  emulator instances through `Emulator -instance -screenshot`.
- Input through `uitest uiInput` (hardware) and `-click` / `-slide` /
  `-power` / `-volume` (emulator instances), including accessibility-tree
  taps parsed from `uitest dumpLayout`.
- `HarmonyAutomation` implements `DeviceAutomation` (install, launch,
  type, elements, tap element).
- `Emulator -list -details` JSON and `hdc list targets` output parsers.