/// HarmonyOS emulator and device APIs for SimUtil.
///
/// `HarmonyDeviceService` implements the shared `DeviceService` contract with
/// `hdc` for hardware devices and running emulators, plus the DevEco Emulator
/// CLI (`Emulator`) for emulator lifecycle. `HarmonyAutomation` implements
/// the shared `DeviceAutomation` contract.
library;

export 'src/harmony_automation.dart';
export 'src/harmony_device_service.dart';
export 'src/harmony_output.dart';
export 'src/models/harmony_emulator_instance.dart';
